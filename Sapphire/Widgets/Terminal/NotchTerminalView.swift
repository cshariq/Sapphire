import SwiftUI

struct NotchTerminalView: View {
    @Binding var navigationStack: [NotchWidgetMode]

    @ObservedSettings private var settings: SettingsObserver
    @ObservedObject private var manager = NotchTerminalManager.shared

    var body: some View {
        let size = settings.settings.terminalPanelSize.contentSize(fitting: NSScreen.main?.visibleFrame.size)
        VStack(spacing: 6) {
            if manager.isLocked {
                notice("lock.fill", Text("Unlock your Mac to use the terminal."))
            } else if manager.isUnavailable {
                notice("exclamationmark.triangle.fill", Text("The terminal couldn't start. Try reinstalling Sapphire."))
            } else {
                TerminalTabBar(manager: manager, width: size.width)
                if let session = manager.selected {
                    TerminalPane(session: session)
                        .id(session.id)
                } else {
                    Color.clear
                }
            }
        }
        .padding(.bottom, 10)
        .frame(width: size.width, height: size.height)
        .onAppear { manager.prepare() }
        .onChange(of: manager.sessions.isEmpty) { _, isEmpty in
            if isEmpty { leave() }
        }
        .onChange(of: manager.isLocked) { _, isLocked in
            if isLocked { leave() }
        }
    }

    private func leave() {
        guard navigationStack.last == .terminal else { return }
        if navigationStack.count > 1 {
            navigationStack.removeLast()
        } else {
            navigationStack = [.defaultWidgets]
        }
    }

    private func notice(_ systemImage: String, _ text: Text) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.secondary)
            text
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TerminalTabBar: View {
    @ObservedObject var manager: NotchTerminalManager
    let width: CGFloat

    private var tabWidth: CGFloat {
        let available = width - 52
        return min(180, available / CGFloat(max(1, manager.sessions.count)) - 4)
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(manager.sessions) { session in
                TerminalTab(
                    session: session,
                    isSelected: session.id == manager.selectedID,
                    maximumWidth: tabWidth,
                    onSelect: { manager.select(session) },
                    onClose: { manager.close(session) }
                )
            }
            Spacer(minLength: 0)
            Button(action: manager.newSession) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(manager.sessions.count >= NotchTerminalManager.maximumSessions)
            .help(Text("New Tab"))
            .accessibilityLabel(Text("New Tab"))
        }
        .frame(height: 22)
        .padding(.horizontal, 8)
    }
}

private struct TerminalTab: View {
    @ObservedObject var session: TerminalSession
    let isSelected: Bool
    let maximumWidth: CGFloat
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovered = false

    private var title: Text {
        session.title.map { Text(verbatim: $0) } ?? Text("Terminal")
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "terminal")
                .font(.system(size: 9, weight: .semibold))
                .opacity(0.6)
            title
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered ? 0.8 : 0)
            .help(Text("Close Tab"))
            .accessibilityLabel(Text("Close Tab"))
        }
        .foregroundStyle(.white.opacity(isSelected ? 0.95 : 0.55))
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(maxWidth: maximumWidth, minHeight: 22, maxHeight: 22)
        .fixedSize(horizontal: true, vertical: true)
        .background(Capsule().fill(.white.opacity(isSelected ? 0.14 : isHovered ? 0.08 : 0)))
        .contentShape(Capsule())
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct TerminalPane: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        TerminalSurfaceHost(session: session)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .bottom) {
                if let confirmation = session.confirmation {
                    TerminalConfirmationBar(confirmation: confirmation, onAnswer: session.answer)
                        .padding(8)
                }
            }
    }
}

private struct TerminalConfirmationBar: View {
    let confirmation: TerminalConfirmation
    let onAnswer: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text(confirmation.kind == .paste ? "Paste this text?" : "Let this command copy to your clipboard?")
                    .font(.system(size: 12, weight: .semibold))
                if confirmation.kind == .paste {
                    Text("It has more than one line, so parts of it could run right away.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: confirmation.text.prefix(300).split(whereSeparator: \.isNewline).prefix(2).joined(separator: " ⏎ "))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Button("Cancel") { onAnswer(false) }
                .keyboardShortcut(.cancelAction)
            Button(confirmation.kind == .paste ? "Paste" : "Allow") { onAnswer(true) }
                .buttonStyle(.borderedProminent)
        }
        .controlSize(.small)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.16)))
        .foregroundStyle(.white)
    }
}

private struct TerminalSurfaceHost: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> TerminalHostView {
        let host = TerminalHostView()
        host.show(session.view)
        return host
    }

    func updateNSView(_ host: TerminalHostView, context: Context) {
        host.show(session.view)
    }

    static func dismantleNSView(_ host: TerminalHostView, coordinator: ()) {
        host.subviews.forEach { $0.removeFromSuperview() }
    }
}

private final class TerminalHostView: NSView {
    func show(_ view: TerminalSurfaceView) {
        guard view.superview !== self else { return }
        subviews.forEach { $0.removeFromSuperview() }
        view.frame = bounds
        addSubview(view)
    }
}
