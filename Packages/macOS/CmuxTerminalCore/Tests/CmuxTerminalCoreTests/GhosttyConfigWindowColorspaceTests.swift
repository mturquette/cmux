import AppKit
import CmuxFoundation
import Foundation
import GhosttyKit
import Testing
@testable import CmuxTerminalCore

/// `window-colorspace = display-p3` makes Ghostty's renderer read every
/// configured color as Display P3. These tests check that the colors cmux
/// paints itself (window, split and sidebar chrome) carry the same components
/// in the same space, whatever order the config states them in.
@Suite struct GhosttyConfigWindowColorspaceTests {
    // MARK: - Config loading (R1, R3, R4, R6)

    @Test(arguments: [
        "window-colorspace = display-p3\nbackground = #002b36\n",
        "background = #002b36\nwindow-colorspace = display-p3\n",
    ])
    func backgroundIsDisplayP3WhateverTheLineOrder(contents: String) throws {
        let config = try load(contents)
        #expect(p3Bytes(config.backgroundColor) == [0x00, 0x2B, 0x36])
    }

    @Test func colorspaceInAnIncludedFileAppliesToTheMainFile() throws {
        let config = try load(
            "background = #002b36\nconfig-file = colorspace.conf\n",
            extraFiles: ["colorspace.conf": "window-colorspace = display-p3\n"]
        )
        #expect(p3Bytes(config.backgroundColor) == [0x00, 0x2B, 0x36])
    }

