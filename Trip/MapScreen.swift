import CoreLocation
import MapKit
import SwiftUI

struct MapScreen: View {
    let trip: Trip
    /// The trips list's pages: the map pushes its list of places onto it.
    @Binding var path: NavigationPath
    /// Loads the trip again; the list calls it when it opens and on pull to refresh.
    var reload: () async -> Void = {}

    @State private var position: MapCameraPosition = .automatic
    @State private var selected: Card.ID?
    /// The first card is picked on launch without moving the camera, which shows every place.
    @State private var keepCamera = false
    /// 0 closed, 1 open: the centered card's details.
    @State private var openness = 0.0
    /// The card in the center of the row, as a fraction mid-swipe.
    @State private var focus = Focus()
    @State private var location = CLLocationManager()
    @State private var transit = TransitLayer()
    @AppStorage("showStations") private var showStations = true
    /// The way from here to a place, shown on its card and drawn on the map until its button is pressed again.
    @State private var route: (place: Place.ID, route: Route)?
    /// Which of the route's trips is drawn.
    @State private var chosen = 0
    /// The place the route starts from; nil for where the person is.
    @State private var routeFrom: Place.ID?
    /// When the route leaves; nil for now.
    @State private var routeAt: Date?
    /// The station tapped on the map, as a card right after the card that was centered then.
    @State private var station: (board: DepartureBoard, after: Card.ID)?
    /// The place a route is being asked for.
    @State private var routing: Place.ID?
    @Namespace private var scope
    /// How far the camera stands now, so a station tap pans there without zooming.
    @State private var distance: CLLocationDistance = 3000
    /// Where the camera looks now; saved places are measured from here when the person's location is unknown.
    @State private var center: CLLocationCoordinate2D?
    /// The keyboard's height while it is up; the cards rise above it and the map stays put.
    @State private var keyboard: CGFloat = 0
    @State private var screen: CGFloat = 0
    @State private var showAbout = false

