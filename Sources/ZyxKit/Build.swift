import Foundation
import Stamp

/// What this build is: the version in version.txt, the git commit and the build time, baked in by
/// `scripts/stamp.sh`. A build without it says "dev" and "unknown".
public enum Build {
    public static let version = String(cString: stamp_version())
    public static let commit = String(cString: stamp_commit())
    public static let built = String(cString: stamp_built())

    /// The three as kilod's socket answers `{"version": true}`.
    public static var answer: [String: String] { ["version": version, "commit": commit, "built": built] }

    /// One line: `0.3.0 (commit 1a2b3c4d5e6f, built 2026-12-21T08:00:00Z)`.
    public static var line: String { "\(version) (commit \(commit), built \(built))" }
}
