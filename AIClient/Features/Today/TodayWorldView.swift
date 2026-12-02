import SwiftUI

struct TodayPublishedEdition: Codable, Sendable, Equatable {
    let date: String
    let postCount: Int
    let sourceCount: Int
    let report: TodayWorldFinalReport

    init?(payload: TodayWorldYesterdayReportPayload) {
        guard let report = payload.report.final, report.status == "succeeded", !report.systems.isEmpty else { return nil }
        date = payload.date
        postCount = payload.postCount
        sourceCount = payload.sourceCount
        self.report = report
    }
}

private struct TodayEditionSnapshot: Codable, Sendable {
    let edition: TodayPublishedEdition
    let sourcePosts: [Int: Post]
}

@MainActor
final class TodayWorldStore: ObservableObject {
    static let publicationCheckInterval: Duration = .seconds(60)
    private static let publishedEditionRefreshInterval: Duration = .seconds(300)

    @Published private(set) var report: TodayWorldYesterdayReportPayload?
    @Published private(set) var balance: AliyunAccountBalance?
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingSources = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var brief: TodayBriefProjection?
    @Published private(set) var activity: TodayActivitySnapshot?
    @Published private(set) var activityNeedsRetry = false
    @Published private(set) var isShowingCachedEdition = false
    @Published private(set) var dailyCosts: DisplaySnapshotCache.Entry<AIUsageDailyCosts>?
    @Published private(set) var balanceNeedsRetry = false
    @Published private var balanceRequest: (task: Task<Void, Never>, forced: Bool)?
    var isLoadingBalance: Bool { balanceRequest != nil }
    private var balanceKey: String?
    private var reportRequest: Task<Void, Never>?
    private let reportClock = ContinuousClock()
    private var lastReportCheck: (serverURL: URL, editionDate: String, startedAt: ContinuousClock.Instant)?
    private var lastActivityCheck: (serverURL: URL, editionDate: String, startedAt: ContinuousClock.Instant)?
    private var sourcePreparation: Task<Void, Never>?
    private var avatarPrefetch: Task<Void, Never>?
    private var displayedEdition: TodayPublishedEdition?
    private let usesCostSnapshots: Bool
    private let usesPublishedSnapshots: Bool
    private let fetchReport: (URL) async throws -> TodayWorldYesterdayReportPayload
    private let fetchBalance: (Bool) async throws -> AliyunAccountBalance

    init(fetchBalance: ((Bool) async throws -> AliyunAccountBalance)? = nil,
         fetchReport: ((URL) async throws -> TodayWorldYesterdayReportPayload)? = nil) {
        let networkBalance = fetchBalance ?? { refresh in
            try await APIClient(baseURL: ServerConfiguration.currentURL).fetchAliyunBalance(refresh: refresh)
        }
        #if DEBUG
        if let fixture = ProcessInfo.processInfo.environment["TODAY_BALANCE_TEST_RESPONSE"] {
            usesCostSnapshots = false
            self.fetchBalance = { _ in try JSONDecoder().decode(AliyunAccountBalance.self, from: Data(fixture.utf8)) }
        } else {
            usesCostSnapshots = fetchBalance == nil
            self.fetchBalance = networkBalance
        }
        if let fixture = ProcessInfo.processInfo.environment["TODAY_REPORT_TEST_RESPONSE"] {
            usesPublishedSnapshots = false
            self.fetchReport = { _ in try JSONDecoder().decode(TodayWorldYesterdayReportPayload.self, from: Data(fixture.utf8)) }
        } else if ProcessInfo.processInfo.environment["TODAY_REPORT_TEST_OFFLINE"] == "1" {
            usesPublishedSnapshots = false
            self.fetchReport = { _ in throw URLError(.notConnectedToInternet) }
        } else {
            usesPublishedSnapshots = fetchReport == nil
            self.fetchReport = fetchReport ?? Self.fetchCurrentReport
        }
        #else
        usesCostSnapshots = fetchBalance == nil
        self.fetchBalance = networkBalance
        usesPublishedSnapshots = fetchReport == nil
        self.fetchReport = fetchReport ?? Self.fetchCurrentReport
        #endif
        restoreBalanceIfNeeded()
    }

