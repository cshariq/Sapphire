//
//  FinanceModels.swift
//  Sapphire
//
//  Models, market session detection, timeframe definitions, portfolio metrics,
//  news ranking, and device-local timezone formatters.
//

import Foundation

enum FinanceTimeframe: String, CaseIterable, Identifiable {
    case oneDay = "1D"
    case fiveDays = "5D"
    case oneMonth = "1M"
    case threeMonths = "3M"
    case sixMonths = "6M"
    case ytd = "YTD"
    case oneYear = "1Y"
    case all = "ALL"

    var id: String { rawValue }

    var yahooRange: String {
        switch self {
        case .oneDay: return "1d"
        case .fiveDays: return "5d"
        case .oneMonth: return "1mo"
        case .threeMonths: return "3mo"
        case .sixMonths: return "6mo"
        case .ytd: return "ytd"
        case .oneYear: return "1y"
        case .all: return "max"
        }
    }

    var yahooInterval: String {
        switch self {
        case .oneDay: return "1m"
        case .fiveDays: return "15m"
        case .oneMonth: return "60m"
        case .threeMonths: return "1h"
        case .sixMonths, .ytd, .oneYear: return "1d"
        case .all: return "1wk"
        }
    }

    /// Requests extended-hours ticks on 1D so live Pre-Market/After-Hours quotes remain available even if v7 quote fails.
    /// `YahooFinanceClient.decodeChartResponse` still filters plotted 1D chart points strictly to Regular Trading Hours.
    var includePrePost: Bool {
        self == .oneDay
    }

    var changePeriodLabel: String {
        switch self {
        case .oneDay: return "Today"
        case .fiveDays: return "Past Week"
        case .oneMonth: return "Past Month"
        case .threeMonths: return "Past 3 Months"
        case .sixMonths: return "Past 6 Months"
        case .ytd: return "Year to Date"
        case .oneYear: return "Past Year"
        case .all: return "All Time"
        }
    }

    var cacheTTL: TimeInterval {
        switch self {
        case .oneDay: return 45
        case .fiveDays, .oneMonth, .threeMonths: return 180
        case .sixMonths, .ytd, .oneYear, .all: return 600
        }
    }
}

enum FinanceMarketSessionState: String, Equatable, Sendable {
    case preMarket
    case regular
    case afterHours
    case closed

    var isExtendedOrClosed: Bool {
        self != .regular
    }

    var badgeTitle: String? {
        switch self {
        case .preMarket: return "Pre-Market"
        case .regular: return nil
        case .afterHours: return "After Hours"
        case .closed: return "Closed"
        }
    }

    var compactBadge: String? {
        switch self {
        case .preMarket: return "PM"
        case .afterHours: return "AH"
        case .regular, .closed: return nil
        }
    }

    static func resolve(
        marketState rawState: String?,
        preStart: Int? = nil,
        preEnd: Int? = nil,
        regularStart: Int? = nil,
        regularEnd: Int? = nil,
        postStart: Int? = nil,
        postEnd: Int? = nil,
        now: Date = Date()
    ) -> FinanceMarketSessionState {
        if let state = rawState?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !state.isEmpty {
            switch state {
            case "PRE", "PREPRE":
                return .preMarket
            case "REGULAR":
                return .regular
            case "POST", "POSTPOST":
                return .afterHours
            case "CLOSED":
                return .closed
            default:
                break
            }
        }

        let nowTs = Int(now.timeIntervalSince1970)
        if let regularStart, let regularEnd, nowTs >= regularStart, nowTs < regularEnd {
            return .regular
        }
        if let preStart, let preEnd, nowTs >= preStart, nowTs < preEnd {
            return .preMarket
        }
        if let postStart, let postEnd, nowTs >= postStart, nowTs < postEnd {
            return .afterHours
        }
        if regularStart != nil || preStart != nil || postStart != nil {
            return .closed
        }
        return .regular
    }
}

struct FinanceExtendedHoursQuote: Equatable, Sendable {
    let label: String
    let compactBadge: String
    let price: Double
    let change: Double
    let changePercent: Double
}

struct FinanceQuote: Equatable, Sendable {
    let symbol: String
    let price: Double
    let previousClose: Double
    let change: Double
    let changePercent: Double
    let name: String
    let currency: String
    let exchangeTimezoneName: String
    let marketState: FinanceMarketSessionState
    let preMarketPrice: Double?
    let preMarketChange: Double?
    let preMarketChangePercent: Double?
    let preMarketTime: Int?
    let postMarketPrice: Double?
    let postMarketChange: Double?
    let postMarketChangePercent: Double?
    let postMarketTime: Int?
    let dayOpen: Double?
    let dayHigh: Double?
    let dayLow: Double?
    let volume: Double?
    let fiftyTwoWeekHigh: Double?
    let fiftyTwoWeekLow: Double?

