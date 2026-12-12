import SwiftUI

/// The places, and a station when one is tapped, as cards along the bottom, swiped sideways.
/// The row loops: past the last place comes the first again. It lays the
/// places out three times and, once a swipe settles, jumps back to the middle copy.
/// Tapping the centered card opens the row: while open, the card in the center
/// shows its details, and a swipe folds one card down as the next unfolds.
struct PlaceCarousel: View {
    let cards: [Card]
    @Binding var selected: Card.ID?
    /// Which card sits in the center, as a fraction while a swipe is under way.
    let focus: Focus
    /// The place a route is being asked for, whose button spins.
    var routing: Place.ID? = nil
    var onNavigate: (Place) -> Void = { _ in }
    /// The route shown on its place's card, and which of its trips is drawn.
    var route: (place: Place.ID, route: Route)? = nil
    var chosen = 0
    var onChoose: (Int) -> Void = { _ in }
    var routeAt: Binding<Date?> = .constant(nil)
    var onMoreTrips: () -> Void = {}
    /// Where the route starts, and the places it may start from instead.
    var origin = RouteOrigin()
    /// The open station's board, which lives as long as its card.
    var board: DepartureBoard? = nil
    var onCloseStation: () -> Void = {}

    @State private var index: Int?
    /// 0 closed, 1 open; animated, so the centered card unfolds smoothly.
    @Binding var openness: Double
    /// The most a card may grow, less while the keyboard is up.
    var maxHeight: CGFloat = .infinity
    /// How tall each open card wants to be, to fit what it holds.
    @State private var fits: [Card.ID: CGFloat] = [:]

    /// A far card shown for a moment in the slot beside the centered one, for a tap on its pin to slide to;
    /// the row then jumps to the card itself, which looks the same. The row keeps its length all along:
    /// a scroll view drops a jump made in the same turn its content changes.
    @State private var stand: (slot: Int, card: Card)?
    /// While a far card stands in beside, the index passes through slots that are not the one picked.
    @State private var sliding = false
    /// Where the row jumps once the slide to a stand-in stops; a jump made mid-scroll is lost.
    @State private var home: Int?

    private var shown: [Card] { cards }

    /// The card in slot i of the laid out row.
    private func card(at i: Int) -> Card {
        if let stand, stand.slot == i { return stand.card }
        return shown[i % n]
    }

    private var n: Int { shown.count }
    private var loops: Bool { n > 1 }
    private var count: Int { loops ? n * 3 : n }

