import AVKit
import Observation
import SwiftUI
import UIKit

struct RetailInvestorView: View {
    private enum Platform: String, CaseIterable {
        case douyin = "抖音"
        case xiaohongshu = "小红书"
    }

    static let closeClearance: CGFloat = 60
    private static let estimatedPlatformPickerHeight: CGFloat = 70
    private static let estimatedHeaderHeight: CGFloat = 80
    private static let estimatedEmptyHeight: CGFloat = 130
    private static let estimatedNotesHeight: CGFloat = 160

    let store: InvestorMoodStore
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var platform: Platform = .douyin
    @State private var selectedID: InvestorMoodAuthor.ID?
    @State private var selectedVideo: InvestorMoodItem?
    @State private var platformPickerHeight: CGFloat?
    @State private var headerHeights: [InvestorMoodAuthor.ID: CGFloat] = [:]
    @State private var emptyHeight: CGFloat?
    @State private var notesHeight: CGFloat?
    @State private var listHeights: [InvestorMoodAuthor.ID: CGFloat] = [:]

    static func initialContentHeight(for author: InvestorMoodAuthor?) -> CGFloat {
        guard let author else { return estimatedPlatformPickerHeight + estimatedEmptyHeight }
        return estimatedPlatformPickerHeight + estimatedHeaderHeight
            + CGFloat(author.videos.count) * InvestorMoodVideoRow.minimumHeight + closeClearance
    }

    private var selectedIndex: Int {
        store.authors.firstIndex { $0.id == selectedID } ?? 0
    }

    var body: some View {
        let authors = store.authors
        let author = authors.isEmpty ? nil : authors[selectedIndex]
        let showsDouyin = platform == .douyin
        VStack(spacing: 0) {
            platformPicker
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded(.up) }) {
                    platformPickerHeight = $0
                }

            ZStack(alignment: .top) {
                douyinContent(author)
                    .opacity(showsDouyin ? 1 : 0)
                    .allowsHitTesting(showsDouyin)
                    .accessibilityHidden(!showsDouyin)

                XiaohongshuMoodView(isActive: !showsDouyin, store: store.xiaohongshu) {
                    notesHeight = $0
                }
                .opacity(showsDouyin ? 0 : 1)
                .allowsHitTesting(!showsDouyin)
                .accessibilityHidden(showsDouyin)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .appPresentationContentHeight(
            (platformPickerHeight ?? Self.estimatedPlatformPickerHeight)
                + (showsDouyin ? douyinHeight(for: author) : notesHeight ?? Self.estimatedNotesHeight)
        )
        .background(InvestmentDesign.surface)
        .floatingSheetClose("关闭散户观点", action: onClose)
        .accessibilityAction(.escape) { onClose() }
        .task {
            await store.refreshInvestorMood()
        }
        .onChange(of: store.authors.map(\.id)) { _, ids in
            if let selectedID, !ids.contains(selectedID) {
                self.selectedID = ids.first
            }
        }
        .appSheet(item: $selectedVideo) { item in
            InvestorMoodVideoDetailSheet(item: item)
        }
    }

    private var platformPicker: some View {
        HStack(spacing: 4) {
            ForEach(Platform.allCases, id: \.self) { option in
                let isSelected = platform == option
                Button {
                    platform = option
                } label: {
                    Text(option.rawValue)
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? ResearchDesign.accent : .secondary)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(isSelected ? ResearchDesign.selection : .clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier(option == .douyin ? "retail-investor-douyin" : "retail-investor-xiaohongshu")
            }
        }
        .padding(4)
        .background(ResearchDesign.fill, in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: TodayBriefStyle.maximumCardWidth)
        .padding(.horizontal, TodayBriefStyle.horizontalInset)
        .padding(.top, 14)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func douyinContent(_ author: InvestorMoodAuthor?) -> some View {
        if let author {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    authorHeader(author)
                    if let message = store.investorMoodErrorMessage {
                        Button {
                            Task { await store.refreshInvestorMood(force: true) }
                        } label: {
                            Label(store.isLoadingInvestorMood ? "正在更新今日视频" : "\(message) · 重试", systemImage: "arrow.clockwise")
                                .font(.caption)
                                .frame(minHeight: 44)
                        }
                        .disabled(store.isLoadingInvestorMood)
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded(.up) }) {
                    headerHeights[author.id] = $0
                }
                .id(author.id)
                pager
            }
        } else {
            emptyState
        }
    }

