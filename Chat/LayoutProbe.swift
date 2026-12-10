import SwiftUI

/// Where views landed, for the layout tests (`LayoutTests`): a view marked `layoutProbe("name")` records its frame in
/// the window while `LayoutProbe.on` is set, and does nothing otherwise. The tests check what the owner keeps finding
/// wrong by eye: an accessory off its row's middle, text that starts at another x, corners that do not nest.
@MainActor
public enum LayoutProbe {
    public static var on = false
    /// Each name's frames, one per view that carries it.
    public static var frames: [String: [UUID: CGRect]] = [:]
    /// Grows at each `reset()`: a view drawn before it (in a window a test closed) records nothing after it.
    public static private(set) var generation = 0

    /// Forgets every frame, and every view drawn so far.
    public static func reset() {
        frames = [:]
        generation += 1
    }

    /// The frames recorded under `name`, top to bottom.
    public static func all(_ name: String) -> [CGRect] {
        (frames[name] ?? [:]).values.sorted { $0.minY < $1.minY }
    }

    /// The frames of every name that starts with `prefix`.
    public static func all(prefix: String) -> [String: CGRect] {
        var found: [String: CGRect] = [:]
        for (name, list) in frames where name.hasPrefix(prefix) {
            for (id, rect) in list { found["\(name)#\(id)"] = rect }
        }
        return found
    }
}

struct LayoutProbeMark: ViewModifier {
    let name: String
    @State private var id = UUID()
    @State private var generation = LayoutProbe.generation

    func body(content: Content) -> some View {
        if LayoutProbe.on {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                guard generation == LayoutProbe.generation else { return }
                LayoutProbe.frames[name, default: [:]][id] = rect
            }
            // A row a lazy stack let go is no longer there: its last frame would read as a live one.
            .onDisappear { LayoutProbe.frames[name]?[id] = nil }
        } else {
            content
        }
    }
}

extension View {
    /// Records this view's frame under `name` for the layout tests.
    public func layoutProbe(_ name: String) -> some View { modifier(LayoutProbeMark(name: name)) }

    /// Records where this text's first baseline is: a frame with no height whose bottom sits on it.
    public func baselineProbe(_ name: String) -> some View {
        background(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
            Color.clear.frame(width: .zero, height: .zero).layoutProbe(name)
        }
    }
}
