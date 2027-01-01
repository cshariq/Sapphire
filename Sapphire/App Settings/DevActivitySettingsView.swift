import SwiftUI

struct DevActivitySettingsView: View {
    @EditingSettings var settings: SettingsEditingSession
    @ObservedObject private var monitor = DevActivityMonitor.shared
    @ObservedObject private var shortcutRecorder = GlobalShortcutRecorder.shared

    private func kindBinding(_ kind: DevTaskKind, keyPath: WritableKeyPath<Settings, Set<String>>) -> Binding<Bool> {
        Binding(
            get: { settings.settings[keyPath: keyPath].contains(kind.rawValue) },
            set: { isOn in
                if isOn {
                    settings.settings[keyPath: keyPath].insert(kind.rawValue)
                } else {
                    settings.settings[keyPath: keyPath].remove(kind.rawValue)
                }
            }
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                Text("Dev Activity")
                    .font(.largeTitle.bold())
                    .padding(.bottom)

                detectionSection
                whatIsRunningSection
                accuracySection
                stayAwakeSection
                terminalSection
                supportedToolsSection
            }
            .padding(25)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear { monitor.refreshNow() }
    }

    private var detectionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToggleRow(
                title: "Show Running Work in the Notch",
                description: "Surface a live activity while an AI agent, a build, or a terminal command is running.",
                isOn: $settings.settings.devActivityEnabled
            )

            Divider().padding(.leading, 20)

            ToggleRow(
                title: "AI Agents",
                description: "Claude, Codex, Cursor, Antigravity, GitHub Copilot, Devin/Windsurf, Gemini, Aider, and other coding agents.",
                isOn: kindBinding(.ai, keyPath: \.devActivityKinds)
            )

            Divider().padding(.leading, 20)

            ToggleRow(
                title: "Builds & Tests",
                description: "Xcode, Android Studio and Gradle, Swift, cargo, Go, npm, make, Docker, and test runs.",
                isOn: kindBinding(.build, keyPath: \.devActivityKinds)
            )

            Divider().padding(.leading, 20)

            ToggleRow(
                title: "Terminal Commands",
                description: "Anything long-running you started in Terminal, iTerm, Warp, Ghostty, or an editor's built-in terminal. Watchers and dev servers are ignored, since they never finish.",
                isOn: kindBinding(.command, keyPath: \.devActivityKinds)
            )

            Divider().padding(.leading, 20)

            ToggleRow(
                title: "Prioritize Over Other Activities",
                description: "Rank running work alongside notifications instead of with the ambient readouts, so it shows even while music is playing.",
                isOn: $settings.settings.devActivityHighPriority
            )

            Divider().padding(.leading, 20)

            ToggleRow(
                title: "Open Details on Click",
                description: "Clicking the activity opens what the task is doing: an agent's conversation, a command's terminal output, its processes, and a box to send a message or command back to it.",
                isOn: $settings.settings.devActivityOpenOnClick
            )

            Divider().padding(.leading, 20)

