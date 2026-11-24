import AppKit
import Testing

@testable import CmuxAppKitSupportUI

/// The chrome compositor blends the terminal background over the window base
/// for the sidebar, titlebar and window. A Display P3 terminal background
/// (`window-colorspace = display-p3`) can lie outside sRGB, as P3 `#002b36`
/// does, and must reach the screen without being clipped to sRGB.
@Suite struct WindowChromeColorResolverWideGamutTests {
    private let resolver = WindowChromeColorResolver()
    private let p3Background = NSColor(displayP3Red: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 1)
    private let base = NSColor(srgbRed: 0.93, green: 0.93, blue: 0.93, alpha: 1)

    @Test func opaqueDisplayP3BackgroundIsNotClipped() throws {
        let composited = resolver.compositedColor(p3Background, over: base)
        let expected = try #require(p3Background.usingColorSpace(.extendedSRGB))
        let actual = try #require(composited.usingColorSpace(.extendedSRGB))
        // P3 #002b36 has a negative red in sRGB; clipping it to 0 is the bug.
        #expect(expected.redComponent < -0.03)
        #expect(abs(actual.redComponent - expected.redComponent) < 0.5 / 255)
        #expect(abs(actual.greenComponent - expected.greenComponent) < 0.5 / 255)
        #expect(abs(actual.blueComponent - expected.blueComponent) < 0.5 / 255)
        #expect(actual.alphaComponent == 1)
    }

    @Test func translucentDisplayP3BackgroundBlendsWithoutClipping() throws {
        let composited = resolver.compositedColor(p3Background.withAlphaComponent(0.8), over: base)
        let foreground = try #require(p3Background.usingColorSpace(.extendedSRGB))
        let background = try #require(base.usingColorSpace(.extendedSRGB))
        let actual = try #require(composited.usingColorSpace(.extendedSRGB))
        let expectedRed = foreground.redComponent * 0.8 + background.redComponent * 0.2
        #expect(abs(actual.redComponent - expectedRed) < 0.5 / 255)
        #expect(actual.alphaComponent == 1)
    }

    /// sRGB themes, which is nearly every user, keep exactly today's result.
    @Test(arguments: [1.0, 0.8, 0.0])
    func srgbBackgroundIsUnchanged(opacity: Double) {
        let srgb = NSColor(srgbRed: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: CGFloat(opacity))
        let composited = resolver.compositedColor(srgb, over: base)
        let alpha = CGFloat(opacity)
        let expected = NSColor(
            srgbRed: 0 * alpha + 0.93 * (1 - alpha),
            green: 0x2B / 255.0 * alpha + 0.93 * (1 - alpha),
            blue: 0x36 / 255.0 * alpha + 0.93 * (1 - alpha),
            alpha: 1
        )
        #expect(composited == expected)
    }
}
