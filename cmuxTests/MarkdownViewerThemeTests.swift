import AppKit
import CmuxSettings
import SwiftUI
import XCTest

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// BACKLOG 19: `markdown.theme` gives the Markdown viewer its own palette, independent of the
/// terminal theme (THEME-PLAN.md T1 to T5).
@MainActor
final class MarkdownViewerThemeTests: XCTestCase {
    private struct Expected {
        let isDark: Bool
        let background: String
        let foreground: String
        let mutedForeground: String
        let accent: String
        let mutedBackground: String
        let border: String
        let highlightStyleID: String
    }

    /// Solarized values are Ethan Schoonover's published palette; light and dark are the
    /// bundled github-markdown-css 5.6.1 values (review F68).
    private static let expected: [MarkdownViewerTheme: Expected] = [
        .solarizedLight: Expected(
            isDark: false, background: "#fdf6e3", foreground: "#657b83", mutedForeground: "#93a1a1",
            accent: "#268bd2", mutedBackground: "#eee8d5", border: "#93a1a1",
            highlightStyleID: "hljs-solarized-light"),
        .solarizedDark: Expected(
            isDark: true, background: "#002b36", foreground: "#839496", mutedForeground: "#586e75",
            accent: "#268bd2", mutedBackground: "#073642", border: "#586e75",
            highlightStyleID: "hljs-solarized-dark"),
        .light: Expected(
            isDark: false, background: "#ffffff", foreground: "#1f2328", mutedForeground: "#636c76",
            accent: "#0969da", mutedBackground: "#f6f8fa", border: "#d0d7de",
            highlightStyleID: "hljs-light"),
        .dark: Expected(
            isDark: true, background: "#0d1117", foreground: "#e6edf3", mutedForeground: "#8d96a0",
            accent: "#4493f8", mutedBackground: "#161b22", border: "#30363d",
            highlightStyleID: "hljs-dark"),
    ]

    private static let solarizedDarkTerminal = NSColor(srgbRed: 0, green: 0x2b / 255.0, blue: 0x36 / 255.0, alpha: 1)
    private static let lightTerminal = NSColor(srgbRed: 0.98, green: 0.98, blue: 0.97, alpha: 1)
    private static let translucentTerminal = NSColor(srgbRed: 0.10, green: 0.12, blue: 0.14, alpha: 0.42)

    // T1
    func testNamedThemesResolveToTheirPalette() throws {
        for (theme, want) in Self.expected {
            let got = MarkdownWebTheme.resolve(theme: theme, backgroundColor: Self.solarizedDarkTerminal)
            XCTAssertEqual(got.isDark, want.isDark, "\(theme) isDark")
            XCTAssertEqual(got.background, want.background, "\(theme) background")
            XCTAssertEqual(got.foreground, want.foreground, "\(theme) foreground")
            XCTAssertEqual(got.mutedForeground, want.mutedForeground, "\(theme) muted foreground")
            XCTAssertEqual(got.accent, want.accent, "\(theme) accent")
            XCTAssertEqual(got.mutedBackground, want.mutedBackground, "\(theme) muted background")
            XCTAssertEqual(got.border, want.border, "\(theme) border")
            XCTAssertEqual(theme.highlightStyleID, want.highlightStyleID, "\(theme) highlight sheet")
        }
    }

    // T2
    func testAppThemeKeepsTodaysTerminalDerivedTheme() {
        for background in [Self.solarizedDarkTerminal, Self.lightTerminal, Self.translucentTerminal] {
            let app = MarkdownWebTheme.resolve(theme: .app, backgroundColor: background)
            XCTAssertEqual(app, MarkdownWebTheme.resolve(backgroundColor: background))
            XCTAssertEqual(app.background, "transparent")
            XCTAssertNil(app.foreground)
            XCTAssertNil(app.accent)
        }
        XCTAssertNil(MarkdownViewerTheme.app.highlightStyleID)
    }

