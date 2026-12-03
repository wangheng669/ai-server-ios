import SwiftUI

private enum CompanyNewsSentiment: String {
    case positive, negative, neutral, uncertain
    var title: String {
        switch self {
        case .positive: "正面"
        case .negative: "负面"
        case .neutral: "中性"
        case .uncertain: "待判断"
        }
    }
}

struct CompanyNewsCompany: Codable, Identifiable, Hashable {
    let id: String
    let name: String
}

struct CompanyNewsLogo: View {
    let company: CompanyNewsCompany
    let size: CGFloat

    private var asset: String? {
        switch company.id {
        case "google": "TodayCompanyGoogle"
        case "openai": "TodayCompanyOpenAI"
        case "nvidia": "TodayCompanyNVIDIA"
        default: nil
        }
    }

    var body: some View {
        Group {
            if let asset {
                Image(asset)
                    .renderingMode(company.id == "openai" ? .template : .original)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "building.2")
                    .resizable()
                    .scaledToFit()
            }
        }
        .foregroundStyle(.primary)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct CompanyNewsPicker: View {
    let companies: [CompanyNewsCompany]?
    let error: String?
    let select: (CompanyNewsCompany) -> Void
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("选择公司")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)

            if let companies, !companies.isEmpty {
                ViewThatFits(in: .vertical) {
                    options(companies).fixedSize(horizontal: false, vertical: true)
                    ScrollView { options(companies) }
                }
                .frame(maxHeight: 276)
            } else if let error {
                Button(action: retry) {
                    Label(error + "，点按重试", systemImage: "arrow.clockwise")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 9)
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 8) {
                    if companies == nil { ProgressView().controlSize(.small) }
                    Text(companies == nil ? "正在读取公司" : "暂无公司")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
                .padding(.horizontal, 9)
            }
        }
        .padding(5)
        .frame(width: 180)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(InvestmentDesign.divider.opacity(0.8), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.10), radius: 12, y: 5)
        .accessibilityIdentifier("feed-x-company-menu")
    }

    private func options(_ companies: [CompanyNewsCompany]) -> some View {
        VStack(spacing: 2) {
            ForEach(companies) { company in
                Button { select(company) } label: {
                    HStack(spacing: 9) {
                        CompanyNewsLogo(company: company, size: 19)
                            .frame(width: 28, height: 28)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 7))
                        Text(company.name)
                            .font(.subheadline)
                    }
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("feed-company-\(company.id)")
            }
        }
    }
}

struct CompanyNewsPage: Codable, Equatable {
    let items: [CompanyNewsItem]
    let hasMore: Bool
    let nextCursor: String
    var continuation: String? { hasMore && !nextCursor.isEmpty ? nextCursor : nil }
    enum CodingKeys: String, CodingKey { case items; case hasMore = "has_more"; case nextCursor = "next_cursor" }
}
struct CompanyNewsItem: Codable, Sendable, Identifiable, Equatable {
    let id: Int64
    let translationPostID: Int?
    let quoteContent: String
    let replyContent: String
    let articleID: String
    let source: String
    let sourceURL: String
    let title: String
    let originalContent: String
    let contentZH: String
    let authorName: String
    let authorHandle: String
    let avatarURL: String
    let publishedAt: String
    let companies: [String: String]
    let sentiment: String
    enum CodingKeys: String, CodingKey {
        case id, source, title, companies, sentiment
        case translationPostID = "translation_post_id"
        case quoteContent = "quote_content", replyContent = "reply_content"
        case articleID = "article_id", sourceURL = "source_url"
        case originalContent = "original_content", contentZH = "content_zh", authorName = "author_name"
        case authorHandle = "author_handle", avatarURL = "avatar_url", publishedAt = "published_at"
    }

