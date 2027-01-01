import Foundation
import CoreAudio
import CoreBluetooth
import IOBluetooth

enum SpeakerProtectionLevel: Int, Equatable, Sendable {
    case off
    case standard
    case strong

    var displayName: String {
        switch self {
        case .off: String(localized: "Off")
        case .standard: String(localized: "Standard")
        case .strong: String(localized: "Strong")
        }
    }
}

enum SpeakerProtectionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic
    case off
    case standard
    case strong

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .automatic: String(localized: "Strong for cars, Standard for speakers, off for headphones.")
        case .off: String(localized: "Only prevents clipping.")
        case .standard: String(localized: "Stops volume and EQ boosts from driving speakers harder than a loud song would.")
        case .strong: String(localized: "Covers every app on this device, limits deep bass, and turns down long loud passages.")
        }
    }

    func displayName(automaticLevel: SpeakerProtectionLevel) -> String {
        switch self {
        case .automatic: String(localized: "Automatic (\(automaticLevel.displayName))")
        case .off: SpeakerProtectionLevel.off.displayName
        case .standard: SpeakerProtectionLevel.standard.displayName
        case .strong: SpeakerProtectionLevel.strong.displayName
        }
    }

    func resolved(automaticLevel: SpeakerProtectionLevel) -> SpeakerProtectionLevel {
        switch self {
        case .automatic: automaticLevel
        case .off: .off
        case .standard: .standard
        case .strong: .strong
        }
    }
}

enum SpeakerOutputKind: Equatable, Sendable {
    case headphones
    case speaker
    case car

    var automaticProtection: SpeakerProtectionLevel {
        switch self {
        case .headphones: .off
        case .speaker: .standard
        case .car: .strong
        }
    }

    private static let carWords: Set<String> = ["car", "carplay", "carkit", "uconnect", "vehicle"]

    static func classify(name: String, isBluetooth: Bool, bluetoothMinorClass: UInt32?, dataSourceIsHeadphones: Bool) -> SpeakerOutputKind {
        if isBluetooth {
            if bluetoothMinorClass == UInt32(kBluetoothDeviceClassMinorAudioCar) { return .car }
            let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            if !carWords.isDisjoint(with: words) { return .car }
            if bluetoothMinorClass == UInt32(kBluetoothDeviceClassMinorAudioLoudspeaker)
                || bluetoothMinorClass == UInt32(kBluetoothDeviceClassMinorAudioHiFi) { return .speaker }
        }
        return HeadphoneDisconnectPolicy.looksLikeHeadphones(
            name: name, transportIsBluetooth: isBluetooth, dataSourceIsHeadphones: dataSourceIsHeadphones
        ) ? .headphones : .speaker
    }

    @MainActor
    static func detect(_ device: AudioDevice) -> SpeakerOutputKind {
        let transport = property(kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal, deviceID: device.id)
        let dataSource = property(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput, deviceID: device.id)
        let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        return classify(
            name: device.name,
            isBluetooth: isBluetooth,
            bluetoothMinorClass: isBluetooth ? bluetoothMinorClass(uid: device.uid) : nil,
            dataSourceIsHeadphones: dataSource == 0x6864_706E
        )
    }

    @MainActor
    private static func bluetoothMinorClass(uid: String) -> UInt32? {
        guard CBCentralManager.authorization == .allowedAlways,
              let address = uid.split(separator: ":").first, address.count == 17,
              let device = IOBluetoothDevice(addressString: String(address)),
              device.deviceClassMajor == UInt32(kBluetoothDeviceClassMajorAudio) else { return nil }
        return device.deviceClassMinor
    }

    private static func property(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope, deviceID: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
