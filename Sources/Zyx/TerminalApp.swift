import AppKit
import RemoteHost
import ZyxKit

/// The terminal app on the Mac that runs tmux with the Claude Code sessions.
extension Terminal {
    static let bundle = "com.mitchellh.ghostty"

    /// Selects the pane's tmux window and pane, then brings the terminal to the front.
    static func focus(pane: String?) {
        if let pane {
            for arguments in Notice.jump(to: pane) { _ = run(arguments) }
        }
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.activate()
    }

    /// Opens a new tab with Claude Code in front of the person at the Mac, and brings the terminal to the front.
    static func newSessionInFront() {
        if newSession(behind: false) { NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.activate() }
    }
}
