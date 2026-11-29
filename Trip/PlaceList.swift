import CoreLocation
import SwiftUI

/// The trip's places by day, then the inbox and every saved place, nearest first, with a search on top.
/// Each group folds. Tapping a card on the trip goes back to the map with that place picked.
struct PlaceList: View {
    let places: [Place]
    /// Where the saved places are measured from: the person, else the map's center.
    let near: CLLocationCoordinate2D?
    /// Loads the trip again: when the list opens and on pull to refresh.
    let reload: () async -> Void
    let onPick: (Place) -> Void

    @State private var query = ""
    @State private var saved: [Place] = []
    @State private var shares: [Share] = []
    @State private var folded: Set<String> = []
    @State private var showInbox = false
    @Environment(\.openURL) private var openURL

    private static let savedKey = "saved"

    private func matches(_ place: Place) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return [place.name, place.nameZh, place.address, place.note].contains { $0.lowercased().contains(q) }
    }

    /// The planned places by day, in trip order.
    private var days: [(day: String, places: [Place])] {
        var out: [(day: String, places: [Place])] = []
        for place in places where matches(place) {
            guard let day = place.day else { continue }
            if let k = out.firstIndex(where: { $0.day == day }) {
                out[k].places.append(place)
            } else {
                out.append((day, [place]))
            }
        }
        return out.sorted { $0.day < $1.day }
    }

    private var savedFound: [Place] { saved.filter(matches) }
    /// The saved places by category, in the order the site lists categories; each stays nearest first.
    private var savedGroups: [(category: String, places: [Place])] {
        Dictionary(grouping: savedFound, by: \.category)
            .map { (category: $0.key, places: $0.value) }
            .sorted { Place.order(of: $0.category) < Place.order(of: $1.category) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(days, id: \.day) { group in
                    header(group.day, Self.title(of: group.day), count: group.places.count)
                    if !folded.contains(group.day) {
                        ForEach(group.places) { place in
                            PlaceBlock(place: place)
                                // A tap on the card, not a button around it, so its links and photos keep their own taps.
                                .onTapGesture { onPick(place) }
                        }
                    }
                }
                if !savedFound.isEmpty {
                    header(Self.savedKey, "收藏", count: savedFound.count)
                    if !folded.contains(Self.savedKey) {
                        ForEach(savedGroups, id: \.category) { group in
                            let key = "\(Self.savedKey).\(group.category)"
                            header(key, "\(Place.emoji(of: group.category)) \(Place.label(of: group.category))", count: group.places.count, small: true)
                            if !folded.contains(key) {
                                ForEach(group.places) { place in
                                    PlaceBlock(place: place, trailing: distance(to: place))
                                        .onTapGesture { pick(place) }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, PlaceCard.inset)
            .padding(.bottom, 24)
        }
        .overlay {
            if days.isEmpty && savedFound.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("所有景點")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜尋景點、地址或筆記")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showInbox = true } label: {
                    Image(systemName: shares.contains(where: \.isPending) ? "tray.and.arrow.down.fill" : "tray")
                }
                .accessibilityLabel("收件匣")
            }
        }
        .sheet(isPresented: $showInbox) {
            InboxSheet(shares: shares, names: Dictionary(saved.map { ($0.id, $0.title) }) { a, _ in a }) { share in URL(string: share.url).map { openURL($0) } }
        }
        .task {
            // Opening the list shows what changed since the app loaded the trip.
            await reload()
            await refresh()
        }
        .refreshable {
            await reload()
            if let found = try? await TripAPI.saved(near: near) { saved = found }
            if let found = try? await TripAPI.shares() { shares = found }
        }
    }

    /// Loads the saved places and the inbox, again every few seconds while a share is still reading.
    private func refresh() async {
        if let found = try? await TripAPI.saved(near: near) { saved = found }
        while !Task.isCancelled {
            guard let found = try? await TripAPI.shares() else { return }
            let finished = shares.filter(\.isPending).contains { old in found.contains { $0.id == old.id && !$0.isPending } }
            shares = found
            if finished, let more = try? await TripAPI.saved(near: near) { saved = more }
            guard found.contains(where: \.isPending) else { return }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// A saved place on this trip's map is picked there; one elsewhere opens in Maps.
    private func pick(_ place: Place) {
        if places.contains(where: { $0.id == place.id }) {
            onPick(place)
        } else if let link = place.links.first.flatMap({ URL(string: $0.url) }) {
            openURL(link)
        }
    }

    private func header(_ key: String, _ title: String, count: Int, small: Bool = false) -> some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) {
                if folded.contains(key) { folded.remove(key) } else { folded.insert(key) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                Text("\(count)").monospacedDigit().foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .rotationEffect(.degrees(folded.contains(key) ? -90 : 0))
            }
            .font(small ? .subheadline.weight(.semibold) : .headline)
            .foregroundStyle(.secondary)
            .padding(.top, small ? 4 : 12)
            .padding(.horizontal, 4)
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(folded.contains(key) ? "已收合" : "已展開")
    }

    private func distance(to place: Place) -> String? {
        guard let near else { return nil }
        let m = CLLocation(latitude: near.latitude, longitude: near.longitude).distance(from: place.location)
        return m < 1000 ? "\(Int(m.rounded())) m" : m < 100_000 ? String(format: "%.1f km", m / 1000) : "\(Int((m / 1000).rounded())) km"
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hant_TW")
        f.timeZone = TripAPI.timeZone
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    private static func title(of day: String) -> String {
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.timeZone = TripAPI.timeZone
        parse.dateFormat = "yyyy-MM-dd"
        return parse.date(from: day).map(dayFormat.string(from:)) ?? day
    }
}

/// Every shared post, newest first, with how reading it went.
struct InboxSheet: View {
    let shares: [Share]
    /// Saved place titles by id, to name what each share added.
    let names: [String: String]
    let onOpen: (Share) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(shares) { share in
                        ShareRow(share: share, added: share.places.compactMap { names[$0] }).onTapGesture { onOpen(share) }
                    }
                }
                .padding(.horizontal, PlaceCard.inset)
                .padding(.bottom, 24)
            }
            .overlay {
                if shares.isEmpty {
                    ContentUnavailableView("收件匣是空的", systemImage: "tray")
                }
            }
            .navigationTitle("收件匣")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// One shared post in the inbox: what was shared and how reading it went.
struct ShareRow: View {
    let share: Share
    /// The titles of the saved places it added.
    var added: [String] = []

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if share.isPending {
                    ProgressView()
                } else if share.places.isEmpty {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(added.isEmpty ? source : added.joined(separator: "、")).font(.headline).lineLimit(2)
                Text(added.isEmpty ? state : "\(source)  \(state)").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(PlaceCard.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 32))
        .contentShape(.rect(cornerRadius: 32))
    }

    private var source: String {
        if let host = URL(string: share.url)?.host() {
            return host.contains("instagram") ? "Instagram" : host.contains("threads") ? "Threads" : host
        }
        return String(share.text.prefix(40))
    }

    private var state: String {
        switch share.status {
        case "waiting": "等待讀取"
        case "reading": "讀取中"
        case "failed": "失敗"
        default: share.places.isEmpty ? (share.error.isEmpty ? "沒有找到地點" : "沒有新地點") : "加入 \(share.places.count) 個地點"
        }
    }
}

/// One place as a full card: its name, then everything it holds.
struct PlaceBlock: View {
    let place: Place
    /// Shown at the right of the title instead of the time, such as a distance.
    var trailing: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text(place.emoji)
                    .font(.title)
                VStack(alignment: .leading, spacing: 4) {
                    Text(place.title)
                        .font(.headline)
                    if let subtitle = place.subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let time = trailing ?? place.time {
                    Text(time)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            PlaceDetails(place: place)
        }
        .padding(PlaceCard.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 32))
        .contentShape(.rect(cornerRadius: 32))
    }
}
