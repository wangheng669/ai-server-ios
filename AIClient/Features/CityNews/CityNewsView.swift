import SwiftUI

enum CityRegionLevel: String, Decodable, Hashable {
    case country, province, city, district

    var title: String {
        switch self {
        case .country: "全国"
        case .province: "省级"
        case .city: "地市级"
        case .district: "区县级"
        }
    }
}

struct CityRegion: Decodable, Identifiable, Hashable {
    var id: String { String(adcode) }
    let adcode: Int
    let name: String
    let level: CityRegionLevel
    let children: [CityRegion]

    var childTitle: String {
        if children.first?.level == .district { return "下辖区县" }
        switch level {
        case .country: return "选择省份"
        case .province: return "下辖地区"
        case .city, .district: return "区域地图"
        }
    }

    func path(to adcode: Int) -> [CityRegion]? {
        if self.adcode == adcode { return [] }
        for child in children {
            if let path = child.path(to: adcode) { return [child] + path }
        }
        return nil
    }
}

struct CityRegionJourney: Equatable {
    let root: CityRegion
    private(set) var path: [CityRegion]

    init(root: CityRegion, startingAdcode: Int) {
        self.root = root
        self.path = root.path(to: startingAdcode) ?? []
    }

    var current: CityRegion { path.last ?? root }
    var parent: CityRegion? {
        guard !path.isEmpty else { return nil }
        return path.dropLast().last ?? root
    }
    var mapScope: CityRegion {
        let current = current
        if current.children.isEmpty {
            return parent ?? current
        }
        return current
    }
    var mapRegions: [CityRegion] { mapScope.children }
    var selectedMapRegionID: String? { current.id == mapScope.id ? nil : current.id }

    @discardableResult
    mutating func enter(_ region: CityRegion) -> Bool {
        guard let child = current.children.first(where: { $0.id == region.id }) else { return false }
        path.append(child)
        return true
    }

    @discardableResult
    mutating func selectPeer(_ region: CityRegion) -> Bool {
        guard region.id != current.id,
              let peer = parent?.children.first(where: { $0.id == region.id })
        else { return false }
        path[path.count - 1] = peer
        return true
    }

    @discardableResult
    mutating func goBack() -> Bool {
        path.popLast() != nil
    }
}

private enum CityDashboardTab: String, CaseIterable, Identifiable {
    case map = "地图", data = "数据", industry = "产业", transport = "交通", culture = "文旅"
    var id: String { rawValue }
    var showsMap: Bool { self == .map }

    var symbol: String {
        switch self {
        case .map: "map"
        case .data: "chart.bar.xaxis"
        case .industry: "building.2"
        case .transport: "tram"
        case .culture: "building.columns"
        }
    }

    func showsSection(_ section: CityObservationStatistics.Section) -> Bool {
        let keywords: [String]
        switch self {
        case .map: return false
        case .data: return true
        case .industry: keywords = ["农业", "工业", "产业", "建筑业", "服务业", "投资"]
        case .transport: keywords = ["交通", "运输", "邮电"]
        case .culture: keywords = ["文化", "旅游", "文旅", "体育"]
        }
        let title = section.title.filter { !$0.isWhitespace }
        return keywords.contains(where: title.contains)
    }

    func includes(_ metric: CityObservationStatistics.Metric) -> Bool {
        switch self {
        case .map: false
        case .data: true
        case .industry: ["industry", "agriculture", "investment"].contains(metric.group)
        case .transport: metric.group == "transport"
        case .culture: metric.group == "culture"
        }
    }
}

private enum CityContentLoad<Value> {
    case loading
    case loaded(Value)
    case failed
}

@MainActor
@Observable
private final class CityRegionContent<Value> {
    private var recent: [(adcode: Int, value: Value)] = []
    private var failedAdcode: Int?

    func state(for adcode: Int) -> CityContentLoad<Value> {
        if let item = recent.first(where: { $0.adcode == adcode }) { return .loaded(item.value) }
        return failedAdcode == adcode ? .failed : .loading
    }

    func load(_ adcode: Int, using fetch: (Int) async throws -> Value) async {
        guard !Task.isCancelled else { return }
        if let index = recent.firstIndex(where: { $0.adcode == adcode }) {
            if index > 0 {
                let item = recent.remove(at: index)
                recent.insert(item, at: 0)
            }
            return
        }

        failedAdcode = nil
        do {
            let value = try await fetch(adcode)
            try Task.checkCancellation()
            recent.insert((adcode, value), at: 0)
            if recent.count > 4 { recent.removeLast() }
        } catch {
            if !Task.isCancelled { failedAdcode = adcode }
        }
    }
}

