//
//  FinanceWidgetView.swift
//  Sapphire
//
//  Compact widget card shown in the expanded notch widget strip.
//

import SwiftUI

struct FinanceWidgetView: View {
    @ObservedSettings private var settings: SettingsObserver
    @ObservedObject private var service = FinanceAPIService.shared

    private var activeSymbol: String {
        settings.settings.value.currentFinanceFavoriteSymbol() ?? "AAPL"
    }

    private var activeQuote: FinanceQuote? {
        service.cachedQuote(symbol: activeSymbol)
    }

    private var displayInfo: (priceText: String, percentText: String, isPositive: Bool, sessionBadge: String?) {
        guard let quote = activeQuote else {
            return ("—", "0.00%", true, nil)
        }
        if settings.settings.financeShowExtendedHoursInNotch,
           quote.marketState != .regular,
           let ext = quote.activeExtendedQuote {
            return (
                FinanceFormatting.price(ext.price),
                FinanceFormatting.percent(ext.changePercent),
                ext.change >= 0,
                ext.compactBadge
            )
        }
        return (
            FinanceFormatting.price(quote.price),
            FinanceFormatting.percent(quote.changePercent),
            quote.change >= 0,
            nil
        )
    }

    private var accentColor: Color {
        displayInfo.isPositive ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 1.0, green: 0.27, blue: 0.23)
    }

    private var positionMetrics: FinancePositionMetrics? {
        FinancePositionMetrics.calculate(
            symbol: activeSymbol,
            settings: settings.settings.value,
            quotes: service.quotes
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: displayInfo.isPositive ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accentColor)

                Text(activeSymbol)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if let badge = displayInfo.sessionBadge {
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                }

                Spacer(minLength: 4)

                if settings.settings.financeFavoriteSymbols.count > 1 {
                    HStack(spacing: 2) {
                        cycleButton(systemName: "chevron.left", step: -1)
                        cycleButton(systemName: "chevron.right", step: 1)
                    }
                }
            }

            if activeQuote != nil {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(displayInfo.priceText)
                        .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Spacer(minLength: 2)

                    Text(displayInfo.percentText)
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accentColor.opacity(0.16), in: Capsule())
                        .lineLimit(1)
                }
            } else {
                Text("Loading quote…")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            }

            if let metrics = positionMetrics, metrics.shares > 0 {
                let isPrivacy = settings.settings.financePrivacyMode
                HStack(spacing: 4) {
                    Text(isPrivacy ? "\(FinanceFormatting.privacyMask) sh" : "\(FinanceFormatting.shares(metrics.shares)) sh")
                        .foregroundStyle(.white.opacity(0.65))
                    Text("•")
                        .foregroundStyle(.white.opacity(0.35))
                    Text(isPrivacy ? FinanceFormatting.percent(metrics.unrealizedPLPercent) : FinanceFormatting.currency(metrics.unrealizedPL, signed: true))
                        .foregroundStyle(metrics.unrealizedPL >= 0 ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 1.0, green: 0.27, blue: 0.23))
                }
                .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                .lineLimit(1)
            } else if let quote = activeQuote {
                Text(quote.name)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 190, height: 84, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        )
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .contentShape(Rectangle())
        .task(id: activeSymbol) {
            await service.fetchAllPortfolioQuotes(
                symbols: FinancePositionMetrics.allPortfolioSymbols(settings: settings.settings.value)
            )
        }
    }

    private func cycleButton(systemName: String, step: Int) -> some View {
        Button {
            let count = settings.settings.financeFavoriteSymbols.count
            guard count > 1 else { return }
            let current = settings.settings.financeFavoriteSymbolIndex
            let next = (current + step + count) % count
            SettingsModel.shared.settings.financeFavoriteSymbolIndex = next
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.65))
                .frame(width: 16, height: 16)
                .background(Color.white.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
    }
}
