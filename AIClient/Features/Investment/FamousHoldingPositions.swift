import SwiftUI

enum HoldingPositionFilter: CaseIterable, Identifiable {
    case current, new, increased, decreased, exited, unchanged

    var id: Self { self }

    var action: FamousHoldingAction? {
        switch self {
        case .current: nil
        case .new: .new
        case .increased: .increased
        case .decreased: .decreased
        case .exited: .exited
        case .unchanged: .unchanged
        }
    }

    var title: String { action?.title ?? "当前持仓" }
}

struct HoldingsPortfolioReport: Identifiable {
    let loadID = UUID()
    let manager: FamousHoldingsManager
    let preview: [FamousHoldingPositionSummary]
    let majorChanges: [HoldingPositionGroup]
    let allocation: [(type: HoldingDisclosureType, weight: Double)]
    private let current: [HoldingPositionGroup]
    private let byAction: [FamousHoldingAction: [HoldingPositionGroup]]

    var id: String { manager.key }

    init(_ manager: FamousHoldingsManager) {
        self.manager = manager
        guard manager.hasCompletePositions else {
            preview = FamousHoldingPositionSummary.preview(manager.topPositions ?? [])
            current = []
            byAction = [:]
            majorChanges = []
            allocation = []
            return
        }

        preview = []
        let groups = HoldingPositionGroup.groups(in: manager)
        var current: [HoldingPositionGroup] = []
        var byAction: [FamousHoldingAction: [HoldingPositionGroup]] = [:]
        for group in groups {
            if !group.isExited { current.append(group) }
            if let action = group.action { byAction[action, default: []].append(group) }
        }
        self.current = current
        self.byAction = byAction
        majorChanges = manager.canCompare ? Array(groups.filter { $0.weightChangePct != 0 }.sorted {
            let left = abs($0.weightChangePct)
            let right = abs($1.weightChangePct)
            return left == right ? $0.id < $1.id : left > right
        }.prefix(3)) : []

        let amounts = (manager.positions ?? []).reduce(into: [HoldingDisclosureType: Double]()) { values, position in
            values[HoldingDisclosureType(position: position), default: 0] += position.valueUsd
        }
        allocation = manager.totalValueUsd > 0 ? HoldingDisclosureType.allCases.compactMap { type in
            amounts[type].map { (type, $0 / manager.totalValueUsd * 100) }
        } : []
    }

    func positions(for filter: HoldingPositionFilter) -> [HoldingPositionGroup] {
        guard let action = filter.action else { return current }
        return byAction[action] ?? []
    }
}

struct HoldingPositionNotes: View {
    let group: HoldingPositionGroup
    let showsDetails: Bool
    let showsChanges: Bool

    var body: some View {
        let type = group.positions.count == 1 ? group.positions.first.map(HoldingDisclosureType.init(position:)) : nil
        let disclosureType = type == .shares ? nil : type
        if showsDetails || showsChanges || disclosureType != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let disclosureType {
                    Text(disclosureType.rawValue).foregroundStyle(HoldingsPalette.blue)
                }
                if showsDetails {
                    ForEach(group.positions) { position in
                        disclosureDetails(position)
                    }
                }
                if showsChanges {
                    let weightChange = Text("权重 \(holdingPercentagePoints(group.weightChangePct))")
                        .foregroundStyle(weightChangeColor(group.weightChangePct))
                    if let action = group.action {
                        Text(action.title + " · ").foregroundStyle(actionColor(action)) + weightChange
                    } else {
                        weightChange
                    }
                }
            }
            .font(.caption2)
            .padding(.bottom, 7)
        }
    }

    @ViewBuilder
    private func disclosureDetails(_ position: FamousHoldingChange) -> some View {
        let isGrouped = group.positions.count > 1
        let value = group.isExited ? position.previousValueUsd : position.valueUsd
        let identifiers = [
            isGrouped ? position.displaySymbol : nil,
            position.titleOfClass,
            position.cusip,
            isGrouped ? holdingUSD(value) : nil
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: " · ")
        if !identifiers.isEmpty {
            Text(identifiers).monospaced().foregroundStyle(.secondary)
        }
    }
}

struct HoldingPositionIdentity: View {
    let group: HoldingPositionGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(group.summary.name)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)

            let security = group.positions.count == 1 ? group.positions.first : nil
            let identifiers = [group.summary.symbol, security?.titleOfClass]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            if !identifiers.isEmpty {
                Text(identifiers)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            if let security, case let type = HoldingDisclosureType(position: security), type != .shares {
                Text(type.rawValue)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(HoldingsPalette.blue)
            }
        }
    }
}
