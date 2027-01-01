import AppKit
import Combine
import Foundation

@MainActor
final class SeamlessModeManager: ObservableObject {
    static let shared = SeamlessModeManager()

    static let presentedName = "Notch"

    @Published private(set) var isActive = false

    private weak var settingsModel: SettingsModel?
    private var sweepTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var decorated: [ObjectIdentifier: WindowState] = [:]
    private var started = false

    private struct WindowState {
        let sharingType: NSWindow.SharingType
        let collectionBehavior: NSWindow.CollectionBehavior
        let isExcludedFromWindowsMenu: Bool
    }

    private init() {}

    func start(settingsModel: SettingsModel) {
        guard !started else { return }
        started = true
        self.settingsModel = settingsModel

        settingsModel.$settings
            .map(\.seamlessModeEnabled)
            .removeDuplicates()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        DebugMode.shared.$isEnabled
            .removeDuplicates()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        refresh()
    }

    private var shouldBeActive: Bool {
        if let forcedActiveOverride { return forcedActiveOverride }
        return DebugMode.shared.isEnabled && (settingsModel?.current.seamlessModeEnabled ?? false)
    }

    private var forcedActiveOverride: Bool?
    func setForcedActive(_ on: Bool?) {
        forcedActiveOverride = on
        NSLog("[SeamlessMode] setForcedActive(%@)", on.map(String.init(describing:)) ?? "auto")
        refresh()
    }

    private func refresh() {
        let target = shouldBeActive
        guard target != isActive else {
            if isActive { sweepWindows() }
            return
        }
        isActive = target
        if target { apply() } else { remove() }
    }

    func sharingType(whenNotSeamless userHidesFromSharing: Bool) -> NSWindow.SharingType {
        if isActive { return .none }
        return userHidesFromSharing ? .none : .readOnly
    }

    func decorateIfActive(_ window: NSWindow) {
        guard isActive else { return }
        decorate(window)
    }

    private func apply() {
        setPresentedName(Self.presentedName)
        sweepWindows()
        let timer = Timer(timeInterval: 1.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweepWindows() }
        }
        RunLoop.main.add(timer, forMode: .common)
        sweepTimer = timer
        NSLog("[SeamlessMode] Active — presenting to other apps as \"%@\".", Self.presentedName)
    }

    private func remove() {
        sweepTimer?.invalidate()
        sweepTimer = nil
        restorePresentedName()
        let hidesFromSharing = settingsModel?.current.hideFromScreenSharing ?? false
        for window in NSApp.windows {
            guard let state = decorated[ObjectIdentifier(window)] else { continue }
            window.sharingType = hidesFromSharing ? .none : .readOnly
            window.collectionBehavior = state.collectionBehavior
            window.isExcludedFromWindowsMenu = state.isExcludedFromWindowsMenu
        }
        decorated.removeAll()
        NSLog("[SeamlessMode] Inactive — restored normal app presentation.")
    }

    private func sweepWindows() {
        for window in NSApp.windows where decorated[ObjectIdentifier(window)] == nil {
            decorate(window)
        }
    }

    private func decorate(_ window: NSWindow) {
        if decorated[ObjectIdentifier(window)] == nil {
            decorated[ObjectIdentifier(window)] = WindowState(
                sharingType: window.sharingType,
                collectionBehavior: window.collectionBehavior,
                isExcludedFromWindowsMenu: window.isExcludedFromWindowsMenu
            )
        }
        window.sharingType = .none
        window.collectionBehavior.formUnion([.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary])
        window.isExcludedFromWindowsMenu = true
    }

    private typealias GetASN = @convention(c) () -> UnsafeRawPointer
    private typealias SetInfoItem = @convention(c) (Int32, UnsafeRawPointer, CFString, CFString, UnsafeMutableRawPointer?) -> OSStatus

    private struct LaunchServicesName {
        let getASN: GetASN
        let setItem: SetInfoItem
        let displayKey: CFString
    }

    private static let launchServices: LaunchServicesName? = {
        guard let handle = dlopen(nil, RTLD_NOW),
              let asnSym = dlsym(handle, "_LSGetCurrentApplicationASN"),
              let setSym = dlsym(handle, "_LSSetApplicationInformationItem"),
              let keySym = dlsym(handle, "_kLSDisplayNameKey") else { return nil }
        let key = keySym.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue()
        return LaunchServicesName(
            getASN: unsafeBitCast(asnSym, to: GetASN.self),
            setItem: unsafeBitCast(setSym, to: SetInfoItem.self),
            displayKey: key
        )
    }()

    private static let defaultSessionID: Int32 = -2

    private func setPresentedName(_ name: String) {
        guard let ls = Self.launchServices else { return }
        _ = ls.setItem(Self.defaultSessionID, ls.getASN(), ls.displayKey, name as CFString, nil)
    }

    private func restorePresentedName() {
        let bundle = Bundle.main
        let real = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "Sapphire"
        setPresentedName(real)
    }
}
