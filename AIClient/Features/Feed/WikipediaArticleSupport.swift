import NaturalLanguage
import SwiftUI
import WebKit
import libxml2

struct WikipediaEntity: Identifiable, Hashable {
    let id: String
    let term: String
    let title: String
    let summary: String
    let url: URL
}

struct WikipediaArticleLink: Identifiable {
    let url: URL
    let language: String
    let title: String
    var id: URL { url }

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.user == nil, parts.password == nil, parts.query == nil,
              parts.port == nil || parts.port == (scheme == "https" ? 443 : 80),
              parts.percentEncodedPath.hasPrefix("/wiki/"),
              let decodedTitle = String(parts.percentEncodedPath.dropFirst("/wiki/".count)).removingPercentEncoding
        else { return nil }
        switch parts.host?.lowercased() {
        case "zh.wikipedia.org", "zh.m.wikipedia.org": language = "zh"
        case "en.wikipedia.org", "en.m.wikipedia.org": language = "en"
        default: return nil
        }
        let title = decodedTitle.replacingOccurrences(of: "_", with: " ")
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let colon = title.firstIndex(of: ":") {
            let prefix = title[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if Self.namespaces.contains(prefix) || prefix.hasSuffix(" talk") ||
                prefix.hasSuffix("讨论") || prefix.hasSuffix("討論") { return nil }
        }
        if let fragment = parts.fragment,
           fragment.contains(":~:") || fragment.hasPrefix("/media/") { return nil }
        self.url = url
        self.title = title
    }

    private static let namespaces: Set<String> = [
        "special", "media", "talk", "user", "wikipedia", "project", "file", "image", "mediawiki", "template",
        "help", "category", "portal", "draft", "module", "book", "timedtext", "gadget", "gadget definition",
        "topic", "wp", "wt", "mos", "特殊", "特别", "特別", "媒体", "媒體", "媒体文件", "媒體文件", "讨论", "討論",
        "用户", "用戶", "使用者", "维基百科", "維基百科", "文件", "檔案", "档案", "图像", "圖像",
        "模板", "帮助", "幫助", "说明", "說明", "分类", "分類", "主题", "主題", "专题", "專題",
        "草稿", "模块", "模組", "书籍", "書籍"
    ]

    @MainActor
    static func open(_ url: URL, present: (Self) -> Void) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        if let article = Self(url) {
            present(article)
        } else {
            UIApplication.shared.open(url)
        }
    }
}

struct WikipediaSelection: Identifiable {
    let paragraphIndex: Int
    let entity: WikipediaEntity

    var id: String { "\(paragraphIndex)-\(entity.id)" }
}

enum WikipediaEntityCandidateExtractor {
    private static let englishNameRegex = try! NSRegularExpression(
        pattern: #"\b(?:[A-Z][A-Za-z0-9&.'-]*|[A-Z]{2,})(?:\s+(?:[A-Z][A-Za-z0-9&.'-]*|[A-Z]{2,})){0,3}\b"#
    )
    private static let ignoredEnglishTerms: Set<String> = [
        "A", "An", "And", "As", "At", "But", "For", "From", "In", "New", "Of", "On", "Or", "The", "To", "With"
    ]
    private static let commonChineseEntities = [
        "美国", "中国", "英国", "法国", "德国", "日本", "韩国", "印度", "俄罗斯", "加拿大", "澳大利亚",
        "欧洲", "亚洲", "非洲", "欧盟", "联合国", "华尔街", "纽约时报", "微软", "英伟达", "苹果", "谷歌",
        "亚马逊", "特斯拉", "脸书", "人工智能"
    ]

    static func candidates(in paragraphs: [String], limit: Int = 96) -> [String] {
        guard limit > 0, !paragraphs.isEmpty else { return [] }
        var results: [String] = []
        var seen = Set<String>()

        // Reserve space for high-signal entities across the whole article before
        // early paragraphs can consume the candidate budget.
        for paragraph in paragraphs {
            guard !Task.isCancelled else { return [] }
            for entity in commonChineseEntities where paragraph.contains(entity) {
                append(entity, to: &results, seen: &seen, limit: limit)
            }
            if results.count == limit { return results }
        }

        let tagger = NLTagger(tagSchemes: [.nameType])
        for paragraph in paragraphs {
            guard !Task.isCancelled else { return [] }
            tagger.string = paragraph
            let fullRange = paragraph.startIndex..<paragraph.endIndex
            tagger.enumerateTags(
                in: fullRange,
                unit: .word,
                scheme: .nameType,
                options: [.joinNames, .omitWhitespace, .omitPunctuation]
            ) { tag, range in
                guard !Task.isCancelled else { return false }
                guard [.personalName, .placeName, .organizationName].contains(tag) else { return true }
                append(String(paragraph[range]), to: &results, seen: &seen, limit: limit)
                return results.count < limit
            }

            if results.count == limit { return results }
            let nsRange = NSRange(fullRange, in: paragraph)
            for match in englishNameRegex.matches(in: paragraph, range: nsRange) {
                guard let range = Range(match.range, in: paragraph) else { continue }
                let value = String(paragraph[range])
                guard !ignoredEnglishTerms.contains(value) else { continue }
                append(value, to: &results, seen: &seen, limit: limit)
                if results.count == limit { break }
            }

            if results.count == limit { break }
        }

        return results
    }

    private static func append(_ raw: String, to results: inout [String], seen: inout Set<String>, limit: Int) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard results.count < limit,
              value.count >= 2,
              value.count <= 40,
              value.rangeOfCharacter(from: .letters) != nil else { return }
        let key = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        guard seen.insert(key).inserted else { return }
        results.append(value)
    }
}

