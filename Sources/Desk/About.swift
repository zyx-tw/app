import AppKit
import ZyxKit

/// The About panel: this app's build and the build of the kilod it talks to, each with its version, commit and
/// build time, so a person can say which commits they run.
@MainActor
enum DeskAbout {
    /// The lines under the app's name: kilod's build, or why it is not known.
    static func credits(host: String, kilod: [String: Any]?) -> String {
        guard let kilod, let version = kilod["version"] as? String else {
            // A kilod older than its `version` answer gives an error instead; one out of reach gives nothing.
            return kilod == nil ? "kilod on \(host): not reached" : "kilod on \(host): older than its version answer"
        }
        let commit = kilod["commit"] as? String ?? "unknown"
        let built = kilod["built"] as? String ?? "unknown"
        return "kilod on \(host): \(version) (commit \(commit), built \(built))"
    }

    /// The panel's options for this app's build and these credits.
    static func options(credits: String) -> [NSApplication.AboutPanelOptionKey: Any] {
        let body = NSAttributedString(string: credits, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        return [
            .applicationVersion: Build.version,
            .version: "commit \(Build.commit), built \(Build.built)",
            .credits: body,
        ]
    }

    /// Which showing of the panel is the latest: an answer for an earlier one is dropped.
    private static var shown = 0
    /// Whether the latest showing has its last words: kilod's answer, or "not reached". A later answer would open
    /// a panel the person may have closed, so it is dropped.
    private static var answered = false

    /// Shows the panel at once, then again with kilod's answer, or "not reached" after 5 seconds without one.
    static func show() {
        let host = DeskHost.followed
        shown += 1
        answered = false
        let now = shown
        NSApp.orderFrontStandardAboutPanel(options: options(credits: "kilod on \(host): asking…"))
        NSApp.activate()
        Task {
            let answer = await Kilod.ask(host, ["version": true])
            guard now == shown, !answered else { return }
            answered = true
            NSApp.orderFrontStandardAboutPanel(options: options(credits: credits(host: host, kilod: answer)))
        }
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard now == shown, !answered else { return }
            answered = true
            NSApp.orderFrontStandardAboutPanel(options: options(credits: credits(host: host, kilod: nil)))
        }
    }
}
