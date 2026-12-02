import SwiftUI
import UIKit

struct PersonDetailSheet: View {
    @Binding var selectedPerson: SpecialPerson?
    let orderedPeople: [SpecialPerson]
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var incomingEdge: Edge = .trailing
    @State private var history = PersonDetailHistory()

    init(
        selectedPerson: Binding<SpecialPerson?>,
        orderedPeople: [SpecialPerson],
        onClose: @escaping () -> Void
    ) {
        _selectedPerson = selectedPerson
        self.orderedPeople = orderedPeople
        self.onClose = onClose
    }

    var body: some View {
        let person = selectedPerson.map { selection in
            orderedPeople.first { $0.id == selection.id } ?? selection
        }
        NavigationStack {
            if let person {
                let store = history.store(for: person, baseURL: ServerConfiguration.currentURL)
                ZStack(alignment: .bottomTrailing) {
                    KnowledgePagePalette.canvas.ignoresSafeArea()

                    PersonDetailPage(store: store, movePerson: movePerson)
                        .id(ObjectIdentifier(store))
                        .transition(reduceMotion ? .opacity : personTransition)

                    HStack(spacing: 5) {
                        if orderedPeople.count > 1 {
                            personPageButton("上一个人物", symbol: "chevron.left", offset: -1)
                            personPageButton("下一个人物", symbol: "chevron.right", offset: 1)
                            Divider().frame(height: 20)
                        }
                        DetailSheetCloseButton(action: onClose, accessibilityLabel: "关闭人物详情")
                    }
                    .padding(4)
                    .background(.regularMaterial, in: Capsule())
                    .padding(14)
                }
                .clipped()

            }
        }
        .task(id: person) {
            guard let person else { return }
            await PeopleImagePreheater.preheatDetail(
                for: person,
                baseURL: ServerConfiguration.currentURL
            )
            guard !Task.isCancelled else { return }
            await preheatAdjacentPeople(around: person)
        }
    }

    private var personTransition: AnyTransition {
        let outgoingEdge: Edge = incomingEdge == .trailing ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: incomingEdge).combined(with: .opacity),
            removal: .move(edge: outgoingEdge).combined(with: .opacity)
        )
    }

    private func personPageButton(_ label: String, symbol: String, offset: Int) -> some View {
        Button {
            movePerson(offset)
        } label: {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func movePerson(_ offset: Int) {
        guard orderedPeople.count > 1, let currentPerson = selectedPerson,
              let currentIndex = orderedPeople.firstIndex(where: { $0.id == currentPerson.id }) else { return }
        let nextIndex = (currentIndex + offset + orderedPeople.count) % orderedPeople.count
        incomingEdge = offset > 0 ? .trailing : .leading
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            selectedPerson = orderedPeople[nextIndex]
        }
    }

    private func preheatAdjacentPeople(around person: SpecialPerson) async {
        guard orderedPeople.count > 1,
              let currentIndex = orderedPeople.firstIndex(where: { $0.id == person.id }) else {
            return
        }
        let previousIndex = (currentIndex - 1 + orderedPeople.count) % orderedPeople.count
        let nextIndex = (currentIndex + 1) % orderedPeople.count
        await withTaskGroup(of: Void.self) { group in
            for index in Set([previousIndex, nextIndex]) {
                let adjacentPerson = orderedPeople[index]
                group.addTask {
                    await PeopleImagePreheater.preheatDetail(
                        for: adjacentPerson,
                        baseURL: ServerConfiguration.currentURL,
                        includesPhotos: false
                    )
                }
            }
        }
    }
}

enum PeopleImagePreheater {
    @MainActor
    static func preheatDetail(for person: SpecialPerson, baseURL: URL, includesPhotos: Bool = true) async {
        let avatarURL = person.avatarAssetName == nil ? person.avatarURL(baseURL: baseURL) : nil
        if let request = ImageLoader.avatarRequest(avatarURL, size: 82) {
            _ = await ImageLoader.shared.image(for: request)
        }

        guard includesPhotos, !Task.isCancelled else { return }
        let thumbnailSize = CGSize(width: 154, height: 96)
        let photoURLs = person.photos.prefix(3).compactMap { $0.imageURL(baseURL: baseURL) }
        await withTaskGroup(of: Void.self) { group in
            for url in photoURLs {
                group.addTask {
                    _ = await ImageLoader.load(url, targetSize: thumbnailSize)
                }
            }
        }
    }
}

enum PersonWikipediaPresentation {
    static func entity(
        for person: SpecialPerson,
        account: PersonSocialAccount
    ) -> WikipediaEntity? {
        guard let url = account.profileURL,
              let host = url.host?.lowercased(),
              host == "wikipedia.org" || host.hasSuffix(".wikipedia.org") else {
            return nil
        }
        return WikipediaEntity(
            id: account.id,
            term: person.name,
            title: account.displayHandle,
            summary: person.summary,
            url: url
        )
    }
}

private struct PersonDetailPage: View {
    private struct ArticleSelection: Identifiable {
        let id: Int64
        let articles: [PersonArticle]
    }

    private struct ArticleSearchRequest: Equatable {
        let query: String
        let attempt: Int
    }

    private struct SectionRequest: Equatable {
        let section: PersonDetailSection
        let attempt: Int
    }

