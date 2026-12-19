import DeviceActivity
import ExtensionKit
import FamilyControls
@preconcurrency import ManagedSettings
import SwiftUI
import ZyxUI

/// The Screen Time page's content: the total, the categories and the apps of the days the app's filter names, drawn by
/// the system in this extension. What it reads stays here: Apple's sandbox lets a report extension write, send or share
/// nothing, so the per-app numbers are for the person's eyes on the phone, never for kilo.
@main
struct ZyxReport: DeviceActivityReportExtension {
    var body: some DeviceActivityReportScene {
        UsageReport { UsageView(usage: $0) }
    }
}

extension DeviceActivityReport.Context {
    /// The app shows this one (`ScreenTimeScreen`).
    static let usage = Self("usage")
}

/// One row: a category or an app, and how long.
nonisolated struct UsageRow: Identifiable, Sendable {
    let id: String
    let name: String
    let app: ApplicationToken?
    var time: TimeInterval
}

nonisolated struct Usage: Sendable {
    var total: TimeInterval = 0
    var categories: [UsageRow] = []
    var apps: [UsageRow] = []
}

/// Read off the main actor, as the system calls it.
nonisolated struct UsageReport: DeviceActivityReportScene {
    let context: DeviceActivityReport.Context = .usage
    let content: (Usage) -> UsageView

    /// The most rows of each list: the rest is little time.
    private static let most = 12

    func makeConfiguration(representing data: DeviceActivityResults<DeviceActivityData>) async -> Usage {
        var usage = Usage()
        var categories: [String: UsageRow] = [:]
        var apps: [String: UsageRow] = [:]
        for await device in data {
            for await segment in device.activitySegments {
                usage.total += segment.totalActivityDuration
                for await category in segment.categories {
                    let name = category.category.localizedDisplayName ?? "其他"
                    categories[name, default: UsageRow(id: name, name: name, app: nil, time: 0)].time += category.totalActivityDuration
                    for await app in category.applications {
                        let name = app.application.localizedDisplayName ?? app.application.bundleIdentifier ?? "App"
                        let key = app.application.bundleIdentifier ?? name
                        apps[key, default: UsageRow(id: key, name: name, app: app.application.token, time: 0)].time += app.totalActivityDuration
                    }
                }
            }
        }
        usage.categories = Array(categories.values.filter { $0.time >= 60 }.sorted { $0.time > $1.time }.prefix(Self.most))
        usage.apps = Array(apps.values.filter { $0.time >= 60 }.sorted { $0.time > $1.time }.prefix(Self.most))
        return usage
    }
}

struct UsageView: View {
    let usage: Usage

    var body: some View {
        List {
            Section {
                Text(Self.words(usage.total))
                    .font(.largeTitle.weight(.semibold).monospacedDigit())
                    .accessibilityLabel("總共 \(Self.words(usage.total))")
            }
            if !usage.categories.isEmpty {
                Section("類別") { ForEach(usage.categories) { row($0) } }
            }
            if !usage.apps.isEmpty {
                Section("App") { ForEach(usage.apps) { row($0) } }
            }
        }
    }

    private func row(_ item: UsageRow) -> some View {
        HStack {
            if let app = item.app { Label(app).labelStyle(.titleAndIcon) } else { Text(item.name) }
            Spacer(minLength: Space.small)
            Text(Self.words(item.time)).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    static func words(_ time: TimeInterval) -> String {
        let minutes = Int(time / 60)
        let hours = minutes / 60
        return hours > 0 ? "\(hours) 小時 \(minutes % 60) 分" : "\(minutes) 分"
    }
}
