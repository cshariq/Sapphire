import SwiftUI

@MainActor
final class SudoAuthController: ObservableObject {
    static let shared = SudoAuthController()

    @Published private(set) var method = SudoFaceIDInstaller.currentMethod
    @Published private(set) var status = SudoFaceIDInstaller.status
    @Published private(set) var isWorking = false
    @Published var lastError: String?
    @Published var needsFullDiskAccess = false

    private init() {}

    func adoptBothDefaultOnce() {
        let key = "sudoBothDefaultV1"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: key) else { return }
        refresh()
        guard method == .faceID else {
            defaults.set(true, forKey: key)
            return
        }
        guard SudoFaceIDInstaller.hasFullDiskAccess, AuthenticationManager.shared.isPasswordSet else { return }
        isWorking = true
        SudoFaceIDInstaller.setMethod(.both) { [weak self] failure in
            guard let self else { return }
            self.isWorking = false
            self.refresh()
            if failure == nil, self.method == .both { defaults.set(true, forKey: key) }
        }
    }

    func repairIfOutdated() {
        refresh()
        guard status == .outdated, let method else { return }
        guard !isWorking, SudoFaceIDInstaller.hasFullDiskAccess, AuthenticationManager.shared.isPasswordSet else {
            NSLog("[SudoFaceID] sudo settings are outdated but can't be repaired now (busy %d, full disk access %d, password %d)",
                  isWorking ? 1 : 0, SudoFaceIDInstaller.hasFullDiskAccess ? 1 : 0, AuthenticationManager.shared.isPasswordSet ? 1 : 0)
            return
        }
        NSLog("[SudoFaceID] updating outdated sudo settings")
        isWorking = true
        SudoFaceIDInstaller.setMethod(method) { [weak self] _ in
            self?.isWorking = false
            self?.refresh()
        }
    }

    func refresh() {
        method = SudoFaceIDInstaller.currentMethod
        status = SudoFaceIDInstaller.status
        if needsFullDiskAccess, SudoFaceIDInstaller.hasFullDiskAccess { needsFullDiskAccess = false }
    }

    func apply(_ choice: BiometricAuthMethod?, force: Bool = false) {
        guard force || choice != method else { return }
        let settings = SettingsModel.shared
        if choice?.usesFaceID == true, settings.current.faceIDRequireKeyForSudo {
            UnlockConfirmKeyListener.requestPermission()
        }
        lastError = nil
        guard SudoFaceIDInstaller.hasFullDiskAccess else {
            needsFullDiskAccess = true
            return
        }
        needsFullDiskAccess = false
        isWorking = true
        SudoFaceIDInstaller.setMethod(choice) { [weak self] failure in
            guard let self else { return }
            self.isWorking = false
            self.refresh()
            settings.settings.faceIDSudoEnabled = self.method?.usesFaceID ?? false
            if let failure, failure.contains("Operation not permitted") {
                self.needsFullDiskAccess = true
            } else if let failure {
                self.lastError = String(localized: "Couldn't change sudo's settings, so they're as they were. \(failure)")
            }
        }
    }
}

struct SudoAuthNotices: View {
    @ObservedObject private var sudo = SudoAuthController.shared

    var body: some View {
        if sudo.needsFullDiskAccess {
            HStack(spacing: 12) {
                InfoContainer(
                    text: "sudo needs Full Disk Access: macOS lets only apps with it change sudo's settings, even as an administrator. Turn on Full Disk Access for Sapphire (macOS restarts it), then choose again.",
                    iconName: "lock.shield.fill",
                    color: .orange
                )
                Button("Open Settings") { SystemPreferencesPane.allFiles.open() }
                    .buttonStyle(.bordered)
            }
            .padding([.horizontal, .bottom])
        }
        if let error = sudo.lastError {
            InfoContainer(text: Text(error), iconName: "xmark.octagon.fill", color: .red)
                .padding([.horizontal, .bottom])
        }
    }
}

struct SudoFaceIDSettingsRows: View {
    @ObservedObject private var settings = SettingsModel.shared
    @ObservedObject private var authManager = AuthenticationManager.shared
    @ObservedObject private var sudo = SudoAuthController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SegmentedSettingRow(
                title: "Answer With",
                description: "When sudo wants your password, it accepts Face ID (Sapphire), Touch ID (Apple's own module, which macOS leaves off), or either. If they don't recognize you, sudo asks for the password as usual. Writes /etc/pam.d/sudo_local using the password saved in Sapphire; needs Full Disk Access. Face ID isn't used over SSH, and Touch ID doesn't work inside tmux or screen.",
                selection: Binding(get: { sudo.method }, set: { choice in
                    guard choice != nil else { return sudo.apply(nil) }
                    SecureSettingsGate.authorize(String(localized: "change how sudo checks it's you")) { sudo.apply(choice) }
                })
            ) {
                Text("Off").tag(BiometricAuthMethod?.none)
                Text("Face ID").tag(BiometricAuthMethod?.some(.faceID))
                Text("Touch ID").tag(BiometricAuthMethod?.some(.touchID))
                Text("Both").tag(BiometricAuthMethod?.some(.both))
            }
            .disabled(sudo.isWorking)

            if sudo.method?.usesFaceID == true {
                ToggleRow(
                    title: "Press a Key to Confirm Face ID",
                    description: "After Face ID recognizes you, sudo waits for the key chosen under Confirm Key, and Sapphire checks it came from a real keyboard. Touch ID needs no extra key.",
                    isOn: Binding(
                        get: { settings.settings.faceIDRequireKeyForSudo },
                        set: { isOn in
                            if isOn {
                                settings.settings.faceIDRequireKeyForSudo = true
                                UnlockConfirmKeyListener.requestPermission()
                            } else {
                                SecureSettingsGate.authorize(String(localized: "stop asking for a key after Face ID")) {
                                    settings.settings.faceIDRequireKeyForSudo = false
                                }
                            }
                        }
                    )
                )
                if authManager.registeredFaceProfiles.isEmpty {
                    InfoContainer(text: "Add a face in the Face ID tab to use Face ID here.", iconName: "info.circle.fill", color: .blue)
                        .padding([.horizontal, .bottom])
                }
                if sudo.status == .outdated {
                    HStack(spacing: 12) {
                        InfoContainer(
                            text: "sudo's settings were written by another version of Sapphire or for another Touch ID order.",
                            iconName: "arrow.triangle.2.circlepath",
                            color: .blue
                        )
                        Button("Update") { sudo.apply(sudo.method, force: true) }
                            .buttonStyle(.bordered)
                            .disabled(sudo.isWorking)
                    }
                    .padding([.horizontal, .bottom])
                }
            }
            SudoAuthNotices()
        }
    }
}
