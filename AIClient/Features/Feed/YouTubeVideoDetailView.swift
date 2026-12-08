import SwiftUI
import Translation

struct YouTubeVideoDetailModel: Identifiable {
    let id: String
    let videoID: String
    let title: String
    let channelName: String
    let publishedLabel: String?
    let durationLabel: String?
    let description: String?
    let coverURL: URL?
    let avatarURL: URL?
    let originalURL: URL?
}

struct YouTubeSubtitlesResponse: Decodable {
    let success: Bool
    let status: String
    let cues: [VideoSubtitleCue]?
}

actor YouTubePlaybackSourceCache {
    static let shared = YouTubePlaybackSourceCache()

    private struct Entry {
        let source: VideoPlaybackSource
        let savedAt: Date
    }

    private let timeToLive: TimeInterval = 25 * 60
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<VideoPlaybackSource, Error>] = [:]
    private var primedSources: Set<URL> = []

    func source(url: URL, title: String, baseURL: URL) async throws -> VideoPlaybackSource {
        let key = "\(baseURL.absoluteString)|\(url.absoluteString)"
        if let entry = entries[key], Date().timeIntervalSince(entry.savedAt) < timeToLive {
            return entry.source
        }
        if let task = inFlight[key] {
            return try await task.value
        }

        let task = Task {
            try await APIClient(baseURL: baseURL).resolveYouTubePlayback(url: url, title: title)
        }
        inFlight[key] = task
        do {
            let source = try await task.value
            entries[key] = Entry(source: source, savedAt: Date())
            inFlight[key] = nil
            return source
        } catch {
            inFlight[key] = nil
            throw error
        }
    }

    func prewarm(url: URL, title: String, baseURL: URL) async {
        guard let source = try? await source(url: url, title: title, baseURL: baseURL),
              source.url.host == baseURL.host,
              source.url.path.hasSuffix("/media-proxy"),
              !primedSources.contains(source.url),
              var components = URLComponents(url: source.url, resolvingAgainstBaseURL: false) else { return }
        components.queryItems = (components.queryItems ?? []) + [.init(name: "prewarm", value: "1")]
        guard let prewarmURL = components.url else { return }
        primedSources.insert(source.url)
        do {
            let request = URLRequest(url: prewarmURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            let (_, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode != 202 {
                primedSources.remove(source.url)
            }
        } catch {
            primedSources.remove(source.url)
        }
    }
}

struct YouTubeVideoDetailView: View {
    let video: YouTubeVideoDetailModel
    var startsAutomatically = false
    var translatesRSSLocally = false
    let onClose: () -> Void

    @State private var cues: [VideoSubtitleCue] = []
    @State private var subtitleStatus = "loading"
    @State private var subtitleError: String?
    @State private var showsCaptions = true
    @State private var translatedCaptions: [Int64: String] = [:]
    @State private var captionTranslationRequest = 0
    @State private var needsCaptionLanguagePack = false
    @State private var currentMS: Int64 = 0
    @State private var playbackPositionMS: Int64 = 0
    @State private var isFullscreen = false
    @State private var isFullscreenPlayerActive = false
    @State private var playbackReady = false
    @State private var playbackFailed = false
    @State private var playbackError: String?
    @State private var playbackSource: VideoPlaybackSource?
    @State private var isResolvingPlayback = false
    @State private var playbackRequest = 0
    @State private var playbackGeneration = 0
    @State private var playbackStartMS: Int64 = 0
    @State private var shouldPlay = true
    @State private var isDescriptionExpanded = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            player(fullscreen: false)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(Color.black)
                .clipped()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    metadata
                    Divider().opacity(0.55)
                    channelRow
                    actionRow
                    if let description = normalizedDescription {
                        descriptionCard(description)
                    }
                    if !video.videoID.isEmpty {
                        subtitleSection
                    }
                    Color.clear.frame(height: 64)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .floatingSheetClose("关闭视频详情", action: onClose)
        .accessibilityAction(.escape, onClose)
        .task(id: video.id) { await loadSubtitles() }
        .task(id: captionTranslationRequest) {
            if #available(iOS 26.0, *), captionTranslationRequest > 0 { await translateCaptions() }
        }
        .task(id: playbackRequest) {
            if startsAutomatically || playbackRequest > 0 { await loadPlaybackSource() }
        }
        .appFullScreenCover(isPresented: $isFullscreen, onDismiss: finishFullscreen) {
            fullscreenPlayer
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 8) {
            LocalTranslatedText(
                original: video.title, detail: true, enabled: translatesRSSLocally,
                field: .title, preservesOriginal: true
            )
                .font(.system(size: 20, weight: .bold))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Text([video.publishedLabel, video.durationLabel, "YouTube"]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · "))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 15)
    }

    private var channelRow: some View {
        HStack(spacing: 11) {
            AvatarView(url: video.avatarURL, name: video.channelName, size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(video.channelName).font(.system(size: 15.5, weight: .semibold)).lineLimit(1)
                Text("频道").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("YouTube 打开") { openOriginal() }
                .font(.system(size: 13, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(video.originalURL == nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var actionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                if let url = video.originalURL {
                    ShareLink(item: url) { actionLabel("分享", symbol: "square.and.arrow.up") }
                        .buttonStyle(.plain)
                }
                Button { openOriginal() } label: { actionLabel("原视频", symbol: "arrow.up.right.square") }
                    .buttonStyle(.plain)
                    .disabled(video.originalURL == nil)
                if playbackReady {
                    Button { requestPlayback(at: 0) } label: {
                        actionLabel("重新播放", symbol: "arrow.counterclockwise")
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 14)
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 15)
            .frame(height: 38)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
    }

    private func descriptionCard(_ description: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("简介").font(.system(size: 15, weight: .bold))
            LocalTranslatedText(original: description, detail: isDescriptionExpanded, enabled: translatesRSSLocally)
                .font(.system(size: 14.5))
                .lineSpacing(4)
                .lineLimit(isDescriptionExpanded ? nil : 3)
                .textSelection(.enabled)
            if description.count > 90 {
                Button(isDescriptionExpanded ? "收起" : "展开") {
                    withAnimation(.easeInOut(duration: 0.2)) { isDescriptionExpanded.toggle() }
                }
                .font(.system(size: 13, weight: .semibold))
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 13))
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var subtitleSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("字幕")
                .font(.system(size: 20, weight: .bold))
            if #available(iOS 26.0, *), needsCaptionLanguagePack {
                VideoCaptionLanguageButton { captionTranslationRequest += 1 }
                    .buttonStyle(.bordered)
            }
            if isSubtitlePending {
                Label(subtitleStatus == "loading" ? "正在载入字幕" : "正在准备字幕", systemImage: "captions.bubble")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let subtitleError {
                ContentUnavailableView("字幕载入失败", systemImage: "captions.bubble", description: Text(subtitleError))
            } else if cues.isEmpty {
                ContentUnavailableView("暂无可用字幕", systemImage: "captions.bubble")
            } else if let activeCue {
                Section {
                    subtitleRows(excluding: activeCue.id)
                } header: {
                    currentSubtitleCard(activeCue)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .systemBackground))
                }
            } else {
                subtitleRows(excluding: nil)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 24)
    }

    private func player(fullscreen: Bool) -> some View {
        let isActive = fullscreen == isFullscreenPlayerActive
        let generation = playbackGeneration
        return ZStack(alignment: .topTrailing) {
            if isActive, let playbackSource, !playbackFailed {
                NativeVideoPlayer(
                    source: playbackSource,
                    startsAt: Double(playbackStartMS) / 1_000,
                    autoplays: shouldPlay,
                    onReady: {
                        guard isCurrentPlayer(fullscreen: fullscreen, generation: generation) else { return }
                        playbackReady = true
                    },
                    onFailed: {
                        guard isCurrentPlayer(fullscreen: fullscreen, generation: generation) else { return }
                        playbackFailed = true
                        playbackReady = false
                        playbackError = "视频加载失败，请重试或查看原视频。"
                    },
                    onTime: { seconds in
                        guard isCurrentPlayer(fullscreen: fullscreen, generation: generation) else { return }
                        updatePlaybackTime(seconds)
                    },
                    onPlaybackChange: { playing in
                        guard isCurrentPlayer(fullscreen: fullscreen, generation: generation) else { return }
                        shouldPlay = playing
                    }
                )
                .id(generation)
            }
            if !isActive || !playbackReady {
                videoPoster
            }
            if isActive, playbackReady, showsCaptions, let activeCue {
                VideoCaptionOverlay(text: captionText(for: activeCue), fullscreen: fullscreen)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, fullscreen ? 60 : 50)
                    .allowsHitTesting(false)
            }
            HStack(spacing: 6) {
                if isActive, playbackReady, !cues.isEmpty {
                    playerButton(
                        showsCaptions ? "captions.bubble.fill" : "captions.bubble",
                        label: showsCaptions ? "关闭字幕" : "打开字幕"
                    ) { showsCaptions.toggle() }
                }
                if !fullscreen {
                    playerButton("arrow.up.left.and.arrow.down.right", label: "横屏全屏播放", action: enterFullscreen)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: fullscreen ? .leading : .trailing)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(fullscreen ? "youtube-player-youtube-detail-full" : "youtube-player-youtube-detail-inline")
        .accessibilityValue("\(currentMS / 1_000)")
    }

    private func playerButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.62), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var videoPoster: some View {
        let screen = UIScreen.main
        let request = video.coverURL.map {
            ImageLoader.request(
                for: $0,
                targetSize: ImageLoader.youtubeCardCoverSize(screenWidth: screen.bounds.width),
                scale: screen.scale
            )
        }
        return ZStack {
            Color.black.overlay {
                CachedImageContent(request: request) { image, _ in
                    if let image { Image(uiImage: image).resizable().scaledToFill() }
                }
            }
            LinearGradient(colors: [.black.opacity(0.08), .black.opacity(0.42)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 10) {
                Button { requestPlayback(at: playbackPositionMS) } label: {
                    Group {
                        if isWaitingForPlayback {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: playbackFailed ? "arrow.clockwise" : "play.fill")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 62, height: 62)
                    .background(.black.opacity(0.68), in: Circle())
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isWaitingForPlayback)
                .accessibilityLabel(isWaitingForPlayback ? "正在解析视频" : (playbackFailed ? "重新加载视频" : "播放视频"))

                if isWaitingForPlayback {
                    Text(isResolvingPlayback ? "正在解析视频，可先阅读下方字幕" : "正在加载视频…")
                        .font(.caption)
                } else if let playbackError {
                    Text(playbackError)
                        .font(.caption)
                        .lineLimit(2)
                }
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
        }
        .clipped()
    }

    private var isWaitingForPlayback: Bool {
        isResolvingPlayback || (playbackSource != nil && !playbackReady && !playbackFailed)
    }

    private var fullscreenPlayer: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            player(fullscreen: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
        .videoFullscreenClose()
        .statusBarHidden()
        .appPresentationBackground(.black)
        .onAppear { AppOrientationController.shared.setVideoFullscreen(true) }
    }

    @ViewBuilder private func subtitleRows(excluding cueID: VideoSubtitleCue.ID?) -> some View {
        ForEach(cues.filter { $0.id != cueID }) { cue in
            let text = captionText(for: cue)
            Button { seek(to: cue) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(timeLabel(for: cue.startMS))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 46, alignment: .leading)
                    Text(text)
                        .font(.system(size: 16))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 10)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("跳转到 \(timeLabel(for: cue.startMS))，\(text)")
            Divider()
        }
    }

    private func currentSubtitleCard(_ cue: VideoSubtitleCue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("正在播放 · \(timeLabel(for: cue.startMS))")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(captionText(for: cue))
                .font(.system(size: 16, weight: .medium))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var activeCue: VideoSubtitleCue? { cues.caption(at: currentMS) }
    private var isSubtitlePending: Bool { ["loading", "pending", "processing", "extracting", "queued"].contains(subtitleStatus) }
    private var normalizedDescription: String? {
        guard let value = video.description?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, value != video.title else { return nil }
        return value
    }

    private func captionText(for cue: VideoSubtitleCue) -> String {
        translatedCaptions[cue.id] ?? cue.text
    }

    private func updatePlaybackTime(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        let nextMS = Int64(seconds * 1_000)
        playbackPositionMS = nextMS
        guard nextMS / 1_000 != currentMS / 1_000
            || cues.caption(at: nextMS)?.id != activeCue?.id else { return }
        currentMS = nextMS
    }

    private func seek(to cue: VideoSubtitleCue) {
        requestPlayback(at: cue.startMS)
    }

    private func requestPlayback(at milliseconds: Int64) {
        currentMS = milliseconds
        playbackPositionMS = milliseconds
        playbackStartMS = milliseconds
        playbackReady = false
        playbackFailed = false
        playbackError = nil
        shouldPlay = true
        playbackGeneration += 1
        playbackRequest += 1
    }

    private func loadPlaybackSource() async {
        guard playbackSource == nil else { return }
        let request = playbackRequest
        guard let url = video.originalURL else {
            playbackFailed = true
            playbackError = "此视频暂时无法在应用内播放。"
            return
        }
        isResolvingPlayback = true
        defer {
            if request == playbackRequest { isResolvingPlayback = false }
        }
        do {
            let source = try await YouTubePlaybackSourceCache.shared.source(
                url: url, title: video.title, baseURL: ServerConfiguration.currentURL
            )
            try Task.checkCancellation()
            guard request == playbackRequest else { return }
            playbackSource = source
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request == playbackRequest else { return }
            playbackFailed = true
            playbackError = NetworkErrorPresentation.message(for: error)
        }
    }

    private func enterFullscreen() {
        transferPlayback(fullscreen: true)
        isFullscreen = true
    }

    private func finishFullscreen() {
        AppOrientationController.shared.setVideoFullscreen(false)
        transferPlayback(fullscreen: false)
    }

    private func transferPlayback(fullscreen: Bool) {
        playbackStartMS = playbackPositionMS
        playbackReady = false
        playbackGeneration += 1
        isFullscreenPlayerActive = fullscreen
    }

    private func isCurrentPlayer(fullscreen: Bool, generation: Int) -> Bool {
        fullscreen == isFullscreenPlayerActive && generation == playbackGeneration
    }

    private func openOriginal() {
        if let url = video.originalURL { openURL(url) }
    }

    private func timeLabel(for milliseconds: Int64) -> String {
        let totalSeconds = max(0, milliseconds / 1_000)
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%02d:%02d", minutes, seconds)
    }

    private func loadSubtitles() async {
        guard !video.videoID.isEmpty else { return }
        let client = APIClient(baseURL: ServerConfiguration.currentURL)
        subtitleStatus = "loading"
        subtitleError = nil
        cues = []
        translatedCaptions = [:]
        needsCaptionLanguagePack = false
        captionTranslationRequest += 1
        for attempt in 0..<5 {
            do {
                let payload = try await client.fetchYouTubeSubtitles(videoID: video.videoID)
                guard !Task.isCancelled else { return }
                cues = (payload.cues ?? []).sorted { $0.startMS < $1.startMS }
                subtitleStatus = payload.status
                if !cues.isEmpty {
                    captionTranslationRequest += 1
                    return
                }
                if payload.status == "ready" || payload.status == "unavailable" { return }
                guard attempt < 4 else { return }
                try await Task.sleep(for: .seconds(2))
            } catch is CancellationError {
                return
            } catch {
                subtitleStatus = "failed"
                subtitleError = error.localizedDescription
                return
            }
        }
    }

    @available(iOS 26.0, *)
    private func translateCaptions() async {
        let sample = cues.prefix(60).map(\.text).joined(separator: " ").prefix(1_500)
        guard LocalTranslatedText.sourceLanguage(String(sample)) == "en" else { return }
        let request = captionTranslationRequest
        do {
            let translations = try await EnglishVideoCaptionTranslation.translate(cues)
            guard !Task.isCancelled, request == captionTranslationRequest else { return }
            translatedCaptions = translations
            needsCaptionLanguagePack = false
        } catch TranslationError.notInstalled {
            if !Task.isCancelled, request == captionTranslationRequest { needsCaptionLanguagePack = true }
        } catch {
            // Source captions can still be read when on-device translation is unavailable.
        }
    }
}
