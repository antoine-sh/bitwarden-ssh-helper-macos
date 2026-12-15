import Foundation

public struct Requester: Equatable, Sendable {
    public var originatingApp: String
    public var chain: [String]
    /// The peer is `ssh` running `git-upload-pack`, i.e. a git fetch.
    public var isGitFetch: Bool

    public init(originatingApp: String, chain: [String], isGitFetch: Bool = false) {
        self.originatingApp = originatingApp
        self.chain = chain
        self.isGitFetch = isGitFetch
    }
}

private func basename(_ path: String) -> String {
    path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? path
}

private let hiddenInChain: Set<String> = ["login", "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh"]

/// Intermediate processes (leaf first) worth showing, in top-down order; keeps the leaf if nothing else remains.
private func displayChain(_ intermediates: ArraySlice<String>, leaf: String?, head: String) -> [String] {
    var shown = intermediates.filter { !hiddenInChain.contains(basename($0)) }.map(basename)
    if shown.isEmpty, let leaf, basename(leaf) != head { shown = [basename(leaf)] }
    return [head] + shown.reversed()
}

/// True for the command line git runs to fetch over SSH: `ssh … host "git-upload-pack '<repo>'"`.
public func isGitFetch(arguments: [String]) -> Bool {
    guard arguments.count >= 2, let first = arguments.first, let last = arguments.last else { return false }
    return basename(first) == "ssh" && last.hasPrefix("git-upload-pack ")
}

/// `paths[0]` is the socket peer; the last entry is the process just below launchd.
/// `peerArguments` is the socket peer's argv.
public func makeRequester(ancestorPathsLeafFirst paths: [String], peerArguments: [String] = []) -> Requester {
    let fetch = isGitFetch(arguments: peerArguments)
    guard let top = paths.last else {
        return Requester(originatingApp: "unknown", chain: ["unknown"], isGitFetch: fetch)
    }
    guard let idx = paths.firstIndex(where: { $0.contains(".app/Contents/MacOS/") }) else {
        let name = basename(top)
        return Requester(originatingApp: name,
                         chain: displayChain(paths.dropLast(), leaf: paths.first, head: name), isGitFetch: fetch)
    }
    let appName = paths[idx].split(separator: "/").first { $0.hasSuffix(".app") }
        .map { String($0.dropLast(4)) } ?? basename(paths[idx])
    return Requester(originatingApp: appName,
                     chain: displayChain(paths[..<idx], leaf: idx > 0 ? paths[0] : nil, head: appName),
                     isGitFetch: fetch)
}
