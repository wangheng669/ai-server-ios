import Foundation

struct FamousHoldingsResponse: Codable {
    let success: Bool
    let data: FamousHoldings
}

struct FamousHoldings: Codable {
    let generatedAt: String
    let reportDate: String
    let periodLabel: String
    let disclaimer: String
    let summary: FamousHoldingsSummary
    let managers: [FamousHoldingsManager]
}

struct FamousHoldingsSummary: Codable {
    let new: Int
    let increased: Int
    let decreased: Int
    let exited: Int
    let unchanged: Int
}

struct FamousHoldingsManager: Codable, Identifiable {
    let key: String
    let displayName: String
    let institutionName: String
    let reportDate: String
    let filingDate: String
    let accession: String
    let filingUrl: URL?
    let holdingsCount: Int
    let positionsCount: Int
    let totalValueUsd: Double
    let summary: FamousHoldingsSummary
    let analytics: FamousHoldingsAnalytics
    let topPositions: [FamousHoldingPositionSummary]?
    let positions: [FamousHoldingChange]?
    let exitedPositions: [FamousHoldingChange]?

    var id: String { key }

    var reportIdentity: FamousHoldingsReportIdentity {
        FamousHoldingsReportIdentity(managerKey: key, reportDate: reportDate, filingDate: filingDate, accession: accession)
    }

    var hasCompletePositions: Bool {
        (positions?.count ?? 0) == positionsCount && (exitedPositions?.count ?? 0) == summary.exited
    }

    var canCompare: Bool { analytics.previousReportDate != nil }
}

struct FamousHoldingsReportIdentity: Hashable {
    let managerKey: String
    let reportDate: String
    let filingDate: String
    let accession: String

    func covers(_ requested: Self) -> Bool {
        guard managerKey == requested.managerKey else { return false }
        if reportDate != requested.reportDate { return reportDate > requested.reportDate }
        if filingDate != requested.filingDate { return filingDate > requested.filingDate }
        return accession == requested.accession
    }
}

struct FamousHoldingsAnalytics: Codable {
    let previousReportDate: String?
    let previousTotalValueUsd: Double?
    let totalValueChangeUsd: Double
    let totalValueChangePct: Double
}

struct FamousHoldingPositionSummary: Codable, Identifiable {
    let id: String
    let name: String
    let symbol: String?
    let weightPct: Double
    let valueUsd: Double

    static func preview(_ positions: [Self]) -> [Self] {
        var alphabet: [Self] = []
        var rows: [Self] = []
        for position in positions {
            let identity = position.id.split(separator: "|", omittingEmptySubsequences: false)
            let prefix = "current:"
            if identity.count == 3, identity[0].hasPrefix(prefix), identity[2].isEmpty,
               let shareClass = AlphabetShareClass(rawValue: String(identity[0].dropFirst(prefix.count))) {
                alphabet.append(Self(id: position.id, name: position.name, symbol: shareClass.symbol,
                                     weightPct: position.weightPct, valueUsd: position.valueUsd))
            } else {
                rows.append(position)
            }
        }
        if alphabet.count > 1 {
            rows.append(Self(
                id: AlphabetShareClass.groupID, name: "谷歌", symbol: AlphabetShareClass.groupSymbol,
                weightPct: alphabet.reduce(0) { $0 + $1.weightPct },
                valueUsd: alphabet.reduce(0) { $0 + $1.valueUsd }
            ))
        } else {
            rows.append(contentsOf: alphabet)
        }
        return rows.sorted { $0.valueUsd > $1.valueUsd }
    }
}

enum AlphabetShareClass: String {
    case classA = "02079K305"
    case classC = "02079K107"

    static let groupID = "issuer:alphabet"
    static let groupSymbol = "\(Self.classA.symbol) / \(Self.classC.symbol)"

    var symbol: String {
        switch self {
        case .classA: "GOOGL"
        case .classC: "GOOG"
        }
    }
}

