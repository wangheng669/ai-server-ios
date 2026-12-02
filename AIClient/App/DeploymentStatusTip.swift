import Combine
import SwiftUI

struct DeploymentStatusSnapshot: Equatable {
    enum Phase: Equatable {
        case running(progress: Double)
        case succeeded
        case failed
    }

    let phase: Phase
    let commit: String
    let updatedAt: Date
    let stage: String?

    init(phase: Phase, commit: String, updatedAt: Date = Date(), stage: String? = nil) {
        self.phase = phase
        self.commit = commit
        self.updatedAt = updatedAt
        self.stage = stage
    }

    init?(message: DeploymentStatusMessage) {
        guard let date = Self.date(from: message.updatedAt) else { return nil }
        switch message.phase {
        case "running":
            guard message.progress.isFinite, (0...1).contains(message.progress) else { return nil }
            phase = .running(progress: message.progress)
        case "succeeded": phase = .succeeded
        case "failed": phase = .failed
        default: return nil
        }
        commit = String(message.commit.prefix(7))
        updatedAt = date
        stage = message.stage
    }

    var identity: String {
        "\(commit)-\(updatedAt.timeIntervalSince1970)-\(stage ?? "")-\(title)"
    }

    var completionIdentity: String {
        "\(commit)-\(stage ?? "")"
    }

    var expiresAt: Date {
        switch phase {
        case .running: updatedAt.addingTimeInterval(30 * 60)
        case .succeeded, .failed: updatedAt.addingTimeInterval(10 * 60)
        }
    }

    func isVisible(at date: Date = Date()) -> Bool {
        date >= updatedAt.addingTimeInterval(-60) && date < expiresAt
    }

    private static func date(from value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    var title: String {
        switch phase {
        case .running: "自动更新"
        case .succeeded: "交付完成"
        case .failed: "更新失败"
        }
    }

    var detail: String {
        switch phase {
        case let .running(progress): "\(runningStageTitle) · \(Int(progress * 100))%"
        case .succeeded:
            switch stage {
            case "installed", "installed-locally", "installed-local-fallback": "新版已安装到交付设备"
            case "published-pending-install": "已发布，等待安装"
            case "published-no-app-change": "代码已发布，无需更新 App"
            case "published-local-fallback": "代码已发布"
            default: "交付流程已完成"
            }
        case .failed:
            switch stage {
            case "merge-failed": "代码合并或合并验证未完成"
            case "build-failed": "App 构建未完成"
            case "install-failed": "未能安装到此 iPhone"
            default: "自动更新未完成"
            }
        }
    }

    private var runningStageTitle: String {
        switch stage {
        case "merging": "正在合并代码"
        case "merge-testing": "正在验证合并"
        case "publishing": "正在发布更新"
        case "testing": "正在运行测试"
        case "building": "正在构建 App"
        case "waiting-for-installer": "正在等待安装设备"
        case "waiting-for-device": "正在等待 iPhone 连接"
        case "downloading": "正在下载安装包"
        case "signing": "正在签名"
        case "installing": "正在安装到 iPhone"
        default: "正在准备更新"
        }
    }

    var progress: Double {
        switch phase {
        case let .running(progress): progress
        case .succeeded: 1
        case .failed: 0
        }
    }

    var tint: Color {
        switch phase {
        case .running: .blue
        case .succeeded: .green
        case .failed: .red
        }
    }
}

struct DeploymentStatusMessage: Decodable {
    let phase: String
    let stage: String?
    let progress: Double
    let commit: String
    let updatedAt: String
}

private struct DeploymentStatusResponse: Decodable {
    let success: Bool
    let data: DeploymentStatusMessage
}

@MainActor
final class DeploymentStatusStore: ObservableObject {
    @Published private(set) var snapshot: DeploymentStatusSnapshot?

    private let baseURL: URL
    private let session: URLSession
    private let defaults: UserDefaults
    private var realtimeClient: RealtimeFeedClient?
    private var snapshotTask: Task<Void, Never>?
    private var dismissalTask: Task<Void, Never>?
    private var latestSnapshot: DeploymentStatusSnapshot?
    private static let acknowledgedCompletionKey = "iosDeploymentAcknowledgedCompletion"
    private static let acknowledgedFailureKey = "iosDeploymentAcknowledgedFailure"
    private static let successDisplayDuration: TimeInterval = 3

    init(
        baseURL: URL = ServerConfiguration.currentURL,
        session: URLSession = .shared,
        defaults: UserDefaults = .standard,
    ) {
        self.baseURL = baseURL
        self.session = session
        self.defaults = defaults
    }

    func start() {
        guard realtimeClient == nil else { return }
        if let snapshot {
            if snapshot.isVisible() {
                scheduleDismissal(at: snapshot.expiresAt)
            } else {
                self.snapshot = nil
            }
        }
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in await self?.loadSnapshot() }

        let client = RealtimeFeedClient(baseURL: baseURL, session: session)
        client.onEvent = { [weak self] event in
            guard case .deploymentStatus(let snapshot) = event else { return }
            self?.apply(snapshot)
        }
        realtimeClient = client
        client.start(scope: .deployment)
    }

    func stop() {
        snapshotTask?.cancel()
        snapshotTask = nil
        dismissalTask?.cancel()
        dismissalTask = nil
        if case .succeeded? = snapshot?.phase { snapshot = nil }
        realtimeClient?.stop()
        realtimeClient = nil
    }

