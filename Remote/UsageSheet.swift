import SwiftUI

/// The account's usage limits, as Claude Code's /usage shows them: how much of each is used, and when it starts over.
struct UsageSheet: View {
    let limits: [RemoteLimit]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let limits, !limits.isEmpty {
                    ScrollView {
                        VStack(spacing: Space.medium) {
                            ForEach(limits) { LimitRow(limit: $0) }
                        }
                        .padding(.horizontal, Space.edge)
                    }
                } else if limits != nil {
                    ContentUnavailableView("沒有用量資料", systemImage: "chart.bar")
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("用量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .animation(.snappy, value: limits)
    }
}

/// One limit: its span, the share used as a bar, and when it resets.
private struct LimitRow: View {
    let limit: RemoteLimit

    var body: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text("\(Int(limit.percent.rounded()))%").font(.headline.monospacedDigit())
                    .foregroundStyle(limit.percent >= 90 ? .red : limit.percent >= 70 ? .orange : .primary)
            }
            ProgressView(value: min(limit.percent, 100), total: 100)
                .tint(limit.percent >= 90 ? .red : limit.percent >= 70 ? .orange : .accentColor)
            if let resets = limit.resets {
                Text("\(resets, format: .dateTime.weekday(.wide).hour().minute()) 重置")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .rowCard()
    }

    private var title: String {
        let span = switch limit.group {
        case "weekly": "本週"
        case "session", "five_hour": "5 小時"
        default: limit.group
        }
        return limit.model.map { "\(span)（\($0)）" } ?? span
    }
}
