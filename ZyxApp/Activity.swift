import SwiftUI

/// What Kilo has going, over the whole screen from the right, the left sidebar's mirror: what waits on the person,
/// what each working tab is doing now, and what got done today. Bottom-anchored like the sidebar, the nearest to
/// the thumb first. MOCK: the rows are today's sample, not yet fed by kilod.
struct ActivityItem: Identifiable {
    enum Kind { case waiting, working, done }
    let id = UUID()
    let kind: Kind
    let title: String
    var detail: String = ""
    var link: String?
}

struct ActivityPanel: View {
    let items: [ActivityItem]
    let lastPage: String?
    let close: () -> Void

    var body: some View {
        GeometryReader { box in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.tight) {
                    if let lastPage {
                        Button {} label: {
                            Label(lastPage, systemImage: "doc.richtext").font(.footnote).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(Row(picked: false))
                        .padding(.bottom, Space.medium)
                    }
                    Spacer(minLength: 0)
                    section("今天完成", items.filter { $0.kind == .done })
                    section("進行中", items.filter { $0.kind == .working })
                    section("等你", items.filter { $0.kind == .waiting })
                }
                .padding(.horizontal, Space.edge)
                .padding(.bottom, Space.small)
                .frame(maxWidth: .infinity, minHeight: box.size.height, alignment: .bottom)
                .contentShape(.rect)
                .onTapGesture(perform: close)
            }
            .defaultScrollAnchor(.bottom)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [ActivityItem]) -> some View {
        if !rows.isEmpty {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, Space.large).padding(.top, Space.medium)
            ForEach(rows) { item in
                Button {} label: { row(item) }.buttonStyle(Row(picked: false))
            }
        }
    }

    private func row(_ item: ActivityItem) -> some View {
        HStack(spacing: Space.small) {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(item.title).font(.body.weight(.semibold)).lineLimit(1)
                if !item.detail.isEmpty {
                    Text(item.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Group {
                switch item.kind {
                case .waiting:
                    Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(Color.accentColor)
                        .symbolEffect(.pulse, options: .repeating)
                case .working:
                    Image(systemName: "ellipsis").symbolEffect(.variableColor.iterative, options: .repeating)
                case .done:
                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                }
            }
            .frame(width: Control.icon)
        }
        .frame(maxWidth: .infinity)
    }

    private struct Row: ButtonStyle {
        let picked: Bool
        func makeBody(configuration: Configuration) -> some View {
            ChatBubble(.claude, filled: picked || configuration.isPressed) { configuration.label }
        }
    }

    /// Today's rows, for the mock.
    static let today: [ActivityItem] = [
        .init(kind: .waiting, title: "選 Kilo 的頭像", detail: "頭像 skill 與工具：4 張候選"),
        .init(kind: .waiting, title: "聽 XRP 影片第 6 章", detail: "XRP 影片版：0:04 那一句的發音"),
        .init(kind: .working, title: "頭像 skill 與工具", detail: "PR #179 等 CI，同時生 4 張候選"),
        .init(kind: .working, title: "iPhone 顯示工作分頁", detail: "頭像 PR #194 等 CI"),
        .init(kind: .working, title: "anvil 加入 Carrel", detail: "#1668 等 CI，過了就合併"),
        .init(kind: .done, title: "新分頁按鈕對齊輸入列", detail: "app #193", link: "https://dev.zyx.tw/kilo-newtab-line-1210"),
        .init(kind: .done, title: "Mac 的 kilo 區塊畫成卡片", detail: "app #191"),
        .init(kind: .done, title: "頁面區塊跟內容等寬", detail: "dev #19、ui #28"),
        .init(kind: .done, title: "側欄圖示 4 選 1", detail: "dev.zyx.tw", link: "https://dev.zyx.tw/kilo-sidebar-icon-1210"),
    ]
}
