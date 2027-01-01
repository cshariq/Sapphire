import SwiftUI
import AppKit
import Combine
import AVFoundation

extension Notification.Name {
    static let mediaKeyPlayPausePressed = Notification.Name("mediaKeyPlayPausePressed")
    static let mediaKeyNextPressed = Notification.Name("mediaKeyNextPressed")
    static let mediaKeyPreviousPressed = Notification.Name("mediaKeyPreviousPressed")
}

enum SEStepMath {
    static func next(from current: Float, step: Float, direction: Float) -> Float {
        let step = step.clamped(to: 0.01...1.0)
        let steps = current / step
        let base = direction > 0 ? (steps + 0.1).rounded(.down) : (steps - 0.1).rounded(.up)
        return ((base + direction) * step).clamped(to: 0...1)
    }
}

struct DisplayBrightnessInfo: Hashable, Identifiable {
    let id: CGDirectDisplayID
    let name: String
    var level: Float
    let isPrimary: Bool
}

enum HUDType: Hashable {
    case volume(level: Float, device: AudioDevice?)
    case brightness(level: Float)
    case multiDisplayBrightness(displays: [DisplayBrightnessInfo])
    case keyboardBrightness(level: Float)
    case externalDeviceVolume(deviceName: String, deviceIcon: String, deviceVolume: Float, systemVolume: Float, isControllingExternal: Bool, canControlVolume: Bool)
    case appVolume(appName: String, appIcon: NSImage?, appVolume: Float)

    func hash(into hasher: inout Hasher) {
        hasher.combine(self.caseIdentifier)
        switch self {
        case .volume(let level, let device):
            hasher.combine(level)
            hasher.combine(device)
        case .brightness(let level):
            hasher.combine(level)
        case .multiDisplayBrightness(let displays):
            hasher.combine(displays)
        case .keyboardBrightness(let level):
            hasher.combine(level)
        case .externalDeviceVolume(let deviceName, let deviceIcon, let deviceVolume, let systemVolume, let isControllingExternal, let canControlVolume):
            hasher.combine(deviceName)
            hasher.combine(deviceIcon)
            hasher.combine(deviceVolume)
            hasher.combine(systemVolume)
            hasher.combine(isControllingExternal)
            hasher.combine(canControlVolume)
        case .appVolume(let appName, let appIcon, let appVolume):
            hasher.combine(appName)
            if let imageData = appIcon?.tiffRepresentation {
                hasher.combine(imageData)
            }
            hasher.combine(appVolume)
        }
    }

    var caseIdentifier: CaseIdentifier {
        switch self {
        case .volume: return .volume
        case .brightness: return .brightness
        case .multiDisplayBrightness: return .multiDisplayBrightness
        case .keyboardBrightness: return .keyboardBrightness
        case .externalDeviceVolume: return .externalDeviceVolume
        case .appVolume: return .appVolume
        }
    }
    enum CaseIdentifier { case volume, brightness, multiDisplayBrightness, keyboardBrightness, externalDeviceVolume, appVolume }

    func sameKind(as other: HUDType) -> Bool {
        caseIdentifier == other.caseIdentifier
    }

    var primaryLevel: Float {
        switch self {
        case .volume(let level, _): return level
        case .brightness(let level), .keyboardBrightness(let level): return level
        case .externalDeviceVolume(_, _, let deviceVolume, let systemVolume, let isControllingExternal, _):
            return isControllingExternal ? deviceVolume : systemVolume
        case .appVolume(_, _, let appVolume): return appVolume
        case .multiDisplayBrightness(let displays): return displays.first(where: { $0.isPrimary })?.level ?? displays.first?.level ?? 0
        }
    }

    func displayValueChanged(from other: HUDType, threshold: Float) -> Bool {
        if case .multiDisplayBrightness(let displays) = self, case .multiDisplayBrightness(let otherDisplays) = other {
            if displays.count != otherDisplays.count { return true }
            for info in displays {
                guard let previousLevel = otherDisplays.first(where: { $0.id == info.id })?.level else { return true }
                if abs(info.level - previousLevel) >= threshold { return true }
            }
            return false
        }
        return abs(primaryLevel - other.primaryLevel) >= threshold
    }
}

private enum MediaKeyAction {
    case volumeUp, volumeDown
    case brightnessUp, brightnessDown
}

class SystemHUDManager: ObservableObject {
    static let shared = SystemHUDManager()

    private static let volumeFeedbackQueue = DispatchQueue(label: "com.sapphire.hud.volume-feedback", qos: .userInitiated)
    nonisolated(unsafe) private static var volumeFeedbackPlayer: AVAudioPlayer?

    private static func playVolumeFeedback() {
        volumeFeedbackQueue.async {
            if volumeFeedbackPlayer == nil {
                let url = Bundle.main.url(forResource: "Media Keys", withExtension: "aif")
                    ?? URL(fileURLWithPath: "/System/Library/Sounds/Tink.aiff")
                volumeFeedbackPlayer = try? AVAudioPlayer(contentsOf: url)
                volumeFeedbackPlayer?.prepareToPlay()
            }
            guard let player = volumeFeedbackPlayer else { return }
            player.stop()
            player.currentTime = 0
            player.play()
        }
    }

    @Published private(set) var currentHUD: HUDType?
    @Published private(set) var glowIntensity: Double = 0.0
    @Published var isXDREnabled = false

    @MainActor private let brightnessManager = BrightnessManager.shared
    private let settings = SettingsModel.shared
    @MainActor private let musicManager = MusicManager.shared
    @MainActor private let displayManager = DisplayManager.shared

    private var eventTap: CFMachPort?
    private var eventTapRunLoopSource: CFRunLoopSource?
    private var hudDismissalTimer: Timer?
    private var keyRepeatTimer: Timer?
    private var lastKeyDownUptime: TimeInterval = 0
    private var keyReleaseTimeout: TimeInterval = 1
    private static let keyReleaseGrace: TimeInterval = 0.4
    private var currentAction: MediaKeyAction?

    private let keyRepeatDelay: TimeInterval = 0.22
    private let keyRepeatInterval: TimeInterval = 0.055

    private var isInitialKeyPress = true

    private var isAccessibilitySuspended = false

    private var spotifyStateForAction: ActiveSpotifyDeviceState?
    private var lastKnownSpotifyState: ActiveSpotifyDeviceState?
    private var currentSpotifyVolumeForAction: Float?
    private var lastCommittedSpotifyVolume: Float?
    private var isFetchingSpotifyState = false
    private var isControllingSpotify = false
    private var spotifyFetchRequestID = UUID()

    private var currentAppBundleID: String?
    private var currentAppVolume: Float = 0.5
    private var lastCommittedAppVolume: Float?
    private var isControllingAppVolume = false
    var currentAppIcon: NSImage?

    private var cachedOutputDevice: AudioDevice?
    @Published private(set) var hudOutputDevice: AudioDevice?
    private var lastPublishedHUD: HUDType?
    private var lastHUDPublishAt: Date = .distantPast
    private let hudPublishMinInterval: TimeInterval = 0.05

