import Foundation

/// One thing the phone did for Kilo in a batch: what kind, which act, whether it worked, and how many items it
/// touched (songs added, contacts filled). Made by each taker in the app; never holds a name, a number or a place.
public struct PhoneDid: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case contacts, reminders, calendar, photos, music, meals
    }

    public enum Act: Equatable, Sendable {
        /// Read only: a list, a search, a look.
        case read
        /// Added new items.
        case add
        /// Filled empty fields, or added beside what was there.
        case fill
        /// Changed what was there.
        case change
        /// Took back what Kilo added.
        case undo
        /// Marked a reminder done.
        case finish
        /// Made a new album or playlist.
        case make
        /// Put existing items into an album or playlist.
        case put
        case play
        case pause
    }

    public var kind: Kind
    public var act: Act
    public var ok: Bool
    public var count: Int

    public init(_ kind: Kind, _ act: Act, ok: Bool = true, count: Int = 1) {
        self.kind = kind
        self.act = act
        self.ok = ok
        self.count = max(1, count)
    }

    /// Whether this left anything changed on the phone.
    public var changes: Bool { ok && act != .read }
}

/// The quiet notification a batch of phone jobs leaves (issue #371): what Kilo did, in the person's words, one
/// notification a batch, in one thread a kind. A batch that only read is marked `fleeting`: the next batch and the
/// app in front take it away. The words never carry a contact's name, a health number or a place.
public struct PhoneNotice: Equatable, Sendable {
    public var title: String
    public var body: String
    /// The kind it is grouped under in Notification Center: `kilo-<kind>`.
    public var thread: String
    /// The SF Symbol of its kind, drawn as the notification's picture.
    public var symbol: String
    /// Only read: taken away once it is not news.
    public var fleeting: Bool

    public init(title: String, body: String, thread: String, symbol: String, fleeting: Bool) {
        self.title = title
        self.body = body
        self.thread = thread
        self.symbol = symbol
        self.fleeting = fleeting
    }

    /// The key in a notification's `userInfo` that marks a fleeting one.
    public static let fleetingKey = "kiloFleeting"

    /// Nil for an empty batch: nothing to say.
    public static func of(_ batch: [PhoneDid]) -> PhoneNotice? {
        guard !batch.isEmpty else { return nil }
        // The same act on the same kind is one line: "把 5 首歌加進播放清單", not 5.
        var lines: [(did: PhoneDid, words: String)] = []
        for did in batch where did.ok {
            if let at = lines.firstIndex(where: { $0.did.kind == did.kind && $0.did.act == did.act }) {
                lines[at].did.count += did.count
                lines[at].words = words(lines[at].did)
            } else {
                lines.append((did, words(did)))
            }
        }
        let failed = batch.filter { !$0.ok }.count
        // Changes first, the kind that changed most leading; reads after.
        let changed = lines.filter { $0.did.changes }.sorted { $0.did.count > $1.did.count }
        let read = lines.filter { !$0.did.changes }
        let ordered = changed + read
        let lead = ordered.first?.did ?? batch[0]
        var rest = ordered.dropFirst().map(\.words)
        if failed > 0 { rest.append("\(failed) 件沒做成，原因在 Kilo 那裡") }
        let title = ordered.first?.words ?? "\(failed) 件沒做成"
        return PhoneNotice(title: title, body: rest.joined(separator: "，也"), thread: "kilo-\(lead.kind.rawValue)",
                           symbol: symbol(lead.kind), fleeting: changed.isEmpty && failed == 0)
    }

    static func symbol(_ kind: PhoneDid.Kind) -> String {
        switch kind {
        case .contacts: "person.crop.circle"
        case .reminders: "checklist"
        case .calendar: "calendar"
        case .photos: "photo.on.rectangle"
        case .music: "music.note"
        case .meals: "fork.knife"
        }
    }

    /// One act in words. A count shows only above 1.
    static func words(_ did: PhoneDid) -> String {
        let n = did.count
        switch (did.kind, did.act) {
        case (.contacts, .read): return "查了通訊錄"
        case (.contacts, .add): return "新增了 \(n) 位聯絡人"
        case (.contacts, .fill): return n > 1 ? "幫 \(n) 位聯絡人補上資料" : "幫聯絡人補上資料"
        case (.contacts, .change): return n > 1 ? "更新了 \(n) 位聯絡人" : "更新了聯絡人"
        case (.contacts, .undo): return n > 1 ? "收回 \(n) 位剛加的聯絡人" : "收回剛加的聯絡人"
        case (.reminders, .read): return "看了提醒事項"
        case (.reminders, .add): return "新增了 \(n) 則提醒"
        case (.reminders, .finish): return n > 1 ? "完成了 \(n) 則提醒" : "把提醒標成完成"
        case (.reminders, _): return n > 1 ? "改了 \(n) 則提醒" : "改了提醒"
        case (.calendar, .read): return "看了行事曆"
        case (.calendar, .add): return n > 1 ? "排進 \(n) 個行程" : "排進一個行程"
        case (.calendar, _): return n > 1 ? "改了 \(n) 個行程" : "改了行程"
        case (.photos, .read): return "看了照片"
        case (.photos, .put): return n > 1 ? "把 \(n) 張照片加進相簿" : "把一張照片加進相簿"
        case (.photos, .make): return n > 1 ? "建了 \(n) 本相簿" : "建了一本相簿"
        case (.photos, _): return "整理了照片"
        case (.music, .read): return "看了音樂資料庫"
        case (.music, .put): return n > 1 ? "把 \(n) 首歌加進播放清單" : "把一首歌加進播放清單"
        case (.music, .make): return n > 1 ? "建了 \(n) 個播放清單" : "建了一個播放清單"
        case (.music, .play): return "開始播放音樂"
        case (.music, .pause): return "暫停了音樂"
        case (.music, _): return "整理了音樂"
        case (.meals, .read): return "看了飲食紀錄"
        case (.meals, .add): return n > 1 ? "記下 \(n) 餐" : "記下一餐"
        case (.meals, .undo): return n > 1 ? "刪掉 \(n) 筆餐點" : "刪掉一筆餐點"
        case (.meals, _): return n > 1 ? "更正了 \(n) 餐" : "更正了一餐"
        case (.contacts, _): return "整理了通訊錄"
        }
    }
}
