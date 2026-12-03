import Foundation
import NaturalLanguage
import SwiftUI

struct XTopicPage: Decodable {
    let data: [Post]
    let hasMore: Bool
    let nextCursor: Int?
}

struct XFeedTopic: Identifiable {
    let id: Int
    let title: String
    let groups: [[Post]]
}

@MainActor
@Observable
final class XFeedTopicStore {
    private(set) var topics: [XFeedTopic] = []
    private(set) var isReady = false
    private(set) var error: String?
    var selection: Int?
    var selectedTopic: XFeedTopic? { topics.first { $0.id == selection } }

    private struct Scope: Equatable {
        let day: Date
        let author: String?
    }

    private var scope: Scope?
    @ObservationIgnored private var postsByID: [Int: Post] = [:]
    @ObservationIgnored private var completedScanAt: Date?
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private let analyzer = XTopicAnalyzer()

    func matches(author: String?) -> Bool { scope?.author == author }

    func refresh(author: String?, full: Bool = false, fetch: (Int?, String?) async throws -> XTopicPage) async {
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3_600)!
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let requestedScope = Scope(day: today, author: author)
        if scope != requestedScope {
            scope = requestedScope
            postsByID = [:]
            topics = []
            selection = nil
            error = nil
            isReady = false
            completedScanAt = nil
        }

        let request = UUID()
        requestID = request

        let canReuseOlder = !full && completedScanAt.map { now.timeIntervalSince($0) < 480 } == true
        var cursor: Int?
        var visitedCursors = Set<Int>()
        var posts: [Int: Post] = [:]
        var completeScan = true
        do {
            while true {
                try Task.checkCancellation()
                let page = try await fetch(cursor, author)
                try Task.checkCancellation()
                guard requestID == request else { return }
                var reachedYesterday = false
                for post in page.data {
                    guard let date = post.articlePublicationDate else { continue }
                    if date < today { reachedYesterday = true; break }
                    if date < tomorrow { posts[post.id] = post }
                }
                if reachedYesterday || !page.hasMore { break }
                guard let next = page.nextCursor, visitedCursors.insert(next).inserted else {
                    throw APIError.invalidResponse
                }
                if canReuseOlder, postsByID[next] != nil,
                   let boundary = page.data.last?.articlePublicationDate {
                    for (id, post) in postsByID where posts[id] == nil {
                        guard let date = post.articlePublicationDate else { continue }
                        if date < boundary || (date == boundary && id < next) { posts[id] = post }
                    }
                    completeScan = false
                    break
                }
                cursor = next
            }
            let inputs = posts.values.compactMap(XTopicInput.init)
            let projected = try await analyzer.analyze(inputs)
            try Task.checkCancellation()
            guard requestID == request else { return }
            let selectedIDs = Set(selectedTopic?.groups.joined().map(\.id) ?? [])
            let next = projected.map { item in
                XFeedTopic(id: item.id, title: item.title, groups: item.groups.map { $0.compactMap { posts[$0] } })
            }
            if let selection, !next.contains(where: { $0.id == selection }) {
                self.selection = next.first {
                    $0.groups.joined().contains { selectedIDs.contains($0.id) }
                }?.id
            }
            topics = next
            postsByID = posts
            if completeScan { completedScanAt = now }
            error = nil
            isReady = true
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requestID == request else { return }
            self.error = "话题更新失败"
        }
    }
}

