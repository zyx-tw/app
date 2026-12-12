import Foundation

/// What the person had in front of them on the Mac: the app and its window title, from when to when. Kilo.app sends
/// them to kilod on the socket as `{"focus": [...]}`, and `kilo-day` sorts the time at the computer into kinds of
/// work. A title holds what the person reads (a mail's subject, a page's name), so it is kept like Health data:
/// on kilo alone, never in a log.
public struct FocusSpan: Codable, Equatable, Sendable {
    /// The app's name as the Dock shows it.
    public var app: String
    /// Its bundle identifier, when it has one.
    public var bundle: String?
    /// The focused window's title; nil when the app has no window in front or the title could not be read.
    public var title: String?
    /// Seconds since 1970.
    public var start: Double
    public var end: Double

    public init(app: String, bundle: String?, title: String?, start: Double, end: Double) {
        self.app = app
        self.bundle = bundle
        self.title = title
        self.start = start
        self.end = end
    }

    /// The longest title kept: past it a title is cut.
    public static let titleMost = 200

    /// The most spans one report holds.
    public static let most = 500

    public var valid: Bool {
        Self.fits(app, 1...100) && (bundle.map { Self.fits($0, 1...200) } ?? true)
            && (title.map { Self.fits($0, 0...Self.titleMost) } ?? true)
            && HealthSample.isTime(start) && HealthSample.isTime(end) && start <= end && end - start <= 86_400
    }

    private static func fits(_ text: String, _ length: ClosedRange<Int>) -> Bool {
        length.contains(text.count) && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// A title as it is kept: control characters taken out, cut at `titleMost`.
    public static func clean(_ title: String?) -> String? {
        guard let title else { return nil }
        let plain = String(String.UnicodeScalarView(title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? nil : String(plain.prefix(titleMost))
    }

    /// A report kilod takes: 1 to `most` spans, each valid.
    public static func valid(_ spans: [FocusSpan]) -> Bool {
        (1...most).contains(spans.count) && spans.allSatisfy(\.valid)
    }
}
