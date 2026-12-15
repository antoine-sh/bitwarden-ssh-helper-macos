#if os(macOS)
import Foundation
import ServiceManagement
import os
import AgentCore

private let logger = Logger(subsystem: "local.bitwarden-ssh-helper", category: "AppModel")

/// Wires the proxy together and holds the state the menu shows.
@MainActor
final class AppModel: ObservableObject {
    enum Status { case ok, socketMissing, listenFailed, promptPending }

    static let rememberChoices = [0, 1, 5, 15]
    private static let rememberMinutesKey = "rememberMinutes"
    private static let allowGitFetchesKey = "allowGitFetches"

    @Published private(set) var status: Status = .ok
    @Published private(set) var log: [LogEntry] = []
    @Published private(set) var rememberMinutes: Int
    @Published private(set) var launchAtLogin: Bool
    @Published private(set) var allowGitFetches: Bool

    private let defaults: UserDefaults
    private let cache: ApprovalCache
    private let requestLog = RequestLog(capacity: 20)
    private var lockObserver: LockObserver?
    private var upstreamAvailable = true { didSet { updateStatus() } }
    private var listenFailed = false { didSet { updateStatus() } }
    /// Prompts currently showing; a counter in case two ever overlap.
    private var pendingPrompts = 0 { didSet { updateStatus() } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.rememberMinutesKey) as? Int
        let minutes = stored.flatMap { Self.rememberChoices.contains($0) ? $0 : nil } ?? 5
        rememberMinutes = minutes
        cache = ApprovalCache(duration: TimeInterval(minutes * 60))
        launchAtLogin = SMAppService.mainApp.status == .enabled
        allowGitFetches = defaults.object(forKey: Self.allowGitFetchesKey) as? Bool ?? true
        start()
    }

    func forgetAll() {
        cache.forgetAll()
    }

    func setRememberMinutes(_ minutes: Int) {
        guard Self.rememberChoices.contains(minutes) else { return }
        rememberMinutes = minutes
        cache.duration = TimeInterval(minutes * 60)
        defaults.set(minutes, forKey: Self.rememberMinutesKey)
        cache.forgetAll()
    }

    func setAllowGitFetches(_ allowed: Bool) {
        allowGitFetches = allowed
        defaults.set(allowed, forKey: Self.allowGitFetchesKey)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            logger.error("Launch at login change failed: \(error.localizedDescription, privacy: .public)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - Startup

    private func start() {
        _ = Paths.directory
        // Generate and store the Bitwarden socket name here, before the background export reads it.
        let bitwardenPath = Paths.bitwardenSocket().path
        DispatchQueue.global(qos: .utility).async {
            Paths.exportEnvironment()
        }

        let cache = self.cache
        lockObserver = LockObserver { cache.forgetAll() }

        let approver = TouchIDApprover { [weak self] pending in
            Self.onMain { [weak self] in
                guard let self else { return }
                pendingPrompts = max(0, pendingPrompts + (pending ? 1 : -1))
            }
        }
        let requestLog = self.requestLog
        let defaults = self.defaults
        let fetchKey = Self.allowGitFetchesKey
        let env = ProxyEnvironment(
            queue: ApprovalQueue(cache: cache, approver: approver, allowsGitFetch: {
                defaults.object(forKey: fetchKey) as? Bool ?? true
            }),
            keyNames: KeyNameStore(),
            describeHost: { HostDescriber.describe($0) },
            fingerprint: { HostDescriber.fingerprint($0) },
            openUpstream: { FDChannel(fd: try UnixSocket.connect(path: bitwardenPath)) },
            onDecision: { [weak self] context, decision in
                requestLog.append(LogEntry(date: Date(), app: context.requester.originatingApp,
                                           key: context.keyLabel, target: context.target.label,
                                           decision: decision))
                Self.onMain { [weak self] in self?.log = requestLog.entries }
            },
            onUpstream: { [weak self] available in
                Self.onMain { [weak self] in self?.upstreamAvailable = available }
            })

        startSocketCheck(path: bitwardenPath)

        let listener: Int32
        do {
            listener = try UnixSocket.listen(path: Paths.proxySocket.path)
        } catch {
            logger.error("Cannot listen on \(Paths.proxySocket.path, privacy: .public): \(String(describing: error), privacy: .public)")
            listenFailed = true
            return
        }
        let thread = Thread { Self.acceptLoop(listener: listener, env: env) }
        thread.name = "BitwardenSSHHelper.accept"
        thread.start()
    }

    /// Every 10 seconds, shows "socket missing" if the Bitwarden socket file is gone.
    private func startSocketCheck(path: String) {
        Task { [weak self] in
            while true {
                self?.upstreamAvailable = FileManager.default.fileExists(atPath: path)
                try? await Task.sleep(for: .seconds(10))
                if self == nil { return }
            }
        }
    }

    private func updateStatus() {
        let new: Status
        if pendingPrompts > 0 {
            new = .promptPending
        } else if listenFailed {
            new = .listenFailed
        } else if !upstreamAvailable {
            new = .socketMissing
        } else {
            new = .ok
        }
        if new != status { status = new }
    }

    /// Runs `body` on the main actor, in the order the calls were made.
    private nonisolated static func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
    }

    /// Accepts clients until the listener is gone; transient errors are logged and retried.
    private nonisolated static func acceptLoop(listener: Int32, env: ProxyEnvironment) {
        while true {
            let fd: Int32
            do {
                fd = try UnixSocket.accept(listener)
            } catch {
                let code = (error as? POSIXError)?.code
                if code == .EBADF || code == .EINVAL {
                    logger.error("Accept loop stopped: \(String(describing: error), privacy: .public)")
                    return
                }
                logger.error("accept failed, retrying: \(String(describing: error), privacy: .public)")
                if code == .EMFILE || code == .ENFILE { usleep(100_000) }
                continue
            }
            let requester = peerRequester(fd: fd)
            Task { await runProxySession(client: FDChannel(fd: fd), requester: requester, env: env) }
        }
    }
}
#endif