    var body: some View {
        ScrollView(.horizontal) {
            // Lazy: only the cards on screen are built, not every place three times over.
            LazyHStack(alignment: .bottom, spacing: PlaceCard.spacing) {
                ForEach(0..<count, id: \.self) { i in
                    let card = card(at: i)
                    Group {
                        switch card {
                        case .place(let place):
                            PlaceCard(
                                place: place, unfold: unfold(i), height: cardHeight(i),
                                routing: routing == place.id, onNavigate: { onNavigate(place) },
                                route: route?.place == place.id ? route?.route : nil, chosen: chosen, onChoose: onChoose,
                                routeAt: routeAt, onMoreTrips: onMoreTrips, origin: origin
                            ) { fit(card.id, $0) }
                        case .station:
                            if let board {
                                StationCard(board: board, unfold: unfold(i), height: cardHeight(i), onClose: onCloseStation) {
                                    fit(card.id, $0)
                                }
                            }
                        }
                    }
                    // Keep the lazy scroll targets the same size while their cards unfold.
                    .frame(height: viewportHeight, alignment: .bottom)
                    .containerRelativeFrame(.horizontal)
                    .onTapGesture {
                        if i == index {
                            withAnimation(.smooth(duration: 0.4)) { openness = openness > 0.5 ? 0 : 1 }
                        } else {
                            selected = card.id
                        }
                    }
                }
            }
            .scrollTargetLayout()
        }
        // Opening changes only the visible window, not the scroll view's layout.
        .frame(height: viewportHeight, alignment: .bottom)
        .frame(height: rowHeight, alignment: .bottom)
        .clipped()
        .contentShape(.rect)
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, PlaceCard.inset, for: .scrollContent)
        .scrollPosition(id: $index, anchor: .center)
        .onScrollGeometryChange(for: Double.self) { geometry in
            // A card is as wide as the container inside its margins; the first card is centered at offset -inset,
            // and each next card is one card and one gap further.
            let stride = geometry.containerSize.width + PlaceCard.spacing
            return stride > 0 ? (geometry.contentOffset.x + geometry.contentInsets.leading) / stride : 0
        } action: { _, at in
            focus.at = at
        }
        .onScrollPhaseChange { _, phase in
            guard phase == .idle else { return }
            if let home {
                self.home = nil
                still {
                    index = home
                    focus.at = Double(home)
                }
                // The stand-in leaves on the next turn, once the row shows the card itself.
                DispatchQueue.main.async {
                    stand = nil
                    sliding = false
                }
            } else {
                settle()
            }
        }
        .onAppear {
            center(on: selected, animated: false)
            #if DEBUG
            // `-openCard 4` picks the fifth place the way a pin tap does, then opens it, to check both without a tap.
            if let i = UserDefaults.standard.string(forKey: "openCard").flatMap(Int.init), cards.indices.contains(i) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { selected = cards[i].id }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    withAnimation(.smooth(duration: 0.4)) { openness = 1 }
                }
            }
            #endif
        }
        .onChange(of: index) { _, index in
            // Pick the card as soon as it reaches the center, not when the swipe stops.
            guard let index, n > 0, !sliding else { return }
            let id = card(at: index).id
            if id != selected { selected = id }
        }
        .onChange(of: selected) { _, id in
            // A pin tapped on the map brings its card to the center.
            if let index, n > 0, card(at: index).id == id { return }
            center(on: id, animated: true)
        }
        .onChange(of: shown.map(\.id)) { old, new in
            // A card came or went: the same card stays in the center, in the middle copy of the new row.
            guard let index, !old.isEmpty else { return }
            let id = old[index % old.count]
            center(on: new.contains(id) ? id : selected, animated: false)
        }
    }

    /// How far card i is unfolded: all the way in the center of an open row, none a card away.
    private func unfold(_ i: Int) -> Double {
        // A folded row does not read the swipe, so swiping it does not rebuild the row each frame.
        guard openness > 0 else { return 0 }
        return openness * max(0, 1 - abs(focus.at - Double(i)))
    }

    /// Keeps a card's fitting height; an unchanged one is not written, so a swipe does not redraw the row for it.
    private func fit(_ id: Card.ID, _ height: CGFloat) {
        if fits[id] != height { fits[id] = height }
    }

    private func cardHeight(_ i: Int) -> CGFloat {
        let fit = min(fits[card(at: i).id] ?? PlaceCard.maxOpenHeight, max(maxHeight, PlaceCard.height))
        return PlaceCard.height + (fit - PlaceCard.height) * unfold(i)
    }

    private var viewportHeight: CGFloat {
        min(PlaceCard.maxOpenHeight, max(maxHeight, PlaceCard.height))
    }

    private var rowHeight: CGFloat {
        guard openness > 0 else { return PlaceCard.height }
        let below = Int(focus.at.rounded(.down))
        return [below, below + 1]
            .filter { (0..<count).contains($0) }
            .map(cardHeight)
            .max() ?? PlaceCard.height
    }

    /// Brings a place's card to the center. A neighbor slides in; a card further away appears at once,
    /// since sliding past every card between would fold each one open and shut on the way.
    private func center(on id: Card.ID?, animated: Bool) {
        let i = shown.firstIndex { $0.id == id } ?? 0
        let from = index ?? (loops ? n : 0)
        // The copy of that card nearest to where the row is now.
        let target = (loops ? [i, n + i, 2 * n + i] : [i]).min { abs($0 - from) < abs($1 - from) }!
        if animated && abs(target - from) == 1 {
            withAnimation(.smooth(duration: 0.35)) { index = target }
        } else if animated, loops, stand == nil, let index {
            // A far card: it stands in beside this one, the row slides there as to a neighbor,
            // then jumps to the card itself, instead of flying past every card between or cutting straight to it.
            let slot = index + 1 < count ? index + 1 : index - 1
            sliding = true
            stand = (slot, shown[i])
            home = n + i
            DispatchQueue.main.async {
                withAnimation(.smooth(duration: 0.35)) { self.index = slot }
            }
        } else {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                index = target
                focus.at = Double(target)
            }
        }
    }

    /// Runs a change with no animation.
    private func still(_ change: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, change)
    }

    /// Out in the first or last copy: jump to the same card in the middle one.
    private func settle() {
        guard let index, loops, index / n != 1 else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { self.index = n + index % n }
    }
}

struct PlaceCard: View {
    static let height: CGFloat = 96
    static let maxOpenHeight: CGFloat = 520
    /// The gap to the screen's edges, the same at the sides and the bottom so the corners run parallel,
    /// and the same as the system bar keeps around the map's buttons at the top.
    static let inset = Space.edge
    static let spacing = Space.small
    /// The space inside the card around its content.
    static let padding = Space.card

