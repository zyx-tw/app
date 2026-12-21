import Foundation

/// The person's music library on the iPhone (MusicKit), for Kilo (issue #315). Kilo runs `kilo-music`, which queues a
/// `MusicJob` on kilo; the zyx app takes the queue with `GET /music` (`MusicQueue`), does each job on the phone and
/// answers with `POST /music` (`MusicResults`), the same way as `PhotoJob`.
///
/// Kilo lists the library's songs (by title, by when they were added or last played, by play count) and playlists,
/// reads a playlist's songs, searches the Apple Music catalog (issue #410), adds songs to a playlist, makes a playlist,
/// and plays and pauses the Music app. A song is a library id (`i.` and letters) or a catalog id (digits, from a
/// search). Nothing is removed: no song leaves the library or a playlist.
///
/// Names here keep clear of MusicKit's own (`MusicLibrary`, `MusicItem`), since the app compiles this file beside it.
public struct MusicJob: Codable, Equatable, Sendable {
    public var id: String
    public var op: MusicOp
    /// After this (seconds since 1970) the job is no longer handed out.
    public var until: Double
    /// `songs`: only those whose title, artist or album holds these words; `search`: the words to find in the catalog.
    public var text: String?
    /// `songs`, `playlists`: the order.
    public var sort: MusicSort?
    /// `songs`, `playlists`, `tracks`, `search`: the first and how many at most.
    public var offset: Int?
    public var limit: Int?
    /// `tracks`, `add`: the playlist; `play`: a playlist to play.
    public var playlist: String?
    /// `play`: a song to play.
    public var song: String?
    /// `add`, `make`: the songs to put in the playlist; `play`: the songs to play, in order.
    public var items: [String]?
    /// `make`: the new playlist's name.
    public var name: String?

    public init(id: String, op: MusicOp, until: Double, text: String? = nil, sort: MusicSort? = nil,
                offset: Int? = nil, limit: Int? = nil, playlist: String? = nil, song: String? = nil,
                items: [String]? = nil, name: String? = nil) {
        self.id = id
        self.op = op
        self.until = until
        self.text = text
        self.sort = sort
        self.offset = offset
        self.limit = limit
        self.playlist = playlist
        self.song = song
        self.items = items
        self.name = name
    }

    /// Whether the app may run it: each op carries what it needs and nothing of another op's.
    public var valid: Bool {
        guard UUID(uuidString: id) != nil, Agenda.isTime(until) else { return false }
        let paged = op == .songs || op == .playlists || op == .tracks || op == .search
        if !paged, offset != nil || limit != nil { return false }
        if op != .songs, op != .search, text != nil { return false }
        if op != .songs, op != .playlists, sort != nil { return false }
        if op != .tracks, op != .add, op != .play, playlist != nil { return false }
        if op != .play, song != nil { return false }
        if op != .add, op != .make, op != .play, items != nil { return false }
        if op != .make, name != nil { return false }
        if paged {
            let most = op == .search ? MusicShelf.catalogPage : MusicShelf.page
            guard let offset, let limit, offset >= 0, (1...most).contains(limit) else { return false }
        }
        if let playlist, !MusicShelf.isItem(playlist) { return false }
        if let song, !MusicShelf.isItem(song) { return false }
        switch op {
        case .songs:
            if let text, !Agenda.isLine(text, most: 200) { return false }
            return true
        case .playlists:
            return sort != .count
        case .tracks:
            return playlist != nil
        case .add:
            guard playlist != nil, let items, MusicShelf.isItems(items) else { return false }
            return true
        case .make:
            guard let name, Agenda.isLine(name, most: 200) else { return false }
            return items.map(MusicShelf.isItems) ?? true
        case .search:
            guard let text, Agenda.isLine(text, most: 200) else { return false }
            return true
        case .play:
            if let items { return playlist == nil && song == nil && MusicShelf.isItems(items) }
            return !(playlist != nil && song != nil)
        case .pause, .now:
            return true
        }
    }
}

public enum MusicOp: String, Codable, Sendable {
    case songs, playlists, tracks, search, add, make, play, pause, now
}

/// `title` A to Z (a playlist's name), the others newest or most first.
public enum MusicSort: String, Codable, Sendable, CaseIterable {
    case title, added, played, count
}

/// One song as the library or the catalog has it: no audio, only what Kilo needs to pick one. A catalog song's id is
/// its catalog id (digits), and it has no dates or play count.
public struct MusicSong: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var artist: String?
    public var album: String?
    /// Seconds.
    public var duration: Double?
    /// When it was added to the library and last played, seconds since 1970.
    public var added: Double?
    public var played: Double?
    public var plays: Int?

    public init(id: String, title: String, artist: String? = nil, album: String? = nil, duration: Double? = nil,
                added: Double? = nil, played: Double? = nil, plays: Int? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.added = added
        self.played = played
        self.plays = plays
    }
}

