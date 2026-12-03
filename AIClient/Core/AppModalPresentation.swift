import SwiftUI
import UIKit

enum AppModalMotion {
    static let duration: TimeInterval = 0.20
    static var animation: Animation { .easeOut(duration: UIAccessibility.isReduceMotionEnabled ? 0.12 : duration) }
}

enum AppModalTransition {
    case slide, fade
}

extension EnvironmentValues {
    @Entry var dismissAppModal: (() -> Void)?
}

extension View {
    func appSheet<Item: Identifiable, Sheet: View>(
        item: Binding<Item?>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Sheet
    ) -> some View {
        appModal(item: item, fullscreen: false, onDismiss: onDismiss, content: content)
    }

    func appSheet<Sheet: View>(
        isPresented: Binding<Bool>,
        initialContentHeight: CGFloat? = nil,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Sheet
    ) -> some View {
        appModal(isPresented: isPresented, fullscreen: false, initialContentHeight: initialContentHeight,
                 onDismiss: onDismiss, content: content)
    }

    func appFullScreenCover<Item: Identifiable, Sheet: View>(
        item: Binding<Item?>,
        transition: AppModalTransition = .slide,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Sheet
    ) -> some View {
        appModal(item: item, fullscreen: true, transition: transition, onDismiss: onDismiss, content: content)
    }

    func appFullScreenCover<Sheet: View>(
        isPresented: Binding<Bool>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Sheet
    ) -> some View {
        appModal(isPresented: isPresented, fullscreen: true, onDismiss: onDismiss, content: content)
    }

    func appModal<Item: Identifiable, Sheet: View>(
        item: Binding<Item?>,
        fullscreen: Bool,
        abovePresentedContent: Bool = false,
        transition: AppModalTransition = .slide,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Sheet
    ) -> some View {
        modifier(AppModalModifier(selection: item, dismissedSelection: nil, fullscreen: fullscreen,
                                  abovePresentedContent: abovePresentedContent,
                                  transition: transition,
                                  onDismiss: onDismiss, identity: { $0.map { AnyHashable($0.id) } }) {
            $0.map(content)
        })
    }

    private func appModal<Sheet: View>(
        isPresented: Binding<Bool>,
        fullscreen: Bool,
        initialContentHeight: CGFloat? = nil,
        onDismiss: (() -> Void)?,
        content: @escaping () -> Sheet
    ) -> some View {
        modifier(AppModalModifier(selection: isPresented, dismissedSelection: false, fullscreen: fullscreen,
                                  initialContentHeight: initialContentHeight, onDismiss: onDismiss,
                                  identity: { $0 ? AnyHashable(true) : nil }) {
            $0 ? content() : nil
        })
    }
}

// Bindings must be DynamicProperties in the presenting SwiftUI graph. Reading
// them in an escaping UIKit builder loses nested-sheet invalidation tracking.
private struct AppModalModifier<Selection, Sheet: View>: ViewModifier {
    @Binding var selection: Selection
    let dismissedSelection: Selection
    let fullscreen: Bool
    var abovePresentedContent = false
    var transition: AppModalTransition = .slide
    var initialContentHeight: CGFloat? = nil
    let onDismiss: (() -> Void)?
    let identity: (Selection) -> AnyHashable?
    let presentation: (Selection) -> Sheet?

    func body(content: Content) -> some View {
        let selectedID = identity(selection)
        return content.background(AppModalPresenter(
            identity: selectedID,
            isCurrentSelection: { [selection = $selection, identity] in
                identity(selection.wrappedValue) == selectedID
            },
            fullscreen: fullscreen,
            abovePresentedContent: abovePresentedContent,
            transition: transition,
            initialContentHeight: initialContentHeight,
            content: presentation(selection),
            onDismiss: { closedIdentity, clearsSelection in
                if clearsSelection, identity(selection) == closedIdentity { selection = dismissedSelection }
                onDismiss?()
            }
        ))
    }
}

