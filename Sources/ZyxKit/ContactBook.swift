import Foundation

/// The person's contacts on the iPhone (the Contacts framework), for Kilo. Kilo runs `kilo-contacts`, which queues a
/// `ContactJob` on kilo; the zyx app takes the queue with `GET /contacts` (`ContactQueue`), does each job on the phone
/// and answers with `POST /contacts` (`ContactResults`), the same way as `AgendaJob`.
///
/// The ops follow who approves what (the person's rule of 12-12, issue #312):
/// - `fill` only adds: an empty field gets a value, a phone, mail, address or profile not there yet is added beside
///   the others. A field that holds another value refuses the whole job (`occupied`), so nothing is replaced unasked.
/// - `change` replaces, removes and renames: Kilo runs it only after the person agreed, and it names the card as
///   Kilo saw it (`seen`, the card's `digest`), so it never writes over a change made on the phone since.
/// - `delete` removes only a contact the app itself added and that nobody changed since: the undo of an `add`.
///   Merging and deleting the person's own contacts is theirs to do.
/// Contacts have no last-change date, so `digest` (made by the phone from the card) stands in for one.
public struct ContactJob: Codable, Equatable, Sendable {
    public var id: String
    public var op: ContactOp
    /// After this (seconds since 1970) the job is no longer handed out.
    public var until: Double
    /// `list`: the first card, in the phone's order, and how many at most.
    public var offset: Int?
    public var limit: Int?
    /// `search`: words of a name, a mail or a phone number.
    public var query: String?
    /// `get`, `fill`, `change`, `delete`: the contact, by the id a list gave (`ContactCard.id`).
    public var item: String?
    /// `change`, `delete`: the card as Kilo saw it (`ContactCard.digest`).
    public var seen: String?
    /// `add`, `fill`, `change`: what to set (`change`) or add (`add`, `fill`).
    public var fields: ContactFields?
    /// `change`: the phones, mails, links, profiles and addresses to take off, as a card listed them.
    public var remove: ContactFields?
    /// `change`: the fields to empty.
    public var clear: [ContactField]?
    /// `get`: find each address on the map, on the phone (MapKit), for named places.
    public var geocode: Bool?

    public init(id: String, op: ContactOp, until: Double, offset: Int? = nil, limit: Int? = nil, query: String? = nil,
                item: String? = nil, seen: String? = nil, fields: ContactFields? = nil, remove: ContactFields? = nil,
                clear: [ContactField]? = nil, geocode: Bool? = nil) {
        self.id = id
        self.op = op
        self.until = until
        self.offset = offset
        self.limit = limit
        self.query = query
        self.item = item
        self.seen = seen
        self.fields = fields
        self.remove = remove
        self.clear = clear
        self.geocode = geocode
    }

    /// Whether the app may run it: each op carries what it needs and nothing of another op's.
    public var valid: Bool {
        guard UUID(uuidString: id) != nil, Agenda.isTime(until) else { return false }
        if op != .list, offset != nil || limit != nil { return false }
        if op != .search, query != nil { return false }
        if op != .get, geocode != nil { return false }
        if op != .change, remove != nil || clear != nil { return false }
        switch op {
        case .list:
            guard let offset, let limit, offset >= 0, (1...ContactBook.page).contains(limit) else { return false }
            return item == nil && seen == nil && fields == nil
        case .search:
            guard let query, Agenda.isLine(query, most: 100) else { return false }
            return item == nil && seen == nil && fields == nil
        case .get:
            return item.map(ContactBook.isItem) == true && seen == nil && fields == nil
        case .add:
            guard item == nil, seen == nil, let fields, fields.valid, !fields.empty else { return false }
            return fields.givenName != nil || fields.familyName != nil || fields.organization != nil
        case .fill:
            guard item.map(ContactBook.isItem) == true, seen == nil, let fields, fields.valid, !fields.empty
            else { return false }
            return true
        case .change:
            guard item.map(ContactBook.isItem) == true, seen.map(ContactBook.isDigest) == true else { return false }
            let fields = fields ?? ContactFields(), remove = remove ?? ContactFields(), clear = clear ?? []
            guard fields.valid, remove.valid, remove.photo == nil, remove.singles.isEmpty, remove.birthday == nil,
                  Set(clear).count == clear.count, !(fields.empty && remove.empty && clear.isEmpty) else { return false }
            // A field is set or emptied, not both; a name is changed, never emptied to nothing.
            return clear.allSatisfy { !fields.sets($0) }
        case .delete:
            return item.map(ContactBook.isItem) == true && seen.map(ContactBook.isDigest) == true && fields == nil
        }
    }
}

