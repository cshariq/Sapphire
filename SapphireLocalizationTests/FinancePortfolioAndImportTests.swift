//
//  FinancePortfolioAndImportTests.swift
//  SapphireTests
//

import Foundation
import Testing
@testable import Sapphire

@Suite("Finance Portfolio, Import & Chart Tests")
struct FinancePortfolioAndImportTests {

    // MARK: - 1. Migration & Share-Based Portfolio Calculations

    @Test func legacyAmountInvestedMigratesIntoAveragePriceWithoutLoss() {
        var settings = Settings()
        settings.financeShares = ["AAPL": 10, "MSFT": 0]
        settings.financeInvested = ["AAPL": 1500, "MSFT": 800]

        settings.migrateLegacyFinancePortfolioIfNeeded()

        #expect(abs((settings.financeAveragePrices["AAPL"] ?? 0) - 150) < 0.0001)
        #expect(settings.financeInvested["AAPL"] == nil)
        // Position without shares keeps legacy invested untouched instead of dividing by zero.
        #expect(settings.financeInvested["MSFT"] == 800)
        #expect(settings.financeAveragePrices["MSFT"] == nil)
    }

    @Test func portfolioMetricsCalculateCostBasisDailyPLAndNetLiqAccurately() {
        var settings = Settings()
        settings.financeFavoriteSymbols = ["AAPL", "NVDA"]
        settings.financeShares = ["AAPL": 10, "NVDA": 5]
        settings.financeAveragePrices = ["AAPL": 150, "NVDA": 100]
        settings.financeRealizedPL = ["AAPL": 225]
        settings.financeCashBalance = 500
        settings.financeInvestmentStartDates = ["AAPL": Date().addingTimeInterval(-86400 * 40)]

        let quotes: [String: FinanceQuote] = [
            "AAPL": makeTestQuote(
                symbol: "AAPL",
                price: 200,
                previousClose: 190,
                change: 10,
                changePercent: 5.263,
                name: "Apple Inc.",
                dayOpen: 192,
                dayHigh: 202,
                dayLow: 191,
                volume: 50_000_000,
                fiftyTwoWeekHigh: 210,
                fiftyTwoWeekLow: 140
            ),
            "NVDA": makeTestQuote(
                symbol: "NVDA",
                price: 120,
                previousClose: 125,
                change: -5,
                changePercent: -4.0,
                name: "NVIDIA",
                dayOpen: 124,
                dayHigh: 126,
                dayLow: 119,
                volume: 40_000_000,
                fiftyTwoWeekHigh: 140,
                fiftyTwoWeekLow: 80
            )
        ]

        // NetLiq = 500 cash + (10 * 200) + (5 * 120) = 3100
        let netLiq = FinancePositionMetrics.totalNetLiquidation(settings: settings, quotes: quotes)
        #expect(abs(netLiq - 3100) < 0.0001)

        let apple = FinancePositionMetrics.calculate(symbol: "AAPL", settings: settings, quotes: quotes)
        #expect(apple != nil)
        #expect(abs((apple?.costBasis ?? 0) - 1500) < 0.0001) // 10 * 150
        #expect(abs((apple?.marketValue ?? 0) - 2000) < 0.0001) // 10 * 200
        #expect(abs((apple?.unrealizedPL ?? 0) - 500) < 0.0001) // 2000 - 1500
        #expect(abs((apple?.unrealizedPLPercent ?? 0) - (500.0 / 1500.0 * 100.0)) < 0.001)
        #expect(abs((apple?.realizedPL ?? 0) - 225) < 0.0001)
        // Daily P&L uses POS * (currentPrice - previousClose) = 10 * (200 - 190) = 100
        #expect(abs((apple?.dailyPL ?? 0) - 100) < 0.0001)
        #expect(abs((apple?.totalNetLiquidation ?? 0) - 3100) < 0.0001)
        #expect(abs((apple?.netLiquidationPercent ?? 0) - (2000.0 / 3100.0 * 100.0)) < 0.001)
        #expect(apple?.holdingPeriodText != nil)
    }

    // MARK: - 2. Brokerage File Parsers