public struct MusicList: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var curator: String?
    public var added: Double?
    public var played: Double?
    /// Songs in it, when an answer read them.
    public var count: Int?

    public init(id: String, name: String, curator: String? = nil, added: Double? = nil, played: Double? = nil,
                count: Int? = nil) {
        self.id = id
        self.name = name
        self.curator = curator
        self.added = added
        self.played = played
        self.count = count
    }
}

/// What the Music app plays now.
public struct MusicNow: Codable, Equatable, Sendable {
    /// `playing`, `paused`, `stopped`, `interrupted` or `seeking`.
    public var state: String
    public var song: MusicSong?
    /// Seconds into the song.
    public var time: Double?
    /// Whether the person's Apple Music subscription lets the phone play whole catalog songs (`MusicSubscription`),
    /// when the app could read it. False: a catalog song plays as a preview at most.
    public var catalog: Bool?

    public init(state: String, song: MusicSong? = nil, time: Double? = nil, catalog: Bool? = nil) {
        self.state = state
        self.song = song
        self.time = time
        self.catalog = catalog
    }
}

/// Why a job was not done. A fixed word, so no title reaches kilod's log through an error.
public enum MusicFailure: String, Codable, Sendable {
    /// The person has not allowed it, or turned it off in Settings.
    case notAllowed = "not_allowed"
    case notFound = "not_found"
    /// The library refused to change that playlist (one another app made, or Apple Music's own).
    case notEditable = "not_editable"
    /// The Music app could not play it (nothing queued, or no Apple Music for a song not downloaded).
    case cannotPlay = "cannot_play"
    /// The Apple Music catalog did not answer: the app has no MusicKit service on its App ID, the person is signed out
    /// of Apple Music, or the phone is offline.
    case noCatalog = "no_catalog"
    case invalid
    /// The library refused the change.
    case refused
}

/// What the app did with one job.
public struct MusicDone: Codable, Equatable, Sendable {
    public var job: String
    public var ok: Bool
    public var error: MusicFailure?
    public var songs: [MusicSong]?
    public var playlists: [MusicList]?
    /// The offset of the next page, when there may be one.
    public var next: Int?
    /// `play`, `pause`, `now`: the Music app after the job.
    public var now: MusicNow?
    /// `add`: how many songs were in the playlist already, and how many neither the library nor the catalog has;
    /// `play`: how many of the songs named were not found (the others play).
    public var already: Int?
    public var missing: Int?

    public init(job: String, ok: Bool, error: MusicFailure? = nil, songs: [MusicSong]? = nil,
                playlists: [MusicList]? = nil, next: Int? = nil, now: MusicNow? = nil, already: Int? = nil,
                missing: Int? = nil) {
        self.job = job
        self.ok = ok
        self.error = error
        self.songs = songs
        self.playlists = playlists
        self.next = next
        self.now = now
        self.already = already
        self.missing = missing
    }

    var valid: Bool {
        UUID(uuidString: job) != nil && ok == (error == nil) && (songs?.count ?? 0) <= MusicShelf.page
            && (playlists?.count ?? 0) <= MusicShelf.page
    }
}

/// `GET /music`: the jobs not yet done, oldest first.
public struct MusicQueue: Codable, Equatable, Sendable {
    public var jobs: [MusicJob]
    public init(jobs: [MusicJob]) { self.jobs = jobs }
    public static let most = 10
}

/// `POST /music`: the answers.
public struct MusicResults: Codable, Equatable, Sendable {
    public var done: [MusicDone]
    public init(done: [MusicDone]) { self.done = done }
    public var valid: Bool { (1...MusicQueue.most).contains(done.count) && done.allSatisfy(\.valid) }
    public static let limit = 2 * 1024 * 1024
}

public enum MusicShelf {
    /// The most songs or playlists one answer holds; more go in pages (`MusicDone.next`).
    public static let page = 500
    /// The most songs one catalog search answers: Apple Music's own page.
    public static let catalogPage = 25
    /// The most songs one `add` or `make` names.
    public static let itemsMost = 100

    /// MusicKit's item ids (`i.` and letters for a library item, digits for a catalog song): a length and printable
    /// characters.
    static func isItem(_ id: String) -> Bool { Agenda.isItem(id) }

    static func isItems(_ items: [String]) -> Bool {
        (1...itemsMost).contains(items.count) && items.allSatisfy(isItem) && Set(items).count == items.count
    }

    /// A catalog song's id: digits only. Anything else is the library's.
    public static func isCatalog(_ id: String) -> Bool { !id.isEmpty && id.allSatisfy { $0.isASCII && $0.isNumber } }
}