actor WikipediaEntityResolver {
    static let shared = WikipediaEntityResolver()

    private final class CacheEntry {
        let entity: WikipediaEntity?
        let expiresAt = Date.now.addingTimeInterval(3600)

        init(_ entity: WikipediaEntity?) { self.entity = entity }
    }

    private let cache = NSCache<NSString, CacheEntry>()

    init() {
        cache.countLimit = 1024
    }

    func resolve(paragraphs: [String]) async -> [Int: [WikipediaEntity]] {
        let server = ServerConfiguration.currentURL
        let candidates = WikipediaEntityCandidateExtractor.candidates(in: paragraphs)
        guard !candidates.isEmpty else { return [:] }

        var resolved: [String: WikipediaEntity] = [:]
        var uncached: [String] = []
        for candidate in candidates {
            let key = cacheKey(candidate, server: server)
            if let entry = cache.object(forKey: key), entry.expiresAt > .now {
                resolved[candidate] = entry.entity
            } else {
                uncached.append(candidate)
            }
        }

        for start in stride(from: 0, to: uncached.count, by: 40) {
            guard !Task.isCancelled else { return [:] }
            let end = min(start + 40, uncached.count)
            let batch = Array(uncached[start..<end])
            // Only a successful relay response can establish a missing entity.
            guard let fetched = try? await fetch(titles: batch, server: server) else { continue }
            guard !Task.isCancelled else { return [:] }
            for candidate in batch {
                let key = cacheKey(candidate, server: server)
                if let entity = fetched[candidate] {
                    cache.setObject(CacheEntry(entity), forKey: key)
                    resolved[candidate] = entity
                } else if let entry = cache.object(forKey: key), entry.expiresAt > .now, let entity = entry.entity {
                    resolved[candidate] = entity
                } else {
                    cache.setObject(CacheEntry(nil), forKey: key)
                }
            }
        }

        var result: [Int: [WikipediaEntity]] = [:]
        let found = candidates.compactMap { resolved[$0] }
        guard !found.isEmpty else { return [:] }
        for (index, paragraph) in paragraphs.enumerated() {
            guard !Task.isCancelled else { return [:] }
            let entities = found.filter { entity in
                paragraph.range(of: entity.term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            if !entities.isEmpty { result[index] = entities }
        }
        return result
    }

    private func fetch(titles: [String], server: URL) async throws -> [String: WikipediaEntity] {
        let pages = try await APIClient(baseURL: server).fetchWikipediaEntities(titles: titles, language: "zh")
        var result: [String: WikipediaEntity] = [:]
        for page in pages {
            let trimmedSummary = page.extract?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let summary = trimmedSummary.isEmpty ? "查看维基百科中的完整词条。" : trimmedSummary
            result[page.query] = WikipediaEntity(
                id: "\(page.language)-\(page.pageID)",
                term: page.query,
                title: page.title,
                summary: String(summary.prefix(120)),
                url: page.articleURL
            )
        }
        return result
    }

    private func cacheKey(_ title: String, server: URL) -> NSString {
        "\(server.absoluteString)|zh|\(title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current))" as NSString
    }
}

struct WikipediaLinkedParagraph: View {
    let text: String
    let entities: [WikipediaEntity]
    var articleLinks: [NewYorkTimesArticleLink] = []
    var openArticleLink: ((URL) -> Void)? = nil
    let select: (WikipediaEntity) -> Void

    var body: some View {
        Text(attributedText)
            .font(.system(size: 18, weight: .regular, design: .serif))
            .lineSpacing(8)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                if articleLinks.contains(where: { $0.url == url }),
                   let openArticleLink {
                    openArticleLink(url)
                    return .handled
                }
                guard url.scheme == "aiserver-wikipedia",
                      let entity = entities.first(where: { $0.id == url.host }) else { return .systemAction }
                select(entity)
                return .handled
            })
    }

    private var attributedText: AttributedString {
        var value = AttributedString(text)
        for entity in entities {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text.range(
                    of: entity.term,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: searchStart..<text.endIndex
                  ) {
                if let lower = AttributedString.Index(range.lowerBound, within: value),
                   let upper = AttributedString.Index(range.upperBound, within: value) {
                    let attributedRange = lower..<upper
                    value[attributedRange].link = URL(string: "aiserver-wikipedia://\(entity.id)")
                    value[attributedRange].underlineStyle = Text.LineStyle(pattern: .dot, color: .accentColor)
                    value[attributedRange].foregroundColor = .primary
                }
                searchStart = range.upperBound
            }
        }
        var linkSearchStart = text.startIndex
        for link in articleLinks where !link.label.isEmpty {
            guard linkSearchStart < text.endIndex,
                  let range = text.range(of: link.label, range: linkSearchStart..<text.endIndex),
                  let lower = AttributedString.Index(range.lowerBound, within: value),
                  let upper = AttributedString.Index(range.upperBound, within: value) else { continue }
            let attributedRange = lower..<upper
            value[attributedRange].link = link.url
            value[attributedRange].foregroundColor = .blue
            value[attributedRange].underlineStyle = .single
            linkSearchStart = range.upperBound
        }
        return value
    }
}

struct WikipediaEntityCard: View {
    let entity: WikipediaEntity
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Text("W")
                    .font(.system(size: 28, weight: .medium, design: .serif))
                    .frame(width: 48, height: 48)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 4) {
                    Text(entity.title).font(.headline)
                    Text(entity.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭词条卡片")
            }

            Divider()
            Button(action: open) {
                HStack {
                    Text("查看维基百科")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                }
                .font(.system(size: 16, weight: .medium))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.16)))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
    }
}

struct WikipediaChapter: Equatable, Identifiable {
    let id: Int
    let title: String
    let depth: Int
}

struct WikipediaReaderView: View {
    let article: WikipediaArticleLink

    var body: some View {
        WikipediaReaderPage(article: article).id(article.id)
    }
}

private struct WikipediaReaderPage: View {
    let article: WikipediaArticleLink
    @Environment(\.dismissAppModal) private var dismissModal
    @StateObject private var browser = WikipediaBrowserModel()
    @State private var linkedArticle: WikipediaArticleLink?
    @State private var website: InAppBrowserDestination?
    @State private var document: WikipediaRelayedHTML?
    @State private var loadAttempt = 0
    @State private var loadError: String?
    @State private var showsChapters = false

    var body: some View {
        VStack(spacing: 0) {
            readerHeader
            Group {
                if let document {
                    WikipediaWebView(url: document.url, html: document.html, model: browser) { url in
                        if url.isWikipediaURL {
                            WikipediaArticleLink.open(url) { linkedArticle = $0 }
                        } else {
                            website = InAppBrowserDestination(url: url)
                        }
                    }
                } else if let loadError {
                    ContentUnavailableView {
                        Label("百科内容载入失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("重试") { loadAttempt += 1 }
                    }
                } else {
                    ContentLoadingPlaceholder(title: "正在载入百科", layout: .article, rowCount: 4)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            readerToolbar
        }
        .background(KnowledgePagePalette.surface)
        .accessibilityAction(.escape) { dismissModal?() }
        .knowledgeWebLinks()
        .task(id: loadAttempt) { await loadArticle() }
        .appSheet(isPresented: $showsChapters) {
            chapterSheet
                .readingSheetPresentation()
        }
        .appSheet(item: $linkedArticle) { article in
            WikipediaReaderView(article: article)
                .wikipediaReaderPresentation()
        }
        .inAppBrowserCover(item: $website)
    }

    private func loadArticle() async {
        guard document == nil else { return }
        loadError = nil
        do {
            let prepared = try await WikipediaRelayedHTML.load(article)
            try Task.checkCancellation()
            document = prepared
        } catch {
            guard !Task.isCancelled else { return }
            loadError = NetworkErrorPresentation.message(for: error)
        }
    }

    private var readerHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("维基百科", systemImage: "book.pages")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(KnowledgePagePalette.archive)
                Spacer()
                if browser.isReaderReady {
                    Text(browser.isOriginalMode
                         ? "\(browser.scrollPercent)%"
                         : "\(browser.pageIndex + 1) / \(browser.pageCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(browser.isOriginalMode
                            ? "阅读进度 \(browser.scrollPercent)%"
                            : "第 \(browser.pageIndex + 1) 页，共 \(browser.pageCount) 页")
                }
            }
            ProgressView(value: displayedProgress)
                .tint(KnowledgePagePalette.archive)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var readerToolbar: some View {
        HStack(spacing: 4) {
            readerAction("目录", symbol: "list.bullet.indent") { showsChapters = true }
                .disabled(browser.chapters.isEmpty)
            readerAction(browser.isOriginalMode ? "幻灯片" : "原文", symbol: browser.isOriginalMode ? "rectangle.on.rectangle" : "text.alignleft") {
                browser.toggleOriginalMode()
            }
            .disabled(!browser.isReaderReady)
            if !browser.isOriginalMode {
                readerAction("上一页", symbol: "chevron.left") { browser.goToPreviousPage() }
                    .disabled(!browser.canGoToPreviousPage)
                readerAction("下一页", symbol: "chevron.right") { browser.goToNextPage() }
                    .disabled(browser.pageIndex + 1 >= browser.pageCount)
            }
            Menu {
                Button("打开原站", systemImage: "safari") {
                    UIApplication.shared.open(browser.currentURL ?? article.url)
                }
                ShareLink(item: browser.currentURL ?? article.url)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(KnowledgePagePalette.archive)
            }
            .accessibilityLabel("更多阅读操作")
            DetailSheetCloseButton(action: { dismissModal?() }, accessibilityLabel: "关闭维基百科")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(KnowledgePagePalette.surface)
        .overlay(alignment: .top) { Divider() }
    }

    private func readerAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: symbol).fixedSize()
                Image(systemName: symbol)
            }
            .font(.footnote.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(KnowledgePagePalette.archive)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var chapterSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(article.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                KnowledgePageHeading(title: "目录", icon: "list.bullet.indent", tint: KnowledgePagePalette.archive)
                LazyVStack(spacing: 0) {
                    ForEach(browser.chapters) { chapter in
                        Button {
                            browser.goToChapter(chapter.id)
                            showsChapters = false
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: chapter.depth == 2 ? "text.alignleft" : "arrow.turn.down.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(KnowledgePagePalette.archive)
                                    .accessibilityHidden(true)
                                Text(chapter.title)
                                    .font(chapter.depth == 2 ? .body.weight(.semibold) : .subheadline)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.leading, chapter.depth == 2 ? 12 : 24)
                            .padding(.trailing, 12)
                            .padding(.vertical, 8)
                            .frame(minHeight: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if chapter.id != browser.chapters.last?.id {
                            Divider().padding(.leading, 34)
                        }
                    }
                }
                .knowledgeCard(cornerRadius: 14)
            }
            .frame(maxWidth: 650)
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .padding(.bottom, 64)
            .frame(maxWidth: .infinity)
        }
        .background(KnowledgePagePalette.canvas.ignoresSafeArea())
        .floatingSheetClose("关闭百科目录") { showsChapters = false }
    }

    private var displayedProgress: Double {
        if browser.isLoading { return browser.progress }
        if browser.isOriginalMode { return Double(browser.scrollPercent) / 100 }
        return Double(browser.pageIndex + 1) / Double(browser.pageCount)
    }
}

@MainActor
final class WikipediaBrowserModel: ObservableObject {
    @Published var isLoading = true
    @Published var progress = 0.05
    @Published private(set) var scrollPercent = 0
    @Published var canGoBack = false
    @Published var currentURL: URL?
    @Published var pageIndex = 0
    @Published var pageCount = 1
    @Published var isOriginalMode = true
    private var originalChapters: [WikipediaChapter] = []
    private var deckChapters: [WikipediaChapter] = []
    var chapters: [WikipediaChapter] { isOriginalMode ? originalChapters : deckChapters }
    @Published private(set) var isReaderReady = false
    fileprivate weak var webView: WKWebView?