public enum ContactOp: String, Codable, Sendable {
    case list, search, get, add, fill, change, delete
}

/// A labelled value: a phone, a mail or a link. `label` is one of `ContactBook.labels` or the person's own word.
public struct ContactValue: Codable, Equatable, Hashable, Sendable {
    public var label: String?
    public var value: String
    public init(label: String? = nil, value: String) {
        self.label = label
        self.value = value
    }
}

/// A social profile: the service (`GitHub`, `LinkedIn`, …) and the person's name there.
public struct ContactProfile: Codable, Equatable, Hashable, Sendable {
    public var service: String
    public var username: String
    public var url: String?
    public init(service: String, username: String, url: String? = nil) {
        self.service = service
        self.username = username
        self.url = url
    }
}

public struct ContactAddress: Codable, Equatable, Hashable, Sendable {
    public var label: String?
    public var street: String?
    public var city: String?
    public var state: String?
    public var postalCode: String?
    public var country: String?
    /// Only in answers to `get` with `geocode`: where MapKit put it.
    public var latitude: Double?
    public var longitude: Double?

    public init(label: String? = nil, street: String? = nil, city: String? = nil, state: String? = nil,
                postalCode: String? = nil, country: String? = nil, latitude: Double? = nil, longitude: Double? = nil) {
        self.label = label
        self.street = street
        self.city = city
        self.state = state
        self.postalCode = postalCode
        self.country = country
        self.latitude = latitude
        self.longitude = longitude
    }

    /// The same address, whatever the map said.
    public var place: ContactAddress { ContactAddress(label: label, street: street, city: city, state: state,
                                                      postalCode: postalCode, country: country) }

    var parts: [String] { [street, city, state, postalCode, country].compactMap { $0 } }
}

/// What `add` and `fill` add, and `change` sets. The note is left out on purpose: it needs an entitlement Apple must
/// grant (`com.apple.developer.contacts.notes`).
public struct ContactFields: Codable, Equatable, Sendable {
    public var givenName: String?
    public var familyName: String?
    public var middleName: String?
    public var nickname: String?
    public var organization: String?
    public var department: String?
    public var jobTitle: String?
    /// `YYYY-MM-DD`, or `--MM-DD` with no year.
    public var birthday: String?
    public var phones: [ContactValue]?
    public var emails: [ContactValue]?
    public var urls: [ContactValue]?
    public var profiles: [ContactProfile]?
    public var addresses: [ContactAddress]?
    /// A JPEG or PNG, base64, at most `ContactBook.photoLimit` bytes once decoded. Only into a contact with none.
    public var photo: String?

    public init(givenName: String? = nil, familyName: String? = nil, middleName: String? = nil, nickname: String? = nil,
                organization: String? = nil, department: String? = nil, jobTitle: String? = nil, birthday: String? = nil,
                phones: [ContactValue]? = nil, emails: [ContactValue]? = nil, urls: [ContactValue]? = nil,
                profiles: [ContactProfile]? = nil, addresses: [ContactAddress]? = nil, photo: String? = nil) {
        self.givenName = givenName
        self.familyName = familyName
        self.middleName = middleName
        self.nickname = nickname
        self.organization = organization
        self.department = department
        self.jobTitle = jobTitle
        self.birthday = birthday
        self.phones = phones
        self.emails = emails
        self.urls = urls
        self.profiles = profiles
        self.addresses = addresses
        self.photo = photo
    }

    /// The single-valued text fields that are set, by name.
    public var singles: [ContactField: String] {
        var out: [ContactField: String] = [:]
        for (field, value) in [(ContactField.givenName, givenName), (.familyName, familyName), (.middleName, middleName),
                               (.nickname, nickname), (.organization, organization), (.department, department),
                               (.jobTitle, jobTitle)] {
            if let value { out[field] = value }
        }
        return out
    }