    var body: some View {
        // The bar stays, invisible, so pushing the list and swiping back animate it like any page.
        map
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.tripEdit, TripEdit(trip: trip, reload: reload))
            #if DEBUG
            // `-about YES` opens the about sheet at launch, to check it without a tap.
            .onAppear { if UserDefaults.standard.bool(forKey: "about") { showAbout = true } }
            #endif
            .sheet(isPresented: $showAbout) {
                About(name: trip.members?.first { $0.id == trip.you }?.name, deletable: trip.you != "owner")
            }
            .navigationDestination(for: String.self) { _ in
                PlaceList(places: trip.places, near: Here.now(location) ?? center, reload: reload) { place in
                    // Back to the map, with the place picked as a pin tap would.
                    path.removeLast()
                    selected = Card.place(place).id
                }
            }
    }

    private var map: some View {
        Map(position: $position, scope: scope) {
            if let here = Here.fake {
                Annotation("", coordinate: here) { HereDot() }
            } else {
                UserAnnotation()
            }
            if showStations {
                ForEach(transit.stations, id: \.self) { station in
                    Annotation(station.name, coordinate: station.coordinate) {
                        StationMark(kind: station.kind)
                            .onTapGesture { open(station) }
                    }
                }
                if transit.showExits {
                    ForEach(transit.exits, id: \.self) { exit in
                        Annotation("", coordinate: exit.coordinate) { ExitMark(label: exit.label) }
                    }
                }
            }
            if let route {
                ForEach(route.route.parts(chosen), id: \.self) { part in
                    if part.isWalk {
                        MapPolyline(coordinates: part.line.coordinates)
                            .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [0.5, 7]))
                    } else {
                        MapPolyline(coordinates: part.line.coordinates)
                            .stroke(Color(hex: part.color) ?? .blue, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    }
                }
            }
            let cards = cards
            let slots = Dictionary(cards.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            ForEach(spots, id: \.first!.id) { spot in
                let front = front(of: spot)
                Annotation(front.title, coordinate: spot[0].coordinate, anchor: .bottom) {
                    // Its own tap, not the map's selection, which waits to rule out a double tap first.
                    GrowingPin(emoji: front.emoji, count: spot.count, warned: spot.contains { !$0.warning.isEmpty }, slots: spot.compactMap { slots[Card.place($0).id] }, total: cards.count, focus: focus)
                        .onTapGesture { tap(spot) }
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls { MapScaleView(scope: scope) }
        .onMapCameraChange(frequency: .onEnd) { context in
            distance = context.camera.distance
            center = context.region.center
            if showStations { transit.update(region: context.region, distance: context.camera.distance) }
        }
        .toolbar { controls }
        .overlay(alignment: .topTrailing) {
            // Under the list button, centered on it, 12 pt below as the bar's buttons sit apart:
            // the safe area already ends 10 pt under the bar.
            MapCompass(scope: scope)
                .padding(.top, Space.hairline)
                .padding(.trailing, PlaceCard.inset)
        }
        .mapScope(scope)
        // Keep the map's center, logo and controls clear of the folded cards. Not of the open one:
        // following its height would shift the map each time a card opens or folds.
        .safeAreaPadding(.bottom, PlaceCard.height + PlaceCard.inset * 2)
        // The map keeps its logo 10 pt from the edge; 6 more lines it up with the cards' inset.
        .safeAreaPadding(.leading, PlaceCard.inset - 10)
        .overlay(alignment: .bottom) {
            PlaceCarousel(
                cards: cards, selected: $selected, focus: focus,
                routing: routing, onNavigate: navigate,
                route: route, chosen: chosen, onChoose: choose,
                routeAt: Binding(get: { routeAt }, set: { retime($0) }), onMoreTrips: moreTrips,
                origin: RouteOrigin(
                    place: trip.places.first { $0.id == routeFrom },
                    // Once each: 2 flights from the same airport are one start.
                    places: trip.places.filter { $0.id != route?.place }.reduce(into: []) { kept, place in
                        if !kept.contains(where: { $0.title == place.title }) { kept.append(place) }
                    },
                    pick: startFrom
                ),
                board: station?.board, onCloseStation: closeStation, openness: $openness,
                // Below the status bar, above the keyboard.
                maxHeight: screen - keyboard - 120
            )
            .padding(.bottom, keyboard > 0 ? keyboard + PlaceCard.spacing : PlaceCard.inset)
        }
        .ignoresSafeArea(edges: .bottom)
        .ignoresSafeArea(.keyboard)
        // The full height: the view reports less while the keyboard is up, even before its notice arrives.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screen = max(screen, $0) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            // The notice comes from the screen the keyboard is on.
            guard let screen = note.object as? UIScreen,
                  let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let height = max(0, screen.bounds.height - end.minY)
            withAnimation(.smooth(duration: 0.25)) { keyboard = height }
        }

        .onChange(of: selected) { old, id in
            guard let card = cards.first(where: { $0.id == id }) else { return }
            if keepCamera {
                keepCamera = false
                return
            }
            withAnimation { route = nil }
            // A station is on screen already: pan to it as close as the map is. A place gets the usual view.
            let near: CLLocationDistance = if case .station = card { min(distance, 3000) } else { 3000 }
            let camera = MapCameraPosition.camera(MapCamera(centerCoordinate: card.coordinate, distance: near))
            // A long flight streams every tile on the way; past a short hop, cut straight there.
            let from = cards.first { $0.id == old }.map { CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
            let to = CLLocation(latitude: card.coordinate.latitude, longitude: card.coordinate.longitude)
            if let from, from.distance(from: to) < 20_000 {
                withAnimation(.smooth(duration: 0.5)) { position = camera }
            } else {
                position = camera
            }
        }
        .onAppear {
            location.requestWhenInUseAuthorization()
            MapWarmup.run(trip.places, distance: 3000)
            // The photos a card shows first, of the planned places first, then every other.
            let ordered = trip.places.filter { $0.day != nil } + trip.places.filter { $0.day == nil }
            Photos.shared.prefetch((ordered.flatMap { $0.photos.prefix(2) } + ordered.flatMap { $0.photos.dropFirst(2) })
                .compactMap(URL.init(string:)))
            position = .rect(Self.frame(trip.places.map(\.coordinate)))
            keepCamera = trip.places.first != nil
            selected = trip.places.first.map { Card.place($0).id }
            #if DEBUG
            // `-routeCard 4` asks for the route to the fifth place; `-departures <station>` opens a station's trains,
            // at the fake location or at `-departures <station>@35.6786,139.7403`.
            if let i = UserDefaults.standard.string(forKey: "routeCard").flatMap(Int.init), trip.places.indices.contains(i) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { navigate(trip.places[i]) }
            }
            if let arg = UserDefaults.standard.string(forKey: "departures"), let here = Here.fake {
                let parts = arg.split(separator: "@")
                let at = parts.count == 2 ? parts[1].split(separator: ",").compactMap { Double($0) } : []
                let (lat, lng) = at.count == 2 ? (at[0], at[1]) : (here.latitude, here.longitude)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    open(.init(name: String(parts[0]), nameEn: "", kind: "train", lat: lat, lng: lng))
                }
            }
            #endif
        }
    }

    /// The map's buttons live in the system bar, so their glass morphs into the list's bar on push and back.
    @ToolbarContentBuilder
    private var controls: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                showAbout = true
            } label: {
                Image(systemName: "info")
            }
            .accessibilityLabel("關於 trip")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                showStations.toggle()
            } label: {
                Image(systemName: showStations ? "tram.fill" : "tram")
            }
            .accessibilityLabel(showStations ? "隱藏車站" : "顯示車站")
            Button {
                if let here = Here.now(location) {
                    withAnimation { position = .camera(MapCamera(centerCoordinate: here, distance: 1500)) }
                } else {
                    position = .userLocation(fallback: .automatic)
                }
            } label: {
                Image(systemName: "location.fill")
            }
            .accessibilityLabel("目前位置")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                path.append("places")
            } label: {
                Image(systemName: "list.bullet")
            }
            .accessibilityLabel("所有景點")
        }
    }

    /// Shows the way to a place on its card, or, pressed again, goes back to the place.
    private func navigate(_ place: Place) {
        if route?.place == place.id {
            withAnimation { route = nil }
            return
        }
        // A new route starts where the person is, unless that is too far for a train
        // (still at home before the trip): then from the trip's nearest place.
        routeFrom = nil
        let to = CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
        let away = Here.now(location).map { to.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }
        if away.map({ $0 > 200_000 }) ?? true {
            routeFrom = trip.places
                .filter { $0.id != place.id && $0.title != place.title }
                .sorted { ($0.day != nil ? 0 : 1, distance($0, to)) < ($1.day != nil ? 0 : 1, distance($1, to)) }
                .first?.id
        }
        guard let here = start, routing == nil else { return }
        routing = place.id
        Task {
            defer { routing = nil }
            guard let found = try? await TripAPI.route(from: here, to: place.coordinate) else { return }
            // The person may have moved on to another place while it loaded.
            guard selected == Card.place(place).id else { return }
            withAnimation {
                chosen = 0
                routeAt = nil
                route = (place.id, found)
            }
            fit(found, from: here, to: place.coordinate)
        }
    }

    /// The places, with the tapped station right after the card that was centered when it was tapped.
    private var cards: [Card] {
        var cards = trip.places.map(Card.place)
        if let station, let i = cards.firstIndex(where: { $0.id == station.after }) {
            cards.insert(.station(station.board.station), at: i + 1)
        }
        return cards
    }

    /// Slides the station's card in beside the current one, open on its departures.
    private func open(_ tapped: Stations.Station) {
        let id = Card.station(tapped).id
        if station?.board.station == tapped {
            selected = id
        } else {
            // The card beside a place: a second station replaces the first.
            let current = selected ?? cards.first?.id
            let onStation = station.map { Card.station($0.board.station).id } == current
            guard let after = onStation ? station?.after : current else { return }
            station = (DepartureBoard(station: tapped), after)
            // Once the row has the card, slide to it, opening as it comes.
            DispatchQueue.main.async {
                selected = id
                withAnimation(.smooth(duration: 0.35)) { openness = 1 }
            }
            return
        }
        withAnimation(.smooth(duration: 0.35)) { openness = 1 }
    }

    /// Folds the station's card and slides back to the card it opened beside; the card goes once out of sight.
    private func closeStation() {
        guard let board = station?.board, let back = station?.after else { return }
        withAnimation(.smooth(duration: 0.35)) { openness = 0 }
        selected = back
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            // Unless another station took its place meanwhile.
            if station?.board === board { station = nil }
        }
    }

    private func distance(_ place: Place, _ to: CLLocation) -> CLLocationDistance {
        to.distance(from: CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude))
    }

    /// Where the route starts: the chosen place, else the person.
    private var start: CLLocationCoordinate2D? {
        trip.places.first { $0.id == routeFrom }?.coordinate ?? Here.now(location)
    }

    /// Asks again for the route from another start.
    private func startFrom(_ from: Place?) {
        routeFrom = from?.id
        retime(routeAt)
    }

    /// Asks again for the route leaving at another time.
    private func retime(_ at: Date?) {
        guard let current = route, let here = start,
              let place = trip.places.first(where: { $0.id == current.place }) else { return }
        routeAt = at
        Task {
            let from = routeFrom
            guard let found = try? await TripAPI.route(from: here, to: place.coordinate, at: at),
                  route?.place == current.place, routeAt == at, routeFrom == from else { return }
            withAnimation {
                chosen = 0
                route = (current.place, found)
            }
            fit(found, from: here, to: place.coordinate)
        }
    }

    @State private var loadingMore = false

    /// The trips after the last one, appended as the list reaches its end.
    private func moreTrips() {
        guard !loadingMore, let current = route, let last = current.route.trips?.last, let here = start,
              let place = trip.places.first(where: { $0.id == current.place }),
              let after = TripAPI.date(of: last.departs, after: routeAt ?? .now) else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            guard let found = try? await TripAPI.route(from: here, to: place.coordinate, at: after.addingTimeInterval(60)),
                  var now = route, now.place == current.place else { return }
            let have = Set((now.route.trips ?? []).map { "\($0.departs) \($0.arrives) \($0.rides.map(\.name))" })
            let fresh = (found.trips ?? []).filter { !have.contains("\($0.departs) \($0.arrives) \($0.rides.map(\.name))") }
            guard !fresh.isEmpty else { return }
            now.route.trips = (now.route.trips ?? []) + fresh
            route = now
        }
    }

    private func choose(_ i: Int) {
        guard let route else { return }
        withAnimation { chosen = i }
        if let here = start, let place = trip.places.first(where: { $0.id == route.place }) {
            fit(route.route, from: here, to: place.coordinate)
        }
    }

    /// Every point, with a margin so the outer pins clear the controls.
    static func frame(_ points: [CLLocationCoordinate2D]) -> MKMapRect {
        let rect = points.map { MKMapRect(origin: MKMapPoint($0), size: .init(width: 0, height: 0)) }
            .reduce(MKMapRect.null) { $0.union($1) }
        return rect.insetBy(dx: -rect.width * 0.2 - 500, dy: -rect.height * 0.1 - 500)
    }

    /// Frames the drawn trip and both ends.
    private func fit(_ route: Route, from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) {
        let points = route.parts(chosen).flatMap { $0.line.coordinates } + [from, to]
        let rect = points.map { MKMapRect(origin: MKMapPoint($0), size: .init(width: 0, height: 0)) }
            .reduce(MKMapRect.null) { $0.union($1) }
        withAnimation(.smooth(duration: 0.6)) {
            position = .rect(rect.insetBy(dx: -rect.width * 0.15 - 300, dy: -rect.height * 0.15 - 300))
        }
    }

    /// Places this close share one pin, as an arrival and a departure at one airport do.
    private static let sameSpot: CLLocationDistance = 40

    /// The places grouped by spot, in trip order; worked out again only when the places change,
    /// not each time a swipe picks the next card.
    private var spots: [[Place]] {
        if spotCache.places != trip.places {
            spotCache.places = trip.places
            spotCache.spots = Self.group(trip.places)
        }
        return spotCache.spots
    }

    @State private var spotCache = SpotCache()

    private static func group(_ places: [Place]) -> [[Place]] {
        var spots: [[Place]] = []
        for place in places {
            if let k = spots.firstIndex(where: { $0[0].location.distance(from: place.location) < sameSpot }) {
                spots[k].append(place)
            } else {
                spots.append([place])
            }
        }
        return spots
    }

    /// The place a shared pin shows: the one whose card is picked, else the first.
    private func front(of spot: [Place]) -> Place {
        spot.first { Card.place($0).id == selected } ?? spot[0]
    }

    /// A tap picks the spot's place, and on a shared pin already picked, the next one there.
    private func tap(_ spot: [Place]) {
        let ids = spot.map { Card.place($0).id }
        if let k = ids.firstIndex(where: { $0 == selected }) {
            selected = ids[(k + 1) % ids.count]
        } else {
            selected = ids[0]
        }
    }

}