    let place: Place
    /// 0 closed, 1 fully open, in between while a swipe hands the open state to the next card.
    let unfold: Double
    let height: CGFloat
    var routing = false
    var onNavigate: () -> Void = {}
    /// The way here from where the person is; the card shows it in place of the place's details.
    var route: Route? = nil
    var chosen = 0
    var onChoose: (Int) -> Void = { _ in }
    var routeAt: Binding<Date?> = .constant(nil)
    var onMoreTrips: () -> Void = {}
    var origin = RouteOrigin()
    /// Reports the height that fits the open card's details.
    var onFit: (CGFloat) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: Self.height)
                .padding(.horizontal, Self.padding)
            if unfold > 0 {
                ScrollView {
                    details
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            onFit(min(Self.height + $0 + 24, Self.maxOpenHeight))
                        }
                        // Padding inside the scroll view, so a pressed badge can grow into it instead of being cut off.
                        .padding(.horizontal, Self.padding)
                        .padding(.bottom, Space.section)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .opacity(unfold)
                // Taps inside go to the rows and pickers; the header folds the card.
                .contentShape(.rect)
                .onTapGesture {}
            }
        }
        .frame(height: height, alignment: .top)
        .clipShape(.card)
        .glassCard()
        .contentShape(.card)
    }

    private var header: some View {
        HStack(spacing: Space.medium) {
            Text(place.emoji)
                .font(.title)
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(place.title)
                    .font(.headline)
                    .lineLimit(2)
                if let route {
                    RouteLine(route: route, chosen: chosen)
                } else if !place.warning.isEmpty, unfold < 0.5 {
                    // The warning takes the subtitle's line on the closed card; the open card shows it whole below.
                    WarningLine(warning: place.warning, limit: 1)
                } else if let subtitle = place.subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(action: onNavigate) {
                Group {
                    if routing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    }
                }
                .frame(width: Control.icon, height: Control.icon)
            }
            .roundButton(filled: route != nil)
            .accessibilityLabel(route == nil ? "從這裡到\(place.title)" : "收起路線")
        }
    }

    @ViewBuilder private var details: some View {
        if let route, route.trips != nil {
            TripList(route: route, chosen: chosen, onChoose: onChoose, at: routeAt, origin: origin, onMore: onMoreTrips)
        } else {
            placeDetails
        }
    }

    private var placeDetails: some View {
        PlaceDetails(place: place)
    }
}

/// The trip a place is shown on, for the actions that change it; nil where nothing may change.
struct TripEdit {
    let trip: Trip
    let reload: () async -> Void
}

extension EnvironmentValues {
    @Entry var tripEdit: TripEdit?
}

/// What a place holds past its name: photos, the note, the address and its links.
struct PlaceDetails: View {
    let place: Place

    var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            if !place.warning.isEmpty {
                WarningLine(warning: place.warning, limit: nil)
            }
            if let savers = place.savers, !savers.isEmpty {
                // Who saved it, by name.
                Label(savers.map(\.name).joined(separator: "、"), systemImage: "star.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            PlaceActions(place: place)
            if let people = place.attendees, !people.isEmpty {
                // Who goes, by name; nothing when everyone does.
                HStack(spacing: Space.small) {
                    ForEach(people, id: \.id) { person in
                        Text(person.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, Space.small)
                            .padding(.vertical, Space.hairline)
                            .background(.secondary.opacity(0.15), in: .capsule)
                    }
                }
            }
            if !place.photos.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: Space.small) {
                        ForEach(place.photos.indices, id: \.self) { i in
                            PhotoView(url: URL(string: place.photos[i]), thumb: place.thumbs[safe: i] ?? "")
                            .frame(width: 220, height: 160)
                            .clipShape(.rect(cornerRadius: Corner.picture))
                        }
                    }
                }
                .scrollIndicators(.hidden)
                // The strip itself has the photos' corners, so a photo cut off at the edge still ends round.
                .clipShape(.rect(cornerRadius: Corner.picture))
            }
            if !place.note.isEmpty {
                NoteView(note: place.note)
            }
            if !place.address.isEmpty {
                Text(place.address)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if !place.links.isEmpty {
                LinkBadges(links: place.links)
            }
        }
    }
}

/// Why a place may disappoint and where that came from, set by the agent instead of deleting the place.
struct WarningLine: View {
    let warning: String
    let limit: Int?

    var body: some View {
        Label(warning, systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline)
            .foregroundStyle(.orange)
            .lineLimit(limit)
    }
}

