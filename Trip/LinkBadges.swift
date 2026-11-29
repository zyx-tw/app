import SwiftUI

/// A place's links as round glass badges with the site's mark, wrapping to the next line as a whole badge.
struct LinkBadges: View {
    let links: [Place.Link]

    var body: some View {
        Flow(spacing: Space.small) {
            ForEach(links, id: \.self) { link in
                if let url = URL(string: link.url) {
                    Link(destination: url) { LinkMark(label: link.label) }
                        .buttonStyle(.glass)
                        .accessibilityLabel(link.label)
                }
            }
        }
    }
}

/// The mark of a known site, or its label when there is none.
struct LinkMark: View {
    let label: String

    /// Brand marks from Simple Icons, keyed by the label trip.zyx.tw gives the link.
    private static let brands: [String: String] = [
        "Google": "brand-googlemaps",
        "Apple": "brand-apple",
        "Instagram": "brand-instagram",
        "X": "brand-x",
        "Airbnb": "brand-airbnb",
        "食べログ": "brand-tabelog",
        "Threads": "brand-threads",
        "Facebook": "brand-facebook",
        "YouTube": "brand-youtube",
    ]

    var body: some View {
        if let brand = Self.brands[label] {
            Image(brand)
                .resizable()
                .scaledToFit()
                .frame(width: 18, height: 18)
        } else if label == "官網" {
            Image(systemName: "globe")
                .frame(width: 18, height: 18)
        } else {
            Text(label)
        }
    }
}

/// Lays its views out in rows, starting a new row when the next view does not fit.
struct Flow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let gap = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            if rows[rows.count - 1].width + gap + size.width > width, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            let extra = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            rows[rows.count - 1].items.append(i)
            rows[rows.count - 1].width += extra + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}
