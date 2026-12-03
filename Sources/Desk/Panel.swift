import SwiftUI
import ZyxKit

/// A mod's panel drawn from Ink's Box and Text, on a grid of monospaced cells.
struct Panel: View {
    let node: InkNode

    static var cell: CGSize { Mono.cell }
    static var font: Font { Mono.body }

    /// A label pinned over a border, in points from the top left of the view it is pinned to.
    struct Gap {
        var left: CGFloat
        var right: CGFloat?
        var top: CGFloat
        var width: CGFloat
    }

    var body: some View {
        draw(node)
    }

    private func draw(_ node: InkNode, gaps: [Gap] = []) -> AnyView {
        switch node {
        case .text(let s):
            return AnyView(Text(s).font(Self.font).fixedSize().frame(height: Self.cell.height))
        case .element(let type, let props, let children):
            if type == "Text" {
                return AnyView(Text(Self.attributed(node, inherited: AttributeContainer())).font(Self.font).lineLimit(1)
                    .fixedSize().frame(height: Self.cell.height))
            }
            return box(props, children, gaps)
        }
    }

    private func box(_ props: [String: JSON], _ children: [InkNode], _ inherited: [Gap]) -> AnyView {
        let flowing = children.filter { !Self.absolute($0) }
        let pinned = children.filter(Self.absolute)
        let row = props["flexDirection"]?.string == "row"
        let bordered = props["borderStyle"] != nil
        let gaps = inherited + pinned.compactMap(Self.gap)
        let padX = CGFloat(props["paddingX"]?.number ?? props["padding"]?.number ?? 0) * Self.cell.width
        let padY = CGFloat(props["paddingY"]?.number ?? props["padding"]?.number ?? 0) * Self.cell.height
        // Without a border of its own, a box hands its labels to the child that starts where it starts:
        // a label pinned to a box usually sits on the border of the box inside it.
        let handed = bordered ? [] : gaps.map { Gap(left: $0.left - padX, right: $0.right.map { $0 - padX }, top: $0.top - padY, width: $0.width) }
        func child(_ i: Int) -> AnyView { draw(flowing[i], gaps: i == 0 ? handed : []) }
        let items = ForEach(flowing.indices, id: \.self) { i in
            child(i).layoutValue(key: Grow.self, value: Self.flex(flowing[i], "flexGrow", 0))
                .layoutValue(key: Shrink.self, value: Self.flex(flowing[i], "flexShrink", 1))
        }
        var view = AnyView(Group {
            if row && props["flexWrap"]?.string == "wrap" {
                Wrap { items }
            } else if row {
                Row { items }
            } else {
                Column { items }
            }
        })
        view = AnyView(view.padding(.horizontal, padX).padding(.vertical, padY))
        if bordered {
            // A border takes a whole cell on each side, and its line runs through the middle of that cell.
            // Labels pinned on the line cut a gap in it instead of covering it.
            let color = Self.color(props["borderColor"]?.string) ?? .secondary
            view = AnyView(view
                .padding(.horizontal, Self.cell.width)
                .padding(.vertical, Self.cell.height)
                .overlay(Canvas { context, size in
                    let line = CGRect(origin: .zero, size: size).insetBy(dx: Self.cell.width / 2 + 0.5, dy: Self.cell.height / 2 + 0.5)
                    context.stroke(RoundedRectangle(cornerRadius: 6).path(in: line), with: .color(color), lineWidth: 1)
                    context.blendMode = .clear
                    for gap in gaps {
                        let x = gap.right.map { size.width - $0 - gap.width } ?? gap.left
                        context.fill(Path(CGRect(x: x, y: gap.top, width: gap.width, height: Self.cell.height)), with: .color(.black))
                    }
                }))
        }
        // A box takes the width its parent's layout gives it: Ink decides who grows, not the box.
        view = AnyView(view.frame(maxWidth: .infinity, alignment: .leading))
        for child in pinned {
            guard case .element(_, let p, _) = child else { continue }
            let y = CGFloat(p["top"]?.number ?? 0) * Self.cell.height
            let label = draw(child).fixedSize()
            if let right = p["right"]?.number {
                view = AnyView(view.overlay(alignment: .topTrailing) {
                    label.offset(x: -CGFloat(right) * Self.cell.width, y: y)
                })
            } else {
                view = AnyView(view.overlay(alignment: .topLeading) {
                    label.offset(x: CGFloat(p["left"]?.number ?? 0) * Self.cell.width, y: y)
                })
            }
        }
        return view
    }

    /// Where a pinned label sits on its box's border, in points: one cell per character.
    private static func gap(_ node: InkNode) -> Gap? {
        guard case .element(_, let p, _) = node else { return nil }
        let pad = CGFloat(p["paddingX"]?.number ?? 0) * 2
        return Gap(left: CGFloat(p["left"]?.number ?? 0) * cell.width,
                right: p["right"]?.number.map { CGFloat($0) * cell.width },
                top: CGFloat(p["top"]?.number ?? 0) * cell.height,
                width: (CGFloat(node.plain.count) + pad) * cell.width)
    }

    private static func flex(_ node: InkNode, _ key: String, _ fallback: Double) -> CGFloat {
        if case .element(_, let p, _) = node { return CGFloat(p[key]?.number ?? fallback) }
        return CGFloat(fallback)
    }

