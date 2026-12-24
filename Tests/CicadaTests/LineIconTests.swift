import AppKit
import Testing
@testable import Cicada

@MainActor @Suite struct LineIconTests {
    @Test func iconsRenderAsTemplates() throws {
        for glyph in Glyph.allCases {
            let image = glyph.image
            #expect(image.isTemplate)
            #expect(image.size == NSSize(width: 24, height: 24))
            let bitmap = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let pixels = NSBitmapImageRep(cgImage: bitmap)
            #expect((0..<pixels.pixelsHigh).contains { y in
                (0..<pixels.pixelsWide).contains { x in
                    (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
                }
            }, "Empty icon \(glyph.rawValue)")
        }
    }
}
