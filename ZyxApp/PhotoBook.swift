import CoreLocation
import Foundation
import MapKit
import os
import Photos
import UIKit

/// The person's photo library on this iPhone, for Kilo (`kilo-photos` on kilo, `PhotoJob` on the wire). The app takes
/// kilod's queue when it comes to the front and when kilod's silent push wakes it, does each job with PhotoKit, and
/// answers. There is no screen.
///
/// The app asks for read and write access only once Kilo has queued a job, and only in front, where the system's sheet
/// shows. With limited access every answer says so: a search sees only the pictures the person chose. PhotoKit has no
/// predicate for a place, so a search by place reads the location of every picture the date range and the album let
/// through, on the phone. A place named in words is found on the map on the phone (MapKit), never by another service.
/// Nothing is deleted and nothing is taken out of an album. Nothing here logs a title, a place or an error's words.
actor PhotoBook {
    static let shared = PhotoBook()

    private static let log = Logger(subsystem: "tw.zyx.app", category: "photos")
    /// The album each `make` made, by job id: a make handed twice answers with the first album.
    private static let madeKey = "photos.made"
    /// The most seconds `look` waits for a picture: a silent push gives the app 30 for everything.
    private static let lookFor: Double = 20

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
        guard let queue = await Rerun.read({ try await api.photos() }), !queue.jobs.isEmpty else { return [] }
        guard let allowed = await access(front: front) else { return [] }  // Not asked yet: waits for the front.
        var done: [PhotoDone] = []
        for job in queue.jobs {
            if !job.valid {
                done.append(PhotoDone(job: job.id, ok: false, error: .invalid))
            } else if !allowed {
                done.append(PhotoDone(job: job.id, ok: false, error: .notAllowed))
            } else {
                var answer = await run(job)
                // A picture still in iCloud that did not come in time: no answer, so kilod hands it again.
                if answer.error == .unavailable, !front { continue }
                if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited { answer.limited = true }
                done.append(answer)
            }
        }
        Self.log.info("photos: \(done.filter(\.ok).count) done, \(done.filter { !$0.ok }.count) not")
        // One job an answer: a picture is long, and kilod takes up to `PhotoResults.limit` a request.
        for answer in done {
            do {
                try await api.photosDone(PhotoResults(done: [answer]))
            } catch {
                // kilod hands the job again: a search reads again, a make finds its album, an add adds nothing twice.
                Self.log.error("photos: kilod did not take an answer: \(error.localizedDescription)")
            }
        }
        if queue.jobs.count == PhotoQueue.most, !done.isEmpty { gate.more() }
        let jobs = Dictionary(queue.jobs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return done.compactMap { answer in jobs[answer.job].map { Self.did($0, answer) } }
    }

    /// One answer as the notification counts it.
    private static func did(_ job: PhotoJob, _ answer: PhotoDone) -> PhoneDid {
        PhoneDid(.photos, {
            switch job.op {
            case .albums, .search, .look: .read
            case .add: .put
            case .make: .make
            }
        }(), ok: answer.ok, count: max(1, (job.items?.count ?? 1) - (answer.already ?? 0)))
    }

    /// True with access (full or limited), false when refused, nil when the person was not asked yet and cannot be now.
    private func access(front: Bool) async -> Bool? {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: return true
        case .notDetermined:
            guard front else { return nil }
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            return status == .authorized || status == .limited
        default: return false
        }
    }

    // MARK: - Jobs

    func run(_ job: PhotoJob) async -> PhotoDone {
        switch job.op {
        case .albums: return albums(job)
        case .search: return await search(job)
        case .look: return await look(job)
        case .add: return await add(job)
        case .make: return await make(job)
        }
    }

    private func albums(_ job: PhotoJob) -> PhotoDone {
        var out: [PhotoAlbum] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { album, _, _ in
            out.append(Self.album(album))
        }
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil).enumerateObjects { album, _, _ in
            // Hidden pictures stay hidden; an empty smart album is no help.
            guard album.assetCollectionSubtype != .smartAlbumAllHidden else { return }
            let found = Self.album(album)
            if found.count > 0 { out.append(found) }
        }
        return PhotoDone(job: job.id, ok: true, albums: Array(out.prefix(PhotoLibrary.albumsMost)), total: out.count)
    }

    private func search(_ job: PhotoJob) async -> PhotoDone {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var predicates: [NSPredicate] = []
        if let from = job.from { predicates.append(NSPredicate(format: "creationDate >= %@", Date(timeIntervalSince1970: from) as NSDate)) }
        if let to = job.to { predicates.append(NSPredicate(format: "creationDate < %@", Date(timeIntervalSince1970: to) as NSDate)) }
        switch job.kind {
        case .photo?: predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue))
        case .video?: predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue))
        case .screenshot?:
            predicates.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue))
        case .favorite?: predicates.append(NSPredicate(format: "isFavorite == YES"))
        case nil: break
        }
        if !predicates.isEmpty { options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates) }
        let found: PHFetchResult<PHAsset>
        if let id = job.album {
            guard let album = Self.collection(id) else { return PhotoDone(job: job.id, ok: false, error: .notFound) }
            found = PHAsset.fetchAssets(in: album, options: options)
        } else {
            found = PHAsset.fetchAssets(with: options)
        }
        var center = job.near
        if let place = job.where {
            center = await Self.geocode(place)
            if center == nil { return PhotoDone(job: job.id, ok: false, error: .noPlace) }
        }
        let offset = job.offset ?? 0, limit = job.limit ?? 50
        var assets: [PhotoAsset] = []
        var total = 0
        if let center {
            let meters = job.meters ?? 1000
            found.enumerateObjects { asset, _, _ in
                guard let location = asset.location else { return }
                let point = PhotoPoint(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
                guard point.metres(to: center) <= meters else { return }
                if total >= offset, assets.count < limit { assets.append(Self.asset(asset)) }
                total += 1
            }
        } else {
            total = found.count
            if offset < total {
                found.objects(at: IndexSet(offset..<min(total, offset + limit))).forEach { assets.append(Self.asset($0)) }
            }
        }
        let next = offset + assets.count < total ? offset + assets.count : nil
        return PhotoDone(job: job.id, ok: true, assets: assets, total: total, next: next,
                         near: job.where == nil ? nil : center)
    }

    private func look(_ job: PhotoJob) async -> PhotoDone {
        guard let id = job.item, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        else { return PhotoDone(job: job.id, ok: false, error: .notFound) }
        let side = Double(job.size ?? 1568)
        let longest = Double(max(asset.pixelWidth, asset.pixelHeight, 1))
        let scale = min(1, side / longest)
        let target = CGSize(width: max(1, (Double(asset.pixelWidth) * scale).rounded()),
                            height: max(1, (Double(asset.pixelHeight) * scale).rounded()))
        guard let image = await Self.image(asset, size: target), let jpeg = Self.jpeg(image)
        else { return PhotoDone(job: job.id, ok: false, error: .unavailable) }
        return PhotoDone(job: job.id, ok: true, assets: [Self.asset(asset)], picture: jpeg.base64EncodedString())
    }

    private func add(_ job: PhotoJob) async -> PhotoDone {
        guard let id = job.album, let album = Self.collection(id) else {
            return PhotoDone(job: job.id, ok: false, error: .notFound)
        }
        guard album.canPerform(.addContent) else { return PhotoDone(job: job.id, ok: false, error: .notEditable) }
        let items = job.items ?? []
        let found = PHAsset.fetchAssets(withLocalIdentifiers: items, options: nil)
        guard found.count > 0 else { return PhotoDone(job: job.id, ok: false, error: .notFound) }
        let inside = PHFetchOptions()
        inside.predicate = NSPredicate(format: "localIdentifier IN %@", items)
        var there = Set<String>()
        PHAsset.fetchAssets(in: album, options: inside).enumerateObjects { asset, _, _ in there.insert(asset.localIdentifier) }
        var adding: [String] = []
        found.enumerateObjects { asset, _, _ in if !there.contains(asset.localIdentifier) { adding.append(asset.localIdentifier) } }
        if !adding.isEmpty {
            let wanted = adding
            do {
                // The change block runs elsewhere: it finds the album and the pictures again by id.
                try await PHPhotoLibrary.shared().performChanges {
                    guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
                    else { return }
                    PHAssetCollectionChangeRequest(for: album)?
                        .addAssets(PHAsset.fetchAssets(withLocalIdentifiers: wanted, options: nil))
                }
            } catch {
                return PhotoDone(job: job.id, ok: false, error: .refused)
            }
        }
        let after = Self.collection(id).map(Self.album)
        return PhotoDone(job: job.id, ok: true, albums: after.map { [$0] }, already: there.count,
                         missing: items.count - found.count)
    }

    private func make(_ job: PhotoJob) async -> PhotoDone {
        var made = UserDefaults.standard.dictionary(forKey: Self.madeKey) as? [String: String] ?? [:]
        var albumID = made[job.id].flatMap { Self.collection($0) == nil ? nil : $0 }
        if albumID == nil {
            guard let title = job.title else { return PhotoDone(job: job.id, ok: false, error: .invalid) }
            let box = OSAllocatedUnfairLock<String?>(initialState: nil)
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                    let made = request.placeholderForCreatedAssetCollection.localIdentifier
                    box.withLock { $0 = made }
                }
            } catch {
                return PhotoDone(job: job.id, ok: false, error: .refused)
            }
            guard let id = box.withLock({ $0 }) else { return PhotoDone(job: job.id, ok: false, error: .refused) }
            albumID = id
            made[job.id] = id
            UserDefaults.standard.set(made, forKey: Self.madeKey)
        }
        guard let albumID else { return PhotoDone(job: job.id, ok: false, error: .refused) }
        if job.items != nil {
            var adding = job
            adding.album = albumID
            adding.title = nil
            adding.op = .add
            var answer = await add(adding)
            answer.job = job.id
            return answer
        }
        return PhotoDone(job: job.id, ok: true, albums: Self.collection(albumID).map { [Self.album($0)] })
    }

    // MARK: - Reading

    private static func collection(_ id: String) -> PHAssetCollection? {
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    static func album(_ album: PHAssetCollection) -> PhotoAlbum {
        let kind = album.assetCollectionType == .smartAlbum ? "smart"
            : album.assetCollectionSubtype == .albumCloudShared ? "shared" : "album"
        return PhotoAlbum(id: album.localIdentifier, title: album.localizedTitle ?? "",
                          count: PHAsset.fetchAssets(in: album, options: nil).count, kind: kind,
                          editable: album.canPerform(.addContent))
    }

    static func asset(_ asset: PHAsset) -> PhotoAsset {
        let kind: String
        switch asset.mediaType {
        case .video: kind = "video"
        case .image:
            kind = asset.mediaSubtypes.contains(.photoScreenshot) ? "screenshot"
                : asset.mediaSubtypes.contains(.photoLive) ? "live" : "photo"
        default: kind = "other"
        }
        let place = asset.location?.coordinate
        return PhotoAsset(id: asset.localIdentifier, date: asset.creationDate?.timeIntervalSince1970, kind: kind,
                          favorite: asset.isFavorite ? true : nil, width: asset.pixelWidth, height: asset.pixelHeight,
                          duration: asset.mediaType == .video ? asset.duration : nil,
                          latitude: place?.latitude, longitude: place?.longitude)
    }

    /// The picture at about `size`, from iCloud when it is not on the phone, or nil after `lookFor` seconds.
    private static func image(_ asset: PHAsset, size: CGSize) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        let once = OSAllocatedUnfairLock<CheckedContinuation<UIImage?, Never>?>(initialState: nil)
        return await withCheckedContinuation { continuation in
            once.withLock { $0 = continuation }
            // The handler may be called more than once (a degraded picture first, or an error): only the first
            // final one, or the time running out, ends the wait.
            let request = PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFit,
                                                                options: options) { image, info in
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true, image != nil { return }
                once.withLock { $0.take() }?.resume(returning: image)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + lookFor) {
                guard let waiting = once.withLock({ $0.take() }) else { return }
                PHImageManager.default().cancelImageRequest(request)
                waiting.resume(returning: nil)
            }
        }
    }

    /// A JPEG under `PhotoLibrary.pictureLimit`, or nil.
    private static func jpeg(_ image: UIImage) -> Data? {
        for quality in [0.8, 0.6, 0.4] {
            if let data = image.jpegData(compressionQuality: quality), data.count <= PhotoLibrary.pictureLimit { return data }
        }
        return nil
    }

    /// Where Apple's maps put the words, on the phone: no place leaves it for another service.
    @MainActor private static func geocode(_ place: String) async -> PhotoPoint? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = place
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        let point = item.location.coordinate
        return PhotoPoint(latitude: point.latitude, longitude: point.longitude)
    }
}