    private static func absolute(_ node: InkNode) -> Bool {
        if case .element(_, let p, _) = node { return p["position"]?.string == "absolute" }
        return false
    }

    /// Nested Text nodes as one run of styled text, each part keeping its color and weight.
    static func attributed(_ node: InkNode, inherited: AttributeContainer) -> AttributedString {
        switch node {
        case .text(let s):
            return AttributedString(s, attributes: inherited)
        case .element(_, let props, let children):
            var attributes = inherited
            if let c = color(props["color"]?.string) { attributes.foregroundColor = c }
            if props["bold"]?.bool == true { attributes.font = Mono.font(Mono.size, weight: .bold) }
            if props["dimColor"]?.bool == true { attributes.foregroundColor = .secondary }
            return children.reduce(into: AttributedString()) { $0 += attributed($1, inherited: attributes) }
        }
    }

    /// A hex color, or one of Claude Code's theme keys.
    static func color(_ name: String?) -> Color? {
        guard let name else { return nil }
        switch name {
        case "warning": return .orange
        case "error": return .red
        case "success": return .green
        default: break
        }
        guard name.hasPrefix("#"), name.count == 7, let v = UInt32(name.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double(v >> 16 & 0xFF) / 255, green: Double(v >> 8 & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// A child's `flexGrow`: its share of the spare width in a row.
struct Grow: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

/// A child's `flexShrink`: how much of a row's overflow it gives back. Ink's default is 1.
struct Shrink: LayoutValueKey {
    static let defaultValue: CGFloat = 1
}

/// Ink's row: each child keeps its own width, and the spare width goes to the children that grow.
struct Row: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let natural = sizes.reduce(0) { $0 + $1.width }
        let grows = subviews.contains { $0[Grow.self] > 0 }
        let shrinks = subviews.contains { $0[Shrink.self] > 0 }
        var width = grows ? max(natural, proposal.width ?? natural) : natural
        if shrinks, let limit = proposal.width { width = min(width, limit) }
        return CGSize(width: width, height: rowHeight(Array(subviews.indices), width: width, subviews: subviews))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        place(Array(subviews.indices), in: bounds, subviews: subviews)
    }
}

/// How tall one line of a row is once its children have their final widths.
private func rowHeight(_ line: [Int], width: CGFloat, subviews: LayoutSubviews) -> CGFloat {
    widths(line, width, subviews).enumerated().map { subviews[line[$0.offset]].sizeThatFits(ProposedViewSize(width: $0.element, height: nil)).height }.max() ?? 0
}

/// The widths of one line of a row: natural widths, plus a share of the spare width by `flexGrow`,
/// less a share of the overflow by `flexShrink` times width.
private func widths(_ line: [Int], _ width: CGFloat, _ subviews: LayoutSubviews) -> [CGFloat] {
    let sizes = line.map { subviews[$0].sizeThatFits(.unspecified).width }
    let free = width - sizes.reduce(0, +)
    let grow = line.reduce(CGFloat(0)) { $0 + subviews[$1][Grow.self] }
    let shrink = zip(line, sizes).reduce(CGFloat(0)) { $0 + subviews[$1.0][Shrink.self] * $1.1 }
    return zip(line, sizes).map { i, w in
        if free > 0, grow > 0 { return w + free * subviews[i][Grow.self] / grow }
        if free < 0, shrink > 0 { return max(0, w + free * subviews[i][Shrink.self] * w / shrink) }
        return w
    }
}

/// Places one line of a row at the widths above, all as tall as the line.
private func place(_ line: [Int], in bounds: CGRect, subviews: LayoutSubviews) {
    var x = bounds.minX
    for (i, width) in zip(line, widths(line, bounds.width, subviews)) {
        subviews[i].place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
        x += width
    }
}

/// Ink's column: every child is as wide as the column.
struct Column: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let height = subviews.reduce(0) { $0 + $1.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for view in subviews {
            let height = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

/// Ink's `flexWrap: wrap` row: children move to the next line when the row is full,
/// and each line's spare width goes to the children that grow, so every line fills the row.
struct Wrap: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = self.lines(proposal.width, subviews)
        let width = proposal.width ?? lines.map { $0.reduce(0) { $0 + subviews[$1].sizeThatFits(.unspecified).width } }.max() ?? 0
        return CGSize(width: width, height: lines.reduce(0) { $0 + height($1, subviews) })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(bounds.width, subviews) {
            let h = height(line, subviews)
            place(line, in: CGRect(x: bounds.minX, y: y, width: bounds.width, height: h), subviews: subviews)
            y += h
        }
    }

    private func height(_ line: [Int], _ subviews: Subviews) -> CGFloat {
        line.map { subviews[$0].sizeThatFits(.unspecified).height }.max() ?? 0
    }

    private func lines(_ width: CGFloat?, _ subviews: Subviews) -> [[Int]] {
        var lines: [[Int]] = [[]]
        var used: CGFloat = 0
        for i in subviews.indices {
            let w = subviews[i].sizeThatFits(.unspecified).width
            if let width, used + w > width, !lines[lines.count - 1].isEmpty {
                lines.append([])
                used = 0
            }
            lines[lines.count - 1].append(i)
            used += w
        }
        return lines
    }
}
