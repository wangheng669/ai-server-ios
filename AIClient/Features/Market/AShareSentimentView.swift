import Charts
import SwiftUI

@MainActor
@Observable
final class AShareSentimentDetailStore {
    private(set) var detail: AShareSentimentDetail?
    private(set) var loadedAt: Date?
    private var request: (day: Int, task: Task<Void, Never>)?
    @ObservationIgnored private var nextRefresh = ContinuousClock.now

    func isRefreshing(day: Int) -> Bool { request?.day == day }

    func keepUpdated(whileVisibleOn currentDay: () -> Int?) async {
        while !Task.isCancelled, let day = currentDay() {
            if let request, request.day != day { cancelRequest() }
            if detail?.day == day, ContinuousClock.now < nextRefresh {
                do { try await Task.sleep(until: nextRefresh, clock: .continuous) }
                catch { return }
                continue
            }
            if request == nil {
                let task = Task {
                    let next = await AShareSentimentService().detail(for: day)
                    guard !Task.isCancelled else { return }
                    detail = next
                    loadedAt = Date()
                    nextRefresh = .now.advanced(by: .seconds(60))
                    request = nil
                }
                request = (day, task)
            }
            await request?.task.value
        }
    }

    func cancelRequest() {
        request?.task.cancel()
        request = nil
    }
}

struct AShareSentimentView: View {
    let summary: AShareSentimentSummary?
    let summaryUnavailable: Bool
    let store: AShareSentimentDetailStore

    @State private var showsFullHistory = false

