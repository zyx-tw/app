import ActivityKit

/// The Live Activity of the Mac's Claude Code sessions. The Mac starts,
/// updates and ends it through Apple, by this type's name (`APNs.attributes`).
struct SessionsAttributes: ActivityAttributes {
    typealias ContentState = RemoteActivity
}