    private func restoreEdition(key: String) async {
        guard usesPublishedSnapshots, brief == nil,
              let saved = await DisplaySnapshotCache.editions.load(
                TodayEditionSnapshot.self, key: key, maximumAge: 48 * 60 * 60
              ),
              (Self.billingDate(daysAgo: 2)...Self.billingDate(daysAgo: 1)).contains(saved.value.edition.date) else { return }
        let snapshot = saved.value
        let projection = await Task.detached(priority: .userInitiated) {
            var projection = TodayBriefProjection(edition: snapshot.edition)
            projection.finishLoadingSources(snapshot.sourcePosts)
            return projection
        }.value
        guard !Task.isCancelled, brief == nil else { return }
        displayedEdition = snapshot.edition
        brief = projection
        isShowingCachedEdition = true
    }

    private static func fetchCurrentReport(baseURL: URL) async throws -> TodayWorldYesterdayReportPayload {
        try await APIClient(baseURL: baseURL).fetchTodayWorldYesterdayReport()
    }

    func load(force: Bool = false) async {
        async let balanceRequest: Void = loadBalance(force: force)
        await loadReport(force: force)
        await balanceRequest
    }

    func loadReport(force: Bool = false) async {
        guard !Task.isCancelled else { return }
        if let reportRequest {
            await reportRequest.value
            return
        }
        let baseURL = ServerConfiguration.currentURL
        let editionDate = Self.billingDate(daysAgo: 1)
        let now = reportClock.now
        let needsPublicationCheck = errorMessage != nil || brief?.isPartial == true || brief?.date != editionDate
        let interval = needsPublicationCheck ? Self.publicationCheckInterval : Self.publishedEditionRefreshInterval
        if !force, let lastReportCheck,
           lastReportCheck.serverURL == baseURL, lastReportCheck.editionDate == editionDate,
           lastReportCheck.startedAt.duration(to: now) < interval { return }

        lastReportCheck = (baseURL, editionDate, now)
        let request = Task { await refreshReport(baseURL: baseURL, retrySources: force) }
        reportRequest = request
        await request.value
    }

    private func refreshReport(baseURL: URL, retrySources: Bool) async {
        isLoading = true
        defer {
            isLoading = false
            reportRequest = nil
        }
        let snapshotKey = baseURL.absoluteString
        let startedAt = reportClock.now

        async let cachedEdition: Void = restoreEdition(key: snapshotKey)
        do {
            let loadedReport = try await fetchReport(baseURL)
            if let edition = TodayPublishedEdition(payload: loadedReport) {
                if displayedEdition != edition {
                    let projection = await Task.detached(priority: .userInitiated) {
                        TodayBriefProjection(edition: edition)
                    }.value
                    cancelSourcePreparation()
                    displayedEdition = edition
                    brief = projection
                }
                if isShowingCachedEdition { isShowingCachedEdition = false }
            } else {
                await cachedEdition
                if let brief, brief.date < loadedReport.date {
                    if !isShowingCachedEdition { isShowingCachedEdition = true }
                } else {
                    cancelSourcePreparation()
                    displayedEdition = nil
                    if brief != nil { brief = nil }
                    if isShowingCachedEdition { isShowingCachedEdition = false }
                }
            }
            if let editionDate = brief?.date, loadedReport.activity.editionDate == editionDate {
                finishActivityCheck(loadedReport.activity, baseURL: baseURL, editionDate: editionDate, startedAt: startedAt)
            }
            if loadedReport != report { report = loadedReport }
            if errorMessage != nil { errorMessage = nil }
            if usesPublishedSnapshots, displayedEdition == nil {
                await DisplaySnapshotCache.editions.remove(key: snapshotKey)
            }
        } catch {
            await cachedEdition
            if (error as? URLError)?.code != .cancelled && !(error is CancellationError) {
                errorMessage = NetworkErrorPresentation.message(for: error)
            }
        }
        prepareSources(baseURL: baseURL, retry: retrySources)
    }

