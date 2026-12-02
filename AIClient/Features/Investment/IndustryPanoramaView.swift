import Charts
import SwiftUI

struct IndustryPanoramaResponse: Decodable {
    let success: Bool
    let data: IndustryPanoramaData
}

struct IndustryPanoramaData: Decodable {
    let version: String
    let industries: [IndustryPayload]
}

struct IndustryPayload: Decodable, Identifiable {
    struct Scale: Decodable {
        struct Source: Decodable {
            let name: String
            let url: URL?
            let publishedAt: String?

            enum CodingKeys: String, CodingKey {
                case name, url
                case publishedAt = "published_at"
            }
        }

        let value: String
        let metric: String
        let period: String
        let growth: String?
        let source: Source
    }

    struct ProfitMargin: Decodable {
        let percent: Double
        let scope: String
        let period: String
        let source: Scale.Source
    }

    struct HistoryPoint: Decodable, Identifiable {
        let year: Int
        let value: Double
        let sourceURL: URL?

        var id: Int { year }

        enum CodingKeys: String, CodingKey {
            case year, value
            case sourceURL = "source_url"
        }
    }

    struct AutoSales: Decodable {
        struct Month: Decodable, Identifiable {
            let period: String
            let totalSales: Double
            let nevSales: Double
            let totalYoY: Double
            let nevYoY: Double
            let nevPenetrationRate: Double

            var id: String { period }

            enum CodingKeys: String, CodingKey {
                case period
                case totalSales = "total_sales"
                case nevSales = "nev_sales"
                case totalYoY = "total_yoy"
                case nevYoY = "nev_yoy"
                case nevPenetrationRate = "nev_penetration_rate"
            }
        }

        let period: String
        let unit: String
        let source: Scale.Source
        let monthly: [Month]
    }

    struct Company: Decodable, Identifiable {
        let id: String
        let name: String
        let monogram: String?
        let role: String
        let stageID: String?
        let ticker: String?

        enum CodingKeys: String, CodingKey {
            case id, name, monogram, role, ticker
            case stageID = "stage_id"
        }
    }

    struct ChainGroup: Decodable, Identifiable {
        let id: String
        let level: String
        let title: String
        let items: [String]
    }

    struct Insight: Decodable, Identifiable {
        let id: String
        let title: String
        let detail: String
    }

    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let scale: Scale
    let profitMargin: ProfitMargin?
    let history: [HistoryPoint]?
    let autoSales: AutoSales?
    let anchors: [String]
    let chain: [ChainGroup]
    let companies: [Company]
    let insights: [Insight]
    let provenance: [String]

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, icon, scale, history, anchors, chain, companies, insights, provenance
        case autoSales = "auto_sales"
        case profitMargin = "profit_margin"
    }
}

private enum AutoSalesMetric: String, CaseIterable, Identifiable {
    case total = "全部汽车"
    case nev = "新能源汽车"

    var id: Self { self }
}

private struct IndustryPanoramaService {
    let baseURL: URL
    private let session: URLSession

    init(baseURL: URL = ServerConfiguration.currentURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    func industries(onCached: (@MainActor ([IndustryPayload]) -> Void)?) async throws -> [IndustryPayload] {
        let url = baseURL.appending(path: "api/ios/v1/industries/panorama")
        var request = URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await loadDisplayPage(
            request: request, session: session, unchangedWriteInterval: 300, onCached: onCached
        ) { data in
            let payload = try JSONDecoder().decode(IndustryPanoramaResponse.self, from: data)
            guard payload.success, !payload.data.industries.isEmpty else { throw APIError.invalidResponse }
            return payload.data.industries
        }
    }
}

struct IndustryMetricParts: Equatable {
    let qualifier: String
    let value: String
    let unit: String

    init(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: #"[0-9][0-9,.]*"#, options: .regularExpression) {
            qualifier = String(text[..<range.lowerBound])
            value = String(text[range])
            unit = String(text[range.upperBound...])
        } else {
            qualifier = ""
            value = text
            unit = ""
        }
    }
}

