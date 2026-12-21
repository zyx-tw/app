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
        let line = "kilod on \(host): \(version) (commit \(commit), built \(built))"
        // Same commit is tested; another commit with the same wire is expected to work; another wire is known to break.
        if let warning = Build.mismatch(kilod: kilod) { return line + "\n" + warning }
        return commit == Build.commit ? line : line + "\nNot the same commit as this app: only the same commit is tested."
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

    /// Tells the person once a launch, as a notice, when the kilod it reached is known not to work with this build.
    static func warnIfMismatched() {
        guard ProcessInfo.processInfo.environment["ZYX_DESK_SAMPLE"] == nil else { return }
        let host = DeskHost.followed
        Task {
            guard let warning = Build.mismatch(kilod: await Kilod.ask(host, ["version": true])) else { return }
            Notifier.shared.post(tab: "versions", title: "Kilo.app and kilod do not match", body: warning)
        }
    }

    /// Which click is the latest: only its panel opens.
    private static var asked = 0
    /// Whether the latest click's panel has opened.
    private static var opened = false

    /// Opens the panel once kilod answers, or after 5 seconds with "not reached". A panel already on screen does not
    /// take new options, so it opens once, with its last words.
    static func show() {
        let host = DeskHost.followed
        asked += 1
        opened = false
        let now = asked
        func open(_ kilod: [String: Any]?) {
            guard now == asked, !opened else { return }
            opened = true
            NSApp.orderFrontStandardAboutPanel(options: options(credits: credits(host: host, kilod: kilod)))
            NSApp.activate()
        }
        Task { open(await Kilod.ask(host, ["version": true])) }
        Task {
            try? await Task.sleep(for: .seconds(5))
            open(nil)
        }
    }
}
