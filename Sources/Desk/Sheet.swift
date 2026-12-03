import SwiftUI

/// Desk's panels share one glass card over the conversation, in the window's own controls: capsules as tall as
/// the composer's buttons, gray cards like the bubbles, the terminal's font.
@available(macOS 26, *)
struct Sheet<Content: View>: View {
    let title: String
    var detail = ""
    var busy = false
    let close: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.panelSearches) private var searches
    @Environment(\.panelQuery) private var query

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).fontWeight(.bold)
                // A panel that searches takes what is typed: it shows here, where the composer was.
                if searches {
                    Text(query.isEmpty ? "Type to search" : query)
                        .foregroundStyle(query.isEmpty ? .tertiary : .primary).lineLimit(1)
                } else {
                    Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: knob, height: knob).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
            }
            .padding(.leading, inset - edge)
            content
        }
        .padding(edge)
    }
}

/// The card's tint: the bubbles' gray.
let card = Color(nsColor: .systemGray).opacity(0.22)

/// One action as a glass capsule, the same as Allow and Deny.
@available(macOS 26, *)
struct Pill: View {
    let title: String
    var bold = false
    let action: () -> Void

    init(_ title: String, bold: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.bold = bold
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).fontWeight(bold ? .semibold : .regular)
                .padding(.horizontal, 12).frame(height: knob).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// On or off, with the tab's status dot.
@available(macOS 26, *)
struct Switch: View {
    let on: Bool
    var labels = ("On", "Off")
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle().fill(on ? Color.green : .secondary).frame(width: 6, height: 6)
                Text(on ? labels.0 : labels.1)
            }
            .padding(.horizontal, 12).frame(height: knob).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// A field in a glass capsule, as tall as the buttons beside it.
@available(macOS 26, *)
struct Field: View {
    let prompt: String
    @Binding var text: String
    var submit: () -> Void = {}

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .onSubmit(submit)
            .padding(.horizontal, lead)
            .frame(height: knob)
            .glassEffect(.regular, in: .capsule)
    }
}

/// Pages as capsules, like the tabs: the open one lit.
@available(macOS 26, *)
struct Pages<Page: Hashable>: View {
    let pages: [(Page, String)]
    @Binding var page: Page

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(pages, id: \.0) { item, title in
                    Button { page = item } label: {
                        Text(title).fontWeight(page == item ? .semibold : .regular)
                            .frame(maxWidth: .infinity).frame(height: knob).contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(page == item ? .regular.tint(.white.opacity(0.08)).interactive() : .regular.interactive(),
                                 in: .capsule)
                    .opacity(page == item ? 1 : 0.7)
                }
            }
        }
    }
}

/// A thing on a gray card: its name, a quiet detail, a line or two under it, and its actions on the right.
@available(macOS 26, *)
struct Card<Actions: View>: View {
    let title: String
    var detail = ""
    var note = ""
    var lines = 2
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.semibold).lineLimit(1)
                    Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if !note.isEmpty { Text(note).foregroundStyle(.secondary).lineLimit(lines) }
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(.leading, inset - edge)
        .padding(.trailing, gap)
        .padding(.vertical, 4)
        .frame(minHeight: knob)
    }
}

@available(macOS 26, *)
extension Card where Actions == EmptyView {
    init(title: String, detail: String = "", note: String = "", lines: Int = 2) {
        self.init(title: title, detail: detail, note: note, lines: lines) { EmptyView() }
    }
}

/// A scrolling column of cards, with a line when there are none.
@available(macOS 26, *)
struct Cards<Content: View>: View {
    var empty = ""
    var isEmpty = false
    @ViewBuilder let content: Content

    var body: some View {
        Scroller {
            // Not lazy: every row is there for the keys to reach.
            VStack(alignment: .leading, spacing: 2) {
                content
                if isEmpty && !empty.isEmpty {
                    Text(empty).foregroundStyle(.secondary).padding(.leading, inset - edge).frame(height: knob)
                }
            }
        }
    }
}

/// What scrolls in a panel: as tall as what it holds, up to `tallest`, so a short or loading panel stays short.
/// ↑ and ↓ keep the picked row in view, or with no rows to pick, scroll.
@available(macOS 26, *)
struct Scroller<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(PanelKeys.self) private var keys: PanelKeys?
    @State private var height: CGFloat = 0
    @State private var visible = CGRect.zero
    @State private var position = ScrollPosition()
    static var tallest: CGFloat { 360 }

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .coordinateSpace(.named(PanelKeys.space))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollIndicators(.never)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, new in visible = new }
        .frame(height: min(height, Self.tallest))
        .onChange(of: keys?.at) { reveal() }
        .onAppear { keys?.scroll = { step in to(visible.minY + step) } }
    }

    private func to(_ y: CGFloat) {
        withAnimation(.snappy(duration: 0.15)) { position.scrollTo(y: max(0, min(y, height - visible.height))) }
    }

    /// Scrolls just enough to show the picked row whole.
    private func reveal() {
        guard let frame = keys?.frame else { return }
        if frame.minY < visible.minY { to(frame.minY - gap) }
        else if frame.maxY > visible.maxY { to(frame.maxY - visible.height + gap) }
    }
}

