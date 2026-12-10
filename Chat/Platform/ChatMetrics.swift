import SwiftUI
import ZyxUI
#if canImport(UIKit)
import UIKit
#endif

/// Every size the shared chat views take that differs by platform, in one place: the iPhone, the iPad and the Mac.
/// The shared views read these and hold no numbers of their own (alint `chat-per-platform-metrics`), so a size tuned
/// for the iPhone never lands on the Mac. The iPad follows the Mac.
///
/// | Value         | iPhone          | iPad, Mac        |
/// | ------------- | --------------- | ---------------- |
/// | `end`         | `Space.section` | `Space.medium`   |
/// | `bubble`      | the column      | 600 (about 36 CJK characters a line) |
/// | `column`      | the screen      | 760, centered    |
/// | `farSide`     | `Space.wide`    | `Space.wide`     |
/// | `stepsHeight` | 240             | 240              |
@MainActor
public enum ChatMetrics {
    public enum Platform { case phone, pad, mac }

    public static var platform: Platform {
        #if os(macOS)
        .mac
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
        #endif
    }

    private static var wide: Bool { platform != .phone }

    /// The room under the newest message, above the composer. The iPhone's floating composer needs a speaker's gap;
    /// the Mac's bar already ends the conversation, so a group's gap is enough.
    public static var end: CGFloat { wide ? Space.medium : Space.section }

    /// The widest a bubble grows: a readable line, never a share of the window. Long lines are the reader's main cost.
    public static var bubble: CGFloat { wide ? 600 : .infinity }

    /// The widest the conversation and its composer grow, centered in the window, so both speakers stay close.
    public static var column: CGFloat { wide ? 760 : .infinity }

    /// The room a bubble leaves on the far side of the conversation.
    public static var farSide: CGFloat { Space.wide }

    /// The tallest an opened step's output grows before it scrolls.
    public static var stepsHeight: CGFloat { 240 }
}

extension View {
    /// The conversation's column: as wide as `ChatMetrics.column` at most, centered in what is offered. On the
    /// iPhone it leaves the view as it is.
    @ViewBuilder public func chatColumn() -> some View {
        if ChatMetrics.column.isFinite {
            frame(maxWidth: ChatMetrics.column).frame(maxWidth: .infinity)
        } else {
            self
        }
    }
}
