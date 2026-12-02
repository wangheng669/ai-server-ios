import SwiftUI

/// Immutable report captured at delivery time, not a live dashboard.
struct NativeNotificationReport: Decodable {
    let version: Int
    let kind: String
    let title: String
    fileprivate let content: Content

    fileprivate enum Content {
        case marketSentiment([Section]?)
        case standard(StandardNotificationReport)
    }

    enum CodingKeys: String, CodingKey {
        case version, kind, title, subtitle, sections
        case generatedAt = "generated_at"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        kind = try values.decode(String.self, forKey: .kind)
        title = try values.decode(String.self, forKey: .title)
        let subtitle = try values.decodeIfPresent(String.self, forKey: .subtitle)
        let generatedAt = try values.decodeIfPresent(String.self, forKey: .generatedAt)
        let sections = try values.decodeIfPresent([Section].self, forKey: .sections)
        if kind == "market-sentiment" {
            content = .marketSentiment(sections)
        } else {
            content = .standard(StandardNotificationReport(
                kind: kind, subtitle: subtitle, generatedAt: generatedAt, sections: sections ?? []
            ))
        }
    }

    struct Section: Decodable {
        let id: String
        let title: String?
        let text: String?
        let metrics: [Metric]?
        let rows: [Row]?
    }
    struct Metric: Decodable {
        let label: String
        let value: String
        let unit: String?
        let tone: String?
    }
    struct Row: Decodable {
        let id: String
        let title: String
        let subtitle: String?
        let value: String?
        let detail: String?
        let url: String?
        let imageURL: String?
        enum CodingKeys: String, CodingKey {
            case id, title, subtitle, value, detail, url
            case imageURL = "image_url"
        }
    }
}

private struct StandardNotificationReport {
    struct Field {
        let original: String
        private let localized: String?
        var display: String { localized ?? original }

        init(_ text: String) {
            original = text
            let formatted = displayTimestamps(text)
            localized = formatted == text ? nil : formatted
        }

        func matches(_ query: String) -> Bool {
            original.localizedCaseInsensitiveContains(query) || localized?.localizedCaseInsensitiveContains(query) == true
        }
    }

    struct Row: Identifiable {
        let id: Int
        let title: Field
        let subtitle: Field?
        let value: Field?
        let detail: Field?
        let url: URL?
        let imageURL: URL?

        func matches(_ query: String) -> Bool {
            title.matches(query) || subtitle?.matches(query) == true ||
                value?.matches(query) == true || detail?.matches(query) == true
        }
    }

    struct Metric: Identifiable {
        let id: Int
        let label: String
        let amount: String
        let tone: String?
    }

    struct Section: Identifiable {
        let id: Int
        let title: String?
        var text: Field?
        var metrics: [Metric]
        var rows: [Row]
    }

    let id = UUID()
    let subtitle: String?
    let generatedAt: String?
    let sections: [Section]
    let showsSearch: Bool

    init(kind: String, subtitle: String?, generatedAt: String?, sections source: [NativeNotificationReport.Section]) {
        self.subtitle = nonempty(subtitle).map(displayTimestamps)
        self.generatedAt = nonempty(generatedAt).map(displayTimestamps)
        var searchableCount = 0
        sections = source.enumerated().map { index, section in
            let metrics = (section.metrics ?? []).enumerated().map { offset, metric in
                let amount = metric.value + (nonempty(metric.unit).map { " " + $0 } ?? "")
                return Metric(id: offset, label: metric.label, amount: amount, tone: metric.tone)
            }
            let sourceRows = section.rows ?? []
            var seen = Set<[String?]>()
            let rows = sourceRows.enumerated().compactMap { offset, row -> Row? in
                guard seen.insert([row.title, row.subtitle, row.value, row.detail, row.url, row.imageURL]).inserted else { return nil }
                return Row(
                    id: offset, title: Field(row.title),
                    subtitle: row.subtitle == row.title ? nil : nonempty(row.subtitle).map(Field.init),
                    value: nonempty(row.value).map(Field.init), detail: rowDetail(row, kind: kind).map(Field.init),
                    url: webURL(row.url), imageURL: webURL(row.imageURL)
                )
            }
            let title = nonempty(section.title)
            let text = nonempty(section.text).map(Field.init)
            searchableCount += sourceRows.count + metrics.count + (title != nil || text != nil ? 1 : 0)
            return Section(id: index, title: title, text: text, metrics: metrics, rows: rows)
        }
        showsSearch = searchableCount > 8
    }

