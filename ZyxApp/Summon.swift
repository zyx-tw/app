import AppIntents
import SwiftUI

/// What calls the app up to talk: the Action button, Siri and Spotlight (`TalkToKilo`). Each opens the conversation
/// with Kilo, its field ready for words.
@MainActor enum Summon {
    /// Posted when the app is called up while it runs; the home screen opens Kilo afresh, as a notification's tap does.
    static let called = Notification.Name("tw.zyx.app.summon")
    /// A call not yet answered: kept until the home screen is up and in front, since a cold launch by the intent
    /// runs `perform` before there is a screen to hear `called`.
    static var pending = false
}

/// The Action button's and Siri's way in: Kilo opens on the conversation with Kilo, the keyboard up. iOS has no way
/// for an app to start dictation, so the keyboard's microphone is one tap away.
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

/// Answers the calls of `Summon` for the home screen: each opens the conversation with Kilo afresh, and its new field
/// takes the keyboard.
struct Summoned: ViewModifier {
    /// Opens the conversation with Kilo afresh, as a notification's tap does.
    let reopen: () -> Void
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .onChange(of: phase, initial: true) { answer() }
            .onReceive(NotificationCenter.default.publisher(for: Summon.called)) { _ in answer() }
    }

    private func answer() {
        guard Summon.pending, phase == .active else { return }
        Summon.pending = false
        PasteField.focusSoon()
        reopen()
    }
}
