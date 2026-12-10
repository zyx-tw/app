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
/// | `bubble`      | the screen      | 600 (about 36 CJK characters a line), cards too |
/// | `farSide`     | `Space.wide`    | `Space.wide`     |
/// | `stepsHeight` | 240             | 240              |
/// | `sidebar`     | the screen      | 200 to 320, 240 at first (Mac's system sidebar) |
/// | `sidebarAvatar` | 28            | 20               |
/// | `stateIconMoves` | yes          | no (idle CPU)    |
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

    /// The widest a bubble or a card grows: a readable line, never a share of the window. Long lines are the reader's
    /// main cost. The conversation itself keeps the window's width: each bubble hugs its own side.
    public static var bubble: CGFloat { wide ? 600 : .infinity }

    /// The room a bubble leaves on the far side of the conversation.
    public static var farSide: CGFloat { Space.wide }

    /// The tabs' sidebar on the Mac: the system's split view column, as narrow, wide and wide at first as this.
    public static var sidebar: (min: CGFloat, ideal: CGFloat, max: CGFloat) { (200, 240, 320) }

    /// Kilo's face on its sidebar row: the phone's row is a bubble, the Mac's a system list row.
    public static var sidebarAvatar: CGFloat { wide ? 20 : 28 }

    /// Whether a tab's state icon moves. On the Mac a repeating symbol effect in the always-open sidebar kept the app
    /// at 10 to 15% CPU while idle (12-10, measured); it stays still there, its symbol and color telling the state.
    public static var stateIconMoves: Bool { !wide }

    /// The tallest an opened step's output grows before it scrolls.
    public static var stepsHeight: CGFloat { 240 }
}