#Preview {
    @Previewable @State var selected: Card.ID? = Trip.sample.places.first.map { Card.place($0).id }
    @Previewable @State var focus = Focus()
    @Previewable @State var openness = 0.0
    PlaceCarousel(cards: Trip.sample.places.map(Card.place), selected: $selected, focus: focus, openness: $openness)
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// A place's note, in the small part of Markdown trip.zyx.tw defines: one paragraph or "- " bullet per line,
/// **bold** and https links. Dates (M/D) and times (H:MM) stand out in tabular figures.
struct NoteView: View {
    let note: String

    private var blocks: [(bullet: Bool, text: AttributedString)] {
        note.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            let bullet = ["- ", "* ", "• "].contains { line.hasPrefix($0) }
            return (bullet, Self.inline(bullet ? String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) : line))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if block.bullet {
                    HStack(alignment: .firstTextBaseline, spacing: Space.small) {
                        Text("•").foregroundStyle(.secondary)
                        Text(block.text)
                    }
                } else {
                    Text(block.text)
                }
            }
        }
        .font(.body)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let figure = /\d{1,2}\/\d{1,2}|\d{1,2}:\d{2}/

    private static func inline(_ line: String) -> AttributedString {
        var text = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(line)
        // Only web links, as the page allows.
        for run in text.runs where run.link.map({ !["http", "https"].contains($0.scheme ?? "") }) ?? false {
            text[run.range].link = nil
        }
        let plain = String(text.characters)
        for match in plain.matches(of: figure) {
            let lower = plain.distance(from: plain.startIndex, to: match.range.lowerBound)
            let upper = plain.distance(from: plain.startIndex, to: match.range.upperBound)
            let start = text.index(text.startIndex, offsetByCharacters: lower)
            let end = text.index(text.startIndex, offsetByCharacters: upper)
            guard text[start..<end].runs.allSatisfy({ $0.link == nil }) else { continue }
            text[start..<end].font = .body.monospacedDigit().weight(.medium)
        }
        return text
    }
}

/// Which card sits in the center, as a fraction mid-swipe: 2.5 is halfway from the third card to the fourth.
/// An object, so a swipe redraws only the views that read it, not the whole map.
@Observable
final class Focus {
    var at = 0.0 {
        didSet {
            let card = Int(at.rounded())
            if card != near { near = card }
        }
    }
    /// The card nearest the center. A pin far from it reads only this, so a swipe redraws just the pins it moves.
    private(set) var near = 0
}

/// What the person may do with a place: save a co-traveler's place too, put a saved place on a day for
/// themselves, or move and take off a place they alone go to. Places for everyone have none.
private struct PlaceActions: View {
    let place: Place
    @Environment(\.tripEdit) private var edit
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        if let edit, place.day == nil || edit.trip.isMine(place) {
            HStack(spacing: Space.small) {
                if place.day == nil {
                    if edit.trip.savedByMe(place) {
                        Button("取消收藏", systemImage: "star.slash") { run { try await TripAPI.unsave(place) } }
                    } else {
                        Button("也收藏", systemImage: "star") { run { try await TripAPI.saveToo(place, trip: edit.trip.id) } }
                    }
                    days("加到行程", systemImage: "calendar.badge.plus") { day in
                        try await TripAPI.plan(place, on: day, trip: edit.trip.id)
                    }
                } else {
                    days("改到別天", systemImage: "calendar") { day in
                        try await TripAPI.move(place, to: day, trip: edit.trip.id)
                    }
                    Button("移出行程", systemImage: "calendar.badge.minus", role: .destructive) {
                        run { try await TripAPI.drop(place, trip: edit.trip.id) }
                    }
                }
            }
            .buttonStyle(.glass)
            .disabled(busy)
            .alert("沒有改成，請再試一次", isPresented: $failed) {}
        }
    }

    /// A menu of the trip's days; the place's own day is left out.
    @ViewBuilder
    private func days(_ title: String, systemImage: String, _ act: @escaping (String) async throws -> Void) -> some View {
        if let edit, !edit.trip.days.isEmpty {
            Menu(title, systemImage: systemImage) {
                ForEach(Array(edit.trip.days.enumerated()), id: \.element) { i, day in
                    if day != place.day {
                        Button("第 \(i + 1) 天（\(Self.label(day))）") { run { try await act(day) } }
                    }
                }
            }
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        guard let edit else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action()
                await edit.reload()
            } catch {
                failed = true
            }
        }
    }

    private static func label(_ day: String) -> String {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? "\(parts[1])/\(parts[2])" : day
    }
}
