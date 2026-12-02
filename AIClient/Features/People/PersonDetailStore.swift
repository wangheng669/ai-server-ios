import Foundation
import Observation

@MainActor
final class PersonDetailHistory {
    private var visits: [PersonDetailStore] = []

    func store(for person: SpecialPerson, baseURL: URL) -> PersonDetailStore {
        // Keep the visible page stable while reading. Check its age on the next visit.
        if let current = visits.first, current.person == person, current.baseURL == baseURL {
            return current
        }
        let store: PersonDetailStore
        if let previous = visits.first(where: {
            $0.person == person && $0.baseURL == baseURL && Date.now.timeIntervalSince($0.createdAt) < 300
        }) {
            store = previous
        } else {
            store = PersonDetailStore(person: person, baseURL: baseURL)
        }
        visits.removeAll { $0.person.id == person.id }
        visits.insert(store, at: 0)
        if visits.count > 3 { visits.removeLast() }
        return store
    }
}

@MainActor
@Observable
final class PersonDetailStore {
    enum SectionState: Equatable {
        case pending, loaded, failed(String)
    }

    let person: SpecialPerson
    fileprivate let createdAt = Date.now
    var selectedSection: PersonDetailSection
    var articleSearchText = ""
    private(set) var ownPosts: [Post] = []
    private(set) var discussions: [Post] = []
    private(set) var articles: [PersonArticle] = []
    private(set) var ownPostsLoadMoreError: String?
    private var sectionStates: [PersonDetailSection: SectionState] = [:]
    private var nextPageRequestID: UUID?
    var isLoadingMoreOwnPosts: Bool { nextPageRequestID != nil }
    private(set) var articleSearchResults: [PersonArticle]?
    private(set) var articleSearchQuery = ""
    private(set) var isSearchingArticles = false
    private(set) var articleSearchError: String?
    private(set) var canLoadMoreOwnPosts = true
    private(set) var xTranslations: [Int: String] = [:]
    private(set) var xLiveDetails: [Int: XTweetDetailItem] = [:]
    private var loadingXTranslationIDs: Set<Int> = []
    private var ownPostsPage = 1
    private let pageSize = 12
    fileprivate let baseURL: URL
    private let service: PeopleService
    @ObservationIgnored private var sectionRequests: [PersonDetailSection: UUID] = [:]
    @ObservationIgnored private var articleSearchRequestID: UUID?

    #if DEBUG
    static let previewsArticle = ProcessInfo.processInfo.arguments.contains("--article-detail-preview")
    #endif

    init(person: SpecialPerson, baseURL: URL) {
        self.person = person
        self.baseURL = baseURL
        service = PeopleService(baseURL: baseURL)
        selectedSection = person.topic == .history ? .profile : .posts
        #if DEBUG
        if Self.previewsArticle { selectedSection = .articles }
        #endif
    }

    func state(for section: PersonDetailSection) -> SectionState {
        sectionStates[section] ?? .pending
    }

    func load(_ section: PersonDetailSection) async {
        guard !Task.isCancelled, section != .profile, state(for: section) != .loaded else { return }
        let requestID = UUID()
        sectionRequests[section] = requestID
        sectionStates[section] = .pending
        defer {
            if sectionRequests[section] == requestID { sectionRequests[section] = nil }
        }
        do {
            switch section {
            case .posts:
                let posts = person.hasOwnPostSource
                    ? try await service.posts(userID: person.userID, page: 1, limit: pageSize) : []
                guard !Task.isCancelled, sectionRequests[section] == requestID else { return }
                var seen = Set<Int>()
                ownPosts = posts.filter { seen.insert($0.id).inserted }
                canLoadMoreOwnPosts = posts.count == pageSize
            case .discussions:
                let posts = try await service.relatedDiscussions(for: person)
                guard !Task.isCancelled, sectionRequests[section] == requestID else { return }
                discussions = posts
            case .articles:
                let loaded = try await service.articles(personID: person.id)
                guard !Task.isCancelled, sectionRequests[section] == requestID else { return }
                articles = loaded
            case .profile:
                return
            }
            sectionStates[section] = .loaded
        } catch {
            guard !Task.isCancelled, sectionRequests[section] == requestID else { return }
            sectionStates[section] = .failed(NetworkErrorPresentation.message(for: error))
        }
    }

