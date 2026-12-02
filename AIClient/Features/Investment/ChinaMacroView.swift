import Charts
import Observation
import SwiftUI

private func chinaMacroValue(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(abs(value) >= 100 ? 1 : 2)))
}

private enum ChinaMacroTimestamp {
    private static let full = formatter("yyyy-MM-dd HH:mm")
    private static let short = formatter("MM-dd HH:mm")

    static func string(_ date: Date?, includeYear: Bool = true) -> String {
        guard let date else { return "尚未完成刷新" }
        return (includeYear ? full : short).string(from: date)
    }

    private static func formatter(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = pattern
        return formatter
    }
}

struct ChinaMacroYear: Identifiable, Equatable {
    struct Period: Equatable {
        let label: String
        let isCumulative: Bool
        let sourceURL: URL
    }

    let year: Int
    var gdpGrowth: Double?
    var unemployment: Double?
    var inflation: Double?
    var lendingRate: Double?
    var depositRate: Double?
    var mortgageRate: Double?
    var householdLeverage: Double?
    var debtServiceRatio: Double?
    var incomeSurplusRate: Double?
    var consumerConfidence: Double?
    var electricityTotalGrowth: Double?
    var electricityPrimaryGrowth: Double?
    var electricitySecondaryGrowth: Double?
    var electricityTertiaryGrowth: Double?
    var electricityResidentialGrowth: Double?
    var privateCredit: Double?
    var periods: [ChinaMacroMetric: Period] = [:]

    var id: Int { year }
}

enum ChinaMacroMetric: String, CaseIterable, Identifiable {
    case gdpGrowth = "gdp_growth"
    case unemployment
    case inflation
    case lendingRate = "lending_rate"
    case depositRate = "deposit_rate"
    case mortgageRate = "mortgage_rate"
    case householdLeverage = "household_leverage"
    case debtServiceRatio = "debt_service_ratio"
    case incomeSurplusRate = "income_surplus_rate"
    case consumerConfidence = "consumer_confidence"
    case electricityTotalGrowth = "electricity_total_growth"
    case electricityPrimaryGrowth = "electricity_primary_growth"
    case electricitySecondaryGrowth = "electricity_secondary_growth"
    case electricityTertiaryGrowth = "electricity_tertiary_growth"
    case electricityResidentialGrowth = "electricity_residential_growth"
    case privateCredit = "private_credit"

    var id: Self { self }

    var title: String {
        switch self {
        case .gdpGrowth: "GDP"
        case .unemployment: "失业率"
        case .inflation: "通胀"
        case .lendingRate: "贷款利率"
        case .depositRate: "存款利率"
        case .mortgageRate: "房贷利率"
        case .householdLeverage: "居民杠杆率"
        case .debtServiceRatio: "偿债率"
        case .incomeSurplusRate: "收支结余率"
        case .consumerConfidence: "消费信心"
        case .electricityTotalGrowth: "全社会"
        case .electricityPrimaryGrowth: "第一产业"
        case .electricitySecondaryGrowth: "第二产业"
        case .electricityTertiaryGrowth: "第三产业"
        case .electricityResidentialGrowth: "居民生活"
        case .privateCredit: "私人部门信贷"
        }
    }

    var longTitle: String {
        switch self {
        case .gdpGrowth: "国内生产总值年增长率"
        case .unemployment: "失业人口占劳动力比重"
        case .inflation: "居民消费价格年涨幅"
        case .lendingRate: "银行贷款利率"
        case .depositRate: "商业银行存款利率"
        case .mortgageRate: "5年期以上 LPR（房贷定价基准）"
        case .householdLeverage: "居民部门总信贷 / GDP"
        case .debtServiceRatio: "私人非金融部门偿债率"
        case .incomeSurplusRate: "居民收支结余率（估算）"
        case .consumerConfidence: "消费者信心指数"
        case .electricityTotalGrowth: "全社会用电量同比增速"
        case .electricityPrimaryGrowth: "第一产业用电量同比增速"
        case .electricitySecondaryGrowth: "第二产业用电量同比增速"
        case .electricityTertiaryGrowth: "第三产业用电量同比增速"
        case .electricityResidentialGrowth: "城乡居民生活用电量同比增速"
        case .privateCredit: "私人部门银行信贷 / GDP"
        }
    }

    var shortDescription: String {
        switch self {
        case .gdpGrowth: "衡量经济总量相较上一年的实际增长速度"
        case .unemployment: "失业人口占全部劳动力的比例"
        case .inflation: "居民日常消费的一篮子商品与服务价格变化"
        case .lendingRate: "银行向优质客户发放贷款时的参考利率"
        case .depositRate: "居民将资金存入银行可获得的年化回报"
        case .mortgageRate: "5年期以上LPR，常用于住房贷款定价参考"
        case .householdLeverage: "居民及服务居民的非营利机构总债务占GDP比例，反映家庭部门杠杆水平"
        case .debtServiceRatio: "私人非金融部门用于偿还本金和利息的收入占比；包含居民与非金融企业，不等同于居民房贷还款压力"
        case .incomeSurplusRate: "按（人均可支配收入－人均消费支出）÷人均可支配收入计算，是居民储蓄能力的近似观察值"
        case .consumerConfidence: "反映消费者对经济、收入和消费前景的主观判断；年度图取当年最后一个可用月"
        case .electricityTotalGrowth: "全社会用电量变化，是观察实体经济与生活需求活跃度的高频指标"
        case .electricityPrimaryGrowth: "农业、林业、牧业和渔业等第一产业用电变化"
        case .electricitySecondaryGrowth: "工业与建筑业等第二产业用电变化，更直接反映生产景气"
        case .electricityTertiaryGrowth: "服务业用电变化，辅助观察服务消费与数字经济活力"
        case .electricityResidentialGrowth: "城乡居民日常生活用电变化，辅助观察生活需求"
        case .privateCredit: "银行对私人部门信贷占GDP的比例，反映杠杆水平"
        }
    }