    @Test func parsesIBKRActivityStatementCSV() throws {
        let csv = """
        Statement,Header,Field Name,Field Value
        Statement,Data,Title,Activity Statement
        Open Positions,Header,DataDiscriminator,Asset Category,Currency,Symbol,Quantity,Mult,Cost Price,Cost Basis,Close Price,Value,Unrealized P&L,Code
        Open Positions,Data,Summary,Stocks,USD,AAPL,15,1,160.25,"2,403.75",195.00,"2,925.00",521.25,
        Open Positions,Data,Lot,Stocks,USD,AAPL,10,1,150.00,"1,500.00",195.00,"1,950.00",450.00,
        Open Positions,Data,Summary,Stocks,USD,MSFT,"8.5",1,380.00,"3,230.00",410.00,"3,485.00",255.00,
        Open Positions,Total,,Stocks,USD,,23.5,,,,"6,410.00",776.25,
        Realized & Unrealized Performance Summary,Header,Asset Category,Symbol,Cost Adj.,Realized S/T Profit,Realized S/T Loss,Realized L/T Profit,Realized L/T Loss,Realized Total
        Realized & Unrealized Performance Summary,Data,Stocks,AAPL,0,420.50,-70.50,0,0,350.00
        Realized & Unrealized Performance Summary,Data,Stocks,NVDA,0,0,0,120.00,0,120.00
        Cash Report,Header,Currency Summary,Currency,Total,Futures,Securities
        Cash Report,Data,Ending Cash,Base Currency Summary,"4,321.50",0,"4,321.50"
        """

        let result = try BrokerageImportParser.parse(data: Data(csv.utf8), fileExtension: "csv")
        #expect(result.format == .ibkrActivityCSV)
        #expect(abs((result.cashBalance ?? 0) - 4321.50) < 0.001)

        let bySymbol = Dictionary(uniqueKeysWithValues: result.positions.map { ($0.symbol, $0) })
        #expect(bySymbol["AAPL"]?.shares == 15)
        #expect(abs((bySymbol["AAPL"]?.averagePrice ?? 0) - 160.25) < 0.001)
        #expect(abs((bySymbol["AAPL"]?.realizedPL ?? 0) - 350.00) < 0.001)
        #expect(bySymbol["MSFT"]?.shares == 8.5)
        #expect(abs((bySymbol["MSFT"]?.averagePrice ?? 0) - 380.00) < 0.001)
        #expect(bySymbol["NVDA"]?.shares == 0)
        #expect(abs((bySymbol["NVDA"]?.realizedPL ?? 0) - 120.00) < 0.001)
    }

    @Test func parsesIBKRFlexQueryXML() throws {
        let xml = """
        <FlexQueryResponse queryName="Portfolio" type="AF">
          <FlexStatements count="1">
            <FlexStatement accountId="U12345">
              <OpenPositions>
                <OpenPosition symbol="AAPL" position="20" costBasisPrice="150.00" costBasisMoney="3000.00" levelOfDetail="SUMMARY" fifoPnlRealized="145.25" />
                <OpenPosition symbol="AAPL" position="10" costBasisPrice="140.00" costBasisMoney="1400.00" levelOfDetail="LOT" />
                <OpenPosition symbol="TSLA" position="4" costBasisPrice="210.00" costBasisMoney="840.00" levelOfDetail="LOT" />
                <OpenPosition symbol="TSLA" position="6" costBasisPrice="260.00" costBasisMoney="1560.00" levelOfDetail="LOT" />
              </OpenPositions>
              <CashReport>
                <CashReportCurrency currency="USD" endingCash="1200.00" />
                <CashReportCurrency currency="BASE_SUMMARY" endingCash="2500.75" />
              </CashReport>
            </FlexStatement>
          </FlexStatements>
        </FlexQueryResponse>
        """

        let result = try BrokerageImportParser.parse(data: Data(xml.utf8), fileExtension: "xml")
        #expect(result.format == .ibkrFlexXML)
        #expect(abs((result.cashBalance ?? 0) - 2500.75) < 0.001)

        let bySymbol = Dictionary(uniqueKeysWithValues: result.positions.map { ($0.symbol, $0) })
        // SUMMARY preferred over LOT for AAPL -> 20 shares, $150 avg
        #expect(bySymbol["AAPL"]?.shares == 20)
        #expect(abs((bySymbol["AAPL"]?.averagePrice ?? 0) - 150) < 0.001)
        #expect(abs((bySymbol["AAPL"]?.realizedPL ?? 0) - 145.25) < 0.001)
        // TSLA aggregated from LOTs -> 10 shares, $2400 total cost -> $240 avg
        #expect(bySymbol["TSLA"]?.shares == 10)
        #expect(abs((bySymbol["TSLA"]?.averagePrice ?? 0) - 240) < 0.001)
    }