    // T3
    func testNamedThemeIgnoresTheTerminalBackground() {
        for background in [Self.solarizedDarkTerminal, Self.lightTerminal, Self.translucentTerminal] {
            let theme = MarkdownWebTheme.resolve(theme: .solarizedLight, backgroundColor: background)
            XCTAssertFalse(theme.isDark)
            XCTAssertEqual(theme.background, "#fdf6e3")
        }
        let dark = MarkdownWebTheme.resolve(theme: .solarizedDark, backgroundColor: Self.lightTerminal)
        XCTAssertTrue(dark.isDark)
        XCTAssertEqual(dark.background, "#002b36")
    }

    // T4
    func testParseAcceptsTheFiveNamesAndNothingElse() {
        XCTAssertEqual(MarkdownViewerTheme.parse("app"), .app)
        XCTAssertEqual(MarkdownViewerTheme.parse("light"), .light)
        XCTAssertEqual(MarkdownViewerTheme.parse("dark"), .dark)
        XCTAssertEqual(MarkdownViewerTheme.parse("solarized-light"), .solarizedLight)
        XCTAssertEqual(MarkdownViewerTheme.parse("solarized-dark"), .solarizedDark)
        // Exact lowercase names only, as the schema's enum accepts (review F69).
        for bad: Any? in ["solarised", "", "solarized", 3, true, nil, ["solarized-light"],
                          "  Solarized-Light \n", "Solarized-Light", "DARK", " dark"] {
            XCTAssertNil(MarkdownViewerTheme.parse(bad), "\(String(describing: bad))")
        }
    }

    func testResolvedDefaultFallsBackToAppForMissingOrInvalidValues() throws {
        let suite = "MarkdownViewerThemeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(MarkdownViewerTheme.resolvedDefault(defaults: defaults), .app)
        defaults.set("solarized-light", forKey: MarkdownViewerTheme.key)
        XCTAssertEqual(MarkdownViewerTheme.resolvedDefault(defaults: defaults), .solarizedLight)
        defaults.set("solarised", forKey: MarkdownViewerTheme.key)
        XCTAssertEqual(MarkdownViewerTheme.resolvedDefault(defaults: defaults), .app)
        defaults.set(7, forKey: MarkdownViewerTheme.key)
        XCTAssertEqual(MarkdownViewerTheme.resolvedDefault(defaults: defaults), .app)
    }

    // T5
    func testShellCarriesAllFourHighlightSheets() {
        let html = MarkdownViewerAssets.shared.shellHTML(isDark: false)
        for id in ["hljs-light", "hljs-dark", "hljs-solarized-light", "hljs-solarized-dark"] {
            XCTAssertTrue(html.contains("id=\"\(id)\""), "shell is missing <style id=\"\(id)\">")
        }
        XCTAssertFalse(html.contains("{{highlightSolarized"), "shell has an unreplaced placeholder")
        // Solarized Light's highlight sheet sets base3 as the code background.
        XCTAssertTrue(html.lowercased().contains("#fdf6e3"))
    }

    // Review F60: what WebKit shows past the page edges and before the shell loads.
    func testNamedThemePaintsThePanelBehindThePageInItsOwnColour() throws {
        for background in [Self.solarizedDarkTerminal, Self.lightTerminal] {
            let light = MarkdownViewerTheme.solarizedLight.panelBackgroundColor(terminalBackground: background)
            XCTAssertEqual(Self.hex(light), "#fdf6e3")
            let dark = MarkdownViewerTheme.solarizedDark.panelBackgroundColor(terminalBackground: background)
            XCTAssertEqual(Self.hex(dark), "#002b36")
            XCTAssertEqual(Self.hex(MarkdownViewerTheme.light.panelBackgroundColor(terminalBackground: background)), "#ffffff")
            XCTAssertEqual(Self.hex(MarkdownViewerTheme.dark.panelBackgroundColor(terminalBackground: background)), "#0d1117")
        }
        // app keeps the terminal's colour, exactly as passed.
        XCTAssertTrue(MarkdownViewerTheme.app.panelBackgroundColor(terminalBackground: Self.translucentTerminal) === Self.translucentTerminal)
    }