private struct AppModalPresenter<Sheet: View>: UIViewControllerRepresentable {
    let identity: AnyHashable?
    let isCurrentSelection: () -> Bool
    let fullscreen: Bool
    let abovePresentedContent: Bool
    let transition: AppModalTransition
    let initialContentHeight: CGFloat?
    let content: Sheet?
    let onDismiss: (AnyHashable, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.onReady = { [weak coordinator = context.coordinator, weak anchor] in
            guard let anchor else { return }
            coordinator?.update(from: anchor)
        }
        return anchor
    }
    func updateUIViewController(_ anchor: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.fullscreen = fullscreen
        coordinator.abovePresentedContent = abovePresentedContent
        coordinator.transition = transition
        coordinator.initialContentHeight = initialContentHeight
        if let content, let identity {
            coordinator.content = PresentedContent(
                content: content,
                identity: identity,
                isCurrentSelection: isCurrentSelection,
                openURL: context.environment.openURL,
                scenePhase: context.environment.scenePhase,
                knowledgeReading: context.environment.knowledgeReading
            )
        } else {
            coordinator.content = nil
        }
        coordinator.onDismiss = onDismiss
        coordinator.update(from: anchor)
    }
    static func dismantleUIViewController(_ anchor: Anchor, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    final class Anchor: UIViewController {
        var onReady: (() -> Void)?
        func presentationOwner(abovePresentedContent: Bool) -> UIViewController {
            var owner: UIViewController = self
            while let parent = owner.parent { owner = parent }
            if abovePresentedContent {
                while let presented = owner.presentedViewController { owner = presented }
            }
            return owner
        }
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onReady?()
        }
    }

    struct PresentedContent {
        let content: Sheet
        let identity: AnyHashable
        let isCurrentSelection: () -> Bool
        let openURL: OpenURLAction
        let scenePhase: ScenePhase
        let knowledgeReading: Bool
    }

    struct ContentView: View {
        let presentation: PresentedContent
        let onClose: () -> Void
        let onOptions: (AppModalOptions) -> Void

        var body: some View {
            presentation.content
                .id(presentation.identity)
                .scrollBounceBehavior(.basedOnSize, axes: [.vertical, .horizontal])
                .onPreferenceChange(AppModalOptionsKey.self, perform: onOptions)
                .environment(\.dismissAppModal, onClose)
                .environment(\.openURL, presentation.openURL)
                .environment(\.scenePhase, presentation.scenePhase)
                .environment(\.knowledgeReading, presentation.knowledgeReading)
                .environment(\.rootTabIsActive, presentation.scenePhase == .active)
                .environment(\.rootBottomChromeHeight, 0)
        }
    }

