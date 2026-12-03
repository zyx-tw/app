import WidgetKit

extension WidgetCenter {
    /// The Home Screen widget asks the machines itself; the app tells it when there is news.
    static func refreshSessions() {
        shared.reloadTimelines(ofKind: "Sessions")
    }
}
