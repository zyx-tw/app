import EventKit
import Foundation
import UIKit
import os

/// The person's reminders and calendar on this iPhone, for Kilo (`kilo-agenda` on kilo, `AgendaJob` on the wire).
/// The app takes kilod's queue when it comes to the front and when kilod's silent push wakes it, does each job with
/// EventKit, and answers. There is no screen and no delete.
///
/// The app asks for full access to reminders and to events only once Kilo has queued a job of that kind, and only in
/// front, where the system's sheet shows; in the background a job of a kind not yet asked waits for the next coming to
/// the front. Reminders and the calendar are protected until the first unlock after a restart (Apple Platform
/// Security, Data Protection classes), so a locked iPhone still does the jobs. Nothing here logs a title, a place or
/// an error's words: counts only.
actor EventKitAgenda {
    static let shared = EventKitAgenda()

    private static let log = Logger(subsystem: "tw.zyx.app", category: "agenda")
    /// The item each `add` made, by job id: an add handed twice answers with the first item.
    private static let addedKey = "agenda.added"

    private let store = EKEventStore()
    private var gate = Rerun()

    private static var available: Bool { !RemoteAPI.sample && RemoteAPI.pusher != nil }

    /// Takes the queue and answers each job it could do. `front`: the app is in front, where the system may ask.
    /// What it did, for the notification the extension leaves. A wake that comes while a take runs, or a full page,
    /// takes the queue again once it ends, so no job waits for the next wake.
    @discardableResult
    func take(front: Bool) async -> [PhoneDid] {
        guard Self.available, let api = RemoteAPI.pusher, gate.enter() else { return [] }
        var did: [PhoneDid] = []
        repeat { did += await takeOnce(api, front: front) } while gate.next()
        return did
    }

    private func takeOnce(_ api: RemoteAPI, front: Bool) async -> [PhoneDid] {
        guard let queue = await Rerun.read({ try await api.agenda() }), !queue.jobs.isEmpty else { return [] }
        var allowed: [AgendaKind: Bool] = [:]
        for kind in Set(queue.jobs.map(\.kind)) { allowed[kind] = await access(kind, front: front) }
        var done: [AgendaDone] = []
        for job in queue.jobs {
            guard job.valid else {
                done.append(AgendaDone(job: job.id, ok: false, error: .invalid))
                continue
            }
            switch allowed[job.kind] {
            case true?: done.append(fitted(run(job)))
            case false?: done.append(AgendaDone(job: job.id, ok: false, error: .notAllowed))
            case nil: continue  // Not asked yet: waits for the front.
            }
        }
        Self.log.info("agenda: \(done.filter(\.ok).count) done, \(done.filter { !$0.ok }.count) not, \(queue.jobs.count - done.count) left")
        guard !done.isEmpty else { return [] }
        do {
            try await api.agendaDone(AgendaResults(done: done))
        } catch {
            // kilod hands the jobs again: a list reads again, an add finds its item, an edit sets the same values.
            Self.log.error("agenda: kilod did not take the answers: \(error.localizedDescription)")
        }
        if queue.jobs.count == AgendaQueue.most, !done.isEmpty { gate.more() }
        let jobs = Dictionary(queue.jobs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return done.compactMap { answer in jobs[answer.job].map { Self.did($0, answer) } }
    }

    /// One answer as the notification counts it.
    private static func did(_ job: AgendaJob, _ answer: AgendaDone) -> PhoneDid {
        PhoneDid(job.kind == .reminder ? .reminders : .calendar, {
            switch job.op {
            case .list: .read
            case .add: .add
            case .edit: job.fields?.completed == true ? .finish : .change
            }
        }(), ok: answer.ok)
    }

    /// True with full access, false when refused, nil when the person was not asked yet and cannot be now.
    private func access(_ kind: AgendaKind, front: Bool) async -> Bool? {
        let type: EKEntityType = kind == .reminder ? .reminder : .event
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: return true
        case .notDetermined:
            guard front else { return nil }
            let granted: Bool
            switch kind {
            case .reminder: granted = (try? await store.requestFullAccessToReminders()) ?? false
            case .event: granted = (try? await store.requestFullAccessToEvents()) ?? false
            }
            // EventKit's documentation: a store asked before access was granted reads nothing until reset.
            if granted { store.reset() }
            return granted
        default: return false
        }
    }

    // MARK: - Jobs

    func run(_ job: AgendaJob) -> AgendaDone {
        switch job.op {
        case .list: return list(job)
        case .add: return add(job)
        case .edit: return edit(job)
        }
    }

    private func list(_ job: AgendaJob) -> AgendaDone {
        guard let from = job.from.map(Date.init(timeIntervalSince1970:)), let to = job.to.map(Date.init(timeIntervalSince1970:))
        else { return AgendaDone(job: job.id, ok: false, error: .invalid) }
        let type: EKEntityType = job.kind == .reminder ? .reminder : .event
        let lists = store.calendars(for: type).map { calendar in
            AgendaList(title: calendar.title, kind: job.kind, writable: calendar.allowsContentModifications,
                       isDefault: calendar == defaultCalendar(job.kind) ? true : nil)
        }
        var items: [AgendaItem]
        switch job.kind {
        case .event:
            items = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
                .sorted { $0.startDate < $1.startDate }.map(Self.item)
        case .reminder:
            // Every open reminder due before the end of the window, the overdue ones too, and those with no due date.
            items = reminders(store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: to, calendars: nil))
            if job.completed == true {
                items += reminders(store.predicateForCompletedReminders(withCompletionDateStarting: from, ending: to, calendars: nil))
            }
        }
        return AgendaDone(job: job.id, ok: true, items: Array(items.prefix(Agenda.mostItems)), lists: lists)
    }

    /// EventKit hands reminders on a queue of its own; the actor waits for them here.
    private func reminders(_ predicate: NSPredicate) -> [AgendaItem] {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var found: [AgendaItem] = []
        store.fetchReminders(matching: predicate) { reminders in
            found = (reminders ?? []).map(Self.item)
            done.signal()
        }
        done.wait()
        return found
    }

    private func add(_ job: AgendaJob) -> AgendaDone {
        guard let fields = job.fields else { return AgendaDone(job: job.id, ok: false, error: .invalid) }
        var added = UserDefaults.standard.dictionary(forKey: Self.addedKey) as? [String: String] ?? [:]
        if let made = added[job.id], let item = store.calendarItem(withIdentifier: made) {
            return AgendaDone(job: job.id, ok: true, items: [Self.item(item)])
        }
        let item: EKCalendarItem = job.kind == .reminder ? EKReminder(eventStore: store) : EKEvent(eventStore: store)
        guard let calendar = fields.list.map({ writable(job.kind, titled: $0) }) ?? defaultCalendar(job.kind)
        else { return AgendaDone(job: job.id, ok: false, error: .noList) }
        item.calendar = calendar
        if let error = apply(fields, clear: [], to: item) { return AgendaDone(job: job.id, ok: false, error: error) }
        guard save(item) else { return AgendaDone(job: job.id, ok: false, error: .refused) }
        added[job.id] = item.calendarItemIdentifier
        // The last 200 adds: a job is handed out for a day at most.
        if added.count > 200 { added = Dictionary(uniqueKeysWithValues: added.sorted { $0.key < $1.key }.suffix(200).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(added, forKey: Self.addedKey)
        return AgendaDone(job: job.id, ok: true, items: [Self.item(item)])
    }

    private func edit(_ job: AgendaJob) -> AgendaDone {
        guard let id = job.item, let item = store.calendarItem(withIdentifier: id),
              (job.kind == .reminder) == (item is EKReminder)
        else { return AgendaDone(job: job.id, ok: false, error: .notFound) }
        if let event = item as? EKEvent, event.hasRecurrenceRules {
            return AgendaDone(job: job.id, ok: false, error: .recurring)
        }
        if let seen = job.seen, let modified = item.lastModifiedDate, abs(modified.timeIntervalSince1970 - seen) > 1 {
            return AgendaDone(job: job.id, ok: false, error: .changed)
        }
        guard item.calendar.allowsContentModifications else { return AgendaDone(job: job.id, ok: false, error: .noList) }
        var fields = job.fields ?? AgendaFields()
        if let title = fields.list {
            guard let calendar = writable(job.kind, titled: title) else { return AgendaDone(job: job.id, ok: false, error: .noList) }
            item.calendar = calendar
            fields.list = nil
        }
        if let error = apply(fields, clear: job.clear ?? [], to: item) { return AgendaDone(job: job.id, ok: false, error: error) }
        guard save(item) else { return AgendaDone(job: job.id, ok: false, error: .refused) }
        return AgendaDone(job: job.id, ok: true, items: [Self.item(item)])
    }

    /// Sets the fields on the item; an error when they do not fit it.
    private func apply(_ fields: AgendaFields, clear: [AgendaField], to item: EKCalendarItem) -> AgendaError? {
        if let title = fields.title { item.title = title }
        if let notes = fields.notes { item.notes = notes }
        if let location = fields.location { item.location = location }
        for field in clear {
            switch field {
            case .notes: item.notes = nil
            case .location: item.location = nil
            case .due: (item as? EKReminder)?.dueDateComponents = nil
            }
        }
        if let reminder = item as? EKReminder {
            if let due = fields.due {
                let units: Set<Calendar.Component> = fields.allDay == true
                    ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute, .timeZone]
                reminder.dueDateComponents = Calendar.current.dateComponents(units, from: Date(timeIntervalSince1970: due))
            }
            if let completed = fields.completed { reminder.isCompleted = completed }
        } else if let event = item as? EKEvent {
            let start = fields.start.map(Date.init(timeIntervalSince1970:))
            let end = fields.end.map(Date.init(timeIntervalSince1970:))
            if let start {
                // A new start alone keeps the event's length.
                let length = event.startDate.map { old in event.endDate.timeIntervalSince(old) } ?? 3600
                event.startDate = start
                if end == nil { event.endDate = start.addingTimeInterval(length) }
            }
            if let end { event.endDate = end }
            if let allDay = fields.allDay { event.isAllDay = allDay }
            guard event.startDate != nil, event.endDate != nil, event.endDate >= event.startDate else { return .invalid }
        }
        return nil
    }

    private func save(_ item: EKCalendarItem) -> Bool {
        do {
            if let event = item as? EKEvent {
                try store.save(event, span: .thisEvent, commit: true)
            } else if let reminder = item as? EKReminder {
                try store.save(reminder, commit: true)
            }
            return true
        } catch {
            Self.log.error("agenda: EventKit refused a save (\((error as NSError).domain) \((error as NSError).code))")
            store.reset()
            return false
        }
    }

    private func defaultCalendar(_ kind: AgendaKind) -> EKCalendar? {
        kind == .reminder ? store.defaultCalendarForNewReminders() : store.defaultCalendarForNewEvents
    }

    private func writable(_ kind: AgendaKind, titled title: String) -> EKCalendar? {
        store.calendars(for: kind == .reminder ? .reminder : .event)
            .first { $0.title == title && $0.allowsContentModifications }
    }

    /// Keeps an answer under what kilod reads: a long list drops its last items.
    private func fitted(_ done: AgendaDone) -> AgendaDone {
        var done = done
        let room = AgendaResults.limit / AgendaQueue.most
        while let items = done.items, items.count > 1, ((try? JSONEncoder().encode(done))?.count ?? 0) > room {
            done.items = Array(items.prefix(items.count * 3 / 4))
        }
        return done
    }

    private static func item(_ item: EKCalendarItem) -> AgendaItem {
        let seconds: (Date?) -> Double? = { $0?.timeIntervalSince1970 }
        var made = AgendaItem(id: item.calendarItemIdentifier, kind: item is EKReminder ? .reminder : .event,
                              title: item.title ?? "", list: item.calendar?.title ?? "",
                              // EventKit gives an emptied field back as "".
                              notes: item.notes.flatMap { $0.isEmpty ? nil : String($0.prefix(500)) },
                              location: item.location.flatMap { $0.isEmpty ? nil : $0 },
                              modified: seconds(item.lastModifiedDate))
        if let reminder = item as? EKReminder {
            if let due = reminder.dueDateComponents {
                made.due = seconds(Calendar.current.date(from: due))
                if due.hour == nil { made.allDay = true }
            }
            made.completed = reminder.isCompleted
            made.completedAt = seconds(reminder.completionDate)
            if reminder.hasRecurrenceRules { made.recurring = true }
        } else if let event = item as? EKEvent {
            made.start = seconds(event.startDate)
            made.end = seconds(event.endDate)
            if event.isAllDay { made.allDay = true }
            if event.hasRecurrenceRules { made.recurring = true }
        }
        return made
    }
}