            ToggleRow(
                title: "Dev Widget",
                description: "A widget in the notch with running work and today's Claude Code, Codex, Cursor, Antigravity and Gemini usage. Click it for the full dashboard and a command runner.",
                isOn: $settings.settings.devWidgetEnabled
            )
        }
        .modifier(SettingsContainerModifier())
    }

    private var whatIsRunningSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Detected Right Now")
                    .font(.system(size: 14, weight: .medium))
                Spacer()
                Button("Refresh") { monitor.refreshNow() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            .padding()

            Divider().padding(.leading, 20)

            if monitor.tasks.isEmpty {
                Text(settings.settings.devActivityEnabled || settings.settings.devWidgetEnabled || settings.settings.caffeinateAutoDuringTasks
                     ? "Nothing running. Start a build or send an agent a prompt and it will appear here."
                     : "Detection is off. Turn on the notch activity or auto-caffeinate above to start watching.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                ForEach(monitor.tasks) { task in
                    DevTaskRow(task: task)
                    if task.id != monitor.tasks.last?.id {
                        Divider().padding(.leading, 20)
                    }
                }
            }
        }
        .modifier(SettingsContainerModifier())
    }

    private var accuracySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToggleRow(
                title: "Detect Agents Inside Editors",
                description: "Cursor, Antigravity, Devin, VS Code and Zed keep their agent in the editor process, so activity there is inferred from how hard it is working. Turn this off if idle typing registers as a running agent.",
                isOn: $settings.settings.devActivityDetectIDEAgents
            )

            Divider().padding(.leading, 20)

            VStack(alignment: .leading, spacing: 4) {
                CustomSliderRowView(
                    label: "Sensitivity",
                    value: $settings.settings.devActivitySensitivity,
                    range: 0.4...2.0,
                    specifier: "%.1f×"
                )
                Text("Lower catches quieter work but may misread a busy editor as a running agent. Higher only reports sustained activity. Command-line tools that only exist while they run are unaffected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
        .modifier(SettingsContainerModifier())
    }

    private var stayAwakeSection: some View { CaffeineAutoTaskSettingsView() }

    private var terminalSection: some View {
        SettingsCard(title: "Terminal") {
            ToggleRow(
                title: "Terminal in the Notch",
                description: "Add a terminal to the notch bar, powered by Ghostty. Your tabs keep running while the notch is closed, and end when Sapphire quits.",
                isOn: $settings.settings.terminalIconEnabled
            )

            if settings.settings.terminalIconEnabled {
                Divider().padding(.leading, 20)
                terminalShortcutRow

                Divider().padding(.leading, 20)
                SegmentedSettingRow(
                    title: "Terminal Size",
                    description: "How much room the terminal gets when the notch opens.",
                    selection: $settings.settings.terminalPanelSize
                ) {
                    Text("Small").tag(TerminalPanelSize.compact)
                    Text("Medium").tag(TerminalPanelSize.standard)
                    Text("Large").tag(TerminalPanelSize.large)
                }

                Divider().padding(.leading, 20)
                CustomSliderRowView(
                    label: "Terminal Text Size",
                    value: $settings.settings.terminalFontSize,
                    range: TerminalConfiguration.fontSizeRange,
                    specifier: "%.0f pt"
                )

                Divider().padding(.leading, 20)
                ToggleRow(
                    title: "Use My Ghostty Settings",
                    description: "Follow the font, colors and key bindings in your Ghostty config file, if you have one.",
                    isOn: $settings.settings.terminalUsesGhosttyConfig
                )
            }
        }
    }

    private var terminalShortcutRow: some View {
        let shortcut = settings.settings.terminalShortcut
        let isRecording = shortcutRecorder.isRecording && shortcutRecorder.recordingIdentifier == "terminalShortcut"
        return HStack {
            SettingsRowLabel(title: "Keyboard Shortcut", description: "Open or close the terminal from anywhere.")
            Spacer()
            Button {
                if isRecording {
                    shortcutRecorder.stopRecording()
                } else {
                    shortcutRecorder.startRecording(identifier: "terminalShortcut") { key, flags in
                        settings.settings.terminalShortcut = KeyboardShortcut(key: key, modifiers: flags)
                    }
                }
            } label: {
                Group {
                    if isRecording {
                        Text("Press a shortcut")
                    } else if shortcut.key.isEmpty {
                        Text("Record")
                    } else {
                        Text(verbatim: "\(KeyboardShortcutHelper.description(for: shortcut.modifiers)) \(shortcut.key)")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                    }
                }
                .frame(minWidth: 100)
            }
            .disabled(shortcutRecorder.isRecording && !isRecording)
            if !shortcut.key.isEmpty {
                Button {
                    settings.settings.terminalShortcut = KeyboardShortcut(key: "", modifiers: [])
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(Text("Remove Shortcut"))
                .accessibilityLabel(Text("Remove Shortcut"))
            }
        }
        .padding()
    }

    private var supportedToolsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How Detection Works")
                .font(.system(size: 14, weight: .medium))

            Text("""
            Sapphire watches your own processes. Nothing is read from inside an app, no accessibility \
            permission is used, and nothing leaves the Mac.

            Tools that only exist while they run (xcodebuild, cargo, gradle, npm run build, a command you \
            typed) are detected the moment they start. Tools that stay resident between turns (Claude, \
            Codex, an editor's built-in agent, a Gradle daemon) are reported only while they are \
            working. Sensitivity sets how much activity counts as working.
            """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SettingsContainerModifier())
    }
}

