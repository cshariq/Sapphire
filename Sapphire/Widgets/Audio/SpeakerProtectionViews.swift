import SwiftUI

struct SpeakerProtectionPicker: View {
    @Binding var selection: SpeakerProtectionMode
    let automaticLevel: SpeakerProtectionLevel

    var body: some View {
        Picker("Speaker Protection", selection: $selection) {
            ForEach(SpeakerProtectionMode.allCases) { mode in
                Text(mode.displayName(automaticLevel: automaticLevel)).tag(mode)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .help(selection.detail)
    }
}

struct SpeakerProtectionSettingsView: View {
    @ObservedObject private var audioManager = MultiAudioManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Speaker Protection")
                    .font(.headline)
                Text("Keeps boosted or very loud audio from overheating or overdriving your speakers. Use Strong for cars and for small or older speakers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding([.top, .horizontal])
            .padding(.bottom, 8)

            ForEach(audioManager.availableOutputDevices) { device in
                Divider().padding(.leading, 20)
                row(for: device)
            }

            Divider().padding(.leading, 20)
            Text("Sapphire can't see the volume of a car or amplifier. A car connected by cable shows up as headphones, so choose Strong for it yourself.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
    }

    private func row(for device: AudioDevice) -> some View {
        let mode = audioManager.deviceSettings[device.id]?.protection ?? .automatic
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: device.name)
                Text(mode.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            SpeakerProtectionPicker(
                selection: Binding(
                    get: { mode },
                    set: { newMode in
                        var settings = audioManager.deviceSettings[device.id] ?? AudioDeviceSettings()
                        settings.protection = newMode
                        audioManager.updateSettings(for: device.id, settings: settings)
                    }
                ),
                automaticLevel: audioManager.automaticProtectionLevel(forUID: device.uid)
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}