    final class Host: UIHostingController<ContentView> {
        var onClosed: (() -> Void)?
        private var start: CFTimeInterval = 0
        override func accessibilityPerformEscape() -> Bool {
            rootView.onClose()
            return true
        }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); start = CACurrentMediaTime() }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); record("present") }
        override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); start = CACurrentMediaTime() }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            record("dismiss")
            if isBeingDismissed || presentingViewController?.isBeingDismissed != false { onClosed?() }
        }
        private func record(_ phase: String) {
            #if DEBUG
            guard ProcessInfo.processInfo.arguments.contains("--modal-timing") else { return }
            var line = "\(phase),\((CACurrentMediaTime() - start) * 1000)\n"
            if phase == "present", let request = AppModalTiming.requestedAt {
                line += "from-tap,\((CACurrentMediaTime() - request) * 1000)\n"
                AppModalTiming.requestedAt = nil
            }
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("modal-timing.csv")
            if let file = try? FileHandle(forWritingTo: url) {
                _ = try? file.seekToEnd()
                try? file.write(contentsOf: Data(line.utf8))
                try? file.close()
            } else { try? Data(line.utf8).write(to: url) }
            #endif
        }
    }

    @MainActor final class Coordinator: NSObject, UIViewControllerTransitioningDelegate, UISheetPresentationControllerDelegate {
        private static var contentDetent: UISheetPresentationController.Detent.Identifier {
            .init("app-content-height")
        }

        var content: PresentedContent?
        var fullscreen = false
        var abovePresentedContent = false
        var transition: AppModalTransition = .slide
        var initialContentHeight: CGFloat?
        private var options = AppModalOptions()
        private var allowsCompactReading: Bool?
        var onDismiss: ((AnyHashable, Bool) -> Void)?
        private weak var anchor: Anchor?
        private var host: Host?
        private var presentationID: UUID?
        private var presentationScheduled = false
        private var dismissalRequested = false
        private var closing = false

        private var contentHeight: CGFloat? {
            options.contentHeight ?? initialContentHeight
        }

        func update(from anchor: Anchor) {
            self.anchor = anchor
            reconcile()
        }

        private func reconcile() {
            if let host, let presentationID {
                guard !closing, !host.isBeingDismissed else { return }
                let sameSelection = content?.identity == host.rootView.presentation.identity
                if dismissalRequested || !sameSelection {
                    guard !host.isBeingPresented else { return }
                    dismiss(host, clearsSelection: dismissalRequested && sameSelection)
                } else if let content {
                    host.rootView = hostedContent(content, id: presentationID)
                }
                return
            }

            guard content != nil, !presentationScheduled else { return }
            presentationScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.presentIfPossible()
            }
        }

        private func presentIfPossible() {
            presentationScheduled = false
            // A replacement selection can arrive before SwiftUI updates this coordinator.
            guard host == nil, let content, content.isCurrentSelection(),
                  let anchor, let window = anchor.viewIfLoaded?.window else { return }
            let owner = anchor.presentationOwner(abovePresentedContent: abovePresentedContent)
            if let transition = owner.transitionCoordinator,
               transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.reconcile() }) {
                return
            }
            guard owner.presentedViewController == nil, !owner.isBeingDismissed else { return }

            let id = UUID()
            let host = Host(rootView: hostedContent(content, id: id))
            presentationID = id
            self.host = host
            host.modalPresentationStyle = .custom
            host.transitioningDelegate = self
            host.view.backgroundColor = .systemBackground
            host.view.accessibilityViewIsModal = true
            host.onClosed = { [weak self, weak host] in
                DispatchQueue.main.async {
                    guard let self, let host, !self.closing else { return }
                    self.finishDismissal(of: host, clearsSelection: true)
                }
            }
            host.modalPresentationCapturesStatusBarAppearance = true
            host.view.frame = window.bounds
            owner.present(host, animated: true) { [self] in
                reconcile()
            }
        }

        private func hostedContent(_ content: PresentedContent, id: UUID) -> ContentView {
            ContentView(presentation: content) { [weak self] in
                guard let self, self.presentationID == id else { return }
                self.dismissalRequested = true
                self.reconcile()
            } onOptions: { [weak self] options in
                guard let self, self.presentationID == id else { return }
                self.updateOptions(options)
            }
        }

        private func dismiss(_ host: Host, clearsSelection: Bool) {
            closing = true
            guard let presenter = host.presentingViewController else {
                finishDismissal(of: host, clearsSelection: clearsSelection)
                return
            }
            presenter.dismiss(animated: anchor != nil) { [self] in
                finishDismissal(of: host, clearsSelection: clearsSelection)
            }
        }

        private func finishDismissal(of host: Host, clearsSelection: Bool) {
            guard self.host === host else { return }
            let closedIdentity = host.rootView.presentation.identity
            self.host = nil
            presentationID = nil
            closing = false
            dismissalRequested = false
            allowsCompactReading = nil
            options = AppModalOptions()
            let shouldClear = clearsSelection && anchor != nil
            if shouldClear, content?.identity == closedIdentity { content = nil }
            onDismiss?(closedIdentity, shouldClear)
            reconcile()
        }

        func dismantle() {
            anchor = nil
            content = nil
            guard let host, !closing, !host.isBeingPresented else { return }
            DispatchQueue.main.async { [self] in
                guard self.host === host, !closing else { return }
                if host.isBeingDismissed || host.presentingViewController?.isBeingDismissed == true {
                    finishDismissal(of: host, clearsSelection: false)
                } else {
                    dismiss(host, clearsSelection: false)
                }
            }
        }

        private func updateOptions(_ updated: AppModalOptions) {
            let previous = options
            let previousContentHeight = contentHeight
            options = updated
            guard updated != previous, let host else { return }
            if let sheet = host.presentationController as? UISheetPresentationController {
                let contentHeightChanged = contentHeight != previousContentHeight
                let heightChanged = contentHeightChanged || updated.readingContentHeight != previous.readingContentHeight
                applyOptions(to: sheet, contentHeightChanged: contentHeightChanged,
                             animateResize: heightChanged && host.viewIfLoaded?.window != nil && !host.isBeingPresented)
            }
            host.view.backgroundColor = updated.background.map(UIColor.init) ?? .systemBackground
        }

        private func applyOptions(
            to sheet: UISheetPresentationController,
            contentHeightChanged: Bool = false,
            animateResize: Bool = false
        ) {
            let shouldAnimate = animateResize && !UIAccessibility.isReduceMotionEnabled
            if contentHeight != nil {
                let identifier = Self.contentDetent
                if sheet.detents.first?.identifier != identifier {
                    let updateDetent = {
                        sheet.detents = [.custom(identifier: identifier) { [weak self] context in
                            min(self?.contentHeight ?? context.maximumDetentValue, context.maximumDetentValue)
                        }]
                        sheet.selectedDetentIdentifier = identifier
                    }
                    if shouldAnimate { sheet.animateChanges(updateDetent) }
                    else { updateDetent() }
                } else if contentHeightChanged {
                    if shouldAnimate {
                        sheet.animateChanges { sheet.invalidateDetents() }
                    } else {
                        sheet.invalidateDetents()
                    }
                }
                sheet.prefersScrollingExpandsWhenScrolledToEdge = false
            } else {
                applyStandardDetents(to: sheet, animateResize: shouldAnimate)
            }

            if let radius = options.cornerRadius { sheet.preferredCornerRadius = radius }
            sheet.prefersGrabberVisible = options.showsGrabber
        }

        private func applyStandardDetents(to sheet: UISheetPresentationController, animateResize: Bool) {
            var supportedDetents = options.detents ?? [.large]
            var scrollExpandsSheet = !options.scrollsWithoutExpanding
            var selectsCompactReading = false
            if supportedDetents == [.large], sheet.presentingViewController.traitCollection.verticalSizeClass != .compact {
                if allowsCompactReading == nil, let height = options.readingContentHeight,
                   let windowHeight = sheet.presentingViewController.viewIfLoaded?.window?.bounds.height {
                    allowsCompactReading = height <= windowHeight * 0.45
                    selectsCompactReading = allowsCompactReading == true
                }
                if allowsCompactReading == true {
                    supportedDetents.insert(.medium)
                    scrollExpandsSheet = true
                }
            }
            let detents = supportedDetents.sorted { $0.rawValue < $1.rawValue }
            let identifiers = detents.map(\.identifier)
            if sheet.detents.map(\.identifier) != identifiers {
                let previousSelection = allowsCompactReading == nil ? nil : sheet.selectedDetentIdentifier
                let updateDetents = {
                    sheet.detents = detents.map(\.native)
                    if self.options.selection == nil {
                        sheet.selectedDetentIdentifier = selectsCompactReading ? .medium : previousSelection.flatMap {
                            identifiers.contains($0) ? $0 : nil
                        } ?? detents.first?.identifier
                    }
                }
                if animateResize { sheet.animateChanges(updateDetents) }
                else { updateDetents() }
            }
            if let selected = options.selection, sheet.selectedDetentIdentifier != selected.identifier {
                sheet.selectedDetentIdentifier = selected.identifier
            }
            sheet.prefersScrollingExpandsWhenScrolledToEdge = scrollExpandsSheet
        }

        func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
            if fullscreen { return AppFullScreenPresentationController(presentedViewController: presented, presenting: presenting) }
            let sheet = UISheetPresentationController(presentedViewController: presented, presenting: presenting)
            sheet.delegate = self
            applyOptions(to: sheet)
            return sheet
        }

        func sheetPresentationControllerDidChangeSelectedDetentIdentifier(_ sheetPresentationController: UISheetPresentationController) {
            guard let id = sheetPresentationController.selectedDetentIdentifier,
                  let detent = options.detents?.first(where: { $0.identifier == id }) else { return }
            options.onSelectionChange?(detent)
        }

        func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
            guard let host, presentationController.presentedViewController === host, !closing else { return }
            host.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] context in
                if context.isCancelled { self?.reconcile() }
            }
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard let host, presentationController.presentedViewController === host, !closing else { return }
            finishDismissal(of: host, clearsSelection: true)
        }

        func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
            AppModalAnimator(presenting: true, transition: transition)
        }
        func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
            AppModalAnimator(presenting: false, transition: transition)
        }
    }
}

