//
//  FinanceSettingsView.swift
//  Sapphire
//
//  Finance settings: widget/live activity toggles, watchlist search,
//  share-based portfolio tracking (POS, AVG PRICE, CST BSS, Realized P&L, Cash Balance),
//  and local IBKR/Generic CSV & XML brokerage import.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FinanceSettingsView: View {
    @EditingSettings var settings: SettingsEditingSession
    @ObservedObject private var service = FinanceAPIService.shared

    @State private var symbolQuery = ""
    @State private var searchResults: [FinanceSymbolSearchResult] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?

    @State private var pendingImport: BrokerageImportResult?
    @State private var importError: String?
    @State private var importStatusMessage: String?

    private var portfolioSymbols: [String] {
        let base = settings.settings.financeFavoriteSymbols.map { $0.uppercased() }
        let extra = settings.settings.financeShares.keys
            .map { $0.uppercased() }
            .filter { (settings.settings.financeShares[$0] ?? 0) > 0 && !base.contains($0) }
            .sorted()
        return base + extra
    }

    private var portfolioTotals: (marketValue: Double, costBasis: Double, unrealizedPL: Double, dailyPL: Double, netLiq: Double) {
        var marketValue = 0.0
        var costBasis = 0.0
        var unrealizedPL = 0.0
        var dailyPL = 0.0
        let netLiq = FinancePositionMetrics.totalNetLiquidation(
            settings: settings.settings.value,
            quotes: service.quotes
        )

        for symbol in portfolioSymbols {
            guard let metrics = FinancePositionMetrics.calculate(
                symbol: symbol,
                settings: settings.settings.value,
                quotes: service.quotes
            ) else { continue }
            marketValue += metrics.marketValue
            costBasis += metrics.costBasis
            unrealizedPL += metrics.unrealizedPL
            dailyPL += metrics.dailyPL
        }
        return (marketValue, costBasis, unrealizedPL, dailyPL, netLiq)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                Text("Finance")
                    .font(.largeTitle.bold())
                    .padding(.bottom, 4)

                generalSection
                watchlistSection
                accountAndImportSection
                portfolioPositionsSection
            }
            .padding(25)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .task(id: portfolioSymbols) {
            await service.fetchAllPortfolioQuotes(symbols: portfolioSymbols)
        }
    }

    // MARK: - General Settings

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToggleRow(
                title: "Finance Widget",
                description: "Show ticker prices in the widgets row.",
                isOn: $settings.settings.financeWidgetEnabled
            )
            rowDivider
            ToggleRow(
                title: "Open Details on Click",
                description: "Tap the widget to open charts and portfolio stats.",
                isOn: $settings.settings.financeOpenOnClick
            )
            rowDivider
            ToggleRow(
                title: "Finance Live Activity",
                description: "Display price and daily change while markets are open.",
                isOn: $settings.settings.financeLiveActivityEnabled
            )
            if settings.settings.financeLiveActivityEnabled {
                rowDivider
                ToggleRow(
                    title: "Only during market hours",
                    description: "Hide the finance activity outside regular US trading hours.",
                    isOn: $settings.settings.financeLiveActivityActiveHoursOnly
                )
                rowDivider
                HStack {
                    SettingsRowLabel(
                        title: "Notch Live Activity Mode",
                        description: "Choose whether the collapsed notch displays the active ticker price, daily P&L, or portfolio NetLiq."
                    )
                    Spacer()
                    Picker("", selection: $settings.settings.financeLiveActivityMode) {
                        ForEach(FinanceLiveActivityMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                .padding()
            }
            rowDivider
            ToggleRow(
                title: "Show Extended Hours in Notch",
                description: "Display PM/AH badge and pre-market or after-hours quote outside regular trading hours.",
                isOn: $settings.settings.financeShowExtendedHoursInNotch
            )
            rowDivider
            ToggleRow(
                title: "Show Avg Cost Line on Chart",
                description: "Draw a subtle breakeven reference line at your Avg Price when within the visible price range.",
                isOn: $settings.settings.financeShowAvgCostLine
            )
            rowDivider
            ToggleRow(
                title: "Privacy Mode",
                description: "Mask personal share counts and dollar balances while keeping stock prices and percentages visible.",
                isOn: $settings.settings.financePrivacyMode
            )
        }
        .modifier(SettingsContainerModifier())
    }

    // MARK: - Watchlist & Symbol Search

    private var watchlistSection: some View {
        SettingsCard(
            title: "Watchlist & Tickers",
            description: "Search Yahoo Finance or enter a ticker symbol (e.g., AAPL, NVDA, SPY, BTC-USD)."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    TextField("Search symbol or company…", text: $symbolQuery)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            addSymbol(symbolQuery)
                        }
                        .onChange(of: symbolQuery) {
                            scheduleSymbolSearch(symbolQuery)
                        }

                    Button("Add") {
                        addSymbol(symbolQuery)
                    }
                    .disabled(symbolQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if isSearching {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Searching Yahoo Finance…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if !searchResults.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(searchResults.prefix(5)) { result in
                            Button {
                                addSymbol(result.symbol)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(result.symbol)
                                        .font(.system(size: 13, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white)
                                        .frame(width: 72, alignment: .leading)
                                    Text(result.shortName)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                    if !result.exchange.isEmpty {
                                        Text(result.exchange)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Image(systemName: "plus.circle.fill")
                                        .foregroundStyle(.green)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if result.id != searchResults.prefix(5).last?.id {
                                Divider().opacity(0.4)
                            }
                        }
                    }
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if !settings.settings.financeFavoriteSymbols.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(settings.settings.financeFavoriteSymbols.enumerated()), id: \.element) { index, symbol in
                            watchlistRow(symbol: symbol, index: index)
                            if index < settings.settings.financeFavoriteSymbols.count - 1 {
                                Divider().opacity(0.35)
                            }
                        }
                    }
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding()
        }
    }

    private func watchlistRow(symbol: String, index: Int) -> some View {
        let isActive = index == settings.settings.financeFavoriteSymbolIndex
        let quote = service.cachedQuote(symbol: symbol)

        return HStack(spacing: 10) {
            Button {
                settings.settings.financeFavoriteSymbolIndex = index
            } label: {
                Image(systemName: isActive ? "star.fill" : "star")
                    .foregroundStyle(isActive ? .yellow : .secondary)
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .help("Set as active notch ticker")

            VStack(alignment: .leading, spacing: 1) {
                Text(symbol)
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                if let name = quote?.name, name != symbol {
                    Text(name)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if let quote {
                HStack(spacing: 6) {
                    Text(FinanceFormatting.price(quote.price))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                    Text(FinanceFormatting.percent(quote.changePercent))
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(quote.change >= 0 ? .green : .red)
                }
            }

            HStack(spacing: 4) {
                Button {
                    moveSymbol(at: index, offset: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .disabled(index == 0)

                Button {
                    moveSymbol(at: index, offset: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .disabled(index >= settings.settings.financeFavoriteSymbols.count - 1)

                Button {
                    removeSymbol(at: index)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.red.opacity(0.85))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Account Cash Balance & Brokerage Import

    private var accountAndImportSection: some View {
        SettingsCard(
            title: "Account & Brokerage Import",
            description: "Track account cash for Net Liquidation ($NETLIQ) or import holdings locally from Interactive Brokers or a generic CSV."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    SettingsRowLabel(
                        title: Text("Cash Balance"),
                        description: Text("Account cash included in $NETLIQ calculations.")
                    )
                    Spacer()
                    FinanceNumberField(
                        placeholder: "0.00",
                        prefix: "$",
                        value: $settings.settings.financeCashBalance
                    )
                    .frame(width: 140)
                }

                // Live Portfolio Overview Strip
                let totals = portfolioTotals
                HStack(spacing: 10) {
                    summaryPill(title: "MKT VAL", value: FinanceFormatting.currency(totals.marketValue))
                    summaryPill(title: "CASH", value: FinanceFormatting.currency(settings.settings.financeCashBalance))
                    summaryPill(title: "$NETLIQ", value: FinanceFormatting.currency(totals.netLiq))
                    summaryPill(
                        title: "UNREALIZED",
                        value: FinanceFormatting.currency(totals.unrealizedPL, signed: true),
                        color: totals.unrealizedPL >= 0 ? .green : .red
                    )
                    summaryPill(
                        title: "DAILY P&L",
                        value: FinanceFormatting.currency(totals.dailyPL, signed: true),
                        color: totals.dailyPL >= 0 ? .green : .red
                    )
                }

                Divider().opacity(0.35)

                HStack(spacing: 12) {
                    Button {
                        openBrokerageFilePanel()
                    } label: {
                        Label("Import Brokerage Data...", systemImage: "square.and.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)

                    Text("Supports IBKR Activity CSV, IBKR Flex Query XML, and generic brokerage CSVs. All files are processed strictly on-device.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let importError {
                    Text(importError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if let importStatusMessage {
                    Label(importStatusMessage, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                if let pendingImport {
                    importPreviewCard(pendingImport)
                }
            }
            .padding()
        }
    }

    private func summaryPill(title: String, value: String, color: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func importPreviewCard(_ result: BrokerageImportResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Detected: \(result.format.rawValue)")
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(result.positions.count) position(s)" + (result.cashBalance.map { " • Cash: \(FinanceFormatting.currency($0))" } ?? ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    pendingImport = nil
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            if !result.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(result.warnings, id: \.self) { warning in
                        Text("• \(warning)")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }

            if !result.positions.isEmpty {
                VStack(spacing: 4) {
                    ForEach(result.positions.prefix(12)) { pos in
                        HStack(spacing: 8) {
                            Text(pos.symbol)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .frame(width: 64, alignment: .leading)
                            Text("POS \(FinanceFormatting.shares(pos.shares))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text("AVG \(FinanceFormatting.price(pos.averagePrice))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("CST BSS \(FinanceFormatting.currency(pos.costBasis))")
                                .font(.caption.monospacedDigit())
                            if let realized = pos.realizedPL {
                                Text("Realized \(FinanceFormatting.currency(realized, signed: true))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(realized >= 0 ? .green : .red)
                            }
                        }
                    }
                    if result.positions.count > 12 {
                        Text("+ \(result.positions.count - 12) more positions")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 10) {
                Button("Merge into Portfolio") {
                    applyImport(result, replaceExisting: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                Button("Replace Portfolio") {
                    applyImport(result, replaceExisting: true)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.green.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Share-Based Portfolio Positions

    private var portfolioPositionsSection: some View {
        SettingsCard(
            title: "Portfolio Positions",
            description: "Enter Number of Shares (POS) and Average Purchase Price (AVG PRICE). Cost Basis (CST BSS = POS × AVG PRICE) and Daily P&L update live."
        ) {
            if portfolioSymbols.isEmpty {
                Text("Add a ticker above or import a brokerage CSV/XML file to track positions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(portfolioSymbols.enumerated()), id: \.element) { index, symbol in
                        PortfolioPositionRowEditor(
                            symbol: symbol,
                            quote: service.cachedQuote(symbol: symbol)
                        )
                        if index < portfolioSymbols.count - 1 {
                            rowDivider
                        }
                    }
                }
            }
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.2))
            .frame(height: 1)
            .padding(.leading, 20)
    }

    // MARK: - Actions

    private func scheduleSymbolSearch(_ query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 1 else {
            searchResults = []
            isSearching = false
            return
        }
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            let results = await service.searchSymbols(query: trimmed)
            guard !Task.isCancelled else { return }
            searchResults = results
            isSearching = false
        }
    }

    private func addSymbol(_ raw: String) {
        let symbol = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !symbol.isEmpty else { return }
        if !settings.settings.financeFavoriteSymbols.contains(where: { $0.uppercased() == symbol }) {
            settings.settings.financeFavoriteSymbols.append(symbol)
        }
        symbolQuery = ""
        searchResults = []
        isSearching = false
        Task {
            _ = await service.fetchQuote(symbol: symbol, forceRefresh: true)
        }
    }

    private func moveSymbol(at index: Int, offset: Int) {
        let target = index + offset
        guard settings.settings.financeFavoriteSymbols.indices.contains(index),
              settings.settings.financeFavoriteSymbols.indices.contains(target) else {
            return
        }
        let activeSymbol = settings.settings.value.currentFinanceFavoriteSymbol()
        settings.settings.financeFavoriteSymbols.swapAt(index, target)
        if let activeSymbol,
           let newIdx = settings.settings.financeFavoriteSymbols.firstIndex(of: activeSymbol) {
            settings.settings.financeFavoriteSymbolIndex = newIdx
        }
    }

    private func removeSymbol(at index: Int) {
        guard settings.settings.financeFavoriteSymbols.indices.contains(index) else { return }
        settings.settings.financeFavoriteSymbols.remove(at: index)
        var copy = settings.settings.value
        copy.normalizedFinanceFavoriteSymbolIndex()
        settings.settings.financeFavoriteSymbolIndex = copy.financeFavoriteSymbolIndex
    }

    private func openBrokerageFilePanel() {
        importError = nil
        importStatusMessage = nil

        let panel = NSOpenPanel()
        panel.title = "Import Brokerage Statement"
        panel.message = "Select an Interactive Brokers CSV/XML or generic brokerage CSV file. Data stays strictly local on your Mac."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        var types: [UTType] = [.commaSeparatedText, .xml]
        if let csvType = UTType(filenameExtension: "csv") { types.append(csvType) }
        if let xmlType = UTType(filenameExtension: "xml") { types.append(xmlType) }
        panel.allowedContentTypes = types

        guard panel.runModal() == .OK, let url = panel.url else { return }

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let parsed = try BrokerageImportParser.parse(url: url)
            pendingImport = parsed
        } catch {
            pendingImport = nil
            importError = error.localizedDescription
        }
    }

    private func applyImport(_ result: BrokerageImportResult, replaceExisting: Bool) {
        var newShares = replaceExisting ? [:] : settings.settings.financeShares
        var newAvgPrices = replaceExisting ? [:] : settings.settings.financeAveragePrices
        var newRealized = replaceExisting ? [:] : settings.settings.financeRealizedPL
        var newLegacyInvested = replaceExisting ? [:] : settings.settings.financeInvested
        var favorites = settings.settings.financeFavoriteSymbols.map { $0.uppercased() }

        for pos in result.positions {
            if pos.shares > 0 {
                newShares[pos.symbol] = pos.shares
                newAvgPrices[pos.symbol] = pos.averagePrice
                newLegacyInvested.removeValue(forKey: pos.symbol)
            } else if replaceExisting {
                newShares.removeValue(forKey: pos.symbol)
                newAvgPrices.removeValue(forKey: pos.symbol)
            }

            if let realized = pos.realizedPL {
                newRealized[pos.symbol] = realized
            }

            if !favorites.contains(pos.symbol) && pos.shares > 0 {
                favorites.append(pos.symbol)
            }
        }

        if replaceExisting {
            let importedSet = Set(result.positions.filter { $0.shares > 0 }.map(\.symbol))
            if !importedSet.isEmpty {
                // Keep any existing watchlist tickers? Or preserve watchlist + imported symbols.
                for sym in result.positions where sym.shares > 0 && !favorites.contains(sym.symbol) {
                    favorites.append(sym.symbol)
                }
            }
        }

        settings.settings.financeShares = newShares
        settings.settings.financeAveragePrices = newAvgPrices
        settings.settings.financeRealizedPL = newRealized
        settings.settings.financeInvested = newLegacyInvested
        settings.settings.financeFavoriteSymbols = favorites
        if let cash = result.cashBalance {
            settings.settings.financeCashBalance = cash
        }

        var normalizedCopy = settings.settings.value
        normalizedCopy.normalizedFinanceFavoriteSymbolIndex()
        settings.settings.financeFavoriteSymbolIndex = normalizedCopy.financeFavoriteSymbolIndex

        pendingImport = nil
        importError = nil
        importStatusMessage = "Imported \(result.positions.count) position(s) from \(result.format.rawValue)."

        Task {
            await service.fetchAllPortfolioQuotes(symbols: favorites, forceRefresh: true)
        }
    }
}

// MARK: - Per-Position Editor Row

private struct PortfolioPositionRowEditor: View {
    let symbol: String
    let quote: FinanceQuote?
    @EditingSettings private var settings: SettingsEditingSession

    private var sharesBinding: Binding<Double> {
        Binding(
            get: { settings.settings.financeShares[symbol] ?? 0 },
            set: { newShares in
                if newShares > 0 {
                    // Auto-migrate legacy invested amount into avgPrice when shares are entered.
                    if (settings.settings.financeAveragePrices[symbol] ?? 0) <= 0,
                       let legacy = settings.settings.financeInvested[symbol], legacy > 0 {
                        settings.settings.financeAveragePrices[symbol] = legacy / newShares
                        settings.settings.financeInvested.removeValue(forKey: symbol)
                    }
                    settings.settings.financeShares[symbol] = newShares
                } else {
                    settings.settings.financeShares.removeValue(forKey: symbol)
                }
            }
        )
    }

    private var avgPriceBinding: Binding<Double> {
        Binding(
            get: {
                let shares = settings.settings.financeShares[symbol] ?? 0
                return FinancePositionMetrics.effectiveAveragePrice(for: symbol, shares: shares, settings: settings.settings.value)
            },
            set: { newAvg in
                if newAvg > 0 {
                    settings.settings.financeAveragePrices[symbol] = newAvg
                    settings.settings.financeInvested.removeValue(forKey: symbol)
                } else {
                    settings.settings.financeAveragePrices.removeValue(forKey: symbol)
                }
            }
        )
    }

    private var optionalRealizedBinding: Binding<Double?> {
        Binding(
            get: { settings.settings.financeRealizedPL[symbol] },
            set: { newVal in
                if let newVal {
                    settings.settings.financeRealizedPL[symbol] = newVal
                } else {
                    settings.settings.financeRealizedPL.removeValue(forKey: symbol)
                }
            }
        )
    }

    private var hasStartDateBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.financeInvestmentStartDates[symbol] != nil },
            set: { enabled in
                if enabled {
                    if settings.settings.financeInvestmentStartDates[symbol] == nil {
                        settings.settings.financeInvestmentStartDates[symbol] = Date()
                    }
                } else {
                    settings.settings.financeInvestmentStartDates.removeValue(forKey: symbol)
                }
            }
        )
    }

    private var startDateBinding: Binding<Date> {
        Binding(
            get: { settings.settings.financeInvestmentStartDates[symbol] ?? Date() },
            set: { settings.settings.financeInvestmentStartDates[symbol] = $0 }
        )
    }

    private var shares: Double { settings.settings.financeShares[symbol] ?? 0 }
    private var avgPrice: Double {
        FinancePositionMetrics.effectiveAveragePrice(for: symbol, shares: shares, settings: settings.settings.value)
    }
    private var costBasis: Double { shares * avgPrice }
    private var legacyInvested: Double { settings.settings.financeInvested[symbol] ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(symbol)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                if let name = quote?.name, name != symbol {
                    Text(name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let start = settings.settings.financeInvestmentStartDates[symbol] {
                    Text("Held \(FinanceFormatting.holdingDuration(from: start))")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.cyan.opacity(0.16), in: Capsule())
                }
                Spacer()
                if let quote {
                    Text("Last \(FinanceFormatting.price(quote.price))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if shares > 0 || settings.settings.financeRealizedPL[symbol] != nil || settings.settings.financeInvestmentStartDates[symbol] != nil {
                    Button("Clear") {
                        settings.settings.financeShares.removeValue(forKey: symbol)
                        settings.settings.financeAveragePrices.removeValue(forKey: symbol)
                        settings.settings.financeRealizedPL.removeValue(forKey: symbol)
                        settings.settings.financeInvestmentStartDates.removeValue(forKey: symbol)
                        settings.settings.financeInvested.removeValue(forKey: symbol)
                    }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Number of Shares (POS)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    FinanceNumberField(placeholder: "0", prefix: nil, value: sharesBinding)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Avg Price (AVG PRICE)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    FinanceNumberField(placeholder: "0.00", prefix: "$", value: avgPriceBinding)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Cost Basis (CST BSS)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(FinanceFormatting.currency(costBasis))
                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Realized P&L (Optional)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    FinanceOptionalSignedNumberField(placeholder: "0.00", value: optionalRealizedBinding)
                }
            }

            if legacyInvested > 0 && shares <= 0 {
                Text("Legacy Amount Invested (\(FinanceFormatting.currency(legacyInvested))) preserved — enter Number of Shares (POS) to auto-calculate Avg Purchase Price.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                Toggle("Investment Start Date", isOn: hasStartDateBinding)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                if hasStartDateBinding.wrappedValue {
                    DatePicker("", selection: startDateBinding, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                }

                Spacer()

                if shares > 0, let quote {
                    let daily = shares * (quote.price - quote.previousClose)
                    let mktVal = shares * quote.price
                    let unrl = mktVal - costBasis
                    HStack(spacing: 10) {
                        Text("MKT VAL \(FinanceFormatting.currency(mktVal))")
                            .foregroundStyle(.secondary)
                        Text("Unrealized \(FinanceFormatting.currency(unrl, signed: true))")
                            .foregroundStyle(unrl >= 0 ? .green : .red)
                        Text("Daily \(FinanceFormatting.currency(daily, signed: true))")
                            .foregroundStyle(daily >= 0 ? .green : .red)
                    }
                    .font(.caption.monospacedDigit())
                }
            }
        }
        .padding()
    }
}

// MARK: - Numeric Input Fields

private struct FinanceNumberField: View {
    let placeholder: String
    let prefix: String?
    @Binding var value: Double

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            if let prefix {
                Text(prefix)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .rounded).monospacedDigit())
                .focused($isFocused)
                .onSubmit { commit() }
                .onChange(of: isFocused) {
                    if !isFocused { commit() }
                }
                .onChange(of: value) {
                    if !isFocused { syncFromBinding() }
                }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isFocused ? Color.accentColor.opacity(0.75) : Color.white.opacity(0.14), lineWidth: 1)
        )
        .onAppear { syncFromBinding() }
    }

    private func syncFromBinding() {
        if value <= 0 {
            text = ""
        } else {
            text = FinanceFormatting.shares(value)
        }
    }

    private func commit() {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "$", with: "")
        if cleaned.isEmpty {
            value = 0
        } else if let parsed = Double(cleaned), parsed.isFinite {
            value = max(0, parsed)
        }
        syncFromBinding()
    }
}

private struct FinanceOptionalSignedNumberField: View {
    let placeholder: String
    @Binding var value: Double?

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text("$")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .rounded).monospacedDigit())
                .focused($isFocused)
                .onSubmit { commit() }
                .onChange(of: isFocused) {
                    if !isFocused { commit() }
                }
                .onChange(of: value) {
                    if !isFocused { syncFromBinding() }
                }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isFocused ? Color.accentColor.opacity(0.75) : Color.white.opacity(0.14), lineWidth: 1)
        )
        .onAppear { syncFromBinding() }
    }

    private func syncFromBinding() {
        guard let value else {
            text = ""
            return
        }
        text = String(format: "%.2f", value)
    }

    private func commit() {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "$", with: "")
        if cleaned.isEmpty {
            value = nil
        } else if let parsed = Double(cleaned), parsed.isFinite {
            value = parsed
        }
        syncFromBinding()
    }
}
