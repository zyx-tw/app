import MapKit
import SwiftUI
import ZyxUI
#if canImport(ZyxKit)
import ZyxKit
#endif

/// The Life page's parts (issues #356, #401), the same on the iPhone and the Mac: the last 7 days as a trail on a map
/// (`LifeMap`), today's rings (`LifeRings`) and a line of the rest (`LifeStats`). Layout A, which the owner picked on
/// 2026-12-20: the iPhone lays the map over the whole screen with the rings on a card at its foot (`LifeScreen`), the
/// Mac puts a shorter map and the rings in the tabs' column (`DeskSidebar`).

/// The trail: each leg of the 7 days a line, the newest brightest and widest, the oldest faint and thin, like a wake.
/// A leg joins 2 visits in a straight line, not the streets taken. The places stayed at are dots, bigger for more
/// hours. It opens framed on all of it, and drags and zooms like any map.
public struct LifeMap: View {
    let life: LifeSummary

    public init(life: LifeSummary) { self.life = life }

    public var body: some View {
        Map(initialPosition: .rect(frame)) {
            ForEach(life.trail) { leg in
                let fresh = freshness(leg)
                let line = leg.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                // A soft glow under the newest day alone.
                if fresh > 0.85 {
                    MapPolyline(coordinates: line)
                        .stroke(color(leg.mode).opacity(0.25), style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
                }
                MapPolyline(coordinates: line)
                    .stroke(color(leg.mode).opacity(0.12 + 0.88 * pow(fresh, 1.6)),
                            style: StrokeStyle(lineWidth: 1.5 + 4.5 * fresh, lineCap: .round, lineJoin: .round))
            }
            ForEach(life.places) { place in
                Annotation(place.name ?? "", coordinate: CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon),
                           anchor: .center) {
                    let size = 8 + min(14, sqrt(place.hours) * 1.5)
                    Circle()
                        .fill(.white)
                        .frame(width: size, height: size)
                        .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1))
                        .shadow(color: .black.opacity(0.3), radius: 2)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
    }

    /// 1 for a leg that ended now, 0 for one 7 days old.
    private func freshness(_ leg: LifeLeg) -> Double {
        max(0, min(1, 1 - (life.at - leg.end) / (7 * 86400)))
    }

    private func color(_ mode: String) -> Color {
        switch mode {
        case "walk", "run": .mint
        case "cycle": .orange
        case "ride": .blue
        default: .gray
        }
    }

    /// All the trail and the places, with room around them.
    private var frame: MKMapRect {
        let all = life.trail.flatMap(\.points) + life.places.map { LifePoint(lat: $0.lat, lon: $0.lon) }
        guard !all.isEmpty else { return .world }
        let points = all.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
        let w = max(maxX - minX, 2000), h = max(maxY - minY, 2000)
        return MKMapRect(x: minX - w * 0.15, y: minY - h * 0.15, width: w * 1.3, height: h * 1.3)
    }
}

/// Today in 3 rings: steps, exercise and last night's sleep, each against a day's usual aim.
public struct LifeRings: View {
    let today: LifeToday
    private var size: CGFloat { ChatMetrics.lifeRing }

    public init(today: LifeToday) { self.today = today }

    public var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ring("步數", today.steps.map { "\($0)" }, part: Double(today.steps ?? 0) / 8000, .mint)
            ring("運動", today.exercise.map { "\($0) 分" }, part: Double(today.exercise ?? 0) / 30, .orange)
            ring("睡眠", today.sleep.map(Self.hours), part: Double(today.sleep ?? 0) / 450, .indigo)
        }
    }

    static func hours(_ minutes: Int) -> String { "\(minutes / 60):" + String(format: "%02d", minutes % 60) }

    private func ring(_ name: String, _ value: String?, part: Double, _ tint: Color) -> some View {
        VStack(spacing: Space.tight) {
            ZStack {
                Circle().stroke(tint.opacity(0.18), lineWidth: size * 0.12)
                Circle()
                    .trim(from: 0, to: min(1, part))
                    .stroke(tint, style: StrokeStyle(lineWidth: size * 0.12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: size, height: size)
            Text(value ?? "–").font(.headline.monospacedDigit())
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(value ?? "沒有資料")")
    }
}

/// The rest of today on one line: on foot, on wheels, resting heart rate.
public struct LifeStats: View {
    let today: LifeToday

    public init(today: LifeToday) { self.today = today }

    public var body: some View {
        HStack(spacing: 0) {
            stat("figure.walk", today.walk.map { "\($0) 分" }, "走路")
            stat("tram.fill", today.ride.map { "\($0) 分" }, "搭車")
            stat("heart.fill", today.restingHeart.map { "\($0)" }, "靜止心率")
        }
    }

    private func stat(_ symbol: String, _ value: String?, _ name: String) -> some View {
        HStack(spacing: Space.tight) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(value ?? "–").font(.subheadline.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(value ?? "沒有資料")")
    }
}