    var isAfterHours: Bool {
        marketState.isExtendedOrClosed
    }

    var exchangeTimeZone: TimeZone {
        TimeZone(identifier: exchangeTimezoneName) ?? TimeZone(identifier: "America/New_York") ?? .current
    }

    var activeExtendedQuote: FinanceExtendedHoursQuote? {
        switch marketState {
        case .regular:
            return nil
        case .preMarket:
            guard let pre = preMarketPrice, pre > 0 else { return nil }
            let delta = preMarketChange ?? (pre - price)
            let pct = preMarketChangePercent ?? (price > 0 ? (delta / price) * 100.0 : 0)
            return FinanceExtendedHoursQuote(
                label: "Pre-Market",
                compactBadge: "PM",
                price: pre,
                change: delta,
                changePercent: pct
            )
        case .afterHours:
            guard let post = postMarketPrice, post > 0 else { return nil }
            let delta = postMarketChange ?? (post - price)
            let pct = postMarketChangePercent ?? (price > 0 ? (delta / price) * 100.0 : 0)
            return FinanceExtendedHoursQuote(
                label: "After Hours",
                compactBadge: "AH",
                price: post,
                change: delta,
                changePercent: pct
            )
        case .closed:
            let hasPre = (preMarketPrice ?? 0) > 0
            let hasPost = (postMarketPrice ?? 0) > 0
            if hasPre && (!hasPost || (preMarketTime ?? 0) > (postMarketTime ?? 0)) {
                let pre = preMarketPrice!
                let delta = preMarketChange ?? (pre - price)
                let pct = preMarketChangePercent ?? (price > 0 ? (delta / price) * 100.0 : 0)
                return FinanceExtendedHoursQuote(
                    label: "Pre-Market",
                    compactBadge: "PM",
                    price: pre,
                    change: delta,
                    changePercent: pct
                )
            }
            if hasPost {
                let post = postMarketPrice!
                let delta = postMarketChange ?? (post - price)
                let pct = postMarketChangePercent ?? (price > 0 ? (delta / price) * 100.0 : 0)
                return FinanceExtendedHoursQuote(
                    label: "After Hours",
                    compactBadge: "AH",
                    price: post,
                    change: delta,
                    changePercent: pct
                )
            }
            return nil
        }
    }

    func mergingExtendedAndSession(from newer: FinanceQuote?) -> FinanceQuote {
        guard let newer else { return self }
        let resolvedState: FinanceMarketSessionState
        if newer.marketState != .regular || marketState == .regular {
            resolvedState = newer.marketState != .closed || marketState == .closed ? newer.marketState : marketState
        } else {
            resolvedState = marketState
        }

        let useNewerPre: Bool = {
            guard (newer.preMarketPrice ?? 0) > 0 else { return false }
            guard (preMarketPrice ?? 0) > 0 else { return true }
            return (newer.preMarketTime ?? Int.max) >= (preMarketTime ?? 0)
        }()

        let useNewerPost: Bool = {
            guard (newer.postMarketPrice ?? 0) > 0 else { return false }
            guard (postMarketPrice ?? 0) > 0 else { return true }
            return (newer.postMarketTime ?? Int.max) >= (postMarketTime ?? 0)
        }()

        let resolvedPrice = newer.price > 0 ? newer.price : price
        let resolvedPrevClose = newer.previousClose > 0 ? newer.previousClose : previousClose
        let resolvedChange = newer.price > 0 ? newer.change : change
        let resolvedChangePercent = newer.price > 0 ? newer.changePercent : changePercent

        return FinanceQuote(
            symbol: symbol,
            price: resolvedPrice,
            previousClose: resolvedPrevClose,
            change: resolvedChange,
            changePercent: resolvedChangePercent,
            name: newer.name != newer.symbol ? newer.name : name,
            currency: !newer.currency.isEmpty ? newer.currency : currency,
            exchangeTimezoneName: !newer.exchangeTimezoneName.isEmpty ? newer.exchangeTimezoneName : exchangeTimezoneName,
            marketState: resolvedState,
            preMarketPrice: useNewerPre ? newer.preMarketPrice : preMarketPrice,
            preMarketChange: useNewerPre ? (newer.preMarketChange ?? preMarketChange) : preMarketChange,
            preMarketChangePercent: useNewerPre ? (newer.preMarketChangePercent ?? preMarketChangePercent) : preMarketChangePercent,
            preMarketTime: useNewerPre ? (newer.preMarketTime ?? preMarketTime) : preMarketTime,
            postMarketPrice: useNewerPost ? newer.postMarketPrice : postMarketPrice,
            postMarketChange: useNewerPost ? (newer.postMarketChange ?? postMarketChange) : postMarketChange,
            postMarketChangePercent: useNewerPost ? (newer.postMarketChangePercent ?? postMarketChangePercent) : postMarketChangePercent,
            postMarketTime: useNewerPost ? (newer.postMarketTime ?? postMarketTime) : postMarketTime,
            dayOpen: newer.dayOpen ?? dayOpen,
            dayHigh: newer.dayHigh ?? dayHigh,
            dayLow: newer.dayLow ?? dayLow,
            volume: newer.volume ?? volume,
            fiftyTwoWeekHigh: newer.fiftyTwoWeekHigh ?? fiftyTwoWeekHigh,
            fiftyTwoWeekLow: newer.fiftyTwoWeekLow ?? fiftyTwoWeekLow
        )
    }
}

