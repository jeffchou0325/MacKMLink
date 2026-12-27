import Darwin

// A fresh kernel snapshot per file frame. Never cache an absence or read argv.
// Keep the independent pgrep checks at startup, periodically and on exit.
enum FileFrameGuard {
    enum Failure: Error { case unavailable, incomplete }
    typealias Query = (UnsafeMutableRawPointer?, inout Int) -> Int32

    static func check() throws {
        try inspect { buffer, size in
            var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
            return sysctl(&mib, 4, buffer, &size, nil, 0)
        }
    }

    static func inspect(_ query: Query) throws {
        let stride = MemoryLayout<kinfo_proc>.stride
        var required = 0
        guard query(nil, &required) == 0, required >= stride,
              required <= Int.max - 32 * stride else { throw Failure.unavailable }
        // Allow for new processes between the sizing query and the snapshot.
        let capacity = required + 32 * stride
        guard let storage = malloc(capacity) else { throw Failure.unavailable }
        defer { free(storage) }
        var used = capacity
        guard query(storage, &used) == 0 else { throw Failure.unavailable }
        guard used > 0, used <= capacity, used % stride == 0 else { throw Failure.incomplete }

        let rows = storage.bindMemory(to: kinfo_proc.self, capacity: used / stride)
        let ownPID = getpid()
        var sawSelf = false
        for i in 0..<(used / stride) {
            if rows[i].kp_proc.p_pid == ownPID { sawSelf = true }
            try withUnsafeBytes(of: &rows[i].kp_proc.p_comm) { raw in
                guard let p = raw.baseAddress, memchr(p, 0, raw.count) != nil else { throw Failure.incomplete }
                let name = p.assumingMemoryBound(to: CChar.self)
                if strcasecmp(name, "U3MacKMLink") == 0 ||
                   strcasecmp(name, "U3MacKMLinkShell") == 0 ||
                   strcasecmp(name, "GoBridgeDemonU3") == 0 {
                    throw TrialError.vendorActive
                }
            }
        }
        guard sawSelf else { throw Failure.incomplete }
    }
}
