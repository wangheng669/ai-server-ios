import SwiftUI

enum GoogleSignalSentimentFilter: String, CaseIterable, Identifiable {
    case all, positive, negative, neutral, uncertain
    var id: Self { self }
    var queryValue: String? { self == .all ? nil : rawValue }
    var title: String {
        switch self {
        case .all: "全部相关"
        case .positive: "正面"
        case .negative: "负面"
        case .neutral: "中性"
        case .uncertain: "待判断"
        }
    }
}

struct CompanyNewsCompany: Codable, Identifiable, Equatable {
    let id: String
    let name: String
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
    let publishedAt: String
    let companies: [String: String]
    let sentiment: String
    enum CodingKeys: String, CodingKey {
        case id, source, title, companies, sentiment
        case translationPostID = "translation_post_id"
        case quoteContent = "quote_content", replyContent = "reply_content"
        case articleID = "article_id", sourceURL = "source_url"
        case originalContent = "original_content", contentZH = "content_zh", authorName = "author_name"
        case authorHandle = "author_handle", publishedAt = "published_at"
    }

    fileprivate var sourceWebURL: URL? {
        guard let url = URL(string: sourceURL), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    fileprivate func companySentiment(for id: String) -> GoogleSignalSentimentFilter? {
        guard let decision = companies[id] else { return nil }
        if decision == "related" { return .uncertain }
        guard let sentiment = GoogleSignalSentimentFilter(rawValue: decision), sentiment != .all else { return nil }
        return sentiment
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
    var sentimentTitle: String { GoogleSignalSentimentFilter(rawValue: sentiment)?.title ?? "待判断" }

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
    let displayAuthor: String
    let usesXBodyForTitle: Bool
    let xTranslationKey: String?
    var id: Int64 { item.id }

    init(_ item: CompanyNewsItem) {
        self.item = item
        publishedAt = GoogleSignalDateParser.date(from: item.publishedAt)
        let repost = item.source == "x" ? Post.xRepost(in: item.title) : nil
        let heading = (repost.map { String($0.body) } ?? item.title).trimmingCharacters(in: .whitespacesAndNewlines)
        displayTitle = heading.isEmpty ? String(item.originalContent.prefix(100)) : heading
        let author = item.authorName.isEmpty ? item.authorHandle : item.authorName
        if let repost {
            displayAuthor = author.isEmpty ? "原帖 @\(repost.handle)" : "\(author) 转发 · 原帖 @\(repost.handle)"
        } else {
            displayAuthor = author.isEmpty ? item.source : author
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
struct GoogleSignalService {
    private static let catalogs = CompanyNewsRequestCache<[CompanyNewsCompany]>(lifetime: 3600)
    private static let pages = CompanyNewsRequestCache<CompanyNewsPage>(lifetime: 60)
    let baseURL: URL
    private var catalogKey: String { baseURL.absoluteString + "|signal-catalog" }
    private let session: URLSession
    init(baseURL: URL = ServerConfiguration.currentURL, session: URLSession = .shared) {
        self.baseURL = baseURL; self.session = session
    }
    func newsURL(company: String, sentiment: GoogleSignalSentimentFilter, cursor: String? = nil) throws -> URL {
        var components = URLComponents(url: baseURL.appending(path: "api/ios/v1/company-news"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "company", value: company), .init(name: "limit", value: "20")]
        if let value = sentiment.queryValue { components?.queryItems?.append(.init(name: "sentiment", value: value)) }
        if let cursor, !cursor.isEmpty { components?.queryItems?.append(.init(name: "cursor", value: cursor)) }
        guard let url = components?.url else { throw APIError.invalidResponse }; return url
    }
    func savedFirstPage(company: String, sentiment: GoogleSignalSentimentFilter) async throws -> DisplaySnapshotCache.Entry<CompanyNewsPage>? {
        let url = try newsURL(company: company, sentiment: sentiment)
        return await Self.pages.restore(key: url.absoluteString)
    }

    func savedCompanies() async -> [CompanyNewsCompany]? {
        await Self.catalogs.restore(key: catalogKey)?.value
    }

    func fetchNews(
        company: String, sentiment: GoogleSignalSentimentFilter, cursor: String? = nil, refresh: Bool = false
    ) async throws -> DisplaySnapshotCache.Entry<CompanyNewsPage> {
        let url = try newsURL(company: company, sentiment: sentiment, cursor: cursor)
        if cursor == nil, session === URLSession.shared {
            return try await Self.pages.load(key: url.absoluteString, refresh: refresh) {
                try await get(url, as: CompanyNewsPage.self)
            }
        }
        let page = try await get(url, as: CompanyNewsPage.self)
        return .init(value: page, savedAt: Date())
    }
    func prepareFirstPage() async {
        do {
            let catalog = try await fetchCompanies()
            let preferred = UserDefaults.standard.string(forKey: baseURL.absoluteString + "|signal-company")
            guard !Task.isCancelled, let company = catalog.first(where: { $0.id == preferred }) ?? catalog.first else { return }
            _ = try await fetchNews(company: company.id, sentiment: .all)
        } catch {
            // The foreground view owns errors and retry.
        }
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

struct GoogleSignalView: View {
    private struct Filter: Hashable {
        let company: String
        let sentiment: GoogleSignalSentimentFilter
    }

    private struct RequestKey: Equatable {
        let isActive: Bool
        let filter: Filter
        let retry: Int
    }

    private final class TitleBatch: Identifiable {
        let titles: [String]
        var prepared = false

        init?(_ rows: ArraySlice<CompanyNewsRow>) {
            titles = rows.prefix(12).filter { !$0.usesXBodyForTitle }.map(\.displayTitle)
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
                guard !new.usesXBodyForTitle, old.usesXBodyForTitle || old.displayTitle != new.displayTitle else { return nil }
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

    let sentiment: GoogleSignalSentimentFilter
    @State private var snapshots: [Filter: ListSnapshot] = [:]
    @State private var companies: [CompanyNewsCompany] = []
    @State private var catalogLoaded = false
    @State private var catalogError: String?
    @State private var company = ""
    @State private var loaded: ListSnapshot?
    @State private var selected: CompanyNewsRow?
    @State private var loadingFilter: Filter?
    @State private var paginationRequest: Task<Void, Never>?
    @State private var error: String?
    @State private var generation = 0
    @State private var retry = 0
    @State private var catalogRetry = 0
    @State private var loadedFilter: Filter?
    @State private var paginationError: String?
    @State private var lastRequestRetry = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.rootTabIsActive) private var rootTabIsActive
    private var filter: Filter { Filter(company: company, sentiment: sentiment) }
    private var isActive: Bool { rootTabIsActive && scenePhase == .active }
    private var requestKey: RequestKey { RequestKey(isActive: isActive, filter: filter, retry: retry) }
    private var visible: ListSnapshot? { loadedFilter == filter ? loaded : snapshots[filter] }
    private var items: [CompanyNewsRow] { visible?.list.items ?? [] }
    private var paginationTaskCursor: String? {
        guard isActive, loadingFilter == nil, loadedFilter == filter,
              paginationRequest == nil, paginationError == nil else { return nil }
        return loaded?.nextCursor
    }

    var body: some View {
        VStack(spacing: 0) {
            if !companies.isEmpty {
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(companies) { entry in
                                Button {
                                    guard company != entry.id else { return }
                                    error = nil
                                    paginationError = nil
                                    UserDefaults.standard.set(entry.id, forKey: companyPreference)
                                    company = entry.id
                                } label: {
                                    Text(entry.name)
                                        .font(.system(size: 14, weight: company == entry.id ? .semibold : .medium))
                                        .padding(.horizontal, 16)
                                        .frame(minHeight: 44)
                                        .foregroundStyle(company == entry.id ? Color.white : Color.primary)
                                        .background(company == entry.id ? InvestmentDesign.accent : Color.primary.opacity(0.04), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .id(entry.id)
                                .accessibilityIdentifier("signal-company-\(entry.id)")
                                .accessibilityValue(company == entry.id ? "\(items.count) 条资讯" : "")
                                .accessibilityAddTraits(company == entry.id ? .isSelected : [])
                            }
                        }.padding(.horizontal, 18)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: company, initial: true) { _, selectedID in
                        if !selectedID.isEmpty { reader.scrollTo(selectedID, anchor: .center) }
                    }
                }
                .padding(.vertical, 8)
            }
            if error == nil && catalogError == nil && (!catalogLoaded || (!company.isEmpty && loadedFilter != filter && items.isEmpty)
                                || (loadingFilter == filter && items.isEmpty)) {
                ContentLoadingPlaceholder(title: "正在读取资讯", rowCount: 5)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let catalogError {
                            InlineActionNotice(
                                message: catalogError, retry: { catalogRetry += 1 },
                                dismiss: catalogLoaded ? { self.catalogError = nil } : nil
                            )
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                        }
                        if let error {
                            InlineActionNotice(
                                message: error,
                                retry: { retry += 1 },
                                dismiss: items.isEmpty ? nil : { self.error = nil }
                            )
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                        }
                        if loadingFilter == filter, let visible, !items.isEmpty, !visible.didPaginate,
                           Date().timeIntervalSince(visible.checkedAt) >= 60 {
                            Text("正在更新资讯")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                        }
                        if items.isEmpty && visible?.nextCursor == nil && error == nil && catalogLoaded && catalogError == nil {
                            ContentUnavailableView("暂无相关资讯", systemImage: "newspaper", description: Text("新内容完成分析后会出现在这里"))
                        }
                        ForEach(items) { row in
                            Button { selected = row } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(alignment: .top) {
                                        CompanyNewsTitle(row: row, isActive: isActive)
                                            .font(.body.weight(.medium))
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 8)
                                        Text(row.item.sentimentTitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text([row.displayAuthor, GoogleSignalDatePresentation.detail(row.publishedAt)].joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }.padding(.horizontal, 18).padding(.vertical, 14).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .accessibilityIdentifier("signal-news-\(row.id)")
                            .overlay(alignment: .bottom) { Divider().padding(.leading, 18) }
                        }
                        if let paginationError, loadedFilter == filter {
                            VStack(spacing: 4) {
                                Text(paginationError).foregroundStyle(.secondary)
                                Button(action: requestMore) {
                                    Text(paginationRequest != nil ? "正在载入更多资讯" : "重试载入更多")
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .disabled(paginationRequest != nil || loadingFilter != nil)
                            }
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("signal-pagination-retry")
                        } else if !items.isEmpty || visible?.nextCursor != nil {
                            Text(visible?.nextCursor != nil ? "正在载入更多资讯" : "已显示全部资讯")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .accessibilityIdentifier("signal-pagination-footer")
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
                .modifier(RestoreReadingPosition(visible))
                .id(filter)
                .id(visible?.position.id)
                .accessibilityIdentifier("signal-news-list")
                .refreshable { await load(.refresh) }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if loadedFilter == filter, loaded?.pendingUpdate != nil {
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
        .appSheet(item: $selected) { row in CompanyNewsDetail(row: row, companies: companies) }
        .onChange(of: sentiment) { _, _ in
            error = nil
            paginationError = nil
        }
        .task(id: "\(isActive)-\(catalogRetry)") {
            guard isActive else { return }
            let service = GoogleSignalService()
            async let network = service.fetchCompanies()
            if !catalogLoaded, let saved = await service.savedCompanies(), !Task.isCancelled {
                applyCatalog(saved)
            }
            do {
                let catalog = try await network
                guard !Task.isCancelled else { return }
                applyCatalog(catalog)
                catalogError = nil
            } catch {
                if !Task.isCancelled {
                    catalogError = "公司目录读取失败。\(NetworkErrorPresentation.message(for: error))"
                }
            }
        }
        .task(id: isActive ? visible?.titleBatch?.id : nil, priority: .utility) {
            guard #available(iOS 26.0, *), isActive, !Task.isCancelled,
                  let batch = visible?.titleBatch, !batch.prepared else { return }
            await FeedTranslationCache.shared.pretranslate(batch.titles)
            if !Task.isCancelled { batch.prepared = true }
        }
        .task(id: requestKey) {
            guard isActive, !company.isEmpty else {
                invalidateRequests()
                return
            }
            await load(retry != lastRequestRetry ? .retry : .activate)
        }
        .onDisappear { invalidateRequests() }
    }
    private var companyPreference: String { ServerConfiguration.currentURL.absoluteString + "|signal-company" }

    private func applyCatalog(_ catalog: [CompanyNewsCompany]) {
        guard !catalogLoaded || companies != catalog else { return }
        let preferred = company.isEmpty ? UserDefaults.standard.string(forKey: companyPreference) : company
        companies = catalog
        catalogLoaded = true
        company = catalog.first(where: { $0.id == preferred })?.id ?? catalog.first?.id ?? ""
    }

    private func remember(_ snapshot: ListSnapshot, for requestedFilter: Filter) {
        loaded = snapshot
        loadedFilter = requestedFilter
        // Share the previous six-by-sixty row budget across filters for deeper reading.
        if snapshot.list.items.count <= 360 {
            snapshots[requestedFilter] = snapshot
            while snapshots.count > 6 || snapshots.values.reduce(0, { $0 + $1.list.items.count }) > 360 {
                guard let oldest = snapshots.filter({ $0.key != requestedFilter })
                    .min(by: { $0.value.checkedAt < $1.value.checkedAt }) else { break }
                snapshots.removeValue(forKey: oldest.key)
            }
        } else if var saved = snapshots[requestedFilter] {
            if saved.firstPage.page != snapshot.firstPage.page, !saved.applyRevision(snapshot.firstPage) {
                saved = ListSnapshot(first: snapshot.firstPage, checkedAt: snapshot.checkedAt)
            }
            saved.checkedAt = snapshot.checkedAt
            saved.pendingUpdate = snapshot.pendingUpdate
            snapshots[requestedFilter] = saved
        }
    }

    private func invalidateRequests() {
        generation += 1
        paginationRequest?.cancel()
        paginationRequest = nil
        loadingFilter = nil
    }

    private func requestMore() {
        guard paginationRequest == nil, isActive, loadedFilter == filter,
              loaded?.nextCursor != nil, loadingFilter == nil else { return }
        let current = generation
        paginationRequest = Task { @MainActor in
            await load(.more)
            if generation == current { paginationRequest = nil }
        }
    }

    private func showPendingUpdate() {
        guard loadedFilter == filter, let loaded, let first = loaded.pendingUpdate else { return }
        // A newer first page may already be on its way. Only pagination belongs to the old list.
        if loadingFilter != filter { invalidateRequests() }
        paginationError = nil
        let replacement = ListSnapshot(first: first, checkedAt: loaded.checkedAt)
        remember(replacement, for: filter)
    }

    @MainActor private func load(_ intent: LoadIntent) async {
        let requestedFilter = filter
        guard isActive, !Task.isCancelled, !requestedFilter.company.isEmpty else { return }
        let more = intent == .more
        let requestedCursor: String?
        if more {
            guard loadedFilter == requestedFilter, let cursor = loaded?.nextCursor, loadingFilter == nil else { return }
            requestedCursor = cursor
        } else {
            requestedCursor = nil
            invalidateRequests()
            lastRequestRetry = retry
            error = nil
            if loadedFilter != requestedFilter {
                loaded = snapshots[requestedFilter]
                loadedFilter = loaded == nil ? nil : requestedFilter
                paginationError = nil
            }
            loadingFilter = requestedFilter
        }
        let current = generation
        defer {
            if !more, current == generation { loadingFilter = nil }
        }
        func canPublish() -> Bool {
            !Task.isCancelled && isActive && current == generation && requestedFilter == filter
        }
        do {
            let service = GoogleSignalService()
            async let network = service.fetchNews(
                company: requestedFilter.company, sentiment: requestedFilter.sentiment, cursor: requestedCursor,
                refresh: intent == .refresh || intent == .retry
            )
            if !more, loaded == nil,
               let saved = try await service.savedFirstPage(company: requestedFilter.company, sentiment: requestedFilter.sentiment) {
                guard canPublish() else { return }
                let list = await CompanyNewsDisplayList().appending(saved.value.items)
                guard canPublish() else { return }
                let first = FirstPage(page: saved.value, list: list)
                remember(ListSnapshot(first: first, checkedAt: saved.savedAt), for: requestedFilter)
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
                remember(snapshot, for: requestedFilter)
                return
            }

            let pending = loaded?.pendingUpdate
            let matchesPending = pending?.page == page
            if var snapshot = loaded, page == snapshot.firstPage.page || (matchesPending && intent != .refresh) {
                let withdrawn = pending != nil && !matchesPending
                guard snapshot.checkedAt != result.savedAt || withdrawn else { return }
                if withdrawn { snapshot.pendingUpdate = nil }
                snapshot.checkedAt = result.savedAt
                remember(snapshot, for: requestedFilter)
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
                remember(ListSnapshot(first: first, checkedAt: result.savedAt), for: requestedFilter)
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
            remember(snapshot, for: requestedFilter)
        } catch {
            guard canPublish() else { return }
            let message = NetworkErrorPresentation.message(for: error)
            if more { paginationError = "更多资讯读取失败。\(message)" }
            else { self.error = "资讯读取失败。\(message)" }
        }
    }
}

private struct CompanyNewsTitle: View {
    let row: CompanyNewsRow
    let isActive: Bool

    var body: some View {
        if row.usesXBodyForTitle, row.xTranslationKey != nil {
            CompanyNewsXText(row: row, isActive: isActive, detail: false)
        } else {
            LocalTranslatedText(original: row.displayTitle, enabled: isActive)
        }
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
            original = detail ? row.item.originalContent : row.displayTitle
            self.detail = detail
            _translation = State(initialValue: FeedTranslationCache.shared.displayState(for: key))
        }

        var body: some View {
            let needsTranslation = LocalTranslatedText.sourceLanguage(item.originalContent) != nil
            let chinese = needsTranslation ? LocalTranslatedText.chineseText(item.contentZH) ?? translation.text : nil
            let translated = chinese.map { detail ? $0 : compactTitle($0) }
            let shouldTranslate = isActive && needsTranslation && chinese == nil
            VStack(alignment: .leading, spacing: 8) {
                Text(translated ?? original)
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

        private func compactTitle(_ text: String) -> String {
            let title = CompanyNewsItem.singleLine(text)
            return title.count <= 80 ? title : String(title.prefix(79)) + "…"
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

struct GoogleSignalFilterButton: View {
    let sentiment: GoogleSignalSentimentFilter
    @Binding var showsFilters: Bool
    var body: some View {
        Button { showsFilters = true } label: { Label(sentiment.title, systemImage: "line.3.horizontal.decrease").padding(12).background(.regularMaterial, in: Capsule()) }
            .buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal, 12)
    }
}
struct GoogleSignalFilterOverlay: View {
    @Binding var sentiment: GoogleSignalSentimentFilter
    @Binding var isPresented: Bool
    let bottomBarHeight: CGFloat

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.12).ignoresSafeArea().onTapGesture { isPresented = false }
                .accessibilityHidden(true)
            ViewThatFits(in: .vertical) {
                options.fixedSize(horizontal: false, vertical: true)
                ScrollView { options }
            }
            .padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .padding(.horizontal, 18)
            .padding(.bottom, bottomBarHeight + 8)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { isPresented = false }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("公司资讯筛选").font(.headline)
                Spacer()
                DetailSheetCloseButton(action: { isPresented = false }, accessibilityLabel: "关闭筛选")
            }
            ForEach(GoogleSignalSentimentFilter.allCases) { value in
                Button {
                    sentiment = value
                    isPresented = false
                } label: {
                    HStack {
                        Text(value.title)
                        Spacer()
                        if sentiment == value { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(value == sentiment ? .isSelected : [])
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
