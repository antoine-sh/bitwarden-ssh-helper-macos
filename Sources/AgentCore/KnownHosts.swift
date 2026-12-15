import Foundation

/// Finds a display name for a host key blob in the text of a known_hosts file.
/// Hashed entries, `@` marker lines and names containing `*` or `?` are ignored.
public func knownHostName(for hostKey: Data, in knownHosts: String) -> String? {
    for line in knownHosts.split(whereSeparator: \.isNewline) {
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard fields.count >= 3,
              !fields[0].hasPrefix("#"), !fields[0].hasPrefix("@"), !fields[0].hasPrefix("|"),
              Data(base64Encoded: String(fields[2])) == hostKey
        else { continue }
        for name in fields[0].split(separator: ",") where !name.contains("*") && !name.contains("?") {
            return displayName(String(name))
        }
    }
    return nil
}

private func displayName(_ name: String) -> String {
    guard name.hasPrefix("["), let close = name.firstIndex(of: "]") else { return name }
    let host = name[name.index(after: name.startIndex)..<close]
    let rest = name[name.index(after: close)...]
    return rest.hasPrefix(":") ? "\(host)\(rest)" : String(host)
}