private enum CityMapNavigationDirection {
    case forward
    case backward
    case lateral
}

struct CityNewsView: View {
    @Environment(\.dismissAppModal) private var dismissModal
    @State private var catalog: CityContentLoad<CityRegion> = .loading
    @State private var catalogRetry = 0

    var body: some View {
        Group {
            switch catalog {
            case .loading:
                ProgressView("正在载入城市目录")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed:
                CityLoadFailure(title: "城市目录载入失败") { catalogRetry += 1 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .loaded(root):
                CityObservationView(root: root)
            }
        }
        .floatingSheetClose("关闭城市观察") { dismissModal?() }
        .accessibilityAction(.escape) { dismissModal?() }
        .knowledgeWebLinks()
        .task(id: catalogRetry) {
            catalog = .loading
            do {
                let root = try await CityObservationService().catalog()
                try Task.checkCancellation()
                catalog = .loaded(root)
            } catch {
                if !Task.isCancelled { catalog = .failed }
            }
        }
    }
}

private struct CityObservationView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var journey: CityRegionJourney
    @State private var selectedID: String?
    @State private var selectedTab: CityDashboardTab = .map
    @State private var showsList = false
    @State private var fullScreenMap: MapDestination?
    @State private var mapNavigationDirection: CityMapNavigationDirection = .forward
    @State private var retry = 0
    @State private var boundaries = CityRegionContent<[CityMapFeature]>()
    @State private var statistics = CityRegionContent<CityObservationStatistics>()
    private let service = CityObservationService()