    var sourceName: String {
        switch self {
        case .mortgageRate: "中国人民银行"
        case .householdLeverage: "国际清算银行"
        case .debtServiceRatio: "国际清算银行"
        case .incomeSurplusRate: "国家统计局（估算）"
        case .consumerConfidence: "OECD"
        case .electricityTotalGrowth, .electricityPrimaryGrowth, .electricitySecondaryGrowth,
             .electricityTertiaryGrowth, .electricityResidentialGrowth: "国家能源局"
        default: "世界银行"
        }
    }

    var color: Color {
        switch self {
        case .gdpGrowth: InvestmentDesign.accent
        case .unemployment: .cyan
        case .inflation: .orange
        case .lendingRate: InvestmentDesign.accent
        case .depositRate: .green
        case .mortgageRate: .pink
        case .householdLeverage: .indigo
        case .debtServiceRatio: .red
        case .incomeSurplusRate: .green
        case .consumerConfidence: .teal
        case .electricityTotalGrowth: .yellow
        case .electricityPrimaryGrowth: .green
        case .electricitySecondaryGrowth: .orange
        case .electricityTertiaryGrowth: .blue
        case .electricityResidentialGrowth: .pink
        case .privateCredit: .purple
        }
    }

    func value(in year: ChinaMacroYear) -> Double? {
        switch self {
        case .gdpGrowth: year.gdpGrowth
        case .unemployment: year.unemployment
        case .inflation: year.inflation
        case .lendingRate: year.lendingRate
        case .depositRate: year.depositRate
        case .mortgageRate: year.mortgageRate
        case .householdLeverage: year.householdLeverage
        case .debtServiceRatio: year.debtServiceRatio
        case .incomeSurplusRate: year.incomeSurplusRate
        case .consumerConfidence: year.consumerConfidence
        case .electricityTotalGrowth: year.electricityTotalGrowth
        case .electricityPrimaryGrowth: year.electricityPrimaryGrowth
        case .electricitySecondaryGrowth: year.electricitySecondaryGrowth
        case .electricityTertiaryGrowth: year.electricityTertiaryGrowth
        case .electricityResidentialGrowth: year.electricityResidentialGrowth
        case .privateCredit: year.privateCredit
        }
    }

    var unitSuffix: String { self == .consumerConfidence ? "点" : "%" }
}

private struct ChinaMacroAPIEnvelope: Decodable { let data: ChinaMacroAPISnapshot }
private struct ChinaMacroAPISnapshot: Decodable {
    let observations: [ChinaMacroAPIObservation]
    let generatedAt: String

    enum CodingKeys: String, CodingKey {
        case observations
        case generatedAt = "generated_at"
    }
}
struct ChinaMacroAPIObservation: Decodable {
    let metricKey: String
    let period: String
    let periodDate: String
    let frequency: String
    let value: Double
    let sourceURL: URL
    let metadata: PeriodMetadata?

    struct PeriodMetadata: Decodable {
        let coverage: String?
        let selectedQuarter: Int?
        let selectedMonth: Int?
        let announcementDate: String?

        enum CodingKeys: String, CodingKey {
            case coverage
            case selectedQuarter = "selected_quarter"
            case selectedMonth = "selected_month"
            case announcementDate = "announcement_date"
        }
    }

    enum CodingKeys: String, CodingKey {
        case metricKey = "metric_key"
        case periodDate = "period_date"
        case sourceURL = "source_url"
        case period, frequency, value, metadata
    }

    func periodLabel(year: Int) -> String {
        if let coverage = metadata?.coverage, !coverage.isEmpty { return "\(year) 年 \(coverage)" }
        if let quarter = metadata?.selectedQuarter { return "\(year) 年第 \(quarter) 季度" }
        if let month = metadata?.selectedMonth { return "\(year) 年 \(month) 月" }
        if let announced = metadata?.announcementDate { return announced }
        return period == String(year) ? "\(year) 年" : period
    }
}

private struct ChinaMacroSeries {
    struct Point: Identifiable {
        let year: Int
        let value: Double
        let period: ChinaMacroYear.Period
        let segment: Int

        var id: Int { year }
    }

    let points: [Point]
    let average: Double?
    let minimum: Double?
    let maximum: Double?
    private let indices: [Int: Int]

    init(metric: ChinaMacroMetric, newestFirst years: [ChinaMacroYear]) {
        var points: [Point] = []
        var indices: [Int: Int] = [:]
        for year in years.reversed() {
            guard let value = metric.value(in: year), let period = year.periods[metric] else { continue }
            let segment = points.last.flatMap { $0.year == year.year - 1 ? $0.segment : nil } ?? year.year
            indices[year.year] = points.count
            points.append(Point(year: year.year, value: value, period: period, segment: segment))
        }
        self.points = points
        self.indices = indices
        let values = points.lazy.map(\.value)
        average = points.isEmpty ? nil : values.reduce(0, +) / Double(points.count)
        minimum = values.min()
        maximum = values.max()
    }

