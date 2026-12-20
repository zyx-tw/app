import SwiftUI

/// The Life page (issue #401), layout A: the last 7 days as a trail on a map over the whole screen, and today's
/// rings and the rest of today on a glass card at its foot (`LifeMap`, `LifeRings`, `LifeStats`, shared with the
/// Mac). The data is kilo's (`GET /life`, made by `kilo-life`), read at each opening and each coming back to it;
/// nothing of it is kept on the phone but what the page shows.
struct LifeScreen: View {
    let api: RemoteAPI
    @State private var life: LifeSummary?
    @State private var failed = false

    var body: some View {
        Group {
            if let life {
                LifeMap(life: life)
                    .ignoresSafeArea()
                    .overlay(alignment: .bottom) {
                        VStack(spacing: Space.medium) {
                            LifeRings(today: life.today)
                            LifeStats(today: life.today)
                        }
                        .padding(Space.large)
                        .frame(maxWidth: .infinity)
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
        .navigationTitle("生活")
        .navigationBarTitleDisplayMode(.inline)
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