enum IndustryDataPresentation {
    static func monthLabel(_ period: String) -> String {
        let pieces = period.split(separator: "-")
        guard pieces.count == 2, let month = Int(pieces[1]), (1...12).contains(month) else { return period }
        return "\(pieces[0])年\(month)月"
    }

    static func monthlyChange(
        latest: IndustryPayload.AutoSales.Month, previous: IndustryPayload.AutoSales.Month?, isNEV: Bool
    ) -> Double? {
        guard let previous,
              let end = monthIndex(latest.period), let start = monthIndex(previous.period), end - start == 1 else { return nil }
        let currentValue = isNEV ? latest.nevSales : latest.totalSales
        let previousValue = isNEV ? previous.nevSales : previous.totalSales
        guard currentValue.isFinite, previousValue.isFinite, currentValue >= 0, previousValue > 0 else { return nil }
        return (currentValue / previousValue - 1) * 100
    }

    static func signedPercent(_ value: Double) -> String {
        (value >= 0 ? "+" : "") + value.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    private static func monthIndex(_ period: String) -> Int? {
        let pieces = period.split(separator: "-")
        guard pieces.count == 2, let year = Int(pieces[0]), let month = Int(pieces[1]), (1...12).contains(month) else { return nil }
        return year * 12 + month
    }
}

private enum IndustryPalette {
    static let canvas = Color(uiColor: .systemBackground)
    static let panel = Color(uiColor: .secondarySystemBackground)
    static let line = Color(uiColor: .separator).opacity(0.22)
    static let inset: CGFloat = 18
    static let accent = ResearchDesign.accent
    static let negative = Color.orange
}

private enum IndustryPane: String, CaseIterable {
    case overview = "总览", chain = "产业链", companies = "企业", research = "研究"
}

struct IndustryPanoramaView: View {
    @Environment(\.rootTabIsActive) private var rootTabIsActive
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var industries: [IndustryPayload] = []
    @State private var selectedID: String?
    @State private var pane: IndustryPane = .overview
    @State private var selectedStageID: String?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var lastLoadedAt: Date?
    @State private var retryAttempt = 0

    private struct LoadID: Equatable {
        let active: Bool
        let retry: Int
    }

    private var selectedIndustry: IndustryPayload? {
        industries.first(where: { $0.id == selectedID })
    }

