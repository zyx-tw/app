import Foundation
import Testing
import ZyxKit
@testable import Desk

// 12-21 (#422): a tab with history, asleep on the host, opened blank on the Mac. A followed tab off screen that lost
// its connection tried again 3 seconds later even when it had rested meanwhile: it was followed again unseen, the
// next rest took its rows while it stayed followed, and showing it read nothing back. No spinner, no note.

/// kilod for a check: down until `up`, then each connection answers as kilod does for a tab with `count` messages.
private final class FakeKilod: @unchecked Sendable {
    private let lock = NSLock()
    private var isUp = false
    private var kept: [FileHandle] = []
    private var attachCount = 0
    let count: Int

    /// How many times a client attached.
    var attaches: Int { lock.lock(); defer { lock.unlock() }; return attachCount }
    private func attached() { lock.lock(); attachCount += 1; lock.unlock() }

    init(count: Int) { self.count = count }

    func up() { lock.lock(); isUp = true; lock.unlock() }

    func dial(_ host: String) -> FileHandle? {
        lock.lock(); defer { lock.unlock() }
        guard isUp else { return nil }
        var fds: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return nil }
        let theirs = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
        kept.append(theirs)
        let count = count
        Thread.detachNewThread { [self] in serve(theirs, count: count) }
        return FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
    }

    private func serve(_ handle: FileHandle, count: Int) {
        var got = Data()
        while !got.contains(0x0A) {
            let piece = handle.availableData
            if piece.isEmpty { return }
            got.append(piece)
        }
        guard let line = got.split(separator: 0x0A).first,
              let hello = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { return }
        if let id = hello["attach"] as? String {
            attached()
            // The tab is open, and its Claude Code does not run: it sleeps.
            let attached = ["type": "zyx_attached", "session_id": id, "running": false, "working": false] as [String: Any]
            try? handle.write(contentsOf: JSONSerialization.data(withJSONObject: attached) + Data([0x0A]))
            // The connection stays open, as kilod's does, until the client leaves.
            while !handle.availableData.isEmpty {}
        } else if hello["messages"] != nil {
            let messages = (0..<count).map { RemoteMessage(id: "m\($0)", role: $0 % 2 == 0 ? .user : .assistant, text: "Message \($0)") }
            let list = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(messages))) ?? []
            let answer: [String: Any] = ["messages": list, "uuids": []]
            try? handle.write(contentsOf: JSONSerialization.data(withJSONObject: answer) + Data([0x0A]))
        }
    }
}

@MainActor
@Suite(.serialized)
struct RestTests {
    /// Waits for `done`, at most `seconds`.
    private func wait(_ seconds: Double, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func aTabThatRestedWhileItsConnectionWasLostShowsItsHistoryWhenShown() async {
        let kilod = FakeKilod(count: 6)
        Kilod.fake = { kilod.dial($0) }
        defer { Kilod.fake = nil }
        let session = Session(UUID().uuidString.lowercased(), named: "Asleep", asleep: true)

        // Followed off screen, and the way to the host is lost: it tries again in 3 seconds.
        session.start()
        await wait(20) { session.rows.contains { $0.kind == .note } }
        #expect(session.quiet)

        // Quiet a while off screen, it rests and lets go of its rows; then the host is back.
        session.rest(keep: false)
        kilod.up()
        // Before the fix, the try 3 seconds later followed the resting tab again and read its rows; with it, nothing
        // comes. The other suites' connections may hold the threads a while on CI, so it waits on what happens.
        await wait(12) { kilod.attaches > 0 && session.rows.count >= 6 }
        // The rests that follow, as `restQuiet` makes them every 30 seconds.
        session.rest(keep: false)

        // Shown: it reads its history back, without anything sent.
        session.wake()
        await wait(30) { session.rows.count >= 6 }
        #expect(session.rows.map(\.text) == (0..<6).map { "Message \($0)" })
        session.stop()
    }

    @Test func aTabShownAgainAfterItRestedReadsItsHistory() async {
        let kilod = FakeKilod(count: 4)
        kilod.up()
        Kilod.fake = { kilod.dial($0) }
        defer { Kilod.fake = nil }
        let session = Session(UUID().uuidString.lowercased(), named: "Asleep", asleep: true)

        session.wake()
        await wait(30) { session.rows.count >= 4 }
        #expect(session.rows.count == 4)
        session.rest(keep: false)
        #expect(session.rows.isEmpty)
        session.wake()
        await wait(30) { session.rows.count >= 4 }
        #expect(session.rows.map(\.text) == (0..<4).map { "Message \($0)" })
        session.stop()
    }
}