    init(root: CityRegion) {
        var startingAdcode = 440000
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--city-district-preview") {
            startingAdcode = 440305
        } else if arguments.contains("--city-city-preview") {
            startingAdcode = 440300
        }
        #endif
        let journey = CityRegionJourney(root: root, startingAdcode: startingAdcode)
        _journey = State(initialValue: journey)
        _selectedID = State(initialValue: Self.defaultSelection(for: journey))
    }

    var body: some View {
        let region = journey.current
        let scope = journey.mapScope
        let selected = selectedRegion(in: scope.children)
        let request: RegionRequest = selectedTab.showsMap
            ? .boundaries(scope.adcode, retry: retry)
            : .statistics(region.adcode, retry: retry)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                KnowledgePageHeading(title: "城市观察", icon: "map", tint: CityDesign.accent)
                header(region)
                observationPicker
                if selectedTab.showsMap {
                    mapSection(scope: scope, selected: selected)
                } else {
                    CityStatisticsView(tab: selectedTab, state: statistics.state(for: region.adcode)) { retry += 1 }
                        .id(region.adcode)
                }
            }
            .frame(maxWidth: 650)
            .padding(.horizontal, 20)
            .padding(.top, 19)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(KnowledgePagePalette.canvas.ignoresSafeArea())
        .tint(CityDesign.accent)
        .sensoryFeedback(.selection, trigger: selectedID)
        .sensoryFeedback(.impact(weight: .light), trigger: journey.current.id)
        .accessibilityIdentifier("city-region-screen")
        .task(id: request) {
            switch request {
            case let .boundaries(adcode, _):
                await boundaries.load(adcode, using: service.boundaries(for:))
            case let .statistics(adcode, _):
                await statistics.load(adcode, using: service.statistics(for:))
            }
        }
        .appSheet(isPresented: $showsList) {
            CityRegionList(
                scope: scope,
                selection: selectedID,
                onSelect: { region in
                    navigate(to: region)
                    showsList = false
                },
                onClose: { showsList = false }
            )
            .readingSheetPresentation()
        }
        .appFullScreenCover(item: $fullScreenMap) { map in
            CityFullScreenMap(
                scope: map.scope, features: map.features, selection: $selectedID,
                onClose: { fullScreenMap = nil }
            )
        }
    }

    private struct MapDestination: Identifiable {
        let scope: CityRegion
        let features: [CityMapFeature]
        var id: Int { scope.adcode }
    }

    private enum RegionRequest: Equatable {
        case boundaries(Int, retry: Int)
        case statistics(Int, retry: Int)
    }

    private var observationPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(CityDashboardTab.allCases) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        Label(tab.rawValue, systemImage: tab.symbol)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .foregroundStyle(selectedTab == tab ? .white : CityDesign.accent)
                            .background(selectedTab == tab ? CityDesign.marker : CityDesign.accent.opacity(0.08), in: Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
        .accessibilityLabel("城市资料栏目")
    }

    private static func defaultSelection(for journey: CityRegionJourney) -> String? {
        if journey.current.adcode == 440000,
           let shenzhen = journey.current.children.first(where: { $0.adcode == 440300 }) {
            return shenzhen.id
        }
        return journey.selectedMapRegionID ?? journey.current.children.first?.id
    }

    private func selectedRegion(in regions: [CityRegion]) -> CityRegion? {
        if let selectedID, let region = regions.first(where: { $0.id == selectedID }) { return region }
        if let current = regions.first(where: { $0.id == journey.current.id }) { return current }
        return regions.first
    }

    private var mapAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.48, bounce: 0.12)
    }

    private var mapTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        switch mapNavigationDirection {
        case .forward:
            return .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.76)),
                removal: .opacity.combined(with: .scale(scale: 1.16))
            )
        case .backward:
            return .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 1.12)),
                removal: .opacity.combined(with: .scale(scale: 0.80))
            )
        case .lateral:
            return .opacity
        }
    }

    private func select(_ region: CityRegion) {
        if selectedID == region.id,
           journey.current.children.contains(where: { $0.id == region.id }) {
            navigate(to: region)
            return
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.22)) {
            selectedID = region.id
        }
    }

    private func navigate(to region: CityRegion) {
        let isChild = journey.current.children.contains(where: { $0.id == region.id })
        mapNavigationDirection = isChild ? .forward : .lateral
        withAnimation(mapAnimation) {
            let didNavigate = isChild ? journey.enter(region) : journey.selectPeer(region)
            guard didNavigate else { return }
            selectedID = Self.defaultSelection(for: journey)
        }
    }

    private func navigateBack() {
        let leaving = journey.current
        mapNavigationDirection = .backward
        withAnimation(mapAnimation) {
            guard journey.goBack() else { return }
            selectedID = journey.mapRegions.first(where: { $0.id == leaving.id })?.id
                ?? Self.defaultSelection(for: journey)
        }
    }

    private func header(_ region: CityRegion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let parent = journey.parent {
                Button {
                    navigateBack()
                } label: {
                    Label(parent.name, systemImage: "chevron.left")
                        .foregroundStyle(.white.opacity(0.86))
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CityPressStyle())
                .accessibilityLabel("返回\(parent.name)")
            }

            Text(region.name)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("city-current-title")

            Text(region.children.isEmpty
                 ? region.level.title
                 : "\(region.level.title) · \(region.children.count) 个下级地区")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.82))
        }
        .padding(.horizontal, 15)
        .padding(.top, journey.parent == nil ? 15 : 2)
        .padding(.bottom, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CityDesign.marker, in: .rect(cornerRadius: 16))
    }

    private func mapSection(scope: CityRegion, selected: CityRegion?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                KnowledgeSectionHeading(scope.childTitle)
                if !scope.children.isEmpty {
                    Button { showsList = true } label: {
                        Label("全部 \(scope.children.count) 个", systemImage: "list.bullet")
                            .font(.footnote.weight(.semibold))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CityPressStyle())
                    .accessibilityLabel("查看全部 \(scope.children.count) 个地区")
                }
            }

            VStack(spacing: 0) {
                ZStack(alignment: .bottomTrailing) {
                    CityDesign.mapBackground
                    mapContent(scope: scope, selected: selected)
                        .id(scope.id)
                        .transition(mapTransition)
                        .padding(10)
                }
                .frame(height: 300)
                .clipped()

                if let selected {
                    selectedCard(selected)
                        .id(selected.id)
                        .transition(.opacity)
                }
            }
            .knowledgeCard(cornerRadius: 18)
        }
    }

    @ViewBuilder
    private func mapContent(scope: CityRegion, selected: CityRegion?) -> some View {
        switch boundaries.state(for: scope.adcode) {
        case .loading:
            ProgressView("正在载入地区地图")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            CityLoadFailure(title: "地区地图载入失败") { retry += 1 }
        case let .loaded(features):
            ZStack(alignment: .bottomTrailing) {
                CityAdministrativeMap(
                    scope: scope,
                    features: features,
                    selectedRegionID: selected?.id,
                    drilldownRegionIDs: Set(journey.current.children.map(\.adcode)),
                    onSelect: select
                )
                if !features.isEmpty {
                    Button { fullScreenMap = MapDestination(scope: scope, features: features) } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(CityDesign.accent)
                            .frame(width: 44, height: 44)
                            .knowledgeCard(cornerRadius: 12)
                    }
                    .buttonStyle(CityPressStyle())
                    .accessibilityLabel("全屏地图")
                }
            }
        }
    }

    private func selectedCard(_ region: CityRegion) -> some View {
        HStack(spacing: 10) {
            Group {
                if region.adcode == 440300 {
                    Image("ShenzhenSkyline")
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.title3)
                        .foregroundStyle(CityDesign.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(CityDesign.accent.opacity(0.10))
                }
            }
            .frame(width: 42, height: 42)
            .clipShape(.rect(cornerRadius: 9))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(region.name)
                    .font(.headline)
                Text(region.id == journey.current.id ? "当前地区" : region.level.title)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if region.id != journey.current.id {
                Button { navigate(to: region) } label: {
                    Label(navigationLabel(for: region), systemImage: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(CityDesign.accent)
                        .padding(.horizontal, 9)
                        .frame(minHeight: 44)
                        .background(CityDesign.accent.opacity(0.10), in: .rect(cornerRadius: 10))
                }
                .buttonStyle(CityPressStyle())
                .accessibilityLabel("\(navigationLabel(for: region))\(region.name)")
            }
        }
        .padding(12)
    }

    private func navigationLabel(for region: CityRegion) -> String {
        switch region.level {
        case .country: return "进入全国"
        case .province: return "进入省份"
        case .city: return "进入城市"
        case .district: return "查看区县"
        }
    }


}