    private init() {
        MainActor.assumeIsolated {
            registerTrustAwareness()
        }
        setupEventTap()

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { DisplayManager.shared.restoreSoftwareDimming() }
        }
    }

    private func setupEventTap() {
        teardownEventTap()
        guard !isAccessibilitySuspended, AccessibilityTrustMonitor.isCurrentlyTrusted() else { return }

        let mask = CGEventMask(1) << CGEventMask(NX_SYSDEFINED)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<SystemHUDManager>.fromOpaque(refcon).takeUnretainedValue()
                return manager.eventTapCallback(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }

        eventTap = tap
        if let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) {
            eventTapRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private nonisolated func eventTapCallback(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            DispatchQueue.main.async { if self.currentAction != nil { self.stopContinuousChange() } }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == UInt32(NX_SYSDEFINED) else { return Unmanaged.passUnretained(event) }
        return handleMediaKeyEvent(event) ? nil : Unmanaged.passUnretained(event)
    }

    @MainActor
    private func registerTrustAwareness() {
        AccessibilityTrustMonitor.shared.register(name: "SystemHUD") { [weak self] in
            MainActor.assumeIsolated { self?.suspendEventTap() }
        } reinstall: { [weak self] in
            MainActor.assumeIsolated { self?.resumeEventTap() }
        }
    }

    @MainActor
    private func suspendEventTap() {
        isAccessibilitySuspended = true
        if currentAction != nil { stopContinuousChange() }
        teardownEventTap()
    }

    @MainActor
    private func resumeEventTap() {
        isAccessibilitySuspended = false
        setupEventTap()
    }

    fileprivate func teardownEventTap() {
        if let eventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapRunLoopSource, .commonModes)
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
        }
        eventTapRunLoopSource = nil
        eventTap = nil
    }

    fileprivate nonisolated func handleMediaKeyEvent(_ cgEvent: CGEvent) -> Bool {
        guard let nsEvent = NSEvent(cgEvent: cgEvent),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else {
            return false
        }

        let rawData = nsEvent.data1
        let keyCode = Int32((rawData & 0xFFFF0000) >> 16)
        let keyFlags = (rawData & 0xFF00) >> 8
        let isKeyDown = (keyFlags == 0x0A)
        let isKeyUp = (keyFlags == 0x0B)
        let eventSettings = settings.eventHandlingSettings

        switch keyCode {
        case NX_KEYTYPE_PLAY, NX_KEYTYPE_FAST, NX_KEYTYPE_REWIND:
            if isKeyDown {
                switch keyCode {
                case NX_KEYTYPE_PLAY: NotificationCenter.default.post(name: .mediaKeyPlayPausePressed, object: nil)
                case NX_KEYTYPE_FAST: NotificationCenter.default.post(name: .mediaKeyNextPressed, object: nil)
                case NX_KEYTYPE_REWIND: NotificationCenter.default.post(name: .mediaKeyPreviousPressed, object: nil)
                default: break
                }
            }
            return false
        default:
            break
        }

        let action: MediaKeyAction?
        let isVolumeKey: Bool
        let isBrightnessKey: Bool
        switch keyCode {
        case NX_KEYTYPE_SOUND_UP:
            action = .volumeUp
            isVolumeKey = true
            isBrightnessKey = false
        case NX_KEYTYPE_SOUND_DOWN:
            action = .volumeDown
            isVolumeKey = true
            isBrightnessKey = false
        case NX_KEYTYPE_BRIGHTNESS_UP:
            action = .brightnessUp
            isVolumeKey = false
            isBrightnessKey = true
        case NX_KEYTYPE_BRIGHTNESS_DOWN:
            action = .brightnessDown
            isVolumeKey = false
            isBrightnessKey = true
        case NX_KEYTYPE_MUTE:
            if !eventSettings.enableVolumeHUD { return false }
            if isKeyDown { DispatchQueue.main.async { self.handleMute() } }
            return true
        default:
            return false
        }

        if isVolumeKey && !eventSettings.enableVolumeHUD { return false }
        if isBrightnessKey && !eventSettings.enableBrightnessHUD { return false }

        guard let validAction = action else { return false }

        DispatchQueue.main.async {
            if isKeyDown {
                if self.currentAction == validAction {
                    self.lastKeyDownUptime = ProcessInfo.processInfo.systemUptime
                    self.keyReleaseTimeout = min(NSEvent.keyRepeatInterval, 2) + Self.keyReleaseGrace
                } else {
                    if self.currentAction != nil { self.stopContinuousChange() }
                    self.startContinuousChange(for: validAction)
                }
            } else if isKeyUp {
                if validAction == self.currentAction {
                    self.stopContinuousChange()
                }
            }
        }

        return true
    }

    private func handleMute() {
        stopContinuousChange()
        let wasMuted = SystemControl.isMuted()
        SystemControl.setMuted(to: !wasMuted)

        let level = wasMuted ? SystemControl.getVolume() : 0.0
        let device = AudioDeviceManager.shared.getCurrentOutputDevice()
        showHUD(for: .volume(level: level, device: device))
    }

    @MainActor private func startContinuousChange(for action: MediaKeyAction) {
        currentAction = action
        lastKeyDownUptime = ProcessInfo.processInfo.systemUptime
        keyReleaseTimeout = min(NSEvent.keyRepeatDelay, 2.5) + Self.keyReleaseGrace
        isInitialKeyPress = true
        cachedOutputDevice = AudioDeviceManager.shared.getCurrentOutputDevice()
        hudOutputDevice = cachedOutputDevice

        if action == .volumeUp || action == .volumeDown {
            let requestID = UUID()
            spotifyFetchRequestID = requestID

            if settings.settings.showSpotifyVolumeHUD,
               musicManager.lastKnownBundleID == "com.spotify.client",
               let cachedState = musicManager.getActiveCachedSpotifyDeviceState() ?? self.lastKnownSpotifyState {
                self.spotifyStateForAction = cachedState
                self.lastKnownSpotifyState = cachedState
                self.updateVolumeHUD()
            }

            if settings.settings.showSpotifyVolumeHUD && !isFetchingSpotifyState {
                isFetchingSpotifyState = true
                Task { @MainActor in
                    defer { self.isFetchingSpotifyState = false }
                    if let freshState = await musicManager.fetchActiveSpotifyDeviceState(forceRefresh: false) {
                        guard self.spotifyFetchRequestID == requestID, self.currentAction == action else { return }
                        self.spotifyStateForAction = freshState
                        self.lastKnownSpotifyState = freshState
                        if self.currentHUD != nil {
                            self.updateVolumeHUD()
                        }
                    }
                    Task.detached(priority: .utility) {
                        _ = await MusicManager.shared.fetchActiveSpotifyDeviceState(forceRefresh: true)
                    }
                }
            }
        }

        performChange()

        glowIntensity = 0.15

        keyRepeatTimer?.invalidate()
        keyRepeatTimer = Timer.scheduledTimer(
            timeInterval: keyRepeatDelay,
            target: self,
            selector: #selector(startRepeatingChange),
            userInfo: nil,
            repeats: false
        )
    }

     private func stopContinuousChange() {
         if let lastAction = currentAction, (lastAction == .volumeUp || lastAction == .volumeDown) {
             if isControllingSpotify,
                let finalVolume = self.currentSpotifyVolumeForAction,
                let lastCommitted = self.lastCommittedSpotifyVolume,
                Int(finalVolume.rounded()) != Int(lastCommitted.rounded()) {

                 let finalVolumeInt = Int(finalVolume.rounded())
                 Task {
                     _ = await self.musicManager.setSpotifyVolume(percent: finalVolumeInt)
                 }
             }

             if isControllingAppVolume {
                 self.lastCommittedAppVolume = self.currentAppVolume
             }

             if SystemSoundFeedback.isVolumeChangeFeedbackEnabled {
                 Self.playVolumeFeedback()
             }
         }

         keyRepeatTimer?.invalidate()
         keyRepeatTimer = nil
         currentAction = nil
         spotifyFetchRequestID = UUID()
         cachedOutputDevice = nil

         glowIntensity = 0.0
     }

    @objc private func startRepeatingChange() {
        keyRepeatTimer?.invalidate()
        keyRepeatTimer = Timer.scheduledTimer(
            timeInterval: keyRepeatInterval,
            target: self,
            selector: #selector(performChange),
            userInfo: nil,
            repeats: true
        )
    }

    @MainActor @objc private func performChange() {
        guard let action = currentAction else {
            stopContinuousChange()
            return
        }

        if !isInitialKeyPress, ProcessInfo.processInfo.systemUptime - lastKeyDownUptime > keyReleaseTimeout {
            stopContinuousChange()
            return
        }

        if !isInitialKeyPress {
            glowIntensity = min(1.0, glowIntensity + 0.04)
        }

        let currentModifiers = NSEvent.modifierFlags

          switch action {
          case .volumeUp, .volumeDown:
              let isSystemFineTune = currentModifiers.contains([.option, .shift]) && !currentModifiers.contains(.command)
              let isSpotifyModifierPressed = currentModifiers.contains(.option) || currentModifiers.contains(.command)
              let isSpotifyControlAttempt = settings.settings.showSpotifyVolumeHUD && isSpotifyModifierPressed && !isSystemFineTune

               if isSpotifyControlAttempt {
                   if let spotifyState = self.spotifyStateForAction, spotifyState.canControlVolume {
                       self.isControllingSpotify = true
                       self.isControllingAppVolume = false

                       if self.currentSpotifyVolumeForAction == nil {
                           self.currentSpotifyVolumeForAction = Float(spotifyState.volumePercent ?? 0)
                           self.lastCommittedSpotifyVolume = self.currentSpotifyVolumeForAction
                       }
                       let isFineTuningForSpotify = currentModifiers.contains(.option) || currentModifiers.contains(.shift)
                       performSpotifyVolumeChange(action: action, isFineTuning: isFineTuningForSpotify)

                   } else if settings.settings.showAppVolumeHUD && isSpotifyModifierPressed && !isSystemFineTune {
                       self.isControllingSpotify = false
                       self.performAppVolumeChange(action: action)
                   } else {
                       self.isControllingSpotify = false
                       self.isControllingAppVolume = false
                       self.changeSystemVolume(action: action, isFineTuning: isSystemFineTune)
                   }
              } else if settings.settings.showAppVolumeHUD && isSpotifyModifierPressed && !isSystemFineTune {
                  self.isControllingSpotify = false
                  self.performAppVolumeChange(action: action)
              } else {
                  self.isControllingSpotify = false
                  self.isControllingAppVolume = false
                  self.changeSystemVolume(action: action, isFineTuning: isSystemFineTune)
              }

             self.updateVolumeHUD()

        case .brightnessUp, .brightnessDown:
            if currentModifiers.contains(.option) && !currentModifiers.contains(.shift) {
                let changeDirection: Float = action == .brightnessUp ? 1 : -1
                let percentageStep = Float(settings.settings.brightnessliderstep)
                let coarseStep = (percentageStep / 100.0).clamped(to: 0.01...1.0)
                let fineStep: Float = 0.01

                let snapAndChange = { (currentLevel: Float) -> Float in
                    if NSEvent.modifierFlags.contains([.shift, .option]) {
                        return (currentLevel + (fineStep * changeDirection)).clamped(to: 0...1)
                    }
                    return SEStepMath.next(from: currentLevel, step: coarseStep, direction: changeDirection)
                }

                let newKeyboardBrightness = snapAndChange(SystemControl.getKeyboardBrightness())
                SystemControl.setKeyboardBrightness(to: newKeyboardBrightness)
                showHUD(for: .keyboardBrightness(level: newKeyboardBrightness))
            } else {
                let isXDRLocked = settings.settings.xdrBrightnessLock && !currentModifiers.contains(.command)
                let currentBrightness = self.settings.brightness

                if action == .brightnessUp && isXDRLocked && currentBrightness >= 1.0 {
                    let allDisplays = displayManager.getAllDisplays()
                    if allDisplays.count <= 1 {
                        showHUD(for: .brightness(level: currentBrightness))
                        return
                    }
                }

                let direction: Float = action == .brightnessUp ? 1 : -1
                changeBrightnessMulti(direction: direction)
            }
        }

        if isInitialKeyPress {
            isInitialKeyPress = false
        }
    }

    @MainActor private func changeBrightnessMulti(direction: Float) {
        let allDisplays = displayManager.getAllDisplays()
        let modifiers = NSEvent.modifierFlags

        let primaryDisplay = displayManager.getCurrentDisplay()
        var orderedDisplays: [Display] = []
        if let primary = primaryDisplay {
            orderedDisplays.append(primary)
            orderedDisplays.append(contentsOf: allDisplays.filter { $0.identifier != primary.identifier })
        } else {
            orderedDisplays = allDisplays
        }

        var targetDisplay: Display?
        if modifiers.contains(.shift) {
            targetDisplay = orderedDisplays.count > 1 ? orderedDisplays[1] : nil
        } else {
            targetDisplay = orderedDisplays.first
        }

        var changedBuiltInLevel: Float?
        if let displayToChange = targetDisplay {
            if displayToChange.isBuiltIn() {
                changedBuiltInLevel = _changeBuiltInDisplayBrightness(direction: direction)
            } else {
                let isFineTuning = modifiers.contains([.shift, .option])
                displayToChange.stepBrightness(isUp: direction > 0, isSmallIncrement: isFineTuning, step: brightnessKeyStepFraction())
            }
        }

        if allDisplays.count > 1 {
            var displayInfos: [DisplayBrightnessInfo] = []
            for display in allDisplays {
                var currentLevel: Float
                if display.isBuiltIn(), let newLevel = changedBuiltInLevel {
                    currentLevel = newLevel
                } else {
                    currentLevel = display.getBrightness()
                }

                displayInfos.append(DisplayBrightnessInfo(
                    id: display.identifier,
                    name: display.name,
                    level: currentLevel,
                    isPrimary: display.identifier == primaryDisplay?.identifier
                ))
            }
            showHUD(for: .multiDisplayBrightness(displays: displayInfos))
        } else if let singleDisplay = allDisplays.first {
            let levelForHUD = changedBuiltInLevel ?? singleDisplay.getBrightness()
            showHUD(for: .brightness(level: levelForHUD))
        }
    }

    private func brightnessKeyStepFraction() -> Float {
        let current = settings.current
        return current.brightnessKeyStep.stepFraction(basePercent: current.brightnessliderstep)
    }

    @MainActor private func _changeBuiltInDisplayBrightness(direction: Float) -> Float {
        let current = settings.current
        let xdrBrightness = self.settings.brightness
        let maxBrightness = current.xdrBrightnessLevel
        let keyStep = current.brightnessKeyStep.stepFraction(basePercent: current.brightnessliderstep)
        let systemBrightness = SystemControl.getBrightness()
        var finalLevel: Float = systemBrightness
        if direction > 0 {
            if isXDREnabled {
                let newXDRLevel = min(maxBrightness, xdrBrightness + keyStep)
                self.settings.brightness = newXDRLevel
                finalLevel = newXDRLevel
            } else if systemBrightness >= 1.0 && current.enableXDRBrightness && XDRSupport.builtInPanelSupportsExtraBrightness() {
                isXDREnabled = true
                brightnessManager.activate()
                let initialXDRLevel: Float = 1.00 + keyStep
                self.settings.brightness = initialXDRLevel
                finalLevel = initialXDRLevel
            } else {
                let newLevel = calculateNewStandardBrightness(currentLevel: systemBrightness, direction: 1)
                SystemControl.setBrightness(to: newLevel)
                self.settings.brightness = newLevel
                finalLevel = newLevel
            }
        } else {
            if isXDREnabled {
                let newXDRLevel = xdrBrightness - keyStep
                if newXDRLevel <= 1.0 {
                    isXDREnabled = false
                    brightnessManager.deactivate()
                    SystemControl.setBrightness(to: 1.0)
                    self.settings.brightness = 1.0
                    finalLevel = 1.0
                } else {
                    self.settings.brightness = newXDRLevel
                    finalLevel = newXDRLevel
                }
            } else {
                let newLevel = calculateNewStandardBrightness(currentLevel: systemBrightness, direction: -1)
                SystemControl.setBrightness(to: newLevel)
                self.settings.brightness = newLevel
                finalLevel = newLevel
            }
        }
        return finalLevel
    }

    private func calculateNewStandardBrightness(currentLevel: Float, direction: Float) -> Float {
        DisplayBrightnessMath.nextLevel(
            from: currentLevel,
            step: brightnessKeyStepFraction(),
            isUp: direction > 0,
            isFine: NSEvent.modifierFlags.contains([.shift, .option])
        )
    }

    @MainActor private func performSpotifyVolumeChange(action: MediaKeyAction, isFineTuning: Bool) {
        guard let currentVolume = self.currentSpotifyVolumeForAction else { return }

        let changeDirection: Float = action == .volumeUp ? 1 : -1
        let currentDevice = AudioDeviceManager.shared.getCurrentOutputDevice()
        let step: Float = isFineTuning ? 1.0 : Float(settings.volumeSliderStep(forDeviceUID: currentDevice?.uid))

        let newSpotifyVolume = (currentVolume + (step * changeDirection)).clamped(to: 0...100)
        self.currentSpotifyVolumeForAction = newSpotifyVolume

        let lastCommitted = self.lastCommittedSpotifyVolume ?? newSpotifyVolume
        let commitThreshold: Float = isFineTuning ? 5 : 15
        let oldZone = Int(lastCommitted / commitThreshold)
        let newZone = Int(newSpotifyVolume / commitThreshold)

        if oldZone != newZone {
            let volumeToSend = Int(newSpotifyVolume.rounded())
            Task {
                _ = await self.musicManager.setSpotifyVolume(percent: volumeToSend)
            }
            self.lastCommittedSpotifyVolume = newSpotifyVolume
        }
    }

       @MainActor
       private func performAppVolumeChange(action: MediaKeyAction) {
                  let targetBundleID: String
                  if let existing = self.currentAppBundleID {
                      targetBundleID = existing
                  } else if let frontmostApp = NSWorkspace.shared.frontmostApplication, let b = frontmostApp.bundleIdentifier {
                      targetBundleID = b
                  } else {
                      return
                  }

                  if targetBundleID == "com.spotify.client" || targetBundleID == "com.apple.Music" {
                      return
                  }

                  if targetBundleID == Bundle.main.bundleIdentifier {
                      return
                  }

            if self.currentAppBundleID != targetBundleID || self.lastCommittedAppVolume == nil {
                let storedVolume = Float(PerAppAudioController.shared.volume(for: targetBundleID))
                if self.currentAppBundleID != targetBundleID { self.currentAppIcon = nil }
                self.currentAppBundleID = targetBundleID
                self.currentAppVolume = storedVolume
                self.lastCommittedAppVolume = storedVolume
            }

           self.isControllingAppVolume = true

            let changeDirection: Float = action == .volumeUp ? 1 : -1
            let currentDevice = AudioDeviceManager.shared.getCurrentOutputDevice()
            let percentageStep = Float(settings.volumeSliderStep(forDeviceUID: currentDevice?.uid))
            let coarseStep = (percentageStep / 100.0).clamped(to: 0.01...1.0)

           let position = AppVolumeScale.position(of: Double(self.currentAppVolume)) + Double(coarseStep * changeDirection)
           let newVolume = Float(AppVolumeScale.volume(at: position))
           self.currentAppVolume = newVolume

            PerAppAudioController.shared.setVolume(Double(newVolume), for: targetBundleID)

            let runningInfo = RunningApps.shared.infoByPID().first { $0.value.bundleID == targetBundleID }
            let appName = runningInfo?.value.name ?? String(localized: "Unknown App")
            let iconImage = self.currentAppIcon ?? runningInfo.flatMap { NSRunningApplication(processIdentifier: $0.key)?.icon }
            self.currentAppIcon = iconImage

            if let current = self.currentHUD {
                switch current {
                case .externalDeviceVolume(let deviceName, let deviceIcon, _, let systemVolume, _, _):
                    showHUD(for: .externalDeviceVolume(
                        deviceName: deviceName,
                        deviceIcon: deviceIcon,
                        deviceVolume: newVolume,
                        systemVolume: systemVolume,
                        isControllingExternal: true,
                        canControlVolume: true
                    ))
                default:
                    showHUD(for: .appVolume(appName: appName, appIcon: iconImage, appVolume: newVolume))
                }
            } else {
                showHUD(for: .appVolume(appName: appName, appIcon: iconImage, appVolume: newVolume))
            }
       }

     @MainActor
     func stepVolume(up: Bool) {
         changeSystemVolume(action: up ? .volumeUp : .volumeDown, isFineTuning: false)
         updateVolumeHUD()
     }

     @MainActor
     private func changeSystemVolume(action: MediaKeyAction, isFineTuning: Bool) {
          let changeDirection: Float = action == .volumeUp ? 1 : -1
          let currentDevice = AudioDeviceManager.shared.getCurrentOutputDevice()
          let percentageStep = Float(settings.volumeSliderStep(forDeviceUID: currentDevice?.uid))
          let coarseStep = (percentageStep / 100.0).clamped(to: 0.01...1.0)
          let fineStep: Float = 0.01

         let currentVolume = SystemControl.getVolume()
         let newVolume: Float
         if isFineTuning {
             newVolume = (currentVolume + (fineStep * changeDirection)).clamped(to: 0...1)
         } else {
             newVolume = SEStepMath.next(from: currentVolume, step: coarseStep, direction: changeDirection)
         }

         SystemControl.setVolume(to: newVolume)

         if newVolume == 0.0 {
             SystemControl.setMuted(to: true)
         } else {
             SystemControl.setMuted(to: false)
         }
     }

      @MainActor
       private func updateVolumeHUD() {
            let systemVolume = SystemControl.getVolume()

            if self.spotifyStateForAction != nil && (musicManager.lastKnownBundleID != "com.spotify.client" || !musicManager.isPlaying) {
                self.spotifyStateForAction = nil
            }

            if settings.settings.showSpotifyVolumeHUD, let spotifyState = self.spotifyStateForAction, musicManager.lastKnownBundleID == "com.spotify.client", musicManager.isPlaying {
                let spotifyVolumePercent = self.currentSpotifyVolumeForAction ?? Float(spotifyState.volumePercent ?? 75)
                let hud = HUDType.externalDeviceVolume(
                    deviceName: spotifyState.name,
                    deviceIcon: spotifyState.iconName,
                    deviceVolume: spotifyVolumePercent / 100.0,
                    systemVolume: systemVolume,
                    isControllingExternal: isControllingSpotify,
                    canControlVolume: spotifyState.canControlVolume
                )
                showHUD(for: hud)
            } else if isControllingAppVolume, let bundleID = self.currentAppBundleID {
                let runningApp = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID })
                let appName = runningApp?.localizedName ?? String(localized: "Unknown App")
                let appIconImage = self.currentAppIcon ?? runningApp?.icon
                showHUD(for: .appVolume(appName: appName, appIcon: appIconImage, appVolume: self.currentAppVolume))
            } else {
                let device = cachedOutputDevice ?? AudioDeviceManager.shared.getCurrentOutputDevice()
                cachedOutputDevice = device

                if settings.settings.showAppVolumeHUD && settings.settings.showAppVolumeInNormalHUD {
                    let musicManager = MusicManager.shared

                    var appBundleID: String?
                    var appName: String?
                    var appIcon: NSImage?

                    if musicManager.isPlaying, let bundleID = musicManager.lastKnownBundleID,
                       bundleID != "com.spotify.client" && bundleID != "com.apple.Music" && bundleID != Bundle.main.bundleIdentifier {
                        appBundleID = bundleID
                        appName = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID })?.localizedName ?? musicManager.title ?? String(localized: "Unknown App")
                        appIcon = musicManager.appIcon ?? NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID })?.icon
                    } else {
                        if let frontmostApp = NSWorkspace.shared.frontmostApplication,
                           let bundleID = frontmostApp.bundleIdentifier,
                           bundleID != "com.spotify.client" && bundleID != "com.apple.Music" && bundleID != Bundle.main.bundleIdentifier {
                            let hasActiveTaps = MultiAudioManager.shared.activeTaps[bundleID] != nil && !MultiAudioManager.shared.activeTaps[bundleID]!.isEmpty
                            if hasActiveTaps {
                                appBundleID = bundleID
                                appName = frontmostApp.localizedName ?? String(localized: "Unknown App")
                                appIcon = frontmostApp.icon
                            }
                        }
                    }

                    if let bundleID = appBundleID, let name = appName {
                        let appVolume = Float(PerAppAudioController.shared.volume(for: bundleID))
                        self.currentAppBundleID = bundleID
                        self.currentAppVolume = appVolume
                        self.lastCommittedAppVolume = appVolume
                        self.currentAppIcon = appIcon

                        showHUD(for: .externalDeviceVolume(
                            deviceName: name,
                            deviceIcon: "app.fill",
                            deviceVolume: appVolume,
                            systemVolume: systemVolume,
                            isControllingExternal: false,
                            canControlVolume: true
                        ))
                    } else {
                        showHUD(for: .volume(level: systemVolume, device: device))
                    }
                } else {
                    showHUD(for: .volume(level: systemVolume, device: device))
                }
            }
       }

     private func showHUD(for hudType: HUDType) {
         if let last = lastPublishedHUD,
            last.sameKind(as: hudType),
            !last.displayValueChanged(from: hudType, threshold: 0.008),
            Date().timeIntervalSince(lastHUDPublishAt) < hudPublishMinInterval {
             return
         }

         DispatchQueue.main.async {
             self.currentHUD = hudType
             self.lastPublishedHUD = hudType
             self.lastHUDPublishAt = Date()
             if case .volume(_, let device) = hudType {
                 self.hudOutputDevice = device ?? self.cachedOutputDevice
             } else if self.hudOutputDevice == nil {
                 self.hudOutputDevice = self.cachedOutputDevice
             }
             self.hudDismissalTimer?.invalidate()
             self.hudDismissalTimer = Timer.scheduledTimer(withTimeInterval: self.settings.settings.hudDuration, repeats: false) { [weak self] _ in
                 self?.currentHUD = nil
                 self?.lastPublishedHUD = nil
                 self?.spotifyStateForAction = nil
                 self?.currentSpotifyVolumeForAction = nil
                 self?.lastCommittedSpotifyVolume = nil
                 self?.isControllingSpotify = false
                 self?.currentAppBundleID = nil
                 self?.currentAppVolume = 0.5
                 self?.lastCommittedAppVolume = nil
                 self?.isControllingAppVolume = false
                 self?.cachedOutputDevice = nil
                 self?.hudOutputDevice = nil
             }
         }
     }

     @MainActor
     func updateCurrentHUD(to newHUD: HUDType) {
         self.currentHUD = newHUD
         self.hudDismissalTimer?.invalidate()
         self.hudDismissalTimer = Timer.scheduledTimer(withTimeInterval: self.settings.settings.hudDuration, repeats: false) { [weak self] _ in
             self?.currentHUD = nil
             self?.spotifyStateForAction = nil
             self?.currentSpotifyVolumeForAction = nil
             self?.lastCommittedSpotifyVolume = nil
             self?.isControllingSpotify = false
             self?.currentAppBundleID = nil
             self?.currentAppVolume = 0.5
             self?.lastCommittedAppVolume = nil
             self?.isControllingAppVolume = false
         }
     }

     @MainActor
     func spotifySliderDragged(percent: Float) {
         currentSpotifyVolumeForAction = percent
         lastCommittedSpotifyVolume = percent
     }
}