    @Test func parsesGenericBrokerageCSV() throws {
        let csv = """
        Ticker,Shares,Cost Basis,Realized P&L
        aapl,10,"$1,550.00",($50.25)
        nvda,"12.5","$1,250.00",$310.00
        CASH,0,$900.00,
        """

        let result = try BrokerageImportParser.parse(data: Data(csv.utf8), fileExtension: "csv")
        #expect(result.format == .genericCSV)
        #expect(abs((result.cashBalance ?? 0) - 900.0) < 0.001)

        let bySymbol = Dictionary(uniqueKeysWithValues: result.positions.map { ($0.symbol, $0) })
        #expect(bySymbol["AAPL"]?.shares == 10)
        #expect(abs((bySymbol["AAPL"]?.averagePrice ?? 0) - 155.0) < 0.001)
        #expect(abs((bySymbol["AAPL"]?.realizedPL ?? 0) - (-50.25)) < 0.001)
        #expect(bySymbol["NVDA"]?.shares == 12.5)
        #expect(abs((bySymbol["NVDA"]?.averagePrice ?? 0) - 100.0) < 0.001)
    }

    // MARK: - 3. Yahoo Timeframes, JSON Decoding & Exchange Timezone Formatting

    @Test func yahooTimeframesMapToDetailedIntervals() {
        #expect(FinanceTimeframe.oneDay.yahooInterval == "1m")
        #expect(FinanceTimeframe.oneDay.includePrePost == true)
        #expect(FinanceTimeframe.fiveDays.yahooInterval == "15m")
        #expect(FinanceTimeframe.fiveDays.includePrePost == false)
        #expect(FinanceTimeframe.oneMonth.yahooInterval == "60m")
        #expect(FinanceTimeframe.threeMonths.yahooInterval == "1h")
        #expect(FinanceTimeframe.sixMonths.yahooInterval == "1d")
        #expect(FinanceTimeframe.ytd.yahooInterval == "1d")
        #expect(FinanceTimeframe.oneYear.yahooInterval == "1d")
        #expect(FinanceTimeframe.all.yahooInterval == "1wk")
    }

    @Test func decodesYahooChartAndQuoteSummaryJSONGracefully() {
        let chartJSON = """
        {
          "chart": {
            "result": [{
              "meta": {
                "symbol": "AAPL",
                "shortName": "Apple Inc.",
                "currency": "USD",
                "exchangeTimezoneName": "America/New_York",
                "regularMarketPrice": 210.50,
                "previousClose": 205.00,
                "chartPreviousClose": 204.00,
                "regularMarketDayHigh": 211.00,
                "regularMarketDayLow": 206.00,
                "regularMarketVolume": 45000000,
                "fiftyTwoWeekHigh": 230.00,
                "fiftyTwoWeekLow": 165.00
              },
              "timestamp": [1700058600, 1700058660],
              "indicators": {
                "quote": [{
                  "open": [206.0, 208.0],
                  "high": [209.0, 211.0],
                  "low": [205.5, 207.5],
                  "close": [208.0, 210.5],
                  "volume": [120000, 185000]
                }]
              }
            }]
          }
        }
        """

        let decoded = FinanceAPIService.decodeChartResponse(Data(chartJSON.utf8), symbol: "AAPL", timeframe: .oneDay)
        #expect(decoded != nil)
        #expect(decoded?.quote.symbol == "AAPL")
        #expect(decoded?.quote.exchangeTimezoneName == "America/New_York")
        #expect(decoded?.series.points.count == 2)
        #expect(decoded?.series.points.last?.volume == 185000)

        let summaryJSON = """
        {
          "quoteSummary": {
            "result": [{
              "summaryDetail": {
                "open": { "raw": 206.25 },
                "dayHigh": { "raw": 211.00 },
                "dayLow": { "raw": 205.80 },
                "volume": { "raw": 45200000 },
                "trailingPE": { "raw": 32.45 },
                "marketCap": { "raw": 3200000000000 },
                "fiftyTwoWeekHigh": { "raw": 230.00 },
                "fiftyTwoWeekLow": { "raw": 165.00 },
                "averageVolume": { "raw": 52000000 },
                "dividendYield": { "raw": 0.0048 },
                "beta": { "raw": 1.24 }
              },
              "defaultKeyStatistics": {
                "trailingEps": { "raw": 6.49 }
              }
            }]
          }
        }
        """
        let fundamentals = FinanceAPIService.decodeQuoteSummary(Data(summaryJSON.utf8))
        #expect(fundamentals != nil)
        #expect(abs((fundamentals?.peRatio ?? 0) - 32.45) < 0.001)
        #expect(abs((fundamentals?.eps ?? 0) - 6.49) < 0.001)
        #expect(abs((fundamentals?.beta ?? 0) - 1.24) < 0.001)
    }

