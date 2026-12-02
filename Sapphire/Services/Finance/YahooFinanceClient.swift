//
//  YahooFinanceClient.swift
//  Sapphire
//
//  Yahoo Finance client supporting /v8/finance/chart, /v7/finance/quote,
//  /v10/finance/quoteSummary (cookie+crumb), /v1/finance/search (tickers + news),
//  and Yahoo RSS headline XML fallback.
//

import Foundation

// MARK: - Yahoo Raw Decodable DTOs

private struct YahooChartEnvelope: Decodable {
    struct ChartBody: Decodable {
        let result: [ResultItem]?
    }

    struct ResultItem: Decodable {
        let meta: Meta
        let timestamp: [Int]?
        let indicators: Indicators?
    }

    struct Meta: Decodable {
        let symbol: String?
        let shortName: String?
        let longName: String?
        let currency: String?
        let exchangeTimezoneName: String?
        let marketState: String?
        let regularMarketPrice: Double?
        let chartPreviousClose: Double?
        let previousClose: Double?
        let preMarketPrice: Double?
        let postMarketPrice: Double?
        let regularMarketDayHigh: Double?
        let regularMarketDayLow: Double?
        let regularMarketVolume: Double?
        let fiftyTwoWeekHigh: Double?
        let fiftyTwoWeekLow: Double?
        let regularMarketOpen: Double?
        let currentTradingPeriod: TradingPeriodGroup?
    }

    struct TradingPeriodGroup: Decodable {
        let pre: TradingPeriod?
        let regular: TradingPeriod?
        let post: TradingPeriod?
    }

    struct TradingPeriod: Decodable {
        let start: Int?
        let end: Int?
    }

    struct Indicators: Decodable {
        let quote: [QuoteSeries]?
    }

    struct QuoteSeries: Decodable {
        let open: [Double?]?
        let high: [Double?]?
        let low: [Double?]?
        let close: [Double?]?
        let volume: [Double?]?
    }

    let chart: ChartBody
}

private struct YahooV7QuoteEnvelope: Decodable {
    struct Body: Decodable {
        let result: [QuoteItem]?
    }

    struct QuoteItem: Decodable {
        let symbol: String
        let shortName: String?
        let longName: String?
        let currency: String?
        let exchangeTimezoneName: String?
        let marketState: String?
        let regularMarketPrice: Double?
        let regularMarketPreviousClose: Double?
        let regularMarketChange: Double?
        let regularMarketChangePercent: Double?
        let regularMarketOpen: Double?
        let regularMarketDayHigh: Double?
        let regularMarketDayLow: Double?
        let regularMarketVolume: Double?
        let fiftyTwoWeekHigh: Double?
        let fiftyTwoWeekLow: Double?
        let averageDailyVolume3Month: Double?
        let averageDailyVolume10Day: Double?
        let trailingPE: Double?
        let marketCap: Double?
        let dividendYield: Double?
        let trailingAnnualDividendYield: Double?
        let epsTrailingTwelveMonths: Double?
        let earningsTimestamp: Int?
        let earningsTimestampStart: Int?
        let preMarketPrice: Double?
        let preMarketChange: Double?
        let preMarketChangePercent: Double?
        let preMarketTime: Int?
        let postMarketPrice: Double?
        let postMarketChange: Double?
        let postMarketChangePercent: Double?
        let postMarketTime: Int?
    }

    let quoteResponse: Body
}

private struct YahooQuoteSummaryEnvelope: Decodable {
    struct Body: Decodable {
        let result: [ResultItem]?
    }

    struct ResultItem: Decodable {
        let price: PriceModule?
        let summaryDetail: SummaryDetailModule?
        let defaultKeyStatistics: DefaultKeyStatisticsModule?
        let calendarEvents: CalendarEventsModule?
    }

    struct NumericValue: Decodable {
        let raw: Double?
    }

    struct PriceModule: Decodable {
        let shortName: String?
        let longName: String?
        let marketState: String?
        let regularMarketPrice: NumericValue?
        let regularMarketPreviousClose: NumericValue?
        let regularMarketChange: NumericValue?
        let regularMarketChangePercent: NumericValue?
        let regularMarketOpen: NumericValue?
        let regularMarketDayHigh: NumericValue?
        let regularMarketDayLow: NumericValue?
        let regularMarketVolume: NumericValue?
        let marketCap: NumericValue?
        let preMarketPrice: NumericValue?
        let preMarketChange: NumericValue?
        let preMarketChangePercent: NumericValue?
        let preMarketTime: Int?
        let postMarketPrice: NumericValue?
        let postMarketChange: NumericValue?
        let postMarketChangePercent: NumericValue?
        let postMarketTime: Int?
    }

    struct SummaryDetailModule: Decodable {
        let open: NumericValue?
        let dayHigh: NumericValue?
        let dayLow: NumericValue?
        let volume: NumericValue?
        let averageVolume: NumericValue?
        let trailingPE: NumericValue?
        let marketCap: NumericValue?
        let fiftyTwoWeekHigh: NumericValue?
        let fiftyTwoWeekLow: NumericValue?
        let dividendYield: NumericValue?
        let trailingAnnualDividendYield: NumericValue?
        let beta: NumericValue?
    }

    struct DefaultKeyStatisticsModule: Decodable {
        let beta: NumericValue?
        let trailingEps: NumericValue?
    }

    struct CalendarEventsModule: Decodable {
        struct Earnings: Decodable {
            let earningsDate: [NumericValue]?
        }
        let earnings: Earnings?
    }

    let quoteSummary: Body
}

private struct YahooSearchEnvelope: Decodable {
    struct QuoteItem: Decodable {
        let symbol: String
        let shortname: String?
        let longname: String?
        let exchDisp: String?
        let exchange: String?
        let quoteType: String?
    }

    struct NewsItem: Decodable {
        let uuid: String?
        let title: String?
        let publisher: String?
        let link: String?
        let providerPublishTime: Int?
        let relatedTickers: [String]?
    }

    let quotes: [QuoteItem]?
    let news: [NewsItem]?
}

// MARK: - RSS XML Parser

private final class YahooRSSParserDelegate: NSObject, XMLParserDelegate {
    struct RawEntry {
        var title: String = ""
        var link: String = ""
        var pubDate: String = ""
        var source: String = ""
        var guid: String = ""
    }

