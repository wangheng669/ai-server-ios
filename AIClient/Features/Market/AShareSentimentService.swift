import CoreFoundation
import Foundation

struct AShareSentimentReading: Decodable, Sendable {
    let day: Int
    let time: Int
    let score: Double
    let position: Double?

    enum CodingKeys: String, CodingKey {
        case day = "1", time = "4", score = "7", position = "10"
    }

    var displayScore: Int { Int(score.rounded()) }
    var positionSuggestion: Double? { position.flatMap { (0...1).contains($0) ? $0 : nil } }

    var rating: String {
        switch displayScore {
        case ..<20: "极度恐惧"
        case ..<40: "恐惧"
        case ..<60: "中性"
        case ..<80: "贪婪"
        default: "极度贪婪"
        }
    }

    var timestamp: String {
        String(format: "%02d-%02d %02d:%02d", day / 100 % 100, day % 100, time / 10_000, time / 100 % 100)
    }
}

struct AShareSentimentPoint: Decodable, Sendable {
    let day: Int
    let score: Double

    enum CodingKeys: String, CodingKey {
        case day = "15", score = "7"
    }
}

struct AShareSentimentBoard: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let score: Double
    let strategyReturn: Double
    let strategy: Int

    enum CodingKeys: String, CodingKey {
        case id = "3", name = "4", score = "5", strategyReturn = "6", strategy = "8"
    }

    var strategyName: String? {
        switch strategy {
        case 1: "趋势投资"
        case 2: "逆向投资"
        default: nil
        }
    }
}

struct AShareSentimentObservation<Value: Sendable>: Sendable {
    let day: Int
    let value: Value
}

enum AShareSentimentSource<Value: Sendable>: Sendable {
    case available(Value)
    case unpublished
    case failed

    var value: Value? {
        guard case let .available(value) = self else { return nil }
        return value
    }

    var requestFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

struct AShareSentimentMetrics: Decodable, Sendable {
    let day: Int
    let valuation: Double?
    let volatility: Double?

    enum CodingKeys: String, CodingKey {
        case day = "1", valuation = "5", volatility = "6"
    }
}

struct AShareSentimentSummary: Sendable {
    let reading: AShareSentimentReading
    let previousScore: Double?

    var change: Double? {
        previousScore.map { reading.score - $0 }
    }
}

struct AShareSentimentDetail: Sendable {
    let day: Int
    let sentiment: AShareSentimentSource<[AShareSentimentPoint]>
    let index: AShareSentimentSource<[AShareSentimentObservation<Double>]>
    let turnover: AShareSentimentSource<Double>
    let isPredictedTurnover: Bool
    let metrics: AShareSentimentSource<AShareSentimentMetrics>
    let bondChange: AShareSentimentSource<AShareSentimentObservation<Double>>
    let newHighCount: AShareSentimentSource<AShareSentimentObservation<Int>>
    let marginNetBuy: AShareSentimentSource<AShareSentimentObservation<Double>>
    let boards: AShareSentimentSource<[AShareSentimentBoard]>
}

struct AShareSentimentService {
    static let sourceURL = URL(string: "https://emrnweb.eastmoney.com/marketEmotions/Home?term=midLongTerm")!
    private static let derivatives = URL(string: "https://quotederivates.eastmoney.com/datacenter")!
    private static let quotes = URL(string: "https://push2his.eastmoney.com/api/qt/batch/stock/kline/get")!
    private static let turnoverForecast = URL(string: "https://stockextenddata.eastmoney.com/api/global/get")!
    private static let reports = URL(string: "https://datacenter.eastmoney.com/securities/api/data/v1/get")!
    private static let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    private static let turnoverSymbols = ["0.399001", "0.899050", "1.000001"]

    let session: URLSession = .shared

    func summary() async throws -> AShareSentimentSummary {
        let reading = try await derivative("panicIndextrade", as: AShareSentimentReading.self)
        guard (0...100).contains(reading.score),
              Self.date(for: reading.day) != nil, (0..<240000).contains(reading.time),
              reading.time / 100 % 100 < 60, reading.time % 100 < 60 else {
            throw URLError(.cannotParseResponse)
        }
        let previous = try? await history(endingBefore: reading.day, count: 1)
        try Task.checkCancellation()
        return AShareSentimentSummary(
            reading: reading,
            previousScore: previous?.first(where: { $0.day < reading.day })?.score
        )
    }

