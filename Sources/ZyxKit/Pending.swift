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

    /// Made on the phone and sent with the message: kilod hands it to Claude Code as the message's `uuid`, and
    /// the conversation's row for it carries the same id. A send tried again carries it again, so kilod takes it
    /// once however many times it arrives.
    public let id: String
    public let text: String
    /// How many pictures it carries, each shown as a bubble above the words.
    public let pictures: Int
    public var state: State
    /// When it was sent, in milliseconds since 1970: the time its rows show by until the conversation holds them.
    public let at: Double

    public init(id: String = UUID().uuidString.lowercased(), text: String, pictures: Int, state: State = .sending) {
        self.id = id
        self.text = text
        self.pictures = pictures
        self.state = state
        at = Date().timeIntervalSince1970 * 1000
    }

    /// The rows it shows as: its pictures, then its words, all the person's.
    public var rows: [RemoteMessage] {
        (0..<pictures).map { RemoteMessage(id: "\(id).p\($0)", role: .user, text: "", image: true, at: at) }
            + (text.isEmpty ? [] : [RemoteMessage(id: id, role: .user, text: text, at: at)])
    }

    /// True when a row of the conversation is this message, or one of its blocks (`<id>.<n>`).
    public func owns(_ row: RemoteMessage) -> Bool {
        row.role == .user && (row.id.lowercased() == id || row.id.lowercased().hasPrefix(id + "."))
    }

    /// The conversation's picture rows that hold its pictures, in order, once it holds them, so the phone shows the
    /// picture it sent with no fetch.
    public func held(in messages: [RemoteMessage]) -> [String] {
        Array(messages.filter { owns($0) && $0.image == true }.map(\.id).prefix(pictures))
    }

    /// The ones the conversation does not hold yet: a message stays on screen until a row with its own id is
    /// there, so nothing else the conversation gains (a retry under another account, another client's message)
    /// stands for it, and nothing makes it vanish. A failed one stays until it is sent again or dropped, or the
    /// conversation shows it went after all (a send whose answer was lost on the way back). A slash
    /// command leaves no row of its own: it goes once kilod took it.
    public static func waiting(_ pending: [Pending], in messages: [RemoteMessage]) -> [Pending] {
        pending.filter { one in
            if one.state == .sent, one.text.hasPrefix("/"), one.pictures == 0 { return false }
            return !messages.contains(where: one.owns)
        }
    }

    /// How long kilod may take to show a message it took in the conversation before the phone calls it failed.
    public static let overdue: Double = 120_000

    /// The ones kilod took long ago that the conversation still does not hold by their id, as of `now`
    /// (milliseconds since 1970): they leave the outbox. kilod takes an id once, so sending one again never brings
    /// its row; the words are in the conversation under the id Claude Code gave them (a message taken before
    /// kilod kept both ids, or one taken into a running turn). None waits forever.
    public static func overdue(_ pending: [Pending], in messages: [RemoteMessage], now: Double) -> [Pending] {
        waiting(pending, in: messages).filter { $0.state == .sent && now - $0.at > overdue }
    }
}