    private struct NextPageRequest: Equatable {
        let lastPostID: Int
        let attempt: Int
    }

    private static let articleSearchAnchor = "person-article-search"

    @Bindable var store: PersonDetailStore
    let movePerson: (Int) -> Void
    private var person: SpecialPerson { store.person }
    @ObservedObject private var pushNotifications = PersonPushNotificationManager.shared
    @State private var sectionLoadAttempt = 0
    @State private var articleListAttempt = 0
    @State private var morePostsAttempt = 0
    @State private var selectedPost: Post?
    @State private var selectedArticle: ArticleSelection?
    @State private var articleSearchAttempt = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var articleSearchIsFocused: Bool
    @State private var selectedPhoto: PersonPhoto?
    @State private var presentedWikipediaEntity: WikipediaEntity?
    #if DEBUG
    @State private var didOpenPreview = false
    #endif

    init(store: PersonDetailStore, movePerson: @escaping (Int) -> Void) {
        self.store = store
        self.movePerson = movePerson
    }

    var body: some View {
        let request = SectionRequest(section: store.selectedSection, attempt: sectionLoadAttempt)
        // Historical profiles discover the article tab from the same list the tab displays.
        let articleRequest = person.topic == .history || store.selectedSection == .articles ? articleListAttempt : nil
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    personHeader.simultaneousGesture(
                        DragGesture(minimumDistance: 32).onEnded { value in
                            let distance = value.translation.width
                            guard abs(distance) >= 64, abs(distance) > abs(value.translation.height) * 1.25 else { return }
                            movePerson(distance < 0 ? 1 : -1)
                        }
                    )
                    if !person.photos.isEmpty {
                        CompactPersonPhotoGallery(photos: person.photos) { selectedPhoto = $0 }
                    }
                    Section {
                        sectionContent
                    } header: {
                        sectionPicker
                    }
                }
                .frame(maxWidth: 650)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 80)
            }
            .task(id: articleSearchIsFocused) {
                guard articleSearchIsFocused else { return }
                do { try await Task.sleep(for: .milliseconds(180)) }
                catch { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
                    reader.scrollTo(Self.articleSearchAnchor, anchor: .center)
                }
            }
        }
        .background(KnowledgePagePalette.canvas)
        .knowledgeWebLinks()
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .appSheet(item: $selectedArticle) { selection in
            NavigationStack {
                PersonArticleDetailView(
                    articles: selection.articles,
                    initialArticleID: selection.id
                )
            }
            .knowledgeWebLinks()
            .readingSheetPresentation()
        }
        .appSheet(item: $selectedPost) { post in
            NavigationStack {
                PostDetailView(post: post, onClose: { selectedPost = nil })
            }
            .knowledgeWebLinks()
            .readingSheetPresentation()
        }
        .appSheet(item: $selectedPhoto) { photo in
            PersonPhotoViewer(photos: person.photos, initialPhotoID: photo.id)
                .knowledgeWebLinks()
                .readingSheetPresentation()
        }
        .appSheet(item: $presentedWikipediaEntity) { entity in
            WikipediaReaderView(entity: entity)
                .wikipediaReaderPresentation()
        }
        .task(id: request) {
            guard request.section == .posts || request.section == .discussions else { return }
            await store.load(request.section)
        }
        .task(id: articleRequest) {
            guard articleRequest != nil else { return }
            await store.load(.articles)
            guard !Task.isCancelled, store.selectedSection == .articles else { return }
            if person.topic == .history, store.state(for: .articles) == .loaded, store.articles.isEmpty {
                store.selectedSection = .profile
                return
            }
            #if DEBUG
            if PersonDetailStore.previewsArticle, !didOpenPreview,
               let article = store.articles.dropFirst().first ?? store.articles.first {
                didOpenPreview = true
                selectedArticle = ArticleSelection(id: article.id, articles: store.articles)
            }
            #endif
        }
    }

    private var personHeader: some View {
        let accent = person.topic == .ideology ? KnowledgePagePalette.graph : KnowledgePagePalette.accent
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 13) {
                AvatarView(
                    url: person.avatarURL(baseURL: ServerConfiguration.currentURL),
                    name: person.name,
                    size: 64,
                    assetName: person.avatarAssetName
                )
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 5) {
                    Text(person.topic.rawValue)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)

                    HStack(spacing: 6) {
                        Text(person.name)
                            .font(.title.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        if person.hasOwnPostSource {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.footnote)
                                .foregroundStyle(accent)
                                .accessibilityLabel("收录本人动态")
                        }
                    }

                    Text(personOrganizationLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if let account = person.socialAccounts.first {
                        socialAccountDestination(account) {
                            Label(account.displayHandle, systemImage: "arrow.up.right")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(accent)
                        }
                        .accessibilityLabel("在\(account.platform)中打开\(account.displayHandle)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                compactNotificationControl
            }

            if !person.displayFocusTags.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(person.displayFocusTags, id: \.self) { tag in
                            Text(tag)
                                .font(.footnote)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(accent.opacity(0.09), in: Capsule())
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(14)
        .knowledgeCard()
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 10)
    }

    private var personOrganizationLine: String {
        person.organizationName ?? (person.hasXSource ? "X 来源" : "人物资料")
    }

    @ViewBuilder
    private func socialAccountDestination<Label: View>(
        _ account: PersonSocialAccount,
        @ViewBuilder label: () -> Label
    ) -> some View {
        if let entity = PersonWikipediaPresentation.entity(for: person, account: account) {
            Button {
                presentedWikipediaEntity = entity
            } label: {
                label()
            }
        } else if let url = account.profileURL {
            Link(destination: url) {
                label()
            }
        }
    }

    private var compactNotificationControl: some View {
        let isEnabled = pushNotifications.isEnabled(for: person.id)
        return Button {
            Task {
                await pushNotifications.setEnabled(!isEnabled, for: person.id)
            }
        } label: {
            Group {
                if pushNotifications.isUpdating {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: isEnabled ? "bell.fill" : "bell")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .foregroundStyle(
                pushNotifications.errorMessage == nil
                    ? (isEnabled ? Color.accentColor : Color.secondary)
                    : Color.red
            )
            .frame(width: 44, height: 44)
            .background(
                (isEnabled ? Color.accentColor : Color.secondary).opacity(0.1),
                in: Circle()
            )
            .overlay {
                Circle()
                    .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
            }
        }
        .buttonStyle(PeoplePressStyle())
        .disabled(pushNotifications.isUpdating)
        .accessibilityLabel(
            isEnabled ? "关闭\(person.name)本机提醒" : "开启\(person.name)本机提醒"
        )
        .accessibilityHint("本人动态或新访谈、圆桌、播客发布时通知")
    }

    private var sectionPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(detailSections) { item in
                    Button {
                        store.selectedSection = item
                        articleSearchIsFocused = false
                    } label: {
                        Label(item == .profile && person.topic == .history ? "生平" : item.title, systemImage: item.symbol)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 11)
                            .frame(minHeight: 44)
                            .foregroundStyle(store.selectedSection == item ? .white : KnowledgePagePalette.accent)
                            .background(store.selectedSection == item ? KnowledgePagePalette.hero : .clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(store.selectedSection == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .padding(.vertical, 8)
        .background(KnowledgePagePalette.canvas)
        .overlay(alignment: .bottom) {
            Rectangle().fill(KnowledgePagePalette.stroke).frame(height: 1)
        }
    }

    private var detailSections: [PersonDetailSection] {
        guard person.topic == .history else { return PersonDetailSection.allCases }
        let offersArticles: Bool
        switch store.state(for: .articles) {
        case .loaded: offersArticles = !store.articles.isEmpty
        case .failed: offersArticles = true
        case .pending: offersArticles = store.selectedSection == .articles || articleListAttempt > 0
        }
        return offersArticles ? [.profile, .articles, .discussions] : [.profile, .discussions]
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch store.selectedSection {
        case .posts: ownPostsContent
        case .articles:
            let request = ArticleSearchRequest(query: normalizedArticleQuery, attempt: articleSearchAttempt)
            articlesContent
                .task(id: request) {
                    await store.searchArticles(query: request.query)
                }
        case .discussions: relatedContent
        case .profile:
            PersonProfileView(person: person) { presentedWikipediaEntity = $0 }
        }
    }

    @ViewBuilder
    private var ownPostsContent: some View {
        if store.state(for: .posts) == .pending {
            ContentLoadingPlaceholder(title: "正在载入动态")
        } else if case let .failed(error) = store.state(for: .posts) {
            personLoadFailure("动态载入失败", message: error) { sectionLoadAttempt += 1 }
                .padding(.top, 36)
        } else if store.ownPosts.isEmpty {
            ContentUnavailableView(
                "暂无本人动态",
                systemImage: "bubble.left",
                description: Text("内容库里还没有收录他本人发布的帖子")
            )
            .padding(.top, 36)
        } else {
            LazyVStack(alignment: .leading, spacing: 10) {
                KnowledgeSectionHeading("本人动态", detail: "\(store.ownPosts.count) 条已载入")
                ForEach(store.ownPosts) { post in
                    let displayPost = store.postForDisplay(post)
                    PersonPostTimelineRow(post: displayPost) { selectedPost = displayPost }
                }
                ownPostsPaginationStatus
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
        }
    }

    @ViewBuilder
    private var articlesContent: some View {
        if store.state(for: .articles) == .pending {
            ContentLoadingPlaceholder(title: "正在载入文章")
        } else if case let .failed(error) = store.state(for: .articles) {
            personLoadFailure("文章载入失败", message: error) { articleListAttempt += 1 }
                .padding(.top, 30)
        } else if store.articles.isEmpty {
            ContentUnavailableView(
                "暂无文章",
                systemImage: "doc.text",
                description: Text("内容库里暂时没有收录这位人物的文章")
            )
            .padding(.top, 30)
        } else {
            LazyVStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(KnowledgePagePalette.accent)
                        .accessibilityHidden(true)
                    TextField("搜索标题、摘要和正文", text: $store.articleSearchText)
                        .focused($articleSearchIsFocused)
                        .submitLabel(.search)
                        .onSubmit { articleSearchIsFocused = false }
                    if !store.articleSearchText.isEmpty {
                        Button("清除文章搜索", systemImage: "xmark.circle.fill") { store.articleSearchText = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 46)
                .knowledgeCard(cornerRadius: 12)
                .id(Self.articleSearchAnchor)

                KnowledgeSectionHeading("文章", detail: articleSearchStatus)

                if isArticleSearchPending {
                    ProgressView("正在搜索正文")
                        .frame(maxWidth: .infinity)
                        .padding(20)
                } else if !normalizedArticleQuery.isEmpty, let error = store.articleSearchError {
                    personLoadFailure("搜索失败", message: error) {
                        articleSearchAttempt += 1
                    }
                } else {
                    let articles = filteredArticles
                    let featuredID = normalizedArticleQuery.isEmpty ? articles.first?.id : nil
                    if articles.isEmpty {
                        ContentUnavailableView("没有找到相关文章", systemImage: "doc.text.magnifyingglass")
                    }
                    ForEach(articles) { article in
                        PersonArticleRow(
                            article: article,
                            featured: article.id == featuredID,
                            personName: person.name
                        ) {
                            selectedArticle = ArticleSelection(id: article.id, articles: articles)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
        }
    }

    private var normalizedArticleQuery: String {
        store.articleSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isArticleSearchPending: Bool {
        guard !normalizedArticleQuery.isEmpty else { return false }
        if store.articleSearchQuery != normalizedArticleQuery { return true }
        return store.articleSearchError == nil && (store.isSearchingArticles || store.articleSearchResults == nil)
    }

    private var filteredArticles: [PersonArticle] {
        guard !normalizedArticleQuery.isEmpty else { return store.articles }
        guard store.articleSearchQuery == normalizedArticleQuery else { return [] }
        return store.articleSearchResults ?? []
    }

    private var articleSearchStatus: String {
        guard !normalizedArticleQuery.isEmpty else {
            return "\(store.articles.count) 篇"
        }
        if isArticleSearchPending {
            return "搜索中"
        }
        if store.articleSearchError != nil {
            return "搜索失败"
        }
        return "找到 \(filteredArticles.count) 篇"
    }

    @ViewBuilder
    private var relatedContent: some View {
        if store.state(for: .discussions) == .pending {
            ContentLoadingPlaceholder(title: "正在查找相关动态")
        } else if case let .failed(error) = store.state(for: .discussions) {
            personLoadFailure("相关动态载入失败", message: error) { sectionLoadAttempt += 1 }
        } else if store.discussions.isEmpty {
            ContentUnavailableView("暂无相关动态", systemImage: "bubble.left.and.bubble.right")
        } else {
            discussionContent(store.discussions)
        }
    }

    private func personLoadFailure(_ title: String, message: String, retry: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("重试", action: retry)
        }
    }

    @ViewBuilder
    private var ownPostsPaginationStatus: some View {
        if store.canLoadMoreOwnPosts, let last = store.ownPosts.last {
            let request = NextPageRequest(lastPostID: last.id, attempt: morePostsAttempt)
            VStack {
                if store.isLoadingMoreOwnPosts {
                    ProgressView("正在载入更多动态…")
                        .frame(maxWidth: .infinity)
                        .padding(20)
                } else {
                    Button(store.ownPostsLoadMoreError == nil ? "载入更多动态" : "加载失败，点按重试") {
                        morePostsAttempt += 1
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                }
            }
            .task(id: request) {
                await store.loadMoreOwnPosts(after: request.lastPostID)
            }
        } else if !store.canLoadMoreOwnPosts, !store.ownPosts.isEmpty {
            Text("已显示全部动态")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(20)
        }
    }

    private func discussionContent(_ posts: [Post]) -> some View {
        let today = posts.filter(\.isRecentDiscussion)
        let earlier = posts.filter { !$0.isRecentDiscussion }
        return LazyVStack(alignment: .leading, spacing: 13) {
            if !today.isEmpty { discussionGroup(title: "今天", posts: today) }
            if !earlier.isEmpty { discussionGroup(title: "本周稍早", posts: earlier) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    private func discussionGroup(title: String, posts: [Post]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            KnowledgeSectionHeading(title, detail: "\(posts.count) 条")
            ForEach(posts) { post in
                let displayPost = store.postForDisplay(post)
                PersonRelatedPostRow(post: displayPost) { selectedPost = displayPost }
            }
        }
    }
}

private struct CompactPersonPhotoGallery: View {
    let photos: [PersonPhoto]
    let onSelect: (PersonPhoto) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            KnowledgeSectionHeading("人物影像", detail: "\(photos.count) 张")
                .padding(.horizontal, 20)

            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(photos) { photo in
                        Button {
                            onSelect(photo)
                        } label: {
                            Group {
                                if let url = photo.imageURL(baseURL: ServerConfiguration.currentURL) {
                                    RemoteImage(
                                        url: url,
                                        targetWidth: 154,
                                        height: 96,
                                        cornerRadius: 13,
                                        contentMode: .fill
                                    )
                                } else {
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .fill(Color.secondary.opacity(0.1))
                                        .overlay {
                                            Image(systemName: "photo")
                                                .foregroundStyle(.secondary)
                                        }
                                }
                            }
                            .frame(width: 154, height: 96)
                            .background(
                                Color(uiColor: .secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        }
                        .buttonStyle(PeoplePressStyle())
                        .accessibilityLabel(photo.title)
                        .accessibilityIdentifier("person-photo-\(photo.id)")
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.top, 6)
        .padding(.bottom, 12)
    }
}

private struct PersonPhotoViewer: View {
    let photos: [PersonPhoto]
    @Environment(\.dismissAppModal) private var dismissModal
    @State private var selectedPhotoID: PersonPhoto.ID

    init(photos: [PersonPhoto], initialPhotoID: PersonPhoto.ID) {
        self.photos = photos
        _selectedPhotoID = State(initialValue: initialPhotoID)
    }

    private var selectedIndex: Int {
        photos.firstIndex { $0.id == selectedPhotoID } ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selectedPhotoID) {
                ForEach(photos) { photo in
                    PersonPhotoPage(photo: photo).tag(photo.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 5) {
                photoArrow("上一张", symbol: "chevron.left", offset: -1)
                Text("\(selectedIndex + 1) / \(photos.count)")
                    .font(.footnote.monospacedDigit())
                    .accessibilityLabel("第 \(selectedIndex + 1) 张，共 \(photos.count) 张")
                photoArrow("下一张", symbol: "chevron.right", offset: 1)
                Spacer(minLength: 0)
                DetailSheetCloseButton(action: { dismissModal?() }, accessibilityLabel: "关闭人物影像")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(KnowledgePagePalette.surface)
            .overlay(alignment: .top) { Divider() }
        }
        .background(KnowledgePagePalette.canvas.ignoresSafeArea())
    }

    private func photoArrow(_ title: String, symbol: String, offset: Int) -> some View {
        let index = selectedIndex + offset
        return Button {
            guard photos.indices.contains(index) else { return }
            selectedPhotoID = photos[index].id
        } label: {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .disabled(!photos.indices.contains(index))
    }
}

private struct PersonPhotoPage: View {
    let photo: PersonPhoto

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let url = photo.imageURL(baseURL: ServerConfiguration.currentURL) {
                    RemoteImage(url: url, height: 340, cornerRadius: 15, contentMode: .fit)
                        .padding(7)
                        .background(KnowledgePagePalette.hero, in: .rect(cornerRadius: 16))
                } else {
                    ContentUnavailableView("暂无影像", systemImage: "photo")
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text(photo.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    if let caption = photo.caption {
                        Text(caption)
                            .font(.body)
                            .lineSpacing(4)
                    }
                    Text([photo.date, photo.author, photo.license].compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if let sourceURL = photo.sourceURL {
                        Link(destination: sourceURL) {
                            Label("查看来源：\(photo.source)", systemImage: "arrow.up.right.square")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .knowledgeCard()
            }
            .frame(maxWidth: 650)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct PersonRelatedPostRow: View {
    let post: Post
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                if let attribution = post.xRepostAttributionText {
                    Label(attribution, systemImage: "arrow.2.squarepath")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 3)
                }

                HStack(alignment: .top, spacing: 12) {
                    AvatarView(
                        url: post.avatarURL,
                        name: post.authorName,
                        size: 42
                    )

                    VStack(alignment: .leading, spacing: 7) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(post.authorName)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let handle = post.authorHandle {
                                Text(handle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Text(post.formattedTime ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if post.needsXTranslation {
                            HStack(spacing: 7) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在翻译为中文…")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 42, alignment: .leading)
                        } else {
                            Text(post.displayContent)
                                .font(.system(size: 15))
                                .foregroundStyle(.primary)
                                .lineSpacing(3)
                                .lineLimit(6)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(13)
            .knowledgeCard(cornerRadius: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(post.needsXTranslation)
        .accessibilityLabel("\(post.authorName)，\(post.needsXTranslation ? "正在翻译为中文" : post.displayContent)")
    }
}


enum PersonDetailSection: String, CaseIterable, Identifiable {
    case posts, articles, discussions, profile
    var id: Self { self }

    var title: String {
        switch self {
        case .posts: "动态"
        case .articles: "文章"
        case .discussions: "相关"
        case .profile: "简介"
        }
    }

    var symbol: String {
        switch self {
        case .posts: "text.bubble"
        case .articles: "doc.text"
        case .discussions: "bubble.left.and.bubble.right"
        case .profile: "person.text.rectangle"
        }
    }
}

private struct PersonArticleRow: View {
    let article: PersonArticle
    let featured: Bool
    let personName: String
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(metadataLabel)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(featured ? KnowledgePagePalette.heroTint : .secondary)
                    Spacer(minLength: 6)
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(featured ? .white : KnowledgePagePalette.accent)
                        .accessibilityHidden(true)
                }
                Text(listTitle)
                    .font(featured ? .title3.weight(.bold) : .headline)
                    .foregroundStyle(featured ? .white : .primary)
                    .lineLimit(3)
                if !article.displaySummary.isEmpty {
                    Text(article.displaySummary)
                        .font(.subheadline)
                        .foregroundStyle(featured ? .white.opacity(0.85) : .secondary)
                        .lineLimit(3)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(featured ? KnowledgePagePalette.hero : KnowledgePagePalette.surface, in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(KnowledgePagePalette.stroke, lineWidth: 1).allowsHitTesting(false) }
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开中文文章")
    }

    private var metadataLabel: String {
        [
            article.sourceName,
            article.publishedDateLabel,
            article.readingMinutes > 0 ? "\(article.readingMinutes) 分钟" : nil
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    private var listTitle: String {
        let title = article.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return title == "-" || title.isEmpty ? "\(personName) 最新文章" : title
    }
}

private struct PersonArticleDetailView: View {
    private struct ArticleRequest: Equatable {
        let summary: PersonArticle
        let retry: Int
    }

    private struct ReadingPage {
        let summary: PersonArticle
        let checkedAt: Date
        let sourceName: String
        let title: String
        let metadata: String
        let paragraphs: [String]
        let canonicalURL: URL?

        @concurrent
        static func load(for summary: PersonArticle) async throws -> Self {
            let article = try await PeopleService().article(id: summary.id)
            try Task.checkCancellation()
            guard article.id == summary.id, article.personID == summary.personID else {
                throw PeopleServiceError.invalidResponse
            }
            let paragraphs: [String] = try article.displayContent.components(separatedBy: "\n").compactMap { line in
                try Task.checkCancellation()
                let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            let metadata = [
                article.publishedDateLabel,
                article.readingMinutes > 0 ? "\(article.readingMinutes) 分钟阅读" : nil
            ].compactMap { $0 }.joined(separator: " · ")
            return Self(
                summary: summary, checkedAt: .now, sourceName: article.sourceName,
                title: displayTitle(article.displayTitle, firstParagraph: paragraphs.first),
                metadata: metadata, paragraphs: paragraphs, canonicalURL: article.canonicalURL
            )
        }

        private static func displayTitle(_ rawTitle: String, firstParagraph: String?) -> String {
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard title == "-" || title.isEmpty else { return title }
            let firstSentence = firstParagraph?
                .components(separatedBy: CharacterSet(charactersIn: "。！？"))
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return firstSentence.flatMap { $0.isEmpty ? nil : $0 } ?? "未命名文章"
        }
    }

    let articles: [PersonArticle]
    @Environment(\.openURL) private var openURL
    @Environment(\.dismissAppModal) private var dismissModal
    @State private var currentIndex: Int
    @State private var retry = 0
    @State private var recentPages: [ReadingPage] = []
    @State private var failure: (request: ArticleRequest, message: String)?
    @GestureState private var horizontalOffset: CGFloat = 0

    init(articles: [PersonArticle], initialArticleID: PersonArticle.ID) {
        self.articles = articles
        _currentIndex = State(
            initialValue: articles.firstIndex { $0.id == initialArticleID } ?? 0
        )
    }

    var body: some View {
        if articles.indices.contains(currentIndex) {
            let summary = articles[currentIndex]
            let request = ArticleRequest(summary: summary, retry: retry)
            let page = recentPages.first { $0.summary == summary }
            let errorMessage = failure?.request == request ? failure?.message : nil
            VStack(spacing: 0) {
                Group {
                    if let page {
                        articleBody(page)
                            .id(summary.id)
                    } else if let errorMessage {
                        failureView(errorMessage)
                    } else {
                        loadingView
                    }
                }
                .offset(x: horizontalOffset)
                if page != nil, let errorMessage {
                    HStack {
                        Text(errorMessage).font(.footnote)
                        Spacer()
                        Button("重新加载") { retry += 1 }
                    }
                    .padding(.horizontal)
                }
                articlePager(url: page?.canonicalURL ?? summary.canonicalURL)
            }
            .background(KnowledgePagePalette.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .simultaneousGesture(pageGesture)
            .task(id: request) { await load(request) }
        }
    }

    private var loadingView: some View {
        ContentLoadingPlaceholder(title: "正在载入正文", layout: .article, rowCount: 4)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(KnowledgePagePalette.accent)
            Text("中文正文暂时无法载入")
                .font(.system(size: 20, weight: .bold))
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("重新加载") { retry += 1 }
            .buttonStyle(.borderedProminent)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func articleBody(_ page: ReadingPage) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 17) {
                VStack(alignment: .leading, spacing: 9) {
                    Label(page.sourceName, systemImage: "doc.text")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(KnowledgePagePalette.accent)
                    Text(page.title)
                        .font(.largeTitle.weight(.bold))
                        .lineSpacing(3)
                        .accessibilityAddTraits(.isHeader)
                    Text(page.metadata)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(KnowledgePagePalette.accent.opacity(0.08), in: .rect(cornerRadius: 14))

                ForEach(page.paragraphs.indices, id: \.self) { index in
                    Text(page.paragraphs[index])
                        .font(.body)
                        .lineSpacing(8)
                        .textSelection(.enabled)
                }

                if let url = page.canonicalURL {
                    Button { openURL(url) } label: {
                        HStack {
                            Label("英文原文", systemImage: "safari")
                            Spacer()
                            Image(systemName: "arrow.up.right").accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(12)
                        .foregroundStyle(KnowledgePagePalette.accent)
                        .knowledgeCard(cornerRadius: 12)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 650, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 17)
            .frame(maxWidth: .infinity)
            .measureReadingSheetContent(when: true, additionalHeight: 55)
        }
        .accessibilityIdentifier("person-article-scroll")
    }

    private func articlePager(url: URL?) -> some View {
        HStack(spacing: 5) {
            Button { changeArticle(by: -1) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .accessibilityLabel("上一篇")
            .disabled(!canGoBack)
            .accessibilityIdentifier("person-article-previous")
            Text("\(currentIndex + 1) / \(articles.count)")
                .font(.footnote.monospacedDigit())
                .accessibilityLabel("第 \(currentIndex + 1) 篇，共 \(articles.count) 篇")
            Button { changeArticle(by: 1) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }
            .accessibilityLabel("下一篇")
            .disabled(!canAdvance)
            .accessibilityIdentifier("person-article-next")
            Spacer(minLength: 0)
            if let url {
                Menu {
                    ShareLink(item: url) { Label("分享文章", systemImage: "square.and.arrow.up") }
                    Button("查看文章原文", systemImage: "safari") { openURL(url) }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("文章操作")
            }
            DetailSheetCloseButton(action: { dismissModal?() }, accessibilityLabel: "关闭文章详情")
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(KnowledgePagePalette.surface)
        .overlay(alignment: .top) { Divider() }
    }

    private func changeArticle(by offset: Int) {
        let target = currentIndex + offset
        guard articles.indices.contains(target) else { return }
        currentIndex = target
    }

    private var pageGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .updating($horizontalOffset) { value, offset, _ in
                offset = articleStep(for: value.translation) == nil ? 0 : value.translation.width * 0.22
            }
            .onEnded { value in
                guard abs(value.translation.width) > 72, let step = articleStep(for: value.translation) else { return }
                withAnimation(.snappy(duration: 0.28)) {
                    changeArticle(by: step)
                }
            }
    }

    private func articleStep(for translation: CGSize) -> Int? {
        guard abs(translation.width) > abs(translation.height) * 1.35 else { return nil }
        if translation.width < 0, canAdvance { return 1 }
        if translation.width > 0, canGoBack { return -1 }
        return nil
    }

    private var canAdvance: Bool { currentIndex < articles.count - 1 }
    private var canGoBack: Bool { currentIndex > 0 }

    private func load(_ request: ArticleRequest) async {
        guard !Task.isCancelled else { return }
        if failure != nil { failure = nil }
        if let index = recentPages.firstIndex(where: { $0.summary == request.summary }),
           Date.now.timeIntervalSince(recentPages[index].checkedAt) < 300 {
            if index != 0 {
                let visited = recentPages.remove(at: index)
                recentPages.insert(visited, at: 0)
            }
            return
        }
        do {
            let page = try await ReadingPage.load(for: request.summary)
            try Task.checkCancellation()
            recentPages.removeAll { $0.summary.id == request.summary.id }
            recentPages.insert(page, at: 0)
            if recentPages.count > 5 { recentPages.removeLast() }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            failure = (request, NetworkErrorPresentation.message(for: error))
        }
    }
}

private struct PersonPostTimelineRow: View {
    let post: Post
    let onOpen: () -> Void
    @State private var isExpanded = false

    private var displayContent: String {
        post.isBilibili ? post.bilibiliListContent : post.displayContent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text([post.formattedTime, post.sourceName].compactMap { $0 }.joined(separator: " · "))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(KnowledgePagePalette.accent)
            if let attribution = post.xRepostAttributionText {
                Label(attribution, systemImage: "arrow.2.squarepath")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Button(action: onOpen) {
                Text(displayContent)
                    .font(.body)
                    .lineSpacing(4)
                    .lineLimit(isExpanded ? nil : 7)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if shouldOfferExpansion {
                Button(isExpanded ? "收起" : "展开全文") { isExpanded.toggle() }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
            }

            if let reply = post.meta?.replyContext,
               let replyText = reply.displayText {
                XReplyContextCard(reply: reply, text: replyText)
            } else if let handle = replyHandle {
                Label("回复 \(handle)", systemImage: "arrowshape.turn.up.left")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if post.previewURL != nil || !post.videoURLs.isEmpty || post.xQuotedPost != nil {
                XFeedMediaView(post: post, onOpenQuote: onOpen)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if let link = post.externalURL {
                Link(destination: link) {
                    Label(link.host() ?? "打开链接", systemImage: "link")
                        .font(.subheadline)
                        .foregroundStyle(.blue)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                }
            }

        }
        .padding(14)
        .knowledgeCard(cornerRadius: 15)
    }

    private var shouldOfferExpansion: Bool {
        displayContent.count > 280 || displayContent.filter(\.isNewline).count > 4
    }

    private var replyHandle: String? {
        guard let value = post.meta?.inReplyToScreenName?
            .trimmingCharacters(in: CharacterSet(charactersIn: "@")),
              !value.isEmpty else { return nil }
        return "@\(value)"
    }
}

struct XReplyContextCard: View {
    let reply: XReplyContext
    let text: String
    var isDetail = false
    var isTimeline = false
    var showsTranslationOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("回复 \(reply.handle ?? "这条动态")", systemImage: "arrowshape.turn.up.left")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 9) {
                if let avatar = reply.avatarURL.flatMap(MediaURL.image) {
                    AvatarView(url: avatar, name: reply.authorName ?? reply.handle ?? "回复", size: 28)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        if let name = reply.authorName, !name.isEmpty {
                            Text(name).font(.system(size: isDetail ? 15 : 13, weight: .semibold))
                        }
                        if let handle = reply.handle {
                            Text(handle).font(.system(size: isDetail ? 14 : 12)).foregroundStyle(.secondary)
                        }
                    }
                    if !isDetail && !isTimeline {
                        replyText
                    }
                }
            }
            if isTimeline {
                LocalTranslatedText(original: reply.text ?? text, serverChinese: reply.textZH, field: .reply)
                    .font(.system(size: 15))
                    .lineSpacing(2)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if showsTranslationOnly {
                FeedReaderTranslationText(
                    original: reply.text, chinese: reply.textZH, field: .reply, isActive: true,
                    xTweetID: reply.id
                )
                .font(.system(size: 16))
                .lineSpacing(3)
                .textSelection(.enabled)
            } else if isDetail {
                XDetailContextText(text: text)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .background((isDetail || isTimeline) ? Color(uiColor: .systemBackground) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        }
    }
    private var replyText: some View {
        Text(text)
            .font(isDetail ? .body : .system(size: 14))
            .lineSpacing(isDetail ? 5 : 3)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PersonProfileView: View {
    let person: SpecialPerson
    let openWikipedia: (WikipediaEntity) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !person.summary.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label(person.topic == .history ? "生平概要" : "人物简介", systemImage: "person.text.rectangle")
                        .font(.headline)
                        .foregroundStyle(KnowledgePagePalette.accent)
                    Text(person.summary)
                        .font(.body)
                        .lineSpacing(6)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(KnowledgePagePalette.accent.opacity(0.08), in: .rect(cornerRadius: 15))
                .padding(.horizontal, 20)
                .padding(.top, 14)
            }

            if !person.roles.isEmpty {
                profileSection(person.topic == .history ? "主要职务" : "当前身份") {
                VStack(spacing: 0) {
                    ForEach(Array(person.roles.enumerated()), id: \.offset) { index, role in
                        HStack {
                            Text(role.organization)
                            Spacer()
                            Text(role.title).foregroundStyle(.secondary)
                        }
                        .font(.system(size: 15))
                        .padding(.vertical, 10)
                        if index < person.roles.count - 1 { Divider() }
                    }
                }
            }

            }

            if !person.displayFocusTags.isEmpty {
                profileSection(person.topic == .history ? "历史主题" : "关注领域") {
                    ScrollView(.horizontal) {
                        HStack(spacing: 7) {
                            ForEach(person.displayFocusTags, id: \.self) { tag in
                                Text(tag)
                                    .font(.footnote.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(KnowledgePagePalette.accent.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }

            if !person.socialAccounts.isEmpty {
                profileSection("社交媒体") {
                    VStack(spacing: 0) {
                        ForEach(Array(person.socialAccounts.enumerated()), id: \.element.id) { index, account in
                            socialAccountDestination(account)
                            if index < person.socialAccounts.count - 1 { Divider() }
                        }
                    }
                }
            }

            if !person.milestones.isEmpty {
                profileSection(person.topic == .history ? "生平时间线" : "重要经历") {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(presentedMilestones.enumerated()), id: \.offset) { _, milestone in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(milestone.year)
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(KnowledgePagePalette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                                    .background(KnowledgePagePalette.accent.opacity(0.09), in: .rect(cornerRadius: 6))
                                Text(milestone.title)
                                    .font(.subheadline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }

            if !person.relatedPeople.isEmpty {
                profileSection("相关人物") {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(person.relatedPeople) { related in
                                VStack(spacing: 6) {
                                    AvatarView(
                                        url: related.avatarURL(baseURL: ServerConfiguration.currentURL),
                                        name: related.name,
                                        size: 46,
                                        assetName: related.avatarAssetName
                                    )
                                    Text(related.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Text(related.relationship)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(width: 88)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }

            if let updatedAt = person.profileUpdatedAt {
                Text("资料更新于 \(updatedAt)")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
            }
        }
    }

    @ViewBuilder
    private func socialAccountDestination(_ account: PersonSocialAccount) -> some View {
        if let entity = PersonWikipediaPresentation.entity(for: person, account: account) {
            Button {
                openWikipedia(entity)
            } label: {
                socialAccountRow(account, opensInApp: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("在应用内查看\(account.displayHandle)的维基百科词条")
        } else if let url = account.profileURL {
            Link(destination: url) {
                socialAccountRow(account, opensInApp: false)
            }
            .accessibilityLabel("在\(account.platform)中打开\(account.displayHandle)")
        }
    }

    private func socialAccountRow(
        _ account: PersonSocialAccount,
        opensInApp: Bool
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: socialIcon(for: account.platform))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(account.platform)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                Text(account.displayHandle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: opensInApp ? "chevron.right" : "arrow.up.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private var presentedMilestones: [PersonMilestone] {
        guard person.topic == .history else { return person.milestones }
        return person.milestones.sorted {
            (Int($0.year) ?? .max) < (Int($1.year) ?? .max)
        }
    }

    private func socialIcon(for platform: String) -> String {
        switch platform.lowercased() {
        case "微博": "message.fill"
        case "哔哩哔哩", "bilibili": "play.rectangle.fill"
        case "x": "at"
        default: "link"
        }
    }

    private func profileSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            KnowledgeSectionHeading(title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .knowledgeCard()
        .padding(.horizontal, 20)
        .padding(.top, 10)
    }
}

private extension Post {
    var isRecentDiscussion: Bool {
        guard let formattedTime else { return false }
        return formattedTime == "刚刚" || formattedTime.contains("分钟前") || formattedTime.contains("小时前")
    }
}
