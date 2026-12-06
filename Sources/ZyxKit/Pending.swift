import Foundation

/// A message the person sent that the conversation does not hold yet. kilod takes it at once and marks the turn as
/// working, but Claude Code writes it to the transcript a moment later (0.1 to 1.3 seconds, measured): until then
/// the phone shows it itself, so the person's words always come before Kilo's doing bubble.
public struct Pending: Equatable, Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        case sending
        /// kilod took it: it waits for the transcript.
        case sent
        case failed
    }

    public let id: String
    public let text: String
    /// How many pictures it carries, each shown as a bubble above the words.
    public let pictures: Int
    public var state: State
    /// The person's rows the conversation held when it was sent: a row of theirs not among them is this message.
    public let before: Set<String>
    /// When it was sent, in milliseconds since 1970: the time its rows show by until the conversation holds them.
    public let at: Double

    public init(id: String = UUID().uuidString, text: String, pictures: Int, state: State = .sending, before: Set<String>) {
        self.id = id
        self.text = text
        self.pictures = pictures
        self.state = state
        self.before = before
        at = Date().timeIntervalSince1970 * 1000
    }

    /// The person's rows in a conversation, by id.
    public static func theirs(_ messages: [RemoteMessage]) -> Set<String> {
        Set(messages.lazy.filter { $0.role == .user }.map(\.id))
    }

    /// The rows it shows as: its pictures, then its words, all the person's.
    public var rows: [RemoteMessage] {
        (0..<pictures).map { RemoteMessage(id: "\(id).p\($0)", role: .user, text: "", image: true, at: at) }
            + (text.isEmpty ? [] : [RemoteMessage(id: id, role: .user, text: text, at: at)])
    }

    /// The conversation's picture rows that hold `one`'s pictures, in order, once it holds them: its first new
    /// message of the person's after it was sent, so the phone shows the picture it sent with no fetch.
    public func held(in messages: [RemoteMessage]) -> [String] {
        guard pictures > 0, let start = messages.firstIndex(where: { $0.role == .user && !before.contains($0.id) }) else { return [] }
        return Array(messages[start...].prefix { $0.role == .user }.filter { $0.image == true }.map(\.id).prefix(pictures))
    }

    /// The ones the conversation does not hold yet. Each new message of the person's, in order, stands for the
    /// oldest one still sent; a failed one is never held, and stays until it is sent again or dropped.
    public static func waiting(_ pending: [Pending], in messages: [RemoteMessage]) -> [Pending] {
        var left = pending
        for one in pending where one.state != .failed {
            // The person's messages that came after this one was sent: each is one message, pictures and words.
            var arrived = 0
            var inRun = false
            for message in messages {
                let new = message.role == .user && !one.before.contains(message.id)
                if new && !inRun { arrived += 1 }
                inRun = new
            }
            // Sent earlier and not yet held when this one went (it saw no row of theirs the earlier one did not):
            // those take the first of the new messages.
            let earlier = pending.prefix { $0.id != one.id }.filter { earlier in
                earlier.state != .failed && one.before.subtracting(earlier.before).isEmpty
            }.count
            if arrived > earlier { left.removeAll { $0.id == one.id } }
        }
        return left
    }
}