    private var marketDay: Int { summary?.reading.day ?? AShareSentimentService.today }
    private var detail: AShareSentimentDetail? { store.detail?.day == marketDay ? store.detail : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                summarySection
                historySection
                evidenceSection
                boardsSection
                Link(destination: AShareSentimentService.sourceURL) {
                    Label("东方财富原始数据", systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                }
                .tint(InvestmentDesign.accent)
            }
            .padding(18)
            .padding(.bottom, 54)
        }
        .accessibilityIdentifier("research-ashare-sentiment-detail")
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("A 股中长线恐贪")
                .font(.subheadline.weight(.semibold))
            if let reading = summary?.reading {
                Text("\(reading.displayScore) 分 · \(reading.rating)")
                    .font(.largeTitle.weight(.semibold).monospacedDigit())
                    .accessibilityAddTraits(.isHeader)
                Text("\(reading.timestamp) · 北京时间\(summaryUnavailable ? " · 待更新" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                unavailable(summaryUnavailable ? "获取失败 · 自动重试" : "加载中")
            }
            if detail != nil, let loadedAt = store.loadedAt {
                HStack(spacing: 6) {
                    Text("上次请求 \(loadedAt.formatted(date: .abbreviated, time: .shortened))")
                    if store.isRefreshing(day: marketDay) {
                        ProgressView().controlSize(.mini).accessibilityLabel("更新详情")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var historySection: some View {
        var points = (detail?.sentiment.value ?? []).sorted { $0.day < $1.day }
        if let reading = summary?.reading {
            points.append(AShareSentimentPoint(day: reading.day, score: reading.score))
        }
        let visiblePoints = showsFullHistory ? points : Array(points.suffix(30))
        let indexPoints = (detail?.index.value ?? []).filter { $0.value > 0 }
        let index = showsFullHistory ? indexPoints : Array(indexPoints.suffix(30))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("历史走势")
                Spacer()
                if points.count > 30 || indexPoints.count > 30 {
                    Button(showsFullHistory ? "近 30 日" : "近一年") { showsFullHistory.toggle() }
                        .font(.caption.weight(.semibold))
                        .tint(InvestmentDesign.accent)
                        .frame(minHeight: 44)
                }
            }
            if visiblePoints.count > 1 || index.count > 1 {
                AShareSentimentChart(sentiment: visiblePoints, index: index)
                if visiblePoints.count < 2 {
                    unavailable("恐贪历史 · \(missingLabel(detail?.sentiment.requestFailed))")
                }
                if index.count < 2 {
                    unavailable("东方财富全 A · \(missingLabel(detail?.index.requestFailed))")
                }
            } else {
                let failed = detail.map { $0.sentiment.requestFailed || $0.index.requestFailed }
                unavailable(missingLabel(failed))
            }
        }
    }

    private var evidenceSection: some View {
        let metrics = detail?.metrics.value
        let positionFailed = summary == nil && !summaryUnavailable ? nil : summaryUnavailable
        let volatility = metrics?.volatility.flatMap { $0 >= 0 ? $0 : nil }
        let valuation = metrics?.valuation.flatMap { (0...1).contains($0) ? $0 : nil }
        return VStack(alignment: .leading, spacing: 0) {
            sectionTitle("核心依据")
                .padding(.bottom, 6)
            dataRow(
                "东方财富仓位建议", summary?.reading.positionSuggestion?.formatted(.percent.precision(.fractionLength(2))),
                requestFailed: positionFailed
            )
            dataRow(
                detail?.isPredictedTurnover == false ? "成交额" : "预测成交额",
                detail?.turnover.value.map(yuanInHundredMillions), requestFailed: detail?.turnover.requestFailed
            )
            observationRow("创新高家数", detail?.newHighCount) { "\($0) 家" }
            observationRow("融资净买入", detail?.marginNetBuy, format: yuanInHundredMillions)
            dataRow(
                "市场波动率", volatility?.formatted(.number.precision(.fractionLength(2))),
                day: metrics?.day, requestFailed: detail?.metrics.requestFailed
            )
            observationRow("30 年国债主连涨跌幅", detail?.bondChange) {
                ($0 / 100).formatted(.percent.precision(.fractionLength(2)))
            }
            dataRow(
                "估值百分位", valuation?.formatted(.percent.precision(.fractionLength(2))),
                day: metrics?.day, requestFailed: detail?.metrics.requestFailed
            )
        }
    }

    private var boardsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("板块恐贪交易策略")
            if let boards = detail?.boards.value, !boards.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow {
                        Text("板块")
                        Text("恐贪分").gridColumnAlignment(.trailing)
                        Text("策略收益率").gridColumnAlignment(.trailing)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach(boards) { board in
                        Divider()
                        GridRow {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(board.name).font(.subheadline.weight(.medium))
                                if let strategy = board.strategyName {
                                    Text(strategy).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Text(Int(board.score.rounded()).formatted())
                            Text((board.strategyReturn / 100).formatted(.percent.precision(.fractionLength(2))))
                        }
                        .monospacedDigit()
                        .font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                unavailable(missingLabel(detail?.boards.requestFailed))
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func observationRow<Value>(
        _ title: String, _ source: AShareSentimentSource<AShareSentimentObservation<Value>>?,
        format: (Value) -> String
    ) -> some View {
        dataRow(title, source?.value.map { format($0.value) }, day: source?.value?.day, requestFailed: source?.requestFailed)
    }

    private func dataRow(_ title: String, _ value: String?, day: Int? = nil, requestFailed: Bool?) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(.subheadline)
                Spacer()
                if let value {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(value)
                            .font(.subheadline.weight(.medium).monospacedDigit())
                            .multilineTextAlignment(.trailing)
                        if let day {
                            unavailable(AShareSentimentService.dateLabel(for: day))
                        }
                    }
                } else {
                    unavailable(missingLabel(requestFailed))
                }
            }
            .padding(.vertical, 9)
        }
    }

    private func yuanInHundredMillions(_ amount: Double) -> String {
        "\((amount / 100_000_000).formatted(.number.precision(.fractionLength(2)))) 亿元"
    }

    private func missingLabel(_ requestFailed: Bool?) -> String {
        guard let requestFailed else { return "加载中" }
        return requestFailed ? "获取失败" : "来源暂缺"
    }

    private func unavailable(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

private struct AShareSentimentChart: View {
    let sentiment: [AShareSentimentPoint]
    let index: [AShareSentimentObservation<Double>]

    private let sentimentLabel = "恐贪情绪"
    private let indexLabel = "东方财富全 A"

    private var indexScale: ClosedRange<Double>? {
        guard let low = index.map(\.value).min(), let high = index.map(\.value).max() else { return nil }
        let padding = max((high - low) * 0.08, 1)
        return (low - padding)...(high + padding)
    }

    var body: some View {
        let scale = indexScale
        Chart {
            ForEach(sentiment, id: \.day) { point in
                if let date = AShareSentimentService.date(for: point.day) {
                    LineMark(x: .value("日期", date), y: .value("恐贪分", point.score))
                        .foregroundStyle(by: .value("指标", sentimentLabel))
                }
            }
            if let scale {
                let span = scale.upperBound - scale.lowerBound
                ForEach(index, id: \.day) { point in
                    if let date = AShareSentimentService.date(for: point.day) {
                        LineMark(
                            x: .value("日期", date),
                            y: .value("全 A 指数轴", (point.value - scale.lowerBound) / span * 100)
                        )
                        .foregroundStyle(by: .value("指标", indexLabel))
                        .accessibilityLabel(date.formatted(date: .abbreviated, time: .omitted))
                        .accessibilityValue("东方财富全 A \(point.value.formatted())")
                    }
                }
            }
        }
        .chartYScale(domain: 0.0...100.0)
        .chartForegroundStyleScale([sentimentLabel: Color.orange, indexLabel: InvestmentDesign.accent])
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0.0, 25.0, 50.0, 75.0, 100.0]) {
                AxisGridLine()
                AxisValueLabel()
            }
            if let scale {
                AxisMarks(position: .trailing, values: [0.0, 50.0, 100.0]) { value in
                    if let normalized = value.as(Double.self) {
                        let level = scale.lowerBound + normalized / 100 * (scale.upperBound - scale.lowerBound)
                        AxisValueLabel {
                            Text(level.formatted(.number.precision(.fractionLength(0))))
                        }
                    }
                }
            }
        }
        .frame(height: 220)
        .accessibilityLabel("A 股恐贪情绪与东方财富全 A 指数走势")
    }
}
