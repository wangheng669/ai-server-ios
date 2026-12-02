import CoreFoundation
import Foundation

struct AShareSentimentReading: Decodable, Sendable {
    let day: Int
    let time: Int
    let score: Double
    let position: Double

    enum CodingKeys: String, CodingKey {
        case day = "1", time = "4", score = "7", position = "10"
    }

    var displayScore: Int { Int(score.rounded()) }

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

struct AShareSentimentQuote: Sendable {
    let day: Int
    let value: Double
}

struct AShareSentimentSummary: Sendable {
    let reading: AShareSentimentReading
    let previousScore: Double?

    var change: Double? {
        previousScore.map { reading.score - $0 }
    }
}

struct AShareSentimentDetail: Sendable {
    let sentiment: [AShareSentimentPoint]
    let index: [AShareSentimentQuote]
    let volatility: Double?
    let valuationPercentile: Double?
    let bondChange: AShareSentimentQuote?
    let newHighCount: Int?
    let marginNetBuy: Double?
    let boards: [AShareSentimentBoard]
}

struct AShareSentimentService {
    static let sourceURL = URL(string: "https://emrnweb.eastmoney.com/marketEmotions/Home?term=midLongTerm")!
    private static let derivatives = URL(string: "https://quotederivates.eastmoney.com/datacenter")!
    private static let quotes = URL(string: "https://push2his.eastmoney.com/api/qt/stock/kline/get")!
    private static let reports = URL(string: "https://datacenter.eastmoney.com/securities/api/data/v1/get")!
    private static let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    let session: URLSession = .shared

    func summary() async throws -> AShareSentimentSummary {
        let reading = try await derivative("panicIndextrade", as: AShareSentimentReading.self)
        guard (0...100).contains(reading.score), (0...1).contains(reading.position),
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
        async let history = try? history(endingBefore: day, count: 250)
        async let index = try? quote(symbol: "47.800000", field: "f53", until: day, lookbackDays: 390)
        async let bond = try? quote(symbol: "220.TLM", field: "f59", until: day, lookbackDays: 14)
        async let metrics = try? derivative("panicValuation", as: Metrics.self)
        async let highs = try? report("RPT_MRRKET_HISNEWHIGH1Y", field: "HIS_NEWHIGH_NUM", as: NewHigh.self)
        async let financing = try? report("RPT_MRRKET_FINNETBUYAMT1Y", field: "FIN_NETBUY_AMT", as: Financing.self)
        async let boards = try? boardList()

        let currentMetrics = await metrics.flatMap { $0.day == day ? $0 : nil }
        let points = await history ?? []
        let previousDay = points.map(\.day).max()
        return await AShareSentimentDetail(
            sentiment: points,
            index: index ?? [],
            volatility: currentMetrics?.volatility.flatMap { $0 >= 0 ? $0 : nil },
            valuationPercentile: currentMetrics?.valuation.flatMap { (0...1).contains($0) ? $0 : nil },
            bondChange: bond?.last(where: { $0.day == day }),
            newHighCount: highs?.first(where: { $0.day == previousDay })?.value,
            marginNetBuy: financing?.first(where: { $0.day == previousDay })?.value,
            boards: boards ?? []
        )
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        return calendar
    }

    static var today: Int { dayNumber(for: Date()) }

    private static func dayNumber(for date: Date) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    static func date(for day: Int) -> Date? {
        let year = day / 10_000
        let month = day / 100 % 100
        let date = day % 100
        guard (1900...2100).contains(year), (1...12).contains(month), (1...31).contains(date) else { return nil }
        return calendar.date(from: DateComponents(
            timeZone: shanghai, year: year, month: month, day: date, hour: 12
        ))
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

    private func quote(symbol: String, field: String, until day: Int, lookbackDays: Int) async throws -> [AShareSentimentQuote] {
        guard let end = Self.date(for: day),
              let start = Self.calendar.date(byAdding: .day, value: -lookbackDays, to: end) else {
            throw URLError(.badURL)
        }
        // The quote endpoint responds to these fields in this order.
        let data = try await request(Self.quotes, query: [
            ("beg", String(Self.dayNumber(for: start))), ("end", String(day)), ("fields1", "f1,f2,f3,f4,f5"),
            ("klt", "101"), ("fqt", "1"), ("iscr", "0"), ("secid", symbol), ("fields2", "f51,\(field)"),
        ])
        let response = try JSONDecoder().decode(QuoteResponse.self, from: data)
        guard response.rc == 0, let series = response.data else { throw URLError(.badServerResponse) }
        return series.klines.compactMap { row in
            let pieces = row.split(separator: ",")
            guard pieces.count == 2, let day = Int(pieces[0].filter(\.isNumber)),
                  let value = Double(pieces[1]), value.isFinite else { return nil }
            return AShareSentimentQuote(day: day, value: value)
        }
    }

    private func report<T: Decodable>(_ name: String, field: String, as type: T.Type) async throws -> [T] {
        let data = try await request(Self.reports, query: [
            ("client", "APP"), ("columns", "TRADE_DATE,\(field)"), ("pageNumber", "1"), ("pageSize", "2"),
            ("reportName", name), ("sortColumns", "TRADE_DATE"), ("sortTypes", "-1"), ("source", "SECURITIES"),
        ])
        let response = try JSONDecoder().decode(ReportResponse<T>.self, from: data)
        guard response.success, let result = response.result else { throw URLError(.badServerResponse) }
        return result.data
    }

    private func request(_ endpoint: URL, query: [(name: String, value: String)]) async throws -> Data {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.name, value: $0.value) }
        guard let url = components.url else { throw URLError(.badURL) }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("https://emrnweb.eastmoney.com", forHTTPHeaderField: "Origin")
        request.setValue(Self.sourceURL.absoluteString, forHTTPHeaderField: "Referer")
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

    private struct Metrics: Decodable {
        let day: Int
        let valuation: Double?
        let volatility: Double?

        enum CodingKeys: String, CodingKey {
            case day = "1", valuation = "5", volatility = "6"
        }
    }

    private struct QuoteResponse: Decodable {
        struct Series: Decodable { let klines: [String] }
        let rc: Int
        let data: Series?
    }

    private struct ReportResponse<T: Decodable>: Decodable {
        struct Result: Decodable { let data: [T] }
        let success: Bool
        let result: Result?
    }

    private struct NewHigh: Decodable {
        let date: String
        let value: Int?
        var day: Int { Int(date.prefix(10).filter(\.isNumber)) ?? Int.max }

        enum CodingKeys: String, CodingKey {
            case date = "TRADE_DATE", value = "HIS_NEWHIGH_NUM"
        }
    }

    private struct Financing: Decodable {
        let date: String
        let value: Double?
        var day: Int { Int(date.prefix(10).filter(\.isNumber)) ?? Int.max }

        enum CodingKeys: String, CodingKey {
            case date = "TRADE_DATE", value = "FIN_NETBUY_AMT"
        }
    }
}