/// The last grouping of places into spots. A plain object: filling it in does not redraw the map.
private final class SpotCache {
    var places: [Place] = []
    var spots: [[Place]] = []
}

/// A pin that grows as its card slides into the center. It alone reads the swipe, so the map is not redrawn each frame.
private struct GrowingPin: View {
    let emoji: String
    let count: Int
    /// A place on this pin has a warning.
    let warned: Bool
    /// The cards of the places on this pin.
    let slots: [Int]
    let total: Int
    let focus: Focus

    /// 1 when one of its cards is centered, falling to 0 a card away.
    private var grow: Double {
        let n = Double(total)
        guard n > 0 else { return 0 }
        // A pin 2 cards or more from the center reads only which card is nearest, not the swipe itself.
        let near = Double(focus.near).truncatingRemainder(dividingBy: n)
        guard slots.contains(where: { k in let d = abs(near - Double(k)); return min(d, n - d) < 2 }) else { return 0 }
        let at = focus.at.truncatingRemainder(dividingBy: n)
        return slots.map { k in
            let d = abs(at - Double(k))
            return max(0, 1 - min(d, n - d))
        }.max() ?? 0
    }

    var body: some View {
        let grow = grow
        EmojiPin(emoji: emoji, grow: grow, count: count, warned: warned)
            // A pin that changes size at once, after a tap on a far pin, still grows smoothly.
            .animation(.smooth(duration: 0.3), value: grow)
    }
}

/// Where the person stands when the location is set by hand, drawn like the system's blue dot.
struct HereDot: View {
    var body: some View {
        Circle()
            .fill(.blue)
            .frame(width: 16, height: 16)
            .padding(Space.tight)
            .background(.white, in: .circle)
            .shadow(color: .black.opacity(0.3), radius: 3)
    }
}

extension Color {
    /// #rrggbb; nil for anything else.
    init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        self.init(red: Double(value >> 16 & 0xff) / 255, green: Double(value >> 8 & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
}

#Preview {
    NavigationStack { MapScreen(trip: .sample, path: .constant(NavigationPath())) }
}
