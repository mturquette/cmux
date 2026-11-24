import AppKit
import CmuxFoundation
import CmuxRemoteSession
import CmuxTerminalCore
import Foundation
import GhosttyKit
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// App-side behavior of `window-colorspace = display-p3`, against the real
/// libghostty the app links: runtime colors, the workspace change check, and
/// the colors reported to tmux.
@MainActor
@Suite struct GhosttyDisplayP3AppColorTests {
    // MARK: - Runtime colors (R5)

    @Test func runtimeColorFollowsALiveDisplayP3Config() throws {
        let color = try Self.withConfig("window-colorspace = display-p3\n") { config in
            GhosttyApp.ghosttyRuntimeColor(red: 0x00, green: 0x2B, blue: 0x36, config: config)
        }
        #expect(color.isDisplayP3)
        #expect(color.componentHexString() == "#002B36")
    }

    @Test func runtimeColorStaysSRGBWithoutTheSetting() throws {
        let color = try Self.withConfig("background = #002b36\n") { config in
            GhosttyApp.ghosttyRuntimeColor(red: 0x00, green: 0x2B, blue: 0x36, config: config)
        }
        #expect(!color.isDisplayP3)
        #expect(color.hexString() == "#002B36")
    }

    /// cmux reads `window-colorspace` twice: its own parser for config colors,
    /// and libghostty for runtime colors. They must agree on every value (A2).
    @Test(arguments: [
        "display-p3", "srgb", "\"display-p3\"", "display-p3 # note", "Display-P3", "p3", "",
    ])
    func cmuxParserAndLibghosttyAgree(value: String) throws {
        let line = "window-colorspace = \(value)\n"
        let fromGhostty = try Self.withConfig(line) { GhosttyWindowColorspace(ghosttyConfig: $0) }
        var config = GhosttyConfig()
        config.parse(line)
        #expect(config.windowColorspace == fromGhostty, "value \(value)")
    }

    // MARK: - Workspace change check (R9)

    @Test func appearanceSignatureSeesP3ColorsThatClipToTheSameSRGBHex() {
        var first = GhosttyConfig()
        first.backgroundColor = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
        var second = first
        second.backgroundColor = NSColor(displayP3Red: 1, green: 5 / 255.0, blue: 5 / 255.0, alpha: 1)
        #expect(
            WorkspaceContentView.ghosttyAppearanceSignature(first, usesHostLayerBackground: true)
                != WorkspaceContentView.ghosttyAppearanceSignature(second, usesHostLayerBackground: true)
        )
    }

    /// The titlebar and window-background refresh must run for a reload
    /// between two P3 colors that clip to the same sRGB hex, and must stay
    /// quiet when nothing changed.
    @Test func backdropCheckSeesP3ColorsThatClipToTheSameSRGBHex() {
        var first = GhosttyConfig()
        first.backgroundColor = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
        var second = first
        second.backgroundColor = NSColor(displayP3Red: 1, green: 5 / 255.0, blue: 5 / 255.0, alpha: 1)
        #expect(WorkspaceContentView.terminalBackdropChanged(from: first, to: second))
        #expect(!WorkspaceContentView.terminalBackdropChanged(from: first, to: first))

        var srgb = first
        srgb.backgroundColor = NSColor(srgbRed: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 1)
        var p3 = first
        p3.backgroundColor = NSColor(displayP3Red: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 1)
        #expect(WorkspaceContentView.terminalBackdropChanged(from: srgb, to: p3))
    }

    // MARK: - Colors reported to tmux (R7)

    @Test func tmuxFallbackReportsTheConfiguredHex() throws {
        let colors = try #require(RemoteTmuxWindowMirror.fallbackPaneColors(
            foreground: NSColor(displayP3Red: 0x86 / 255.0, green: 0x93 / 255.0, blue: 0x96 / 255.0, alpha: 1),
            background: NSColor(displayP3Red: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 1)
        ))
        #expect(colors.background == "#002b36")
        #expect(colors.foreground == "#869396")
    }

    // MARK: - Helpers

    private static func withConfig<T>(_ contents: String, _ body: (ghostty_config_t) -> T) throws -> T {
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        contents.withCString { text in
            "/__cmux_test__/window-colorspace.conf".withCString { path in
                ghostty_config_load_string(config, text, UInt(contents.utf8.count), path)
            }
        }
        ghostty_config_finalize(config)
        return body(config)
    }
}
