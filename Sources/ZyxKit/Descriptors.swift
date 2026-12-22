import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The descriptors this process holds, from `/proc/self/fd`: what a leak shows in, long before the limit.
public enum Descriptors {
    #if canImport(Glibc)
    /// How many of each kind: `pipe`, `socket`, `anon_inode` and `file`. Empty when it cannot be read.
    public static func kinds() -> [String: Int] {
        var found: [String: Int] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd")) ?? [] {
            // The one that reads the folder is gone by now.
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/fd/\(name)") else { continue }
            found[target.hasPrefix("/") ? "file" : String(target.prefix { $0 != ":" }), default: 0] += 1
        }
        return found
    }

    /// The most this process may hold: the soft limit, which `open` and `accept` go by.
    public static var limit: Int {
        var limit = rlimit()
        guard getrlimit(__rlimit_resource_t(UInt32(RLIMIT_NOFILE.rawValue)), &limit) == 0 else { return 0 }
        return Int(clamping: limit.rlim_cur)
    }
    #endif

    /// What home is told when `kinds` reach half of `limit`: nil below that. The largest kinds first, since they say what leaks.
    public static func warning(_ kinds: [String: Int], limit: Int) -> String? {
        let all = kinds.values.reduce(0, +)
        guard limit > 0, all * 2 >= limit else { return nil }
        return "kilod 開著 \(all) 個檔案描述元，已到上限 \(limit) 的一半(\(top(kinds)))。到上限時手機會連不上：查是哪一種在漲，重啟 kilo.service 可以先歸零。"
    }

    /// The 3 largest kinds with their counts.
    public static func top(_ kinds: [String: Int]) -> String {
        kinds.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(3).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }
}
