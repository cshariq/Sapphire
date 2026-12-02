//
//  FinanceLiveActivityView.swift
//  Sapphire
//
//  Compact live activity views rendered in the collapsed notch wings.
//

import SwiftUI

enum FinanceLiveActivityView {
    @ViewBuilder
    static func left(for payload: FinancePayload) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: payload.isPositive ? "chart.line.uptrend.xyaxis" : "chart.line.downtrend.xyaxis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(payload.isPositive ? Color.green : Color.red)

            Text(payload.modeLabel ?? payload.symbol)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)

            if let sessionBadge = payload.sessionBadge {
                Text(sessionBadge)
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.orange)
                    .padding(.horizontal, 3.5)
                    .padding(.vertical, 1)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    static func right(for payload: FinancePayload) -> some View {
        let deltaColor: Color = payload.isPositive ? Color.green : Color.red
        HStack(spacing: 3.5) {
            Text(payload.price)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)

            Text(payload.changePercent)
                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(deltaColor)
                .padding(.horizontal, 3.5)
                .padding(.vertical, 1.5)
                .background(deltaColor.opacity(0.18), in: Capsule())
                .lineLimit(1)
        }
    }
}