struct SystemHUDView: View {
    @EnvironmentObject var hudManager: SystemHUDManager
    @ObservedSettings var settings: SettingsObserver
    @Environment(\.notchBandHeight) private var notchBandHeight

    var body: some View {
         if let type = hudManager.currentHUD {
             VStack(spacing: 8) {
                 switch type {
                 case .volume(let level, let device):
                     systemVolumeContent(level: level, device: device)
                 case .brightness(let level):
                     brightnessContent(level: level)
                 case .multiDisplayBrightness(let displays):
                     multiDisplayBrightnessContent(displays: displays)
                 case .keyboardBrightness(let level):
                     keyboardBrightnessContent(level: level)
                  case .externalDeviceVolume(let deviceName, let deviceIcon, let deviceVolume, let systemVolume, let isControllingExternal, let canControlVolume):
                      systemVolumeContent(
                          level: systemVolume,
                          device: hudManager.hudOutputDevice,
                          isControllingExternal: isControllingExternal
                      )
                      ExternalDeviceIndicatorHUD(level: deviceVolume, deviceName: deviceName, deviceIcon: deviceIcon, appIcon: hudManager.currentAppIcon, canControlVolume: canControlVolume)
                          .transition(.opacity.combined(with: .offset(y: 5)))
                 case .appVolume(let appName, let appIcon, let appVolume):
                     appVolumeContent(appName: appName, appIcon: appIcon, appVolume: appVolume)
                 }
             }
             .padding(.horizontal, 16)
             .padding(.vertical, 12)
             .frame(width: 280)
             .shadow(color: .black.opacity(0.3), radius: 15, y: 5)
             .padding(.top, notchBandHeight)
             .transition(.opacity.combined(with: .move(edge: .bottom)))
             .animation(.easeOut(duration: 0.12), value: type.caseIdentifier)
         }
     }