    func dismissFailure(_ value: DeploymentStatusSnapshot) {
        guard case .failed = value.phase else { return }
        defaults.set(value.identity, forKey: Self.acknowledgedFailureKey)
        if snapshot?.identity == value.identity {
            snapshot = nil
        }
    }

    private func loadSnapshot() async {
        let url = baseURL.appending(path: "api/ios/v1/system/ios-deployment")
        do {
            let (data, response) = try await session.data(from: url)
            guard !Task.isCancelled,
                  let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  let payload = try? JSONDecoder().decode(DeploymentStatusResponse.self, from: data),
                  payload.success,
                  let snapshot = DeploymentStatusSnapshot(message: payload.data) else { return }
            apply(snapshot)
        } catch {
            // WebSocket remains the primary live path; the initial request is best-effort.
        }
    }

    func apply(_ value: DeploymentStatusSnapshot) {
        guard value.isVisible() else { return }
        if let latestSnapshot, value == latestSnapshot || value.updatedAt < latestSnapshot.updatedAt { return }
        latestSnapshot = value

        dismissalTask?.cancel()
        dismissalTask = nil
        if case .succeeded = value.phase {
            if defaults.string(forKey: Self.acknowledgedCompletionKey) == value.completionIdentity {
                snapshot = nil
                return
            }
            defaults.set(value.completionIdentity, forKey: Self.acknowledgedCompletionKey)
            snapshot = value
            scheduleDismissal(at: min(value.expiresAt, Date().addingTimeInterval(Self.successDisplayDuration)))
            return
        }
        if case .failed = value.phase,
           defaults.string(forKey: Self.acknowledgedFailureKey) == value.identity {
            snapshot = nil
            return
        }
        snapshot = value
        scheduleDismissal(at: value.expiresAt)
    }

    private func scheduleDismissal(at date: Date) {
        dismissalTask?.cancel()
        let delay = max(0, date.timeIntervalSinceNow)
        dismissalTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.snapshot = nil
            self?.dismissalTask = nil
        }
    }
}

struct DeploymentStatusTip: View {
    let snapshot: DeploymentStatusSnapshot
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded: Bool
    @GestureState private var dragTranslation: CGSize = .zero

    init(
        snapshot: DeploymentStatusSnapshot,
        initiallyExpanded: Bool = false,
        onDismiss: @escaping () -> Void,
    ) {
        self.snapshot = snapshot
        self.onDismiss = onDismiss
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isExpanded {
                expandedTip
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if case .succeeded = snapshot.phase {
                compactTip
                    .allowsHitTesting(false)
                    .accessibilityLabel(snapshot.detail)
            } else if case .failed = snapshot.phase {
                failedCompactTip
            } else {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { isExpanded.toggle() }
                } label: {
                    compactTip
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "收起自动更新状态" : "查看自动更新状态，\(snapshot.detail)")
            }
        }
        .contentShape(Rectangle())
        .offset(x: dragTranslation.width, y: min(0, dragTranslation.height))
        .opacity(dragOpacity)
        .simultaneousGesture(dismissGesture)
        .accessibilityAction(named: "关闭提示", onDismiss)
    }

    private var dragOpacity: Double {
        let distance = max(abs(dragTranslation.width), max(0, -dragTranslation.height))
        return 1 - min(0.55, distance / 260)
    }

    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($dragTranslation) { value, state, _ in
                state = CGSize(width: value.translation.width, height: min(0, value.translation.height))
            }
            .onEnded { value in
                let projected = value.predictedEndTranslation
                let swipedSideways = abs(projected.width) >= 72
                let swipedUp = projected.height <= -48
                guard swipedSideways || swipedUp else { return }
                onDismiss()
            }
    }

    private var failedCompactTip: some View {
        HStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { isExpanded.toggle() }
            } label: {
                compactContent
                    .padding(.leading, 11)
                    .padding(.trailing, 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "收起自动更新状态" : "查看自动更新状态，\(snapshot.detail)")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭更新失败提示")
        }
        .frame(width: 194, height: 44)
        .background(.regularMaterial, in: Capsule())
        .overlay {
            Capsule()
                .stroke(snapshot.tint.opacity(0.22), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
    }

    private var compactTip: some View {
        compactContent
            .padding(.horizontal, 11)
            .frame(width: 172, height: 44)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .stroke(snapshot.tint.opacity(0.22), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
    }

    private var compactContent: some View {
        HStack(spacing: 8) {
            statusIndicator

            Text(snapshot.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if case .running = snapshot.phase {
                Text("\(Int(snapshot.progress * 100))%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(snapshot.tint)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var statusIndicator: some View {
        ZStack {
            Circle()
                .stroke(snapshot.tint.opacity(0.18), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.07, snapshot.progress))
                .stroke(snapshot.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: statusSymbol)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(snapshot.tint)
        }
        .frame(width: 18, height: 18)
    }

    private var statusSymbol: String {
        switch snapshot.phase {
        case .running: "arrow.down"
        case .succeeded: "checkmark"
        case .failed: "exclamationmark"
        }
    }

    private var expandedTip: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(snapshot.title)
                    .font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 12)
                Button {
                    if case .failed = snapshot.phase {
                        onDismiss()
                    } else {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { isExpanded = false }
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }

            Text(snapshot.detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            if case .running = snapshot.phase {
                ProgressView(value: snapshot.progress)
                    .tint(snapshot.tint)
            }

            Text(snapshot.commit)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.24), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.10), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
    }
}
