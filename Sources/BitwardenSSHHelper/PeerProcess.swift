#if os(macOS)
import Darwin
import AgentCore

/// Describes the process on the other end of an accepted Unix socket.
func peerRequester(fd: Int32) -> Requester {
    var pid: pid_t = 0
    var len = socklen_t(MemoryLayout<pid_t>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, pid > 0 else {
        return makeRequester(ancestorPathsLeafFirst: [])
    }
    var paths: [String] = []
    var current = pid
    var steps = 0
    while current > 1 && steps < 32 {
        if let path = executablePath(of: current) { paths.append(path) }
        guard let parent = parentPID(of: current) else { break }
        current = parent
        steps += 1
    }
    return makeRequester(ancestorPathsLeafFirst: paths, peerArguments: arguments(of: pid))
}

/// The process's argv, or `[]` if it cannot be read.
private func arguments(of pid: pid_t) -> [String] {
    var argMax: Int32 = 0
    var size = MemoryLayout<Int32>.size
    var maxMib: [Int32] = [CTL_KERN, KERN_ARGMAX]
    guard sysctl(&maxMib, u_int(maxMib.count), &argMax, &size, nil, 0) == 0, argMax > 0 else { return [] }
    var buffer = [UInt8](repeating: 0, count: Int(argMax))
    var length = buffer.count
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0 else { return [] }
    return parseProcArgs(Array(buffer[..<length]))
}

private func parentPID(of pid: pid_t) -> pid_t? {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    return info.kp_eproc.e_ppid
}

private func executablePath(of pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 4096)
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    return String(cString: buffer)
}
#endif
