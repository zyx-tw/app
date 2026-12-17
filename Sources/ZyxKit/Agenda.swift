import Foundation

/// The person's reminders and calendar on the iPhone (EventKit), for Kilo. Kilo runs `kilo-agenda`, which queues an
/// `AgendaJob` on kilo; the zyx app takes the queue with `GET /agenda` (`AgendaQueue`), does each job on the phone and
/// answers with `POST /agenda` (`AgendaResults`). kilod wakes the app with a background push when a job is queued, and
/// the app also takes the queue whenever it comes to the front.
///
/// A job lists, adds or edits (completing a reminder is an edit). There is no delete: Kilo asks the person to delete.
/// A job runs once: the app keeps the item each `add` made, so an add handed twice makes one item, and an edit names
/// the item's last change as Kilo saw it (`seen`), so it never writes over a change made on the phone since.
public struct AgendaJob: Codable, Equatable, Sendable {
    public var id: String
    public var kind: AgendaKind
    public var op: AgendaOp
    /// After this (seconds since 1970) the job is no longer handed out: a list is worth little later, a write may
    /// surprise the person.
    public var until: Double
    /// `list`: the window, in seconds since 1970. Events in it; reminders due in it, or with no due date.
    public var from: Double?
    public var to: Double?
    /// `list` of reminders: the completed ones in the window too.
    public var completed: Bool?
    /// `edit`: the item, by the id a list gave (`AgendaItem.id`).
    public var item: String?
    /// `edit`: the item's last change as Kilo saw it (`AgendaItem.modified`).
    public var seen: Double?
    /// `add` and `edit`: what to set.
    public var fields: AgendaFields?
    /// `edit`: what to empty.
    public var clear: [AgendaField]?

    public init(id: String, kind: AgendaKind, op: AgendaOp, until: Double, from: Double? = nil, to: Double? = nil,
                completed: Bool? = nil, item: String? = nil, seen: Double? = nil, fields: AgendaFields? = nil,
                clear: [AgendaField]? = nil) {
        self.id = id
        self.kind = kind
        self.op = op
        self.until = until
        self.from = from
        self.to = to
        self.completed = completed
        self.item = item
        self.seen = seen
        self.fields = fields
        self.clear = clear
    }

    /// Whether the app may run it: each op carries what it needs and nothing of another op's.
    public var valid: Bool {
        guard UUID(uuidString: id) != nil, Agenda.isTime(until) else { return false }
        switch op {
        case .list:
            guard let from, let to, Agenda.isTime(from), Agenda.isTime(to), from < to, to - from <= Agenda.longest,
                  item == nil, seen == nil, fields == nil, clear == nil else { return false }
            return kind == .reminder || completed == nil
        case .add:
            guard from == nil, to == nil, completed == nil, item == nil, seen == nil, clear == nil,
                  let fields, fields.valid(for: kind), let title = fields.title, !title.isEmpty else { return false }
            if kind == .event { return fields.start != nil && fields.end != nil && fields.completed == nil }
            return true
        case .edit:
            guard from == nil, to == nil, completed == nil, let item, Agenda.isItem(item) else { return false }
            if let seen, !Agenda.isTime(seen) { return false }
            let clear = clear ?? []
            guard Set(clear).count == clear.count, clear.allSatisfy({ $0.clearable(for: kind) }) else { return false }
            let fields = fields ?? AgendaFields()
            guard fields.valid(for: kind), fields != AgendaFields() || !clear.isEmpty else { return false }
            // A title is never emptied, and a field is either set or cleared.
            if let title = fields.title, title.isEmpty { return false }
            return clear.allSatisfy { !fields.sets($0) }
        }
    }
}

public enum AgendaKind: String, Codable, Sendable, CaseIterable {
    case reminder, event
}

public enum AgendaOp: String, Codable, Sendable {
    case list, add, edit
}

/// What `add` and `edit` set. Times are seconds since 1970. `allDay` makes an event all-day, and a reminder's `due`
/// a day with no time.
public struct AgendaFields: Codable, Equatable, Sendable {
    public var title: String?
    public var notes: String?
    public var location: String?
    /// The list (reminders) or calendar (events) by its title; nil keeps it, or for `add` takes the default one.
    public var list: String?
    public var start: Double?
    public var end: Double?
    public var due: Double?
    public var allDay: Bool?
    public var completed: Bool?

    public init(title: String? = nil, notes: String? = nil, location: String? = nil, list: String? = nil,
                start: Double? = nil, end: Double? = nil, due: Double? = nil, allDay: Bool? = nil, completed: Bool? = nil) {
        self.title = title
        self.notes = notes
        self.location = location
        self.list = list
        self.start = start
        self.end = end
        self.due = due
        self.allDay = allDay
        self.completed = completed
    }

    func valid(for kind: AgendaKind) -> Bool {
        if let title, !(title.isEmpty || Agenda.isLine(title, most: 200)) { return false }
        if let list, !Agenda.isLine(list, most: 100) { return false }
        if let location, !Agenda.isLine(location, most: 200) { return false }
        if let notes, notes.count > 2000 || notes.unicodeScalars.contains(where: { $0.value == 0 }) { return false }
        for time in [start, end, due] { if let time, !Agenda.isTime(time) { return false } }
        switch kind {
        case .reminder:
            return start == nil && end == nil
        case .event:
            guard due == nil, completed == nil else { return false }
            if let start, let end, end < start { return false }
            return true
        }
    }

