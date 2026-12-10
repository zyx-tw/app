import Foundation

/// Where the share sheet leaves what was shared to Kilo, in the app group both the app and the extension read: one
/// folder per share, its files as they came and `share.json` written last, so a folder without it is still being
/// written. The app takes each folder whole into the home conversation's field, then deletes it.
enum ShareInbox {
    static let group = "group.tw.zyx.app"
    /// The URL that brings the app forward to take the inbox.
    static let url = URL(string: "zyx://share")!
    static let manifest = "share.json"

    /// What one share holds: words (a link, a text) and the names of its files in that folder.
    struct Share: Codable {
        var text: String
        var files: [String]
    }

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Inbox", isDirectory: true)
    }
}
