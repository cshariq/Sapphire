//
//  BrokerageImportParser.swift
//  Sapphire
//
//  Local-only parser for Interactive Brokers (Activity Statement CSV & Flex Query XML)
//  and generic brokerage CSV exports.
//

import Foundation

enum BrokerageFormat: String, Equatable, Sendable {
    case ibkrActivityCSV = "IBKR Activity Statement (CSV)"
    case ibkrFlexXML = "IBKR Flex Query (XML)"
    case genericCSV = "Generic Brokerage CSV"
}

struct ImportedBrokeragePosition: Equatable, Identifiable, Sendable {
    let symbol: String
    let shares: Double
    let averagePrice: Double
    let realizedPL: Double?

    var id: String { symbol }
    var costBasis: Double { shares * averagePrice }
}

struct BrokerageImportResult: Equatable, Sendable {
    let format: BrokerageFormat
    let positions: [ImportedBrokeragePosition]
    let cashBalance: Double?
    let warnings: [String]
}

enum BrokerageImportError: LocalizedError, Equatable {
    case emptyFile
    case unsupportedEncoding
    case unrecognizedFormat
    case noPositionsFound

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "The selected brokerage file is empty."
        case .unsupportedEncoding:
            return "Could not decode the file text encoding."
        case .unrecognizedFormat:
            return "Unrecognized brokerage file format. Supported formats: IBKR Activity Statement CSV, IBKR Flex Query XML, or generic CSV with Symbol, Shares/Quantity, and Avg Price/Cost Basis columns."
        case .noPositionsFound:
            return "No valid positions or cash balance were found in the selected file."
        }
    }
}

enum BrokerageImportParser {
    static func parse(url: URL) throws -> BrokerageImportResult {
        let data = try Data(contentsOf: url)
        return try parse(data: data, fileExtension: url.pathExtension)
    }

    static func parse(data: Data, fileExtension: String? = nil) throws -> BrokerageImportResult {
        guard !data.isEmpty else { throw BrokerageImportError.emptyFile }

        let ext = fileExtension?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let text = decodeText(from: data)

        if ext == "xml" || (text?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") == true) {
            return try parseIBKRFlexXML(data: data)
        }

        guard let text else { throw BrokerageImportError.unsupportedEncoding }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BrokerageImportError.emptyFile }

        let rows = parseCSVRows(trimmed)
        guard !rows.isEmpty else { throw BrokerageImportError.emptyFile }

        if isIBKRActivityStatement(rows: rows) {
            return try parseIBKRActivityCSV(rows: rows)
        }

