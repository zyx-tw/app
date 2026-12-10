import AppKit
import SwiftUI
import Testing
@testable import Desk
import ZyxKit

/// A form for secrets kilod holds reaches the Mac by its screen, and draws as fields to type into, hidden.
@MainActor
struct SecretFormTests {
    private let form = RemoteForm(secret: "The lab wiki's login", fields: ["Account", "Password"])

    @Test func aWaitingScreenWithFieldsIsAFormForSecrets() {
        var pane = RemotePane(text: "secret", waiting: true)
        pane.form = form
        let found = Session.secretForm(pane)
        #expect(found?.form == form)
        #expect(found?.seen == pane.mark)
    }

    @Test func aQuestionOrAnIdleScreenIsNone() {
        var asked = RemotePane(text: "ask", waiting: true)
        asked.form = RemoteForm(questions: [.init(question: "Which?", options: [.init(label: "A")])])
        #expect(Session.secretForm(asked) == nil)
        #expect(Session.secretForm(RemotePane(text: "", waiting: false)) == nil)
        #expect(Session.secretForm(nil) == nil)
    }

    @Test func aPendingFormForSecretsDrawsAHiddenFieldForEachValue() {
        let card = FormCard(form: form, send: { _ in }, skip: {})
        #expect(card.answers == ["", ""])
        let host = NSHostingView(rootView: card.frame(width: 480))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func secure(_ view: NSView) -> [NSSecureTextField] {
            (view as? NSSecureTextField).map { [$0] } ?? view.subviews.flatMap(secure)
        }
        #expect(secure(host).count == 2)
        window.close()
    }
}
