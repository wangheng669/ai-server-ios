import Foundation
import SwiftUI

struct XFeedTopic: Decodable, Identifiable {
    let id: Int
    let title: String
}

struct XFeedTopicCatalog: Decodable {
    let date: String
    let topics: [XFeedTopic]
}

struct XFeedTopicPosts: Decodable {
    let groups: [[Post]]
}

@MainActor
@Observable
final class XFeedTopicStore {
    private struct Scope: Equatable {
        let author: String?
    }

    private(set) var topics: [XFeedTopic] = []
    private(set) var selectedTopic: XFeedTopic?
    private(set) var groups: [[Post]]?
    private(set) var error: String?
    private(set) var postsError: String?
    var isReady: Bool { date != nil }

    private var scope: Scope?
    private var date: String?
    @ObservationIgnored private var catalogRequest = UUID()
    @ObservationIgnored private var postsRequest = UUID()

    func matches(author: String?) -> Bool { scope == Scope(author: author) }

    func select(_ topic: XFeedTopic?) {
        selectedTopic = topic
        groups = nil
        postsError = nil
        postsRequest = UUID()
    }

    func refresh(author: String?, fetch: () async throws -> XFeedTopicCatalog) async {
        if !matches(author: author) {
            scope = Scope(author: author)
            date = nil
            topics = []
            error = nil
            select(nil)
        }
        let request = UUID()
        catalogRequest = request
        do {
            let result = try await fetch()
            guard !Task.isCancelled, catalogRequest == request else { return }
            if let date, date != result.date {
                select(nil)
            } else if let selectedTopic, let entry = result.topics.first(where: { $0.id == selectedTopic.id }) {
                self.selectedTopic = entry
            }
            date = result.date
            topics = result.topics
            error = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, catalogRequest == request else { return }
            self.error = topics.isEmpty ? "话题暂不可用" : "话题更新失败"
        }
    }

    func loadPosts(author: String?, topicID: Int, fetch: () async throws -> XFeedTopicPosts) async {
        guard matches(author: author), selectedTopic?.id == topicID else { return }
        let request = UUID()
        postsRequest = request
        do {
            let result = try await fetch()
            guard !Task.isCancelled, postsRequest == request else { return }
            groups = result.groups
            postsError = nil
        } catch is CancellationError {
            return
        } catch APIError.httpStatus(404) {
            guard !Task.isCancelled, postsRequest == request else { return }
            groups = []
            postsError = nil
        } catch {
            guard !Task.isCancelled, postsRequest == request else { return }
            postsError = "话题帖子加载失败"
        }
    }
}

struct XFeedTopicMenu: View {
    let topics: [XFeedTopic]
    let selection: Int?
    let isReady: Bool
    let error: String?
    let select: (XFeedTopic?) -> Void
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
                    option(nil)
                    ForEach(topics) { topic in
                        option(topic)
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
                                    Text("正在载入话题")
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

    private func option(_ topic: XFeedTopic?) -> some View {
        let selected = topic?.id == selection
        return Button { select(topic) } label: {
            HStack(spacing: 8) {
                Text(topic?.title ?? "全部帖子").lineLimit(2)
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
