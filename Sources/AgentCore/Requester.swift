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

/// `paths[0]` is the socket peer; the last entry is the process just below launchd.
public func makeRequester(ancestorPathsLeafFirst paths: [String]) -> Requester {
    guard let top = paths.last else {
        return Requester(originatingApp: "unknown", chain: ["unknown"])
    }
    guard let idx = paths.firstIndex(where: { $0.contains(".app/") }) else {
        let name = basename(top)
        return Requester(originatingApp: name, chain: [name] + paths.dropLast().reversed().map(basename))
    }
    let appName = paths[idx].split(separator: "/").first { $0.hasSuffix(".app") }
        .map { String($0.dropLast(4)) } ?? basename(paths[idx])
    return Requester(originatingApp: appName, chain: [appName] + paths[..<idx].reversed().map(basename))
}