private struct DevTaskRow: View {
    let task: DevTask

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: task.tool.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(task.tool.tint)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: task.title)
                    .font(.system(size: 13, weight: .medium))
                HStack(spacing: 6) {
                    Text(task.kind.displayName)
                    if !task.detail.isEmpty {
                        Text("·")
                        Text(verbatim: task.detail)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Text(DevTaskFormatting.elapsed(task.elapsed))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

enum DevTaskFormatting {
    static func elapsed(_ interval: TimeInterval) -> String {
        let total = Int(max(0, interval))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60

        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds) }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

struct CaffeineAutoTaskSettingsView: View {
    @EditingSettings var settings: SettingsEditingSession
    @ObservedObject private var monitor = DevActivityMonitor.shared

    private var unmonitoredKinds: [DevTaskKind] {
        DevTaskKind.allCases.filter {
            settings.settings.caffeinateAutoTaskKinds.contains($0.rawValue)
                && !settings.settings.devActivityKinds.contains($0.rawValue)
        }
    }

    private var runningSummary: String {
        let kinds = settings.settings.caffeinateAutoTaskKinds
        let relevant = monitor.tasks.filter { kinds.contains($0.kind.rawValue) }
        guard let first = relevant.first else { return String(localized: "Nothing running") }
        if relevant.count == 1 { return first.title }
        return String(localized: "\(first.title) + \(String(relevant.count - 1)) more")
    }

    private func kindBinding(_ kind: DevTaskKind) -> Binding<Bool> {
        Binding(
            get: { settings.settings.caffeinateAutoTaskKinds.contains(kind.rawValue) },
            set: { isOn in
                if isOn {
                    settings.settings.caffeinateAutoTaskKinds.insert(kind.rawValue)
                } else {
                    settings.settings.caffeinateAutoTaskKinds.remove(kind.rawValue)
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToggleRow(
                title: "Keep Awake While a Task Runs",
                description: "Automatically turn caffeinate on when an AI agent, build, or terminal command starts, and off again once everything finishes. Caffeinate you switched on yourself is never turned off by this.",
                isOn: $settings.settings.caffeinateAutoDuringTasks
            )

            if settings.settings.caffeinateAutoDuringTasks {
                Divider().padding(.leading, 20)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Currently Detected")
                        Text(verbatim: runningSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Circle()
                        .fill(monitor.isBusy ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                }
                .padding()

                Divider().padding(.leading, 20)

                ToggleRow(title: "AI Agents", description: "", isOn: kindBinding(.ai))

                Divider().padding(.leading, 20)

                ToggleRow(title: "Builds & Tests", description: "", isOn: kindBinding(.build))

                Divider().padding(.leading, 20)

                ToggleRow(
                    title: "Terminal Commands",
                    description: "",
                    isOn: kindBinding(.command)
                )

                Divider().padding(.leading, 20)

                VStack(alignment: .leading, spacing: 4) {
                    CustomSliderRowView(
                        label: "Keep Awake After Finishing",
                        value: $settings.settings.caffeinateAutoTaskGrace,
                        range: 0...600,
                        specifier: "%.0fs"
                    )
                    Text("Grace period after the last task ends, so back-to-back runs don't let the display sleep in between. Detection settings live in Dev Activity.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !unmonitoredKinds.isEmpty {
                        Label(
                            "\(unmonitoredKinds.map(\.displayName).formatted(.list(type: .and))) "
                            + "\(unmonitoredKinds.count == 1 ? "is" : "are") switched off in Dev Activity, "
                            + "so nothing of that kind will keep the Mac awake.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }
                }
                .padding()
            }
        }
        .modifier(SettingsContainerModifier())
        .onAppear { monitor.refreshNow() }
    }
}