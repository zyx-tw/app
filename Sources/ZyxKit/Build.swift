import Foundation
import Stamp

/// What this build is: the version in version.txt, the git commit and the build time, baked in by
/// `scripts/stamp.sh`. A build without it says "dev" and "unknown".
public enum Build {
    public static let version = String(cString: stamp_version())
    public static let commit = String(cString: stamp_commit())
    public static let built = String(cString: stamp_built())

    /// The wire between kilod and Kilo.app, `v1` and on: raised only by a change that is known to break a client or a
    /// kilod built before it (README, "Versions"). Any 2 builds with the same number are expected to work together.
    public static let wire = 1

    /// What kilod's socket answers `{"version": true}`.
    public static var answer: [String: String] {
        ["version": version, "commit": commit, "built": built, "wire": "\(wire)"]
    }

    /// One line: `0.3.0 (commit 1a2b3c4d5e6f, built 2026-12-21T08:00:00Z)`.
    public static var line: String { "\(version) (commit \(commit), built \(built))" }

    /// The warning when kilod's answer to `{"version": true}` says it is known not to work with this build, else nil.
    /// A kilod built before the wire number answers none: it speaks `v1`.
    public static func mismatch(kilod: [String: Any]?, wire: Int = Build.wire) -> String? {
        guard let kilod, kilod["version"] is String else { return nil }
        let theirs = (kilod["wire"] as? String).flatMap(Int.init) ?? 1
        guard theirs != wire else { return nil }
        let older = theirs < wire ? "kilod" : "Kilo.app"
        return "kilod speaks wire v\(theirs), Kilo.app v\(wire): \(older) is too old. Update both from the same commit."
    }
}
