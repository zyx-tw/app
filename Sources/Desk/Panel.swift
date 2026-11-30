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
        var view = AnyView(Group {
            if row {
                HStack(alignment: .top, spacing: 0) { ForEach(flowing.indices, id: \.self) { child($0) } }
            } else {
                VStack(alignment: .leading, spacing: 0) { ForEach(flowing.indices, id: \.self) { child($0) } }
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
        if (props["flexGrow"]?.number ?? 0) > 0 {
            view = AnyView(view.frame(maxWidth: .infinity, alignment: .leading))
        }
        for child in pinned {
            guard case .element(_, let p, _) = child else { continue }
            let y = CGFloat(p["top"]?.number ?? 0) * Self.cell.height
            let label = draw(child)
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