    private func douyinHeight(for author: InvestorMoodAuthor?) -> CGFloat {
        guard let author else { return emptyHeight ?? Self.estimatedEmptyHeight }
        let listHeight = listHeights[author.id] ?? CGFloat(author.videos.count) * InvestorMoodVideoRow.minimumHeight
            + Self.closeClearance
        return (headerHeights[author.id] ?? Self.estimatedHeaderHeight) + listHeight
    }

    private func authorHeader(_ author: InvestorMoodAuthor) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(author.nickname)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("今日 \(author.videos.count) 条视频")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if store.authors.count > 1 {
                HStack(spacing: 0) {
                    authorButton("chevron.backward", label: "上一位博主", offset: -1)
                    authorButton("chevron.forward", label: "下一位博主", offset: 1)
                }
            }
        }
        .frame(maxWidth: TodayBriefStyle.maximumCardWidth)
        .padding(.horizontal, TodayBriefStyle.horizontalInset)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private func authorButton(_ symbol: String, label: String, offset: Int) -> some View {
        Button {
            advance(by: offset)
        } label: {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!store.authors.indices.contains(selectedIndex + offset))
        .accessibilityLabel(label)
    }

    private var pager: some View {
        GeometryReader { viewport in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(store.authors) { author in
                        InvestorMoodAuthorPage(author: author) {
                            selectedVideo = $0
                        } onHeightChange: {
                            listHeights[author.id] = $0
                        }
                        .containerRelativeFrame(.horizontal)
                        .frame(height: viewport.size.height)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $selectedID, anchor: .center)
            .scrollBounceBehavior(.basedOnSize)
        }
        .accessibilityIdentifier("retail-investor-pager")
    }

    private var emptyState: some View {
        ScrollView {
            Group {
                if store.isLoadingInvestorMood || (store.investorMoodErrorMessage == nil && !store.hasTodaysBoard) {
                    ProgressView("正在读取今日视频")
                } else if let message = store.investorMoodErrorMessage {
                    VStack(spacing: 4) {
                        Text(message)
                        Button("重试") {
                            Task { await store.refreshInvestorMood(force: true) }
                        }
                        .frame(minHeight: 44)
                    }
                } else {
                    Text("暂无今日视频")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(20)
            .padding(.bottom, Self.closeClearance)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded(.up) }) {
                emptyHeight = $0
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func advance(by offset: Int) {
        let destination = selectedIndex + offset
        guard store.authors.indices.contains(destination) else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
            selectedID = store.authors[destination].id
        }
    }
}

struct InvestorMoodAuthor: Identifiable {
    let id: String
    let nickname: String
    let videos: [InvestorMoodItem]
}

private struct InvestorMoodAuthorPage: View {
    let author: InvestorMoodAuthor
    let onSelect: (InvestorMoodItem) -> Void
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        ScrollView {
            // Measure the full list so paging and scrolling cannot change its fitted height.
            VStack(spacing: 0) {
                ForEach(author.videos) { video in
                    InvestorMoodVideoRow(item: video) { onSelect(video) }
                    if video.id != author.videos.last?.id {
                        Divider()
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(maxWidth: TodayBriefStyle.maximumCardWidth)
            .padding(.horizontal, TodayBriefStyle.horizontalInset)
            .frame(maxWidth: .infinity)
            .padding(.bottom, RetailInvestorView.closeClearance)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded(.up) }, action: onHeightChange)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("retail-investor-author-\(author.id)")
    }
}

private extension InvestorMoodItem {
    var coverImageRequest: ImageLoader.Request? {
        coverPlaybackURL.map {
            ImageLoader.request(for: $0, targetSize: CGSize(width: 180, height: 240), scale: UIScreen.main.scale)
        }
    }
}

private struct InvestorMoodVideoRow: View {
    private static let coverHeight: CGFloat = 72
    private static let verticalPadding: CGFloat = 10
    static let minimumHeight = coverHeight + verticalPadding * 2

    let item: InvestorMoodItem
    let onSelect: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    thumbnail
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.description.nonEmpty ?? "抖音视频")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("\(InvestorMoodFormat.compactRelativeTime(item.createdAt)) · \(item.label)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(item.directPlaybackURL == nil ? "查看视频信息和解读" : "播放视频并查看解读")

            InvestorMoodOriginalVideoButton(url: item.douyinAppVideoURL)
        }
        .padding(.vertical, Self.verticalPadding)
        .accessibilityIdentifier("retail-investor-card-\(item.id)")
    }

    private var thumbnail: some View {
        CachedImageContent(request: item.coverImageRequest) { image, _ in
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                InvestmentDesign.secondarySurface
            }
        }
        .frame(width: 56, height: Self.coverHeight)
        .clipped()
        .overlay {
            if item.directPlaybackURL != nil {
                Image(systemName: "play.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(.black.opacity(0.55), in: Circle())
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct InvestorMoodOriginalVideoButton: View {
    let url: URL?
    @State private var showsDouyinOpenFailure = false

    var body: some View {
        Button {
            guard let url else { return }
            Task {
                let opened = await UIApplication.shared.open(url, options: [:])
                showsDouyinOpenFailure = !opened
            }
        } label: {
            Image("TikTokMark")
                .resizable()
                .scaledToFit()
                .frame(width: 19, height: 19)
                .opacity(url == nil ? 0.35 : 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .accessibilityLabel(url == nil ? "抖音原视频暂不可用" : "打开抖音原视频")
        .accessibilityIdentifier("retail-investor-open-douyin")
        .alert("无法打开抖音 App", isPresented: $showsDouyinOpenFailure) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("请确认抖音 App 已安装且可用。")
        }
    }
}

struct InvestorMoodVideoDetailSheet: View {
    let item: InvestorMoodItem
    @Environment(\.dismissAppModal) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var playback = InvestorMoodPlayback()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if item.directPlaybackURL != nil {
                        ZStack {
                            VideoPlayer(player: playback.player)

                            if playback.phase != .ready {
                                loadingCover
                                    .transition(.opacity)
                            }
                        }
                        .aspectRatio(9 / 16, contentMode: .fit)
                        .frame(maxWidth: 240)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .frame(maxWidth: .infinity, alignment: .center)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(item.nickname)
                                .font(.headline)
                            Spacer()
                            Text(InvestorMoodFormat.relativeTime(item.createdAt))
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            InvestorMoodOriginalVideoButton(url: item.douyinAppVideoURL)
                        }
                        Text(item.description.nonEmpty ?? "散户观点视频")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if let analysis = item.analysis.nonEmpty {
                        readingSection(item.analysisSource.nonEmpty == nil ? "解读状态" : "AI 解读", text: analysis)
                    }
                    readingSection("视频字幕", text: item.transcript.nonEmpty ?? "当前视频暂无可用字幕")
                }
                .padding(16)
                .padding(.bottom, 48)
            }
            .toolbar(.hidden, for: .navigationBar)
            .floatingSheetClose("关闭视频详情", action: close)
        }
        .accessibilityAction(.escape, close)
        .onChange(of: item.id, initial: true) {
            if scenePhase == .background { playback.stop() } else { playback.start(item) }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)
                .receive(on: DispatchQueue.main)
        ) { notification in
            if let failed = notification.object as? AVPlayerItem { playback.failed(failed) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)) { note in
            guard let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: reason) == .oldDeviceUnavailable else { return }
            playback.pause()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)) { note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: type) == .began else { return }
            playback.pause()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { playback.pause() }
        }
        .onDisappear { playback.stop() }
    }

    private func close() {
        playback.stop()
        dismiss?()
    }

    private func readingSection(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.body)
                .lineSpacing(5)
                .textSelection(.enabled)
        }
    }

    private var loadingCover: some View {
        ZStack {
            Color.black
            CachedImageContent(request: item.coverImageRequest) { image, _ in
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()

            LinearGradient(
                colors: [.black.opacity(0.05), .black.opacity(0.5)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 10) {
                switch playback.phase {
                case .failed:
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 28, weight: .medium))
                    Text("视频暂时无法加载")
                        .font(.system(size: 13, weight: .semibold))
                    Button("重试") {
                        playback.start(item)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white.opacity(0.22))
                case .idle:
                    Button("播放视频", systemImage: "play.fill") { playback.start(item) }
                        .buttonStyle(.bordered)
                case .loading:
                    ProgressView()
                        .tint(.white)
                    Text("视频加载中")
                        .font(.system(size: 12, weight: .semibold))
                case .ready:
                    EmptyView()
                }
            }
            .foregroundStyle(.white)
        }
    }

}

