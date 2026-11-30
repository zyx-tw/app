import SwiftUI
import ZyxKit

/// A mod's panel drawn from Ink's Box and Text, on a grid of monospaced cells.
struct Panel: View {
    let node: InkNode

    static let cell = CGSize(width: 7.2, height: 16)
    static let font = Font.system(size: 12, design: .monospaced)

    var body: some View {
        draw(node)
    }

    private func draw(_ node: InkNode) -> AnyView {
        switch node {
        case .text(let s):
            return AnyView(Text(s).font(Self.font).fixedSize(horizontal: true, vertical: false))
        case .element(let type, let props, let children):
            if type == "Text" {
                return AnyView(Text(Self.attributed(node, inherited: AttributeContainer())).font(Self.font).lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false))
            }
            return box(props, children)
        }
    }

    private func box(_ props: [String: JSON], _ children: [InkNode]) -> AnyView {
        let flowing = children.filter { !Self.absolute($0) }
        let pinned = children.filter(Self.absolute)
        let row = props["flexDirection"]?.string == "row"
        var view = AnyView(Group {
            if row {
                HStack(alignment: .top, spacing: 0) { ForEach(flowing.indices, id: \.self) { draw(flowing[$0]) } }
            } else {
                VStack(alignment: .leading, spacing: 0) { ForEach(flowing.indices, id: \.self) { draw(flowing[$0]) } }
            }
        })
        let padX = CGFloat(props["paddingX"]?.number ?? props["padding"]?.number ?? 0) * Self.cell.width
        let padY = CGFloat(props["paddingY"]?.number ?? props["padding"]?.number ?? 0) * Self.cell.height
        view = AnyView(view.padding(.horizontal, padX).padding(.vertical, padY))
        if props["borderStyle"] != nil {
            // A border takes a whole cell on each side, and its line runs through the middle of that cell.
            let color = Self.color(props["borderColor"]?.string) ?? .secondary
            view = AnyView(view
                .padding(.horizontal, Self.cell.width)
                .padding(.vertical, Self.cell.height)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color, lineWidth: 1)
                    .padding(.horizontal, Self.cell.width / 2)
                    .padding(.vertical, Self.cell.height / 2)))
        }
        if (props["flexGrow"]?.number ?? 0) > 0 {
            view = AnyView(view.frame(maxWidth: .infinity, alignment: .leading))
        }
        for child in pinned {
            guard case .element(_, let p, _) = child else { continue }
            let y = CGFloat(p["top"]?.number ?? 0) * Self.cell.height
            let label = draw(child).background(Color(nsColor: .windowBackgroundColor))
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
            if props["bold"]?.bool == true { attributes.font = font.bold() }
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
