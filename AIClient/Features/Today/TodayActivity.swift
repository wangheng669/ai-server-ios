import SwiftUI

struct TodayActivitySnapshot: Decodable, Equatable {
    let editionDate: String
    let date: String
    let available: Bool
    let revision: String?
    let sourcesByPostID: [Int: String]
    private let postsBySource: [String: SourcePosts]

    private struct SourcePosts: Decodable, Equatable {
        let items: [TodayActivityItem]

        init(from decoder: Decoder) throws {
            let posts = try [Post](from: decoder)
            items = posts.compactMap { post in
                guard let date = post.articlePostAt.flatMap(TodayBriefDate.parseTimestamp) else { return nil }
                return TodayActivityItem(post: post, timeLabel: TodayBriefDate.activityTime(date))
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case date, available, revision
        case editionDate = "edition_date"
        case sourcesByPostID = "sources_by_post_id"
        case postsBySource = "posts_by_source"
    }

    func items(for postIDs: Set<Int>) -> [TodayActivityItem] {
        guard let firstID = postIDs.first,
              let source = sourcesByPostID[firstID],
              postIDs.allSatisfy({ sourcesByPostID[$0] == source }),
              date == TodayBriefDate.dayID() else { return [] }
        return postsBySource[source]?.items ?? []
    }

    func shouldRefresh(for event: RealtimeFeedClient.Event) -> Bool {
        switch event {
        case let .post(post):
            if post.source == "x", let name = post.user?.userScreenName {
                let handle = name.trimmingCharacters(in: CharacterSet(charactersIn: "@ \t\n")).lowercased()
                return postsBySource["x:\(handle)"] != nil
            }
            return post.source.map { postsBySource[$0] != nil } ?? false
        case let .taskCompleted(name):
            if ["x", "x_home", "x_home_following"].contains(name) {
                return postsBySource.keys.contains { $0.hasPrefix("x:") }
            }
            return name == "rss" && postsBySource.keys.contains { $0.hasPrefix("rss:") }
        case .deploymentStatus:
            return false
        }
    }
}

struct TodayActivityItem: Identifiable, Equatable {
    let post: Post
    let timeLabel: String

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
        let summary = TodayActivitySummary(item: item)
            .font(.body)
            .foregroundStyle(TodayBriefStyle.ink)
            .lineSpacing(3)
            .lineLimit(3)
        return VStack(alignment: .leading, spacing: 5) {
            if let originalAuthor = item.post.xRepostedAuthorHandle {
                Label("\(item.timeLabel) · \(item.post.authorName) 转发", systemImage: "arrow.2.squarepath")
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
                Text("\(item.timeLabel) · \(item.sourceLabel)")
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
