import SwiftUI

/// The Life page (issues #356, #401), layout A: the last 7 days as a trail on a map over the whole screen, up under the
/// status bar, and today's numbers on a glass card at its foot (`LifeMap`, `LifeNumbers`, shared with the Mac). The
/// page has no title: the navigation bar holds the system's back button alone, at the chat's inset, and draws nothing
/// over the map. A title there makes iOS lay an opaque band behind the bar (measured 12-20 on CI's simulator and iOS
/// 27.2: with a title the band stays whatever the bar's background is set to; without one the map runs to the status
/// bar). The card is the map's bottom inset, so Apple Maps' logo and legal link sit above it and the first frame fits
/// the part the card leaves. A swipe from the chat to the left opens it; one to the right, from the left edge, goes
/// back. The data is kilo's (`GET /life`, made by `kilo-life`), read at each opening and each coming back to it;
/// nothing of it is kept on the phone but what the page shows.
struct LifeScreen: View {
    let api: RemoteAPI
    @State private var life: LifeSummary?
    @State private var failed = false

    var body: some View {
        Group {
            if let life {
                LifeMap(life: life)
                    .safeAreaInset(edge: .bottom) {
                        LifeNumbers(today: life.today)
                            .padding(Space.card)
                            .glassCard()
                            .padding(.horizontal, Space.edge)
                    }
            } else if failed {
                ContentUnavailableView {
                    Label("讀不到", systemImage: "map")
                } description: {
                    Text("kilo 沒有回應")
                } actions: {
                    Button("再試一次") { Task { await read() } }
                }
            } else {
                ProgressView()
            }
        }
        .task { await read() }
    }

    private func read() async {
        do {
            let read = try await api.life()
            withAnimation(.snappy) { life = read }
            failed = false
        } catch {
            failed = life == nil
        }
    }
}