    private func discardExpiredActivity() {
        guard let previous = activity, previous.date != TodayBriefDate.dayID() else { return }
        activity = nil
        if !activityNeedsRetry { activityNeedsRetry = true }
    }

    func observeActivity(editionDate: String) async {
        discardExpiredActivity()
        let baseURL = ServerConfiguration.currentURL
        let (updates, trigger) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let realtime = RealtimeFeedClient(baseURL: baseURL)
        realtime.onEvent = { [weak self] event in
            guard self?.activity?.shouldRefresh(for: event) == true else { return }
            trigger.yield()
        }
        realtime.start()
        let periodic = Task {
            while !Task.isCancelled {
                let now = Date.now
                let midnight = TodayBriefDate.shanghaiCalendar.dateInterval(of: .day, for: now)?.end
                let interval = midnight.map { min(30, $0.timeIntervalSince(now)) } ?? 30
                do { try await Task.sleep(for: .seconds(interval)) }
                catch { return }
                discardExpiredActivity()
                trigger.yield()
            }
        }
        defer {
            periodic.cancel()
            realtime.stop()
            trigger.finish()
        }
        if activity?.editionDate != editionDate || activity?.date != TodayBriefDate.dayID()
            || lastActivityCheck.map({ $0.startedAt.duration(to: reportClock.now) >= .seconds(30) }) == true {
            trigger.yield()
        }
        for await _ in updates {
            guard !Task.isCancelled, brief?.date == editionDate else { return }
            await refreshActivity(baseURL: baseURL, editionDate: editionDate)
        }
    }

    private func refreshActivity(baseURL: URL, editionDate: String) async {
        guard !Task.isCancelled, reportRequest == nil else { return }
        let startedAt = reportClock.now
        if let lastActivityCheck, lastActivityCheck.serverURL == baseURL, lastActivityCheck.editionDate == editionDate,
           activity?.date == TodayBriefDate.dayID(), lastActivityCheck.startedAt.duration(to: startedAt) < .seconds(10) { return }
        let current = activity.flatMap { $0.editionDate == editionDate && $0.date == TodayBriefDate.dayID() ? $0 : nil }
        do {
            let snapshot = try await APIClient(baseURL: baseURL).fetchTodayActivity(
                editionDate: editionDate, revision: current?.revision
            )
            finishActivityCheck(snapshot ?? current, baseURL: baseURL, editionDate: editionDate, startedAt: startedAt)
        } catch {
            finishActivityCheck(nil, baseURL: baseURL, editionDate: editionDate, startedAt: startedAt)
        }
    }

    private func finishActivityCheck(
        _ snapshot: TodayActivitySnapshot?, baseURL: URL, editionDate: String, startedAt: ContinuousClock.Instant
    ) {
        guard !Task.isCancelled, brief?.date == editionDate, ServerConfiguration.currentURL == baseURL else { return }
        if let lastActivityCheck, lastActivityCheck.serverURL == baseURL, lastActivityCheck.editionDate == editionDate,
           lastActivityCheck.startedAt > startedAt { return }
        lastActivityCheck = (baseURL, editionDate, startedAt)
        let isAvailable = snapshot?.available == true && snapshot?.editionDate == editionDate
            && snapshot?.date == TodayBriefDate.dayID()
        if isAvailable {
            if snapshot != activity { activity = snapshot }
        } else if let previous = activity, previous.editionDate != editionDate || previous.date != TodayBriefDate.dayID() {
            activity = nil
        }
        let needsRetry = !isAvailable
        if activityNeedsRetry != needsRetry { activityNeedsRetry = needsRetry }
    }

    private func cancelSourcePreparation() {
        sourcePreparation?.cancel()
        avatarPrefetch?.cancel()
        avatarPrefetch = nil
        sourcePreparation = nil
        isLoadingSources = false
    }

