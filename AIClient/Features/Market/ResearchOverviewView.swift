import SwiftUI

private enum ResearchTopic: String, Identifiable {
    case company = "公司", industry = "行业", macro = "宏观", viewpoints = "机构观点", sentiment = "市场情绪"

    case aShareSentiment = "A 股中长线恐贪"
    case agenda = "大事日历"
    case industryQuotes = "全部行业"
    case chinaMarketStructure = "中国市场结构"

    static let shortcuts: [Self] = [.company, .industry, .macro, .viewpoints, .agenda]

    var id: Self { self }

    var title: String {
        switch self {
        case .company: "公司研究"
        case .industry: "行业全景"
        case .industryQuotes: "A 股行业排行"
        case .macro: "宏观指标"
        case .agenda: "大事日历"
        case .viewpoints: "机构观点"
        case .sentiment: "CNN 恐慌与贪婪指数"
        case .aShareSentiment: rawValue
        case .chinaMarketStructure: "资金与杠杆信号"
        }
    }

    var icon: String {
        switch self {
        case .company: "building.2"
        case .industry: "square.grid.2x2"
        case .industryQuotes: "chart.bar.xaxis"
        case .macro: "chart.line.uptrend.xyaxis"
        case .agenda: "calendar"
        case .viewpoints: "text.bubble"
        case .sentiment, .aShareSentiment: "gauge.with.dots.needle.50percent"
        case .chinaMarketStructure: "chart.pie"
        }
    }
}

enum ResearchHomeContent {
    static let primaryMarkets = [
        ("标普500", "^GSPC"), ("沪深300", "000300.SS"), ("日经225", "^N225"), ("科创50", "000688.SS"),
    ]
    static var chartSymbols: [String] { primaryMarkets.map(\.1) }
}

private enum ResearchStyle {
    static let muted = Color.secondary

    static func tint(_ quote: MarketQuote?) -> Color {
        guard let quote, !quote.hasSuspiciousIndexMove, let change = quote.marketDisplayPercentValue else { return muted }
        return change > 0 ? InvestmentDesign.gain : change < 0 ? InvestmentDesign.loss : muted
    }
}

private enum ResearchPage: String, CaseIterable, Identifiable {
    case globalMarkets = "全球市场"
    case coreStocks = "核心股票"
    case industries = "行业表现"

    var id: Self { self }
}

