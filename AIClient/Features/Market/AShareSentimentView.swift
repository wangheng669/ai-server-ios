import Charts
import SwiftUI

struct AShareSentimentView: View {
    let summary: AShareSentimentSummary?
    let summaryUnavailable: Bool

    @State private var detail: AShareSentimentDetail?
    @State private var showsFullHistory = false

    private var marketDay: Int { summary?.reading.day ?? AShareSentimentService.today }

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
        .task(id: marketDay) {
            detail = nil
            let next = await AShareSentimentService().detail(for: marketDay)
            guard !Task.isCancelled else { return }
            detail = next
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
                unavailable(summaryUnavailable ? "暂无数据" : "加载中")
            }
        }
    }

    private var historySection: some View {
        var points = (detail?.sentiment ?? []).sorted { $0.day < $1.day }
        if let reading = summary?.reading {
            points.append(AShareSentimentPoint(day: reading.day, score: reading.score))
        }
        let visiblePoints = showsFullHistory ? points : Array(points.suffix(30))
        let firstDay = visiblePoints.first?.day
        let matchingIndex = (detail?.index ?? []).filter { quote in
            (firstDay.map { quote.day >= $0 } ?? true) && quote.day <= marketDay && quote.value > 0
        }
        let index = showsFullHistory ? matchingIndex : Array(matchingIndex.suffix(30))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("历史走势")
                Spacer()
                if points.count > 30 || (points.count < 2 && (detail?.index.count ?? 0) > 30) {
                    Button(showsFullHistory ? "近 30 日" : "近一年") { showsFullHistory.toggle() }
                        .font(.caption.weight(.semibold))
                        .tint(InvestmentDesign.accent)
                        .frame(minHeight: 44)
                }
            }
            if visiblePoints.count > 1 || index.count > 1 {
                AShareSentimentChart(sentiment: visiblePoints, index: index)
                if visiblePoints.count < 2 || index.count < 2 {
                    unavailable(visiblePoints.count < 2 ? "恐贪历史暂无数据" : "东方财富全 A 走势暂无数据")
                }
            } else {
                unavailable(detail == nil ? "加载中" : "暂无历史数据")
            }
        }
    }

    private var evidenceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("核心依据")
                .padding(.bottom, 6)
            dataRow("东方财富仓位建议", summary?.reading.position.formatted(.percent.precision(.fractionLength(2))))
            dataRow(detail?.isPredictedTurnover == false ? "成交额" : "预测成交额", detail?.turnover.map {
                "\(($0 / 100_000_000).formatted(.number.precision(.fractionLength(2)))) 亿元"
            })
            dataRow("上一交易日创新高", detail?.newHighCount.map { "\($0) 家" })
            dataRow("上一交易日融资净买入", detail?.marginNetBuy.map {
                "\(($0 / 100_000_000).formatted(.number.precision(.fractionLength(2)))) 亿元"
            })
            dataRow("市场波动率", detail?.volatility?.formatted(.number.precision(.fractionLength(2))))
            dataRow("30 年国债主连涨跌幅", detail?.bondChange.map {
                ($0.value / 100).formatted(.percent.precision(.fractionLength(2)))
            })
            dataRow("估值百分位", detail?.valuationPercentile?.formatted(.percent.precision(.fractionLength(2))))
        }
    }

    private var boardsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("板块恐贪交易策略")
            if let boards = detail?.boards, !boards.isEmpty {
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
                unavailable(detail == nil ? "加载中" : "暂无数据")
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func dataRow(_ title: String, _ value: String?) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(.subheadline)
                Spacer()
                if let value {
                    Text(value)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .multilineTextAlignment(.trailing)
                } else {
                    unavailable(detail == nil ? "加载中" : "暂无数据")
                }
            }
            .padding(.vertical, 9)
        }
    }

    private func unavailable(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

private struct AShareSentimentChart: View {
    let sentiment: [AShareSentimentPoint]
    let index: [AShareSentimentQuote]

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