    // Review F61: what SwiftUI draws over the page (find bar, banners) follows the palette.
    func testPanelColourSchemeFollowsThePaletteSide() {
        XCTAssertEqual(MarkdownViewerTheme.solarizedLight.colorScheme(terminalBackground: Self.solarizedDarkTerminal), .light)
        XCTAssertEqual(MarkdownViewerTheme.light.colorScheme(terminalBackground: Self.solarizedDarkTerminal), .light)
        XCTAssertEqual(MarkdownViewerTheme.solarizedDark.colorScheme(terminalBackground: Self.lightTerminal), .dark)
        XCTAssertEqual(MarkdownViewerTheme.dark.colorScheme(terminalBackground: Self.lightTerminal), .dark)
        XCTAssertEqual(MarkdownViewerTheme.app.colorScheme(terminalBackground: Self.solarizedDarkTerminal), .dark)
        XCTAssertEqual(MarkdownViewerTheme.app.colorScheme(terminalBackground: Self.lightTerminal), .light)
    }

    // Review F68: `light` and `dark` are the bundled GitHub stylesheet's own colours.
    func testGitHubPalettesMatchTheBundledStylesheet() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "github-markdown", withExtension: "css", subdirectory: "markdown-viewer")
            ?? Bundle.main.url(forResource: "github-markdown", withExtension: "css"))
        let css = try String(contentsOf: url, encoding: .utf8)
        for (theme, scheme) in [(MarkdownViewerTheme.light, "light"), (.dark, "dark")] {
            let block = try XCTUnwrap(Self.colourSchemeBlock(css, scheme: scheme), "no \(scheme) block")
            let palette = try XCTUnwrap(theme.palette)
            XCTAssertEqual(palette.background, Self.cssVar(block, "--bgColor-default"), "\(theme) background")
            XCTAssertEqual(palette.foreground, Self.cssVar(block, "--fgColor-default"), "\(theme) text")
            XCTAssertEqual(palette.mutedForeground, Self.cssVar(block, "--fgColor-muted"), "\(theme) muted text")
            XCTAssertEqual(palette.accent, Self.cssVar(block, "--fgColor-accent"), "\(theme) links")
            XCTAssertEqual(palette.mutedBackground, Self.cssVar(block, "--bgColor-muted"), "\(theme) muted background")
            XCTAssertEqual(palette.neutralMutedBackground, Self.cssVar(block, "--bgColor-neutral-muted"), "\(theme) neutral background")
            XCTAssertEqual(palette.border, Self.cssVar(block, "--borderColor-default"), "\(theme) border")
        }
    }

    // Review F70: the Settings picker, the settings catalog and the schema list the same values.
    func testEveryListOfThemeValuesAgrees() throws {
        // The schema's list is pinned to this same literal by CmuxFoundation's
        // MarkdownThemeSchemaTests.
        let names = MarkdownViewerTheme.allCases.map(\.rawValue)
        XCTAssertEqual(names, ["app", "light", "dark", "solarized-light", "solarized-dark"])
        XCTAssertEqual(MarkdownCatalogSection.themeValues, names)
        XCTAssertEqual(MarkdownCatalogSection().theme.defaultValue, MarkdownViewerTheme.defaultTheme.rawValue)
    }

    private static func hex(_ color: NSColor) -> String? {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        return String(format: "#%02x%02x%02x",
                      Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()),
                      Int((c.blueComponent * 255).rounded()))
    }

    /// The text of the `@media (prefers-color-scheme: <scheme>)` block.
    private static func colourSchemeBlock(_ css: String, scheme: String) -> Substring? {
        guard let start = css.range(of: "@media (prefers-color-scheme: \(scheme))") else { return nil }
        let rest = css[start.upperBound...]
        let end = rest.range(of: "@media")?.lowerBound ?? rest.endIndex
        return rest[..<end]
    }

    /// The value a CSS block declares for `name`, lowercased, without the semicolon.
    private static func cssVar(_ block: Substring, _ name: String) -> String? {
        guard let range = block.range(of: name + ":") else { return nil }
        let tail = block[range.upperBound...]
        guard let semicolon = tail.firstIndex(of: ";") else { return nil }
        return tail[..<semicolon].trimmingCharacters(in: .whitespaces).lowercased()
    }
}