    func sets(_ field: AgendaField) -> Bool {
        switch field {
        case .notes: notes != nil
        case .location: location != nil
        case .due: due != nil
        }
    }
}

/// What an `edit` may empty.
public enum AgendaField: String, Codable, Sendable {
    case notes, location, due

    func clearable(for kind: AgendaKind) -> Bool { kind == .reminder || self != .due }
}

/// `GET /agenda`: the jobs not yet done, oldest first.
public struct AgendaQueue: Codable, Equatable, Sendable {
    public var jobs: [AgendaJob]
    public init(jobs: [AgendaJob]) { self.jobs = jobs }
    public static let most = 20
}

/// One reminder or event as the phone has it. `id` is EventKit's `calendarItemIdentifier`; an event that repeats lists
/// each occurrence with the same id and `recurring`, and the app does not edit it (change it in Calendar).
public struct AgendaItem: Codable, Equatable, Sendable {
    public var id: String
    public var kind: AgendaKind
    public var title: String
    public var list: String
    public var start: Double?
    public var end: Double?
    public var due: Double?
    public var allDay: Bool?
    public var completed: Bool?
    public var completedAt: Double?
    public var notes: String?
    public var location: String?
    public var recurring: Bool?
    /// The item's last change (`lastModifiedDate`), which an `edit` names back as `seen`.
    public var modified: Double?

    public init(id: String, kind: AgendaKind, title: String, list: String, start: Double? = nil, end: Double? = nil,
                due: Double? = nil, allDay: Bool? = nil, completed: Bool? = nil, completedAt: Double? = nil,
                notes: String? = nil, location: String? = nil, recurring: Bool? = nil, modified: Double? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.list = list
        self.start = start
        self.end = end
        self.due = due
        self.allDay = allDay
        self.completed = completed
        self.completedAt = completedAt
        self.notes = notes
        self.location = location
        self.recurring = recurring
        self.modified = modified
    }
}

/// A list of reminders or a calendar, by its title.
public struct AgendaList: Codable, Equatable, Sendable {
    public var title: String
    public var kind: AgendaKind
    public var writable: Bool
    public var isDefault: Bool?

    public init(title: String, kind: AgendaKind, writable: Bool, isDefault: Bool? = nil) {
        self.title = title
        self.kind = kind
        self.writable = writable
        self.isDefault = isDefault
    }
}

/// Why a job was not done. A fixed word, so no title or place reaches kilod's log through an error.
public enum AgendaError: String, Codable, Sendable {
    /// The person has not allowed it, or turned it off in Settings.
    case notAllowed = "not_allowed"
    case notFound = "not_found"
    /// The item changed on the phone after Kilo listed it: list again.
    case changed
    /// An event that repeats: change it in Calendar.
    case recurring
    /// No list or calendar by that title that may be written.
    case noList = "no_list"
    case invalid
    /// EventKit refused the save.
    case refused
}

/// What the app did with one job: `ok`, with the items and lists a `list` read or the item an `add` or `edit` left.
public struct AgendaDone: Codable, Equatable, Sendable {
    public var job: String
    public var ok: Bool
    public var error: AgendaError?
    public var items: [AgendaItem]?
    public var lists: [AgendaList]?

    public init(job: String, ok: Bool, error: AgendaError? = nil, items: [AgendaItem]? = nil, lists: [AgendaList]? = nil) {
        self.job = job
        self.ok = ok
        self.error = error
        self.items = items
        self.lists = lists
    }

    var valid: Bool {
        UUID(uuidString: job) != nil && ok == (error == nil)
            && (items?.count ?? 0) <= Agenda.mostItems && (lists?.count ?? 0) <= 200
    }
}

/// `POST /agenda`, which may be longer than a typed message (`AgendaResults.limit`): a list of a month's events.
public struct AgendaResults: Codable, Equatable, Sendable {
    public var done: [AgendaDone]
    public init(done: [AgendaDone]) { self.done = done }
    public var valid: Bool { (1...AgendaQueue.most).contains(done.count) && done.allSatisfy(\.valid) }
    public static let limit = 2 * 1024 * 1024
}

public enum Agenda {
    /// The longest window a list reads: EventKit itself reads events 4 years at most.
    public static let longest: Double = 366 * 86_400
    /// The most items one job answers with.
    public static let mostItems = 1000

    static func isTime(_ time: Double) -> Bool { time.isFinite && time > 946_684_800 && time < 4_102_444_800 }

    /// EventKit's identifiers: no slash-free rule is promised, so only a length and printable characters.
    static func isItem(_ id: String) -> Bool {
        (1...200).contains(id.count) && id.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F }
    }

    static func isLine(_ text: String, most: Int) -> Bool {
        (1...most).contains(text.count) && !text.allSatisfy(\.isWhitespace)
            && text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}
