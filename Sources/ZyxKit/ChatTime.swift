import Foundation

/// The rhythm of a chat, as in Messages: a centered line with the time after a pause, and bubbles from the same
/// side close together while they come one right after another.
public enum ChatTime {
    /// A pause this long (milliseconds) brings a line with the time.
    public static let pause: Double = 15 * 60 * 1000
    /// Bubbles from the same side this close in time (milliseconds) sit close together.
    public static let together: Double = 3 * 60 * 1000

    /// What comes before a row.
    public enum Before: Equatable, Sendable {
        /// The first row: nothing above it.
        case first
        /// A line with this time (milliseconds since 1970), then the row.
        case time(Double)
        /// The same side, right after: a small gap.
        case close
        /// The other side, or a while later: a large gap.
        case apart
    }

    /// Who a row belongs to: the person, or Kilo. A mark in the conversation (`.note`) belongs to neither.
    public static func side(_ message: RemoteMessage) -> Bool? {
        switch message.role {
        case .user: true
        case .note: nil
        default: false
        }
    }

    /// What comes before each of `rows`, in order. A row with no time (a doing bubble, or a host that sends none)
    /// never brings a line, and sits close to the row above when it is on the same side.
    public static func before(_ rows: [RemoteMessage]) -> [Before] {
        var result: [Before] = []
        var last: Double?
        for (index, row) in rows.enumerated() {
            defer { if let at = row.at { last = at } }
            if let at = row.at, last.map({ at - $0 >= pause }) ?? true {
                result.append(.time(at))
                continue
            }
            guard index > 0 else { result.append(.first); continue }
            let previous = rows[index - 1]
            guard let mine = side(row), let theirs = side(previous), mine == theirs else { result.append(.apart); continue }
            if let at = row.at, let then = previous.at, at - then > together { result.append(.apart); continue }
            result.append(.close)
        }
        return result
    }

    /// The words of a time line, as Messages says them: 今天上午 10:32, 昨天下午 9:04, 星期三上午 10:32 within a
    /// week, 12月1日上午 10:32 this year, 2025年12月1日上午 10:32 before.
    public static func label(_ at: Double, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: at / 1000)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: date)
        let hour = parts.hour ?? 0
        let clock = (hour < 12 ? "上午" : "下午") + " \(hour % 12 == 0 ? 12 : hour % 12):" + String(format: "%02d", parts.minute ?? 0)
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
        let day: String
        switch days {
        case ..<1: day = "今天"
        case 1: day = "昨天"
        case 2..<7: day = "星期" + ["日", "一", "二", "三", "四", "五", "六"][((parts.weekday ?? 1) - 1) % 7]
        default:
            let thisYear = calendar.component(.year, from: now) == parts.year
            day = (thisYear ? "" : "\(parts.year ?? 0)年") + "\(parts.month ?? 0)月\(parts.day ?? 0)日"
        }
        return day + clock
    }
}