private final class AppModalAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let presenting: Bool
    private let transition: AppModalTransition
    private var animator: UIViewPropertyAnimator?

    init(presenting: Bool, transition: AppModalTransition) {
        self.presenting = presenting
        self.transition = transition
    }

    func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval {
        UIAccessibility.isReduceMotionEnabled ? 0.12 : AppModalMotion.duration
    }
    func animateTransition(using context: UIViewControllerContextTransitioning) {
        interruptibleAnimator(using: context).startAnimation()
    }

    func interruptibleAnimator(using context: UIViewControllerContextTransitioning) -> UIViewImplicitlyAnimating {
        if let animator { return animator }
        let key: UITransitionContextViewKey = presenting ? .to : .from
        guard let view = context.view(forKey: key) else {
            let animator = UIViewPropertyAnimator(duration: 0, curve: .easeOut)
            animator.addCompletion { _ in context.completeTransition(false) }
            self.animator = animator
            return animator
        }
        if presenting {
            if let controller = context.viewController(forKey: .to) { view.frame = context.finalFrame(for: controller) }
            context.containerView.addSubview(view)
        }
        let usesFade = transition == .fade || UIAccessibility.isReduceMotionEnabled
        let offset = CGAffineTransform(translationX: 0, y: view.bounds.height)
        if presenting {
            if usesFade { view.alpha = 0 } else { view.transform = offset }
        }
        let animator = UIViewPropertyAnimator(duration: transitionDuration(using: context), curve: .easeOut) {
            if usesFade { view.alpha = self.presenting ? 1 : 0 }
            else { view.transform = self.presenting ? .identity : offset }
        }
        animator.addCompletion { _ in
            let completed = !context.transitionWasCancelled
            if !self.presenting && completed { view.removeFromSuperview() }
            view.transform = .identity
            view.alpha = 1
            context.completeTransition(completed)
        }
        self.animator = animator
        return animator
    }

    func animationEnded(_ transitionCompleted: Bool) {
        animator = nil
    }
}

