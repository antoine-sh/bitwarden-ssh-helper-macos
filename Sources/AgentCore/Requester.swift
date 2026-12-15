import Foundation

public struct Requester: Equatable, Sendable {
    public var originatingApp: String
    public var chain: [String]

    public init(originatingApp: String, chain: [String]) {
        self.originatingApp = originatingApp
        self.chain = chain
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

/// `paths[0]` is the socket peer; the last entry is the process just below launchd.
public func makeRequester(ancestorPathsLeafFirst paths: [String]) -> Requester {
    guard let top = paths.last else {
        return Requester(originatingApp: "unknown", chain: ["unknown"])
    }
    guard let idx = paths.firstIndex(where: { $0.contains(".app/Contents/MacOS/") }) else {
        let name = basename(top)
        return Requester(originatingApp: name,
                         chain: displayChain(paths.dropLast(), leaf: paths.first, head: name))
    }
    let appName = paths[idx].split(separator: "/").first { $0.hasSuffix(".app") }
        .map { String($0.dropLast(4)) } ?? basename(paths[idx])
    return Requester(originatingApp: appName,
                     chain: displayChain(paths[..<idx], leaf: idx > 0 ? paths[0] : nil, head: appName))
}