    func attach(_ webView: WKWebView) {
        self.webView = webView
        update(from: webView)
    }

    func update(from webView: WKWebView) {
        if isLoading != webView.isLoading { isLoading = webView.isLoading }
        let estimated = max(webView.estimatedProgress, 0.05)
        if progress != estimated { progress = estimated }
        if canGoBack != webView.canGoBack { canGoBack = webView.canGoBack }
        if let url = webView.url, url.isWikipediaURL, currentURL != url { currentURL = url }
        updateScrollProgress(from: webView.scrollView)
    }

    func goBack() { webView?.goBack() }

    var canGoToPreviousPage: Bool {
        isOriginalMode ? canGoBack : (pageIndex > 0 || canGoBack)
    }

    func goToPreviousPage() {
        if pageIndex > 0 && !isOriginalMode {
            webView?.evaluateJavaScript("window.__aiserverDeckPrevious?.()")
        } else if canGoBack {
            webView?.goBack()
        }
    }

    func goToNextPage() {
        webView?.evaluateJavaScript("window.__aiserverDeckNext?.()")
    }

    func goToChapter(_ id: Int) {
        webView?.evaluateJavaScript("window.__aiserverGoToChapter?.(\(id))")
    }

    func updateChapters(original: [WikipediaChapter], deck: [WikipediaChapter]) {
        originalChapters = original
        deckChapters = deck
        objectWillChange.send()
    }

    func toggleOriginalMode() {
        webView?.evaluateJavaScript("window.__aiserverToggleOriginal?.()")
    }

    func updateDeckState(pageIndex: Int, pageCount: Int, isOriginalMode: Bool) {
        let count = max(1, pageCount)
        let index = min(max(0, pageIndex), count - 1)
        if !isReaderReady { isReaderReady = true }
        if self.pageIndex != index { self.pageIndex = index }
        if self.pageCount != count { self.pageCount = count }
        if self.isOriginalMode != isOriginalMode { self.isOriginalMode = isOriginalMode }
    }