    var yearDomain: ClosedRange<Int>? {
        guard let first = points.first?.year, let last = points.last?.year else { return nil }
        return first == last ? (first - 1)...(last + 1) : first...last
    }

    func index(nearest year: Int?) -> Int? {
        guard let year else { return points.indices.last }
        if let index = indices[year] { return index }
        guard let next = points.firstIndex(where: { $0.year > year }) else { return points.indices.last }
        guard next > 0 else { return next }
        return year - points[next - 1].year <= points[next].year - year ? next - 1 : next
    }

    func point(nearest year: Int?) -> Point? {
        index(nearest: year).map { points[$0] }
    }

    func isIsolated(_ point: Point) -> Bool {
        indices[point.year - 1] == nil && indices[point.year + 1] == nil
    }
}

struct ChinaMacroSnapshot {
    fileprivate let series: [ChinaMacroMetric: ChinaMacroSeries]
    let years: [ChinaMacroYear]
    let latestGrowth: ChinaMacroAPIObservation?
    let latestInflation: ChinaMacroAPIObservation?
    let generatedAt: Date
}

struct ChinaMacroService {
    private let session: URLSession
    private let appBaseURL: URL

    init(session: URLSession = .shared, appBaseURL: URL = ServerConfiguration.currentURL) {
        self.session = session
        self.appBaseURL = appBaseURL
    }

    func history(onCached: (@MainActor (ChinaMacroSnapshot) -> Void)?) async throws -> ChinaMacroSnapshot {
        let url = appBaseURL.appending(path: "api/ios/v1/economy/china-macro")
        var request = URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await loadDisplayPage(request: request, session: session, onCached: onCached) { data in
            let snapshot = try JSONDecoder().decode(ChinaMacroAPIEnvelope.self, from: data).data
            let newest = snapshot.observations.sorted { $0.periodDate > $1.periodDate }
            let years = Self.merge(newestFirst: newest)
            guard !years.isEmpty, let generatedAt = Self.parseServerTimestamp(snapshot.generatedAt) else {
                throw URLError(.cannotParseResponse)
            }
            let series = Dictionary(uniqueKeysWithValues: ChinaMacroMetric.allCases.map {
                ($0, ChinaMacroSeries(metric: $0, newestFirst: years))
            })
            return ChinaMacroSnapshot(
                series: series, years: years,
                latestGrowth: newest.first { $0.metricKey == "gdp_growth_recent" },
                latestInflation: newest.first { $0.metricKey == "inflation_recent" },
                generatedAt: generatedAt
            )
        }
    }

    static func parseServerTimestamp(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)
    }

    private static func merge(newestFirst observations: [ChinaMacroAPIObservation]) -> [ChinaMacroYear] {
        var years: [Int: ChinaMacroYear] = [:]
        for observation in observations {
            guard let year = Int(observation.period.prefix(4)), year >= 2000,
                  let metric = ChinaMacroMetric(rawValue: observation.metricKey) else { continue }
            var item = years[year] ?? ChinaMacroYear(
                    year: year,
                    gdpGrowth: nil,
                    unemployment: nil,
                    inflation: nil,
                    lendingRate: nil,
                    depositRate: nil,
                    mortgageRate: nil,
                    householdLeverage: nil,
                    debtServiceRatio: nil,
                    incomeSurplusRate: nil,
                    consumerConfidence: nil,
                    electricityTotalGrowth: nil,
                    electricityPrimaryGrowth: nil,
                    electricitySecondaryGrowth: nil,
                    electricityTertiaryGrowth: nil,
                    electricityResidentialGrowth: nil,
                    privateCredit: nil
            )
            guard item.periods[metric] == nil else { continue }
            switch metric {
            case .gdpGrowth: item.gdpGrowth = observation.value
            case .unemployment: item.unemployment = observation.value
            case .inflation: item.inflation = observation.value
            case .lendingRate: item.lendingRate = observation.value
            case .depositRate: item.depositRate = observation.value
            case .mortgageRate: item.mortgageRate = observation.value
            case .householdLeverage: item.householdLeverage = observation.value
            case .debtServiceRatio: item.debtServiceRatio = observation.value
            case .incomeSurplusRate: item.incomeSurplusRate = observation.value
            case .consumerConfidence: item.consumerConfidence = observation.value
            case .electricityTotalGrowth: item.electricityTotalGrowth = observation.value
            case .electricityPrimaryGrowth: item.electricityPrimaryGrowth = observation.value
            case .electricitySecondaryGrowth: item.electricitySecondaryGrowth = observation.value
            case .electricityTertiaryGrowth: item.electricityTertiaryGrowth = observation.value
            case .electricityResidentialGrowth: item.electricityResidentialGrowth = observation.value
            case .privateCredit: item.privateCredit = observation.value
            }
            item.periods[metric] = ChinaMacroYear.Period(
                label: observation.periodLabel(year: year),
                isCumulative: observation.frequency == "cumulative",
                sourceURL: observation.sourceURL
            )
            years[year] = item
        }
        return years.values
            .filter {
                $0.gdpGrowth != nil || $0.unemployment != nil || $0.inflation != nil ||
                    $0.lendingRate != nil || $0.depositRate != nil ||
                    $0.mortgageRate != nil || $0.householdLeverage != nil || $0.debtServiceRatio != nil ||
                    $0.incomeSurplusRate != nil || $0.consumerConfidence != nil || $0.electricityTotalGrowth != nil ||
                    $0.electricityPrimaryGrowth != nil || $0.electricitySecondaryGrowth != nil ||
                    $0.electricityTertiaryGrowth != nil || $0.electricityResidentialGrowth != nil || $0.privateCredit != nil
            }
            .sorted { $0.year > $1.year }
    }
}

