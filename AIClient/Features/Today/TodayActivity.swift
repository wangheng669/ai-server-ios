import SwiftUI

enum TodayActivitySource: Hashable {
    case x(String)
    case rss(Int)

    init?(post: Post) {
        if post.source == "x", let name = post.user?.userScreenName {
            let handle = name.trimmingCharacters(in: CharacterSet(charactersIn: "@ \t\n")).lowercased()
            guard !handle.isEmpty else { return nil }
            self = .x(handle)
        } else if let source = post.source, source.hasPrefix("rss:"),
                  let id = Int(source.dropFirst(4)), id > 0 {
            self = .rss(id)
        } else {
            return nil
        }
    }

    func fetchPage(_ page: Int, limit: Int, client: APIClient) async throws -> [Post] {
        switch self {
        case let .x(handle):
            return try await client.fetchXAuthorPosts(page: page, limit: limit, screenName: handle, bypassCache: true)
        case let .rss(id):
            return try await client.fetchRSSFeedPosts(
                feedID: id, page: page, limit: limit, cachePolicy: .reloadIgnoringLocalCacheData
            )
        }
    }

    @MainActor
    func shouldRefresh(for event: RealtimeFeedClient.Event) -> Bool {
        switch event {
        case let .post(post):
            return Self(post: post) == self
        case let .taskCompleted(name):
            switch self {
            case .x: return name == "x" || name == "x_home" || name == "x_home_following"
            case .rss: return name == "rss"
            }
        case .deploymentStatus:
            return false
        }
    }
}

struct TodayActivityItem: Identifiable, Equatable {
    let post: Post
    let publishedAt: Date

    var id: Int { post.id }
    var sourceLabel: String { post.isRSS ? post.rssCardSourceName : "X · \(post.authorName)" }
    var originalSummary: String { post.isRSS ? post.feedOriginalTitle : post.xStoredOriginalContent }

    @MainActor
    var chineseSummary: String? {
        let translated: String?
        if post.isRSS {
            translated = LocalTranslatedText.chineseText(post.displayTitle)
        } else {
            let serverText = post.hasTranslation && !post.needsXTranslation
                ? LocalTranslatedText.chineseText(post.displayContent) : nil
            translated = post.xOriginalChineseText ?? serverText ?? post.xTweetID.flatMap {
                FeedTranslationCache.shared.cachedXTranslation(tweetID: $0, original: originalSummary)
            }
        }
        let originalChinese = post.xTranslationLanguageHint == nil ? LocalTranslatedText.chineseText(originalSummary) : nil
        return (translated ?? originalChinese)?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @MainActor
    var xSummaryTranslationInput: XTranslationInput? {
        guard post.source == "x" else { return nil }
        if post.xBodyContainsOnlyLinks { return post.xQuoteTranslationInput }
        guard !post.xBodyHasNoLanguageText, chineseSummary == nil else { return nil }
        return post.xBodyTranslationInput
    }
}

struct TodayActivityReportReferences: Equatable, Sendable {
    private let postIDs: Set<Int>
    private var textKeys: Set<String>

    init(postIDs: [Int], cardTexts: [String]) {
        self.postIDs = Set(postIDs)
        textKeys = Set(cardTexts.compactMap(Self.textKey))
    }

    mutating func include(_ source: TodaySourcePresentation) {
        guard postIDs.contains(source.id) else { return }
        if let original = Self.textKey(source.originalText) { textKeys.insert(original) }
        if let chinese = source.chineseText.flatMap(Self.textKey) { textKeys.insert(chinese) }
    }

    func contains(_ post: Post) -> Bool {
        postIDs.contains(post.id) || Self.textKey(post.xStoredOriginalContent).map(textKeys.contains) == true
    }

