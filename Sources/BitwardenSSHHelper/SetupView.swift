import SwiftUI
import AppKit

struct SetupView: View {
    static let windowID = "setup"

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            CopyBlock(title: "Add to ~/.ssh/config",
                      text: "Host *\n    IdentityAgent ~/.bw-ssh-helper/agent.sock\n\n# Only for hosts you forward the agent to (e.g. sudo with your key)\nHost myserver\n    ForwardAgent ~/.bw-ssh-helper/agent.sock")
            CopyBlock(title: "Add to your shell profile (GUI apps get it automatically)",
                      text: "export SSH_AUTH_SOCK=~/.bw-ssh-helper/agent.sock")
            Text(verbatim: "In Bitwarden → Settings, set 'Ask for authorization when using SSH agent' to Never, enable Unlock with Touch ID, then quit and reopen Bitwarden once.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 520)
    }
}

private struct CopyBlock: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(.headline)
            HStack(alignment: .top) {
                Text(verbatim: text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                Button("Copy") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                }
            }
        }
    }
}