    private func volumeIconName(for level: Float) -> String {
        if level == 0 { return "speaker.slash.fill" }
        if level < 0.33 { return "speaker.wave.1.fill" }
        if level < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func volumeChangeHandler(device: AudioDevice?, isControllingExternal: Bool) -> (Float) -> Void {
        { newLevel in
            SystemControl.setVolume(to: newLevel)
            if newLevel == 0.0 {
                SystemControl.setMuted(to: true)
            } else {
                SystemControl.setMuted(to: false)
            }
            if isControllingExternal {
                if case .externalDeviceVolume(let deviceName, let deviceIcon, let deviceVolume, _, let isControlling, let canControl) = hudManager.currentHUD {
                    hudManager.updateCurrentHUD(to: .externalDeviceVolume(
                        deviceName: deviceName,
                        deviceIcon: deviceIcon,
                        deviceVolume: deviceVolume,
                        systemVolume: newLevel,
                        isControllingExternal: isControlling,
                        canControlVolume: canControl
                    ))
                }
            } else {
                hudManager.updateCurrentHUD(to: .volume(level: newLevel, device: device))
            }
        }
    }

    private func applyBrightness(_ level: Float, toDisplayID displayID: CGDirectDisplayID) -> Float {
        let isBuiltIn = displayID == DisplayManager.shared.getBuiltInDisplay()?.identifier

        if isBuiltIn && level > 1.0 {
            if !hudManager.isXDREnabled {
                hudManager.isXDREnabled = true
                BrightnessManager.shared.activate()
            }
            SettingsModel.shared.brightness = level
            return level
        }

        let clampedLevel = level.clamped(to: 0...1)
        if isBuiltIn {
            if hudManager.isXDREnabled {
                hudManager.isXDREnabled = false
                BrightnessManager.shared.deactivate()
            }
            SystemControl.setBrightness(to: clampedLevel)
            SettingsModel.shared.brightness = clampedLevel
        } else if let display = DisplayManager.shared.getAllDisplays().first(where: { $0.identifier == displayID }) {
            display.setBrightness(clampedLevel)
        }
        return clampedLevel
    }

    private func publishBrightnessUpdate(finalLevel: Float, displayID: CGDirectDisplayID, allDisplayInfos: [DisplayBrightnessInfo]?) {
        if var infos = allDisplayInfos {
            if let idx = infos.firstIndex(where: { $0.id == displayID }) {
                infos[idx].level = finalLevel
            }
            hudManager.updateCurrentHUD(to: .multiDisplayBrightness(displays: infos))
        } else {
            hudManager.updateCurrentHUD(to: .brightness(level: finalLevel))
        }
    }

    private func brightnessChangeHandler(displayID: CGDirectDisplayID?, currentDisplayScaleMax: Float, allDisplayInfos: [DisplayBrightnessInfo]? = nil) -> (Float) -> Void {
        { normalizedNewLevel in
            guard let id = displayID ?? DisplayManager.shared.getBuiltInDisplay()?.identifier ?? DisplayManager.shared.getAllDisplays().first?.identifier else { return }
            let deNormalizedLevel = normalizedNewLevel * currentDisplayScaleMax
            let finalLevel = applyBrightness(deNormalizedLevel, toDisplayID: id)
            publishBrightnessUpdate(finalLevel: finalLevel, displayID: id, allDisplayInfos: allDisplayInfos)
        }
    }

    @ViewBuilder
    private func systemVolumeContent(
        level: Float,
        device: AudioDevice?,
        isControllingExternal: Bool = false
    ) -> some View {
        HStack(spacing: 12) {
            let icon: String = {
                if settings.settings.volumeHUDShowDeviceIcon, let dev = device {
                    if settings.settings.excludeBuiltInSpeakersFromHUDIcon && dev.name.lowercased().contains("macbook") {
                        return volumeIconName(for: level)
                    }
                    return IconMapper.icon(for: dev)
                }
                return volumeIconName(for: level)
            }()

            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(.white.opacity(0.8))
                .frame(width: 40, alignment: .center)

            if settings.settings.effectiveVolumeHUDStyle == .dots {
                DynamicDotsIndicator(level: level, onChanged: volumeChangeHandler(device: device, isControllingExternal: isControllingExternal))
                    .frame(height: 14)
            } else {
                DynamicSliderIndicator(level: level, onChanged: volumeChangeHandler(device: device, isControllingExternal: isControllingExternal))
                    .frame(height: 14)
            }

            if settings.settings.hudShowPercentage {
                Text("\(Int((level * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.6))
                    .frame(width: 40)
            }
        }
    }

    @ViewBuilder
    private func multiDisplayBrightnessContent(displays: [DisplayBrightnessInfo]) -> some View {
        let displayCount = displays.count
        let sortedDisplays = displays.sorted { $0.isPrimary && !$1.isPrimary }

        if let primaryDisplay = sortedDisplays.first {
            brightnessContent(
                level: primaryDisplay.level,
                displayName: displayCount > 2 ? primaryDisplay.name : nil,
                displayID: primaryDisplay.id,
                allDisplayInfos: displays
            )
        }

        ForEach(sortedDisplays.dropFirst()) { display in
            let isBuiltIn = display.id == DisplayManager.shared.getBuiltInDisplay()?.identifier
            let scaleMax: Float = (isBuiltIn && hudManager.isXDREnabled) ? settings.settings.xdrBrightnessLevel : 1.0
            let normalizedLevel = (display.level / scaleMax).clamped(to: 0...1)

            ExternalDeviceIndicatorHUD(
                level: normalizedLevel,
                deviceName: display.name,
                deviceIcon: "display",
                canControlVolume: true,
                isBrightness: true,
                showName: displayCount > 2,
                onBrightnessChanged: { newNormalizedLevel in
                    let deNormalizedLevel = newNormalizedLevel * scaleMax
                    let finalLevel = applyBrightness(deNormalizedLevel, toDisplayID: display.id)
                    publishBrightnessUpdate(finalLevel: finalLevel, displayID: display.id, allDisplayInfos: displays)
                }
            )
            .transition(.opacity.combined(with: .offset(y: 5)))
        }
    }

    @ViewBuilder
    private func brightnessContent(level: Float, displayName: String? = nil, displayID: CGDirectDisplayID? = nil, allDisplayInfos: [DisplayBrightnessInfo]? = nil) -> some View {
        let resolvedID = displayID ?? DisplayManager.shared.getAllDisplays().first?.identifier
        let isBuiltIn = resolvedID != nil && resolvedID == DisplayManager.shared.getBuiltInDisplay()?.identifier
        let isXDR = isBuiltIn && level > 1.0
        let currentDisplayScaleMax = (isBuiltIn && hudManager.isXDREnabled) ? settings.settings.xdrBrightnessLevel : 1.0
        let normalizedDisplayLevel = level / currentDisplayScaleMax
        let percentageText = "\(Int(roundf(level * 100)))%"

        VStack(alignment: .leading, spacing: 4) {
             if let name = displayName {
                Text(name)
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 52)
            }
            HStack(spacing: 12) {
                Image(systemName: isXDR ? "sun.max.trianglebadge.exclamationmark.fill" : "sun.max.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(isXDR ? .orange : .white.opacity(0.8))
                    .frame(width: 40, alignment: .center)

                if settings.settings.effectiveBrightnessHUDStyle == .dots {
                    DynamicDotsIndicator(level: normalizedDisplayLevel, isXDR: isXDR, onChanged: brightnessChangeHandler(displayID: resolvedID, currentDisplayScaleMax: currentDisplayScaleMax, allDisplayInfos: allDisplayInfos))
                        .frame(height: 14)
                } else {
                    DynamicSliderIndicator(level: normalizedDisplayLevel, isXDR: isXDR, onChanged: brightnessChangeHandler(displayID: resolvedID, currentDisplayScaleMax: currentDisplayScaleMax, allDisplayInfos: allDisplayInfos))
                        .frame(height: 14)
                }

                if settings.settings.hudShowPercentage {
                    Text(percentageText)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.6))
                        .frame(width: 40)
                }
            }
        }
    }