    var entries: [RawEntry] = []
    private var currentEntry: RawEntry?
    private var currentElement: String = ""
    private var currentText: String = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName.lowercased()
        currentText = ""
        if currentElement == "item" {
            currentEntry = RawEntry()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = elementName.lowercased()
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "item" {
            if let entry = currentEntry, !entry.title.isEmpty, !entry.link.isEmpty {
                entries.append(entry)
            }
            currentEntry = nil
        } else if var entry = currentEntry {
            switch name {
            case "title": entry.title = trimmed
            case "link": entry.link = trimmed
            case "pubdate": entry.pubDate = trimmed
            case "source": entry.source = trimmed
            case "guid": entry.guid = trimmed
            default: break
            }
            currentEntry = entry
        }
        currentText = ""
    }
}

// MARK: - Cookie + Crumb Session Actor

private actor YahooSessionActor {
    private let session: URLSession
    private var cachedCrumb: String?
    private var crumbFetchedAt: Date?
    private var crumbCooldownUntil: Date?
    private var inFlightCrumbTask: Task<String, Error>?
    private let crumbTTL: TimeInterval = 30 * 60

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        configuration.httpCookieStorage = HTTPCookieStorage()
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: configuration)
    }

    func performGET(url: URL, accept: String = "application/json,text/plain,*/*", referer: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    func fetchCrumb(forSymbol symbol: String, forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh,
           let crumb = cachedCrumb,
           let fetchedAt = crumbFetchedAt,
           Date().timeIntervalSince(fetchedAt) < crumbTTL {
            return crumb
        }

        if let cooldown = crumbCooldownUntil, Date() < cooldown {
            throw URLError(.resourceUnavailable)
        }

        if let existingTask = inFlightCrumbTask {
            return try await existingTask.value
        }

        let task = Task<String, Error> { [self] in
            // Prime session cookies from Yahoo's cookie endpoint (404 is expected on fc.yahoo.com).
            if let fcURL = URL(string: "https://fc.yahoo.com") {
                _ = try? await performGET(url: fcURL)
            }

            let crumbEndpoints = [
                "https://query1.finance.yahoo.com/v1/test/getcrumb",
                "https://query2.finance.yahoo.com/v1/test/getcrumb"
            ]

            for endpoint in crumbEndpoints {
                guard let url = URL(string: endpoint) else { continue }
                do {
                    let (data, response) = try await performGET(url: url)
                    if response.statusCode == 429 { continue }
                    guard response.statusCode == 200,
                          let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !raw.isEmpty,
                          !raw.contains("<") else {
                        continue
                    }
                    return raw
                } catch {
                    continue
                }
            }

            // Fallback: extract embedded crumb + A1/A1S/A3 cookies directly from the quote page.
            let safeSymbol = symbol.isEmpty ? "AAPL" : symbol
            if let encodedSym = safeSymbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
               let quotePageURL = URL(string: "https://finance.yahoo.com/quote/\(encodedSym)/") {
                do {
                    let (data, response) = try await performGET(
                        url: quotePageURL,
                        accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
                    )
                    if response.statusCode == 200,
                       let html = String(data: data, encoding: .utf8),
                       let extracted = Self.extractCrumbFromHTML(html) {
                        return extracted
                    }
                } catch {}
            }

            throw URLError(.userAuthenticationRequired)
        }

        inFlightCrumbTask = task
        defer { inFlightCrumbTask = nil }

        do {
            let resolved = try await task.value
            cachedCrumb = resolved
            crumbFetchedAt = Date()
            crumbCooldownUntil = nil
            return resolved
        } catch {
            crumbCooldownUntil = Date().addingTimeInterval(45)
            throw error
        }
    }

    private static func extractCrumbFromHTML(_ html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #""crumb"\s*:\s*"([^"]+)""#),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let raw = String(html[range])
            .replacingOccurrences(of: "\\u002F", with: "/")
            .replacingOccurrences(of: "\\/", with: "/")
        return raw.isEmpty ? nil : raw
    }

    func invalidateCrumb() {
        cachedCrumb = nil
        crumbFetchedAt = nil
    }
}

// MARK: - FinanceAPIService

@MainActor
final class FinanceAPIService: ObservableObject {
    static let shared = FinanceAPIService()

    @Published private(set) var quotes: [String: FinanceQuote] = [:]
    @Published private(set) var chartSeries: [String: FinanceChartSeries] = [:]
    @Published private(set) var fundamentals: [String: FinanceFundamentals] = [:]
    @Published private(set) var newsBySymbol: [String: [FinanceNewsItem]] = [:]
    @Published private(set) var loadingNewsSymbols: Set<String> = []
    @Published private(set) var isLoadingChart: Bool = false
    @Published private(set) var isLoadingQuotes: Bool = false
    @Published private(set) var lastUpdated: Date?

    private let sessionActor = YahooSessionActor()
    private var chartFetchedAt: [String: Date] = [:]
    private var quoteFetchedAt: [String: Date] = [:]
    private var fundamentalsFetchedAt: [String: Date] = [:]
    private var newsFetchedAt: [String: Date] = [:]
    private var inFlightCharts: [String: Task<FinanceChartSeries?, Never>] = [:]
    private var inFlightQuotes: [String: Task<FinanceQuote?, Never>] = [:]
    private var inFlightFundamentals: [String: Task<FinanceFundamentals?, Never>] = [:]
    private var inFlightNews: [String: Task<[FinanceNewsItem], Never>] = [:]

    private init() {}

    func cachedQuote(symbol: String) -> FinanceQuote? {
        quotes[Self.normalizedSymbol(symbol)]
    }

    func cachedChart(symbol: String, timeframe: FinanceTimeframe) -> FinanceChartSeries? {
        chartSeries[Self.chartCacheKey(symbol: symbol, timeframe: timeframe)]
    }

    func cachedFundamentals(symbol: String) -> FinanceFundamentals? {
        let key = Self.normalizedSymbol(symbol)
        let base = fundamentals[key] ?? .empty
        return base.merging(quote: quotes[key])
    }

    func cachedNews(symbol: String) -> [FinanceNewsItem] {
        newsBySymbol[Self.normalizedSymbol(symbol)] ?? []
    }

