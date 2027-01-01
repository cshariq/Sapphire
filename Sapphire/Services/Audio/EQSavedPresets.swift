import Foundation
import SwiftUI

struct EQSavedPreset: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var gains: [Double]
}

struct ContinuityEQPresetPayload: Codable, Equatable {
    var id: String
    var name: String
    var gains: [Double]
}

struct ContinuityEQPresets: Codable {
    var presets: [ContinuityEQPresetPayload]
}

@MainActor
final class EQSavedPresetStore: ObservableObject {
    static let shared = EQSavedPresetStore()

    struct DevicePresets: Codable, Equatable {
        var deviceName: String
        var presets: [EQSavedPreset]
    }

    struct DevicePreset: Identifiable, Equatable {
        var deviceName: String
        var preset: EQSavedPreset
        var id: String { preset.id }
    }

    private static let savedKey = "SapphireEQSavedPresets"
    private static let devicesKey = "SapphireEQDevicePresets"
    private static let showKey = "SapphireEQShowDevicePresets"

    @Published private(set) var saved: [EQSavedPreset] = []
    @Published private(set) var fromDevices: [String: DevicePresets] = [:]
    @Published var showDevicePresets: Bool {
        didSet { UserDefaults.standard.set(showDevicePresets, forKey: Self.showKey) }
    }

    var onSavedChange: (() -> Void)?

    private init() {
        showDevicePresets = UserDefaults.standard.object(forKey: Self.showKey) as? Bool ?? true
        saved = Self.decode([EQSavedPreset].self, key: Self.savedKey) ?? []
        fromDevices = Self.decode([String: DevicePresets].self, key: Self.devicesKey) ?? [:]
    }

    var devicePresets: [DevicePreset] {
        fromDevices.keys.sorted().flatMap { key in
            let entry = fromDevices[key]!
            return entry.presets.map { DevicePreset(deviceName: entry.deviceName, preset: $0) }
        }
    }

    @discardableResult
    func save(name: String, gains: [Double]) -> EQSavedPreset {
        let preset = EQSavedPreset(id: UUID().uuidString, name: name, gains: AudioEQ.normalize(gains))
        saved.append(preset)
        persistSaved()
        return preset
    }

    func delete(id: String) {
        saved.removeAll { $0.id == id }
        persistSaved()
    }

    func payload() -> ContinuityEQPresets {
        ContinuityEQPresets(presets: saved.map {
            ContinuityEQPresetPayload(id: $0.id, name: $0.name, gains: AudioEQ.normalize($0.gains))
        })
    }

    func applyRemote(_ incoming: ContinuityEQPresets, deviceID: String, deviceName: String) {
        let presets = incoming.presets.compactMap { item -> EQSavedPreset? in
            guard !item.gains.isEmpty else { return nil }
            let clamped = item.gains.map { min(max($0, AudioEQ.gainRange.lowerBound), AudioEQ.gainRange.upperBound) }
            let gains = clamped.count == AudioEQBandLayout.ten.canonicalIndices.count
                ? AudioEQ.canonicalGains(from: clamped, layout: .ten)
                : AudioEQ.normalize(clamped)
            return EQSavedPreset(id: "\(deviceID):\(item.id)", name: item.name, gains: gains)
        }
        let next = DevicePresets(deviceName: deviceName, presets: presets)
        guard fromDevices[deviceID] != next else { return }
        if presets.isEmpty {
            fromDevices.removeValue(forKey: deviceID)
        } else {
            fromDevices[deviceID] = next
        }
        Self.encode(fromDevices, key: Self.devicesKey)
    }

    func forgetDevice(_ deviceID: String) {
        guard fromDevices.removeValue(forKey: deviceID) != nil else { return }
        Self.encode(fromDevices, key: Self.devicesKey)
    }

    static func matches(_ a: [Double], _ b: [Double]) -> Bool {
        let x = AudioEQ.normalize(a)
        let y = AudioEQ.normalize(b)
        return zip(x, y).allSatisfy { abs($0 - $1) < 0.05 }
    }

    private func persistSaved() {
        Self.encode(saved, key: Self.savedKey)
        onSavedChange?()
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encode<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct EQPresetChipRow: View {
    let currentGains: [Double]
    let apply: ([Double]) -> Void
    @ObservedObject private var store = EQSavedPresetStore.shared
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(EQPreset.allCases.filter { $0 != .custom }) { preset in
                    ModernChip(title: preset.displayName,
                               isSelected: EQSavedPresetStore.matches(preset.gainValues, currentGains)) {
                        apply(preset.gainValues)
                    }
                }
                ForEach(store.saved) { preset in
                    ModernChip(title: preset.name,
                               isSelected: EQSavedPresetStore.matches(preset.gains, currentGains)) {
                        apply(preset.gains)
                    }
                    .contextMenu {
                        Button(String(localized: "Delete Preset"), role: .destructive) {
                            store.delete(id: preset.id)
                        }
                    }
                }
                if store.showDevicePresets {
                    ForEach(store.devicePresets) { item in
                        DevicePresetChip(title: item.preset.name,
                                         isSelected: EQSavedPresetStore.matches(item.preset.gains, currentGains)) {
                            apply(item.preset.gains)
                        }
                        .help(String(localized: "Saved on \(item.deviceName)"))
                        .contextMenu {
                            Button(String(localized: "Save to This Mac")) {
                                store.save(name: item.preset.name, gains: item.preset.gains)
                            }
                            Button(String(localized: "Hide Presets from Android Devices")) {
                                store.showDevicePresets = false
                            }
                        }
                    }
                }
                Button {
                    newName = ""
                    naming = true
                } label: {
                    Label(String(localized: "Save"), systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.06))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15)))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
        }
        .alert(String(localized: "Save Preset"), isPresented: $naming) {
            TextField(String(localized: "Name"), text: $newName)
            Button(String(localized: "Save")) {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                store.save(name: String(name.prefix(30)), gains: currentGains)
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text("Saved presets also appear on your Android devices.")
        }
    }
}

private struct DevicePresetChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "iphone")
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isSelected ? Color.accentColor : Color.white.opacity(0.1))
            .foregroundColor(isSelected ? .white : .primary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