    private func prepareSources(baseURL: URL, retry: Bool) {
        guard let edition = displayedEdition, let current = brief, sourcePreparation == nil else { return }
        let missingIDs = current.sourceIDs.filter { current.sources[$0] == nil }
        guard retry || !missingIDs.isEmpty || !current.hasFinishedLoadingSources else { return }
        isLoadingSources = !missingIDs.isEmpty
        sourcePreparation = Task {
            defer {
                if !Task.isCancelled {
                    isLoadingSources = false
                    sourcePreparation = nil
                }
            }

            let fetchedPosts = (try? await fetchTodayEditionSources(ids: missingIDs, baseURL: baseURL)) ?? [:]
            guard !Task.isCancelled else { return }
            var projection = current
            if !current.hasFinishedLoadingSources || !fetchedPosts.isEmpty {
                projection = await Task.detached(priority: .userInitiated) {
                    var updated = current
                    updated.finishLoadingSources(fetchedPosts)
                    return updated
                }.value
                guard !Task.isCancelled else { return }
                brief = projection
            }
            isLoadingSources = false

            let translationProjection = projection
            async let translationPrewarm: Void = prepareSourceTranslations(translationProjection)

            let avatarURLs = projection.avatarURLs
            avatarPrefetch?.cancel()
            avatarPrefetch = Task {
                await ImageLoader.prefetchAvatars(avatarURLs, maximumCount: avatarURLs.count)
            }

            if usesPublishedSnapshots, !current.hasFinishedLoadingSources || !fetchedPosts.isEmpty {
                let snapshot = TodayEditionSnapshot(edition: edition, sourcePosts: projection.sources.mapValues(\.post))
                await DisplaySnapshotCache.editions.save(snapshot, key: baseURL.absoluteString, at: Date())
            }
            guard !Task.isCancelled else { return }
            await translationPrewarm
        }
    }

    private func prepareSourceTranslations(_ projection: TodayBriefProjection) async {
        guard #available(iOS 26.0, *), !Task.isCancelled else { return }
        let originals = projection.sourceIDs.prefix(12).flatMap { id -> [String] in
            guard let source = projection.sources[id] else { return [] }
            let body = source.chineseText == nil ? source.originalText : nil
            let reply = LocalTranslatedText.chineseText(source.reply?.textZH) == nil ? source.reply?.text : nil
            let quote = LocalTranslatedText.chineseText(source.quote?.textZH) == nil ? source.quote?.originalText : nil
            return [body, reply, quote].compactMap { $0 }
        }
        await FeedTranslationCache.shared.pretranslate(originals)
    }

    private static func billingDate(daysAgo: Int = 0) -> String {
        let timeZone = TimeZone(identifier: "Asia/Shanghai")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let date = calendar.date(byAdding: .day, value: -daysAgo, to: Date())!
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withFullDate]
        return formatter.string(from: date)
    }

    @discardableResult
    private func restoreBalanceIfNeeded() -> String {
        let date = Self.billingDate()
        let key = ServerConfiguration.currentURL.absoluteString + "|" + date
        guard balanceKey != key else { return key }
        balanceRequest?.task.cancel()
        balanceRequest = nil
        balanceKey = key
        let saved = usesCostSnapshots
            ? DisplaySnapshotCache.billing.read(AliyunAccountBalance.self, key: key, maximumAge: 86400)
            : nil
        if let saved, saved.value.usage.date == date,
           saved.value.usage.yesterdayDate == Self.billingDate(daysAgo: 1) {
            balance = saved.value
            dailyCosts = .init(value: saved.value.usage, savedAt: saved.savedAt)
            balanceNeedsRetry = saved.value.hasMissingFigures
        } else {
            balance = nil
            dailyCosts = nil
            balanceNeedsRetry = false
        }
        return key
    }

    func loadBalance(force: Bool = false) async {
        let key = restoreBalanceIfNeeded()
        if let request = balanceRequest {
            await request.task.value
            if force && !request.forced { await loadBalance(force: true) }
            return
        }
        if !force, !balanceNeedsRetry, let savedAt = dailyCosts?.savedAt, balance != nil,
           Date().timeIntervalSince(savedAt) < 60 { return }
        let task = Task { await queryBalance(key: key, force: force) }
        balanceRequest = (task, force)
        await task.value
    }

    private func queryBalance(key: String, force: Bool) async {
        defer { if balanceKey == key && !Task.isCancelled { balanceRequest = nil } }
        do {
            let loaded = try await fetchBalance(force)
            guard !Task.isCancelled else { return }
            guard loaded.usage.date == Self.billingDate(),
                  loaded.usage.yesterdayDate == Self.billingDate(daysAgo: 1) else { throw APIError.invalidResponse }
            let receivedAt = Date()
            balance = loaded
            dailyCosts = .init(value: loaded.usage, savedAt: receivedAt)
            balanceNeedsRetry = loaded.hasMissingFigures
            if usesCostSnapshots { await DisplaySnapshotCache.billing.save(loaded, key: key, at: receivedAt) }
        } catch {
            guard !Task.isCancelled else { return }
            if dailyCosts?.value.date != Self.billingDate() {
                dailyCosts = nil
                balance = nil
            }
            balanceNeedsRetry = true
        }
    }

}