    func makePayload(symbol: String, index: Int, quote: FinanceQuote?) -> FinancePayload {
        makePayload(symbol: symbol, index: index, quote: quote, settings: SettingsModel.shared.current)
    }

    func makePayload(
        symbol: String,
        index: Int,
        quote: FinanceQuote?,
        settings: Settings
    ) -> FinancePayload {
        let normalized = Self.normalizedSymbol(symbol)
        let isPrivacy = settings.financePrivacyMode

        switch settings.financeLiveActivityMode {
        case .dailyPL:
            let totals = FinancePositionMetrics.totalDailyPL(settings: settings, quotes: quotes)
            let fallbackQuoteChange = quote?.change ?? 0
            let fallbackQuotePct = quote?.changePercent ?? 0
            let hasHeld = settings.financeShares.values.contains { $0 > 0 }
            let amount = hasHeld ? totals.amount : fallbackQuoteChange
            let pct = hasHeld ? totals.percent : fallbackQuotePct
            let displayAmount = isPrivacy ? FinanceFormatting.privacyMask : FinanceFormatting.currency(amount, signed: true)
            return FinancePayload(
                symbol: "Daily P&L",
                price: displayAmount,
                change: FinanceFormatting.signedDelta(amount, referencePrice: max(1, abs(amount))),
                changePercent: FinanceFormatting.percent(pct),
                isPositive: amount >= 0,
                name: "Daily P&L",
                isAfterHours: quote?.isAfterHours ?? false,
                closingPrice: nil,
                sessionBadge: nil,
                modeLabel: "Daily P&L",
                isPrivacyMasked: isPrivacy
            )

        case .portfolioNetLiq:
            let netLiq = FinancePositionMetrics.totalNetLiquidation(settings: settings, quotes: quotes)
            let totals = FinancePositionMetrics.totalDailyPL(settings: settings, quotes: quotes)
            let displayNetLiq = isPrivacy ? FinanceFormatting.privacyMask : FinanceFormatting.currency(netLiq)
            return FinancePayload(
                symbol: "NetLiq",
                price: displayNetLiq,
                change: FinanceFormatting.signedDelta(totals.amount, referencePrice: max(1, netLiq)),
                changePercent: FinanceFormatting.percent(totals.percent),
                isPositive: totals.amount >= 0,
                name: "Portfolio NetLiq",
                isAfterHours: quote?.isAfterHours ?? false,
                closingPrice: nil,
                sessionBadge: nil,
                modeLabel: "NetLiq",
                isPrivacyMasked: isPrivacy
            )

        case .tickerPrice:
            guard let quote else {
                return FinancePayload(
                    symbol: normalized,
                    price: "$0.00",
                    change: "0.00",
                    changePercent: "0.00%",
                    isPositive: true,
                    name: normalized,
                    isAfterHours: false,
                    closingPrice: nil
                )
            }

            if settings.financeShowExtendedHoursInNotch,
               quote.marketState != .regular,
               let ext = quote.activeExtendedQuote {
                return FinancePayload(
                    symbol: quote.symbol,
                    price: FinanceFormatting.price(ext.price),
                    change: FinanceFormatting.signedDelta(ext.change, referencePrice: ext.price),
                    changePercent: FinanceFormatting.percent(ext.changePercent),
                    isPositive: ext.change >= 0,
                    name: quote.name,
                    isAfterHours: true,
                    closingPrice: FinanceFormatting.price(quote.price),
                    sessionBadge: ext.compactBadge,
                    modeLabel: nil,
                    isPrivacyMasked: false
                )
            }

            return FinancePayload(
                symbol: quote.symbol,
                price: FinanceFormatting.price(quote.price),
                change: FinanceFormatting.signedDelta(quote.change, referencePrice: quote.price),
                changePercent: FinanceFormatting.percent(quote.changePercent),
                isPositive: quote.change >= 0,
                name: quote.name,
                isAfterHours: quote.isAfterHours,
                closingPrice: quote.previousClose > 0 ? FinanceFormatting.price(quote.previousClose) : nil,
                sessionBadge: nil,
                modeLabel: nil,
                isPrivacyMasked: false
            )
        }
    }

    func fetchQuote(symbol: String, forceRefresh: Bool = false) async -> FinanceQuote? {
        let normalized = Self.normalizedSymbol(symbol)
        guard !normalized.isEmpty else { return nil }

        if !forceRefresh,
           let cached = quotes[normalized],
           let fetchedAt = quoteFetchedAt[normalized],
           Date().timeIntervalSince(fetchedAt) < 30 {
            return cached
        }

        if let existing = inFlightQuotes[normalized] {
            return await existing.value
        }

        let task = Task<FinanceQuote?, Never> {
            defer { inFlightQuotes.removeValue(forKey: normalized) }
            guard let decoded = await requestChartPayload(symbol: normalized, timeframe: .oneDay) else {
                return quotes[normalized]
            }
            let mergedQuote = (quotes[normalized] ?? decoded.quote).mergingExtendedAndSession(from: decoded.quote)
            quotes[normalized] = mergedQuote
            quoteFetchedAt[normalized] = Date()
            if decoded.series.points.count >= 2 || chartSeries[Self.chartCacheKey(symbol: normalized, timeframe: .oneDay)] == nil {
                let key = Self.chartCacheKey(symbol: normalized, timeframe: .oneDay)
                chartSeries[key] = decoded.series
                chartFetchedAt[key] = Date()
            }
            lastUpdated = Date()
            return mergedQuote
        }
        inFlightQuotes[normalized] = task
        return await task.value
    }

    func fetchAllPortfolioQuotes(symbols: [String], forceRefresh: Bool = false) async {
        let unique = Array(Set(symbols.map(Self.normalizedSymbol).filter { !$0.isEmpty }))
        guard !unique.isEmpty else { return }
        isLoadingQuotes = true
        defer { isLoadingQuotes = false }

        // Batch /v7/finance/quote enrichment for extended-hours + marketState + core fundamentals
        await fetchBatchV7Quotes(symbols: unique)

        await withTaskGroup(of: Void.self) { group in
            for symbol in unique {
                group.addTask { [weak self] in
                    _ = await self?.fetchQuote(symbol: symbol, forceRefresh: forceRefresh)
                }
            }
        }
    }

