import SwiftUI
import Chat
import ZyxKit
import ZyxUI

/// The questions Claude asks (AskUserQuestion), or a form for secrets, in the card's place above the composer, built
/// as a grouped form in System Settings is: each question over one rounded list of its options, each option a row
/// with its title and description and, centred on the row at its trailing edge, a check that fills in the accent
/// color when picked; the last row takes words of the person's own. Skip and Send sit at the list's trailing edge,
/// Send the default and rightmost. The answers go back the way kilod puts them for the phone (`RemoteForm.answered`).
///
/// Every text starts at one x, the rows' inset, and the card's corner is concentric with the list's (12-10, the owner
/// found the checks off centre, the rows flat and the buttons floating).
@available(macOS 26, *)
struct FormCard: View {
    let form: RemoteForm
    let send: ([String]) -> Void
    let skip: () -> Void

    /// The options picked, by question.
    @State private var picked: [Int: Set<String>] = [:]
    /// Words of the person's own, by question.
    @State private var own: [Int: String] = [:]
    /// The secrets typed, by field: kept only in this view, and dropped the moment they are sent.
    @State private var values: [Int: String] = [:]

    /// The room inside a row, and between the card's edge and the lists.
    static let rowInset = Space.medium
    static let cardInset = Space.medium
    /// The list's corner, and the card's around it, concentric.
    static let listCorner = Corner.inner
    static let cardCorner = ChatMetrics.concentric(listCorner, inset: cardInset)

    var body: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            // A long form scrolls inside the card, so Skip and Send stay in reach.
            ScrollView {
                VStack(alignment: .leading, spacing: Space.large) {
                    if let fields = form.fields {
                        section(form.title ?? "") {
                            ForEach(Array(fields.enumerated()), id: \.offset) { index, label in
                                if index > 0 { divider }
                                secret(label, at: index)
                            }
                        }
                    }
                    ForEach(Array(form.questions.enumerated()), id: \.offset) { index, question in
                        section(question.question) {
                            ForEach(Array(question.options.enumerated()), id: \.offset) { row, option in
                                if row > 0 { divider }
                                choice(option, of: question, at: index, row: row)
                            }
                            divider
                            other(index)
                        }
                        .layoutProbe("form.list.\(index)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: tallest)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.small) {
                Spacer(minLength: 0)
                Button("Skip", action: skip)
                    .buttonStyle(.glass)
                    .layoutProbe("form.skip")
                Button { send(answers) } label: { Text("Send").fontWeight(.semibold) }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.defaultAction)
                    .disabled(answers.contains { $0.isEmpty })
                    .layoutProbe("form.send")
            }
            .controlSize(.large)
        }
        .padding(Self.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: Self.cardCorner))
        .layoutProbe("form.card")
        // A new form starts empty.
        .onChange(of: form) { picked = [:]; own = [:]; values = [:] }
    }

    /// A heading over one rounded list, the heading's words at the rows' words' x.
    private func section<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: Space.small) {
            Text(title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .layoutProbe("form.text.heading")
                .padding(.horizontal, Self.rowInset)
            VStack(spacing: 0) { rows() }
                .background(.fill.quaternary, in: .rect(cornerRadius: Self.listCorner))
                .clipShape(.rect(cornerRadius: Self.listCorner))
        }
    }

    /// A line between rows, from the words' x to the list's edge, as in a grouped list.
    private var divider: some View {
        Divider().padding(.leading, Self.rowInset)
    }

    /// One row: as tall as a field at least, the same room on every side, the words at the rows' x.
    private func row<Content: View>(_ content: Content) -> some View {
        content
            .padding(.horizontal, Self.rowInset)
            .padding(.vertical, Space.small)
            .frame(maxWidth: .infinity, minHeight: Control.field, alignment: .leading)
    }

    /// One option: its title and description, and its check centred on the row. Picked, the row takes a wash of the
    /// accent color and the check fills.
    private func choice(_ option: RemoteForm.Option, of question: RemoteForm.Question, at index: Int, row number: Int) -> some View {
        let on = picked[index]?.contains(option.label) == true
        return Button {
            var set = picked[index] ?? []
            if on {
                set.remove(option.label)
            } else {
                // One pick replaces the other, and words of their own, unless the question takes several.
                if !question.multiSelect { set = []; own[index] = nil }
                set.insert(option.label)
            }
            withAnimation(.snappy) { picked[index] = set }
        } label: {
            row(HStack(alignment: .center, spacing: Space.medium) {
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(option.title)
                    if let about = option.description, !about.isEmpty, about != option.label {
                        Text(about).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .layoutProbe("form.text.option")
                Spacer(minLength: 0)
                check(on: on, several: question.multiSelect)
                    .layoutProbe("form.check.\(index).\(number)")
            })
            .background(on ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.clear))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .layoutProbe("form.row.\(index).\(number)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// A circle for one pick, a square for several, filled with the accent color while picked.
    private func check(on: Bool, several: Bool) -> some View {
        let name = several ? (on ? "checkmark.square.fill" : "square") : (on ? "checkmark.circle.fill" : "circle")
        return Image(systemName: name)
            .font(.title3)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
            .frame(width: Control.icon, height: Control.icon)
            .contentTransition(.symbolEffect(.replace))
    }

    /// The last row: words of the person's own, at the rows' x and as tall as a row.
    private func other(_ index: Int) -> some View {
        row(TextField("Other", text: words(index), axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...4)
            .layoutProbe("form.text.other"))
    }

    /// One secret: its label in a column, the hidden field after it, both on the row's middle.
    private func secret(_ label: String, at index: Int) -> some View {
        row(HStack(alignment: .center, spacing: Space.medium) {
            Text(label)
                .frame(minWidth: Control.photoWidth / 3, alignment: .leading)
                .layoutProbe("form.text.secret")
            SecureField(label, text: value(index), prompt: Text(""))
                .textFieldStyle(.plain)
                .textContentType(.password)
                .layoutProbe("form.field.\(index)")
        })
        .layoutProbe("form.secret.\(index)")
    }

    /// The words of the person's own for one question: typing them takes the place of a single pick.
    private func words(_ index: Int) -> Binding<String> {
        Binding {
            own[index] ?? ""
        } set: { text in
            own[index] = text
            if !text.isEmpty, form.questions[index].multiSelect == false { picked[index] = [] }
        }
    }

    private func value(_ index: Int) -> Binding<String> {
        Binding { values[index] ?? "" } set: { values[index] = $0 }
    }

    /// One answer per question, as the phone puts it; for a form for secrets, one value per field.
    var answers: [String] {
        if let fields = form.fields { return fields.indices.map { values[$0] ?? "" } }
        return form.questions.enumerated().map { index, question in
            RemoteForm.answer(question, picked: picked[index] ?? [], own: own[index] ?? "")
        }
    }
}
