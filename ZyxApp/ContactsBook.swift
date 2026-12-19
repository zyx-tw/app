import Contacts
import Foundation
import MapKit
import os

/// The person's contacts on this iPhone, for Kilo (`kilo-contacts` on kilo, `ContactJob` on the wire). The app takes
/// kilod's queue when it comes to the front and when kilod's silent push wakes it, does each job with the Contacts
/// framework, and answers. There is no screen.
///
/// The app asks for access only once Kilo has queued a job, and only in front, where the system's sheet shows. With
/// limited access (iOS 18 on) every answer says so: a list sees only the contacts the person chose. The note is never
/// read or written: it needs an entitlement Apple must grant (`com.apple.developer.contacts.notes`), and asking for
/// its key without one fails the whole fetch. Every fetch uses `Self.keys` and nothing else, since reading a key that
/// was not fetched throws an exception Swift cannot catch. Nothing here logs a name, a number or an error's words.
actor ContactsBook {
    static let shared = ContactsBook()

    private static let log = Logger(subsystem: "tw.zyx.app", category: "contacts")
    /// The contact each `add` made, by job id: an add handed twice answers with the first, and only these may be
    /// deleted (the undo of an add).
    private static let addedKey = "contacts.added"

    private static var keys: [CNKeyDescriptor] { [
        CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey, CNContactMiddleNameKey,
        CNContactNicknameKey, CNContactOrganizationNameKey, CNContactDepartmentNameKey, CNContactJobTitleKey,
        CNContactBirthdayKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactUrlAddressesKey,
        CNContactSocialProfilesKey, CNContactPostalAddressesKey, CNContactImageDataAvailableKey,
    ].map { $0 as CNKeyDescriptor } }
    /// The keys and the picture itself: setting or emptying a photo needs it fetched, and it is too heavy for a list.
    private static var photoKeys: [CNKeyDescriptor] { keys + [CNContactImageDataKey as CNKeyDescriptor] }

    private let store = CNContactStore()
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
        guard let queue = await Rerun.read({ try await api.contacts() }), !queue.jobs.isEmpty else { return [] }
        let allowed = await access(front: front)
        guard let allowed else { return [] }  // Not asked yet: waits for the front.
        var done: [ContactDone] = []
        for job in queue.jobs {
            if !job.valid {
                done.append(ContactDone(job: job.id, ok: false, error: .invalid))
            } else if !allowed {
                done.append(ContactDone(job: job.id, ok: false, error: .notAllowed))
            } else {
                var answer = await run(job)
                if CNContactStore.authorizationStatus(for: .contacts) == .limited { answer.limited = true }
                done.append(answer)
            }
        }
        Self.log.info("contacts: \(done.filter(\.ok).count) done, \(done.filter { !$0.ok }.count) not")
        // One job an answer: a page of cards is long, and kilod takes up to `ContactResults.limit` a request.
        for answer in done {
            do {
                try await api.contactsDone(ContactResults(done: [answer]))
            } catch {
                // kilod hands the job again: a list reads again, an add finds its contact, a fill adds nothing twice.
                Self.log.error("contacts: kilod did not take an answer: \(error.localizedDescription)")
            }
        }
        if queue.jobs.count == ContactQueue.most, !done.isEmpty { gate.more() }
        let jobs = Dictionary(queue.jobs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return done.compactMap { answer in jobs[answer.job].map { Self.did($0, answer) } }
    }

    /// One answer as the notification counts it.
    private static func did(_ job: ContactJob, _ answer: ContactDone) -> PhoneDid {
        PhoneDid(.contacts, {
            switch job.op {
            case .list, .search, .get: .read
            case .add: .add
            case .fill: .fill
            case .change: .change
            case .delete: .undo
            }
        }(), ok: answer.ok)
    }

    /// True with access (full or limited), false when refused, nil when the person was not asked yet and cannot be now.
    private func access(front: Bool) async -> Bool? {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized, .limited: return true
        case .notDetermined:
            guard front else { return nil }
            return (try? await store.requestAccess(for: .contacts)) ?? false
        default: return false
        }
    }

    // MARK: - Jobs

    func run(_ job: ContactJob) async -> ContactDone {
        switch job.op {
        case .list: return list(job)
        case .search: return search(job)
        case .get: return await get(job)
        case .add: return add(job)
        case .fill: return write(job)
        case .change: return write(job)
        case .delete: return delete(job)
        }
    }

    private func list(_ job: ContactJob) -> ContactDone {
        let request = CNContactFetchRequest(keysToFetch: Self.keys)
        request.unifyResults = true
        request.sortOrder = .userDefault
        let offset = job.offset ?? 0, limit = job.limit ?? ContactBook.page
        var cards: [ContactCard] = []
        var total = 0, bytes = 0
        var next: Int?
        // A page stays well under what kilod takes: the rest goes as the next page.
        let room = ContactResults.limit / 2
        do {
            try store.enumerateContacts(with: request) { contact, _ in
                defer { total += 1 }
                guard total >= offset, next == nil else { return }
                guard cards.count < limit, bytes < room else { next = total; return }
                let card = Self.card(contact)
                bytes += (try? JSONEncoder().encode(card).count) ?? 0
                cards.append(card)
            }
        } catch {
            return ContactDone(job: job.id, ok: false, error: .notAllowed)
        }
        return ContactDone(job: job.id, ok: true, cards: cards, total: total, next: next)
    }

    private func search(_ job: ContactJob) -> ContactDone {
        guard let query = job.query?.trimmingCharacters(in: .whitespaces) else {
            return ContactDone(job: job.id, ok: false, error: .invalid)
        }
        var predicates = [CNContact.predicateForContacts(matchingName: query)]
        if query.contains("@") { predicates.append(CNContact.predicateForContacts(matchingEmailAddress: query)) }
        if ContactBook.digits(query).count >= 3 {
            predicates.append(CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: query)))
        }
        var found: [ContactCard] = []
        var ids = Set<String>()
        for predicate in predicates {
            for contact in (try? store.unifiedContacts(matching: predicate, keysToFetch: Self.keys)) ?? []
            where ids.insert(contact.identifier).inserted {
                found.append(Self.card(contact))
            }
        }
        // The phone predicate goes by the phone's region: `+886 912 …` misses `0912-…` on a phone set elsewhere.
        // The last 9 digits find both.
        if ContactBook.digits(query).count >= 7 {
            let wanted = Self.phoneKey(query)
            let request = CNContactFetchRequest(keysToFetch: Self.keys)
            request.unifyResults = true
            try? store.enumerateContacts(with: request) { contact, _ in
                if contact.phoneNumbers.contains(where: { Self.phoneKey($0.value.stringValue) == wanted }),
                   ids.insert(contact.identifier).inserted {
                    found.append(Self.card(contact))
                }
            }
        }
        return ContactDone(job: job.id, ok: true, cards: Array(found.prefix(ContactBook.page)), total: found.count)
    }

    private func get(_ job: ContactJob) async -> ContactDone {
        guard let id = job.item, let contact = fetch(id) else { return ContactDone(job: job.id, ok: false, error: .notFound) }
        var card = Self.card(contact)
        if job.geocode == true, let addresses = card.addresses {
            var placed: [ContactAddress] = []
            for address in addresses { placed.append(await Self.geocode(address)) }
            card.addresses = placed
        }
        return ContactDone(job: job.id, ok: true, cards: [card])
    }

    private func add(_ job: ContactJob) -> ContactDone {
        guard let fields = job.fields else { return ContactDone(job: job.id, ok: false, error: .invalid) }
        var added = UserDefaults.standard.dictionary(forKey: Self.addedKey) as? [String: String] ?? [:]
        if let made = added[job.id], let contact = fetch(made) {
            return ContactDone(job: job.id, ok: true, cards: [Self.card(contact)])
        }
        let contact = CNMutableContact()
        if let error = Self.fill(contact, with: fields, has: Self.card(contact), photo: false) {
            return ContactDone(job: job.id, ok: false, error: error)
        }
        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        guard save(request), let saved = fetch(contact.identifier) else {
            return ContactDone(job: job.id, ok: false, error: .refused)
        }
        added[job.id] = contact.identifier
        // The last 2000 adds: a batch of lab members may be long, and each may be undone.
        if added.count > 2000 {
            added = Dictionary(uniqueKeysWithValues: added.sorted { $0.key < $1.key }.suffix(2000).map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(added, forKey: Self.addedKey)
        return ContactDone(job: job.id, ok: true, cards: [Self.card(saved)])
    }

    /// `fill` and `change`: the card before, the card after, read again from the store.
    private func write(_ job: ContactJob) -> ContactDone {
        let photo = job.fields?.photo != nil || job.clear?.contains(.photo) == true
        guard let id = job.item, let contact = fetch(id, photo: photo) else { return ContactDone(job: job.id, ok: false, error: .notFound) }
        let before = Self.card(contact)
        let mutable = contact.mutableCopy() as! CNMutableContact
        switch job.op {
        case .fill:
            guard let fields = job.fields else { return ContactDone(job: job.id, ok: false, error: .invalid) }
            if let error = Self.fill(mutable, with: fields, has: before, photo: contact.imageDataAvailable) {
                return ContactDone(job: job.id, ok: false, error: error, before: before)
            }
        default:
            guard job.seen == before.digest else { return ContactDone(job: job.id, ok: false, error: .changed, before: before) }
            if let error = Self.change(mutable, job: job) { return ContactDone(job: job.id, ok: false, error: error, before: before) }
        }
        // Nothing new: no save, so the person's iCloud sees no write.
        guard Self.card(mutable).digest != before.digest || (job.fields?.photo != nil && !contact.imageDataAvailable)
                || job.clear?.contains(.photo) == true
        else { return ContactDone(job: job.id, ok: true, cards: [before], before: before) }
        let request = CNSaveRequest()
        request.update(mutable)
        guard save(request), let saved = fetch(id) else { return ContactDone(job: job.id, ok: false, error: .refused, before: before) }
        return ContactDone(job: job.id, ok: true, cards: [Self.card(saved)], before: before)
    }

    private func delete(_ job: ContactJob) -> ContactDone {
        let added = UserDefaults.standard.dictionary(forKey: Self.addedKey) as? [String: String] ?? [:]
        guard let id = job.item, let contact = fetch(id) else { return ContactDone(job: job.id, ok: false, error: .notFound) }
        guard added.values.contains(id) else { return ContactDone(job: job.id, ok: false, error: .notOurs) }
        let before = Self.card(contact)
        guard job.seen == before.digest else { return ContactDone(job: job.id, ok: false, error: .changed, before: before) }
        let request = CNSaveRequest()
        request.delete(contact.mutableCopy() as! CNMutableContact)
        guard save(request) else { return ContactDone(job: job.id, ok: false, error: .refused, before: before) }
        return ContactDone(job: job.id, ok: true, before: before)
    }

    private func fetch(_ id: String, photo: Bool = false) -> CNContact? {
        try? store.unifiedContact(withIdentifier: id, keysToFetch: photo ? Self.photoKeys : Self.keys)
    }

    private func save(_ request: CNSaveRequest) -> Bool {
        do {
            try store.execute(request)
            return true
        } catch {
            Self.log.error("contacts: the store refused a save (\((error as NSError).domain) \((error as NSError).code))")
            return false
        }
    }

    // MARK: - Fields

    /// Adds what the card lacks: an empty field gets its value, a value not there yet is added beside the others.
    /// A field that holds another value is `occupied`, and nothing is set.
    private static func fill(_ contact: CNMutableContact, with fields: ContactFields, has card: ContactCard,
                             photo: Bool) -> ContactError? {
        let now = card.fields
        for (field, value) in fields.singles {
            let old = now.singles[field]
            if let old, !same(old, value) { return .occupied }
        }
        if let birthday = fields.birthday, let old = now.birthday, old != birthday { return .occupied }
        for (field, value) in fields.singles where now.singles[field] == nil { set(contact, field, value) }
        if let birthday = fields.birthday, now.birthday == nil { contact.birthday = components(birthday) }
        addValues(contact, fields)
        if let photo64 = fields.photo, !photo, let data = Data(base64Encoded: photo64) { contact.imageData = data }
        return nil
    }

    /// Sets, adds, removes and empties, as the person agreed to.
    private static func change(_ contact: CNMutableContact, job: ContactJob) -> ContactError? {
        let fields = job.fields ?? ContactFields()
        for (field, value) in fields.singles { set(contact, field, value) }
        if let birthday = fields.birthday { contact.birthday = components(birthday) }
        if let photo = fields.photo, let data = Data(base64Encoded: photo) { contact.imageData = data }
        // Remove before adding: the same number in another format replaces the old one (issue #366), and a new
        // number with no label of its own keeps the removed one's.
        var removedLabels: [String: String] = [:]
        if let remove = job.remove {
            let phones = Set((remove.phones ?? []).map { phoneKey($0.value) })
            let emails = Set((remove.emails ?? []).map { $0.value.lowercased() })
            let urls = Set((remove.urls ?? []).map { $0.value.lowercased() })
            let profiles = Set((remove.profiles ?? []).map(profileKey))
            let addresses = Set((remove.addresses ?? []).map(addressKey))
            let count = contact.phoneNumbers.count + contact.emailAddresses.count + contact.urlAddresses.count
                + contact.socialProfiles.count + contact.postalAddresses.count
            for phone in contact.phoneNumbers where phones.contains(phoneKey(phone.value.stringValue)) {
                if let label = phone.label { removedLabels[phoneKey(phone.value.stringValue)] = label }
            }
            contact.phoneNumbers.removeAll { phones.contains(phoneKey($0.value.stringValue)) }
            contact.emailAddresses.removeAll { emails.contains(($0.value as String).lowercased()) }
            contact.urlAddresses.removeAll { urls.contains(($0.value as String).lowercased()) }
            contact.socialProfiles.removeAll { profiles.contains(profileKey(profile($0.value))) }
            contact.postalAddresses.removeAll { addresses.contains(addressKey(address($0))) }
            let left = contact.phoneNumbers.count + contact.emailAddresses.count + contact.urlAddresses.count
                + contact.socialProfiles.count + contact.postalAddresses.count
            // Each value named must have been there: a removal that finds nothing is a card Kilo did not see.
            let named = phones.count + emails.count + urls.count + profiles.count + addresses.count
            if count - left < named { return .changed }
        }
        var adding = fields
        adding.phones = fields.phones?.map { phone in
            guard phone.label == nil, let label = removedLabels[phoneKey(phone.value)] else { return phone }
            var labeled = phone
            labeled.label = label
            return labeled
        }
        addValues(contact, adding)
        for field in job.clear ?? [] {
            switch field {
            case .birthday: contact.birthday = nil
            case .photo: contact.imageData = nil
            default: set(contact, field, "")
            }
        }
        return nil
    }

    private static func set(_ contact: CNMutableContact, _ field: ContactField, _ value: String) {
        switch field {
        case .givenName: contact.givenName = value
        case .familyName: contact.familyName = value
        case .middleName: contact.middleName = value
        case .nickname: contact.nickname = value
        case .organization: contact.organizationName = value
        case .department: contact.departmentName = value
        case .jobTitle: contact.jobTitle = value
        case .birthday, .photo: break
        }
    }

    /// Adds each phone, mail, link, profile and address the contact does not hold yet.
    private static func addValues(_ contact: CNMutableContact, _ fields: ContactFields) {
        for phone in fields.phones ?? [] where !contact.phoneNumbers.contains(where: { phoneKey($0.value.stringValue) == phoneKey(phone.value) }) {
            contact.phoneNumbers.append(CNLabeledValue(label: label(phone.label), value: CNPhoneNumber(stringValue: phone.value)))
        }
        for mail in fields.emails ?? [] where !contact.emailAddresses.contains(where: { ($0.value as String).lowercased() == mail.value.lowercased() }) {
            contact.emailAddresses.append(CNLabeledValue(label: label(mail.label), value: mail.value as NSString))
        }
        for url in fields.urls ?? [] where !contact.urlAddresses.contains(where: { ($0.value as String).lowercased() == url.value.lowercased() }) {
            contact.urlAddresses.append(CNLabeledValue(label: label(url.label), value: url.value as NSString))
        }
        for given in fields.profiles ?? [] where !contact.socialProfiles.contains(where: { profileKey(profile($0.value)) == profileKey(given) }) {
            let value = CNSocialProfile(urlString: given.url, username: given.username, userIdentifier: nil, service: given.service)
            contact.socialProfiles.append(CNLabeledValue(label: nil, value: value))
        }
        for given in fields.addresses ?? [] where !contact.postalAddresses.contains(where: { addressKey(address($0)) == addressKey(given) }) {
            let value = CNMutablePostalAddress()
            value.street = given.street ?? ""
            value.city = given.city ?? ""
            value.state = given.state ?? ""
            value.postalCode = given.postalCode ?? ""
            value.country = given.country ?? ""
            contact.postalAddresses.append(CNLabeledValue(label: label(given.label), value: value))
        }
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// The last 9 digits: `+886 912 345 678` and `0912-345-678` are one number.
    private static func phoneKey(_ phone: String) -> String { String(ContactBook.digits(phone).suffix(9)) }
    private static func profileKey(_ profile: ContactProfile) -> String {
        "\(profile.service.lowercased())/\(profile.username.lowercased())"
    }
    private static func addressKey(_ address: ContactAddress) -> String {
        address.parts.map { $0.lowercased().filter { !$0.isWhitespace } }.joined(separator: "|")
    }

    private static let labelWords: [String: String] = [
        "home": CNLabelHome, "work": CNLabelWork, "school": CNLabelSchool, "other": CNLabelOther,
        "mobile": CNLabelPhoneNumberMobile, "iphone": CNLabelPhoneNumberiPhone, "main": CNLabelPhoneNumberMain,
        "homepage": CNLabelURLAddressHomePage,
    ]

    private static func label(_ word: String?) -> String? {
        guard let word else { return nil }
        return labelWords[word.lowercased()] ?? word
    }

    private static func word(_ label: String?) -> String? {
        guard let label else { return nil }
        return labelWords.first { $0.value == label }?.key ?? label
    }

    private static func components(_ text: String) -> DateComponents? {
        guard let day = ContactBook.birthday(text) else { return nil }
        return DateComponents(calendar: Calendar(identifier: .gregorian), year: day.year, month: day.month, day: day.day)
    }

    private static func profile(_ value: CNSocialProfile) -> ContactProfile {
        ContactProfile(service: value.service, username: value.username, url: value.urlString.isEmpty ? nil : value.urlString)
    }

    private static func address(_ labelled: CNLabeledValue<CNPostalAddress>) -> ContactAddress {
        let value = labelled.value
        let text: (String) -> String? = { $0.isEmpty ? nil : $0 }
        return ContactAddress(label: word(labelled.label), street: text(value.street), city: text(value.city),
                              state: text(value.state), postalCode: text(value.postalCode), country: text(value.country))
    }

    static func card(_ contact: CNContact) -> ContactCard {
        let text: (String) -> String? = { $0.isEmpty ? nil : $0 }
        let some: ([ContactValue]) -> [ContactValue]? = { $0.isEmpty ? nil : $0 }
        var birthday: String?
        if let day = contact.birthday, let month = day.month, let date = day.day {
            let md = String(format: "%02d-%02d", month, date)
            birthday = day.year.map { String(format: "%04d-", $0) + md } ?? "--" + md
        }
        let profiles = contact.socialProfiles.map { profile($0.value) }
        let addresses = contact.postalAddresses.map(address)
        return ContactCard(
            id: contact.identifier, givenName: text(contact.givenName), familyName: text(contact.familyName),
            middleName: text(contact.middleName), nickname: text(contact.nickname),
            organization: text(contact.organizationName), department: text(contact.departmentName),
            jobTitle: text(contact.jobTitle), birthday: birthday,
            phones: some(contact.phoneNumbers.map { ContactValue(label: word($0.label), value: $0.value.stringValue) }),
            emails: some(contact.emailAddresses.map { ContactValue(label: word($0.label), value: $0.value as String) }),
            urls: some(contact.urlAddresses.map { ContactValue(label: word($0.label), value: $0.value as String) }),
            profiles: profiles.isEmpty ? nil : profiles, addresses: addresses.isEmpty ? nil : addresses,
            photo: contact.imageDataAvailable ? true : nil
        ).digested()
    }

    /// Where Apple's maps put the address, on the phone: no address leaves it for another service.
    private static func geocode(_ address: ContactAddress) async -> ContactAddress {
        var placed = address
        guard let request = MKGeocodingRequest(addressString: address.parts.joined(separator: ", ")),
              let item = try? await request.mapItems.first else { return placed }
        placed.latitude = item.location.coordinate.latitude
        placed.longitude = item.location.coordinate.longitude
        return placed
    }
}

#if DEBUG
/// `-contactsCheck YES` in a debug build, for the simulator: runs made-up jobs through the real Contacts framework,
/// with access granted beforehand (`xcrun simctl privacy <device> grant contacts tw.zyx.app`), and writes each step's
/// verdict to `contacts-check.json` in the app's documents. Nothing reaches kilod. A contact named `test: 有備註`
/// with a note, imported ahead (`simctl addmedia` of a vCard), checks that a contact with a note can be filled.
extension ContactsBook {
    static var checking: Bool { UserDefaults.standard.bool(forKey: "contactsCheck") }

    func check() async {
        var steps: [[String: String]] = []
        // Each step is written as it ends, so a check that stops halfway shows where.
        func step(_ name: String, _ ok: Bool, _ note: String = "") {
            steps.append(["step": name, "ok": ok ? "yes" : "no", "note": note])
            write(steps, done: false)
        }
        let until = Date().timeIntervalSince1970 + 600
        func job(_ op: ContactOp, item: String? = nil, seen: String? = nil, fields: ContactFields? = nil,
                 remove: ContactFields? = nil, clear: [ContactField]? = nil, query: String? = nil,
                 offset: Int? = nil, limit: Int? = nil, geocode: Bool? = nil, id: String = UUID().uuidString) -> ContactJob {
            ContactJob(id: id, op: op, until: until, offset: offset, limit: limit, query: query, item: item, seen: seen,
                       fields: fields, remove: remove, clear: clear, geocode: geocode)
        }
        step("contacts allowed", CNContactStore.authorizationStatus(for: .contacts) == .authorized)
        // Add twice: one contact.
        let addID = UUID().uuidString
        let add = job(.add, fields: ContactFields(givenName: "測試", familyName: "test:", organization: "WinLab",
                                                  phones: [ContactValue(label: "mobile", value: "0912-000-111")],
                                                  emails: [ContactValue(label: "work", value: "test1@example.com")]), id: addID)
        let first = await run(add), again = await run(add)
        let card = first.cards?.first
        step("add contact", first.ok && card?.phones?.count == 1 && card?.organization == "WinLab", first.error?.rawValue ?? "")
        step("an add handed twice makes one", again.cards?.first?.id == card?.id)
        guard let card else { return write(steps, done: true) }
        let found = await run(job(.search, query: "test1@example.com"))
        step("search by mail", found.cards?.contains { $0.id == card.id } == true, "\(found.cards?.count ?? -1) found")
        let byPhone = await run(job(.search, query: "+886 912 000 111"))
        step("search by phone", byPhone.cards?.contains { $0.id == card.id } == true, "\(byPhone.cards?.count ?? -1) found")
        // Fill: an empty field and a new value; the same phone written another way is not added again.
        let fill = await run(job(.fill, item: card.id, fields: ContactFields(
            jobTitle: "碩士生", birthday: "--03-14", phones: [ContactValue(value: "+886 912 000 111")],
            emails: [ContactValue(label: "school", value: "test1@school.example")],
            profiles: [ContactProfile(service: "GitHub", username: "test-user")],
            addresses: [ContactAddress(label: "work", street: "大學路 1001 號", city: "新竹市", country: "台灣")],
            photo: Self.dot)))
        let filled = fill.cards?.first
        step("fill adds", fill.ok && filled?.jobTitle == "碩士生" && filled?.emails?.count == 2 && filled?.phones?.count == 1
             && filled?.birthday == "--03-14" && filled?.profiles?.count == 1 && filled?.photo == true,
             fill.error?.rawValue ?? "phones \(filled?.phones?.count ?? -1), mails \(filled?.emails?.count ?? -1)")
        step("fill keeps the card before", fill.before?.digest == card.digest && fill.before?.jobTitle == nil)
        let occupied = await run(job(.fill, item: card.id, fields: ContactFields(nickname: "x", jobTitle: "教授")))
        step("fill does not replace", occupied.error == .occupied)
        let unchanged = await run(job(.get, item: card.id))
        step("and sets nothing", unchanged.cards?.first?.nickname == nil && unchanged.cards?.first?.digest == filled?.digest)
        let same = await run(job(.fill, item: card.id, fields: ContactFields(jobTitle: "碩士生")))
        step("a fill with nothing new writes nothing", same.ok && same.cards?.first?.digest == filled?.digest)
        // Change: a stale card is refused; then replace, remove and empty.
        let stale = await run(job(.change, item: card.id, seen: card.digest, fields: ContactFields(jobTitle: "教授")))
        step("a stale change is refused", stale.error == .changed)
        if let filled {
            let changed = await run(job(.change, item: card.id, seen: filled.digest, fields: ContactFields(familyName: "test: 改"),
                                        remove: ContactFields(emails: [ContactValue(value: "TEST1@school.example")]),
                                        clear: [.jobTitle, .birthday, .photo]))
            let after = changed.cards?.first
            step("change replaces, removes and empties", changed.ok && after?.familyName == "test: 改" && after?.emails?.count == 1
                 && after?.jobTitle == nil && after?.birthday == nil && after?.photo == nil, changed.error?.rawValue ?? "")
            let gone = await run(job(.change, item: card.id, seen: after?.digest, remove: ContactFields(emails: [ContactValue(value: "nobody@example.com")])))
            step("removing a value not there is refused", gone.error == .changed)
            // One change that takes a number off and puts it back in another format keeps it, with its label (#366).
            let reformat = await run(job(.change, item: card.id, seen: after?.digest,
                                         fields: ContactFields(phones: [ContactValue(value: "+886912000111")]),
                                         remove: ContactFields(phones: [ContactValue(value: "0912-000-111")])))
            let phones = reformat.cards?.first?.phones ?? []
            step("a number written again in another format stays", reformat.ok && phones.count == 1
                 && phones.first?.value == "+886912000111" && phones.first?.label == "mobile",
                 reformat.error?.rawValue ?? phones.map { "\($0.label ?? "-")=\($0.value)" }.joined(separator: ", "))
            let relabel = await run(job(.change, item: card.id, seen: reformat.cards?.first?.digest,
                                        fields: ContactFields(phones: [ContactValue(label: "work", value: "0912-000-111")]),
                                        remove: ContactFields(phones: [ContactValue(value: "+886912000111")])))
            let relabeled = relabel.cards?.first?.phones ?? []
            step("and takes a label named with it", relabel.ok && relabeled.count == 1
                 && relabeled.first?.value == "0912-000-111" && relabeled.first?.label == "work",
                 relabel.error?.rawValue ?? relabeled.map { "\($0.label ?? "-")=\($0.value)" }.joined(separator: ", "))
        }
        // Geocode on the phone.
        let placed = await run(job(.get, item: card.id, geocode: true))
        let address = placed.cards?.first?.addresses?.first
        step("geocode an address", placed.ok && address?.latitude != nil, address?.latitude == nil ? "no coordinate (offline?)" : "")
        // A list in pages.
        let page = await run(job(.list, offset: 0, limit: 1))
        step("list in pages", page.ok && page.cards?.count == 1 && (page.total ?? 0) >= 1
             && (page.total == 1 ? page.next == nil : page.next == 1), "total \(page.total ?? -1)")
        // A contact with a note (FB23452026 says saving one may fail).
        let noted = await run(job(.search, query: "test: 有備註"))
        if let withNote = noted.cards?.first {
            let wrote = await run(job(.fill, item: withNote.id, fields: ContactFields(emails: [ContactValue(value: "note@example.com")])))
            step("fill a contact that has a note", wrote.ok, wrote.error?.rawValue ?? "")
            let undo = await run(job(.change, item: withNote.id, seen: wrote.cards?.first?.digest,
                                     remove: ContactFields(emails: [ContactValue(value: "note@example.com")])))
            step("and take it off again", undo.ok, undo.error?.rawValue ?? "")
        } else {
            step("fill a contact that has a note", false, "no contact named test: 有備註 imported")
        }
        // Delete: only what the app added, and only as Kilo saw it.
        let others = await run(job(.list, offset: 0, limit: 50))
        if let other = others.cards?.first(where: { $0.id != card.id && $0.familyName != "test:" && $0.familyName != "test: 改" }) {
            let refused = await run(job(.delete, item: other.id, seen: other.digest))
            step("delete what the app did not add is refused", refused.error == .notOurs)
        }
        let now = await run(job(.get, item: card.id))
        let deleted = await run(job(.delete, item: card.id, seen: now.cards?.first?.digest))
        step("delete what the app added", deleted.ok, deleted.error?.rawValue ?? "")
        step("and it is gone", await run(job(.get, item: card.id)).error == .notFound)
        write(steps, done: true)
    }

    /// `contacts-check.json` once the check ends; `contacts-check.part.json` while it runs.
    private func write(_ steps: [[String: String]], done: Bool) {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? JSONSerialization.data(withJSONObject: steps, options: [.prettyPrinted])
            .write(to: folder.appendingPathComponent(done ? "contacts-check.json" : "contacts-check.part.json"))
    }

    /// A 1 by 1 PNG.
    private static let dot = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
}
#endif