    fileprivate var sourceWebURL: URL? {
        guard let url = URL(string: sourceURL), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    fileprivate func companySentiment(for id: String) -> CompanyNewsSentiment? {
        guard let decision = companies[id] else { return nil }
        if decision == "related" { return .uncertain }
        return CompanyNewsSentiment(rawValue: decision)
    }

    fileprivate var xTweetID: String? {
        guard source == "x", !articleID.isEmpty, articleID.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return articleID
    }

    fileprivate func usesXBodyForTitle(_ heading: String) -> Bool {
        guard source == "x", !originalContent.isEmpty else { return false }
        if heading.isEmpty || heading == originalContent { return true }
        let body = Self.singleLine(originalContent)
        let bodyWithoutMentions = body.hasPrefix("@")
            ? body.replacingOccurrences(of: #"^(?:@[A-Za-z0-9_]+ +)+"#, with: "", options: .regularExpression)
            : nil
        func matches(_ text: String) -> Bool {
            let excerpt = Self.singleLine(text)
            if excerpt == body || excerpt == bodyWithoutMentions { return true }
            guard excerpt.hasSuffix("…"), excerpt != "…" else { return false }
            let prefix = String(excerpt.dropLast())
            return body.hasPrefix(prefix) || bodyWithoutMentions?.hasPrefix(prefix) == true
        }
        // A repost's stored body may include the attribution or just the original text.
        return matches(heading) || (heading != title && matches(title))
    }

    fileprivate static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    fileprivate var displayContentIdentity: String? {
        guard originalContent.count >= 40 else { return nil }
        func normalize(_ value: String) -> String {
            XPostTextFormatter.simplifiedChinese(value)
                .replacingOccurrences(of: "zh.cn.nikkei.com/", with: "cn.nikkei.com/")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let author = authorHandle.isEmpty ? authorName : authorHandle
        guard !author.isEmpty else { return nil }
        return [source, author.lowercased(), String(publishedAt.prefix(10)), normalize(originalContent), normalize(quoteContent), normalize(replyContent)].joined(separator: "\u{1f}")
    }

}

private struct CompanyNewsRow: Identifiable, Sendable {
    let item: CompanyNewsItem
    let publishedAt: Date?
    let displayTitle: String
    let authorName: String
    let displayAuthor: String
    let isRepost: Bool
    let usesXBodyForTitle: Bool
    let xTranslationKey: String?
    var id: Int64 { item.id }
    var showsTimelineBody: Bool { item.source == "x" && !item.originalContent.isEmpty }
    var authorHandle: String? {
        guard item.source == "x", !item.authorHandle.isEmpty else { return nil }
        return item.authorHandle.hasPrefix("@") ? item.authorHandle : "@" + item.authorHandle
    }

    init(_ item: CompanyNewsItem) {
        self.item = item
        publishedAt = GoogleSignalDateParser.date(from: item.publishedAt)
        let repost = item.source == "x" ? Post.xRepost(in: item.title) : nil
        let heading = (repost.map { String($0.body) } ?? item.title).trimmingCharacters(in: .whitespacesAndNewlines)
        displayTitle = heading.isEmpty ? String(item.originalContent.prefix(100)) : heading
        let author = item.authorName.isEmpty ? item.authorHandle : item.authorName
        authorName = author.isEmpty ? item.source : author
        isRepost = repost != nil
        if let repost {
            displayAuthor = author.isEmpty ? "原帖 @\(repost.handle)" : "\(author) 转发 · 原帖 @\(repost.handle)"
        } else {
            displayAuthor = authorName
        }
        usesXBodyForTitle = item.usesXBodyForTitle(heading)
        xTranslationKey = item.xTweetID.map { FeedTranslationCache.xKey(tweetID: $0, original: item.originalContent) }
    }
}

private struct CompanyNewsDisplayList: Sendable {
    private(set) var items: [CompanyNewsRow] = []
    private var ids = Set<Int64>()
    private var urls = Set<String>()
    private var contents = Set<String>()
    private var suppressedPageURLs = Set<String>()
    private var suppressedPageContents = Set<String>()

    func contains(_ id: Int64) -> Bool { ids.contains(id) }

    mutating func append(_ candidates: [CompanyNewsItem]) {
        let isLaterPage = !items.isEmpty
        for item in candidates {
            guard !ids.contains(item.id) else { continue }
            if !item.sourceURL.isEmpty, urls.contains(item.sourceURL) {
                if isLaterPage { suppressedPageURLs.insert(item.sourceURL) }
                continue
            }
            let content = item.displayContentIdentity
            if let content, contents.contains(content) {
                if isLaterPage { suppressedPageContents.insert(content) }
                continue
            }
            ids.insert(item.id)
            if !item.sourceURL.isEmpty { urls.insert(item.sourceURL) }
            if let content { contents.insert(content) }
            items.append(CompanyNewsRow(item))
        }
    }
    func appending(_ candidates: [CompanyNewsItem]) async -> Self {
        var updated = self
        updated.append(candidates)
        return updated
    }

    func replacingFirstPage(_ previous: Self, with revised: Self) -> Self? {
        guard previous.items.elementsEqual(revised.items, by: { $0.id == $1.id }) else { return nil }
        let addedURLs = revised.urls.subtracting(previous.urls)
        let removedURLs = previous.urls.subtracting(revised.urls)
        let addedContents = revised.contents.subtracting(previous.contents)
        let removedContents = previous.contents.subtracting(revised.contents)
        // A changed key can hide a later row or admit one that was previously suppressed.
        guard addedURLs.isDisjoint(with: urls), removedURLs.isDisjoint(with: suppressedPageURLs),
              addedContents.isDisjoint(with: contents), removedContents.isDisjoint(with: suppressedPageContents)
        else { return nil }
        var updated = self
        if !addedURLs.isEmpty || !removedURLs.isEmpty {
            updated.urls.subtract(removedURLs)
            updated.urls.formUnion(addedURLs)
        }
        if !addedContents.isEmpty || !removedContents.isEmpty {
            updated.contents.subtract(removedContents)
            updated.contents.formUnion(addedContents)
        }
        updated.items.replaceSubrange(0..<previous.items.count, with: revised.items)
        return updated
    }
}

private struct CompanyNewsEnvelope<Value: Decodable>: Decodable { let success: Bool; let data: Value }
struct CompanyNewsService {
    private static let catalogs = CompanyNewsRequestCache<[CompanyNewsCompany]>(lifetime: 3600)
    private static let pages = CompanyNewsRequestCache<CompanyNewsPage>(lifetime: 60)
    let baseURL: URL
    private var catalogKey: String { baseURL.absoluteString + "|signal-catalog" }
    private let session: URLSession
    init(baseURL: URL = ServerConfiguration.currentURL, session: URLSession = .shared) {
        self.baseURL = baseURL; self.session = session
    }
    private func newsURL(company: String, cursor: String? = nil) throws -> URL {
        var components = URLComponents(url: baseURL.appending(path: "api/ios/v1/company-news"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "company", value: company), .init(name: "limit", value: "20")]
        if let cursor, !cursor.isEmpty { components?.queryItems?.append(.init(name: "cursor", value: cursor)) }
        guard let url = components?.url else { throw APIError.invalidResponse }; return url
    }
    func savedFirstPage(company: String) async throws -> DisplaySnapshotCache.Entry<CompanyNewsPage>? {
        let url = try newsURL(company: company)
        return await Self.pages.restore(key: url.absoluteString)
    }

    func savedCompanies() async -> [CompanyNewsCompany]? {
        await Self.catalogs.restore(key: catalogKey)?.value
    }

    func fetchNews(
        company: String, cursor: String? = nil, refresh: Bool = false
    ) async throws -> DisplaySnapshotCache.Entry<CompanyNewsPage> {
        let url = try newsURL(company: company, cursor: cursor)
        if cursor == nil, session === URLSession.shared {
            return try await Self.pages.load(key: url.absoluteString, refresh: refresh) {
                try await get(url, as: CompanyNewsPage.self)
            }
        }
        let page = try await get(url, as: CompanyNewsPage.self)
        return .init(value: page, savedAt: Date())
    }
    func fetchCompanies() async throws -> [CompanyNewsCompany] {
        struct Catalog: Decodable { let companies: [CompanyNewsCompany] }
        let url = baseURL.appending(path: "api/ios/v1/company-news/catalog")
        if session === URLSession.shared {
            let catalog = try await Self.catalogs.load(key: catalogKey) {
                try await get(url, as: Catalog.self).companies
            }
            return catalog.value
        }
        return try await get(url, as: Catalog.self).companies
    }
    private func get<Value: Decodable>(_ url: URL, as _: Value.Type) async throws -> Value {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        return try await send(request)
    }

    private func send<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw APIError.httpStatus(response.statusCode) }
        let envelope = try JSONDecoder().decode(CompanyNewsEnvelope<Value>.self, from: data)
        guard envelope.success else { throw APIError.invalidResponse }
        return envelope.data
    }
}

private actor CompanyNewsRequestCache<Value: Codable & Equatable & Sendable> {
    typealias Entry = DisplaySnapshotCache.Entry<Value>
    private let lifetime: TimeInterval
    private var entries: [String: Entry] = [:]
    private var requests: [String: Task<Entry, Error>] = [:]

    init(lifetime: TimeInterval) {
        self.lifetime = lifetime
    }

    func restore(key: String) async -> Entry? {
        if let entry = entries[key], (0..<86400).contains(Date().timeIntervalSince(entry.savedAt)) {
            return entry
        }
        return await DisplaySnapshotCache.pages.load(Value.self, key: key, maximumAge: 86400)
    }

    func load(key: String, refresh: Bool = false, fetch: @escaping @Sendable () async throws -> Value) async throws -> Entry {
        if let request = requests[key] { return try await request.value }
        let previous = entries[key]
        if !refresh, let previous, (0..<lifetime).contains(Date().timeIntervalSince(previous.savedAt)) {
            return previous
        }
        // Prefetch and visible readers share the network timestamp and a single disk write.
        let request = Task {
            defer { requests[key] = nil }
            let value: Value
            do {
                value = try await fetch()
            } catch {
                entries[key] = nil
                throw error
            }
            let entry = Entry(value: value, savedAt: Date())
            entries[key] = entry
            if entries.count > 16, let oldest = entries.min(by: { $0.value.savedAt < $1.value.savedAt }) {
                entries.removeValue(forKey: oldest.key)
            }
            await DisplaySnapshotCache.pages.save(
                value, key: key, at: entry.savedAt, minimumInterval: previous?.value == value ? 900 : 0
            )
            return entry
        }
        requests[key] = request
        return try await request.value
    }
}

struct CompanyNewsView: View {
    private struct RequestKey: Equatable {
        let isActive: Bool
        let retry: Int
    }