@MainActor
@Observable
final class ChinaMacroStore {
    private(set) var years: [ChinaMacroYear] = []
    private var seriesByMetric: [ChinaMacroMetric: ChinaMacroSeries] = [:]

    fileprivate func series(for metric: ChinaMacroMetric) -> ChinaMacroSeries {
        seriesByMetric[metric] ?? ChinaMacroSeries(metric: metric, newestFirst: [])
    }
    var isLoading = false
    var loadError = false
    var latestGrowth: ChinaMacroAPIObservation?
    var latestInflation: ChinaMacroAPIObservation?
    var lastUpdatedAt: Date?
    private var lastLoadedAt: Date?
    @ObservationIgnored private var request: Task<Void, Never>?
    private let service: ChinaMacroService

    init(service: ChinaMacroService = ChinaMacroService()) {
        self.service = service
    }

    func loadIfNeeded() async {
        if request == nil, let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < 300 { return }
        await load()
    }

    func load() async {
        guard !Task.isCancelled else { return }
        if let request {
            await request.value
            return
        }
        let task = Task { await refresh() }
        request = task
        await task.value
    }

    private func refresh() async {
        isLoading = true
        loadError = false
        defer {
            isLoading = false
            request = nil
        }
        do {
            let snapshot: ChinaMacroSnapshot
            if years.isEmpty {
                snapshot = try await service.history { cached in self.apply(cached) }
            } else {
                snapshot = try await service.history(onCached: nil)
            }
            apply(snapshot)
            loadError = years.isEmpty
            lastLoadedAt = Date()
        } catch is CancellationError {
            return
        } catch {
            loadError = true
        }
    }
    private func apply(_ snapshot: ChinaMacroSnapshot) {
        years = snapshot.years
        seriesByMetric = snapshot.series
        latestGrowth = snapshot.latestGrowth
        latestInflation = snapshot.latestInflation
        lastUpdatedAt = snapshot.generatedAt
    }
}

private enum ChinaMacroSection: String, CaseIterable, Identifiable {
    case overview = "总览"
    case growth = "增长"
    case prices = "物价"
    case rates = "利率"
    case credit = "信用"
    case energy = "用电"

    var id: Self { self }

    var metrics: [ChinaMacroMetric] {
        switch self {
        case .overview: []
        case .growth: [.gdpGrowth, .unemployment]
        case .prices: [.inflation, .depositRate]
        case .rates: [.mortgageRate, .lendingRate, .depositRate]
        case .credit: [.householdLeverage, .debtServiceRatio, .incomeSurplusRate, .consumerConfidence, .privateCredit]
        case .energy: [.electricityTotalGrowth, .electricitySecondaryGrowth, .electricityTertiaryGrowth, .electricityResidentialGrowth, .electricityPrimaryGrowth]
        }
    }

    var title: String {
        switch self {
        case .overview: "中国经济脉搏"
        case .growth: "增长动能"
        case .prices: "价格与居民资金"
        case .rates: "利率环境"
        case .credit: "信用与杠杆"
        case .energy: "用电与实体活力"
        }
    }

}

private struct ChinaMacroPresentation: Identifiable {
    let metric: ChinaMacroMetric
    let year: Int?
    var id: String { "\(metric.rawValue)-\(year ?? -1)" }
}