struct ResearchHomeView: View {
    let store: MarketStore
    let researchStore: InstitutionResearchStore
    let companyStore: CompanyResearchStore
    let onOpenGlobalRanking: () -> Void
    let onOpenInvestors: () -> Void
    let onOpenMarketDetail: (String) -> Void
    let onOpenRetailInvestors: () -> Void
    @Environment(\.rootTabIsActive) private var rootTabIsActive
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedPage: ResearchPage = .globalMarkets
    @State private var stockRegion: MarketRegion = .unitedStates
    @State private var aShareSentiment: AShareSentimentSummary?
    @State private var aShareSentimentUnavailable = false
    @State private var aShareSentimentDetails = AShareSentimentDetailStore()
    @State private var presentedTopic: ResearchTopic? = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--company-preview") { return .company }
        #endif
        return nil
    }()

    private var isLoadingMarket: Bool { store.dashboard == nil && store.errorMessage == nil }
    private var isPageVisible: Bool { rootTabIsActive && scenePhase == .active && presentedTopic == nil }
    private var shouldRefreshIndexCharts: Bool { isPageVisible && selectedPage == .globalMarkets && store.dashboard != nil }
    private var shouldRefreshAShareSentiment: Bool {
        rootTabIsActive && scenePhase == .active && selectedPage == .globalMarkets
            && (presentedTopic == nil || presentedTopic == .aShareSentiment)
    }
    private var visibleAShareSentimentDay: Int? {
        guard shouldRefreshAShareSentiment, presentedTopic == .aShareSentiment else { return nil }
        return aShareSentiment?.reading.day ?? AShareSentimentService.today
    }
    private var shouldRefreshIndustryQuotes: Bool {
        rootTabIsActive && scenePhase == .active && selectedPage == .industries
            && (presentedTopic == nil || presentedTopic == .industryQuotes)
    }

    var body: some View {
        VStack(spacing: 0) {
            pageSelector
                .padding(.horizontal, ResearchDesign.inset)
                .overlay(alignment: .bottom) { Divider() }

            TabView(selection: $selectedPage) {
                ForEach(ResearchPage.allCases) { page in
                    pageContent(page)
                        .tag(page)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(maxHeight: .infinity)

            researchShortcuts
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, ResearchDesign.inset)
                .overlay(alignment: .top) { Divider() }
        }
        .background(InvestmentDesign.surface)
        .accessibilityIdentifier("research-overview")
        .appSheet(item: $presentedTopic) { topic in
            ResearchTopicSheet(closeLabel: "关闭\(topic.title)", showsFloatingClose: topic != .agenda, onClose: { presentedTopic = nil }) {
                switch topic {
                case .company:
                    CompanyResearchView(store: companyStore)
                case .industry:
                    IndustryPanoramaView()
                case .industryQuotes:
                    ResearchIndustryRanking(store: store)
                case .macro:
                    ChinaMacroView()
                case .agenda:
                    MarketAgendaView(onClose: { presentedTopic = nil })
                case .viewpoints:
                    NavigationStack { InstitutionResearchView(store: researchStore) }
                case .sentiment:
                    ResearchSentimentView(store: store)
                case .aShareSentiment:
                    AShareSentimentView(summary: aShareSentiment, summaryUnavailable: aShareSentimentUnavailable,
                                        store: aShareSentimentDetails)
                case .chinaMarketStructure:
                    ScrollView {
                        ChinaMarketStructurePanel(store: store)
                            .padding(.bottom, 76)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .appPresentationDetents([.large])
            .appPresentationCornerRadius(28)
            .appPresentationBackground(InvestmentDesign.surface)
            .appPresentationScrollsWithoutExpanding()
        }
        .task(id: shouldRefreshAShareSentiment) {
            guard shouldRefreshAShareSentiment else { return }
            let service = AShareSentimentService()
            while !Task.isCancelled {
                do {
                    aShareSentiment = try await service.summary()
                    aShareSentimentUnavailable = false
                } catch {
                    guard !Task.isCancelled else { return }
                    aShareSentimentUnavailable = true
                }
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
        .task(id: visibleAShareSentimentDay) {
            await aShareSentimentDetails.keepUpdated { visibleAShareSentimentDay }
        }
        .onChange(of: rootTabIsActive && scenePhase == .active) { _, active in
            if !active { aShareSentimentDetails.cancelRequest() }
        }
        .task(id: shouldRefreshIndustryQuotes) {
            guard shouldRefreshIndustryQuotes else { return }
            while !Task.isCancelled {
                await store.refreshAShareIndustryQuotes()
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
        .modifier(MarketChartRetryInterest(
            store: store,
            keys: shouldRefreshIndexCharts ? Set(ResearchHomeContent.chartSymbols.map { ChartKey(symbol: $0, range: .day) }) : []
        ))
        .task(id: shouldRefreshIndexCharts) {
            guard shouldRefreshIndexCharts else { return }
            while !Task.isCancelled {
                await store.preloadListCharts(symbols: ResearchHomeContent.chartSymbols)
                do { try await Task.sleep(for: .seconds(30)) }
                catch { return }
            }
        }
    }

    private var pageSelector: some View {
        HStack(spacing: 6) {
            ForEach(ResearchPage.allCases) { page in
                let isSelected = selectedPage == page
                Button {
                    withAnimation { selectedPage = page }
                } label: {
                    Text(page.rawValue)
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(isSelected ? ResearchDesign.accent : ResearchStyle.muted)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if isSelected {
                                Capsule().fill(ResearchDesign.accent).frame(width: 24, height: 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("研究栏目")
    }

    private func pageContent(_ page: ResearchPage) -> some View {
        ScrollView {
            VStack(spacing: 6) {
                switch page {
                case .globalMarkets:
                    marketContent { globalMarkets }
                case .coreStocks:
                    marketContent { coreStocks }
                case .industries:
                    industries
                }
            }
            .padding(.horizontal, ResearchDesign.inset)
            .padding(.vertical, 6)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .id(page == .coreStocks ? stockRegion : nil)
        .safeAreaInset(edge: .top, spacing: 0) {
            if page == .coreStocks {
                stockRegionSelector
                    .padding(.horizontal, ResearchDesign.inset)
                    .background(InvestmentDesign.surface)
                    .overlay(alignment: .bottom) { Divider() }
            }
        }
    }

    @ViewBuilder
    private func marketContent<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if isLoadingMarket {
            ContentLoadingPlaceholder(title: "正在准备市场概览", layout: .chart)
                .accessibilityIdentifier("research-home-loading")
        } else {
            if let message = store.errorMessage {
                Button { Task { await store.refresh() } } label: {
                    Label(store.isRetrying ? "正在重试行情" : "\(message) · 点击重试",
                          systemImage: "arrow.clockwise")
                        .font(.footnote)
                        .foregroundStyle(ResearchDesign.accent)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.isRetrying)
            } else if let notice = store.quoteIssueMessage {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(ResearchStyle.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            content()
        }
    }

    private var researchShortcuts: some View {
        let directTopics = ResearchTopic.shortcuts.prefix(4)
        let menuTopics = dynamicTypeSize.isAccessibilitySize ? ResearchTopic.shortcuts[...] : ResearchTopic.shortcuts.dropFirst(4)
        return HStack(spacing: 4) {
            if !dynamicTypeSize.isAccessibilitySize {
                ForEach(directTopics) { topic in
                    Button { presentedTopic = topic } label: {
                        shortcutLabel(topic.rawValue, icon: topic.icon)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(topic.title)
                    .accessibilityIdentifier("research-shortcut-\(topic.rawValue)")
                }
            }
            Menu {
                ForEach(menuTopics) { topic in
                    Button { presentedTopic = topic } label: {
                        Label(topic.rawValue, systemImage: topic.icon)
                    }
                }
                Button(action: onOpenInvestors) { Label("机构持仓", systemImage: "person.2") }
                Button(action: onOpenGlobalRanking) { Label("资产排行", systemImage: "list.number") }
                Button(action: onOpenRetailInvestors) { Label("散户观点", systemImage: "bubble.left.and.bubble.right") }
            } label: {
                shortcutLabel(dynamicTypeSize.isAccessibilitySize ? "研究快捷入口" : "更多", icon: "ellipsis")
            }
            .accessibilityIdentifier("research-shortcut-more")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("研究快捷入口")
    }

    private func shortcutLabel(_ title: String, icon: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ResearchDesign.accent)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }

    private var globalMarkets: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.isShowingCachedSnapshot {
                Text("缓存行情")
                    .font(.caption)
                    .foregroundStyle(ResearchStyle.muted)
            }
            ResearchGlobalMarketSnapshot(
                store: store,
                onOpenQuote: onOpenMarketDetail,
                onOpenSentiment: { presentedTopic = .sentiment },
                aShareSentiment: aShareSentiment,
                aShareSentimentUnavailable: aShareSentimentUnavailable,
                onOpenAShareSentiment: { presentedTopic = .aShareSentiment },
                onOpenChinaMarketStructure: { presentedTopic = .chinaMarketStructure }
            )
        }
    }

    private var industries: some View {
        let market = store.dashboard?.ashareOverview
        let industry = store.ashareIndustryQuotes
        let showsCachedMarket = store.isShowingCachedSnapshot || store.errorMessage != nil
        return VStack(spacing: 0) {
            ResearchBreadthTable(rows: [
                ResearchBreadthRow(
                    title: "全 A 股",
                    icon: "chart.bar.xaxis",
                    breadth: market?.breadth,
                    unit: "家",
                    emptyLabel: isLoadingMarket || store.isRetrying ? "加载中" : "暂无数据",
                    status: market?.stale == true ? "行情已过期" : showsCachedMarket ? "缓存行情" : nil
                ),
                ResearchBreadthRow(
                    title: "申万行业",
                    icon: "square.grid.2x2.fill",
                    breadth: industry?.breadth,
                    unit: "个",
                    emptyLabel: industry == nil && !store.industryQuotesUnavailable ? "加载中" : "暂无数据"
                ),
            ])
            ResearchIndustryPerformance(store: store, onOpenRanking: { presentedTopic = .industryQuotes })
        }
    }

    private var coreStocks: some View {
        VStack(spacing: 8) {
            if store.isShowingCachedSnapshot {
                Text("缓存行情")
                    .font(.caption)
                    .foregroundStyle(ResearchStyle.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            let entries = store.dashboard?.regionalStockEntries[stockRegion.dashboardID] ?? []
            if entries.isEmpty {
                Text("暂无股票行情")
                    .font(.subheadline).foregroundStyle(ResearchStyle.muted)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ResearchStockQuotes(
                    entries: entries,
                    region: stockRegion,
                    store: store,
                    isActive: isPageVisible && selectedPage == .coreStocks,
                    onOpen: onOpenMarketDetail
                )
            }
        }
    }

    private var stockRegionSelector: some View {
        HStack(spacing: 6) {
            ForEach(MarketRegion.stockRegions) { region in
                Button { stockRegion = region } label: {
                    Text(region.rawValue)
                        .font(.footnote.weight(stockRegion == region ? .semibold : .medium))
                        .foregroundStyle(stockRegion == region ? ResearchDesign.accent : ResearchStyle.muted)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(stockRegion == region ? ResearchDesign.selection : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(stockRegion == region ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("股票市场")
        .accessibilityIdentifier("research-stock-region")
    }
}

private struct ResearchGlobalMarketSnapshot: View {
    let store: MarketStore
    let onOpenQuote: (String) -> Void
    let onOpenSentiment: () -> Void
    let aShareSentiment: AShareSentimentSummary?
    let aShareSentimentUnavailable: Bool
    let onOpenAShareSentiment: () -> Void
    let onOpenChinaMarketStructure: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var priceWidth: CGFloat = 82
    @ScaledMetric(relativeTo: .caption) private var movementWidth: CGFloat = 66
    @ScaledMetric(relativeTo: .caption2) private var trendHeight: CGFloat = 17
    @State private var showsMore = false

    private static let tickers: [(title: String, symbol: String)] = [
        ("纳斯达克100", "^NDX"),
        ("恒生科技", "^HSTECH"),
        ("黄金", "GC1!"),
        ("WTI 原油", "CL1!"),
        ("比特币", "BINANCE:BTCUSDT"),
    ]
    private static let metrics: [(title: String, symbol: String, isYield: Bool)] = [
        ("VIX", "^VIX", false), ("美债 10 年期", "^TNX", true),
    ]

    private var stacksColumns: Bool { dynamicTypeSize >= .xxxLarge }

    var body: some View {
        LazyVStack(spacing: 0) {
            if !stacksColumns {
                columns {
                    Text("行情").frame(maxWidth: .infinity, alignment: .leading)
                } price: {
                    Text("最新")
                } movement: {
                    Text("涨跌")
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(ResearchStyle.muted)
                .padding(.vertical, 5)
                .overlay(alignment: .bottom) { Divider() }
                .accessibilityHidden(true)
            }
            ForEach(ResearchHomeContent.primaryMarkets, id: \.1) { title, symbol in
                ticker(title, symbol: symbol, showsTrend: true)
            }
            ForEach(Self.tickers, id: \.symbol) { item in
                ticker(item.title, symbol: item.symbol)
            }
            ForEach(Self.metrics, id: \.symbol) { item in
                metric(item.title, symbol: item.symbol, isYield: item.isYield)
            }
            sentiment
            aShareSentimentRow
            if let dashboard = store.dashboard {
                chinaMarketStructure(dashboard.marketStructure)
                moreButton
                if showsMore {
                    ForEach(additionalQuotes(in: dashboard)) { entry in
                        ticker(marketCardTitle(symbol: entry.id, name: entry.stockName), symbol: entry.id)
                    }
                }
            }
        }
    }

    private func additionalQuotes(in dashboard: MarketDashboard) -> [MarketDashboardQuoteEntry] {
        let indexSymbols = (dashboard.referenceIndices + dashboard.coreIndices).map(\.symbol)
        let regionalSymbols = MarketRegion.allCases.flatMap { region in
            let metrics = dashboard.regions.first { $0.id == region.dashboardID }?.metricSymbols ?? []
            return region.marketSymbols + metrics
        }
        var seen = Set(ResearchHomeContent.chartSymbols + Self.tickers.map(\.symbol) + Self.metrics.map(\.symbol))
        return (indexSymbols + regionalSymbols).compactMap { symbol -> MarketDashboardQuoteEntry? in
            guard seen.insert(symbol).inserted else { return nil }
            if let quote = store.quote(symbol: symbol) { return .quote(quote) }
            return dashboard.unavailableQuote(symbol: symbol).map(MarketDashboardQuoteEntry.unavailable)
        }
    }

    private var moreButton: some View {
        lineButton("research-more-market-indicators", action: { showsMore.toggle() }) {
            HStack(spacing: 5) {
                Text(showsMore ? "收起更多行情" : "更多行情")
                Image(systemName: showsMore ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(ResearchDesign.accent)
        }
    }

    private func ticker(_ title: String, symbol: String, showsTrend: Bool = false) -> some View {
        let quote = store.quote(symbol: symbol)
        let unit = quote?.priceUnit ?? (showsTrend ? nil : quote?.currency)
        let status = [quoteStatus(quote, symbol: symbol), unit == "%" ? nil : unit]
            .compactMap { $0 }.joined(separator: " · ")
        let values = showsTrend ? store.listTrendValues(for: quote) : []
        let detail = showsTrend && values.count < 2
            ? "\(status) · \(trendStatus(symbol: symbol, hasQuote: quote != nil))"
            : status
        return quoteRow(
            title, symbol: symbol, detail: detail, price: quote.map(marketQuotePriceText) ?? "—",
            movement: quote?.marketDisplayFormattedPercent ?? "—", tint: ResearchStyle.tint(quote), trend: values
        )
    }

    private func metric(_ title: String, symbol: String, isYield: Bool) -> some View {
        let quote = store.quote(symbol: symbol)
        if quote == nil,
           let quality = store.dashboard?.unavailableMetric(symbol: symbol),
           let close = quality.lastConfirmedClose {
            return quoteRow(title, symbol: symbol, detail: "\(close.dateLabel) · \(quality.pendingCloseLabel)",
                            price: close.priceText, movement: "—", tint: ResearchStyle.muted)
        }
        let detail = [quoteStatus(quote, symbol: symbol), quote?.marketAsOfTimestamp.map(marketShortTimestamp)]
            .compactMap { $0 }.joined(separator: " · ")
        let price = quote.map { String(format: isYield ? "%.2f%%" : "%.2f", $0.marketDisplayPrice) } ?? "—"
        let movement = quote?.marketDisplayChangeValue.map {
            isYield ? String(format: "%+.1f bp", $0 * 100) : String(format: "%+.2f 点", $0)
        } ?? "—"
        return quoteRow(title, symbol: symbol, detail: detail, price: price,
                        movement: movement, tint: ResearchStyle.tint(quote))
    }

    private func quoteRow(
        _ title: String, symbol: String, detail: String, price: String, movement: String,
        tint: Color, trend: [Double] = []
    ) -> some View {
        lineButton("research-market-\(symbol)", action: { onOpenQuote(symbol) }) {
            columns {
                HStack(spacing: 5) {
                    ResearchMarketImage(symbol: symbol, name: title, store: store)
                    rowTitle(title, detail: detail)
                    if trend.count > 1 {
                        ResearchSparkline(values: trend, color: tint)
                            .equatable()
                            .frame(width: 25, height: trendHeight)
                            .accessibilityHidden(true)
                    }
                }
            } price: {
                Text(price)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .accessibilityLabel(price == "—" ? "价格暂缺" : "价格 \(price)")
            } movement: {
                changeText(movement, tint: tint)
                    .accessibilityLabel(movement == "—" ? "涨跌暂缺" : "涨跌 \(movement)")
            }
        }
    }

    private var sentiment: some View {
        let sentiment = store.dashboard?.sentiment.flatMap { $0.available == false ? nil : $0 }
        let timestamp = marketISODate(sentiment?.updatedAt).map {
            marketShortTimestamp(Int64($0.timeIntervalSince1970 * 1000))
        }
        let detail = [sentiment?.ratingZh ?? "暂无数据", timestamp, sentiment?.stale == true ? "待更新" : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let change = sentiment.flatMap { reading in reading.previousClose.map { reading.score - $0 } }
        let movement = change.map { String(format: "%+.1f 分", $0) } ?? "—"
        return lineButton("research-sentiment", action: onOpenSentiment) {
            columns {
                HStack(spacing: 5) {
                    ResearchPictogram(symbol: "gauge.with.dots.needle.50percent", size: 22)
                    rowTitle("CNN 市场情绪", detail: detail)
                }
            } price: {
                Text(sentiment.map { String(format: "%.1f 分", $0.score) } ?? "—")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            } movement: {
                changeText(movement, tint: ResearchStyle.muted)
                    .accessibilityLabel(change == nil ? "较前收变动暂缺" : "较前收变动 \(movement)")
            }
        }
    }

    private var aShareSentimentRow: some View {
        let reading = aShareSentiment?.reading
        let detail = [reading?.rating, reading?.timestamp, aShareSentimentUnavailable ? "待更新" : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let change = aShareSentiment?.change
        return lineButton("research-ashare-sentiment", action: onOpenAShareSentiment) {
            columns {
                HStack(spacing: 5) {
                    ResearchPictogram(symbol: ResearchTopic.aShareSentiment.icon, size: 22)
                    rowTitle(
                        ResearchTopic.aShareSentiment.title,
                        detail: reading == nil ? (aShareSentimentUnavailable ? "获取失败" : "加载中") : detail
                    )
                }
            } price: {
                Text(reading.map { "\($0.displayScore) 分" } ?? "—")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            } movement: {
                let movement = change.map { String(format: "%+.1f 分", $0) } ?? "—"
                changeText(movement, tint: ResearchStyle.muted)
                    .accessibilityLabel(change == nil ? "较前收变动暂缺" : "较前收变动 \(movement)")
            }
        }
    }

    private func chinaMarketStructure(_ structure: MarketStructure?) -> some View {
        let detail = structure.map { readings in
            [readings.combinedSignal?.title, "ETF \(readings.etfSubscription.asOf)", "两融 \(readings.marginBalance.asOf)"]
                .compactMap { $0 }.joined(separator: " · ")
        } ?? "暂无数据"
        return lineButton("research-china-market-structure", action: onOpenChinaMarketStructure) {
            HStack(spacing: 8) {
                ResearchPictogram(symbol: "chart.pie", size: 22)
                rowTitle("资金与杠杆", detail: detail)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ResearchDesign.accent)
                    .accessibilityHidden(true)
            }
        }
    }

    private func columns<Name: View, Price: View, Movement: View>(
        @ViewBuilder name: () -> Name, @ViewBuilder price: () -> Price, @ViewBuilder movement: () -> Movement
    ) -> some View {
        let layout = stacksColumns
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            name()
            price()
                .lineLimit(stacksColumns ? nil : 1)
                .minimumScaleFactor(0.8)
                .frame(width: stacksColumns ? nil : priceWidth, alignment: .trailing)
            movement()
                .lineLimit(stacksColumns ? nil : 1)
                .minimumScaleFactor(0.8)
                .frame(width: stacksColumns ? nil : movementWidth, alignment: .trailing)
        }
    }

    private func rowTitle(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.footnote.weight(.semibold))
            Text(detail)
                .font(.caption2)
                .foregroundStyle(ResearchStyle.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func changeText(_ movement: String, tint: Color) -> some View {
        Text(movement)
            .font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(tint)
    }

    private func lineButton<Label: View>(
        _ identifier: String, action: @escaping () -> Void, @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private func quoteStatus(_ quote: MarketQuote?, symbol: String) -> String {
        quote?.researchStatus ?? store.dashboard?.unavailableQuote(symbol: symbol)?.quality.unavailableLabel ?? "暂无行情"
    }

    private func trendStatus(symbol: String, hasQuote: Bool) -> String {
        if store.isLoadingChart(symbol: symbol, range: .day) { return "走势加载中" }
        if store.chartError(symbol: symbol, range: .day) != nil { return "走势加载失败" }
        return store.chartSnapshot(symbol: symbol, range: .day) == nil && hasQuote
            ? "走势待加载" : "暂无走势"
    }
}

private struct ResearchMarketImage: View {
    let symbol: String
    let name: String
    let store: MarketStore

    private let size: CGFloat = 22

    var body: some View {
        Group {
            if let flag {
                emojiBadge(flag)
            } else if let kind = MarketIndicatorIcon.Kind(symbol: symbol) {
                MarketIndicatorIcon(kind: kind, size: size)
            } else if symbol.hasPrefix("BINANCE:") {
                ResearchCompanyImage(symbol: symbol, name: name, size: size, store: store)
            } else {
                ResearchPictogram(symbol: "chart.xyaxis.line", size: size)
            }
        }
        .accessibilityHidden(true)
    }

    private var flag: String? {
        switch symbol {
        case "^GSPC", "^NDX", "^DJI", "SPY", "QQQ", "DIA": "🇺🇸"
        case "^HSI", "^HSTECH": "🇭🇰"
        case "^N225", "^TOPX": "🇯🇵"
        case "^KS11": "🇰🇷"
        case "^STOXX50E": "🇪🇺"
        case "^GDAXI": "🇩🇪"
        case "^FTSE": "🇬🇧"
        case "^FCHI": "🇫🇷"
        case "THS:883418": "🇨🇳"
        default: symbol.hasSuffix(".SS") || symbol.hasSuffix(".SZ") ? "🇨🇳" : nil
        }
    }

    private func emojiBadge(_ emoji: String) -> some View {
        Text(emoji)
            .font(.system(size: 14))
            .frame(width: size, height: size)
            .background(ResearchDesign.fill, in: RoundedRectangle(cornerRadius: size * 0.25))
    }
}

private struct ResearchCompanyImage: View {
    let symbol: String
    let name: String
    let size: CGFloat
    let store: MarketStore

    private var bundledMark: String? {
        switch symbol {
        case "600036.SS": "ResearchChinaMerchantsBank"
        case "8306.T": "ResearchMUFG"
        case "9984.T": "ResearchSoftBank"
        default: nil
        }
    }

    var body: some View {
        CompanyLogo(name: name, path: store.companyLogoPaths[symbol], size: size, bundledMark: bundledMark, compact: true)
            .task(id: symbol) {
                guard bundledMark == nil else { return }
                await store.loadCompanyLogo(symbol: symbol, name: name)
            }
            .accessibilityHidden(true)
    }
}

private struct ResearchPictogram: View {
    let symbol: String
    let size: CGFloat

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.53, weight: .medium))
            .foregroundStyle(ResearchDesign.accent)
            .frame(width: size, height: size)
            .background(ResearchDesign.selection, in: RoundedRectangle(cornerRadius: size * 0.25))
            .accessibilityHidden(true)
    }
}

private struct ResearchBreadthRow: Identifiable {
    let title: String
    let icon: String
    let breadth: MarketBreadth?
    let unit: String
    let emptyLabel: String
    var status: String?

    var id: String { title }

    var classifiedCount: Int {
        guard let breadth else { return 0 }
        return breadth.up + breadth.flat + breadth.down
    }

    var notes: [String] {
        var notes = [status].compactMap { $0 }
        if let breadth, breadth.total > classifiedCount {
            notes.append("涨跌幅暂缺 \((breadth.total - classifiedCount).formatted()) \(unit)")
        }
        return notes
    }
}

private enum ResearchBreadthDirection: String, CaseIterable {
    case up = "上涨"
    case flat = "平盘"
    case down = "下跌"

    var tint: Color {
        switch self {
        case .up: InvestmentDesign.gain
        case .flat: .secondary
        case .down: InvestmentDesign.loss
        }
    }

    func count(in breadth: MarketBreadth) -> Int {
        switch self {
        case .up: breadth.up
        case .flat: breadth.flat
        case .down: breadth.down
        }
    }
}

private struct ResearchBreadthTable: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let rows: [ResearchBreadthRow]

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stacked
            } else {
                table
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var table: some View {
        Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                Text("市场宽度")
                    .gridColumnAlignment(.leading)
                ForEach(ResearchBreadthDirection.allCases, id: \.self) { direction in
                    Text(direction.rawValue)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .font(.caption)
            .foregroundStyle(ResearchStyle.muted)
            .accessibilityHidden(true)

            ForEach(rows) { row in
                GridRow {
                    rowTitle(row)
                    if let breadth = row.breadth, row.classifiedCount > 0 {
                        ForEach(ResearchBreadthDirection.allCases, id: \.self) { direction in
                            count(direction, breadth: breadth, unit: row.unit)
                        }
                    } else {
                        caption(row.emptyLabel)
                            .gridCellColumns(3)
                            .gridCellAnchor(.trailing)
                    }
                }

                details(row)
                    .gridCellUnsizedAxes(.horizontal)

                if row.id != rows.last?.id {
                    ResearchDesign.line.frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 6) {
                    rowTitle(row)
                    if let breadth = row.breadth, row.classifiedCount > 0 {
                        ForEach(ResearchBreadthDirection.allCases, id: \.self) { direction in
                            LabeledContent {
                                count(direction, breadth: breadth, unit: row.unit)
                                    .accessibilityLabel("\(direction.count(in: breadth).formatted()) \(row.unit)")
                            } label: {
                                Text(direction.rawValue)
                                    .font(.footnote)
                            }
                        }
                    } else {
                        caption(row.emptyLabel)
                    }
                    details(row)
                }
                if row.id != rows.last?.id {
                    Divider()
                }
            }
        }
    }

    private func rowTitle(_ row: ResearchBreadthRow) -> some View {
        HStack(spacing: 5) {
            ResearchPictogram(symbol: row.icon, size: 18)
            Text(row.title).font(.footnote.weight(.semibold))
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func details(_ row: ResearchBreadthRow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let breadth = row.breadth, row.classifiedCount > 0 {
                MarketBreadthComposition(up: breadth.up, down: breadth.down, flat: breadth.flat, total: row.classifiedCount)
            }
            if !row.notes.isEmpty {
                caption(row.notes.joined(separator: " · "))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func count(_ direction: ResearchBreadthDirection, breadth: MarketBreadth, unit: String) -> some View {
        let value = direction.count(in: breadth).formatted()
        return Text(value)
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(direction.tint)
            .accessibilityLabel("\(direction.rawValue) \(value) \(unit)")
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(ResearchStyle.muted)
    }
}

private extension MarketAShareIndustryQuotes {
    var breadth: MarketBreadth {
        let changes = quotes.compactMap(\.changePercent)
        let up = changes.count(where: { $0 > 0 })
        let down = changes.count(where: { $0 < 0 })
        return MarketBreadth(up: up, down: down, flat: changes.count - up - down, total: quotes.count)
    }
}

private struct ResearchIndustryPerformance: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let store: MarketStore
    let onOpenRanking: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            rankingHeader
            if let snapshot = store.ashareIndustryQuotes {
                ResearchIndustryTreemap(snapshot: snapshot)
                ResearchIndustryQuoteCaption(snapshot: snapshot)
                    .padding(.top, 4)
            } else {
                ResearchIndustryQuoteStatus(store: store)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rankingHeader: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text("申万一级行业")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            Button(action: onOpenRanking) {
                Text("全部行业")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ResearchDesign.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("research-all-申万一级行业")
        }
    }
}

private struct ResearchIndustryTreemap: View {
    let snapshot: MarketAShareIndustryQuotes
    @State private var selectedID: String?

    var body: some View {
        let entries = snapshot.quotes.compactMap(ResearchIndustryTreemapEntry.init).sorted { first, second in
            first.weight == second.weight ? first.id < second.id : first.weight > second.weight
        }
        let selected = entries.first(where: { $0.id == selectedID }) ?? entries.first

        VStack(alignment: .leading, spacing: 8) {
            if let selected {
                Text("红涨 · 绿跌 · 面积按涨跌幅绝对值")
                    .font(.caption)
                    .foregroundStyle(ResearchStyle.muted)
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        ForEach(ResearchIndustryTreemapLayout.tiles(for: entries, size: geometry.size)) { tile in
                            tileButton(tile, isSelected: tile.id == selected.id)
                        }
                    }
                }
                .frame(height: 264)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("申万行业热力图")
                .accessibilityIdentifier("research-industry-treemap")

                ResearchIndustryQuoteRow(quote: selected.quote)
            } else {
                Text(snapshot.availableCount == 0 ? "暂无行业涨跌幅" : "有报价的行业均为平盘")
                    .font(.footnote)
                    .foregroundStyle(ResearchStyle.muted)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .researchPanel()
    }

    private func tileButton(_ tile: ResearchIndustryTreemapLayout.Tile, isSelected: Bool) -> some View {
        let quote = tile.entry.quote
        let rect = tile.rect
        let inset = min(1, min(rect.width, rect.height) / 8)
        return Button {
            selectedID = tile.id
        } label: {
            ViewThatFits {
                tileLabel(quote, showsIcon: true)
                tileLabel(quote, showsIcon: false)
                Text(quote.name)
                    .font(.caption2.weight(.semibold))
                    .fixedSize()
                    .padding(2)
                Image(systemName: quote.industryIcon)
                    .font(.system(size: 10))
                    .fixedSize()
                    .accessibilityHidden(true)
                Color.clear.frame(width: 0, height: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(.primary)
            .background(quote.industryChangeTint.opacity(isSelected ? 0.33 : 0.20))
            .overlay {
                if isSelected {
                    Rectangle()
                        .strokeBorder(quote.industryChangeTint, lineWidth: 2)
                }
            }
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: rect.width - 2 * inset, height: rect.height - 2 * inset)
        .position(x: rect.midX, y: rect.midY)
        .accessibilityLabel("\(quote.name)，\(quote.industryChangeLabel)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func tileLabel(_ quote: MarketAShareIndustryQuote, showsIcon: Bool) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                if showsIcon {
                    Image(systemName: quote.industryIcon)
                        .font(.system(size: 10, weight: .medium))
                        .accessibilityHidden(true)
                }
                Text(quote.name)
                    .font(.caption.weight(.semibold))
            }
            Text(quote.industryChangeLabel)
                .font(.caption2.monospacedDigit())
        }
        .fixedSize()
        .padding(3)
    }
}

private struct ResearchIndustryTreemapEntry: Identifiable {
    let quote: MarketAShareIndustryQuote
    let weight: CGFloat

    var id: String { quote.id }

    init?(_ quote: MarketAShareIndustryQuote) {
        guard let change = quote.changePercent, change.isFinite, change != 0 else { return nil }
        self.quote = quote
        weight = CGFloat(abs(change))
    }
}

private enum ResearchIndustryTreemapLayout {
    struct Tile: Identifiable {
        let entry: ResearchIndustryTreemapEntry
        let rect: CGRect

        var id: String { entry.id }
    }

    static func tiles(for entries: [ResearchIndustryTreemapEntry], size: CGSize) -> [Tile] {
        guard size.width > 0, size.height > 0 else { return [] }
        var tiles: [Tile] = []
        place(entries[...], in: CGRect(origin: .zero, size: size), into: &tiles)
        return tiles
    }

    private static func place(
        _ entries: ArraySlice<ResearchIndustryTreemapEntry>, in rect: CGRect, into tiles: inout [Tile]
    ) {
        guard let first = entries.first else { return }
        guard entries.count > 1 else {
            tiles.append(Tile(entry: first, rect: rect))
            return
        }

        let total = entries.reduce(CGFloat.zero) { $0 + $1.weight }
        let half = total / 2
        var split = entries.startIndex + 1
        var leadingWeight = first.weight
        // Choose the split closest to half the weight, then divide the longer side.
        while split < entries.endIndex - 1 {
            let candidate = leadingWeight + entries[split].weight
            guard abs(candidate - half) < abs(leadingWeight - half) else { break }
            leadingWeight = candidate
            split += 1
        }

        let share = leadingWeight / total
        let leading: CGRect
        let trailing: CGRect
        if rect.width >= rect.height {
            let width = rect.width * share
            leading = CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height)
            trailing = CGRect(x: rect.minX + width, y: rect.minY, width: rect.width - width, height: rect.height)
        } else {
            let height = rect.height * share
            leading = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height)
            trailing = CGRect(x: rect.minX, y: rect.minY + height, width: rect.width, height: rect.height - height)
        }

        place(entries[..<split], in: leading, into: &tiles)
        place(entries[split...], in: trailing, into: &tiles)
    }
}

private struct ResearchIndustryRanking: View {
    let store: MarketStore
    @State private var gainFirst = true

    var body: some View {
        ScrollView {
            if let snapshot = store.ashareIndustryQuotes {
                let ranked = snapshot.rankedQuotes
                let rankedWithChange = ranked.prefix(snapshot.availableCount)
                let quotes = gainFirst ? ranked : Array(rankedWithChange.reversed()) + ranked.dropFirst(snapshot.availableCount)
                VStack(alignment: .leading, spacing: 10) {
                    ResearchBreadthTable(rows: [
                        ResearchBreadthRow(
                            title: "申万行业", icon: "square.grid.2x2.fill", breadth: snapshot.breadth,
                            unit: "个", emptyLabel: "暂无数据"
                        ),
                    ])
                    Picker("排序", selection: $gainFirst) {
                        Text("涨幅优先").tag(true)
                        Text("跌幅优先").tag(false)
                    }
                    .pickerStyle(.segmented)

                    LazyVStack(spacing: 0) {
                        ForEach(quotes) { quote in
                            if quote.id != quotes.first?.id {
                                ResearchDesign.line.frame(height: 1)
                            }
                            ResearchIndustryQuoteRow(quote: quote)
                                .frame(minHeight: 47)
                        }
                    }
                    .padding(.horizontal, 12)
                    .researchPanel()
                    ResearchIndustryQuoteCaption(snapshot: snapshot)
                }
                .padding(ResearchDesign.inset)
                .padding(.bottom, 48)
            } else {
                ResearchIndustryQuoteStatus(store: store)
                    .padding(ResearchDesign.inset)
            }
        }
        .accessibilityIdentifier("ashare-industry-ranking")
    }
}

private struct ResearchIndustryQuoteCaption: View {
    let snapshot: MarketAShareIndustryQuotes

    var body: some View {
        let format = Date.FormatStyle(date: .numeric, time: .shortened,
                                      locale: Locale(identifier: "zh_CN"),
                                      timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .gmt)
        Text("\(snapshot.source) · \(snapshot.collectionTime.formatted(format)) 北京时间 · 涨跌幅覆盖 \(snapshot.availableCount)/\(snapshot.quotes.count) 个行业")
            .font(.caption2)
            .foregroundStyle(ResearchStyle.muted)
    }
}

private struct ResearchIndustryQuoteStatus: View {
    let store: MarketStore

    var body: some View {
        if store.industryQuotesUnavailable {
            Button {
                Task { await store.refreshAShareIndustryQuotes(force: true) }
            } label: {
                Label(store.isRefreshingIndustryQuotes ? "正在重试" : "行业行情暂不可用 · 点击重试",
                      systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .font(.footnote)
            .foregroundStyle(ResearchDesign.accent)
            .buttonStyle(.plain)
            .disabled(store.isRefreshingIndustryQuotes)
        } else {
            ProgressView("正在加载行业行情")
                .font(.footnote)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }
}

private extension MarketAShareIndustryQuote {
    var industryIcon: String {
        switch code {
        case "801010": "leaf.fill"
        case "801030": "testtube.2"
        case "801040": "hammer.fill"
        case "801050": "hexagon.fill"
        case "801080": "cpu"
        case "801110": "washer.fill"
        case "801120": "fork.knife"
        case "801130": "tshirt.fill"
        case "801140": "shippingbox.fill"
        case "801150": "cross.case.fill"
        case "801160": "drop.fill"
        case "801170": "tram.fill"
        case "801180": "house.fill"
        case "801200": "cart.fill"
        case "801210": "person.2.fill"
        case "801230": "square.grid.2x2.fill"
        case "801710": "cube.fill"
        case "801720": "paintbrush.fill"
        case "801730": "bolt.fill"
        case "801740": "shield.fill"
        case "801750": "desktopcomputer"
        case "801760": "film.fill"
        case "801770": "antenna.radiowaves.left.and.right"
        case "801780": "building.columns.fill"
        case "801790": "briefcase.fill"
        case "801880": "car.fill"
        case "801890": "gearshape.2.fill"
        case "801950": "mountain.2.fill"
        case "801960": "fuelpump.fill"
        case "801970": "arrow.3.trianglepath"
        case "801980": "sparkles"
        default: "square.grid.2x2.fill"
        }
    }

    var industryChangeLabel: String {
        changePercent.map {
            ($0 / 100).formatted(.percent.precision(.fractionLength(2)).sign(strategy: .always(includingZero: false)))
        } ?? "涨跌幅暂缺"
    }

    var industryChangeTint: Color {
        guard let changePercent, changePercent != 0 else { return ResearchStyle.muted }
        return changePercent > 0 ? InvestmentDesign.gain : InvestmentDesign.loss
    }
}

private struct ResearchIndustryQuoteRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let quote: MarketAShareIndustryQuote

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))

        layout {
            HStack(spacing: 7) {
                ResearchPictogram(symbol: quote.industryIcon, size: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(quote.name)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(quote.code).font(.caption.monospaced()).foregroundStyle(ResearchStyle.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let price = quote.price {
                let value = price.formatted(.number.precision(.fractionLength(2)))
                Text(value)
                    .font(.footnote.monospacedDigit())
                    .accessibilityLabel("指数点位")
                    .accessibilityValue(value)
            }
            Text(quote.industryChangeLabel)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(quote.industryChangeTint)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: dynamicTypeSize.isAccessibilitySize ? nil : 74, alignment: .trailing)
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("research-sector-\(quote.code)")
    }
}

extension MarketQuote {
    var researchStatus: String {
        if stale == true { return "报价待更新" }
        if isMiddayBreak { return "午间休市" }
        if tradingSession == .closed, let date = quality?.tradingDate {
            return "\(date.suffix(5)) 收盘"
        }
        let sessionLabel: String
        if hasIndicativeOvernightPrice {
            sessionLabel = "夜盘参考 · 中间价"
        } else if symbol == "^VIX", tradingSession == .premarket {
            sessionLabel = "盘前快照"
        } else if tradingSession.isExtended, !hasActiveExtendedSessionQuote {
            sessionLabel = "常规收盘"
        } else {
            sessionLabel = tradingSession.displayLabel
        }
        if let minutes = visibleDelayMinutes {
            return "\(sessionLabel) · 延迟 \(minutes) 分钟"
        }
        return quality?.status == "delayed" ? "\(sessionLabel) · 延迟报价" : sessionLabel
    }
}

private struct ResearchTopicSheet<Content: View>: View {
    let closeLabel: String
    let showsFloatingClose: Bool
    let onClose: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(InvestmentDesign.surface)
            .floatingSheetClose(closeLabel, isVisible: showsFloatingClose, action: onClose)
            .accessibilityAction(.escape) { onClose() }
    }
}

private struct ResearchStockQuotes: View {
    let entries: [MarketDashboardQuoteEntry]
    let region: MarketRegion
    let store: MarketStore
    let isActive: Bool
    let onOpen: (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        let count = dynamicTypeSize >= .xxLarge ? 1 : 2
        return Array(repeating: GridItem(.flexible(minimum: 0), spacing: 14, alignment: .top), count: count)
    }

    private var extendedPriceSymbols: [String] {
        guard isActive, !store.isShowingCachedSnapshot else { return [] }
        return entries.compactMap { entry in
            guard let quote = entry.quote, quote.stale != true, quote.quality?.fallbackUsed != true,
                  includesExtendedHours(entry), quote.tradingSession == .closed || (quote.tradingSession.isExtended
                      && (quote.coreStockSessionPrice == nil || quote.hasDelayedSessionPrice)) else { return nil }
            return entry.id
        }
    }

    private func includesExtendedHours(_ entry: MarketDashboardQuoteEntry) -> Bool {
        region == .unitedStates || entry.quote?.listingCountryCode == "US"
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 0) {
            ForEach(entries) { entry in
                Button { onOpen(entry.id) } label: {
                    ResearchStockRow(
                        entry: entry,
                        region: region,
                        price: store.coreStockPrice(for: entry, includesExtendedHours: includesExtendedHours(entry)),
                        store: store
                    )
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) { Divider() }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("research-stock-\(entry.id)")
            }
        }
        .modifier(MarketChartRetryInterest(
            store: store, keys: Set(extendedPriceSymbols.map { ChartKey(symbol: $0, range: .day) })
        ))
        .task(id: extendedPriceSymbols) {
            let symbols = extendedPriceSymbols
            guard !symbols.isEmpty else { return }
            while !Task.isCancelled {
                let needingChart = symbols.filter { symbol in
                    guard let quote = store.quote(symbol: symbol) else { return false }
                    guard quote.tradingSession == .closed else { return true }
                    guard let snapshot = store.chartSnapshot(symbol: symbol, range: .day), !snapshot.isRestored,
                          snapshot.chart.session == "closed" else { return true }
                    return snapshot.chart.latestStockExtendedTrade(for: quote) == nil
                }
                await store.preloadListCharts(symbols: needingChart)
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
    }
}

private struct ResearchStockRow: View {
    let entry: MarketDashboardQuoteEntry
    let region: MarketRegion
    let price: MarketStockPrice?
    let store: MarketStore

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var code: String {
        if region == .europe, entry.quote?.listingCountryCode == "US" {
            return "\(entry.stockCode) · 美股"
        }
        return entry.stockCode
    }

    private var status: String {
        if case let .unavailable(stock) = entry { return stock.quality.unavailableLabel }
        return entry.quote?.quality?.unavailableLabel ?? "报价待更新"
    }

    var body: some View {
        let amount = price?.formattedAmount(symbol: entry.id)
        let change = price?.changePercent.map(marketFormattedChangePercent)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                ResearchCompanyImage(symbol: entry.id, name: entry.stockName, size: 20, store: store)
                Text(entry.stockName)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            let amountText = Text(amount ?? "—")
                .font(.caption.weight(.medium))
                .accessibilityLabel(amount.map { "价格 \($0)" } ?? "价格暂缺")
            let changeText = Text(change ?? (amount == nil ? "—" : "涨跌暂缺"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(price?.changeColor ?? ResearchStyle.muted)
                .accessibilityLabel(change.map { "涨跌幅 \($0)" } ?? "涨跌幅暂缺")
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    amountText.fixedSize()
                    Spacer(minLength: 0)
                    changeText.fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    amountText
                    changeText
                }
            }
            Text("\(code) · \(price?.label ?? status)")
                .font(.caption2)
                .foregroundStyle(ResearchStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

struct MarketUnavailableQuoteRow: View {
    let quote: MarketDashboardQuoteEntry.Unavailable
    let store: MarketStore

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(quote.presentationName).font(.subheadline.weight(.semibold))
                    Text([quote.symbol, quote.currency].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text("当前报价暂缺")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let trade = store.lastSessionTrade(symbol: quote.symbol, asOf: quote.quality.asOfTimestamp) {
                MarketLastSessionTradeNote(trade: trade, symbol: quote.symbol)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}


private struct ResearchSparkline: View, Equatable {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let points = normalizedPoints(in: proxy.size)
            if let first = points.first, let last = points.last {
                ZStack {
                    Path { path in
                        path.addLines(points)
                        path.addLine(to: CGPoint(x: last.x, y: proxy.size.height))
                        path.addLine(to: CGPoint(x: first.x, y: proxy.size.height))
                        path.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.18), color.opacity(0.02)],
                                         startPoint: .top, endPoint: .bottom))
                    Path { $0.addLines(points) }
                        .stroke(color, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func normalizedPoints(in size: CGSize) -> [CGPoint] {
        let valid = values.filter(\.isFinite)
        guard valid.count > 1, let low = valid.min(), let high = valid.max() else { return [] }
        let span = high - low
        return valid.enumerated().map { index, value in
            CGPoint(x: size.width * Double(index) / Double(valid.count - 1),
                    y: span > 0 ? 2 + (size.height - 4) * (1 - (value - low) / span) : size.height / 2)
        }
    }
}
