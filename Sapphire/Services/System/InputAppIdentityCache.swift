import AppKit

final class InputAppIdentityCache: @unchecked Sendable {
    static let shared = InputAppIdentityCache()

    struct Identity: Equatable {
        let bundleID: String?
        let name: String?
    }

    private let lock = NSLock()
    private var identities: [pid_t: Identity] = [:]
    private var frontmostPID: pid_t = 0
    private var pendingLookups: Set<pid_t> = []
    private var observers: [NSObjectProtocol] = []
    private var isStarted = false

    @MainActor private var activatedApplication: NSRunningApplication?

    let ownPID = getpid()

    private init() {}

    func start() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.start() }
            return
        }
        MainActor.assumeIsolated { startOnMain() }
    }

    @MainActor
    private func startOnMain() {
        guard !isStarted else { return }
        isStarted = true

        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                MainActor.assumeIsolated { self?.record(app, activated: true) }
            },
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                MainActor.assumeIsolated { self?.record(app, activated: false) }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                MainActor.assumeIsolated {
                    if self?.activatedApplication?.processIdentifier == pid { self?.activatedApplication = nil }
                }
                self?.forget(pid)
            },
        ]

        if let front = NSWorkspace.shared.frontmostApplication {
            record(front, activated: true)
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let apps = NSWorkspace.shared.runningApplications
            var seeded: [pid_t: Identity] = [:]
            for app in apps {
                seeded[app.processIdentifier] = Identity(bundleID: app.bundleIdentifier, name: app.localizedName)
            }
            guard let self else { return }
            self.lock.lock()
            for (pid, identity) in seeded where self.identities[pid] == nil {
                self.identities[pid] = identity
            }
            self.lock.unlock()
        }
    }

    var frontmost: (pid: pid_t, identity: Identity?) {
        lock.lock()
        defer { lock.unlock() }
        return (frontmostPID, identities[frontmostPID])
    }

    var frontmostBundleID: String? {
        frontmost.identity?.bundleID
    }

    @MainActor
    var frontmostApplication: NSRunningApplication? {
        activatedApplication ?? NSWorkspace.shared.frontmostApplication
    }

    func bundleID(forPID pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        lock.lock()
        if let identity = identities[pid] {
            lock.unlock()
            return identity.bundleID
        }
        let shouldLookUp = pendingLookups.insert(pid).inserted
        lock.unlock()

        if shouldLookUp {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let identity = NSRunningApplication(processIdentifier: pid).map {
                    Identity(bundleID: $0.bundleIdentifier, name: $0.localizedName)
                }
                self.lock.lock()
                self.pendingLookups.remove(pid)
                if let identity, self.identities[pid] == nil { self.identities[pid] = identity }
                self.lock.unlock()
            }
        }
        return nil
    }

    @MainActor
    private func record(_ app: NSRunningApplication, activated: Bool) {
        if activated { activatedApplication = app }
        let pid = app.processIdentifier
        let identity = Identity(bundleID: app.bundleIdentifier, name: app.localizedName)
        lock.lock()
        identities[pid] = identity
        if activated { frontmostPID = pid }
        lock.unlock()
    }

    private func forget(_ pid: pid_t) {
        lock.lock()
        identities.removeValue(forKey: pid)
        if frontmostPID == pid { frontmostPID = 0 }
        lock.unlock()
    }
}
