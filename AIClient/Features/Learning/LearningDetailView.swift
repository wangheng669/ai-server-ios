import AVKit
import Observation
import SwiftUI

struct LearningDetailView: View {
    let topic: LearningTopic
    let repository: LearningContentRepository
    let progressStore: LearningProgressStore
    let position: LearningLessonPosition?
    @Environment(\.dismissAppModal) private var dismissModal
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            if let position {
                VStack(alignment: .leading, spacing: 6) {
                    Label(position.text, systemImage: "chart.line.uptrend.xyaxis")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(KnowledgePagePalette.accent)
                    ProgressView(value: Double(position.progress))
                        .tint(KnowledgePagePalette.accent)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(KnowledgePagePalette.surface)
            }

            if let loaded = repository.topic(id: topic.id), let detail = loaded.detail {
                LearningArticleView(
                    topic: loaded,
                    detail: detail,
                    isCompleted: progressStore.isCompleted(topic.id),
                    onComplete: completeLesson
                )
                .id(loaded.id)
            } else if let errorMessage = repository.errorMessages[topic.id] {
                ContentUnavailableView {
                    Label("内容载入失败", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await repository.load(id: topic.id) } }
                    Button("查看来源") { openURL(topic.url) }
                }
                .frame(maxHeight: .infinity)
            } else {
                LearningDetailPlaceholder(topic: topic)
            }
        }
        .overlay(alignment: .bottomTrailing) { detailActions.padding(12) }
        .background(KnowledgePagePalette.canvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .simultaneousGesture(edgeBackGesture)
        .task(id: topic.id) { await repository.load(id: topic.id) }
    }

    private var detailActions: some View {
        DetailSheetControls(
            closeLabel: "关闭学习详情",
            onClose: { dismissModal?() }
        ) {
            Button { openURL(topic.url) } label: {
                Image(systemName: "safari")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("查看内容来源")
        }
    }

    private func completeLesson() {
        progressStore.markCompleted(topic.id)
        dismissModal?()
    }

    private var edgeBackGesture: some Gesture {
        DragGesture(minimumDistance: 18)
            .onEnded { value in
                let horizontalDistance = value.translation.width
                guard value.startLocation.x <= 28,
                      horizontalDistance >= 72,
                      abs(horizontalDistance) > abs(value.translation.height) else {
                    return
                }
                dismissModal?()
            }
    }
}

private struct LearningDetailPlaceholder: View {
    let topic: LearningTopic

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                lessonLabel

                Text(topic.title)
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 13)
                    .padding(.bottom, 10)

                if !topic.summary.isEmpty {
                    Text(topic.summary)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineSpacing(5)
                        .padding(.bottom, 22)
                }

                ContentLoadingPlaceholder(title: "正在载入本节内容", rowCount: 1)
                    .background(KnowledgePagePalette.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(KnowledgePagePalette.stroke, lineWidth: 0.8)
                    }

                ForEach(0..<4, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.secondary.opacity(0.11))
                        .frame(height: index == 0 ? 25 : 17)
                        .frame(maxWidth: index.isMultiple(of: 2) ? .infinity : 260)
                        .padding(.top, index == 0 ? 30 : 16)
                }
            }
            .frame(maxWidth: 650, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .accessibilityLabel("正在读取课程内容")
    }

    private var lessonLabel: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(KnowledgePagePalette.accent)
                .frame(width: 7, height: 7)
            Text(topic.category)
            Text("·")
            Text("正在载入")
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(KnowledgePagePalette.accent)
    }
}

private struct LearningArticleView: View {
    let topic: LearningTopic
    let detail: LearningDetail
    let isCompleted: Bool
    let onComplete: () -> Void
    @State private var playbackState = LearningCourseVideo.PlaybackState.idle
    @State private var imageSelection: ImageGallerySelection?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                lessonMasthead

                if objectiveText != detail.subtitle.trimmingCharacters(in: .whitespacesAndNewlines) {
                    lessonObjective.padding(.top, 20)
                }

                let examples = detail.uniqueCompanyExamples
                if !examples.isEmpty {
                    LearningCompanyExamplesView(examples: examples)
                        .padding(.top, 24)
                        .padding(.bottom, 28)
                }