     @ViewBuilder
     private func keyboardBrightnessContent(level: Float) -> some View {
         HStack(spacing: 12) {
             Image(systemName: "keyboard.fill")
                 .font(.system(size: 20, weight: .medium))
                 .foregroundColor(.white.opacity(0.8))
                 .frame(width: 40, alignment: .center)

             DynamicSliderIndicator(
                 level: level,
                 onChanged: { newLevel in
                     SystemControl.setKeyboardBrightness(to: newLevel)
                     hudManager.updateCurrentHUD(to: .keyboardBrightness(level: newLevel))
                 }
             )
             .frame(height: 14)

             if settings.settings.hudShowPercentage {
                 Text("\(Int((level * 100).rounded()))%")
                     .font(.system(size: 12, weight: .semibold, design: .monospaced))
                     .foregroundColor(.white.opacity(0.6))
                     .frame(width: 40)
             }
         }
     }

      @ViewBuilder
       private func appVolumeContent(appName: String, appIcon: NSImage?, appVolume: Float) -> some View {
          HStack(spacing: 12) {
              if let nsIcon = hudManager.currentAppIcon ?? appIcon {
                  Image(nsImage: nsIcon)
                      .resizable()
                      .renderingMode(.original)
                      .scaledToFit()
                      .frame(width: 32, height: 32)
                      .clipShape(RoundedRectangle(cornerRadius: 6))
                      .frame(width: 40, alignment: .center)
              } else {
                  Image(systemName: "app.fill")
                      .font(.system(size: 16, weight: .medium))
                      .foregroundColor(.white.opacity(0.8))
                      .frame(width: 40, alignment: .center)
              }

              VStack(alignment: .leading, spacing: 2) {
                  Text(appName)
                      .font(.system(size: 12, weight: .semibold))
                      .lineLimit(1)

                  if settings.settings.effectiveVolumeHUDStyle == .dots {
                      DynamicDotsIndicator(level: min(appVolume, 1), onChanged: { _ in })
                          .frame(height: 14)
                  } else {
                      DynamicSliderIndicator(level: min(appVolume, 1), onChanged: { _ in })
                          .frame(height: 14)
                  }
              }

              if settings.settings.hudShowPercentage {
                  Text("\(Int((appVolume * 100).rounded()))%")
                      .font(.system(size: 12, weight: .semibold, design: .monospaced))
                      .foregroundColor(.white.opacity(0.6))
                      .frame(width: 40)
              }
          }
      }
 }