        return try parseGenericCSV(rows: rows)
    }

    // MARK: - IBKR Activity Statement CSV

    private static func isIBKRActivityStatement(rows: [[String]]) -> Bool {
        for row in rows.prefix(120) {
            guard row.count >= 2 else { continue }
            let col0 = row[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let col1 = row[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if (col0 == "Statement" || col0 == "Open Positions" || col0 == "Cash Report" || col0 == "Realized & Unrealized Performance Summary")
                && (col1 == "Header" || col1 == "Data") {
                return true
            }
        }
        return false
    }

    private static func parseIBKRActivityCSV(rows: [[String]]) throws -> BrokerageImportResult {
        var openPositionsHeaders: [String: Int] = [:]
        var perfHeaders: [String: Int] = [:]
        var cashHeaders: [String: Int] = [:]

        struct LotAccumulator {
            var shares: Double = 0
            var totalCost: Double = 0
        }

        var summaryPositions: [String: LotAccumulator] = [:]
        var realizedBySymbol: [String: Double] = [:]
        var endingCashBase: Double?
        var endingCashUSD: Double?
        var endingSettledCashBase: Double?
        var warnings: [String] = []

        for row in rows {
            guard row.count >= 3 else { continue }
            let section = row[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let rowType = row[1].trimmingCharacters(in: .whitespacesAndNewlines)

            switch section {
            case "Open Positions":
                if rowType == "Header" {
                    openPositionsHeaders = indexMap(for: row)
                } else if rowType == "Data", !openPositionsHeaders.isEmpty {
                    let discriminator = cell(row, openPositionsHeaders, keys: ["DataDiscriminator", "Discriminator"]).lowercased()
                    if !discriminator.isEmpty && discriminator != "summary" {
                        continue
                    }
                    let assetCat = cell(row, openPositionsHeaders, keys: ["Asset Category", "AssetClass"]).lowercased()
                    if assetCat == "forex" || assetCat == "cash" {
                        continue
                    }

                    let rawSymbol = cell(row, openPositionsHeaders, keys: ["Symbol", "Ticker"])
                    let symbol = normalizeSymbol(rawSymbol)
                    guard !symbol.isEmpty, !isSummaryLabel(symbol) else { continue }

                    let qty = parseNumber(cell(row, openPositionsHeaders, keys: ["Quantity", "Position", "Shares"])) ?? 0
                    let costPrice = parseNumber(cell(row, openPositionsHeaders, keys: ["Cost Price", "Avg Price", "Average Price"]))
                    let costBasis = parseNumber(cell(row, openPositionsHeaders, keys: ["Cost Basis", "CostBasisMoney"]))

                    guard abs(qty) > 0 else { continue }

                    let effectiveTotalCost: Double
                    if let cb = costBasis, cb != 0 {
                        effectiveTotalCost = abs(cb)
                    } else if let cp = costPrice, cp > 0 {
                        effectiveTotalCost = abs(qty) * cp
                    } else {
                        effectiveTotalCost = 0
                    }

                    var acc = summaryPositions[symbol] ?? LotAccumulator()
                    acc.shares += qty
                    acc.totalCost += (qty >= 0 ? effectiveTotalCost : -effectiveTotalCost)
                    summaryPositions[symbol] = acc
                }

            case "Realized & Unrealized Performance Summary":
                if rowType == "Header" {
                    perfHeaders = indexMap(for: row)
                } else if rowType == "Data", !perfHeaders.isEmpty {
                    let assetCat = cell(row, perfHeaders, keys: ["Asset Category", "AssetClass"]).lowercased()
                    if assetCat == "forex" || assetCat == "cash" { continue }

                    let symbol = normalizeSymbol(cell(row, perfHeaders, keys: ["Symbol", "Ticker"]))
                    guard !symbol.isEmpty, !isSummaryLabel(symbol) else { continue }

                    if let realizedTotal = parseNumber(cell(row, perfHeaders, keys: ["Realized Total", "Realized P&L", "Realized PnL", "Realized"])) {
                        realizedBySymbol[symbol, default: 0] += realizedTotal
                    } else {
                        let stProfit = parseNumber(cell(row, perfHeaders, keys: ["Realized S/T Profit"])) ?? 0
                        let stLoss = parseNumber(cell(row, perfHeaders, keys: ["Realized S/T Loss"])) ?? 0
                        let ltProfit = parseNumber(cell(row, perfHeaders, keys: ["Realized L/T Profit"])) ?? 0
                        let ltLoss = parseNumber(cell(row, perfHeaders, keys: ["Realized L/T Loss"])) ?? 0
                        let combined = stProfit + stLoss + ltProfit + ltLoss
                        if combined != 0 {
                            realizedBySymbol[symbol, default: 0] += combined
                        }
                    }
                }

            case "Cash Report":
                if rowType == "Header" {
                    cashHeaders = indexMap(for: row)
                } else if rowType == "Data", !cashHeaders.isEmpty {
                    let summaryLabel = cell(row, cashHeaders, keys: ["Currency Summary", "Description", "Cash Report"]).lowercased()
                    let currency = cell(row, cashHeaders, keys: ["Currency"]).uppercased()
                    let totalVal = parseNumber(cell(row, cashHeaders, keys: ["Total", "Ending Cash", "Value"]))

                    guard let totalVal else { continue }
                    if summaryLabel == "ending cash" {
                        if currency == "BASE CURRENCY SUMMARY" || currency == "BASE_SUMMARY" || currency.isEmpty {
                            endingCashBase = totalVal
                        } else if currency == "USD" {
                            endingCashUSD = totalVal
                        }
                    } else if summaryLabel == "ending settled cash" {
                        if currency == "BASE CURRENCY SUMMARY" || currency == "BASE_SUMMARY" || currency == "USD" {
                            endingSettledCashBase = totalVal
                        }
                    }
                }

            default:
                break
            }
        }

        var positions: [ImportedBrokeragePosition] = []
        var seenSymbols = Set<String>()

        for symbol in summaryPositions.keys.sorted() {
            guard let acc = summaryPositions[symbol], acc.shares > 0 else {
                if let acc = summaryPositions[symbol], acc.shares < 0 {
                    warnings.append("Skipped short position \(symbol) (\(FinanceFormatting.shares(acc.shares)) shares).")
                }
                continue
            }
            seenSymbols.insert(symbol)
            let avgPrice = acc.shares > 0 ? max(0, acc.totalCost / acc.shares) : 0
            positions.append(
                ImportedBrokeragePosition(
                    symbol: symbol,
                    shares: acc.shares,
                    averagePrice: avgPrice,
                    realizedPL: realizedBySymbol[symbol]
                )
            )
        }

        // Preserve non-zero realized P&L for closed tickers too if no open position exists.
        for (symbol, realized) in realizedBySymbol.sorted(by: { $0.key < $1.key }) where !seenSymbols.contains(symbol) {
            guard abs(realized) > 0.005 else { continue }
            positions.append(
                ImportedBrokeragePosition(
                    symbol: symbol,
                    shares: 0,
                    averagePrice: 0,
                    realizedPL: realized
                )
            )
        }

        let resolvedCash = endingCashBase ?? endingCashUSD ?? endingSettledCashBase
        guard !positions.isEmpty || resolvedCash != nil else {
            throw BrokerageImportError.noPositionsFound
        }

        return BrokerageImportResult(
            format: .ibkrActivityCSV,
            positions: positions,
            cashBalance: resolvedCash,
            warnings: warnings
        )
    }

    // MARK: - IBKR Flex Query XML

    private static func parseIBKRFlexXML(data: Data) throws -> BrokerageImportResult {
        let delegate = IBKRFlexXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw BrokerageImportError.unrecognizedFormat
        }
        guard delegate.sawFlexStructure else {
            throw BrokerageImportError.unrecognizedFormat
        }

        var positions: [ImportedBrokeragePosition] = []
        var seenSymbols = Set<String>()

        // Prefer SUMMARY levelOfDetail when available for a symbol, otherwise aggregate LOTs.
        let allSymbols = Set(delegate.summaryLots.keys).union(delegate.detailLots.keys)
        for symbol in allSymbols.sorted() {
            let sourceLots = delegate.summaryLots[symbol] ?? delegate.detailLots[symbol] ?? []
            var totalShares = 0.0
            var totalCost = 0.0
            var realizedFromPosition: Double?

            for lot in sourceLots {
                totalShares += lot.shares
                totalCost += lot.costBasis
                if let r = lot.realizedPL {
                    realizedFromPosition = (realizedFromPosition ?? 0) + r
                }
            }

            let realized = realizedFromPosition ?? delegate.realizedBySymbol[symbol]
            guard totalShares > 0 else {
                if totalShares < 0 {
                    delegate.warnings.append("Skipped short position \(symbol) (\(FinanceFormatting.shares(totalShares)) shares).")
                }
                continue
            }

            seenSymbols.insert(symbol)
            let avgPrice = totalShares > 0 ? max(0, totalCost / totalShares) : 0
            positions.append(
                ImportedBrokeragePosition(
                    symbol: symbol,
                    shares: totalShares,
                    averagePrice: avgPrice,
                    realizedPL: realized
                )
            )
        }

        for (symbol, realized) in delegate.realizedBySymbol.sorted(by: { $0.key < $1.key }) where !seenSymbols.contains(symbol) {
            guard abs(realized) > 0.005 else { continue }
            positions.append(
                ImportedBrokeragePosition(
                    symbol: symbol,
                    shares: 0,
                    averagePrice: 0,
                    realizedPL: realized
                )
            )
        }

        let cashBalance = delegate.cashBaseSummary ?? delegate.cashUSD ?? delegate.cashFallback
        guard !positions.isEmpty || cashBalance != nil else {
            throw BrokerageImportError.noPositionsFound
        }

        return BrokerageImportResult(
            format: .ibkrFlexXML,
            positions: positions,
            cashBalance: cashBalance,
            warnings: delegate.warnings
        )
    }

    // MARK: - Generic Brokerage CSV

    private static func parseGenericCSV(rows: [[String]]) throws -> BrokerageImportResult {
        var headerIndex: Int?
        var symbolCol: Int?
        var sharesCol: Int?
        var avgPriceCol: Int?
        var costBasisCol: Int?
        var realizedCol: Int?

        let symbolKeys: Set<String> = ["symbol", "ticker", "stock", "instrument", "security", "sym"]
        let sharesKeys: Set<String> = ["quantity", "shares", "pos", "qty", "units", "position", "sharecount"]
        let avgPriceKeys: Set<String> = [
            "avgprice", "averageprice", "avgcost", "averagecost", "costprice",
            "pricepaid", "unitcost", "avgpurchaseprice", "purchaseprice", "costpershare"
        ]
        let costBasisKeys: Set<String> = [
            "costbasis", "totalcost", "invested", "amountinvested", "bookcost", "cstbss", "cost"
        ]
        let realizedKeys: Set<String> = [
            "realizedpl", "realizedpnl", "realizedpandl", "realized", "realizedgainloss", "realizedgain"
        ]

        for (idx, row) in rows.prefix(25).enumerated() {
            let normalizedCells = row.map { normalizeHeaderKey($0) }
            let sCol = normalizedCells.firstIndex(where: { symbolKeys.contains($0) })
            let qCol = normalizedCells.firstIndex(where: { sharesKeys.contains($0) })
            let aCol = normalizedCells.firstIndex(where: { avgPriceKeys.contains($0) })
            let cCol = normalizedCells.firstIndex(where: { costBasisKeys.contains($0) })
            let rCol = normalizedCells.firstIndex(where: { realizedKeys.contains($0) })

            if sCol != nil && (qCol != nil || aCol != nil || cCol != nil) {
                headerIndex = idx
                symbolCol = sCol
                sharesCol = qCol
                avgPriceCol = aCol
                costBasisCol = cCol
                realizedCol = rCol
                break
            }
        }

        guard let headerIndex, let symbolCol else {
            throw BrokerageImportError.unrecognizedFormat
        }

        struct Accumulator {
            var shares: Double = 0
            var totalCost: Double = 0
            var realizedPL: Double?
        }

        var grouped: [String: Accumulator] = [:]
        var cashBalance: Double?
        var warnings: [String] = []

        for row in rows.dropFirst(headerIndex + 1) {
            guard symbolCol < row.count else { continue }
            let rawSymbol = row[symbolCol].trimmingCharacters(in: .whitespacesAndNewlines)
            let symbol = normalizeSymbol(rawSymbol)
            guard !symbol.isEmpty, !isSummaryLabel(symbol) else { continue }

            let shares = sharesCol.flatMap { $0 < row.count ? parseNumber(row[$0]) : nil }
            let avgPrice = avgPriceCol.flatMap { $0 < row.count ? parseNumber(row[$0]) : nil }
            let costBasis = costBasisCol.flatMap { $0 < row.count ? parseNumber(row[$0]) : nil }
            let realized = realizedCol.flatMap { $0 < row.count ? parseNumber(row[$0]) : nil }

            if symbol == "CASH" || symbol == "USD_CASH" {
                let amount = costBasis ?? shares
                if let amount {
                    cashBalance = (cashBalance ?? 0) + amount
                }
                continue
            }

            let resolvedShares = shares ?? 0
            guard resolvedShares > 0 || (realized != nil && abs(realized!) > 0.005) else {
                if resolvedShares < 0 {
                    warnings.append("Skipped short position \(symbol) (\(FinanceFormatting.shares(resolvedShares)) shares).")
                }
                continue
            }

            let rowTotalCost: Double
            if let avgPrice, avgPrice > 0, resolvedShares > 0 {
                rowTotalCost = resolvedShares * avgPrice
            } else if let costBasis, costBasis > 0 {
                rowTotalCost = costBasis
            } else {
                rowTotalCost = 0
            }

            var acc = grouped[symbol] ?? Accumulator()
            acc.shares += max(0, resolvedShares)
            acc.totalCost += rowTotalCost
            if let realized {
                acc.realizedPL = (acc.realizedPL ?? 0) + realized
            }
            grouped[symbol] = acc
        }

        let positions = grouped.keys.sorted().map { symbol -> ImportedBrokeragePosition in
            let acc = grouped[symbol]!
            let avg = acc.shares > 0 ? max(0, acc.totalCost / acc.shares) : 0
            return ImportedBrokeragePosition(
                symbol: symbol,
                shares: acc.shares,
                averagePrice: avg,
                realizedPL: acc.realizedPL
            )
        }

        guard !positions.isEmpty || cashBalance != nil else {
            throw BrokerageImportError.noPositionsFound
        }

        return BrokerageImportResult(
            format: .genericCSV,
            positions: positions,
            cashBalance: cashBalance,
            warnings: warnings
        )
    }

    // MARK: - Helpers

    private static func decodeText(from data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.replacingOccurrences(of: "\u{FEFF}", with: "")
        }
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1.replacingOccurrences(of: "\u{FEFF}", with: "")
        }
        return nil
    }

    static func parseCSVRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        let characters = Array(text)
        var i = 0

        while i < characters.count {
            let ch = characters[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < characters.count && characters[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                switch ch {
                case "\"":
                    inQuotes = true
                case ",":
                    currentRow.append(currentField)
                    currentField = ""
                case "\r":
                    if i + 1 < characters.count && characters[i + 1] == "\n" {
                        i += 1
                    }
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                case "\n":
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                default:
                    currentField.append(ch)
                }
            }
            i += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }

        return rows.filter { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    private static func indexMap(for headerRow: [String]) -> [String: Int] {
        var map: [String: Int] = [:]
        for (idx, value) in headerRow.enumerated() {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                map[trimmed.lowercased()] = idx
            }
        }
        return map
    }

    private static func cell(_ row: [String], _ headers: [String: Int], keys: [String]) -> String {
        for key in keys {
            if let idx = headers[key.lowercased()], idx < row.count {
                return row[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    static func parseNumber(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s != "-", s != "--", s != "N/A", s != "n/a" else { return nil }

        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast())
        }

        s = s
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "€", with: "")
            .replacingOccurrences(of: "£", with: "")
            .replacingOccurrences(of: "%", with: "")
            .replacingOccurrences(of: " ", with: "")

        guard let value = Double(s), value.isFinite else { return nil }
        return negative ? -abs(value) : value
    }

    private static func normalizeSymbol(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private static func normalizeHeaderKey(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "&", with: "and")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    private static func isSummaryLabel(_ symbol: String) -> Bool {
        let lower = symbol.lowercased()
        return lower == "total" || lower == "subtotal" || lower == "total (all assets)"
    }
}

// MARK: - IBKR Flex Query XML Delegate

private final class IBKRFlexXMLDelegate: NSObject, XMLParserDelegate {
    struct Lot {
        let shares: Double
        let costBasis: Double
        let realizedPL: Double?
    }

    var sawFlexStructure = false
    var summaryLots: [String: [Lot]] = [:]
    var detailLots: [String: [Lot]] = [:]
    var realizedBySymbol: [String: Double] = [:]
    var cashBaseSummary: Double?
    var cashUSD: Double?
    var cashFallback: Double?
    var warnings: [String] = []

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "FlexQueryResponse", "FlexStatements", "FlexStatement":
            sawFlexStructure = true

        case "OpenPosition":
            sawFlexStructure = true
            let assetCat = (attributeDict["assetCategory"] ?? "").uppercased()
            if assetCat == "CASH" || assetCat == "FX" { return }

            guard let rawSymbol = attributeDict["symbol"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased(),
                  !rawSymbol.isEmpty else {
                return
            }

            let shares = (attributeDict["position"] ?? attributeDict["quantity"]).flatMap(BrokerageImportParser.parseNumber) ?? 0
            let costBasisMoney = attributeDict["costBasisMoney"].flatMap(BrokerageImportParser.parseNumber)
            let costPrice = (attributeDict["costBasisPrice"] ?? attributeDict["openPrice"]).flatMap(BrokerageImportParser.parseNumber)
            let realized = (attributeDict["fifoPnlRealized"] ?? attributeDict["realizedPnl"]).flatMap(BrokerageImportParser.parseNumber)

            let resolvedCost: Double
            if let cb = costBasisMoney, cb != 0 {
                resolvedCost = abs(cb)
            } else if let cp = costPrice, cp > 0 {
                resolvedCost = abs(shares) * cp
            } else {
                resolvedCost = 0
            }

            let lot = Lot(
                shares: shares,
                costBasis: shares >= 0 ? resolvedCost : -resolvedCost,
                realizedPL: realized
            )

            let level = (attributeDict["levelOfDetail"] ?? "").uppercased()
            if level == "SUMMARY" {
                summaryLots[rawSymbol, default: []].append(lot)
            } else {
                detailLots[rawSymbol, default: []].append(lot)
            }

        case "FIFOPerformanceSummaryInBase", "MTMPerformanceSummaryInBase":
            sawFlexStructure = true
            let assetCat = (attributeDict["assetCategory"] ?? "").uppercased()
            if assetCat == "CASH" || assetCat == "FX" { return }
            guard let rawSymbol = attributeDict["symbol"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased(),
                  !rawSymbol.isEmpty else {
                return
            }
            if let realized = (attributeDict["totalRealizedPnl"] ?? attributeDict["realizedPnl"] ?? attributeDict["fifoPnlRealized"]).flatMap(BrokerageImportParser.parseNumber) {
                realizedBySymbol[rawSymbol, default: 0] += realized
            }

        case "CashReportCurrency":
            sawFlexStructure = true
            let currency = (attributeDict["currency"] ?? "").uppercased()
            guard let endingCash = (attributeDict["endingCash"] ?? attributeDict["endingSettledCash"]).flatMap(BrokerageImportParser.parseNumber) else {
                return
            }
            if currency == "BASE_SUMMARY" || currency == "BASE CURRENCY SUMMARY" {
                cashBaseSummary = endingCash
            } else if currency == "USD" {
                cashUSD = endingCash
            } else if cashFallback == nil {
                cashFallback = endingCash
            }

        default:
            break
        }
    }
}
