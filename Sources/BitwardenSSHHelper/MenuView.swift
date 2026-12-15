#if os(macOS)
import SwiftUI
import AppKit
import AgentCore

struct MenuView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(verbatim: statusText)
        if !model.log.isEmpty {
            Divider()
            ForEach(Array(model.log.enumerated()), id: \.offset) { _, entry in
                Text(verbatim: Self.format(entry))
            }
        }
        Divider()
        Button("Forget all approvals") { model.forgetAll() }
        Menu("Remember approvals") {
            Picker(selection: Binding(get: { model.rememberMinutes },
                                      set: { model.setRememberMinutes($0) })) {
                Text("Off").tag(0)
                Text("1 min").tag(1)
                Text("5 min").tag(5)
                Text("15 min").tag(15)
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Toggle("Allow git fetches without Touch ID",
               isOn: Binding(get: { model.allowGitFetches }, set: { model.setAllowGitFetches($0) }))
        Button("Setup instructions…") {
            openWindow(id: SetupView.windowID)
            NSApp.activate()
        }
        Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin },
                                                set: { model.setLaunchAtLogin($0) }))
        Divider()
        Button("Quit") { NSApp.terminate(nil) }
    }

    private var statusText: String {
        switch model.status {
        case .ok: return "Ready"
        case .socketMissing: return "Bitwarden socket not found — restart Bitwarden"
        case .listenFailed: return "Cannot open agent socket ~/.bw-ssh-helper/agent.sock"
        case .promptPending: return "Waiting for approval…"
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func format(_ entry: LogEntry) -> String {
        let outcome: String
        switch entry.decision {
        case .approved: outcome = "✓ approved"
        case .remembered: outcome = "✓ remembered"
        case .denied: outcome = "✗ denied"
        case .fetch: outcome = "✓ fetch"
        }
        return "\(timeFormatter.string(from: entry.date))  \(entry.app)  \(entry.key) → \(entry.target)  \(outcome)"
    }
}
#endif
