import CoreLocation
import SwiftUI

/// What a card along the bottom shows: a place of the trip, or a station tapped on the map.
enum Card: Identifiable, Hashable {
    case place(Place)
    case station(Stations.Station)

    var id: String {
        switch self {
        case .place(let place): "place \(place.id)"
        case .station(let station): "station \(station.id)"
        }
    }

    var coordinate: CLLocationCoordinate2D {
        switch self {
        case .place(let place): place.coordinate
        case .station(let station): station.coordinate
        }
    }
}

/// A station's departure board, a page at a time from a chosen time or now.
@MainActor
@Observable
final class DepartureBoard {
    let station: Stations.Station
    /// The time the board starts from; nil for now.
    var start: Date? {
        didSet { reload() }
    }
    private(set) var rows: [Departure] = []
    private(set) var loading = true
    private(set) var failed = false

    /// Where the next page starts, the time of the last train so far.
    private var next: Date?
    private var seen: Set<String> = []
    private var task: Task<Void, Never>?

    init(station: Stations.Station) {
        self.station = station
        reload()
    }

    /// Called as the last row comes into view.
    func more() {
        guard !loading, !failed, let next else { return }
        load(from: next)
    }

    func retry() { reload() }

    private func reload() {
        task?.cancel()
        rows = []
        seen = []
        next = nil
        failed = false
        load(from: start)
    }

    private func load(from: Date?) {
        loading = true
        task = Task {
            defer { loading = false }
            let base = from ?? .now
            guard let page = try? await TripAPI.departures(from: station, at: from) else {
                if !Task.isCancelled { failed = rows.isEmpty }
                return
            }
            guard !Task.isCancelled else { return }
            // A page starts at the last train's minute, so trains sharing that minute come again.
            let fresh = page.filter { seen.insert("\($0.time) \($0.line) \($0.headsign)").inserted }
            rows += fresh
            let last = page.last.flatMap { TripAPI.date(of: $0.time, after: base) }
            next = fresh.isEmpty ? nil : last
        }
    }
}

/// A station on a card: its line status, then the trains leaving it, to search and page through.
struct StationCard: View {
    let board: DepartureBoard
    let unfold: Double
    let height: CGFloat
    var onClose: () -> Void = {}
    var onFit: (CGFloat) -> Void = { _ in }

    @State private var search = ""
    @FocusState private var searching: Bool

    private var station: Stations.Station { board.station }

    private var shown: [Departure] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return board.rows }
        return board.rows.filter { "\($0.line) \($0.headsign)".lowercased().contains(q) }
    }

    /// Each line's status once, with the line's name.
    private var alerts: [(line: String, alert: LineAlert)] {
        var out: [(line: String, alert: LineAlert)] = []
        for d in board.rows {
            if let alert = d.alert, !out.contains(where: { $0.alert == alert }) { out.append((d.line, alert)) }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: PlaceCard.height)
                .padding(.horizontal, PlaceCard.padding)
            if unfold > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("搜尋路線或方向", text: $search)
                            .focused($searching)
                            .textFieldStyle(.plain)
                            .submitLabel(.search)
                            .padding(.horizontal, 14)
                            .frame(height: 40)
                            .glassEffect(.regular, in: .capsule)
                        TimeChooser(at: Binding(get: { board.start }, set: { board.start = $0 }))
                    }
                    .padding(.horizontal, PlaceCard.padding)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(alerts, id: \.alert) { item in
                                AlertBox(alert: item.alert, line: item.line)
                                    .padding(.bottom, 12)
                            }
                            ForEach(shown, id: \.self) { d in
                                DepartureRow(departure: d)
                                    .onAppear { if d == board.rows.last { board.more() } }
                            }
                            if board.loading {
                                ProgressView().frame(maxWidth: .infinity).padding()
                            } else if board.failed {
                                VStack(spacing: 8) {
                                    Text("拿不到發車資訊")
                                        .foregroundStyle(.secondary)
                                    Button("重試") { board.retry() }
                                        .buttonStyle(.glass)
                                }
                                .frame(maxWidth: .infinity)
                                .padding()
                            }
                        }
                        .padding(.horizontal, PlaceCard.padding)
                        .padding(.bottom, 24)
                    }
                    .scrollIndicators(.hidden)
                }
                .opacity(unfold)
                // Taps inside go to the field and the rows, not to the row of cards, which would fold this one.
                .contentShape(.rect)
                .onTapGesture {}
            }
        }
        .onAppear {
            onFit(PlaceCard.maxOpenHeight)
            #if DEBUG
            // `-focusSearch 1` puts the cursor in the search, to see the card above the keyboard without a tap.
            if UserDefaults.standard.bool(forKey: "focusSearch") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { searching = true }
            }
            #endif
        }
        .frame(height: height, alignment: .top)
        .clipShape(ConcentricRectangle(corners: .concentric(minimum: 28), isUniform: true))
        .glassEffect(.regular, in: ConcentricRectangle(corners: .concentric(minimum: 28), isUniform: true))
        .contentShape(ConcentricRectangle(corners: .concentric(minimum: 28), isUniform: true))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(station.kind == "subway" ? "🚇" : "🚉")
                .font(.title)
            VStack(alignment: .leading, spacing: 4) {
                Text(station.name)
                    .font(.headline)
                    .lineLimit(1)
                if !station.nameEn.isEmpty {
                    Text(station.nameEn)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark").frame(width: 24, height: 24)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("關閉\(station.name)")
        }
    }
}

/// One train on the board.
struct DepartureRow: View {
    let departure: Departure

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(departure.time)
                    .font(.body.weight(.semibold))
                if let delay = departure.delay, delay > 0 {
                    Text("晚 \(delay) 分")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .monospacedDigit()
            .frame(width: 52, alignment: .leading)
            LineChip(name: departure.line, color: departure.color)
            Text(departure.headsign)
                .font(.subheadline)
                .lineLimit(1)
            Spacer(minLength: 0)
            if departure.alert != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("誤點")
            }
            if !departure.track.isEmpty {
                Text(departure.track)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
    }
}

/// When to leave: now, or a day and time picked, in the trip's time zone.
/// A glass capsule like the search field; tapping it opens a wheel.
struct TimeChooser: View {
    @Binding var at: Date?
    @State private var picking = false

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hant_TW")
        f.timeZone = TripAPI.timeZone
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    var body: some View {
        HStack(spacing: 8) {
            Button {
                picking = true
            } label: {
                Label(at.map(Self.format.string(from:)) ?? "現在", systemImage: "clock")
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $picking) {
                VStack(spacing: 4) {
                    DatePicker("時間", selection: Binding(get: { at ?? .now }, set: { at = $0 }), displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .environment(\.timeZone, TripAPI.timeZone)
                        .environment(\.locale, Locale(identifier: "zh_Hant_TW@hours=h23"))
                    // Back to leaving now, inside the picker so the row keeps one capsule.
                    Button("現在") {
                        at = nil
                        picking = false
                    }
                    .buttonStyle(.glass)
                    .disabled(at == nil)
                }
                .padding()
                .presentationCompactAdaptation(.popover)
            }
        }
        .font(.subheadline)
    }
}
