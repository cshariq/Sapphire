//
//  FinancePlayerView.swift
//  Sapphire
//
//  Expanded notch Finance chart, zero-click hover tracing, click-and-drag range selection,
//  synced volume strip, AVG breakeven line, privacy mode, fundamentals grid, and KEY NEWS.
//

import AppKit
import SwiftUI

struct FinancePlayerView: View {
    @Binding var navigationStack: [NotchWidgetMode]
    @Environment(\.notchDisplayWidth) private var notchDisplayWidth
    @ObservedSettings private var settings: SettingsObserver
    @ObservedObject private var service = FinanceAPIService.shared

    @State private var selectedTimeframe: FinanceTimeframe = .oneDay
    @State private var hoveredIndex: Int?
    @State private var dragRange: ClosedRange<Int>?
    @State private var isRefreshing = false
    @State private var keyMonitor: Any?
    @State private var globalKeyMonitor: Any?
    @State private var hostWindow: NSWindow?
    @State private var didRequestPanelFocus = false

    init(navigationStack: Binding<[NotchWidgetMode]>) {
        _navigationStack = navigationStack
    }

    private var targetWidth: CGFloat {
        let available = notchDisplayWidth > 0 ? notchDisplayWidth : (NSScreen.main?.visibleFrame.width ?? 1440)
        return min(750, max(540, available - 48))
    }

    private var symbolsList: [String] {
        let favorites = settings.settings.financeFavoriteSymbols.map { $0.uppercased() }
        if !favorites.isEmpty { return favorites }
        let held = settings.settings.financeShares.filter { $0.value > 0 }.keys.sorted()
        return held.isEmpty ? ["AAPL"] : held
    }

    private var activeSymbol: String {
        if let current = settings.settings.value.currentFinanceFavoriteSymbol()?.uppercased(),
           !current.isEmpty {
            return current
        }
        return symbolsList.first ?? "AAPL"
    }

    private var activeQuote: FinanceQuote? {
        service.cachedQuote(symbol: activeSymbol)
    }

    private var activeSeries: FinanceChartSeries? {
        service.cachedChart(symbol: activeSymbol, timeframe: selectedTimeframe)
    }

    private var activeFundamentals: FinanceFundamentals {
        service.cachedFundamentals(symbol: activeSymbol) ?? .empty
    }

    private var activeNews: [FinanceNewsItem] {
        service.cachedNews(symbol: activeSymbol)
    }

    private var isLoadingNews: Bool {
        service.loadingNewsSymbols.contains(activeSymbol)
    }

    private var hoveredPoint: FinanceChartPoint? {
        guard let series = activeSeries,
              let hoveredIndex,
              series.points.indices.contains(hoveredIndex) else {
            return nil
        }
        return series.points[hoveredIndex]
    }

    private var activeDragBounds: ClosedRange<Int>? {
        guard let series = activeSeries,
              let dragRange,
              series.points.indices.contains(dragRange.lowerBound),
              series.points.indices.contains(dragRange.upperBound),
              dragRange.lowerBound < dragRange.upperBound else {
            return nil
        }
        return dragRange
    }

    private var isInteractingWithChart: Bool {
        hoveredPoint != nil || activeDragBounds != nil
    }

    private var headerSummary: (price: Double, referencePrice: Double, delta: Double, percent: Double, isPositive: Bool, contextLabel: String) {
        if let series = activeSeries {
            if let range = activeDragBounds {
                let start = series.points[range.lowerBound]
                let end = series.points[range.upperBound]
                let delta = end.close - start.close
                let percent = start.close > 0 ? (delta / start.close) * 100.0 : 0
                let period = FinanceFormatting.rangeTimestamp(
                    from: start.date,
                    to: end.date,
                    timeframe: selectedTimeframe,
                    timeZone: .current
                )
                return (end.close, start.close, delta, percent, delta >= 0, period)
            }

            let summary = series.changeSummary(for: hoveredPoint)
            let label: String
            if let point = hoveredPoint {
                label = FinanceFormatting.hoverTimestamp(
                    for: point.date,
                    timeframe: selectedTimeframe,
                    timeZone: .current
                )
            } else {
                label = selectedTimeframe.changePeriodLabel
            }
            return (summary.price, series.baselinePrice, summary.delta, summary.percent, summary.isPositive, label)
        }
        if let quote = activeQuote {
            return (
                quote.price,
                quote.price,
                quote.change,
                quote.changePercent,
                quote.change >= 0,
                selectedTimeframe.changePeriodLabel
            )
        }
        return (0, 1, 0, 0, true, selectedTimeframe.changePeriodLabel)
    }

    private var chartAccentColor: Color {
        headerSummary.isPositive
            ? Color(red: 0.19, green: 0.82, blue: 0.35)
            : Color(red: 1.0, green: 0.27, blue: 0.23)
    }

    private var positionMetrics: FinancePositionMetrics? {
        FinancePositionMetrics.calculate(
            symbol: activeSymbol,
            settings: settings.settings.value,
            quotes: service.quotes,
            fallbackPrice: activeSeries?.regularMarketPrice ?? activeQuote?.price,
            fallbackPreviousClose: activeSeries?.previousClose ?? activeQuote?.previousClose
        )
    }