struct ExternalDeviceIndicatorHUD: View {
    @State var level: Float
    let externalLevel: Float
    let deviceName: String
    let deviceIcon: String
    var appIcon: NSImage? = nil
    var canControlVolume: Bool = true
    var isBrightness: Bool = false
    var showName: Bool = true
    var onBrightnessChanged: ((Float) -> Void)? = nil

    @State private var sliderDebouncer = Debouncer(delay: 0.2)

    init(level: Float, deviceName: String, deviceIcon: String, appIcon: NSImage? = nil, canControlVolume: Bool = true, isBrightness: Bool = false, showName: Bool = true, onBrightnessChanged: ((Float) -> Void)? = nil) {
        self.externalLevel = level
        self._level = State(initialValue: level)
        self.deviceName = deviceName
        self.deviceIcon = deviceIcon
        self.appIcon = appIcon
        self.canControlVolume = canControlVolume
        self.isBrightness = isBrightness
        self.showName = showName
        self.onBrightnessChanged = onBrightnessChanged
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                if let appIcon = appIcon {
                    Image(nsImage: appIcon)
                        .resizable()
                        .renderingMode(.original)
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .frame(width: 40, alignment: .center)
                } else {
                    Image(systemName: deviceIcon)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(isBrightness ? .white.opacity(0.8) : .green)
                        .frame(width: 40, alignment: .center)
                }

                VStack(alignment: .leading, spacing: 4) {
                    if showName {
                        Text(deviceName)
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }

                    if canControlVolume {
                        BoldPillSlider(
                            value: Binding(
                                get: { Double(level) },
                                set: { newValue in
                                    let newLevel = Float(newValue)
                                    level = newLevel
                                    if isBrightness {
                                        onBrightnessChanged?(newLevel)
                                    } else {
                                        SystemHUDManager.shared.spotifySliderDragged(percent: newLevel * 100)
                                        sliderDebouncer.debounce {
                                            Task {
                                                _ = await MusicManager.shared.setSpotifyVolume(
                                                    percent: Int((newLevel * 100).rounded(.toNearestOrAwayFromZero))
                                                )
                                            }
                                        }
                                    }
                                }
                            ),
                            range: 0...1,
                            tint: isBrightness ? Color.white.opacity(0.7) : .green,
                            animatesExternalChanges: true
                        )
                        .frame(height: 14)
                    } else {
                        Capsule()
                            .fill(Color.gray.opacity(0.25))
                            .frame(height: 14)
                            .overlay(Text("Volume Not Adjustable").font(.caption2).foregroundColor(.secondary))
                    }
                }

                if canControlVolume {
                    Text("\(Int((level * 100).rounded()))%")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.6))
                        .frame(width: 40)
                }
            }
        }
        .onChange(of: externalLevel) { _, newLevel in
            level = newLevel
        }
        .onDisappear { sliderDebouncer.flush() }
    }
}