    func searchArticles(query: String) async {
        guard !Task.isCancelled else { return }
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized == articleSearchQuery, articleSearchError == nil,
           !isSearchingArticles, normalized.isEmpty || articleSearchResults != nil { return }
        let requestID = UUID()
        articleSearchRequestID = requestID
        articleSearchQuery = normalized
        articleSearchResults = nil
        articleSearchError = nil
        guard !normalized.isEmpty else {
            isSearchingArticles = false
            return
        }

        isSearchingArticles = true
        defer {
            if articleSearchRequestID == requestID { isSearchingArticles = false }
        }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let results = try await service.articles(personID: person.id, query: normalized)
            guard !Task.isCancelled, articleSearchRequestID == requestID else { return }
            articleSearchResults = results
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, articleSearchRequestID == requestID else { return }
            articleSearchError = NetworkErrorPresentation.message(for: error)
        }
    }

    func loadMoreOwnPosts(after postID: Int) async {
        guard !Task.isCancelled, person.hasOwnPostSource,
              postID == ownPosts.last?.id,
              canLoadMoreOwnPosts,
              state(for: .posts) == .loaded else { return }
        let requestID = UUID()
        nextPageRequestID = requestID
        ownPostsLoadMoreError = nil
        defer {
            if nextPageRequestID == requestID { nextPageRequestID = nil }
        }
        do {
            let nextPage = ownPostsPage + 1
            let posts = try await service.posts(userID: person.userID, page: nextPage, limit: pageSize)
            guard !Task.isCancelled, nextPageRequestID == requestID else { return }
            var existingIDs = Set(ownPosts.map(\.id))
            let newPosts = posts.filter { existingIDs.insert($0.id).inserted }
            ownPosts += newPosts
            ownPostsPage = nextPage
            canLoadMoreOwnPosts = posts.count == pageSize
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, nextPageRequestID == requestID else { return }
            ownPostsLoadMoreError = NetworkErrorPresentation.message(for: error)
        }
    }

    func postForDisplay(_ post: Post) -> Post {
        var displayed = post
        if let detail = xLiveDetails[post.id] {
            displayed = displayed.replacingXLiveDetail(with: detail)
        }
        if let translation = xTranslations[post.id] {
            displayed = displayed.replacingTranslation(with: translation)
        }
        return displayed
    }

    func translateXPostIfNeeded(_ post: Post) async {
        if post.isXRetweetWrapper {
            await loadXRetweetPresentationIfNeeded(post)
            return
        }
        guard post.needsXTranslation,
              let tweetID = post.xTweetID,
              xTranslations[post.id] == nil,
              !loadingXTranslationIDs.contains(post.id) else { return }
        if let cached = Self.cachedXTranslation(tweetID: tweetID) {
            xTranslations[post.id] = cached
            return
        }
        loadingXTranslationIDs.insert(post.id)
        defer { loadingXTranslationIDs.remove(post.id) }
        do {
            let result = try await APIClient(baseURL: baseURL).fetchXTranslation(tweetID: tweetID)
            guard !Task.isCancelled else { return }
            let value = Self.presentedTranslation(
                result.text.trimmingCharacters(in: .whitespacesAndNewlines),
                original: post.originalDisplayContent
            )
            guard !value.isEmpty, value != post.originalDisplayContent else { return }
            Self.cacheXTranslation(value, tweetID: tweetID)
            xTranslations[post.id] = value
        } catch is CancellationError {
            return
        } catch {
            return
        }
    }

    private func loadXRetweetPresentationIfNeeded(_ post: Post) async {
        guard let tweetID = post.xTweetID,
              xLiveDetails[post.id] == nil,
              !loadingXTranslationIDs.contains(post.id) else { return }
        loadingXTranslationIDs.insert(post.id)
        defer { loadingXTranslationIDs.remove(post.id) }
        do {
            let client = APIClient(baseURL: baseURL)
            let detail = try await client.fetchXTweetDetail(tweetID: tweetID)
            guard !Task.isCancelled else { return }
            xLiveDetails[post.id] = detail

            guard detail.lang?.lowercased().hasPrefix("zh") != true,
                  xTranslations[post.id] == nil else { return }
            if let cached = Self.cachedXTranslation(tweetID: detail.id) {
                xTranslations[post.id] = cached
                return
            }
            let result = try await client.fetchXTranslation(tweetID: detail.id)
            guard !Task.isCancelled else { return }
            let value = Self.presentedTranslation(
                result.text.trimmingCharacters(in: .whitespacesAndNewlines),
                original: detail.fullText
            )
            guard !value.isEmpty, value != detail.fullText else { return }
            Self.cacheXTranslation(value, tweetID: detail.id)
            xTranslations[post.id] = value
        } catch is CancellationError {
            return
        } catch {
            return
        }
    }

    nonisolated static func presentedTranslation(_ translation: String, original: String) -> String {
        var result = translation
        let protectedTerms: [(original: String, mistranslations: [String])] = [
            ("Gemini", ["双子座", "双子星座"]),
            ("Grok", ["格罗克"]),
            ("Claude", ["克劳德"]),
            ("Llama", ["骆驼"])
        ]
        for term in protectedTerms where original.localizedCaseInsensitiveContains(term.original) {
            for mistranslation in term.mistranslations {
                result = result.replacingOccurrences(of: mistranslation, with: term.original)
            }
        }
        return result
    }

    nonisolated static func cachedXTranslation(tweetID: String) -> String? {
        UserDefaults.standard.string(forKey: xTranslationCacheKey(tweetID: tweetID))
    }

    nonisolated static func cacheXTranslation(_ translation: String, tweetID: String) {
        UserDefaults.standard.set(translation, forKey: xTranslationCacheKey(tweetID: tweetID))
    }

    nonisolated private static func xTranslationCacheKey(tweetID: String) -> String {
        "people.x-translation.v1.\(tweetID)"
    }

}
