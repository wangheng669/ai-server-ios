import SwiftUI
import AVKit
import WebKit

enum RSSDetailSummaryPolicy {
    static let maximumVisibleLength = 220

    static func visibleSummary(summary: String?, title: String, content: String) -> String? {
        guard let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines),
              !summary.isEmpty,
              summary.count <= maximumVisibleLength,
              summary != title,
              summary != content else { return nil }
        return summary
    }
}

struct PostDetailView: View {
    private let onClose: () -> Void
    private let prefersFullOriginal: Bool
    private let loadsStoredDetail: Bool
    private let requiresStoredDetail: Bool
    private let showsXTranslationsOnly: Bool
    private let autoplaysYouTube: Bool
    private let hasInitialNewYorkTimesDetail: Bool
    private let initialNewYorkTimesLink: URL?
    private let initialNewYorkTimesCoverURL: URL?
    private let rssAvatarURL: URL?
    private let videoAspectRatio: CGFloat
    @State private var post: Post
    @State private var player: AVPlayer?
    @State private var showsOriginal = false
    @State private var isDescriptionExpanded = false
    @State private var videoPlaybackFailed = false
    @State private var isVideoReady = false
    @State private var bilibiliPlaybackStartedAt: Date?
    @State private var bilibiliEmbedPhase = BilibiliEmbedPhase.poster
    @State private var wantsBilibiliPlayer = false
    @State private var bilibiliPlaybackRetryTask: Task<Void, Never>?
    @State private var bilibiliPlaybackRetryCount = 0
    @State private var bilibiliSubtitleCues: [VideoSubtitleCue] = []
    @State private var bilibiliSubtitleStatus = "loading"
    @State private var bilibiliSubtitleError: String?
    @State private var bilibiliSummary: BilibiliVideoSummary?
    @State private var bilibiliSummaryModel: String?
    @State private var bilibiliSummaryStatus = "loading"
    @State private var bilibiliSummaryError: String?
    @State private var bilibiliInterpretation: BilibiliVideoInterpretation?
    @State private var bilibiliInterpretationModel: String?
    @State private var bilibiliInterpretationCost: Double?
    @State private var bilibiliInterpretationCached = false
    @State private var bilibiliInterpretationStatus = "idle"
    @State private var bilibiliInterpretationError: String?
    @State private var bilibiliInterpretationProgress = 0
    @State private var bilibiliInterpretationStepLabel: String?
    @State private var bilibiliInterpretationDetail: String?
    @State private var bilibiliInterpretationTask: Task<Void, Never>?
    @State private var newYorkTimesBody: NewYorkTimesBody
    @State private var newYorkTimesLoadAttempt = 0
    @State private var hasFinishedLoadingDetail = false
    @State private var rssOriginalArticleHTML: String?
    @State private var storedRSSArticleBlocks: [RSSArticleBlock]?
    @State private var storedRSSArticleInput: RSSReaderInput?
    @State private var qbitAIArticleBlocks: [RSSArticleBlock]?
    @State private var wikipediaEntitiesByParagraph: [Int: [WikipediaEntity]] = [:]
    @State private var selectedWikipediaEntity: WikipediaSelection?
    @State private var wikipediaArticle: WikipediaArticleLink?
    @State private var isRSSBookmarked: Bool
    @State private var xComments: [XComment] = []
    @State private var isLoadingXComments = false
    @State private var xCommentsError: String?
    @State private var xCommentsAttempt = 0
    @State private var xTranslations: [String: String] = [:]
    @State private var loadingXTranslationIDs: Set<String> = []
    @State private var weiboComments: [WeiboComment] = []
    @State private var weiboCommentCount: Int?
    @State private var isLoadingWeiboComments = false
    @State private var weiboCommentsError: String?
    @State private var selectedXAuthor: XAuthorDestination?
    @State private var selectedXContextPost: XContextDestination?
    private let xImagePreviews: [String: URL]
    @State private var xLiveDetail: XTweetDetailItem?
    @State private var xLiveTranslation: (input: XTranslationInput, text: String)?
    @State private var xQuoteTranslation: (input: XTranslationInput, text: String)?
    @State private var xLiveReplyContext: XReplyContext?
    @State private var isLoadingXReplyContext = false
    @State private var isLoadingXFullText: Bool
    @State private var imageGallerySelection: ImageGallerySelection?
    @State private var xueqiuQuoteLink: XueqiuQuoteLink?
    @State private var xueqiuQuoteLinkUnavailable = false
    @State private var xueqiuOpenFailed = false
    @State private var presentedArticleLink: InAppBrowserDestination?
    @Environment(\.knowledgeReading) private var knowledgeReading

    private struct XContextDestination: Identifiable {
        let post: Post
        var photoPreviews: [String: URL] = [:]

        var id: Int { post.id }
    }

    init(
        post: Post,
        onClose: @escaping () -> Void,
        preloadedNewYorkTimesPost: Post? = nil,
        rssAvatarURL: URL? = nil,
        loadsStoredDetail: Bool = true,
        prefersFullOriginal: Bool = false,
        autoplaysYouTube: Bool = true,
        xImagePreviews: [String: URL] = [:],
        requiresStoredDetail: Bool = false,
        showsXTranslationsOnly: Bool = false
    ) {
        self.onClose = onClose
        self.xImagePreviews = xImagePreviews
        self.prefersFullOriginal = prefersFullOriginal
        self.loadsStoredDetail = loadsStoredDetail
        self.requiresStoredDetail = requiresStoredDetail
        self.showsXTranslationsOnly = showsXTranslationsOnly
        self.autoplaysYouTube = autoplaysYouTube
        self.rssAvatarURL = rssAvatarURL
        let initialPost = preloadedNewYorkTimesPost ?? post
        let video = initialPost.videos?.first
        self.videoAspectRatio = PostImageDimensions(video?.width, video?.height)?.aspectRatio ?? (16.0 / 9.0)
        let hasStoredDetail = post.isNewYorkTimes && (preloadedNewYorkTimesPost != nil || !loadsStoredDetail)
        self.hasInitialNewYorkTimesDetail = hasStoredDetail
        self.initialNewYorkTimesLink = post.isNewYorkTimes ? post.linkURL : nil
        self.initialNewYorkTimesCoverURL = post.isNewYorkTimes ? post.imageURLs.first : nil
        let storedArticle = hasStoredDetail ? NewYorkTimesArticle(storedPost: initialPost) : nil
        _post = State(initialValue: initialPost)
        _newYorkTimesBody = State(initialValue: storedArticle.map(NewYorkTimesBody.ready) ?? .loading)
        _isRSSBookmarked = State(initialValue: RSSBookmarkStore.contains(post.id))
        _isLoadingXFullText = State(initialValue:
            post.sourceName == "X"
                && XPostTextFormatter.shouldWaitForFullText(post.xStoredOriginalContent)
        )
    }

    var body: some View {
        let readerInput = rssReaderInput
        Group {
            if post.isNewYorkTimes { newYorkTimesDetail }
            else if isWeChatArticle { weChatDetail }
            else if post.sourceName == "X" { xDetail }
            else if post.isBilibili { bilibiliDetail }
            else if post.isYouTube { youtubeDetail }
            else if post.sourceName == "知乎" { zhihuDetail }
            else if post.sourceName == "Truth" { truthDetail }
            else if post.isXueqiu { xueqiuDetail }
            else if post.isWeiboRSS { weiboDetail }
            else if post.isRSS { rssDetail }
            else { standardDetail }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if knowledgeReading && post.sourceName != "X" {
                HStack(spacing: 7) {
                    Image(systemName: "doc.text").accessibilityHidden(true)
                    Text(post.sourceName.isEmpty ? "动态详情" : post.sourceName)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KnowledgePagePalette.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(KnowledgePagePalette.surface)
                .overlay(alignment: .bottom) { Divider() }
            }
        }
        .floatingSheetClose(
            post.isNewYorkTimes ? "关闭文章" : post.isBilibili ? "关闭视频详情" : "关闭动态详情",
            isVisible: !post.isYouTube && post.sourceName != "X",
            action: onClose
        )
        .accessibilityAction(.escape) { onClose() }
        .navigationDestination(item: $selectedXAuthor) { author in
            XAuthorPostsView(author: author) { selectedXAuthor = nil }
        }
        .appSheet(item: $selectedXContextPost) { destination in
            NavigationStack {
                PostDetailView(
                    post: destination.post, onClose: { selectedXContextPost = nil },
                    loadsStoredDetail: false, prefersFullOriginal: true,
                    xImagePreviews: destination.photoPreviews, showsXTranslationsOnly: showsXTranslationsOnly
                )
            }
            .readingSheetPresentation()
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(hidesNavigationBar ? .hidden : .visible, for: .navigationBar)
        .navigationBarBackButtonHidden(hidesNavigationBar)
        .toolbar(.hidden, for: .tabBar)
        .appSheet(item: $wikipediaArticle) { article in
            WikipediaReaderView(article: article)
                .wikipediaReaderPresentation()
        }
        .inAppBrowserCover(item: $presentedArticleLink)
        .imageGallery(item: $imageGallerySelection)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if post.sourceName == "知乎" {
                zhihuBottomBar
            } else if post.isWeiboRSS {
                weiboBottomBar
            }
        }
        .toolbar {
            if post.isBilibili {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let link = post.linkURL {
                        ShareLink(item: link) { Image(systemName: "square.and.arrow.up") }
                    }
                    Menu {
                        Button("在 B 站观看") { openOriginal() }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
            }
        }
        .task(id: xCommentsAttempt) {
            if post.sourceName == "X" {
                await loadXComments()
            } else if post.isWeiboRSS {
                await loadWeiboComments()
            }
        }
        .task(id: xDetailTranslationInput) { [input = xDetailTranslationInput] in
            if let input, let text = await loadXDetailTranslation(input) {
                xLiveTranslation = (input, text)
            }
        }
        .task(id: newYorkTimesLoadAttempt) {
            guard post.isNewYorkTimes else { return }
            await loadNewYorkTimesDetail()
        }
        .task {
            guard !post.isNewYorkTimes else { return }
            let client = APIClient(baseURL: ServerConfiguration.currentURL)
            let requestedStoredDetail = await loadStoredDetailIfNeeded(using: client)
            guard !Task.isCancelled else { return }
            async let contextUpdates: Void = refreshServerContextsIfNeeded(using: client, afterStoredLookup: requestedStoredDetail)
            await loadSourceDetail(using: client)
            guard !Task.isCancelled else { return }
            hasFinishedLoadingDetail = true
            if post.isBilibili {
                await loadBilibiliSubtitles()
                guard !Task.isCancelled else { return }
                await loadBilibiliSummary()
            }
            await contextUpdates
        }
        .task(id: readerInput, priority: .userInitiated) {
            guard let readerInput else { return }
            let leadImage = readerInput.originalHTML == nil ? readerInput.post.rssReaderLeadImage : nil
            let articleImage = leadImage.map(MediaURL.articleImage)
            let size = RSSArticleImage.decodingSize(isWeChat: isWeChatArticle)
            async let preparedImage = ImageLoader.load(articleImage, targetSize: size)
            let blocks = await readerInput.parsedBlocks()
            guard !Task.isCancelled else { return }
            storedRSSArticleBlocks = blocks
            storedRSSArticleInput = readerInput
            _ = await preparedImage
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)
            .receive(on: DispatchQueue.main)) { notification in
            guard let failedItem = notification.object as? AVPlayerItem, failedItem === player?.currentItem else { return }
            player = nil
            videoPlaybackFailed = true
            isVideoReady = false
        }
        .onDisappear {
            player?.pause()
            bilibiliPlaybackRetryTask?.cancel()
            bilibiliInterpretationTask?.cancel()
        }
    }

    private var hidesNavigationBar: Bool {
        post.isRSS
            || ["X", "知乎", "Truth", "雪球"].contains(post.sourceName)
            || post.isYouTube
    }

    private enum NewYorkTimesBody {
        case loading
        case ready(NewYorkTimesArticle)
        case unavailable
        case failed

        var article: NewYorkTimesArticle? {
            guard case .ready(let article) = self else { return nil }
            return article
        }
    }

    private var newYorkTimesDetail: some View {
        let cover = newYorkTimesCover(in: newYorkTimesBody.article)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                newYorkTimesHeader
                if let cover {
                    NewYorkTimesArticleImage(
                        photo: cover.photo,
                        height: 245,
                        coverDisplayURL: cover.displayURL,
                        onOpen: openNewYorkTimesPhoto
                    )
                }
                switch newYorkTimesBody {
                case .loading:
                    ProgressView("正在加载完整文章…")
                        .foregroundStyle(.secondary)
                case .ready(let article):
                    newYorkTimesContent(article, cover: cover?.photo)
                case .unavailable:
                    newYorkTimesLoadFailure("暂时没有可在此阅读的正文。")
                case .failed:
                    newYorkTimesLoadFailure("正文加载失败。")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 60)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("nytimes-article")
    }

    private var newYorkTimesHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            LocalTranslatedText(
                original: post.feedOriginalTitle, serverChinese: post.feedChineseTitle,
                field: .title, preservesOriginal: true
            )
            .font(.system(.largeTitle, design: .serif, weight: .bold))
            .lineSpacing(3)
            .accessibilityAddTraits(.isHeader)

            let byline = [
                post.authorName == "RSS" || post.authorName == "纽约时报中文网 国际纵览" ? nil : post.authorName,
                post.formattedTime
            ].compactMap { $0 }.joined(separator: " · ")
            if !byline.isEmpty {
                Text(byline)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if let lead = post.newYorkTimesLead, lead != post.displayTitle {
                LocalTranslatedText(original: lead, detail: true, field: .summary, preservesOriginal: true)
                    .font(.system(.title3, design: .serif))
                    .foregroundStyle(.secondary)
                    .lineSpacing(5)
            }
        }
    }

    private var newYorkTimesOriginalURL: URL? {
        guard let url = post.linkURL ?? initialNewYorkTimesLink,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return url
    }