private final class AppFullScreenPresentationController: UIPresentationController {
    // Keep the presenter's SwiftUI graph alive so binding-driven close actions
    // are delivered even while the full-screen content covers the entire window.
    override var shouldRemovePresentersView: Bool { false }

    override var frameOfPresentedViewInContainerView: CGRect {
        containerView?.bounds ?? .zero
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        presentedView?.frame = frameOfPresentedViewInContainerView
    }
}

/// Detents used by the shared presenter, including a two-way selection binding.
enum AppModalDetent: Int, Hashable {
    case medium, large

    fileprivate var identifier: UISheetPresentationController.Detent.Identifier {
        switch self {
        case .medium: .medium
        case .large: .large
        }
    }
    @MainActor fileprivate var native: UISheetPresentationController.Detent {
        switch self {
        case .medium: .medium()
        case .large: .large()
        }
    }
}

private struct AppModalOptions: Equatable {
    var detents: Set<AppModalDetent>?
    var selection: AppModalDetent?
    var onSelectionChange: ((AppModalDetent) -> Void)?
    var cornerRadius: CGFloat?
    var scrollsWithoutExpanding = false
    var showsGrabber = false
    var readingContentHeight: CGFloat?
    var contentHeight: CGFloat?
    var background: Color?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.detents == rhs.detents && lhs.selection == rhs.selection
            && lhs.cornerRadius == rhs.cornerRadius
            && lhs.scrollsWithoutExpanding == rhs.scrollsWithoutExpanding
            && lhs.showsGrabber == rhs.showsGrabber
            && lhs.readingContentHeight == rhs.readingContentHeight
            && lhs.contentHeight == rhs.contentHeight
            && lhs.background == rhs.background
    }
    mutating func merge(_ other: Self) {
        if let value = other.detents { detents = value; selection = other.selection; onSelectionChange = other.onSelectionChange }
        if let value = other.cornerRadius { cornerRadius = value }
        scrollsWithoutExpanding = scrollsWithoutExpanding || other.scrollsWithoutExpanding
        showsGrabber = showsGrabber || other.showsGrabber
        if let height = other.readingContentHeight { readingContentHeight = height }
        if let height = other.contentHeight { contentHeight = height }
        if let value = other.background { background = value }
    }
}

