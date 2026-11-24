import AppKit
import Testing

@testable import CmuxFoundation

/// Behavior tests for ``AppKit/NSColor/componentHexString()``: a Display P3
/// color reports the components a `window-colorspace = display-p3` config
/// named, and every other color reports exactly what `hexString()` does.
@Suite struct NSColorComponentHexStringTests {
    @Test func displayP3ColorReportsItsOwnComponents() {
        let background = NSColor(displayP3Red: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 1)
        #expect(background.componentHexString() == "#002B36")
    }

    /// Display P3 `#cb4239` is the owner's ANSI red, pre-converted from sRGB;
    /// its sRGB conversion is a different hex, which must not be reported.
    @Test func displayP3ColorIsNotConvertedToSRGB() {
        let red = NSColor(displayP3Red: 0xCB / 255.0, green: 0x42 / 255.0, blue: 0x39 / 255.0, alpha: 1)
        #expect(red.componentHexString() == "#CB4239")
        #expect(red.hexString() != "#CB4239", "hexString() stays the sRGB conversion")
    }

    @Test func otherColorsMatchHexString() {
        let colors = [
            NSColor(srgbRed: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 1),
            NSColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1),
            NSColor(hex: "#CB4239")!,
            NSColor.windowBackgroundColor,
        ]
        for color in colors {
            #expect(color.componentHexString() == color.hexString())
        }
    }

    @Test func isDisplayP3OnlyForDisplayP3ComponentColors() {
        #expect(NSColor(displayP3Red: 0, green: 0, blue: 0, alpha: 1).isDisplayP3)
        #expect(!NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1).isDisplayP3)
        #expect(!NSColor.windowBackgroundColor.isDisplayP3)
    }
}
