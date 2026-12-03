import Foundation
import Combine
import CryptoKit

struct FeedDiskSnapshot: Codable {
    static let currentSchemaVersion = 2
    let schemaVersion: Int
    let savedAt: Date
    let source: String
    let flashCategory: String?
    let posts: [Post]
    let page: Int
    let canLoadMore: Bool
}

struct RSSCardTranslation: Equatable {
    let title: String
    let excerpt: String?

    static func translated(
        title: String,
        excerpt: String?,
        using translate: (String) async throws -> String
    ) async throws -> RSSCardTranslation {
        let translatedTitle = try await translate(title)
        let translatedExcerpt: String? = if let excerpt {
            try? await translate(excerpt)
        } else { nil }
        return RSSCardTranslation(title: translatedTitle, excerpt: translatedExcerpt)
    }
}

actor FeedDiskCache {
    static let shared = FeedDiskCache()

    private let directory: URL
    private let maximumBytes: Int
    private let maximumAge: TimeInterval

    init(
        directory: URL? = nil,
        maximumBytes: Int = 32 * 1024 * 1024,
        maximumAge: TimeInterval = 7 * 24 * 60 * 60
    ) {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = directory ?? root.appendingPathComponent("OfflineFeedSnapshots", isDirectory: true)
        self.maximumBytes = max(1, maximumBytes)
        self.maximumAge = max(1, maximumAge)
    }

    func load(source: FeedSource, flashCategory: String?, serverURL: URL) -> FeedDiskSnapshot? {
        prepareDirectory()
        let fileURL = snapshotURL(source: source, flashCategory: flashCategory, serverURL: serverURL)
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
              let snapshot = try? JSONDecoder().decode(FeedDiskSnapshot.self, from: data),
              snapshot.schemaVersion == FeedDiskSnapshot.currentSchemaVersion,
              snapshot.source == source.rawValue,
              snapshot.flashCategory == flashCategory,
              Date().timeIntervalSince(snapshot.savedAt) <= maximumAge else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        return snapshot
    }

    func save(_ snapshot: FeedDiskSnapshot, serverURL: URL) {
        guard let source = FeedSource(rawValue: snapshot.source) else { return }
        if snapshot.posts.isEmpty {
            remove(source: source, flashCategory: snapshot.flashCategory, serverURL: serverURL)
            return
        }
        // Keep the last complete checkpoint so its page matches the saved rows.
        guard snapshot.posts.count <= 100,
              let data = try? JSONEncoder().encode(snapshot) else { return }
        prepareDirectory()
        let fileURL = snapshotURL(source: source, flashCategory: snapshot.flashCategory, serverURL: serverURL)
        do {
            try data.write(to: fileURL, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = fileURL
            try? mutableURL.setResourceValues(values)
            trim()
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func remove(source: FeedSource, flashCategory: String?, serverURL: URL) {
        try? FileManager.default.removeItem(at: snapshotURL(source: source, flashCategory: flashCategory, serverURL: serverURL))
    }

    func trim() {
        prepareDirectory()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }
        let expiration = Date().addingTimeInterval(-maximumAge)
        var entries: [(url: URL, bytes: Int, date: Date)] = []
        for fileURL in files {
            guard let values = try? fileURL.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            let date = values.contentModificationDate ?? .distantPast
            if date < expiration {
                try? FileManager.default.removeItem(at: fileURL)
            } else {
                entries.append((fileURL, values.fileSize ?? 0, date))
            }
        }
        var totalBytes = entries.reduce(0) { $0 + $1.bytes }
        guard totalBytes > maximumBytes else { return }
        entries.sort { $0.date < $1.date }
        for oldest in entries {
            guard totalBytes > maximumBytes else { break }
            try? FileManager.default.removeItem(at: oldest.url)
            totalBytes -= oldest.bytes
        }
    }

    private func prepareDirectory() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = directory
        try? mutableURL.setResourceValues(values)
    }

    private func snapshotURL(source: FeedSource, flashCategory: String?, serverURL: URL) -> URL {
        let identity = [serverURL.absoluteString, source.rawValue, flashCategory ?? "all"].joined(separator: "|")
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(digest).json", isDirectory: false)
    }
}

actor FeedPresentationPrewarmer {
    static let shared = FeedPresentationPrewarmer()

    func warm(_ posts: [Post], source: FeedSource) async {
        async let warmImages: Void = ImageLoader.prefetchFeedImages(for: posts, source: source)
        for post in posts {
            if post.isXueqiu {
                _ = post.xueqiuPresentation
            } else if post.isRSS {
                _ = post.htmlInlineAssetURLs
            }
        }
        await warmImages
    }
}

@MainActor
final class NewsFeedViewModel: ObservableObject {
    enum SelectedFeedFailure: Equatable {
        case firstPage
        case nextPage
    }

    @Published private(set) var posts: [Post] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var canLoadMore = true
    @Published private(set) var isSwitchingSource = false
    @Published private(set) var pendingRealtimePosts: [Post] = []
    @Published private(set) var isPreparingXTimelineUpdate = false
    @Published private var xPresentations: [Int: XPresentation] = [:]
    private(set) var isXTimelineScrolling = false
    @Published private(set) var rssFeeds: [RSSFeedSource] = []
    private(set) var rssAvatarURLs: [Int: URL] = [:]
    @Published private(set) var selectedRSSFeedID: Int?
    @Published private(set) var selectedRSSPosts: [Post] = []
    @Published private(set) var isLoadingRSSSelection = false
    @Published private(set) var isLoadingMoreRSSSelection = false
    @Published private(set) var canLoadMoreRSSSelection = false
    @Published private var rssSelectionFailure: SelectedFeedFailure?
    @Published private(set) var selectedWeChatFeedID: Int?
    @Published private(set) var selectedWeChatPosts: [Post] = []
    @Published private(set) var isLoadingWeChatSelection = false
    @Published private(set) var isLoadingMoreWeChatSelection = false
    @Published private(set) var canLoadMoreWeChatSelection = false
    @Published private var weChatSelectionFailure: SelectedFeedFailure?
    @Published private(set) var selectedFlashCategory: String?
    @Published private(set) var selectedYouTubePerson: String?
    @Published private(set) var xFeedUsers: [XFeedUser] = []
    @Published private(set) var selectedXUserID: String?
    @Published private(set) var selectedXAuthor: String?
    @Published private(set) var selectedXueqiuFeedID: Int?
    @Published private(set) var xueqiuFeeds: [RSSFeedSource] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var directoryErrors: [FeedSource: String] = [:]
    private var failedPage: SelectedFeedFailure?
    @Published private(set) var source: FeedSource {
        didSet { UserDefaults.standard.set(source.rawValue, forKey: "feed.source") }
    }

    private struct XUpdate {
        let firstPage: [Post]
        let restart: Bool
    }

    private struct Snapshot {
        var posts: [Post]
        var page: Int
        var canLoadMore: Bool
        // Only populated while this feed is offscreen. Disk snapshots contain visible rows only.
        var pending: [Post] = []
        var xUpdate: XUpdate?
    }
    private var cache: [FeedSource: Snapshot] = [:]
    private var previousXFeeds: [(userID: String?, snapshot: Snapshot, anchor: Int?)] = []
    private(set) var restoredXAnchor: Int?
    private(set) var hasRestoredXUpdates = false
    private var pendingXUpdate: XUpdate?
    private static let pendingLimit = 100
    var hasIncompleteXUpdateCount: Bool {
        pendingXUpdate?.restart == true || pendingRealtimePosts.count == Self.pendingLimit
    }

    private struct PreparedPage {
        let snapshot: Snapshot
        let fetchedAt: Date?

        var isFresh: Bool {
            fetchedAt.map { Date().timeIntervalSince($0) < 60 } ?? false
        }
    }

    @Published private var preparedPages: [FeedSource: PreparedPage] = [:]
    private var openingRequests: [FeedSource: (id: UUID, task: Task<Snapshot, Error>)] = [:]
    private struct XPresentation {
        var translation: String?
        var quotedTranslation: String?
        var reply: XReplyContext?
        var detail: XTweetDetailItem?
    }

    private var pendingXPresentations: [Int: XPresentation] = [:]
    private var pendingXPostUpdates: [Int: Post] = [:]
    private var xPresentationPublishTask: Task<Void, Never>?
    private var xPendingPreparationTask: Task<Void, Never>?
    private var xTimelinePrefetchTask: Task<Void, Never>?
    private var xTimelinePrefetchIDs: [Int] = []
    private var checkingXGeneration: UUID?
    private var arrivalsDuringLoad: [(post: Post, isNew: Bool)] = []
    private var page = 1
    private let defaultPageSize = 5
    private var realtimeClient: RealtimeFeedClient?
    private var requestGeneration = UUID()
    private var firstPageTask: Task<Void, Never>?
    private var rssDirectoryTask: Task<Void, Never>?
    private var xueqiuDirectoryTask: Task<Void, Never>?
    private var xueqiuDirectoryLoadedAt: Date?
    private let fetchPosts: (Int, Int, FeedSource) async throws -> [Post]
    private let fetchFlashPosts: (Int, Int, String?) async throws -> [Post]
    private let fetchYouTubePosts: (Int, Int, String?) async throws -> [Post]
    private let fetchXPosts: (Int, Int, String?, Bool) async throws -> [Post]
    private let fetchXFeedUsers: () async throws -> [XFeedUser]
    private let fetchXueqiuFeeds: () async throws -> [RSSFeedSource]
    private let fetchXTranslation: (String) async throws -> XTranslation
    private let fetchXTweetDetail: (String) async throws -> XTweetDetailItem
    private let fetchRSSFeeds: () async throws -> [RSSFeedSource]
    private let fetchRSSFeedPosts: (Int, Int, Int) async throws -> [Post]
    private let fetchWeChatFeedPosts: (Int, Int, Int) async throws -> [Post]
    private let fetchPostDetail: (Int) async throws -> Post
    private var loadingXTranslationIDs: Set<Int> = []
    private var loadingXQuotedTranslationIDs: Set<Int> = []
    private var loadingXReplyContextIDs: Set<Int> = []
    private var loadingXLiveDetailIDs: Set<Int> = []
    private var preloadedNewYorkTimesPosts: [Int: Post] = [:]
    private var loadingNewYorkTimesPostIDs: Set<Int> = []
    private var rssSelectionGeneration = UUID()
    private var weChatSelectionGeneration = UUID()
    private var selectedRSSPage = 1
    private let selectedRSSPageSize = 20
    private var selectedWeChatPage = 1
    private let selectedWeChatPageSize = 20
    private let serverURL: URL
    private let diskCache: FeedDiskCache
    #if DEBUG
    private let usesFeedUIFixture: Bool
    #endif

    init(
        source initialSource: FeedSource? = nil,
        fetchPosts injectedFetchPosts: ((Int, Int, FeedSource) async throws -> [Post])? = nil,
        fetchFlashPosts: ((Int, Int, String?) async throws -> [Post])? = nil,
        fetchYouTubePosts: ((Int, Int, String?) async throws -> [Post])? = nil,
        fetchXPosts: ((Int, Int, String?) async throws -> [Post])? = nil,
        fetchXPostsWithCachePolicy: ((Int, Int, String?, Bool) async throws -> [Post])? = nil,
        fetchXFeedUsers: (() async throws -> [XFeedUser])? = nil,
        fetchXueqiuFeeds: (() async throws -> [RSSFeedSource])? = nil,
        fetchXTranslation: ((String) async throws -> XTranslation)? = nil,
        fetchXTweetDetail: ((String) async throws -> XTweetDetailItem)? = nil,
        fetchRSSFeeds: (() async throws -> [RSSFeedSource])? = nil,
        fetchRSSFeedPosts: ((Int, Int, Int) async throws -> [Post])? = nil,
        fetchWeChatFeedPosts: ((Int, Int, Int) async throws -> [Post])? = nil,
        fetchPostDetail: ((Int) async throws -> Post)? = nil,
        diskCache: FeedDiskCache = .shared
    ) {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        let override = environment["AI_FEED_SOURCE"]
        let usesXFeedPreview = ProcessInfo.processInfo.arguments.contains("--x-feed-preview")
        let usesXueqiuTapPreview = ProcessInfo.processInfo.arguments.contains("--xueqiu-tap-preview")
        let fixture = environment["AI_FEED_UI_FIXTURE"].map { payload in
            do {
                return try JSONDecoder().decode([String: [Post]].self, from: Data(payload.utf8))
            } catch {
                preconditionFailure("Invalid feed UI fixture: \(error)")
            }
        }
        usesFeedUIFixture = fixture != nil
        let fetchPosts = fixture.map { posts in
            { (page: Int, limit: Int, source: FeedSource) async throws -> [Post] in
                Array((posts[source.rawValue] ?? []).dropFirst((page - 1) * limit).prefix(limit))
            }
        } ?? injectedFetchPosts
        #else
        let override: String? = nil
        let fetchPosts = injectedFetchPosts
        #endif
        source = initialSource
            ?? FeedSource(rawValue: override ?? UserDefaults.standard.string(forKey: "feed.source") ?? "x")
            ?? .x
        let serverURL = ServerConfiguration.currentURL
        self.serverURL = serverURL
        #if DEBUG
        self.diskCache = usesFeedUIFixture
            ? FeedDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent("feed-ui-fixture-\(UUID())"))
            : diskCache
        #else
        self.diskCache = diskCache
        #endif
        let client = APIClient(baseURL: serverURL)
        self.fetchXTranslation = fetchXTranslation ?? { tweetID in
            try await client.fetchXTranslation(tweetID: tweetID)
        }
        self.fetchXTweetDetail = fetchXTweetDetail ?? { tweetID in
            try await client.fetchXTweetDetail(tweetID: tweetID)
        }
        self.fetchXFeedUsers = fetchXFeedUsers ?? { try await client.fetchXFeedUsers() }
        self.fetchXueqiuFeeds = fetchXueqiuFeeds ?? { try await client.fetchXueqiuFeeds() }
        if let fetchXPostsWithCachePolicy {
            self.fetchXPosts = fetchXPostsWithCachePolicy
        } else if let fetchXPosts {
            self.fetchXPosts = { page, limit, author, _ in
                try await fetchXPosts(page, limit, author)
            }
        } else if let fetchPosts {
            self.fetchXPosts = { page, limit, _, _ in try await fetchPosts(page, limit, .x) }
        } else {
            self.fetchXPosts = { page, limit, author, bypassCache in
                #if DEBUG
                if usesXFeedPreview { return page == 1 ? Self.xFeedPreviewPosts : [] }
                #endif
                return try await client.fetchPosts(
                    page: page,
                    limit: limit,
                    source: .x,
                    xUserID: author,
                    bypassCache: bypassCache
                )
            }
        }
        self.fetchRSSFeeds = fetchRSSFeeds ?? { try await client.fetchRSSFeeds() }
        self.fetchRSSFeedPosts = fetchRSSFeedPosts ?? { feedID, page, limit in
            try await client.fetchRSSFeedPosts(feedID: feedID, page: page, limit: limit)
        }
        self.fetchWeChatFeedPosts = fetchWeChatFeedPosts ?? fetchRSSFeedPosts ?? { feedID, page, limit in
            try await client.fetchRSSFeedPosts(
                feedID: feedID,
                page: page,
                limit: limit,
                includesAllScores: true
            )
        }
        self.fetchPostDetail = fetchPostDetail ?? { postID in
            try await client.fetchPost(id: postID)
        }
        if let fetchFlashPosts {
            self.fetchFlashPosts = fetchFlashPosts
        } else if let fetchPosts {
            self.fetchFlashPosts = { page, limit, _ in
                try await fetchPosts(page, limit, .flash)
            }
        } else {
            self.fetchFlashPosts = { page, limit, category in
                try await client.fetchPosts(
                    page: page,
                    limit: limit,
                    source: .flash,
                    flashCategory: category
                )
            }
        }
        if let fetchYouTubePosts {
            self.fetchYouTubePosts = fetchYouTubePosts
        } else if let fetchPosts {
            self.fetchYouTubePosts = { page, limit, _ in
                try await fetchPosts(page, limit, .youtube)
            }
        } else {
            self.fetchYouTubePosts = { page, limit, person in
                try await client.fetchPosts(
                    page: page,
                    limit: limit,
                    source: .youtube,
                    youtubePerson: person
                )
            }
        }
        #if DEBUG
        if usesXueqiuTapPreview {
            self.fetchPosts = { _, _, _ in Self.xueqiuTapPreviewPosts }
        } else if let fetchPosts {
            self.fetchPosts = fetchPosts
        } else {
            self.fetchPosts = { page, limit, source in
                try await client.fetchPosts(page: page, limit: limit, source: source)
            }
        }
        #else
        if let fetchPosts {
            self.fetchPosts = fetchPosts
        } else {
            self.fetchPosts = { page, limit, source in
                try await client.fetchPosts(page: page, limit: limit, source: source)
            }
        }
        #endif
    }

    func loadRSSFeedsIfNeeded(forceRefresh: Bool = false) async {
        guard !Task.isCancelled else { return }
        if let rssDirectoryTask {
            await rssDirectoryTask.value
            return
        }
        guard forceRefresh || rssFeeds.isEmpty else { return }
        let task = Task {
            defer { rssDirectoryTask = nil }
            do {
                let feeds = try await fetchRSSFeeds()
                if feeds != rssFeeds {
                    var avatars: [Int: URL] = [:]
                    for feed in feeds { avatars[feed.id] = feed.preferredAvatarURL }
                    rssAvatarURLs = avatars
                    rssFeeds = feeds
                }
                if directoryErrors[.rss] != nil { directoryErrors[.rss] = nil }
                if directoryErrors[.wechat] != nil { directoryErrors[.wechat] = nil }
            } catch {
                let message = NetworkErrorPresentation.message(for: error)
                directoryErrors[.rss] = message
                directoryErrors[.wechat] = message
            }
        }
        rssDirectoryTask = task
        await task.value
    }

    func selectedFeedFailure(for source: FeedSource) -> SelectedFeedFailure? {
        switch source {
        case .rss: rssSelectionFailure
        case .wechat: weChatSelectionFailure
        default: nil
        }
    }

    func retrySelectedFeed(_ source: FeedSource) async {
        guard self.source == source, !Task.isCancelled else { return }
        switch (source, selectedFeedFailure(for: source)) {
        case (.rss, .firstPage?):
            guard let feedID = selectedRSSFeedID, !isLoadingRSSSelection else { return }
            await selectRSSFeed(feedID)
        case (.wechat, .firstPage?):
            guard let feedID = selectedWeChatFeedID, !isLoadingWeChatSelection else { return }
            await selectWeChatFeed(feedID)
        case (.rss, .nextPage?):
            guard let last = selectedRSSPosts.last else { return }
            await loadMoreSelectedRSSIfNeeded(current: last)
        case (.wechat, .nextPage?):
            guard let last = selectedWeChatPosts.last else { return }
            await loadMoreSelectedWeChatIfNeeded(current: last)
        default:
            break
        }
    }

    func retryFailedPage() async {
        switch failedPage {
        case .firstPage:
            await refresh()
        case .nextPage:
            guard let last = posts.last else { return }
            await loadMoreIfNeeded(current: last)
        case nil:
            break
        }
    }

    func selectRSSFeed(_ feedID: Int?) async {
        let generation = UUID()
        rssSelectionGeneration = generation
        isLoadingMoreRSSSelection = false
        rssSelectionFailure = nil
        if selectedRSSFeedID != feedID { selectedRSSPosts = [] }
        selectedRSSFeedID = feedID
        selectedRSSPage = 1
        canLoadMoreRSSSelection = false
        guard let feedID else {
            isLoadingRSSSelection = false
            return
        }
        isLoadingRSSSelection = true
        defer { if rssSelectionGeneration == generation { isLoadingRSSSelection = false } }
        do {
            let key = "\(serverURL.absoluteString)|rss-account|\(feedID)"
            async let fresh = fetchRSSFeedPosts(feedID, 1, selectedRSSPageSize)
            if selectedRSSPosts.isEmpty,
               let saved = await DisplaySnapshotCache.pages.load([Post].self, key: key, maximumAge: 86400),
               !Task.isCancelled, rssSelectionGeneration == generation {
                selectedRSSPosts = saved.value
            }
            let result = try await fresh
            guard !Task.isCancelled, rssSelectionGeneration == generation else { return }
            selectedRSSPosts = result
            await DisplaySnapshotCache.pages.save(result, key: key, at: Date())
            guard !Task.isCancelled, rssSelectionGeneration == generation else { return }
            canLoadMoreRSSSelection = !result.isEmpty
            schedulePresentationPrewarm(for: result)
            scheduleNewYorkTimesPrefetch(for: result)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, rssSelectionGeneration == generation else { return }
            rssSelectionFailure = .firstPage
        }
    }

    func loadMoreSelectedRSSIfNeeded(current post: Post) async {
        guard !Task.isCancelled,
              let feedID = selectedRSSFeedID,
              post.id == selectedRSSPosts.last?.id,
              canLoadMoreRSSSelection,
              !isLoadingRSSSelection,
              !isLoadingMoreRSSSelection else { return }
        let nextPage = selectedRSSPage + 1
        let generation = rssSelectionGeneration
        isLoadingMoreRSSSelection = true
        defer { if rssSelectionGeneration == generation { isLoadingMoreRSSSelection = false } }
        do {
            let result = try await fetchRSSFeedPosts(feedID, nextPage, selectedRSSPageSize)
            guard !Task.isCancelled, rssSelectionGeneration == generation else { return }
            var existingIDs = Set(selectedRSSPosts.map(\.id))
            selectedRSSPosts += result.filter { existingIDs.insert($0.id).inserted }
            selectedRSSPage = nextPage
            canLoadMoreRSSSelection = !result.isEmpty
            rssSelectionFailure = nil
            schedulePresentationPrewarm(for: result)
            scheduleNewYorkTimesPrefetch(for: result)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, rssSelectionGeneration == generation else { return }
            rssSelectionFailure = .nextPage
        }
    }

    func selectWeChatFeed(_ feedID: Int?) async {
        let generation = UUID()
        weChatSelectionGeneration = generation
        isLoadingMoreWeChatSelection = false
        weChatSelectionFailure = nil
        if selectedWeChatFeedID != feedID { selectedWeChatPosts = [] }
        selectedWeChatFeedID = feedID
        selectedWeChatPage = 1
        canLoadMoreWeChatSelection = false
        guard let feedID else {
            isLoadingWeChatSelection = false
            return
        }
        isLoadingWeChatSelection = true
        defer { if weChatSelectionGeneration == generation { isLoadingWeChatSelection = false } }
        do {
            let key = "\(serverURL.absoluteString)|weChat-account|\(feedID)"
            async let fresh = fetchWeChatFeedPosts(feedID, 1, selectedWeChatPageSize)
            if selectedWeChatPosts.isEmpty,
               let saved = await DisplaySnapshotCache.pages.load([Post].self, key: key, maximumAge: 86400),
               !Task.isCancelled, weChatSelectionGeneration == generation {
                selectedWeChatPosts = saved.value
            }
            let result = try await fresh
            guard !Task.isCancelled, weChatSelectionGeneration == generation else { return }
            selectedWeChatPosts = result
            await DisplaySnapshotCache.pages.save(result, key: key, at: Date())
            guard !Task.isCancelled, weChatSelectionGeneration == generation else { return }
            canLoadMoreWeChatSelection = !result.isEmpty
            schedulePresentationPrewarm(for: result)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, weChatSelectionGeneration == generation else { return }
            weChatSelectionFailure = .firstPage
        }
    }

    func loadMoreSelectedWeChatIfNeeded(current post: Post) async {
        guard !Task.isCancelled,
              let feedID = selectedWeChatFeedID,
              post.id == selectedWeChatPosts.last?.id,
              canLoadMoreWeChatSelection,
              !isLoadingWeChatSelection,
              !isLoadingMoreWeChatSelection else { return }
        let nextPage = selectedWeChatPage + 1
        let generation = weChatSelectionGeneration
        isLoadingMoreWeChatSelection = true
        defer { if weChatSelectionGeneration == generation { isLoadingMoreWeChatSelection = false } }
        do {
            let result = try await fetchWeChatFeedPosts(feedID, nextPage, selectedWeChatPageSize)
            guard !Task.isCancelled, weChatSelectionGeneration == generation else { return }
            var existingIDs = Set(selectedWeChatPosts.map(\.id))
            selectedWeChatPosts += result.filter { existingIDs.insert($0.id).inserted }
            selectedWeChatPage = nextPage
            canLoadMoreWeChatSelection = !result.isEmpty
            weChatSelectionFailure = nil
            schedulePresentationPrewarm(for: result)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, weChatSelectionGeneration == generation else { return }
            weChatSelectionFailure = .nextPage
        }
    }

    func selectFlashCategory(_ category: String?) async {
        guard source == .flash, selectedFlashCategory != category else { return }
        selectedFlashCategory = category
        posts = []
        pendingRealtimePosts = []
        page = 1
        canLoadMore = true
        cache[.flash] = nil
        await refresh()
    }

    func selectYouTubePerson(_ person: String?) async {
        let normalized = person?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selection = normalized?.isEmpty == false ? normalized : nil
        guard source == .youtube, selectedYouTubePerson != selection else { return }
        selectedYouTubePerson = selection
        posts = []
        pendingRealtimePosts = []
        page = 1
        canLoadMore = true
        cache[.youtube] = nil
        await refresh()
    }

    func loadXFeedUsersIfNeeded() async {
        guard xFeedUsers.isEmpty else { return }
        do {
            let users = try await fetchXFeedUsers()
            guard !Task.isCancelled else { return }
            xFeedUsers = users
            directoryErrors[.x] = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            directoryErrors[.x] = NetworkErrorPresentation.message(for: error)
        }
    }

    func takeRestoredXAnchor() -> Int? {
        defer { restoredXAnchor = nil }
        return restoredXAnchor
    }

    func selectXUser(_ user: XFeedUser?, leavingAnchor: Int? = nil) async {
        guard !Task.isCancelled, source == .x, selectedXUserID != user?.id else { return }
        let saved = previousXFeeds.firstIndex { $0.userID == user?.id }.map { previousXFeeds.remove(at: $0) }
        leaveCurrentFeed()
        if let snapshot = cache[.x], !snapshot.posts.isEmpty,
           snapshot.posts.count + snapshot.pending.count <= 360 {
            previousXFeeds.append((selectedXUserID, snapshot, leavingAnchor))
            var count = previousXFeeds.reduce(0) { $0 + $1.snapshot.posts.count + $1.snapshot.pending.count }
            while previousXFeeds.count > 5 || count > 360 {
                let oldest = previousXFeeds.removeFirst()
                count -= oldest.snapshot.posts.count + oldest.snapshot.pending.count
            }
        }
        selectedXUserID = user?.id
        selectedXAuthor = user?.screenName
        restoredXAnchor = saved?.anchor
        cache[.x] = saved?.snapshot
        restoreFeed(saved?.snapshot)
        if saved != nil {
            await checkForXTimelineUpdates()
        } else {
            await refresh()
        }
    }

    func prepareXueqiuForOpening() async {
        async let directory: Void = loadXueqiuDirectory()
        await prepareSource(.xueqiu)
        await directory
    }

    func loadXueqiuDirectory() async {
        if let xueqiuDirectoryTask { await xueqiuDirectoryTask.value; return }
        if let xueqiuDirectoryLoadedAt, Date().timeIntervalSince(xueqiuDirectoryLoadedAt) < 300 { return }
        let task = Task {
            defer { xueqiuDirectoryTask = nil }
            do {
                let feeds = try await fetchXueqiuFeeds()
                xueqiuFeeds = feeds
                xueqiuDirectoryLoadedAt = Date()
                directoryErrors[.xueqiu] = nil
                if let selection = selectedXueqiuFeedID, !feeds.contains(where: { $0.id == selection }) {
                    if source == .xueqiu {
                        await selectXueqiuFeed(nil)
                    } else {
                        selectedXueqiuFeedID = nil
                        cache[.xueqiu] = nil
                    }
                }
            } catch {
                directoryErrors[.xueqiu] = NetworkErrorPresentation.message(for: error)
            }
        }
        xueqiuDirectoryTask = task
        await task.value
    }

    func selectXueqiuFeed(_ feedID: Int?) async {
        guard source == .xueqiu, selectedXueqiuFeedID != feedID else { return }
        if let feedID, !xueqiuFeeds.contains(where: { $0.id == feedID }) { return }
        selectedXueqiuFeedID = feedID
        posts = []
        pendingRealtimePosts = []
        page = 1
        canLoadMore = false
        cache[.xueqiu] = nil
        await refresh()
    }

    private func prefetchNewYorkTimesDetails(for ids: Set<Int>) async {
        defer { loadingNewYorkTimesPostIDs.subtract(ids) }
        await withTaskGroup(of: Post?.self) { group in
            for id in ids {
                group.addTask { [fetchPostDetail] in try? await fetchPostDetail(id) }
            }
            for await detail in group {
                guard !Task.isCancelled else { return }
                if let detail, NewYorkTimesArticle(storedPost: detail) != nil {
                    preloadedNewYorkTimesPosts[detail.id] = detail
                }
            }
        }
    }

    func postForDisplay(_ post: Post, includePending: Bool = false) -> Post {
        guard let presentation = includePending ? xPresentation(for: post.id) : xPresentations[post.id] else {
            return post
        }
        var displayed = post
        if let detail = presentation.detail { displayed = displayed.replacingXLiveDetail(with: detail) }
        if let translation = presentation.translation { displayed = displayed.replacingTranslation(with: translation) }
        if let translation = presentation.quotedTranslation {
            displayed = displayed.replacingXQuotedTranslation(with: translation)
        }
        if let reply = presentation.reply { displayed = displayed.replacingXReplyContext(with: reply) }
        return displayed
    }

    func xTimelinePostForDisplay(_ post: Post) -> Post {
        let displayed = postForDisplay(post)
        guard let input = displayed.xBodyTranslationInput,
              let translation = FeedTranslationCache.shared.cachedXTranslation(
                tweetID: input.tweetID, original: input.original
              ) else { return displayed }
        return displayed.replacingTranslation(with: translation)
    }

    func xDeviceBodySource(for post: Post) -> (id: String, text: String, language: String?)? {
        if post.isXRetweetWrapper, let detail = xPresentations[post.id]?.detail {
            return (detail.id, detail.fullText, detail.lang)
        }
        guard let tweetID = post.xTweetID else { return nil }
        return (tweetID, post.xStoredOriginalContent, post.meta?.lang)
    }

    func applyXDeviceBody(_ text: String, to postID: Int) {
        guard xPresentation(for: postID)?.translation != text else { return }
        stageXPresentation(for: postID) { $0.translation = text }
    }

    func applyXDeviceQuote(_ text: String, to postID: Int) {
        guard xPresentation(for: postID)?.quotedTranslation != text else { return }
        stageXPresentation(for: postID) { $0.quotedTranslation = text }
    }

    func applyXDeviceReply(_ text: String, to postID: Int, reply: XReplyContext) {
        guard xPresentation(for: postID)?.reply?.textZH != text else { return }
        let translated = XReplyContext(
            id: reply.id, authorName: reply.authorName, screenName: reply.screenName,
            avatarURL: reply.avatarURL, text: reply.text, textZH: text
        )
        stageXPresentation(for: postID) { $0.reply = translated }
    }

    private func xPresentation(for postID: Int) -> XPresentation? {
        pendingXPresentations[postID] ?? xPresentations[postID]
    }

    private func stageXPresentation(for postID: Int, update: (inout XPresentation) -> Void) {
        var presentation = xPresentation(for: postID) ?? XPresentation()
        update(&presentation)
        pendingXPresentations[postID] = presentation
        scheduleXPresentationPublish()
    }

    func preloadedNewYorkTimesPost(for postID: Int) -> Post? {
        preloadedNewYorkTimesPosts[postID]
    }

    func posts(for source: FeedSource) -> [Post] {
        if source == self.source { return posts }
        return cache[source]?.posts ?? preparedPage(for: source)?.snapshot.posts ?? []
    }

    func hasLoadedFirstPage(for source: FeedSource) -> Bool {
        cache[source] != nil || preparedPage(for: source)?.isFresh == true
    }

    func prepareXAuthorPost(_ post: Post) async {
        async let engagement: Void = post.isXRetweetWrapper ? () : loadXEngagementIfNeeded(post)
        await translateXPostIfNeeded(post)
        await engagement
    }

    func translateXPostIfNeeded(_ post: Post) async {
        if post.isXRetweetWrapper {
            await loadXRetweetPresentationIfNeeded(post)
        } else {
            await translateXMainPostIfNeeded(post)
            await translateXQuotedPostIfNeeded(post)
        }
        await loadAndTranslateXReplyContextIfNeeded(post)
    }

    private func translateXMainPostIfNeeded(_ post: Post, isPrefetch: Bool = false) async {
        guard let input = post.xBodyTranslationInput,
              xPresentation(for: post.id)?.translation == nil,
              !loadingXTranslationIDs.contains(post.id) else { return }
        loadingXTranslationIDs.insert(post.id)
        defer { loadingXTranslationIDs.remove(post.id) }
        do {
            let value = try await resolvedXTranslation(input, isPrefetch: isPrefetch)
            guard !Task.isCancelled else { return }
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty, normalized != post.originalDisplayContent, Self.containsHanCharacters(normalized) else { return }
            stageXPresentation(for: post.id) { $0.translation = normalized }
        } catch is CancellationError {
            return
        } catch {
            // Translation is best-effort. Keep the original post visible on failure.
        }
    }

    func translateXQuotedPostIfNeeded(_ post: Post) async {
        guard let input = post.xQuoteTranslationInput,
              xPresentation(for: post.id)?.quotedTranslation == nil,
              !loadingXQuotedTranslationIDs.contains(post.id) else { return }
        loadingXQuotedTranslationIDs.insert(post.id)
        defer { loadingXQuotedTranslationIDs.remove(post.id) }
        do {
            let value = try await resolvedXTranslation(input)
            guard !Task.isCancelled else { return }
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty, normalized != input.original, Self.containsHanCharacters(normalized) else { return }
            stageXPresentation(for: post.id) { $0.quotedTranslation = normalized }
        } catch is CancellationError {
            return
        } catch {
            // Translation is best-effort. Keep the quoted source post visible on failure.
        }
    }

    private func loadAndTranslateXReplyContextIfNeeded(_ post: Post) async {
        guard post.needsXReplyContextRefresh || post.needsXReplyContextTranslation,
              let replyID = post.meta?.inReplyToStatusID?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !replyID.isEmpty,
              xPresentation(for: post.id)?.reply == nil,
              !loadingXReplyContextIDs.contains(post.id) else { return }
        loadingXReplyContextIDs.insert(post.id)
        defer { loadingXReplyContextIDs.remove(post.id) }
        do {
            let stored = post.meta?.replyContext
            let detail: XTweetDetailItem? = if stored?.displayText == nil {
                try await fetchXTweetDetail(replyID)
            } else {
                nil
            }
            let sourceText = stored?.text ?? detail?.fullText ?? ""
            let language = detail?.lang?.lowercased()
            let translatedText: String? = if Self.containsHanCharacters(sourceText)
                || language?.hasPrefix("zh") == true {
                nil
            } else {
                try? await resolvedXTranslation(.init(
                    tweetID: detail?.id ?? stored?.id ?? replyID, original: sourceText, sourceLanguage: language
                ))
            }
            guard !Task.isCancelled else { return }
            let reply = XReplyContext(
                id: detail?.id ?? stored?.id ?? replyID,
                authorName: detail?.author?.name ?? stored?.authorName,
                screenName: detail?.author?.screenName ?? stored?.screenName
                    ?? post.meta?.inReplyToScreenName,
                avatarURL: detail?.author?.profileImageURL ?? stored?.avatarURL,
                text: detail?.fullText ?? stored?.text,
                textZH: translatedText ?? stored?.textZH
            )
            stageXPresentation(for: post.id) { $0.reply = reply }
        } catch is CancellationError {
            return
        } catch {
            // Reply context is best-effort. Keep the compact reply label on failure.
        }
    }

    func loadXEngagementIfNeeded(_ post: Post) async {
        guard !post.isXRetweetWrapper,
              (post.meta?.metrics == nil || post.needsXLiveDetail),
              let tweetID = post.xTweetID,
              xPresentation(for: post.id)?.detail == nil,
              !loadingXLiveDetailIDs.contains(post.id) else { return }
        loadingXLiveDetailIDs.insert(post.id)
        defer { loadingXLiveDetailIDs.remove(post.id) }
        do {
            let detail = try await fetchXTweetDetail(tweetID)
            guard !Task.isCancelled else { return }
            XAuthorVerificationStore.shared.recordLive(handle: detail.author?.screenName, verified: detail.author?.verified)
            stageXPresentation(for: post.id) { $0.detail = detail }
        } catch is CancellationError {
            return
        } catch {
            // Engagement counts are best-effort. Keep the stored post visible on failure.
        }
    }

    private func loadXRetweetPresentationIfNeeded(_ post: Post, isPrefetch: Bool = false) async {
        guard let tweetID = post.xTweetID,
              xPresentation(for: post.id)?.detail == nil,
              !loadingXTranslationIDs.contains(post.id) else { return }
        loadingXTranslationIDs.insert(post.id)
        defer { loadingXTranslationIDs.remove(post.id) }
        do {
            let detail = try await fetchXTweetDetail(tweetID)
            guard !Task.isCancelled else { return }
            XAuthorVerificationStore.shared.recordLive(handle: detail.author?.screenName, verified: detail.author?.verified)
            let needsTranslation = detail.lang?.lowercased().hasPrefix("zh") != true
                && xPresentation(for: post.id)?.translation == nil
            if !isPrefetch || !needsTranslation {
                stageXPresentation(for: post.id) { $0.detail = detail }
            }
            guard needsTranslation else { return }
            let value = try await resolvedXTranslation(.init(
                tweetID: detail.id, original: detail.fullText, sourceLanguage: detail.lang
            ), isPrefetch: isPrefetch)
            guard !Task.isCancelled else { return }
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty, normalized != detail.fullText else { return }
            stageXPresentation(for: post.id) {
                $0.detail = detail
                $0.translation = normalized
            }
        } catch is CancellationError {
            return
        } catch {
            // Keep the stored wrapper visible if live X presentation is unavailable.
        }
    }

    private func resolvedXTranslation(_ input: XTranslationInput, isPrefetch: Bool = false) async throws -> String {
        try await FeedTranslationCache.shared.translateXPost(
            tweetID: input.tweetID, original: input.original, sourceLanguage: input.sourceLanguage,
            replyContext: input.replyContext, isPrefetch: isPrefetch, using: fetchXTranslation
        )
    }

    private static func containsHanCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { (0x4E00...0x9FFF).contains(Int($0.value)) }
    }

    func setXTimelineScrolling(_ isScrolling: Bool) {
        guard isXTimelineScrolling != isScrolling else { return }
        isXTimelineScrolling = isScrolling
        if !isScrolling { scheduleXPresentationPublish() }
    }

    private func scheduleXPresentationPublish() {
        guard !isXTimelineScrolling, xPresentationPublishTask == nil,
              !pendingXPresentations.isEmpty || !pendingXPostUpdates.isEmpty else { return }
        xPresentationPublishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            xPresentationPublishTask = nil
            guard !isXTimelineScrolling else { return }
            if !pendingXPresentations.isEmpty {
                xPresentations.merge(pendingXPresentations) { _, latest in latest }
                pendingXPresentations.removeAll(keepingCapacity: true)
            }
            if !pendingXPostUpdates.isEmpty {
                let changes = pendingXPostUpdates
                pendingXPostUpdates.removeAll(keepingCapacity: true)
                if source == .x {
                    posts = posts.map { changes[$0.id] ?? $0 }
                    cache[source] = .init(posts: posts, page: page, canLoadMore: canLoadMore)
                    persistCurrentSnapshot()
                    let updatedPosts = Array(changes.values)
                    schedulePresentationPrewarm(for: updatedPosts)
                    pretranslateTimeline(updatedPosts)
                }
            }
        }
    }

    #if DEBUG
    private static var xueqiuTapPreviewPosts: [Post] {
        let json = #"""
        [{
          "id": 990001,
          "source": "xueqiu",
          "content": "这是用于验证首次点击的雪球正文，包含<a href=\"https://xueqiu.com/123456\">网页链接</a>和 $AAPL$ 标记。",
          "formatted_time": "刚刚",
          "post_link": "https://xueqiu.com/990001",
          "user": {"user_name": "模拟雪球用户", "user_screen_name": "模拟雪球用户"},
          "meta": {
            "rss_feed_name": "雪球-模拟用户",
            "rss_article_link": "https://xueqiu.com/990001",
            "metrics": {"replies": 12, "likes": 34}
          }
        }, {
          "id": 990002,
          "source": "xueqiu",
          "content": "这是带有[滴汗]表情的雪球正文，用于验证正文区域首次点击。",
          "formatted_time": "1分钟前",
          "post_link": "https://xueqiu.com/990002",
          "user": {"user_name": "表情文章用户", "user_screen_name": "表情文章用户"},
          "images": [{
            "url": "https://assets.imedao.com/ugc/images/face/emoji_13_coldsweat.png?v=1",
            "height": 24,
            "alt_text": "[滴汗]",
            "kind": "inline_emoji"
          }],
          "meta": {
            "rss_feed_name": "雪球-表情文章用户",
            "rss_article_link": "https://xueqiu.com/990002",
            "metrics": {"replies": 5, "likes": 8}
          }
        }]
        """#
        return (try? JSONDecoder().decode([Post].self, from: Data(json.utf8))) ?? []
    }

    private static var xFeedPreviewPosts: [Post] {
        let json = #"""
        [{
          "id": 2423252,
          "source": "x",
          "content": "今日AI美股信息差： 1. 血洗半导体！美股平均跌幅-4.2%，A股-8.5%，2倍3倍 ETF $SNXX $RAM $SOXL 暴跌17-27%，白毛股神：底部已到！ 2. $SPCX 暴跌7%到$124！星舰测试发动机无法点火，很尴尬，流通股29%都是空头，马斯克，这么多人做空你，你能忍？ 3. Kimi K3发布！一跃成为第三强，仅次于Claude Fable 5、GPT-5.6 Sol，国产AI竞争力说起就起 4. $AAPL 再涨2%创新高！苹果本地化接入了千问、百度AI，中国终于可以用苹果 AI 了 5. $GOOGL 暴跌4.5%，Gemini 3.5 Pro 发布推迟，写代码方面遥遥落后，相比 Codex、Claude、Cursor拿不出手",
          "formatted_time": "45分钟",
          "post_link": "https://x.com/web3annie/status/2077964813930799525",
          "user": {"user_name": "Annie 所长", "user_screen_name": "web3annie"},
          "videos": [{"url": "https://storage.googleapis.com/gtv-videos-bucket/sample/ForBiggerBlazes.mp4", "width": 1920, "height": 1080}],
          "meta": {
            "metrics": {"replies": 222, "retweets": 786, "likes": 12000, "views": 960000},
            "quoted_tweet": {"id": "99", "text": "引用原帖的完整内容", "author": {"name": "引用作者", "screenName": "quoted_author"}}
          }
        }]
        """#
        return (try? JSONDecoder().decode([Post].self, from: Data(json.utf8))) ?? []
    }
    #endif

    private func leaveCurrentFeed() {
        if cache[source] == nil, !posts.isEmpty, !pendingRealtimePosts.isEmpty {
            cache[source] = Snapshot(posts: posts, page: page, canLoadMore: canLoadMore)
        }
        if source == .x {
            if !pendingXPostUpdates.isEmpty {
                cache[.x]?.posts = posts.map { pendingXPostUpdates[$0.id] ?? $0 }
            }
            pendingXPostUpdates.removeAll(keepingCapacity: true)
            cancelXTimelinePrefetch()
            cancelPendingXPreparation()
            setXTimelineScrolling(false)
        }
        cache[source]?.pending = pendingRealtimePosts
        cache[source]?.xUpdate = pendingXUpdate
        arrivalsDuringLoad.removeAll()
        requestGeneration = UUID()
        firstPageTask?.cancel()
        firstPageTask = nil
        isLoading = false
        isLoadingMore = false
        failedPage = nil
        errorMessage = nil
    }

    private func restoreFeed(_ saved: Snapshot?) {
        if source == .x, let saved { seedCachedXTranslations(for: saved.posts) }
        posts = saved?.posts ?? []
        page = saved?.page ?? 1
        canLoadMore = saved?.canLoadMore ?? true
        if source == .x, let saved { preparePendingXUpdate(saved.pending) }
        pendingRealtimePosts = saved?.pending ?? []
        pendingXUpdate = saved?.xUpdate
        hasRestoredXUpdates = source == .x && !pendingRealtimePosts.isEmpty
        cache[source]?.pending = []
        cache[source]?.xUpdate = nil
        isSwitchingSource = cache[source] == nil
        if let saved { pretranslateTimeline(saved.posts) }
    }

    func select(_ next: FeedSource) {
        guard next != source else { return }
        leaveCurrentFeed()
        source = next

        // Recheck a previously empty channel on its next visit.
        if cache[next]?.posts.isEmpty == true { cache[next] = nil }
        let prepared = preparedPage(for: next)
        if cache[next] == nil, let prepared, prepared.isFresh {
            cache[next] = prepared.snapshot
        }
        restoreFeed(cache[next] ?? prepared?.snapshot)
        if prepared?.isFresh == true {
            preparedPages.removeValue(forKey: next)
            persistCurrentSnapshot()
            if next == .newYorkTimes {
                scheduleNewYorkTimesPrefetch(for: posts)
            }
        }

        // Retain shared work for the new page and either direction of the next swipe.
        let nearby = Set(adjacentSources(to: next) + [next, .xueqiu, .youtube, .flash])
        for candidate in Array(openingRequests.keys) where !nearby.contains(candidate) {
            openingRequests.removeValue(forKey: candidate)?.task.cancel()
        }
    }

    func loadInitial() async {
        guard !Task.isCancelled else { return }
        if let firstPageTask {
            await firstPageTask.value
            return
        }
        guard cache[source] == nil else { return }
        if posts.isEmpty, let prepared = preparedPage(for: source) {
            showPreparedSnapshot(prepared.snapshot)
        }
        await startFirstPage(restoringSnapshot: true)
    }

    func prepareVideoAndFlashPages() async {
        async let videos: Void = prepareSource(.youtube)
        await prepareSource(.flash)
        await videos
    }

    func prepareXForOpening() async {
        await prepareSource(.x)
    }

    func prepareAdjacentSources() async {
        let neighbors = adjacentSources(to: source)
        async let first: Void = prepareSource(neighbors.first)
        if neighbors.count == 2 { await prepareSource(neighbors.last) }
        await first
    }

    private func adjacentSources(to source: FeedSource) -> [FeedSource] {
        let sources = FeedSource.allCases
        guard let index = sources.firstIndex(of: source) else { return [] }
        return [index - 1, index + 1].filter(sources.indices.contains).map { sources[$0] }
    }

    private func usesDefaultFeed(_ source: FeedSource) -> Bool {
        switch source {
        case .flash: selectedFlashCategory == nil
        case .youtube: selectedYouTubePerson == nil
        case .x: selectedXUserID == nil
        case .xueqiu: selectedXueqiuFeedID == nil
        default: true
        }
    }

    private func preparedPage(for source: FeedSource) -> PreparedPage? {
        usesDefaultFeed(source) ? preparedPages[source] : nil
    }

    private func prepareSource(_ source: FeedSource?) async {
        guard !Task.isCancelled, let source, usesDefaultFeed(source), cache[source] == nil else { return }
        _ = try? await openingPage(for: source)
    }

    private func openingPage(for source: FeedSource) async throws -> Snapshot {
        if let prepared = preparedPages[source], prepared.isFresh { return prepared.snapshot }
        if let request = openingRequests[source] { return try await request.task.value }

        let id = UUID()
        let request = Task {
            defer {
                if openingRequests[source]?.id == id { openingRequests[source] = nil }
            }
            async let restoration: Void = restorePreparedPage(for: source)
            let limit = pageSize(for: source)
            do {
                let posts = try await fetchPage(1, limit: limit, source: source, bypassCache: source == .x)
                if source == .x { await prepareXTimelineBodies(posts) }
                await restoration
                try Task.checkCancellation()
                let snapshot = Snapshot(posts: posts, page: 1, canLoadMore: hasMorePages(source, count: posts.count))
                if self.source != source || firstPageTask == nil {
                    // Publish the prepared rows with their cached translations before a swipe selects them.
                    if source == .x { seedCachedXTranslations(for: posts) }
                    preparedPages[source] = PreparedPage(snapshot: snapshot, fetchedAt: Date())
                    schedulePresentationPrewarm(for: posts, source: source)
                }
                return snapshot
            } catch {
                await restoration
                try Task.checkCancellation()
                if let apiError = error as? APIError, case .sourceUnavailable = apiError {
                    preparedPages[source] = nil
                    await diskCache.remove(source: source, flashCategory: nil, serverURL: serverURL)
                }
                throw error
            }
        }
        openingRequests[source] = (id, request)
        return try await request.value
    }

    private func restorePreparedPage(for source: FeedSource) async {
        guard preparedPages[source] == nil,
              let saved = await diskCache.load(source: source, flashCategory: nil, serverURL: serverURL),
              !Task.isCancelled, preparedPages[source] == nil else { return }
        let snapshot = Snapshot(posts: saved.posts, page: saved.page, canLoadMore: saved.canLoadMore)
        if source == .x {
            seedCachedXTranslations(for: snapshot.posts)
            if #available(iOS 26.0, *) {
                FeedTranslationCache.shared.warmXTranslations(snapshot.posts.prefix(10).flatMap(\.xTranslationInputs))
            }
        }
        if source == self.source, posts.isEmpty, isLoading, usesDefaultFeed(source) {
            showPreparedSnapshot(snapshot)
        }
        preparedPages[source] = PreparedPage(snapshot: snapshot, fetchedAt: nil)
        schedulePresentationPrewarm(for: snapshot.posts, source: source)
    }

    private func showPreparedSnapshot(_ snapshot: Snapshot) {
        posts = snapshot.posts
        page = snapshot.page
        canLoadMore = snapshot.canLoadMore
        pretranslateTimeline(snapshot.posts)
    }

    private func hasMorePages(_ source: FeedSource, count: Int) -> Bool {
        source == .xueqiu || source == .wechat ? count == pageSize(for: source) : count > 0
    }

    private func pageSize(for source: FeedSource) -> Int {
        switch source {
        case .wechat, .weibo, .douyin, .baidu, .truth: 20
        case .flash: 20
        case .x: 10
        case .youtube: 10
        default: defaultPageSize
        }
    }

    func startRealtime() {
        #if DEBUG
        guard !usesFeedUIFixture else { return }
        #endif
        guard realtimeClient == nil else { return }
        let client = RealtimeFeedClient(baseURL: ServerConfiguration.currentURL)
        client.onEvent = { [weak self] event in self?.handleRealtime(event) }
        realtimeClient = client
        client.start()
    }

    func stopRealtime() {
        realtimeClient?.stop()
        realtimeClient = nil
    }

    func refresh() async {
        await startFirstPage(restoringSnapshot: false)
    }

    private func startFirstPage(restoringSnapshot: Bool) async {
        guard !Task.isCancelled else { return }
        arrivalsDuringLoad.removeAll()
        let generation = UUID()
        requestGeneration = generation
        firstPageTask?.cancel()
        if !restoringSnapshot {
            if source == .x {
                pendingXPostUpdates.removeAll(keepingCapacity: true)
                cancelXTimelinePrefetch()
            }
            openingRequests.removeValue(forKey: source)?.task.cancel()
            if preparedPages[source] != nil { preparedPages[source] = nil }
        }
        isLoading = true
        isLoadingMore = false
        failedPage = nil
        errorMessage = nil
        // The view and background preload share this request across tab visibility changes.
        let task = Task { await loadFirstPage(restoringSnapshot: restoringSnapshot, generation: generation) }
        firstPageTask = task
        await task.value
    }

    private func loadFirstPage(restoringSnapshot: Bool, generation: UUID) async {
        defer {
            if requestGeneration == generation {
                firstPageTask = nil
                isLoading = false
                arrivalsDuringLoad.removeAll()
            }
        }
        guard !Task.isCancelled, requestGeneration == generation else { return }
        let requestedSource = source
        let requestedFlashCategory = requestedSource == .flash ? selectedFlashCategory : nil
        let requestedYouTubePerson = selectedYouTubePerson
        let requestedXUserID = selectedXUserID

        let sharesOpeningPage = restoringSnapshot && usesDefaultFeed(requestedSource)
        let restoresFilteredFlash = restoringSnapshot && requestedSource == .flash && !sharesOpeningPage
        async let restoration: Void = restoresFilteredFlash
            ? restoreDiskSnapshot(source: requestedSource, flashCategory: requestedFlashCategory, generation: generation)
            : ()

        do {
            let snapshot: Snapshot
            if sharesOpeningPage {
                snapshot = try await openingPage(for: requestedSource)
            } else {
                let result = try await fetchPage(
                    1,
                    limit: pageSize(for: requestedSource),
                    source: requestedSource,
                    flashCategory: requestedFlashCategory,
                    youtubePerson: requestedYouTubePerson,
                    xAuthor: requestedXUserID,
                    xueqiuFeedID: selectedXueqiuFeedID,
                    bypassCache: requestedSource == .x || !restoringSnapshot
                )
                if requestedSource == .x, !restoringSnapshot || posts.isEmpty {
                    let visible = Set(posts.map(\.id))
                    await prepareXTimelineBodies(result.filter { !visible.contains($0.id) })
                }
                snapshot = Snapshot(posts: result, page: 1, canLoadMore: hasMorePages(requestedSource, count: result.count))
            }
            await restoration
            guard !Task.isCancelled, requestGeneration == generation else { return }
            var result = snapshot.posts
            let arrivals = Dictionary(uniqueKeysWithValues: arrivalsDuringLoad.map { ($0.post.id, $0) })
            if requestedSource == .x, restoringSnapshot, !result.isEmpty,
               let previousHead = posts.first(where: { arrivals[$0.id]?.isNew != true })?.id {
                if preparedPages[requestedSource] != nil { preparedPages[requestedSource] = nil }
                cache[requestedSource] = Snapshot(posts: posts, page: page, canLoadMore: canLoadMore)
                isSwitchingSource = false
                enqueueNewXTimelinePosts(result, previousHead: previousHead, previousPending: [])
                return
            }
            // A refresh can finish after a live arrival, even after the reader has opened it.
            if arrivalsDuringLoad.isEmpty {
                pendingRealtimePosts = []
            } else {
                var visibleIDs = Set(result.map(\.id))
                result = result.map { arrivals[$0.id]?.post ?? $0 }
                let accepted = posts.compactMap { post -> Post? in
                    guard let arrival = arrivals[post.id], arrival.isNew,
                          visibleIDs.insert(post.id).inserted else { return nil }
                    return arrival.post
                }
                result.insert(contentsOf: accepted, at: 0)
                pendingRealtimePosts.removeAll { arrivals[$0.id] == nil || visibleIDs.contains($0.id) }
            }
            if requestedSource == .x {
                if pendingRealtimePosts.isEmpty { cancelPendingXPreparation() }
                pendingXPostUpdates.removeAll(keepingCapacity: true)
                seedCachedXTranslations(for: result)
                pretranslateTimeline(result)
                schedulePresentationPrewarm(for: result)
            }
            posts = result
            pendingXUpdate = nil
            hasRestoredXUpdates = false
            page = snapshot.page
            canLoadMore = snapshot.canLoadMore
            isSwitchingSource = false
            cache[requestedSource] = Snapshot(posts: posts, page: page, canLoadMore: canLoadMore)
            if preparedPages[requestedSource] != nil { preparedPages[requestedSource] = nil }
            persistCurrentSnapshot()
            if requestedSource != .x { schedulePresentationPrewarm(for: result) }
            if requestedSource == .newYorkTimes {
                scheduleNewYorkTimesPrefetch(for: result)
            }
        } catch is CancellationError { } catch {
            await restoration
            guard !Task.isCancelled, requestGeneration == generation else { return }
            isSwitchingSource = false
            failedPage = .firstPage
            errorMessage = NetworkErrorPresentation.message(for: error)
            if let apiError = error as? APIError, case .sourceUnavailable = apiError {
                posts = []
                pendingRealtimePosts = []
                if requestedSource == .x { cancelPendingXPreparation() }
                pendingXUpdate = nil
                hasRestoredXUpdates = false
                canLoadMore = false
                cache.removeValue(forKey: requestedSource)
                if !sharesOpeningPage {
                    await diskCache.remove(source: requestedSource, flashCategory: requestedFlashCategory, serverURL: serverURL)
                }
            }
        }
    }

    func loadMoreIfNeeded(current post: Post, thresholdPostID: Int? = nil) async {
        guard !Task.isCancelled,
              !isSwitchingSource,
              pendingXUpdate?.restart != true,
              post.id == (thresholdPostID ?? posts.last?.id),
              failedPage != .firstPage,
              canLoadMore,
              !isLoadingMore,
              !isLoading else { return }
        let generation = requestGeneration
        let requestedSource = source
        let requestedFlashCategory = requestedSource == .flash ? selectedFlashCategory : nil
        let requestedYouTubePerson = selectedYouTubePerson
        let requestedXUserID = selectedXUserID
        let pageSize = pageSize(for: requestedSource)
        isLoadingMore = true
        defer { if requestGeneration == generation { isLoadingMore = false } }
        do {
            let result = try await fetchPage(
                page + 1,
                limit: pageSize,
                source: requestedSource,
                flashCategory: requestedFlashCategory,
                youtubePerson: requestedYouTubePerson,
                xAuthor: requestedXUserID,
                xueqiuFeedID: selectedXueqiuFeedID
            )
            guard !Task.isCancelled, requestGeneration == generation, pendingXUpdate?.restart != true else { return }
            if requestedSource == .x {
                let known = Set(posts.map(\.id)).union(pendingRealtimePosts.map(\.id))
                await prepareXTimelineBodies(result.filter { !known.contains($0.id) })
                guard !Task.isCancelled, requestGeneration == generation, pendingXUpdate?.restart != true else { return }
            }
            var ids = Set(posts.map(\.id))
            ids.formUnion(pendingRealtimePosts.map(\.id))
            let added = result.filter { ids.insert($0.id).inserted }
            if requestedSource == .x { seedCachedXTranslations(for: added) }
            schedulePresentationPrewarm(for: added)
            pretranslateTimeline(added)
            posts += added
            page += 1
            canLoadMore = hasMorePages(requestedSource, count: result.count)
            failedPage = nil
            errorMessage = nil
            cache[source] = .init(posts: posts, page: page, canLoadMore: canLoadMore)
            persistCurrentSnapshot()
            if requestedSource == .newYorkTimes {
                scheduleNewYorkTimesPrefetch(for: result)
            }
        } catch is CancellationError { } catch {
            guard !Task.isCancelled, requestGeneration == generation else { return }
            failedPage = .nextPage
            errorMessage = NetworkErrorPresentation.message(for: error)
        }
    }

    private func fetchPage(
        _ page: Int,
        limit: Int,
        source: FeedSource,
        flashCategory: String? = nil,
        youtubePerson: String? = nil,
        xAuthor: String? = nil,
        xueqiuFeedID: Int? = nil,
        bypassCache: Bool = false
    ) async throws -> [Post] {
        let result: [Post]
        switch source {
        case .flash:
            result = try await fetchFlashPosts(page, limit, flashCategory)
        case .youtube:
            result = try await fetchYouTubePosts(page, limit, youtubePerson)
        case .x:
            result = try await fetchXPosts(page, limit, xAuthor, bypassCache)
            XAuthorVerificationStore.shared.record(posts: result)
        case .xueqiu:
            if let xueqiuFeedID {
                result = try await fetchRSSFeedPosts(xueqiuFeedID, page, limit)
            } else {
                result = try await fetchPosts(page, limit, source)
            }
        default:
            result = try await fetchPosts(page, limit, source)
        }
        return result
    }

    var xTimelineNextPage: Int { page + 1 }

    private func prepareXTimelineBodies(_ posts: [Post]) async {
        guard !posts.isEmpty, !Task.isCancelled else { return }
        let candidates = posts.prefix(10)
        let leading = candidates.prefix(3)
        let cache = FeedTranslationCache.shared
        let firstBodies = leading.compactMap(\.xBodyTranslationInput)
        let bodyKeys = Set(firstBodies.map(\.key))
        let warming: [String] = if #available(iOS 26.0, *) {
            cache.warmXTranslations(firstBodies + candidates.flatMap(\.xTranslationInputs)).filter { bodyKeys.contains($0) }
        } else {
            []
        }
        let remote = leading.filter { post in
            guard post.needsXTranslation, xPresentation(for: post.id)?.translation == nil else { return false }
            guard let input = post.xBodyTranslationInput else { return post.isXRetweetWrapper }
            return cache.cachedXTranslation(tweetID: input.tweetID, original: input.original) == nil
        }
        guard !warming.isEmpty || !remote.isEmpty else { return }

        // Let Apple Translation and a small number of provider requests finish before insertion.
        let budget = Duration.milliseconds(2_600)
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                try? await Task.sleep(for: budget)
                return false
            }
            group.addTask { @MainActor in
                await cache.waitForXTranslations(warming, upTo: budget)
                return !remote.allSatisfy { post in
                    guard let input = post.xBodyTranslationInput else { return false }
                    return cache.cachedXTranslation(tweetID: input.tweetID, original: input.original) != nil
                } || remote.isEmpty
            }
            group.addTask { @MainActor in
                for post in remote.prefix(2) {
                    guard !Task.isCancelled else { break }
                    if post.isXRetweetWrapper {
                        await self.loadXRetweetPresentationIfNeeded(post, isPrefetch: true)
                    } else {
                        await self.translateXMainPostIfNeeded(post, isPrefetch: true)
                    }
                }
                return true
            }
            // Stop at the shared deadline or as soon as the first rows are ready.
            if await group.next() == true { _ = await group.next() }
            group.cancelAll()
        }
    }

    private func preparePendingXUpdate(_ posts: [Post]) {
        guard xPendingPreparationTask == nil, posts.prefix(3).contains(where: \.needsXTranslation) else { return }
        isPreparingXTimelineUpdate = true
        xPendingPreparationTask = Task { [weak self] in
            guard let self else { return }
            await prepareXTimelineBodies(posts)
            guard !Task.isCancelled else { return }
            xPendingPreparationTask = nil
            isPreparingXTimelineUpdate = false
        }
    }

    private func cancelPendingXPreparation() {
        guard let xPendingPreparationTask else { return }
        xPendingPreparationTask.cancel()
        self.xPendingPreparationTask = nil
        isPreparingXTimelineUpdate = false
    }

    private func seedCachedXTranslations(for posts: [Post]) {
        let cache = FeedTranslationCache.shared
        func translation(for input: XTranslationInput?) -> String? {
            guard let input else { return nil }
            return cache.cachedXTranslation(tweetID: input.tweetID, original: input.original)
        }
        var prepared: [Int: XPresentation] = [:]
        for post in posts {
            let body = translation(for: post.xBodyTranslationInput)
            let quote = translation(for: post.xQuoteTranslationInput)
            let existing = xPresentation(for: post.id) ?? XPresentation()
            var presentation = existing
            if let body { presentation.translation = body }
            if let quote { presentation.quotedTranslation = quote }
            if let replyText = translation(for: post.xReplyTranslationInput),
               let reply = post.xReplyContext {
                presentation.reply = XReplyContext(
                    id: reply.id, authorName: reply.authorName, screenName: reply.screenName,
                    avatarURL: reply.avatarURL, text: reply.text, textZH: replyText
                )
            }
            if (presentation.translation != existing.translation || presentation.quotedTranslation != existing.quotedTranslation
                || presentation.reply != existing.reply) || pendingXPresentations[post.id] != nil {
                prepared[post.id] = presentation
                pendingXPresentations[post.id] = nil
            }
        }
        if !prepared.isEmpty { xPresentations.merge(prepared) { _, latest in latest } }
    }

    private func pretranslateTimeline(_ posts: [Post]) {
        guard #available(iOS 26.0, *), source == .x, !posts.isEmpty else { return }
        let candidates = posts.prefix(10)
        // Reserve the shared server allowance for rows the user is reading.
        Task(priority: .utility) { [weak self] in
            guard self?.source == .x else { return }
            FeedTranslationCache.shared.warmXTranslations(candidates.flatMap(\.xTranslationInputs))
        }
    }

    func prefetchXTimelineRows(_ upcoming: [Post]) {
        guard source == .x, !upcoming.isEmpty else { return }
        let ids = upcoming.map(\.id)
        guard ids != xTimelinePrefetchIDs else { return }
        xTimelinePrefetchIDs = ids
        pretranslateTimeline(upcoming)
        xTimelinePrefetchTask?.cancel()
        xTimelinePrefetchTask = Task(priority: .utility) {
            await ImageLoader.prefetchXTimelineImages(for: upcoming)
        }
    }

    private func cancelXTimelinePrefetch() {
        xTimelinePrefetchTask?.cancel()
        xTimelinePrefetchTask = nil
        xTimelinePrefetchIDs.removeAll(keepingCapacity: true)
    }

    private func schedulePresentationPrewarm(for posts: [Post], source: FeedSource? = nil) {
        let page = source ?? self.source
        Task(priority: .utility) { await FeedPresentationPrewarmer.shared.warm(posts, source: page) }
        guard #available(iOS 26.0, *), [.truth, .rss, .youtube].contains(page) else { return }
        Task {
            let originals = posts.prefix(10).flatMap { post -> [String] in
                switch page {
                case .truth:
                    guard case .needsTranslation(let original) = post.truthPostBody else { return [] }
                    return [original]
                case .rss, .youtube:
                    let title = LocalTranslatedText.chineseText(post.feedChineseTitle) == nil ? [post.feedOriginalTitle] : []
                    return page == .rss ? title + [post.rssListContent] : title
                default:
                    return []
                }
            }
            await FeedTranslationCache.shared.pretranslate(originals)
        }
    }

    private func scheduleNewYorkTimesPrefetch(for posts: [Post]) {
        let ids = Set(posts.lazy.filter(\.isNewYorkTimes).map(\.id))
            .subtracting(loadingNewYorkTimesPostIDs)
        guard !ids.isEmpty else { return }
        loadingNewYorkTimesPostIDs.formUnion(ids)
        Task { [weak self] in
            await self?.prefetchNewYorkTimesDetails(for: ids)
        }
    }

    private func handleRealtime(_ event: RealtimeFeedClient.Event) {
        switch event {
        case .post(let post):
            receiveRealtimePost(post)
        case .taskCompleted(let name):
            guard task(name, updates: source) else { return }
            guard pendingRealtimePosts.isEmpty else { return }
            let generation = requestGeneration
            Task {
                guard requestGeneration == generation, !isLoading, pendingRealtimePosts.isEmpty else { return }
                if source == .x, !posts.isEmpty {
                    await checkForXTimelineUpdates()
                } else {
                    await refresh()
                }
            }
        case .deploymentStatus:
            break
        }
    }

    func checkForXTimelineUpdates() async {
        let generation = requestGeneration
        guard source == .x, checkingXGeneration != generation, !isLoading else { return }
        checkingXGeneration = generation
        defer { if checkingXGeneration == generation { checkingXGeneration = nil } }
        let previousHead = posts.first?.id
        let previousPending = Set(pendingRealtimePosts.map(\.id))
        guard let latest = try? await fetchPage(
            1, limit: pageSize(for: .x), source: .x, xAuthor: selectedXUserID, bypassCache: true
        ), !Task.isCancelled, requestGeneration == generation else { return }
        enqueueNewXTimelinePosts(latest, previousHead: previousHead, previousPending: previousPending)
    }

    func fetchXTopics(userID: String?) async throws -> XFeedTopicCatalog {
        try await APIClient(baseURL: serverURL).fetchXTopics(userID: userID)
    }

    func fetchXTopicPosts(topicID: Int, userID: String?) async throws -> XFeedTopicPosts {
        let result = try await APIClient(baseURL: serverURL).fetchXTopicPosts(topicID: topicID, userID: userID)
        let heads = result.groups.compactMap(\.first)
        await prepareXTimelineBodies(heads)
        try Task.checkCancellation()
        seedCachedXTranslations(for: heads)
        return result
    }

    private func enqueueNewXTimelinePosts(_ latest: [Post], previousHead: Int?, previousPending: Set<Int>) {
        var ids = Set<Int>()
        let firstPage = latest.filter { ids.insert($0.id).inserted }
        guard let last = firstPage.last else { return }
        let visible = Set(posts.map(\.id))
        let pending = Dictionary(uniqueKeysWithValues: pendingRealtimePosts.map { ($0.id, $0) })
        let additions = firstPage.filter { !visible.contains($0.id) }
        guard !additions.isEmpty else { return }

        // Keep the server's order. A live post may already be waiting or even visible.
        let restart = !visible.contains(last.id)
        let sameBoundary = pendingXUpdate?.firstPage.last?.id == last.id
        let waiting = pendingRealtimePosts.filter {
            !ids.contains($0.id) && (!restart || sameBoundary || !previousPending.contains($0.id))
        }
        let accepted: [Post]
        if restart {
            let carried = sameBoundary ? Set(pendingXUpdate?.firstPage.map(\.id) ?? []) : []
            let arrived = posts.prefix { $0.id != previousHead }
            accepted = (Array(arrived) + posts.dropFirst(arrived.count).filter { carried.contains($0.id) })
                .filter { !ids.contains($0.id) }
        } else {
            accepted = Array(posts.prefix { !ids.contains($0.id) })
        }
        pendingXUpdate = XUpdate(firstPage: Array(accepted.prefix(Self.pendingLimit)) + firstPage, restart: restart)
        let queued = Array((waiting + additions.map { pending[$0.id] ?? $0 }).prefix(Self.pendingLimit))
        let unseen = additions.filter { pending[$0.id] == nil }
        if !unseen.isEmpty {
            schedulePresentationPrewarm(for: unseen)
            pretranslateTimeline(unseen)
            preparePendingXUpdate(queued)
        }
        pendingRealtimePosts = queued
    }

    private func prependPending(_ additions: [Post]) {
        pendingRealtimePosts = Array((additions + pendingRealtimePosts).prefix(Self.pendingLimit))
    }

    func receiveRealtimePost(_ post: Post) {
        guard !isSwitchingSource || isLoading, matchesCurrentSource(post) else { return }
        if source == .x, let selectedXAuthor {
            let handle = post.user?.userScreenName?
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "@")))
                .lowercased()
            guard handle == selectedXAuthor.lowercased() else { return }
        }
        if source == .xueqiu, let selectedXueqiuFeedID {
            guard post.source?.lowercased() == "rss:\(selectedXueqiuFeedID)" else { return }
        }
        let existingIndex = posts.firstIndex(where: { $0.id == post.id })
        if isLoading {
            if let index = arrivalsDuringLoad.firstIndex(where: { $0.post.id == post.id }) {
                arrivalsDuringLoad[index].post = post
            } else {
                arrivalsDuringLoad.append((post, existingIndex == nil))
                if arrivalsDuringLoad.count > Self.pendingLimit { arrivalsDuringLoad.removeFirst() }
            }
        }
        if source == .x, existingIndex != nil {
            pendingXPostUpdates[post.id] = post
            scheduleXPresentationPublish()
            return
        }
        schedulePresentationPrewarm(for: [post])
        pretranslateTimeline([post])
        if let index = existingIndex {
            posts[index] = post
        } else if let index = pendingRealtimePosts.firstIndex(where: { $0.id == post.id }) {
            pendingRealtimePosts[index] = post
            return
        } else {
            if source == .x { preparePendingXUpdate([post]) }
            prependPending([post])
            return
        }
        cache[source] = .init(posts: posts, page: page, canLoadMore: canLoadMore)
        persistCurrentSnapshot()
    }

    func acceptPendingRealtimePosts() {
        guard !pendingRealtimePosts.isEmpty, !isPreparingXTimelineUpdate else { return }
        let existingIDs = Set(posts.map(\.id))
        let additions = pendingRealtimePosts.filter { !existingIDs.contains($0.id) }
        if let update = pendingXUpdate {
            let pageIDs = Set(update.firstPage.map(\.id))
            let current = Dictionary((posts + additions).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            var merged = additions.filter { !pageIDs.contains($0.id) }
            merged += update.firstPage.map { current[$0.id] ?? $0 }
            if update.restart {
                if !isLoading { requestGeneration = UUID() }
                isLoadingMore = false
                page = 1
                canLoadMore = true
                failedPage = nil
                errorMessage = nil
            } else if let last = update.firstPage.last, let index = posts.firstIndex(where: { $0.id == last.id }) {
                merged += posts.dropFirst(index + 1).filter { !pageIDs.contains($0.id) }
            }
            seedCachedXTranslations(for: merged.filter { !existingIDs.contains($0.id) })
            posts = merged
            pendingXUpdate = nil
        } else {
            if source == .x { seedCachedXTranslations(for: additions) }
            posts.insert(contentsOf: additions, at: 0)
        }
        pendingRealtimePosts = []
        hasRestoredXUpdates = false
        cache[source] = .init(posts: posts, page: page, canLoadMore: canLoadMore)
        persistCurrentSnapshot()
    }

    private func restoreDiskSnapshot(source: FeedSource, flashCategory: String?, generation: UUID) async {
        guard let snapshot = await diskCache.load(
            source: source,
            flashCategory: flashCategory,
            serverURL: serverURL
        ), !Task.isCancelled, requestGeneration == generation else { return }
        posts = snapshot.posts
        page = snapshot.page
        canLoadMore = snapshot.canLoadMore
        cache[source] = .init(posts: posts, page: page, canLoadMore: canLoadMore)
        isSwitchingSource = false
        schedulePresentationPrewarm(for: posts)
        pretranslateTimeline(posts)
    }

    private func persistCurrentSnapshot() {
        guard (source != .youtube || selectedYouTubePerson == nil),
              (source != .x || selectedXUserID == nil),
              (source != .xueqiu || selectedXueqiuFeedID == nil) else { return }
        let snapshot = FeedDiskSnapshot(
            schemaVersion: FeedDiskSnapshot.currentSchemaVersion,
            savedAt: Date(),
            source: source.rawValue,
            flashCategory: source == .flash ? selectedFlashCategory : nil,
            posts: posts,
            page: page,
            canLoadMore: canLoadMore
        )
        let serverURL = serverURL
        let diskCache = diskCache
        Task { await diskCache.save(snapshot, serverURL: serverURL) }
    }

    func matchesCurrentSource(_ post: Post) -> Bool {
        switch source {
        case .newYorkTimes: return post.source == source.rawValue
        case .wechat: return APIClient.weChatFeedIDs.contains { post.source == "rss:\($0)" }
        case .x: return post.sourceName == "X"
        case .bilibili: return post.isBilibili
        case .zhihu: return post.sourceName == "知乎"
        case .truth: return post.sourceName == "Truth"
        case .xueqiu: return xueqiuFeeds.contains { post.source == "rss:\($0.id)" }
        case .rss: return post.isRSS && !post.hasDedicatedFeedTab
        case .laozhong: return post.isRSS && post.tagNames.contains("老中")
        case .youtube:
            // The server applies the person filter using channel metadata.
            return selectedYouTubePerson == nil && post.isRSS && post.tagNames.contains("YouTube")
        case .flash:
            guard post.isFlash else { return false }
            guard let selectedFlashCategory else { return true }
            return post.meta?.flashCategory == selectedFlashCategory
        case .weibo, .douyin, .baidu: return false
        }
    }

    private func task(_ name: String, updates source: FeedSource) -> Bool {
        switch source {
        case .newYorkTimes, .wechat: return name == "rss"
        case .x: return name == "x" || name == "x_home" || name == "x_home_following"
        case .weibo: return name == "weibo_hot"
        case .douyin: return name == "douyin_hot"
        case .baidu: return false
        case .bilibili: return name == "bilibili"
        case .zhihu: return name == "zhihu"
        case .truth: return name == "truth"
        case .xueqiu: return name == "rss"
        case .rss, .laozhong, .youtube: return name == "rss"
        case .flash: return name.contains("flash")
        }
    }
}

@MainActor
final class WeiboFollowingFeedModel: ObservableObject {
    @Published private(set) var posts: [Post] = []
    @Published private(set) var directoryPosts: [Post] = []
    @Published private(set) var selectedFeedID: Int?
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var canLoadMore = true
    @Published private(set) var errorMessage: String?

    private var requestGeneration = UUID()
    private var failedPage: NewsFeedViewModel.SelectedFeedFailure?
    private var page = 1
    private let pageSize: Int
    private let fetchPosts: (Int, Int, Int?) async throws -> [Post]

    init(
        pageSize: Int = 20,
        fetchPosts: ((Int, Int, Int?) async throws -> [Post])? = nil
    ) {
        self.pageSize = pageSize
        if let fetchPosts {
            self.fetchPosts = fetchPosts
        } else {
            let client = APIClient(baseURL: ServerConfiguration.currentURL)
            self.fetchPosts = { page, limit, feedID in
                try await client.fetchWeiboFollowingPosts(page: page, limit: limit, feedID: feedID)
            }
        }
    }

    func loadInitial() async {
        guard posts.isEmpty, !isLoading else { return }
        await refresh()
    }

    func refresh() async {
        guard !isLoading else { return }
        let generation = UUID()
        requestGeneration = generation
        isLoadingMore = false
        isLoading = true
        failedPage = nil
        errorMessage = nil
        defer {
            if requestGeneration == generation { isLoading = false }
        }
        do {
            let result = try await fetchPosts(1, pageSize, selectedFeedID)
            guard !Task.isCancelled, requestGeneration == generation else { return }
            var seen = Set<Int>()
            posts = result.filter { seen.insert($0.id).inserted }
            if selectedFeedID == nil { directoryPosts = posts }
            page = 1
            canLoadMore = !result.isEmpty
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requestGeneration == generation else { return }
            failedPage = .firstPage
            errorMessage = NetworkErrorPresentation.message(for: error)
        }
    }

    func selectFeed(_ feedID: Int?) async {
        guard selectedFeedID != feedID else { return }
        requestGeneration = UUID()
        isLoading = false
        isLoadingMore = false
        selectedFeedID = feedID
        posts = []
        page = 1
        canLoadMore = true
        await refresh()
    }

    func loadMoreIfNeeded(current post: Post) async {
        guard !Task.isCancelled, post.id == posts.last?.id,
              failedPage != .firstPage,
              canLoadMore, !isLoading, !isLoadingMore else { return }
        let generation = requestGeneration
        isLoadingMore = true
        defer {
            if requestGeneration == generation { isLoadingMore = false }
        }
        do {
            let result = try await fetchPosts(page + 1, pageSize, selectedFeedID)
            guard !Task.isCancelled, requestGeneration == generation else { return }
            var existingIDs = Set(posts.map(\.id))
            posts += result.filter { existingIDs.insert($0.id).inserted }
            if selectedFeedID == nil { directoryPosts = posts }
            page += 1
            canLoadMore = !result.isEmpty
            failedPage = nil
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requestGeneration == generation else { return }
            failedPage = .nextPage
            errorMessage = NetworkErrorPresentation.message(for: error)
        }
    }

    func retryFailedPage() async {
        switch failedPage {
        case .firstPage:
            await refresh()
        case .nextPage:
            guard let last = posts.last else { return }
            await loadMoreIfNeeded(current: last)
        case nil:
            break
        }
    }
}
