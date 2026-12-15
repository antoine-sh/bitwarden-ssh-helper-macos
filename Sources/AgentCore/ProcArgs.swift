import Foundation

/// Extracts argv from a macOS `KERN_PROCARGS2` buffer: an Int32 argc, the executable path,
/// NUL padding, then argc NUL-terminated strings (the environment follows and is ignored).
/// Returns `[]` if the buffer is malformed or truncated.
public func parseProcArgs(_ bytes: [UInt8]) -> [String] {
    let header = MemoryLayout<Int32>.size
    guard bytes.count > header else { return [] }
    let argc = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    guard argc > 0 else { return [] }
    var i = header
    while i < bytes.count && bytes[i] != 0 { i += 1 }  // executable path
    while i < bytes.count && bytes[i] == 0 { i += 1 }  // padding
    var args: [String] = []
    while args.count < argc {
        guard let end = bytes[i...].firstIndex(of: 0) else { return [] }
        args.append(String(decoding: bytes[i..<end], as: UTF8.self))
        i = end + 1
    }
    return args
}