private func fetchTodayEditionSources(ids: [Int], baseURL: URL) async throws -> [Int: Post] {
    let batchSize = 50
    var loaded: [Int: Post] = [:]
    for start in stride(from: 0, to: ids.count, by: batchSize) {
        try Task.checkCancellation()
        let batch = ids[start..<min(start + batchSize, ids.count)]
        let requestedIDs = Set(batch)
        do {
            let posts = try await fetchTodayWorldPostBatch(ids: batch, baseURL: baseURL)
            for post in posts where requestedIDs.contains(post.id) {
                loaded[post.id] = post
            }
        } catch {
            try Task.checkCancellation()
            // Keep successful batches and let the reader retry the missing sources.
        }
    }
    return loaded
}

private struct TodayWorldPostBatchResponse: Decodable {
    let success: Bool
    let posts: [Post]
}

private func fetchTodayWorldPostBatch(ids: ArraySlice<Int>, baseURL: URL) async throws -> [Post] {
    var components = URLComponents(
        url: baseURL.appending(path: "api/ios/v1/post/batch"),
        resolvingAgainstBaseURL: false
    )
    components?.queryItems = [
        .init(name: "ids", value: ids.map(String.init).joined(separator: ",")),
        .init(name: "full", value: "1")
    ]
    guard let url = components?.url else { throw APIError.invalidURL }

    let request = URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 8)
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
    guard (200..<300).contains(http.statusCode) else { throw APIError.httpStatus(http.statusCode) }
    let decoded = try JSONDecoder().decode(TodayWorldPostBatchResponse.self, from: data)
    guard decoded.success else { throw APIError.invalidResponse }
    return decoded.posts
}

struct TodayWorldView: View {
    @Environment(\.rootTabIsActive) private var rootTabIsActive
    @Environment(\.rootTabIsSelected) private var rootTabIsSelected
    @Environment(\.rootBottomChromeHeight) private var bottomChromeHeight
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store: TodayWorldStore
    private let marketStore: MarketStore
    private let feedModel: NewsFeedViewModel?
    @State private var waitingForRechargeReturn = false
    @State private var showsStatus = false
    @State private var showsTools = false
    @State private var cardSelection: (date: String, index: Int)?
    @State private var groupJump: TodayBriefGroupJump?
    private static let reportStartID = "today-report-start"

    init(store: TodayWorldStore, marketStore: MarketStore, feedModel: NewsFeedViewModel?) {
        _store = StateObject(wrappedValue: store)
        self.marketStore = marketStore
        self.feedModel = feedModel
    }

