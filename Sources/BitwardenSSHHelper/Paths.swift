#if os(macOS)
import Foundation
import os

enum Paths {
    private static let log = Logger(subsystem: "local.bitwarden-ssh-helper", category: "Paths")

    /// `~/.bw-ssh-helper`, created with mode 0700 (and tightened to 0700 if it already exists).
    static let directory: URL = {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".bw-ssh-helper", isDirectory: true)
        do {
            if !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(
                    at: url, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch {
            log.error("Cannot prepare \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        return url
    }()

    static let proxySocket: URL = directory.appendingPathComponent("agent.sock")

    private static let socketNameKey = "bitwardenSocketName"

    /// `directory/<32 lowercase hex chars>.sock`; the name is generated once and stored in `defaults`.
    static func bitwardenSocket(defaults: UserDefaults = .standard) -> URL {
        let name: String
        if let stored = defaults.string(forKey: socketNameKey), isValidName(stored) {
            name = stored
        } else {
            var rng = SystemRandomNumberGenerator()
            name = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &rng)) }
                .joined()
            defaults.set(name, forKey: socketNameKey)
        }
        return directory.appendingPathComponent("\(name).sock")
    }

    private static func isValidName(_ s: String) -> Bool {
        s.count == 32 && s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// Sets `SSH_AUTH_SOCK` and `BITWARDEN_SSH_AUTH_SOCK` for apps launched from now on.
    static func exportEnvironment() {
        launchctlSetenv("SSH_AUTH_SOCK", proxySocket.path)
        launchctlSetenv("BITWARDEN_SSH_AUTH_SOCK", bitwardenSocket().path)
    }

    private static func launchctlSetenv(_ name: String, _ value: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["setenv", name, value]
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                log.error("launchctl setenv \(name, privacy: .public) exited with \(process.terminationStatus)")
            }
        } catch {
            log.error("launchctl setenv \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