@MainActor
private final class InvestorMoodPlayback: ObservableObject {
    enum Phase { case idle, loading, ready, failed }
    @Published private(set) var phase: Phase = .idle
    let player = AVPlayer()
    private var directURL: URL?
    private var statusObservation: NSKeyValueObservation?
    private var timeout: Task<Void, Never>?

    func start(_ source: InvestorMoodItem) {
        stop()
        guard let direct = source.directPlaybackURL else { return }
        let first = source.playbackURL ?? direct
        directURL = direct != first ? direct : nil
        prepare(first)
    }

    private func prepare(_ url: URL) {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 1
        phase = .loading
        player.replaceCurrentItem(with: item)
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async { [weak self] in self?.statusChanged(item) }
        }
        timeout = Task { [weak self, weak item] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, let item else { return }
            if item.status == .readyToPlay { statusChanged(item) } else { failed(item) }
        }
        player.play()
    }

    private func statusChanged(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            timeout?.cancel()
            timeout = nil
            directURL = nil
            withAnimation(.easeOut(duration: 0.18)) { phase = .ready }
        case .failed: failed(item)
        default: break
        }
    }

    func failed(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        let next = directURL
        stop()
        if let next {
            prepare(next)
        } else {
            phase = .failed
        }
    }

    func pause() {
        if phase == .loading { stop() } else { player.pause() }
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        statusObservation = nil
        directURL = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        phase = .idle
    }
}

