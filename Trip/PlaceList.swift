import SwiftUI

/// Every place of the trip as full cards, by day, with a search on top.
/// Tapping a card goes back to the map with that place picked.
struct PlaceList: View {
    let places: [Place]
    let onPick: (Place) -> Void

    @State private var query = ""

    private var found: [Place] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return places }
        return places.filter {
            [$0.name, $0.nameZh, $0.address, $0.note].contains { $0.lowercased().contains(q) }
        }
    }

    /// The places by day in trip order, candidates last.
    private var days: [(day: String?, places: [Place])] {
        var out: [(day: String?, places: [Place])] = []
        for place in found {
            if let k = out.firstIndex(where: { $0.day == place.day }) {
                out[k].places.append(place)
            } else {
                out.append((place.day, [place]))
            }
        }
        return out.sorted { ($0.day ?? "~") < ($1.day ?? "~") }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(days, id: \.day) { group in
                    Text(Self.title(of: group.day))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 12)
                        .padding(.horizontal, 4)
                    ForEach(group.places) { place in
                        PlaceBlock(place: place)
                            // A tap on the card, not a button around it, so its links and photos keep their own taps.
                            .onTapGesture { onPick(place) }
                    }
                }
            }
            .padding(.horizontal, PlaceCard.inset)
            .padding(.bottom, 24)
        }
        .overlay {
            if found.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("所有景點")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜尋景點、地址或筆記")
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hant_TW")
        f.timeZone = TripAPI.timeZone
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    private static func title(of day: String?) -> String {
        guard let day else { return "收藏" }
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.timeZone = TripAPI.timeZone
        parse.dateFormat = "yyyy-MM-dd"
        return parse.date(from: day).map(dayFormat.string(from:)) ?? day
    }
}

/// One place as a full card: its name, then everything it holds.
struct PlaceBlock: View {
    let place: Place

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
                if let time = place.time {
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
