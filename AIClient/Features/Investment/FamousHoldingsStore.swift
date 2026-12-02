import Foundation
import Observation

@MainActor
@Observable
final class FamousHoldingsStore {
    struct Overview {
        let managers: [HoldingsPortfolioReport]
        let disclaimer: String

        init(_ source: FamousHoldings) {
            managers = source.managers.map(HoldingsPortfolioReport.init)
            disclaimer = source.disclaimer
        }
    }

    private(set) var holdings: Overview?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private struct Detail {
        let summaryLoadID: UUID
        let report: HoldingsPortfolioReport
    }

    private var managerDetails: [String: Detail] = [:]
    private var detailErrors: [UUID: String] = [:]
    @ObservationIgnored private var detailTasks: [UUID: Task<Void, Never>] = [:]

    private let service: MarketService
    private var lastLoadedAt: Date?
    private var hasLoadedCache = false
    @ObservationIgnored private var overviewTask: Task<Void, Never>?

    init(baseURL: URL = ServerConfiguration.currentURL, session: URLSession? = nil) {
        service = MarketService(baseURL: baseURL, session: session)
    }

    func load(force: Bool = false) async {
        if let overviewTask {
            await overviewTask.value
            return
        }
        if !force, holdings != nil,
           let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < 5 * 60 { return }
        let task = Task { await refreshOverview() }
        overviewTask = task
        await task.value
    }

    private func refreshOverview() async {
        isLoading = true
        defer {
            isLoading = false
            overviewTask = nil
        }
        if !hasLoadedCache {
            let cached = await Task.detached(priority: .userInitiated) {
                FamousHoldingsCache.load().map(Overview.init)
            }.value
            guard !Task.isCancelled else { return }
            if let cached { accept(cached) }
            hasLoadedCache = true
        }
        do {
            let value = try await service.famousHoldings()
            guard !Task.isCancelled else { return }
            let overview = await Task.detached(priority: .userInitiated) { Overview(value) }.value
            guard !Task.isCancelled else { return }
            accept(overview)
            lastLoadedAt = Date()
            await Task.detached(priority: .utility) { FamousHoldingsCache.save(value) }.value
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = NetworkErrorPresentation.message(for: error)
        }
    }

    private func accept(_ overview: Overview) {
        for task in detailTasks.values { task.cancel() }
        detailErrors.removeAll()
        let managerKeys = Set(overview.managers.map(\.id))
        managerDetails = managerDetails.filter { managerKeys.contains($0.key) }
        for summary in overview.managers where summary.manager.hasCompletePositions {
            rememberComplete(summary, for: summary)
        }
        holdings = overview
    }

    private func rememberComplete(_ candidate: HoldingsPortfolioReport, for summary: HoldingsPortfolioReport) {
        let key = summary.id
        let requested = summary.manager.reportIdentity
        let accepted: HoldingsPortfolioReport
        if let previous = managerDetails[key]?.report,
           previous.manager.reportIdentity.covers(requested),
           !candidate.manager.reportIdentity.covers(previous.manager.reportIdentity) {
            // A detail endpoint can already be ahead of the next overview. Keep the accepted filing
            // when the response goes backwards or the two newer accessions cannot be ordered.
            accepted = previous
        } else {
            accepted = candidate
        }
        managerDetails[key] = Detail(summaryLoadID: summary.loadID, report: accepted)
    }

    func report(for summary: HoldingsPortfolioReport) -> HoldingsPortfolioReport {
        guard let detail = managerDetails[summary.id]?.report,
              detail.manager.reportIdentity.covers(summary.manager.reportIdentity) else { return summary }
        return detail
    }

    func detailError(for summary: HoldingsPortfolioReport) -> String? {
        detailErrors[summary.loadID]
    }

    func loadDetail(for summary: HoldingsPortfolioReport) async {
        guard !Task.isCancelled, isCurrent(summary), !summary.manager.hasCompletePositions,
              managerDetails[summary.id]?.summaryLoadID != summary.loadID else { return }
        if let task = detailTasks[summary.loadID] {
            await task.value
            return
        }
        detailErrors[summary.loadID] = nil
        let task = Task { [weak self] in
            guard let self else { return }
            await self.fetchDetail(for: summary)
        }
        detailTasks[summary.loadID] = task
        await task.value
    }

    private func fetchDetail(for summary: HoldingsPortfolioReport) async {
        let requested = summary.manager.reportIdentity
        defer { detailTasks[summary.loadID] = nil }
        do {
            let payload = try await service.famousHoldings(managerKey: requested.managerKey)
            guard !Task.isCancelled, isCurrent(summary) else { return }
            guard let detail = payload.managers.first(where: { $0.reportIdentity.covers(requested) }),
                  detail.hasCompletePositions else {
                detailErrors[summary.loadID] = "完整持仓暂未返回"
                return
            }
            let report = await Task.detached(priority: .userInitiated) { HoldingsPortfolioReport(detail) }.value
            guard !Task.isCancelled, isCurrent(summary) else { return }
            rememberComplete(report, for: summary)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent(summary) else { return }
            detailErrors[summary.loadID] = NetworkErrorPresentation.message(for: error)
        }
    }

    private func isCurrent(_ summary: HoldingsPortfolioReport) -> Bool {
        holdings?.managers.contains(where: { $0.loadID == summary.loadID }) == true
    }
}

private enum FamousHoldingsCache {
    private static let payloadKey = "market.famous-holdings.cache.v6"
    private static let savedAtKey = "market.famous-holdings.cache.saved-at.v6"
    private static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    static func load() -> FamousHoldings? {
        let defaults = UserDefaults.standard
        let savedAt = defaults.double(forKey: savedAtKey)
        guard savedAt > 0, Date().timeIntervalSince1970 - savedAt <= maxAge,
              let data = defaults.data(forKey: payloadKey) else { return nil }
        return try? JSONDecoder().decode(FamousHoldings.self, from: data)
    }

    static func save(_ holdings: FamousHoldings) {
        guard let data = try? JSONEncoder().encode(holdings) else { return }
        let defaults = UserDefaults.standard
        defaults.set(data, forKey: payloadKey)
        defaults.set(Date().timeIntervalSince1970, forKey: savedAtKey)
    }
}
