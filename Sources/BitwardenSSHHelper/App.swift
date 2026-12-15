#if os(macOS)
import SwiftUI

/// Started from main.swift, so it carries no `@main`.
struct BitwardenSSHHelperApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: symbolName(model.status))
        }
        .menuBarExtraStyle(.menu)

        Window("Setup instructions", id: SetupView.windowID) {
            SetupView()
        }
        .windowResizability(.contentSize)
    }

    private func symbolName(_ status: AppModel.Status) -> String {
        switch status {
        case .ok: return "key.fill"
        case .socketMissing: return "key.slash"
        case .promptPending: return "key.radiowaves.forward.fill"
        }
    }
}
#endif
