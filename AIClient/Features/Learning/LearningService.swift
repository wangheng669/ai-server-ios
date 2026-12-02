import Foundation
import Observation

struct LearningResponse<Content: Decodable>: Decodable {
    let data: Content
}

struct LearningService {
    static let sourceURL = URL(string: "https://www.futunn.com/learn/wiki")!
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.urlCache = .shared
        return URLSession(configuration: configuration)
    }()

    let baseURL: URL
    private let session: URLSession
    private let allowsSnapshots: Bool
    private var learningURL: URL { baseURL.appending(path: "api/ios/v1/learning") }

    init(baseURL: URL = ServerConfiguration.currentURL, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.session = session ?? Self.defaultSession
        allowsSnapshots = session == nil
    }

    func fetchCatalog(onCached: (@MainActor (LearningCatalog) -> Void)? = nil) async throws -> LearningCatalog {
        try await fetchOverview("catalog", onCached: onCached)
    }

    func fetchTopic(id: String) async throws -> LearningTopic {
        let topic: LearningTopic = try await fetch(request(for: learningURL.appending(path: "topics").appending(path: id)))
        guard topic.id == id, topic.detail != nil else { throw LearningError.invalidResponse }
        return topic
    }

    func fetchBookshelf(onCached: (@MainActor (LearningBookshelf) -> Void)? = nil) async throws -> LearningBookshelf {
        try await fetchOverview(
            "bookshelf",
            cachePolicy: .reloadIgnoringLocalCacheData,
            onCached: onCached
        )
    }

    func fetchConcepts(onCached: (@MainActor (KnowledgeConceptLibrary) -> Void)? = nil) async throws -> KnowledgeConceptLibrary {
        try await fetchOverview("concepts", onCached: onCached)
    }

    func fetchConcept(id: String) async throws -> KnowledgeConceptDetail {
        try await fetch(request(for: learningURL.appending(path: "concepts").appending(path: id)))
    }

    func fetchVideoLessons(onCached: (@MainActor (LearningVideoLibrary) -> Void)? = nil) async throws -> LearningVideoLibrary {
        try await fetchOverview("video-lessons", onCached: onCached)
    }

    func fetchVideoLesson(id: String) async throws -> LearningVideoLesson {
        let lesson: LearningVideoLesson = try await fetch(request(for: learningURL.appending(path: "video-lessons").appending(path: id)))
        guard lesson.id == id else { throw LearningError.invalidResponse }
        return lesson
    }

    private func fetchOverview<Value: Decodable>(
        _ path: String,
        cachePolicy: URLRequest.CachePolicy = .reloadRevalidatingCacheData,
        onCached: (@MainActor (Value) -> Void)? = nil
    ) async throws -> Value {
        let request = request(for: learningURL.appending(path: path), cachePolicy: cachePolicy)
        guard allowsSnapshots else { return try await fetch(request) }
        do {
            return try await loadDisplayPage(request: request, session: session,
                                             cache: .knowledge, unchangedWriteInterval: 300,
                                             onCached: onCached, decode: decode)
        } catch let error as URLError where error.code == .badServerResponse {
            throw LearningError.invalidResponse
        }
    }

    private func request(for url: URL, cachePolicy: URLRequest.CachePolicy = .reloadRevalidatingCacheData) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: cachePolicy)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func fetch<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LearningError.invalidResponse
        }
        return try decode(data)
    }

    private func decode<Value: Decodable>(_ data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LearningResponse<Value>.self, from: data).data
    }
}

@MainActor
@Observable
final class LearningContentRepository {
    private var topics: [String: LearningTopic] = [:]
    private(set) var errorMessages: [String: String] = [:]
    private let service: LearningService
    @ObservationIgnored private var requests: [String: Task<Void, Never>] = [:]

    init(service: LearningService = LearningService()) {
        self.service = service
    }

    func topic(id: String) -> LearningTopic? {
        topics[id]
    }

    func load(id: String) async {
        guard !Task.isCancelled, topics[id] == nil else { return }
        if let request = requests[id] {
            await request.value
            return
        }
        errorMessages[id] = nil
        let request = Task {
            defer { requests[id] = nil }
            do {
                topics[id] = try await service.fetchTopic(id: id)
            } catch is CancellationError {
                return
            } catch {
                errorMessages[id] = error.localizedDescription
            }
        }
        requests[id] = request
        await request.value
    }

    func prefetch(_ topics: ArraySlice<LearningTopic>) async {
        await withTaskGroup(of: Void.self) { group in
            for topic in topics where self.topics[topic.id] == nil {
                group.addTask { await self.load(id: topic.id) }
            }
        }
    }
}

@MainActor
@Observable
private final class LearningPageRefresh {
    private var request: Task<Void, Never>?
    @ObservationIgnored private var verifiedAt: Date?
    private(set) var errorMessage: String?
    private(set) var showsSavedContent = false

    var isLoading: Bool { request != nil }

