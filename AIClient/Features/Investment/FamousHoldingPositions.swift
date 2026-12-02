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

    func includes(_ group: HoldingPositionGroup) -> Bool {
        if self == .current { return !group.isExited }
        return group.action == action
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
