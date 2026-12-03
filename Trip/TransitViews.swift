import SwiftUI

/// A line's name on its color, like the line marks on Japanese station signs.
struct LineChip: View {
    let name: String
    let color: String

    var body: some View {
        Text(name)
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, Space.small)
            .padding(.vertical, Space.hairline)
            .background(Color(hex: color) ?? .gray, in: .capsule)
    }
}

/// A line's status: a delay or a suspension, with what the operator says.
struct AlertBox: View {
    let alert: LineAlert
    var line: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Label(line.map { "\($0)：\(alert.title)" } ?? alert.title, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            if !alert.text.isEmpty {
                Text(alert.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.medium)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: Corner.bubble))
    }
}

/// A trip in one line: when, how long, and which lines.
struct TripLine: View {
    let trip: Route.Trip

    var body: some View {
        HStack(spacing: Space.small) {
            Text("\(trip.departs)–\(trip.arrives)")
                .monospacedDigit()
                .layoutPriority(1)
            Text("\(trip.minutes) 分")
                .foregroundStyle(.secondary)
            ForEach(trip.rides, id: \.self) { ride in
                LineChip(name: ride.name, color: ride.color)
            }
            if !trip.alerts.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("誤點")
            }
        }
        .font(.subheadline)
        .lineLimit(1)
    }
}

/// The route's summary under the place's name on its card.
struct RouteLine: View {
    let route: Route
    let chosen: Int

    var body: some View {
        if let trip = route.trips?[safe: chosen] {
            TripLine(trip: trip)
        } else {
            Text("步行 \(route.minutes) 分" + (route.meters.map { String(format: "，%.1f 公里", Double($0) / 1000) } ?? ""))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

/// The open card of a route: line status first, then every trip to pick from.
struct TripList: View {
    let route: Route
    let chosen: Int
    let onChoose: (Int) -> Void
    /// When to leave; nil for now.
    @Binding var at: Date?
    var origin = RouteOrigin()
    /// Asks for the trips after the last one, as it comes into view.
    var onMore: () -> Void = {}

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Space.medium) {
            HStack(spacing: Space.small) {
                OriginChooser(origin: origin)
                TimeChooser(at: $at)
            }
            if let trip = route.trips?[safe: chosen] {
                ForEach(trip.rides.filter { $0.alert != nil }, id: \.self) { ride in
                    AlertBox(alert: ride.alert!, line: ride.name)
                }
            }
            ForEach(Array((route.trips ?? []).enumerated()), id: \.offset) { i, trip in
                Button {
                    onChoose(i)
                } label: {
                    VStack(alignment: .leading, spacing: Space.tight) {
                        TripLine(trip: trip)
                        Text(trip.rides.map { "\($0.from) → \($0.to)" }.joined(separator: "，"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.medium)
                    .background(i == chosen ? Color.primary.opacity(0.1) : .clear, in: .rect(cornerRadius: Corner.inner))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onAppear { if i == (route.trips?.count ?? 0) - 1 { onMore() } }
            }
        }
    }
}

/// Where a route starts: the person (nil) or one of the trip's places, and how to pick another.
struct RouteOrigin {
    var place: Place? = nil
    /// The places it may start from: the trip's plan first, then what was saved.
    var places: [Place] = []
    var pick: (Place?) -> Void = { _ in }
}

/// The start of a route, as a capsule beside its time: here, or a place of the trip.
struct OriginChooser: View {
    let origin: RouteOrigin

    var body: some View {
        Menu {
            Button("目前位置", systemImage: "location") { origin.pick(nil) }
            Section("行程") {
                ForEach(origin.places.filter { $0.day != nil }) { place in
                    Button("\(place.emoji) \(place.title)") { origin.pick(place) }
                }
            }
            Section("收藏") {
                ForEach(origin.places.filter { $0.day == nil }) { place in
                    Button("\(place.emoji) \(place.title)") { origin.pick(place) }
                }
            }
        } label: {
            Label(origin.place?.title ?? "目前位置", systemImage: origin.place == nil ? "location" : "mappin")
                .lineLimit(1)
                .padding(.horizontal, Space.large)
                .frame(height: Control.field)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .font(.subheadline)
        .accessibilityLabel("出發地")
    }
}
