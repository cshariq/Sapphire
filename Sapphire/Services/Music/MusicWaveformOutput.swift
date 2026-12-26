//
//  MusicWaveformOutput.swift
//  Sapphire
//

import AudioToolbox
import Combine
import Observation

/// Follow the player if it uses an output other than the system default.
/// Only visible waveforms keep a reference to the monitor.
@MainActor
@Observable
final class MusicWaveformOutput {
    enum Source: Equatable {
        case system
        case player(pid_t)
    }

    struct Route: Equatable {
        let deviceID: AudioDeviceID
        let sampleRate: Double
    }

    private static weak var current: MusicWaveformOutput?
    let source: Source
    private(set) var route: Route?
    private(set) var volume: Float = 1
    @ObservationIgnored private var routeListeners: [AnyCancellable] = []
    @ObservationIgnored private var deviceListeners: [AnyCancellable] = []

    static func shared(for source: Source) -> MusicWaveformOutput {
        if let current, current.source == source { return current }
        let monitor = MusicWaveformOutput(source: source)
        current = monitor
        return monitor
    }

    private init(source: Source) {
        self.source = source
        refreshRoute()
        // An app can publish Now Playing before attaching its audio device.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) { [weak self] in
            self?.refreshRoute()
        }
    }

    private func refreshRoute() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let defaultAddress = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshRoute() }
        }
        routeListeners.removeAll()
        if let token = Self.observe(system, defaultAddress, changed) { routeListeners.append(token) }
        let primary = Self.read(system, defaultAddress, UInt32(0))
        var outputs: [AudioDeviceID] = []
        if #available(macOS 14.2, *), case .player(let pid) = source,
           let objects = try? LyricsAudioTap.processObjects(for: pid) {
            for object in objects {
                var address = Self.address(kAudioProcessPropertyDevices)
                if let token = Self.observe(object, address, changed) { routeListeners.append(token) }
                var size: UInt32 = 0
                guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { continue }
                var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
                if AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr {
                    outputs.append(contentsOf: ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.stride))
                }
            }
        }
        deviceListeners.removeAll()
        guard let device = Self.selectedDevice(outputs: outputs, primary: primary) else {
            route = nil
            volume = 1
            return
        }

        let rate = Self.address(kAudioDevicePropertyNominalSampleRate, scope: kAudioObjectPropertyScopeGlobal)
        if let token = Self.observe(device, rate, changed) { deviceListeners.append(token) }
        route = Route(deviceID: device, sampleRate: Self.read(device, rate, Double(0)) ?? 0)
        let volumeChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshVolume() }
        }
        for address in Self.volumeAddresses {
            if let token = Self.observe(device, address, volumeChanged) { deviceListeners.append(token) }
        }
        refreshVolume()
    }

    private static let virtualVolume = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    private static let mainVolume = address(kAudioDevicePropertyVolumeScalar)
    private static let leftVolume = address(kAudioDevicePropertyVolumeScalar, element: 1)
    private static let rightVolume = address(kAudioDevicePropertyVolumeScalar, element: 2)
    private static let mute = address(kAudioDevicePropertyMute)
    private static let volumeAddresses = [virtualVolume, mainVolume, leftVolume, rightVolume, mute]

    private func refreshVolume() {
        guard let device = route?.deviceID else { return }
        volume = Self.resolveVolume(
            muted: Self.read(device, Self.mute, UInt32(0)) == 1,
            virtual: Self.read(device, Self.virtualVolume, Float(0)),
            main: Self.read(device, Self.mainVolume, Float(0)),
            left: Self.read(device, Self.leftVolume, Float(0)),
            right: Self.read(device, Self.rightVolume, Float(0))
        )
    }

    nonisolated static func selectedDevice(outputs: [AudioDeviceID], primary: AudioDeviceID?) -> AudioDeviceID? {
        let active = outputs.filter { $0 != kAudioObjectUnknown }
        if let primary, primary != kAudioObjectUnknown, active.isEmpty || active.contains(primary) { return primary }
        return active.first
    }

    nonisolated static func resolveVolume(muted: Bool, virtual: Float?, main: Float?, left: Float?, right: Float?) -> Float {
        if muted { return 0 }
        func valid(_ value: Float?) -> Float? {
            guard let value, value.isFinite, (0...1).contains(value) else { return nil }
            return value
        }
        // Bluetooth outputs often expose only a virtual main control and two channels.
        // Fixed-level outputs have no controls. Never reuse the previous device's mute.
        return valid(virtual) ?? valid(main) ?? [valid(left), valid(right)].compactMap { $0 }.max() ?? 1
    }

    nonisolated static func scale(for volume: Float) -> Float {
        // Preserve visible movement at quiet listening levels, but respect mute.
        guard volume > 0 else { return 0 }
        return 0.4 + 0.6 * sqrtf(min(volume, 1))
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput,
                                element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func read<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var address = address
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var value = initial, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    private static func observe(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
                                _ block: @escaping AudioObjectPropertyListenerBlock) -> AnyCancellable? {
        var property = address
        guard AudioObjectHasProperty(object, &property),
              AudioObjectAddPropertyListenerBlock(object, &property, .main, block) == noErr else { return nil }
        return AnyCancellable {
            var property = address
            AudioObjectRemovePropertyListenerBlock(object, &property, .main, block)
        }
    }
}
