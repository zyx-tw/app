#if canImport(CoreGraphics)
import CoreGraphics
import Testing
@testable import ZyxKit

@Test func aClearCornerIsACharacterAndAnOpaqueOneAPhoto() throws {
    func still(alpha: UInt8) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: 4 * 4)
        for i in 0..<4 { pixels[i * 4] = 200; pixels[i * 4 + 3] = alpha }
        let context = CGContext(data: &pixels, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }
    #expect(AvatarManifest.clearCorner(still(alpha: 0)))
    #expect(!AvatarManifest.clearCorner(still(alpha: 255)))
}
#endif