struct ChinaMacroView: View {
    @Environment(\.rootTabIsActive) private var rootTabIsActive
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var store = ChinaMacroStore()
    @State private var section = ChinaMacroSection.overview
    @State private var metric = ChinaMacroMetric.gdpGrowth
    @State private var selectedYear: Int?
    @State private var presentation: ChinaMacroPresentation?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                sectionPicker
                header
                if store.loadError && !store.years.isEmpty {
                    Button {
                        Task { await store.load() }
                    } label: {
                        Label("更新失败，点按重试", systemImage: "arrow.clockwise")
                            .font(.caption)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                }
                if store.isLoading && store.years.isEmpty {
                    ContentLoadingPlaceholder(title: "正在读取宏观数据", layout: .chart)
                } else if store.loadError && store.years.isEmpty {
                    unavailable
                } else if section == .overview {
                    snapshotBar
                    overview
                    sourceFooter
                } else {
                    detail
                    sourceFooter
                }
            }
            .padding(.horizontal, InvestmentDesign.pageInset)
            .padding(.top, 14)
            .padding(.bottom, 64)
        }
        .background(InvestmentDesign.surface)
        .task(id: rootTabIsActive && scenePhase == .active) {
            guard rootTabIsActive, scenePhase == .active else { return }
            await store.loadIfNeeded()
            guard !Task.isCancelled else { return }
            if ProcessInfo.processInfo.arguments.contains("--china-macro-household-preview") {
                presentation = ChinaMacroPresentation(metric: .householdLeverage, year: nil)
            } else if ProcessInfo.processInfo.arguments.contains("--china-macro-confidence-preview") {
                section = .credit
                metric = .consumerConfidence
                presentation = ChinaMacroPresentation(metric: .consumerConfidence, year: nil)
            } else if ProcessInfo.processInfo.arguments.contains("--china-macro-energy-preview") {
                section = .energy
                metric = .electricityTotalGrowth
            } else if ProcessInfo.processInfo.arguments.contains("--china-macro-sheet-preview") {
                presentation = ChinaMacroPresentation(metric: .gdpGrowth, year: nil)
            }
        }
        .appSheet(item: $presentation) { item in
            ChinaMacroMetricSheet(
                metric: item.metric,
                series: store.series(for: item.metric),
                initialYear: item.year,
                updatedAt: store.lastUpdatedAt
            )
                .appPresentationDetents([.large])
                .appPresentationCornerRadius(24)
        }
    }

    private func selectSection(_ newSection: ChinaMacroSection) {
        guard newSection != section else { return }
        section = newSection
        if let first = newSection.metrics.first { metric = first }
        selectedYear = nil
    }

    private var header: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Label(
                latestYear.map { "收录至 \(String($0)) 年" } ?? "正在更新数据",
                systemImage: "calendar"
            )
            if let updatedAt = store.lastUpdatedAt {
                Label(ChinaMacroTimestamp.string(updatedAt, includeYear: false), systemImage: "arrow.clockwise")
            }
            if store.isLoading && !store.years.isEmpty {
                ProgressView().controlSize(.mini)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sectionPicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(ChinaMacroSection.allCases) { item in
                        let selected = section == item
                        Button { selectSection(item) } label: {
                            Text(item.rawValue)
                                .font(.subheadline.weight(selected ? .semibold : .medium))
                                .foregroundStyle(selected ? ResearchDesign.accent : .secondary)
                                .fixedSize()
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .background(selected ? ResearchDesign.selection : ResearchDesign.fill,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(item)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: section, initial: true) { _, selection in
                proxy.scrollTo(selection, anchor: .center)
            }
        }
        .accessibilityIdentifier("macro-category-picker")
    }

    private var snapshotBar: some View {
        let lpr = store.series(for: .mortgageRate).points.last
        let layout = dynamicTypeSize >= .xxxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 4))
        return layout {
            snapshotObservation("GDP 增速", observation: store.latestGrowth, tint: ResearchDesign.accent)
            snapshotObservation("CPI 同比", observation: store.latestInflation, tint: ResearchDesign.accent)
            snapshotItem(
                "五年以上 LPR",
                value: lpr?.value,
                period: lpr?.period.label,
                tint: ResearchDesign.accent
            )
        }
        .padding(6)
        .researchPanel(fill: ResearchDesign.fill)
    }

    @ViewBuilder
    private func snapshotObservation(_ title: String, observation: ChinaMacroAPIObservation?, tint: Color) -> some View {
        if let observation, let year = Int(observation.period.prefix(4)) {
            Link(destination: observation.sourceURL) {
                snapshotItem(title, value: observation.value, period: observation.periodLabel(year: year), tint: tint)
            }
            .buttonStyle(.plain)
        } else {
            snapshotItem(title, value: nil, period: nil, tint: tint)
        }
    }

    private func snapshotItem(_ title: String, value: Double?, period: String?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value.map { "\(chinaMacroValue($0))%" } ?? "—")
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
            Text(period ?? "等待数据")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(InvestmentDesign.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var unavailable: some View {
        ContentUnavailableView {
            Label("宏观数据暂不可用", systemImage: "chart.line.downtrend.xyaxis")
        } description: {
            Text("数据服务暂未响应")
        } actions: {
            Button("重新加载") { Task { await store.load() } }
        }
        .frame(minHeight: 300)
    }

    private var overview: some View {
        VStack(spacing: 14) {
            storyCard(
                section: .growth,
                icon: "chart.line.uptrend.xyaxis",
                tint: InvestmentDesign.accent,
                metrics: [.gdpGrowth, .unemployment],
                insight: growthInsight
            )
            storyCard(
                section: .prices,
                icon: "cart",
                tint: .orange,
                metrics: [.inflation, .depositRate],
                insight: "把居民物价变化与储蓄回报放在一起观察"
            )
            storyCard(
                section: .rates,
                icon: "house",
                tint: .purple,
                metrics: [.mortgageRate, .lendingRate, .depositRate],
                insight: "5年期LPR是房贷定价基准，实际利率还会加减点"
            )
            storyCard(
                section: .credit,
                icon: "figure.2.and.child.holdinghands",
                tint: .indigo,
                metrics: [.debtServiceRatio, .incomeSurplusRate, .consumerConfidence],
                insight: "把还款负担、居民结余能力与消费意愿放在一起观察"
            )
            storyCard(
                section: .energy,
                icon: "bolt.fill",
                tint: .yellow,
                metrics: [.electricityTotalGrowth, .electricitySecondaryGrowth, .electricityTertiaryGrowth],
                insight: "全社会用电观察总活力，第二产业更贴近工业生产，第三产业反映服务业需求"
            )
        }
    }

    private func storyCard(
        section target: ChinaMacroSection,
        icon: String,
        tint: Color,
        metrics: [ChinaMacroMetric],
        insight: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { selectSection(target) }
                } label: {
                    HStack {
                    Label(target.title, systemImage: icon)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                layout {
                    ForEach(metrics, id: \.self) { item in
                        metricSummary(item)
                    }
                }
                GeometryReader { proxy in
                    sparkline(metrics.first ?? .inflation, tint: tint)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                Text(insight)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .researchPanel()
    }

    private func metricSummary(_ item: ChinaMacroMetric) -> some View {
        let latest = store.series(for: item).points.last
        return Button {
            presentation = ChinaMacroPresentation(metric: item, year: latest?.year)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(item.title)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(latest.map(\.value).map { "\(chinaMacroValue($0))\(item.unitSuffix)" } ?? "—")
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .foregroundStyle(item.color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(latest?.period.label ?? "暂无数据")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开详细数据")
    }

    @ViewBuilder
    private func sparkline(_ item: ChinaMacroMetric, tint: Color) -> some View {
        let series = store.series(for: item)
        if let domain = series.yearDomain {
            Chart(series.points) { point in
                if series.isIsolated(point) {
                    PointMark(x: .value("年份", point.year), y: .value(item.title, point.value))
                        .foregroundStyle(tint)
                        .symbolSize(12)
                } else {
                    LineMark(x: .value("年份", point.year), y: .value(item.title, point.value),
                             series: .value("连续观测", point.segment))
                        .foregroundStyle(tint)
                        .interpolationMethod(.monotone)
                    AreaMark(x: .value("年份", point.year), y: .value(item.title, point.value),
                             series: .value("连续观测", point.segment))
                        .foregroundStyle(tint.opacity(0.08))
                        .interpolationMethod(.monotone)
                }
            }
            .chartXScale(domain: domain)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
        }
    }

    private var detail: some View {
        VStack(spacing: 14) {
            metricPicker
            trendCard
            recentValues
        }
    }

    private var metricPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
            ForEach(section.metrics) { item in
                Button {
                    if metric != item {
                        metric = item
                        selectedYear = nil
                    }
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: icon(for: item))
                        Text(item.title)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(metric == item ? item.color : .secondary)
                    .frame(minWidth: 88)
                    .padding(.vertical, 11)
                    .background(metric == item ? item.color.opacity(0.10) : InvestmentDesign.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(metric == item ? item.color.opacity(0.4) : InvestmentDesign.divider, lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(metric == item ? .isSelected : [])
            }
        }
        }
    }

    private var trendCard: some View {
        let series = store.series(for: metric)
        let displayed = series.point(nearest: selectedYear)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(metric.longTitle).font(.headline)
                    Text("历史走势 · 单位 \(metric.unitSuffix)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let displayed {
                    Button {
                        presentation = ChinaMacroPresentation(metric: metric, year: displayed.year)
                    } label: {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(chinaMacroValue(displayed.value))\(metric.unitSuffix)")
                            .font(.system(size: 25, weight: .bold, design: .rounded))
                            .foregroundStyle(metric.color)
                        Text("\(displayed.period.label) · 查看详情")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    }
                    .buttonStyle(.plain)
                }
            }
            InteractiveMacroChart(
                metric: metric,
                series: series,
                selectedYear: $selectedYear,
                height: 235
            )
            .id(metric)
        }
        .padding(16)
        .researchPanel()
    }

    private var recentValues: some View {
        let points = store.series(for: metric).points
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("历史数据").font(.headline)
                    Text(historyRangeText(points))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("展示最近 \(min(points.count, 12)) 年")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            ForEach(points.reversed().prefix(12)) { item in
                Divider().padding(.leading, 16)
                Button {
                    presentation = ChinaMacroPresentation(metric: metric, year: item.year)
                } label: {
                    HStack {
                    Text(item.period.label)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(chinaMacroValue(item.value))\(metric.unitSuffix)")
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundStyle(metric.color)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            if points.count > 12 {
                Divider().padding(.leading, 16)
                Button {
                    presentation = ChinaMacroPresentation(metric: metric, year: nil)
                } label: {
                    Label("在弹窗中查看全部 \(points.count) 个年份", systemImage: "calendar.badge.clock")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.plain)
            }
        }
        .background(InvestmentDesign.surface)
        .clipShape(RoundedRectangle(cornerRadius: InvestmentDesign.cornerRadius))
    }

    private var sourceFooter: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("数据来源与更新时间", systemImage: "checkmark.shield.fill")
                .font(.footnote.weight(.semibold))
            Text("页面主体数据由后端定时采集并落库；世界银行 WDI：基础宏观指标；BIS：杠杆与偿债率；国家统计局：居民收支；OECD：消费信心；国家能源局：全社会及分产业用电；中国人民银行：LPR。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("各指标最新年份以数值旁标注为准；页面刷新于 \(updatedAtText)。LPR是房贷定价基准，并非个人实际执行利率。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    private var latestYear: Int? { store.years.first?.year }
    private func historyRangeText(_ points: [ChinaMacroSeries.Point]) -> String {
        guard let oldest = points.first?.year, let newest = points.last?.year else { return "暂无年份" }
        return "共 \(points.count) 年 · \(String(oldest))—\(String(newest))"
    }
    private var updatedAtText: String {
        ChinaMacroTimestamp.string(store.lastUpdatedAt)
    }

    private var growthInsight: String {
        "观察经济增长与劳动力市场的长期变化"
    }


    private func icon(for metric: ChinaMacroMetric) -> String {
        switch metric {
        case .gdpGrowth: "chart.line.uptrend.xyaxis"
        case .unemployment: "person.2"
        case .inflation: "cart"
        case .lendingRate: "percent"
        case .depositRate: "banknote"
        case .mortgageRate: "house"
        case .householdLeverage: "figure.2.and.child.holdinghands"
        case .debtServiceRatio: "creditcard.trianglebadge.exclamationmark"
        case .incomeSurplusRate: "tray.and.arrow.down"
        case .consumerConfidence: "person.crop.circle.badge.questionmark"
        case .electricityTotalGrowth: "bolt.fill"
        case .electricityPrimaryGrowth: "leaf"
        case .electricitySecondaryGrowth: "gearshape.2"
        case .electricityTertiaryGrowth: "building.2"
        case .electricityResidentialGrowth: "house.and.flag"
        case .privateCredit: "building.columns"
        }
    }
}

private struct InteractiveMacroChart: View {
    let metric: ChinaMacroMetric
    let series: ChinaMacroSeries
    @Binding var selectedYear: Int?
    let height: CGFloat

    var body: some View {
        if let domain = series.yearDomain, let point = series.point(nearest: selectedYear) {
            VStack(alignment: .leading, spacing: 7) {
                chart(domain: domain, selected: point)
                Label("在曲线上左右滑动选择年份", systemImage: "hand.draw")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(metric.title)历史趋势")
                    .accessibilityValue("\(point.period.label)，\(chinaMacroValue(point.value))\(metric.unitSuffix)")
                    .accessibilityAdjustableAction { direction in
                        guard let index = series.index(nearest: selectedYear) else { return }
                        switch direction {
                        case .increment where series.points.indices.contains(index + 1):
                            selectedYear = series.points[index + 1].year
                        case .decrement where index > 0:
                            selectedYear = series.points[index - 1].year
                        default: break
                        }
                    }
            }
        } else {
            Text("暂无该指标的历史数据")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: height)
        }
    }

    private func chart(domain: ClosedRange<Int>, selected: ChinaMacroSeries.Point) -> some View {
        Chart {
            ForEach(series.points) { point in
                if series.isIsolated(point) {
                    PointMark(x: .value("年份", point.year), y: .value(metric.title, point.value))
                        .foregroundStyle(metric.color)
                        .symbolSize(28)
                } else {
                    AreaMark(
                        x: .value("年份", point.year), y: .value(metric.title, point.value),
                        series: .value("连续观测", point.segment)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [metric.color.opacity(0.18), metric.color.opacity(0.02)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    .interpolationMethod(metric == .mortgageRate ? .stepEnd : .monotone)
                    LineMark(
                        x: .value("年份", point.year), y: .value(metric.title, point.value),
                        series: .value("连续观测", point.segment)
                    )
                    .foregroundStyle(metric.color)
                    .lineStyle(StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(metric == .mortgageRate ? .stepEnd : .monotone)
                }
            }
            RuleMark(x: .value("选中年份", selected.year))
                .foregroundStyle(metric.color.opacity(0.35))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            PointMark(x: .value("选中年份", selected.year), y: .value("选中数值", selected.value))
                .foregroundStyle(metric.color)
                .symbolSize(70)
        }
        .chartXScale(domain: domain, range: .plotDimension(startPadding: 8, endPadding: 8))
        .chartYScale(range: .plotDimension(padding: 6))
        .chartXAxis {
            if series.points.count == 1 {
                AxisMarks(values: [selected.year]) {
                    AxisValueLabel { Text(String(selected.year)).font(.caption2) }
                }
            } else {
                AxisMarks(values: .automatic(minimumStride: 1.0, desiredCount: 5)) { mark in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.10))
                    AxisTick().foregroundStyle(.secondary.opacity(0.25))
                    if let year = mark.as(Int.self) {
                        AxisValueLabel { Text(String(year)).font(.caption2) }
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) {
                AxisGridLine().foregroundStyle(.secondary.opacity(0.10))
                AxisValueLabel().font(.caption2)
            }
        }
        .chartXSelection(value: Binding(
            get: { selectedYear.flatMap { series.point(nearest: $0)?.year } },
            set: { candidate in
                guard let candidate, let year = series.point(nearest: candidate)?.year, year != selectedYear else { return }
                selectedYear = year
            }
        ))
        .chartPlotStyle { plot in
            plot.background(metric.color.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
        }
        .frame(height: height)
        .sensoryFeedback(.selection, trigger: selectedYear)
    }
}

private struct ChinaMacroMetricSheet: View {
    @Environment(\.dismissAppModal) private var dismissModal
    let metric: ChinaMacroMetric
    let series: ChinaMacroSeries
    let updatedAt: Date?
    @State private var selectedYear: Int?

    init(metric: ChinaMacroMetric, series: ChinaMacroSeries, initialYear: Int?, updatedAt: Date?) {
        self.metric = metric
        self.series = series
        self.updatedAt = updatedAt
        _selectedYear = State(initialValue: initialYear)
    }

    private var points: [ChinaMacroSeries.Point] { series.points }
    private var selectedPoint: ChinaMacroSeries.Point? { series.point(nearest: selectedYear) }

    private var change: Double? {
        guard let index = series.index(nearest: selectedYear), index > 0 else { return nil }
        let current = points[index]
        let previous = points[index - 1]
        guard current.year - previous.year == 1, !current.period.isCumulative, !previous.period.isCumulative else { return nil }
        return current.value - previous.value
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    metricIntro
                    selectedValueCard
                    Divider()
                    chartCard
                    statistics
                    historyList
                    sourceNote
                }
                .padding(20)
                .padding(.bottom, 68)
            }
            .accessibilityIdentifier("macro-metric-scroll")
        }
        .overlay(alignment: .bottomTrailing) {
            DetailSheetControls(closeLabel: "关闭宏观指标详情", onClose: { dismissModal?() })
                .padding(12)
        }
        .background(Color(uiColor: .systemBackground))
    }

    private var metricIntro: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(metric.longTitle)
                .font(.title2.bold())
            Text(metric.shortDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Label(metric.sourceName, systemImage: "building.columns")
                Label(
                    points.last.map { "最新 \($0.period.label)" } ?? "暂无年份",
                    systemImage: "calendar"
                )
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            Label("刷新于 \(updatedAtText)", systemImage: "arrow.clockwise")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var selectedValueCard: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                Text(selectedPoint?.period.label ?? "暂无数据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(selectedPoint.map(\.value).map { "\(chinaMacroValue($0))\(metric.unitSuffix)" } ?? "—")
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundStyle(metric.color)
            }
            Spacer()
            if let value = change {
                let isFlat = abs(value) < 0.005
                Label(
                    isFlat ? "与上年基本持平" : "较上年 \(value > 0 ? "+" : "")\(chinaMacroValue(value)) \(metric == .consumerConfidence ? "点" : "个百分点")",
                    systemImage: isFlat ? "arrow.right" : value > 0 ? "arrow.up.right" : "arrow.down.right"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(isFlat ? Color.secondary : value > 0 ? Color.red : Color.green)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background((isFlat ? Color.secondary : value > 0 ? Color.red : Color.green).opacity(0.08))
                .clipShape(Capsule())
            }
        }

    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("历史趋势").font(.headline)
            InteractiveMacroChart(
                metric: metric,
                series: series,
                selectedYear: $selectedYear,
                height: 220
            )
        }

    }

    private var statistics: some View {
        HStack(spacing: 8) {
            statisticCell("区间均值", value: series.average)
            statisticCell("历史低点", value: series.minimum)
            statisticCell("历史高点", value: series.maximum)
        }
    }

    private func statisticCell(_ title: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value.map { "\(chinaMacroValue($0))\(metric.unitSuffix)" } ?? "—")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(metric.color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }

    private var historyList: some View {
        let selected = selectedPoint?.year
        return LazyVStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("历史明细").font(.headline)
                    Text("共 \(points.count) 年 · \(yearRangeText)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "calendar")
                    .foregroundStyle(metric.color)
            }
            .padding(16)
            ForEach(points.reversed()) { item in
                Button { selectedYear = item.year } label: {
                    HStack {
                        Text(item.period.label)
                        Spacer()
                        Text("\(chinaMacroValue(item.value))\(metric.unitSuffix)")
                            .font(.system(.body, design: .rounded).weight(.semibold))
                            .foregroundStyle(metric.color)
                        Image(systemName: selected == item.year ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected == item.year ? metric.color : Color.secondary.opacity(0.35))
                    }
                    .contentShape(Rectangle())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) { Divider().padding(.leading, 16) }
                .accessibilityAddTraits(selected == item.year ? .isSelected : [])
            }
        }
        .overlay(alignment: .top) { Divider() }
    }

    private var sourceNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("数据来源：\(sourceDetail)", systemImage: "checkmark.shield.fill")
                .font(.footnote.weight(.semibold))
            Text("指标数据覆盖 \(yearRangeText)，最新一期为 \(points.last?.period.label ?? "—")。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let url = selectedPoint?.period.sourceURL {
                Link("查看本期数据来源", destination: url)
                    .font(.caption)
            }
            Text("页面本次刷新：\(updatedAtText)。这是 App 获取数据的时间，不代表官方指标发布日期。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var yearRangeText: String {
        "\(points.first.map { String($0.year) } ?? "—")—\(points.last.map { String($0.year) } ?? "—") 年"
    }

    private var sourceDetail: String {
        switch metric {
        case .mortgageRate: "中国人民银行 · LPR公告"
        case .householdLeverage: "国际清算银行 · Credit to the non-financial sector"
        case .debtServiceRatio: "国际清算银行 · Debt service ratios"
        case .incomeSurplusRate: "国家统计局 · 全国居民收入和消费支出（App计算）"
        case .consumerConfidence: "OECD · Consumer opinion surveys（中国）"
        case .electricityTotalGrowth, .electricityPrimaryGrowth, .electricitySecondaryGrowth,
             .electricityTertiaryGrowth, .electricityResidentialGrowth: "国家能源局 · 全社会用电量"
        default: "世界银行 · World Development Indicators"
        }
    }

    private var updatedAtText: String {
        ChinaMacroTimestamp.string(updatedAt)
    }

}

#Preview { ChinaMacroView() }