    func fetchChart(symbol: String, timeframe: FinanceTimeframe, forceRefresh: Bool = false) async -> FinanceChartSeries? {
        let normalized = Self.normalizedSymbol(symbol)
        guard !normalized.isEmpty else { return nil }
        let key = Self.chartCacheKey(symbol: normalized, timeframe: timeframe)

        if !forceRefresh,
           let cached = chartSeries[key],
           let fetchedAt = chartFetchedAt[key],
           Date().timeIntervalSince(fetchedAt) < timeframe.cacheTTL {
            return cached
        }

        if let existing = inFlightCharts[key] {
            return await existing.value
        }

        isLoadingChart = true
        let task = Task<FinanceChartSeries?, Never> {
            defer {
                inFlightCharts.removeValue(forKey: key)
                if inFlightCharts.isEmpty {
                    isLoadingChart = false
                }
            }
            guard let decoded = await requestChartPayload(symbol: normalized, timeframe: timeframe) else {
                return chartSeries[key]
            }
            chartSeries[key] = decoded.series
            chartFetchedAt[key] = Date()
            if timeframe == .oneDay || quotes[normalized] == nil {
                quotes[normalized] = (quotes[normalized] ?? decoded.quote).mergingExtendedAndSession(from: decoded.quote)
                quoteFetchedAt[normalized] = Date()
            }
            lastUpdated = Date()
            return decoded.series
        }
        inFlightCharts[key] = task
        return await task.value
    }

    func fetchFundamentals(symbol: String, forceRefresh: Bool = false) async -> FinanceFundamentals? {
        let normalized = Self.normalizedSymbol(symbol)
        guard !normalized.isEmpty else { return nil }

        if !forceRefresh,
           let cached = fundamentals[normalized],
           let fetchedAt = fundamentalsFetchedAt[normalized],
           Date().timeIntervalSince(fetchedAt) < 300 {
            return cached.merging(quote: quotes[normalized])
        }

        if let existing = inFlightFundamentals[normalized] {
            return await existing.value
        }

        let task = Task<FinanceFundamentals?, Never> {
            defer { inFlightFundamentals.removeValue(forKey: normalized) }
            async let summaryTask = requestQuoteSummary(symbol: normalized)
            async let v7Task = requestV7Quotes(symbols: [normalized])
            let (summaryResult, v7Result) = await (summaryTask, v7Task)

            if let v7Entry = v7Result[normalized] {
                quotes[normalized] = (quotes[normalized] ?? v7Entry.quote).mergingExtendedAndSession(from: v7Entry.quote)
                quoteFetchedAt[normalized] = Date()
            }

            let merged = (summaryResult?.fundamentals ?? .empty)
                .merging(v7Result[normalized]?.fundamentals)
                .merging(fundamentals[normalized])

            if let summaryQuote = summaryResult?.quote {
                quotes[normalized] = (quotes[normalized] ?? summaryQuote).mergingExtendedAndSession(from: summaryQuote)
            }

            let hasData = merged.peRatio != nil || merged.marketCap != nil || merged.averageVolume != nil || merged.beta != nil || merged.eps != nil
            if hasData || summaryResult != nil || !v7Result.isEmpty {
                fundamentals[normalized] = merged
                fundamentalsFetchedAt[normalized] = Date()
            } else if !forceRefresh {
                fundamentalsFetchedAt[normalized] = Date().addingTimeInterval(-255)
            }
            return merged.merging(quote: quotes[normalized])
        }
        inFlightFundamentals[normalized] = task
        return await task.value
    }

    func fetchNews(symbol: String, companyName: String?, forceRefresh: Bool = false) async -> [FinanceNewsItem] {
        let normalized = Self.normalizedSymbol(symbol)
        guard !normalized.isEmpty else { return [] }

        if !forceRefresh,
           let cached = newsBySymbol[normalized],
           let fetchedAt = newsFetchedAt[normalized],
           Date().timeIntervalSince(fetchedAt) < 300 {
            return cached
        }

        if let existing = inFlightNews[normalized] {
            return await existing.value
        }

        loadingNewsSymbols.insert(normalized)
        let task = Task<[FinanceNewsItem], Never> {
            defer {
                inFlightNews.removeValue(forKey: normalized)
                loadingNewsSymbols.remove(normalized)
            }

            async let searchTask = requestSearchNewsCandidates(symbol: normalized, companyName: companyName)
            async let rssTask = requestRSSNewsCandidates(symbol: normalized)
            let (searchCandidates, rssCandidates) = await (searchTask, rssTask)

            // Filter search candidates strictly for ticker/company match, and merge RSS (symbol-scoped)
            // so ETFs & individual stocks consistently surface up to 6 deduplicated stories.
            let rankedSearch = FinanceNewsRanker.rank(
                candidates: searchCandidates,
                symbol: normalized,
                companyName: companyName,
                assumeSymbolScoped: false,
                limit: 12
            )
            let mergedCandidates: [(id: String, title: String, publisher: String, link: URL, publishedAt: Date, relatedTickers: [String])] =
                rankedSearch.map {
                    (id: $0.id, title: $0.title, publisher: $0.publisher, link: $0.link, publishedAt: $0.publishedAt, relatedTickers: $0.relatedTickers)
                } + rssCandidates

            let items = FinanceNewsRanker.rank(
                candidates: mergedCandidates,
                symbol: normalized,
                companyName: companyName,
                assumeSymbolScoped: true,
                limit: 4
            )

            if !items.isEmpty {
                newsBySymbol[normalized] = items
                newsFetchedAt[normalized] = Date()
                return items
            }
            newsFetchedAt[normalized] = Date().addingTimeInterval(-240)
            return newsBySymbol[normalized] ?? []
        }
        inFlightNews[normalized] = task
        return await task.value
    }

    func searchSymbols(query: String) async -> [FinanceSymbolSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://query1.finance.yahoo.com/v1/finance/search?q=\(encoded)&quotesCount=8&newsCount=0") else {
            return []
        }

