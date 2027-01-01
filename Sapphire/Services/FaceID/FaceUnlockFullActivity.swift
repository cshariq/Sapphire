import AppKit
import SwiftUI

enum FaceUnlockFullPlacement: Equatable {
    case lockScreen
    case prompt
}

struct FaceUnlockFullLayout: Equatable {
    static let largestSymbol: CGFloat = 74
    static let smallestSymbol: CGFloat = 24
    static let clockClearance: CGFloat = 6
    static let captionHeight: CGFloat = 16

    static func morph(opening: Bool, reduceMotion: Bool) -> Animation {
        if reduceMotion { return .notchMorphSpring(response: 0.4, dampingFraction: 1) }
        return opening
            ? .notchMorphSpring(response: 0.34, dampingFraction: 0.78)
            : .notchMorphSpring(response: 0.3, dampingFraction: 0.95)
    }

    let symbol: CGFloat
    let symbolTop: CGFloat
    let captionTop: CGFloat?
    let height: CGFloat
    let width: CGFloat
    let cornerRadius: CGFloat

    init?(placement: FaceUnlockFullPlacement, bandHeight: CGFloat, hasCamera: Bool, available: CGFloat) {
        let caption = placement == .prompt ? Self.captionHeight + 6 : 0
        let topShare: CGFloat = hasCamera ? 0.08 : 0.3
        let bottomShare: CGFloat = hasCamera ? 0.22 : 0.3
        let reserved = hasCamera ? bandHeight : 0
        let fitted = (available - reserved - caption) / (1 + topShare + bottomShare)
        let symbol = min(Self.largestSymbol, fitted).rounded(.down)
        guard symbol >= Self.smallestSymbol else { return nil }

        let top = (symbol * topShare).rounded()
        let total = reserved + top + symbol + caption + (symbol * bottomShare).rounded()
        self.symbol = symbol
        symbolTop = reserved + top - bandHeight
        captionTop = caption > 0 ? symbolTop + symbol + 6 : nil
        height = max(0, total - bandHeight)
        width = max((symbol * 2).rounded(), total)
        cornerRadius = min(40, (total * 0.3).rounded())
    }

    @MainActor
    static func resolve(
        for data: StandardActivityData, config: ResolvedNotchConfiguration, screen: NSScreen?
    ) -> FaceUnlockFullLayout? {
        guard let placement = data.fullFacePlacement else { return nil }
        let bandHeight = config.initialSize.height
        let hasCamera = !config.isFloatingIsland && (screen?.safeAreaInsets.top ?? 0) > 0
        let available: CGFloat
        if placement == .lockScreen, let screen {
            let topOffset = max(0, config.topInset - config.topBuffer)
            available = screen.frame.maxY - LockScreenConfiguration.clockTopY(on: screen) - clockClearance - topOffset
        } else {
            available = .infinity
        }
        return FaceUnlockFullLayout(
            placement: placement, bandHeight: bandHeight, hasCamera: hasCamera, available: available
        )
    }
}

@MainActor
final class FaceUnlockExpansion {
    private(set) var isExpanded = false
    private var phase: FaceUnlockPhase = .hidden
    private var pendingCollapse: DispatchWorkItem?
    private let onChange: (Bool) -> Void

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
    }

    static func lifetime(of phase: FaceUnlockPhase) -> TimeInterval? {
        switch phase {
        case .scanning, .awaitingKey: 6
        case .rejected: 1.7
        case .hidden, .recognized, .unlocked: nil
        }
    }

    static func expands(from previous: FaceUnlockPhase, to next: FaceUnlockPhase) -> Bool {
        switch next {
        case .hidden: false
        case .scanning, .recognized, .awaitingKey, .rejected: true
        case .unlocked: previous == .recognized || previous == .awaitingKey
        }
    }

    func update(_ next: FaceUnlockPhase) {
        guard next != phase else { return }
        let expands = Self.expands(from: phase, to: next)
        phase = next
        pendingCollapse?.cancel()
        pendingCollapse = nil
        set(expands)
        guard expands, let lifetime = Self.lifetime(of: next) else { return }
        let work = DispatchWorkItem { [weak self] in self?.set(false) }
        pendingCollapse = work
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime, execute: work)
    }

    private func set(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        onChange(expanded)
    }
}

struct FaceUnlockFullActivityView: View {
    @EnvironmentObject private var lockScreenState: LockScreenState
    let layout: FaceUnlockFullLayout
    var prompt: FaceIDPromptBadge.State?

    var body: some View {
        ZStack(alignment: .top) {
            FaceUnlockFullSymbol(
                phase: prompt.map { $0.facePhase ?? .hidden } ?? lockScreenState.faceUnlockPhase,
                attempt: prompt == nil ? lockScreenState.faceIDMissCount : 0,
                size: layout.symbol,
                confirmsWithSpace: SettingsModel.shared.current.faceIDConfirmKey == .space
            )
            .offset(y: layout.symbolTop)

            if let prompt, let captionTop = layout.captionTop {
                let caption = prompt == .pressReturn ? prompt.text : prompt.shortText
                Text(caption)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .id(caption)
                    .transition(.opacity)
                    .frame(width: layout.width - 24, height: FaceUnlockFullLayout.captionHeight)
                    .offset(y: captionTop)
                    .animation(.easeInOut(duration: 0.2), value: caption)
            }
        }
        .frame(width: layout.width, height: layout.height, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(prompt?.text ?? FaceUnlockFullSymbolView.label(for: lockScreenState.faceUnlockPhase))
    }
}
