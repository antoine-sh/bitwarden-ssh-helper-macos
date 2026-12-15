#if os(macOS)
import AppKit

/// Calls `onLock` on the main queue when the screen locks or sleeps, the Mac sleeps,
/// or the user session is switched away from.
final class LockObserver {
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []

    init(onLock: @escaping () -> Void) {
        let handler = Handler(onLock)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspaceTokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                handler.fire()
            })
        }
        distributedTokens.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { _ in
            handler.fire()
        })
    }

    deinit {
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        for token in distributedTokens { DistributedNotificationCenter.default().removeObserver(token) }
    }
}

/// Notifications are delivered on the main queue only, so the closure is never called concurrently.
private final class Handler: @unchecked Sendable {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    func fire() { action() }
}
#endif
