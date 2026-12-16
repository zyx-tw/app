import SwiftUI
import ZyxUI

/// Under a message that did not go: what happened, a retry, and a way to drop it. One view for the Mac and the iPhone,
/// in each app's own words.
public struct NotSentRow: View {
    public struct Words: Sendable {
        let state: String, retry: String, drop: String
        public static let phone = Words(state: "沒送出", retry: "重送", drop: "刪除")
        public static let mac = Words(state: "Not sent", retry: "Retry", drop: "Delete")
    }

    private let words: Words
    private let retry: () -> Void
    private let drop: () -> Void

    public init(_ words: Words, retry: @escaping () -> Void, drop: @escaping () -> Void) {
        self.words = words
        self.retry = retry
        self.drop = drop
    }

    public var body: some View {
        HStack(spacing: Space.small) {
            Text(words.state).font(.footnote).foregroundStyle(.red)
            Button(words.retry, action: retry).font(.footnote).buttonStyle(.glass).tint(.primary)
            Button(words.drop, role: .destructive, action: drop).font(.footnote).buttonStyle(.glass).tint(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