struct FinanceChartPoint: Identifiable, Equatable, Sendable {
    let id: Int
    let date: Date
    let close: Double
    let open: Double?
    let high: Double?
    let low: Double?
    let volume: Double
}

struct FinanceChartSeries: Equatable, Sendable {
    let symbol: String
    let timeframe: FinanceTimeframe
    let points: [FinanceChartPoint]
    let previousClose: Double?
    let chartPreviousClose: Double?
    let exchangeTimezoneName: String
    let currency: String
    let regularMarketPrice: Double

    var exchangeTimeZone: TimeZone {
        TimeZone(identifier: exchangeTimezoneName) ?? TimeZone(identifier: "America/New_York") ?? .current
    }

    var baselinePrice: Double {
        if timeframe == .oneDay {
            return previousClose ?? chartPreviousClose ?? points.first?.close ?? regularMarketPrice
        }
        return points.first?.close ?? chartPreviousClose ?? previousClose ?? regularMarketPrice
    }

    func changeSummary(for hoveredPoint: FinanceChartPoint? = nil) -> (price: Double, delta: Double, percent: Double, isPositive: Bool) {
        let targetPrice = hoveredPoint?.close ?? (timeframe == .oneDay ? regularMarketPrice : (points.last?.close ?? regularMarketPrice))
        let base = baselinePrice
        let delta = targetPrice - base
        let percent = base > 0 ? (delta / base) * 100.0 : 0
        return (targetPrice, delta, percent, delta >= 0)
    }
}

struct FinanceFundamentals: Equatable, Sendable {
    let open: Double?
    let high: Double?
    let low: Double?
    let volume: Double?
    let peRatio: Double?
    let marketCap: Double?
    let fiftyTwoWeekHigh: Double?
    let fiftyTwoWeekLow: Double?
    let averageVolume: Double?
    let dividendYield: Double?
    let beta: Double?
    let eps: Double?
    let upcomingEarningsDate: Date?

    static let empty = FinanceFundamentals(
        open: nil,
        high: nil,
        low: nil,
        volume: nil,
        peRatio: nil,
        marketCap: nil,
        fiftyTwoWeekHigh: nil,
        fiftyTwoWeekLow: nil,
        averageVolume: nil,
        dividendYield: nil,
        beta: nil,
        eps: nil,
        upcomingEarningsDate: nil
    )

    func earningsDateWithin30Days(now: Date = Date()) -> Date? {
        guard let upcomingEarningsDate else { return nil }
        let startOfToday = Calendar.current.startOfDay(for: now)
        guard upcomingEarningsDate >= startOfToday,
              let cutoff = Calendar.current.date(byAdding: .day, value: 30, to: startOfToday),
              upcomingEarningsDate <= cutoff else {
            return nil
        }
        return upcomingEarningsDate
    }

    func merging(_ other: FinanceFundamentals?) -> FinanceFundamentals {
        guard let other else { return self }
        return FinanceFundamentals(
            open: open ?? other.open,
            high: high ?? other.high,
            low: low ?? other.low,
            volume: volume ?? other.volume,
            peRatio: peRatio ?? other.peRatio,
            marketCap: marketCap ?? other.marketCap,
            fiftyTwoWeekHigh: fiftyTwoWeekHigh ?? other.fiftyTwoWeekHigh,
            fiftyTwoWeekLow: fiftyTwoWeekLow ?? other.fiftyTwoWeekLow,
            averageVolume: averageVolume ?? other.averageVolume,
            dividendYield: dividendYield ?? other.dividendYield,
            beta: beta ?? other.beta,
            eps: eps ?? other.eps,
            upcomingEarningsDate: upcomingEarningsDate ?? other.upcomingEarningsDate
        )
    }