    var body: some View {
        NavigationStack {
            GeometryReader { viewport in
                pageContent(viewport: viewport.size)
            }
            .background(TodayBriefStyle.surface)
            .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: rootTabIsActive && scenePhase == .active ? store.brief?.date : nil) {
            guard rootTabIsActive, scenePhase == .active, let date = store.brief?.date else { return }
            await store.observeActivity(editionDate: date)
        }
        .task(id: rootTabIsActive && scenePhase == .active) {
            guard rootTabIsActive, scenePhase == .active else { return }
            await store.loadReport()
            while !Task.isCancelled {
                do { try await Task.sleep(for: TodayWorldStore.publicationCheckInterval) }
                catch { return }
                await store.loadReport()
            }
        }
        .task(id: rootTabIsActive && scenePhase == .active) {
            guard rootTabIsActive, scenePhase == .active else { return }
            let refresh = waitingForRechargeReturn
            waitingForRechargeReturn = false
            await store.loadBalance(force: refresh)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
            while let day = calendar.dateInterval(of: .day, for: Date()) {
                do { try await Task.sleep(for: .seconds(max(0, day.end.timeIntervalSinceNow))) }
                catch { return }
                await store.loadBalance()
            }
        }
    }

    private func pageContent(viewport: CGSize) -> some View {
        ScrollViewReader { proxy in
            reportScrollView(viewport: viewport) {
                proxy.scrollTo(Self.reportStartID, anchor: .top)
            }
        }
    }

    private func reportScrollView(viewport: CGSize, scrollToTop: @escaping () -> Void) -> some View {
        let readingHeight = max(0, viewport.height - bottomChromeHeight - 8)
        let topInset = min(18, max(0, (readingHeight - 420) / 8))
        return ScrollView {
            TodayToolsMenu(
                waitingForRechargeReturn: $waitingForRechargeReturn,
                showsTools: $showsTools,
                balance: store.balance,
                dailyCosts: store.dailyCosts,
                isLoading: store.isLoadingBalance,
                needsRetry: store.balanceNeedsRetry,
                retry: { await store.loadBalance(force: true) },
                viewport: CGSize(width: viewport.width, height: readingHeight - topInset)
            ) {
                headerControls
            } report: { headingHeight in
                VStack(spacing: 8) {
                    if showsStatus, let editionNotice {
                        TodayEditionStatusDetails(
                            notice: editionNotice,
                            isRefreshing: store.isLoading,
                            retry: { await store.loadReport(force: true) }
                        )
                        .frame(maxWidth: TodayBriefStyle.maximumCardWidth)
                        .padding(.horizontal, TodayBriefStyle.horizontalInset)
                    }
                    if let brief = store.brief {
                        TodayBriefOverviewView(
                            brief: brief,
                            marketStore: marketStore,
                            feedModel: feedModel,
                            viewport: CGSize(
                                width: viewport.width,
                                height: readingHeight - topInset - headingHeight - 8
                            ),
                            isLoadingSources: store.isLoadingSources,
                            activity: store.activity.flatMap { $0.editionDate == brief.date ? $0 : nil },
                            activityNeedsRetry: store.activityNeedsRetry,
                            retryReport: { await store.loadReport(force: true) },
                            groupJump: groupJump,
                            selectedIndex: selectedCardIndex(for: brief.date)
                        )
                        .id(brief.date)
                    } else {
                        emptyReportView
                    }
                }
            }
            .padding(.top, topInset)
            .id(Self.reportStartID)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 4) {
            if let brief = store.brief, brief.sectionShortcuts.count > 1 {
                TodayBriefGroupBar(brief: brief, selectedIndex: selectedCardIndex(for: brief.date).wrappedValue) { title in
                    showsTools = false
                    showsStatus = false
                    groupJump = TodayBriefGroupJump(title: title)
                    scrollToTop()
                }
            }
        }
        .padding(.bottom, bottomChromeHeight + 8)
        .onChange(of: store.brief?.date) { _, date in
            if cardSelection?.date != date { cardSelection = nil }
        }
        .onChange(of: showsTools) { _, open in
            if open { showsStatus = false }
        }
        .onChange(of: rootTabIsSelected) { _, selected in
            if !selected {
                showsTools = false
                showsStatus = false
            }
        }
    }

    private func selectedCardIndex(for date: String) -> Binding<Int> {
        Binding {
            guard let cardSelection, cardSelection.date == date else { return 0 }
            return cardSelection.index
        } set: { index in
            guard store.brief?.date == date else { return }
            cardSelection = (date, index)
        }
    }