    func detail(for day: Int) async -> AShareSentimentDetail {
        let now = Date()
        let today = Self.dayNumber(for: now)
        let clock = Self.calendar.dateComponents([.hour, .minute], from: now)
        let minute = (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
        let isPredictedTurnover = day == today && minute <= 15 * 60 + 5
        async let history = load { try await self.history(endingBefore: day, count: 250) }
        async let index = load {
            try await quoteSeries(symbols: ["47.800000"], field: "f53", until: today, lookbackDays: 390).first
        }
        async let bond = load {
            try await quoteSeries(symbols: ["220.TLM"], field: "f59", until: today, lookbackDays: 14).first?.last
        }
        async let turnover = load { try await self.turnover(for: day, predicted: isPredictedTurnover) }
        async let metrics = load {
            let result = try await derivative("panicValuation", as: AShareSentimentMetrics.self)
            guard Self.date(for: result.day) != nil, result.day <= today else { throw URLError(.cannotParseResponse) }
            return result
        }
        async let highs = load {
            let row = try await report(
                "RPT_MRRKET_HISNEWHIGH1Y", field: "HIS_NEWHIGH_NUM", through: today, as: NewHigh.self
            )
            return row?.observation
        }
        async let financing = load {
            let row = try await report(
                "RPT_MRRKET_FINNETBUYAMT1Y", field: "FIN_NETBUY_AMT", through: today, as: Financing.self
            )
            return row?.observation
        }
        async let boards = load { try await boardList() }

        return await AShareSentimentDetail(
            day: day,
            sentiment: history,
            index: index,
            turnover: turnover,
            isPredictedTurnover: isPredictedTurnover,
            metrics: metrics,
            bondChange: bond,
            newHighCount: highs,
            marginNetBuy: financing,
            boards: boards
        )
    }

    private func load<Value: Sendable>(
        _ fetch: () async throws -> Value?
    ) async -> AShareSentimentSource<Value> {
        do {
            guard let value = try await fetch() else { return .unpublished }
            return .available(value)
        } catch {
            return .failed
        }
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        return calendar
    }

    static var today: Int { dayNumber(for: Date()) }

    static func dateLabel(for day: Int) -> String {
        String(format: "%04d-%02d-%02d", day / 10_000, day / 100 % 100, day % 100)
    }

    private static func dayNumber(for date: Date) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    static func date(for day: Int) -> Date? {
        let year = day / 10_000
        let month = day / 100 % 100
        let date = day % 100
        guard (1900...2100).contains(year), (1...12).contains(month), (1...31).contains(date) else { return nil }
        guard let result = calendar.date(from: DateComponents(
            timeZone: shanghai, year: year, month: month, day: date, hour: 12
        )), dayNumber(for: result) == day else { return nil }
        return result
    }

    private func history(endingBefore day: Int, count: Int) async throws -> [AShareSentimentPoint] {
        let response = try await derivative(
            "panicindexst", extra: ["date": String(day), "seq": String(count)],
            as: DerivativeList<AShareSentimentPoint>.self
        )
        return response.data.filter { (0...100).contains($0.score) && $0.day < day }
    }

    private func boardList() async throws -> [AShareSentimentBoard] {
        let response = try await derivative(
            "panicbklist",
            parameters: ["version": "101", "cver": "101", "desc": "1", "sortflag": "6", "StartPage": "1", "NumPerPage": "5"],
            as: DerivativeList<AShareSentimentBoard>.self
        )
        return response.data.filter { (0...100).contains($0.score) }
    }

    private func derivative<T: Decodable>(
        _ route: String,
        parameters: [String: String] = ["version": "100", "cver": "100", "market": "47", "code": "800000"],
        extra: [String: String] = [:],
        as type: T.Type
    ) async throws -> T {
        let query = parameters.merging(extra) { _, value in value }.sorted { $0.key < $1.key }
        let data = try await request(Self.derivatives.appendingPathComponent(route), query: query)
        let decoder = JSONDecoder()
        guard try decoder.decode(DerivativeStatus.self, from: data).errid == 0 else {
            throw URLError(.badServerResponse)
        }
        return try decoder.decode(type, from: data)
    }

    private func quoteSeries(
        symbols: [String], field: String, until day: Int, lookbackDays: Int, adjustment: Int = 1
    ) async throws -> [[AShareSentimentObservation<Double>]] {
        guard let end = Self.date(for: day),
              let start = Self.calendar.date(byAdding: .day, value: -lookbackDays, to: end) else {
            throw URLError(.badURL)
        }
        let firstDay = Self.dayNumber(for: start)
        let list = symbols.map { "\($0)#\(firstDay)#\(day)" }.joined(separator: ",")
        let data = try await request(Self.quotes, query: [
            ("list", list), ("fields1", "f1,f2,f3,f4,f5"), ("fields2", "f51,\(field)"),
            ("klt", "101"), ("fqt", String(adjustment)),
        ])
        let response = try JSONDecoder().decode(QuoteResponse.self, from: data)
        guard response.rc == 0, let series = response.data, series.count == symbols.count,
              Set(series.map(\.symbol)) == Set(symbols) else { throw URLError(.badServerResponse) }
        return series.map { series in
            series.klines.compactMap { row in
                let pieces = row.split(separator: ",")
                guard pieces.count == 2, let date = Int(pieces[0].filter(\.isNumber)),
                      (firstDay...day).contains(date), let value = Double(pieces[1]), value.isFinite else { return nil }
                return AShareSentimentObservation(day: date, value: value)
            }
            .sorted { $0.day < $1.day }
        }
    }

    private func turnover(for day: Int, predicted: Bool) async throws -> Double? {
        if predicted {
            // Public web client parameters used by Eastmoney's market sentiment page.
            let data = try await request(Self.turnoverForecast, query: [("Fl", "2,4")], headers: [
                "Cid": "3", "Ut": "76ca1a6049d1e54cb4370684a433ac390a80a351",
                "Ver": "", "Cver": "", "St": "", "Uid": "", "Dn": "",
            ])
            let forecast = try JSONDecoder().decode(TurnoverForecastResponse.self, from: data)
            guard forecast.code == 0 else { throw URLError(.badServerResponse) }
            guard let row = forecast.data?.first(where: { $0.day == day }), row.value > 0 else { return nil }
            return row.value
        }

        let series = try await quoteSeries(
            symbols: Self.turnoverSymbols, field: "f57", until: day, lookbackDays: 0, adjustment: 0
        )
        let values = series.compactMap { $0.first?.value }.filter { $0 > 0 }
        guard values.count == Self.turnoverSymbols.count else { return nil }
        return values.reduce(0, +)
    }

    private func report<T: Decodable>(
        _ name: String, field: String, through day: Int, as type: T.Type
    ) async throws -> T? {
        let data = try await request(Self.reports, query: [
            ("client", "APP"), ("columns", "TRADE_DATE,\(field)"), ("pageNumber", "1"), ("pageSize", "1"),
            ("reportName", name), ("sortColumns", "TRADE_DATE"), ("sortTypes", "-1"), ("source", "SECURITIES"),
            ("filter", "(TRADE_DATE<='\(Self.dateLabel(for: day))')"),
        ])
        let response = try JSONDecoder().decode(ReportResponse<T>.self, from: data)
        guard response.success else { throw URLError(.badServerResponse) }
        return response.result?.data.first
    }

    private func request(
        _ endpoint: URL, query: [(key: String, value: String)], headers: [String: String] = [:]
    ) async throws -> Data {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw URLError(.badURL) }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("https://emrnweb.eastmoney.com", forHTTPHeaderField: "Origin")
        request.setValue(Self.sourceURL.absoluteString, forHTTPHeaderField: "Referer")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw URLError(.badServerResponse)
        }
        if response.textEncodingName?.lowercased() == "gbk" {
            let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GBK_95.rawValue))
            guard let text = String(data: data, encoding: String.Encoding(rawValue: encoding)) else {
                throw URLError(.cannotDecodeContentData)
            }
            return Data(text.utf8)
        }
        return data
    }

    private struct DerivativeStatus: Decodable { let errid: Int }
    private struct DerivativeList<T: Decodable>: Decodable { let data: [T] }

    private struct QuoteResponse: Decodable {
        struct Series: Decodable {
            let market: Int
            let code: String
            let klines: [String]

            var symbol: String { "\(market).\(code)" }
        }
        let rc: Int
        let data: [Series]?
    }

    private struct TurnoverForecastResponse: Decodable {
        struct Row: Decodable {
            let day: Int
            let value: Double

            enum CodingKeys: String, CodingKey { case day = "2", value = "4" }
        }

        let code: Int
        let data: [Row]?

        enum CodingKeys: String, CodingKey { case code = "Rc", data }
    }

    private struct ReportResponse<T: Decodable>: Decodable {
        struct Result: Decodable { let data: [T] }
        let success: Bool
        let result: Result?
    }

    private struct NewHigh: Decodable {
        let date: String
        let value: Int?

        var observation: AShareSentimentObservation<Int>? {
            guard let day = Int(date.prefix(10).filter(\.isNumber)), let value, value >= 0 else { return nil }
            return AShareSentimentObservation(day: day, value: value)
        }

        enum CodingKeys: String, CodingKey {
            case date = "TRADE_DATE", value = "HIS_NEWHIGH_NUM"
        }
    }

    private struct Financing: Decodable {
        let date: String
        let value: Double?

        var observation: AShareSentimentObservation<Double>? {
            guard let day = Int(date.prefix(10).filter(\.isNumber)), let value, value.isFinite else { return nil }
            return AShareSentimentObservation(day: day, value: value)
        }

        enum CodingKeys: String, CodingKey {
            case date = "TRADE_DATE", value = "FIN_NETBUY_AMT"
        }
    }
}
