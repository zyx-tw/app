import AppIntents
import Foundation

/// Kilo's actions in the Shortcuts app, for the person's shortcuts and automations: each runs in the background,
/// without opening Kilo, and reaches home through kilod's `POST /shortcuts` as kilod's own words
/// (`ShortcutCall.notice`), never as words the person typed: an automation runs with nobody at the phone, and what
/// it hands on (a message, a variable) may be someone else's.
enum KiloShortcut {
    /// Hands one call to kilod and says what became of it.
    static func send(_ kind: ShortcutCall.Kind, name: String? = nil, text: String) async throws -> (id: String, state: String) {
        guard let api = RemoteAPI.pusher else { throw Unreached() }
        let call = ShortcutCall(kind: kind, name: name?.trimmingCharacters(in: .whitespacesAndNewlines),
                                text: String(text.prefix(ShortcutCall.mostText)), id: UUID().uuidString.lowercased())
        guard call.valid else { throw Empty() }
        do {
            return (call.id, try await api.shortcut(call).state)
        } catch {
            throw Unreached()
        }
    }

    struct Unreached: LocalizedError {
        var errorDescription: String? { "連不上 kilo：要打開 Tailscale" }
    }

    struct Empty: LocalizedError {
        var errorDescription: String? { "沒有內容可以傳給 Kilo" }
    }
}

/// Send a message to Kilo: words, with any variable in them, to the conversation with Kilo.
struct SendToKilo: AppIntent {
    static let title: LocalizedStringResource = "傳訊息給 Kilo"
    static let description = IntentDescription("把一段文字傳給 Kilo，不打開 App。Kilo 會知道這是捷徑傳的。")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "訊息")
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("傳 \(\.$text) 給 Kilo")
    }

    func perform() async throws -> some IntentResult {
        _ = try await KiloShortcut.send(.message, text: text)
        return .result()
    }
}

/// Tell Kilo something happened: an event's name (arriving home, getting in the car, a Focus) and what came with it.
struct TellKilo: AppIntent {
    static let title: LocalizedStringResource = "告訴 Kilo 發生了什麼事"
    static let description = IntentDescription("讓 Kilo 知道一件事發生了，例如到家、上車、開始專注。不打開 App，Kilo 自己決定要不要說話。")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "事件")
    var name: String

    @Parameter(title: "內容")
    var text: String?

    static var parameterSummary: some ParameterSummary {
        Summary("告訴 Kilo「\(\.$name)」") {
            \.$text
        }
    }

    func perform() async throws -> some IntentResult {
        _ = try await KiloShortcut.send(.event, name: name, text: text ?? "")
        return .result()
    }
}

/// Ask Kilo and get the answer: the answer is the action's result, for the next step. A question home cannot take at once
/// (it is in the middle of something) is answered in the chat instead, and the result says so. `LongRunningIntent`
/// is iOS 27's: the app still runs on iOS 26, without this action.
@available(iOS 27.0, *)
struct AskKilo: AppIntent, LongRunningIntent {
    static let title: LocalizedStringResource = "問 Kilo 並取得回答"
    static let description = IntentDescription("問 Kilo 一個問題，把回答交給捷徑的下一步。Kilo 正在忙時，回答會出現在聊天室。")
    static let supportedModes: IntentModes = .background
    /// How long the action waits for the answer, past the usual 30 seconds (`LongRunningIntent`).
    static let wait: Duration = .seconds(120)

    @Parameter(title: "問題")
    var question: String

    static var parameterSummary: some ParameterSummary {
        Summary("問 Kilo \(\.$question)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let answer = try await performBackgroundTask {
            let (id, state) = try await KiloShortcut.send(.ask, text: question)
            guard state == "sent", let api = RemoteAPI.pusher else { return "Kilo 正在忙，回答會出現在聊天室。" }
            progress.totalUnitCount = Int64(Self.wait.components.seconds)
            let start = ContinuousClock.now
            while ContinuousClock.now - start < Self.wait {
                try Task.checkCancellation()
                try await Task.sleep(for: .seconds(2))
                progress.completedUnitCount = Int64((ContinuousClock.now - start).components.seconds)
                let read = try? await api.shortcutAnswer(id)
                switch read?.state {
                case "answered": return read?.answer ?? ""
                case "failed", "unknown": return "Kilo 沒有回答，請到聊天室看。"
                default: continue
                }
            }
            return "Kilo 還在想，回答會出現在聊天室。"
        }
        return .result(value: answer)
    }
}
