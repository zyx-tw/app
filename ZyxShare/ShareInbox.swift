import Foundation

/// What kilod refused of the share sheet's messages (`ShareOutbox`), in the app group both the app and the extension
/// read: one folder per share, its files as they came and `share.json` written last, so a folder without it is still
/// being written. The app takes each folder whole into the home conversation's field, then deletes it, so the person
/// sees what did not go and can change it.
enum ShareInbox {
    static let group = "group.tw.zyx.app"
    static let manifest = "share.json"

    /// What one share holds: words (a link, a text) and the names of its files in that folder.
    struct Share: Codable {
        var text: String
        var files: [String]
    }

    /// The app group's folder; a debug check sets another, since a simulator build without signing has no group.
    nonisolated(unsafe) static var root: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)

    static var folder: URL? { root?.appendingPathComponent("Inbox", isDirectory: true) }
}