    func merging(quote: FinanceQuote?) -> FinanceFundamentals {
        guard let quote else { return self }
        return FinanceFundamentals(
            open: open ?? quote.dayOpen,
            high: high ?? quote.dayHigh,
            low: low ?? quote.dayLow,
            volume: volume ?? quote.volume,
            peRatio: peRatio,
            marketCap: marketCap,
            fiftyTwoWeekHigh: fiftyTwoWeekHigh ?? quote.fiftyTwoWeekHigh,
            fiftyTwoWeekLow: fiftyTwoWeekLow ?? quote.fiftyTwoWeekLow,
            averageVolume: averageVolume,
            dividendYield: dividendYield,
            beta: beta,
            eps: eps,
            upcomingEarningsDate: upcomingEarningsDate
        )
    }
}

struct FinanceSymbolSearchResult: Identifiable, Equatable, Sendable {
    let symbol: String
    let shortName: String
    let exchange: String
    let quoteType: String

    var id: String { symbol }
}

// MARK: - Portfolio Metrics

struct FinancePositionMetrics: Equatable, Sendable {
    let symbol: String
    let shares: Double
    let averagePrice: Double
    let costBasis: Double
    let marketValue: Double
    let unrealizedPL: Double
    let unrealizedPLPercent: Double
    let realizedPL: Double
    let dailyPL: Double
    let dailyPLPercent: Double
    let totalNetLiquidation: Double
    let netLiquidationPercent: Double
    let holdingPeriodText: String?

    var isHeld: Bool {
        shares > 0 || abs(realizedPL) > 0.0001
    }

    static func effectiveAveragePrice(
        for symbol: String,
        shares: Double,
        settings: Settings
    ) -> Double {
        if let avg = settings.financeAveragePrices[symbol], avg > 0 {
            return avg
        }
        if shares > 0, let legacyInvested = settings.financeInvested[symbol], legacyInvested > 0 {
            return legacyInvested / shares
        }
        return 0
    }

    static func allPortfolioSymbols(settings: Settings) -> [String] {
        Array(
            Set(settings.financeFavoriteSymbols.map { $0.uppercased() })
                .union(settings.financeShares.filter { $0.value > 0 }.keys.map { $0.uppercased() })
        ).sorted()
    }

    static func totalNetLiquidation(
        settings: Settings,
        quotes: [String: FinanceQuote]
    ) -> Double {
        let allSymbols = Set(settings.financeFavoriteSymbols.map { $0.uppercased() })
            .union(settings.financeShares.keys.map { $0.uppercased() })

        var positionsTotal: Double = 0
        for symbol in allSymbols {
            let shares = settings.financeShares[symbol] ?? 0
            guard shares > 0 else { continue }
            if let livePrice = quotes[symbol]?.price, livePrice > 0 {
                positionsTotal += shares * livePrice
            } else {
                let avg = effectiveAveragePrice(for: symbol, shares: shares, settings: settings)
                positionsTotal += shares * avg
            }
        }
        return settings.financeCashBalance + positionsTotal
    }

    static func totalDailyPL(
        settings: Settings,
        quotes: [String: FinanceQuote]
    ) -> (amount: Double, percent: Double) {
        let allSymbols = Set(settings.financeFavoriteSymbols.map { $0.uppercased() })
            .union(settings.financeShares.keys.map { $0.uppercased() })

        var totalDaily = 0.0
        var totalPrevValue = 0.0
        for symbol in allSymbols {
            let shares = settings.financeShares[symbol] ?? 0
            guard shares > 0, let quote = quotes[symbol], quote.price > 0 else { continue }
            let prev = quote.previousClose > 0 ? quote.previousClose : quote.price
            totalDaily += shares * (quote.price - prev)
            totalPrevValue += shares * prev
        }
        let pct = totalPrevValue > 0 ? (totalDaily / totalPrevValue) * 100.0 : 0
        return (totalDaily, pct)
    }

