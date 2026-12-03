import ActivityKit

/// The Live Activity of kilod's Claude Code sessions. kilod starts,
/// updates and ends it through Apple, by this type's name (`APNs.attributes`).
struct SessionsAttributes: ActivityAttributes {
    typealias ContentState = RemoteActivity
}
