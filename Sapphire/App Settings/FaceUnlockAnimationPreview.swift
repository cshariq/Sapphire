import SwiftUI

struct FaceUnlockAnimationPreview: View {
    let style: FaceUnlockAnimationStyle

    @StateObject private var state = LockScreenState()
    @State private var playback: Task<Void, Never>?
    @State private var expansion: FaceUnlockExpansion?
    @State private var isExpanded = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let bandHeight: CGFloat = 34
    private static let fullLayout = FaceUnlockFullLayout(
        placement: .lockScreen, bandHeight: bandHeight, hasCamera: true, available: 122
    )

    private var openLayout: FaceUnlockFullLayout? { style == .full && isExpanded ? Self.fullLayout : nil }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            notch
                .id(style)
                .environmentObject(state)
                .frame(height: style == .full ? Self.bandHeight + (Self.fullLayout?.height ?? 0) : Self.bandHeight, alignment: .top)

            Spacer(minLength: 0)

            HStack(spacing: 14) {
                Button("Unlock") { play(recognized: true) }
                Button("Not recognized") { play(recognized: false) }
            }
            .frame(height: Self.bandHeight)
        }
        .buttonStyle(.bordered)
        .onAppear {
            state.isFaceIDEnabled = true
            expansion = FaceUnlockExpansion { expanded in
                withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : .spring(response: 0.34, dampingFraction: expanded ? 0.78 : 0.95)) {
                    isExpanded = expanded
                }
            }
            play(recognized: true)
        }
        .onChange(of: style) { _, _ in play(recognized: true) }
        .onDisappear { playback?.cancel() }
    }

    private var notch: some View {
        let layout = openLayout
        return ZStack(alignment: .top) {
            HStack(spacing: 0) {
                LockScreenLiveActivityView.left(style: style, isHidden: layout != nil)
                    .frame(width: 30)
                Spacer(minLength: 0)
                LockScreenLiveActivityView.right(style: style, isHidden: layout != nil)
                    .frame(width: 30)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.bandHeight)

            if let layout {
                FaceUnlockFullActivityView(layout: layout)
                    .offset(y: Self.bandHeight)
                    .transition(.opacity.combined(with: .scale(scale: 0.82, anchor: .top)))
            }
        }
        .frame(width: layout == nil ? 230 : 200, height: Self.bandHeight + (layout?.height ?? 0), alignment: .top)
        .background(.black)
        .clipShape(UnevenRoundedRectangle(
            bottomLeadingRadius: layout?.cornerRadius ?? 13, bottomTrailingRadius: layout?.cornerRadius ?? 13, style: .continuous
        ))
        .frame(width: 230)
    }

    private func change(_ body: () -> Void) {
        body()
        expansion?.update(state.faceUnlockPhase)
    }

    private func play(recognized: Bool) {
        playback?.cancel()
        playback = Task { @MainActor in
            change {
                state.isUnlocked = false
                state.isFaceIDRecognized = false
                state.faceIDRequiresPassword = false
                state.isAuthenticating = true
            }
            guard await pause(0.9) else { return }
            if recognized {
                change { state.isFaceIDRecognized = true }
                guard await pause(0.6) else { return }
                change {
                    state.isUnlocked = true
                    state.isFaceIDRecognized = false
                }
            } else {
                change { state.faceIDRequiresPassword = true }
            }
            guard await pause(style == .full ? 1.5 : 2.4) else { return }
            change {
                state.isUnlocked = false
                state.faceIDRequiresPassword = false
                state.isAuthenticating = style != .full
            }
        }
    }

    private func pause(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return !Task.isCancelled
    }
}
