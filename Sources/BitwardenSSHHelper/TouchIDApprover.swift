#if os(macOS)
import Foundation
import LocalAuthentication
import AgentCore

/// Asks for Touch ID (or the login password) once per call.
struct TouchIDApprover: Approver {
    let onPending: @Sendable (Bool) -> Void

    init(onPending: @escaping @Sendable (Bool) -> Void) {
        self.onPending = onPending
    }

    func approve(_ signContext: SignContext, reason: String) async -> Bool {
        if Task.isCancelled { return false }
        let box = ContextBox(LAContext())
        onPending(true)
        defer { onPending(false) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                box.context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
                    continuation.resume(returning: success && error == nil)
                }
            }
        } onCancel: {
            box.context.invalidate()
        }
    }
}

/// `LAContext` is thread-safe for `invalidate()`; this lets the cancel handler reach it.
private final class ContextBox: @unchecked Sendable {
    let context: LAContext
    init(_ context: LAContext) { self.context = context }
}
#endif