@MainActor
@Observable
final class InvestorMoodStore {
    private(set) var investorMoodErrorMessage: String?
    private(set) var isLoadingInvestorMood = false
    private var boardDay: DateInterval?
    private var loadedAuthors: [InvestorMoodAuthor] = []
    private var investorMoodLoadedAt: Date?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    private let investorMoodLoader: () async throws -> InvestorMoodBoard
    private let service: MarketService
    let xiaohongshu: XiaohongshuMoodStore

    var authors: [InvestorMoodAuthor] {
        guard hasTodaysBoard else { return [] }
        return loadedAuthors
    }

    var hasTodaysBoard: Bool {
        let now = Date.now
        return boardDay.map { $0.start <= now && now < $0.end } ?? false
    }

    init(
        baseURL: URL = ServerConfiguration.currentURL,
        investorMoodLoader: (() async throws -> InvestorMoodBoard)? = nil
    ) {
        let service = MarketService(baseURL: baseURL)
        self.service = service
        self.xiaohongshu = XiaohongshuMoodStore(service: service)
        self.investorMoodLoader = investorMoodLoader ?? { try await service.investorMood(refresh: true) }
    }

    func refreshInvestorMood(force: Bool = false) async {
        guard !Task.isCancelled else { return }
        if let refreshTask { await refreshTask.value; return }
        if !force, hasTodaysBoard, investorMoodErrorMessage == nil, let investorMoodLoadedAt,
           Date().timeIntervalSince(investorMoodLoadedAt) < 60 { return }
        let task = Task { await loadInvestorMood() }
        refreshTask = task
        await task.value
    }

    private func loadInvestorMood() async {
        isLoadingInvestorMood = true
        defer {
            isLoadingInvestorMood = false
            refreshTask = nil
        }
        do {
            let mood = try await investorMoodLoader()
            let now = Date.now
            guard let day = InvestorMoodFormat.shanghaiDay(mood.generatedAt), day.start <= now, now < day.end else {
                investorMoodErrorMessage = "今日视频数据尚未更新"
                return
            }
            let previousIDs = Set(loadedAuthors.lazy.flatMap { $0.videos.lazy.map(\.id) })
            var videosByAuthor = Dictionary(grouping: mood.items, by: \.authorId)
            loadedAuthors = mood.items.compactMap { video in
                videosByAuthor.removeValue(forKey: video.authorId).map { videos in
                    InvestorMoodAuthor(id: video.authorId, nickname: video.nickname, videos: videos)
                }
            }
            boardDay = day
            investorMoodLoadedAt = now
            investorMoodErrorMessage = nil
            Task { await service.prewarmInvestorMoodVideos(mood.items.filter { !previousIDs.contains($0.id) }) }
        } catch is CancellationError {
            return
        } catch {
            investorMoodErrorMessage = NetworkErrorPresentation.message(for: error)
        }
    }

}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private enum InvestorMoodFormat {
    static func shanghaiDay(_ value: String) -> DateInterval? {
        guard let date = isoDate(value) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar.dateInterval(of: .day, for: date)
    }

    static func relativeTime(_ value: String) -> String {
        guard let date = isoDate(value) else { return "时间未知" }
        return date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    static func compactRelativeTime(_ value: String) -> String {
        guard let date = isoDate(value) else { return "时间未知" }
        let seconds = max(Int(Date().timeIntervalSince(date)), 0)
        switch seconds {
        case ..<60:
            return "刚刚"
        case ..<3_600:
            return "\(seconds / 60) 分钟前"
        case ..<86_400:
            return "\(seconds / 3_600) 小时前"
        default:
            return "\(seconds / 86_400) 天前"
        }
    }

    private static func isoDate(_ value: String) -> Date? {
        fractionalISO.date(from: value) ?? standardISO.date(from: value)
    }

    private static let fractionalISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let standardISO = ISO8601DateFormatter()
}
