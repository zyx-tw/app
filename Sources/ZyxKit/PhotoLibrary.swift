import Foundation

/// The person's photo library on the iPhone (PhotoKit), for Kilo (issue #314). Kilo runs `kilo-photos`, which queues
/// a `PhotoJob` on kilo; the zyx app takes the queue with `GET /photos` (`PhotoQueue`), does each job on the phone and
/// answers with `POST /photos` (`PhotoResults`), the same way as `ContactJob`.
///
/// Kilo searches by date, place and album, looks at one picture, adds pictures to an album and makes albums. Nothing
/// is deleted or taken out of an album: those stay the person's to do.
public struct PhotoJob: Codable, Equatable, Sendable {
    public var id: String
    public var op: PhotoOp
    /// After this (seconds since 1970) the job is no longer handed out.
    public var until: Double
    /// `search`: taken from this time (seconds since 1970), before this one.
    public var from: Double?
    public var to: Double?
    /// `search`: in this album; `add`: into it. An id an `albums` answer gave (`PhotoAlbum.id`).
    public var album: String?
    /// `search`: within `meters` of a point, or of the place `where` names (found on the map on the phone).
    public var near: PhotoPoint?
    public var `where`: String?
    public var meters: Double?
    /// `search`: only this kind.
    public var kind: PhotoKind?
    /// `search`: the first picture (newest first) and how many at most.
    public var offset: Int?
    public var limit: Int?
    /// `look`: the picture; `add`, `make`: the pictures to put in the album.
    public var item: String?
    public var items: [String]?
    /// `look`: the longest side, in pixels.
    public var size: Int?
    /// `make`: the new album's title.
    public var title: String?

    public init(id: String, op: PhotoOp, until: Double, from: Double? = nil, to: Double? = nil, album: String? = nil,
                near: PhotoPoint? = nil, where place: String? = nil, meters: Double? = nil, kind: PhotoKind? = nil,
                offset: Int? = nil, limit: Int? = nil, item: String? = nil, items: [String]? = nil, size: Int? = nil,
                title: String? = nil) {
        self.id = id
        self.op = op
        self.until = until
        self.from = from
        self.to = to
        self.album = album
        self.near = near
        self.where = place
        self.meters = meters
        self.kind = kind
        self.offset = offset
        self.limit = limit
        self.item = item
        self.items = items
        self.size = size
        self.title = title
    }

    /// Whether the app may run it: each op carries what it needs and nothing of another op's.
    public var valid: Bool {
        guard UUID(uuidString: id) != nil, Agenda.isTime(until) else { return false }
        let searching = from != nil || to != nil || near != nil || `where` != nil || meters != nil || kind != nil
            || offset != nil || limit != nil
        if op != .search, searching { return false }
        if op != .look, item != nil || size != nil { return false }
        if op != .add, op != .make, items != nil { return false }
        if op != .make, title != nil { return false }
        if op != .search, op != .add, album != nil { return false }
        switch op {
        case .albums:
            return true
        case .search:
            if let from, !Agenda.isTime(from) { return false }
            if let to, !Agenda.isTime(to) { return false }
            if let from, let to, from >= to { return false }
            if let album, !PhotoLibrary.isItem(album) { return false }
            if let near, !near.valid { return false }
            if let place = `where`, !Agenda.isLine(place, most: 200) { return false }
            if near != nil, `where` != nil { return false }
            if let meters { guard near != nil || `where` != nil, (10...500_000).contains(meters) else { return false } }
            guard let offset, let limit, offset >= 0, (1...PhotoLibrary.page).contains(limit) else { return false }
            return true
        case .look:
            guard item.map(PhotoLibrary.isItem) == true, let size, PhotoLibrary.sizes.contains(size) else { return false }
            return true
        case .add:
            guard album.map(PhotoLibrary.isItem) == true, let items, PhotoLibrary.isItems(items) else { return false }
            return true
        case .make:
            guard let title, Agenda.isLine(title, most: 200) else { return false }
            return items.map(PhotoLibrary.isItems) ?? true
        }
    }
}

public enum PhotoOp: String, Codable, Sendable {
    case albums, search, look, add, make
}

/// What `search` may keep to. A live photo is a photo; a screenshot is one too, but `screenshot` keeps to those.
public enum PhotoKind: String, Codable, Sendable, CaseIterable {
    case photo, video, screenshot, favorite
}

public struct PhotoPoint: Codable, Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    var valid: Bool { (-90...90).contains(latitude) && (-180...180).contains(longitude) }

    /// Metres along the earth's surface (haversine).
    public func metres(to other: PhotoPoint) -> Double {
        let rad = Double.pi / 180
        let dLat = (other.latitude - latitude) * rad, dLon = (other.longitude - longitude) * rad
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(latitude * rad) * cos(other.latitude * rad) * sin(dLon / 2) * sin(dLon / 2)
        return 6_371_000 * 2 * atan2(sqrt(a), sqrt(1 - a))
    }
}