/// The panel's rows for the keyboard. The composer keeps the focus: while a panel is open, ↑ and ↓ pick a row,
/// Return, ← and → do what the row says with `.pick`, Tab turns the page, and Esc closes the panel.
@available(macOS 26, *)
@MainActor @Observable final class PanelKeys {
    struct Entry {
        var enter: (() -> Void)?
        var left: (() -> Void)?
        var right: (() -> Void)?
    }

    /// The row picked, by its place among the rows.
    var at = 0
    /// What is typed while a panel that searches is open.
    var query = "" { didSet { at = 0 } }
    /// Where each row is in what scrolls, by its place.
    @ObservationIgnored var frames: [Int: CGRect] = [:]
    /// Scrolls what the panel shows by so many points, for a panel with no rows to pick.
    @ObservationIgnored var scroll: ((CGFloat) -> Void)?
    static let space = "panel.rows"
    /// Each row's place and what it does, by the row's id. Rows say this as they are drawn, so it is never stale.
    @ObservationIgnored private var rows: [AnyHashable: (place: Int, entry: Entry)] = [:]
    /// What Tab does: the panel's next page.
    @ObservationIgnored var tab: (() -> Void)?

    func reset() {
        at = 0
        query = ""
        rows = [:]
        frames = [:]
        tab = nil
        scroll = nil
    }

    var frame: CGRect? { frames[current] }

    /// ↑ and ↓: the row above or below, or with none to pick, a scroll.
    func step(_ by: Int) -> Bool {
        if count > 0 { return move(by) }
        guard let scroll else { return false }
        scroll(CGFloat(by) * 3 * knob)
        return true
    }

    func say(_ id: AnyHashable, place: Int, _ entry: Entry) { rows[id] = (place, entry) }
    func leave(_ id: AnyHashable, place: Int) { if rows[id]?.place == place { rows[id] = nil } }

    private var count: Int { (rows.values.map(\.place).max() ?? -1) + 1 }
    /// The row picked, kept within the rows there are.
    var current: Int { min(at, max(count - 1, 0)) }
    var owner: AnyHashable? { rows.first { $0.value.place == current }?.key }
    private var entry: Entry? { rows.values.first { $0.place == current }?.entry }

    func move(_ step: Int) -> Bool {
        guard count > 0 else { return false }
        at = max(0, min(count - 1, current + step))
        return true
    }

    func enter() -> Bool { run(entry?.enter) }
    func left() -> Bool { run(entry?.left) }
    func right() -> Bool { run(entry?.right) }
    func turn() -> Bool { run(tab) }

    private func run(_ action: (() -> Void)?) -> Bool {
        guard let action else { return false }
        action()
        return true
    }
}

/// A row the keys can pick: lit when picked, and what Return, ← and → do on it.
@available(macOS 26, *)
private struct Pick: ViewModifier {
    let id: AnyHashable
    let place: Int
    let entry: PanelKeys.Entry
    @Environment(PanelKeys.self) private var keys: PanelKeys?

    func body(content: Content) -> some View {
        let _ = keys?.say(id, place: place, entry)
        // The pick as set, not as kept within the rows: rows say they are there one by one while they are drawn,
        // so the first would count as the last until the others come.
        let lit = keys.map { $0.at == place } ?? false
        // Lit as the command list lights its pick.
        content
            .background(lit ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: knob / 2))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelKeys.space)) } action: { keys?.frames[place] = $0 }
            .onDisappear { keys?.leave(id, place: place) }
    }
}

@available(macOS 26, *)
extension View {
    /// Makes this the `place`th row the keys pick: Return does `enter`, ← and → do `left` and `right`.
    func pick(_ id: some Hashable, _ place: Int, enter: (() -> Void)? = nil, left: (() -> Void)? = nil,
              right: (() -> Void)? = nil) -> some View {
        modifier(Pick(id: AnyHashable(id), place: place, entry: .init(enter: enter, left: left, right: right)))
    }
}

/// A heading over a group of cards.
struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).foregroundStyle(.secondary).padding(.leading, inset - edge).padding(.top, 4)
    }
}
