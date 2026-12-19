import Foundation

/// How the zyx app in front hears of a new phone job within a second, with no push (issue #371).
///
/// A command on kilo queues its job, then asks kilod for a wake (`{"wake": true}` on the socket). The wake rings
/// this bell. The app in front holds `GET /wake?after=<n>` open; a ring answers it at once with the new count, and
/// the app takes every queue. Apple holds a background push for minutes when the app is not in front, so the push
/// is sent only when no app in front took the ring: `Socket` rings, waits `heard` seconds for a queue to be read
/// (`fetched`), and pushes otherwise.
public final class PhoneBell: @unchecked Sendable {
    public static let shared = PhoneBell()

    /// How long a held request waits before it answers with no ring: under the phone's own 35 seconds.
    public static let hold: TimeInterval = 25
    /// How long a ring waits for the app in front to read a queue before the push goes after all.
    public static let heard: TimeInterval = 3

    private let lock = NSCondition()
    private var rings = 0
    private var reads = 0
    private var holding = 0
    /// When the last held request answered: the app asks again at once, so a moment between 2 is still listening.
    private var left = Date.distantPast

    public init() {}

    /// A new job waits: answers every held request.
    @discardableResult
    public func ring() -> Int {
        lock.lock()
        defer { lock.unlock() }
        rings += 1
        lock.broadcast()
        return rings
    }

    /// The count of rings so far, at once when it is past `after`, else when the next ring comes or `wait` passes.
    /// An `after` ahead of the count (kilod restarted since the app last heard it) answers at once.
    public func wait(after: Int, for wait: TimeInterval = PhoneBell.hold) -> Int {
        lock.lock()
        defer { lock.unlock() }
        if after != rings { return rings }
        holding += 1
        defer { holding -= 1; left = Date() }
        let until = Date().addingTimeInterval(wait)
        while rings == after, lock.wait(until: until) {}
        return rings
    }

    /// Whether an app in front holds a request now, or held one in the last 2 seconds.
    public var listening: Bool {
        lock.lock()
        defer { lock.unlock() }
        return holding > 0 || Date().timeIntervalSince(left) < 2
    }

    /// The phone read one of the queues.
    public func fetched() {
        lock.lock()
        defer { lock.unlock() }
        reads += 1
        lock.broadcast()
    }

    /// The count of queue reads so far.
    public var readCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return reads
    }

    /// Whether the phone read a queue after `count` within `wait` seconds.
    public func heard(after count: Int, within wait: TimeInterval = PhoneBell.heard) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let until = Date().addingTimeInterval(wait)
        while reads == count, lock.wait(until: until) {}
        return reads != count
    }
}