    private static func textKey(_ text: String) -> String? {
        let key = TodayReadingEvent.canonical(text)
        guard !key.isEmpty, key != "无标题" else { return nil }
        return key
    }
}

struct TodayActivityQuery: Equatable {
    let source: TodayActivitySource
    let reportReferences: TodayActivityReportReferences
    let serverURL: URL
}

struct TodayActivitySnapshot {
    let query: TodayActivityQuery
    let dayStart: Date
    let updatedAt: Date
    let items: [TodayActivityItem]
    var refreshFailed = false
}

@MainActor @Observable
final class TodayActivityStore {
    private struct Request {
        let id: UUID
        let query: TodayActivityQuery
        let dayStart: Date
        let task: Task<Void, Never>
    }

    @ObservationIgnored private var observation: (
        id: UUID, query: TodayActivityQuery, trigger: AsyncStream<Void>.Continuation
    )?
    @ObservationIgnored private var requests: [TodayActivitySource: Request] = [:]
    private var snapshots: [TodayActivitySource: TodayActivitySnapshot] = [:]

    func snapshot(for query: TodayActivityQuery?) -> TodayActivitySnapshot? {
        guard let query, let snapshot = snapshots[query.source], snapshot.query == query,
              snapshot.dayStart == TodayBriefDate.shanghaiCalendar.startOfDay(for: .now) else { return nil }
        return snapshot
    }

    func observeRealtime(baseURL: URL) async {
        let (events, continuation) = AsyncStream<RealtimeFeedClient.Event>.makeStream(bufferingPolicy: .bufferingNewest(32))
        let realtime = RealtimeFeedClient(baseURL: baseURL)
        realtime.onEvent = { continuation.yield($0) }
        realtime.start()
        defer {
            realtime.stop()
            continuation.finish()
        }

        for await event in events {
            guard !Task.isCancelled else { return }
            if let observation, observation.query.serverURL == baseURL,
               observation.query.source.shouldRefresh(for: event) {
                observation.trigger.yield()
            }
        }
    }

    func observe(query: TodayActivityQuery) async {
        guard !Task.isCancelled else { return }
        let (updates, trigger) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        observation = (id, query, trigger)
        let needsInitialRefresh = snapshot(for: query).map {
            $0.refreshFailed || Date.now.timeIntervalSince($0.updatedAt) >= 10
        } ?? true
        if needsInitialRefresh { trigger.yield() }
        let periodic = Task {
            while !Task.isCancelled {
                let now = Date.now
                let endOfDay = TodayBriefDate.shanghaiCalendar.dateInterval(of: .day, for: now)?.end
                let seconds = endOfDay.map { min(30, $0.timeIntervalSince(now)) } ?? 30
                do { try await Task.sleep(for: .seconds(seconds)) }
                catch { return }
                guard !Task.isCancelled, observation?.id == id else { return }
                if let cached = snapshots[query.source], cached.query == query, snapshot(for: query) == nil {
                    snapshots[query.source] = nil
                }
                trigger.yield()
            }
        }
        defer {
            periodic.cancel()
            trigger.finish()
            if observation?.id == id { observation = nil }
        }

        for await _ in updates {
            guard !Task.isCancelled, observation?.id == id else { return }
            await refresh(query: query)
        }
    }

    func prefetch(queries: [TodayActivityQuery]) async {
        await withTaskGroup(of: Void.self) { group in
            var sources = Set<TodayActivitySource>()
            for query in queries where sources.insert(query.source).inserted && snapshot(for: query) == nil {
                group.addTask { await self.prepare(query: query) }
            }
        }
    }

    func prepare(query: TodayActivityQuery) async {
        let dayStart = TodayBriefDate.shanghaiCalendar.startOfDay(for: .now)
        guard snapshot(for: query) == nil else { return }
        await refresh(query: query)
        if !Task.isCancelled, snapshot(for: query) == nil,
           dayStart != TodayBriefDate.shanghaiCalendar.startOfDay(for: .now) {
            await refresh(query: query)
        }
    }

    private func refresh(query: TodayActivityQuery) async {
        guard !Task.isCancelled,
              let day = TodayBriefDate.shanghaiCalendar.dateInterval(of: .day, for: .now) else { return }
        if let request = requests[query.source] {
            if request.query == query, request.dayStart == day.start {
                await request.task.value
                return
            }
            request.task.cancel()
        }
        let id = UUID()
        // A prefetched request remains useful when its card becomes the selection.
        let task = Task {
            await load(query: query, day: day, id: id)
        }
        requests[query.source] = Request(id: id, query: query, dayStart: day.start, task: task)
        await task.value
    }

