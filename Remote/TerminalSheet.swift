import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// What the session's terminal shows, with the keys that answer a dialog or walk a menu.
struct TerminalSheet: View {
    let session: String
    @Environment(\.remote) private var api
    @State private var screen: RemotePane?
    @State private var failed = false
    @State private var pressing = false
    @State private var stale = false
    @Environment(\.dismiss) private var dismiss

    private static let keys: [[(String, RemoteKey)]] = [
        [("esc", .escape), ("tab", .tab), ("⇧tab", .backtab), ("y", .yes), ("n", .no)],
        [("1", .one), ("2", .two), ("3", .three), ("4", .four), ("5", .five)],
        [("←", .left), ("↑", .up), ("↓", .down), ("→", .right), ("⏎", .enter)],
    ]

    var body: some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                Text(screen?.text ?? "")
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(Space.medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottomLeading)
            .overlay {
                if screen == nil && failed {
                    ContentUnavailableView("讀不到終端機畫面", systemImage: "wifi.exclamationmark")
                } else if screen == nil {
                    ProgressView()
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: Space.small) {
                    if stale {
                        Text("畫面剛更新，請再按一次").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(Array(Self.keys.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: Space.small) {
                            ForEach(row, id: \.1) { label, key in
                                Button {
                                    // One key at a time, pressed at the screen on show: the
                                    // next waits for the Mac's answer and the screen after it.
                                    guard let mark = screen?.mark, !pressing else { return }
                                    pressing = true
                                    Task {
                                        do {
                                            try await api.press(key, seen: mark, in: session)
                                            stale = false
                                        } catch let error as RemoteAPI.Failure where error.waiting {
                                            // The Mac's screen moved on: show it, and let the person press again.
                                            stale = true
                                        } catch {}
                                        await load()
                                        pressing = false
                                    }
                                } label: {
                                    Text(label).font(.callout.monospaced()).lineLimit(1).fixedSize()
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                }
                                .buttonStyle(.glass)
                                .accessibilityLabel(key.rawValue)
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.medium)
                .padding(.bottom, Space.small)
                // No keys for a screen that is not the Mac's current one.
                .disabled(pressing || failed || screen == nil)
            }
            .navigationTitle("終端機畫面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .task {
                while !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private func load() async {
        do {
            let latest = try await api.screen(session)
            if latest != screen { screen = latest }
            failed = false
        } catch {
            failed = true
        }
    }
}

/// A dialog Claude Code waits on, answered with one tap instead of in the terminal.
/// It shows all the dialog says, so what a tap approves is on the screen.
struct DialogCard: View {
    let dialog: RemoteDialog
    let stale: Bool
    let answering: Bool
    let choose: (RemoteDialog.Choice) -> Void
    /// Moves past a question with boxes to tick: to the next question, or to the page that submits.
    let next: () -> Void
    let terminal: () -> Void

    var body: some View {
        GlassEffectContainer { card }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            if !dialog.text.isEmpty {
                Text(dialog.text)
                    // A question reads as words; a command or a plan keeps the terminal's columns.
                    .font(dialog.question ? .body.weight(.semibold) : .footnote.monospaced())
                    .lineSpacing(Space.hairline)
                    .textSelection(.enabled)
            }
            ForEach(dialog.choices) { choice in
                Button { choose(choice) } label: {
                    HStack(spacing: Space.medium) {
                        if let ticked = choice.ticked {
                            Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(ticked ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                .contentTransition(.symbolEffect(.replace))
                        }
                        VStack(alignment: .leading, spacing: Space.hairline) {
                            Text(choice.label)
                            if !choice.detail.isEmpty {
                                Text(choice.detail).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.medium)
                    .padding(.vertical, Space.small)
                    .frame(minHeight: Control.field)
                    .contentShape(.rect(cornerRadius: Corner.inner))
                }
                // Glass drawn here: the glass button style keeps its pill whatever the border shape says,
                // and a pill does not fit a choice of 2 lines.
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Corner.inner))
            }
            if dialog.ticks {
                Button("下一步", systemImage: "chevron.right", action: next)
                    .buttonStyle(.glass)
                    .tint(.primary)
            }
            if dialog.needsTerminal || dialog.choices.isEmpty {
                Button("在終端機回答", systemImage: "terminal", action: terminal)
                    .buttonStyle(.glass)
                    .tint(.primary)
            }
            if stale {
                Text("畫面剛更新，請再按一次").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .buttonBorderShape(.roundedRectangle(radius: Corner.inner))
        .disabled(answering)
        // Glass like the composer under it: the dialog is a control panel over the conversation, not
        // a message. The container lets the choices' glass sit on the card's as one surface.
        .padding(Space.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: Corner.card))
        .contentShape(.rect(cornerRadius: Corner.card))
    }
}

/// A dialog with no numbered choices, such as the list /resume shows: its lines as the terminal draws them, and
/// the keys that move the selection, pick and close.
struct PickerCard: View {
    let text: String
    let stale: Bool
    let answering: Bool
    let press: (RemoteKey) -> Void

    /// The dialog at the bottom of the screen: from the last full-width rule down, without blank lines.
    private var dialog: String {
        let lines = text.components(separatedBy: "\n")
        let rule = lines.lastIndex { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.count >= 20 && t.allSatisfy { "▔─━═".contains($0) }
        }
        let below = lines[(rule.map { $0 + 1 } ?? max(0, lines.count - 16))...]
        return below.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(20).joined(separator: "\n")
    }

    private static let keys: [(String, String, RemoteKey)] = [
        ("上", "chevron.up", .up), ("下", "chevron.down", .down), ("選這個", "return", .enter), ("關閉", "xmark", .escape),
    ]

    var body: some View {
        GlassEffectContainer {
            VStack(alignment: .leading, spacing: Space.medium) {
                Text(dialog)
                    .font(.footnote.monospaced())
                    .lineSpacing(Space.hairline)
                    .textSelection(.enabled)
                HStack(spacing: Space.small) {
                    ForEach(Self.keys, id: \.0) { label, symbol, key in
                        Button { press(key) } label: {
                            // One height for every symbol: a chevron and a return arrow are drawn at different sizes.
                            Label(label, systemImage: symbol).labelStyle(.iconOnly).frame(maxWidth: .infinity, minHeight: Control.icon)
                        }
                        .buttonStyle(.glass)
                        .tint(.primary)
                    }
                }
                if stale {
                    Text("畫面剛更新，請再按一次").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .disabled(answering)
            .padding(Space.card)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: Corner.card))
        }
    }
}

/// A list Claude Code asks to pick from, in the field's place: one tap on an item picks it.
struct PickerList: View {
    let picker: RemotePicker
    let stale: Bool
    let answering: Bool
    let pick: (Int) -> Void
    let close: () -> Void

    var body: some View {
        GlassEffectContainer {
            VStack(spacing: Space.small) {
                ScrollView {
                    VStack(spacing: Space.small) {
                        ForEach(Array(picker.items.enumerated()), id: \.offset) { index, item in
                            Button { pick(index) } label: {
                                VStack(alignment: .leading, spacing: Space.hairline) {
                                    Text(item.label).lineLimit(1)
                                    if !item.detail.isEmpty {
                                        Text(item.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, Space.medium)
                                .padding(.vertical, Space.small)
                                .frame(minHeight: Control.field)
                                .contentShape(.rect(cornerRadius: Corner.inner))
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Corner.inner))
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 320)
                if stale {
                    Text("畫面剛更新，請再按一次").font(.footnote).foregroundStyle(.secondary)
                }
                Button("關閉", action: close)
                    .buttonStyle(.glass)
                    .tint(.primary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .disabled(answering)
        }
    }
}
