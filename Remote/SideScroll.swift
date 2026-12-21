import SwiftUI

/// The blocks of the conversation that scroll sideways right now (a table or code wider than its bubble), by where
/// they are on screen. A sideways drag that starts in one belongs to it alone: the screen's swipes (the Life page,
/// the sidebar) and a message's swipe to reply leave it be (issue #445). A block that fits is not listed, so a drag
/// on it swipes as on any words.
@MainActor
enum SideScroll {
    /// Each scrollable block's frame in the window's space (SwiftUI's `.global`, UIKit's window coordinates).
    private static var frames: [UUID: CGRect] = [:]

    /// Whether a touch that started at `point`, in the window's space, started in a block that scrolls sideways.
    static func holds(_ point: CGPoint) -> Bool { frames.values.contains { $0.contains(point) } }

    fileprivate static func set(_ id: UUID, _ frame: CGRect?) { frames[id] = frame }
}

/// Lists a horizontal scroll view in `SideScroll` while its content is wider than it shows.
private struct SideScrollBlock: ViewModifier {
    @State private var id = UUID()
    @State private var wide = false
    @State private var frame = CGRect.zero

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentSize.width > $0.containerSize.width + 1 } action: { _, now in
                wide = now
                SideScroll.set(id, wide ? frame : nil)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { now in
                frame = now
                SideScroll.set(id, wide ? frame : nil)
            }
            .onDisappear { SideScroll.set(id, nil) }
    }
}

extension View {
    /// On a horizontal `ScrollView`: a sideways drag that starts in it scrolls it and nothing else (`SideScroll`).
    func sideScroll() -> some View { modifier(SideScrollBlock()) }
}
