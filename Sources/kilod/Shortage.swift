// What kilod does about its descriptors: it tells home of a leak long before the limit, and a listener that has none left
// for a caller does not stay down. Not in `main.swift`: a closure there belongs to the main thread, and Swift ends the
// program when a timer runs it on another.
#if os(Linux)
import Foundation
import Glibc
import RemoteHost
import ZyxKit

/// A listener that cannot take a connection. It says so at once and again when it hears; after a minute of it kilod
/// leaves, and systemd starts a new one, with no descriptor of the old one's: the tabs go on (issue #455: the phone
/// could not connect until a person restarted kilod, while systemd saw nothing wrong).
final class Deaf: @unchecked Sendable {
    /// No descriptor or memory is left for the connection, which still waits: the listening socket itself is fine.
    static let full: Set<Int32> = [EMFILE, ENFILE, ENOBUFS, ENOMEM]
    /// How long, in seconds; a check's kilod may wait less.
    static let most = RemoteServer.checks("KILO_DEAF_MOST").flatMap(TimeInterval.init) ?? 60
    private let name: String
    /// The first failure and the last of this time.
    private var time: (first: TimeInterval, last: TimeInterval)?

    init(_ name: String) { self.name = name }

    func failed(_ error: Int32) {
        let now = ProcessInfo.processInfo.systemUptime
        // Each failure is tried again within seconds: a longer quiet is an `accept` that waits for a caller, as it
        // should, so this failure is a new one.
        guard let time, now - time.last < 15 else {
            time = (now, now)
            say("\(name): CANNOT TAKE CONNECTIONS: \(String(cString: strerror(error))); trying again, leaving after \(Int(Self.most)) s")
            return
        }
        self.time?.last = now
        guard now - time.first >= Self.most else { return }
        say("\(name): took no connection for \(Int(now - time.first)) s; leaving, so that systemd starts a new kilod")
        exit(1)
    }

    func hears() {
        guard let time else { return }
        self.time = nil
        say("\(name): takes connections again; it could not for \(Int(time.last - time.first)) s")
    }
}

/// Half of the descriptors in use is a leak: home hears of it once, and again only after it was well below.
final class LeakWatch: @unchecked Sendable {
    /// How often it counts, in seconds; a check's kilod may count sooner.
    private static let every = RemoteServer.checks("KILO_DESCRIPTORS_EVERY").flatMap(TimeInterval.init) ?? 60
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tw.zyx.remote.descriptors"))
    private var warned = false

    func start() {
        timer.schedule(deadline: .now() + Self.every, repeating: Self.every)
        timer.setEventHandler { [weak self] in self?.count() }
        timer.resume()
    }

    private func count() {
        let kinds = Descriptors.kinds(), limit = Descriptors.limit
        guard let words = Descriptors.warning(kinds, limit: limit) else {
            if kinds.values.reduce(0, +) * 5 < limit * 2 { warned = false }
            return
        }
        guard !warned else { return }
        // Not told is not done: the next round tries again.
        if case .failed = Headless.shared.notifyHome(words, from: "kilod") { return }
        warned = true
        say("descriptors: \(kinds.values.reduce(0, +)) of \(limit): \(Descriptors.top(kinds))")
    }
}
#endif