    public var empty: Bool { self == ContactFields() || (singles.isEmpty && birthday == nil && photo == nil
        && (phones ?? []).isEmpty && (emails ?? []).isEmpty && (urls ?? []).isEmpty && (profiles ?? []).isEmpty
        && (addresses ?? []).isEmpty) }

    var valid: Bool {
        guard singles.values.allSatisfy({ Agenda.isLine($0, most: 200) }) else { return false }
        if let birthday, ContactBook.birthday(birthday) == nil { return false }
        let values = (phones ?? []) + (emails ?? []) + (urls ?? [])
        guard values.count <= 50, values.allSatisfy({ Agenda.isLine($0.value, most: 300) && ContactBook.isLabel($0.label) })
        else { return false }
        guard (phones ?? []).allSatisfy({ ContactBook.digits($0.value).count >= 3 }),
              (emails ?? []).allSatisfy({ $0.value.contains("@") }) else { return false }
        guard (profiles ?? []).count <= 20, (profiles ?? []).allSatisfy({ profile in
            Agenda.isLine(profile.service, most: 50) && Agenda.isLine(profile.username, most: 200)
                && (profile.url.map { Agenda.isLine($0, most: 300) } ?? true)
        }) else { return false }
        guard (addresses ?? []).count <= 10, (addresses ?? []).allSatisfy({ address in
            ContactBook.isLabel(address.label) && !address.parts.isEmpty && address.latitude == nil
                && address.longitude == nil && address.parts.allSatisfy { Agenda.isLine($0, most: 200) }
        }) else { return false }
        if let photo {
            guard let data = Data(base64Encoded: photo), (1...ContactBook.photoLimit).contains(data.count),
                  ContactBook.isPicture(data) else { return false }
        }
        return true
    }

    func sets(_ field: ContactField) -> Bool {
        switch field {
        case .birthday: birthday != nil
        case .photo: photo != nil
        default: singles[field] != nil
        }
    }
}

/// A field `change` may empty.
public enum ContactField: String, Codable, Sendable, CaseIterable {
    case givenName, familyName, middleName, nickname, organization, department, jobTitle, birthday, photo
}

/// One contact as the phone has it (unified: linked cards are one). No picture, only whether there is one.
public struct ContactCard: Codable, Equatable, Sendable {
    public var id: String
    public var givenName: String?
    public var familyName: String?
    public var middleName: String?
    public var nickname: String?
    public var organization: String?
    public var department: String?
    public var jobTitle: String?
    public var birthday: String?
    public var phones: [ContactValue]?
    public var emails: [ContactValue]?
    public var urls: [ContactValue]?
    public var profiles: [ContactProfile]?
    public var addresses: [ContactAddress]?
    public var photo: Bool?
    /// The card's state, which a `change` or `delete` names back as `seen`.
    public var digest: String

    public init(id: String, givenName: String? = nil, familyName: String? = nil, middleName: String? = nil,
                nickname: String? = nil, organization: String? = nil, department: String? = nil, jobTitle: String? = nil,
                birthday: String? = nil, phones: [ContactValue]? = nil, emails: [ContactValue]? = nil,
                urls: [ContactValue]? = nil, profiles: [ContactProfile]? = nil, addresses: [ContactAddress]? = nil,
                photo: Bool? = nil, digest: String = "") {
        self.id = id
        self.givenName = givenName
        self.familyName = familyName
        self.middleName = middleName
        self.nickname = nickname
        self.organization = organization
        self.department = department
        self.jobTitle = jobTitle
        self.birthday = birthday
        self.phones = phones
        self.emails = emails
        self.urls = urls
        self.profiles = profiles
        self.addresses = addresses
        self.photo = photo
        self.digest = digest
    }

    /// The card's fields as `ContactFields`, to compare with what a job adds.
    public var fields: ContactFields {
        ContactFields(givenName: givenName, familyName: familyName, middleName: middleName, nickname: nickname,
                      organization: organization, department: department, jobTitle: jobTitle, birthday: birthday,
                      phones: phones, emails: emails, urls: urls, profiles: profiles,
                      addresses: addresses?.map(\.place))
    }

    /// A digest of everything but the id and the digest, the same however often it is made. Coordinates are left
    /// out: the map is no part of the card.
    public func digested(photoMark: String = "") -> ContactCard {
        var card = self
        card.id = ""
        card.digest = ""
        card.addresses = addresses?.map(\.place)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(card)) ?? Data()
        var done = self
        done.digest = ContactBook.fnv(data + Data(photoMark.utf8))
        return done
    }
}