struct DynamicSliderIndicator: View {
    @State private var level: Float
    @GestureState private var isDragging = false
    let externalLevel: Float
    var onChanged: ((Float) -> Void)?
    @ObservedSettings var settings: SettingsObserver
    @StateObject private var hudManager = SystemHUDManager.shared

    let forceGreen: Bool
    let isXDR: Bool
    let showInternalXDRText: Bool

    init(level: Float, forceGreen: Bool = false, isXDR: Bool = false, showInternalXDRText: Bool = true, onChanged: ((Float) -> Void)? = nil) {
        self.externalLevel = level
        self._level = State(initialValue: level)
        self.onChanged = onChanged
        self.forceGreen = forceGreen
        self.isXDR = isXDR
        self.showInternalXDRText = showInternalXDRText
    }

    @ViewBuilder
    private func sliderFill(palette: HUDLevelPalette, totalWidth: CGFloat) -> some View {
        if isXDR {
            LinearGradient(
                gradient: Gradient(colors: [settings.settings.xdrHudGradientStart.color, settings.settings.xdrHudGradientEnd.color]),
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: totalWidth * CGFloat(level.clamped(to: 0...1)))
            .clipShape(Capsule())
        } else {
            HUDTrackFill(color: indicatorColor(palette), stops: trackStops(palette), level: CGFloat(level), length: totalWidth)
        }
    }

    private func indicatorColor(_ palette: HUDLevelPalette) -> Color {
        forceGreen ? .green : palette.color(at: level)
    }

    private func trackStops(_ palette: HUDLevelPalette) -> [Gradient.Stop]? {
        if forceGreen { return nil }
        return isXDR ? xdrTrackStops : palette.trackStops
    }

    private var xdrTrackStops: [Gradient.Stop] {
        [.init(color: settings.settings.xdrHudGradientStart.color, location: 0),
         .init(color: settings.settings.xdrHudGradientEnd.color, location: 1)]
    }

    private func shadowColor(_ palette: HUDLevelPalette) -> Color {
        if isXDR { return settings.settings.xdrHudGradientEnd.color }
        return indicatorColor(palette)
    }

    private func glowRadius(_ palette: HUDLevelPalette) -> CGFloat {
        palette.glows ? palette.glowRadius(at: level, maximum: 10) : hudManager.glowIntensity * 10
    }

    var body: some View {
        let palette = HUDLevelPalette(settings.settings)
        GeometryReader { geometry in
            let totalWidth = geometry.size.width

            ZStack(alignment: .leading) {
                Capsule().fill(.gray.opacity(0.3))

                sliderFill(palette: palette, totalWidth: totalWidth)

                if isXDR && showInternalXDRText {
                    Text("XDR")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(Color.orange)
                        .padding(.leading, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .clipShape(Capsule())
            .contentShape(Rectangle())
            .hudTrackGlow(color: shadowColor(palette), stops: trackStops(palette), level: CGFloat(level), radius: glowRadius(palette))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged { value in
                        let newLevel = Float(value.location.x / totalWidth).clamped(to: 0...1)
                        self.level = newLevel
                        onChanged?(newLevel)
                    }
            )
            .animation(isDragging ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: level)
            .animation(.easeInOut(duration: 0.2), value: indicatorColor(palette))
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: glowRadius(palette))
        }
        .onChange(of: externalLevel) { _, newLevel in self.level = newLevel }
    }
}

struct DynamicDotsIndicator: View {
    @State private var level: Float
    @GestureState private var isDragging = false
    let externalLevel: Float
    var onChanged: ((Float) -> Void)?
    @ObservedSettings var settings: SettingsObserver

    let forceGreen: Bool
    let isXDR: Bool

    private let dotCount: Int = 12
    private let dotSpacing: CGFloat = 3

    init(level: Float, forceGreen: Bool = false, isXDR: Bool = false, onChanged: ((Float) -> Void)? = nil) {
        self.externalLevel = level
        self._level = State(initialValue: level)
        self.onChanged = onChanged
        self.forceGreen = forceGreen
        self.isXDR = isXDR
    }

    private var filledDots: Int {
        min(dotCount, Int((Float(dotCount) * level.clamped(to: 0...1)).rounded(.up)))
    }

    private func dotColor(for index: Int, palette: HUDLevelPalette) -> Color {
        guard index < filledDots else { return Color.gray.opacity(0.3) }
        if forceGreen { return .green }
        if isXDR {
            return settings.settings.xdrHudGradientStart.color.lerp(
                to: settings.settings.xdrHudGradientEnd.color,
                t: CGFloat(index) / CGFloat(max(filledDots - 1, 1))
            )
        }
        return palette.color(atTrackPosition: (Double(index) + 0.5) / Double(dotCount), level: level)
    }

    private func dotGlowRadius(for index: Int, palette: HUDLevelPalette) -> CGFloat {
        guard index < filledDots else { return 0 }
        return palette.glowRadius(at: level, maximum: 6)
    }

