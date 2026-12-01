// Draws the wordmark layer of AppIcon.icon: swift make-icon.swift trip AppIcon.icon/Assets/trip.png 358 bold 614
// (the size and weight of roll's icon, centered on the word's ink).
import AppKit
// args: text out size weight baselineFromTop
let a = CommandLine.arguments
let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let weight: NSFont.Weight = a[4] == "heavy" ? .heavy : a[4] == "semibold" ? .semibold : .bold
let font = NSFont.systemFont(ofSize: CGFloat(Double(a[3])!), weight: weight)
let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
let text = a[1] as NSString
let w = text.size(withAttributes: attrs).width
// draw(at:) puts the line's bottom (baseline minus descender) at y.
let baseline = CGFloat(size) - CGFloat(Double(a[5])!)
text.draw(at: NSPoint(x: (CGFloat(size) - w) / 2, y: baseline + font.descender), withAttributes: attrs)
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