/// Why a job was not done. A fixed word, so no name or number reaches kilod's log through an error.
public enum ContactError: String, Codable, Sendable {
    /// The person has not allowed it, or turned it off in Settings.
    case notAllowed = "not_allowed"
    case notFound = "not_found"
    /// The card changed on the phone after Kilo saw it: get it again.
    case changed
    /// `fill` found a field that holds another value: that is a change, for the person to agree to first.
    case occupied
    /// `delete` of a contact the app did not add.
    case notOurs = "not_ours"
    case invalid
    /// The Contacts framework refused the save.
    case refused
}

/// What the app did with one job. `cards`: what a `list`, `search` or `get` read, or the card a write left, read again
/// after the save. `before`: the card before a write, for the undo. `next`: the offset of the next page of a `list`.
public struct ContactDone: Codable, Equatable, Sendable {
    public var job: String
    public var ok: Bool
    public var error: ContactError?
    public var cards: [ContactCard]?
    public var before: ContactCard?
    public var total: Int?
    public var next: Int?
    /// The person allowed only some contacts (iOS 18 on): a list or a search sees those alone.
    public var limited: Bool?

    public init(job: String, ok: Bool, error: ContactError? = nil, cards: [ContactCard]? = nil,
                before: ContactCard? = nil, total: Int? = nil, next: Int? = nil, limited: Bool? = nil) {
        self.job = job
        self.ok = ok
        self.error = error
        self.cards = cards
        self.before = before
        self.total = total
        self.next = next
        self.limited = limited
    }

    var valid: Bool {
        UUID(uuidString: job) != nil && ok == (error == nil) && (cards?.count ?? 0) <= ContactBook.page
    }
}

/// `GET /contacts`: the jobs not yet done, oldest first.
public struct ContactQueue: Codable, Equatable, Sendable {
    public var jobs: [ContactJob]
    public init(jobs: [ContactJob]) { self.jobs = jobs }
    /// Fewer than the agenda's: a job may carry a photo.
    public static let most = 10
}

/// `POST /contacts`: a page of cards may be longer than a typed message.
public struct ContactResults: Codable, Equatable, Sendable {
    public var done: [ContactDone]
    public init(done: [ContactDone]) { self.done = done }
    public var valid: Bool { (1...ContactQueue.most).contains(done.count) && done.allSatisfy(\.valid) }
    public static let limit = 4 * 1024 * 1024
}

public enum ContactBook {
    /// The most cards one answer holds; a longer list goes in pages (`ContactDone.next`).
    public static let page = 500
    public static let photoLimit = 300 * 1024
    /// The labels Kilo names in words, each the Contacts framework's own.
    public static let labels = ["home", "work", "school", "other", "mobile", "iphone", "main", "homepage"]

    static func isItem(_ id: String) -> Bool { Agenda.isItem(id) }

    static func isDigest(_ text: String) -> Bool {
        text.count == 16 && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    static func isLabel(_ label: String?) -> Bool { label.map { Agenda.isLine($0, most: 50) } ?? true }

    public static func digits(_ phone: String) -> String { phone.filter(\.isASCII).filter(\.isNumber) }

    /// A birthday as (year or nil, month, day), from `YYYY-MM-DD` or `--MM-DD`.
    public static func birthday(_ text: String) -> (year: Int?, month: Int, day: Int)? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        let year: Int?
        let rest: ArraySlice<Substring>
        if text.hasPrefix("--"), parts.count == 4, parts[0].isEmpty, parts[1].isEmpty {
            year = nil
            rest = parts[2...]
        } else if parts.count == 3, parts[0].count == 4, let y = Int(parts[0]), (1800...2200).contains(y) {
            year = y
            rest = parts[1...]
        } else {
            return nil
        }
        guard rest.allSatisfy({ $0.count == 2 }), let month = Int(rest.first!), let day = Int(rest.last!),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        return (year, month, day)
    }

    static func isPicture(_ data: Data) -> Bool {
        data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47])
    }

    /// 64-bit FNV-1a, as 16 hex digits: a digest for change detection, not for secrecy.
    public static func fnv(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }
}
