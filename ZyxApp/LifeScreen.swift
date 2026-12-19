import SwiftUI

/// The Life page (issue #356), opened by the button in the top-right corner: the last 7 days as a trail on a map, and
/// a few numbers of today and the week (`LifePage`, shared with the Mac). A prototype for now: made-up data in the
/// sample (`-remoteSampleLife map|journal` picks the layout), nothing yet from kilod.
struct LifeScreen: View {
    private let layout = LifeLayout(rawValue: UserDefaults.standard.string(forKey: "remoteSampleLife") ?? "") ?? .map

    var body: some View {
        Group {
            if RemoteAPI.sample {
                LifePage(life: .sample(), layout: layout)
            } else {
                ContentUnavailableView("還沒有資料", systemImage: "map")
            }
        }
        .navigationTitle("生活")
        .navigationBarTitleDisplayMode(.inline)
    }
}