    static func calculate(
        symbol: String,
        settings: Settings,
        quotes: [String: FinanceQuote],
        fallbackPrice: Double? = nil,
        fallbackPreviousClose: Double? = nil,
        referenceDate: Date = Date()
    ) -> FinancePositionMetrics? {
        let normalizedSymbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let shares = settings.financeShares[normalizedSymbol] ?? 0
        let realized = settings.financeRealizedPL[normalizedSymbol] ?? 0
        let legacyInvested = settings.financeInvested[normalizedSymbol] ?? 0

        guard shares > 0 || abs(realized) > 0.0001 || legacyInvested > 0 else {
            return nil
        }

        let avgPrice = effectiveAveragePrice(for: normalizedSymbol, shares: shares, settings: settings)
        let costBasis = shares > 0 ? (shares * avgPrice) : legacyInvested

        let quote = quotes[normalizedSymbol]
        let currentPrice = quote?.price ?? fallbackPrice ?? avgPrice
        let prevClose = quote?.previousClose ?? fallbackPreviousClose ?? currentPrice

        let marketValue = shares * currentPrice
        let unrealizedPL = shares > 0 ? (marketValue - costBasis) : 0
        let unrealizedPLPercent = costBasis > 0 ? (unrealizedPL / costBasis) * 100.0 : 0

        let dailyPL = shares * (currentPrice - prevClose)
        let dailyPLPercent = prevClose > 0 ? ((currentPrice - prevClose) / prevClose) * 100.0 : (quote?.changePercent ?? 0)

        let netLiq = totalNetLiquidation(settings: settings, quotes: quotes)
        let netLiqPercent = netLiq > 0 ? (marketValue / netLiq) * 100.0 : 0

        let holdingPeriod = settings.financeInvestmentStartDates[normalizedSymbol].map {
            FinanceFormatting.holdingDuration(from: $0, to: referenceDate)
        }

        return FinancePositionMetrics(
            symbol: normalizedSymbol,
            shares: shares,
            averagePrice: avgPrice,
            costBasis: costBasis,
            marketValue: marketValue,
            unrealizedPL: unrealizedPL,
            unrealizedPLPercent: unrealizedPLPercent,
            realizedPL: realized,
            dailyPL: dailyPL,
            dailyPLPercent: dailyPLPercent,
            totalNetLiquidation: netLiq,
            netLiquidationPercent: netLiqPercent,
            holdingPeriodText: holdingPeriod
        )
    }
}

// MARK: - Chart Reference Helpers

enum FinanceChartGeometry {
    /// Returns true only when `avgPrice` sits within the visible range (+/- 10% buffer)
    /// so the breakeven line never stretches or flattens the chart Y-axis.
    static func shouldShowAvgCostLine(avgPrice: Double, minPrice: Double, maxPrice: Double) -> Bool {
        guard avgPrice > 0, minPrice.isFinite, maxPrice.isFinite else { return false }
        let span = max(0.01, maxPrice - minPrice)
        let buffer = span * 0.10
        return avgPrice >= (minPrice - buffer) && avgPrice <= (maxPrice + buffer)
    }
}

// MARK: - News Models & Relevance/Catalyst Ranker

enum FinanceNewsCatalyst: String, Equatable, Sendable, CaseIterable {
    case breaking = "Breaking"
    case earnings = "Earnings"
    case catalyst = "Catalyst"
    case analyst = "Analyst"
    case flows = "Flows"
    case macro = "Macro"
    case market = "Market"
}

struct FinanceNewsItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let publisher: String
    let link: URL
    let publishedAt: Date
    let relatedTickers: [String]
    let catalystTag: FinanceNewsCatalyst
    let relevanceScore: Double
}

enum FinanceNewsRanker {
    private static let reputablePublishers: [String] = [
        "reuters", "bloomberg", "wall street journal", "wsj", "cnbc",
        "financial times", "barron's", "barrons", "marketwatch", "yahoo finance", "associated press"
    ]

    private static let downrankedPublishersAndPhrases: [String] = [
        "motley fool", "3 stocks to buy", "stocks to buy instead", "should you buy",
        "better buy", "if you invested", "millionaire", "here's why", "top 3", "top 5", "best stocks"
    ]

    private static let breakingKeywords: [String] = [
        "breaking", "exclusive", "urgent", "just in", "alert"
    ]

    private static let earningsKeywords: [String] = [
        "earnings", "eps", "revenue", "guidance", "outlook", "quarter", "quarterly",
        "q1", "q2", "q3", "q4", "results", "beat", "miss", "10-q", "10-k", "cfo", "ceo"
    ]

    private static let analystKeywords: [String] = [
        "upgrade", "downgrade", "price target", "rating", "overweight", "underweight",
        "outperform", "underperform", "buy rating", "sell rating", "analyst", "coverage",
        "initiated", "institutional rating", "institutional target"
    ]

