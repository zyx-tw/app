import DeviceActivity
import Foundation

/// The monitor extension: the system calls it when the day's use of the whole iPhone passes one of the steps the app
/// set (`ScreenTime.watch`), and it keeps the step and the time in the app group. It sends nothing itself: the app
/// does that on its next wake. Nothing here knows an app or a category, only the total.
final class Monitor: DeviceActivityMonitor {
    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        guard let minutes = ScreenTimeMark.minutes(event: event.rawValue) else { return }
        let now = Date()
        ScreenTimeMarks.add(ScreenTimeMark(day: ScreenTimeMarks.day(of: now), minutes: minutes, at: now.timeIntervalSince1970))
    }
}