    private var avgCostReferenceLinePrice: Double? {
        guard settings.settings.financeShowAvgCostLine,
              let metrics = positionMetrics,
              metrics.shares > 0,
              metrics.averagePrice > 0 else {
            return nil
        }
        return metrics.averagePrice
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            tickerBar
            headerSection
            timeframeSelector
            chartSection
            if let metrics = positionMetrics {
                portfolioMetricsSection(metrics)
            }
            fundamentalsGrid
            keyNewsSection
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(width: targetWidth)
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .background(
            FinanceWindowFocusBridge { window in
                handleHostWindowAttached(window)
            }
        )
        .task(id: "\(activeSymbol)_\(selectedTimeframe.rawValue)") {
            await loadActiveTickerData(forceRefresh: false)
        }
        .onChange(of: activeSymbol) {
            hoveredIndex = nil
            dragRange = nil
        }
        .onChange(of: selectedTimeframe) {
            hoveredIndex = nil
            dragRange = nil
        }
        .onAppear { installKeyMonitors() }
        .onDisappear { handleViewDisappear() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            releaseFocusOnExternalClick(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { notification in
            releaseFocusOnExternalClick(notification)
        }
    }

    // MARK: - Ticker Bar

    private var tickerBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(symbolsList.enumerated()), id: \.element) { index, symbol in
                        let isSelected = symbol == activeSymbol
                        let quote = service.cachedQuote(symbol: symbol)
                        Button {
                            ensurePanelFocus()
                            SettingsModel.shared.settings.financeFavoriteSymbolIndex = index
                        } label: {
                            HStack(spacing: 5) {
                                Text(symbol)
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                if let quote {
                                    Text(FinanceFormatting.percent(quote.changePercent))
                                        .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                                        .foregroundStyle(quote.change >= 0 ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 1.0, green: 0.27, blue: 0.23))
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                isSelected ? Color.white.opacity(0.18) : Color.white.opacity(0.06),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().stroke(
                                    isSelected ? Color.white.opacity(0.32) : Color.white.opacity(0.08),
                                    lineWidth: 1
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 4)

            if let updated = service.lastUpdated {
                RelativeTimeView(date: updated)
            }

            Button {
                ensurePanelFocus()
                Task { await loadActiveTickerData(forceRefresh: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                    .animation(
                        isRefreshing ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                        value: isRefreshing
                    )
            }
            .buttonStyle(.plain)
            .disabled(isRefreshing)
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(activeSymbol)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                    if let name = activeQuote?.name, name != activeSymbol {
                        Text(name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                    if let holdingPeriod = positionMetrics?.holdingPeriodText {
                        Text("Held \(holdingPeriod)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.cyan)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.cyan.opacity(0.16), in: Capsule())
                    }
                    if let earningsDate = activeFundamentals.earningsDateWithin30Days() {
                        Text("Earnings \(FinanceFormatting.earningsBadgeDate(earningsDate))")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.purple.opacity(0.95))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.purple.opacity(0.18), in: Capsule())
                    }
                    if !isInteractingWithChart,
                       let sessionTitle = activeQuote?.marketState.badgeTitle {
                        let sessionColor: Color = switch activeQuote?.marketState {
                        case .preMarket, .afterHours: .orange
                        case .closed, .regular, .none: .gray
                        }
                        Text(sessionTitle)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(sessionColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(sessionColor.opacity(0.16), in: Capsule())
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(headerSummary.price > 0 ? FinanceFormatting.price(headerSummary.price) : "—")
                        .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())

                    if headerSummary.price > 0 {
                        let deltaText = FinanceFormatting.signedDelta(headerSummary.delta, referencePrice: headerSummary.referencePrice)
                        Text("\(deltaText) (\(FinanceFormatting.percent(headerSummary.percent)))")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(chartAccentColor)
                    }

                    Text(headerSummary.contextLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))

                    if !isInteractingWithChart,
                       let ext = activeQuote?.activeExtendedQuote {
                        Spacer(minLength: 6)
                        let sessionAccent: Color = .orange
                        let extDeltaColor: Color = ext.change >= 0
                            ? Color(red: 0.19, green: 0.82, blue: 0.35)
                            : Color(red: 1.0, green: 0.27, blue: 0.23)
                        HStack(spacing: 4) {
                            Text(ext.label)
                                .foregroundStyle(sessionAccent)
                            Text(FinanceFormatting.price(ext.price))
                                .foregroundStyle(.white.opacity(0.95))
                            Text("\(FinanceFormatting.signedDelta(ext.change, referencePrice: ext.price)) (\(FinanceFormatting.percent(ext.changePercent)))")
                                .foregroundStyle(extDeltaColor)
                        }
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(sessionAccent.opacity(0.11), in: Capsule())
                        .overlay(Capsule().stroke(sessionAccent.opacity(0.24), lineWidth: 0.75))
                        .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Timeframe Selector

    private var timeframeSelector: some View {
        HStack(spacing: 4) {
            ForEach(FinanceTimeframe.allCases) { tf in
                let isSelected = tf == selectedTimeframe
                Button {
                    ensurePanelFocus()
                    selectedTimeframe = tf
                } label: {
                    Text(tf.rawValue)
                        .font(.system(size: 11, weight: isSelected ? .bold : .medium, design: .rounded))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.6))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(
                            isSelected ? Color.white.opacity(0.16) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Chart + Synced Volume Strip + Zero-Click & Drag Overlay

    private var chartSection: some View {
        Group {
            if let series = activeSeries, series.points.count >= 2 {
                FinanceInteractiveChartView(
                    series: series,
                    accentColor: chartAccentColor,
                    avgCostLinePrice: avgCostReferenceLinePrice,
                    hoveredIndex: $hoveredIndex,
                    dragRange: $dragRange,
                    onPanelInteraction: { ensurePanelFocus() }
                )
            } else if service.isLoadingChart || isRefreshing {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                    ProgressView()
                        .controlSize(.small)
                }
                .frame(height: 221)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                    Text("Chart data unavailable for \(activeSymbol)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }
                .frame(height: 221)
            }
        }
    }

    // MARK: - Portfolio Metrics (10 Live Metrics for Held Positions + Privacy Toggle)

    private func portfolioMetricsSection(_ metrics: FinancePositionMetrics) -> some View {
        let isPrivacy = settings.settings.financePrivacyMode
        let mask = FinanceFormatting.privacyMask

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("POSITION & PORTFOLIO")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
                    .kerning(0.6)
                Spacer()
                Button {
                    SettingsModel.shared.settings.financePrivacyMode.toggle()
                } label: {
                    Image(systemName: isPrivacy ? "eye.slash" : "eye")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isPrivacy ? "Show dollar balances & share counts" : "Mask dollar balances & share counts")
            }

            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)
            LazyVGrid(columns: columns, spacing: 6) {
                metricCell(
                    label: "POS",
                    value: isPrivacy ? mask : FinanceFormatting.shares(metrics.shares)
                )
                metricCell(
                    label: "MKT VAL",
                    value: isPrivacy ? mask : FinanceFormatting.currency(metrics.marketValue)
                )
                metricCell(
                    label: "AVG Price",
                    value: isPrivacy ? mask : FinanceFormatting.price(metrics.averagePrice)
                )
                metricCell(
                    label: "CST BSS",
                    value: isPrivacy ? mask : FinanceFormatting.currency(metrics.costBasis)
                )
                unrealizedPLCell(metrics: metrics, isPrivacy: isPrivacy)

                metricCell(
                    label: "Realized P&L",
                    value: isPrivacy ? mask : FinanceFormatting.currency(metrics.realizedPL, signed: true),
                    valueColor: isPrivacy
                        ? .white.opacity(0.85)
                        : (metrics.realizedPL == 0 ? .white.opacity(0.8) : (metrics.realizedPL > 0 ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 1.0, green: 0.27, blue: 0.23)))
                )
                metricCell(
                    label: "Daily P&L",
                    value: isPrivacy ? mask : FinanceFormatting.currency(metrics.dailyPL, signed: true),
                    valueColor: isPrivacy
                        ? .white.opacity(0.85)
                        : (metrics.dailyPL >= 0 ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 1.0, green: 0.27, blue: 0.23))
                )
                metricCell(
                    label: "Daily P&L %",
                    value: FinanceFormatting.percent(metrics.dailyPLPercent),
                    valueColor: metrics.dailyPL >= 0 ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 1.0, green: 0.27, blue: 0.23)
                )
                metricCell(
                    label: "$NETLIQ",
                    value: isPrivacy ? mask : FinanceFormatting.currency(metrics.totalNetLiquidation)
                )
                metricCell(
                    label: "%NETLIQ",
                    value: FinanceFormatting.percent(metrics.netLiquidationPercent, signed: false)
                )
            }
        }
        .padding(8)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func metricCell(label: String, value: String, valueColor: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func unrealizedPLCell(metrics: FinancePositionMetrics, isPrivacy: Bool) -> some View {
        let plColor: Color = metrics.unrealizedPL >= 0
            ? Color(red: 0.19, green: 0.82, blue: 0.35)
            : Color(red: 1.0, green: 0.27, blue: 0.23)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Text("Unrealized P&L")
                    .font(.system(size: 9.0, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)
                Spacer(minLength: 2)
                Text(FinanceFormatting.percent(metrics.unrealizedPLPercent))
                    .font(.system(size: 8.0, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(plColor)
                    .padding(.horizontal, 3.5)
                    .padding(.vertical, 1)
                    .background(plColor.opacity(0.16), in: Capsule())
                    .lineLimit(1)
            }
            Text(isPrivacy ? FinanceFormatting.privacyMask : FinanceFormatting.currency(metrics.unrealizedPL, signed: true))
                .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(isPrivacy ? .white.opacity(0.85) : plColor)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: - 4-Column x 3-Row Fundamentals Grid

    private var fundamentalsGrid: some View {
        let f = activeFundamentals
        let rows: [[(String, String)]] = [
            [
                ("Open", f.open.map(FinanceFormatting.plainPrice) ?? "—"),
                ("Vol", f.volume.map(FinanceFormatting.compactNumber) ?? "—"),
                ("52W H", f.fiftyTwoWeekHigh.map(FinanceFormatting.plainPrice) ?? "—"),
                ("Yield", f.dividendYield.map { String(format: "%.2f%%", $0 * 100) } ?? "—")
            ],
            [
                ("High", f.high.map(FinanceFormatting.plainPrice) ?? "—"),
                ("P/E", f.peRatio.map { String(format: "%.2f", $0) } ?? "—"),
                ("52W L", f.fiftyTwoWeekLow.map(FinanceFormatting.plainPrice) ?? "—"),
                ("Beta", f.beta.map { String(format: "%.2f", $0) } ?? "—")
            ],
            [
                ("Low", f.low.map(FinanceFormatting.plainPrice) ?? "—"),
                ("Mkt Cap", f.marketCap.map(FinanceFormatting.compactCurrency) ?? "—"),
                ("Avg Vol", f.averageVolume.map(FinanceFormatting.compactNumber) ?? "—"),
                ("EPS", f.eps.map { String(format: "%.2f", $0) } ?? "—")
            ]
        ]

        return VStack(spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 14) {
                    ForEach(row, id: \.0) { item in
                        HStack(spacing: 4) {
                            Text(item.0)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.5))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(item.1)
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white.opacity(item.1 == "—" ? 0.45 : 0.92))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - KEY NEWS Section

    private var keyNewsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("KEY NEWS")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
                    .kerning(0.6)
                Spacer()
                if isLoadingNews && !activeNews.isEmpty {
                    ProgressView().controlSize(.mini)
                }
            }

            if isLoadingNews && activeNews.isEmpty {
                VStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                            .frame(height: 18)
                    }
                }
            } else if activeNews.isEmpty {
                Text("No recent headlines for \(activeSymbol).")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 4) {
                    ForEach(activeNews.prefix(4)) { item in
                        Button {
                            NSWorkspace.shared.open(item.link)
                        } label: {
                            HStack(spacing: 8) {
                                Text(item.title)
                                    .font(.system(size: 11.2, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 6)

                                Text("\(item.publisher) • \(FinanceFormatting.relativeNewsAge(from: item.publishedAt))")
                                    .font(.system(size: 10, weight: .regular))
                                    .foregroundStyle(.white.opacity(0.48))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(8)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - AppKit NSPanel Focus & Keyboard Quick-Switch

    private func handleHostWindowAttached(_ window: NSWindow) {
        if hostWindow !== window {
            hostWindow = window
        }
        ensurePanelFocus()
    }

    private func ensurePanelFocus() {
        guard let window = hostWindow ?? NSApp.windows.first(where: { $0 is DynamicFocusWindow && $0.isVisible }),
              window.isVisible else {
            return
        }
        if !didRequestPanelFocus || !window.isKeyWindow {
            didRequestPanelFocus = true
            (NSApp.delegate as? AppDelegate)?.makeNotchWindowFocusable(window)
        }
    }

    private func installKeyMonitors() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if let hostWindow, let eventWindow = event.window, eventWindow !== hostWindow {
                    return event
                }
                return handleKeyboardNavigation(event) ? nil : event
            }
        }

        if globalKeyMonitor == nil {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                MainActor.assumeIsolated {
                    guard let window = hostWindow,
                          window.isVisible,
                          NSMouseInRect(NSEvent.mouseLocation, window.frame, false) else {
                        return
                    }
                    _ = handleKeyboardNavigation(event)
                }
            }
        }
    }

    private func handleViewDisappear() {
        removeKeyMonitors()
        if didRequestPanelFocus {
            didRequestPanelFocus = false
            if NSApp.isActive, let hostWindow, hostWindow.isKeyWindow {
                (NSApp.delegate as? AppDelegate)?.revertNotchWindowFocus(hostWindow)
            } else {
                (NSApp.delegate as? AppDelegate)?.clearNotchFocusWithoutActivating(hostWindow)
            }
        }
    }

    private func releaseFocusOnExternalClick(_ notification: Notification) {
        guard let hostWindow else { return }
        if let resignedWindow = notification.object as? NSWindow, resignedWindow !== hostWindow {
            return
        }
        didRequestPanelFocus = false
        (NSApp.delegate as? AppDelegate)?.clearNotchFocusWithoutActivating(hostWindow)
    }

    private func removeKeyMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
    }

    @discardableResult
    private func handleKeyboardNavigation(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return false }

        if let responder = NSApp.keyWindow?.firstResponder,
           responder is NSTextView || responder is NSTextField {
            return false
        }

        switch event.keyCode {
        case 123: // Left arrow -> previous ticker
            cycleTicker(step: -1)
            return true
        case 124: // Right arrow -> next ticker
            cycleTicker(step: 1)
            return true
        default:
            break
        }

        if let chars = event.charactersIgnoringModifiers?.lowercased() {
            let timeframes = FinanceTimeframe.allCases
            if let digit = Int(chars), digit >= 1, digit <= timeframes.count {
                selectedTimeframe = timeframes[digit - 1]
                return true
            }
            if chars == "r" {
                Task { await loadActiveTickerData(forceRefresh: true) }
                return true
            }
        }
        return false
    }

    private func cycleTicker(step: Int) {
        let list = symbolsList
        guard list.count > 1 else { return }
        let currentIdx = list.firstIndex(of: activeSymbol) ?? 0
        let nextIdx = (currentIdx + step + list.count) % list.count
        SettingsModel.shared.settings.financeFavoriteSymbolIndex = nextIdx
    }

    // MARK: - Data Loading

    private func loadActiveTickerData(forceRefresh: Bool) async {
        isRefreshing = true
        defer { isRefreshing = false }

        let portfolioSymbols = FinancePositionMetrics.allPortfolioSymbols(settings: settings.settings.value)

        async let chartTask = service.fetchChart(symbol: activeSymbol, timeframe: selectedTimeframe, forceRefresh: forceRefresh)
        async let summaryTask = service.fetchFundamentals(symbol: activeSymbol, forceRefresh: forceRefresh)
        async let newsTask = service.fetchNews(symbol: activeSymbol, companyName: activeQuote?.name, forceRefresh: forceRefresh)
        async let quotesTask: Void = service.fetchAllPortfolioQuotes(symbols: portfolioSymbols, forceRefresh: forceRefresh)

        _ = await (chartTask, summaryTask, newsTask, quotesTask)
    }
}

// MARK: - Interactive Chart + Synced Volume + Zero-Click & Drag Tracking

private struct FinanceInteractiveChartView: View {
    let series: FinanceChartSeries
    let accentColor: Color
    let avgCostLinePrice: Double?
    @Binding var hoveredIndex: Int?
    @Binding var dragRange: ClosedRange<Int>?
    let onPanelInteraction: () -> Void

    private let pricePlotHeight: CGFloat = 170
    private let volumePlotHeight: CGFloat = 30
    private let xAxisHeight: CGFloat = 16
    private let yAxisWidth: CGFloat = 56
    private let chartSpacing: CGFloat = 5

    private var points: [FinanceChartPoint] { series.points }

    private var rawPriceMinMax: (min: Double, max: Double) {
        var lo = points.map(\.close).min() ?? 0
        var hi = points.map(\.close).max() ?? 1
        if series.timeframe == .oneDay, let prev = series.previousClose ?? series.chartPreviousClose {
            lo = min(lo, prev)
            hi = max(hi, prev)
        }
        return (lo, hi)
    }

    private var visibleAvgCostPrice: Double? {
        guard let avg = avgCostLinePrice else { return nil }
        let raw = rawPriceMinMax
        return FinanceChartGeometry.shouldShowAvgCostLine(avgPrice: avg, minPrice: raw.min, maxPrice: raw.max) ? avg : nil
    }

    private var priceBounds: (min: Double, max: Double) {
        var lo = rawPriceMinMax.min
        var hi = rawPriceMinMax.max
        if let avg = visibleAvgCostPrice {
            lo = min(lo, avg)
            hi = max(hi, avg)
        }
        if abs(hi - lo) < 0.0001 {
            let pad = max(0.5, hi * 0.01)
            return (lo - pad, hi + pad)
        }
        let padding = (hi - lo) * 0.08
        return (lo - padding, hi + padding)
    }

    private var xTickIndices: [Int] {
        guard points.count > 1 else { return [] }
        let targetTicks = 5
        let step = max(1, (points.count - 1) / (targetTicks - 1))
        var candidates: [Int] = []
        var idx = 0
        while idx < points.count {
            candidates.append(idx)
            idx += step
        }
        if let last = candidates.last, points.count - 1 - last > step / 2 {
            candidates.append(points.count - 1)
        }

        var result: [Int] = []
        var seenLabels = Set<String>()
        for i in candidates {
            let label = FinanceFormatting.axisLabel(
                for: points[i].date,
                timeframe: series.timeframe,
                timeZone: .current
            )
            if seenLabels.insert(label).inserted {
                result.append(i)
            }
        }
        return result
    }

    var body: some View {
        let bounds = priceBounds
        let yTicks = [
            bounds.max,
            bounds.min + (bounds.max - bounds.min) * 0.67,
            bounds.min + (bounds.max - bounds.min) * 0.33,
            bounds.min
        ]

        VStack(spacing: chartSpacing) {
            HStack(spacing: 6) {
                GeometryReader { geo in
                    let plotWidth = geo.size.width
                    let totalTrackingHeight = pricePlotHeight + chartSpacing + volumePlotHeight

                    ZStack(alignment: .topLeading) {
                        // Price Gridlines + Reference Line + Avg Cost Line + Price Path
                        pricePlotCanvas(width: plotWidth, height: pricePlotHeight, bounds: bounds)
                            .frame(width: plotWidth, height: pricePlotHeight)

                        // Synced Volume Bar Strip directly below price plot
                        volumeStripCanvas(width: plotWidth, height: volumePlotHeight)
                            .frame(width: plotWidth, height: volumePlotHeight)
                            .offset(y: pricePlotHeight + chartSpacing)

                        // Drag Range Selection OR Hover Crosshair
                        if let dragRange,
                           points.indices.contains(dragRange.lowerBound),
                           points.indices.contains(dragRange.upperBound),
                           dragRange.lowerBound < dragRange.upperBound {
                            dragRangeOverlay(
                                range: dragRange,
                                plotWidth: plotWidth,
                                bounds: bounds
                            )
                        } else if let hoveredIndex, points.indices.contains(hoveredIndex) {
                            hoverOverlay(
                                index: hoveredIndex,
                                plotWidth: plotWidth,
                                bounds: bounds
                            )
                        }

                        // AppKit NSTrackingArea + mouseDown/mouseDragged overlay for zero-click hover & drag range selection
                        ChartHoverTrackingOverlay(
                            onHover: { localPoint, size in
                                guard dragRange == nil else { return }
                                guard let localPoint, size.width > 1, points.count > 1 else {
                                    if hoveredIndex != nil { hoveredIndex = nil }
                                    return
                                }
                                let idx = pointIndex(forX: localPoint.x, width: size.width)
                                if hoveredIndex != idx {
                                    hoveredIndex = idx
                                }
                            },
                            onDrag: { startPoint, currentPoint, size in
                                guard let startPoint, let currentPoint, size.width > 1, points.count > 1 else {
                                    if dragRange != nil { dragRange = nil }
                                    return
                                }
                                let startIdx = pointIndex(forX: startPoint.x, width: size.width)
                                let endIdx = pointIndex(forX: currentPoint.x, width: size.width)
                                let lower = min(startIdx, endIdx)
                                let upper = max(startIdx, endIdx)
                                if lower < upper {
                                    if hoveredIndex != nil { hoveredIndex = nil }
                                    let nextRange = lower...upper
                                    if dragRange != nextRange {
                                        dragRange = nextRange
                                    }
                                } else if dragRange != nil {
                                    dragRange = nil
                                }
                            },
                            onPanelInteraction: onPanelInteraction
                        )
                        .frame(width: plotWidth, height: totalTrackingHeight)
                    }
                }
                .frame(height: pricePlotHeight + chartSpacing + volumePlotHeight)

                // Right-aligned Y-Axis Labels + Optional AVG Cost Badge
                ZStack(alignment: .topTrailing) {
                    VStack(alignment: .trailing) {
                        ForEach(Array(yTicks.enumerated()), id: \.offset) { index, price in
                            Text(FinanceFormatting.plainPrice(price))
                                .font(.system(size: 9.5, weight: .medium, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.5))
                                .lineLimit(1)
                            if index < yTicks.count - 1 {
                                Spacer(minLength: 0)
                            }
                        }
                    }

                    if let avg = visibleAvgCostPrice {
                        let span = max(0.0001, bounds.max - bounds.min)
                        let rawY = pricePlotHeight - CGFloat((avg - bounds.min) / span) * pricePlotHeight
                        let clampedY = min(max(8, rawY), pricePlotHeight - 8)
                        Text("AVG")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.cyan)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.black.opacity(0.82), in: Capsule())
                            .overlay(Capsule().stroke(Color.cyan.opacity(0.6), lineWidth: 0.75))
                            .position(x: yAxisWidth - 15, y: clampedY)
                    }
                }
                .frame(width: yAxisWidth, height: pricePlotHeight, alignment: .topTrailing)
                .padding(.bottom, chartSpacing + volumePlotHeight)
            }

            // Device-local X-Axis Labels aligned to plot width
            HStack(spacing: 6) {
                GeometryReader { geo in
                    let plotWidth = geo.size.width
                    ZStack(alignment: .leading) {
                        ForEach(xTickIndices, id: \.self) { index in
                            let fraction = points.count > 1 ? CGFloat(index) / CGFloat(points.count - 1) : 0
                            let xPos = fraction * plotWidth
                            let label = FinanceFormatting.axisLabel(
                                for: points[index].date,
                                timeframe: series.timeframe,
                                timeZone: .current
                            )
                            Text(label)
                                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(0.48))
                                .fixedSize()
                                .position(x: min(max(18, xPos), max(18, plotWidth - 18)), y: xAxisHeight / 2)
                        }
                    }
                }
                .frame(height: xAxisHeight)

                Spacer()
                    .frame(width: yAxisWidth)
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func pointIndex(forX x: CGFloat, width: CGFloat) -> Int {
        guard width > 1, points.count > 1 else { return 0 }
        let clampedX = min(max(0, x), width)
        let fraction = clampedX / width
        let nearest = Int((fraction * Double(points.count - 1)).rounded())
        return min(max(0, nearest), points.count - 1)
    }

    private func activeDragRangeInfo() -> (range: ClosedRange<Int>, color: Color)? {
        guard let dragRange,
              points.indices.contains(dragRange.lowerBound),
              points.indices.contains(dragRange.upperBound),
              dragRange.lowerBound < dragRange.upperBound else {
            return nil
        }
        let delta = points[dragRange.upperBound].close - points[dragRange.lowerBound].close
        let color = delta >= 0
            ? Color(red: 0.19, green: 0.82, blue: 0.35)
            : Color(red: 1.0, green: 0.27, blue: 0.23)
        return (dragRange, color)
    }

    @ViewBuilder
    private func pricePlotCanvas(width: CGFloat, height: CGFloat, bounds: (min: Double, max: Double)) -> some View {
        let dragInfo = activeDragRangeInfo()
        let avgCost = visibleAvgCostPrice

        Canvas { context, size in
            let span = max(0.0001, bounds.max - bounds.min)
            let yForPrice: (Double) -> CGFloat = { price in
                let normalized = (price - bounds.min) / span
                return size.height - CGFloat(normalized) * size.height
            }

            // Horizontal gridlines
            for step in 0...3 {
                let y = size.height * CGFloat(step) / 3.0
                var gridPath = Path()
                gridPath.move(to: CGPoint(x: 0, y: y))
                gridPath.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(gridPath, with: .color(.white.opacity(0.07)), lineWidth: 0.75)
            }

            // Vertical gridlines
            for tickIndex in xTickIndices where points.count > 1 {
                let x = size.width * CGFloat(tickIndex) / CGFloat(points.count - 1)
                var vPath = Path()
                vPath.move(to: CGPoint(x: x, y: 0))
                vPath.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(vPath, with: .color(.white.opacity(0.05)), lineWidth: 0.75)
            }

            // Previous close dashed reference line on 1D
            if series.timeframe == .oneDay, let prev = series.previousClose ?? series.chartPreviousClose {
                let refY = yForPrice(prev)
                if refY >= 0 && refY <= size.height {
                    var refPath = Path()
                    refPath.move(to: CGPoint(x: 0, y: refY))
                    refPath.addLine(to: CGPoint(x: size.width, y: refY))
                    context.stroke(
                        refPath,
                        with: .color(.white.opacity(0.28)),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                    )
                }
            }

            // Smart AVG Price breakeven reference line when within visible Y bounds
            if let avgCost {
                let avgY = yForPrice(avgCost)
                if avgY >= 0 && avgY <= size.height {
                    var avgPath = Path()
                    avgPath.move(to: CGPoint(x: 0, y: avgY))
                    avgPath.addLine(to: CGPoint(x: size.width, y: avgY))
                    context.stroke(
                        avgPath,
                        with: .color(.cyan.opacity(0.6)),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                    )
                }
            }

            guard points.count > 1 else { return }

            var linePath = Path()
            var fillPath = Path()

            for (idx, point) in points.enumerated() {
                let x = size.width * CGFloat(idx) / CGFloat(points.count - 1)
                let y = yForPrice(point.close)
                let cgPoint = CGPoint(x: x, y: y)
                if idx == 0 {
                    linePath.move(to: cgPoint)
                    fillPath.move(to: CGPoint(x: x, y: size.height))
                    fillPath.addLine(to: cgPoint)
                } else {
                    linePath.addLine(to: cgPoint)
                    fillPath.addLine(to: cgPoint)
                }
            }
            fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
            fillPath.closeSubpath()

            if let dragInfo {
                context.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [accentColor.opacity(0.07), accentColor.opacity(0.01)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                context.stroke(
                    linePath,
                    with: .color(accentColor.opacity(0.28)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )

                let lower = dragInfo.range.lowerBound
                let upper = dragInfo.range.upperBound
                let startX = size.width * CGFloat(lower) / CGFloat(points.count - 1)
                let endX = size.width * CGFloat(upper) / CGFloat(points.count - 1)

                let bandRect = CGRect(x: startX, y: 0, width: max(1, endX - startX), height: size.height)
                context.fill(Path(bandRect), with: .color(dragInfo.color.opacity(0.05)))

                var subLine = Path()
                var subFill = Path()
                for idx in lower...upper {
                    let x = size.width * CGFloat(idx) / CGFloat(points.count - 1)
                    let y = yForPrice(points[idx].close)
                    let pt = CGPoint(x: x, y: y)
                    if idx == lower {
                        subLine.move(to: pt)
                        subFill.move(to: CGPoint(x: x, y: size.height))
                        subFill.addLine(to: pt)
                    } else {
                        subLine.addLine(to: pt)
                        subFill.addLine(to: pt)
                    }
                }
                subFill.addLine(to: CGPoint(x: endX, y: size.height))
                subFill.closeSubpath()

                context.fill(
                    subFill,
                    with: .linearGradient(
                        Gradient(colors: [dragInfo.color.opacity(0.28), dragInfo.color.opacity(0.02)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                context.stroke(
                    subLine,
                    with: .color(dragInfo.color),
                    style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round)
                )
            } else {
                context.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [accentColor.opacity(0.24), accentColor.opacity(0.01)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                context.stroke(
                    linePath,
                    with: .color(accentColor),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }

    @ViewBuilder
    private func volumeStripCanvas(width: CGFloat, height: CGFloat) -> some View {
        let dragInfo = activeDragRangeInfo()

        Canvas { context, size in
            var baseline = Path()
            baseline.move(to: CGPoint(x: 0, y: size.height - 0.5))
            baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
            context.stroke(baseline, with: .color(.white.opacity(0.08)), lineWidth: 0.75)

            guard !points.isEmpty else { return }

            let binCount = min(points.count, 130)
            var bins: [(volume: Double, containsHovered: Bool, inDragRange: Bool)] = Array(repeating: (0, false, false), count: binCount)

            for (idx, point) in points.enumerated() {
                let binIdx = points.count == 1
                    ? 0
                    : min(binCount - 1, Int((Double(idx) / Double(points.count)) * Double(binCount)))
                bins[binIdx].volume += point.volume
                if hoveredIndex == idx {
                    bins[binIdx].containsHovered = true
                }
                if let dragInfo, dragInfo.range.contains(idx) {
                    bins[binIdx].inDragRange = true
                }
            }

            let positiveVolumes = bins.map(\.volume).filter { $0 > 0 }.sorted()
            guard !positiveVolumes.isEmpty else { return }

            let p95Index = min(positiveVolumes.count - 1, Int(Double(positiveVolumes.count - 1) * 0.95))
            let visualScale = max(positiveVolumes[p95Index] * 1.15, positiveVolumes[0])
            guard visualScale > 0 else { return }

            let slotWidth = size.width / CGFloat(binCount)
            let barWidth = max(1.4, min(4.5, slotWidth * 0.72))

            for (binIdx, bin) in bins.enumerated() where bin.volume > 0 {
                let centerX = (CGFloat(binIdx) + 0.5) * slotWidth
                let ratio = min(1.0, bin.volume / visualScale)
                let barHeight = max(2.0, CGFloat(ratio) * (size.height - 2.5))
                let rect = CGRect(
                    x: min(max(0, centerX - barWidth / 2), size.width - barWidth),
                    y: size.height - barHeight,
                    width: barWidth,
                    height: barHeight
                )
                let barColor: Color
                if let dragInfo {
                    barColor = bin.inDragRange ? dragInfo.color.opacity(0.85) : Color.white.opacity(0.14)
                } else {
                    barColor = bin.containsHovered ? accentColor.opacity(0.95) : Color.white.opacity(0.28)
                }
                context.fill(Path(roundedRect: rect, cornerRadius: 0.8), with: .color(barColor))
            }
        }
    }

    @ViewBuilder
    private func dragRangeOverlay(range: ClosedRange<Int>, plotWidth: CGFloat, bounds: (min: Double, max: Double)) -> some View {
        let lower = range.lowerBound
        let upper = range.upperBound
        let startPoint = points[lower]
        let endPoint = points[upper]

        let x1 = (points.count > 1 ? CGFloat(lower) / CGFloat(points.count - 1) : 0) * plotWidth
        let x2 = (points.count > 1 ? CGFloat(upper) / CGFloat(points.count - 1) : 0) * plotWidth
        let span = max(0.0001, bounds.max - bounds.min)
        let y1 = pricePlotHeight - CGFloat((startPoint.close - bounds.min) / span) * pricePlotHeight
        let y2 = pricePlotHeight - CGFloat((endPoint.close - bounds.min) / span) * pricePlotHeight
        let totalHeight = pricePlotHeight + chartSpacing + volumePlotHeight

        let delta = endPoint.close - startPoint.close
        let percent = startPoint.close > 0 ? (delta / startPoint.close) * 100.0 : 0
        let rangeColor = delta >= 0
            ? Color(red: 0.19, green: 0.82, blue: 0.35)
            : Color(red: 1.0, green: 0.27, blue: 0.23)

        let periodText = FinanceFormatting.rangeTimestamp(
            from: startPoint.date,
            to: endPoint.date,
            timeframe: series.timeframe,
            timeZone: .current
        )
        let deltaText = FinanceFormatting.currency(delta, signed: true, referencePrice: startPoint.close)
        let percentText = FinanceFormatting.percent(percent)
        let midX = (x1 + x2) / 2

        ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: x1, y: 0))
                path.addLine(to: CGPoint(x: x1, y: totalHeight))
                path.move(to: CGPoint(x: x2, y: 0))
                path.addLine(to: CGPoint(x: x2, y: totalHeight))
            }
            .stroke(rangeColor.opacity(0.75), lineWidth: 1.1)

            ForEach([(x1, y1), (x2, y2)], id: \.0) { pt in
                Circle()
                    .fill(rangeColor.opacity(0.26))
                    .frame(width: 14, height: 14)
                    .position(x: pt.0, y: pt.1)
                Circle()
                    .fill(rangeColor)
                    .frame(width: 7.5, height: 7.5)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.4))
                    .position(x: pt.0, y: pt.1)
            }

            VStack(spacing: 1) {
                Text(periodText)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                HStack(spacing: 6) {
                    Text(deltaText)
                    Text(percentText)
                }
                .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(rangeColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(rangeColor.opacity(0.45), lineWidth: 0.75)
            )
            .fixedSize()
            .position(x: min(max(88, midX), max(88, plotWidth - 88)), y: 18)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func hoverOverlay(index: Int, plotWidth: CGFloat, bounds: (min: Double, max: Double)) -> some View {
        let point = points[index]
        let xFraction = points.count > 1 ? CGFloat(index) / CGFloat(points.count - 1) : 0
        let x = xFraction * plotWidth
        let span = max(0.0001, bounds.max - bounds.min)
        let y = pricePlotHeight - CGFloat((point.close - bounds.min) / span) * pricePlotHeight
        let totalHeight = pricePlotHeight + chartSpacing + volumePlotHeight

        let timestamp = FinanceFormatting.hoverTimestamp(
            for: point.date,
            timeframe: series.timeframe,
            timeZone: .current
        )
        let calloutText = "\(FinanceFormatting.price(point.close))  •  \(timestamp)"

        ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: totalHeight))
            }
            .stroke(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

            Circle()
                .fill(accentColor.opacity(0.28))
                .frame(width: 16, height: 16)
                .position(x: x, y: y)

            Circle()
                .fill(accentColor)
                .frame(width: 8, height: 8)
                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                .position(x: x, y: y)

            Text(calloutText)
                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.78), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.75))
                .fixedSize()
                .position(x: min(max(72, x), max(72, plotWidth - 72)), y: 12)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - AppKit NSTrackingArea Hover & Drag Range Overlay (Non-Activating NSPanel Safe)

private struct FinanceWindowFocusBridge: NSViewRepresentable {
    let onWindowAttached: (NSWindow) -> Void

    func makeNSView(context: Context) -> FocusObserverNSView {
        let view = FocusObserverNSView()
        view.onWindowAttached = onWindowAttached
        return view
    }

    func updateNSView(_ nsView: FocusObserverNSView, context: Context) {
        nsView.onWindowAttached = onWindowAttached
    }

    final class FocusObserverNSView: NSView {
        var onWindowAttached: ((NSWindow) -> Void)?
        private var hasAttachedToWindow = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !hasAttachedToWindow, let window else { return }
            hasAttachedToWindow = true
            DispatchQueue.main.async { [onWindowAttached] in
                onWindowAttached?(window)
            }
        }
    }
}

private struct ChartHoverTrackingOverlay: NSViewRepresentable {
    let onHover: (_ localPoint: CGPoint?, _ boundsSize: CGSize) -> Void
    let onDrag: (_ startPoint: CGPoint?, _ currentPoint: CGPoint?, _ boundsSize: CGSize) -> Void
    let onPanelInteraction: () -> Void

    func makeNSView(context: Context) -> ChartTrackingNSView {
        let view = ChartTrackingNSView()
        view.onHover = onHover
        view.onDrag = onDrag
        view.onPanelInteraction = onPanelInteraction
        return view
    }

    func updateNSView(_ nsView: ChartTrackingNSView, context: Context) {
        nsView.onHover = onHover
        nsView.onDrag = onDrag
        nsView.onPanelInteraction = onPanelInteraction
    }
}

private final class ChartTrackingNSView: NSView {
    var onHover: ((_ localPoint: CGPoint?, _ boundsSize: CGSize) -> Void)?
    var onDrag: ((_ startPoint: CGPoint?, _ currentPoint: CGPoint?, _ boundsSize: CGSize) -> Void)?
    var onPanelInteraction: (() -> Void)?

    private var dragStartPoint: CGPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        guard dragStartPoint == nil else { return }
        reportHover(event: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard dragStartPoint == nil else { return }
        reportHover(event: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard dragStartPoint == nil else { return }
        onHover?(nil, bounds.size)
    }

    override func mouseDown(with event: NSEvent) {
        onPanelInteraction?()
        let local = convert(event.locationInWindow, from: nil)
        dragStartPoint = clamped(local)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartPoint else { return }
        let local = clamped(convert(event.locationInWindow, from: nil))
        if abs(local.x - start.x) >= 3 {
            onDrag?(start, local, bounds.size)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        dragStartPoint = nil
        onDrag?(nil, nil, bounds.size)
        if bounds.contains(local) {
            onHover?(local, bounds.size)
        } else {
            onHover?(nil, bounds.size)
        }
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(0, point.x), bounds.width),
            y: min(max(0, point.y), bounds.height)
        )
    }

    private func reportHover(event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if bounds.contains(local) {
            onHover?(local, bounds.size)
        } else {
            onHover?(nil, bounds.size)
        }
    }
}