    private final class TitleBatch: Identifiable {
        let titles: [String]
        var prepared = false

        init?(_ rows: ArraySlice<CompanyNewsRow>) {
            titles = rows.prefix(12).filter { !$0.showsTimelineBody }.map(\.displayTitle)
            if titles.isEmpty { return nil }
        }
    }

    private struct FirstPage {
        let page: CompanyNewsPage
        let list: CompanyNewsDisplayList
    }

    private final class ReadingPosition: Identifiable {
        var topID: Int64?
    }

    // Keep scroll updates local to the scroll view. Cached snapshots share the last visible row.
    private struct RestoreReadingPosition: ViewModifier {
        let position: ReadingPosition?
        @State private var topID: Int64?

        init(_ snapshot: ListSnapshot?) {
            position = snapshot?.position
            _topID = State(initialValue: snapshot?.resumeID)
        }

        func body(content: Content) -> some View {
            content
                .scrollPosition(id: $topID, anchor: .top)
                .onChange(of: topID) { _, id in
                    if let id { position?.topID = id }
                }
        }
    }

    private struct ListSnapshot {
        let position: ReadingPosition
        var firstPage: FirstPage
        var list: CompanyNewsDisplayList
        var checkedAt: Date
        var titleBatch: TitleBatch?
        var nextCursor: String?
        var didPaginate = false
        var pendingUpdate: FirstPage?

