import AppKit
import Testing

@testable import CmuxFoundation

/// Behavior tests for ``AppKit/NSColor/colorIdentity(includeAlpha:)``, the
/// key cmux's appearance change checks compare.
@Suite struct NSColorColorIdentityTests {
    /// Display P3 `#ff0000` and `#ff0505` both clip to sRGB `#FF0000`.
    @Test func displayP3ColorsThatClipToTheSameSRGBHexDiffer() {
        let red = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
        let nearRed = NSColor(displayP3Red: 1, green: 5 / 255.0, blue: 5 / 255.0, alpha: 1)
        #expect(red.hexString() == nearRed.hexString())
        #expect(red.colorIdentity() != nearRed.colorIdentity())
        #expect(red.colorIdentity(includeAlpha: true) != nearRed.colorIdentity(includeAlpha: true))
    }

    @Test func displayP3AndSRGBWithTheSameComponentsDiffer() {
        let p3 = NSColor(displayP3Red: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 1)
        let srgb = NSColor(srgbRed: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 1)
        #expect(p3.colorIdentity() != srgb.colorIdentity())
    }

    @Test func otherColorsMatchHexString() {
        let colors = [
            NSColor(srgbRed: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 0.5),
            NSColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1),
            NSColor.windowBackgroundColor,
        ]
        for color in colors {
            #expect(color.colorIdentity() == color.hexString())
            #expect(color.colorIdentity(includeAlpha: true) == color.hexString(includeAlpha: true))
        }
    }
}