    private func load(query: TodayActivityQuery, day: DateInterval, id: UUID) async {
        defer {
            if requests[query.source]?.id == id { requests[query.source] = nil }
        }
        let items = try? await withThrowingTaskGroup(of: [TodayActivityItem].self) { group in
            group.addTask {
                let client = APIClient(baseURL: query.serverURL)
                return try await Self.fetchToday(query: query, day: day, client: client)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let items = try await group.next() else { throw CancellationError() }
            return items
        }
        let cache = FeedTranslationCache.shared
        if #available(iOS 26.0, *), let items, !Task.isCancelled {
            let keys = cache.warmXTranslations(items.compactMap(\.xSummaryTranslationInput))
            await cache.waitForXTranslations(keys, upTo: .milliseconds(250))
        }
        let now = Date.now
        guard !Task.isCancelled, requests[query.source]?.id == id,
              day.start <= now, now < day.end else { return }
        let cached = snapshot(for: query)

        if let items {
            save(TodayActivitySnapshot(query: query, dayStart: day.start, updatedAt: now, items: items))
            if #available(iOS 26.0, *) {
                let titles = items.filter { $0.post.isRSS && !$0.post.isXueqiu && $0.chineseSummary == nil }
                    .map(\.originalSummary)
                await cache.pretranslate(titles)
            }
        } else if cached?.refreshFailed != true {
            save(TodayActivitySnapshot(
                query: query, dayStart: day.start, updatedAt: cached?.updatedAt ?? now,
                items: cached?.items ?? [], refreshFailed: true
            ))
        }
    }

    private func save(_ snapshot: TodayActivitySnapshot) {
        snapshots[snapshot.query.source] = snapshot
        let visibleSource = observation?.query.source
        if snapshots.count > 24,
           let oldest = snapshots.filter({ $0.key != visibleSource }).min(by: { $0.value.updatedAt < $1.value.updatedAt }) {
            snapshots.removeValue(forKey: oldest.key)
        }
    }

    private static func fetchToday(
        query: TodayActivityQuery, day: DateInterval, client: APIClient
    ) async throws -> [TodayActivityItem] {
        let pageSize = 12
        var page = 1
        var items: [TodayActivityItem] = []
        var seen = Set<Int>()
        while items.count < 2 {
            try Task.checkCancellation()
            let posts = try await query.source.fetchPage(page, limit: pageSize, client: client)
            let newPosts = posts.filter { seen.insert($0.id).inserted }
            let dated = newPosts.compactMap { post -> TodayActivityItem? in
                guard let publishedAt = post.articlePostAt.flatMap(TodayBriefDate.parseTimestamp) else { return nil }
                return TodayActivityItem(post: post, publishedAt: publishedAt)
            }
            items.append(contentsOf: dated.filter {
                $0.publishedAt >= day.start && $0.publishedAt < day.end && $0.publishedAt <= .now
                    && TodayActivitySource(post: $0.post) == query.source
                    && !query.reportReferences.contains($0.post)
            })
            if posts.count < pageSize || newPosts.isEmpty || dated.contains(where: { $0.publishedAt < day.start }) { break }
            page += 1
        }
        return Array(items.sorted {
            ($0.publishedAt, $0.id) > ($1.publishedAt, $1.id)
        }.prefix(2))
    }
}

struct TodayActivityRows: View {
    let items: [TodayActivityItem]
    let refreshFailed: Bool
    let open: (Post) -> Void