    @ViewBuilder
    private var headerControls: some View {
        if let date = store.brief?.date ?? store.report?.date,
           let label = TodayBriefDate.edition(date) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(TodayBriefStyle.secondary)
                .accessibilityAddTraits(.isHeader)
        }
        Spacer(minLength: 4)
        if let editionNotice {
            TodayEditionStatusButton(notice: editionNotice, isOpen: showsStatus) {
                showsTools = false
                showsStatus.toggle()
            }
        }
    }

    private var emptyReportView: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 12) {
                Text(reportStatusTitle)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if let reason = reportStatusReason, !reason.isEmpty {
                    Text(reason).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
                }
                if let report = store.report {
                    TodayBriefStyle.rule.frame(height: 1)
                    HStack(spacing: 24) {
                        reportMetric(report.postCount, "条动态")
                        reportMetric(report.sourceCount, "个信息源")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let sections = store.report?.report.sections, !sections.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("栏目收录").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 6)
                    ForEach(sections, id: \.section_key) { section in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(section.section_name).font(.headline)
                                Spacer()
                                Text("\(section.postCount) 条").font(.subheadline.monospacedDigit())
                                    .foregroundStyle(TodayBriefStyle.accent)
                            }
                        }
                        .padding(.vertical, 12)
                        Divider()
                    }
                }
            }
            Button {
                Task { await store.load(force: true) }
            } label: {
                Label(store.isLoading ? "刷新中…" : "刷新日报", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            }
            .disabled(store.isLoading)
            .tint(TodayBriefStyle.accent)
        }
        .padding(.horizontal, TodayBriefStyle.horizontalInset)
        .padding(.vertical, 18)
        .accessibilityIdentifier("today-status-scroll")
    }

    private func reportMetric(_ count: Int, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("\(count)").font(.title2.monospacedDigit().weight(.semibold))
            Text(unit).font(.caption)
        }
        .accessibilityElement(children: .combine)
    }

    private var reportStatusTitle: String {
        if store.errorMessage != nil { return "日报加载失败" }
        guard let report = store.report else { return store.isLoading ? "正在加载日报" : "暂无日报" }
        if report.admission?.state == "paused" { return "生成已暂停" }
        if report.report.final?.status == "failed" { return "日报生成失败" }
        if report.isGenerating { return "正在生成日报" }
        return "本期日报尚未发布"
    }

    private var reportStatusReason: String? {
        if let error = store.errorMessage { return error }
        if let admission = store.report?.admission, admission.state == "paused" {
            if admission.reason_codes.contains("edition_cost_limit") {
                return "预计生成费用超出本期预算。"
            }
            return "生成暂时无法继续。"
        }
        return nil
    }

    private var cachedEditionStatus: String? {
        guard let report = store.report else { return nil }
        if report.admission?.reason_codes.contains("edition_cost_limit") == true,
           report.admission?.state == "paused" {
            return "本期生成已达预算上限，正在查看上期日报"
        }
        return "\(reportStatusTitle)，正在查看上期日报"
    }

    private var editionNotice: TodayEditionNotice? {
        guard let brief = store.brief else { return nil }
        let error = store.errorMessage.map { "\($0)。正在查看上次加载的日报。" }
        let message = error ?? (store.isShowingCachedEdition ? cachedEditionStatus : nil)
        let report = store.report.flatMap { $0.date == brief.date ? $0 : nil }
        let contentIssues = (report?.diagnostics ?? []).filter { $0.scope == "content" }
        let visibleIssues = contentIssues.filter { $0.reasonCode != "subscriber_only" }
        let subscriberItemIDs = Set(contentIssues.filter { $0.reasonCode == "subscriber_only" }.map(\.itemID))
            .subtracting(visibleIssues.map(\.itemID))
        let hiddenCount = (report?.report.final?.failedItems ?? [])
            .filter { !$0.itemID.isEmpty && subscriberItemIDs.contains($0.itemID) }.count
        let missingCount = report?.generation?.unfinishedIssueCount.map { max(0, $0 - hiddenCount) }
        let isPartial = brief.isPartial
            && (hiddenCount == 0 || missingCount != 0 || !visibleIssues.isEmpty)
        guard message != nil || isPartial else { return nil }
        let reasons = visibleIssues.map { issue in
            if let name = issue.systemName, !name.isEmpty { return "\(todayBriefSystemName(name)) · \(issue.reason)" }
            return issue.reason
        }
        return TodayEditionNotice(
            message: message,
            isPartial: isPartial,
            missingCount: missingCount.flatMap { $0 > 0 ? $0 : nil },
            reasons: TodayReadingEvent.unique(reasons),
            publishedAt: report?.completedAt.flatMap(TodayBriefDate.timestamp),
            canRetry: error != nil
        )
    }
}