#if DEBUG
/// `-agendaCheck YES` in a debug build, for the simulator: runs made-up jobs through the real EventKit, with the access
/// granted beforehand (`xcrun simctl privacy <device> grant reminders tw.zyx.app`, and `calendar`), and writes each
/// step's verdict to `agenda-check.json` in the app's documents. Nothing reaches kilod.
extension EventKitAgenda {
    static var checking: Bool { UserDefaults.standard.bool(forKey: "agendaCheck") }

    func check() async {
        var steps: [[String: String]] = []
        func step(_ name: String, _ ok: Bool, _ note: String = "") { steps.append(["step": name, "ok": ok ? "yes" : "no", "note": note]) }
        let now = Date().timeIntervalSince1970.rounded()
        func job(_ kind: AgendaKind, _ op: AgendaOp, from: Double? = nil, to: Double? = nil, item: String? = nil,
                 seen: Double? = nil, fields: AgendaFields? = nil, clear: [AgendaField]? = nil, id: String = UUID().uuidString) -> AgendaJob {
            AgendaJob(id: id, kind: kind, op: op, until: now + 600, from: from, to: to, item: item, seen: seen, fields: fields, clear: clear)
        }
        step("reminders allowed", EKEventStore.authorizationStatus(for: .reminder) == .fullAccess)
        step("events allowed", EKEventStore.authorizationStatus(for: .event) == .fullAccess)
        // A reminder: add (twice, one item), list, complete, a stale edit.
        let addID = UUID().uuidString
        let add = job(.reminder, .add, fields: AgendaFields(title: "test: 買牛奶", notes: "made up", due: now + 86_400), id: addID)
        let first = run(add), again = run(add)
        let reminder = first.items?.first
        step("add reminder", first.ok && reminder?.title == "test: 買牛奶" && reminder?.due != nil, first.error?.rawValue ?? "")
        step("an add handed twice makes one", again.items?.first?.id == reminder?.id)
        let listed = run(job(.reminder, .list, from: now - 86_400, to: now + 7 * 86_400))
        let mine = listed.items?.filter { $0.title == "test: 買牛奶" } ?? []
        step("list reminders", listed.ok && mine.count == 1 && !(listed.lists ?? []).isEmpty, "\(listed.items?.count ?? -1) items")
        if let reminder {
            let stale = run(job(.reminder, .edit, item: reminder.id, seen: (reminder.modified ?? now) - 3600, fields: AgendaFields(completed: true)))
            step("a stale edit is refused", stale.error == .changed)
            let done = run(job(.reminder, .edit, item: reminder.id, seen: mine.first?.modified, fields: AgendaFields(completed: true), clear: [.notes]))
            step("complete reminder", done.ok && done.items?.first?.completed == true && done.items?.first?.notes == nil,
                 done.error?.rawValue ?? "completed \(done.items?.first?.completed ?? false), notes \(done.items?.first?.notes ?? "none")")
            let open = run(job(.reminder, .list, from: now - 86_400, to: now + 7 * 86_400))
            step("a completed reminder leaves the open list", open.items?.contains { $0.id == reminder.id } == false)
            let closed = AgendaJob(id: UUID().uuidString, kind: .reminder, op: .list, until: now + 600, from: now - 86_400,
                                   to: now + 86_400, completed: true)
            step("and shows with --done", run(closed).items?.contains { $0.id == reminder.id } == true)
        }
        // An event: add, list, move, and a repeating one refused.
        let event = run(job(.event, .add, fields: AgendaFields(title: "test: 讀書會", location: "EC 517", start: now + 3600, end: now + 7200)))
        step("add event", event.ok, event.error?.rawValue ?? "")
        if let made = event.items?.first {
            let moved = run(job(.event, .edit, item: made.id, seen: made.modified, fields: AgendaFields(start: now + 10_800)))
            let item = moved.items?.first
            step("move event keeps its length", moved.ok && item?.start == now + 10_800 && item?.end == now + 14_400, moved.error?.rawValue ?? "")
            let events = run(job(.event, .list, from: now, to: now + 86_400))
            step("list events", events.items?.contains { $0.id == made.id && $0.location == "EC 517" } == true)
            if let ek = store.calendarItem(withIdentifier: made.id) as? EKEvent {
                ek.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: EKRecurrenceEnd(occurrenceCount: 3)))
                try? store.save(ek, span: .futureEvents, commit: true)
                let repeating = run(job(.event, .edit, item: made.id, fields: AgendaFields(title: "x")))
                step("a repeating event is refused", repeating.error == .recurring)
            }
        }
        step("a missing item", run(job(.reminder, .edit, item: "nope", fields: AgendaFields(completed: true))).error == .notFound)
        step("a list that is not there", run(job(.reminder, .add, fields: AgendaFields(title: "x", list: "沒有這個清單"))).error == .noList)
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? JSONSerialization.data(withJSONObject: steps, options: [.prettyPrinted])
            .write(to: folder.appendingPathComponent("agenda-check.json"))
    }
}
#endif
