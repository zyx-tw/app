import DeviceActivity
import FamilyControls
import SwiftUI
import UIKit
import os

/// Screen Time, for the person and for Kilo, within what Apple lets leave the phone.
///
/// The person sees today's or this week's time per app and per category on the Screen Time page
/// (`ScreenTimeScreen`), drawn by the report extension; those numbers cannot leave it, by Apple's design. Kilo gets
/// the day's total in steps: the app asks the system to watch the whole iPhone's use each day
/// (`DeviceActivityCenter`, a daily schedule with one event per `ScreenTimeMark.step` minutes, empty sets meaning
/// every app), the monitor extension keeps each step passed in the app group (`ScreenTimeMarks`), and the app sends
/// them to kilod on the wakes it already gets (front, silent push, a visit, Health's wake).
///
/// The app asks for Screen Time (`.individual`, the person's own device) only in front, once Kilo wants it
/// (`GET /screentime`) or the person opens the page. Nothing here logs a time.
@MainActor
final class ScreenTime {
    static let shared = ScreenTime()

    private nonisolated static let log = Logger(subsystem: "tw.zyx.app", category: "screentime")
    static let activity = DeviceActivityName("tw.zyx.app.day")
    private var sending = false

    var approved: Bool { AuthorizationCenter.shared.authorizationStatus == .approved }

    /// Asks the person, in front; true once allowed. Watching starts at once.
    func allow() async -> Bool {
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
        } catch {
            Self.log.error("screentime: not allowed, \(String(describing: error), privacy: .public)")
            return false
        }
        watch()
        return approved
    }

    /// Starts the daily watch unless it runs already.
    func watch() {
        guard approved else { return }
        let center = DeviceActivityCenter()
        guard !center.activities.contains(Self.activity) else { return }
        let schedule = DeviceActivitySchedule(intervalStart: DateComponents(hour: 0, minute: 0),
                                              intervalEnd: DateComponents(hour: 23, minute: 59, second: 59),
                                              repeats: true)
        var events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]
        for minutes in stride(from: ScreenTimeMark.step, through: ScreenTimeMark.most, by: ScreenTimeMark.step) {
            // Empty sets are every app, category and site (`includesAllActivity`); the use before the watch began
            // counts, so a watch started in the afternoon still counts the day from midnight.
            events[DeviceActivityEvent.Name(ScreenTimeMark.event(minutes))] = DeviceActivityEvent(
                applications: [], categories: [], webDomains: [],
                threshold: DateComponents(hour: minutes / 60, minute: minutes % 60), includesPastActivity: true)
        }
        do {
            try center.startMonitoring(Self.activity, during: schedule, events: events)
            Self.log.info("screentime: watching, \(events.count) steps")
        } catch {
            Self.log.error("screentime: watch refused, \(String(describing: error), privacy: .public)")
        }
    }

    /// Sends the marks waiting in the app group. `front`: the app is in front, where it may ask.
    func sync(front: Bool) async {
        guard !RemoteAPI.sample, let api = RemoteAPI.pusher, !sending else { return }
        if !approved {
            guard front, AuthorizationCenter.shared.authorizationStatus == .notDetermined,
                  (try? await api.screenTimeState().wanted) == true, await allow() else { return }
        }
        watch()
        await send(through: api)
    }

    /// Each file moved aside goes in pages, and is removed once kilod took all of it.
    func send(through api: RemoteAPI) async {
        guard !sending else { return }
        sending = true
        let task = UIApplication.shared.beginBackgroundTask(withName: "screentime")
        defer {
            sending = false
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
        for file in ScreenTimeMarks.waiting() {
            let marks = ScreenTimeMarks.marks(in: file).filter(\.valid)
            var rest = marks[...]
            while !rest.isEmpty {
                let page = Array(rest.prefix(ScreenTimeUpload.most))
                do {
                    try await api.screenTime(ScreenTimeUpload(marks: page))
                } catch {
                    Self.log.error("screentime: \(page.count) marks not sent: \(error.localizedDescription)")
                    return
                }
                rest = rest.dropFirst(page.count)
            }
            try? FileManager.default.removeItem(at: file)
            if !marks.isEmpty { Self.log.info("screentime: \(marks.count) marks sent") }
        }
    }
}

/// The Screen Time page: today or this week, per category and per app, as the report extension draws it.
struct ScreenTimeScreen: View {
    enum Span: String, CaseIterable, Identifiable {
        case today = "今天", week = "本週"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var span = Span.today
    @State private var approved = ScreenTime.shared.approved
    @State private var asking = false

    var body: some View {
        NavigationStack {
            Group {
                if approved {
                    DeviceActivityReport(DeviceActivityReport.Context("usage"), filter: filter)
                } else {
                    ContentUnavailableView {
                        Label("螢幕使用時間", systemImage: "hourglass")
                    } actions: {
                        Button("允許") {
                            asking = true
                            Task {
                                approved = await ScreenTime.shared.allow()
                                asking = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(asking)
                    }
                }
            }
            .toolbar {
                if approved {
                    ToolbarItem(placement: .principal) {
                        Picker("範圍", selection: $span) {
                            ForEach(Span.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var filter: DeviceActivityFilter {
        let calendar = Calendar.current
        let now = Date()
        let interval = calendar.dateInterval(of: span == .today ? .day : .weekOfYear, for: now)
            ?? DateInterval(start: calendar.startOfDay(for: now), end: now)
        return DeviceActivityFilter(segment: .daily(during: interval), users: .all, devices: .init([.iPhone]))
    }
}