        var resumeID: Int64? {
            guard let id = position.topID, id != list.items.first?.id, list.contains(id) else { return nil }
            return id
        }

        init(first: FirstPage, checkedAt: Date, preserving previous: ListSnapshot? = nil) {
            if let previous, let id = previous.resumeID, first.list.contains(id) {
                position = previous.position
            } else {
                position = ReadingPosition()
            }
            firstPage = first
            list = first.list
            self.checkedAt = checkedAt
            titleBatch = TitleBatch(first.list.items[...])
            nextCursor = first.page.continuation
        }

        mutating func applyRevision(_ revised: FirstPage) -> Bool {
            let previous = firstPage.page
            guard previous.hasMore == revised.page.hasMore, previous.nextCursor == revised.page.nextCursor,
                  previous.items.elementsEqual(revised.page.items, by: { $0.id == $1.id }),
                  let updated = list.replacingFirstPage(firstPage.list, with: revised.list) else { return false }
            let changedTitles = zip(firstPage.list.items, revised.list.items).compactMap { old, new -> CompanyNewsRow? in
                guard !new.showsTimelineBody, old.showsTimelineBody || old.displayTitle != new.displayTitle else { return nil }
                return new
            }
            if let batch = TitleBatch(changedTitles[...]) { titleBatch = batch }
            firstPage = revised
            list = updated
            pendingUpdate = nil
            return true
        }
    }

