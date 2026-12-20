import MapKit
import SwiftUI
import ZyxUI
#if canImport(ZyxKit)
import ZyxKit
#endif

/// The Life page's parts (issues #356, #401), the same on the iPhone and the Mac: the last 7 days as a trail on a map
/// (`LifeMap`) and today's numbers (`LifeNumbers`). Layout A, which the owner picked on
/// 2026-12-20: the iPhone lays the map over the whole screen with the rings on a card at its foot (`LifeScreen`), the
/// Mac puts a shorter map and the rings in the tabs' column (`DeskSidebar`).

/// The trail: the 7 days' legs in one color, the newest the most opaque, the oldest faint, so the week reads as a
/// wake. A leg with points on the way (the phone's significant location changes) follows them; a leg of 2 points
/// alone takes the way Apple Maps finds between them (on foot or by car, as the person moved) and is not drawn until
/// it has one, nor at all when there is none: a straight line across the map says nothing true. The known places
/// (`LifePlace.emoji`) are emoji stickers, as trip.zyx.tw marks places; the others are not marked. It opens framed on
/// all of it, and drags and zooms like any map.
public struct LifeMap: View {
    let life: LifeSummary
    /// The way Apple Maps found for each leg of 2 points, by the leg's start.
    @State private var roads: [Double: [CLLocationCoordinate2D]] = [:]

    public init(life: LifeSummary) { self.life = life }

    public var body: some View {
        Map(initialPosition: .rect(frame)) {
            ForEach(life.trail) { leg in
                if let line = leg.points.count > 2 ? leg.points.map(\.coordinate) : roads[leg.id] {
                    MapPolyline(coordinates: line)
                        .stroke(Self.tint.opacity(0.15 + 0.85 * freshness(leg)),
                                style: StrokeStyle(lineWidth: ChatMetrics.lifeLine, lineCap: .round, lineJoin: .round))
                }
            }
            ForEach(life.places.filter { $0.emoji != nil }) { place in
                Annotation(place.name ?? "", coordinate: CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon),
                           anchor: .center) {
                    EmojiSticker(emoji: place.emoji ?? "", size: ChatMetrics.lifePin)
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                        .accessibilityLabel(place.name ?? "")
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .task(id: life.at) { await findRoads() }
    }

    /// The one color of the trail.
    static let tint = Color.cyan

    /// 1 for a leg that ended now, 0 for one 7 days old.
    private func freshness(_ leg: LifeLeg) -> Double {
        max(0, min(1, 1 - (life.at - leg.end) / (7 * 86400)))
    }

    /// Asks Apple Maps for the way of each leg of 2 points, one at a time, newest first, each way asked once a launch.
    private func findRoads() async {
        for leg in life.trail.reversed() where leg.points.count == 2 && roads[leg.id] == nil {
            guard !Task.isCancelled else { return }
            if let way = await LifeRoads.shared.way(leg) { roads[leg.id] = way }
        }
    }

    /// All the trail and the known places, with room around them.
    private var frame: MKMapRect {
        let all = life.trail.flatMap(\.points) + life.places.filter { $0.emoji != nil }.map { LifePoint(lat: $0.lat, lon: $0.lon) }
        guard !all.isEmpty else { return .world }
        let points = all.map { MKMapPoint($0.coordinate) }
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
        let w = max(maxX - minX, 2000), h = max(maxY - minY, 2000)
        return MKMapRect(x: minX - w * 0.15, y: minY - h * 0.15, width: w * 1.3, height: h * 1.3)
    }
}

extension LifePoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// The ways Apple Maps found between 2 points, kept for the app's life, so a page opened again asks nothing. The
/// points go to Apple (as Apple Maps' own map tiles and search do), and nowhere else.
@MainActor
final class LifeRoads {
    static let shared = LifeRoads()
    private var found: [String: [CLLocationCoordinate2D]] = [:]
    private var none: Set<String> = []

    func way(_ leg: LifeLeg) async -> [CLLocationCoordinate2D]? {
        guard let a = leg.points.first, let b = leg.points.last else { return nil }
        let metres = MKMapPoint(a.coordinate).distance(to: MKMapPoint(b.coordinate))
        // On foot, by bike or running: the walking way; in a car, a bus or a train, or unknown and far, the road.
        let car = leg.mode == "ride" || (leg.mode == "unknown" && metres > 1500)
        let key = String(format: "%.4f,%.4f,%.4f,%.4f,%d", a.lat, a.lon, b.lat, b.lon, car ? 1 : 0)
        if let way = found[key] { return way }
        if none.contains(key) { return nil }
        let request = MKDirections.Request()
        request.source = MKMapItem(location: CLLocation(latitude: a.lat, longitude: a.lon), address: nil)
        request.destination = MKMapItem(location: CLLocation(latitude: b.lat, longitude: b.lon), address: nil)
        request.transportType = car ? .automobile : .walking
        for attempt in 0..<2 {
            do {
                let answer = try await MKDirections(request: request).calculate()
                guard let route = answer.routes.first else { break }
                var line = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: route.polyline.pointCount)
                route.polyline.getCoordinates(&line, range: NSRange(location: 0, length: line.count))
                found[key] = line
                return line
            } catch let error as MKError where error.code == .loadingThrottled && attempt == 0 {
                // Apple Maps takes about 50 asks a minute from one app: wait, then once more.
                try? await Task.sleep(for: .seconds(10))
            } catch {
                break
            }
        }
        none.insert(key)
        return nil
    }
}

/// Today in 3 equal columns: steps, exercise and last night's sleep as rings against a day's usual aim, and under
/// them, column for column, time on foot, time on wheels and the resting heart rate. Spaced as ui.zyx.tw's stats:
/// 12 points between rows and between an icon and its number, 24 between columns.
public struct LifeNumbers: View {
    let today: LifeToday
    private var size: CGFloat { ChatMetrics.lifeRing }

    public init(today: LifeToday) { self.today = today }

    public var body: some View {
        Grid(horizontalSpacing: Space.section, verticalSpacing: Space.medium) {
            GridRow {
                ring("步數", today.steps.map { "\($0)" }, part: Double(today.steps ?? 0) / 8000, .mint)
                ring("運動", today.exercise.map { "\($0) 分" }, part: Double(today.exercise ?? 0) / 30, .orange)
                ring("睡眠", today.sleep.map(Self.hours), part: Double(today.sleep ?? 0) / 450, .indigo)
            }
            Divider()
            GridRow {
                stat("figure.walk", today.walk.map { "\($0) 分" }, "走路")
                stat("tram.fill", today.ride.map { "\($0) 分" }, "搭車")
                stat("heart.fill", today.restingHeart.map { "\($0)" }, "靜止心率")
            }
        }
    }

    static func hours(_ minutes: Int) -> String { "\(minutes / 60):" + String(format: "%02d", minutes % 60) }

    private func ring(_ name: String, _ value: String?, part: Double, _ tint: Color) -> some View {
        VStack(spacing: Space.small) {
            ZStack {
                Circle().stroke(tint.opacity(0.18), lineWidth: size * 0.17)
                Circle()
                    .trim(from: 0, to: min(1, part))
                    .stroke(tint, style: StrokeStyle(lineWidth: size * 0.17, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: size, height: size)
            VStack(spacing: Space.tight) {
                Text(value ?? "–").font(.headline.monospacedDigit())
                Text(name).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(value ?? "沒有資料")")
    }

    private func stat(_ symbol: String, _ value: String?, _ name: String) -> some View {
        HStack(spacing: Space.medium) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(value ?? "–").font(.subheadline.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(value ?? "沒有資料")")
    }
}