private struct AppModalOptionsKey: PreferenceKey {
    static let defaultValue = AppModalOptions()
    static func reduce(value: inout AppModalOptions, nextValue: () -> AppModalOptions) { value.merge(nextValue()) }
}

extension View {
    func appPresentationDetents(_ detents: Set<AppModalDetent>, selection: Binding<AppModalDetent>? = nil) -> some View {
        transformPreference(AppModalOptionsKey.self) {
            $0.merge(AppModalOptions(detents: detents, selection: selection?.wrappedValue, onSelectionChange: selection.map { binding in { binding.wrappedValue = $0 } }))
        }
    }
    func appPresentationCornerRadius(_ radius: CGFloat) -> some View {
        transformPreference(AppModalOptionsKey.self) { $0.cornerRadius = radius }
    }
    func appPresentationBackground(_ color: Color) -> some View {
        transformPreference(AppModalOptionsKey.self) { $0.background = color }
    }
    func appPresentationGrabber() -> some View {
        transformPreference(AppModalOptionsKey.self) { $0.showsGrabber = true }
    }
    func appPresentationScrollsWithoutExpanding() -> some View {
        transformPreference(AppModalOptionsKey.self) { $0.scrollsWithoutExpanding = true }
    }
    func appPresentationContentHeight(_ height: CGFloat) -> some View {
        transformPreference(AppModalOptionsKey.self) { $0.contentHeight = height }
    }
    func appReadingContentHeight(_ height: CGFloat?) -> some View {
        transformPreference(AppModalOptionsKey.self) { $0.readingContentHeight = height }
    }
}

#if DEBUG
@MainActor
enum AppModalTiming {
    static var requestedAt: CFTimeInterval?
    static func beginRequest() {
        guard ProcessInfo.processInfo.arguments.contains("--modal-timing") else { return }
        requestedAt = CACurrentMediaTime()
    }
}
#endif

#if DEBUG
/// Exercises the same public modal API without depending on changing feed data.
struct AppModalContractPreview: View {
    @State private var showsParent = false
    @State private var showsChild = false
    @State private var showsFullscreen = false
    @State private var gallery: ImageGallerySelection?
    @State private var showsNotice = false
    @State private var interactionCount = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Button("打开半屏") { showsParent = true }
                Button("打开全屏") { showsFullscreen = true }
                Button("打开图片预览") { gallery = ImageGallerySelection(urls: [], initialIndex: 0) }
                Button("显示错误提示") { showsNotice = true }
                Button("继续操作") { interactionCount += 1 }
                Text("已操作 \(interactionCount) 次")
                if showsNotice {
                    InlineActionNotice(message: "操作未完成，请重试", retry: { interactionCount += 1 }) {
                        showsNotice = false
                    }.padding(.horizontal, 20)
                }
            }
            .navigationTitle("弹窗验收")
        }
        .imageGallery(item: $gallery)
        .appSheet(isPresented: $showsParent) {
            parentContent
        }
        .appFullScreenCover(isPresented: $showsFullscreen) {
            ZStack {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                Button("关闭全屏") { showsFullscreen = false }
            }
        }
    }

    private var parentContent: some View {
        VStack(spacing: 0) {
            Button("打开子弹窗") { showsChild = true }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottomTrailing) {
            DetailSheetControls(closeLabel: "关闭父弹窗", onClose: { showsParent = false }).padding(12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("modal-contract-parent")
        .appPresentationDetents([.medium, .large])
        .appSheet(isPresented: $showsChild) { AppModalContractChild() }
    }
}

private struct AppModalContractChild: View {
    @Environment(\.dismissAppModal) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            Text("子弹窗内容")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottomTrailing) {
            DetailSheetControls(closeLabel: "关闭子弹窗", onClose: { dismiss?() }).padding(12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("modal-contract-child")
        .appPresentationDetents([.large])
    }
}
#endif