    @Test func chartTimestampsDefaultToDeviceLocalTimeZone() {
        // 2026-12-01 14:30:00 UTC (09:30 EST)
        let sampleDate = Date(timeIntervalSince1970: 1_796_135_400)
        let localFormatter = DateFormatter()
        localFormatter.locale = Locale(identifier: "en_US_POSIX")
        localFormatter.timeZone = .current
        localFormatter.dateFormat = "HH:mm"
        let expectedLocal = localFormatter.string(from: sampleDate)

        #expect(FinanceFormatting.axisLabel(for: sampleDate, timeframe: .oneDay) == expectedLocal)
        #expect(FinanceFormatting.hoverTimestamp(for: sampleDate, timeframe: .oneDay) == expectedLocal)
    }

    @Test func oneDayChartFiltersToRegularMarketHoursOnly() {
        // Pre-market (900), regular open (1000..1500), aftermarket (1600)
        let json = """
        {
          "chart": {
            "result": [{
              "meta": {
                "symbol": "NVDA",
                "currency": "USD",
                "exchangeTimezoneName": "America/New_York",
                "regularMarketPrice": 156.67,
                "previousClose": 152.55,
                "currentTradingPeriod": {
                  "regular": { "start": 1000, "end": 1500 }
                }
              },
              "timestamp": [900, 1000, 1250, 1500, 1600],
              "indicators": {
                "quote": [{
                  "open": [151.0, 157.0, 156.5, 156.7, 156.8],
                  "high": [152.0, 158.0, 157.0, 157.0, 157.0],
                  "low": [150.5, 156.0, 156.0, 156.2, 156.4],
                  "close": [151.5, 157.1, 156.6, 156.67, 156.75],
                  "volume": [1000, 50000, 40000, 60000, 2000]
                }]
              }
            }]
          }
        }
        """

        let decoded = FinanceAPIService.decodeChartResponse(Data(json.utf8), symbol: "NVDA", timeframe: .oneDay)
        #expect(decoded?.series.points.map(\.id) == [1000, 1250, 1500])
        #expect(decoded?.series.points.first?.close == 157.1)
        #expect(decoded?.series.points.last?.close == 156.67)
    }

    @Test func rangeTimestampFormatsSameDayAndMultiDayPeriods() {
        let tz = TimeZone(secondsFromGMT: 9 * 3600)!
        let start = Date(timeIntervalSince1970: 1_796_143_620) // Dec 2, 01:47 +09:00
        let endSameDay = Date(timeIntervalSince1970: 1_796_148_480) // Dec 2, 03:08 +09:00
        let formattedSameDay = FinanceFormatting.rangeTimestamp(from: start, to: endSameDay, timeframe: .oneDay, timeZone: tz)
        #expect(formattedSameDay == "Dec 2, 01:47 – 03:08")
    }

