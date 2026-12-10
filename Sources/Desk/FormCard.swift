import SwiftUI
import ZyxKit

/// The questions Claude asks (AskUserQuestion), in the card's place above the composer, as the zyx app shows them on
/// the phone: each question's options to click, one or several, a line for words of the person's own, then Skip
/// and Send. The answers go back the way kilod puts them for the phone (`RemoteForm.answered`).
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

    var body: some View {
        GlassEffectContainer(spacing: gap) {
            VStack(alignment: .leading, spacing: edge) {
                // A long form scrolls inside the card, so Skip and Send stay in reach.
                ScrollView {
                    VStack(alignment: .leading, spacing: inset) {
                        if let fields = form.fields {
                            VStack(alignment: .leading, spacing: gap) {
                                Text(form.title ?? "").fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                                ForEach(Array(fields.enumerated()), id: \.offset) { index, label in
                                    SecureField(label, text: value(index))
                                        .textFieldStyle(.plain)
                                        .textContentType(.password)
                                        .padding(.horizontal, lead)
                                        .frame(minHeight: knob)
                                        .glassEffect(.regular, in: .rect(cornerRadius: knob / 2))
                                }
                            }
                        }
                        ForEach(Array(form.questions.enumerated()), id: \.offset) { index, question in
                            VStack(alignment: .leading, spacing: gap) {
                                Text(question.question).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                                ForEach(question.options, id: \.label) { option in
                                    choice(option, of: question, at: index)
                                }
                                TextField("Other", text: words(index), axis: .vertical)
                                    .textFieldStyle(.plain)
                                    .lineLimit(1...4)
                                    .padding(.horizontal, lead)
                                    .frame(minHeight: knob)
                                    .glassEffect(.regular, in: .rect(cornerRadius: knob / 2))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: tallest)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: gap) {
                    Spacer(minLength: 0)
                    button("Skip", weight: .regular, action: skip)
                    button("Send", weight: .bold) { send(answers) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(answers.contains { $0.isEmpty })
                }
            }
            .padding(inset - edge)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: bar / 2))
        }
        // A new form starts empty.
        .onChange(of: form) { picked = [:]; own = [:]; values = [:] }
    }

    private func button(_ title: String, weight: Font.Weight, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fontWeight(weight).padding(.horizontal, lead).frame(height: knob).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// One option: a glass row that may wrap, with a check while it is picked.
    private func choice(_ option: RemoteForm.Option, of question: RemoteForm.Question, at index: Int) -> some View {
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
            HStack(alignment: .firstTextBaseline, spacing: gap) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(option.label)
                    if let about = option.description, !about.isEmpty, about != option.label {
                        Text(about).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: question.multiSelect ? (on ? "checkmark.square.fill" : "square") : (on ? "checkmark.circle.fill" : "circle"))
                    .foregroundStyle(on ? .primary : .tertiary)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, lead)
            .padding(.vertical, gap)
            .frame(maxWidth: .infinity, minHeight: knob, alignment: .leading)
            .contentShape(.rect(cornerRadius: knob / 2))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: knob / 2))
        .accessibilityAddTraits(on ? .isSelected : [])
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