struct XFeedTopicMenu: View {
    let topics: [XFeedTopic]
    let selection: Int?
    let isReady: Bool
    let error: String?
    let select: (Int?) -> Void
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("话题")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 2) {
                    option("全部帖子", id: nil)
                    ForEach(topics) { topic in
                        option(topic.title, id: topic.id)
                    }
                    if let error {
                        Button {
                            retry()
                        } label: {
                            Label(error + "，点按重试", systemImage: "arrow.clockwise")
                                .font(.footnote)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 9)
                        }
                        .buttonStyle(.plain)
                    } else if topics.isEmpty {
                        Group {
                            if isReady {
                                Text("今天暂无话题")
                            } else {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("正在整理话题")
                                }
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 9)
                    }
                }
            }
            .frame(height: CGFloat(min(6, topics.isEmpty ? 2 : topics.count + (error == nil ? 1 : 2))) * 46)
        }
        .padding(5)
        .frame(width: 246)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(InvestmentDesign.divider.opacity(0.8), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.10), radius: 12, y: 5)
        .accessibilityIdentifier("feed-x-topic-menu")
    }

    private func option(_ title: String, id: Int?) -> some View {
        let selected = id == selection
        return Button { select(id) } label: {
            HStack(spacing: 8) {
                Text(title).lineLimit(2)
                Spacer(minLength: 2)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? InvestmentDesign.accent : Color.primary)
            .padding(.horizontal, 9)
            .frame(minHeight: 44)
            .background(selected ? InvestmentDesign.accent.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct XTopicInput: Equatable, Sendable {
    let id: Int
    let date: Date
    let author: String
    let original: String
    let translated: String
    let quoted: String
    let title: String
    let links: [String]
    let quoteID: String?
    let replyID: String?
    let score: Double

    init?(_ post: Post) {
        guard let date = post.articlePublicationDate else { return nil }
        id = post.id
        self.date = date
        author = post.user?.userID ?? post.authorName
        original = post.xStoredOriginalContent
        translated = post.displayContent
        quoted = post.xQuotedPost?.displayText ?? ""
        title = post.title ?? ""
        links = post.meta?.urls ?? []
        quoteID = post.xQuotedPost?.id
        replyID = post.meta?.inReplyToStatusID
        score = post.finalScore ?? 0
    }
}

private actor XTopicAnalyzer {
    struct Projection: Sendable {
        let id: Int
        let title: String
        let groups: [[Int]]
    }

    private struct Sentence {
        let language: NLLanguage
        let vector: [Double]
    }

    private struct Feature {
        let input: XTopicInput
        let terms: Set<String>
        let phrases: Set<String>
        let links: Set<String>
        let sentence: Sentence?
        let exact: String
        let numbers: [String]
    }

    private var features: [Int: Feature] = [:]
    private var embeddings: [NLLanguage: NLEmbedding] = [:]
    private var unavailableLanguages = Set<NLLanguage>()
    private static let urlPattern = #"https?://[^\s<>]+"#
    private static let stopWords: Set<String> = [
        "about", "after", "also", "amid", "and", "are", "been", "being", "before", "breaking", "but",
        "can", "could", "does", "first", "for", "from", "had", "has", "have", "here", "how", "into",
        "its", "just", "more", "new", "now", "one", "out", "over", "per", "said", "says", "some",
        "than", "that", "the", "their", "them", "there", "these", "they", "this", "today", "two",
        "under", "was", "were", "what", "when", "which", "will", "with", "would", "you", "your",
        "一下", "一条", "一个", "不是", "一些", "以及", "但是", "今天", "他们", "仍然", "公司",
        "关于", "几个", "刚刚", "发布", "可以", "因为", "已经", "应该", "很多", "我们", "或者",
        "时间", "消息", "现在", "目前", "表示", "这个", "这些", "这种", "进行", "过去", "通过",
        "问题", "需要", "最新", "正在", "近日", "提到", "宣布", "报道", "认为"
    ]

    func analyze(_ inputs: [XTopicInput]) throws -> [Projection] {
        let ordered = inputs.sorted(by: older)
        let ids = Set(ordered.map(\.id))
        features = features.filter { ids.contains($0.key) }
        var records: [Feature] = []
        var frequencies: [String: Int] = [:]
        for input in ordered {
            try Task.checkCancellation()
            let entry: Feature
            if let saved = features[input.id], saved.input == input {
                entry = saved
            } else {
                entry = feature(for: input)
                features[input.id] = entry
            }
            guard !entry.terms.isEmpty else { continue }
            records.append(entry)
            for term in entry.terms { frequencies[term, default: 0] += 1 }
        }
        let weights = frequencies.mapValues { log(Double(records.count + 1) / Double($0 + 1)) + 1 }

        var clusters: [[Feature]] = []
        for record in records {
            try Task.checkCancellation()
            var best: (index: Int, score: Double)?
            for index in clusters.indices {
                let cluster = clusters[index]
                let anchors = cluster.prefix(2) + cluster.suffix(3)
                let fit = anchors.reduce(0.0) { max($0, similarity(record, $1, weights: weights)) }
                if fit > (best?.score ?? 0) { best = (index, fit) }
            }
            if let best { clusters[best.index].append(record) }
            else { clusters.append([record]) }
        }

        return clusters.compactMap { cluster -> (Projection, Int, Date)? in
            guard let first = cluster.first, let latest = cluster.last,
                  cluster.count > 1 || (first.input.score >= 8.5 && first.terms.count >= 8),
                  let headline = headline(for: cluster) else { return nil }
            var groups: [[Feature]] = []
            for record in cluster.reversed() {
                if let index = groups.firstIndex(where: { duplicates(record, $0[0]) }) {
                    groups[index].append(record)
                } else {
                    groups.append([record])
                }
            }
            let members = groups.map { $0.map(\.input.id) }
            let authors = Set(cluster.map(\.input.author)).count
            return (Projection(id: cluster.map(\.input.id).min()!, title: headline, groups: members), authors, latest.input.date)
        }
        .sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            if $0.2 != $1.2 { return $0.2 > $1.2 }
            return $0.0.id < $1.0.id
        }
        .map(\.0)
    }

    private func older(_ a: XTopicInput, _ b: XTopicInput) -> Bool {
        a.date == b.date ? a.id < b.id : a.date < b.date
    }

    private func feature(for input: XTopicInput) -> Feature {
        let exact = clean(input.original).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let texts = Set([input.original, input.translated, input.quoted]).filter { !$0.isEmpty }
        var terms = Set<String>()
        var phrases = Set<String>()
        for text in texts {
            let words = tokenize(String(clean(text).prefix(720)))
            terms.formUnion(words)
            phrases.formUnion(zip(words, words.dropFirst()).map { $0.0 + " " + $0.1 })
        }
        return Feature(
            input: input, terms: terms, phrases: phrases,
            links: Set(input.links.compactMap(Self.linkKey)),
            sentence: sentence(for: input.translated.isEmpty ? input.original : input.translated),
            exact: exact, numbers: exact.matches(of: #/[0-9]+(?:[.,][0-9]+)*/#).map { String($0.output) }
        )
    }

    private func tokenize(_ text: String) -> [String] {
        let normalized = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = normalized
        return tokenizer.tokens(for: normalized.startIndex..<normalized.endIndex).compactMap { range in
            let term = String(normalized[range]).trimmingCharacters(in: .punctuationCharacters)
            guard term.count >= 2, term.count <= 32, term.contains(where: \.isLetter),
                  !Self.stopWords.contains(term) else { return nil }
            return term
        }
    }

    private func sentence(for value: String) -> Sentence? {
        let text = String(clean(value).prefix(320))
        guard text.count >= 18, let language = NLLanguageRecognizer.dominantLanguage(for: text),
              !unavailableLanguages.contains(language) else { return nil }
        guard let embedding = embeddings[language] ?? NLEmbedding.sentenceEmbedding(for: language) else {
            unavailableLanguages.insert(language)
            return nil
        }
        embeddings[language] = embedding
        guard let vector = embedding.vector(for: text) else { return nil }
        let norm = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return nil }
        return Sentence(language: language, vector: vector.map { $0 / norm })
    }

    private func similarity(_ a: Feature, _ b: Feature, weights: [String: Double]) -> Double {
        if duplicates(a, b) { return 1 }
        if !a.links.isDisjoint(with: b.links) || (a.input.quoteID != nil && a.input.quoteID == b.input.quoteID) {
            return 0.96
        }
        let shared = a.terms.intersection(b.terms)
        guard shared.count >= 2 else { return 0 }
        func weight(_ items: Set<String>) -> Double { items.reduce(0) { $0 + weights[$1, default: 1] } }
        let overlap = weight(shared)
        let aWeight = weight(a.terms)
        let bWeight = weight(b.terms)
        let lexical = 0.7 * overlap / (aWeight + bWeight - overlap) + 0.3 * overlap / min(aWeight, bWeight)
        let commonPhrase = !a.phrases.isDisjoint(with: b.phrases)
        if shared.count >= 3 && lexical >= (commonPhrase ? 0.22 : 0.31) { return lexical }
        if lexical >= 0.12, (commonPhrase || shared.count >= 4), cosine(a, b) >= 0.82 { return lexical + 0.12 }
        return 0
    }

    private func cosine(_ a: Feature, _ b: Feature) -> Double {
        guard let first = a.sentence, let second = b.sentence,
              first.language == second.language, first.vector.count == second.vector.count else { return 0 }
        return zip(first.vector, second.vector).reduce(0) { $0 + $1.0 * $1.1 }
    }

    private func duplicates(_ a: Feature, _ b: Feature) -> Bool {
        guard a.input.quoteID == b.input.quoteID, a.input.replyID == b.input.replyID else { return false }
        if a.exact.count >= 18 && a.exact == b.exact { return true }
        guard a.exact.count >= 70, b.exact.count >= 70, a.numbers == b.numbers,
              !a.phrases.isDisjoint(with: b.phrases) else { return false }
        let overlap = Double(a.terms.intersection(b.terms).count)
        let union = Double(a.terms.count + b.terms.count) - overlap
        return overlap >= 7 && overlap / union >= 0.86
            && (!a.links.isDisjoint(with: b.links) || cosine(a, b) >= 0.93)
    }

    private func headline(for cluster: [Feature]) -> String? {
        let preferred = cluster.sorted { a, b in
            a.input.score == b.input.score ? older(a.input, b.input) : a.input.score > b.input.score
        }
        for candidate in preferred {
            let source = candidate.input.translated.isEmpty ? candidate.input.title : candidate.input.translated
            let text = clean(source).replacingOccurrences(
                of: #"^(?:(?:BREAKING|JUST IN|UPDATE|突发新闻|突发|最新消息)\s*[:：!！]?\s*)+"#,
                with: "", options: [.regularExpression, .caseInsensitive]
            )
            let lead = text.split(whereSeparator: { "。！？\n".contains($0) }).first
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            guard lead.count >= 6 else { continue }
            return lead.count > 48 ? String(lead.prefix(47)) + "…" : lead
        }
        return nil
    }

    private func clean(_ text: String) -> String {
        text.replacingOccurrences(of: Self.urlPattern, with: " ", options: .regularExpression)
    }

    private static func linkKey(_ raw: String) -> String? {
        guard var url = URLComponents(string: raw), let host = url.host?.lowercased(),
              url.path.count > 1 else { return nil }
        url.scheme = "https"
        url.host = host
        url.fragment = nil
        let query = url.queryItems?.filter { !$0.name.lowercased().hasPrefix("utm_") && $0.name != "s" }
        url.queryItems = query?.isEmpty == false ? query : nil
        return url.string
    }
}