    @Test func marketSessionStateResolvesExtendedHoursAndTradingPeriods() {
        #expect(FinanceMarketSessionState.resolve(marketState: "PRE") == .preMarket)
        #expect(FinanceMarketSessionState.resolve(marketState: "PREPRE") == .preMarket)
        #expect(FinanceMarketSessionState.resolve(marketState: "POST") == .afterHours)
        #expect(FinanceMarketSessionState.resolve(marketState: "POSTPOST") == .afterHours)
        #expect(FinanceMarketSessionState.resolve(marketState: "REGULAR") == .regular)
        #expect(FinanceMarketSessionState.resolve(marketState: "CLOSED") == .closed)

        // Fallback to trading periods when marketState is nil: 4:00-9:30 AM ET resolves .preMarket, never .afterHours
        let preStart = 1_733_130_000
        let regularStart = preStart + 19_800 // +5h30m
        let regularEnd = regularStart + 23_400 // +6h30m
        let postEnd = regularEnd + 14_400 // +4h

        #expect(
            FinanceMarketSessionState.resolve(
                marketState: nil,
                preStart: preStart,
                preEnd: regularStart,
                regularStart: regularStart,
                regularEnd: regularEnd,
                postStart: regularEnd,
                postEnd: postEnd,
                now: Date(timeIntervalSince1970: Double(preStart + 1800))
            ) == .preMarket
        )
        #expect(
            FinanceMarketSessionState.resolve(
                marketState: nil,
                preStart: preStart,
                preEnd: regularStart,
                regularStart: regularStart,
                regularEnd: regularEnd,
                postStart: regularEnd,
                postEnd: postEnd,
                now: Date(timeIntervalSince1970: Double(regularEnd + 1800))
            ) == .afterHours
        )
    }

    @Test func deltaAndCurrencyUseTwoDecimalsForDollarPlusAndFourForSubDollar() {
        #expect(FinanceFormatting.signedDelta(-0.6950, referencePrice: 156.67) == "-0.70")
        #expect(FinanceFormatting.currency(-0.6950, signed: true, referencePrice: 156.67) == "-$0.70")
        #expect(FinanceFormatting.signedDelta(-0.6949, referencePrice: 156.67) == "-0.69")
        #expect(FinanceFormatting.currency(-0.6949, signed: true, referencePrice: 156.67) == "-$0.69")
        #expect(FinanceFormatting.signedDelta(1.2345, referencePrice: 156.67) == "+1.23")

        #expect(FinanceFormatting.signedDelta(-0.0456, referencePrice: 0.45) == "-0.0456")
        #expect(FinanceFormatting.currency(-0.0456, signed: true, referencePrice: 0.45) == "-$0.0456")
    }

    @MainActor
    @Test func liveActivityPayloadAppliesPrivacyMaskModesAndExtendedBadges() {
        let preQuote = makeTestQuote(
            symbol: "NVDA",
            price: 156.67,
            previousClose: 155.00,
            change: 1.67,
            changePercent: 1.0774,
            name: "NVIDIA",
            marketState: .preMarket,
            preMarketPrice: 158.10,
            preMarketChange: 1.43,
            preMarketChangePercent: 0.9127
        )

        var tickerSettings = Settings()
        tickerSettings.financeLiveActivityMode = .tickerPrice
        tickerSettings.financeShowExtendedHoursInNotch = true
        let tickerPayload = FinanceAPIService.shared.makePayload(symbol: "NVDA", index: 0, quote: preQuote, settings: tickerSettings)
        #expect(tickerPayload.price == "$158.10")
        #expect(tickerPayload.sessionBadge == "PM")
        #expect(tickerPayload.closingPrice == "$156.67")
        #expect(tickerPayload.isPrivacyMasked == false)

        let postQuote = makeTestQuote(
            symbol: "AAPL",
            price: 200.00,
            previousClose: 198.00,
            change: 2.00,
            changePercent: 1.01,
            name: "Apple Inc.",
            marketState: .afterHours,
            postMarketPrice: 201.50,
            postMarketChange: 1.50,
            postMarketChangePercent: 0.75
        )
        let postPayload = FinanceAPIService.shared.makePayload(symbol: "AAPL", index: 0, quote: postQuote, settings: tickerSettings)
        #expect(postPayload.sessionBadge == "AH")

        var dailySettings = Settings()
        dailySettings.financeLiveActivityMode = .dailyPL
        dailySettings.financePrivacyMode = true
        let dailyMasked = FinanceAPIService.shared.makePayload(symbol: "NVDA", index: 0, quote: preQuote, settings: dailySettings)
        #expect(dailyMasked.price == FinanceFormatting.privacyMask)
        #expect(dailyMasked.changePercent == "+1.08%")
        #expect(dailyMasked.isPrivacyMasked == true)

        var netLiqSettings = Settings()
        netLiqSettings.financeLiveActivityMode = .portfolioNetLiq
        netLiqSettings.financeCashBalance = 12_345
        netLiqSettings.financePrivacyMode = true
        let netLiqMasked = FinanceAPIService.shared.makePayload(symbol: "NVDA", index: 0, quote: preQuote, settings: netLiqSettings)
        #expect(netLiqMasked.price == FinanceFormatting.privacyMask)
        #expect(netLiqMasked.modeLabel == "NetLiq")
        #expect(netLiqMasked.isPrivacyMasked == true)
    }

    @Test func avgCostLineShowsOnlyWithinTenPercentBufferOfVisibleRange() {
        // Range 100...200 => span 100, 10% buffer => 90...210
        #expect(FinanceChartGeometry.shouldShowAvgCostLine(avgPrice: 150, minPrice: 100, maxPrice: 200) == true)
        #expect(FinanceChartGeometry.shouldShowAvgCostLine(avgPrice: 90, minPrice: 100, maxPrice: 200) == true)
        #expect(FinanceChartGeometry.shouldShowAvgCostLine(avgPrice: 210, minPrice: 100, maxPrice: 200) == true)
        #expect(FinanceChartGeometry.shouldShowAvgCostLine(avgPrice: 89.9, minPrice: 100, maxPrice: 200) == false)
        #expect(FinanceChartGeometry.shouldShowAvgCostLine(avgPrice: 210.1, minPrice: 100, maxPrice: 200) == false)
        #expect(FinanceChartGeometry.shouldShowAvgCostLine(avgPrice: 0, minPrice: 100, maxPrice: 200) == false)
    }

    @Test func newsRankerPrioritizesCatalystsAndReputableSourcesWhileDecodingRSS() {
        let now = Date(timeIntervalSince1970: 1_796_200_000)
        let items = FinanceNewsRanker.rank(
            candidates: [
                (
                    id: "1",
                    title: "3 Stocks to Buy Instead of NVDA Before Tomorrow",
                    publisher: "Motley Fool",
                    link: URL(string: "https://example.com/1")!,
                    publishedAt: now.addingTimeInterval(-600),
                    relatedTickers: ["NVDA"]
                ),
                (
                    id: "2",
                    title: "NVDA Reports Record Q4 Earnings and Strong Guidance",
                    publisher: "Reuters",
                    link: URL(string: "https://example.com/2")!,
                    publishedAt: now.addingTimeInterval(-3600),
                    relatedTickers: ["NVDA"]
                ),
                (
                    id: "3",
                    title: "Unrelated Bond Yield Update",
                    publisher: "Bloomberg",
                    link: URL(string: "https://example.com/3")!,
                    publishedAt: now.addingTimeInterval(-600),
                    relatedTickers: ["TLT"]
                )
            ],
            symbol: "NVDA",
            companyName: "NVIDIA Corporation",
            assumeSymbolScoped: false,
            now: now,
            limit: 4
        )

        #expect(items.count == 2)
        #expect(items.first?.id == "2")
        #expect(items.first?.catalystTag == .earnings)
        #expect(items.last?.id == "1")

        let rssXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <item>
              <title>NVIDIA Announces Major AI Chip Partnership</title>
              <link>https://finance.yahoo.com/news/nvidia-partnership</link>
              <guid>rss-1</guid>
              <pubDate>Wed, 02 Dec 2026 10:00:00 +0000</pubDate>
              <source>CNBC</source>
            </item>
          </channel>
        </rss>
        """
        let decodedRSS = FinanceAPIService.decodeRSSNews(Data(rssXML.utf8), symbol: "NVDA", companyName: "NVIDIA", now: now)
        #expect(decodedRSS.count == 1)
        #expect(decodedRSS.first?.publisher == "CNBC")
        #expect(decodedRSS.first?.catalystTag == .catalyst)
    }

    @Test func chartExtractsPreMarketAndAfterHoursPricesWhileKeepingOneDayPointsRegularOnly() {
        // Simulated pre-market response where meta omits preMarketPrice, so live price comes from pre-market ticks.
        let preMarketChartJSON = """
        {
          "chart": {
            "result": [{
              "meta": {
                "symbol": "NVDA",
                "currency": "USD",
                "exchangeTimezoneName": "America/New_York",
                "marketState": "PRE",
                "regularMarketPrice": 156.67,
                "previousClose": 155.00,
                "currentTradingPeriod": {
                  "pre": { "start": 500, "end": 999 },
                  "regular": { "start": 1000, "end": 1500 },
                  "post": { "start": 1501, "end": 1800 }
                }
              },
              "timestamp": [500, 700, 900],
              "indicators": {
                "quote": [{
                  "open": [157.0, 157.5, 158.0],
                  "high": [157.4, 158.0, 158.6],
                  "low": [156.8, 157.3, 157.9],
                  "close": [157.20, 157.80, 158.40],
                  "volume": [1000, 1200, 1500]
                }]
              }
            }]
          }
        }
        """

        let preDecoded = FinanceAPIService.decodeChartResponse(Data(preMarketChartJSON.utf8), symbol: "NVDA", timeframe: .oneDay)
        #expect(preDecoded != nil)
        #expect(preDecoded?.quote.marketState == .preMarket)
        #expect(abs((preDecoded?.quote.preMarketPrice ?? 0) - 158.40) < 0.0001)
        #expect(abs((preDecoded?.quote.preMarketChange ?? 0) - (158.40 - 156.67)) < 0.0001)
        #expect(abs((preDecoded?.quote.activeExtendedQuote?.price ?? 0) - 158.40) < 0.0001)
        #expect(preDecoded?.quote.activeExtendedQuote?.compactBadge == "PM")
        // Extended-hours ticks must never be plotted on the 1D graph.
        #expect(preDecoded?.series.points.isEmpty == true)

        // Simulated after-hours response with both regular and post-market ticks.
        let postMarketChartJSON = """
        {
          "chart": {
            "result": [{
              "meta": {
                "symbol": "AAPL",
                "currency": "USD",
                "exchangeTimezoneName": "America/New_York",
                "marketState": "POST",
                "regularMarketPrice": 200.00,
                "previousClose": 198.00,
                "currentTradingPeriod": {
                  "pre": { "start": 500, "end": 999 },
                  "regular": { "start": 1000, "end": 1500 },
                  "post": { "start": 1501, "end": 1800 }
                }
              },
              "timestamp": [900, 1000, 1250, 1500, 1600, 1750],
              "indicators": {
                "quote": [{
                  "open": [198.5, 199.0, 199.5, 200.0, 200.5, 201.2],
                  "high": [199.0, 199.5, 200.0, 200.2, 201.0, 201.6],
                  "low": [198.2, 198.8, 199.2, 199.7, 200.3, 201.0],
                  "close": [198.8, 199.2, 199.6, 200.0, 200.8, 201.5],
                  "volume": [500, 50000, 40000, 60000, 1200, 1500]
                }]
              }
            }]
          }
        }
        """

        let postDecoded = FinanceAPIService.decodeChartResponse(Data(postMarketChartJSON.utf8), symbol: "AAPL", timeframe: .oneDay)
        #expect(postDecoded?.quote.marketState == .afterHours)
        #expect(abs((postDecoded?.quote.postMarketPrice ?? 0) - 201.5) < 0.0001)
        #expect(abs((postDecoded?.quote.postMarketChange ?? 0) - 1.5) < 0.0001)
        #expect(postDecoded?.quote.activeExtendedQuote?.compactBadge == "AH")
        #expect(postDecoded?.series.points.map(\.id) == [1000, 1250, 1500])
    }

    @Test func newsDeduplicatesAndRanksUpToFourHeadlinesForStocksAndETFs() {
        let now = Date(timeIntervalSince1970: 1_796_200_000)
        let candidates: [(id: String, title: String, publisher: String, link: URL, publishedAt: Date, relatedTickers: [String])] = [
            (
                id: "1",
                title: "Invesco QQQM ETF Sees Record Weekly Inflows Amid Tech Rebalancing",
                publisher: "Reuters",
                link: URL(string: "https://example.com/1")!,
                publishedAt: now.addingTimeInterval(-10_800),
                relatedTickers: ["QQQM"]
            ),
            (
                id: "1b",
                title: "Invesco QQQM ETF Sees Record Weekly Inflows Amid Tech Rebalancing - Reuters",
                publisher: "Yahoo Finance",
                link: URL(string: "https://example.com/1b")!,
                publishedAt: now.addingTimeInterval(-11_000),
                relatedTickers: ["QQQM"]
            ),
            (
                id: "2",
                title: "QQQM Institutional Holdings Update: Advisor Group Adds New Stake",
                publisher: "MarketWatch",
                link: URL(string: "https://example.com/2")!,
                publishedAt: now.addingTimeInterval(-14_400),
                relatedTickers: ["QQQM"]
            ),
            (
                id: "3",
                title: "Federal Reserve Signals Patience on Interest Rate Cut Path Ahead of CPI",
                publisher: "Bloomberg",
                link: URL(string: "https://example.com/3")!,
                publishedAt: now.addingTimeInterval(-18_000),
                relatedTickers: ["QQQM"]
            ),
            (
                id: "4",
                title: "Wall Street Analyst Issues Outperform Upgrade Across Mega-Cap Growth",
                publisher: "CNBC",
                link: URL(string: "https://example.com/4")!,
                publishedAt: now.addingTimeInterval(-21_600),
                relatedTickers: ["QQQM"]
            ),
            (
                id: "5",
                title: "NVDA Q3 Quarterly Earnings Top Consensus Estimates",
                publisher: "WSJ",
                link: URL(string: "https://example.com/5")!,
                publishedAt: now.addingTimeInterval(-25_200),
                relatedTickers: ["QQQM"]
            ),
            (
                id: "6",
                title: "Major Cloud AI Partnership Announced for Enterprise Customers",
                publisher: "Financial Times",
                link: URL(string: "https://example.com/6")!,
                publishedAt: now.addingTimeInterval(-28_800),
                relatedTickers: ["QQQM"]
            ),
            (
                id: "7",
                title: "Morning Desk Commentary on QQQM Volume Activity",
                publisher: "Associated Press",
                link: URL(string: "https://example.com/7")!,
                publishedAt: now.addingTimeInterval(-32_400),
                relatedTickers: ["QQQM"]
            )
        ]

        let ranked = FinanceNewsRanker.rank(
            candidates: candidates,
            symbol: "QQQM",
            companyName: "Invesco NASDAQ 100 ETF",
            assumeSymbolScoped: false,
            now: now
        )

        #expect(ranked.count == 4)
        #expect(ranked.filter { $0.title.contains("Record Weekly Inflows") }.count == 1)

        let tagsByID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0.catalystTag) })
        #expect(tagsByID["1"] == .flows)
        #expect(tagsByID["2"] == .flows)
        #expect(tagsByID["4"] == .analyst)
        #expect(tagsByID["5"] == .earnings)

        // General ticker headline without specific keywords falls back cleanly in ranking.
        let marketOnly = FinanceNewsRanker.rank(
            candidates: [(
                id: "fallback",
                title: "Morning Trading Session Summary for QQQM",
                publisher: "Yahoo Finance",
                link: URL(string: "https://example.com/fallback")!,
                publishedAt: now.addingTimeInterval(-20_000),
                relatedTickers: ["QQQM"]
            )],
            symbol: "QQQM",
            companyName: "Invesco NASDAQ 100 ETF",
            assumeSymbolScoped: true,
            now: now
        )
        #expect(marketOnly.count == 1)
        #expect(marketOnly.first?.catalystTag == .market)
    }

    // MARK: - Helpers

    private func makeTestQuote(
        symbol: String,
        price: Double,
        previousClose: Double,
        change: Double,
        changePercent: Double,
        name: String,
        marketState: FinanceMarketSessionState = .regular,
        preMarketPrice: Double? = nil,
        preMarketChange: Double? = nil,
        preMarketChangePercent: Double? = nil,
        preMarketTime: Int? = nil,
        postMarketPrice: Double? = nil,
        postMarketChange: Double? = nil,
        postMarketChangePercent: Double? = nil,
        postMarketTime: Int? = nil,
        dayOpen: Double? = nil,
        dayHigh: Double? = nil,
        dayLow: Double? = nil,
        volume: Double? = nil,
        fiftyTwoWeekHigh: Double? = nil,
        fiftyTwoWeekLow: Double? = nil
    ) -> FinanceQuote {
        FinanceQuote(
            symbol: symbol,
            price: price,
            previousClose: previousClose,
            change: change,
            changePercent: changePercent,
            name: name,
            currency: "USD",
            exchangeTimezoneName: "America/New_York",
            marketState: marketState,
            preMarketPrice: preMarketPrice,
            preMarketChange: preMarketChange,
            preMarketChangePercent: preMarketChangePercent,
            preMarketTime: preMarketTime,
            postMarketPrice: postMarketPrice,
            postMarketChange: postMarketChange,
            postMarketChangePercent: postMarketChangePercent,
            postMarketTime: postMarketTime,
            dayOpen: dayOpen,
            dayHigh: dayHigh,
            dayLow: dayLow,
            volume: volume,
            fiftyTwoWeekHigh: fiftyTwoWeekHigh,
            fiftyTwoWeekLow: fiftyTwoWeekLow
        )
    }
}
