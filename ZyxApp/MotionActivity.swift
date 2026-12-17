import CoreMotion
import UIKit
import os

/// How the person moved (still, walking, running, cycling, in a car), from the motion coprocessor's activity history
/// (`CMMotionActivityManager`), handed to kilod for Kilo to tell a day as a timeline.
///
/// CoreMotion never wakes the app and delivers no live updates while it is suspended; Apple's answer for that time is
/// the history query, which reaches back 7 days at most. So the app reads the history on the wakes it already gets:
/// coming to the front, kilod's silent push, a visit, and Health's hourly wake. Each read starts at an anchor, the
/// start of the last change kilod took, and goes to now: reports may come minutes late, so the last change is read
/// again and kilo counts a change once by its start. A read that fails keeps the anchor.
///
/// There is no call that asks for permission: the first query shows the system's sheet. The app runs that first query
/// only in front, and only once Kilo wants motion (`GET /motion` says `wanted`); in the background it reads only when
/// allowed. Nothing here logs a time or a kind.
@MainActor
final class Motion {
    static let shared = Motion()

    private nonisolated static let log = Logger(subsystem: "tw.zyx.app", category: "motion")
    private static let anchorKey = "motion.anchor"
    /// The system keeps 7 days; a read starts a little inside them.
    private static let history: TimeInterval = 7 * 86400 - 600
    /// Wakes come often (every Health kind, every visit): the background reads at most this often.
    private static let gap: TimeInterval = 10 * 60

    private let manager = CMMotionActivityManager()
    private var reading = false
    private var last: Date?

    private static var available: Bool {
        !RemoteAPI.sample && RemoteAPI.pusher != nil && CMMotionActivityManager.isActivityAvailable()
    }

    /// The start of the last change kilod took.
    private var anchor: Date? {
        get { UserDefaults.standard.object(forKey: Self.anchorKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: Self.anchorKey) }
    }

    /// Reads from the anchor to now and hands it to kilod. `front`: the app is in front, where the first query may ask.
    /// `asked`: kilod's push, Kilo waiting for it, so the gap between background reads does not hold it back.
    func sync(front: Bool, asked: Bool = false) async {
        guard Self.available, let api = RemoteAPI.pusher, !reading else { return }
        if !front, !asked, let last, Date().timeIntervalSince(last) < Self.gap { return }
        switch CMMotionActivityManager.authorizationStatus() {
        case .authorized: break
        case .notDetermined:
            guard front, (try? await api.motionState().wanted) == true else { return }
        default: return
        }
        reading = true
        last = Date()
        let task = UIApplication.shared.beginBackgroundTask(withName: "motion")
        defer {
            reading = false
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
        let now = Date()
        let from = max(anchor ?? .distantPast, now.addingTimeInterval(-Self.history))
        guard let changes = await read(from: from, to: now), !changes.isEmpty else { return }
        var rest = changes[...]
        while !rest.isEmpty {
            let page = Array(rest.prefix(MotionUpload.most))
            do {
                try await api.motion(MotionUpload(changes: page))
            } catch {
                Self.log.error("motion: \(page.count) changes not sent: \(error.localizedDescription)")
                return
            }
            anchor = Date(timeIntervalSince1970: page[page.count - 1].start)
            rest = rest.dropFirst(page.count)
        }
    }

    /// The system's changes in order, a change that repeats the one before it left out; nil when the read failed.
    /// No samples in the range is an error too (`CMErrorUnknown`, Apple's documentation): it reads as nothing new.
    private func read(from: Date, to: Date) async -> [MotionChange]? {
        await withCheckedContinuation { (done: CheckedContinuation<[MotionChange]?, Never>) in
            // The answer comes on the main queue: this closure belongs to the main actor, and Swift stops an app whose
            // main-actor closure runs on another queue.
            manager.queryActivityStarting(from: from, to: to, to: .main) { activities, error in
                if let error {
                    // The code alone: it says why (not allowed, not available), never what was read.
                    Self.log.error("motion: read failed, code \((error as NSError).code)")
                    return done.resume(returning: nil)
                }
                var out: [MotionChange] = []
                for activity in activities ?? [] {
                    let change = Self.change(activity)
                    guard change.valid else { continue }
                    if let before = out.last, before.kinds == change.kinds, before.confidence == change.confidence { continue }
                    out.append(change)
                }
                done.resume(returning: out)
            }
        }
    }

    private nonisolated static func change(_ activity: CMMotionActivity) -> MotionChange {
        var kinds: [String] = []
        if activity.stationary { kinds.append("stationary") }
        if activity.walking { kinds.append("walking") }
        if activity.running { kinds.append("running") }
        if activity.automotive { kinds.append("automotive") }
        if activity.cycling { kinds.append("cycling") }
        if activity.unknown { kinds.append("unknown") }
        return MotionChange(start: activity.startDate.timeIntervalSince1970, kinds: kinds,
                            confidence: activity.confidence.rawValue)
    }
}