    var body: some View {
        let palette = HUDLevelPalette(settings.settings)
        GeometryReader { geometry in
            let dotSize = (geometry.size.width - dotSpacing * CGFloat(dotCount - 1)) / CGFloat(dotCount)
            HStack(spacing: dotSpacing) {
                ForEach(0..<dotCount, id: \.self) { index in
                    let color = dotColor(for: index, palette: palette)
                    Circle()
                        .fill(color)
                        .frame(width: dotSize, height: dotSize)
                        .shadow(color: color.opacity(0.9), radius: dotGlowRadius(for: index, palette: palette))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged { value in
                        let newLevel = Float(value.location.x / geometry.size.width).clamped(to: 0...1)
                        self.level = newLevel
                        onChanged?(newLevel)
                    }
            )
            .animation(isDragging ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: level)
        }
        .onChange(of: externalLevel) { _, newLevel in self.level = newLevel }
    }
}

struct SystemHUDSlimActivityView {
    private static func volumeIconName(for level: Float) -> String {
        if level == 0 { return "speaker.slash.fill" }
        if level < 0.33 { return "speaker.wave.1.fill" }
        if level < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

     @ViewBuilder
     static func left(type: HUDType, settings: SettingsObserver) -> some View {
         HStack(spacing: 6) {
             leadingIcon(type: type, settings: settings)
             if showNameFor(type: type, settings: settings) {
                 Text(title(for: type))
                     .font(.system(size: 11, weight: .semibold))
                     .foregroundColor(.white.opacity(0.6))
                     .lineLimit(1)
                     .truncationMode(.tail)
                     .transition(.opacity.combined(with: .offset(x: 5)))
             }
         }
     }

     private static func showNameFor(type: HUDType, settings: SettingsObserver) -> Bool {
         settings.settings.hudShowFunctionName && thinStyleActive(for: type, settings: settings)
     }

     @ViewBuilder
     private static func leadingIcon(type: HUDType, settings: SettingsObserver) -> some View {
         switch type {
         case .volume(let level, let device):
             if settings.settings.volumeHUDShowDeviceIcon, let dev = device {
                 if settings.settings.excludeBuiltInSpeakersFromHUDIcon && dev.name.lowercased().contains("macbook") {
                     Image(systemName: volumeIconName(for: level))
                         .font(.system(size: 14, weight: .semibold))
                         .foregroundColor(.white)
                         .frame(width: 20, height: 20)
                 } else {
                     Image(systemName: IconMapper.icon(for: dev))
                         .font(.system(size: 14, weight: .semibold))
                         .foregroundColor(.white)
                         .frame(width: 20, height: 20)
                 }
             } else {
                 Image(systemName: volumeIconName(for: level))
                     .font(.system(size: 14, weight: .semibold))
                     .foregroundColor(.white)
                     .frame(width: 20, height: 20)
             }
         case .brightness(let level):
             if level > 1.0 {
                 HStack(spacing: 4) {
                     Image(systemName: "sun.max.trianglebadge.exclamationmark.fill")
                         .font(.system(size: 14, weight: .semibold))
                     Text("XDR")
                         .font(.system(size: 12, weight: .heavy, design: .rounded))
                 }
                 .foregroundColor(.orange)
                 .frame(height: 20)
             } else {
                 Image(systemName: "sun.max.fill")
                     .font(.system(size: 14, weight: .semibold))
                     .foregroundColor(.white)
                     .frame(width: 20, height: 20)
             }

         case .multiDisplayBrightness:
             Image(systemName: "display.2")
                 .font(.system(size: 14, weight: .semibold))
                 .foregroundColor(.white)
                 .frame(width: 20, height: 20)

         case .keyboardBrightness:
             Image(systemName: "keyboard.fill")
                 .font(.system(size: 14, weight: .semibold))
                 .foregroundColor(.white)
                 .frame(width: 20, height: 20)

         case .externalDeviceVolume(_, let deviceIcon, _, let systemVolume, let controllingExternal, _):
             if controllingExternal {
                 Image(systemName: deviceIcon)
                     .font(.system(size: 14, weight: .semibold))
                     .foregroundColor(.green)
                     .frame(width: 20, height: 20)
             } else {
                 let systemDevice = AudioDeviceManager.shared.getCurrentOutputDevice()
                 if settings.settings.volumeHUDShowDeviceIcon, let dev = systemDevice {
                      if settings.settings.excludeBuiltInSpeakersFromHUDIcon && dev.name.lowercased().contains("macbook") {
                         Image(systemName: volumeIconName(for: systemVolume))
                             .font(.system(size: 14, weight: .semibold))
                             .foregroundColor(.white)
                             .frame(width: 20, height: 20)
                     } else {
                         Image(systemName: IconMapper.icon(for: dev))
                             .font(.system(size: 14, weight: .semibold))
                             .foregroundColor(.white)
                             .frame(width: 20, height: 20)
                     }
                 } else {
                     Image(systemName: volumeIconName(for: systemVolume))
                         .font(.system(size: 14, weight: .semibold))
                         .foregroundColor(.white)
                         .frame(width: 20, height: 20)
                 }
             }
          case .appVolume(_, let appIcon, _):
              if let ns = appIcon {
                  Image(nsImage: ns)
                      .resizable()
                      .renderingMode(.original)
                      .scaledToFit()
                      .frame(width: 18, height: 18)
                      .frame(width: 20, height: 20)
              } else {
                  Image(systemName: "app.fill")
                      .font(.system(size: 14, weight: .semibold))
                      .foregroundColor(.white)
                      .frame(width: 20, height: 20)
              }
         }
     }

     static func style(for type: HUDType, settings: SettingsObserver) -> HUDStyle {
         switch type {
         case .volume, .externalDeviceVolume, .appVolume:
             return settings.settings.effectiveVolumeHUDStyle
         case .brightness, .keyboardBrightness, .multiDisplayBrightness:
             return settings.settings.effectiveBrightnessHUDStyle
         }
     }

     static func thinStyleActive(for type: HUDType, settings: SettingsObserver) -> Bool {
         style(for: type, settings: settings) != .default
     }

     static func title(for type: HUDType) -> String {
         switch type {
         case .volume: return String(localized: "Volume")
         case .brightness, .multiDisplayBrightness: return String(localized: "Brightness")
         case .keyboardBrightness: return String(localized: "Keyboard Brightness")
         case .externalDeviceVolume(let deviceName, _, _, _, let isControllingExternal, _):
             return isControllingExternal ? deviceName : String(localized: "Volume")
         case .appVolume(let appName, _, _): return appName
         }
     }

     static func right(type: HUDType, settings: SettingsObserver, availableWidth: CGFloat? = nil) -> some View {
         let level: Float
         let isExternalControl: Bool
         let isXDR: Bool

         switch type {
         case .volume(let l, _):
             level = l; isExternalControl = false; isXDR = false
         case .brightness(let l):
             level = l; isExternalControl = false; isXDR = l > 1.0
         case .multiDisplayBrightness(let displays):
             level = displays.first(where: { $0.isPrimary })?.level ?? displays.first?.level ?? 0
             isExternalControl = false; isXDR = level > 1.0
         case .keyboardBrightness(let l):
             level = l; isExternalControl = false; isXDR = false
         case .externalDeviceVolume(_, _, let deviceVolume, let systemVolume, let controllingExternal, _):
             level = controllingExternal ? deviceVolume : systemVolume
             isExternalControl = controllingExternal
             isXDR = false
         case .appVolume(_, _, let appVolume):
             level = appVolume; isExternalControl = false; isXDR = false
         }

         let displayLevel: Float
         let percentageText: String
         let percentageFrameWidth: CGFloat

         if isXDR {
             let maxLevel = settings.settings.xdrBrightnessLevel
             displayLevel = level / maxLevel
             percentageText = "\(Int(roundf(level * 100)))%"
             percentageFrameWidth = 40
         } else {
             displayLevel = min(level, 1)
             percentageText = "\(Int(level * 100))%"
             percentageFrameWidth = 30
         }

         let rightSpacing: CGFloat = 6
         let desiredSliderWidth: CGFloat = settings.settings.hudShowPercentage ? 70 : 100

         var sliderWidth = desiredSliderWidth
         var showPercentage = settings.settings.hudShowPercentage

         if let availableWidth {
             let leftReserve: CGFloat = isXDR ? 52 : 28
             let available = max(0, availableWidth - leftReserve)
             let fullWidth = leftReserve + desiredSliderWidth + (showPercentage ? rightSpacing + percentageFrameWidth : 0)
             if fullWidth > availableWidth {
                 showPercentage = false
                 sliderWidth = max(36, min(desiredSliderWidth, available))
             }
         }

         return HStack(spacing: rightSpacing) {
             if style(for: type, settings: settings) == .dots {
                 DynamicDotsIndicator(
                     level: displayLevel,
                     forceGreen: isExternalControl,
                     isXDR: isXDR,
                     onChanged: nil
                 )
                 .frame(width: sliderWidth, height: 14)
                 .fixedSize()
             } else {
                 DynamicSliderIndicator(
                     level: displayLevel,
                     forceGreen: isExternalControl,
                     isXDR: isXDR,
                     showInternalXDRText: false,
                     onChanged: nil
                 )
                 .frame(width: sliderWidth, height: 6)
                 .fixedSize()
             }

             if showPercentage {
                 Text(percentageText)
                     .font(.system(size: 10, weight: .semibold, design: .monospaced))
                     .foregroundColor(.white.opacity(0.6))
                     .frame(width: percentageFrameWidth, alignment: .leading)
                     .transition(.opacity.combined(with: .offset(x: -5)))
             }
         }
         .animation(.spring(response: 0.3, dampingFraction: 0.8), value: settings.settings.hudShowPercentage)
     }
}

extension Comparable {
    func clamped(to limits: ClosedRange<Self>) -> Self {
        return min(max(self, limits.lowerBound), limits.upperBound)
    }
}