        do {
            let (data, http) = try await sessionActor.performGET(url: url)
            guard http.statusCode == 200 else { return [] }
            let decoded = try JSONDecoder().decode(YahooSearchEnvelope.self, from: data)
            return (decoded.quotes ?? []).compactMap { item in
                let sym = item.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                guard !sym.isEmpty else { return nil }
                return FinanceSymbolSearchResult(
                    symbol: sym,
                    shortName: item.shortname ?? item.longname ?? sym,
                    exchange: item.exchDisp ?? item.exchange ?? "",
                    quoteType: item.quoteType ?? ""
                )
            }
        } catch {
            return []
        }
    }

    // MARK: - Network Helpers

    private func requestChartPayload(symbol: String, timeframe: FinanceTimeframe) async -> (quote: FinanceQuote, series: FinanceChartSeries)? {
        guard let encoded = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }

        let primaryResult = await fetchSingleChartPayload(
            encodedSymbol: encoded,
            symbol: symbol,
            timeframe: timeframe,
            includePrePost: timeframe.includePrePost,
            strictRegularPeriodOnly: true
        )

        guard let primaryResult else { return nil }

        // During Pre-Market before 9:30 AM ET, `includePrePost=true` only contains pre-market ticks so
        // regular-only `1D` points are empty. Fetch the prior RTH session without extended points so
        // the `1D` chart displays full Regular Trading Hours while `quote` keeps live Pre-Market pricing.
        if timeframe == .oneDay, primaryResult.series.points.count < 2 {
            if let rthFallback = await fetchSingleChartPayload(
                encodedSymbol: encoded,
                symbol: symbol,
                timeframe: .oneDay,
                includePrePost: false,
                strictRegularPeriodOnly: false
            ), rthFallback.series.points.count >= 2 {
                return (quote: primaryResult.quote, series: rthFallback.series)
            }
        }

        return primaryResult
    }

    private func fetchSingleChartPayload(
        encodedSymbol: String,
        symbol: String,
        timeframe: FinanceTimeframe,
        includePrePost: Bool,
        strictRegularPeriodOnly: Bool
    ) async -> (quote: FinanceQuote, series: FinanceChartSeries)? {
        let prePost = includePrePost ? "true" : "false"
        let hosts = ["query1.finance.yahoo.com", "query2.finance.yahoo.com"]

        for host in hosts {
            let urlString = "https://\(host)/v8/finance/chart/\(encodedSymbol)?range=\(timeframe.yahooRange)&interval=\(timeframe.yahooInterval)&includePrePost=\(prePost)"
            guard let url = URL(string: urlString) else { continue }
            do {
                let (data, http) = try await sessionActor.performGET(url: url)
                guard http.statusCode == 200 else { continue }
                if let decoded = Self.decodeChartResponse(
                    data,
                    symbol: symbol,
                    timeframe: timeframe,
                    strictRegularPeriodOnly: strictRegularPeriodOnly
                ) {
                    return decoded
                }
            } catch {
                continue
            }
        }
        return nil
    }

    private func fetchBatchV7Quotes(symbols: [String]) async {
        let result = await requestV7Quotes(symbols: symbols)
        for (sym, entry) in result {
            quotes[sym] = (quotes[sym] ?? entry.quote).mergingExtendedAndSession(from: entry.quote)
            quoteFetchedAt[sym] = Date()
            fundamentals[sym] = (fundamentals[sym] ?? .empty).merging(entry.fundamentals)
        }
    }

    private func requestV7Quotes(symbols: [String]) async -> [String: (quote: FinanceQuote, fundamentals: FinanceFundamentals)] {
        guard !symbols.isEmpty else { return [:] }
        let joined = symbols.joined(separator: ",")
        guard let encodedSymbols = joined.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return [:] }
        let seedSymbol = symbols.first ?? "AAPL"
        let hosts = ["query1.finance.yahoo.com", "query2.finance.yahoo.com"]

        for attempt in 0..<2 {
            let forceRefresh = attempt > 0
            guard let crumb = try? await sessionActor.fetchCrumb(forSymbol: seedSymbol, forceRefresh: forceRefresh),
                  let encodedCrumb = crumb.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
                break
            }
            for host in hosts {
                guard let url = URL(string: "https://\(host)/v7/finance/quote?symbols=\(encodedSymbols)&crumb=\(encodedCrumb)") else {
                    continue
                }
                do {
                    let (data, http) = try await sessionActor.performGET(url: url, referer: "https://finance.yahoo.com/")
                    if http.statusCode == 401 || http.statusCode == 403 {
                        await sessionActor.invalidateCrumb()
                        break
                    }
                    if http.statusCode == 429 { continue }
                    guard http.statusCode == 200 else { continue }
                    let parsed = Self.decodeV7Quotes(data)
                    if !parsed.isEmpty { return parsed }
                } catch {
                    continue
                }
            }
        }
        return [:]
    }

    private func requestQuoteSummary(symbol: String) async -> (quote: FinanceQuote?, fundamentals: FinanceFundamentals)? {
        guard let encodedSymbol = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }

        let hosts = ["query1.finance.yahoo.com", "query2.finance.yahoo.com"]
        for attempt in 0..<2 {
            let forceCrumbRefresh = attempt > 0
            guard let crumb = try? await sessionActor.fetchCrumb(forSymbol: symbol, forceRefresh: forceCrumbRefresh),
                  let encodedCrumb = crumb.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
                break
            }

            for host in hosts {
                guard let url = URL(string: "https://\(host)/v10/finance/quoteSummary/\(encodedSymbol)?modules=price,summaryDetail,defaultKeyStatistics,calendarEvents&crumb=\(encodedCrumb)") else {
                    continue
                }
                do {
                    let (data, http) = try await sessionActor.performGET(url: url, referer: "https://finance.yahoo.com/")
                    if http.statusCode == 401 || http.statusCode == 403 {
                        await sessionActor.invalidateCrumb()
                        break
                    }
                    if http.statusCode == 429 { continue }
                    guard http.statusCode == 200 else { continue }
                    if let parsed = Self.decodeQuoteSummaryDetailed(data, symbol: symbol) {
                        return parsed
                    }
                } catch {
                    continue
                }
            }
        }
        return nil
    }

    private func requestSearchNewsCandidates(symbol: String, companyName: String?) async -> [(id: String, title: String, publisher: String, link: URL, publishedAt: Date, relatedTickers: [String])] {
        guard let encoded = symbol.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return []
        }
        for host in ["query1.finance.yahoo.com", "query2.finance.yahoo.com"] {
            guard let url = URL(string: "https://\(host)/v1/finance/search?q=\(encoded)&quotesCount=0&newsCount=25") else {
                continue
            }
            do {
                let (data, http) = try await sessionActor.performGET(url: url)
                guard http.statusCode == 200 else { continue }
                let items = Self.extractSearchNewsCandidates(data)
                if !items.isEmpty { return items }
            } catch {
                continue
            }
        }
        return []
    }

    private func requestRSSNewsCandidates(symbol: String) async -> [(id: String, title: String, publisher: String, link: URL, publishedAt: Date, relatedTickers: [String])] {
        guard let encoded = symbol.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://feeds.finance.yahoo.com/rss/2.0/headline?s=\(encoded)&region=US&lang=en-US") else {
            return []
        }
        do {
            let (data, http) = try await sessionActor.performGET(
                url: url,
                accept: "application/rss+xml,application/xml,text/xml,*/*"
            )
            guard http.statusCode == 200 else { return [] }
            return Self.extractRSSNewsCandidates(data, symbol: symbol)
        } catch {
            return []
        }
    }

    // MARK: - Pure Decoders (Unit-Testable)

    nonisolated static func decodeChartResponse(
        _ data: Data,
        symbol: String,
        timeframe: FinanceTimeframe,
        now: Date = Date(),
        strictRegularPeriodOnly: Bool = true
    ) -> (quote: FinanceQuote, series: FinanceChartSeries)? {
        guard let envelope = try? JSONDecoder().decode(YahooChartEnvelope.self, from: data),
              let result = envelope.chart.result?.first else {
            return nil
        }

        let meta = result.meta
        let timestamps = result.timestamp ?? []
        let quoteSeries = result.indicators?.quote?.first
        let closes = quoteSeries?.close ?? []
        let opens = quoteSeries?.open ?? []
        let highs = quoteSeries?.high ?? []
        let lows = quoteSeries?.low ?? []
        let volumes = quoteSeries?.volume ?? []

        var allPoints: [FinanceChartPoint] = []
        allPoints.reserveCapacity(timestamps.count)

        for index in timestamps.indices {
            guard index < closes.count, let closePrice = closes[index], closePrice.isFinite else {
                continue
            }
            let ts = timestamps[index]
            let openVal = index < opens.count ? opens[index] : nil
            let highVal = index < highs.count ? highs[index] : nil
            let lowVal = index < lows.count ? lows[index] : nil
            let volumeVal = (index < volumes.count ? volumes[index] : nil) ?? 0

            allPoints.append(
                FinanceChartPoint(
                    id: ts,
                    date: Date(timeIntervalSince1970: TimeInterval(ts)),
                    close: closePrice,
                    open: openVal,
                    high: highVal,
                    low: lowVal,
                    volume: max(0, volumeVal)
                )
            )
        }

        let periods = meta.currentTradingPeriod
        let regStart = periods?.regular?.start
        let regEnd = periods?.regular?.end
        let preStart = periods?.pre?.start
        let preEnd = periods?.pre?.end
        let postStart = periods?.post?.start
        let postEnd = periods?.post?.end

        // Extract live Pre-Market & After-Hours ticks from extended trading windows before filtering 1D points.
        let prePoints: [FinanceChartPoint] = {
            if let preStart, let preEnd {
                return allPoints.filter { $0.id >= preStart && $0.id <= preEnd }
            }
            if let regStart {
                return allPoints.filter { $0.id < regStart }
            }
            return []
        }()

        let postPoints: [FinanceChartPoint] = {
            if let postStart, let postEnd {
                return allPoints.filter { $0.id >= postStart && $0.id <= postEnd }
            }
            if let regEnd {
                return allPoints.filter { $0.id > regEnd }
            }
            return []
        }()

        // Keep 1D chart strictly within Regular Trading Hours (never plotting pre-market or after-hours points).
        var points = allPoints
        if timeframe == .oneDay {
            if strictRegularPeriodOnly, let regStart, let regEnd {
                points = allPoints.filter { $0.id >= regStart && $0.id <= regEnd }
            } else if !strictRegularPeriodOnly {
                points = allPoints.filter { pt in
                    if let preStart, let preEnd, pt.id >= preStart && pt.id <= preEnd { return false }
                    if let postStart, let postEnd, pt.id >= postStart && pt.id <= postEnd { return false }
                    return true
                }
            }
        }

        let regularCloseFallback = (regStart != nil && regEnd != nil)
            ? allPoints.last(where: { $0.id >= regStart! && $0.id <= regEnd! })?.close
            : nil
        let currentPrice = meta.regularMarketPrice ?? points.last?.close ?? regularCloseFallback ?? 0
        guard currentPrice > 0 || !allPoints.isEmpty else { return nil }

        let prevClose = meta.previousClose ?? meta.chartPreviousClose ?? points.first?.close ?? currentPrice
        let change = currentPrice - prevClose
        let changePercent = prevClose > 0 ? (change / prevClose) * 100.0 : 0

        let sessionState = FinanceMarketSessionState.resolve(
            marketState: meta.marketState,
            preStart: preStart,
            preEnd: preEnd,
            regularStart: regStart,
            regularEnd: regEnd,
            postStart: postStart,
            postEnd: postEnd,
            now: now
        )

        let resolvedPrePrice: Double? = (meta.preMarketPrice ?? 0) > 0 ? meta.preMarketPrice : prePoints.last?.close
        let resolvedPreTime: Int? = prePoints.last?.id
        let preBaseline = currentPrice > 0 ? currentPrice : prevClose
        let resolvedPreChange: Double? = resolvedPrePrice.map { $0 - preBaseline }
        let resolvedPrePct: Double? = resolvedPreChange.map { preBaseline > 0 ? ($0 / preBaseline) * 100.0 : 0 }

        let resolvedPostPrice: Double? = (meta.postMarketPrice ?? 0) > 0 ? meta.postMarketPrice : postPoints.last?.close
        let resolvedPostTime: Int? = postPoints.last?.id
        let postBaseline = currentPrice > 0 ? currentPrice : prevClose
        let resolvedPostChange: Double? = resolvedPostPrice.map { $0 - postBaseline }
        let resolvedPostPct: Double? = resolvedPostChange.map { postBaseline > 0 ? ($0 / postBaseline) * 100.0 : 0 }

        let resolvedSymbol = (meta.symbol ?? symbol).uppercased()
        let tzName = meta.exchangeTimezoneName ?? "America/New_York"
        let currency = meta.currency ?? "USD"

        let fallbackOpen = meta.regularMarketOpen ?? points.first?.open
        let fallbackHigh = meta.regularMarketDayHigh ?? points.compactMap(\.high).max()
        let fallbackLow = meta.regularMarketDayLow ?? points.compactMap(\.low).min()
        let fallbackVolume = meta.regularMarketVolume ?? (points.isEmpty ? nil : points.reduce(0) { $0 + $1.volume })

        let quote = FinanceQuote(
            symbol: resolvedSymbol,
            price: currentPrice,
            previousClose: prevClose,
            change: change,
            changePercent: changePercent,
            name: meta.shortName ?? meta.longName ?? resolvedSymbol,
            currency: currency,
            exchangeTimezoneName: tzName,
            marketState: sessionState,
            preMarketPrice: resolvedPrePrice,
            preMarketChange: resolvedPreChange,
            preMarketChangePercent: resolvedPrePct,
            preMarketTime: resolvedPreTime,
            postMarketPrice: resolvedPostPrice,
            postMarketChange: resolvedPostChange,
            postMarketChangePercent: resolvedPostPct,
            postMarketTime: resolvedPostTime,
            dayOpen: fallbackOpen,
            dayHigh: fallbackHigh,
            dayLow: fallbackLow,
            volume: fallbackVolume,
            fiftyTwoWeekHigh: meta.fiftyTwoWeekHigh,
            fiftyTwoWeekLow: meta.fiftyTwoWeekLow
        )

        let series = FinanceChartSeries(
            symbol: resolvedSymbol,
            timeframe: timeframe,
            points: points,
            previousClose: meta.previousClose,
            chartPreviousClose: meta.chartPreviousClose,
            exchangeTimezoneName: tzName,
            currency: currency,
            regularMarketPrice: currentPrice
        )

        return (quote, series)
    }

    nonisolated static func decodeV7Quotes(_ data: Data) -> [String: (quote: FinanceQuote, fundamentals: FinanceFundamentals)] {
        guard let envelope = try? JSONDecoder().decode(YahooV7QuoteEnvelope.self, from: data),
              let items = envelope.quoteResponse.result else {
            return [:]
        }

        var output: [String: (quote: FinanceQuote, fundamentals: FinanceFundamentals)] = [:]
        for item in items {
            let sym = normalizedSymbol(item.symbol)
            let price = item.regularMarketPrice ?? 0
            let prev = item.regularMarketPreviousClose ?? price
            let change = item.regularMarketChange ?? (price - prev)
            let pct = item.regularMarketChangePercent ?? (prev > 0 ? (change / prev) * 100.0 : 0)
            let sessionState = FinanceMarketSessionState.resolve(marketState: item.marketState)

            let quote = FinanceQuote(
                symbol: sym,
                price: price,
                previousClose: prev,
                change: change,
                changePercent: pct,
                name: item.shortName ?? item.longName ?? sym,
                currency: item.currency ?? "USD",
                exchangeTimezoneName: item.exchangeTimezoneName ?? "America/New_York",
                marketState: sessionState,
                preMarketPrice: item.preMarketPrice,
                preMarketChange: item.preMarketChange,
                preMarketChangePercent: item.preMarketChangePercent,
                preMarketTime: item.preMarketTime,
                postMarketPrice: item.postMarketPrice,
                postMarketChange: item.postMarketChange,
                postMarketChangePercent: item.postMarketChangePercent,
                postMarketTime: item.postMarketTime,
                dayOpen: item.regularMarketOpen,
                dayHigh: item.regularMarketDayHigh,
                dayLow: item.regularMarketDayLow,
                volume: item.regularMarketVolume,
                fiftyTwoWeekHigh: item.fiftyTwoWeekHigh,
                fiftyTwoWeekLow: item.fiftyTwoWeekLow
            )

            // v7/quote returns `dividendYield` as a percentage (e.g. 0.64 -> 0.0064)
            // while `trailingAnnualDividendYield` is already a ratio (e.g. 0.0064).
            let resolvedYield = item.trailingAnnualDividendYield ?? item.dividendYield.map { $0 / 100.0 }
            let earningsTs = item.earningsTimestamp ?? item.earningsTimestampStart
            let earningsDate = earningsTs.map { Date(timeIntervalSince1970: TimeInterval($0)) }

            let fund = FinanceFundamentals(
                open: item.regularMarketOpen,
                high: item.regularMarketDayHigh,
                low: item.regularMarketDayLow,
                volume: item.regularMarketVolume,
                peRatio: item.trailingPE,
                marketCap: item.marketCap,
                fiftyTwoWeekHigh: item.fiftyTwoWeekHigh,
                fiftyTwoWeekLow: item.fiftyTwoWeekLow,
                averageVolume: item.averageDailyVolume3Month ?? item.averageDailyVolume10Day,
                dividendYield: resolvedYield,
                beta: nil,
                eps: item.epsTrailingTwelveMonths,
                upcomingEarningsDate: earningsDate
            )
            output[sym] = (quote, fund)
        }
        return output
    }

    nonisolated static func decodeQuoteSummary(_ data: Data) -> FinanceFundamentals? {
        decodeQuoteSummaryDetailed(data, symbol: "")?.fundamentals
    }

    nonisolated static func decodeQuoteSummaryDetailed(
        _ data: Data,
        symbol: String,
        now: Date = Date()
    ) -> (quote: FinanceQuote?, fundamentals: FinanceFundamentals)? {
        guard let envelope = try? JSONDecoder().decode(YahooQuoteSummaryEnvelope.self, from: data),
              let item = envelope.quoteSummary.result?.first else {
            return nil
        }

        let priceMod = item.price
        let detail = item.summaryDetail
        let stats = item.defaultKeyStatistics

        let rawYield = detail?.dividendYield?.raw ?? detail?.trailingAnnualDividendYield?.raw
        let startOfToday = Calendar.current.startOfDay(for: now)
        let earningsDate = item.calendarEvents?.earnings?.earningsDate?
            .compactMap { $0.raw.map { Date(timeIntervalSince1970: $0) } }
            .sorted()
            .first { $0 >= startOfToday }

        let fundamentals = FinanceFundamentals(
            open: detail?.open?.raw ?? priceMod?.regularMarketOpen?.raw,
            high: detail?.dayHigh?.raw ?? priceMod?.regularMarketDayHigh?.raw,
            low: detail?.dayLow?.raw ?? priceMod?.regularMarketDayLow?.raw,
            volume: detail?.volume?.raw ?? priceMod?.regularMarketVolume?.raw,
            peRatio: detail?.trailingPE?.raw,
            marketCap: detail?.marketCap?.raw ?? priceMod?.marketCap?.raw,
            fiftyTwoWeekHigh: detail?.fiftyTwoWeekHigh?.raw,
            fiftyTwoWeekLow: detail?.fiftyTwoWeekLow?.raw,
            averageVolume: detail?.averageVolume?.raw,
            dividendYield: rawYield,
            beta: detail?.beta?.raw ?? stats?.beta?.raw,
            eps: stats?.trailingEps?.raw,
            upcomingEarningsDate: earningsDate
        )

        var quote: FinanceQuote?
        if let priceMod, let regPrice = priceMod.regularMarketPrice?.raw, regPrice > 0 {
            let prev = priceMod.regularMarketPreviousClose?.raw ?? regPrice
            let chg = priceMod.regularMarketChange?.raw ?? (regPrice - prev)
            let pct = priceMod.regularMarketChangePercent?.raw.map { $0 * 100.0 }
                ?? (prev > 0 ? (chg / prev) * 100.0 : 0)
            let resolvedSymbol = normalizedSymbol(symbol)

            quote = FinanceQuote(
                symbol: resolvedSymbol,
                price: regPrice,
                previousClose: prev,
                change: chg,
                changePercent: pct,
                name: priceMod.shortName ?? priceMod.longName ?? resolvedSymbol,
                currency: "USD",
                exchangeTimezoneName: "America/New_York",
                marketState: FinanceMarketSessionState.resolve(marketState: priceMod.marketState),
                preMarketPrice: priceMod.preMarketPrice?.raw,
                preMarketChange: priceMod.preMarketChange?.raw,
                preMarketChangePercent: priceMod.preMarketChangePercent?.raw.map { $0 * 100.0 },
                preMarketTime: priceMod.preMarketTime,
                postMarketPrice: priceMod.postMarketPrice?.raw,
                postMarketChange: priceMod.postMarketChange?.raw,
                postMarketChangePercent: priceMod.postMarketChangePercent?.raw.map { $0 * 100.0 },
                postMarketTime: priceMod.postMarketTime,
                dayOpen: fundamentals.open,
                dayHigh: fundamentals.high,
                dayLow: fundamentals.low,
                volume: fundamentals.volume,
                fiftyTwoWeekHigh: fundamentals.fiftyTwoWeekHigh,
                fiftyTwoWeekLow: fundamentals.fiftyTwoWeekLow
            )
        }

        return (quote, fundamentals)
    }

    private nonisolated static func extractSearchNewsCandidates(_ data: Data) -> [(id: String, title: String, publisher: String, link: URL, publishedAt: Date, relatedTickers: [String])] {
        guard let envelope = try? JSONDecoder().decode(YahooSearchEnvelope.self, from: data),
              let rawItems = envelope.news else {
            return []
        }

        let fallbackNow = Date()
        return rawItems.compactMap { item in
            guard let title = item.title,
                  let linkStr = item.link,
                  let url = URL(string: linkStr) else {
                return nil
            }
            let published = item.providerPublishTime.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? fallbackNow
            return (
                id: item.uuid ?? linkStr,
                title: title,
                publisher: item.publisher ?? "Yahoo Finance",
                link: url,
                publishedAt: published,
                relatedTickers: item.relatedTickers ?? []
            )
        }
    }

    nonisolated static func decodeSearchNews(
        _ data: Data,
        symbol: String,
        companyName: String?,
        now: Date = Date()
    ) -> [FinanceNewsItem] {
        FinanceNewsRanker.rank(
            candidates: extractSearchNewsCandidates(data),
            symbol: symbol,
            companyName: companyName,
            assumeSymbolScoped: false,
            now: now,
            limit: 4
        )
    }

    private nonisolated static func extractRSSNewsCandidates(
        _ data: Data,
        symbol: String,
        now: Date = Date()
    ) -> [(id: String, title: String, publisher: String, link: URL, publishedAt: Date, relatedTickers: [String])] {
        let delegate = YahooRSSParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return [] }

        let rfc822Formatter = DateFormatter()
        rfc822Formatter.locale = Locale(identifier: "en_US_POSIX")
        rfc822Formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"

        let rfc822Fallback = DateFormatter()
        rfc822Fallback.locale = Locale(identifier: "en_US_POSIX")
        rfc822Fallback.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"

        return delegate.entries.compactMap { entry in
            guard let url = URL(string: entry.link) else { return nil }
            let date = rfc822Formatter.date(from: entry.pubDate)
                ?? rfc822Fallback.date(from: entry.pubDate)
                ?? now
            return (
                id: entry.guid.isEmpty ? entry.link : entry.guid,
                title: entry.title,
                publisher: entry.source.isEmpty ? "Yahoo Finance" : entry.source,
                link: url,
                publishedAt: date,
                relatedTickers: [normalizedSymbol(symbol)]
            )
        }
    }

    nonisolated static func decodeRSSNews(
        _ data: Data,
        symbol: String,
        companyName: String?,
        now: Date = Date()
    ) -> [FinanceNewsItem] {
        FinanceNewsRanker.rank(
            candidates: extractRSSNewsCandidates(data, symbol: symbol, now: now),
            symbol: symbol,
            companyName: companyName,
            assumeSymbolScoped: true,
            now: now,
            limit: 4
        )
    }

    nonisolated static func normalizedSymbol(_ symbol: String) -> String {
        symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private nonisolated static func chartCacheKey(symbol: String, timeframe: FinanceTimeframe) -> String {
        "\(normalizedSymbol(symbol))_\(timeframe.rawValue)"
    }
}
