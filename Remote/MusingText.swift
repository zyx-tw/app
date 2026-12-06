import SwiftUI

/// The doing bubble's words: one from the group at a time, a new one after a while at the same thing, and dots
/// that come one by one after it.
struct MusingText: View {
    let musing: Musing
    var hurried = false
    @State private var shown = ""
    /// The words not yet shown in this round: each comes once before any comes again.
    @State private var left: [String] = []
    @Environment(\.accessibilityReduceMotion) private var still

    /// How long one set of words stays while Kilo is at the same thing.
    static let stay: Duration = .seconds(8)

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(shown)
                .id(shown)
                .transition(still ? .opacity : .asymmetric(insertion: .push(from: .bottom), removal: .push(from: .bottom)))
            if still {
                Text("...")
            } else {
                TimelineView(.periodic(from: .now, by: 0.4)) { moment in
                    let count = Int(moment.date.timeIntervalSince1970 / 0.4) % 4
                    // All three dots keep their room, so the bubble holds its width while they come.
                    Text(String(repeating: ".", count: count))
                        + Text(String(repeating: ".", count: 3 - count)).foregroundColor(.clear)
                }
            }
        }
        .foregroundStyle(.secondary)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown)
        .task(id: "\(musing.rawValue)\(hurried)") {
            next(fresh: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.stay)
                guard !Task.isCancelled else { return }
                next(fresh: false)
            }
        }
    }

    /// The words to show next: a new round when the group changes or this one ran out, never the same twice in a row.
    private func next(fresh: Bool) {
        let words = musing.words + (hurried && musing != .hurry ? Musing.hurry.words : [])
        if fresh || left.isEmpty {
            left = words.shuffled()
            if left.count > 1, left.first == shown { left.swapAt(0, left.count - 1) }
        }
        let word = left.removeFirst()
        if shown.isEmpty || still {
            shown = word
        } else {
            withAnimation(.snappy) { shown = word }
        }
    }
}
