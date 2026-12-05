import SwiftUI
import WebKit
import QuartzCore

private enum FlashFilter: String, CaseIterable, Identifiable {
    case important, tech, equity, commodity, company, geopolitical, other

    var id: Self { self }
    var title: String {
        return switch self {
        case .important: "重要"
        case .tech: "AI科技"
        case .equity: "股票"
        case .commodity: "商品"
        case .company: "公司"
        case .geopolitical: "国际"
        case .other: "综合"
        }
    }

    var serverCategory: String? {
        return switch self {
        case .important: nil
        default: rawValue
        }
    }

    func matches(_ post: Post) -> Bool {
        switch self {
        case .important: post.tagNames.contains("重要")
        default: true
        }
    }
}

private enum WeiboSection: String, CaseIterable, Identifiable {
    case hot
    case following

    var id: Self { self }
    var title: String { self == .hot ? "热搜" : "关注" }
}

private enum YouTubePersonFilter: String, CaseIterable, Identifiable {
    case all = ""
    case wangZhian = "王志安"
    case chaiJing = "柴静"
    case xiaodao = "小岛大浪吹"

    var id: Self { self }
    var title: String { self == .all ? "全部用户" : rawValue }
    var feedID: Int? {
        switch self {
        case .all: nil
        case .wangZhian: 167
        case .chaiJing: 1391
        case .xiaodao: 7911
        }
    }
    var person: String? { self == .all ? nil : rawValue }
    var avatarURL: URL? {
        guard let feedID else { return nil }
        return URL(string: "/api/ios/v1/rss/feeds/\(feedID)/avatar", relativeTo: ServerConfiguration.currentURL)?.absoluteURL
    }
}

private struct XPlatformLogoShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        let originX = rect.midX - 12 * scale
        let originY = rect.midY - 12 * scale
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: originX + x * scale, y: originY + y * scale)
        }

        var path = Path()
        path.move(to: point(18.244, 2.25))
        path.addLine(to: point(21.552, 2.25))
        path.addLine(to: point(14.325, 10.51))
        path.addLine(to: point(22.827, 21.75))
        path.addLine(to: point(16.17, 21.75))
        path.addLine(to: point(10.956, 14.933))
        path.addLine(to: point(4.99, 21.75))
        path.addLine(to: point(1.68, 21.75))
        path.addLine(to: point(9.41, 12.915))
        path.addLine(to: point(1.254, 2.25))
        path.addLine(to: point(8.08, 2.25))
        path.addLine(to: point(12.793, 8.481))
        path.closeSubpath()

        path.move(to: point(17.083, 19.77))
        path.addLine(to: point(18.916, 19.77))
        path.addLine(to: point(7.084, 4.126))
        path.addLine(to: point(5.117, 4.126))
        path.closeSubpath()
        return path
    }
}

enum FeedChromeLayout {
    static let headerHeight: CGFloat = 0
    static let sourceSelectorSpacing: CGFloat = 12

    static func headerReservationHeight(isHidden: Bool) -> CGFloat {
        isHidden ? 0 : headerHeight
    }

    static func sourceSelectorBottomPadding(rootBottomChromeHeight: CGFloat) -> CGFloat {
        max(0, rootBottomChromeHeight) + sourceSelectorSpacing
    }
}

enum FeedPaginationLayout {
    static func taskPostID(
        visibleTailID: Int,
        rawTailID: Int?,
        usesFilteredPagination: Bool
    ) -> Int {
        usesFilteredPagination ? rawTailID ?? visibleTailID : visibleTailID
    }
}

enum FeedEntitySelectorPositionPolicy {
    static let allAccountsID = "feed-entity:all"

    static func targetID(selectedID: String?, visibleChoiceIDs: [String]) -> String {
        guard let selectedID, visibleChoiceIDs.contains(selectedID) else { return allAccountsID }
        return selectedID
    }
}

private extension Array where Element == Post {
    // The feed keeps page views mounted. Resolve rows on demand, keeping the
    // first post's identity when YouTube lays out two cards in a row.
    func indexedRows(columns: Int = 1) -> LazyMapCollection<Range<Int>, (index: Int, post: Post)> {
        let rowCount = isEmpty ? 0 : (count - 1) / columns + 1
        return (0..<rowCount).lazy.map { row in
            let index = row * columns
            return (index, self[index])
        }
    }
}

private struct WeChatAccount: Identifiable {
    let id: Int
    let name: String
}

private struct FeedEntityChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String?
    let avatarURL: URL?
    let feedID: Int?
}

struct NewsFeedView: View {
    private enum XSelector {
        case company, topic
    }

    private struct XTopicRefreshKey: Equatable {
        let author: String?
        let newestPost: Int?
    }

    private struct XTimelineIdentity: Hashable {
        let author: String?
        let topic: Int?
    }