    func updateScrollProgress(from scrollView: UIScrollView) {
        let scrollableHeight = max(1, scrollView.contentSize.height - scrollView.bounds.height)
        let value = min(1, max(0, scrollView.contentOffset.y / scrollableHeight))
        let percent = Int(value * 100)
        if scrollPercent != percent { scrollPercent = percent }
    }
}

extension View {
    func wikipediaReaderPresentation() -> some View {
        appPresentationDetents([.large])

            .appPresentationCornerRadius(24)
    }
}

enum WikipediaReaderStyle {
    static let script = #"""
    (() => {
      if (!/(^|\.)wikipedia\.org$/i.test(window.location.hostname)) return;

      const styleID = "aiserver-wikipedia-reader-style";
      let originalPosition = null;
      const rememberOriginal = (node, index = null, atBodyEnd = false) => {
        const anchorTop = node.getClientRects().length ? node.getBoundingClientRect().top : null;
        originalPosition = { node, index, y: window.scrollY, anchorTop, atBodyEnd };
      };
      window.__aiserverRememberOriginalAnchor = (node) => rememberOriginal(node);

      const installReaderStyle = () => {
        if (!document.documentElement || document.getElementById(styleID)) {
          if (!document.documentElement) requestAnimationFrame(installReaderStyle);
          return;
        }

        const style = document.createElement("style");
        style.id = styleID;
        style.textContent = `
          :root {
            color-scheme: light dark !important;
            --aiserver-paper: #fdfbf7;
            --aiserver-card: #f0eae0;
            --aiserver-ink: #242720;
            --aiserver-muted: #615a50;
            --aiserver-accent: #805431;
            --aiserver-link: #795031;
            --aiserver-rule: rgba(94, 70, 45, 0.20);
          }

          @media (prefers-color-scheme: dark) {
            :root {
              --aiserver-paper: #1d2429;
              --aiserver-card: #29333a;
              --aiserver-ink: #f1eee7;
              --aiserver-muted: #c6bdb0;
              --aiserver-accent: #e8b991;
              --aiserver-link: #e8b991;
              --aiserver-rule: rgba(255, 255, 255, 0.18);
            }
          }

          html, body {
            background: var(--aiserver-paper) !important;
            color: var(--aiserver-ink) !important;
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif !important;
            font-size: 18px !important;
            line-height: 1.8 !important;
            margin: 0 !important;
            padding: 0 !important;
            overflow-x: hidden !important;
          }

          header, footer,
          .mw-header, .minerva-header, .vector-header-container,
          .vector-page-toolbar, .page-actions-menu, .page-actions-menu__list,
          .mw-footer-container, .minerva-footer, #footer,
          #p-lang-btn, #p-lang, .mw-portlet-lang, .uls-language-list,
          .mw-indicators, .mw-editsection, .mw-jump-link,
          .vector-toc, .sidebar-toc, .toc, #toc,
          .shortdescription, .noprint, .nomobile,
          .banner-container, .centralNotice, #siteNotice,
          .post-content, .printfooter, .catlinks,
          #mw-mf-page-center__mask, #mw-mf-page-left,
          .vector-sticky-header, .vector-column-start,
          .vector-column-end, .vector-page-tools {
            display: none !important;
          }

          .mw-page-container,
          .mw-page-container-inner,
          .mw-content-container,
          .mw-body,
          .mw-body-content,
          main,
          #content {
            background: var(--aiserver-paper) !important;
            border: 0 !important;
            box-shadow: none !important;
            display: block !important;
            float: none !important;
            grid-area: auto !important;
            margin: 0 !important;
            max-width: none !important;
            min-width: 0 !important;
            padding-left: 0 !important;
            padding-right: 0 !important;
            width: auto !important;
          }

          #content, .mw-body {
            padding: 22px 22px 132px !important;
          }

          #firstHeading, .mw-parser-output {
            box-sizing: border-box !important;
            margin-inline: auto !important;
            max-width: 680px !important;
          }

          #firstHeading {
            border-bottom: 1px solid var(--aiserver-rule) !important;
            color: var(--aiserver-ink) !important;
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif !important;
            font-size: clamp(2rem, 8vw, 3rem) !important;
            font-weight: 750 !important;
            line-height: 1.2 !important;
            margin-block: 0 22px !important;
            padding: 24px 22px 16px !important;
          }

          .mw-parser-output {
            color: var(--aiserver-ink) !important;
            font-size: 1rem !important;
            line-height: 1.84 !important;
            overflow-wrap: anywhere;
            padding: 0 22px 44px !important;
          }

          .mw-parser-output .mw-parser-output {
            padding: 0 !important;
            max-width: none !important;
          }

          .mw-parser-output p {
            margin: 0 0 1.15em !important;
          }

          .mw-parser-output h2 {
            border-inline-start: 3px solid var(--aiserver-accent) !important;
            color: var(--aiserver-ink) !important;
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif !important;
            font-size: 1.42rem !important;
            font-weight: 700 !important;
            line-height: 1.3 !important;
            margin: 1.65em 0 0.8em !important;
            padding-inline-start: 12px !important;
            scroll-margin-top: 12px;
          }

          .mw-parser-output h3,
          .mw-parser-output h4 {
            color: var(--aiserver-ink) !important;
            font-family: "Songti SC", Georgia, "Times New Roman", serif !important;
            font-weight: 650 !important;
            line-height: 1.35 !important;
            margin: 1.45em 0 0.65em !important;
          }

          a, a:visited {
            color: var(--aiserver-link) !important;
            text-decoration-color: rgba(116, 83, 68, 0.35) !important;
            text-decoration-thickness: 1px !important;
            text-underline-offset: 3px !important;
          }

          figure, .thumb, .thumbinner, .mw-halign-right, .mw-halign-left {
            background: transparent !important;
            border: 0 !important;
            box-sizing: border-box !important;
            float: none !important;
            margin: 1.2em 0 !important;
            max-width: 100% !important;
            padding: 0 !important;
            width: 100% !important;
          }

          figure img, .thumb img, img.mw-file-element {
            border: 0 !important;
            border-radius: 12px !important;
            box-sizing: border-box !important;
            height: auto !important;
            max-width: 100% !important;
          }

          figcaption, .thumbcaption {
            color: var(--aiserver-muted) !important;
            font-size: 0.78rem !important;
            line-height: 1.45 !important;
            padding: 8px 2px 0 !important;
          }

          table {
            border-collapse: collapse !important;
            display: block !important;
            font-size: 0.88rem !important;
            max-width: 100% !important;
            overflow-x: auto !important;
            -webkit-overflow-scrolling: touch;
          }

          .infobox {
            background: var(--aiserver-card) !important;
            border: 1px solid var(--aiserver-rule) !important;
            border-radius: 14px !important;
            box-sizing: border-box !important;
            float: none !important;
            margin: 1.25em 0 !important;
            padding: 12px !important;
            width: 100% !important;
          }

          .hatnote, .dablink, .rellink {
            background: var(--aiserver-card) !important;
            border: 1px solid var(--aiserver-rule) !important;
            border-radius: 12px !important;
            box-sizing: border-box !important;
            color: var(--aiserver-muted) !important;
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif !important;
            font-size: 0.88rem !important;
            margin: 0 0 1.2em !important;
            padding: 11px 13px !important;
          }

          table.ambox {
            background: var(--aiserver-card) !important;
            border: 1px solid var(--aiserver-rule) !important;
            border-left: 3px solid var(--aiserver-accent) !important;
            border-radius: 10px !important;
            color: var(--aiserver-muted) !important;
            display: table !important;
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif !important;
            font-size: 0.82rem !important;
            margin: 0 0 1.2em !important;
            overflow: hidden !important;
            width: 100% !important;
          }

          table.ambox td {
            border: 0 !important;
            padding: 9px 10px !important;
          }

          table.ambox .mbox-image {
            filter: grayscale(1) sepia(0.45);
            opacity: 0.62;
            width: 34px !important;
          }

          blockquote {
            border-left: 3px solid var(--aiserver-accent) !important;
            color: var(--aiserver-muted) !important;
            margin: 1.2em 0 !important;
            padding: 0.1em 0 0.1em 1em !important;
          }

          sup.reference {
            font-size: 0.7em !important;
            line-height: 0 !important;
          }

          body.aiserver-deck-mode {
            height: 100vh !important;
            overflow: hidden !important;
          }

          body.aiserver-deck-mode > :not(#aiserver-deck-root) {
            display: none !important;
          }

          #aiserver-deck-root {
            background: var(--aiserver-paper);
            display: flex;
            height: 100vh;
            inset: 0;
            overflow-x: auto;
            overflow-y: hidden;
            position: fixed;
            scroll-behavior: smooth;
            scroll-snap-type: x mandatory;
            scrollbar-width: none;
            width: 100vw;
            z-index: 2147483000;
          }

          #aiserver-deck-root::-webkit-scrollbar { display: none; }

          #aiserver-deck-root.aiserver-hidden { display: none; }

          .aiserver-deck-slide {
            background: var(--aiserver-paper);
            box-sizing: border-box;
            flex: 0 0 100vw;
            height: 100vh;
            overflow: hidden;
            padding: 24px 20px 40px;
            position: relative;
            scroll-snap-align: start;
            scroll-snap-stop: always;
            width: 100vw;
          }

          .aiserver-deck-kicker {
            color: var(--aiserver-accent);
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
            font-size: 0.66rem;
            font-weight: 700;
            letter-spacing: 0.12em;
            margin-bottom: 13px;
            text-transform: uppercase;
          }

          .aiserver-deck-section {
            align-items: flex-end;
            background: #293747;
            color: #fff8ed;
            display: flex;
            padding-bottom: 40px;
          }

          .aiserver-deck-section-number {
            color: rgba(255, 248, 237, 0.62);
            font-family: Georgia, serif;
            font-size: 1rem;
            left: 24px;
            position: absolute;
            top: 26px;
          }

          .aiserver-deck-section-title {
            color: inherit;
            font-family: "Songti SC", Georgia, serif;
            font-size: clamp(3rem, 14vw, 5.1rem);
            font-weight: 700;
            letter-spacing: -0.04em;
            line-height: 1.05;
            margin: 0;
          }

          .aiserver-deck-section-rule {
            background: currentColor;
            height: 2px;
            margin: 20px 0 0;
            opacity: 0.7;
            width: 52px;
          }

          .aiserver-deck-content {
            display: flex;
            flex-direction: column;
          }

          .aiserver-deck-slide-title {
            border-bottom: 1px solid var(--aiserver-rule);
            color: var(--aiserver-ink);
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
            font-size: 1.75rem;
            font-weight: 700;
            line-height: 1.2;
            margin: 0 0 18px;
            padding: 0 0 14px;
          }

          .aiserver-deck-body {
            color: var(--aiserver-ink);
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
            font-size: clamp(1rem, 4.5vw, 1.14rem);
            line-height: 1.78;
            min-height: 0;
            overflow-y: auto;
            overscroll-behavior: contain;
            padding-right: 3px;
          }

          .aiserver-deck-body p { margin: 0 0 1em !important; }
          .aiserver-deck-body p:last-child { margin-bottom: 0 !important; }
          .aiserver-deck-body a { color: var(--aiserver-link) !important; }

          .aiserver-deck-media {
            display: flex;
            flex-direction: column;
          }

          .aiserver-deck-media-frame {
            flex: 1;
            min-height: 0;
            overflow: hidden;
            position: relative;
          }

          .aiserver-deck-media-frame img {
            border-radius: 0 !important;
            height: 100% !important;
            object-fit: contain !important;
            object-position: center top !important;
            width: 100% !important;
          }

          .aiserver-deck-caption {
            color: var(--aiserver-muted);
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
            font-size: 0.72rem;
            line-height: 1.5;
            padding: 10px 2px 0;
          }

          .aiserver-deck-data .aiserver-deck-body {
            background: var(--aiserver-card);
            border: 1px solid var(--aiserver-rule);
            border-radius: 14px;
            padding: 12px;
          }

          .aiserver-deck-data table,
          .aiserver-deck-data .infobox {
            background: transparent !important;
            border: 0 !important;
            display: table !important;
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif !important;
            margin: 0 !important;
            padding: 0 !important;
            width: 100% !important;
          }

          .aiserver-deck-data th,
          .aiserver-deck-data td {
            border-bottom: 1px solid var(--aiserver-rule) !important;
            padding: 9px 7px !important;
          }

        `;

        document.documentElement.appendChild(style);
      };

      const installDeck = () => {
        if (!document.body || document.getElementById("aiserver-deck-root")) return;
        let article = document.querySelector(".mw-parser-output");
        const heading = document.getElementById("firstHeading");
        if (!article || !heading) return;
        while (article.querySelector(":scope > .mw-parser-output")) {
          article = article.querySelector(":scope > .mw-parser-output");
        }

        const titleText = (
          heading.querySelector(".mw-page-title-main")?.textContent ||
          Array.from(heading.childNodes).find((node) => node.nodeType === Node.TEXT_NODE)?.textContent ||
          heading.textContent
        ).replace(/\s*编辑\s*$/, "").trim();
        let slides = [];
        const sectionEntries = [];
        const sourceNodes = new WeakMap();
        const readingBlocks = "p, tr, li, dt, dd, pre, blockquote, img, figcaption";
        let pendingHeading = null;
        let currentSection = titleText;
        let currentSubsection = "";
        let sectionNumber = 0;
        let paragraphBuffer = [];
        let paragraphLength = 0;

        const textOf = (node) => (node?.textContent || "").replace(/\s+/g, " ").trim();
        const prepareDeckImage = (image, fullWidth = false) => {
          const sources = image.parentElement?.matches("picture") ? [...image.parentElement.querySelectorAll("source")] : [];
          for (const element of [...sources, image]) {
            if (!element.srcset && element.dataset.srcset) element.srcset = element.dataset.srcset;
            if (element.srcset && fullWidth) element.sizes = "calc(100vw - 40px)";
          }
          if (image.dataset.src) image.src = image.dataset.src;
          image.loading = "lazy";
          return Boolean(image.getAttribute("src") || image.srcset || sources.some(source => source.srcset));
        };
        const cloneClean = (node) => {
          const clone = node.cloneNode(true);
          sourceNodes.set(clone, node);
          const copies = clone.querySelectorAll(readingBlocks);
          if (copies.length) {
            const originals = node.querySelectorAll(readingBlocks);
            copies.forEach((copy, index) => sourceNodes.set(copy, originals[index]));
          }
          clone.querySelectorAll(".mw-editsection, .mw-empty-elt, style, script, template, .noprint, .nomobile, .navbox, .navbar, .metadata, [hidden], [aria-hidden='true']").forEach((item) => item.remove());
          clone.querySelectorAll("[id]").forEach((item) => item.removeAttribute("id"));
          Array.from(clone.querySelectorAll("img")).forEach((image) => {
            if (!prepareDeckImage(image)) image.remove();
          });
          return clone;
        };
        const makeSlide = (type, slideTitle, source) => {
          const slide = document.createElement("section");
          slide.className = `aiserver-deck-slide ${type}`;
          if (slideTitle) slide.dataset.title = slideTitle;
          sourceNodes.set(slide, pendingHeading || source);
          pendingHeading = null;
          slides.push(slide);
          return slide;
        };
        const appendHeader = (slide, kicker, slideTitle) => {
          if (slideTitle === titleText && kicker === "WIKIPEDIA · 中文") return;
          if (kicker !== "WIKIPEDIA · 中文") {
            const kickerNode = document.createElement("div");
            kickerNode.className = "aiserver-deck-kicker";
            kickerNode.textContent = kicker;
            slide.appendChild(kickerNode);
          }
          const titleNode = document.createElement("h2");
          titleNode.className = "aiserver-deck-slide-title";
          titleNode.textContent = slideTitle;
          slide.appendChild(titleNode);
        };
        const flushParagraphs = () => {
          if (!paragraphBuffer.length) return;
          const slide = makeSlide("aiserver-deck-content", currentSection, paragraphBuffer[0]);
          appendHeader(slide, currentSubsection ? currentSection : "WIKIPEDIA · 中文", currentSubsection || currentSection);
          const body = document.createElement("div");
          body.className = "aiserver-deck-body";
          paragraphBuffer.forEach((paragraph) => body.appendChild(cloneClean(paragraph)));
          slide.appendChild(body);
          paragraphBuffer = [];
          paragraphLength = 0;
        };
        const addParagraph = (paragraph) => {
          const length = textOf(paragraph).length;
          if (!length) return;
          if (paragraphBuffer.length && paragraphLength + length > 560) flushParagraphs();
          paragraphBuffer.push(paragraph);
          paragraphLength += length;
          if (paragraphLength >= 560) flushParagraphs();
        };
        const infobox = article.querySelector(".infobox, table.infobox");

        const skipNode = (node) => {
          if (!(node instanceof HTMLElement)) return true;
          if (node === infobox || infobox?.contains(node)) return true;
          return node.matches("style, script, .mw-empty-elt, .hatnote, .dablink, .shortdescription, .navbox, .vertical-navbox, .sistersitebox, .metadata, .noprint");
        };
        const addMediaSlide = (node) => {
          const image = node.matches("img") ? node : node.querySelector("img");
          if (!image) return false;
          const width = Number(image.getAttribute("width") || image.naturalWidth || 0);
          const height = Number(image.getAttribute("height") || image.naturalHeight || 0);
          if (width && height && width < 140 && height < 140) return false;
          const picture = image.parentElement?.matches("picture") ? image.parentElement : image;
          const copy = picture.cloneNode(true);
          const clonedImage = copy.matches("img") ? copy : copy.querySelector("img");
          if (!prepareDeckImage(clonedImage, true)) return false;
          clonedImage.removeAttribute("width");
          clonedImage.removeAttribute("height");
          flushParagraphs();
          const slide = makeSlide("aiserver-deck-media", currentSection, node);
          appendHeader(slide, "WIKIPEDIA · 中文", currentSubsection || currentSection);
          const frame = document.createElement("div");
          frame.className = "aiserver-deck-media-frame";
          frame.appendChild(copy);
          const captionText = textOf(node.querySelector("figcaption, .thumbcaption"));
          slide.appendChild(frame);
          if (captionText) {
            const caption = document.createElement("div");
            caption.className = "aiserver-deck-caption";
            caption.textContent = captionText;
            slide.appendChild(caption);
          }
          return true;
        };
        const addStructuredSlide = (node) => {
          flushParagraphs();
          const slide = makeSlide("aiserver-deck-content aiserver-deck-data", currentSection, node);
          appendHeader(slide, "WIKIPEDIA · 中文", currentSubsection || currentSection);
          const body = document.createElement("div");
          body.className = "aiserver-deck-body";
          body.appendChild(cloneClean(node));
          slide.appendChild(body);
        };

        const articleNodes = [];
        const collectArticleNodes = (container) => {
          Array.from(container.children).forEach((node) => {
            if (node.tagName === "SECTION" || node.matches(".mw-parser-output")) {
              collectArticleNodes(node);
            } else {
              articleNodes.push(node);
            }
          });
        };
        collectArticleNodes(article);

        articleNodes.forEach((node) => {
          if (skipNode(node)) return;
          const tagName = node.tagName;
          const wrappedHeading = node.matches(".mw-heading2, .mw-heading3, .mw-heading4")
            ? node.querySelector("h2, h3, h4")
            : null;
          const effectiveHeading = wrappedHeading || node;
          const effectiveTagName = effectiveHeading.tagName;
          if (effectiveTagName === "H2") {
            flushParagraphs();
            currentSection = textOf(effectiveHeading.querySelector(".mw-headline")) || textOf(effectiveHeading);
            currentSubsection = "";
            pendingHeading = effectiveHeading;
            if (!currentSection || /^(参见|参考资料|参考文献|外部链接|注释|脚注)$/i.test(currentSection)) return;
            sectionNumber += 1;
            const divider = makeSlide("aiserver-deck-section", currentSection, effectiveHeading);
            const number = document.createElement("div");
            number.className = "aiserver-deck-section-number";
            number.textContent = String(sectionNumber).padStart(2, "0");
            const copy = document.createElement("div");
            const sectionTitle = document.createElement("h2");
            sectionTitle.className = "aiserver-deck-section-title";
            sectionTitle.textContent = currentSection;
            const rule = document.createElement("div");
            rule.className = "aiserver-deck-section-rule";
            copy.append(sectionTitle, rule);
            divider.append(number, copy);
            sectionEntries.push({ title: currentSection, slide: divider });
            return;
          }
          if (effectiveTagName === "H3" || effectiveTagName === "H4") {
            flushParagraphs();
            currentSubsection = textOf(effectiveHeading.querySelector(".mw-headline")) || textOf(effectiveHeading);
            pendingHeading ??= effectiveHeading;
            return;
          }
          if (tagName === "P") {
            addParagraph(node);
            return;
          }
          const isStructuredCollection = tagName === "TABLE" || tagName === "UL" || tagName === "OL";
          const isMediaContainer = node.matches("figure, .thumb, .gallery, .gallerybox") ||
            (!isStructuredCollection && node.querySelector("img"));
          if (isMediaContainer) {
            addMediaSlide(node);
            return;
          }
          if (tagName === "UL" || tagName === "OL") {
            addStructuredSlide(node);
            return;
          }
          if (tagName === "TABLE") {
            addStructuredSlide(node);
            return;
          }
          if (tagName === "BLOCKQUOTE" || tagName === "PRE" || node.matches(".poem, .quotebox")) {
            addStructuredSlide(node);
            return;
          }
          if (textOf(node).length > 20 && node.children.length <= 2) addStructuredSlide(node);
        });
        flushParagraphs();

        slides = slides.filter((slide) => {
          if (slide.classList.contains("aiserver-deck-section")) {
            return textOf(slide).length > 0;
          }
          if (slide.classList.contains("aiserver-deck-media")) {
            return Boolean(slide.querySelector("img[src], img[srcset], picture source[srcset]"));
          }
          const body = slide.querySelector(".aiserver-deck-body");
          if (!body) return false;
          return textOf(body).length > 0 || Boolean(body.querySelector("img, table, svg, video"));
        });
        const anchors = slides.map((slide) => sourceNodes.get(slide));

        const root = document.createElement("div");
        root.id = "aiserver-deck-root";
        slides.forEach((slide, index) => {
          slide.dataset.pageIndex = String(index);
          slide.dataset.pageLabel = `${String(index + 1).padStart(2, "0")} / ${String(slides.length).padStart(2, "0")}`;
          slide.setAttribute("aria-hidden", index === 0 ? "false" : "true");
          root.appendChild(slide);
        });

        const originalHeadingTitle = (node) => {
          if (node.querySelector(".mw-headline")) return textOf(node.querySelector(".mw-headline"));
          const copy = node.cloneNode(true);
          copy.querySelectorAll(".mw-editsection").forEach((child) => child.remove());
          return textOf(copy);
        };
        const chapters = Array.from(article.querySelectorAll("h2, h3, h4"))
          .map((node, id) => ({
            node,
            id,
            title: originalHeadingTitle(node),
            depth: Number(node.tagName.slice(1))
          }))
          .filter((chapter) => chapter.title.length > 0);
        root.classList.add("aiserver-hidden");
        document.body.append(root);
        window.webkit?.messageHandlers?.wikipediaDeck?.postMessage({
          chapters: chapters.map(({ id, title, depth }) => ({ id, title, depth })),
          deckChapters: sectionEntries.map(({ title, slide }) => ({ id: Number(slide.dataset.pageIndex), title, depth: 2 }))
        });

        let currentIndex = 0;
        let requestedPage = null;
        let entryBodyOffset = 0;
        let deckWidth = 0;
        let scrollTimer;
        const inDeck = () => document.body.classList.contains("aiserver-deck-mode");
        const setIndex = (index) => {
          if (index === currentIndex) return;
          slides[currentIndex].setAttribute("aria-hidden", "true");
          currentIndex = index;
          slides[index].setAttribute("aria-hidden", "false");
        };
        const postState = () => {
          window.webkit?.messageHandlers?.wikipediaDeck?.postMessage({
            pageIndex: currentIndex,
            pageCount: slides.length,
            isOriginalMode: !inDeck()
          });
        };
        const clampPage = (index) => Math.min(slides.length - 1, Math.max(0, index));
        const visibleDeckPage = () => root.clientWidth
          ? clampPage(Math.round(root.scrollLeft / root.clientWidth))
          : currentIndex;
        const alignDeck = () => {
          deckWidth = root.clientWidth;
          if (deckWidth) root.scrollTo({ left: currentIndex * deckWidth, behavior: "instant" });
        };
        new ResizeObserver(() => {
          if (inDeck() && root.clientWidth !== deckWidth) alignDeck();
        }).observe(root);

        // Read article geometry only on a mode switch or an explicit chapter jump.
        const pageAtOriginalLine = (line) => {
          let closestTop = -Infinity;
          let index = 0;
          anchors.forEach((node, candidate) => {
            const rect = node.getBoundingClientRect();
            if (rect.height && rect.top <= line && rect.top >= closestTop) {
              closestTop = rect.top;
              index = candidate;
            }
          });
          return index;
        };
        const atSavedOriginalPosition = () => originalPosition &&
          Math.abs(window.scrollY - originalPosition.y) < 1 &&
          (originalPosition.anchorTop === null ||
           Math.abs(originalPosition.node.getBoundingClientRect().top - originalPosition.anchorTop) < 1);
        const atOriginalEnd = () => {
          const scroller = document.scrollingElement;
          return window.scrollY > 0 && window.scrollY + scroller.clientHeight >= scroller.scrollHeight - 1;
        };
        const pageInOriginal = () => {
          const y = window.scrollY;
          if (atSavedOriginalPosition()) {
            if (originalPosition.index !== null) return originalPosition.index;
            if (originalPosition.anchorTop !== null) return pageAtOriginalLine(originalPosition.anchorTop + 1);
          }
          if (y <= 0) return 0;
          if (atOriginalEnd()) return slides.length - 1;
          return pageAtOriginalLine(13);
        };
        // Match a row, paragraph or image before switching layouts. The local fraction
        // accommodates different line wrapping and type sizes in the two views.
        const positionInBody = (body, fromOriginal, line) => {
          let closest = null;
          let distance = Infinity;
          let height = Infinity;
          for (const copy of body.querySelectorAll(":scope > *, " + readingBlocks)) {
            const source = sourceNodes.get(copy);
            if (!source) continue;
            const rect = (fromOriginal ? source : copy).getBoundingClientRect();
            if (!rect.height) continue;
            const gap = Math.max(rect.top - line, line - rect.bottom, 0);
            if (gap > distance || (gap === distance && rect.height >= height)) continue;
            distance = gap;
            height = rect.height;
            closest = {
              node: fromOriginal ? copy : source,
              fraction: Math.max(0, Math.min(1, (line - rect.top) / rect.height))
            };
          }
          return closest;
        };
        const restoreBodyPosition = (position, scroller, line) => {
          if (!position) return false;
          const rect = position.node.getBoundingClientRect();
          if (!rect.height) return false;
          scroller.scrollBy({ top: rect.top + rect.height * position.fraction - line, behavior: "instant" });
          return true;
        };
        const bodyLine = (body, end) => {
          const top = body.getBoundingClientRect().top + body.clientTop;
          return top + (end ? body.clientHeight - 1 : 1);
        };
        const goToPage = (pageIndex) => {
          if (!inDeck()) return;
          clearTimeout(scrollTimer);
          requestedPage = clampPage(pageIndex);
          setIndex(requestedPage);
          if (root.clientWidth) root.scrollTo({ left: currentIndex * root.clientWidth, behavior: "smooth" });
          postState();
        };
        const resumeGesture = () => { requestedPage = null; };
        root.addEventListener("touchstart", resumeGesture, { passive: true });
        root.addEventListener("wheel", resumeGesture, { passive: true });
        root.addEventListener("scroll", () => {
          if (!inDeck()) return;
          clearTimeout(scrollTimer);
          scrollTimer = setTimeout(() => {
            if (!inDeck() || !root.clientWidth) return;
            const index = visibleDeckPage();
            requestedPage = null;
            if (index !== currentIndex) {
              setIndex(index);
              postState();
            }
          }, 90);
        }, { passive: true });
        window.__aiserverDeckPrevious = () => goToPage(currentIndex - 1);
        window.__aiserverDeckNext = () => goToPage(currentIndex + 1);
        window.__aiserverGoToChapter = (id) => {
          if (inDeck()) {
            goToPage(id);
          } else {
            const node = chapters.find((chapter) => chapter.id === id)?.node;
            if (!node) return;
            node.scrollIntoView({ behavior: "instant", block: "start" });
            rememberOriginal(node);
          }
        };
        if (!slides.length) return;
        window.__aiserverToggleOriginal = () => {
          clearTimeout(scrollTimer);
          if (inDeck()) {
            setIndex(requestedPage ?? visibleDeckPage());
            requestedPage = null;
            const body = slides[currentIndex].querySelector(".aiserver-deck-body");
            const samePage = originalPosition.index === currentIndex;
            const offsetChanged = body && Math.abs(body.scrollTop - (samePage ? entryBodyOffset : 0)) >= 1;
            const end = body && body.scrollTop > 0 && body.scrollTop + body.clientHeight >= body.scrollHeight - 1;
            const position = offsetChanged && body.scrollHeight > body.clientHeight
              ? positionInBody(body, false, bodyLine(body, end)) : null;
            document.body.classList.remove("aiserver-deck-mode");
            root.classList.add("aiserver-hidden");
            const anchor = anchors[currentIndex];
            const mapped = restoreBodyPosition(position, window, end ? document.documentElement.clientHeight - 1 : 13);
            if (!mapped && samePage) {
              const rect = anchor.getBoundingClientRect();
              const y = originalPosition.anchorTop !== null && rect.height
                ? window.scrollY + rect.top - originalPosition.anchorTop
                : originalPosition.y;
              window.scrollTo({ top: y, behavior: "instant" });
            } else if (!mapped) {
              anchor.scrollIntoView({ block: "start", behavior: "instant" });
            }
            rememberOriginal(anchor, currentIndex, end);
          } else {
            setIndex(pageInOriginal());
            const body = slides[currentIndex].querySelector(".aiserver-deck-body");
            const saved = atSavedOriginalPosition();
            const explicitTop = saved && originalPosition.index === null
              ? originalPosition.anchorTop : null;
            const end = explicitTop === null && (saved && originalPosition.atBodyEnd || atOriginalEnd());
            const line = explicitTop !== null ? explicitTop + 1
              : end ? document.documentElement.clientHeight - 1 : 13;
            const position = body ? positionInBody(body, true, line) : null;
            rememberOriginal(anchors[currentIndex], currentIndex);
            document.body.classList.add("aiserver-deck-mode");
            root.classList.remove("aiserver-hidden");
            alignDeck();
            if (body) restoreBodyPosition(position, body, bodyLine(body, end));
            entryBodyOffset = body?.scrollTop ?? 0;
          }
          postState();
        };
        postState();
      };

      installReaderStyle();
      if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", () => setTimeout(installDeck, 180));
      } else {
        setTimeout(installDeck, 180);
      }
    })();
    """#
}

extension URL {
    var isWikipediaURL: Bool {
        guard let scheme = scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = host?.lowercased() else { return false }
        return host == "wikipedia.org" || host.hasSuffix(".wikipedia.org")
    }
}

private struct WikipediaWebView: UIViewRepresentable {
    let url: URL
    let html: String
    let model: WikipediaBrowserModel
    let openLink: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url, model: model, openLink: openLink)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.userContentController.add(context.coordinator, name: "wikipediaDeck")
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: WikipediaReaderStyle.script,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        let previousPageGesture = UISwipeGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDeckSwipe(_:))
        )
        previousPageGesture.direction = .right
        previousPageGesture.delegate = context.coordinator
        webView.addGestureRecognizer(previousPageGesture)
        let nextPageGesture = UISwipeGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDeckSwipe(_:))
        )
        nextPageGesture.direction = .left
        nextPageGesture.delegate = context.coordinator
        webView.addGestureRecognizer(nextPageGesture)
        context.coordinator.observe(webView)
        model.attach(webView)
        webView.loadHTMLString(html, baseURL: url)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopObserving()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "wikipediaDeck")
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
        private let url: URL
        private let model: WikipediaBrowserModel
        private let openLink: (URL) -> Void
        private var initialAnchorPending = true
        private var anchorRequest: UUID?
        private var progressObservation: NSKeyValueObservation?
        private var contentOffsetObservation: NSKeyValueObservation?

        init(url: URL, model: WikipediaBrowserModel, openLink: @escaping (URL) -> Void) {
            self.url = url
            self.model = model
            self.openLink = openLink
        }

        func observe(_ webView: WKWebView) {
            progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self, weak webView] _, _ in
                guard let self, let webView else { return }
                Task { @MainActor in self.model.update(from: webView) }
            }
            contentOffsetObservation = webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self, weak webView] _, _ in
                guard let self, let webView else { return }
                Task { @MainActor in self.model.updateScrollProgress(from: webView.scrollView) }
            }
        }

        func stopObserving() {
            anchorRequest = nil
            progressObservation?.invalidate()
            contentOffsetObservation?.invalidate()
        }

        @objc func handleDeckSwipe(_ gesture: UISwipeGestureRecognizer) {
            guard let webView = gesture.view as? WKWebView else { return }
            switch gesture.direction {
            case .left:
                webView.evaluateJavaScript("window.__aiserverDeckNext?.()")
            case .right:
                webView.evaluateJavaScript("window.__aiserverDeckPrevious?.()")
            default:
                break
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "wikipediaDeck",
                  let state = message.body as? [String: Any] else { return }
            if let original = state["chapters"] as? [[String: Any]],
               let deck = state["deckChapters"] as? [[String: Any]] {
                func decode(_ rows: [[String: Any]]) -> [WikipediaChapter] {
                    rows.compactMap { row in
                        guard let id = row["id"] as? Int,
                              let title = row["title"] as? String,
                              let depth = row["depth"] as? Int else { return nil }
                        return WikipediaChapter(id: id, title: title, depth: depth)
                    }
                }
                let originalChapters = decode(original)
                let deckChapters = decode(deck)
                Task { @MainActor in
                    self.model.updateChapters(original: originalChapters, deck: deckChapters)
                }
                return
            }
            let pageIndex = state["pageIndex"] as? Int ?? 0
            let pageCount = state["pageCount"] as? Int ?? 1
            let isOriginalMode = state["isOriginalMode"] as? Bool ?? false
            Task { @MainActor in
                self.model.updateDeckState(
                    pageIndex: pageIndex,
                    pageCount: pageCount,
                    isOriginalMode: isOriginalMode
                )
            }
        }
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.navigationType == .linkActivated,
                  let destination = navigationAction.request.url,
                  let scheme = destination.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            initialAnchorPending = false
            if let target = WikipediaArticleLink(destination), let current = WikipediaArticleLink(url),
               target.language == current.language, target.title == current.title {
                focusAnchor(of: destination, in: webView)
            } else {
                anchorRequest = nil
                openLink(destination)
            }
        }

        private func focusAnchor(of destination: URL, in webView: WKWebView) {
            let request = UUID()
            anchorRequest = request
            let parts = URLComponents(url: destination, resolvingAgainstBaseURL: false)
            let script = """
                const target = anchor ? document.getElementById(anchor) || document.getElementsByName(anchor)[0] : document.documentElement;
                if (!target) return false;
                if (document.body.classList.contains("aiserver-deck-mode")) window.__aiserverToggleOriginal?.();
                if (location.hash.slice(1) !== encodedAnchor) location.hash = encodedAnchor;
                target.scrollIntoView({behavior: "instant", block: "start"});
                window.__aiserverRememberOriginalAnchor?.(target);
                return true;
                """
            webView.callAsyncJavaScript(script, arguments: [
                "anchor": parts?.fragment ?? "", "encodedAnchor": parts?.percentEncodedFragment ?? ""
            ], in: nil, in: .page) { [weak self, weak webView] result in
                guard let self, let webView, self.anchorRequest == request, self.model.webView === webView else { return }
                if case let .success(value) = result, value as? Bool == true {
                    self.model.currentURL = destination
                } else {
                    UIApplication.shared.open(destination)
                }
            }
        }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { model.update(from: webView) }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { model.update(from: webView) }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.update(from: webView)
            if initialAnchorPending {
                initialAnchorPending = false
                if url.fragment != nil { focusAnchor(of: url, in: webView) }
            }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { model.update(from: webView) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { model.update(from: webView) }
    }
}

private struct WikipediaRelayedHTML {
    let url: URL
    let html: String

    static func load(_ link: WikipediaArticleLink) async throws -> Self {
        let article = try await APIClient(baseURL: ServerConfiguration.currentURL)
            .fetchWikipediaArticle(title: link.title, language: link.language)
        try Task.checkCancellation()
        guard article.language == link.language, !article.html.isEmpty,
              var target = URLComponents(url: article.articleURL, resolvingAgainstBaseURL: false)
        else { throw APIError.invalidResponse }
        target.percentEncodedFragment = URLComponents(url: link.url, resolvingAgainstBaseURL: false)?.percentEncodedFragment
        guard let url = target.url else { throw APIError.invalidResponse }
        return Self(url: url, html: document(article.html, title: article.title, language: link.language, baseURL: article.articleURL))
    }

    private static let mediaTags = try! NSRegularExpression(pattern: #"(?i)<(?:img|source|audio|video|track|iframe|embed|input|script)(?=[\s/>])(?:[^'"<>]|"[^"]*"|'[^']*')*>"#)
    private static let attributes = try! NSRegularExpression(
        pattern: #"\s+([^\s=>/]+)(?:\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+)))?"#
    )
    private static let characterReferences = try! NSRegularExpression(pattern: #"&(#(?:[xX][0-9A-Fa-f]+|[0-9]+)|[A-Za-z][A-Za-z0-9]*);"#)

    static func document(_ fragment: String, title: String, language: String, baseURL: URL) -> String {
        let relayed = relayImages(in: fragment, baseURL: baseURL)
        return """
        <!doctype html>
        <html lang="\(language)">
          <head>
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <base href="\(escape(baseURL.absoluteString))">
            <title>\(escape(title))</title>
          </head>
          <body>
            <h1 id="firstHeading">\(escape(title))</h1>
            \(relayed)
          </body>
        </html>
        """
    }

    private static func relayImages(in html: String, baseURL: URL) -> String {
        let source = html as NSString
        var result = ""
        result.reserveCapacity(source.length)
        var copied = 0
        for tag in mediaTags.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            let text = source.substring(with: tag.range)
            let markup = text as NSString
            for attribute in attributes.matches(in: text, range: NSRange(location: 0, length: markup.length)) {
                let name = markup.substring(with: attribute.range(at: 1)).lowercased()
                guard ["src", "data-src", "srcset", "data-srcset"].contains(name),
                      let group = (3...5).first(where: { attribute.range(at: $0).location != NSNotFound }) else { continue }
                let value = decodeAttribute(markup.substring(with: attribute.range(at: group)))
                let rewritten = name.hasSuffix("srcset")
                    ? relaySourceSet(value, baseURL: baseURL)
                    : relayImageURL(value, baseURL: baseURL)
                guard rewritten != value else { continue }
                let range = attribute.range(at: 2)
                let start = tag.range.location + range.location
                result += source.substring(with: NSRange(location: copied, length: start - copied))
                result += "\"" + escape(rewritten) + "\""
                copied = start + range.length
            }
        }
        guard copied != 0 else { return html }
        result += source.substring(from: copied)
        return result
    }

    private static func relayImageURL(_ raw: String, baseURL: URL) -> String {
        let origin = raw.hasPrefix("/api/ios/v1/image-proxy?") ? ServerConfiguration.currentURL : baseURL
        guard !raw.isEmpty, let absolute = URL(string: raw, relativeTo: origin)?.absoluteURL,
              let scheme = absolute.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return raw }
        // MediaURL.image accepts HTML-escaped URL strings.
        let input = absolute.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
        return MediaURL.image(input)?.absoluteString ?? raw
    }

    private static func relaySourceSet(_ value: String, baseURL: URL) -> String {
        let whitespace = CharacterSet(charactersIn: " \t\n\r\u{000C}")
        let separators = whitespace.union(CharacterSet(charactersIn: ","))
        let scanner = Scanner(string: value)
        scanner.charactersToBeSkipped = nil
        var result = ""
        while !scanner.isAtEnd {
            result += scanner.scanCharacters(from: separators) ?? ""
            guard let token = scanner.scanUpToCharacters(from: whitespace),
                  let last = token.lastIndex(where: { $0 != "," }) else { break }
            // The HTML srcset grammar permits interior commas in a URL, including data URLs.
            let end = token.index(after: last)
            result += relayImageURL(String(token[..<end]), baseURL: baseURL)
            if end != token.endIndex {
                result += String(token[end...])
            } else {
                result += scanner.scanUpToString(",") ?? ""
            }
        }
        return result
    }

    private static func decodeAttribute(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        let source = raw as NSString
        let mutable = NSMutableString(string: raw)
        for match in characterReferences.matches(in: raw, range: NSRange(location: 0, length: source.length)).reversed() {
            let name = source.substring(with: match.range(at: 1))
            let value: UInt32?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                value = UInt32(name.dropFirst(2), radix: 16)
            } else if name.hasPrefix("#") {
                value = UInt32(name.dropFirst())
            } else {
                value = name.withCString { htmlEntityLookup(UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self))?.pointee.value }
            }
            if let value, let scalar = Unicode.Scalar(value) {
                mutable.replaceCharacters(in: match.range, with: String(scalar))
            }
        }
        return mutable as String
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