    private static let flowsKeywords: [String] = [
        "holdings", "holding", "inflow", "inflows", "outflow", "outflows", "rebalance", "rebalancing",
        "fund flow", "aum", "expense ratio", "stake", "buys shares", "sells shares", "bought shares", "sold shares",
        "etf", "index fund", "allocation", "trims", "adds", "position", "assets under management", "dividend", "distribution"
    ]

    private static let macroKeywords: [String] = [
        "fed", "federal reserve", "fomc", "interest rate", "interest rates", "rate cut", "rate hike",
        "inflation", "cpi", "pce", "ppi", "gdp", "treasury", "yields", "payroll", "jobs report",
        "tariff", "tariffs", "recession", "central bank", "s&p 500", "nasdaq", "dow", "sector", "macro"
    ]

    private static let catalystKeywords: [String] = [
        "sec", "filing", "8-k", "export", "regulation", "regulatory", "antitrust",
        "doj", "ftc", "merger", "acquire", "acquisition", "m&a", "partnership", "deal",
        "launch", "launches", "chip", "blackwell", "rubin", "fda", "milestone", "ai"
    ]

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "into", "over", "after",
        "before", "amid", "as", "on", "in", "to", "of", "at", "by", "is", "are", "was", "a", "an"
    ]

    static func rank(
        candidates: [(id: String, title: String, publisher: String, link: URL, publishedAt: Date, relatedTickers: [String])],
        symbol: String,
        companyName: String?,
        assumeSymbolScoped: Bool = false,
        now: Date = Date(),
        limit: Int = 4
    ) -> [FinanceNewsItem] {
        let normSymbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleanCompany = companyName?
            .replacingOccurrences(of: ", Inc.", with: "")
            .replacingOccurrences(of: " Inc.", with: "")
            .replacingOccurrences(of: " Corporation", with: "")
            .replacingOccurrences(of: " Corp.", with: "")
            .replacingOccurrences(of: " ETF", with: "")
            .replacingOccurrences(of: " Trust", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        var seenNormalizedTitles = Set<String>()
        var acceptedTokenSets: [Set<String>] = []
        var scored: [FinanceNewsItem] = []

        for item in candidates {
            let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else { continue }

            let normalizedTitleKey = normalizeTitleForDedupe(trimmedTitle)
            guard !normalizedTitleKey.isEmpty,
                  seenNormalizedTitles.insert(normalizedTitleKey).inserted else {
                continue
            }

            let titleTokens = significantTokens(from: normalizedTitleKey)
            if isNearDuplicate(tokens: titleTokens, existingSets: acceptedTokenSets) {
                continue
            }

            let lowerTitle = trimmedTitle.lowercased()
            let lowerPublisher = item.publisher.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let upperTickers = item.relatedTickers.map { $0.uppercased() }

            let tickerMatch = upperTickers.contains(normSymbol)
            let titleMentionsSymbol = containsWord(normSymbol.lowercased(), in: lowerTitle)
            let titleMentionsCompany = (cleanCompany?.count ?? 0) >= 3 && lowerTitle.contains(cleanCompany!)

            if !assumeSymbolScoped && !tickerMatch && !titleMentionsSymbol && !titleMentionsCompany {
                continue
            }

            var score: Double = 0
            if tickerMatch { score += 4.0 }
            if titleMentionsSymbol { score += 3.0 }
            if titleMentionsCompany { score += 2.5 }

            let ageHours = max(0, now.timeIntervalSince(item.publishedAt) / 3600.0)
            if ageHours < 2.0 {
                score += 4.5
            } else if ageHours < 12.0 {
                score += 2.5
            } else if ageHours < 48.0 {
                score += 1.0
            } else if ageHours > 168.0 {
                score -= 2.0
            }

            let detectedCatalyst: FinanceNewsCatalyst
            if earningsKeywords.contains(where: { containsPhrase($0, in: lowerTitle) }) {
                score += 4.0
                detectedCatalyst = .earnings
            } else if analystKeywords.contains(where: { containsPhrase($0, in: lowerTitle) }) {
                score += 3.5
                detectedCatalyst = .analyst
            } else if catalystKeywords.contains(where: { containsPhrase($0, in: lowerTitle) }) {
                score += 3.5
                detectedCatalyst = .catalyst
            } else if flowsKeywords.contains(where: { containsPhrase($0, in: lowerTitle) }) {
                score += 3.2
                detectedCatalyst = .flows
            } else if macroKeywords.contains(where: { containsPhrase($0, in: lowerTitle) }) {
                score += 3.0
                detectedCatalyst = .macro
            } else if ageHours < 2.0 || breakingKeywords.contains(where: { containsPhrase($0, in: lowerTitle) }) {
                score += 3.0
                detectedCatalyst = .breaking
            } else {
                detectedCatalyst = .market
            }

            if reputablePublishers.contains(where: { lowerPublisher.contains($0) }) {
                score += 2.5
            }

            if downrankedPublishersAndPhrases.contains(where: { lowerPublisher.contains($0) || lowerTitle.contains($0) }) {
                score -= 7.0
            }

            acceptedTokenSets.append(titleTokens)
            scored.append(
                FinanceNewsItem(
                    id: item.id,
                    title: trimmedTitle,
                    publisher: item.publisher.isEmpty ? "Yahoo Finance" : item.publisher,
                    link: item.link,
                    publishedAt: item.publishedAt,
                    relatedTickers: upperTickers,
                    catalystTag: detectedCatalyst,
                    relevanceScore: score
                )
            )
        }

        return Array(
            scored.sorted {
                if abs($0.relevanceScore - $1.relevanceScore) > 0.01 {
                    return $0.relevanceScore > $1.relevanceScore
                }
                return $0.publishedAt > $1.publishedAt
            }
            .prefix(limit)
        )
    }

    private static func normalizeTitleForDedupe(_ title: String) -> String {
        var working = title.lowercased()
        for separator in [" - ", " | "] {
            if let range = working.range(of: separator, options: .backwards) {
                let suffix = working[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !suffix.isEmpty && suffix.count <= 32 {
                    working = String(working[..<range.lowerBound])
                    break
                }
            }
        }
        let cleanedScalars = working.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(cleanedScalars)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func significantTokens(from normalized: String) -> Set<String> {
        Set(
            normalized
                .split(separator: " ")
                .map(String.init)
                .filter { $0.count > 1 && !stopWords.contains($0) }
        )
    }

    private static func isNearDuplicate(tokens: Set<String>, existingSets: [Set<String>]) -> Bool {
        guard tokens.count >= 4 else { return false }
        for existing in existingSets where existing.count >= 4 {
            let intersectionCount = tokens.intersection(existing).count
            let minCount = min(tokens.count, existing.count)
            if Double(intersectionCount) / Double(minCount) >= 0.80 {
                return true
            }
        }
        return false
    }

    private static func containsWord(_ word: String, in text: String) -> Bool {
        guard !word.isEmpty else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: word)
        return text.range(of: "\\b\(escaped)\\b", options: .regularExpression) != nil
    }

    private static func containsPhrase(_ phrase: String, in text: String) -> Bool {
        if phrase.contains(" ") || phrase.contains("&") || phrase.contains("-") {
            return text.contains(phrase)
        }
        return containsWord(phrase, in: text)
    }
}

// MARK: - Formatting Helpers

enum FinanceFormatting {
    static let privacyMask = "••••"

    private static let twoDecimalCurrencyFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencySymbol = "$"
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    private static let fourDecimalCurrencyFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencySymbol = "$"
        formatter.minimumFractionDigits = 4
        formatter.maximumFractionDigits = 4
        return formatter
    }()

    private static let twoDecimalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    static func usesSubDollarPrecision(referencePrice: Double) -> Bool {
        let absPrice = abs(referencePrice)
        return absPrice > 0 && absPrice < 1.0
    }

    static func currency(_ value: Double, signed: Bool = false, referencePrice: Double? = nil) -> String {
        let subDollar = referencePrice.map(usesSubDollarPrecision) ?? false
        let formatter = subDollar ? fourDecimalCurrencyFormatter : twoDecimalCurrencyFormatter
        let absVal = abs(value)
        let absFormatted = formatter.string(from: NSNumber(value: absVal))
            ?? String(format: subDollar ? "$%.4f" : "$%.2f", absVal)
        if signed {
            if value > 0.00001 { return "+\(absFormatted)" }
            if value < -0.00001 { return "-\(absFormatted)" }
            return absFormatted
        }
        return value < -0.00001 ? "-\(absFormatted)" : absFormatted
    }

    static func price(_ value: Double) -> String {
        currency(value, signed: false, referencePrice: value)
    }

    static func plainPrice(_ value: Double) -> String {
        if usesSubDollarPrecision(referencePrice: value) {
            return String(format: "%.4f", value)
        }
        return twoDecimalFormatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    /// Formats a price delta consistently with the asset's price precision (2 decimals when price >= $1.00).
    static func signedDelta(_ value: Double, referencePrice: Double) -> String {
        let subDollar = usesSubDollarPrecision(referencePrice: referencePrice)
        let absVal = abs(value)
        let formatted: String
        if subDollar {
            formatted = String(format: "%.4f", absVal)
        } else {
            formatted = twoDecimalFormatter.string(from: NSNumber(value: absVal)) ?? String(format: "%.2f", absVal)
        }
        if value > 0.00001 { return "+\(formatted)" }
        if value < -0.00001 { return "-\(formatted)" }
        return formatted
    }

    static func percent(_ value: Double, signed: Bool = true) -> String {
        if signed {
            if value > 0.00001 { return String(format: "+%.2f%%", value) }
            if value < -0.00001 { return String(format: "-%.2f%%", abs(value)) }
        }
        return String(format: "%.2f%%", value)
    }

    static func shares(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.0001 {
            return String(Int(value.rounded()))
        }
        let formatted = String(format: "%.4f", value)
        return formatted
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
    }

    static func compactNumber(_ value: Double) -> String {
        let absVal = abs(value)
        let sign = value < 0 ? "-" : ""
        switch absVal {
        case 1_000_000_000_000...:
            return String(format: "%@%.2fT", sign, absVal / 1_000_000_000_000)
        case 1_000_000_000...:
            return String(format: "%@%.2fB", sign, absVal / 1_000_000_000)
        case 1_000_000...:
            return String(format: "%@%.2fM", sign, absVal / 1_000_000)
        case 1_000...:
            return String(format: "%@%.1fK", sign, absVal / 1_000)
        default:
            return String(format: "%@%.0f", sign, absVal)
        }
    }

    static func compactCurrency(_ value: Double) -> String {
        let absVal = abs(value)
        let sign = value < 0 ? "-" : ""
        return "\(sign)$\(compactNumber(absVal))"
    }

    static func holdingDuration(from startDate: Date, to endDate: Date = Date()) -> String {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let end = calendar.startOfDay(for: endDate)
        let components = calendar.dateComponents([.year, .month, .day], from: start, to: end)
        let years = max(0, components.year ?? 0)
        let months = max(0, components.month ?? 0)
        let days = max(0, components.day ?? 0)
        if years > 0 {
            return months > 0 ? "\(years)y \(months)mo" : "\(years)y"
        }
        if months > 0 {
            return "\(months)mo"
        }
        if days > 0 {
            return "\(days)d"
        }
        return "Today"
    }

    static func axisLabel(for date: Date, timeframe: FinanceTimeframe, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        switch timeframe {
        case .oneDay:
            formatter.dateFormat = "HH:mm"
        case .fiveDays:
            formatter.dateFormat = "MMM d"
        case .oneMonth:
            formatter.dateFormat = "d"
        case .threeMonths, .sixMonths, .ytd:
            formatter.dateFormat = "MMM d"
        case .oneYear:
            formatter.dateFormat = "MMM"
        case .all:
            formatter.dateFormat = "yyyy"
        }
        return formatter.string(from: date)
    }

    static func hoverTimestamp(for date: Date, timeframe: FinanceTimeframe, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        switch timeframe {
        case .oneDay:
            formatter.dateFormat = "HH:mm"
        case .fiveDays, .oneMonth, .threeMonths:
            formatter.dateFormat = "MMM d, HH:mm"
        case .sixMonths, .ytd, .oneYear, .all:
            formatter.dateFormat = "MMM d, yyyy"
        }
        return formatter.string(from: date)
    }

    static func rangeTimestamp(from startDate: Date, to endDate: Date, timeframe: FinanceTimeframe, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let sameDay = calendar.isDate(startDate, inSameDayAs: endDate)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone

        switch timeframe {
        case .oneDay, .fiveDays, .oneMonth, .threeMonths:
            if sameDay {
                formatter.dateFormat = "MMM d, HH:mm"
                let left = formatter.string(from: startDate)
                formatter.dateFormat = "HH:mm"
                let right = formatter.string(from: endDate)
                return "\(left) – \(right)"
            } else {
                formatter.dateFormat = "MMM d, HH:mm"
                return "\(formatter.string(from: startDate)) – \(formatter.string(from: endDate))"
            }
        case .sixMonths, .ytd, .oneYear, .all:
            formatter.dateFormat = "MMM d, yyyy"
            return "\(formatter.string(from: startDate)) – \(formatter.string(from: endDate))"
        }
    }

    static func relativeNewsAge(from date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }

    static func earningsBadgeDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }
}
