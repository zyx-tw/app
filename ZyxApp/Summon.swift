import AppIntents
import SwiftUI

/// What calls the app up to talk: the share sheet (`zyx://share`), the Action button and Siri (`TalkToKilo`). Each
/// opens the conversation with Kilo, its field ready for words; a share also leaves its files and words in that field.
@MainActor enum Summon {
    /// Posted when the app is called up while it runs; the home screen opens Kilo afresh, as a notification's tap does.
    static let called = Notification.Name("tw.zyx.app.summon")
    /// A call not yet answered: kept until the home screen is up and in front, since a cold launch by the intent
    /// runs `perform` before there is a screen to hear `called`.
    static var pending = false

    /// Puts every finished share of the inbox into the field of the conversation `key` names, then empties the inbox.
    /// Returns whether there was any, and how many files stayed out (too large, unreadable, of a kind kilod does not
    /// take, or past `RemoteGate.mostFiles`). A share still being written (no `share.json` yet) waits for the next call.
    static func takeShares(into key: String) -> (took: Bool, left: Int) {
        guard let inbox = ShareInbox.folder,
              let folders = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else { return (false, 0) }
        var took = false
        var left = 0
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(ShareInbox.manifest)),
                  let share = try? JSONDecoder().decode(ShareInbox.Share.self, from: data) else { continue }
            var files = Drafts.files[key] ?? []
            for name in share.files {
                if files.count < RemoteGate.mostFiles, let file = ChatScreen.read(file: folder.appendingPathComponent(name)) {
                    files.append(file)
                } else {
                    left += 1
                }
            }
            Drafts.files[key] = files.isEmpty ? nil : files
            if !share.text.isEmpty {
                // Each share on a line of its own, and the cursor on the next, for the person's words.
                let typed = Drafts.text(for: key).trimmingCharacters(in: .newlines)
                Drafts.keep(text: (typed.isEmpty ? "" : typed + "\n") + share.text + "\n", for: key)
            }
            try? FileManager.default.removeItem(at: folder)
            took = true
        }
        return (took, left)
    }
}

/// The Action button's and Siri's way in: Kilo opens on the conversation with Kilo, the keyboard up.
struct TalkToKilo: AppIntent {
    static let title: LocalizedStringResource = "跟 Kilo 說"
    static let description = IntentDescription("打開跟 Kilo 的對話，直接打字")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        Summon.pending = true
        NotificationCenter.default.post(name: Summon.called, object: nil)
        return .result()
    }
}

struct KiloShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkToKilo(), phrases: ["跟 \(.applicationName) 說", "Talk to \(.applicationName)"],
                    shortTitle: "跟 Kilo 說", systemImageName: "bubble.left.and.text.bubble.right")
    }
}

/// Takes the shares and the calls of `Summon` for the home screen: each opens the conversation with Kilo afresh,
/// which reads the field from `Drafts`. The inbox is read on `zyx://share` and whenever the app comes to the front,
/// so a share whose open did not reach the app still arrives.
struct Summoned: ViewModifier {
    /// The field's key of the home conversation (`Drafts`), nil until it is known.
    let key: String?
    /// Opens the conversation with Kilo afresh, as a notification's tap does.
    let reopen: () -> Void
    @Environment(\.scenePhase) private var phase
    /// Files of a share that stayed out, said once in an alert.
    @State private var left = 0

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in if url == ShareInbox.url { take() } }
            .onChange(of: phase, initial: true) {
                guard phase == .active else { return }
                take()
                answer()
            }
            .onReceive(NotificationCenter.default.publisher(for: Summon.called)) { _ in answer() }
            .alert("\(left) 個檔案沒附上：太大、讀不到，或超過 \(RemoteGate.mostFiles) 個",
                   isPresented: Binding(get: { left > 0 }, set: { if !$0 { left = 0 } })) {
                Button("好") { left = 0 }
            }
    }

    /// Opens Kilo afresh for a call, with its field ready: the new field takes the keyboard.
    private func answer() {
        guard Summon.pending, phase == .active else { return }
        Summon.pending = false
        PasteField.focusSoon()
        reopen()
    }

    private func take() {
        guard let key else { return }
        let taken = Summon.takeShares(into: key)
        left += taken.left
        guard taken.took else { return }
        PasteField.focusSoon()
        reopen()
    }
}