                if let references = detail.videoReferences, !references.isEmpty {
                    LearningExternalVideoSection(reference: references[0])
                        .padding(.bottom, 28)
                }

                if let videoURL = topic.mediaURL(detail.videoURLValue) {
                    LearningCourseVideo(
                        url: videoURL, posterURL: topic.imageURL(detail.videoPosterURLValue),
                        sourcePage: topic.url, playbackState: $playbackState
                    )
                    .padding(.bottom, 28)
                }

                ForEach(detail.blocks.indices, id: \.self) { index in
                    LearningBlockView(
                        topic: topic,
                        block: detail.blocks[index],
                        headingNumber: detail.headingNumbers[index],
                        onOpenImage: { preview in openImage(at: index, preview: preview) }
                    )
                }

                finishSection
                    .padding(.top, 18)

                Text("内容来源：富途学习中心")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 18)
                    .padding(.bottom, 92)
            }
            .frame(maxWidth: 650, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("learning-article-scroll")
        .imageGallery(item: $imageSelection)
        .onDisappear { playbackState = .idle }
    }

    private func openImage(at blockIndex: Int, preview: UIImage?) {
        let images = detail.imageBlockIndices.compactMap { index in
            topic.imageURL(detail.blocks[index].imageURLValue).map { (blockIndex: index, url: $0) }
        }
        guard let selected = images.firstIndex(where: { $0.blockIndex == blockIndex }) else { return }
        imageSelection = ImageGallerySelection(documentPageURLs: images.map(\.url), initialIndex: selected, preview: preview)
    }

    private var lessonMasthead: some View {
        VStack(alignment: .leading, spacing: 9) {
            lessonLabel
            Text(detail.title)
                .font(.largeTitle.weight(.bold))
                .lineSpacing(3)
                .accessibilityAddTraits(.isHeader)
            if !detail.subtitle.isEmpty {
                Text(detail.subtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
            }
            metadata
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(KnowledgePagePalette.accent.opacity(0.08), in: .rect(cornerRadius: 16))
    }

    private var lessonLabel: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(KnowledgePagePalette.accent)
                .frame(width: 7, height: 7)
            Text(topic.category)
            Text("·")
            Text(durationText)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(KnowledgePagePalette.accent)
    }

    private var metadata: some View {
        HStack(spacing: 7) {
            if !detail.viewsText.isEmpty {
                Image(systemName: "person.2")
                    .font(.system(size: 11, weight: .medium))
                Text("\(detail.viewsText) 人学过")
            }
            if !displayDate.isEmpty {
                Text("·")
                Text(displayDate)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }

    private var lessonObjective: some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: "scope")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(KnowledgePagePalette.accent)
                .frame(width: 34, height: 34)
                .background(KnowledgePagePalette.accent.opacity(0.10), in: Circle())

            VStack(alignment: .leading, spacing: 6) {
                Text("本节目标")
                    .font(.system(size: 14, weight: .semibold))
                Text(objectiveText)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
            }

            Spacer(minLength: 0)
        }
        .padding(15)
        .background(KnowledgePagePalette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(KnowledgePagePalette.stroke, lineWidth: 0.8)
        }
    }

    private var finishSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isCompleted ? "本节已完成" : "学习进度")
                        .font(.headline)
                }
                Spacer()
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(KnowledgePagePalette.hero, in: Circle())
            }

            Button {
                onComplete()
            } label: {
                HStack {
                    Text(isCompleted ? "返回学习路径" : "完成本节")
                    Spacer()
                    Image(systemName: isCompleted ? "arrow.right" : "checkmark")
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 48)
                .background(
                    KnowledgePagePalette.hero,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(KnowledgePagePalette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(KnowledgePagePalette.stroke, lineWidth: 0.8)
        }
    }

    private var objectiveText: String {
        if !topic.summary.isEmpty { return topic.summary.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !detail.subtitle.isEmpty { return detail.subtitle }
        return "理解这一概念的含义、适用场景与常见误区。"
    }

    private var durationText: String {
        guard let seconds = detail.videoDuration, seconds > 0 else { return "图文课程" }
        let minutes = max(1, Int(ceil(Double(seconds) / 60)))
        return "\(minutes) 分钟"
    }

    private var displayDate: String {
        if let seconds = TimeInterval(detail.updatedAt), seconds > 1_000_000_000 {
            return Date(timeIntervalSince1970: seconds)
                .formatted(.dateTime.year().month().day())
        }
        return detail.updatedAt
    }
}

private struct LearningCourseVideo: View {
    let url: URL
    let posterURL: URL?
    let sourcePage: URL

    enum PlaybackState { case idle, loading, playing, failed }
    @Binding var playbackState: PlaybackState
    @State private var playbackGeneration = 0
    @State private var playbackSeconds = 0

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black)
            if playbackState == .loading || playbackState == .playing {
                NativeVideoPlayer(
                    source: VideoPlaybackSource(
                        url: url,
                        label: nil,
                        httpHeaders: ["Referer": sourcePage.absoluteString]
                    ),
                    onReady: { playbackState = .playing },
                    onFailed: { playbackState = .failed },
                    onTime: { seconds in
                        let value = Int(seconds)
                        if value != playbackSeconds { playbackSeconds = value }
                    }
                )
                .id(playbackGeneration)
            }
            if playbackState != .playing {
                Color.black.overlay {
                    if let posterURL {
                        GeometryReader { geometry in
                            RemoteImage(url: posterURL, targetWidth: geometry.size.width, height: geometry.size.height)
                        }
                    }
                }
                Color.black.opacity(0.5)
                VStack(spacing: 10) {
                    if playbackState == .loading {
                        ProgressView("正在加载课程视频…").tint(.white)
                    } else {
                        if playbackState == .failed {
                            Text("课程视频暂时无法播放")
                                .font(.headline)
                            Text("视频源加载失败，请重试或查看内容来源。")
                                .font(.caption)
                        }
                        Button {
                            playbackSeconds = 0
                            playbackGeneration += 1
                            playbackState = .loading
                        } label: {
                            Label(playbackState == .failed ? "重试课程视频" : "播放课程视频",
                                  systemImage: playbackState == .failed ? "arrow.clockwise" : "play.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .padding(14)
                                .background(KnowledgePagePalette.hero, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(16)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("learning-course-player")
        .accessibilityValue("\(playbackSeconds)")
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(alignment: .topLeading) {
            Text("课程视频")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(10)
        }
    }
}

private struct LearningExternalVideoSection: View {
    let reference: LearningVideoReference
    @Environment(\.openURL) private var openURL
    @Environment(\.displayScale) private var displayScale
    private let coverSize = CGSize(width: 132, height: 132)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(KnowledgePagePalette.accent)
                    .frame(width: 28, height: 2)
                Text("换一种方式理解")
                    .font(.system(size: 18, weight: .bold, design: .serif))
                Spacer(minLength: 0)
            }

            Button {
                if let url = reference.watchURL {
                    openURL(url)
                }
            } label: {
                HStack(spacing: 0) {
                    videoCover
                        .frame(width: coverSize.width, height: coverSize.height)
                        .clipped()

                    VStack(alignment: .leading, spacing: 8) {
                        Text(reference.creator)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(KnowledgePagePalette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(KnowledgePagePalette.accent.opacity(0.10), in: Capsule())

                        Text(reference.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        Text("相关片段 · \(reference.clipDurationText)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        Spacer(minLength: 0)

                        HStack(spacing: 4) {
                            Text(reference.platform == "bilibili" ? "B站观看" : "观看视频")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(KnowledgePagePalette.accent)
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 132)
                .background(KnowledgePagePalette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(KnowledgePagePalette.accent.opacity(0.22), lineWidth: 0.9)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("在B站观看\(reference.creator)的视频：\(reference.title)")

            let items = reference.recommendationItems
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Text("看视频时重点关注")
                        .font(.system(size: 13, weight: .semibold))
                    ForEach(items.indices, id: \.self) { index in
                        HStack(alignment: .top, spacing: 9) {
                            Circle()
                                .fill(KnowledgePagePalette.accent)
                                .frame(width: 5, height: 5)
                                .padding(.top, 6)
                            Text(items[index])
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineSpacing(3)
                        }
                    }
                }
                .padding(.horizontal, 3)
            }
        }
    }

    private var videoCover: some View {
        let request = reference.coverURL.map { ImageLoader.request(for: $0, targetSize: coverSize, scale: displayScale) }
        return CachedImageContent(request: request) { image, _ in
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .overlay {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.20)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            } else {
                KnowledgePagePalette.accent.opacity(0.10)
            }
        }
        .overlay {
            Image(systemName: "play.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(.black.opacity(0.62), in: Circle())
                .overlay {
                    Circle().stroke(.white.opacity(0.72), lineWidth: 1)
                }
        }
    }
}

private struct LearningCompanyExamplesView: View {
    let examples: [LearningCompanyExample]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(KnowledgePagePalette.accent)
                    .frame(width: 28, height: 2)
                Text("公司案例")
                    .font(.system(size: 18, weight: .bold, design: .serif))
                Text("把概念放进经营现场")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            ForEach(examples) { example in
                VStack(alignment: .leading, spacing: 15) {
                    HStack(spacing: 11) {
                        Text(monogram(for: example.company))
                            .font(.system(size: 14, weight: .bold, design: .serif))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(KnowledgePagePalette.hero, in: Circle())

                        VStack(alignment: .leading, spacing: 3) {
                            Text(example.company)
                                .font(.system(size: 16, weight: .semibold))
                            if let ticker = example.ticker, !ticker.isEmpty {
                                Text(ticker)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(KnowledgePagePalette.accent)
                            }
                        }
                    }

                    exampleSection(title: "公司情况", text: example.situation)

                    Divider().opacity(0.55)

                    exampleSection(title: "理解关键", text: example.connection)

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.top, 1)
                        Text(example.caution)
                            .font(.system(size: 11))
                            .lineSpacing(3)
                    }
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Divider() }
                .accessibilityIdentifier("learning-company-example")
            }
        }
    }

    private func exampleSection(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(KnowledgePagePalette.accent)
            Text(text)
                .font(.system(size: 15))
                .lineSpacing(5)
                .foregroundStyle(.primary)
        }
    }

    private func monogram(for company: String) -> String {
        String(company.prefix(1))
    }
}

private struct LearningBlockView: View {
    @Environment(\.displayScale) private var displayScale
    let topic: LearningTopic
    let block: LearningBlock
    let headingNumber: Int?
    let onOpenImage: (UIImage?) -> Void

    var body: some View {
        switch block.type {
        case "heading":
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                if let headingNumber {
                    Text(String(format: "%02d", headingNumber))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(KnowledgePagePalette.accent)
                }
                Text(block.text ?? "")
                    .font(block.level == 1 ? .title2.weight(.bold) : .title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.top, 22)
            .padding(.bottom, 14)

        case "paragraph":
            Text(block.text ?? "")
                .font(.body)
                .lineSpacing(8)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .padding(.bottom, 18)

        case "list":
            VStack(alignment: .leading, spacing: 13) {
                let items = block.items ?? []
                ForEach(items.indices, id: \.self) { index in
                    HStack(alignment: .top, spacing: 11) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(KnowledgePagePalette.accent)
                            .frame(width: 21, height: 21)
                            .background(KnowledgePagePalette.accent.opacity(0.10), in: Circle())
                        Text(items[index])
                            .font(.system(size: 16))
                            .lineSpacing(6)
                    }
                }
            }
            .padding(15)
            .background(KnowledgePagePalette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(KnowledgePagePalette.stroke, lineWidth: 0.8)
            }
            .padding(.bottom, 20)

        case "image":
            if let url = topic.imageURL(block.imageURLValue) {
                KnowledgePagePalette.surface
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay {
                        GeometryReader { geometry in
                            let request = ImageLoader.request(
                                for: url, targetSize: geometry.size, scale: displayScale
                            )
                            CachedImageContent(request: request) { image, finished in
                                Button { onOpenImage(image) } label: {
                                    ZStack {
                                        if let image {
                                            Image(uiImage: image).resizable().scaledToFit()
                                        } else if finished {
                                            ContentUnavailableView("图片暂不可用", systemImage: "photo")
                                        } else {
                                            ProgressView()
                                        }
                                    }
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(block.alt ?? "查看配图")
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.vertical, 10)
            } else {
                ContentUnavailableView("图片暂不可用", systemImage: "photo")
                    .frame(height: 160)
                    .padding(.vertical, 10)
            }

        default:
            EmptyView()
        }
    }
}
