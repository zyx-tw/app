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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(title).fontWeight(.bold)
                Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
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
            .padding(.horizontal, inset - edge)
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
        .padding(.vertical, gap)
        .frame(minHeight: bar)
        .background(card, in: .rect(cornerRadius: bar / 2))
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) { content }
            if isEmpty && !empty.isEmpty {
                Text(empty).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24)
            }
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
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