    var body: some View {
        VStack(spacing: 0) {
            if let industry = selectedIndustry {
                industryPicker(industry)
                panePicker
                TabView(selection: $pane) {
                    ForEach(IndustryPane.allCases, id: \.self) { page in
                        industryPage(industry, page: page)
                            .tag(page)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .id(industry.id)
                .accessibilityIdentifier("industry-panorama-content")
            } else {
                ScrollView {
                    if isLoading {
                        ContentLoadingPlaceholder(title: "正在准备行业全景", rowCount: 4)
                            .padding(.horizontal, IndustryPalette.inset)
                    } else {
                        ContentUnavailableView {
                            Label("行业数据暂时不可用", systemImage: "chart.bar.xaxis")
                        } description: {
                            Text(errorMessage ?? "暂时没有可展示的行业数据")
                        } actions: {
                            Button("重新加载", action: retry)
                        }
                        .frame(minHeight: 360)
                    }
                }
            }
        }
        .background(IndustryPalette.canvas)
        .tint(IndustryPalette.accent)
        .task(id: LoadID(active: rootTabIsActive && scenePhase == .active, retry: retryAttempt)) {
            guard rootTabIsActive, scenePhase == .active else { return }
            if errorMessage == nil, let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < 300 { return }
            await load()
        }
    }

    private func industryPicker(_ selected: IndustryPayload) -> some View {
        Menu {
            Picker("行业", selection: Binding(get: { selectedID }, set: selectIndustry)) {
                ForEach(industries) { industry in
                    Label(industry.title, systemImage: industry.icon).tag(Optional(industry.id))
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected.icon)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(IndustryPalette.accent)
                    .frame(minWidth: 40, minHeight: 40)
                    .background(IndustryPalette.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text(selected.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(IndustryPalette.accent)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .researchPanel()
            .contentShape(Rectangle())
        }
        .accessibilityLabel("切换行业")
        .accessibilityValue(selected.title)
        .accessibilityIdentifier("industry-directory")
        .padding(.horizontal, IndustryPalette.inset)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var panePicker: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        paneButtons
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: pane, initial: true) { _, selected in
                        proxy.scrollTo(selected, anchor: .center)
                    }
                }
            } else {
                paneButtons
            }
        }
    }

    private var paneButtons: some View {
        HStack(spacing: 4) {
            ForEach(IndustryPane.allCases, id: \.self) { item in
                let selected = item == pane
                Button { withAnimation(.easeOut(duration: 0.22)) { pane = item } } label: {
                    Text(item.rawValue)
                        .font(.subheadline.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? IndustryPalette.accent : .secondary)
                        .fixedSize(horizontal: dynamicTypeSize.isAccessibilitySize, vertical: true)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 8).fill(IndustryPalette.accent.opacity(0.09))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("industry-pane-\(item.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .id(item)
            }
        }
        .padding(3)
        .background(ResearchDesign.fill, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, IndustryPalette.inset)
    }

    private func industryPage(_ industry: IndustryPayload, page: IndustryPane) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isLoading {
                    Label("正在更新行业数据", systemImage: "arrow.clockwise")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let errorMessage {
                    Button(action: retry) {
                        Label("\(errorMessage) · 重试", systemImage: "arrow.clockwise")
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(IndustryPalette.accent)
                }
                paneContent(industry, page: page)
            }
            .padding(.horizontal, IndustryPalette.inset)
            .padding(.top, 14)
            .padding(.bottom, 64)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("industry-page-\(page.rawValue)")
    }

    @ViewBuilder
    private func paneContent(_ industry: IndustryPayload, page: IndustryPane) -> some View {
        switch page {
        case .overview:
            IndustryOverview(industry: industry)
        case .chain:
            IndustryChain(industry: industry) { stage in
                selectedStageID = stage
                withAnimation(.easeOut(duration: 0.22)) { pane = .companies }
            }
        case .companies:
            IndustryCompanies(industry: industry, selectedStageID: $selectedStageID)
        case .research:
            IndustryResearch(industry: industry)
        }
    }

    private func selectIndustry(_ id: String?) {
        guard selectedID != id else { return }
        selectedStageID = nil
        selectedID = id
    }

    private func apply(_ loaded: [IndustryPayload]) {
        let selected = loaded.first(where: { $0.id == selectedID }) ?? loaded.first
        selectIndustry(selected?.id)
        if let selectedStageID, selected?.chain.contains(where: { $0.id == selectedStageID }) != true {
            self.selectedStageID = nil
        }
        industries = loaded
    }

    private func retry() {
        guard !isLoading else { return }
        isLoading = true
        retryAttempt += 1
    }

    @MainActor private func load() async {
        guard !Task.isCancelled else { return }
        isLoading = true
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            let service = IndustryPanoramaService()
            let loaded: [IndustryPayload]
            if industries.isEmpty {
                loaded = try await service.industries { cached in
                    guard !Task.isCancelled, industries.isEmpty else { return }
                    apply(cached)
                }
            } else {
                loaded = try await service.industries(onCached: nil)
            }
            guard !Task.isCancelled else { return }
            apply(loaded)
            lastLoadedAt = Date()
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = NetworkErrorPresentation.message(for: error)
        }
    }
}

private struct IndustryOverview: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let industry: IndustryPayload
    @State private var showsMonthly = true
    @State private var salesMetric: AutoSalesMetric = .nev
    // The catalog requires strictly increasing periods for both time series.
    private var months: [IndustryPayload.AutoSales.Month] { industry.autoSales?.monthly ?? [] }
    private var history: [IndustryPayload.HistoryPoint] { industry.history ?? [] }
    private var displaysMonthly: Bool { !months.isEmpty && (showsMonthly || history.count < 2) }
    private var isNEV: Bool { salesMetric == .nev }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            summary
            profitMarginSection
            if !industry.subtitle.isEmpty {
                Text(industry.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !months.isEmpty || history.count > 1 {
                trendSection
                    .padding(14)
                    .researchPanel()
            } else {
                Label("暂无连续历史数据", systemImage: "chart.bar.xaxis")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !displaysMonthly {
                IndustrySourceNote(source: industry.scale.source, period: industry.scale.period)
            }
            if !industry.anchors.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("关注环节").font(.headline).accessibilityAddTraits(.isHeader)
                    let column = dynamicTypeSize.isAccessibilitySize
                        ? GridItem(.flexible(), alignment: .leading)
                        : GridItem(.adaptive(minimum: 128), alignment: .leading)
                    LazyVGrid(columns: [column], alignment: .leading, spacing: 12) {
                        ForEach(industry.anchors, id: \.self) { anchor in
                            HStack(alignment: .top, spacing: 8) {
                                Circle().fill(IndustryPalette.accent).frame(width: 5, height: 5).padding(.top, 7)
                                    .accessibilityHidden(true)
                                Text(anchor).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private var summary: some View {
        Group {
            if displaysMonthly, let sales = industry.autoSales, let latest = months.last {
                monthlyHeadline(sales, latest: latest)
            } else {
                IndustryHeadline(
                    label: industry.scale.metric, period: industry.scale.period,
                    parts: IndustryMetricParts(industry.scale.value), growth: industry.scale.growth
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .researchPanel(fill: ResearchDesign.fill)
    }

    private var profitMarginSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("行业利润率").font(.headline).accessibilityAddTraits(.isHeader)
            if let margin = industry.profitMargin {
                Text(margin.scope)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text((margin.percent / 100).formatted(.percent.precision(.fractionLength(2))))
                    .font(.title2.weight(.semibold)).monospacedDigit()
                Text("利润总额 ÷ 营业收入")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                IndustrySourceNote(source: margin.source, period: margin.period)
            } else {
                Text("暂无可核实数据")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .researchPanel()
    }

    private func monthlyHeadline(_ sales: IndustryPayload.AutoSales, latest: IndustryPayload.AutoSales.Month) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        return VStack(alignment: .leading, spacing: 14) {
            IndustryHeadline(
                label: isNEV ? "新能源汽车月销量" : "汽车月销量",
                period: IndustryDataPresentation.monthLabel(latest.period),
                parts: IndustryMetricParts((isNEV ? latest.nevSales : latest.totalSales).formatted(.number.precision(.fractionLength(1))) + sales.unit),
                growth: IndustryDataPresentation.signedPercent(isNEV ? latest.nevYoY : latest.totalYoY) + " 同比"
            )
            IndustryPalette.line.frame(height: 1)
            layout {
                IndustrySecondaryMetric(
                    title: "销量环比",
                    value: IndustryDataPresentation.monthlyChange(latest: latest, previous: months.dropLast().last, isNEV: isNEV)
                        .map(IndustryDataPresentation.signedPercent) ?? "—"
                )
                IndustrySecondaryMetric(title: "新能源渗透率", value: latest.nevPenetrationRate.formatted(.number.precision(.fractionLength(1))) + "%")
            }
        }
    }

    private var trendSection: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center))
        return VStack(alignment: .leading, spacing: 16) {
            layout {
                Text("规模趋势").font(.headline).accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !months.isEmpty && history.count > 1 {
                    if dynamicTypeSize.isAccessibilitySize {
                        trendPeriodPicker.pickerStyle(.menu)
                    } else {
                        trendPeriodPicker.pickerStyle(.segmented).frame(width: 142)
                    }
                }
            }
            if displaysMonthly, let sales = industry.autoSales {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(sales.period).font(.subheadline.weight(.medium))
                        Text("单位：\(sales.unit)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("销量口径", selection: $salesMetric) {
                        ForEach(AutoSalesMetric.allCases) { item in Text(item.rawValue).tag(item) }
                    }
                    .pickerStyle(.menu)
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier("industry-sales-metric")
                }
                let spansYears = months.first?.period.prefix(4) != months.last?.period.prefix(4)
                IndustryTrendChart(points: months.map { month in
                    let label = spansYears ? month.period : String(month.period.suffix(2)) + "月"
                    return IndustryTrendPoint(id: month.period, label: label, value: isNEV ? month.nevSales : month.totalSales)
                }, unit: sales.unit)
                IndustrySourceNote(source: sales.source, period: sales.period)
            } else if history.count > 1, let first = history.first, let last = history.last {
                let parts = IndustryMetricParts(industry.scale.value)
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: "\(first.year)—\(last.year)")
                    Spacer()
                    Text("单位：\(parts.unit)")
                }
                .font(.caption).foregroundStyle(.secondary)
                IndustryTrendChart(points: history.map {
                    IndustryTrendPoint(id: String($0.year), label: String($0.year), value: $0.value)
                }, unit: parts.unit)
            }
        }
    }

    private var trendPeriodPicker: some View {
        Picker("统计周期", selection: $showsMonthly) {
            Text("月度").tag(true)
            Text("年度").tag(false)
        }
        .accessibilityIdentifier("industry-trend-period")
    }
}

private struct IndustryHeadline: View {
    let label: String
    let period: String
    let parts: IndustryMetricParts
    let growth: String?
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(label).font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Text(period).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if !parts.qualifier.isEmpty { Text(parts.qualifier).font(.callout).foregroundStyle(.secondary) }
                Text(parts.value)
                    .font(.system(size: numberSize, weight: .semibold))
                    .tracking(-1.3).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityIdentifier("industry-primary-value")
                if !parts.unit.isEmpty {
                    Text(parts.unit).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            if let growth {
                let tint = growth.contains("-") || growth.contains("−") ? IndustryPalette.negative : IndustryPalette.accent
                Text(growth)
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

private struct IndustrySecondaryMetric: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IndustryTrendPoint: Identifiable {
    let id: String
    let label: String
    let value: Double
}

private struct IndustryTrendChart: View {
    let points: [IndustryTrendPoint]
    let unit: String
    private var ceiling: Double { max(1, (points.lazy.map(\.value).max() ?? 1) * 1.25) }

    var body: some View {
        Chart(points) { point in
            BarMark(x: .value("时期", point.label), y: .value("规模", point.value), width: .ratio(0.48))
                .cornerRadius(5)
                .foregroundStyle(point.id == points.last?.id ? IndustryPalette.accent : IndustryPalette.accent.opacity(0.28))
                .annotation(position: .top, spacing: 7) {
                    Text(point.value.formatted(.number.precision(.fractionLength(0...1))))
                        .font(.caption.weight(.medium)).monospacedDigit()
                        .foregroundStyle(point.id == points.last?.id ? IndustryPalette.accent : .secondary)
                }
                .accessibilityLabel(IndustryDataPresentation.monthLabel(point.id))
                .accessibilityValue(point.value.formatted() + unit)
        }
        .chartYScale(domain: 0...ceiling)
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel().font(.caption).foregroundStyle(Color.secondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4])).foregroundStyle(IndustryPalette.line)
                AxisValueLabel().font(.caption2).foregroundStyle(Color.secondary)
            }
        }
        .frame(height: 186)
        .accessibilityIdentifier("industry-trend-chart")
    }
}

private struct IndustrySectionHeading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.title3.weight(.semibold))
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

private struct IndustrySourceNote: View {
    let source: IndustryPayload.Scale.Source
    let period: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("来源")
                if let url = source.url {
                    Link(destination: url) {
                        Text(source.name) + Text(" ↗")
                    }
                } else { Text(source.name) }
            }
            .font(.caption).foregroundStyle(.secondary)
            Text("统计期：\(period)" + (source.publishedAt.map { "  ·  发布：" + String($0.prefix(10)) } ?? ""))
                .font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IndustryChain: View {
    let industry: IndustryPayload
    let onShowCompanies: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            IndustrySectionHeading(title: "产业链结构", subtitle: "从供给到应用，共 \(industry.chain.count) 个环节。")
            let companyCounts = industry.companies.reduce(into: [String: Int]()) { counts, company in
                if let stage = company.stageID { counts[stage, default: 0] += 1 }
            }
            ForEach(industry.chain.indices.lazy.map { (index: $0, group: industry.chain[$0]) }, id: \.group.id) { index, group in
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 10) {
                        Text(String(format: "%02d", index + 1))
                            .font(.subheadline.weight(.semibold).monospaced())
                            .foregroundStyle(IndustryPalette.accent)
                            .frame(width: 34, height: 34)
                            .background(IndustryPalette.accent.opacity(0.1), in: Circle())
                        Rectangle().fill(IndustryPalette.line).frame(width: 1)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(group.level).font(.caption.weight(.semibold)).foregroundStyle(IndustryPalette.accent)
                            Text(group.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        }
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                            ForEach(group.items.indices, id: \.self) { index in
                                Text(group.items[index]).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        let count = companyCounts[group.id, default: 0]
                        if count > 0 {
                            Button { onShowCompanies(group.id) } label: {
                                HStack {
                                    Text("查看本环节企业 · \(count)")
                                    Image(systemName: "arrow.right")
                                }
                                .font(.subheadline.weight(.medium))
                                .frame(minHeight: 44)
                            }
                            .buttonStyle(.plain).foregroundStyle(IndustryPalette.accent)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 10)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct IndustryCompanies: View {
    let industry: IndustryPayload
    @Binding var selectedStageID: String?

    var body: some View {
        let companies = selectedStageID.map { stage in industry.companies.filter { $0.stageID == stage } } ?? industry.companies
        VStack(alignment: .leading, spacing: 20) {
            IndustrySectionHeading(title: "代表企业", subtitle: "按产业链环节查看，共收录 \(industry.companies.count) 家。")
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        stageButton("全部", id: nil).id(nil as String?)
                        ForEach(industry.chain) { group in
                            stageButton(group.level, id: group.id).id(Optional(group.id))
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: selectedStageID, initial: true) { _, selected in
                    proxy.scrollTo(selected, anchor: .center)
                }
            }
            LazyVStack(spacing: 0) {
                ForEach(companies) { company in
                    HStack(alignment: .top, spacing: 13) {
                        Text(company.monogram ?? String(company.name.prefix(2)))
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(IndustryPalette.accent)
                            .frame(width: 48, height: 48)
                            .background(IndustryPalette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(company.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                if let stage = industry.chain.first(where: { $0.id == company.stageID }) {
                                    Text(stage.level).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if let ticker = company.ticker {
                                Text(ticker).font(.caption.monospaced()).foregroundStyle(IndustryPalette.accent)
                            }
                            Text(company.role).font(.subheadline).foregroundStyle(.secondary)
                                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 18)
                    .overlay(alignment: .bottom) { IndustryPalette.line.frame(height: 0.5) }
                }
            }
            if companies.isEmpty {
                Text("这个环节暂未收录代表企业。")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 20)
            }
        }
    }

    private func stageButton(_ title: String, id: String?) -> some View {
        Button { selectedStageID = id } label: {
            Text(title).font(.subheadline.weight(selectedStageID == id ? .semibold : .regular))
                .foregroundStyle(selectedStageID == id ? IndustryPalette.canvas : .primary)
                .padding(.horizontal, 17).frame(minHeight: 44)
                .background(selectedStageID == id ? IndustryPalette.accent : IndustryPalette.panel, in: Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selectedStageID == id ? .isSelected : [])
    }
}

private struct IndustryResearch: View {
    let industry: IndustryPayload
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            IndustrySectionHeading(title: "研究观察", subtitle: "建立理解行业的线索")
            ForEach(industry.insights) { insight in
                VStack(alignment: .leading, spacing: 10) {
                    Text(insight.title).font(.title3.weight(.semibold))
                    Text(insight.detail).font(.body).foregroundStyle(.secondary)
                        .lineSpacing(6).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16)
                .overlay(alignment: .leading) { IndustryPalette.accent.opacity(0.35).frame(width: 3) }
            }
            Divider().padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 15) {
                IndustrySectionHeading(title: "数据来源与口径", subtitle: "原始发布机构与参考资料")
                IndustrySourceNote(source: industry.scale.source, period: industry.scale.period)
                if let sales = industry.autoSales { IndustrySourceNote(source: sales.source, period: sales.period) }
                ForEach(Array(industry.provenance.enumerated()), id: \.offset) { _, item in
                    Label(item, systemImage: "checkmark.circle")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
}

#Preview { IndustryPanoramaView() }
