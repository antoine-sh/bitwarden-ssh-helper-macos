import Foundation

private struct Entry {
    var marker: Substring?
    var hosts: Substring
    var key: Data?
}

private func entries(_ knownHosts: String) -> [Entry] {
    knownHosts.split(whereSeparator: \.isNewline).compactMap { line in
        var fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })[...]
        guard let first = fields.first, !first.hasPrefix("#") else { return nil }
        let marker = first.hasPrefix("@") ? fields.removeFirst() : nil
        guard fields.count >= 3 else { return nil }
        return Entry(marker: marker, hosts: fields[fields.startIndex],
                     key: Data(base64Encoded: String(fields[fields.startIndex + 2])))
    }
}

/// Finds a display name for a host key blob in the text of a known_hosts file.
///
/// For a host certificate: the first principal that a `@cert-authority` line for its CA covers,
/// if the certificate is valid at `now`; otherwise, like a plain key, the first name of a line
/// for the key it certifies. Hashed entries and names containing `*` or `?` are not shown.
/// A key or CA listed as `@revoked` gets no name.
public func knownHostName(for hostKey: Data, in knownHosts: String, now: Date = Date()) -> String? {
    let entries = entries(knownHosts)
    let certificate = Certificate(hostKey)
    let keys = certificate.map { [$0.publicKey, $0.signatureKey] } ?? [hostKey]
    if entries.contains(where: { $0.marker == "@revoked" && $0.key.map(keys.contains) == true }) { return nil }

    if let certificate, certificate.isValidHostCertificate(at: now) {
        for entry in entries where entry.marker == "@cert-authority" && entry.key == certificate.signatureKey {
            if let name = certificate.principals.first(where: { matchesHostPatterns($0, entry.hosts) }) {
                return name
            }
        }
    }
    let plain = certificate?.publicKey ?? hostKey
    for entry in entries where entry.marker == nil && !entry.hosts.hasPrefix("|") && entry.key == plain {
        for name in entry.hosts.split(separator: ",") where !name.contains("*") && !name.contains("?") {
            return displayName(String(name))
        }
    }
    return nil
}

/// OpenSSH's host pattern lists: comma-separated globs with `*` and `?`, ignoring case;
/// a matching `!` pattern vetoes the rest.
private func matchesHostPatterns(_ host: String, _ list: Substring) -> Bool {
    var matched = false
    for item in list.split(separator: ",") {
        let negated = item.hasPrefix("!")
        // shortcut: `[host]:port` matches on any port, as the port connected to is not known here.
        let pattern = hostPart(String(negated ? item.dropFirst() : item))
        if glob(Array(pattern.lowercased())[...], Array(host.lowercased())[...]) {
            if negated { return false }
            matched = true
        }
    }
    return matched
}

private func glob(_ pattern: ArraySlice<Character>, _ text: ArraySlice<Character>) -> Bool {
    guard let first = pattern.first else { return text.isEmpty }
    switch first {
    case "*": return glob(pattern.dropFirst(), text) || (!text.isEmpty && glob(pattern, text.dropFirst()))
    case "?": return !text.isEmpty && glob(pattern.dropFirst(), text.dropFirst())
    default: return text.first == first && glob(pattern.dropFirst(), text.dropFirst())
    }
}

/// `host` of `[host]:port` or `[host]`; other names as they are.
private func hostPart(_ name: String) -> String {
    guard name.hasPrefix("["), let close = name.firstIndex(of: "]") else { return name }
    return String(name[name.index(after: name.startIndex)..<close])
}

private func displayName(_ name: String) -> String {
    guard name.hasPrefix("["), let close = name.firstIndex(of: "]") else { return name }
    let host = name[name.index(after: name.startIndex)..<close]
    let rest = name[name.index(after: close)...]
    return rest.hasPrefix(":") ? "\(host)\(rest)" : String(host)
}
