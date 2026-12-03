import AppIntents
import Foundation
#if !WIDGETS
import UIKit
#endif

// Built into the app and the widgets: a button in a widget names the intent, and iOS runs it in
// the app, which holds the machines' tokens. The widgets' copy never runs its body.

/// Yes or No to the dialog a waiting session shows, from the Lock Screen. The Mac takes it only
/// while that session's screen still has the mark the button carries.
struct AnswerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer a session"
    static let isDiscoverable = false
    /// A locked phone in someone else's hand must not allow a command.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Session") var session: String
    @Parameter(title: "Screen") var seen: String
    @Parameter(title: "Yes") var yes: Bool

    init() {}

    init(session: String, seen: String, yes: Bool) {
        self.session = session
        self.seen = seen
        self.yes = yes
    }

    func perform() async throws -> some IntentResult {
        #if !WIDGETS
        // The push came from outside the tailnet: only a session id and a mark, nothing that could reshape the request.
        guard UUID(uuidString: session) != nil, !seen.isEmpty, seen.allSatisfy(\.isHexDigit) else { return .result() }
        // Yes is the first choice; Escape answers no.
        try await RemoteAPI.pusher?.press(yes ? .one : .escape, seen: seen, in: session, dialog: true)
        #endif
        return .result()
    }
}

/// A new Claude Code session, from Control Center: on kilo, which runs them all day, and the remote opens.
struct NewSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "New session"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        #if !WIDGETS
        // The app's own link, as a tap on the Live Activity: it opens the remote's list over any other service.
        await MainActor.run { _ = UIApplication.shared.open(RemoteActivity.link(to: nil)) }
        if let machine = RemoteMachine.all.first(where: { !$0.push }) ?? RemoteMachine.all.first {
            try await RemoteAPI(machine: machine).create()
        }
        #endif
        return .result()
    }
}