    func load<Value>(
        force: Bool, hasValue: Bool,
        fetch: @escaping ((@MainActor (Value) -> Void)?) async throws -> Value,
        apply: @escaping @MainActor (Value) -> Void
    ) async {
        guard !Task.isCancelled else { return }
        if let request {
            await request.value
            return
        }
        if !force, errorMessage == nil, let verifiedAt, Date().timeIntervalSince(verifiedAt) < 300 { return }
        let task = Task {
            defer { request = nil }
            errorMessage = nil
            do {
                let restore: (@MainActor (Value) -> Void)?
                if hasValue {
                    restore = nil
                } else {
                    restore = { value in
                        apply(value)
                        self.showsSavedContent = true
                    }
                }
                let value = try await fetch(restore)
                apply(value)
                verifiedAt = .now
                showsSavedContent = false
            } catch is CancellationError {
                return
            } catch {
                showsSavedContent = showsSavedContent || verifiedAt != nil
                errorMessage = error.localizedDescription
            }
        }
        request = task
        await task.value
    }
}

@MainActor
@Observable
final class LearningStore {
    private let catalogRefresh = LearningPageRefresh()
    private let booksRefresh = LearningPageRefresh()
    private let conceptsRefresh = LearningPageRefresh()
    private let videosRefresh = LearningPageRefresh()
    private let service: LearningService
    @ObservationIgnored private var bookCoverTask: Task<Void, Never>?
    @ObservationIgnored private var conceptCoverTask: Task<Void, Never>?

    private(set) var catalog: LearningCatalog?
    var milestones: [LearningMilestone] { catalog?.milestones ?? [] }
    private(set) var bookshelf: LearningBookshelf? {
        didSet {
            let covers = bookshelf?.books.prefix(3).compactMap(\.coverURL) ?? []
            if covers != oldValue?.books.prefix(3).compactMap(\.coverURL) {
                bookCoverTask?.cancel()
                bookCoverTask = prepareCovers(covers, size: CGSize(width: 120, height: 128))
            }
        }
    }
    private(set) var conceptLibrary: KnowledgeConceptLibrary? {
        didSet {
            let cover = conceptLibrary?.concepts.first?.coverURL
            if cover != oldValue?.concepts.first?.coverURL {
                conceptCoverTask?.cancel()
                conceptCoverTask = cover.flatMap { prepareCovers([$0], size: CGSize(width: 68, height: 68)) }
            }
        }
    }
    private(set) var videoLibrary: LearningVideoLibrary?

    var isLoading: Bool { catalogRefresh.isLoading }
    var isBookshelfLoading: Bool { booksRefresh.isLoading }
    var isConceptLibraryLoading: Bool { conceptsRefresh.isLoading }
    var isVideoLibraryLoading: Bool { videosRefresh.isLoading }
    var errorMessage: String? { catalogRefresh.errorMessage }
    var bookshelfErrorMessage: String? { booksRefresh.errorMessage }
    var conceptLibraryErrorMessage: String? { conceptsRefresh.errorMessage }
    var videoLibraryErrorMessage: String? { videosRefresh.errorMessage }

    init(service: LearningService = LearningService()) { self.service = service }

    var savedContentNotice: String? {
        let saved = [catalogRefresh, booksRefresh, conceptsRefresh, videosRefresh].filter(\.showsSavedContent)
        guard !saved.isEmpty else { return nil }
        return saved.contains(where: \.isLoading) ? "已显示上次保存的内容 · 正在更新" : "部分内容暂未更新"
    }

    func loadOverview(force: Bool = false) async {
        async let catalog: Void = load(force: force)
        async let books: Void = loadBookshelf(force: force)
        async let concepts: Void = loadConceptLibrary(force: force)
        async let videos: Void = loadVideoLibrary(force: force)
        _ = await (catalog, books, concepts, videos)
    }

    private func prepareCovers(_ urls: [URL], size: CGSize) -> Task<Void, Never>? {
        guard !urls.isEmpty else { return nil }
        return Task(priority: .utility) {
            await runWithLimitedConcurrency(urls, maximumConcurrentRequests: 2) { url in
                _ = await ImageLoader.load(url, targetSize: size)
            }
        }
    }

    func load(force: Bool = false) async {
        await catalogRefresh.load(force: force, hasValue: catalog != nil, fetch: service.fetchCatalog) { self.catalog = $0 }
    }

    func loadBookshelf(force: Bool = false) async {
        await booksRefresh.load(force: force, hasValue: bookshelf != nil, fetch: service.fetchBookshelf) { self.bookshelf = $0 }
    }

    func loadConceptLibrary(force: Bool = false) async {
        await conceptsRefresh.load(force: force, hasValue: conceptLibrary != nil, fetch: service.fetchConcepts) { self.conceptLibrary = $0 }
    }

    func loadVideoLibrary(force: Bool = false) async {
        await videosRefresh.load(force: force, hasValue: videoLibrary != nil, fetch: service.fetchVideoLessons) { self.videoLibrary = $0 }
    }
}

enum LearningError: LocalizedError {
    case invalidResponse

    var errorDescription: String? { "知识内容暂时无法访问" }
}