#if DEBUG
/// `-photosCheck YES` in a debug build, for the simulator: runs made-up jobs through the real PhotoKit, with access
/// granted beforehand (`xcrun simctl privacy <device> grant photos tw.zyx.app`), and writes each step's verdict to
/// `photos-check.json` in the app's documents. Nothing reaches kilod. It saves one made-up picture (a date in 2001 and
/// a made-up place) and one album named `test: 相簿` each run: PhotoKit asks the person before any delete.
extension PhotoBook {
    static var checking: Bool { UserDefaults.standard.bool(forKey: "photosCheck") }

    func check() async {
        var steps: [[String: String]] = []
        func step(_ name: String, _ ok: Bool, _ note: String = "") {
            steps.append(["step": name, "ok": ok ? "yes" : "no", "note": note])
            write(steps, done: false)
        }
        let until = Date().timeIntervalSince1970 + 600
        func job(_ op: PhotoOp, id: String = UUID().uuidString, from: Double? = nil, to: Double? = nil,
                 album: String? = nil, near: PhotoPoint? = nil, place: String? = nil, meters: Double? = nil,
                 kind: PhotoKind? = nil, item: String? = nil, items: [String]? = nil, size: Int? = nil,
                 title: String? = nil) -> PhotoJob {
            let searching = op == .search
            return PhotoJob(id: id, op: op, until: until, from: from, to: to, album: album, near: near, where: place,
                            meters: meters, kind: kind, offset: searching ? 0 : nil, limit: searching ? 100 : nil,
                            item: item, items: items, size: size, title: title)
        }
        step("photos allowed", PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized)
        // A made-up picture, taken on 2001-02-03 at a made-up spot in Taipei.
        let taken = Date(timeIntervalSince1970: 981_158_400)
        let spot = PhotoPoint(latitude: 25.0330, longitude: 121.5654)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 600)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        }
        let box = OSAllocatedUnfairLock<String?>(initialState: nil)
        let saved = (try? await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetChangeRequest.creationRequestForAsset(from: picture)
            request.creationDate = taken
            request.location = CLLocation(latitude: spot.latitude, longitude: spot.longitude)
            let made = request.placeholderForCreatedAsset?.localIdentifier
            box.withLock { $0 = made }
        }) != nil
        let id = box.withLock { $0 }
        step("save a made-up picture", saved && id != nil)
        guard let id else { return write(steps, done: true) }
        let day = (from: taken.timeIntervalSince1970 - 3600, to: taken.timeIntervalSince1970 + 3600)
        let byDate = await run(job(.search, from: day.from, to: day.to))
        step("search by date", byDate.ok && byDate.assets?.contains { $0.id == id } == true, "\(byDate.total ?? -1) found")
        step("with its place", byDate.assets?.first { $0.id == id }?.latitude.map { abs($0 - spot.latitude) < 0.001 } == true)
        let near = await run(job(.search, from: day.from, to: day.to, near: PhotoPoint(latitude: 25.0335, longitude: 121.5650), meters: 500))
        step("search near a place", near.assets?.contains { $0.id == id } == true)
        let far = await run(job(.search, from: day.from, to: day.to, near: PhotoPoint(latitude: 22.6, longitude: 120.3), meters: 500))
        step("and not far from it", far.ok && far.assets?.contains { $0.id == id } == false)
        let named = await run(job(.search, from: day.from, to: day.to, place: "台北101", meters: 3000))
        step("search by place name", named.assets?.contains { $0.id == id } == true,
             named.error?.rawValue ?? "near \(named.near.map { "\($0.latitude),\($0.longitude)" } ?? "none")")
        let shots = await run(job(.search, from: day.from, to: day.to, kind: .screenshot))
        step("a kind keeps to it", shots.ok && shots.assets?.contains { $0.id == id } == false)
        // Look at it.
        let look = await run(job(.look, item: id, size: 512))
        let image = look.picture.flatMap { Data(base64Encoded: $0) }.flatMap(UIImage.init(data:))
        step("look at one", look.ok && image != nil && max(image?.size.width ?? 999, image?.size.height ?? 999) <= 512
             && look.valid, look.error?.rawValue ?? "\(image?.size.width ?? 0)x\(image?.size.height ?? 0)")
        // Make an album twice: one album.
        let makeID = UUID().uuidString
        let make = job(.make, id: makeID, title: "test: 相簿")
        let first = await run(make), again = await run(make)
        let album = first.albums?.first
        step("make an album", first.ok && album?.editable == true && album?.count == 0, first.error?.rawValue ?? "")
        step("a make handed twice makes one", again.albums?.first?.id == album?.id)
        guard let album else { return write(steps, done: true) }
        let added = await run(job(.add, album: album.id, items: [id, "00000000-0000-0000-0000-000000000000/L0/001"]))
        step("add to an album", added.ok && added.albums?.first?.count == 1 && added.missing == 1 && added.already == 0,
             added.error?.rawValue ?? "")
        let twice = await run(job(.add, album: album.id, items: [id]))
        step("adding again adds nothing", twice.ok && twice.albums?.first?.count == 1 && twice.already == 1)
        let inside = await run(job(.search, album: album.id))
        step("search an album", inside.ok && inside.assets?.map(\.id) == [id])
        let list = await run(job(.albums))
        step("list albums", list.albums?.contains { $0.id == album.id && $0.title == "test: 相簿" } == true,
             "\(list.albums?.count ?? -1) albums")
        if let smart = list.albums?.first(where: { $0.kind == "smart" }) {
            let refused = await run(job(.add, album: smart.id, items: [id]))
            step("a smart album takes nothing", refused.error == .notEditable && !smart.editable)
        } else {
            step("a smart album takes nothing", false, "no smart album listed")
        }
        let withItems = await run(job(.make, items: [id], title: "test: 相簿"))
        step("make with pictures", withItems.ok && withItems.albums?.first?.count == 1, withItems.error?.rawValue ?? "")
        step("an invalid job is refused", !job(.add, album: album.id, items: []).valid
             && !job(.look, item: id, size: 333).valid && !job(.search, near: spot, place: "x").valid)
        write(steps, done: true)
    }

    /// `photos-check.json` once the check ends; `photos-check.part.json` while it runs.
    private func write(_ steps: [[String: String]], done: Bool) {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? JSONSerialization.data(withJSONObject: steps, options: [.prettyPrinted])
            .write(to: folder.appendingPathComponent(done ? "photos-check.json" : "photos-check.part.json"))
    }
}
#endif