    private func newYorkTimesLoadFailure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message)
                .foregroundStyle(.secondary)
            Button("重新加载") { newYorkTimesLoadAttempt += 1 }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("nytimes-retry")
        }
    }

    private func newYorkTimesContent(_ article: NewYorkTimesArticle, cover: NewYorkTimesArticlePhoto?) -> some View {
        LazyVStack(alignment: .leading, spacing: 22) {
            ForEach(article.blocks.indices, id: \.self) { index in
                switch article.blocks[index] {
                case .paragraph(let text):
                    newYorkTimesParagraph(text, index: index)
                case .linkedParagraph(let text, let links):
                    newYorkTimesParagraph(text, index: index, links: links)
                case .image(let photo):
                    if cover.map({ photo.matches($0.url) }) != true {
                        NewYorkTimesArticleImage(photo: photo, height: 230, onOpen: openNewYorkTimesPhoto)
                    }
                }
            }
        }
    }

    private func openNewYorkTimesPhoto(_ url: URL, preview: UIImage?) {
        imageGallerySelection = ImageGallerySelection(urls: [url], initialIndex: 0, preview: preview)
    }

    private func newYorkTimesCover(
        in article: NewYorkTimesArticle?
    ) -> (photo: NewYorkTimesArticlePhoto, displayURL: URL)? {
        let storedURL = initialNewYorkTimesCoverURL ?? post.imageURLs.first
        guard let url = article?.cover?.url ?? storedURL else { return nil }
        let inlineCover = article?.blocks.lazy.compactMap { block -> NewYorkTimesArticlePhoto? in
            guard case .image(let photo) = block, photo.matches(url) else { return nil }
            return photo
        }.first
        let cover = NewYorkTimesArticlePhoto(url: url)
        let storedCaption = post.images?.first { image in
            MediaURL.image(image.url).map(cover.matches) == true
        }?.altText
        let storedCredit = post.imageURLs.first.flatMap { cover.matches($0) ? post.meta?.photoCredit : nil }
        let photo = NewYorkTimesArticlePhoto(
            url: article?.cover?.url ?? inlineCover?.url ?? url,
            caption: article?.cover?.caption ?? inlineCover?.caption ?? storedCaption,
            credit: article?.cover?.credit ?? inlineCover?.credit ?? storedCredit
        )
        // The page may use a larger rendition of the same photo. Keep the feed request
        // in the reader, and use the original rendition when the photo is opened.
        let displayURL = storedURL.flatMap { photo.matches($0) ? $0 : nil } ?? photo.url
        return (photo, displayURL)
    }

    private func newYorkTimesParagraph(
        _ text: String, index: Int, links: [NewYorkTimesArticleLink] = []
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if LocalTranslatedText.sourceLanguage(text) != nil {
                LocalTranslatedText(original: text, detail: true, translationOnly: true)
            }
            WikipediaLinkedParagraph(
                text: text,
                entities: wikipediaEntitiesByParagraph[index] ?? [],
                articleLinks: links,
                openArticleLink: openArticleLink
            ) { entity in
                withAnimation(.easeOut(duration: 0.18)) {
                    selectedWikipediaEntity = WikipediaSelection(paragraphIndex: index, entity: entity)
                }
            }
            if let selection = selectedWikipediaEntity, selection.paragraphIndex == index {
                WikipediaEntityCard(entity: selection.entity) {
                    openArticleLink(selection.entity.url)
                } close: {
                    withAnimation(.easeOut(duration: 0.15)) {
                        selectedWikipediaEntity = nil
                    }
                }
            }
        }
    }

    private var standardDetail: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                PostAuthorHeader(post: post)
                if post.displayTitle != post.displayContent {
                    LocalTranslatedText(original: post.feedOriginalTitle, serverChinese: post.feedChineseTitle, detail: true, enabled: post.isRSS, field: .title).font(.title3.bold())
                }
                Text(post.displayContent).font(.system(size: 17, weight: .regular)).lineSpacing(2).textSelection(.enabled)

                ForEach(post.imageURLs, id: \.self) { RemoteImage(url: $0, height: 300, cornerRadius: 8) }
                if let player { VideoPlayer(player: player).frame(height: 240).clipShape(RoundedRectangle(cornerRadius: 8)) }

                Divider()
                PostActionRow(post: post)

                if let link = post.linkURL {
                    HStack(spacing: 10) {
                        Button { openArticleLink(link) } label: { Label("打开原文", systemImage: "safari").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                        ShareLink(item: link) { Image(systemName: "square.and.arrow.up").frame(width: 42, height: 30) }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 60)
            .measureReadingSheetContent(when: hasFinishedLoadingDetail && post.videoURLs.isEmpty)
        }
    }

    private var rssDetail: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(height: 0)
                        .id("rss-detail-top")

                    rssSourceHeader

                    LocalTranslatedText(original: post.feedOriginalTitle, serverChinese: post.feedChineseTitle, detail: true, enabled: post.isRSS, field: .title)
                        .font(.system(size: 24, weight: .bold))
                        .tracking(-0.25)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 18)

                    if let summary = rssDetailSummary {
                        LocalTranslatedText(original: summary, detail: true, field: .summary)
                            .font(.system(size: 16.5))
                            .foregroundStyle(.secondary)
                            .lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 12)
                    }

                    rssMetadata
                        .padding(.top, 16)

                    Divider()
                        .padding(.vertical, 22)

                    if let storedRSSArticleBlocks {
                        ForEach(storedRSSArticleBlocks.indices, id: \.self) { index in
                            rssArticleBlock(storedRSSArticleBlocks[index], isWeChat: false)
                                .padding(.top, index == 0 ? 0 : 24)
                        }
                    } else {
                        rssBodyLoading
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 22)
                .padding(.bottom, 60)
                .measureReadingSheetContent(when: hasFinishedLoadingDetail && hasParsedCurrentArticle)
            }
            .task(id: post.id) {
                await Task.yield()
                proxy.scrollTo("rss-detail-top", anchor: .top)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .sensoryFeedback(.success, trigger: isRSSBookmarked)
    }

    private var isGenericRSSDetail: Bool {
        post.isRSS
            && !post.isNewYorkTimes
            && !isWeChatArticle
            && !post.isBilibili
            && !post.isYouTube
            && !post.isXueqiu
            && !post.isWeiboRSS
    }

    private var rssDetailSummary: String? {
        RSSDetailSummaryPolicy.visibleSummary(
            summary: post.summary,
            title: post.displayTitle,
            content: post.displayContent
        )
    }

    private var isWeChatArticle: Bool {
        guard let source = post.source, source.hasPrefix("rss:"),
              let feedID = Int(source.dropFirst(4)) else { return false }
        return APIClient.weChatFeedIDs.contains(feedID)
    }

    private var weChatDetail: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    LocalTranslatedText(original: post.feedOriginalTitle, serverChinese: post.feedChineseTitle, detail: true, enabled: post.isRSS, field: .title)
                        .font(.system(size: 25, weight: .semibold))
                        .tracking(-0.25)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Text(post.sourceName)
                            .foregroundStyle(Color(red: 0.34, green: 0.48, blue: 0.62))
                        if let time = post.formattedTime { Text(time) }
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
                    .padding(.bottom, 28)

                    if let blocks = qbitAIArticleBlocks ?? storedRSSArticleBlocks {
                        ForEach(blocks.indices, id: \.self) { index in
                            rssArticleBlock(blocks[index], isWeChat: true)
                                .padding(.top, index == 0 ? 0 : 20)
                        }
                    } else {
                        rssBodyLoading
                    }

                }
                .padding(.horizontal, 18)
                .padding(.top, 24)
                .padding(.bottom, 60)
                .measureReadingSheetContent(when: hasFinishedLoadingDetail && (qbitAIArticleBlocks != nil || hasParsedCurrentArticle))
            }
        }
        .background(Color(uiColor: .systemBackground))
    }

    private struct RSSReaderInput: Equatable {
        let post: Post
        let originalHTML: String?

        nonisolated func parsedBlocks() async -> [RSSArticleBlock] {
            guard !Task.isCancelled else { return [] }
            let blocks = post.rssArticleBlocks(overridingContent: originalHTML)
            return post.sourceName == "知乎" ? blocks : RSSReaderParagraphFormatter.format(blocks)
        }
    }

    private var hasParsedCurrentArticle: Bool {
        storedRSSArticleBlocks != nil && storedRSSArticleInput == rssReaderInput
    }

    private var rssReaderInput: RSSReaderInput? {
        if post.sourceName == "知乎", let html = post.zhihuAnswerHTML {
            return RSSReaderInput(post: post, originalHTML: html)
        }
        guard isGenericRSSDetail || isWeChatArticle else { return nil }
        return RSSReaderInput(post: post, originalHTML: rssOriginalArticleHTML)
    }

    private var rssBodyLoading: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("正在加载完整文章…").foregroundStyle(.secondary)
        }
        .font(.system(size: 15))
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 28)
    }

    @ViewBuilder
    private func rssArticleBlock(_ block: RSSArticleBlock, isWeChat: Bool) -> some View {
        switch block {
        case .paragraph(let text, let emojis):
            if emojis.isEmpty {
                LocalTranslatedText(original: text, detail: true, enabled: !isWeChat)
                    .font(.system(size: isWeChat ? 17 : 18))
                    .foregroundStyle(isWeChat ? Color(uiColor: .label).opacity(0.9) : .primary)
                    .lineSpacing(isWeChat ? 8 : 8)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LocalTranslatedText(original: text, detail: true, enabled: !isWeChat, translationOnly: true)
                InlineEmojiText(
                    text: text,
                    emojis: emojis,
                    fontSize: isWeChat ? 17 : 18,
                    lineSpacing: 8
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .image(let url, let dimensions):
            rssReaderImage(url, dimensions: dimensions, isWeChat: isWeChat)
        }
    }

    private func rssReaderImage(_ url: URL, dimensions: PostImageDimensions?, isWeChat: Bool = false) -> some View {
        RSSArticleImage(url: url, dimensions: dimensions, isWeChat: isWeChat) { preview in
            imageGallerySelection = ImageGallerySelection(
                urls: [MediaURL.articleImage(url)], initialIndex: 0, preview: preview
            )
        }
    }

    private var weiboDetail: some View {
        VStack(spacing: 0) {
            weiboNavigationBar

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 11) {
                            AvatarView(url: post.avatarURL, name: post.authorName, size: 46)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) {
                                    Text(post.authorName)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(post.user?.verified == true ? Color(red: 0.94, green: 0.42, blue: 0.08) : .primary)
                                        .lineLimit(1)

                                    if post.user?.verified == true {
                                        Image(systemName: "checkmark.seal.fill")
                                            .font(.system(size: 13))
                                            .foregroundStyle(Color(red: 0.96, green: 0.55, blue: 0.08))
                                            .accessibilityLabel("已认证")
                                    }
                                }

                                HStack(spacing: 6) {
                                    if let time = post.formattedTime {
                                        Text(time)
                                    }
                                    Text("来自微博")
                                }
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 8)

                            Button { openOriginal() } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, height: 34)
                                    .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                            }
                            .accessibilityLabel("更多微博操作")
                        }

                        if !post.weiboDetailContent.isEmpty {
                            InlineEmojiText(
                                text: post.weiboDetailContent,
                                emojis: post.weiboInlineEmojis
                            )
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if let videoURL = post.videoURLs.first {
                            XVideoPlayerView(
                                url: videoURL,
                                thumbnailURL: post.weiboVideoPreviewURL
                            )
                            .id(videoURL)
                            .frame(height: weiboVideoHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        if post.weiboDetailImageURLs.count == 1,
                           let url = post.weiboDetailImageURLs.first {
                            WeiboDetailImage(
                                url: url,
                                index: 0,
                                count: 1,
                                initialAspectRatio: post.weiboImageAspectRatio(for: url)
                            ) { preview in
                                imageGallerySelection = ImageGallerySelection(
                                    urls: post.weiboDetailImageURLs,
                                    initialIndex: 0,
                                    preview: preview
                                )
                            }
                        } else if !post.weiboDetailImageURLs.isEmpty {
                            LazyVGrid(columns: weiboImageColumns, spacing: 4) {
                                ForEach(Array(post.weiboDetailImageURLs.enumerated()), id: \.element) { index, url in
                                    WeiboDetailImage(
                                        url: url,
                                        index: index,
                                        count: post.weiboDetailImageURLs.count,
                                        isCompact: true,
                                        compactHeight: weiboGridImageHeight,
                                        initialAspectRatio: post.weiboImageAspectRatio(for: url)
                                    ) { preview in
                                        imageGallerySelection = ImageGallerySelection(
                                            urls: post.weiboDetailImageURLs,
                                            initialIndex: index,
                                            preview: preview
                                        )
                                    }
                                }
                            }
                        }

                        if post.videoURLs.isEmpty,
                           post.hasWeiboVideoReference,
                           let link = post.linkURL {
                            Button { openArticleLink(link) } label: {
                                HStack(spacing: 11) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 17))
                                        .foregroundStyle(.white)
                                        .frame(width: 38, height: 38)
                                        .background(.black.opacity(0.72), in: Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("微博视频")
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text("点击前往微博观看")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(12)
                                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 16)

                    Divider()
                    weiboEngagementRow
                    if isLoadingWeiboComments || weiboCommentsError != nil || !weiboComments.isEmpty {
                        Rectangle()
                            .fill(Color(uiColor: .secondarySystemBackground))
                            .frame(height: 10)

                        weiboCommentsSection
                    }
                }
                .padding(.bottom, 60)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .sensoryFeedback(.success, trigger: isRSSBookmarked)
    }

    private var weiboVideoHeight: CGFloat {
        let availableWidth = max(UIScreen.main.bounds.width - 32, 240)
        return min(max(availableWidth / max(videoAspectRatio, 0.2), 180), 620)
    }

    private var weiboNavigationBar: some View {
        ZStack {
            HStack(spacing: 12) {
                Color.clear.frame(width: 40)

                Spacer()

                if let link = post.linkURL {
                    ShareLink(item: link) {
                        Image(systemName: "square.and.arrow.up")
                            .frame(width: 34, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("分享")
                }

                Menu {
                    Button {
                        isRSSBookmarked.toggle()
                        RSSBookmarkStore.set(isRSSBookmarked, postID: post.id)
                    } label: {
                        Label(isRSSBookmarked ? "取消收藏" : "收藏", systemImage: isRSSBookmarked ? "bookmark.slash" : "bookmark")
                    }
                    Button { openOriginal() } label: {
                        Label("在微博中打开", systemImage: "safari")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 34, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多")
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 8)
        .frame(height: 48)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var weiboImageColumnCount: Int {
        [2, 4].contains(post.weiboDetailImageURLs.count) ? 2 : 3
    }

    private var weiboImageColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: 4),
            count: weiboImageColumnCount
        )
    }

    private var weiboGridImageHeight: CGFloat {
        let availableWidth = max(UIScreen.main.bounds.width - 32, 240)
        let totalSpacing = CGFloat(weiboImageColumnCount - 1) * 4
        return (availableWidth - totalSpacing) / CGFloat(weiboImageColumnCount)
    }

    private var weiboEngagementRow: some View {
        HStack(spacing: 0) {
            weiboEngagementButton(
                icon: "arrow.2.squarepath",
                title: "转发",
                value: post.meta?.metrics?.retweets
            )
            weiboEngagementButton(
                icon: "bubble.left",
                title: "评论",
                value: post.meta?.metrics?.replies
            )
            weiboEngagementButton(
                icon: "hand.thumbsup",
                title: "赞",
                value: post.meta?.metrics?.likes
            )
        }
        .frame(height: 46)
        .background(Color(uiColor: .systemBackground))
    }

    private func weiboEngagementButton(icon: String, title: String, value: Int?) -> some View {
        Button { openOriginal() } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                Text(value.flatMap { $0 > 0 ? compactCount($0) : nil } ?? title)
                    .font(.system(size: 13.5))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(value.flatMap { $0 > 0 ? "\(title) \(compactCount($0))" : nil } ?? title)
    }

    private var weiboCommentsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("评论")
                    .font(.system(size: 16, weight: .semibold))
                if let replies = weiboCommentCount ?? post.meta?.metrics?.replies, replies > 0 {
                    Text(compactCount(replies))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !weiboComments.isEmpty {
                    Text("按热度")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 48)

            Divider()
            weiboCommentContent
        }
        .background(Color(uiColor: .systemBackground))
    }

    @ViewBuilder
    private var weiboCommentContent: some View {
        if isLoadingWeiboComments && weiboComments.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text("正在加载评论…")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
        } else if let weiboCommentsError, weiboComments.isEmpty {
            VStack(spacing: 10) {
                Text("评论加载失败")
                    .font(.subheadline.weight(.semibold))
                Text(weiboCommentsError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                HStack(spacing: 12) {
                    Button("重试") { Task { await loadWeiboComments() } }
                        .buttonStyle(.bordered)
                    if post.linkURL != nil {
                        Button("打开微博") { openOriginal() }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 28)
        } else {
            ForEach(weiboComments) { comment in
                WeiboCommentRow(comment: comment)
                Divider().padding(.leading, 62)
            }
        }
    }

    private var weiboBottomBar: some View {
        HStack(spacing: 16) {
            Button { openOriginal() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "pencil")
                    Text("写评论...")
                    Spacer(minLength: 0)
                }
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }
            .buttonStyle(.plain)

            Button { openOriginal() } label: {
                Image(systemName: "arrow.2.squarepath")
            }
            .accessibilityLabel("转发")
            Button { openOriginal() } label: {
                Image(systemName: "bubble.left")
            }
            .accessibilityLabel("评论")
            Button { openOriginal() } label: {
                Image(systemName: "hand.thumbsup")
            }
            .accessibilityLabel("赞")
        }
        .font(.system(size: 18))
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var rssSourceHeader: some View {
        HStack(spacing: 10) {
            AvatarView(
                url: rssAvatarURL ?? post.rssCardAvatarURL,
                name: post.rssCardSourceName,
                size: 36
            )
            Text(post.rssCardSourceName)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
        }
    }

    private var rssMetadata: some View {
        HStack(spacing: 8) {
            if post.authorName != "RSS", post.authorName != post.rssCardSourceName {
                Label(post.authorName, systemImage: "person")
                    .lineLimit(1)
            }
            if let time = post.formattedTime {
                Label(time, systemImage: "clock")
                    .lineLimit(1)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
    }

    private var xueqiuDetail: some View {
        let presentation = post.xueqiuPresentation
        let hasQuote = presentation.quoteBody != nil || !presentation.quoteImageURLs.isEmpty
        let parentURL = hasQuote ? post.linkURL.flatMap(XueqiuQuoteLink.postURL) : nil
        return VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    xueqiuDetailAuthor

                    if let emoji = presentation.standaloneInlineEmoji {
                        InlineEmojiImage(emoji: emoji)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if presentation.bodyInlineEmojis.isEmpty {
                        xueqiuRichText(presentation.bodyContent, links: presentation.bodyLinks)
                            .font(.system(size: 20))
                            .lineSpacing(10)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        InlineEmojiText(
                            text: presentation.bodyContent,
                            emojis: presentation.bodyInlineEmojis,
                            fontSize: 20,
                            lineSpacing: 10
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !presentation.bodyImageURLs.isEmpty {
                        PostMediaGrid(
                            post: post,
                            imageURLs: presentation.bodyImageURLs,
                            singleImageMaxHeight: 620,
                            availableWidth: UIScreen.main.bounds.width - 32,
                            cornerRadius: 8,
                            displaysVideoPlayer: false
                        )
                    }

                    if hasQuote {
                        xueqiuQuoteCard(presentation, parentURL: parentURL)
                    }

                    if !post.videoURLs.isEmpty || !presentation.unplacedImageURLs.isEmpty {
                        xueqiuMedia
                    }

                    Text("风险提示：用户发表的所有文章仅代表个人观点，与雪球的立场无关。投资决策需建立在独立思考之上。")
                        .font(.system(size: 14.5))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .lineSpacing(5)

                    Color.clear.frame(height: 8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 60)
            }
            .accessibilityIdentifier("xueqiu-post-detail-\(post.id)")
        }
        .background(Color(uiColor: .systemBackground))
        .environment(\.openURL, OpenURLAction { url in
            openArticleLink(url)
            return .handled
        })
        .task(id: parentURL) {
            guard let parentURL else { return }
            quoteLink(for: parentURL).prepare()
        }
        .alert("缺少雪球帖子链接", isPresented: $xueqiuQuoteLinkUnavailable) {
            Button("知道了", role: .cancel) {}
        }
        .alert("无法打开雪球 App", isPresented: $xueqiuOpenFailed) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("请确认已安装雪球 App。")
        }
    }

    private func quoteLink(for parentURL: URL) -> XueqiuQuoteLink {
        if let xueqiuQuoteLink, xueqiuQuoteLink.parentURL == parentURL { return xueqiuQuoteLink }
        let quote = XueqiuQuoteLink(parentURL: parentURL)
        xueqiuQuoteLink = quote
        return quote
    }

    private func xueqiuQuoteCard(_ presentation: XueqiuPresentation, parentURL: URL?) -> some View {
        Button {
            guard let parentURL else {
                xueqiuQuoteLinkUnavailable = true
                return
            }
            let quote = quoteLink(for: parentURL)
            presentedArticleLink = InAppBrowserDestination(url: parentURL, xueqiuQuote: quote)
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    (Text(presentation.quoteAuthor.map { "@\($0)： " } ?? "")
                        .foregroundStyle(Color.blue) + xueqiuRichText(presentation.quoteBody ?? ""))
                        .font(.system(size: 16.5))
                        .lineSpacing(7)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }

                if !presentation.quoteImageURLs.isEmpty {
                    PostMediaGrid(
                        post: post,
                        imageURLs: presentation.quoteImageURLs,
                        singleImageMaxHeight: 520,
                        availableWidth: UIScreen.main.bounds.width - 60,
                        cornerRadius: 7,
                        displaysVideoPlayer: false
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityHint("在焦点内打开雪球原帖")
        .accessibilityIdentifier("xueqiu-quoted-post-card")
    }

    private var xueqiuDetailAuthor: some View {
        HStack(spacing: 11) {
            ZStack(alignment: .bottomTrailing) {
                AvatarView(url: post.avatarURL, name: post.authorName, size: 46)
                Text("V")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 19, height: 19)
                    .background(Color.orange, in: Circle())
                    .overlay { Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(post.authorName)
                    .font(.system(size: 18, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(xueqiuDetailMetadata)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let link = post.linkURL, link.scheme == "https", link.host()?.lowercased() == "xueqiu.com" {
                Button {
                    Task {
                        let opened = await UIApplication.shared.open(link, options: [.universalLinksOnly: true])
                        xueqiuOpenFailed = !opened
                    }
                } label: {
                    Image("XueqiuMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在雪球 App 中打开原帖")
                .accessibilityIdentifier("xueqiu-open-original-app")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var xueqiuDetailMetadata: String {
        let time = post.articlePostAt.flatMap { raw -> String? in
            guard let date = ISO8601DateFormatter().date(from: raw) else { return nil }
            return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
        } ?? post.formattedTime ?? ""
        return time.isEmpty ? "来自雪球" : "修改于 \(time) · 来自雪球"
    }

    private static let xueqiuMentionPattern = try? NSRegularExpression(pattern: #"@[^\s:：，,。/]+|\$[^$\n]{2,40}\$"#)

    private func xueqiuRichText(_ value: String, links: [XueqiuTextLink] = []) -> Text {
        let nsValue = value as NSString
        let matches = Self.xueqiuMentionPattern?
            .matches(in: value, range: NSRange(location: 0, length: nsValue.length)) ?? []
        var attributed = AttributedString(value)
        for match in matches {
            guard let stringRange = Range(match.range, in: value),
                  let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(stringRange.upperBound, within: attributed) else { continue }
            let token = nsValue.substring(with: match.range)
            attributed[lower..<upper].foregroundColor = token.hasPrefix("$")
                ? Color(red: 0.95, green: 0.28, blue: 0.10)
                : Color.blue
        }

        var searchLocation = 0
        for link in links where !link.label.isEmpty {
            let searchRange = NSRange(location: searchLocation, length: nsValue.length - searchLocation)
            let range = nsValue.range(of: link.label, options: [], range: searchRange)
            guard range.location != NSNotFound,
                  let stringRange = Range(range, in: value),
                  let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(stringRange.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].foregroundColor = .blue
            attributed[lower..<upper].underlineStyle = .single
            attributed[lower..<upper].link = link.url
            searchLocation = range.location + range.length
        }
        return Text(attributed)
    }

    private var youtubeDetail: some View {
        YouTubeVideoDetailView(
            video: YouTubeVideoDetailModel(
                id: "post-\(post.id)",
                videoID: post.youtubeVideoID ?? "",
                title: post.displayTitle,
                channelName: post.authorName,
                publishedLabel: post.formattedTime,
                durationLabel: nil,
                description: youtubeDescription,
                coverURL: post.youtubeCoverURL,
                avatarURL: post.avatarURL,
                originalURL: post.linkURL
            ),
            startsAutomatically: autoplaysYouTube,
            translatesRSSLocally: true,
            onClose: onClose
        )
    }

    private var youtubeDescription: String? {
        let value = post.displayContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != post.displayTitle else { return nil }
        return value
    }

    private var truthDetail: some View {
        VStack(spacing: 0) {
            truthDetailAuthor
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TruthLocalTranslationView(post: post, showsOriginalText: true)
                        .font(.body)
                        .lineSpacing(6)
                        .textSelection(.enabled)

                    if let openOriginal = truthOriginalAction {
                        Button(action: openOriginal) {
                            Label("打开原文网站", systemImage: "arrow.up.right")
                        }
                        .font(.callout.weight(.medium))
                    }

                    if let time = post.articlePublicationDate.map({
                        $0.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_CN")))
                    }) ?? post.formattedTime {
                        Text(time)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color(uiColor: .systemBackground))
    }

    private var truthOriginalAction: (() -> Void)? {
        guard let link = post.truthPostURL else { return nil }
        return { presentedArticleLink = InAppBrowserDestination(url: link, embeddedWebsiteSource: .truth) }
    }

    private var truthDetailAuthor: some View {
        HStack(spacing: 10) {
            Image("TruthMark")
                .resizable()
                .scaledToFill()
                .frame(width: 40, height: 40)
                .clipShape(Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("特朗普")
                    .font(.headline)
                if let handle = post.authorHandle {
                    Text(handle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var zhihuDetail: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(post.zhihuQuestionTitle)
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.35)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)

                if !post.hasFullZhihuAnswer {
                    Text(post.zhihuEditorialDeck)
                        .font(.system(size: 15.5))
                        .foregroundStyle(.secondary)
                        .lineSpacing(7)
                        .padding(.top, 14)
                }

                HStack(spacing: 10) {
                    AvatarView(url: post.zhihuAnswerAvatarURL, name: post.zhihuAnswerAuthorName, size: 38)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(post.zhihuAnswerAuthorName)
                                .font(.system(size: 15, weight: .semibold))
                            if let headline = post.zhihuAnswerAuthorHeadline {
                                Text("· \(headline)")
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .font(.system(size: 13))
                        Text(zhihuReadingMetadata)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    zhihuAuthorActions
                }
                .padding(.top, 18)

                Divider().padding(.top, 18)

                Text("赞同 \(post.zhihuAnswerVoteupCount) · \(post.zhihuAnswerCommentCount) 评论")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 13)

                zhihuArticleBody
            }
            .padding(.horizontal, 18)
            .padding(.top, 2)
            .padding(.bottom, 60)
            .measureReadingSheetContent(
                when: hasFinishedLoadingDetail && post.hasFullZhihuAnswer
                    && (post.zhihuAnswerHTML == nil || hasParsedCurrentArticle),
                additionalHeight: 52
            )
        }
    }

    private var zhihuAuthorActions: some View {
        HStack(spacing: 8) {
            if let link = post.linkURL {
                ShareLink(item: link) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 19))
                        .frame(width: 40, height: 44)
                }
                .foregroundStyle(.primary)
                .accessibilityLabel("分享回答")
            }

            Menu {
                Button("在知乎查看原回答") { openOriginal() }
                if let link = post.linkURL {
                    ShareLink(item: link) { Label("分享回答", systemImage: "square.and.arrow.up") }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 36, height: 44, alignment: .trailing)
            }
            .foregroundStyle(.primary)
            .accessibilityLabel("更多")
        }
        .frame(height: 44)
    }

    private var zhihuReadingMetadata: String {
        let updated = post.meta?.zhihuAnswerUpdatedAt.flatMap {
            try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0)
        } ?? post.meta?.zhihuAnswerUpdatedAt.flatMap {
            try? Date.ISO8601FormatStyle().parse($0)
        }
        return [updated?.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))), "\(post.zhihuReadingMinutes) 分钟阅读"]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var zhihuArticleBody: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            if let blocks = storedRSSArticleBlocks {
                ForEach(blocks.indices, id: \.self) { index in
                    switch blocks[index] {
                    case .paragraph(let text, _):
                        Text(text).font(.system(size: 16)).lineSpacing(7).textSelection(.enabled)
                    case .image(let url, let dimensions):
                        rssReaderImage(url, dimensions: dimensions)
                    }
                }
            } else {
                ForEach(Array(post.zhihuArticleParagraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph).font(.system(size: 16)).lineSpacing(7).textSelection(.enabled)
                }
            }
        }
    }

    private var zhihuBottomBar: some View {
        HStack(spacing: 0) {
            Label("赞同 \(post.zhihuAnswerVoteupCount)", systemImage: "hand.thumbsup")
                .foregroundStyle(.blue)
                .frame(maxWidth: .infinity)
            Divider().frame(height: 24)
            Label("\(post.zhihuAnswerCommentCount)", systemImage: "bubble")
                .accessibilityLabel("评论 \(post.zhihuAnswerCommentCount) 条")
                .frame(maxWidth: .infinity)
            Divider().frame(height: 24)
            Button { openOriginal() } label: {
                Label("原文", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(post.linkURL == nil)
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .frame(height: 52)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private var bilibiliDetail: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                bilibiliMedia

                VStack(alignment: .leading, spacing: 15) {
                    Text(post.bilibiliTitle)
                        .font(.system(size: 22, weight: .bold))
                        .lineSpacing(5)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)

                    bilibiliMetadata

                    Divider()

                    HStack(spacing: 11) {
                        AvatarView(url: post.avatarURL, name: post.authorName, size: 48)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(post.authorName)
                                .font(.system(size: 17, weight: .semibold))
                                .lineLimit(1)
                            Text(post.user?.userDesc?.nonEmpty ?? "B 站内容创作者")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if post.linkURL != nil {
                            Button("在 B 站观看") { openOriginal() }
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.pink)
                                .buttonStyle(.bordered)
                                .tint(.pink)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text(post.displayContent)
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .lineSpacing(5)
                            .lineLimit(isDescriptionExpanded ? nil : 3)
                            .textSelection(.enabled)

                        if post.displayContent.count > 90 {
                            Button(isDescriptionExpanded ? "收起" : "展开") {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    isDescriptionExpanded.toggle()
                                }
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.pink)
                            .buttonStyle(.plain)
                        }
                    }

                    Divider()

                    bilibiliAISummary

                    Divider()

                    bilibiliVideoInterpretation

                    Divider()

                    bilibiliSubtitles

                }
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 60)
            }
        }
    }

    @ViewBuilder private var bilibiliVideoInterpretation: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "eye.fill").foregroundStyle(.blue)
                Text("视频解读").font(.system(size: 19, weight: .bold))
                Spacer()
                if let bilibiliInterpretationModel {
                    Text(bilibiliInterpretationModel).font(.caption).foregroundStyle(.secondary)
                }
            }

            if bilibiliInterpretationStatus == "idle" {
                Text("由 GLM-4.6V 直接观看画面，补充字幕总结看不到的图表、动作、剪辑和时间线信息。")
                    .font(.system(size: 15)).foregroundStyle(.secondary).lineSpacing(3)
                Text("按官方标准价约 2 元/百万 Token；实际费用随视频时长变化，生成后显示本次估算。同一视频 30 天内读取缓存不重复收费。")
                    .font(.caption).foregroundStyle(.secondary)
                Button { startBilibiliInterpretation() } label: {
                    Label("开始视频解读", systemImage: "play.rectangle.on.rectangle")
                }
                .buttonStyle(.borderedProminent).tint(.blue)
            } else if bilibiliInterpretationStatus == "loading" {
                ProgressView(value: Double(bilibiliInterpretationProgress), total: 100) {
                    Text(bilibiliInterpretationStepLabel ?? "服务器正在处理视频…")
                } currentValueLabel: {
                    Text("\(bilibiliInterpretationProgress)%")
                }
                Text(bilibiliInterpretationDetail ?? "任务已交给服务器，退出当前页面后仍会继续。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let bilibiliInterpretationError {
                ContentUnavailableView("视频解读暂不可用", systemImage: "eye.slash", description: Text(bilibiliInterpretationError))
                Button("重试") { startBilibiliInterpretation() }.buttonStyle(.bordered).tint(.blue)
            } else if let interpretation = bilibiliInterpretation {
                VStack(alignment: .leading, spacing: 16) {
                    Text(interpretation.overview).font(.system(size: 16)).lineSpacing(5).textSelection(.enabled)
                    interpretationBulletSection("画面发现", items: interpretation.visualFindings, color: .blue)
                    if !interpretation.timeline.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("事件时间线").font(.headline)
                            ForEach(Array(interpretation.timeline.enumerated()), id: \.offset) { _, event in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(event.time).font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.blue).frame(width: 48, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(event.title).font(.subheadline.weight(.semibold))
                                        Text(event.detail).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    interpretationBulletSection("表达与创作观察", items: interpretation.creatorNotes, color: .indigo)
                    if let bilibiliInterpretationCost {
                        HStack(spacing: 10) {
                            Image(systemName: bilibiliInterpretationCached ? "bolt.horizontal.circle.fill" : "yensign.circle.fill")
                                .font(.title3)
                                .foregroundStyle(bilibiliInterpretationCached ? .green : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bilibiliInterpretationCached ? "缓存结果，本次未新增费用" : "本次视频解读费用")
                                    .font(.subheadline.weight(.semibold))
                                Text(String(format: "模型处理成本约 ¥%.3f", bilibiliInterpretationCost))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(
                            (bilibiliInterpretationCached ? Color.green : Color.orange).opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                    }
                }
                .padding(14).background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    @ViewBuilder private func interpretationBulletSection(_ title: String, items: [String], color: Color) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(color).frame(width: 6, height: 6).padding(.top, 7)
                        Text(item).font(.subheadline).lineSpacing(3)
                    }
                }
            }
        }
    }

    @ViewBuilder private var bilibiliAISummary: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.purple)
                Text("AI 总结")
                    .font(.system(size: 19, weight: .bold))
                Spacer()
                if let bilibiliSummaryModel {
                    Text(bilibiliSummaryModel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if bilibiliSummaryStatus == "loading" {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView("Qwen 正在总结视频内容…")
                    Text("首次生成可能需要几十秒，之后会直接读取缓存。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if bilibiliSummaryStatus == "no_subtitles" {
                ContentUnavailableView(
                    "该视频暂不支持字幕总结",
                    systemImage: "captions.bubble",
                    description: Text("视频没有可用的中文字幕，暂时无法生成总结。")
                )
            } else if let bilibiliSummaryError {
                VStack(alignment: .leading, spacing: 10) {
                    ContentUnavailableView(
                        "AI 总结暂不可用",
                        systemImage: "sparkles",
                        description: Text(bilibiliSummaryError)
                    )
                    Button("重新生成") { Task { await loadBilibiliSummary() } }
                        .buttonStyle(.bordered)
                        .tint(.purple)
                }
            } else if let bilibiliSummary {
                VStack(alignment: .leading, spacing: 14) {
                    Text(bilibiliSummary.overview)
                        .font(.system(size: 16))
                        .lineSpacing(5)
                        .textSelection(.enabled)

                    if !bilibiliSummary.keyPoints.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(bilibiliSummary.keyPoints.enumerated()), id: \.offset) { index, point in
                                HStack(alignment: .top, spacing: 10) {
                                    Text("\(index + 1)")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 22, height: 22)
                                        .background(Color.purple, in: Circle())
                                    Text(point)
                                        .font(.system(size: 15))
                                        .lineSpacing(3)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
                .padding(14)
                .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    @ViewBuilder private var bilibiliSubtitles: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "captions.bubble.fill")
                    .foregroundStyle(.pink)
                Text("中文字幕")
                    .font(.system(size: 19, weight: .bold))
            }

            if bilibiliSubtitleStatus == "loading" {
                ProgressView("正在解析字幕…")
            } else if let bilibiliSubtitleError {
                ContentUnavailableView(
                    "字幕载入失败",
                    systemImage: "captions.bubble",
                    description: Text(bilibiliSubtitleError)
                )
            } else if bilibiliSubtitleCues.isEmpty {
                ContentUnavailableView("该视频暂无可用字幕", systemImage: "captions.bubble")
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(bilibiliSubtitleCues) { cue in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(bilibiliSubtitleTimeLabel(cue.startMS))
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 48, alignment: .leading)
                            Text(cue.text)
                                .font(.system(size: 16))
                                .lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 10)
                        if cue.id != bilibiliSubtitleCues.last?.id { Divider() }
                    }
                }
            }
        }
    }

    private enum BilibiliEmbedPhase { case poster, loading, ready, failed }

    @ViewBuilder private var bilibiliMedia: some View {
        if bilibiliBVID != nil || post.previewURL != nil {
            let showsPlayer = wantsBilibiliPlayer && bilibiliEmbedPhase == .ready
            ZStack {
                if let bvid = bilibiliBVID, bilibiliEmbedPhase == .loading || bilibiliEmbedPhase == .ready {
                    BilibiliEmbeddedPlayer(bvid: bvid, allowsPlayback: wantsBilibiliPlayer) { ready in
                        guard bilibiliEmbedPhase == .loading else { return }
                        bilibiliEmbedPhase = ready ? .ready : .failed
                    }
                    .allowsHitTesting(showsPlayer)
                    .accessibilityHidden(!showsPlayer)
                }

                if !showsPlayer {
                    Color(uiColor: .secondarySystemBackground)
                    if let image = post.previewURL {
                        RemoteImage(url: image, height: 230, cornerRadius: 0)
                    }
                    if wantsBilibiliPlayer, bilibiliEmbedPhase == .loading {
                        Label("正在加载播放器", systemImage: "hourglass")
                            .padding(10)
                            .background(.regularMaterial, in: Capsule())
                    } else if wantsBilibiliPlayer, bilibiliEmbedPhase == .failed {
                        HStack {
                            Button("重试") { bilibiliEmbedPhase = .loading }
                            if post.linkURL != nil {
                                Button("在 B 站打开") { openOriginal() }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    } else if bilibiliBVID != nil || post.linkURL != nil {
                        Button {
                            if bilibiliBVID != nil {
                                wantsBilibiliPlayer = true
                                if bilibiliEmbedPhase == .poster || bilibiliEmbedPhase == .failed {
                                    bilibiliEmbedPhase = .loading
                                }
                            } else {
                                openOriginal()
                            }
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 27, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 64, height: 64)
                                .background(.black.opacity(0.58), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("播放 B 站视频")
                    }
                }
            }
            .frame(height: 230)
            .background(Color(uiColor: .secondarySystemBackground))
            .task {
                await Task.yield()
                guard !Task.isCancelled, bilibiliBVID != nil, bilibiliEmbedPhase == .poster else { return }
                bilibiliEmbedPhase = .loading
            }
            .task(id: bilibiliEmbedPhase) {
                guard bilibiliEmbedPhase == .loading else { return }
                do {
                    try await Task.sleep(for: .seconds(24))
                    bilibiliEmbedPhase = .failed
                } catch {}
            }
        }
    }

    private var bilibiliBVID: String? {
        let urls = ([post.linkURL] + post.videoURLs.map(Optional.some)).compactMap { $0 }
        let expression = try? NSRegularExpression(pattern: "BV[0-9A-Za-z]{10}", options: [.caseInsensitive])
        for url in urls {
            let value = url.absoluteString
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            if let match = expression?.firstMatch(in: value, range: range),
               let swiftRange = Range(match.range, in: value) {
                return String(value[swiftRange])
            }
        }
        return nil
    }

    private func loadBilibiliSubtitles() async {
        guard let bilibiliBVID else {
            bilibiliSubtitleStatus = "unavailable"
            return
        }
        bilibiliSubtitleStatus = "loading"
        bilibiliSubtitleError = nil
        do {
            let payload = try await APIClient(baseURL: ServerConfiguration.currentURL)
                .fetchBilibiliSubtitles(bvid: bilibiliBVID)
            guard !Task.isCancelled else { return }
            bilibiliSubtitleCues = payload.cues
            bilibiliSubtitleStatus = payload.status
        } catch is CancellationError {
            return
        } catch {
            bilibiliSubtitleStatus = "failed"
            bilibiliSubtitleError = NetworkErrorPresentation.message(for: error)
        }
    }

    private func loadBilibiliSummary() async {
        guard let bilibiliBVID else {
            bilibiliSummaryStatus = "unavailable"
            return
        }
        bilibiliSummaryStatus = "loading"
        bilibiliSummaryError = nil
        do {
            let payload = try await APIClient(baseURL: ServerConfiguration.currentURL)
                .fetchBilibiliSummary(bvid: bilibiliBVID, title: post.bilibiliTitle)
            guard !Task.isCancelled else { return }
            bilibiliSummary = payload.summary
            bilibiliSummaryModel = payload.model
            bilibiliSummaryStatus = payload.status
        } catch is CancellationError {
            return
        } catch APIError.httpStatus(422) {
            bilibiliSummaryStatus = "no_subtitles"
        } catch {
            bilibiliSummaryStatus = "failed"
            bilibiliSummaryError = NetworkErrorPresentation.message(for: error)
        }
    }

    private func startBilibiliInterpretation() {
        bilibiliInterpretationTask?.cancel()
        bilibiliInterpretationTask = Task { await loadBilibiliInterpretation() }
    }

    private func loadBilibiliInterpretation() async {
        guard let bilibiliBVID else { return }
        bilibiliInterpretationStatus = "loading"
        bilibiliInterpretationError = nil
        do {
            let client = APIClient(baseURL: ServerConfiguration.currentURL)
            var payload = try await client.interpretBilibiliVideo(bvid: bilibiliBVID, title: post.bilibiliTitle)
            while !Task.isCancelled {
                bilibiliInterpretationProgress = payload.progress ?? (payload.status == "ready" ? 100 : 2)
                bilibiliInterpretationStepLabel = payload.stepLabel
                bilibiliInterpretationDetail = payload.detail
                if payload.status == "ready", let interpretation = payload.interpretation {
                    bilibiliInterpretation = interpretation
                    bilibiliInterpretationModel = payload.model
                    bilibiliInterpretationCost = payload.estimatedCostCNY
                    bilibiliInterpretationCached = payload.cached
                    bilibiliInterpretationStatus = "ready"
                    return
                }
                if payload.status == "failed" {
                    bilibiliInterpretationStatus = "failed"
                    bilibiliInterpretationError = payload.error ?? payload.detail ?? "服务器处理失败"
                    return
                }
                try await Task.sleep(for: .seconds(3))
                payload = try await client.fetchBilibiliInterpretationStatus(bvid: bilibiliBVID, title: post.bilibiliTitle)
            }
        } catch is CancellationError {
            return
        } catch {
            bilibiliInterpretationStatus = "failed"
            bilibiliInterpretationError = NetworkErrorPresentation.message(for: error)
        }
    }

    private func bilibiliSubtitleTimeLabel(_ milliseconds: Int64) -> String {
        let totalSeconds = max(0, milliseconds / 1_000)
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }

    private var bilibiliMetadata: some View {
        HStack(spacing: 12) {
            if let views = post.meta?.metrics?.views {
                Label(compactCount(views), systemImage: "play")
            }
            if let replies = post.meta?.metrics?.replies {
                Label(compactCount(replies), systemImage: "text.bubble")
            }
            if let time = post.formattedTime {
                Text(time).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
    }

    private func refreshServerContextsIfNeeded(using client: APIClient, afterStoredLookup: Bool) async {
        guard post.sourceName == "X", !post.isSynthetic, post.needsXServerContextRefresh else { return }
        var delay = 5
        if afterStoredLookup {
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            delay *= 2
        }
        while post.needsXServerContextRefresh && !Task.isCancelled {
            do {
                let fresh = try await client.fetchPost(id: post.id)
                try Task.checkCancellation()
                post = post.mergingXServerContexts(from: fresh)
            } catch is CancellationError {
                return
            } catch {
                // Keep reading available content; retry persisted translations while visible.
            }
            guard post.needsXServerContextRefresh else { return }
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            delay = min(delay * 2, 30)
        }
    }

    private var xDetail: some View {
        let quote = xDetailQuote
        let media = xDetailMedia(quote: quote)
        let hasMainMedia = media.videoURL != nil || !media.imageURLs.isEmpty
        return VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: knowledgeReading ? 10 : 0) {
                    if knowledgeReading {
                        KnowledgeSectionHeading("动态详情", detail: "X")
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        xAuthorHeader
                        VStack(alignment: .leading, spacing: 16) {
                            if showsXTranslationsOnly {
                                xTranslatedReaderBody
                                    .font(knowledgeReading ? .body : .system(size: 17, weight: .regular))
                                    .lineSpacing(knowledgeReading ? 6 : 3)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ForEach(Array(xDisplayedDetailParagraphs.enumerated()), id: \.offset) { _, paragraph in
                                    Text(xStyledParagraph(paragraph))
                                        .font(knowledgeReading ? .body : .system(size: 17, weight: .regular))
                                        .lineSpacing(knowledgeReading ? 6 : 3)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            if isLoadingXFullText {
                                ProgressView("正在加载完整帖子")
                                    .font(.footnote)
                                    .controlSize(.small)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.top, 20)

                        if !showsOriginal, let input = xDetailTranslationInput {
                            XDeviceTranslation(
                                tweetID: input.tweetID, original: input.original, sourceLanguage: input.sourceLanguage,
                                replyContext: input.replyContext, showsControls: true
                            ) { text in
                                xLiveTranslation = (input, text)
                            }
                        }

                        if let reply = xResolvedReplyContext,
                           let replyText = reply.displayText {
                            let destination = xReplyDestination(reply)
                            XReplyContextCard(
                                reply: reply, text: replyText, isDetail: true,
                                showsTranslationOnly: showsXTranslationsOnly
                            )
                                .padding(.top, 14)
                                .modifier(XContextInteraction(destination: destination, label: Text("打开被回复的原帖")) {
                                    selectedXContextPost = $0
                                })
                        } else if isLoadingXReplyContext {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在加载被回复内容…")
                            }
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, 14)
                        } else if let replyHandle = xReplyHandle {
                            Label("回复 \(replyHandle)", systemImage: "arrowshape.turn.up.left")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.top, 14)
                        }

                        if let quote {
                            let input = xQuoteTranslationInput(for: quote)
                            let destination = xQuoteDestination(quote, displayedMedia: media.quotedMedia)
                            XFeedQuotedPostCard(
                                quote: quote,
                                media: media.quotedMedia,
                                availableWidth: UIScreen.main.bounds.width - 20,
                                enablesTextSelection: true,
                                isDetail: true,
                                showsTranslationOnly: showsXTranslationsOnly,
                                onOpen: destination.map { destination in { selectedXContextPost = destination } }
                            )
                                .padding(.top, 16)
                                .accessibilityIdentifier("x-quoted-post")
                                .task(id: input) {
                                    if let input, let text = await loadXDetailTranslation(input) {
                                        xQuoteTranslation = (input, text)
                                    }
                                }
                            if let input {
                                XDeviceTranslation(tweetID: input.tweetID, original: input.original, showsControls: true) { text in
                                    xQuoteTranslation = (input, text)
                                }
                            }
                        }

                        if let link = post.externalURL,
                           XPostTextFormatter.shouldShowExternalURL(link) {
                            Button { openArticleLink(link) } label: {
                                Text("阅读更多：\(link.host() ?? link.absoluteString)")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.blue)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 16)
                        }

                        if let credit = post.photoCredit {
                            Text(credit.hasPrefix("📷") ? credit : "📷：\(credit)")
                                .font(.system(size: 15, weight: .medium))
                                .padding(.top, 16)
                        }

                        if hasMainMedia {
                            xDetailMediaView(media)
                                .padding(.top, 16)
                        }

                        HStack(spacing: 4) {
                            Text(xTimestamp)
                            if let views = xMetrics?.views, views > 0 {
                                Text("·")
                                Text("\(compactCount(views)) 次查看").fontWeight(.semibold).foregroundStyle(.primary)
                            }
                        }
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .padding(.top, 18)
                    }
                    .padding(.horizontal, knowledgeReading ? 14 : 10)
                    .padding(.top, 14)
                    .padding(.bottom, 12)
                    .background(knowledgeReading ? KnowledgePagePalette.surface : .clear, in: .rect(cornerRadius: 15))

                    if !knowledgeReading { Divider() }
                    FeedEngagementRow(
                        post: xLiveDetail.map { post.replacingXLiveDetail(with: $0) } ?? post,
                        showsOnlyLikeAndBookmark: true,
                        showsDetailActions: true
                    )
                        .padding(.horizontal, 15)
                        .frame(height: 44)
                        .background(knowledgeReading ? KnowledgePagePalette.surface : .clear, in: .rect(cornerRadius: 12))
                    if isLoadingXComments || xCommentsError != nil || !xComments.isEmpty {
                        if !knowledgeReading { Divider() }
                        KnowledgeSectionHeading("回复")
                            .padding(.horizontal, 12)
                            .padding(.top, 12)
                            .padding(.bottom, 6)

                        xCommentsSection
                            .background(knowledgeReading ? KnowledgePagePalette.surface : .clear, in: .rect(cornerRadius: 15))
                    }
                }
                .frame(maxWidth: knowledgeReading ? 650 : .infinity)
                .padding(.horizontal, knowledgeReading ? 16 : 0)
                .padding(.top, knowledgeReading ? 15 : 0)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 76)
                .measureReadingSheetContent(
                    when: hasFinishedLoadingDetail && !isLoadingXFullText && !isLoadingXComments && !hasMainMedia
                )
            }
            // Keep scrolled content inside the viewport, below the status bar.
            .clipped()
        }
        .background(knowledgeReading ? KnowledgePagePalette.canvas : Color(uiColor: .systemBackground))
        .overlay(alignment: .bottomTrailing) {
            DetailSheetControls(closeLabel: "关闭动态详情", onClose: onClose) {
                if post.linkURL != nil {
                    Button(action: openXOriginal) {
                        Text(verbatim: "𝕏")
                            .font(.system(size: 20, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("在 X 中查看")
                    .accessibilityIdentifier("x-post-open-original")
                }
            }
            .padding(12)
        }
    }

    private var xDetailSourceLanguage: String? {
        XTranslationInput.resolvedSourceLanguage(
            for: xLiveDetail?.fullText ?? post.xStoredOriginalContent, declared: xLiveDetail?.lang
        ) ?? post.xSourceLanguage
    }

    private var xDetailTranslationInput: XTranslationInput? {
        guard !showsXTranslationsOnly, !isLoadingXFullText, post.needsXTranslation,
              let tweetID = post.xTweetID else { return nil }
        let language = xDetailSourceLanguage
        guard language?.hasPrefix("zh") != true else { return nil }
        return XTranslationInput(
            tweetID: tweetID, original: xLiveDetail?.fullText ?? post.xStoredOriginalContent,
            sourceLanguage: language, replyContext: post.xReplyContext?.text
        )
    }

    private var xDisplayedDetailText: String {
        let value: String
        if showsOriginal || xDetailSourceLanguage?.hasPrefix("zh") == true {
            value = xLiveDetail?.fullText ?? post.xStoredOriginalContent
        } else {
            let liveTranslation: String? = if let current = xDetailTranslationInput, let translated = xLiveTranslation,
                                              current.tweetID == translated.input.tweetID,
                                              current.original == translated.input.original {
                translated.text
            } else {
                nil
            }
            value = XPostTextFormatter.longestText(
                liveTranslation,
                post.hasTranslation ? post.displayContent : nil
            ) ?? post.displayContent
        }
        return XPostTextFormatter.detailText(value)
    }

    private var xDisplayedDetailParagraphs: [String] {
        XPostTextFormatter.paragraphs(xDisplayedDetailText)
    }

    @ViewBuilder
    private var xTranslatedReaderBody: some View {
        let original = xLiveDetail?.fullText ?? post.xStoredOriginalContent
        let chinese = post.hasTranslation && !post.needsXTranslation ? post.displayContent : nil
        if !(post.xBodyContainsOnlyLinks && original == post.xStoredOriginalContent && xDetailQuote != nil) {
            FeedReaderTranslationText(
                original: original, chinese: chinese, field: .body, isActive: true,
                sourceLanguageHint: xDetailSourceLanguage.flatMap { $0.hasPrefix("zh") ? nil : $0 },
                xTweetID: post.xTweetID
            )
        }
    }

    @ViewBuilder
    private var xAuthorHeader: some View {
        let authors = post.xAuthors(live: xLiveDetail)
        if let reposter = authors.reposter {
            xAuthorButton(reposter) {
                Label("\(reposter.displayName) 转发", systemImage: "arrow.2.squarepath")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("x-detail-reposter-\(post.id)")
        }
        xAuthorButton(authors.author) { xAuthorIdentity(authors.author) }
            .accessibilityIdentifier("x-detail-author-\(post.id)")
    }

    @ViewBuilder
    private func xAuthorButton<Label: View>(_ author: XTweetDetailItem.Author, @ViewBuilder label: () -> Label) -> some View {
        if let handle = author.handle {
            Button {
                selectedXAuthor = XAuthorDestination(
                    name: author.displayName, screenName: handle,
                    avatarURL: author.profileImageURL.flatMap(MediaURL.image)
                )
            } label: {
                label().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看该作者的帖子")
        } else {
            label()
        }
    }

    private func xAuthorIdentity(_ author: XTweetDetailItem.Author) -> some View {
        HStack(spacing: 10) {
            AvatarView(url: author.profileImageURL.flatMap(MediaURL.image), name: author.displayName, size: 44)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(author.displayName).font(.system(size: 16, weight: .bold)).lineLimit(1)
                    XAuthorVerificationBadge(handle: author.handle, reported: author.verified)
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                if let handle = author.handle, handle != author.displayName {
                    Text(handle).font(.system(size: 14)).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private func xStyledParagraph(_ paragraph: String) -> AttributedString {
        var result = AttributedString(paragraph)
        let pattern = #"(?:\$[A-Za-z]{1,8}\b)|(?:@[A-Za-z0-9_]{1,15}\b)|(?:https?://\S+)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return result }
        let fullRange = NSRange(paragraph.startIndex..<paragraph.endIndex, in: paragraph)
        for match in expression.matches(in: paragraph, range: fullRange) {
            guard let stringRange = Range(match.range, in: paragraph),
                  let attributedRange = Range(stringRange, in: result) else { continue }
            result[attributedRange].foregroundColor = .blue
        }
        return result
    }

    @ViewBuilder
    private var xCommentsSection: some View {
        if isLoadingXComments && xComments.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text("正在加载评论…")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
        } else if let xCommentsError, xComments.isEmpty {
            VStack(spacing: 10) {
                Text("评论加载失败")
                    .font(.subheadline.weight(.semibold))
                Text(xCommentsError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Button("重试") { xCommentsAttempt += 1 }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 28)
        } else {
            ForEach(xComments) { comment in
                XCommentRow(
                    comment: comment,
                    translation: xTranslations[comment.id],
                    isTranslating: loadingXTranslationIDs.contains(comment.id)
                ) {
                    await loadXTranslation(for: comment)
                }
                Divider().padding(.leading, 58)
            }
        }
    }

    private var xMetrics: PostMetrics? {
        xLiveDetail?.metrics ?? post.meta?.metrics
    }

    private var xTimestamp: String {
        guard let raw = post.articlePostAt else { return post.formattedTime ?? "" }
        let formatter = ISO8601DateFormatter()
        guard let date = formatter.date(from: raw) else { return post.formattedTime ?? raw }
        let display = DateFormatter()
        display.locale = Locale(identifier: "zh_CN")
        display.dateFormat = "ah:mm · M/d/yy"
        return display.string(from: date)
    }

    private var xReplyHandle: String? {
        guard let value = post.meta?.inReplyToScreenName?
            .trimmingCharacters(in: CharacterSet(charactersIn: "@")),
              !value.isEmpty else { return nil }
        return "@\(value)"
    }

    private var xResolvedReplyContext: XReplyContext? {
        if let stored = post.xReplyContext,
           let translation = stored.textZH,
           !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return stored
        }
        if let live = xLiveReplyContext, live.displayText != nil {
            return live
        }
        if let stored = post.xReplyContext, stored.displayText != nil {
            return stored
        }
        return nil
    }

    private var detailImageHeight: CGFloat {
        let dimensions = post.images?.first.map { ($0.width, $0.height) }
            ?? xLiveDetail?.imageMedia.first.map { ($0.width, $0.height) }
        guard let dimensions,
              let width = dimensions.0,
              let height = dimensions.1,
              width > 0 else { return 300 }
        let availableWidth = UIScreen.main.bounds.width - 16
        return min(availableWidth * CGFloat(height) / CGFloat(width), 620)
    }

    @ViewBuilder
    private func xDetailMediaView(_ media: XPostMediaPresentation) -> some View {
        if let videoURL = media.videoURL {
            let storedPoster = post.videoURLs.first == videoURL ? post.xFeedVideoPoster : nil
            XVideoPlayerView(
                url: videoURL,
                thumbnailURL: storedPoster ?? xLiveDetail?.videoPreviewURL ?? post.previewURL,
                fallbackThumbnailURL: post.videoPoster.flatMap(MediaURL.image),
                usesTimelinePoster: true,
                generatesThumbnailWhenMissing: false,
                reportsPlaybackEvents: true,
                observationSurface: "x-detail"
            )
                .id(videoURL)
                .frame(height: xVideoHeight)
                .clipShape(RoundedRectangle(cornerRadius: 14))
        } else {
            PostMediaGrid(
                post: post,
                imageURLs: media.imageURLs,
                singleImageHeight: detailImageHeight,
                availableWidth: UIScreen.main.bounds.width - 20,
                cornerRadius: 14,
                displaysVideoPlayer: false,
                xImagePreviews: xImagePreviews
            )
        }
    }

    @ViewBuilder private var xueqiuMedia: some View {
        if !post.videoURLs.isEmpty {
            Group {
                if let player {
                    VideoPlayer(player: player)
                } else if post.previewURL != nil {
                    PostMediaGrid(post: post, singleImageHeight: xVideoHeight)
                } else {
                    ZStack {
                        Color.black
                        ProgressView().tint(.white)
                    }
                }
            }
            .frame(height: xVideoHeight)
            .clipShape(RoundedRectangle(cornerRadius: 14))
        } else {
            PostMediaGrid(
                post: post,
                imageURLs: post.xueqiuUnplacedImageURLs,
                singleImageHeight: detailImageHeight,
                availableWidth: UIScreen.main.bounds.width - 20,
                cornerRadius: 14
            )
        }
    }

    private func xReplyDestination(_ reply: XReplyContext) -> XContextDestination? {
        let id = reply.id ?? post.meta?.inReplyToStatusID
        guard id != post.xTweetID else { return nil }
        return Post.xContextPost(
            tweetID: id, text: reply.text, textZH: reply.textZH,
            authorName: reply.authorName, screenName: reply.screenName,
            avatarURL: reply.avatarURL, media: []
        ).map { XContextDestination(post: $0) }
    }

    private func xQuoteDestination(_ quote: XQuotedPost, displayedMedia: [XQuotedMedia]) -> XContextDestination? {
        guard quote.id != post.xTweetID, let contextPost = Post.xContextPost(
            tweetID: quote.id, text: quote.text, textZH: quote.textZH,
            authorName: quote.author?.name, screenName: quote.author?.screenName,
            avatarURL: quote.author?.profileImageURL, media: quote.media ?? []
        ) else { return nil }

        let previews = displayedMedia.compactMap { media -> (String, URL)? in
            guard let originalURL = media.postImage.flatMap({ MediaURL.image($0.url) }),
                  let previewURL = media.feedDisplayURL else { return nil }
            return (MediaURL.xMediaIdentity(originalURL), previewURL)
        }
        return XContextDestination(
            post: contextPost,
            photoPreviews: Dictionary(previews, uniquingKeysWith: { first, _ in first })
        )
    }

    private struct XContextInteraction: ViewModifier {
        let destination: XContextDestination?
        let label: Text
        let open: (XContextDestination) -> Void

        @ViewBuilder
        func body(content: Content) -> some View {
            if let destination {
                content
                    .contentShape(Rectangle())
                    .onTapGesture { open(destination) }
                    .accessibilityAction(named: label) { open(destination) }
            } else {
                content
            }
        }
    }

    private var xDetailQuote: XQuotedPost? {
        let stored = post.xQuotedPost
        var quote = stored
        if let live = xLiveDetail?.quotedTweet, let id = live.id, id != post.xTweetID {
            quote = stored?.mergingLiveDetail(live) ?? live
        }
        if let translated = xQuoteTranslation, quote?.id == translated.input.tweetID,
           quote?.originalText == translated.input.original, LocalTranslatedText.chineseText(quote?.textZH) == nil {
            quote?.textZH = translated.text
        }
        return quote
    }

    private func xQuoteTranslationInput(for quote: XQuotedPost) -> XTranslationInput? {
        guard !showsXTranslationsOnly, let id = quote.id, !id.isEmpty, let original = quote.originalText,
              LocalTranslatedText.chineseText(quote.textZH) == nil,
              LocalTranslatedText.chineseText(original) == nil,
              LocalTranslatedText.languageSample(original).unicodeScalars.contains(where: CharacterSet.letters.contains)
        else { return nil }
        return XTranslationInput(tweetID: id, original: original)
    }

    private func xDetailMedia(quote: XQuotedPost?) -> XPostMediaPresentation {
        let storedVideo = post.videoURLs.first
        let images = post.imageURLs + (xLiveDetail?.imageURLs ?? [])
        return XPostMediaPresentation(
            videoURL: storedVideo ?? xLiveDetail?.videoURL,
            videoPoster: storedVideo == nil ? xLiveDetail?.videoPreviewURL : post.videoPoster.flatMap(MediaURL.image),
            images: images.isEmpty ? [post.previewURL].compactMap { $0 } : images,
            quote: quote
        )
    }

    private var xVideoHeight: CGFloat {
        min((UIScreen.main.bounds.width - 30) / max(videoAspectRatio, 0.2), 620)
    }

    private func compactCount(_ value: Int) -> String {
        if value >= 10_000 { return String(format: "%.1f万", Double(value) / 10_000).replacingOccurrences(of: ".0万", with: "万") }
        return value.formatted()
    }

    private func openArticleLink(_ url: URL) {
        if url.isWikipediaURL {
            WikipediaArticleLink.open(url) { wikipediaArticle = $0 }
        } else {
            presentedArticleLink = InAppBrowserDestination(url: url)
        }
    }

    private func openOriginal() {
        if let link = post.linkURL { openArticleLink(link) }
    }

    private func openXOriginal() {
        guard let link = post.linkURL else { return }
        guard let appURL = xAppURL(for: link) else {
            openArticleLink(link)
            return
        }

        UIApplication.shared.open(appURL, options: [:]) { didOpen in
            guard !didOpen else { return }
            DispatchQueue.main.async {
                openArticleLink(link)
            }
        }
    }

    private func xAppURL(for link: URL) -> URL? {
        let pathComponents = link.pathComponents.filter { $0 != "/" }
        guard let statusIndex = pathComponents.firstIndex(where: { $0.lowercased() == "status" }),
              pathComponents.indices.contains(statusIndex + 1) else { return nil }

        let statusID = pathComponents[statusIndex + 1]
        guard !statusID.isEmpty, statusID.allSatisfy(\.isNumber) else { return nil }

        var components = URLComponents()
        components.scheme = "twitter"
        components.host = "status"
        components.queryItems = [URLQueryItem(name: "id", value: statusID)]
        return components.url
    }

    private func loadStoredDetailIfNeeded(using client: APIClient) async -> Bool {
        guard !post.isSynthetic, !post.isYouTube, !Task.isCancelled else { return false }
        startDetailVideoIfNeeded()
        guard loadsStoredDetail, requiresStoredDetail || post.sourceName != "X" || post.needsXStoredDetailRefresh else {
            return false
        }
        if let detail = try? await client.fetchPost(id: post.id), !Task.isCancelled {
            let previous = post
            if detail.hasTranslation || !post.hasTranslation {
                post = detail
            } else {
                post = detail.replacingTranslation(with: post.displayContent)
            }
            post = post.mergingXServerContexts(from: previous)
            if post.sourceName == "X",
               !XPostTextFormatter.shouldWaitForFullText(post.xStoredOriginalContent) {
                isLoadingXFullText = false
            }
        }
        return true
    }

    private func loadSourceDetail(using client: APIClient) async {
        guard !post.isSynthetic, !Task.isCancelled else { return }
        // YouTube opens directly from the list payload.
        if post.isYouTube {
            player?.pause()
            player = nil
            return
        }

        if post.isQbitAIArticle {
            await loadQbitAIArticle(using: client)
        } else if isGenericRSSDetail, !post.hasStoredRSSReaderBody {
            await loadRSSOriginalArticle(using: client)
        }
        if post.sourceName == "X" {
            async let replyContext: Void = loadXReplyContext(using: client)
            if let tweetID = post.xTweetID,
               let liveDetail = try? await client.fetchXTweetDetail(tweetID: tweetID) {
                guard !Task.isCancelled else { return }
                XAuthorVerificationStore.shared.recordLive(handle: liveDetail.author?.screenName, verified: liveDetail.author?.verified)
                xLiveDetail = liveDetail
                if prefersFullOriginal,
                   XPostTextFormatter.shouldPreferFullOriginal(
                    displayed: xDisplayedDetailText,
                    fullOriginal: liveDetail.fullText
                ) {
                    showsOriginal = true
                }
            }
            guard !Task.isCancelled else { return }
            isLoadingXFullText = false
            await replyContext
        }
        guard !Task.isCancelled else { return }
        if post.isYouTube || post.isBilibili || post.isWeiboRSS {
            player?.pause()
            player = nil
        } else {
            startDetailVideoIfNeeded()
        }
    }

    private func startDetailVideoIfNeeded() {
        if !post.isYouTube,
           !post.isBilibili,
           !post.isWeiboRSS,
           post.sourceName != "X",
           player == nil,
           let video = post.videoURLs.first {
            startVideoPlayback(url: video)
        }
    }

    @MainActor
    private func loadXReplyContext(using client: APIClient) async {
        guard !Task.isCancelled else { return }
        let stored = post.xReplyContext
        let storedNeedsTranslation = stored?.textZH == nil
            && stored?.text.map { !Self.containsHanCharacters($0) } == true
        guard stored?.displayText == nil || storedNeedsTranslation,
              let replyID = post.meta?.inReplyToStatusID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !replyID.isEmpty else {
            return
        }
        isLoadingXReplyContext = true
        defer { isLoadingXReplyContext = false }
        do {
            let detail = try await client.fetchXTweetDetail(tweetID: replyID)
            guard !Task.isCancelled else { return }
            xLiveReplyContext = XReplyContext(
                id: detail.id,
                authorName: detail.author?.name,
                screenName: detail.author?.screenName ?? post.meta?.inReplyToScreenName,
                avatarURL: detail.author?.profileImageURL,
                text: detail.fullText,
                textZH: nil
            )
        } catch is CancellationError {
            return
        } catch {
            // The existing "回复 @用户" label remains as a useful fallback.
        }
    }

    private nonisolated static let rssPreviewPageChrome = #"(?is)<!doctype\s+html\b|<(?:html|head|body)(?=[\s>])|<link\b(?:[^"'<>]|"[^"]*"|'[^']*')*?\srel\s*=\s*(?:"stylesheet"|'stylesheet'|stylesheet(?=[\s/>]))"#

    private func loadRSSOriginalArticle(using client: APIClient) async {
        // Read the original article only. This endpoint does not enqueue a cloud translation.
        guard let link = post.linkURL,
              let payload = try? await client.fetchArticlePreview(url: link, preferRemote: true).data,
              !Task.isCancelled else { return }
        let article = post
        let html = await Task.detached(priority: .userInitiated) { () -> String? in
            let content = payload.content.trimmingCharacters(in: .whitespacesAndNewlines)
            // Page chrome identifies a website shell that cannot replace the stored article.
            guard !content.isEmpty,
                  content.range(of: Self.rssPreviewPageChrome, options: .regularExpression) == nil,
                  payload.textContent.count >= article.originalDisplayContent.count else { return nil }
            return content
        }.value
        guard let html, !Task.isCancelled else { return }
        rssOriginalArticleHTML = html
    }

    private func loadQbitAIArticle(using client: APIClient) async {
        guard let link = post.linkURL,
              let payload = try? await client.fetchArticlePreview(url: link, preferRemote: true).data,
              !Task.isCancelled else { return }
        let html = payload.contentZH.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? payload.content
            : payload.contentZH
        let article = post
        let blocks = await Task.detached(priority: .userInitiated) {
            QbitAIArticleParser.extractBodyHTML(from: html).map {
                RSSReaderParagraphFormatter.format(article.rssArticleBlocks(overridingContent: $0))
            }
        }.value
        guard !Task.isCancelled else { return }
        qbitAIArticleBlocks = blocks
    }

    nonisolated private static func containsHanCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { (0x4E00...0x9FFF).contains(Int($0.value)) }
    }

    private func loadNewYorkTimesDetail() async {
        guard !post.isSynthetic else {
            newYorkTimesBody = .unavailable
            return
        }
        let client = APIClient(baseURL: ServerConfiguration.currentURL)
        let initialLink = newYorkTimesOriginalURL
        async let initialSource = loadNewYorkTimesSource(initialLink, using: client)

        var hasStoredDetail = hasInitialNewYorkTimesDetail
        var storedLookupFailed = false
        if !hasStoredDetail || newYorkTimesLoadAttempt > 0 {
            newYorkTimesBody = .loading
            do {
                let detail = try await client.fetchPost(id: post.id)
                guard !Task.isCancelled else { return }
                post = detail
                hasStoredDetail = true
            } catch {
                guard !Task.isCancelled else { return }
                storedLookupFailed = true
            }
        }

        let stored = hasStoredDetail ? NewYorkTimesArticle(storedPost: post) : nil
        if let stored { newYorkTimesBody = .ready(stored) }

        let source: Result<NewYorkTimesArticle, Error>?
        if let updatedLink = newYorkTimesOriginalURL, updatedLink != initialLink {
            source = await loadNewYorkTimesSource(updatedLink, using: client)
        } else {
            source = await initialSource
        }
        guard !Task.isCancelled else { return }

        switch source {
        case .success(let article) where stored.map({ article.containsStoredBody($0) }) != false:
            selectedWikipediaEntity = nil
            wikipediaEntitiesByParagraph = [:]
            newYorkTimesBody = .ready(article)
        case .failure(let error) where stored == nil:
            switch error {
            case NewYorkTimesArticleError.bodyMissing, APIError.httpStatus(404), APIError.httpStatus(410):
                newYorkTimesBody = storedLookupFailed ? .failed : .unavailable
            default:
                newYorkTimesBody = .failed
            }
        case nil where stored == nil:
            newYorkTimesBody = storedLookupFailed ? .failed : .unavailable
        default:
            break
        }

        if case .ready(let article) = newYorkTimesBody {
            await enrichNewYorkTimesArticle(article)
        }
    }

    private func loadNewYorkTimesSource(
        _ url: URL?, using client: APIClient
    ) async -> Result<NewYorkTimesArticle, Error>? {
        guard let url else { return nil }
        do {
            return .success(try await client.fetchNewYorkTimesArticle(url: url))
        } catch {
            return .failure(error)
        }
    }

    private func enrichNewYorkTimesArticle(_ article: NewYorkTimesArticle) async {
        let linkedURLs = article.blocks.flatMap { block -> [URL] in
            guard case .linkedParagraph(_, let links) = block else { return [] }
            return links.map(\.url)
        }
        ServerArticlePreviewCache.shared.prefetch(linkedURLs)

        let paragraphs = article.blocks.compactMap(\.paragraphText)
        let paragraphEntities = await WikipediaEntityResolver.shared.resolve(paragraphs: paragraphs)
        guard !Task.isCancelled else { return }
        var blockEntities: [Int: [WikipediaEntity]] = [:]
        var paragraphIndex = 0
        for (blockIndex, block) in article.blocks.enumerated() {
            switch block {
            case .paragraph, .linkedParagraph: break
            case .image: continue
            }
            blockEntities[blockIndex] = paragraphEntities[paragraphIndex]
            paragraphIndex += 1
        }
        wikipediaEntitiesByParagraph = blockEntities
    }

    @MainActor
    private func loadXComments() async {
        if post.meta?.metrics?.replies == 0 {
            xComments = []
            xCommentsError = nil
            return
        }
        guard let tweetID = post.xTweetID else {
            xCommentsError = "无法识别帖子 ID"
            return
        }
        isLoadingXComments = true
        xCommentsError = nil
        defer { isLoadingXComments = false }
        do {
            let comments = try await APIClient(baseURL: ServerConfiguration.currentURL)
                .fetchXComments(tweetID: tweetID)
            guard !Task.isCancelled else { return }
            xComments = comments
            await ImageLoader.prefetchAvatars(comments.prefix(4).compactMap(\.author.avatarURL))
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            xCommentsError = NetworkErrorPresentation.message(for: error)
        }
    }

    @MainActor
    private func loadWeiboComments() async {
        guard let postURL = post.linkURL else {
            weiboCommentsError = "无法识别微博链接"
            return
        }
        isLoadingWeiboComments = true
        weiboCommentsError = nil
        defer { isLoadingWeiboComments = false }
        do {
            let payload = try await APIClient(baseURL: ServerConfiguration.currentURL)
                .fetchWeiboComments(postURL: postURL)
            guard !Task.isCancelled else { return }
            weiboComments = payload.items
            weiboCommentCount = payload.commentCount
            await ImageLoader.prefetchAvatars(payload.items.prefix(4).compactMap(\.avatarURL))
        } catch is CancellationError {
            return
        } catch {
            weiboCommentsError = NetworkErrorPresentation.message(for: error)
        }
    }

    @MainActor
    private func loadXDetailTranslation(_ input: XTranslationInput) async -> String? {
        guard !post.isSynthetic else { return nil }
        let client = APIClient(baseURL: ServerConfiguration.currentURL)
        let text = try? await FeedTranslationCache.shared.translateXPost(
            tweetID: input.tweetID, original: input.original, sourceLanguage: input.sourceLanguage,
            replyContext: input.replyContext, using: client.fetchXTranslation
        )
        return Task.isCancelled ? nil : text
    }

    @MainActor
    private func loadXTranslation(for comment: XComment) async {
        guard !["zh", "zh-cn", "zh-tw"].contains(comment.lang?.lowercased() ?? "") else { return }
        guard xTranslations[comment.id] == nil,
              !loadingXTranslationIDs.contains(comment.id) else { return }
        loadingXTranslationIDs.insert(comment.id)
        defer { loadingXTranslationIDs.remove(comment.id) }
        do {
            let client = APIClient(baseURL: ServerConfiguration.currentURL)
            let value = try await FeedTranslationCache.shared.translateXPost(
                tweetID: comment.id, original: comment.text, sourceLanguage: comment.lang,
                using: client.fetchXTranslation
            )
            guard !Task.isCancelled else { return }
            xTranslations[comment.id] = value
        } catch is CancellationError {
            return
        } catch {
            // Translation is best-effort; the original comment remains readable.
        }
    }

    private func startVideoPlayback(url: URL) {
        if post.isBilibili { bilibiliPlaybackStartedAt = Date() }
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 1
        let newPlayer = AVPlayer(playerItem: item)
        #if targetEnvironment(simulator)
        newPlayer.isMuted = true
        #endif
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        player = newPlayer
        videoPlaybackFailed = false
        isVideoReady = false
        newPlayer.play()
    }

    private func markBilibiliVideoReady() {
        guard !isVideoReady else { return }
        bilibiliPlaybackRetryTask?.cancel()
        bilibiliPlaybackRetryTask = nil
        bilibiliPlaybackRetryCount = 0
        if post.isBilibili, let startedAt = bilibiliPlaybackStartedAt {
            print("[BilibiliTiming] HLS ready in \(String(format: "%.3f", Date().timeIntervalSince(startedAt)))s")
        }
        withAnimation(.easeOut(duration: 0.15)) { isVideoReady = true }
    }

    private func scheduleBilibiliPlaybackRetry() {
        guard post.isBilibili,
              bilibiliPlaybackRetryCount < 12,
              bilibiliPlaybackRetryTask == nil,
              let url = post.videoURLs.first else { return }
        bilibiliPlaybackRetryCount += 1
        bilibiliPlaybackRetryTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            bilibiliPlaybackRetryTask = nil
            player?.pause()
            player = nil
            startVideoPlayback(url: url)
        }
    }

}

private struct BilibiliEmbeddedPlayer: UIViewRepresentable {
    let bvid: String
    let allowsPlayback: Bool
    let onReady: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onReady: onReady) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .default()
        // Bilibili's control calls the browser Fullscreen API. WKWebView keeps
        // that API disabled unless it is explicitly enabled, so the button
        // otherwise receives the tap without changing presentation.
        configuration.preferences.isElementFullscreenEnabled = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.allowsBackForwardNavigationGestures = false
        updatePlayback(in: webView, coordinator: context.coordinator)
        loadPlayer(in: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        updatePlayback(in: webView, coordinator: context.coordinator)
        guard context.coordinator.loadedBVID != bvid else { return }
        loadPlayer(in: webView, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopCheckingReadiness()
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    private func updatePlayback(in webView: WKWebView, coordinator: Coordinator) {
        let suspended = !allowsPlayback
        guard coordinator.mediaSuspended != suspended else { return }
        coordinator.mediaSuspended = suspended
        webView.setAllMediaPlaybackSuspended(suspended, completionHandler: nil)
    }

    private func loadPlayer(in webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopCheckingReadiness()
        coordinator.loadedBVID = bvid
        var components = URLComponents(string: "https://player.bilibili.com/player.html")
        components?.queryItems = [
            URLQueryItem(name: "bvid", value: bvid),
            URLQueryItem(name: "page", value: "1"),
            URLQueryItem(name: "high_quality", value: "1"),
            URLQueryItem(name: "danmaku", value: "0"),
            URLQueryItem(name: "autoplay", value: "1")
        ]
        guard let url = components?.url else { return }
        var request = URLRequest(url: url)
        request.setValue("https://www.bilibili.com/video/\(bvid)", forHTTPHeaderField: "Referer")
        webView.load(request)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedBVID: String?
        var mediaSuspended = false
        private let onReady: (Bool) -> Void
        private var readinessTask: Task<Void, Never>?

        init(onReady: @escaping (Bool) -> Void) {
            self.onReady = onReady
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            stopCheckingReadiness()
            readinessTask = Task { @MainActor [weak self, weak webView] in
                let configuration = WKSnapshotConfiguration()
                configuration.snapshotWidth = 36
                // The document can finish before the embedded controls and cover have painted.
                let deadline = ContinuousClock.now + .seconds(4)
                while !Task.isCancelled, let webView {
                    let frame = try? await webView.takeSnapshot(configuration: configuration)
                    guard !Task.isCancelled else { return }
                    if frame.map(Self.hasVisibleContent) == true || ContinuousClock.now >= deadline {
                        self?.onReady(true)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
        }

        private static func hasVisibleContent(_ frame: UIImage) -> Bool {
            guard let image = frame.cgImage else { return false }
            let width = 8
            var samples = [UInt8](repeating: 0, count: width * width)
            return samples.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(
                    data: bytes.baseAddress,
                    width: width, height: width, bitsPerComponent: 8, bytesPerRow: width,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
                ) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: width))
                return bytes.filter { $0 > 32 }.count >= 4
            }
        }

        func stopCheckingReadiness() {
            readinessTask?.cancel()
            readinessTask = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            stopCheckingReadiness()
            onReady(false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            stopCheckingReadiness()
            onReady(false)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               url.host?.contains("bilibili.com") == true {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}

private struct WeiboCommentRow: View {
    let comment: WeiboComment

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                AvatarView(url: comment.avatarURL, name: comment.authorName, size: 38)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Text(comment.authorName)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        if let formattedTime {
                            Text(formattedTime)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    if let replyTo = comment.replyToAuthorName?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !replyTo.isEmpty {
                        Text("回复 @\(replyTo)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Text(comment.text)
                        .font(.system(size: 16))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                    HStack(spacing: 24) {
                        metric("bubble.left", comment.replyCount)
                        metric("heart", comment.likeCount)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !comment.replies.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(comment.replies) { reply in
                        WeiboReplyRow(reply: reply)
                    }
                }
                .padding(.leading, 48)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }

    private func metric(_ symbol: String, _ value: Int?) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            if let value, value > 0 { Text(value.formatted()) }
        }
    }

    private var formattedTime: String? {
        guard let raw = comment.createdAt else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        guard let date = fractional.date(from: raw) ?? standard.date(from: raw) else { return nil }
        return date.formatted(
            .dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_CN"))
        )
    }
}

private struct WeiboReplyRow: View {
    let reply: WeiboComment

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AvatarView(url: reply.avatarURL, name: reply.authorName, size: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(reply.authorName)
                    .font(.system(size: 14, weight: .semibold))
                if let replyTo = reply.replyToAuthorName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !replyTo.isEmpty {
                    Text("回复 @\(replyTo)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Text(reply.text)
                    .font(.system(size: 14))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                HStack(spacing: 18) {
                    Image(systemName: "bubble.left")
                    HStack(spacing: 5) {
                        Image(systemName: "heart")
                        if let likes = reply.likeCount, likes > 0 { Text(likes.formatted()) }
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct XCommentRow: View {
    let comment: XComment
    let translation: String?
    let isTranslating: Bool
    let translate: () async -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            AvatarView(url: comment.author.avatarURL, name: comment.author.name, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Text(comment.author.name)
                        .font(.system(size: 15, weight: .bold))
                        .lineLimit(1)
                    if comment.author.verified == true {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }
                    Text(comment.author.handle)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let relativeTime {
                        Text("· \(relativeTime)")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                if isTranslating {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在翻译…")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                Text(translation ?? displayedCommentText)
                    .font(.system(size: 16))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                HStack {
                    metric("bubble.left", comment.metrics?.replies)
                    Spacer()
                    metric("arrow.2.squarepath", comment.metrics?.retweets)
                    Spacer()
                    metric("heart", comment.metrics?.likes)
                    Spacer()
                    metric("chart.bar.xaxis", comment.metrics?.views)
                    Spacer()
                    metric("bookmark", comment.metrics?.bookmarks)
                    Spacer()
                    ShareLink(item: commentURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(Color(uiColor: .label).opacity(0.66))
                .padding(.top, 5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 11)
        .task(id: comment.id) {
            await translate()
        }
    }

    private func metric(_ symbol: String, _ value: Int?) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            if let value, value > 0 { Text(value.formatted()) }
        }
    }

    private var displayedCommentText: String {
        XPostTextFormatter.commentText(comment.text, replyingTo: comment.inReplyToScreenName)
    }

    private var commentURL: URL {
        URL(string: "https://x.com/\(comment.author.screenName)/status/\(comment.id)")!
    }

    private var relativeTime: String? {
        guard let raw = comment.createdAt else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
        guard let date = parser.date(from: raw) else { return nil }
        let seconds = max(0, Date().timeIntervalSince(date))
        if seconds < 60 { return "刚刚" }
        if seconds < 3_600 { return "\(Int(seconds / 60))分钟" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600))小时" }
        if seconds < 604_800 { return "\(Int(seconds / 86_400))天" }

        let display = DateFormatter()
        display.locale = Locale(identifier: "zh_CN")
        display.dateFormat = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: Date())
            ? "M月d日"
            : "yyyy年M月d日"
        return display.string(from: date)
    }
}

private final class BilibiliResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    nonisolated(unsafe) private static var retainedLoaders: [BilibiliResourceLoader] = []
    private static let retainedLoadersLock = NSLock()
    let queue = DispatchQueue(label: "com.wangheng.aiserverclient.bilibili-loader")
    private let sourceURL: URL
    private let headers: [String: String]
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]

    init(sourceURL: URL, headers: [String: String]) {
        self.sourceURL = sourceURL
        self.headers = headers
        super.init()
        Self.retainedLoadersLock.lock()
        Self.retainedLoaders.append(self)
        Self.retainedLoadersLock.unlock()
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        let start = loadingRequest.dataRequest.map {
            $0.currentOffset > 0 ? $0.currentOffset : $0.requestedOffset
        } ?? 0
        fetchChunk(for: loadingRequest, key: key, start: start)
        return true
    }

    private func fetchChunk(for loadingRequest: AVAssetResourceLoadingRequest, key: ObjectIdentifier, start: Int64) {
        var request = URLRequest(url: sourceURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        if let dataRequest = loadingRequest.dataRequest {
            let requestedEnd = dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
            let chunkLength = min(max(Int(requestedEnd - start), 1), 512 * 1024)
            let end = start + Int64(chunkLength) - 1
            request.setValue("bytes=\(start)-\(max(start, end))", forHTTPHeaderField: "Range")
        } else {
            request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        }
        let task = URLSession.shared.dataTask(with: request) { [weak self, loadingRequest] data, response, error in
            defer { self?.removeTask(for: key) }
            if let error {
                print("[BilibiliTiming] loader completion error=\(error.localizedDescription)")
                loadingRequest.finishLoading(with: error)
                return
            }
            guard let data, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                loadingRequest.finishLoading(with: URLError(.badServerResponse))
                return
            }
            self?.queue.async {
                let totalLength = Self.totalLength(from: http) ?? Int64(data.count)
                if let info = loadingRequest.contentInformationRequest {
                    info.contentType = "public.mpeg-4"
                    info.isByteRangeAccessSupported = true
                    info.contentLength = totalLength
                }
                loadingRequest.dataRequest?.respond(with: data)
                guard let dataRequest = loadingRequest.dataRequest else {
                    loadingRequest.finishLoading()
                    return
                }
                let next = start + Int64(data.count)
                let requestedEnd = dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
                if next < requestedEnd, next < totalLength, !loadingRequest.isCancelled {
                    self?.fetchChunk(for: loadingRequest, key: key, start: next)
                } else {
                    loadingRequest.finishLoading()
                }
            }
        }
        lock.lock()
        tasks[key] = task
        lock.unlock()
        task.resume()
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let key = ObjectIdentifier(loadingRequest)
        lock.lock()
        let task = tasks.removeValue(forKey: key)
        lock.unlock()
        task?.cancel()
    }

    private func removeTask(for key: ObjectIdentifier) {
        lock.lock()
        tasks[key] = nil
        lock.unlock()
    }

    private static func totalLength(from response: HTTPURLResponse) -> Int64? {
        guard let value = response.value(forHTTPHeaderField: "Content-Range"),
              let total = value.split(separator: "/").last else { return nil }
        return Int64(total)
    }
}

@MainActor
final class YouTubeWarmPlayerPool: NSObject, WKScriptMessageHandler {
    static let shared = YouTubeWarmPlayerPool()

    private var webViews: [String: WKWebView] = [:]
    private var videoIDsByView: [ObjectIdentifier: String] = [:]
    private var callbacks: [String: (playing: () -> Void, failed: () -> Void, time: (Double) -> Void)] = [:]
    private var prewarmedIDs: Set<String> = []
    private var fullscreenObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]

    func start(
        videoID: String,
        instanceID: String,
        options: YouTubePlayerOptions,
        onPlaying: @escaping () -> Void,
        onFailed: @escaping () -> Void,
        onTime: @escaping (Double) -> Void
    ) -> WKWebView {
        let key = "\(videoID)::\(instanceID)::\(options.cacheKey)"
        callbacks[key] = (onPlaying, onFailed, onTime)
        let webView = playerView(videoID: videoID, instanceID: instanceID, options: options)
        if prewarmedIDs.contains(key) {
            webView.evaluateJavaScript("beginPlayback()")
        }
        return webView
    }

    func stopCallbacks(videoID: String) {
        callbacks[videoID] = nil
    }

    func pause(
        videoID: String,
        instanceID: String,
        options: YouTubePlayerOptions
    ) {
        let key = "\(videoID)::\(instanceID)::\(options.cacheKey)"
        webViews[key]?.evaluateJavaScript("player.pauseVideo()")
    }

    func startPlayback(
        videoID: String,
        instanceID: String,
        options: YouTubePlayerOptions
    ) {
        let key = "\(videoID)::\(instanceID)::\(options.cacheKey)"
        webViews[key]?.evaluateJavaScript("beginPlayback()")
    }

    func seek(
        videoID: String,
        instanceID: String,
        options: YouTubePlayerOptions,
        seconds: Double
    ) {
        let key = "\(videoID)::\(instanceID)::\(options.cacheKey)"
        let safeSeconds = max(0, seconds)
        webViews[key]?.evaluateJavaScript("player.seekTo(\(safeSeconds), true); beginPlayback()")
    }

    private func playerView(
        videoID: String,
        instanceID: String,
        options: YouTubePlayerOptions
    ) -> WKWebView {
        let key = "\(videoID)::\(instanceID)::\(options.cacheKey)"
        if let existing = webViews[key] { return existing }

        let contentController = WKUserContentController()
        contentController.add(self, name: "youtubePlayer")
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webViews[key] = webView
        let viewID = ObjectIdentifier(webView)
        videoIDsByView[viewID] = key
        if options.allowsNativeFullscreen {
            fullscreenObservations[viewID] = webView.observe(
                \.fullscreenState,
                options: [.initial, .new]
            ) { _, change in
                let state = change.newValue ?? .notInFullscreen
                Task { @MainActor in
                    AppOrientationController.shared.setVideoFullscreen(
                        state == .enteringFullscreen || state == .inFullscreen
                    )
                }
            }
        }
        webView.loadHTMLString(
            Self.html(videoID: videoID, options: options),
            baseURL: URL(string: "https://www.youtube-nocookie.com")
        )
        return webView
    }

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor in
            guard let webView = message.webView,
                  let videoID = videoIDsByView[ObjectIdentifier(webView)],
                  let value = message.body as? String else { return }
            switch value {
            case "ready":
                if callbacks[videoID] != nil {
                    _ = try? await webView.evaluateJavaScript("beginPlayback()")
                } else {
                    _ = try? await webView.evaluateJavaScript("beginPrewarm()")
                }
            case "playing":
                if let callback = callbacks[videoID] {
                    callback.playing()
                } else if !prewarmedIDs.contains(videoID) {
                    prewarmedIDs.insert(videoID)
                    _ = try? await webView.evaluateJavaScript("player.pauseVideo()")
                }
            default:
                if value.hasPrefix("error:") {
                    callbacks[videoID]?.failed()
                } else if value.hasPrefix("time:"),
                          let seconds = Double(value.dropFirst(5)) {
                    callbacks[videoID]?.time(seconds)
                }
            }
        }
    }

    private static func html(videoID: String, options: YouTubePlayerOptions) -> String {
        let safeID = videoID
            .replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\"", with: "")
        return """
        <!doctype html>
        <html>
        <head>
          <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
          <style>html,body,#player{width:100%;height:100%;margin:0;background:#000;overflow:hidden}</style>
        </head>
        <body>
          <div id="player"></div>
          <script src="https://www.youtube.com/iframe_api"></script>
          <script>
            var player;
            function beginPrewarm() { player.mute(); player.playVideo(); }
            function beginPlayback() {
              player.unMute();
              player.playVideo();
            }
            function onYouTubeIframeAPIReady() {
              player = new YT.Player('player', {
                videoId: '\(safeID)',
                width: '100%',
                height: '100%',
                playerVars: {
                  autoplay: 0,
                  playsinline: 1,
                  rel: 0,
                  modestbranding: 1,
                  fs: \(options.allowsNativeFullscreen ? 1 : 0),
                  cc_load_policy: \(options.loadsBuiltInCaptions ? 1 : 0),
                  cc_lang_pref: 'zh',
                  hl: 'zh-CN'
                },
                events: {
                  onReady: function() {
                    window.webkit.messageHandlers.youtubePlayer.postMessage('ready');
                    setInterval(function() {
                      if (player && player.getCurrentTime) {
                        window.webkit.messageHandlers.youtubePlayer.postMessage('time:' + player.getCurrentTime());
                      }
                    }, 250);
                  },
                  onStateChange: function(event) {
                    if (event.data === YT.PlayerState.PLAYING) {
                      window.webkit.messageHandlers.youtubePlayer.postMessage('playing');
                    }
                  },
                  onError: function(event) {
                    window.webkit.messageHandlers.youtubePlayer.postMessage('error:' + event.data);
                  }
                }
              });
            }
          </script>
        </body>
        </html>
        """
    }
}

struct YouTubePlayerOptions: Hashable {
    let allowsNativeFullscreen: Bool
    let loadsBuiltInCaptions: Bool

    static let standard = YouTubePlayerOptions(
        allowsNativeFullscreen: true,
        loadsBuiltInCaptions: true
    )
    static let customSubtitles = YouTubePlayerOptions(
        allowsNativeFullscreen: false,
        loadsBuiltInCaptions: false
    )

    var cacheKey: String {
        "\(allowsNativeFullscreen ? 1 : 0)-\(loadsBuiltInCaptions ? 1 : 0)"
    }
}

struct YouTubeEmbeddedPlayer: UIViewRepresentable {
    let videoID: String
    var instanceID = "default"
    var options = YouTubePlayerOptions.standard
    let onPlaying: () -> Void
    let onFailed: () -> Void
    var onTime: (Double) -> Void = { _ in }

    func makeUIView(context: Context) -> WKWebView {
        YouTubeWarmPlayerPool.shared.start(
            videoID: videoID,
            instanceID: instanceID,
            options: options,
            onPlaying: onPlaying,
            onFailed: onFailed,
            onTime: onTime
        )
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Void) {}
}

struct NativeVideoPlayer: UIViewControllerRepresentable {
    let source: VideoPlaybackSource
    var startsAt: Double = 0
    var autoplays = true
    let onReady: () -> Void
    let onFailed: () -> Void
    var onTime: (Double) -> Void = { _ in }
    var onPlaybackChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            startsAt: startsAt,
            autoplays: autoplays,
            onReady: onReady,
            onFailed: onFailed,
            onTime: onTime,
            onPlaybackChange: onPlaybackChange
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = true
        controller.videoGravity = .resizeAspect
        let asset = AVURLAsset(
            url: source.url,
            options: source.httpHeaders.isEmpty
                ? nil
                : ["AVURLAssetHTTPHeaderFieldsKey": source.httpHeaders]
        )
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 3
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        #if targetEnvironment(simulator)
        player.isMuted = true
        #endif
        controller.player = player
        context.coordinator.observe(item: item, player: player)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        controller.view.setNeedsLayout()
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        controller.player?.pause()
        coordinator.stopObserving()
    }

    final class Coordinator: NSObject {
        let startsAt: Double
        let autoplays: Bool
        let onReady: () -> Void
        let onFailed: () -> Void
        let onTime: (Double) -> Void
        let onPlaybackChange: (Bool) -> Void
        private var statusObservation: NSKeyValueObservation?
        private var playbackObservation: NSKeyValueObservation?
        private var failureObserver: NSObjectProtocol?
        private var timeObserver: Any?
        private weak var observedPlayer: AVPlayer?
        private var isStarting = false
        private var deliveredReady = false
        private var deliveredFailure = false
        private var isStopped = false
        private var startupTimeout: DispatchWorkItem?

        init(
            startsAt: Double,
            autoplays: Bool,
            onReady: @escaping () -> Void,
            onFailed: @escaping () -> Void,
            onTime: @escaping (Double) -> Void,
            onPlaybackChange: @escaping (Bool) -> Void
        ) {
            self.startsAt = startsAt
            self.autoplays = autoplays
            self.onReady = onReady
            self.onFailed = onFailed
            self.onTime = onTime
            self.onPlaybackChange = onPlaybackChange
        }

        func observe(item: AVPlayerItem, player: AVPlayer) {
            observedPlayer = player
            let timeout = DispatchWorkItem { [weak self] in self?.failPlayback() }
            startupTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: timeout)
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
                queue: .main
            ) { [weak self] time in
                guard let self, self.deliveredReady, !self.isStopped, time.seconds.isFinite else { return }
                self.onTime(time.seconds)
            }
            statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                DispatchQueue.main.async {
                    self?.handleStatus(item.status)
                }
            }
            playbackObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    guard let self, self.deliveredReady, !self.isStopped, let player = self.observedPlayer else { return }
                    self.onPlaybackChange(player.timeControlStatus != .paused)
                }
            }
            failureObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] notification in
                guard let self, !self.isStopped else { return }
                #if DEBUG
                print("YouTube AVPlayer ended with error: \(notification.userInfo ?? [:])")
                #endif
                self.failPlayback()
            }
        }

        func handleStatus(_ status: AVPlayerItem.Status) {
            guard !isStopped, !deliveredFailure else { return }
            switch status {
            case .readyToPlay:
                guard !isStarting, let player = observedPlayer else { return }
                isStarting = true
                if startsAt > 0 {
                    player.seek(
                        to: CMTime(seconds: startsAt, preferredTimescale: 600),
                        toleranceBefore: .zero,
                        toleranceAfter: .zero
                    ) { [weak self] _ in
                        DispatchQueue.main.async { self?.finishStartup() }
                    }
                } else {
                    finishStartup()
                }
            case .failed:
                failPlayback()
            default:
                break
            }
        }

        private func finishStartup() {
            guard !isStopped, !deliveredFailure else { return }
            deliveredReady = true
            startupTimeout?.cancel()
            onReady()
            if autoplays { observedPlayer?.play() }
        }

        private func failPlayback() {
            guard !isStopped, !deliveredFailure else { return }
            deliveredFailure = true
            startupTimeout?.cancel()
            observedPlayer?.pause()
            onFailed()
        }

        func stopObserving() {
            isStopped = true
            startupTimeout?.cancel()
            startupTimeout = nil
            statusObservation?.invalidate()
            statusObservation = nil
            playbackObservation?.invalidate()
            playbackObservation = nil
            if let timeObserver, let observedPlayer {
                observedPlayer.removeTimeObserver(timeObserver)
            }
            timeObserver = nil
            observedPlayer = nil
            if let failureObserver {
                NotificationCenter.default.removeObserver(failureObserver)
                self.failureObserver = nil
            }
        }
    }
}

enum RSSReaderParagraphFormatter {
    static func format(_ blocks: [RSSArticleBlock]) -> [RSSArticleBlock] {
        blocks.map { block in
            guard case let .paragraph(value, emojis) = block else { return block }
            return .paragraph(text: text(value), emojis: emojis)
        }
    }

    private static func text(_ value: String) -> String {
        value
            .replacingOccurrences(
                of: #"(?m)^\s*\[![^\]]+\]\+?\s*$"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private enum RSSBookmarkStore {
    private static let key = "rss.bookmarkedPostIDs"

    static func contains(_ postID: Int) -> Bool {
        Set(UserDefaults.standard.array(forKey: key) as? [Int] ?? []).contains(postID)
    }

    static func set(_ isBookmarked: Bool, postID: Int) {
        var ids = Set(UserDefaults.standard.array(forKey: key) as? [Int] ?? [])
        if isBookmarked {
            ids.insert(postID)
        } else {
            ids.remove(postID)
        }
        UserDefaults.standard.set(Array(ids), forKey: key)
    }
}

private struct RSSArticleImage: View {
    let url: URL
    let dimensions: PostImageDimensions?
    let isWeChat: Bool
    let onOpen: (UIImage?) -> Void

    static func decodingSize(isWeChat: Bool) -> CGSize {
        CGSize(width: max(UIScreen.main.bounds.width - (isWeChat ? 36 : 40), 240), height: isWeChat ? 760 : 520)
    }

    private var isCompactAsset: Bool {
        guard isWeChat, let dimensions else { return false }
        return max(dimensions.width, dimensions.height) <= 480 && (0.55...1.8).contains(dimensions.aspectRatio)
    }

    var body: some View {
        let aspectRatio = min(max(dimensions?.aspectRatio ?? (isWeChat ? 1.5 : 4 / 3), 0.35), 4)
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .frame(maxWidth: isCompactAsset ? 140 : .infinity, maxHeight: isWeChat ? 760 : 520)
            .overlay {
                GeometryReader { geometry in
                    RemoteImage(
                        url: MediaURL.articleImage(url),
                        height: geometry.size.height,
                        contentMode: .fit,
                        decodingSize: Self.decodingSize(isWeChat: isWeChat),
                        onTap: onOpen
                    )
                    .accessibilityLabel("查看文章配图")
                }
            }
            .background(isWeChat ? .clear : Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: isWeChat ? 0 : 12))
            .contentShape(Rectangle())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WeiboDetailImage: View {
    let url: URL
    let index: Int
    let count: Int
    var isCompact = false
    var compactHeight: CGFloat = 172
    var initialAspectRatio: CGFloat?
    let onOpen: (UIImage?) -> Void

    private var availableWidth: CGFloat {
        max(UIScreen.main.bounds.width - 32, 240)
    }

    private var aspectRatio: CGFloat {
        initialAspectRatio ?? 4 / 3
    }

    private var isLongImage: Bool {
        !isCompact && aspectRatio < 0.6
    }

    private var imageHeight: CGFloat {
        if isCompact { return compactHeight }
        let safeRatio = min(max(aspectRatio, 0.2), 5)
        if isLongImage { return min(availableWidth / safeRatio, 420) }
        return min(max(availableWidth / safeRatio, 100), 520)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            RemoteImage(
                url: url,
                height: imageHeight,
                cornerRadius: 8,
                contentMode: (isLongImage || isCompact) ? .fill : .fit,
                onTap: onOpen
            )
            .accessibilityLabel("微博配图，第 \(index + 1) 张，共 \(count) 张")
            .accessibilityHint(count > 1 ? "双击全屏查看并左右滑动切换" : "双击全屏查看")

            if isLongImage {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                    Text("长图 · 点击查看完整图片")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(.black.opacity(0.58))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}

private struct NewYorkTimesArticleImage: View {
    let photo: NewYorkTimesArticlePhoto
    let height: CGFloat
    var coverDisplayURL: URL? = nil
    let onOpen: (URL, UIImage?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            RemoteImage(
                url: coverDisplayURL ?? photo.url,
                height: height,
                contentMode: .fit,
                decodingSize: coverDisplayURL.map { _ in
                    ImageLoader.newYorkTimesCoverSize(screenWidth: UIScreen.main.bounds.width)
                },
                onTap: { onOpen(photo.url, $0) }
            )
            .accessibilityLabel("查看文章配图")

            if let caption = photo.caption, !caption.isEmpty {
                Text(caption)
                    .font(.system(.footnote, design: .serif))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
            if let credit = photo.credit, !credit.isEmpty {
                Text(credit)
                    .font(.system(.caption, design: .serif, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}


struct XAuthorDestination: Hashable, Identifiable {
    var id: String { normalizedHandle }
    let name: String
    let screenName: String
    let avatarURL: URL?

    func resolvedAvatarURL(in posts: [Post]) -> URL? {
        if let avatarURL { return avatarURL }
        return posts.first { post in
            post.user?.userScreenName?
                .trimmingCharacters(in: CharacterSet(charactersIn: "@ \n\t"))
                .lowercased() == normalizedHandle && post.avatarURL != nil
        }?.avatarURL
    }

    var normalizedHandle: String {
        screenName.trimmingCharacters(in: CharacterSet(charactersIn: "@ \n\t")).lowercased()
    }

}

struct XAuthorPostsView: View {
    let author: XAuthorDestination
    let onBack: () -> Void
    @StateObject private var model: NewsFeedViewModel
    @State private var selectedPost: Post?
    @State private var isResolvingAuthor = true
    @Environment(\.knowledgeReading) private var knowledgeReading

    init(author: XAuthorDestination, onBack: @escaping () -> Void) {
        self.author = author
        self.onBack = onBack
        let client = APIClient(baseURL: ServerConfiguration.currentURL)
        _model = StateObject(wrappedValue: NewsFeedViewModel(
            source: .x,
            fetchXPostsWithCachePolicy: { page, limit, _, bypassCache in
                try await client.fetchXAuthorPosts(page: page, limit: limit, screenName: author.normalizedHandle, bypassCache: bypassCache)
            }
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onBack) {
                    Image(systemName: "arrow.left").frame(width: 44, height: 44)
                }
                .accessibilityLabel("返回")
                Spacer()
                Text(knowledgeReading ? "作者动态" : author.name).font(.headline).lineLimit(1)
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: knowledgeReading ? 10 : 0) {
                    HStack(spacing: 12) {
                        AvatarView(url: author.resolvedAvatarURL(in: model.posts), name: author.name, size: 56)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(author.name)
                                .font(knowledgeReading ? .title2.bold() : .title3.bold())
                                .accessibilityAddTraits(.isHeader)
                            Text("@" + author.normalizedHandle).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(knowledgeReading ? KnowledgePagePalette.accent.opacity(0.09) : .clear, in: .rect(cornerRadius: 15))
                    KnowledgeSectionHeading("帖子")
                        .padding(.horizontal, knowledgeReading ? 0 : 16)
                    if !knowledgeReading { Divider() }
                    if (isResolvingAuthor || model.isLoading) && model.posts.isEmpty {
                        ProgressView("正在加载帖子…").frame(maxWidth: .infinity).padding(32)
                    } else if let error = model.errorMessage, model.posts.isEmpty {
                        ContentUnavailableView {
                            Label("暂时无法加载", systemImage: "wifi.exclamationmark")
                        } description: { Text(error) } actions: {
                            Button("重试") { Task { await loadAuthor() } }
                        }
                    } else if model.posts.isEmpty {
                        ContentUnavailableView("暂未收录该作者的帖子", systemImage: "text.bubble")
                    } else {
                        ForEach(model.posts) { post in
                            let displayed = model.postForDisplay(post)
                            NewsCardView(post: displayed, onOpen: { selectedPost = displayed })
                                .background { XFeedDeviceTranslations(model: model, post: post, displayed: displayed) }
                                .task(id: post.id) { await model.prepareXAuthorPost(post) }
                                .onAppear {
                                    // A real row reliably appears in LazyVStack; a one-point
                                    // clear footer can stay unrealized at the scroll boundary.
                                    if model.errorMessage == nil {
                                        Task { await model.loadMoreIfNeeded(current: post) }
                                    }
                                }
                                .background(knowledgeReading ? KnowledgePagePalette.surface : .clear, in: .rect(cornerRadius: 14))
                            if !knowledgeReading { Divider() }
                        }
                        if model.isLoadingMore {
                            ProgressView().frame(maxWidth: .infinity).padding(20)
                        } else if model.errorMessage != nil {
                            Button("加载失败，点击重试") {
                                Task { await model.retryFailedPage() }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(16)
                        } else if model.canLoadMore, let last = model.posts.last {
                            Button("加载更早的帖子") {
                                Task { await model.loadMoreIfNeeded(current: last) }
                            }
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                        } else {
                            Text("已显示全部已收录帖子")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(20)
                        }
                    }
                }
                .frame(maxWidth: knowledgeReading ? 650 : .infinity)
                .padding(.horizontal, knowledgeReading ? 16 : 0)
                .padding(.top, knowledgeReading ? 10 : 0)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("x-author-posts")
            .clipped()
        }
        .background(knowledgeReading ? KnowledgePagePalette.canvas : Color(uiColor: .systemBackground))
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityAction(.escape) { onBack() }
        .appSheet(item: $selectedPost) { post in
            NavigationStack {
                PostDetailView(post: post, onClose: { selectedPost = nil }, prefersFullOriginal: true)
            }
            .readingSheetPresentation()
        }
        .task { await loadAuthor() }
    }

    private func loadAuthor() async {
        isResolvingAuthor = true
        defer { isResolvingAuthor = false }
        if model.selectedXUserID == author.normalizedHandle {
            await model.refresh()
        } else {
            await model.selectXUser(XFeedUser(id: author.normalizedHandle, name: author.name, screenName: author.normalizedHandle, avatarURL: author.avatarURL))
        }
    }
}