    @StateObject private var model: NewsFeedViewModel
    @StateObject private var weiboFollowingModel = WeiboFollowingFeedModel()
    @State private var searchedXAuthor: XAuthorDestination?
    @State private var companyNewsDestination: CompanyNewsCompany?
    @State private var companyCatalog: [CompanyNewsCompany]?
    @State private var companyCatalogError: String?
    @State private var companyCatalogRetry = 0
    @State private var selectedPost: Post?
    @State private var truthWebsiteURL: URL?
    @State private var feedGallery: ImageGallerySelection?
    @State private var isFeedChromeHidden = false
    @State private var feedsAwayFromTop: Set<FeedSource> = []
    @State private var xTimelineScrollTarget: Int?
    @State private var sourceChromeStates: [FeedSource: Bool] = [:]
    @StateObject private var scrollPositionStore = FeedScrollPositionStore()
    @State private var hasLoadedFeedOnce = false
    @State private var flashFilter: FlashFilter = .important
    @State private var expandedFlashIDs: Set<Int> = []
    @State private var weiboSection: WeiboSection = .hot
    @State private var isSourceSelectorExpanded = false
    @State private var isYouTubePersonSelectorExpanded = false
    @State private var isFeedEntitySelectorExpanded = false
    @State private var xSelector: XSelector?
    @State private var xTopics = XFeedTopicStore()
    @State private var xExpandedTopicGroups: Set<Int> = []
    @State private var xAllPostsReturnAnchor: Int?
    @State private var feedEntitySearch = ""
    @FocusState private var feedEntitySearchIsFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.rootTabIsActive) private var rootTabIsActive
    @Environment(\.isInAppBrowserPresented) private var isInAppBrowserPresented
    @Environment(\.rootBottomChromeHeight) private var rootBottomChromeHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let opensZhihuDetailPreview = ProcessInfo.processInfo.arguments.contains("--zhihu-detail-preview")
    private let opensYouTubeDetailPreview = ProcessInfo.processInfo.arguments.contains("--youtube-detail-preview")
    private let opensBilibiliDetailPreview = ProcessInfo.processInfo.arguments.contains("--bilibili-detail-preview")
    private let opensWeChatDetailPreview = ProcessInfo.processInfo.arguments.contains("--wechat-detail-preview")

    @MainActor
    init(model: NewsFeedViewModel? = nil) {
        _model = StateObject(wrappedValue: model ?? NewsFeedViewModel())
        WeiboSessionCookieStore.importFromEnvironmentIfPresent()
    }

    var body: some View {
        let controlsBottom = FeedChromeLayout.sourceSelectorBottomPadding(rootBottomChromeHeight: rootBottomChromeHeight)
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                content

                if isSourceSelectorExpanded || isYouTubePersonSelectorExpanded
                    || isFeedEntitySelectorExpanded || xSelector != nil {
                    Color.black.opacity(0.045)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { closeSelectors() }
                        .gesture(
                            DragGesture(minimumDistance: 4)
                                .onChanged { _ in closeSelectors() }
                        )
                        .transition(.opacity)
                }

                HStack(alignment: .bottom, spacing: 8) {
                    if !isSourceSelectorExpanded {
                        if model.source == .x {
                            xCompanySelector
                            xTopicSelector
                        }
                        if model.source == .youtube {
                            youtubePersonSelector
                                .transition(userSelectorTransition)
                        } else if supportsFeedEntitySelector {
                            feedEntitySelector
                                .transition(userSelectorTransition)
                        }
                    }
                    sourceSelector
                }
                .padding(.trailing, 8)
                .padding(.bottom, controlsBottom)

                if let xSelector, model.source == .x {
                    Group {
                        switch xSelector {
                        case .company:
                            CompanyNewsPicker(
                                companies: companyCatalog,
                                error: companyCatalogError,
                                select: selectCompany,
                                retry: retryCompanyCatalog
                            )
                            .padding(.trailing, 126)
                        case .topic:
                            xTopicMenu.padding(.trailing, 8)
                        }
                    }
                    .padding(.bottom, controlsBottom + 52)
                    .transition(.scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $companyNewsDestination) { company in
                CompanyNewsView(company: company, companies: companyCatalog ?? [])
                    .id(company.id)
            }
            .navigationDestination(item: $truthWebsiteURL) { url in
                EmbeddedWebPage(url: url, source: .truth)
            }
        }
        .appFullScreenCover(item: $searchedXAuthor) { author in
            NavigationStack {
                XAuthorPostsView(author: author) { searchedXAuthor = nil }
            }
        }
        .appSheet(item: $selectedPost) { post in
            FeedPostSheetContent(post: post, model: model, onClose: { selectedPost = nil })
                .readingSheetPresentation()
        }
        .imageGallery(item: $feedGallery)
        .onChange(of: rootTabIsActive, initial: true) { _, isActive in
            if isActive && scenePhase == .active {
                model.startRealtime()
            } else {
                model.stopRealtime()
                if !isActive { closeSelectors() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if rootTabIsActive, phase == .active {
                model.startRealtime()
                if hasLoadedFeedOnce, !model.isLoading {
                    if model.source == .x, !model.posts.isEmpty {
                        Task { await model.checkForXTimelineUpdates() }
                    } else {
                        Task { await model.refresh() }
                    }
                }
            } else {
                model.setXTimelineScrolling(false)
                model.stopRealtime()
            }
        }
        .onChange(of: selectedPost, initial: true) { _, post in
            if post == nil {
                isFeedChromeHidden = false
            }
        }
        .onChange(of: automaticUpdateSource, initial: true) { _, source in
            if source == model.source { acceptUpdatesAtTop() }
        }
        .onChange(of: isFeedEntitySelectorExpanded) { _, expanded in
            if !expanded { feedEntitySearchIsFocused = false }
        }
        .onChange(of: model.selectedXUserID) { _, _ in
            xTopics.select(nil)
            xAllPostsReturnAnchor = nil
            xExpandedTopicGroups = []
        }
        .task(id: rootTabIsActive && model.source == .x ? companyCatalogRetry : nil, priority: .utility) {
            guard rootTabIsActive, model.source == .x else { return }
            await loadCompanyCatalog()
        }
        .task(id: xTopicRefreshKey, priority: .utility) {
            guard let request = xTopicRefreshKey else { return }
            await refreshXTopics(author: request.author)
            guard !Task.isCancelled, let topic = visibleXTopic,
                  xTopics.groups != nil || xTopics.postsError != nil else { return }
            await loadXTopicPosts(topic.id, author: request.author)
        }
        .task(id: xTopicSelectionKey, priority: .userInitiated) {
            guard let request = xTopicSelectionKey, let topicID = request.topic else { return }
            await loadXTopicPosts(topicID, author: request.author)
        }
        .task(id: rootTabIsActive && model.source == .xueqiu) {
            guard rootTabIsActive, model.source == .xueqiu else { return }
            await model.loadXueqiuDirectory()
        }
        .task(id: rootTabIsActive && scenePhase == .active ? model.source : nil, priority: .utility) {
            guard rootTabIsActive, scenePhase == .active else { return }
            await model.prepareAdjacentSources()
        }
        .task(id: rootTabIsActive ? model.source : nil) {
            guard rootTabIsActive else { return }
            if hasLoadedFeedOnce, model.source == .x, model.hasLoadedFirstPage(for: .x), !model.posts.isEmpty {
                // A quick return can join this check. The model rejects responses for an old feed.
                await Task { await model.checkForXTimelineUpdates() }.value
            } else {
                await model.loadInitial()
            }
            guard !Task.isCancelled else { return }
            hasLoadedFeedOnce = true
            #if DEBUG
            if opensZhihuDetailPreview,
               selectedPost == nil,
               let first = model.posts.first(where: { $0.sourceName == "知乎" }) {
                selectedPost = first
            } else if opensWeChatDetailPreview,
                      selectedPost == nil,
                      let first = model.posts.first(where: { post in
                          guard let source = post.source,
                                source.hasPrefix("rss:"),
                                let feedID = Int(source.dropFirst(4)) else { return false }
                          return APIClient.weChatFeedIDs.contains(feedID)
                      }) {
                selectedPost = first
            } else if opensYouTubeDetailPreview,
                      selectedPost == nil,
                      let first = model.posts.first(where: \.isYouTube) {
                if ProcessInfo.processInfo.arguments.contains("--youtube-prewarm-preview") {
                    try? await Task.sleep(for: .seconds(10))
                }
                selectedPost = first
            } else if opensBilibiliDetailPreview,
                      selectedPost == nil,
                      let first = model.posts.first(where: \.isBilibili) {
                selectedPost = first
            }
            #endif
        }
    }

    private var visibleXTopic: XFeedTopic? {
        xTopics.matches(author: model.selectedXUserID) ? xTopics.selectedTopic : nil
    }

    private var xTopicRefreshKey: XTopicRefreshKey? {
        guard rootTabIsActive, scenePhase == .active, model.source == .x else { return nil }
        return XTopicRefreshKey(
            author: model.selectedXUserID,
            newestPost: model.pendingRealtimePosts.first?.id ?? model.posts.first?.id
        )
    }

    private var xTopicSelectionKey: XTimelineIdentity? {
        guard let scope = xTopicRefreshKey, let topic = visibleXTopic else { return nil }
        return XTimelineIdentity(author: scope.author, topic: topic.id)
    }

    private func refreshXTopics(author: String?) async {
        guard model.source == .x, model.selectedXUserID == author else { return }
        await xTopics.refresh(author: author) {
            try await model.fetchXTopics(userID: author)
        }
    }

    private func loadXTopicPosts(_ topicID: Int, author: String?) async {
        guard model.source == .x, model.selectedXUserID == author else { return }
        await xTopics.loadPosts(author: author, topicID: topicID) {
            try await model.fetchXTopicPosts(topicID: topicID, userID: author)
        }
    }

    private var xCompanySelector: some View {
        Button {
            toggleXSelector(.company)
        } label: {
            xSelectorPill("公司", icon: "building.2", isActive: xSelector == .company)
        }
        .buttonStyle(.plain)
        .accessibilityValue(xSelector == .company ? "已展开" : "已收起")
        .accessibilityIdentifier("feed-x-company-selector")
    }

    private var xTopicSelector: some View {
        let activeTopic = visibleXTopic
        return Menu {
            Section("选择公司") {
                if let companyCatalog, !companyCatalog.isEmpty {
                    ForEach(companyCatalog) { company in
                        Button {
                            selectCompany(company)
                        } label: {
                            Label {
                                Text(company.name)
                            } icon: {
                                CompanyNewsLogo(company: company, size: 20)
                            }
                        }
                    }
                } else if let companyCatalogError {
                    Button(companyCatalogError + "，点按重试", action: retryCompanyCatalog)
                } else {
                    Text(companyCatalog == nil ? "正在读取公司" : "暂无公司")
                }
            }
        } label: {
            xSelectorPill("话题", icon: "square.3.layers.3d", isActive: activeTopic != nil || xSelector == .topic)
        } primaryAction: {
            toggleXSelector(.topic)
        }
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityValue(activeTopic?.title ?? "全部帖子")
        .accessibilityHint("轻点查看话题，长按选择公司")
        .accessibilityIdentifier("feed-x-topic-selector")
    }

    private func toggleXSelector(_ selector: XSelector) {
        let willOpen = xSelector != selector
        closeSelectors()
        if willOpen {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.20)) {
                xSelector = selector
            }
        }
    }

    private func xSelectorPill(_ title: String, icon: String, isActive: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(isActive ? InvestmentDesign.accent : Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(Color(uiColor: .systemBackground), in: Capsule())
            .overlay {
                if isActive {
                    Capsule().fill(InvestmentDesign.accent.opacity(0.10)).allowsHitTesting(false)
                }
                Capsule().strokeBorder(InvestmentDesign.divider.opacity(0.9), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
            .contentShape(Capsule())
    }

    private func selectCompany(_ company: CompanyNewsCompany) {
        closeSelectors()
        companyNewsDestination = company
    }

    private func retryCompanyCatalog() {
        companyCatalogError = nil
        companyCatalogRetry += 1
    }

    private func loadCompanyCatalog() async {
        let service = CompanyNewsService()
        if companyCatalog == nil, let saved = await service.savedCompanies(), !Task.isCancelled {
            companyCatalog = saved
        }
        do {
            let catalog = try await service.fetchCompanies()
            guard !Task.isCancelled else { return }
            companyCatalog = catalog
            companyCatalogError = nil
        } catch {
            guard !Task.isCancelled else { return }
            companyCatalogError = "公司读取失败"
        }
    }

    private var xTopicMenu: some View {
        let author = model.selectedXUserID
        let current = xTopics.matches(author: author)
        return XFeedTopicMenu(
            topics: current ? xTopics.topics : [],
            selection: visibleXTopic?.id,
            isReady: current && xTopics.isReady,
            error: current ? xTopics.error : nil,
            select: selectXTopic,
            retry: { Task { await refreshXTopics(author: author) } }
        )
        .task { await refreshXTopics(author: author) }
    }

    private func selectXTopic(_ topic: XFeedTopic?) {
        closeSelectors()
        let previous = visibleXTopic?.id
        guard previous != topic?.id else { return }
        if previous == nil {
            xAllPostsReturnAnchor = feedsAwayFromTop.contains(.x) ? scrollPositionStore.currentAnchor(for: .x) : nil
        }
        model.setXTimelineScrolling(false)
        xExpandedTopicGroups = []
        xTopics.select(topic)
    }

    private var sourceSelector: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if isSourceSelectorExpanded {
                sourceMenu
                    .transition(.scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.smooth(duration: 0.22)) {
                    isYouTubePersonSelectorExpanded = false
                    isFeedEntitySelectorExpanded = false
                    xSelector = nil
                    feedEntitySearch = ""
                    isSourceSelectorExpanded.toggle()
                }
            } label: {
                VStack(spacing: 0) {
                    sourceIcon(model.source)
                        .frame(width: 24, height: 24)
                        .scaleEffect(isSourceSelectorExpanded ? 0.90 : 1)

                    if isSourceSelectorExpanded {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(height: 8)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
                    .frame(width: 44, height: 44)
                    .background(Color(uiColor: .systemBackground), in: Circle())
                    .overlay(Circle().stroke(InvestmentDesign.divider.opacity(0.9), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择观点来源，当前\(model.source.title)")
            .accessibilityValue(isSourceSelectorExpanded ? "已展开" : "已收起")
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: isSourceSelectorExpanded)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.source)
    }

    private var sourceMenu: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(FeedSource.allCases) { source in
                        sourceOption(source)
                            .id(source)
                    }
                }
                .padding(4)
            }
            .task {
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(model.source, anchor: .center)
            }
        }
        .frame(width: 176)
        .frame(maxHeight: 344)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(InvestmentDesign.divider.opacity(0.8), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
    }

    private var userSelectorTransition: AnyTransition {
        .move(edge: .trailing)
            .combined(with: .scale(scale: 0.86, anchor: .trailing))
            .combined(with: .opacity)
    }

    private var youtubePersonSelector: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.smooth(duration: 0.22)) {
                isSourceSelectorExpanded = false
                isFeedEntitySelectorExpanded = false
                feedEntitySearch = ""
                isYouTubePersonSelectorExpanded.toggle()
            }
        } label: {
            youtubePersonAvatar(currentYouTubePersonFilter, size: 38)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .overlay {
                    Circle().stroke(
                        model.selectedYouTubePerson == nil
                            ? InvestmentDesign.divider.opacity(0.9)
                            : InvestmentDesign.accent.opacity(0.65),
                        lineWidth: model.selectedYouTubePerson == nil ? 0.5 : 1.5
                    )
                }
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("选择 YouTube 用户，当前\(currentYouTubePersonFilter.title)")
        .accessibilityValue(isYouTubePersonSelectorExpanded ? "已展开" : "已收起")
        .overlay(alignment: .bottomTrailing) {
            if isYouTubePersonSelectorExpanded {
                youtubePersonMenu
                    .offset(y: -52)
                .transition(.scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: isYouTubePersonSelectorExpanded)
    }

    private var youtubePersonMenu: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("选择用户")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 7)
                .padding(.bottom, 1)

            ForEach(YouTubePersonFilter.allCases) { option in
                let isSelected = model.selectedYouTubePerson == option.person
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    isYouTubePersonSelectorExpanded = false
                    Task { await model.selectYouTubePerson(option.person) }
                } label: {
                    HStack(spacing: 11) {
                        youtubePersonAvatar(option, size: 36)
                        Text(option.title)
                            .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(InvestmentDesign.accent)
                        }
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .frame(width: 176, height: 49)
                    .background(
                        isSelected ? InvestmentDesign.accent.opacity(0.08) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(InvestmentDesign.divider.opacity(0.8), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.10), radius: 16, y: 7)
    }

    private var supportsFeedEntitySelector: Bool {
        switch model.source {
        case .x, .xueqiu, .wechat, .rss:
            true
        case .weibo:
            weiboSection == .following
        default:
            false
        }
    }

    private func xFeedEntityChoices(for users: ArraySlice<XFeedUser>) -> [FeedEntityChoice] {
        func normalizedHandle(_ handle: String) -> String {
            handle.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "@"))).lowercased()
        }
        var missing = Set(users.map { normalizedHandle($0.screenName) })
        var avatars: [String: URL] = [:]
        for post in model.posts(for: .x) {
            guard !missing.isEmpty else { break }
            guard let rawHandle = post.user?.userScreenName else { continue }
            let handle = normalizedHandle(rawHandle)
            if missing.contains(handle), let avatar = post.avatarURL {
                avatars[handle] = avatar
                missing.remove(handle)
            }
        }
        return users.map { user in
            FeedEntityChoice(
                id: "x:\(user.id)",
                name: user.name,
                subtitle: "@\(user.screenName.trimmingCharacters(in: CharacterSet(charactersIn: "@")))",
                avatarURL: avatars[normalizedHandle(user.screenName)] ?? user.avatarURL,
                feedID: nil
            )
        }
    }

    private var feedEntityChoices: [FeedEntityChoice] {
        if model.source == .x {
            return xFeedEntityChoices(for: model.xFeedUsers[...])
        }
        if model.source == .wechat {
            return weChatAccounts.map { account in
                FeedEntityChoice(
                    id: "rss:\(account.id)",
                    name: account.name,
                    subtitle: nil,
                    avatarURL: model.rssAvatarURLs[account.id],
                    feedID: account.id
                )
            }
        }
        if model.source == .rss || model.source == .xueqiu {
            let feeds = model.source == .rss ? model.rssFeeds : model.xueqiuFeeds
            return feeds.map(directoryChoice)
        }

        let posts: [Post]
        if model.source == .weibo {
            posts = weiboFollowingModel.directoryPosts
        } else {
            posts = model.posts(for: model.source)
        }
        var seen = Set<String>()
        return posts.compactMap { post in
            guard let id = feedEntityID(for: post, source: model.source), seen.insert(id).inserted else {
                return nil
            }
            let handle = post.user?.userScreenName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = handle.map {
                "@\($0.trimmingCharacters(in: CharacterSet(charactersIn: "@")))"
            }
            return FeedEntityChoice(
                id: id,
                name: post.authorName,
                subtitle: model.source == .x ? subtitle : nil,
                avatarURL: post.avatarURL,
                feedID: feedID(from: post.source)
            )
        }
    }

    private var selectedFeedEntityID: String? {
        if model.source == .wechat {
            return model.selectedWeChatFeedID.map { "rss:\($0)" }
        }
        if model.source == .rss {
            return model.selectedRSSFeedID.map { "rss:\($0)" }
        }
        if model.source == .weibo {
            return weiboFollowingModel.selectedFeedID.map { "rss:\($0)" }
        }
        if model.source == .x {
            return model.selectedXUserID.map { "x:\($0)" }
        }
        if model.source == .xueqiu {
            return model.selectedXueqiuFeedID.map { "rss:\($0)" }
        }
        return nil
    }

    private var feedEntitySelector: some View {
        let selectedID = selectedFeedEntityID
        let previewChoices = feedEntityPreviewChoices(selectedID: selectedID)
        let selectedChoice = previewChoices.first { $0.id == selectedID }
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.smooth(duration: 0.22)) {
                isSourceSelectorExpanded = false
                isYouTubePersonSelectorExpanded = false
                xSelector = nil
                isFeedEntitySelectorExpanded.toggle()
                if !isFeedEntitySelectorExpanded { feedEntitySearch = "" }
            }
        } label: {
            feedEntityAvatar(selectedChoice, previewChoices: previewChoices, size: 38)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .overlay {
                    Circle().stroke(
                        selectedID == nil
                            ? InvestmentDesign.divider.opacity(0.9)
                            : InvestmentDesign.accent.opacity(0.65),
                        lineWidth: selectedID == nil ? 0.5 : 1.5
                    )
                }
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("选择账号，当前\(selectedChoice?.name ?? "全部账号")")
        .accessibilityValue(isFeedEntitySelectorExpanded ? "已展开" : "已收起")
        .overlay(alignment: .bottomTrailing) {
            if isFeedEntitySelectorExpanded {
                feedEntityMenu
                    .offset(y: -52)
                    .transition(.scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: isFeedEntitySelectorExpanded)
    }

    private func directoryChoice(for feed: RSSFeedSource) -> FeedEntityChoice {
        let isRSSDirectory = model.source == .rss
        return FeedEntityChoice(
            id: "rss:\(feed.id)",
            name: isRSSDirectory ? feed.name : feed.xueqiuAuthorName,
            subtitle: nil,
            avatarURL: isRSSDirectory ? model.rssAvatarURLs[feed.id] : feed.preferredAvatarURL,
            feedID: feed.id
        )
    }

    private func feedEntityPreviewChoices(selectedID: String?) -> [FeedEntityChoice] {
        if model.source == .x {
            let users = model.xFeedUsers
            if let selectedID, let index = users.firstIndex(where: { "x:\($0.id)" == selectedID }) {
                return xFeedEntityChoices(for: users[index...index])
            }
            return xFeedEntityChoices(for: users.prefix(3))
        }
        if model.source == .rss || model.source == .xueqiu {
            let feeds = model.source == .rss ? model.rssFeeds : model.xueqiuFeeds
            let selection = model.source == .rss ? model.selectedRSSFeedID : model.selectedXueqiuFeedID
            if let selection, let feed = feeds.first(where: { $0.id == selection }) {
                return [directoryChoice(for: feed)]
            }
            return feeds.prefix(3).map(directoryChoice)
        }
        let choices = feedEntityChoices
        if let selectedID, let choice = choices.first(where: { $0.id == selectedID }) {
            return [choice]
        }
        return Array(choices.prefix(3))
    }

    private var feedEntityMenu: some View {
        let source = model.source
        let choices = feedEntityChoices
        let directoryError = model.directoryErrors[source]
        let query = feedEntitySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredChoices = query.isEmpty ? choices : choices.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || ($0.subtitle?.localizedCaseInsensitiveContains(query) ?? false)
        }
        let directHandle: String? = directXAuthorHandle.flatMap { handle in
            let inDirectory = filteredChoices.contains {
                $0.subtitle?.caseInsensitiveCompare("@\(handle)") == .orderedSame
            }
            return inDirectory ? nil : handle
        }
        let scrollTargetID = FeedEntitySelectorPositionPolicy.targetID(
            selectedID: selectedFeedEntityID,
            visibleChoiceIDs: filteredChoices.map(\.id)
        )
        let showsSearch = source == .x || choices.count > 8
        let visibleRows = min(filteredChoices.count + 1 + (directHandle == nil ? 0 : 1), 5)
        let height = min(344, 32 + (showsSearch ? 42 : 0) + CGFloat(visibleRows * 52) + 8 + (directoryError == nil ? 0 : 48))
        return VStack(spacing: 0) {
            HStack {
                Text("选择账号")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(choices.count)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)

            if showsSearch {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("搜索账号", text: $feedEntitySearch)
                        .focused($feedEntitySearchIsFocused)
                        .submitLabel(.search)
                        .onSubmit { feedEntitySearchIsFocused = false }
                        .font(.system(size: 13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 10)
                .frame(height: 38)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if let directoryError {
                            Button {
                                Task {
                                    switch source {
                                    case .x: await model.loadXFeedUsersIfNeeded()
                                    case .xueqiu: await model.loadXueqiuDirectory()
                                    case .rss, .wechat: await model.loadRSSFeedsIfNeeded(forceRefresh: true)
                                    default: break
                                    }
                                }
                            } label: {
                                Label("账号加载失败，点按重试", systemImage: "arrow.clockwise")
                                    .font(.caption)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(directoryError)
                        }
                        feedEntityMenuRow(nil, previewChoices: Array(choices.prefix(3)))
                            .id(FeedEntitySelectorPositionPolicy.allAccountsID)
                        if let handle = directHandle {
                            Button {
                                isFeedEntitySelectorExpanded = false
                                feedEntitySearch = ""
                                searchedXAuthor = XAuthorDestination(name: handle, screenName: handle, avatarURL: nil)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "person.crop.circle")
                                    Text("查看 @\(handle) 的帖子").lineLimit(2)
                                    Spacer(minLength: 0)
                                }
                                .font(.system(size: 13))
                                .padding(.horizontal, 10)
                                .frame(height: 49)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(filteredChoices) { choice in
                            feedEntityMenuRow(choice)
                                .id(choice.id)
                        }
                    }
                    .padding(4)
                }
                .scrollIndicators(choices.count > 6 ? .visible : .hidden)
                .scrollDismissesKeyboard(.interactively)
                .task(id: scrollTargetID) {
                    await Task.yield()
                    proxy.scrollTo(scrollTargetID, anchor: .center)
                }
            }
        }
        .frame(
            width: showsSearch ? 224 : 196,
            height: height
        )
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(InvestmentDesign.divider.opacity(0.8), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 18, y: 8)
    }

    private var directXAuthorHandle: String? {
        guard model.source == .x else { return nil }
        let value = feedEntitySearch.trimmingCharacters(in: CharacterSet(charactersIn: "@ \n\t"))
        guard value.range(of: #"^[A-Za-z0-9_]{1,15}$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    private func feedEntityMenuRow(_ choice: FeedEntityChoice?, previewChoices: [FeedEntityChoice] = []) -> some View {
        let isSelected = selectedFeedEntityID == choice?.id
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            selectFeedEntity(choice)
        } label: {
            HStack(spacing: 10) {
                feedEntityAvatar(choice, previewChoices: previewChoices, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice?.name ?? "全部账号")
                        .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                    if let subtitle = choice?.subtitle {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(InvestmentDesign.accent)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .frame(height: choice?.subtitle == nil ? 47 : 52)
            .background(
                isSelected ? InvestmentDesign.accent.opacity(0.08) : Color.clear,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice?.name ?? "全部账号")
        .accessibilityIdentifier(choice.map { "feed-account-choice-\($0.id)" } ?? "feed-account-all")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func feedEntityAvatar(_ choice: FeedEntityChoice?, previewChoices: [FeedEntityChoice], size: CGFloat) -> some View {
        if let choice {
            AvatarView(url: choice.avatarURL, name: choice.name, size: size)
                .clipShape(Circle())
        } else if previewChoices.isEmpty {
            Image(systemName: "person.2.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(Color(uiColor: .secondarySystemBackground), in: Circle())
        } else {
            ZStack {
                ForEach(Array(previewChoices.enumerated()), id: \.element.id) { index, choice in
                    AvatarView(url: choice.avatarURL, name: choice.name, size: size * 0.58)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1))
                        .offset(entityAvatarOffset(index: index, size: size))
                }
            }
            .frame(width: size, height: size)
            .background(Color(uiColor: .secondarySystemBackground), in: Circle())
        }
    }

    private func entityAvatarOffset(index: Int, size: CGFloat) -> CGSize {
        switch index {
        case 0: CGSize(width: -size * 0.18, height: -size * 0.14)
        case 1: CGSize(width: size * 0.18, height: -size * 0.14)
        default: CGSize(width: 0, height: size * 0.20)
        }
    }

    private func selectFeedEntity(_ choice: FeedEntityChoice?) {
        feedEntitySearchIsFocused = false
        withAnimation(.smooth(duration: 0.20)) {
            isFeedEntitySelectorExpanded = false
            feedEntitySearch = ""
            guard choice?.id != selectedFeedEntityID else { return }
            if model.source == .wechat {
                Task { await model.selectWeChatFeed(choice?.feedID) }
            } else if model.source == .rss {
                Task { await model.selectRSSFeed(choice?.feedID) }
            } else if model.source == .weibo {
                Task { await weiboFollowingModel.selectFeed(choice?.feedID) }
            } else if model.source == .x {
                let user = choice.flatMap { choice in
                    model.xFeedUsers.first { "x:\($0.id)" == choice.id }
                }
                Task {
                    guard model.source == .x, model.selectedXUserID != user?.id else { return }
                    let anchor = feedsAwayFromTop.contains(.x) ? scrollPositionStore.currentAnchor(for: .x) : nil
                    scrollPositionStore.resetRows(for: .x)
                    await model.selectXUser(user, leavingAnchor: anchor)
                }
            } else if model.source == .xueqiu {
                Task { await model.selectXueqiuFeed(choice?.feedID) }
            }
        }
    }

    private func feedEntityID(for post: Post, source: FeedSource) -> String? {
        if source == .x {
            guard let handle = post.user?.userScreenName?
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "@"))),
                  !handle.isEmpty else { return nil }
            return "x:\(handle.lowercased())"
        }
        guard let rawSource = post.source?.lowercased(), rawSource.hasPrefix("rss:") else { return nil }
        return rawSource
    }

    private var currentYouTubePersonFilter: YouTubePersonFilter {
        YouTubePersonFilter.allCases.first { $0.person == model.selectedYouTubePerson } ?? .all
    }

    @ViewBuilder
    private func youtubePersonAvatar(_ option: YouTubePersonFilter, size: CGFloat) -> some View {
        if option == .all {
            ZStack {
                youtubeRemoteAvatar(.wangZhian, size: size * 0.58)
                    .offset(x: -size * 0.18, y: -size * 0.14)
                youtubeRemoteAvatar(.chaiJing, size: size * 0.58)
                    .offset(x: size * 0.18, y: -size * 0.14)
                youtubeRemoteAvatar(.xiaodao, size: size * 0.58)
                    .offset(y: size * 0.20)
            }
            .frame(width: size, height: size)
            .background(Color(uiColor: .secondarySystemBackground), in: Circle())
        } else {
            youtubeRemoteAvatar(option, size: size)
        }
    }

    private func youtubeRemoteAvatar(_ option: YouTubePersonFilter, size: CGFloat) -> some View {
        AvatarView(url: option.avatarURL, name: option.title, size: size, placeholderSymbol: "person.fill")
            .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: max(1, size * 0.045)))
    }

    private func sourceOption(_ source: FeedSource) -> some View {
        let isSelected = model.source == source
        return Button {
            if isSelected {
                closeSourceSelector()
            } else {
                selectSourceFromTap(source)
            }
        } label: {
            HStack(spacing: 10) {
                sourceIcon(source)
                    .frame(width: 30, height: 30)

                Text(source.title)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                if source == .bilibili {
                    Text("6")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(Color.red, in: Circle())
                        .accessibilityHidden(true)
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(InvestmentDesign.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(
                isSelected ? InvestmentDesign.accent.opacity(0.08) : Color.clear,
                in: RoundedRectangle(cornerRadius: 12)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(source.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func closeSourceSelector() {
        withAnimation(.smooth(duration: 0.20)) {
            isSourceSelectorExpanded = false
        }
    }

    private func closeSelectors() {
        guard isSourceSelectorExpanded || isYouTubePersonSelectorExpanded
                || isFeedEntitySelectorExpanded || xSelector != nil
                || !feedEntitySearch.isEmpty || feedEntitySearchIsFocused else { return }
        feedEntitySearchIsFocused = false
        withAnimation(.smooth(duration: 0.20)) {
            isSourceSelectorExpanded = false
            isYouTubePersonSelectorExpanded = false
            isFeedEntitySelectorExpanded = false
            xSelector = nil
            feedEntitySearch = ""
        }
    }

    @ViewBuilder private func sourceIcon(_ source: FeedSource) -> some View {
        if source == .newYorkTimes {
            Text("NYT")
                .font(.system(size: 10.5, weight: .black, design: .serif))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 22)
                .fixedSize(horizontal: true, vertical: false)
        } else if source == .wechat {
            Image("WeChatMark")
                .resizable()
                .renderingMode(.original)
                .scaledToFit()
                .frame(width: 23, height: 23)
        } else if source == .x {
            XPlatformLogoShape()
                .fill(.primary, style: FillStyle(eoFill: true))
                .frame(width: 22, height: 22)
        } else if source == .baidu {
            Image("BaiduMark")
                .resizable()
                .renderingMode(.original)
                .scaledToFit()
                .frame(width: 23, height: 23)
        } else if source == .xueqiu {
            Image("XueqiuMark")
                .resizable()
                .renderingMode(.original)
                .scaledToFit()
                .frame(width: model.source == .xueqiu ? 28 : 22, height: model.source == .xueqiu ? 28 : 22)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else if source == .truth {
            Image("TruthMark")
                .resizable()
                .renderingMode(.original)
                .scaledToFit()
                .frame(width: model.source == .truth ? 30 : 22, height: model.source == .truth ? 30 : 22)
                .clipShape(Circle())
        } else if source == .laozhong {
            Image("LaozhongMark")
                .resizable()
                .renderingMode(.original)
                .scaledToFill()
                .frame(width: model.source == .laozhong ? 30 : 22, height: model.source == .laozhong ? 30 : 22)
                .clipShape(Circle())
        } else if let asset = source.iconAsset {
            Image(asset).resizable().renderingMode(.template).scaledToFit()
                .foregroundStyle(source.iconColor).frame(width: 20, height: 20)
        } else {
            Image(systemName: source.systemIcon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(source.iconColor).frame(width: 20, height: 20)
        }
    }

    private var isFeedVisible: Bool {
        rootTabIsActive && selectedPost == nil && searchedXAuthor == nil
            && truthWebsiteURL == nil && companyNewsDestination == nil && feedGallery == nil && !isInAppBrowserPresented
    }

    private var content: some View {
        TabView(selection: Binding(
            get: { model.source },
            set: { selectSource($0) }
        )) {
            ForEach(FeedSource.allCases) { source in
                // Keep every page mounted. Replacing distant pages with empty views
                // changes the page controller's contents while an interactive swipe
                // is settling, which causes abrupt snapping and unreliable jumps when
                // the user selects a source that is more than one page away.
                sourcePage(source)
                    .environment(\.feedVideosAreVisible, isFeedVisible && model.source == source)
                    .environment(\.feedGallerySelection, $feedGallery)
                    .background(Color(uiColor: .systemBackground))
                    .tag(source)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func sourcePage(_ source: FeedSource) -> some View {
        if source == .weibo {
            weiboPage
        } else {
            let posts = model.posts(for: source)
            let hasSelectedFeed = (source == .rss && model.selectedRSSFeedID != nil)
                || (source == .wechat && model.selectedWeChatFeedID != nil)
            let xTopic = source == .x ? visibleXTopic : nil
            let showsFeedList = !posts.isEmpty || hasSelectedFeed || xTopic != nil
            VStack(spacing: 0) {
                if source == .flash { flashFeedHeader }
                ZStack {
                    Group {
                        if source == .x {
                            xTimelineList(posts, topic: xTopic)
                        } else if source == .truth {
                            GeometryReader { geometry in
                                virtualizedFeedList(
                                    source: source,
                                    posts: posts,
                                    truthWidth: min(640, max(1, geometry.size.width - 40))
                                )
                            }
                        } else {
                            feedList(for: source, posts: posts)
                        }
                    }
                    .opacity(showsFeedList ? 1 : 0)
                    .allowsHitTesting(showsFeedList)

                    if !showsFeedList {
                        feedStatus(for: source)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: "\(rootTabIsActive)-\(source.rawValue)") {
                if rootTabIsActive, source == .x {
                    await model.loadXFeedUsersIfNeeded()
                }
                if rootTabIsActive, source == .rss || source == .wechat {
                    await model.loadRSSFeedsIfNeeded(forceRefresh: source == .wechat)
                }
            }
        }
    }

    private var weiboPage: some View {
        VStack(spacing: 0) {
            Color.clear.frame(
                height: FeedChromeLayout.headerReservationHeight(isHidden: isFeedChromeHidden)
            )
            if weiboSection == .hot {
                let posts = model.posts(for: .weibo)
                ZStack {
                    feedList(for: .weibo, posts: posts, topInset: 0)
                        .opacity(posts.isEmpty ? 0 : 1)
                        .allowsHitTesting(!posts.isEmpty)
                    if posts.isEmpty { feedStatus(for: .weibo, topInset: 0) }
                }
            } else {
                weiboFollowingFeed
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider().opacity(0.5)
                weiboSectionSelector
            }
            .padding(.bottom, FeedChromeLayout.sourceSelectorBottomPadding(
                rootBottomChromeHeight: rootBottomChromeHeight
            ))
            .background(Color(uiColor: .systemBackground))
        }
        .task(id: rootTabIsActive) {
            if rootTabIsActive, weiboSection == .following {
                await weiboFollowingModel.loadInitial()
            }
        }
        .onChange(of: weiboSection) { _, section in
            guard section == .following else { return }
            Task { await weiboFollowingModel.loadInitial() }
        }
    }

    private var weiboSectionSelector: some View {
        HStack(spacing: 16) {
            ForEach(WeiboSection.allCases) { section in
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        weiboSection = section
                        isFeedEntitySelectorExpanded = false
                        feedEntitySearch = ""
                    }
                } label: {
                    VStack(spacing: 6) {
                        Text(section.title)
                            .font(.system(size: 15, weight: weiboSection == section ? .semibold : .regular))
                            .foregroundStyle(weiboSection == section ? Color.primary : Color.secondary)

                        Capsule()
                            .fill(weiboSection == section ? InvestmentDesign.accent : .clear)
                            .frame(width: 16, height: 2)
                    }
                    .frame(minWidth: 52, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(weiboSection == section ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sensoryFeedback(.selection, trigger: weiboSection)
    }

    private var weiboFollowingFeed: some View {
        let followingPosts = weiboFollowingModel.posts
        return ZStack {
            if !followingPosts.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(followingPosts) { post in
                            WeiboFollowingRow(post: post)
                                .contentShape(Rectangle())
                                .onTapGesture { openPost(post) }
                                .task(id: rootTabIsActive) {
                                    guard rootTabIsActive, post.id == followingPosts.last?.id,
                                          weiboFollowingModel.errorMessage == nil else { return }
                                    await weiboFollowingModel.loadMoreIfNeeded(current: post)
                                }
                            Divider()
                                .overlay(Color.primary.opacity(0.04))
                                .padding(.leading, 56)
                        }
                        if weiboFollowingModel.isLoadingMore {
                            ProgressView().padding(20)
                        } else if weiboFollowingModel.errorMessage != nil {
                            Button("加载失败，点按重试") {
                                Task { await weiboFollowingModel.retryFailedPage() }
                            }
                            .font(.footnote)
                            .padding(16)
                        }
                    }
                }
            } else if weiboFollowingModel.isLoading {
                ProgressView("正在加载关注内容").font(.footnote)
            } else if let error = weiboFollowingModel.errorMessage {
                ContentUnavailableView {
                    Label("关注内容加载失败", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("重新加载") { Task { await weiboFollowingModel.refresh() } }
                }
            } else {
                ContentUnavailableView(
                    weiboFollowingModel.selectedFeedID == nil ? "暂无关注内容" : "该账号暂时没有新内容",
                    systemImage: "person.2"
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func recordTop(_ atTop: Bool, for source: FeedSource) {
        let wasAtTop = !feedsAwayFromTop.contains(source)
        guard model.source == source, wasAtTop != atTop else { return }
        if atTop { feedsAwayFromTop.remove(source) }
        else { feedsAwayFromTop.insert(source) }
    }

    private var canAcceptAtTop: Bool {
        isFeedVisible && scenePhase == .active && !feedsAwayFromTop.contains(model.source)
            && !model.pendingRealtimePosts.isEmpty
            && (model.source != .x || (visibleXTopic == nil && !model.isPreparingXTimelineUpdate))
    }

    private var automaticUpdateSource: FeedSource? {
        canAcceptAtTop && !model.hasRestoredXUpdates ? model.source : nil
    }

    private func acceptUpdatesAtTop(afterScrolling: Bool = false) {
        guard canAcceptAtTop, !model.isXTimelineScrolling,
              !model.hasRestoredXUpdates || afterScrolling else { return }
        withAnimation(.easeOut(duration: 0.2)) { model.acceptPendingRealtimePosts() }
    }

    private struct FeedRowPosition: Equatable {
        let index: Int?
        let atTop: Bool?

        init(index: Int, frame: CGRect, hasHeader: Bool = false) {
            self.index = frame.maxY > 0 ? index : nil
            if index == 0 && !hasHeader { atTop = frame.minY >= -8 }
            else if frame.minY <= 0, frame.maxY > 0 { atTop = false }
            else { atTop = nil }
        }
    }

    private func xTimelineList(_ unfilteredPosts: [Post], topic: XFeedTopic?) -> some View {
        let isActive = rootTabIsActive && model.source == .x
        let author = model.selectedXUserID
        let isFiltered = topic != nil
        let identity = XTimelineIdentity(author: author, topic: topic?.id)
        let groups = isFiltered ? xTopics.groups ?? [] : []
        let relatedCounts = Dictionary(uniqueKeysWithValues: groups.compactMap { group in
            group.count > 1 ? group.first.map { ($0.id, group.count - 1) } : nil
        })
        let posts = isFiltered ? groups.flatMap { group -> [Post] in
            guard let first = group.first else { return [] }
            return xExpandedTopicGroups.contains(first.id) ? group : [first]
        } : unfilteredPosts
        let lookahead = min(6, posts.count / 2)
        let paginationPostID = posts.dropLast(lookahead).last?.id
        let nextPage = !isFiltered && isActive && model.canLoadMore && !model.isLoading && !model.isSwitchingSource
            ? model.xTimelineNextPage
            : nil
        return GeometryReader { geometry in
            let cardWidth = max(1, geometry.size.width - NewsCardView.xHorizontalInset * 2)
            ScrollViewReader { proxy in
                List {
                    if let topic, let error = xTopics.postsError {
                        Button(error + "，点按重试") {
                            Task { await loadXTopicPosts(topic.id, author: author) }
                        }
                        .listRowSeparator(.hidden)
                    } else if isFiltered, groups.isEmpty {
                        if xTopics.groups == nil {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel("正在载入话题帖子")
                                .listRowSeparator(.hidden)
                        } else {
                            Text("该话题暂无帖子")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .listRowSeparator(.hidden)
                        }
                    }
                    ForEach(posts.indexedRows(), id: \.post.id) { index, post in
                        let isPaginationRow = post.id == paginationPostID || index == posts.count - 1
                        let displayed = isActive ? model.xTimelinePostForDisplay(post) : model.postForDisplay(post)
                        xTimelineCard(
                            post: post, displayed: displayed, width: cardWidth,
                            relatedCount: relatedCounts[post.id], isActive: isActive
                        )
                            .background {
                                if isActive {
                                    XFeedDeviceTranslations(model: model, post: post, displayed: displayed)
                                }
                            }
                            .id(post.id)
                            .accessibilityIdentifier("feed-post-\(post.id)")
                            .onGeometryChange(for: FeedRowPosition.self) { geometry in
                                FeedRowPosition(index: index, frame: geometry.frame(in: .named("x-feed-viewport")))
                            } action: { position in
                                guard !isFiltered, model.source == .x, model.selectedXUserID == author else { return }
                                scrollPositionStore.recordRow(post.id, index: position.index, source: .x)
                                if let atTop = position.atTop { recordTop(atTop, for: .x) }
                            }
                            .onDisappear {
                                if !isFiltered, model.selectedXUserID == author {
                                    scrollPositionStore.removeRow(post.id, source: .x)
                                }
                            }
                            .alignmentGuide(.listRowSeparatorLeading) { _ in NewsCardView.xHorizontalInset }
                            .alignmentGuide(.listRowSeparatorTrailing) { dimensions in
                                dimensions.width - NewsCardView.xHorizontalInset
                            }
                            .listRowSeparatorTint(Color.primary.opacity(0.08))
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .task(id: isActive) {
                                guard isActive, index.isMultiple(of: 3), !Task.isCancelled else { return }
                                let upcoming = Array(posts.dropFirst(index + 1).prefix(7))
                                model.prefetchXTimelineRows(upcoming)
                            }
                            .task(id: isActive ? post : nil) {
                                guard isActive else { return }
                                await model.translateXPostIfNeeded(post)
                            }
                            .task(id: isPaginationRow ? nextPage : nil) {
                                guard isActive, isPaginationRow, !Task.isCancelled,
                                      let nextPage, nextPage == model.xTimelineNextPage,
                                      model.errorMessage == nil else { return }
                                // Finish the page request even when a fast swipe recycles its anchor row.
                                await Task {
                                    guard model.source == .x, model.selectedXUserID == author else { return }
                                    await model.loadMoreIfNeeded(current: post, thresholdPostID: post.id)
                                }.value
                            }
                    }
                    if !isFiltered, isActive, model.isLoadingMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .listRowSeparator(.hidden)
                    }
                    if !isFiltered, isActive, model.errorMessage != nil {
                        Button("加载失败，点按重试") {
                            Task { await model.retryFailedPage() }
                        }
                        .disabled(model.isLoadingMore)
                        .listRowSeparator(.hidden)
                    }
                    Color.clear.frame(height: 55).listRowSeparator(.hidden)
                }
                .coordinateSpace(name: "x-feed-viewport")
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("feed-list-x")
                .refreshable {
                    guard isActive else { return }
                    if let topic { await loadXTopicPosts(topic.id, author: author) }
                    else { await model.refresh() }
                }
                .modifier(FeedChromeScrollModifier(
                    isActive: isActive,
                    isHidden: $isFeedChromeHidden,
                    onScrollActivityChange: { isScrolling in
                        guard rootTabIsActive, model.source == .x, model.selectedXUserID == author else { return }
                        let wasScrolling = model.isXTimelineScrolling
                        model.setXTimelineScrolling(isScrolling)
                        if wasScrolling && !isScrolling { acceptUpdatesAtTop(afterScrolling: true) }
                    }
                ))
                .id(identity)
                .onChange(of: author) { _, _ in
                    if model.restoredXAnchor == nil { feedsAwayFromTop.remove(.x) }
                    else { feedsAwayFromTop.insert(.x) }
                }
                .task(id: identity) {
                    await Task.yield()
                    guard !Task.isCancelled, !isFiltered, model.selectedXUserID == author else { return }
                    let target = xAllPostsReturnAnchor ?? model.takeRestoredXAnchor()
                    xAllPostsReturnAnchor = nil
                    guard let target, posts.contains(where: { $0.id == target }) else { return }
                    proxy.scrollTo(target, anchor: .top)
                }
                .onChange(of: isActive) { _, active in
                    if !active { model.setXTimelineScrolling(false) }
                }
                .onDisappear {
                    if model.selectedXUserID == author { model.setXTimelineScrolling(false) }
                }
                .onChange(of: xTimelineScrollTarget) { _, target in
                    guard let target else { return }
                    xTimelineScrollTarget = nil
                    guard !isFiltered, isActive, posts.first?.id == target else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.35)) {
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
                .overlay(alignment: .top) {
                    if !isFiltered, isActive, !model.pendingRealtimePosts.isEmpty {
                        xNewPostsPill {
                            guard model.source == .x, model.selectedXUserID == author else { return }
                            model.acceptPendingRealtimePosts()
                            // Let the List register the new first row before scrolling to it.
                            xTimelineScrollTarget = model.posts.first?.id
                        }
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func xTimelineCard(post: Post, displayed: Post, width: CGFloat, relatedCount: Int?, isActive: Bool) -> some View {
        let card = NewsCardView(post: displayed, onOpen: {
            openPost(model.postForDisplay(post, includePending: true))
        }, xTimelineWidth: width, keepsXBodyLanguageWhileVisible: isActive).equatable()
        if let relatedCount {
            VStack(alignment: .leading, spacing: 0) {
                card
                Button {
                    if xExpandedTopicGroups.contains(post.id) { xExpandedTopicGroups.remove(post.id) }
                    else { xExpandedTopicGroups.insert(post.id) }
                } label: {
                    Label(
                        xExpandedTopicGroups.contains(post.id) ? "收起相关帖" : "另有 \(relatedCount) 条相关帖",
                        systemImage: xExpandedTopicGroups.contains(post.id) ? "chevron.up" : "chevron.down"
                    )
                    .font(.footnote)
                    .foregroundStyle(InvestmentDesign.accent)
                    .frame(minHeight: 36)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, NewsCardView.xHorizontalInset)
                .padding(.bottom, 4)
            }
        } else {
            card
        }
    }

    // Variable-height rich-text and media rows can stall LazyVStack placement.
    // Keep these sources in a virtualized List with a per-source scroll anchor.
    private func virtualizedFeedList(source: FeedSource, posts: [Post], truthWidth: CGFloat? = nil) -> some View {
        let isActive = rootTabIsActive && model.source == source
        let canPaginate = isActive && !model.isLoading && !model.isSwitchingSource && model.errorMessage == nil
        return ScrollViewReader { proxy in
            List {
                if let truthWidth, let first = posts.first {
                    truthTimelineHeader(handle: first.authorHandle, width: truthWidth)
                        .onGeometryChange(for: Bool.self) { geometry in
                            geometry.frame(in: .named("feed-viewport-\(source.rawValue)")).minY >= -8
                        } action: { recordTop($0, for: source) }
                }
                ForEach(posts.indexedRows(), id: \.post.id) { index, post in
                    Group {
                        if let truthWidth {
                            truthTimelineCell(
                                post: post,
                                date: post.articlePublicationDate,
                                previousDate: index > 0 ? posts[index - 1].articlePublicationDate : nil,
                                width: truthWidth
                            )
                        } else {
                            feedPostCell(source: source, post: post, index: index, posts: posts)
                        }
                    }
                        .id(post.id)
                        .onGeometryChange(for: FeedRowPosition.self) { geometry in
                            let frame = geometry.frame(in: .named("feed-viewport-\(source.rawValue)"))
                            return FeedRowPosition(index: index, frame: frame, hasHeader: truthWidth != nil)
                        } action: { position in
                            scrollPositionStore.recordRow(post.id, index: position.index, source: source)
                            if let atTop = position.atTop { recordTop(atTop, for: source) }
                        }
                        .onDisappear { scrollPositionStore.removeRow(post.id, source: source) }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .background {
                            if post.id == posts.last?.id {
                                Color.clear.task(id: canPaginate) {
                                    guard canPaginate else { return }
                                    await model.loadMoreIfNeeded(current: post)
                                }
                            }
                        }
                }
                if isActive, model.isLoadingMore {
                    ProgressView().frame(maxWidth: .infinity).listRowSeparator(.hidden)
                }
                if isActive, model.errorMessage != nil {
                    Button("加载失败，点按重试") {
                        Task { await model.retryFailedPage() }
                    }
                    .disabled(model.isLoadingMore)
                    .listRowSeparator(.hidden)
                }
                Color.clear.frame(height: 55).listRowSeparator(.hidden)
            }
            .coordinateSpace(name: "feed-viewport-\(source.rawValue)")
            .onChange(of: model.source) { previous, current in
                if previous == source { scrollPositionStore.setRestoring(true, source: source) }
                guard current == source else { return }
                Task { @MainActor in
                    await Task.yield()
                    guard model.source == source else { return }
                    if let anchor = scrollPositionStore.anchorToRestore(for: source) {
                        proxy.scrollTo(anchor, anchor: .top)
                        await Task.yield()
                    }
                    if model.source == source { scrollPositionStore.setRestoring(false, source: source) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("feed-list-\(source.rawValue)")
            .modifier(FeedChromeScrollModifier(
                isActive: isActive,
                isHidden: $isFeedChromeHidden
            ))
        }
    }

    private func truthTimelineHeader(handle: String?, width: CGFloat) -> some View {
        HStack(spacing: 11) {
            Image("TruthMark")
                .resizable()
                .scaledToFill()
                .frame(width: 42, height: 42)
                .clipShape(Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("特朗普")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let handle {
                    Text(handle).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: width, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            Divider().frame(maxWidth: width)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func truthTimelineCell(post: Post, date: Date?, previousDate: Date?, width: CGFloat) -> some View {
        let opensOriginal = post.truthPostURL.map { url in { truthWebsiteURL = url } }
        return VStack(alignment: .leading, spacing: 0) {
            if let date, previousDate.map({ Calendar.current.isDate($0, inSameDayAs: date) }) != true {
                Text(date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 12)
            }
            TruthTimelineRow(post: post, date: date, width: width, openOriginal: opensOriginal)
                .accessibilityIdentifier("feed-post-\(post.id)")
        }
        .frame(maxWidth: width, alignment: .leading)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .alignmentGuide(.listRowSeparatorLeading) { dimensions in
            (dimensions.width - width) / 2
        }
        .alignmentGuide(.listRowSeparatorTrailing) { dimensions in
            (dimensions.width + width) / 2
        }
        .listRowSeparatorTint(Color.primary.opacity(0.08))
    }

    @ViewBuilder
    private func feedList(
        for source: FeedSource,
        posts: [Post],
        topInset: CGFloat = FeedChromeLayout.headerHeight
    ) -> some View {
        if source == .zhihu || source == .xueqiu {
            virtualizedFeedList(source: source, posts: posts)
        } else {
            let isActive = rootTabIsActive && model.source == source
            let visiblePosts = visiblePosts(for: source, posts: posts)
            let isSelectedRSSPage = source == .rss && model.selectedRSSFeedID != nil
            let isSelectedWeChatPage = source == .wechat && model.selectedWeChatFeedID != nil
            let hasSelectedFeed = isSelectedRSSPage || isSelectedWeChatPage
            let selectedFailure = hasSelectedFeed ? model.selectedFeedFailure(for: source) : nil
            let hasLoadError = hasSelectedFeed ? selectedFailure != nil : model.errorMessage != nil
            let isLoadingSelection = (isSelectedRSSPage && model.isLoadingRSSSelection)
                || (isSelectedWeChatPage && model.isLoadingWeChatSelection)
            let isLoadingMoreSelection = (isSelectedRSSPage && model.isLoadingMoreRSSSelection)
                || (isSelectedWeChatPage && model.isLoadingMoreWeChatSelection)
            let canPaginate = isActive && !model.isLoading && !model.isSwitchingSource
                && !isLoadingSelection && !hasLoadError
            let usesFilteredPagination = source == .flash || source == .bilibili
                || (source == .rss && !isSelectedRSSPage)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        Color.clear.frame(height: topInset).id("feed-top")
                        if hasSelectedFeed, visiblePosts.isEmpty {
                            if isLoadingSelection {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("正在加载该来源")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 22)
                            } else if selectedFailure == nil {
                                ContentUnavailableView("该来源暂时没有新内容", systemImage: "tray")
                            }
                        }
                        if source == .flash, visiblePosts.isEmpty, !posts.isEmpty {
                            ContentUnavailableView(
                                "暂无\(flashFilter.title)快讯",
                                systemImage: "line.3.horizontal.decrease.circle"
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                        }
                        Group {
                            if source == .youtube {
                                // Keep one lazy layout: each pair has a stable row identity.
                                ForEach(visiblePosts.indexedRows(columns: 2), id: \.post.id) { index, post in
                                    HStack(alignment: .top, spacing: 8) {
                                        feedPostCell(source: source, post: post, index: index, posts: posts)
                                        if index + 1 < visiblePosts.count {
                                            feedPostCell(source: source, post: visiblePosts[index + 1], index: index + 1, posts: posts)
                                        } else {
                                            Color.clear.frame(height: 0).frame(maxWidth: .infinity)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 8)
                                }
                            } else {
                                ForEach(visiblePosts.indexedRows(), id: \.post.id) { index, post in
                                    VStack(spacing: 0) {
                                        feedPostCell(source: source, post: post, index: index, posts: posts)
                                        if source == .flash, index == 2, visiblePosts.count > 3 {
                                            flashUnreadDivider(count: min(visiblePosts.count - 3, 3))
                                        } else if source == .wechat {
                                            Color.clear.frame(height: 10)
                                        } else {
                                            Divider().opacity(source == .flash ? 0.42 : 0.6)
                                                .padding(.leading, source == .flash ? 84 : 0)
                                        }
                                    }
                                }
                            }
                        }
                        if let tail = visiblePosts.last {
                            let paginationTaskPostID = FeedPaginationLayout.taskPostID(
                                visibleTailID: tail.id,
                                rawTailID: posts.last?.id,
                                usesFilteredPagination: usesFilteredPagination
                            )
                            Color.clear
                                .frame(height: 1)
                                .task(id: "\(canPaginate)-page-\(paginationTaskPostID)") {
                                    guard canPaginate else { return }
                                    if isSelectedRSSPage {
                                        await model.loadMoreSelectedRSSIfNeeded(current: tail)
                                    } else if isSelectedWeChatPage {
                                        await model.loadMoreSelectedWeChatIfNeeded(current: tail)
                                    } else {
                                        await model.loadMoreIfNeeded(
                                            current: tail,
                                            thresholdPostID: usesFilteredPagination ? tail.id : nil
                                        )
                                    }
                                }
                        }
                        if visiblePosts.isEmpty,
                           !posts.isEmpty,
                           !hasSelectedFeed,
                           let rawTail = posts.last {
                            Color.clear
                                .frame(height: 1)
                                .task(id: "\(canPaginate)-empty-page-\(rawTail.id)") {
                                    guard canPaginate else { return }
                                    await model.loadMoreIfNeeded(current: rawTail)
                                }
                        }
                        if isActive && (hasSelectedFeed ? isLoadingMoreSelection : model.isLoadingMore) {
                            ProgressView().padding(20)
                        }
                        if isActive, hasLoadError {
                            Button("加载失败，点按重试") {
                                if hasSelectedFeed {
                                    Task { await model.retrySelectedFeed(source) }
                                } else {
                                    Task { await model.retryFailedPage() }
                                }
                            }
                            .disabled(isLoadingMoreSelection || model.isLoadingMore)
                            .font(.footnote).padding(16)
                        }
                        if source != .weibo {
                            Color.clear.frame(height: 55)
                        }
                    }
                    .background(SourceScrollOffsetPreserver(source: source, store: scrollPositionStore))
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: Bool.self) { geometry in
                        geometry.frame(in: .named("feed-viewport-\(source.rawValue)")).minY >= -8
                    } action: { recordTop($0, for: source) }
                }
                .coordinateSpace(name: "feed-viewport-\(source.rawValue)")
                .accessibilityIdentifier("feed-list-\(source.rawValue)")
                .modifier(FeedChromeScrollModifier(
                    isActive: rootTabIsActive && source == model.source,
                    isHidden: $isFeedChromeHidden
                ))

            }
        }
    }

    private func feedPostCell(
        source: FeedSource,
        post: Post,
        index: Int,
        posts: [Post]
    ) -> some View {
        let displayPost = model.postForDisplay(post)
        return NewsCardView(
            post: displayPost,
            rssAvatarURL: feedID(from: displayPost.source).flatMap { model.rssAvatarURLs[$0] },
            usesWeChatStyle: source == .wechat,
            isFeaturedBilibili: source == .bilibili && post.id == posts.first?.id,
            isExpandedFlash: expandedFlashIDs.contains(post.id),
            onOpen: { openPost(displayPost) }
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("feed-post-\(post.id)")
        .contentShape(Rectangle())
        .modifier(ConditionalTapGestureModifier(
            isEnabled: !(post.sourceName == "X" && !post.videoURLs.isEmpty)
        ) {
            if post.isFlash {
                withAnimation(.easeInOut(duration: 0.22)) {
                    if expandedFlashIDs.contains(post.id) {
                        expandedFlashIDs.remove(post.id)
                    } else {
                        expandedFlashIDs.insert(post.id)
                    }
                }
            } else {
                openPost(displayPost)
            }
        })
        .background {
            if source == .youtube, index < 2, rootTabIsActive, model.source == source,
               let url = displayPost.linkURL {
                Color.clear.task(id: url) {
                    await YouTubePlaybackSourceCache.shared.prewarm(
                        url: url,
                        title: displayPost.displayTitle,
                        baseURL: ServerConfiguration.currentURL
                    )
                }
            }
        }
    }

    private func xNewPostsPill(action: @escaping () -> Void) -> some View {
        let isPreparing = model.isPreparingXTimelineUpdate
        let title = if isPreparing {
            "正在翻译新帖"
        } else if model.hasIncompleteXUpdateCount {
            "查看最新帖子"
        } else {
            "\(model.pendingRealtimePosts.count) 条新帖"
        }
        return Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                HStack(spacing: -8) {
                    ForEach(Array(model.pendingRealtimePosts.prefix(3)), id: \.id) { post in
                        AvatarView(url: post.avatarURL, name: post.authorName, size: 28)
                            .overlay(Circle().stroke(Color.blue, lineWidth: 2))
                    }
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Color.blue, in: Capsule())
            .contentShape(Capsule())
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(isPreparing)
        .accessibilityLabel(isPreparing ? title : "\(title)，点按回到顶部")
    }

    private func openPost(_ post: Post) {
        guard selectedPost?.id != post.id else { return }
        // Present first. Loading belongs to the dismissible detail, never the feed.
        selectedPost = post
    }

    private func visiblePosts(for source: FeedSource, posts: [Post]) -> [Post] {
        if source == .wechat, model.selectedWeChatFeedID != nil {
            return model.selectedWeChatPosts
        }
        if source == .rss {
            let rssPosts: [Post]
            if model.selectedRSSFeedID != nil {
                rssPosts = model.selectedRSSPosts
            } else {
                rssPosts = posts.filter { !$0.hasDedicatedFeedTab }
            }
            return rssPosts
        }
        if source == .bilibili { return BilibiliFeedDisplay.uniquePosts(posts) }
        guard source == .flash else { return posts }
        return posts.filter { flashFilter.matches($0) }
    }

    private var weChatAccounts: [WeChatAccount] {
        [
            .init(id: 57, name: "猫笔刀"),
            .init(id: 2373, name: "小互 AI"),
            .init(id: 19, name: "量子位")
        ]
    }

    private var flashFeedHeader: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FlashFilter.allCases) { filter in
                    Button {
                        guard flashFilter != filter else { return }
                        withAnimation(.easeOut(duration: 0.18)) { flashFilter = filter }
                        Task { await model.selectFlashCategory(filter.serverCategory) }
                    } label: {
                        Text(filter.title)
                            .font(.system(size: 14, weight: flashFilter == filter ? .semibold : .medium))
                            .foregroundStyle(flashFilter == filter ? Color.white : Color.secondary)
                            .padding(.horizontal, 17)
                            .frame(height: 34)
                            .background(
                                flashFilter == filter ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(flashFilter == filter ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) {
            Divider().opacity(0.45)
        }
    }

    private func flashUnreadDivider(count: Int) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 0.5)
            Text("\(count) 条新快讯")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.blue)
                .fixedSize()
            Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 0.5)
        }
        .padding(.leading, 84)
        .padding(.trailing, 16)
        .frame(height: 38)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func feedStatus(
        for source: FeedSource,
        topInset: CGFloat = FeedChromeLayout.headerHeight
    ) -> some View {
        if source == model.source ? model.isLoading || model.isSwitchingSource
            : !model.hasLoadedFirstPage(for: source) {
            FeedTimelineLoadingView(topInset: topInset)
        } else {
            VStack {
                if source == model.source, let error = model.errorMessage {
                    ContentUnavailableView { Label("\(source.title)暂时无法更新", systemImage: "exclamationmark.triangle") }
                        description: { Text(error) }
                        actions: { Button("重新加载") { Task { await model.refresh() } } }
                } else {
                    ContentUnavailableView(emptyFeedTitle(for: source), systemImage: "tray")
                }
            }
            .padding(.top, topInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func emptyFeedTitle(for source: FeedSource) -> String {
        if source == .x, model.selectedXUserID != nil { return "该账号暂时没有新内容" }
        if source == .xueqiu, model.selectedXueqiuFeedID != nil { return "该账号暂时没有新内容" }
        if source == .youtube, model.selectedYouTubePerson != nil { return "该用户暂时没有新内容" }
        return "这个频道暂时没有新内容"
    }

    private func selectSource(_ source: FeedSource) {
        guard source != model.source else { return }
        closeSelectors()
        sourceChromeStates[model.source] = isFeedChromeHidden
        isFeedChromeHidden = sourceChromeStates[source] ?? false
        model.select(source)
    }

    private func selectSourceFromTap(_ source: FeedSource) {
        UISelectionFeedbackGenerator().selectionChanged()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectSource(source)
        }
    }

}

private struct FeedTimelineLoadingView: View {
    let topInset: CGFloat

    var body: some View {
        ScrollView {
            // Three fixed placeholders need neither virtualization nor an infinite animation.
            VStack(spacing: 0) {
                Color.clear.frame(height: topInset)
                ForEach(0..<3, id: \.self) { index in
                    loadingCard(index: index)
                    Divider().padding(.leading, 68)
                }
            }
        }
        .scrollDisabled(true)
        .foregroundStyle(Color.secondary.opacity(0.14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载内容")
    }

    private func loadingCard(index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle().frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 7) {
                    RoundedRectangle(cornerRadius: 5).frame(width: 132, height: 14)
                    RoundedRectangle(cornerRadius: 4).frame(width: 84, height: 11)
                }
            }
            RoundedRectangle(cornerRadius: 5).frame(height: 13)
            RoundedRectangle(cornerRadius: 5).frame(width: 245, height: 13)
            if index == 0 { RoundedRectangle(cornerRadius: 14).frame(height: 190) }
            HStack(spacing: 36) {
                ForEach(0..<4, id: \.self) { _ in Circle().frame(width: 17, height: 17) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

struct FeedPostSheetContent: View {
    let post: Post
    let model: NewsFeedViewModel?
    let onClose: () -> Void
    var loadsStoredDetail = true
    var autoplaysYouTube = true
    var requiresStoredDetail = false
    var showsXTranslationsOnly = false

    var body: some View {
        NavigationStack {
            if let source = FeedSource(rawValue: post.source ?? ""),
               source == .weibo || source == .douyin || source == .baidu,
               let link = post.linkURL {
                EmbeddedWebPage(url: link, source: source, onClose: onClose)
            } else {
                PostDetailView(
                    post: post,
                    onClose: onClose,
                    preloadedNewYorkTimesPost: loadsStoredDetail ? model?.preloadedNewYorkTimesPost(for: post.id) : nil,
                    rssAvatarURL: feedID(from: post.source).flatMap { model?.rssAvatarURLs[$0] },
                    loadsStoredDetail: loadsStoredDetail,
                    autoplaysYouTube: autoplaysYouTube,
                    requiresStoredDetail: requiresStoredDetail,
                    showsXTranslationsOnly: showsXTranslationsOnly
                )
            }
        }
    }
}

private func feedID(from source: String?) -> Int? {
    guard let source, source.lowercased().hasPrefix("rss:") else { return nil }
    return Int(source.dropFirst(4))
}

struct EmbeddedWebPage: View {
    let url: URL
    var source: FeedSource? = nil
    var onClose: (() -> Void)? = nil
    @StateObject private var model = EmbeddedWebViewModel()

    private var hidesWeiboAccountToolbar: Bool {
        source == .weibo && model.isWeiboLoggedIn && !model.isAuthenticating && !model.requiresWeiboAuthentication
    }

    private var requestURL: URL {
        #if DEBUG
        // A local failing endpoint lets UI tests verify retry/close without changing networking settings.
        if let value = ProcessInfo.processInfo.environment["AI_EMBEDDED_WEB_TEST_URL"],
           let override = URL(string: value), override.scheme == "https" {
            return override
        }
        #endif
        return url
    }

    var body: some View {
        let showsWeiboAccountToolbar = source == .weibo && !hidesWeiboAccountToolbar
        let showsNavigationBar = showsWeiboAccountToolbar || onClose == nil
        let selectedDocument = model.selectedDocumentURL ?? url
        let offersExtractedText = source == nil && ExternalAccessPolicy.requiresServerRelay(selectedDocument)

        ZStack(alignment: .top) {
            EmbeddedWebView(url: requestURL, model: model, tracksSourceLinks: source == nil)

            if model.isLoading {
                ProgressView(value: model.estimatedProgress)
                    .progressViewStyle(.linear)
                    .tint(source == .weibo ? .red : .blue)
                    .accessibilityLabel("页面加载进度")
            }

            if let message = model.loadError {
                ContentUnavailableView {
                    Label("网页暂时无法加载", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("重新加载") { model.reload() }
                        .accessibilityIdentifier("embedded-web-retry")
                    if offersExtractedText { extractedTextLink(for: selectedDocument) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemBackground))
            }

            if source == .weibo, model.requiresWeiboAuthentication {
                weiboAuthenticationPrompt
            }
        }
        .safeAreaInset(edge: .bottom) {
            if offersExtractedText, !model.isLoading, model.loadError == nil, let status = model.httpErrorStatus {
                HStack {
                    Text("网站返回 HTTP \(String(status))").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    extractedTextLink(for: selectedDocument)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(.bar)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(showsNavigationBar ? .visible : .hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .overlay(alignment: .bottomTrailing) {
            if let onClose {
                DetailSheetCloseButton(action: onClose, accessibilityLabel: "关闭网页详情")
                    .contextMenu {
                        if hidesWeiboAccountToolbar {
                            Section {
                                weiboAccountActions
                            } header: {
                                if let account = model.weiboAccount {
                                    Text(account.displayName)
                                }
                            }
                        }
                    }
                    .accessibilityActions {
                        if hidesWeiboAccountToolbar {
                            weiboAccountActions
                        }
                    }
                    .padding(16)
            }
        }
        .toolbar {
            if showsWeiboAccountToolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if model.isAuthenticating {
                            model.finishWeiboLogin()
                        } else {
                            model.beginWeiboLogin()
                        }
                    } label: {
                        Label(
                            model.isAuthenticating ? "完成微博登录" : "登录微博",
                            systemImage: model.isAuthenticating ? "checkmark.circle.fill" : "person.crop.circle"
                        )
                        .labelStyle(.iconOnly)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(model.isAuthenticating ? Color.green : Color.primary)
                    }
                }
            }
        }
    }

    private func extractedTextLink(for url: URL) -> some View {
        NavigationLink("阅读提取文本") {
            ServerArticleReaderView(url: url)
                .navigationTitle("提取文本")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private var weiboAccountActions: some View {
        Button("重新登录微博") { model.beginWeiboLogin() }
        Button("退出微博登录", role: .destructive) { model.logoutWeibo() }
    }

    private var weiboAuthenticationPrompt: some View {
        VStack(spacing: 18) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 52, weight: .regular))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                Text("微博需要登录")
                    .font(.title2.bold())
                Text("微博已限制匿名搜索，登录后即可查看这条热搜的讨论内容。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button("登录微博") { model.beginWeiboLogin() }
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 32)
        .padding(.top, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemBackground))
    }
}

@MainActor
private final class EmbeddedWebViewModel: ObservableObject {
    @Published var isLoading = true
    @Published var estimatedProgress = 0.0
    @Published var loadError: String?
    @Published var httpErrorStatus: Int?
    @Published var selectedDocumentURL: URL?
    @Published var isAuthenticating = false
    @Published var isWeiboLoggedIn = false
    @Published var requiresWeiboAuthentication = false
    @Published private(set) var weiboAccount: WeiboAccountProfile?
    weak var webView: WKWebView?
    var retryLoad: (() -> Void)?
    private var returnURL: URL?
    private var weiboSessionCookies: Set<StoredWebCookie> = []
    private var weiboAccountTask: Task<Void, Never>?
    private var isLoggingOut = false

    func reload() {
        loadError = nil
        isLoading = true
        requiresWeiboAuthentication = false
        if let retryLoad { retryLoad() } else { webView?.reload() }
    }

    func rememberReturnURL(_ url: URL) {
        if returnURL == nil { returnURL = url }
    }

    func beginWeiboLogin() {
        guard let webView, !isLoggingOut else { return }
        WeiboSessionCookieStore.allowPersistence()
        clearWeiboAccount()
        isWeiboLoggedIn = false
        if let current = webView.url, !isWeiboLoginURL(current) { rememberReturnURL(current) }
        isAuthenticating = true
        requiresWeiboAuthentication = false
        var components = URLComponents(string: "https://passport.weibo.com/sso/signin")!
        components.queryItems = [
            URLQueryItem(name: "entry", value: "wapsso"),
            URLQueryItem(name: "source", value: "wapssowb"),
            URLQueryItem(name: "url", value: WeiboAccountAPI.accountPage.absoluteString)
        ]
        webView.load(URLRequest(url: components.url!))
    }

    func finishWeiboLogin() {
        isAuthenticating = false
        requiresWeiboAuthentication = false
        let destination = returnURL ?? URL(string: "https://s.weibo.com/top/summary")!
        returnURL = nil
        if let cookieStore = webView?.configuration.websiteDataStore.httpCookieStore {
            refreshWeiboSession(from: cookieStore)
        }
        webView?.load(URLRequest(url: destination))
    }

    func refreshWeiboSession(from cookieStore: WKHTTPCookieStore) {
        let completesLogin = isAuthenticating && WeiboAccountAPI.isAccountPage(webView?.url)
        guard !isLoggingOut, !isAuthenticating || completesLogin else { return }
        weiboAccountTask?.cancel()
        weiboAccountTask = Task { [weak self] in
            let cookies = await cookieStore.allCookies()
            guard let self, !Task.isCancelled else { return }
            let sessionCookies = Set(WeiboEmbeddedPagePolicy.authenticationCookies(in: cookies).map(StoredWebCookie.init(cookie:)))
            if sessionCookies != weiboSessionCookies {
                weiboSessionCookies = sessionCookies
                weiboAccount = nil
            }
            let hasSession = !sessionCookies.isEmpty
            if isWeiboLoggedIn != hasSession { isWeiboLoggedIn = hasSession }
            guard hasSession else { return }
            WeiboSessionCookieStore.store(cookies: cookies)
            guard weiboAccount == nil else { return }

            // WebKit can issue several cookie notifications for a single login.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled,
                  let profile = await WeiboAccountAPI.currentProfile(cookies: cookies),
                  !Task.isCancelled else { return }
            weiboAccount = profile
            if completesLogin, WeiboAccountAPI.isAccountPage(webView?.url) {
                finishWeiboLogin()
            }
        }
    }

    func stopWeiboAccountRefresh() {
        weiboAccountTask?.cancel()
    }

    private func clearWeiboAccount() {
        stopWeiboAccountRefresh()
        weiboSessionCookies.removeAll()
        weiboAccount = nil
    }

    func logoutWeibo() {
        guard let webView else { return }
        isAuthenticating = false
        isLoggingOut = true
        isWeiboLoggedIn = false
        requiresWeiboAuthentication = false
        clearWeiboAccount()
        returnURL = nil
        WeiboSessionCookieStore.clear()

        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
        cookieStore.getAllCookies { [weak self, weak webView] cookies in
            let sessionCookies = cookies.filter { cookie in
                let domain = cookie.domain.lowercased()
                return domain.contains("weibo") || domain.contains("sina")
            }
            let group = DispatchGroup()
            for cookie in sessionCookies {
                group.enter()
                cookieStore.delete(cookie) { group.leave() }
            }
            group.notify(queue: .main) {
                self?.isLoggingOut = false
                WeiboSessionCookieStore.clear()
                webView?.reload()
            }
        }
    }
}

private struct EmbeddedWebView: UIViewRepresentable {
    let url: URL
    @ObservedObject var model: EmbeddedWebViewModel
    let tracksSourceLinks: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, tracksSourceLinks: tracksSourceLinks)
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: Self.configuration(for: url))
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        // Weibo's photo viewer uses horizontal swipes to move between images.
        // WKWebView's history gesture competes with that gesture and can navigate
        // back to the hot-search list while the user is browsing photos.
        webView.allowsBackForwardNavigationGestures = !Self.isWeiboURL(url)
        // SwiftUI's navigation container already positions the web view below its
        // toolbar. Automatic UIKit adjustment adds the same top inset a second
        // time on some Weibo documents, leaving an empty strip above the feed.
        webView.scrollView.contentInsetAdjustmentBehavior = Self.isWeiboURL(url) ? .never : .automatic
        context.coordinator.observeProgress(webView)
        model.webView = webView
        model.retryLoad = { [weak coordinator = context.coordinator, weak webView] in
            guard let webView else { return }
            coordinator?.retry(in: webView)
        }
        context.coordinator.load(url, in: webView)
        return webView
    }

    static func configuration(for url: URL) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.allowsInlineMediaPlayback = true
        if isWeiboURL(url) {
            configuration.userContentController.addUserScript(
                WKUserScript(
                    source: Self.weiboEmbeddedStyleScript,
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true
                )
            )
        }
        return configuration
    }

    private static func isWeiboURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "weibo.com" || host.hasSuffix(".weibo.com") || host == "weibo.cn" || host.hasSuffix(".weibo.cn")
    }

    private static let weiboEmbeddedStyleScript = #"""
    (() => {
      const isAuthenticationPage =
        location.hostname === 'passport.weibo.com' ||
        location.hostname.endsWith('.passport.weibo.com') ||
        location.hostname === 'passport.weibo.cn' ||
        location.hostname.endsWith('.passport.weibo.cn') ||
        location.pathname.includes('/signin');
      if (isAuthenticationPage) return;

      const styleID = 'zhongxiang-weibo-embedded-style';
      const installStyle = () => {
        if (document.getElementById(styleID)) return;
        const style = document.createElement('style');
        style.id = styleID;
        style.textContent = `
          .m-top-nav,
          header.m-top-nav {
            display: none !important;
          }
          body,
          #app,
          .m-container-max {
            padding-top: 0 !important;
            margin-top: 0 !important;
          }
          [data-ad],
          [data-adid],
          [data-ad-id],
          [class*="ad-card"],
          [class*="card-ad"],
          [class*="advert"],
          .m-ad {
            display: none !important;
          }
        `;
        (document.head || document.documentElement).appendChild(style);
      };

      const hideTopNavigation = () => {
        if (!document.documentElement) return;
        const searchField = document.querySelector(
          'input[type="search"], input[placeholder*="搜索"], .m-search input'
        );
        if (!searchField) return;

        let candidate = searchField;
        let topNavigation = null;
        while (candidate && candidate !== document.body) {
          const rect = candidate.getBoundingClientRect();
          if (
            rect.top <= 6 &&
            rect.width >= window.innerWidth * 0.82 &&
            rect.height >= 36 &&
            rect.height <= 96
          ) {
            topNavigation = candidate;
          }
          candidate = candidate.parentElement;
        }
        topNavigation?.remove();
      };

      const removeContainingCard = (element) => {
        if (!element?.isConnected) return;
        const card = element.closest(
          'article, .card, .m-panel, [class*="card-wrap"], [class*="card-item"]'
        ) || element;
        const rect = card.getBoundingClientRect();
        if (rect.width >= window.innerWidth * 0.72 && rect.height > 0 && rect.height <= 900) {
          card.remove();
        }
      };

      const removePromotions = () => {
        document.querySelectorAll(
          '[data-ad], [data-adid], [data-ad-id], [class*="ad-card"], ' +
          '[class*="card-ad"], [class*="advert"], .m-ad, ' +
          'a[href*="ad.weibo.com"], a[href*="biz.weibo.com"]'
        ).forEach(removeContainingCard);

        document.querySelectorAll('span, em, i, a, button').forEach((element) => {
          const label = (element.textContent || '').replace(/\s+/g, ' ').trim();
          if (/^(广告|推广|微博广告)$/.test(label) || /^(打开微博|打开微博App|下载微博客户端)$/.test(label)) {
            removeContainingCard(element);
          }
        });
      };

      const hideBrokenImages = () => {
        document.querySelectorAll('img').forEach((image) => {
          const hide = () => image.style.setProperty('visibility', 'hidden', 'important');
          if (image.complete && image.naturalWidth === 0) hide();
          if (!image.dataset.zhongxiangErrorHandler) {
            image.dataset.zhongxiangErrorHandler = '1';
            image.addEventListener('error', hide, { once: true });
          }
        });
      };

      const removeBottomPromotionBar = () => {
        document.querySelectorAll('span, div, a, button').forEach((element) => {
          const label = (element.textContent || '').replace(/\s+/g, ' ').trim();
          const isBottomAction =
            label === '问智搜' ||
            label === '讨论' ||
            label === '和大家一起讨论' ||
            /^和当前\d+人一起讨论$/.test(label);
          if (!isBottomAction) return;

          let candidate = element;
          while (candidate && candidate !== document.body) {
            const rect = candidate.getBoundingClientRect();
            const position = getComputedStyle(candidate).position;
            if (
              (position === 'fixed' || position === 'sticky') &&
              rect.width >= window.innerWidth * 0.86 &&
              rect.height >= 36 &&
              rect.height <= 100 &&
              rect.bottom >= window.innerHeight - 8
            ) {
              candidate.remove();
              return;
            }
            candidate = candidate.parentElement;
          }
        });
      };

      const keepVideosInline = () => {
        document.querySelectorAll('video').forEach((video) => {
          video.setAttribute('playsinline', '');
          video.setAttribute('webkit-playsinline', '');
          video.playsInline = true;

          const player = video.parentElement;
          if (player && !player.dataset.zhongxiangInlineBounds) {
            player.dataset.zhongxiangInlineBounds = '1';
            player.style.setProperty('width', '100%', 'important');
            player.style.setProperty('height', '46vh', 'important');
            player.style.setProperty('max-height', '46vh', 'important');
            player.style.setProperty('overflow', 'hidden', 'important');
          }
        });
      };

      const updateEmbeddedLayout = () => {
        installStyle();
        hideTopNavigation();
        removePromotions();
        hideBrokenImages();
        removeBottomPromotionBar();
        keepVideosInline();
      };
      updateEmbeddedLayout();
      let updateQueued = false;
      const scheduleUpdate = () => {
        if (updateQueued) return;
        updateQueued = true;
        requestAnimationFrame(() => {
          updateQueued = false;
          updateEmbeddedLayout();
        });
      };
      new MutationObserver(scheduleUpdate).observe(document.documentElement, {
        childList: true,
        subtree: true
      });
    })();
    """#

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.load(url, in: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopObserving()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
        private let model: EmbeddedWebViewModel
        private let tracksSourceLinks: Bool
        private var progressObservation: NSKeyValueObservation?
        private var observedWeiboCookieStore: WKHTTPCookieStore?
        private var pageInspectionTask: Task<Void, Never>?
        private var didBeginLoad = false
        private var pendingSourceLink: URL?
        private var activeNavigation: WKNavigation?
        private var loadTask: Task<Void, Never>?
        private var timeoutTask: Task<Void, Never>?

        init(model: EmbeddedWebViewModel, tracksSourceLinks: Bool) {
            self.model = model
            self.tracksSourceLinks = tracksSourceLinks
        }

        func observeProgress(_ webView: WKWebView) {
            progressObservation = webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak model] webView, _ in
                Task { @MainActor in
                    let progress = webView.estimatedProgress
                    if model?.estimatedProgress != progress { model?.estimatedProgress = progress }
                }
            }
        }

        func load(_ url: URL, in webView: WKWebView) {
            guard !didBeginLoad else { return }
            didBeginLoad = true
            model.rememberReturnURL(url)
            loadTask = Task { @MainActor [weak webView] in
                guard let webView, !Task.isCancelled else { return }
                if model.selectedDocumentURL == nil { model.selectedDocumentURL = url }
                startTimeout(for: webView)
                if isWeiboHost(url.host) {
                    let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
                    if observedWeiboCookieStore == nil {
                        await WeiboSessionCookieStore.install(in: cookieStore)
                        guard !Task.isCancelled else { return }
                        observedWeiboCookieStore = cookieStore
                        cookieStore.add(self)
                    }
                    model.refreshWeiboSession(from: cookieStore)
                }
                guard !Task.isCancelled else { return }
                activeNavigation = webView.load(URLRequest(url: url, timeoutInterval: 20))
                if activeNavigation == nil { finishWithError(URLError(.badURL)) }
            }
        }

        func stopObserving() {
            loadTask?.cancel()
            timeoutTask?.cancel()
            if let observedWeiboCookieStore {
                model.stopWeiboAccountRefresh()
                observedWeiboCookieStore.remove(self)
                self.observedWeiboCookieStore = nil
            }
            pageInspectionTask?.cancel()
            pageInspectionTask = nil
            progressObservation?.invalidate()
            progressObservation = nil
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor [weak self] in
                guard let self, observedWeiboCookieStore === cookieStore else { return }
                model.refreshWeiboSession(from: cookieStore)
            }
        }

        private func startTimeout(for webView: WKWebView) {
            timeoutTask?.cancel()
            timeoutTask = Task { @MainActor [weak self, weak webView] in
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                guard let self, let webView, model.isLoading else { return }
                model.loadError = "连接超时，请重试或关闭后稍后再试。"
                model.isLoading = false
                webView.stopLoading()
            }
        }

        func retry(in webView: WKWebView) {
            guard let url = model.selectedDocumentURL else { return }
            loadTask?.cancel()
            webView.stopLoading()
            didBeginLoad = false
            load(url, in: webView)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard let navigation, webView.url?.scheme != "about" else { return }
            // Redirect policy callbacks can repeat the original action. Commit only when a new navigation starts.
            if navigation !== activeNavigation, let url = pendingSourceLink { model.selectedDocumentURL = url }
            pendingSourceLink = nil
            activeNavigation = navigation
            startTimeout(for: webView)
            pageInspectionTask?.cancel()
            pageInspectionTask = nil
            Task { @MainActor in
                model.isLoading = true
                model.loadError = nil
                model.requiresWeiboAuthentication = false
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation != nil, navigation === activeNavigation else { return }
            timeoutTask?.cancel()
            Task { @MainActor in
                model.isLoading = false
                guard isWeiboHost(webView.url?.host), let cookieStore = observedWeiboCookieStore else { return }
                model.refreshWeiboSession(from: cookieStore)
                inspectWeiboPage(webView)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finishWithError(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finishWithError(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            finishWithError(URLError(.networkConnectionLost))
        }

        private func finishWithError(_ error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            timeoutTask?.cancel()
            Task { @MainActor [weak model] in
                model?.isLoading = false
                model?.loadError = NetworkErrorPresentation.message(for: error)
            }
        }

        private func inspectWeiboPage(_ webView: WKWebView) {
            guard isWeiboHost(webView.url?.host) else { return }
            pageInspectionTask?.cancel()
            pageInspectionTask = Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                for _ in 0..<24 {
                    guard !Task.isCancelled else { return }
                    let bodyText = (try? await webView.evaluateJavaScript(
                        WeiboEmbeddedPagePolicy.bodyTextJavaScript
                    )) as? String ?? ""
                    let requiresAuthentication = WeiboEmbeddedPagePolicy.requiresAuthentication(
                        url: webView.url,
                        bodyText: bodyText
                    )
                    self.model.requiresWeiboAuthentication = requiresAuthentication
                    if requiresAuthentication { return }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if tracksSourceLinks, navigationResponse.isForMainFrame {
                let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode
                let errorStatus = status.flatMap { $0 >= 400 ? $0 : nil }
                if model.httpErrorStatus != errorStatus { model.httpErrorStatus = errorStatus }
                if !navigationResponse.canShowMIMEType {
                    timeoutTask?.cancel()
                    model.isLoading = false
                    model.loadError = "当前网页格式无法显示"
                }
            }
            decisionHandler(navigationResponse.canShowMIMEType ? .allow : .cancel)
        }

        private func sourceLink(for action: WKNavigationAction) -> URL? {
            // iOS WebKit requires a user gesture for a script to open a new window.
            let opensWindow = action.targetFrame == nil && action.sourceFrame.isMainFrame && action.navigationType == .other
            guard tracksSourceLinks, action.request.httpMethod == "GET",
                  action.navigationType == .linkActivated || action.navigationType == .backForward || opensWindow,
                  let url = action.request.url, let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { return nil }
            return url
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.targetFrame?.isMainFrame == true {
                pendingSourceLink = sourceLink(for: navigationAction)
            }
            if isWeiboLoginURL(navigationAction.request.url) {
                Task { @MainActor in
                    if let current = webView.url, !isWeiboLoginURL(current) {
                        model.rememberReturnURL(current)
                    }
                }
                decisionHandler(.allow)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                if let url = sourceLink(for: navigationAction) { model.selectedDocumentURL = url }
                webView.load(navigationAction.request)
            }
            return nil
        }
    }
}

private struct StoredWebCookie: Codable, Hashable {
    let domain: String
    let expirationDate: Double?
    let httpOnly: Bool?
    let name: String
    let path: String
    let secure: Bool?
    let value: String

    init(
        domain: String,
        expirationDate: Double?,
        httpOnly: Bool?,
        name: String,
        path: String,
        secure: Bool?,
        value: String
    ) {
        self.domain = domain
        self.expirationDate = expirationDate
        self.httpOnly = httpOnly
        self.name = name
        self.path = path
        self.secure = secure
        self.value = value
    }

    init(cookie: HTTPCookie) {
        domain = cookie.domain
        expirationDate = cookie.expiresDate?.timeIntervalSince1970
        httpOnly = cookie.isHTTPOnly
        name = cookie.name
        path = cookie.path
        secure = cookie.isSecure
        value = cookie.value
    }

    var httpCookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .domain: domain,
            .name: name,
            .path: path,
            .value: value
        ]
        if let expirationDate {
            properties[.expires] = Date(timeIntervalSince1970: expirationDate)
        }
        if secure == true { properties[.secure] = "TRUE" }
        if httpOnly == true { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: properties)
    }
}

enum WeiboSessionCookieStore {
    private static let defaultsKey = "weibo.session.cookies"
    private static let environmentKey = "WEIBO_COOKIES_JSON"
    private static let logoutSuppressedKey = "weibo.session.logoutSuppressed"

    static func store(cookies: [HTTPCookie], defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: logoutSuppressedKey) else { return }
        guard let data = archivedData(for: cookies) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    static func archivedData(for cookies: [HTTPCookie]) -> Data? {
        let weiboCookies = cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            return domain.contains("weibo") || domain.contains("sina")
        }
        guard !weiboCookies.isEmpty,
              let data = try? JSONEncoder().encode(weiboCookies.map(StoredWebCookie.init(cookie:))) else { return nil }
        return data
    }

    static func restoredCookies(from data: Data) -> [HTTPCookie] {
        guard let cookies = try? JSONDecoder().decode([StoredWebCookie].self, from: data) else { return [] }
        return cookies.compactMap(\.httpCookie)
    }

    static func allowPersistence(defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: logoutSuppressedKey)
    }

    static func importFromEnvironmentIfPresent(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        guard !defaults.bool(forKey: logoutSuppressedKey) else { return }
        guard let raw = environment[environmentKey],
              let data = raw.data(using: .utf8),
              (try? JSONDecoder().decode([StoredWebCookie].self, from: data)) != nil else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
        defaults.set(true, forKey: logoutSuppressedKey)
    }

    static func storedCookiesData(defaults: UserDefaults = .standard) -> Data? {
        defaults.data(forKey: defaultsKey)
    }

    @MainActor
    static func install(in store: WKHTTPCookieStore) async {
        let data = importedOrStoredData()
        guard let data,
              let cookies = try? JSONDecoder().decode([StoredWebCookie].self, from: data) else { return }
        var webCookies = cookies.compactMap(\.httpCookie)
        let sharedAuthNames: Set<String> = ["SUB", "SUBP", "SCF", "ALF", "WBPSESS", "XSRF-TOKEN"]
        for domain in [".weibo.com", ".weibo.cn"] {
            webCookies += cookies.compactMap { cookie in
                guard sharedAuthNames.contains(cookie.name) else { return nil }
                return StoredWebCookie(
                    domain: domain,
                    expirationDate: cookie.expirationDate,
                    httpOnly: cookie.httpOnly,
                    name: cookie.name,
                    path: cookie.path,
                    secure: cookie.secure,
                    value: cookie.value
                ).httpCookie
            }
        }
        if let ulv = cookies.first(where: { $0.name == "ULV" }),
           let milliseconds = ulv.value.split(separator: ":").first,
           let loginTime = Int64(milliseconds).map({ $0 / 1_000 }) {
            for domain in [".weibo.com", ".weibo.cn"] {
                webCookies.append(StoredWebCookie(
                    domain: domain,
                    expirationDate: cookies.first(where: { $0.name == "SUB" })?.expirationDate,
                    httpOnly: false,
                    name: "SSOLoginState",
                    path: "/",
                    secure: true,
                    value: String(loginTime)
                ).httpCookie!)
            }
        }
        for cookie in webCookies {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    private static func importedOrStoredData() -> Data? {
        importFromEnvironmentIfPresent()
        return storedCookiesData()
    }
}

private func isWeiboHost(_ host: String?) -> Bool {
    guard let host = host?.lowercased() else { return false }
    return host == "weibo.com" || host.hasSuffix(".weibo.com") || host == "weibo.cn" || host.hasSuffix(".weibo.cn")
}

private func isWeiboLoginURL(_ url: URL?) -> Bool {
    guard let url, let host = url.host?.lowercased() else { return false }
    if host == "passport.weibo.cn" || host.hasSuffix(".passport.weibo.cn") { return true }
    if host == "passport.weibo.com" || host.hasSuffix(".passport.weibo.com") { return true }
    if host == "login.sina.com.cn" || host.hasSuffix(".login.sina.com.cn") { return true }
    return isWeiboHost(host) && url.path.lowercased().contains("login")
}

private final class FeedScrollPositionStore: ObservableObject {
    private var offsets: [FeedSource: CGPoint] = [:]
    private var rowsBelowTop: [FeedSource: [Int: Int]] = [:]
    private var anchors: [FeedSource: Int] = [:]
    private var restoringSources: Set<FeedSource> = []

    func recordRow(_ id: Int, index: Int?, source: FeedSource) {
        rowsBelowTop[source, default: [:]][id] = index
        guard !restoringSources.contains(source) else { return }
        updateAnchor(for: source)
    }

    private func firstVisibleRow(for source: FeedSource) -> Int? {
        rowsBelowTop[source]?.min(by: { $0.value < $1.value })?.key
    }

    private func updateAnchor(for source: FeedSource) {
        if let first = firstVisibleRow(for: source) { anchors[source] = first }
    }

    func removeRow(_ id: Int, source: FeedSource) { rowsBelowTop[source]?[id] = nil }

    func currentAnchor(for source: FeedSource) -> Int? { firstVisibleRow(for: source) ?? anchors[source] }

    func resetRows(for source: FeedSource) {
        rowsBelowTop[source] = nil
        anchors[source] = nil
    }

    func anchorToRestore(for source: FeedSource) -> Int? {
        // The mounted list can retain both its first row and its exact offset.
        guard let anchor = anchors[source], firstVisibleRow(for: source) != anchor else { return nil }
        return anchor
    }

    func setRestoring(_ restoring: Bool, source: FeedSource) {
        if restoring { restoringSources.insert(source) }
        else {
            restoringSources.remove(source)
            updateAnchor(for: source)
        }
    }

    func offset(for source: FeedSource) -> CGPoint? { offsets[source] }
    func save(_ offset: CGPoint, for source: FeedSource) { offsets[source] = offset }
}

private struct SourceScrollOffsetPreserver: UIViewRepresentable {
    let source: FeedSource
    let store: FeedScrollPositionStore

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        if let scrollView = view.enclosingScrollView {
            context.coordinator.update(scrollView: scrollView, source: source, store: store)
        } else {
            DispatchQueue.main.async {
                guard let scrollView = view.enclosingScrollView else { return }
                context.coordinator.update(scrollView: scrollView, source: source, store: store)
            }
        }
    }

    final class Coordinator {
        private weak var scrollView: UIScrollView?
        private var offsetObservation: NSKeyValueObservation?
        private var activeSource: FeedSource?
        private var isRestoring = false
        private var lastOffsetSaveTime: CFTimeInterval = 0

        func update(scrollView: UIScrollView, source: FeedSource, store: FeedScrollPositionStore) {
            if self.scrollView !== scrollView {
                self.scrollView = scrollView
                activeSource = source
                offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                    guard let self, !self.isRestoring, let activeSource = self.activeSource else { return }
                    let now = CACurrentMediaTime()
                    guard now - self.lastOffsetSaveTime >= 0.12 else { return }
                    self.lastOffsetSaveTime = now
                    store.save(scrollView.contentOffset, for: activeSource)
                }
                if let target = store.offset(for: source) {
                    restore(target, in: scrollView)
                }
                return
            }
            guard let activeSource, activeSource != source else { return }

            store.save(scrollView.contentOffset, for: activeSource)
            self.activeSource = source
            let top = CGPoint(
                x: -scrollView.adjustedContentInset.left,
                y: -scrollView.adjustedContentInset.top
            )
            let target = store.offset(for: source) ?? top
            restore(target, in: scrollView)
        }

        private func restore(_ target: CGPoint, in scrollView: UIScrollView) {
            isRestoring = true
            restore(target, in: scrollView, attempt: 0)
        }

        private func restore(_ target: CGPoint, in scrollView: UIScrollView, attempt: Int) {
            DispatchQueue.main.async {
                scrollView.layoutIfNeeded()
                let needsScrollableContent = target.y > -scrollView.adjustedContentInset.top + 1
                let contentIsReady = scrollView.contentSize.height > scrollView.bounds.height + 1
                if needsScrollableContent, !contentIsReady, attempt < 4 {
                    self.restore(target, in: scrollView, attempt: attempt + 1)
                    return
                }
                scrollView.setContentOffset(self.clamped(target, in: scrollView), animated: false)
                self.isRestoring = false
            }
        }

        private func clamped(_ offset: CGPoint, in scrollView: UIScrollView) -> CGPoint {
            let inset = scrollView.adjustedContentInset
            let minX = -inset.left
            let minY = -inset.top
            let maxX = max(minX, scrollView.contentSize.width - scrollView.bounds.width + inset.right)
            let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
            return CGPoint(
                x: min(max(offset.x, minX), maxX),
                y: min(max(offset.y, minY), maxY)
            )
        }
    }
}

private extension UIView {
    var enclosingScrollView: UIScrollView? {
        var view = superview
        while let current = view {
            if let scrollView = current as? UIScrollView { return scrollView }
            view = current.superview
        }
        return nil
    }
}

private struct FeedChromeScrollModifier: ViewModifier {
    let isActive: Bool
    @Binding var isHidden: Bool
    var onScrollActivityChange: ((Bool) -> Void)? = nil
    @State private var tracking = FeedScrollTracking()

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    guard isActive else { return }
                    tracking.isScrollActive = phase.isScrolling
                    if phase == .interacting || !phase.isScrolling { onScrollActivityChange?(phase.isScrolling) }
                    if !phase.isScrolling { resetDirectionTracking() }
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { oldOffset, newOffset in
                    guard isActive else { return }
                    handleOffsetChange(from: oldOffset, to: newOffset)
                }
        } else {
            content.simultaneousGesture(fallbackGesture)
        }
    }

    private var fallbackGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard isActive else { return }
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                let translation = value.translation.height
                defer { tracking.lastGestureTranslation = translation }
                guard let previous = tracking.lastGestureTranslation else {
                    onScrollActivityChange?(true)
                    return
                }
                handleDirectionalDelta(previous - translation)
            }
            .onEnded { _ in
                if tracking.lastGestureTranslation != nil { onScrollActivityChange?(false) }
                tracking.lastGestureTranslation = nil
                resetDirectionTracking()
            }
    }

    private func handleOffsetChange(from oldOffset: CGFloat, to newOffset: CGFloat) {
        if newOffset <= 8 {
            resetDirectionTracking()
            setHidden(false)
            return
        }

        guard tracking.isScrollActive else { return }
        let delta = newOffset - oldOffset
        guard abs(delta) < 80 else {
            resetDirectionTracking()
            return
        }
        handleDirectionalDelta(delta)
    }

    private func handleDirectionalDelta(_ delta: CGFloat) {
        guard abs(delta) >= 0.5 else { return }
        let nextDirection: FeedScrollDirection = delta > 0 ? .towardOlder : .towardNewer

        if tracking.direction != nextDirection {
            tracking.direction = nextDirection
            tracking.directionalTravel = 0
        }
        tracking.directionalTravel += abs(delta)

        switch nextDirection {
        case .towardOlder where tracking.directionalTravel >= 28:
            setHidden(true)
            tracking.directionalTravel = 0
        case .towardNewer where tracking.directionalTravel >= 10:
            setHidden(false)
            tracking.directionalTravel = 0
        default:
            break
        }
    }

    private func resetDirectionTracking() {
        tracking.direction = nil
        tracking.directionalTravel = 0
    }

    private func setHidden(_ hidden: Bool) {
        guard isHidden != hidden else { return }
        isHidden = hidden
    }
}

// Mutations here intentionally do not publish SwiftUI changes while scrolling.
private final class FeedScrollTracking {
    var isScrollActive = false
    var direction: FeedScrollDirection?
    var directionalTravel: CGFloat = 0
    var lastGestureTranslation: CGFloat?
}

private enum FeedScrollDirection {
    case towardOlder
    case towardNewer
}

struct ConditionalTapGestureModifier: ViewModifier {
    let isEnabled: Bool
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.onTapGesture(perform: action)
        } else {
            content
        }
    }
}

private extension FeedSource {
    var iconAsset: String? {
        switch self {
        case .weibo: "WeiboMark"
        case .douyin: "TikTokMark"
        case .baidu: "BaiduMark"
        case .bilibili: "BilibiliMark"
        case .zhihu: "ZhihuMark"
        case .youtube: "YouTubeMark"
        default: nil
        }
    }

    var systemIcon: String {
        switch self {
        case .newYorkTimes: "newspaper.fill"
        case .wechat: "bubble.left.and.bubble.right.fill"
        case .x: "house.fill"
        case .truth: "t.square.fill"
        case .xueqiu: "circle.hexagongrid.fill"
        case .rss: "dot.radiowaves.up.forward"
        case .laozhong: "person.fill"
        case .flash: "bolt.fill"
        case .baidu: "magnifyingglass"
        default: "circle.fill"
        }
    }

    var iconColor: Color {
        switch self {
        case .newYorkTimes: .primary
        case .wechat: Color(red: 0.03, green: 0.76, blue: 0.38)
        case .x, .zhihu, .truth: .blue
        case .xueqiu: Color(red: 0.95, green: 0.32, blue: 0.12)
        case .weibo, .youtube: .red
        case .douyin: .primary
        case .baidu: .blue
        case .bilibili: Color(red: 0.98, green: 0.45, blue: 0.62)
        case .rss: .orange
        case .laozhong: .green
        case .flash: .yellow
        }
    }
}

private struct WeiboFollowingRow: View {
    let post: Post

    private var contentParts: (body: String, context: String?) {
        let content = post.weiboFollowingListContent
        let separators = ["//@","// @"]
        guard let match = separators.compactMap({ separator in
            content.range(of: separator).map { ($0, separator) }
        }).min(by: { $0.0.lowerBound < $1.0.lowerBound }) else {
            return (content, nil)
        }

        let body = content[..<match.0.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let context = content[match.0.lowerBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (body.isEmpty ? "转发微博" : body, context.isEmpty ? nil : context)
    }

    private var visibleImages: [URL] {
        Array(post.weiboFollowingImageURLs.prefix(3))
    }

    var body: some View {
        let content = contentParts
        HStack(alignment: .top, spacing: 10) {
            AvatarView(url: post.avatarURL, name: post.authorName, size: 32)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(post.authorName)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.blue)
                        .lineLimit(1)

                    if let time = post.formattedTime {
                        Text(time)
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }

                if !content.body.isEmpty {
                    InlineEmojiText(
                        text: content.body,
                        emojis: post.weiboInlineEmojis,
                        fontSize: 16,
                        lineSpacing: 4,
                        maximumNumberOfLines: 4,
                        allowsTextSelection: false
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let context = content.context {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "arrow.2.squarepath")
                            .font(.system(size: 11, weight: .medium))
                        InlineEmojiText(
                            text: context,
                            emojis: post.weiboInlineEmojis,
                            fontSize: 13.5,
                            lineSpacing: 2,
                            maximumNumberOfLines: 2,
                            textColor: .tertiaryLabel,
                            allowsTextSelection: false
                        )
                    }
                    .foregroundStyle(.tertiary)
                }

                if !visibleImages.isEmpty {
                    if visibleImages.count == 1, let url = visibleImages.first {
                        WeiboFollowingSingleImage(post: post, url: url)
                    } else {
                        HStack(spacing: 5) {
                            ForEach(visibleImages, id: \.self) { url in
                                RemoteImage(url: url, height: 96, cornerRadius: 5, contentMode: .fill)
                                    .frame(width: 96)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color(uiColor: .systemBackground))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

private struct WeiboFollowingSingleImage: View {
    let post: Post
    let url: URL

    private var availableWidth: CGFloat {
        max(UIScreen.main.bounds.width - 74, 240)
    }

    private var aspectRatio: CGFloat {
        post.weiboImageAspectRatio(for: url) ?? 4 / 3
    }

    private var isLongImage: Bool {
        aspectRatio < 0.6
    }

    private var imageSize: CGSize {
        let safeRatio = min(max(aspectRatio, 0.2), 5)
        if isLongImage {
            return CGSize(width: availableWidth, height: 170)
        }
        if safeRatio < 1 {
            let height = min(220, 180 / safeRatio)
            return CGSize(width: height * safeRatio, height: height)
        }
        return CGSize(
            width: availableWidth,
            height: min(max(availableWidth / safeRatio, 120), 190)
        )
    }

    var body: some View {
        RemoteImage(
            url: url,
            height: imageSize.height,
            cornerRadius: 5,
            contentMode: isLongImage ? .fill : .fit
        )
        .frame(width: imageSize.width)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 5))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("微博配图")
    }
}

private final class XAttributedTextBox {
    let value: AttributedString
    init(_ value: AttributedString) { self.value = value }
}

private struct TruthTimelineRow: View {
    let post: Post
    let date: Date?
    let width: CGFloat
    let openOriginal: (() -> Void)?

    private var time: String? {
        date?.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) ?? post.formattedTime
    }

    private var videoAspectRatio: CGFloat {
        guard let video = post.videos?.first,
              let width = video.width, let height = video.height,
              width > 0, height > 0 else { return 16 / 9 }
        return CGFloat(width) / CGFloat(height)
    }

    private var videoPosterURL: URL? {
        guard let poster = post.videoPoster,
              poster != "https://truthsocial.com/icons/missing.png" else { return nil }
        return MediaURL.image(poster)
    }

    var body: some View {
        let videoURL = post.videoURLs.first
        let hasImagePreview = !post.feedImageURLs.isEmpty || (videoURL == nil && post.previewURL != nil)
        let isMediaOnly = post.isTruthMediaPlaceholder
        VStack(alignment: .leading, spacing: 6) {
            if let time {
                sourceText {
                    Text(time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !isMediaOnly {
                TruthLocalTranslationView(post: post, openOriginal: openOriginal)
                    .font(.body)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let videoURL {
                let ratio = videoAspectRatio
                let videoWidth = min(width, 360 * ratio)
                XVideoPlayerView(
                    url: videoURL,
                    thumbnailURL: videoPosterURL,
                    generatesThumbnailWhenMissing: false
                )
                .id(videoURL)
                .frame(width: videoWidth, height: videoWidth / ratio)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxWidth: .infinity)
            } else if post.videos?.isEmpty == false {
                sourceText { Label("视频帖", systemImage: "video") }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if isMediaOnly, !hasImagePreview {
                sourceText { Label("图片帖", systemImage: "photo") }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if hasImagePreview {
                PostMediaGrid(
                    post: post,
                    usesFeedSizedImages: true,
                    singleImageMaxHeight: 320,
                    multiImageHeight: 146,
                    availableWidth: width,
                    displaysVideoPlayer: false,
                    onImageTap: openOriginal,
                    imageTapLabel: "在应用内打开原文网站"
                )
                .disabled(openOriginal == nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .background {
            if let openOriginal {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: openOriginal)
            }
        }
    }

    @ViewBuilder
    private func sourceText<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if let openOriginal {
            Button(action: openOriginal) {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("在应用内打开原文网站")
        } else {
            content()
        }
    }
}

struct NewsCardView: View, Equatable {
    private static let xTimelineCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 300
        return cache
    }()
    private static let xAttributedTextCache: NSCache<NSString, XAttributedTextBox> = {
        let cache = NSCache<NSString, XAttributedTextBox>()
        cache.countLimit = 300
        return cache
    }()
    let post: Post
    var rssAvatarURL: URL? = nil
    var usesWeChatStyle = false
    var isFeaturedBilibili = false
    var isExpandedFlash = false
    var onOpen: (() -> Void)?
    var body: some View {
        if post.isHotTopic { hotTopicCard }
        else if post.isFlash { flashCard }
        else if post.isBilibili { bilibiliCard }
        else if post.isNewYorkTimes { newYorkTimesCard }
        else if post.isYouTube { youtubeCard }
        else if post.isXueqiu { xueqiuCard }
        else if usesWeChatStyle { weChatCard }
        else if post.isRSS { rssCard }
        else if post.sourceName == "知乎" { zhihuCard }
        else if post.sourceName == "X" { xCard }
        else { socialCard }
    }

    static let xHorizontalInset: CGFloat = 18
    var xTimelineWidth: CGFloat? = nil
    var keepsXBodyLanguageWhileVisible = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.post == rhs.post && lhs.xTimelineWidth == rhs.xTimelineWidth
            && lhs.keepsXBodyLanguageWhileVisible == rhs.keepsXBodyLanguageWhileVisible
            && lhs.rssAvatarURL == rhs.rssAvatarURL && lhs.usesWeChatStyle == rhs.usesWeChatStyle
            && lhs.isFeaturedBilibili == rhs.isFeaturedBilibili && lhs.isExpandedFlash == rhs.isExpandedFlash
    }

    private var xCard: some View {
        let content = xTimelineContent
        let width = xTimelineWidth ?? UIScreen.main.bounds.width - Self.xHorizontalInset * 2
        return VStack(alignment: .leading, spacing: 11) {
            if let attribution = post.xRepostAttributionText {
                Label(attribution, systemImage: "arrow.2.squarepath")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            xAuthorHeader
                .contentShape(Rectangle())
                .onTapGesture { onOpen?() }
                .accessibilityIdentifier("feed-x-author-\(post.id)")

            if !content.isEmpty {
                XTimelineBody(
                    content: xRichText(content),
                    translationPending: keepsXBodyLanguageWhileVisible
                        ? post.needsXTranslation && LocalTranslatedText.chineseText(post.contentZH) == nil
                        : nil,
                    onOpen: onOpen
                )
            }

            if let reply = post.xReplyContext, let replyText = reply.displayText {
                XReplyContextCard(reply: reply, text: replyText, isTimeline: true)
                    .contentShape(Rectangle())
                    .onTapGesture { onOpen?() }
            }

            if post.images?.isEmpty == false || post.videos?.isEmpty == false || post.xQuotedPost != nil {
                XFeedMediaView(post: post, timelineWidth: width, onOpenQuote: onOpen)
            }

            FeedEngagementRow(post: post, showsTimelineActions: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Self.xHorizontalInset)
        .padding(.top, 15)
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
    }

    private struct XTimelineBody: View {
        let content: Text
        let translationPending: Bool?
        let onOpen: (() -> Void)?
        @State private var visibleOriginal: Text?

        var body: some View {
            (visibleOriginal ?? content)
                .font(.system(size: 16))
                .lineSpacing(3)
                .lineLimit(8)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .onTapGesture { onOpen?() }
                .accessibilityAction(named: Text("打开帖子详情")) { onOpen?() }
                .onAppear {
                    visibleOriginal = translationPending == true ? content : nil
                }
                .onChange(of: translationPending != nil) {
                    // Keep a visible original stable when its translation arrives late.
                    visibleOriginal = translationPending == true ? content : nil
                }
                .onDisappear {
                    visibleOriginal = nil
                }
        }
    }

    private var xAuthorHeader: some View {
        HStack(spacing: 10) {
            AvatarView(
                url: post.avatarURL,
                name: post.authorName,
                size: 38,
                cornerRadius: xAvatarCornerRadius
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(post.authorName)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)

                    XAuthorVerificationBadge(handle: post.authorHandle, reported: post.user?.verified)
                        .font(.system(size: 12))
                        .foregroundStyle(xVerificationColor)
                }
                if let handle = post.authorHandle {
                    Text(handle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if let time = post.formattedTime {
                Text(time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var xTimelineContent: String {
        let key = NSString(string: "\(post.hasTranslation ? 1 : 0)|\(post.displayContent)")
        if let cached = Self.xTimelineCache.object(forKey: key) {
            return cached as String
        }
        let value = XPostTextFormatter.timelineText(post.displayContent)
        Self.xTimelineCache.setObject(value as NSString, forKey: key, cost: value.utf8.count)
        return value
    }

    private func xRichText(_ value: String) -> Text {
        let cacheKey = value as NSString
        if let cached = Self.xAttributedTextCache.object(forKey: cacheKey) {
            return Text(cached.value)
        }
        var attributed = AttributedString(value)
        let source = value as NSString
        let pattern = #"\$[A-Za-z][A-Za-z0-9.]{0,9}|https?://[^\s]+"#
        let matches = (try? NSRegularExpression(pattern: pattern)
            .matches(in: value, range: NSRange(location: 0, length: source.length))) ?? []

        for match in matches {
            guard let stringRange = Range(match.range, in: value),
                  let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(stringRange.upperBound, within: attributed) else { continue }
            let range = lower..<upper
            attributed[range].foregroundColor = .blue
            let token = String(value[stringRange])
            if token.hasPrefix("http"), let url = URL(string: token) {
                attributed[range].link = url
            }
        }
        Self.xAttributedTextCache.setObject(XAttributedTextBox(attributed), forKey: cacheKey)
        return Text(attributed)
    }

    private var xVerificationColor: Color {
        let type = post.user?.verifiedType?.lowercased() ?? ""
        return type.contains("business") || type.contains("government") ? .yellow : .blue
    }

    private var xAvatarCornerRadius: CGFloat {
        let type = post.user?.verifiedType?.lowercased() ?? ""
        let usesOrganizationShape = type.contains("business")
            || type.contains("government")
            || type.contains("organization")
        return usesOrganizationShape ? 10 : 19
    }

    private var xueqiuCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            xueqiuTextContent

            if !post.videoURLs.isEmpty || !post.xueqiuUnplacedImageURLs.isEmpty {
                PostMediaGrid(
                    post: post,
                    imageURLs: post.xueqiuUnplacedImageURLs,
                    singleImageMaxHeight: 220,
                    singleImageContentMode: .fit,
                    multiImageHeight: 148,
                    availableWidth: max(UIScreen.main.bounds.width - 32, 240),
                    videoContentMode: .fit,
                    videoMaxHeight: 360
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("xueqiu-feed-card-\(post.id)")
        .accessibilityLabel("打开雪球帖子详情")
        .accessibilityAddTraits(.isButton)
    }

    private var xueqiuTextContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                AvatarView(url: post.avatarURL, name: post.authorName, size: 32)
                Text(post.authorName)
                    .accessibilityIdentifier("feed-xueqiu-author-\(post.id)")
                    .font(.system(size: 15.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.55, blue: 0.18))
                    .fixedSize()
                if let time = post.formattedTime {
                    Text("修改于\(time)")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let emoji = post.xueqiuStandaloneInlineEmoji {
                InlineEmojiImage(emoji: emoji)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if !post.xueqiuBodyInlineEmojis.isEmpty {
                InlineEmojiText(
                    text: post.xueqiuBodyContent,
                    emojis: post.xueqiuBodyInlineEmojis,
                    fontSize: 17,
                    lineSpacing: 8,
                    maximumNumberOfLines: post.hasXueqiuFeedMedia ? 5 : 8,
                    allowsTextSelection: false
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                xueqiuRichText(post.xueqiuBodyContent, links: post.xueqiuBodyLinks)
                    .font(.system(size: 17))
                    .lineSpacing(8)
                    .lineLimit(post.hasXueqiuFeedMedia ? 5 : 8)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !post.xueqiuBodyImageURLs.isEmpty {
                PostMediaGrid(
                    post: post,
                    imageURLs: post.xueqiuBodyImageURLs,
                    singleImageMaxHeight: 260,
                    availableWidth: max(UIScreen.main.bounds.width - 32, 240),
                    cornerRadius: 8,
                    displaysVideoPlayer: false
                )
            }

            if let quoteBody = post.xueqiuQuoteBody {
                VStack(alignment: .leading, spacing: 12) {
                    (Text(post.xueqiuQuoteAuthor.map { "@\($0)： " } ?? "")
                        .foregroundStyle(Color.blue) + xueqiuRichText(quoteBody, links: post.xueqiuQuoteLinks))
                        .font(.system(size: 15.5))
                        .lineSpacing(6)
                        .lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !post.xueqiuQuoteImageURLs.isEmpty {
                        PostMediaGrid(
                            post: post,
                            imageURLs: post.xueqiuQuoteImageURLs,
                            singleImageMaxHeight: 240,
                            availableWidth: max(UIScreen.main.bounds.width - 58, 220),
                            cornerRadius: 7,
                            displaysVideoPlayer: false
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 13)
                .padding(.vertical, 12)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func xueqiuRichText(_ value: String, links: [XueqiuTextLink] = []) -> Text {
        let nsValue = value as NSString
        let matches = (try? NSRegularExpression(pattern: #"@[^\s:：，,。/]+|\$[^$\n]{2,40}\$"#)
            .matches(in: value, range: NSRange(location: 0, length: nsValue.length))) ?? []
        var attributed = AttributedString(value)
        for match in matches {
            guard let stringRange = Range(match.range, in: value),
                  let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(stringRange.upperBound, within: attributed) else { continue }
            let token = nsValue.substring(with: match.range)
            attributed[lower..<upper].foregroundColor = token.hasPrefix("$")
                ? Color(red: 0.95, green: 0.28, blue: 0.10)
                : Color.blue
        }

        var searchLocation = 0
        // Keep links visually distinct in the feed without installing a competing tap recognizer.
        // Links remain interactive in PostDetailView after the row's single tap opens the detail.
        for link in links where !link.label.isEmpty {
            let searchRange = NSRange(location: searchLocation, length: nsValue.length - searchLocation)
            let range = nsValue.range(of: link.label, options: [], range: searchRange)
            guard range.location != NSNotFound,
                  let stringRange = Range(range, in: value),
                  let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(stringRange.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].foregroundColor = .blue
            attributed[lower..<upper].underlineStyle = .single
            searchLocation = range.location + range.length
        }
        return Text(attributed)
    }

    private var zhihuCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(post.zhihuQuestionTitle)
                .accessibilityIdentifier("feed-zhihu-question-\(post.id)")
                .font(.system(size: 17, weight: .semibold))
                .lineSpacing(2)
                .lineLimit(3)
                .multilineTextAlignment(.leading)

            HStack(spacing: 8) {
                AvatarView(url: post.zhihuAnswerAvatarURL, name: post.zhihuAnswerAuthorName, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(post.zhihuAnswerAuthorName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    if let headline = post.zhihuAnswerAuthorHeadline {
                        Text(headline)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                zhihuMetrics
                ZhihuBookmarkButton(postID: post.id)
                zhihuMenu
            }

            Text(post.zhihuCompactAnswerPreview)
                .font(.system(size: 14))
                .foregroundStyle(.primary.opacity(0.88))
                .lineSpacing(3)
                .lineLimit(post.hasZhihuAnswer ? 4 : 3)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(post.hasZhihuAnswer ? "高赞回答，\(post.zhihuCompactAnswerPreview)" : post.zhihuCompactAnswerPreview)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var zhihuHotLine: some View {
        if let hotMeta = post.zhihuHotMeta {
            HStack(spacing: 5) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.secondary.opacity(0.72))
                Text(hotMeta)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        } else if let topic = post.zhihuTopicLabel {
            Text(topic)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.blue)
        }
    }

    @ViewBuilder private var zhihuMetrics: some View {
        let votes = post.meta?.zhihuAnswerVoteupCount
        let comments = post.meta?.zhihuAnswerCommentCount
        if votes != nil || comments != nil {
            Text([
                votes.map { "赞同 \($0.formattedFeedCount)" },
                comments.map { "\($0.formattedFeedCount) 评论" }
            ].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            Text([
                post.zhihuAnswerCount.map { "\($0) 回答" },
                post.formattedTime
            ].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var zhihuMenu: some View {
        if let link = post.linkURL {
            Menu {
                Link(destination: link) {
                    Label("打开知乎原文", systemImage: "safari")
                }
                ShareLink(item: link) {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .tint(.secondary)
            .accessibilityLabel("更多操作")
        }
    }

    private var hotTopicCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(post.feedRank.map(String.init) ?? "–")
                .font(.system(size: 17, weight: .bold, design: .rounded)).italic()
                .foregroundStyle((post.feedRank ?? 99) <= 3 ? .orange : .secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                LocalTranslatedText(original: post.feedOriginalTitle, serverChinese: post.feedChineseTitle, enabled: post.isRSS, field: .title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                if post.source != FeedSource.douyin.rawValue,
                   let summary = post.displaySummary,
                   !summary.isEmpty {
                    Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if let meta = post.formattedTime {
                Text(meta.replacingOccurrences(of: "第 \(post.feedRank ?? 0) 名 · ", with: ""))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
    }

    private var flashCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(post.formattedTime ?? "--:--")
                .font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .trailing)
                .padding(.top, 2)

            VStack(spacing: 0) {
                Circle()
                    .fill(isImportantFlash ? Color.orange : Color.accentColor)
                    .frame(width: 7, height: 7)
                    .overlay {
                        Circle()
                            .stroke((isImportantFlash ? Color.orange : Color.accentColor).opacity(0.18), lineWidth: 5)
                    }
                    .padding(.top, 7)

                Rectangle()
                    .fill(Color.secondary.opacity(0.16))
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                    .padding(.top, 7)
            }
            .frame(width: 10)

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Text(flashCategory)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isImportantFlash ? Color.orange : Color.accentColor)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(
                            (isImportantFlash ? Color.orange : Color.accentColor).opacity(0.10),
                            in: Capsule()
                        )

                    Text(post.authorName)
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)

                    if let aggregationLabel = flashAggregationLabel {
                        Label(aggregationLabel, systemImage: "square.stack.3d.up.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Text(post.displayContent)
                    .font(.system(size: 16, weight: isImportantFlash ? .medium : .regular))
                    .lineSpacing(4)
                    .lineLimit(isExpandedFlash ? nil : 4)
                    .multilineTextAlignment(.leading)

                if post.displayContent.count > 90 {
                    HStack(spacing: 4) {
                        Text(isExpandedFlash ? "收起" : "展开全文")
                        Image(systemName: isExpandedFlash ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.blue)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 12)
        .padding(.trailing, 16)
        .padding(.top, 15)
        .padding(.bottom, 16)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var isImportantFlash: Bool {
        post.tagNames.contains("重要")
    }

    private var flashAggregationLabel: String? {
        let platformCount = post.meta?.flashPlatformCount ?? 1
        let similarCount = post.meta?.flashSimilarCount ?? 1
        guard platformCount > 1 || similarCount > 1 else { return nil }

        var parts: [String] = []
        if platformCount > 1 { parts.append("\(platformCount) 个平台发布") }
        if similarCount > 1 { parts.append("合并 \(similarCount) 条") }
        return parts.joined(separator: " · ")
    }

    private var flashCategory: String {
        switch post.meta?.flashCategory {
        case "tech": "AI科技"
        case "equity": "股票"
        case "commodity": "商品"
        case "company": "公司"
        case "geopolitical": "国际"
        case "other": "综合"
        case "policy": "政策"
        default: "快讯"
        }
    }

    private var socialCard: some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(url: post.avatarURL, name: post.authorName, size: 44)

            VStack(alignment: .leading, spacing: 8) {
                socialHeader

                Text(post.displayContent)
                    .font(.system(size: 17, weight: .regular))
                    .lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .lineLimit(12)
                    .fixedSize(horizontal: false, vertical: true)

                PostMediaGrid(
                    post: post,
                    availableWidth: max(UIScreen.main.bounds.width - 78, 240)
                )

                FeedEngagementRow(
                    post: post,
                    showsOnlyLikeAndBookmark: false
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var socialHeader: some View {
        HStack(spacing: 4) {
            Text(post.authorName)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if post.sourceName == "X" {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.blue)
            }
            if let handle = post.authorHandle {
                Text(handle).lineLimit(1)
            }
            if let time = post.formattedTime {
                Text("· \(time)").lineLimit(1)
            }
            Spacer(minLength: 4)
            if let score = post.score, score > 0 {
                Text(score.formatted(.number.precision(.fractionLength(1))))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(score >= 8 ? .green : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08), in: Capsule())
            }
            if post.sourceName != "X" {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 15))
        .foregroundStyle(.secondary)
    }

    private var bilibiliCard: some View {
        Group {
            if isFeaturedBilibili {
                bilibiliFeaturedCard
            } else {
                bilibiliCompactCard
            }
        }
        .contentShape(Rectangle())
    }

    private var bilibiliFeaturedCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let image = post.previewURL {
                RemoteImage(url: image, height: 194, cornerRadius: 8)
                    .frame(maxWidth: .infinity)
            }

            Text(post.bilibiliTitle)
                .font(.system(size: 19, weight: .bold))
                .lineSpacing(4)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 9) {
                AvatarView(url: post.avatarURL, name: post.authorName, size: 34)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(post.authorName)
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(1)
                        if let time = post.formattedTime {
                            Text(time).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    bilibiliMetrics
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
    }

    private var bilibiliCompactCard: some View {
        HStack(alignment: .top, spacing: 12) {
            if let image = post.previewURL {
                RemoteImage(url: image, targetWidth: 146, height: 94, cornerRadius: 7)
                    .frame(width: 146)
            }

            VStack(alignment: .leading, spacing: 9) {
                Text(post.bilibiliTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .lineSpacing(3)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                HStack(spacing: 7) {
                    AvatarView(url: post.avatarURL, name: post.authorName, size: 24)
                    Text(post.authorName)
                        .lineLimit(1)
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    bilibiliMetrics
                    Spacer(minLength: 0)
                    if let time = post.formattedTime {
                        Text(time).lineLimit(1)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 94, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var bilibiliMetrics: some View {
        HStack(spacing: 12) {
            if let views = post.meta?.metrics?.views {
                Label(views.formattedFeedCount, systemImage: "play")
            }
            if let replies = post.meta?.metrics?.replies {
                Label(replies.formattedFeedCount, systemImage: "text.bubble")
            }
        }
        .labelStyle(.titleAndIcon)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }

    private var youtubeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let cover = post.youtubeCoverURL {
                let size = ImageLoader.youtubeCardCoverSize(screenWidth: UIScreen.main.bounds.width)
                RemoteImage(
                    url: cover,
                    targetWidth: size.width,
                    height: size.height,
                    cornerRadius: 9,
                    contentMode: .fill
                )
            }

            LocalTranslatedText(original: post.feedOriginalTitle, serverChinese: post.feedChineseTitle, enabled: post.isRSS, field: .title)
                .font(.system(size: 15, weight: .semibold))
                .lineSpacing(2)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 8) {
                AvatarView(url: post.avatarURL, name: post.authorName, size: 24)
                Text(post.authorName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if let time = post.formattedTime {
                    Text("· \(time)")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var rssCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                AvatarView(
                    url: rssAvatarURL ?? post.rssCardAvatarURL,
                    name: post.rssCardSourceName,
                    size: 25
                )
                Text(post.rssCardSourceName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.blue)
                    .lineLimit(1)
                if let time = post.formattedTime {
                    Text("· \(time)")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if let score = post.score, score > 0 {
                    Text(score.formatted(.number.precision(.fractionLength(1))))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.08), in: Capsule())
                }
            }

            LocalTranslatedText(original: post.feedOriginalTitle, serverChinese: post.feedChineseTitle, enabled: post.isRSS, field: .title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .lineSpacing(1)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            let excerpt = post.rssListContent
            if !excerpt.isEmpty {
                LocalTranslatedText(original: excerpt, field: .summary)
                    .font(.system(size: 14.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private var weChatCard: some View {
        HStack(alignment: .top, spacing: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    AvatarView(url: post.avatarURL, name: post.authorName, size: 25)
                    Text(post.authorName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let time = post.formattedTime {
                        Text("· \(time)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color(uiColor: .tertiaryLabel))
                            .lineLimit(1)
                    }
                }

                LocalTranslatedText(original: post.feedOriginalTitle, serverChinese: post.feedChineseTitle, enabled: post.isRSS, field: .title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineSpacing(3)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)

            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let previewURL = post.weChatCardPreviewURL {
                let size = ImageLoader.weChatCardCoverSize
                RemoteImage(url: previewURL, targetWidth: size.width, height: size.height, cornerRadius: 10)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var newYorkTimesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            LocalTranslatedText(original: post.feedOriginalTitle, serverChinese: post.feedChineseTitle, enabled: post.isRSS, field: .title)
                .font(.system(size: 21, weight: .bold, design: .serif))
                .lineSpacing(2)
                .multilineTextAlignment(.leading)

            if post.newYorkTimesFeedExcerpt != post.displayTitle {
                LocalTranslatedText(original: post.newYorkTimesFeedExcerpt, field: .summary)
                    .font(.system(size: 15, weight: .regular, design: .serif))
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .lineLimit(5)
                    .multilineTextAlignment(.leading)
            }

            PostMediaGrid(post: post, onImageTap: onOpen)

            HStack(spacing: 5) {
                if post.authorName != "RSS" && post.authorName != "纽约时报中文网 国际纵览" {
                    Text(post.authorName.uppercased())
                }
                if let time = post.formattedTime {
                    Text("· \(time)")
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

}

private struct ZhihuBookmarkButton: View {
    let postID: Int
    @State private var isBookmarked: Bool

    init(postID: Int) {
        self.postID = postID
        _isBookmarked = State(initialValue: ZhihuBookmarkStore.contains(postID))
    }

    var body: some View {
        Button {
            isBookmarked = ZhihuBookmarkStore.toggle(postID)
        } label: {
            Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                .font(.system(size: 15))
                .foregroundStyle(isBookmarked ? Color.blue : Color.secondary)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isBookmarked ? "取消收藏" : "收藏")
        .sensoryFeedback(.success, trigger: isBookmarked)
    }
}

private enum ZhihuBookmarkStore {
    private static let key = "zhihu.bookmarkedPostIDs"

    static func contains(_ postID: Int) -> Bool {
        Set(UserDefaults.standard.array(forKey: key) as? [Int] ?? []).contains(postID)
    }

    @discardableResult
    static func toggle(_ postID: Int) -> Bool {
        var values = Set(UserDefaults.standard.array(forKey: key) as? [Int] ?? [])
        if values.contains(postID) {
            values.remove(postID)
        } else {
            values.insert(postID)
        }
        UserDefaults.standard.set(values.sorted(), forKey: key)
        return values.contains(postID)
    }
}

#Preview { NewsFeedView() }

struct XFeedDeviceTranslations: View {
    let model: NewsFeedViewModel
    let post: Post
    let displayed: Post

    var body: some View {
        if displayed.needsXTranslation, let input = model.xDeviceBodySource(for: post) {
            XDeviceTranslation(
                tweetID: input.id, original: input.text, sourceLanguage: input.language,
                replyContext: displayed.xReplyContext?.text
            ) { text in
                model.applyXDeviceBody(text, to: post.id)
            }
        }
        if displayed.needsXQuotedTranslation, let quote = displayed.meta?.quotedTweet,
           let id = quote.id, let original = quote.originalText {
            XDeviceTranslation(tweetID: id, original: original) { text in
                model.applyXDeviceQuote(text, to: post.id)
            }
        }
        if displayed.needsXReplyContextTranslation, let reply = displayed.xReplyContext,
           let id = reply.id ?? displayed.meta?.inReplyToStatusID, let original = reply.text {
            XDeviceTranslation(tweetID: id, original: original) { text in
                model.applyXDeviceReply(text, to: post.id, reply: reply)
            }
        }
    }
}