private struct CityLoadFailure: View {
    let title: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "wifi.exclamationmark")
        } actions: {
            Button("重试", action: retry)
        }
    }
}

private struct CityStatisticsView: View {
    let tab: CityDashboardTab
    let state: CityContentLoad<CityObservationStatistics>
    let retry: () -> Void
    @State private var expandedSections: Set<Int> = []

    var body: some View {
        switch state {
        case .loading:
            ProgressView("正在载入统计资料")
                .frame(maxWidth: .infinity, minHeight: 150)
        case .failed:
            CityLoadFailure(title: "统计资料载入失败", retry: retry)
        case let .loaded(statistics):
            content(statistics)
        }
    }

    @ViewBuilder
    private func content(_ statistics: CityObservationStatistics) -> some View {
        let metrics = statistics.metrics.filter(tab.includes)
        let sectionIndices = statistics.sections.indices.filter { tab.showsSection(statistics.sections[$0]) }
        if statistics.status == .notCovered {
            ContentUnavailableView("来源尚未收录该地区", systemImage: "chart.bar.xaxis")
        } else {
            VStack(alignment: .leading, spacing: 16) {
                if metrics.isEmpty {
                    if sectionIndices.isEmpty {
                        ContentUnavailableView("暂无\(tab.rawValue)资料", systemImage: "chart.bar.xaxis")
                    }
                } else {
                    KnowledgeSectionHeading(tab == .data ? "统计指标" : "\(tab.rawValue)指标", detail: "\(metrics.count) 项")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 153), spacing: 9)], alignment: .leading, spacing: 9) {
                        ForEach(metrics) { metric in
                            metricRow(metric)
                        }
                    }
                }

                if tab == .data {
                    ForEach(Array(statistics.notes.enumerated()), id: \.offset) { _, note in
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                if !sectionIndices.isEmpty {
                    KnowledgeSectionHeading("统计公报", detail: "\(sectionIndices.count) 节")
                    ForEach(sectionIndices, id: \.self) { index in
                        let section = statistics.sections[index]
                        DisclosureGroup(section.title, isExpanded: expansion(for: index)) {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(section.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                                    Text(paragraph).font(.subheadline).textSelection(.enabled)
                                }
                            }
                            .padding(.vertical, 10)
                        }
                        .padding(13)
                        .knowledgeCard(cornerRadius: 13)
                    }
                }

                if let source = statistics.source {
                    Link(destination: source.url) {
                        Label(source.title, systemImage: "arrow.up.right.square")
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func expansion(for index: Int) -> Binding<Bool> {
        Binding {
            expandedSections.contains(index)
        } set: { expanded in
            if expanded {
                expandedSections.insert(index)
            } else {
                expandedSections.remove(index)
            }
        }
    }

    private func metricRow(_ metric: CityObservationStatistics.Metric) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(metric.label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Text([metric.value, metric.unit].filter { !$0.isEmpty }.joined(separator: " "))
                .font(.headline.monospacedDigit())
                .foregroundStyle(CityDesign.accent)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { metricSource(metric) }.fixedSize()
                VStack(alignment: .leading, spacing: 3) { metricSource(metric) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .knowledgeCard(cornerRadius: 12)
    }

    @ViewBuilder
    private func metricSource(_ metric: CityObservationStatistics.Metric) -> some View {
        if metric.year > 0 {
            Text("\(metric.year.formatted(.number.grouping(.never))) 年")
        }
        if let source = metric.source {
            Link(source.publisher.isEmpty ? source.title : source.publisher, destination: source.url)
        }
    }

}

private enum CityDesign {
    static let accent = KnowledgePagePalette.atlas
    static let mapBackground = KnowledgePagePalette.adaptive(light: 0xE5EEE8, dark: 0x203730)
    static let mapFill = KnowledgePagePalette.adaptive(light: 0x4B8B78, dark: 0x60AE9B)
    static let outline = KnowledgePagePalette.adaptive(light: 0xF4F7ED, dark: 0x22372F)
    static let marker = Color(red: 0.10, green: 0.34, blue: 0.32)
}

private struct CityPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct CityRegionList: View {
    @State private var query = ""
    let scope: CityRegion
    let selection: String?
    let onSelect: (CityRegion) -> Void
    let onClose: () -> Void

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let regions = term.isEmpty ? scope.children : scope.children.filter { $0.name.localizedCaseInsensitiveContains(term) }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                KnowledgePageHeading(title: scope.childTitle, icon: "list.bullet.indent", tint: CityDesign.accent)
                Text("\(scope.name) · \(scope.children.count) 个地区")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(CityDesign.accent).accessibilityHidden(true)
                    TextField("按名称查找地区", text: $query)
                        .submitLabel(.search)
                    if !query.isEmpty {
                        Button("清除", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 46)
                .knowledgeCard(cornerRadius: 13)

                if regions.isEmpty {
                    ContentUnavailableView("没有找到地区", systemImage: "map")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(regions) { region in
                            regionRow(region)
                            if region.id != regions.last?.id { Divider().padding(.leading, 47) }
                        }
                    }
                    .knowledgeCard(cornerRadius: 15)
                    .accessibilityIdentifier("city-region-list-\(scope.childTitle)")
                }
            }
            .frame(maxWidth: 650)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 72)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(KnowledgePagePalette.canvas.ignoresSafeArea())
        .floatingSheetClose("关闭区域列表", action: onClose)
        .accessibilityAction(.escape) { onClose() }
    }

    private func regionRow(_ region: CityRegion) -> some View {
        Button { onSelect(region) } label: {
            HStack(spacing: 10) {
                Image(systemName: region.id == selection ? "mappin.circle.fill" : "mappin.circle")
                    .foregroundStyle(CityDesign.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(region.name).font(.subheadline.weight(.semibold))
                    if !region.children.isEmpty {
                        Text("\(region.children.count) 个下级地区")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: region.id == selection ? "checkmark" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(CityDesign.accent)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 51)
            .background(region.id == selection ? CityDesign.accent.opacity(0.07) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(region.id == selection ? .isSelected : [])
    }
}

private struct CityFullScreenMap: View {
    let scope: CityRegion
    let features: [CityMapFeature]
    @Binding var selection: String?
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(scope.name, systemImage: "map")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(scope.level.title)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .background(KnowledgePagePalette.surface)

            CityAdministrativeMap(scope: scope, features: features, selectedRegionID: selection) { selection = $0.id }
                .padding(12)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(scope.children.first(where: { $0.id == selection })?.name ?? "选择地区")
                        .font(.headline)
                    Text(scope.childTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                DetailSheetCloseButton(action: onClose, accessibilityLabel: "关闭全屏地图")
            }
            .padding(10)
            .knowledgeCard(cornerRadius: 15)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .background(CityDesign.mapBackground.ignoresSafeArea())
        .accessibilityAction(.escape) { onClose() }
    }
}

private struct CityAdministrativeMap: View {
    @ScaledMetric(relativeTo: .caption2) private var labelSize: CGFloat = 9
    let scope: CityRegion
    let features: [CityMapFeature]
    let selectedRegionID: String?
    var drilldownRegionIDs: Set<Int> = []
    let onSelect: (CityRegion) -> Void

    var body: some View {
        let regionByAdcode = Dictionary(uniqueKeysWithValues: scope.children.map { ($0.adcode, $0) })
        let selectedAdcode = scope.children.first { $0.id == selectedRegionID }?.adcode
        GeometryReader { geometry in
            if features.isEmpty {
                ContentUnavailableView("地图数据不可用", systemImage: "map")
            } else {
                let projection = CityMapProjection(features: features, size: geometry.size)
                ZStack {
                    Canvas { context, _ in
                        var projected = context
                        projected.concatenate(projection.transform)
                        for feature in features {
                            let path = feature.geometry.outline
                            let color = feature.id == selectedAdcode
                                ? CityDesign.mapFill.opacity(0.89)
                                : CityDesign.mapFill.opacity(regionByAdcode[feature.id] == nil ? 0.14 : 0.34)
                            projected.fill(path, with: .color(color), style: FillStyle(eoFill: true))
                            projected.stroke(path, with: .color(CityDesign.outline), lineWidth: 0.85 / projection.scale)
                        }
                    }
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded {
                            select(at: $0.location, projection: projection, features: features, regions: regionByAdcode)
                        })
                        .accessibilityHidden(true)
                    ForEach(features) { feature in
                        if let coordinate = feature.labelCoordinate, let region = regionByAdcode[feature.id] {
                            let selected = region.id == selectedRegionID
                            mapLabel(region, selected: selected)
                                .frame(minWidth: selected ? 68 : 36, minHeight: 30)
                                .position(projection.point(for: coordinate))
                                .accessibilityLabel(region.name)
                                .accessibilityHint(selectionHint(for: region, isSelected: selected))
                                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { onSelect(region) }
                        }
                    }
                }
            }
        }
    }

    private func select(
        at point: CGPoint, projection: CityMapProjection,
        features: [CityMapFeature], regions: [Int: CityRegion]
    ) {
        let mapPoint = point.applying(projection.transform.inverted())
        var nearestRegion: CityRegion?
        var nearestDistance: CGFloat = 30
        for feature in features.reversed() {
            guard let region = regions[feature.id] else { continue }
            if feature.geometry.bounds.contains(mapPoint),
               feature.geometry.outline.contains(mapPoint, eoFill: true) {
                onSelect(region)
                return
            }
            if let coordinate = feature.labelCoordinate {
                let label = projection.point(for: coordinate)
                let distance = hypot(label.x - point.x, label.y - point.y)
                if distance <= nearestDistance {
                    nearestRegion = region
                    nearestDistance = distance
                }
            }
        }
        if let nearestRegion { onSelect(nearestRegion) }
    }

    private func selectionHint(for region: CityRegion, isSelected: Bool) -> String {
        guard isSelected else { return "选择\(region.name)" }
        return drilldownRegionIDs.contains(region.adcode) ? "再次轻点进入\(region.name)" : ""
    }

    @ViewBuilder
    private func mapLabel(_ region: CityRegion, selected: Bool) -> some View {
        let name = region.name
        let shortName = region.level != .district && (name.hasSuffix("省") || name.hasSuffix("市"))
            ? String(name.dropLast()) : name
        if selected {
            Label(shortName, systemImage: "mappin.circle.fill")
                .font(.system(size: min(max(labelSize + 1, 10), 14), weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(CityDesign.marker, in: Capsule())
                .shadow(color: CityDesign.accent.opacity(0.25), radius: 6, y: 3)
                .allowsHitTesting(false)
        } else {
            HStack(spacing: 3) {
                Circle().fill(CityDesign.accent.opacity(0.76)).frame(width: 4, height: 4)
                Text(shortName).font(.system(size: min(max(labelSize, 8), 12), weight: .semibold)).foregroundStyle(Color.primary.opacity(0.78))
            }
            .padding(.horizontal, 3).padding(.vertical, 2)
            .background(CityDesign.mapBackground.opacity(0.68), in: Capsule())
            .allowsHitTesting(false)
        }
    }
}
