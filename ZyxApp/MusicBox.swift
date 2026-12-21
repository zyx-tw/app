import Foundation
import MusicKit
import os

/// The person's music library and the Music app on this iPhone, for Kilo (`kilo-music` on kilo, `MusicJob` on the
/// wire). The app takes kilod's queue when it comes to the front and when kilod's silent push wakes it, does each job
/// with MusicKit, and answers. There is no screen.
///
/// The app asks for access to the media library (`NSAppleMusicUsageDescription`) only once Kilo has queued a job, and
/// only in front, where the system's sheet shows. Everything read here is the person's library on the phone
/// (`MusicLibraryRequest`): recently played is the library sorted by `lastPlayedDate`, which needs no Apple Music API
/// token. A catalog search, and a catalog song named by its id (digits) to play or add, go to the Apple Music catalog
/// (`MusicCatalogSearchRequest`, `MusicCatalogResourceRequest`), which needs the MusicKit service on the App ID; a
/// catalog song is never added to the library by this app. Playing goes through `SystemMusicPlayer`, the Music app's own player, so music keeps playing when the app
/// is suspended again. Nothing is removed. Nothing here logs a title or an error's words.
actor MusicBox {
    static let shared = MusicBox()

    private static let log = Logger(subsystem: "tw.zyx.app", category: "music")
    /// The playlist each `make` made, by job id: a make handed twice answers with the first playlist.
    private static let madeKey = "music.made"
    /// The songs each `add` put in a playlist and when, by playlist id (see `add`).
    private static let addedKey = "music.added"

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
        guard let queue = await Rerun.read({ try await api.music() }), !queue.jobs.isEmpty else { return [] }
        guard let allowed = await access(front: front) else { return [] }  // Not asked yet: waits for the front.
        var done: [MusicDone] = []
        for job in queue.jobs {
            if !job.valid {
                done.append(MusicDone(job: job.id, ok: false, error: .invalid))
            } else if !allowed {
                done.append(MusicDone(job: job.id, ok: false, error: .notAllowed))
            } else {
                done.append(await run(job))
            }
        }
        Self.log.info("music: \(done.filter(\.ok).count) done, \(done.filter { !$0.ok }.count) not")
        do {
            try await api.musicDone(MusicResults(done: done))
        } catch {
            // kilod hands the jobs again: a read reads again, a make finds its playlist, an add adds nothing twice.
            Self.log.error("music: kilod did not take the answers: \(error.localizedDescription)")
        }
        if queue.jobs.count == MusicQueue.most, !done.isEmpty { gate.more() }
        let jobs = Dictionary(queue.jobs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return done.compactMap { answer in jobs[answer.job].map { Self.did($0, answer) } }
    }

    /// One answer as the notification counts it.
    private static func did(_ job: MusicJob, _ answer: MusicDone) -> PhoneDid {
        PhoneDid(.music, {
            switch job.op {
            case .songs, .playlists, .tracks, .search, .now: .read
            case .add: .put
            case .make: .make
            case .play: .play
            case .pause: .pause
            }
        }(), ok: answer.ok, count: max(1, (job.items?.count ?? 1) - (answer.already ?? 0)))
    }

    /// True with access, false when refused, nil when the person was not asked yet and cannot be now.
    private func access(front: Bool) async -> Bool? {
        switch MusicAuthorization.currentStatus {
        case .authorized: return true
        case .notDetermined:
            guard front else { return nil }
            return await MusicAuthorization.request() == .authorized
        default: return false
        }
    }

    // MARK: - Jobs

    func run(_ job: MusicJob) async -> MusicDone {
        do {
            switch job.op {
            case .songs: return try await songs(job)
            case .playlists: return try await playlists(job)
            case .tracks: return try await tracks(job)
            case .search: return try await search(job)
            case .add: return try await add(job)
            case .make: return try await make(job)
            case .play: return try await play(job)
            case .pause: return await MusicDone(job: job.id, ok: true, now: Self.pause())
            case .now:
                var now = await Self.now()
                now.catalog = try? await MusicSubscription.current.canPlayCatalogContent
                return MusicDone(job: job.id, ok: true, now: now)
            }
        } catch let failure as Failed {
            return MusicDone(job: job.id, ok: false, error: failure.reason)
        } catch {
            return MusicDone(job: job.id, ok: false, error: .refused)
        }
    }

    private struct Failed: Error { let reason: MusicFailure }

    private func songs(_ job: MusicJob) async throws -> MusicDone {
        var request = MusicLibraryRequest<Song>()
        if let text = job.text { request.filter(text: text) }
        switch job.sort ?? .title {
        case .title: request.sort(by: \.title, ascending: true)
        case .added: request.sort(by: \.libraryAddedDate, ascending: false)
        case .played: request.sort(by: \.lastPlayedDate, ascending: false)
        case .count: request.sort(by: \.playCount, ascending: false)
        }
        let offset = job.offset ?? 0, limit = job.limit ?? 50
        request.offset = offset
        request.limit = limit
        let found = try await request.response().items.map(Self.song)
        return MusicDone(job: job.id, ok: true, songs: found, next: found.count == limit ? offset + limit : nil)
    }

    private func playlists(_ job: MusicJob) async throws -> MusicDone {
        var request = MusicLibraryRequest<Playlist>()
        switch job.sort ?? .title {
        case .title, .count: request.sort(by: \.name, ascending: true)
        case .added: request.sort(by: \.libraryAddedDate, ascending: false)
        case .played: request.sort(by: \.lastPlayedDate, ascending: false)
        }
        let offset = job.offset ?? 0, limit = job.limit ?? 50
        request.offset = offset
        request.limit = limit
        let found = try await request.response().items.map { Self.list($0) }
        return MusicDone(job: job.id, ok: true, playlists: found, next: found.count == limit ? offset + limit : nil)
    }

    private func tracks(_ job: MusicJob) async throws -> MusicDone {
        guard let id = job.playlist, let playlist = try await Self.playlist(id) else { throw Failed(reason: .notFound) }
        let all = try await Self.tracks(of: playlist)
        let offset = job.offset ?? 0, limit = job.limit ?? 50
        let page = offset < all.count ? Array(all[offset..<min(all.count, offset + limit)]) : []
        return MusicDone(job: job.id, ok: true, songs: page, playlists: [Self.list(playlist, count: all.count)],
                         next: offset + page.count < all.count ? offset + page.count : nil)
    }

    /// Songs in the Apple Music catalog, Apple's best matches first.
    private func search(_ job: MusicJob) async throws -> MusicDone {
        guard let text = job.text else { throw Failed(reason: .invalid) }
        var request = MusicCatalogSearchRequest(term: text, types: [Song.self])
        let offset = job.offset ?? 0, limit = job.limit ?? 10
        request.offset = offset
        request.limit = limit
        let response: MusicCatalogSearchResponse
        do {
            response = try await request.response()
        } catch {
            throw Failed(reason: .noCatalog)
        }
        let found = response.songs.map(Self.song)
        return MusicDone(job: job.id, ok: true, songs: found,
                         next: response.songs.hasNextBatch ? offset + found.count : nil)
    }

    private func add(_ job: MusicJob) async throws -> MusicDone {
        guard let id = job.playlist, let playlist = try await Self.playlist(id) else { throw Failed(reason: .notFound) }
        let items = job.items ?? []
        let found = try await Self.songs(items)
        guard !found.isEmpty else { throw Failed(reason: .notFound) }
        // The library answers a read made just after a write with the playlist as it was, for a few seconds: what
        // this app added in the last 10 minutes is kept by playlist, so a second add soon after does not add a song
        // twice. Older adds are left to the read, so a song the person took out may be added again.
        let now = Date().timeIntervalSince1970
        var added = (UserDefaults.standard.dictionary(forKey: Self.addedKey) as? [String: [String: Double]] ?? [:])
            .mapValues { $0.filter { now - $0.value < 600 } }.filter { !$0.value.isEmpty }
        let before = try await Self.tracks(of: playlist)
        let there = Set(before.map(\.id)).union((added[id] ?? [:]).keys)
        // A playlist's tracks carry library ids, never catalog ones: a catalog song is there when a track has its
        // title and artist.
        let named = Set(before.map { Self.name($0.title, $0.artist) })
        var already = 0, adding = 0
        // In the order Kilo named them.
        for item in items {
            guard let song = found.first(where: { $0.id.rawValue == item }) else { continue }
            if there.contains(item) || MusicShelf.isCatalog(item) && named.contains(Self.name(song.title, song.artistName)) {
                already += 1
                continue
            }
            do {
                try await MusicLibrary.shared.add(song, to: playlist)
                adding += 1
                added[id, default: [:]][item] = now
                UserDefaults.standard.set(added, forKey: Self.addedKey)
            } catch MusicLibrary.Error.itemAlreadyAdded {
                already += 1
            } catch MusicLibrary.Error.permissionDenied, MusicLibrary.Error.playlistNotInLibrary {
                throw Failed(reason: .notEditable)
            } catch {
                throw Failed(reason: .refused)
            }
        }
        // Reads again until the songs added show, for 3 seconds at most.
        var after = playlist, count = before.count
        for _ in 0..<6 {
            after = try await Self.playlist(id) ?? playlist
            count = try await Self.tracks(of: after).count
            if adding == 0 || count >= before.count + adding { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return MusicDone(job: job.id, ok: true, playlists: [Self.list(after, count: count)], already: already,
                         missing: items.count - found.count)
    }

    private func make(_ job: MusicJob) async throws -> MusicDone {
        var made = UserDefaults.standard.dictionary(forKey: Self.madeKey) as? [String: String] ?? [:]
        var playlist: Playlist?
        if let id = made[job.id] { playlist = try await Self.playlist(id) }
        if playlist == nil {
            guard let name = job.name else { throw Failed(reason: .invalid) }
            let new: Playlist
            do {
                new = try await MusicLibrary.shared.createPlaylist(name: name)
            } catch {
                throw Failed(reason: .refused)
            }
            made[job.id] = new.id.rawValue
            UserDefaults.standard.set(made, forKey: Self.madeKey)
            playlist = new
        }
        guard let playlist else { throw Failed(reason: .refused) }
        if job.items != nil {
            var adding = job
            adding.op = .add
            adding.name = nil
            adding.playlist = playlist.id.rawValue
            var answer = try await add(adding)
            answer.job = job.id
            return answer
        }
        return MusicDone(job: job.id, ok: true, playlists: [Self.list(playlist, count: 0)])
    }

    private func play(_ job: MusicJob) async throws -> MusicDone {
        var missing = 0
        if let ids = job.items ?? job.song.map({ [$0] }) {
            let songs = try await Self.songs(ids)
            guard !songs.isEmpty else { throw Failed(reason: .notFound) }
            missing = ids.count - songs.count
            await Self.queue(songs)
        } else if let id = job.playlist {
            guard let playlist = try await Self.playlist(id) else { throw Failed(reason: .notFound) }
            await Self.queue(playlist)
        }
        guard await Self.play() else { throw Failed(reason: .cannotPlay) }
        return MusicDone(job: job.id, ok: true, now: await Self.now(), missing: missing > 0 ? missing : nil)
    }

    // MARK: - The Music app's player

    @MainActor private static func queue(_ songs: [Song]) { SystemMusicPlayer.shared.queue = MusicPlayer.Queue(for: songs) }
    @MainActor private static func queue(_ playlist: Playlist) { SystemMusicPlayer.shared.queue = MusicPlayer.Queue(for: [playlist]) }

    @MainActor private static func play() async -> Bool {
        do {
            try await SystemMusicPlayer.shared.play()
        } catch {
            return false
        }
        // The state follows a moment after the call.
        try? await Task.sleep(for: .milliseconds(600))
        return true
    }

    @MainActor private static func pause() async -> MusicNow {
        SystemMusicPlayer.shared.pause()
        try? await Task.sleep(for: .milliseconds(300))
        return now()
    }

    @MainActor private static func now() -> MusicNow {
        let player = SystemMusicPlayer.shared
        let state: String
        switch player.state.playbackStatus {
        case .playing: state = "playing"
        case .paused: state = "paused"
        case .interrupted: state = "interrupted"
        case .seekingForward, .seekingBackward: state = "seeking"
        default: state = "stopped"
        }
        var song: MusicSong?
        if let entry = player.queue.currentEntry {
            if case .song(let item)? = entry.item {
                song = Self.song(item)
            } else {
                song = MusicSong(id: "", title: entry.title, artist: entry.subtitle)
            }
        }
        return MusicNow(state: state, song: song, time: song == nil ? nil : player.playbackTime)
    }

    // MARK: - Reading

    /// The songs named, in the order named, those not found left out: a library id from the library, a catalog id
    /// (digits) from the Apple Music catalog.
    private static func songs(_ ids: [String]) async throws -> [Song] {
        let library = ids.filter { !MusicShelf.isCatalog($0) }
        let catalog = ids.filter(MusicShelf.isCatalog)
        var found: [String: Song] = [:]
        if !library.isEmpty {
            var request = MusicLibraryRequest<Song>()
            request.filter(matching: \.id, memberOf: library.map { MusicItemID($0) })
            request.limit = library.count
            for song in try await request.response().items { found[song.id.rawValue] = song }
        }
        if !catalog.isEmpty {
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: catalog.map { MusicItemID($0) })
            do {
                for song in try await request.response().items { found[song.id.rawValue] = song }
            } catch {
                throw Failed(reason: .noCatalog)
            }
        }
        return ids.compactMap { found[$0] }
    }

    private static func name(_ title: String, _ artist: String?) -> String {
        title.lowercased() + "\u{1}" + (artist ?? "").lowercased()
    }

    private static func playlist(_ id: String) async throws -> Playlist? {
        var request = MusicLibraryRequest<Playlist>()
        request.filter(matching: \.id, equalTo: MusicItemID(id))
        return try await request.response().items.first
    }

    private static func tracks(of playlist: Playlist) async throws -> [MusicSong] {
        let full = try await playlist.with([.tracks])
        return (full.tracks ?? []).map { track in
            MusicSong(id: track.id.rawValue, title: track.title, artist: track.artistName, album: track.albumTitle,
                      duration: track.duration)
        }
    }

    static func song(_ song: Song) -> MusicSong {
        MusicSong(id: song.id.rawValue, title: song.title, artist: song.artistName, album: song.albumTitle,
                  duration: song.duration, added: song.libraryAddedDate?.timeIntervalSince1970,
                  played: song.lastPlayedDate?.timeIntervalSince1970, plays: song.playCount)
    }

    static func list(_ playlist: Playlist, count: Int? = nil) -> MusicList {
        MusicList(id: playlist.id.rawValue, name: playlist.name, curator: playlist.curatorName,
                  added: playlist.libraryAddedDate?.timeIntervalSince1970,
                  played: playlist.lastPlayedDate?.timeIntervalSince1970, count: count)
    }
}