    private enum LoadIntent {
        case activate, retry, refresh, more
    }

    let company: CompanyNewsCompany
    let companies: [CompanyNewsCompany]
    @State private var loaded: ListSnapshot?
    @State private var selected: CompanyNewsRow?
    @State private var isLoading = false
    @State private var paginationRequest: Task<Void, Never>?
    @State private var error: String?
    @State private var generation = 0
    @State private var retry = 0
    @State private var paginationError: String?
    @State private var lastRequestRetry = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.rootTabIsActive) private var rootTabIsActive
    private var isActive: Bool { rootTabIsActive && scenePhase == .active }
    private var requestKey: RequestKey { RequestKey(isActive: isActive, retry: retry) }
    private var items: [CompanyNewsRow] { loaded?.list.items ?? [] }
    private var paginationTaskCursor: String? {
        guard isActive, !isLoading, paginationRequest == nil, paginationError == nil else { return nil }
        return loaded?.nextCursor
    }

    var body: some View {
        VStack(spacing: 0) {
            if error == nil && (loaded == nil || (isLoading && items.isEmpty)) {
                ContentLoadingPlaceholder(title: "正在读取资讯", rowCount: 5)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let error {
                            InlineActionNotice(
                                message: error,
                                retry: { retry += 1 },
                                dismiss: items.isEmpty ? nil : { self.error = nil }
                            )
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                        }
                        if isLoading, let loaded, !items.isEmpty, !loaded.didPaginate,
                           Date().timeIntervalSince(loaded.checkedAt) >= 60 {
                            Text("正在更新资讯")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                        }
                        if items.isEmpty && loaded?.nextCursor == nil && error == nil {
                            ContentUnavailableView("暂无相关资讯", systemImage: "newspaper", description: Text("新内容完成分析后会出现在这里"))
                        }
                        ForEach(items) { row in
                            Button { selected = row } label: {
                                CompanyNewsTimelineRow(row: row, isActive: isActive)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("company-news-\(row.id)")
                            .overlay(alignment: .bottom) {
                                Divider().padding(.horizontal, NewsCardView.xHorizontalInset)
                            }
                        }
                        if let paginationError {
                            VStack(spacing: 4) {
                                Text(paginationError).foregroundStyle(.secondary)
                                Button(action: requestMore) {
                                    Text(paginationRequest != nil ? "正在载入更多资讯" : "重试载入更多")
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .disabled(paginationRequest != nil || isLoading)
                            }
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("company-news-pagination-retry")
                        } else if !items.isEmpty || loaded?.nextCursor != nil {
                            Text(loaded?.nextCursor != nil ? "正在载入更多资讯" : "已显示全部资讯")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .accessibilityIdentifier("company-news-pagination-footer")
                                .accessibilityValue("\(items.count)")
                                .task(id: paginationTaskCursor) {
                                    guard !Task.isCancelled, paginationTaskCursor != nil else { return }
                                    requestMore()
                                }
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.bottom, 100)
                }
                .modifier(RestoreReadingPosition(loaded))
                .id(loaded?.position.id)
                .accessibilityIdentifier("company-news-list")
                .refreshable { await load(.refresh) }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if loaded?.pendingUpdate != nil {
                        Button { showPendingUpdate() } label: {
                            Label("资讯已更新，查看最新", systemImage: "arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
            }
        }
        .navigationTitle(company.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 7) {
                    CompanyNewsLogo(company: company, size: 18)
                    Text(company.name)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .appSheet(item: $selected) { row in CompanyNewsDetail(row: row, companies: companies) }
        .task(id: isActive ? loaded?.titleBatch?.id : nil, priority: .utility) {
            guard #available(iOS 26.0, *), isActive, !Task.isCancelled,
                  let batch = loaded?.titleBatch, !batch.prepared else { return }
            await FeedTranslationCache.shared.pretranslate(batch.titles)
            if !Task.isCancelled { batch.prepared = true }
        }
        .task(id: requestKey) {
            guard isActive else {
                invalidateRequests()
                return
            }
            await load(retry != lastRequestRetry ? .retry : .activate)
        }
        .onDisappear { invalidateRequests() }
    }

    private func invalidateRequests() {
        generation += 1
        paginationRequest?.cancel()
        paginationRequest = nil
        isLoading = false
    }

    private func requestMore() {
        guard paginationRequest == nil, isActive, loaded?.nextCursor != nil, !isLoading else { return }
        let current = generation
        paginationRequest = Task { @MainActor in
            await load(.more)
            if generation == current { paginationRequest = nil }
        }
    }

    private func showPendingUpdate() {
        guard let loaded, let first = loaded.pendingUpdate else { return }
        // A newer first page may already be on its way. Only pagination belongs to the old list.
        if !isLoading { invalidateRequests() }
        paginationError = nil
        self.loaded = ListSnapshot(first: first, checkedAt: loaded.checkedAt)
    }

    @MainActor private func load(_ intent: LoadIntent) async {
        guard isActive, !Task.isCancelled else { return }
        let more = intent == .more
        let requestedCursor: String?
        if more {
            guard let cursor = loaded?.nextCursor, !isLoading else { return }
            requestedCursor = cursor
        } else {
            requestedCursor = nil
            invalidateRequests()
            lastRequestRetry = retry
            error = nil
            isLoading = true
        }
        let current = generation
        defer {
            if !more, current == generation { isLoading = false }
        }
        func canPublish() -> Bool {
            !Task.isCancelled && isActive && current == generation
        }
        do {
            let service = CompanyNewsService()
            async let network = service.fetchNews(
                company: company.id, cursor: requestedCursor,
                refresh: intent == .refresh || intent == .retry
            )
            if !more, loaded == nil,
               let saved = try await service.savedFirstPage(company: company.id) {
                guard canPublish() else { return }
                let list = await CompanyNewsDisplayList().appending(saved.value.items)
                guard canPublish() else { return }
                let first = FirstPage(page: saved.value, list: list)
                loaded = ListSnapshot(first: first, checkedAt: saved.savedAt)
            }
            let result = try await network
            guard canPublish() else { return }
            let page = result.value
            if more {
                guard var snapshot = loaded else { return }
                let count = snapshot.list.items.count
                snapshot.list = await snapshot.list.appending(page.items)
                guard canPublish() else { return }
                snapshot.didPaginate = true
                snapshot.nextCursor = page.continuation == requestedCursor ? nil : page.continuation
                paginationError = nil
                if let batch = TitleBatch(snapshot.list.items.dropFirst(count)) { snapshot.titleBatch = batch }
                loaded = snapshot
                return
            }

            let pending = loaded?.pendingUpdate
            let matchesPending = pending?.page == page
            if var snapshot = loaded, page == snapshot.firstPage.page || (matchesPending && intent != .refresh) {
                let withdrawn = pending != nil && !matchesPending
                guard snapshot.checkedAt != result.savedAt || withdrawn else { return }
                if withdrawn { snapshot.pendingUpdate = nil }
                snapshot.checkedAt = result.savedAt
                loaded = snapshot
                return
            }
            let first: FirstPage
            if let pending, matchesPending {
                first = pending
            } else {
                let list = await CompanyNewsDisplayList().appending(page.items)
                guard canPublish() else { return }
                first = FirstPage(page: page, list: list)
            }
            guard var snapshot = loaded else {
                loaded = ListSnapshot(first: first, checkedAt: result.savedAt)
                return
            }
            snapshot.checkedAt = result.savedAt
            if !snapshot.applyRevision(first) {
                if snapshot.didPaginate, intent != .refresh, !page.items.isEmpty, page.continuation != nil {
                    snapshot.pendingUpdate = first
                } else {
                    snapshot = ListSnapshot(first: first, checkedAt: result.savedAt, preserving: intent == .refresh ? nil : snapshot)
                    paginationError = nil
                }
            }
            loaded = snapshot
        } catch {
            guard canPublish() else { return }
            let message = NetworkErrorPresentation.message(for: error)
            if more { paginationError = "更多资讯读取失败。\(message)" }
            else { self.error = "资讯读取失败。\(message)" }
        }
    }
}

private struct CompanyNewsTimelineRow: View {
    let row: CompanyNewsRow
    let isActive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if row.isRepost {
                Label(row.displayAuthor, systemImage: "arrow.2.squarepath")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                AvatarView(url: MediaURL.image(row.item.avatarURL), name: row.authorName, size: 38)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.authorName)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    if let handle = row.authorHandle {
                        Text(handle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let date = row.publishedAt {
                    Text(GoogleSignalDatePresentation.detail(date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            Group {
                if row.showsTimelineBody {
                    CompanyNewsXText(row: row, isActive: isActive, detail: false)
                } else {
                    LocalTranslatedText(original: row.displayTitle, enabled: isActive)
                }
            }
            .font(.system(size: 16))
            .lineSpacing(3)
            .lineLimit(8)
            .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, NewsCardView.xHorizontalInset)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}

private struct CompanyNewsXText: View {
    let row: CompanyNewsRow
    var isActive = true
    let detail: Bool

    var body: some View {
        if let tweetID = row.item.xTweetID, let key = row.xTranslationKey {
            Content(row: row, tweetID: tweetID, isActive: isActive, detail: detail, key: key)
                .id(key)
        } else {
            LocalTranslatedText(original: row.item.originalContent, serverChinese: row.item.contentZH, detail: detail, enabled: isActive)
        }
    }

    private struct Content: View {
        let item: CompanyNewsItem
        let tweetID: String
        let isActive: Bool
        let original: String
        let detail: Bool
        @State private var translation: FeedTranslationCache.DisplayState

        init(row: CompanyNewsRow, tweetID: String, isActive: Bool, detail: Bool, key: String) {
            item = row.item
            self.tweetID = tweetID
            self.isActive = isActive
            original = row.item.originalContent
            self.detail = detail
            _translation = State(initialValue: FeedTranslationCache.shared.displayState(for: key))
        }

        var body: some View {
            let needsTranslation = LocalTranslatedText.sourceLanguage(item.originalContent) != nil
            let chinese = needsTranslation ? LocalTranslatedText.chineseText(item.contentZH) ?? translation.text : nil
            let translated = chinese.map { detail ? $0 : timelineText($0) }
            let displayText = translated ?? (detail ? original : timelineText(original))
            let shouldTranslate = isActive && needsTranslation && chinese == nil
            VStack(alignment: .leading, spacing: 8) {
                Text(displayText)
                if detail, let translated, translated != original {
                    DisclosureGroup("查看原文") { Text(original).textSelection(.enabled) }
                        .font(.callout)
                }
                if shouldTranslate {
                    XDeviceTranslation(tweetID: tweetID, original: item.originalContent, showsControls: detail)
                }
            }
            .task(id: shouldTranslate) {
                guard shouldTranslate else { return }
                let client = APIClient(baseURL: ServerConfiguration.currentURL)
                _ = try? await FeedTranslationCache.shared.translateXPost(
                    tweetID: tweetID, original: item.originalContent, using: client.fetchXTranslation
                )
            }
        }

        private func timelineText(_ text: String) -> String {
            let body = Post.xRepost(in: text).map { String($0.body) } ?? text
            return XPostTextFormatter.timelineText(body)
        }
    }
}

private struct CompanyNewsDetail: View {
    let row: CompanyNewsRow
    private var item: CompanyNewsItem { row.item }
    let companies: [CompanyNewsCompany]
    @State private var originalArticle: String?
    @State private var browser: InAppBrowserDestination?
    @State private var showsXPost = false
    @Environment(\.dismissAppModal) private var dismissModal
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !row.usesXBodyForTitle {
                        LocalTranslatedText(original: row.displayTitle, detail: true)
                            .font(.title2.bold())
                            .textSelection(.enabled)
                    }
                    Text(row.displayAuthor).foregroundStyle(.secondary)
                    HStack {
                        ForEach(companies) { company in
                            if let sentiment = item.companySentiment(for: company.id) {
                                Text("\(company.name) · \(sentiment.title)").font(.caption)
                            }
                        }
                    }
                    if item.source != "x" {
                        LocalTranslatedText(original: originalArticle ?? item.originalContent, serverChinese: originalArticle == nil ? item.contentZH : nil, detail: true)
                            .textSelection(.enabled)
                        if !item.quoteContent.isEmpty { LocalTranslatedText(original: item.quoteContent, detail: true) }
                        if !item.replyContent.isEmpty { LocalTranslatedText(original: item.replyContent, detail: true) }
                    } else {
                        CompanyNewsXText(row: row, detail: true).textSelection(.enabled)
                        if !item.quoteContent.isEmpty {
                            Text("引用").font(.headline)
                            LocalTranslatedText(original: item.quoteContent, detail: true).textSelection(.enabled)
                        }
                        if !item.replyContent.isEmpty {
                            Text("回复上下文").font(.headline)
                            LocalTranslatedText(original: item.replyContent, detail: true).textSelection(.enabled)
                        }
                    }
                    sourceButton
                }.padding(20)
                    .padding(.bottom, 76)
            }
        }
        .floatingSheetClose("关闭公司资讯") { dismissModal?() }
        .inAppBrowserCover(item: $browser)
        .task(id: item.id) {
            guard item.source != "x", let url = item.sourceWebURL,
                  let payload = try? await APIClient(baseURL: ServerConfiguration.currentURL)
                    .fetchArticlePreview(url: url, preferRemote: true).data,
                  !Task.isCancelled else { return }
            let original = payload.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            if original.count > item.originalContent.count { originalArticle = original }
        }
    }

    @ViewBuilder private var sourceButton: some View {
        if let tweetID = item.xTweetID, let postID = item.translationPostID, postID > 0 {
            Button { showsXPost = true } label: {
                Text("查看 X 原帖").frame(minHeight: 44).contentShape(Rectangle())
            }
            .contextMenu {
                if let url = item.sourceWebURL {
                    Button("打开原始链接") { UIApplication.shared.open(url) }
                }
            }
            .appSheet(isPresented: $showsXPost) {
                CompanyNewsXPost(postID: postID, tweetID: tweetID, sourceURL: item.sourceWebURL) {
                    showsXPost = false
                }
                .readingSheetPresentation()
            }
        } else if let url = item.sourceWebURL {
            Button {
                if item.source == "x" { UIApplication.shared.open(url) }
                else { browser = InAppBrowserDestination(url: url) }
            } label: {
                Text(item.source == "x" ? "打开 X 原始链接" : "阅读来源网页")
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
        }
    }
}

private struct CompanyNewsXPost: View {
    let postID: Int
    let tweetID: String
    let sourceURL: URL?
    let onClose: () -> Void
    @State private var post: Post?
    @State private var errorMessage: String?
    @State private var attempt = 0

    var body: some View {
        if let post {
            FeedPostSheetContent(post: post, model: nil, onClose: onClose, loadsStoredDetail: false)
        } else {
            ZStack {
                if let errorMessage {
                    ContentUnavailableView {
                        Label("暂时无法打开原帖", systemImage: "doc.text")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") { attempt += 1 }
                        if let sourceURL {
                            Button("打开原始链接") { UIApplication.shared.open(sourceURL) }
                        }
                    }
                } else {
                    ProgressView("正在载入原帖")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .floatingSheetClose("关闭原帖", action: onClose)
            .task(id: attempt) {
                errorMessage = nil
                do {
                    let loaded = try await APIClient(baseURL: ServerConfiguration.currentURL).fetchPost(id: postID)
                    guard !Task.isCancelled else { return }
                    guard loaded.id == postID, loaded.source == "x", loaded.xTweetID == tweetID else {
                        errorMessage = "未找到与这条资讯匹配的 X 帖子。"
                        return
                    }
                    post = loaded
                } catch APIError.httpStatus(404), APIError.httpStatus(410) {
                    guard !Task.isCancelled else { return }
                    errorMessage = "这条帖子的站内记录已不可用。"
                } catch {
                    guard !Task.isCancelled else { return }
                    errorMessage = NetworkErrorPresentation.message(for: error)
                }
            }
        }
    }
}

enum GoogleSignalDateParser {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let seconds = Date.ISO8601FormatStyle()
    static func date(from value: String) -> Date? {
        (try? fractional.parse(value)) ?? (try? seconds.parse(value))
    }
}
enum GoogleSignalDatePresentation {
    static func detail(_ date: Date?) -> String {
        guard let date else { return "时间未知" }
        return date.formatted(.dateTime.locale(Locale(identifier: "zh-Hans-CN")).month().day().hour().minute())
    }
}