/// One picture as the phone has it: no bytes, only what Kilo needs to pick one.
public struct PhotoAsset: Codable, Equatable, Sendable {
    public var id: String
    /// When it was taken, seconds since 1970; nil when the library does not know.
    public var date: Double?
    public var kind: String
    public var favorite: Bool?
    public var width: Int
    public var height: Int
    /// Seconds, for a video.
    public var duration: Double?
    public var latitude: Double?
    public var longitude: Double?

    public init(id: String, date: Double?, kind: String, favorite: Bool? = nil, width: Int, height: Int,
                duration: Double? = nil, latitude: Double? = nil, longitude: Double? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.favorite = favorite
        self.width = width
        self.height = height
        self.duration = duration
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct PhotoAlbum: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var count: Int
    /// `album` (the person's own), `shared`, or `smart` (the library's, such as Favorites).
    public var kind: String
    /// Whether pictures may be added to it.
    public var editable: Bool

    public init(id: String, title: String, count: Int, kind: String, editable: Bool) {
        self.id = id
        self.title = title
        self.count = count
        self.kind = kind
        self.editable = editable
    }
}

/// Why a job was not done. A fixed word, so no title or place reaches kilod's log through an error.
public enum PhotoError: String, Codable, Sendable {
    /// The person has not allowed it, or turned it off in Settings.
    case notAllowed = "not_allowed"
    case notFound = "not_found"
    /// A smart or shared album: pictures cannot be added to it.
    case notEditable = "not_editable"
    /// `where` found no place on the map.
    case noPlace = "no_place"
    /// The picture could not be had in time (in iCloud, with no network).
    case unavailable
    case invalid
    /// The photo library refused the change.
    case refused
}

/// What the app did with one job. `assets`: what a `search` found, or the one `look` showed. `albums`: the list, or
/// the album an `add` or `make` left. `picture`: what `look` showed, a JPEG in base64; kilod keeps it as a file and
/// drops it from the answer it stores.
public struct PhotoDone: Codable, Equatable, Sendable {
    public var job: String
    public var ok: Bool
    public var error: PhotoError?
    public var assets: [PhotoAsset]?
    public var albums: [PhotoAlbum]?
    public var total: Int?
    public var next: Int?
    /// `search` with `where`: the point the map gave.
    public var near: PhotoPoint?
    /// `add`: how many were in the album already, and how many the library does not have.
    public var already: Int?
    public var missing: Int?
    public var picture: String?
    /// The person allowed only some pictures: a search sees those alone.
    public var limited: Bool?

    public init(job: String, ok: Bool, error: PhotoError? = nil, assets: [PhotoAsset]? = nil, albums: [PhotoAlbum]? = nil,
                total: Int? = nil, next: Int? = nil, near: PhotoPoint? = nil, already: Int? = nil, missing: Int? = nil,
                picture: String? = nil, limited: Bool? = nil) {
        self.job = job
        self.ok = ok
        self.error = error
        self.assets = assets
        self.albums = albums
        self.total = total
        self.next = next
        self.near = near
        self.already = already
        self.missing = missing
        self.picture = picture
        self.limited = limited
    }

    var valid: Bool {
        guard UUID(uuidString: job) != nil, ok == (error == nil), (assets?.count ?? 0) <= PhotoLibrary.page,
              (albums?.count ?? 0) <= PhotoLibrary.albumsMost else { return false }
        if let picture {
            guard ok, let data = Data(base64Encoded: picture), (1...PhotoLibrary.pictureLimit).contains(data.count),
                  data.starts(with: [0xFF, 0xD8, 0xFF]) else { return false }
        }
        return true
    }
}

/// `GET /photos`: the jobs not yet done, oldest first.
public struct PhotoQueue: Codable, Equatable, Sendable {
    public var jobs: [PhotoJob]
    public init(jobs: [PhotoJob]) { self.jobs = jobs }
    public static let most = 10
}

/// `POST /photos`: one answer a request, since a picture is long.
public struct PhotoResults: Codable, Equatable, Sendable {
    public var done: [PhotoDone]
    public init(done: [PhotoDone]) { self.done = done }
    public var valid: Bool { (1...PhotoQueue.most).contains(done.count) && done.allSatisfy(\.valid) }
    public static let limit = 4 * 1024 * 1024
}

public enum PhotoLibrary {
    /// The most pictures one search answer holds; more go in pages (`PhotoDone.next`).
    public static let page = 500
    public static let albumsMost = 2000
    /// The most pictures one `add` or `make` names.
    public static let itemsMost = 200
    /// The sizes `look` may ask for: 1568 is the longest side a model reads without scaling it down.
    public static let sizes = [512, 1024, 1568, 2048]
    /// A JPEG of `look`, decoded: well under `PhotoResults.limit` once in base64.
    public static let pictureLimit = 2_500_000

    /// PhotoKit's local identifiers (`<uuid>/L0/001`): a length and printable characters.
    static func isItem(_ id: String) -> Bool { Agenda.isItem(id) }

    static func isItems(_ items: [String]) -> Bool {
        (1...itemsMost).contains(items.count) && items.allSatisfy(isItem) && Set(items).count == items.count
    }
}
