import SwiftUI

/// The page a tap or a swipe opens: its id on dev.zyx.tw.
struct PageLink: Hashable, Identifiable {
    let id: String
}

/// The last page Kilo linked in the conversation.
struct LatestPage: PreferenceKey {
    static let defaultValue: String? = nil
    static func reduce(value: inout String?, nextValue: () -> String?) { value = nextValue() ?? value }
}

/// A card under Kilo's words for a page it linked on dev.zyx.tw: the page's title, then its address.
/// Content, so a gray card at the bubble's corners, on Kilo's side.
struct PageCard: View {
    let id: String
    @State private var title: String?

    /// Titles already read, so a card that scrolls back into view does not ask again.
    @MainActor private static var titles: [String: String] = [:]

    var body: some View {
        NavigationLink(value: PageLink(id: id)) {
            HStack(spacing: Space.medium) {
                Image(systemName: "doc.richtext")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: Control.icon)
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(title ?? id).font(.body.weight(.semibold)).lineLimit(2)
                    Text("dev.zyx.tw/\(id)").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Space.large)
            .padding(.vertical, Space.medium)
            .frame(maxWidth: Control.photoWidth + Space.wide * 2, alignment: .leading)
            .background(.fill.tertiary, in: .rect(cornerRadius: Corner.bubble))
            .contentShape(.rect(cornerRadius: Corner.bubble))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: id) { await readTitle() }
    }

    private func readTitle() async {
        if let known = Self.titles[id] { title = known; return }
        guard let url = PageAddress(id: id).tree,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let page = try? JSONDecoder().decode(Page.self, from: data), !page.title.isEmpty else { return }
        Self.titles[id] = page.title
        withAnimation(.snappy) { title = page.title }
    }
}
