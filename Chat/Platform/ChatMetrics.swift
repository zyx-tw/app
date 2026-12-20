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
/// | `send`        | 44              | 32 (glass button) |
/// | `composerInset` | 8             | 6                |
/// | `composerEmpty` | 60            | 44               |
/// | `topFade`     | the system's    | 72               |
/// | `stateIconMoves` | yes          | no (idle CPU)    |
/// | `blockGap`    | line spacing + 0.7 of a line | the same |
/// | `itemGap`     | `Space.small`   | `Space.small`    |
/// | `lifeRing`    | 64              | 44               |
/// | `lifeMap`     | the screen      | 240              |
/// | `lifePin`     | 22              | 16               |
/// | `lifeLine`    | 4               | 2.5              |
/// | `quoteRule`   | 2               | 2                |
/// | `quoteTap`    | 44 (a finger)   | iPad 44, Mac none (a pointer) |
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

    /// The tabs' column on the Mac, floating over the conversation's right (its `ideal` width), and how far its glass
    /// fades out to the left of it.
    public static var sidebar: (min: CGFloat, ideal: CGFloat, max: CGFloat) { (200, 240, 320) }
    public static var tabsFade: CGFloat { wide ? 64 : 0 }
    /// How far the column's glass fades out at its foot, above the composer.
    public static var tabsFoot: CGFloat { wide ? 24 : 0 }

    /// Kilo's face on its sidebar row: the phone's row is a bubble, the Mac's a system list row.
    public static var sidebarAvatar: CGFloat { wide ? 20 : 28 }

    /// Whether a tab's state icon moves. On the Mac a repeating symbol effect in the always-open sidebar kept the app
    /// at 10 to 15% CPU while idle (12-10, measured); it stays still there, its symbol and color telling the state.
    /// How big the composer's round buttons (send, add) are: on the phone 44 points, the corner button's size and
    /// enough for a finger; on the Mac 32, the system's glass button around a `Control.icon` symbol. The system draws
    /// 7 points of glass around the label, so the phone's label is 30 (`sendLabel`).
    public static func send(_ platform: Platform) -> CGFloat { platform == .phone ? 44 : 32 }
    public static func sendLabel(_ platform: Platform) -> CGFloat { send(platform) - 2 * 7 }
    public static var sendLabel: CGFloat { sendLabel(platform) }
    public static var send: CGFloat { send(platform) }

    /// The room between the composer's edge and its round buttons, the same on top, at the side and below, so a
    /// button sits concentric in the one-line bar: the button's radius and this make the bar's.
    public static func composerInset(_ platform: Platform) -> CGFloat { platform == .phone ? Space.small : 6 }
    public static var composerInset: CGFloat { composerInset(platform) }

    /// A reply's quote above the bubble (`QuoteLine`): the rule on its leading edge, as the portal's `border-l-2`,
    /// and the least height a tap on it takes, a finger's on the iPhone and the iPad.
    public static var quoteRule: CGFloat { 2 }
    public static var quoteTap: CGFloat { platform == .mac ? 0 : 44 }

    /// The one-line composer's height: a button and its inset above and below. The words' row is as tall as a button.
    public static func composerEmpty(_ platform: Platform) -> CGFloat { send(platform) + 2 * composerInset(platform) }
    public static var composerEmpty: CGFloat { composerEmpty(platform) }

    /// The composer's corner, concentric with its round buttons: a button's radius and the room around it (12-10, the
    /// owner saw the bar's corner run past the send button's).
    public static func composerCorner(_ platform: Platform) -> CGFloat { concentric(send(platform) / 2, inset: composerInset(platform)) }
    public static var composerCorner: CGFloat { composerCorner(platform) }

    /// The corner of a shape around another at `inset`, so the two share a centre: the inner corner and the room.
    nonisolated public static func concentric(_ inner: CGFloat, inset: CGFloat) -> CGFloat { inner + inset }

    /// Kilo's reaction on a bubble's corner: the square it is drawn in, and how much of it sits outside the bubble,
    /// across and up, so it covers a little of the corner.
    public static var reaction: CGFloat { Space.section }
    public static var reactionOut: CGFloat { 0.4 }

    /// How far down from the window's top edge the Mac's conversation fades under its buttons (`TopFade`); the
    /// phone takes the system's soft edge.
    public static var topFade: CGFloat { wide ? 72 : 0 }

    /// Whether a tab's state icon moves. On the Mac a repeating symbol effect in the always-open sidebar kept the app
    /// at 10 to 15% CPU while idle (12-10, measured); it stays still there, its symbol and color telling the state.
    public static var stateIconMoves: Bool { !wide }


    /// The most a step's line says, in CJK characters (a Latin letter counts half): one short line.
    public static var stepLine: Int { 30 }

    /// The tallest an opened step's output grows before it scrolls.
    public static var stepsHeight: CGFloat { 240 }

    /// The room between 2 blocks of one message (paragraphs, a list, a table, code, a quote), for words of `size`
    /// points set `lineSpacing` apart: the room between 2 lines and about 0.7 of a line more, so each paragraph reads
    /// as one (12-19, the owner saw 5 paragraphs read as one block). The same rule on the iPhone and the Mac, in
    /// Kilo's bubbles and the person's.
    public static func blockGap(size: CGFloat, lineSpacing: CGFloat) -> CGFloat {
        lineSpacing + (size * lineHeight * paragraphLines).rounded()
    }
    /// How many lines the room adds, and a line's height for each point of the words' size (the system's and the
    /// Mac's monospaced faces both set about 1.25). 0.7 of the size alone added only about half a line (12-19, measured
    /// on both screenshots).
    public static var paragraphLines: CGFloat { 0.7 }
    public static var lineHeight: CGFloat { 1.25 }

    /// The room between 2 items of one list: one list reads as one block.
    public static var itemGap: CGFloat { Space.small }

    /// The Life page's rings of today: the phone's card at the foot of a full-screen map, the Mac's column.
    public static var lifeRing: CGFloat { wide ? 44 : 64 }
    /// The Life page's map on the Mac, in the tabs' column; the phone's fills the screen.
    public static var lifeMap: CGFloat { 240 }
    /// A known place's emoji on the Life page's map, a little smaller than trip.zyx.tw's resting pin (28).
    public static var lifePin: CGFloat { wide ? 16 : 22 }
    /// The trail's one line width; its age shows in its opacity alone.
    public static var lifeLine: CGFloat { wide ? 2.5 : 4 }
}