    private let shape = RoundedRectangle(cornerRadius: 16)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                if item.id != items.first?.id {
                    separator
                }
                Button {
                    open(item.post)
                } label: {
                    rowContent(item)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("today-activity-\(item.id)")
            }
            if refreshFailed {
                if !items.isEmpty { separator }
                Text("动态暂未更新")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
            }
        }
        .background(TodayBriefStyle.accent.opacity(0.035), in: shape)
        .overlay {
            shape.strokeBorder(TodayBriefStyle.surfaceOutline)
                .allowsHitTesting(false)
        }
    }

    private func rowContent(_ item: TodayActivityItem) -> some View {
        let time = TodayBriefDate.activityTime(item.publishedAt)
        let summary = TodayActivitySummary(item: item)
            .font(.body)
            .foregroundStyle(TodayBriefStyle.ink)
            .lineSpacing(3)
            .lineLimit(3)
        return VStack(alignment: .leading, spacing: 5) {
            if let originalAuthor = item.post.xRepostedAuthorHandle {
                Label("\(time) · \(item.post.authorName) 转发", systemImage: "arrow.2.squarepath")
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(TodayBriefStyle.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("原帖 · @\(originalAuthor)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    summary
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(TodayBriefStyle.accent.opacity(0.35))
                        .frame(width: 2)
                        .accessibilityHidden(true)
                }
            } else {
                Text("\(time) · \(item.sourceLabel)")
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(TodayBriefStyle.accent)
                summary
            }
        }
    }

    private var separator: some View {
        TodayBriefStyle.rule.frame(height: 1)
            .padding(.horizontal, 14)
    }
}

private struct TodayActivitySummary: View {
    @Environment(\.rootTabIsActive) private var rootTabIsActive
    @Environment(\.scenePhase) private var scenePhase
    @State private var resolvedXText: (key: String, text: String)?

    let item: TodayActivityItem

    private var isActive: Bool { rootTabIsActive && scenePhase == .active }

    var body: some View {
        if item.post.isXueqiu {
            Text(xueqiuSummary)
        } else if item.post.xBodyContainsOnlyLinks {
            linkPreview
        } else if item.post.xBodyHasNoLanguageText {
            Text(item.originalSummary)
        } else {
            translatedSummary
        }
    }

    private var xueqiuSummary: String {
        let body = item.post.xueqiuBodyContent
        let replyChain = body.range(of: #"//\s*@"#, options: .regularExpression)
        let ownText = replyChain.map { body[..<$0.lowerBound] } ?? body[...]
        return ownText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @ViewBuilder private var linkPreview: some View {
        if let quote = item.post.xQuotedPost {
            let original = quote.originalText
            let cached = item.post.xQuoteTranslationInput.flatMap {
                FeedTranslationCache.shared.cachedXTranslation(tweetID: $0.tweetID, original: $0.original)
            }
            if let chinese = LocalTranslatedText.chineseText(quote.textZH) ?? cached
                ?? LocalTranslatedText.chineseText(original) {
                Text(chinese.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            } else if let original {
                FeedReaderTranslationText(
                    original: original, chinese: nil, field: .quote,
                    isActive: isActive, showsTranslationControls: false, showsPendingStatus: false
                )
            } else {
                Text("查看引用")
            }
        } else {
            Text("仅含链接")
        }
    }

    private var translatedSummary: some View {
        let input = item.post.xBodyTranslationInput
        let translated = resolvedXText.flatMap { value in
            value.key == input?.key ? value.text : nil
        }
        let chinese = item.chineseSummary ?? translated
        let request = isActive && chinese == nil ? input : nil
        return FeedReaderTranslationText(
            original: item.originalSummary, chinese: chinese, field: .summary,
            isActive: isActive, showsTranslationControls: false, sourceLanguageHint: item.post.xTranslationLanguageHint,
            showsPendingStatus: false
        )
        .task(id: request?.key) {
            guard let request else { return }
            let client = APIClient(baseURL: ServerConfiguration.currentURL)
            guard let translation = try? await FeedTranslationCache.shared.translateXPost(
                tweetID: request.tweetID, original: request.original, sourceLanguage: request.sourceLanguage,
                replyContext: request.replyContext, using: client.fetchXTranslation
            ), !Task.isCancelled else { return }
            resolvedXText = (request.key, translation)
        }
    }
}
