import Foundation
import ZyxKit

/// The Life page's 7 days (`LifeSummary`), made fresh at each read by `kilo-life --json` (installed beside kilod),
/// which reads kilo-places, kilo-motion and kilo-health the way they read themselves. It takes about a tenth of a
/// second, so nothing is kept: the page shows what kilo holds now. Nothing here logs a place or a number.
public enum LifeStore {
    static var command: String {
        ProcessInfo.processInfo.environment["KILO_LIFE"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/kilo-life").path
    }

    /// The JSON as `kilo-life` printed it, once it reads as a `LifeSummary`; nil when it failed or took over 10 seconds.
    public static func read() -> Data? {
        guard let data = Child.run(command, ["--json"], within: 10).flatMap({ $0.ok ? $0.output : nil }),
              (try? JSONDecoder().decode(LifeSummary.self, from: data)) != nil else { return nil }
        return data
    }
}
