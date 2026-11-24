internal import AppKit
import Testing
@testable import CmuxTerminalCore

@Suite("Terminal chrome configuration identity")
struct TerminalChromeConfigurationIdentityTests {
    @Test
    func tracksEveryPersistentChromeInput() {
        let baselineConfiguration = GhosttyConfig()
        let baseline = identity(for: baselineConfiguration)
        #expect(identity(for: baselineConfiguration) == baseline)

        var tabBarFont = baselineConfiguration
        tabBarFont.surfaceTabBarFontSize += 1
        #expect(identity(for: tabBarFont) != baseline)

        var unfocusedOpacity = baselineConfiguration
        unfocusedOpacity.unfocusedSplitOpacity = 0.42
        #expect(identity(for: unfocusedOpacity) != baseline)

        var unfocusedFill = baselineConfiguration
        unfocusedFill.unfocusedSplitFill = .systemPink
        #expect(identity(for: unfocusedFill) != baseline)

        var divider = baselineConfiguration
        divider.splitDividerColor = .systemOrange
        #expect(identity(for: divider) != baseline)

        #expect(
            identity(
                for: baselineConfiguration,
                usesHostLayerBackground: true
            ) != baseline
        )
    }

    /// Display P3 `#ff0000` and `#ff0505` both clip to sRGB `#FF0000`, so a
    /// reload between them must still count as a chrome change.
    @Test
    func displayP3ColorsThatClipToTheSameSRGBHexDiffer() {
        var first = GhosttyConfig()
        first.backgroundColor = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
        var second = first
        second.backgroundColor = NSColor(displayP3Red: 1, green: 5 / 255.0, blue: 5 / 255.0, alpha: 1)
        #expect(identity(for: first) != identity(for: second))

        var firstDivider = GhosttyConfig()
        firstDivider.splitDividerColor = first.backgroundColor
        var secondDivider = firstDivider
        secondDivider.splitDividerColor = second.backgroundColor
        #expect(identity(for: firstDivider) != identity(for: secondDivider))
    }

    private func identity(
        for configuration: GhosttyConfig,
        usesHostLayerBackground: Bool = false
    ) -> TerminalChromeConfigurationIdentity {
        TerminalChromeConfigurationIdentity(
            configuration: configuration,
            usesHostLayerBackground: usesHostLayerBackground
        )
    }
}
