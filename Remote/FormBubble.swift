import SwiftUI

/// The questions Kilo asks in the zyx app, as a bubble on its side: each question's options to tap, one or several,
/// and a line for words of the person's own. Sent, it leaves; the conversation keeps one line of the answer.
struct FormBubble: View {
    let form: RemoteForm
    let stale: Bool
    let answering: Bool
    let send: ([String]) -> Void
    let skip: () -> Void

    /// The options picked, by question.
    @State private var picked: [Int: Set<String>] = [:]
    /// Words of the person's own, by question.
    @State private var own: [Int: String] = [:]
    /// The secrets typed, by field: kept only in this view, and dropped the moment they are sent.
    @State private var values: [Int: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            if let fields = form.fields {
                VStack(alignment: .leading, spacing: Space.small) {
                    Text(form.title ?? "")
                        .lineSpacing(6)
                        .padding(.bottom, Space.tight)
                    ForEach(Array(fields.enumerated()), id: \.offset) { index, label in
                        secret(label, at: index)
                    }
                }
            }
            ForEach(Array(form.questions.enumerated()), id: \.offset) { index, question in
                VStack(alignment: .leading, spacing: Space.small) {
                    Text(MarkdownText.inline(question.question))
                        .lineSpacing(6)
                        .padding(.bottom, Space.tight)
                    ForEach(question.options, id: \.label) { option in
                        choice(option, of: question, at: index)
                    }
                    TextField("其他", text: words(index), axis: .vertical)
                        .lineLimit(1...4)
                        .padding(.horizontal, Space.medium)
                        .padding(.vertical, Space.small)
                        .frame(minHeight: Control.field)
                        .glassEffect(.regular, in: .rect(cornerRadius: Corner.inner))
                }
            }
            if stale {
                Text("問題剛更新，請再送一次").font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: Space.small) {
                Button("略過", action: skip)
                    .buttonStyle(.glass)
                    .tint(.primary)
                Spacer()
                Button("送出") {
                    let sent = answers
                    values = [:]
                    send(sent)
                }
                    .buttonStyle(.glass)
                    .tint(.primary)
                    .disabled(answers.contains { $0.isEmpty })
            }
        }
        .disabled(answering)
        .padding(.horizontal, Space.large)
        .padding(.vertical, Space.medium)
        .background(.fill.tertiary, in: .rect(cornerRadius: Corner.bubble))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, Space.wide)
        // A new form starts empty.
        .onChange(of: form) { picked = [:]; own = [:]; values = [:] }
        // Nothing typed here outlives the bubble.
        .onDisappear { values = [:] }
    }

    /// One field for a secret: the system's secure field, which the Passwords app fills and a paste reaches. An
    /// account's name is plain text, as the system's own sign-in forms show it.
    @ViewBuilder private func secret(_ label: String, at index: Int) -> some View {
        let value = Binding { values[index] ?? "" } set: { values[index] = $0 }
        Group {
            if Self.isAccount(label) {
                TextField(label, text: value)
                    .textContentType(.username)
            } else {
                SecureField(label, text: value)
                    .textContentType(.password)
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .padding(.horizontal, Space.medium)
        .frame(minHeight: Control.field)
        .glassEffect(.regular, in: .rect(cornerRadius: Corner.inner))
    }

    /// Whether a field names an account rather than a secret.
    static func isAccount(_ label: String) -> Bool {
        let label = label.lowercased()
        return ["帳號", "使用者", "user", "email", "信箱", "account", "login"].contains { label.contains($0) }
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
            HStack(alignment: .firstTextBaseline, spacing: Space.small) {
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(option.label)
                    if let about = option.description, !about.isEmpty, about != option.label {
                        Text(about).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: question.multiSelect ? (on ? "checkmark.square.fill" : "square") : (on ? "checkmark.circle.fill" : "circle"))
                    .foregroundStyle(on ? .primary : .tertiary)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, Space.medium)
            .padding(.vertical, Space.small)
            .frame(maxWidth: .infinity, minHeight: Control.field, alignment: .leading)
            .contentShape(.rect(cornerRadius: Corner.inner))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Corner.inner))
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

    /// One answer per question: the options picked, in their order, then the person's own words.
    private var answers: [String] {
        if let fields = form.fields { return fields.indices.map { values[$0] ?? "" } }
        return form.questions.enumerated().map { index, question in
            let labels = question.options.map(\.label).filter { picked[index]?.contains($0) == true }
            let typed = (own[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return RemoteForm.joined(labels + (typed.isEmpty ? [] : [typed]))
        }
    }
}