    @concurrent
    func matching(_ query: String) async throws -> [Section] {
        var result: [Section] = []
        for var section in sections {
            try Task.checkCancellation()
            if section.title?.localizedCaseInsensitiveContains(query) == true || section.text?.matches(query) == true {
                result.append(section)
                continue
            }
            section.text = nil
            section.metrics = try section.metrics.filter {
                try Task.checkCancellation()
                return $0.label.localizedCaseInsensitiveContains(query) || $0.amount.localizedCaseInsensitiveContains(query)
            }
            section.rows = try section.rows.filter {
                try Task.checkCancellation()
                return $0.matches(query)
            }
            if !section.metrics.isEmpty || !section.rows.isEmpty { result.append(section) }
        }
        return result
    }
}

struct NativeReportNotificationView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let report: NativeNotificationReport
    let links: [PushNotificationDetails.Link]
    @State private var browser: InAppBrowserDestination?
    @State private var query = ""
    @State private var matches: (search: Search, sections: [StandardNotificationReport.Section])?

    private struct Search: Equatable {
        let reportID: UUID
        let query: String
    }

    private var style: ReportStyle { ReportStyle(kind: report.kind) }

    var body: some View {
        switch report.content {
        case let .standard(standard):
            standardReport(standard)
        case let .marketSentiment(sections):
            MarketSentimentNotificationView(title: report.title, sections: sections, links: links)
        }
    }

    private func standardReport(_ standard: StandardNotificationReport) -> some View {
        let search = Search(reportID: standard.id, query: query.trimmingCharacters(in: .whitespacesAndNewlines))
        let ready = search.query.isEmpty || matches?.search == search
        let sections = search.query.isEmpty ? standard.sections : (ready ? matches?.sections ?? [] : [])
        return VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    introduction(standard)
                    if standard.showsSearch { searchField }
                    if !ready { ProgressView("正在搜索报告") }
                    ForEach(sections) { section in
                        sectionCard(section)
                    }
                    if ready, sections.isEmpty, !search.query.isEmpty {
                        ContentUnavailableView.search(text: search.query)
                    }
                    if !links.isEmpty { sourceLinks }
                }
                .padding(.horizontal, 20).padding(.vertical, 24)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.bottom, 60, for: .scrollContent)
        }
        .background(HoldingsPalette.canvas.ignoresSafeArea())
        .floatingSheetClose("关闭报告", action: dismiss.callAsFunction)
        .inAppBrowserCover(item: $browser)
        .accessibilityIdentifier("native-report-\(report.kind)")
        .task(id: search) {
            guard !Task.isCancelled else { return }
            if search.query.isEmpty {
                if matches != nil { matches = nil }
                return
            }
            guard matches?.search != search, let sections = try? await standard.matching(search.query),
                  !Task.isCancelled else { return }
            matches = (search, sections)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: style.symbol).foregroundStyle(style.color)
            Text(style.label).font(.headline)
            Spacer()
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .background(HoldingsPalette.card)
    }

    private func introduction(_ standard: StandardNotificationReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(report.title).font(.system(.title, design: .rounded).bold())
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if let subtitle = standard.subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let date = standard.generatedAt {
                Label(date, systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索报告内容", text: $query).textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                    .foregroundStyle(.secondary).accessibilityLabel("清除搜索")
            }
        }.padding(.horizontal, 12).frame(minHeight: 44)
            .background(HoldingsPalette.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func sectionCard(_ section: StandardNotificationReport.Section) -> some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if let title = section.title {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            if let text = section.text {
                Text(text.display).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if !section.metrics.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 240 : 130), alignment: .leading)], alignment: .leading, spacing: 14) {
                    ForEach(section.metrics) { metric in metricCell(metric) }
                }
            }
            ForEach(section.rows) { row in
                VStack(alignment: .leading, spacing: 16) {
                    if row.id != section.rows.first?.id { Divider() }
                    reportRow(row)
                }
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(HoldingsPalette.card, in: RoundedRectangle(cornerRadius: 20))
    }

    private func metricCell(_ metric: StandardNotificationReport.Metric) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(metric.label).font(.caption).foregroundStyle(.secondary)
            Text(metric.amount)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(toneColor(metric.tone)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    private func reportRow(_ row: StandardNotificationReport.Row) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                if let url = row.imageURL {
                    AsyncImage(url: url) { image in image.resizable().scaledToFill() }
                        placeholder: { Color.secondary.opacity(0.08) }
                        .frame(width: 48, height: 64).clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.title.display).font(.body.weight(.semibold)).textSelection(.enabled)
                    if let subtitle = row.subtitle {
                        Text(subtitle.display).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let value = row.value {
                        Text(value.display).font(.system(.headline, design: .rounded)).foregroundStyle(style.color).monospacedDigit().textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let detail = row.detail {
                Text(detail.display).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url = row.url {
                Button { browser = InAppBrowserDestination(url: url) } label: {
                    Label("查看来源", systemImage: "arrow.up.right").font(.subheadline.weight(.medium))
                        .padding(.vertical, 6)
                }.tint(style.color).accessibilityLabel("查看来源：\(row.title.display)")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sourceLinks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("相关链接").font(.headline)
            ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                if webURL(link.url.absoluteString) != nil {
                    Button { browser = InAppBrowserDestination(url: link.url) } label: {
                        HStack { Text(link.label); Spacer(); Image(systemName: "arrow.up.right") }
                    }.padding(.vertical, 6).tint(style.color)
                }
            }
        }.padding(18).background(HoldingsPalette.card, in: RoundedRectangle(cornerRadius: 20))
    }

    private func toneColor(_ tone: String?) -> Color {
        switch tone {
        case "positive": return HoldingsPalette.green
        case "negative": return HoldingsPalette.red
        case "warning": return HoldingsPalette.orange
        default: return style.color
        }
    }
}

private func rowDetail(_ row: NativeNotificationReport.Row, kind: String) -> String? {
    guard let detail = nonempty(row.detail) else { return nil }
    guard kind == "arxiv" else { return detail }

    var seen = Set([row.title, row.subtitle].compactMap { nonempty($0) }.map(canonicalLine))
    let paragraphs = detail.components(separatedBy: "\n\n").filter { paragraph in
        var lines = paragraph.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let first = lines.first, ["摘要", "原文"].contains(first) { lines.removeFirst() }
        let value = canonicalLine(lines.joined(separator: " "))
        return !value.isEmpty && seen.insert(value).inserted
    }
    return nonempty(paragraphs.joined(separator: "\n\n"))
}

private func canonicalLine(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
}

private let timestampPattern = try! NSRegularExpression(
    pattern: #"\b\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})"#
)

private func displayTimestamps(_ text: String) -> String {
    guard text.contains("T") else { return text }
    let matches = timestampPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
    var formatted = text
    for match in matches.reversed() {
        guard let range = Range(match.range, in: formatted) else { continue }
        let value = String(formatted[range])
        let parser = Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains("."))
        guard let date = try? parser.parse(value) else { continue }
        let label = date.formatted(
            .dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute().locale(Locale(identifier: "zh_CN"))
        )
        formatted.replaceSubrange(range, with: label)
    }
    return formatted
}

private func nonempty(_ value: String?) -> String? {
    guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return value
}
private func webURL(_ value: String?) -> URL? {
    guard let value, let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
    return url
}

private struct ReportStyle {
    let label: String
    let symbol: String
    let color: Color
    init(kind: String) {
        switch kind {
        case "memory-price": (label, symbol, color) = ("存储价格", "memorychip", HoldingsPalette.blue)
        case "ashare": (label, symbol, color) = ("A 股市场", "chart.line.uptrend.xyaxis", HoldingsPalette.blue)
        case "arxiv": (label, symbol, color) = ("论文日报", "doc.text.magnifyingglass", HoldingsPalette.purple)
        case "reading": (label, symbol, color) = ("每日读书", "book", HoldingsPalette.teal)
        case "ai-usage", "translation-cost": (label, symbol, color) = ("模型费用", "chart.bar.doc.horizontal", HoldingsPalette.orange)
        case "observability", "flash-health": (label, symbol, color) = ("运行提醒", "exclamationmark.shield", HoldingsPalette.orange)
        case "flash": (label, symbol, color) = ("快讯", "bolt", HoldingsPalette.blue)
        default: (label, symbol, color) = ("焦点报告", "doc.text", HoldingsPalette.blue)
        }
    }
}
