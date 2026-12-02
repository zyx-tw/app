import Foundation

/// What the system says of one running process: its name, its parent, its process group and the group in front
/// of its terminal.
struct Proc {
    let name: String
    let parent: Int32
    let group: Int32
    /// The process group in front of the process's terminal; the same as `group` when this one holds it.
    let front: Int32

    /// Nil when no process has this pid.
    init?(_ pid: Int32) {
        #if canImport(Darwin)
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        parent = info.kp_eproc.e_ppid
        group = info.kp_eproc.e_pgid
        front = info.kp_eproc.e_tpgid
        #else
        // /proc/<pid>/stat: "pid (name) state ppid pgrp session tty_nr tpgid ...". The name may hold spaces and
        // parentheses, so the fields are counted from the last ")".
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let open = stat.firstIndex(of: "("), let close = stat.lastIndex(of: ")") else { return nil }
        let fields = stat[stat.index(after: close)...].split(separator: " ")
        guard fields.count > 5, let parent = Int32(fields[1]), let group = Int32(fields[2]), let front = Int32(fields[5])
        else { return nil }
        name = String(stat[stat.index(after: open)..<close])
        self.parent = parent
        self.group = group
        self.front = front
        #endif
    }
}