func todayWorldSourceAvatarURL(_ key: String) -> URL? {
    let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
    return MediaURL.image("/api/ios/v1/today-world/avatars/\(encoded)?v=2")
}

// Reading content stays tied to explicit report references; facts are not inferred to be separate events.
struct TodayReadingEvent: Identifiable, Sendable {
    let id: String
    let text: String
    let sourceLabel: String
    let companySystemKey: String?
    let postIDs: [Int]

    static func canonical(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { !$0.isWhitespace }
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？!?，,；;：:."))
    }

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter {
            let key = canonical($0)
            return !key.isEmpty && seen.insert(key).inserted
        }
    }

    // Exact sentence matching only: never collapse different numbers, negations or qualifications.
    static func additionalDetails(_ values: [String], excluding existing: [String]) -> [String] {
        func sentences(_ text: String) -> [String] {
            var result: [String] = []
            var current = ""
            for character in text {
                current.append(character)
                if "。！？\n".contains(character) {
                    result.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                    current = ""
                }
            }
            if !current.isEmpty { result.append(current.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return result
        }
        var seen = Set(existing.flatMap { sentences($0).map(canonical) })
        return values.compactMap { value in
            let fresh = sentences(value).filter {
                let key = canonical($0)
                return !key.isEmpty && seen.insert(key).inserted
            }.joined()
            return fresh.isEmpty ? nil : fresh
        }
    }

    static func highlight(_ item: TodayWorldFinalReportOverviewItem, systems: [TodayWorldFinalReportSystem]) -> Self {
        let itemPostIDs = Set(item.postIDs)
        let related = systems.filter {
            item.systemKeys.contains($0.systemKey) || !itemPostIDs.isDisjoint(with: $0.postIDs)
        }
        let ids = item.postIDs.isEmpty ? related.flatMap(\.postIDs) : item.postIDs
        let sourceIDs = Set(ids.filter { $0 > 0 })
        let systemKeys = Set(item.systemKeys)
        return Self(id: item.id, text: item.text,
                    sourceLabel: unique(related.map { todayBriefSystemName($0.systemName) }).joined(separator: " · "),
                    companySystemKey: systemKeys.count == 1 ? systemKeys.first : nil,
                    postIDs: sourceIDs.sorted())
    }
}

struct TodaySourcePresentation: Identifiable, Sendable {
    let post: Post
    let originalText: String
    let chineseText: String?
    let reply: XReplyContext?
    let quote: XQuotedPost?
    let author: String
    let avatarURL: URL?
    let quoteAvatarURL: URL?
    let time: String?

    var id: Int { post.id }

    init(post: Post) {
        self.post = post
        originalText = post.xStoredOriginalContent
        chineseText = post.xOriginalChineseText
            ?? (post.hasTranslation && !post.needsXTranslation ? post.displayContent : nil)
        reply = post.xReplyContext
        let sourceQuote = post.xQuotedPost
        quote = sourceQuote
        author = post.authorName
        avatarURL = post.avatarURL
        quoteAvatarURL = sourceQuote?.author?.profileImageURL.flatMap(URL.init(string:))
        time = post.articlePostAt.flatMap(TodayBriefDate.timestamp) ?? post.formattedTime
    }
}