struct FamousHoldingChange: Codable, Identifiable {
    let id: String
    let name: String
    let symbol: String?
    let originalName: String
    let cusip: String
    let titleOfClass: String
    let putCall: String?
    let sharesType: String?
    let shares: Double?
    let previousShares: Double?
    let action: FamousHoldingAction
    let previousWeightPct: Double
    let weightPct: Double
    let weightChangePct: Double
    let valueUsd: Double
    let previousValueUsd: Double

    var alphabetShareClass: AlphabetShareClass? {
        guard HoldingDisclosureType(position: self) == .shares, putCall?.isEmpty != false else { return nil }
        return AlphabetShareClass(rawValue: cusip)
    }

    var displaySymbol: String? { alphabetShareClass?.symbol ?? symbol }
}

struct HoldingPositionGroup: Identifiable {
    let positions: [FamousHoldingChange]
    let summary: FamousHoldingPositionSummary
    let action: FamousHoldingAction?
    let weightChangePct: Double
    let isExited: Bool

    var id: String { summary.id }

    private init(_ first: FamousHoldingChange, otherClasses: [FamousHoldingChange] = []) {
        let positions = [first] + otherClasses
        let isGrouped = !otherClasses.isEmpty
        let isExited = positions.allSatisfy { $0.action == .exited }
        self.positions = positions
        self.isExited = isExited
        action = isGrouped ? Self.alphabetAction(positions, isExited: isExited) : first.action
        summary = FamousHoldingPositionSummary(
            id: isGrouped ? AlphabetShareClass.groupID : first.id,
            name: isGrouped ? "谷歌" : first.name,
            symbol: isGrouped ? AlphabetShareClass.groupSymbol : first.displaySymbol,
            weightPct: positions.reduce(0) { $0 + (isExited ? $1.previousWeightPct : $1.weightPct) },
            valueUsd: positions.reduce(0) { $0 + (isExited ? $1.previousValueUsd : $1.valueUsd) }
        )
        weightChangePct = positions.reduce(0) { $0 + $1.weightChangePct }
    }

    static func groups(in manager: FamousHoldingsManager) -> [Self] {
        let positions = (manager.positions ?? []) + (manager.exitedPositions ?? [])
        var alphabet: [FamousHoldingChange] = []
        var rows: [Self] = []
        for position in positions {
            if position.alphabetShareClass != nil {
                alphabet.append(position)
            } else {
                rows.append(Self(position))
            }
        }
        if let first = alphabet.first {
            rows.append(Self(first, otherClasses: Array(alphabet.dropFirst())))
        }
        return rows.sorted { $0.summary.valueUsd > $1.summary.valueUsd }
    }

    private static func alphabetAction(_ positions: [FamousHoldingChange], isExited: Bool) -> FamousHoldingAction? {
        if isExited { return .exited }
        if positions.allSatisfy({ $0.action == .new }) { return .new }
        var sharesChange = 0.0
        for position in positions {
            let current = position.action == .exited ? 0 : position.shares
            let previous = position.action == .new ? 0 : position.previousShares
            guard let current, let previous else { return nil }
            sharesChange += current - previous
        }
        if sharesChange > 0 { return .increased }
        if sharesChange < 0 { return .decreased }
        return .unchanged
    }
}

enum HoldingDisclosureType: String, CaseIterable, Identifiable {
    case shares = "按股或份额申报"
    case put = "看跌期权"
    case call = "看涨期权"
    case principal = "按本金申报"
    case unknown = "申报类型未识别"

    var id: Self { self }

    init(position: FamousHoldingChange) {
        switch (position.putCall?.uppercased(), position.sharesType?.uppercased()) {
        case ("PUT", _): self = .put
        case ("CALL", _): self = .call
        case (_, "PRN"): self = .principal
        case (_, "SH"): self = .shares
        default: self = .unknown
        }
    }
}

enum FamousHoldingAction: String, Codable {
    case new
    case increased
    case decreased
    case exited
    case unchanged

    var title: String {
        switch self {
        case .new: "新建仓"
        case .increased: "增持"
        case .decreased: "减持"
        case .exited: "清仓"
        case .unchanged: "数量未变"
        }
    }
}