    @Test func colorspaceAppliesToThemeColors() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let theme = directory.appendingPathComponent("solarized-p3")
        try "background = #002b36\nforeground = #869396\n".write(to: theme, atomically: true, encoding: .utf8)
        let config = try load("theme = \(theme.path)\nwindow-colorspace = display-p3\n", in: directory)
        #expect(p3Bytes(config.backgroundColor) == [0x00, 0x2B, 0x36])
        #expect(p3Bytes(config.foregroundColor) == [0x86, 0x93, 0x96])
    }

    @Test func everyTerminalColorFollowsTheColorspace() throws {
        let config = try load(
            """
            window-colorspace = display-p3
            background = #002b36
            foreground = #869396
            cursor-color = #869396
            cursor-text = #173541
            selection-background = #173541
            selection-foreground = #96a1a1
            palette = 8=#0e2a35
            unfocused-split-fill = #0e2a35
            split-divider-color = #173541
            """
        )
        #expect(p3Bytes(config.foregroundColor) == [0x86, 0x93, 0x96])
        #expect(p3Bytes(config.cursorColor) == [0x86, 0x93, 0x96])
        #expect(p3Bytes(config.cursorTextColor) == [0x17, 0x35, 0x41])
        #expect(p3Bytes(config.selectionBackground) == [0x17, 0x35, 0x41])
        #expect(p3Bytes(config.selectionForeground) == [0x96, 0xA1, 0xA1])
        #expect(p3Bytes(try #require(config.palette[8])) == [0x0E, 0x2A, 0x35])
        #expect(p3Bytes(try #require(config.palette[1])) != nil, "default palette entries are P3 too")
        #expect(p3Bytes(try #require(config.unfocusedSplitFill)) == [0x0E, 0x2A, 0x35])
        #expect(p3Bytes(try #require(config.splitDividerColor)) == [0x17, 0x35, 0x41])
    }

    @Test func derivedColorsFollowTheBackground() throws {
        let config = try load("window-colorspace = display-p3\nbackground = #002b36\n")
        // cursor-text and selection-foreground fall back to the background.
        #expect(p3Bytes(config.cursorTextColor) == [0x00, 0x2B, 0x36])
        #expect(p3Bytes(config.unfocusedSplitOverlayFill) == [0x00, 0x2B, 0x36])
    }

    @Test func sidebarBackgroundFollowsTheColorspace() throws {
        var config = try load("window-colorspace = display-p3\nsidebar-background = #002b36\n")
        config.resolveSidebarBackground(preferredColorScheme: .dark)
        #expect(p3Bytes(try #require(config.sidebarBackground)) == [0x00, 0x2B, 0x36])
    }

    @Test func lastValidColorspaceDirectiveWins() throws {
        let config = try load("window-colorspace = display-p3\nwindow-colorspace = srgb\nbackground = #002b36\n")
        #expect(config.windowColorspace == .srgb)
        #expect(!config.backgroundColor.isDisplayP3)
    }

    @Test(arguments: ["srgb", "Display-P3", "p3", "", "display-p4"])
    func otherValuesLeaveEveryColorExactlyAsBefore(value: String) throws {
        let withKey = try load("window-colorspace = \(value)\nbackground = #002b36\npalette = 1=#cb4239\n")
        let withoutKey = try load("background = #002b36\npalette = 1=#cb4239\n")
        #expect(withKey.windowColorspace == .srgb)
        #expect(withKey.backgroundColor == withoutKey.backgroundColor)
        #expect(withKey.palette[1] == withoutKey.palette[1])
        #expect(withKey.foregroundColor == withoutKey.foregroundColor)
    }

    // MARK: - Runtime colors (R5)

    @Test func displayP3BuildsDisplayP3Colors() {
        let color = GhosttyWindowColorspace.displayP3.color(red: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0)
        #expect(p3Bytes(color) == [0x00, 0x2B, 0x36])
    }

    @Test func srgbBuildsTheSameColorAsBefore() {
        let color = GhosttyWindowColorspace.srgb.color(red: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0)
        #expect(color == NSColor(red: 0, green: 0x2B / 255.0, blue: 0x36 / 255.0, alpha: 1))
    }

    @Test func taggingIsIdempotent() {
        let once = GhosttyWindowColorspace.displayP3.tagging(NSColor(hex: "#002b36")!)
        let twice = GhosttyWindowColorspace.displayP3.tagging(once)
        #expect(p3Bytes(twice) == [0x00, 0x2B, 0x36])
    }

    @Test(arguments: [("display-p3", GhosttyWindowColorspace.displayP3), ("srgb", .srgb)])
    func readsTheColorspaceFromALiveGhosttyConfig(value: String, expected: GhosttyWindowColorspace) throws {
        try #require(GhosttyRuntimeCInterop.initialize() == GHOSTTY_SUCCESS)
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        let directive = "window-colorspace = \(value)"
        directive.withCString { contents in
            "/__cmux_colorspace_test__/config".withCString { path in
                ghostty_config_load_string(config, contents, UInt(directive.lengthOfBytes(using: .utf8)), path)
            }
        }
        #expect(GhosttyWindowColorspace(ghosttyConfig: config) == expected)
    }

    @Test func missingLiveConfigIsSRGB() {
        #expect(GhosttyWindowColorspace(ghosttyConfig: nil) == .srgb)
    }

    // MARK: - Helpers

    /// The 8-bit components of `color` when it is a Display P3 color, else `nil`.
    private func p3Bytes(_ color: NSColor) -> [Int]? {
        guard color.isDisplayP3 else { return nil }
        return [color.redComponent, color.greenComponent, color.blueComponent]
            .map { Int(($0 * 255).rounded()) }
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-colorspace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Loads `contents` as the user's only config file, the way the app does.
    private func load(
        _ contents: String,
        extraFiles: [String: String] = [:],
        in existingDirectory: URL? = nil
    ) throws -> GhosttyConfig {
        let directory = try existingDirectory ?? temporaryDirectory()
        defer {
            if existingDirectory == nil { try? FileManager.default.removeItem(at: directory) }
        }
        for (name, text) in extraFiles {
            try text.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let main = directory.appendingPathComponent("config")
        try contents.write(to: main, atomically: true, encoding: .utf8)
        var config = GhosttyConfig()
        config.loadResolvedUserConfig(
            configPaths: [main.path],
            preferredColorScheme: .dark,
            environment: [:],
            bundleResourceURL: nil
        )
        return config
    }
}
