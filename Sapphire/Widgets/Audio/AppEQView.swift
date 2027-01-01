import SwiftUI

struct AppEQView: View {
    let bundleID: String
    let appName: String

    @StateObject private var perAppCtrl = PerAppVolumeStoreForEQ()
    @StateObject private var audioManager = MultiAudioManager.shared
    @AppStorage(AudioEQ.displayedBandCountDefaultsKey) private var displayedBandCount = AudioEQBandLayout.thirtyOne.rawValue

    private var bandLayout: AudioEQBandLayout {
        AudioEQBandLayout.resolved(from: displayedBandCount)
    }


    private var customEQGainsBinding: Binding<[Double]> {
        Binding(
            get: { AudioEQ.displayedGains(from: perAppCtrl.eqGains(for: bundleID), layout: bandLayout) },
            set: {
                perAppCtrl.setEQGains(
                    AudioEQ.canonicalGains(from: $0, layout: bandLayout),
                    for: bundleID
                )
            }
        )
    }

    private var bassGainBinding: Binding<Double> {
        Binding(
            get: { perAppCtrl.eqBass(for: bundleID) },
            set: { perAppCtrl.setEQBass($0, for: bundleID) }
        )
    }

    private var allDevices: [AudioDevice] {
        let merged = audioManager.availableOutputDevices + audioManager.availableInputDevices
        var seen = Set<String>()
        return merged.filter { device in
            if seen.contains(device.uid) { return false }
            seen.insert(device.uid)
            return true
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var selectedUIDs: Set<String>? {
        perAppCtrl.targetDeviceUIDs(for: bundleID)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(bandLayout.rawValue)-Band Equalizer & Mix")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                    Text(appName)
                        .font(.system(size: 20, weight: .bold))
                }
                Spacer()
                EQHeadroomPicker()
                EQBandCountPicker(selection: $displayedBandCount)
            }
            .padding(.horizontal, 24)
            .padding(.top, 0)
            .padding(.bottom, 12)

            AppEQVolumeControl(
                initialVolume: perAppCtrl.volume(for: bundleID),
                onChange: { perAppCtrl.setVolume($0, for: bundleID) }
            )
            .padding(.horizontal, 24)
            .padding(.bottom, 12)

            EQPresetChipRow(currentGains: perAppCtrl.eqGains(for: bundleID)) { gains in
                perAppCtrl.setEQGains(gains, for: bundleID)
            }
            .padding(.bottom, 10)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ModernChip(title: String(localized: "All Devices"), isSelected: selectedUIDs == nil) {
                        perAppCtrl.setTargetDeviceUIDs(nil, for: bundleID)
                    }
                    ForEach(allDevices, id: \.uid) { device in
                        let isSelected = selectedUIDs?.contains(device.uid) == true
                        ModernChip(title: device.name, isSelected: isSelected) {
                            perAppCtrl.toggleTargetDeviceUID(device.uid, for: bundleID)
                        }
                    }
                }
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 12)

            VStack(spacing: 8) {
                WaveformEQView(
                    gains: customEQGainsBinding,
                    range: AudioEQ.gainRange
                )
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: customEQGainsBinding.wrappedValue)
                .frame(height: 128)

                EQFrequencyAxis(frequencies: bandLayout.frequencies)

                EQBassControl(bassGain: bassGainBinding, bandGains: perAppCtrl.eqGains(for: bundleID))
                    .padding(.top, 2)
            }
            .padding(.horizontal, 24)

            Spacer(minLength: 0)
        }
        .frame(width: 600, height: 470)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: selectedUIDs?.sorted() ?? ["all"])
    }
}

fileprivate struct AppEQVolumeControl: View {
    let onChange: (Double) -> Void
    @State private var position: Double
    @State private var volume: Double
    @AppStorage(AppVolumeLimit.defaultsKey) private var maxVolume = AppVolumeLimit.standard

    init(initialVolume: Double, onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        _volume = State(initialValue: initialVolume)
        _position = State(initialValue: AppVolumeScale.position(of: initialVolume))
    }

    var body: some View {
        ModernGlassSlider(
            label: String(localized: "App Volume"),
            value: $position,
            range: AppVolumeScale.positionRange,
            formatDisplay: AppVolumeScale.percentText
        )
        .onChange(of: position) { _, newValue in
            volume = AppVolumeScale.volume(at: newValue)
            onChange(volume)
        }
        .onChange(of: maxVolume) { _, _ in position = AppVolumeScale.position(of: volume) }
    }
}

fileprivate struct ModernGlassSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let formatDisplay: (Double) -> String

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let normalized = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let progress = Swift.max(0, Swift.min(normalized, 1))
            let progressWidth = width * progress

            let textView = HStack {
                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(formatDisplay(value))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
            }
            .padding(.horizontal, 16)

            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.15))

                textView.foregroundColor(.primary.opacity(0.6))

                ZStack {
                    Capsule().fill(Color.accentColor)

                    textView.foregroundColor(.white)
                }
                .mask(
                    Rectangle()
                        .frame(width: progressWidth)
                        .frame(maxWidth: .infinity, alignment: .leading)
                )
            }
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 1))
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let percentage = Swift.max(0, Swift.min(gesture.location.x / width, 1))
                        let newValue = (range.upperBound - range.lowerBound) * Double(percentage) + range.lowerBound
                        self.value = Swift.max(range.lowerBound, Swift.min(newValue, range.upperBound))
                    }
            )
        }
        .frame(height: 38)
    }
}

@MainActor
fileprivate final class PerAppVolumeStoreForEQ: ObservableObject {
    func volume(for bundleID: String) -> Double {
        PerAppAudioController.shared.volume(for: bundleID)
    }

    func setVolume(_ vol: Double, for bundleID: String) {
        PerAppAudioController.shared.setVolume(vol, for: bundleID)
    }

    func eqGains(for bundleID: String) -> [Double] {
        PerAppAudioController.shared.eqGains(for: bundleID)
    }

    func setEQGains(_ gains: [Double], for bundleID: String) {
        objectWillChange.send()
        PerAppAudioController.shared.setEQGains(gains, for: bundleID)
    }

    func eqBass(for bundleID: String) -> Double {
        PerAppAudioController.shared.eqBass(for: bundleID)
    }

    func setEQBass(_ value: Double, for bundleID: String) {
        objectWillChange.send()
        PerAppAudioController.shared.setEQBass(value, for: bundleID)
    }

    func targetDeviceUIDs(for bundleID: String) -> Set<String>? {
        PerAppAudioController.shared.targetDeviceUIDs(for: bundleID)
    }

    func setTargetDeviceUIDs(_ uids: Set<String>?, for bundleID: String) {
        objectWillChange.send()
        PerAppAudioController.shared.setEQTargetDeviceUIDs(uids, for: bundleID)
    }

    func toggleTargetDeviceUID(_ uid: String, for bundleID: String) {
        var updated = targetDeviceUIDs(for: bundleID) ?? []
        if updated.contains(uid) {
            updated.remove(uid)
        } else {
            updated.insert(uid)
        }
        setTargetDeviceUIDs(updated.isEmpty ? nil : updated, for: bundleID)
    }
}