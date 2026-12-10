import AppKit
import Foundation

/// What a performance check counts (`ZYX_DESK_SAMPLE=perf`): how often the conversation's rows are drawn again, and how
/// many letters were typed meanwhile. With `ZYX_DESK_PERF_OUT` and `ZYX_DESK_PERF_SECONDS`, the app writes them, its
/// CPU time and its memory as JSON to that file after that many seconds, and quits. `scripts/desk-perf-check.sh` reads it.
@MainActor
enum Perf {
    /// Times the conversation's rows were worked out again (`RowView.reacted`, which walks every row).
    static var rows = 0
    /// Letters the check typed, and pieces of a reply it streamed.
    static var typed = 0
    static var streamed = 0
    /// Times SwiftUI asked an inline text view its size, times that ask laid the text out afresh (not cached), and
    /// times the text view's storage was replaced.
    static var sized = 0
    static var laidOut = 0
    static var setText = 0
    /// Times the paragraph being written was drawn as SwiftUI text.
    static var liveDrawn = 0

    static func start() {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["ZYX_DESK_PERF_OUT"], let seconds = env["ZYX_DESK_PERF_SECONDS"].flatMap(Double.init) else { return }
        // The counting starts once the window has settled.
        let settle = 5.0
        Task {
            try? await Task.sleep(for: .seconds(settle))
            rows = 0
            typed = 0
            streamed = 0
            sized = 0
            laidOut = 0
            setText = 0
            liveDrawn = 0
            let cpu = cpuSeconds()
            try? await Task.sleep(for: .seconds(seconds))
            let report: [String: Any] = [
                "seconds": seconds,
                "cpu_percent": (cpuSeconds() - cpu) / seconds * 100,
                "rows_drawn": rows,
                "typed": typed,
                "streamed": streamed,
                "sized": sized,
                "laid_out": laidOut,
                "set_text": setText,
                "live_drawn": liveDrawn,
                "footprint_mb": footprint() / 1_048_576,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: out))
            }
            exit(0)
        }
    }

    /// The process's CPU time, user and system, in seconds.
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// The memory the system counts against the app, as Activity Monitor shows it.
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) : 0
    }
}
