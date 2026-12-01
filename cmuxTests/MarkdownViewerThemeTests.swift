import AppKit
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

    /// Solarized values are Ethan Schoonover's published palette; light and dark are GitHub
    /// Primer's default light and dark.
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
            isDark: false, background: "#ffffff", foreground: "#1f2328", mutedForeground: "#59636e",
            accent: "#0969da", mutedBackground: "#f6f8fa", border: "#d1d9e0",
            highlightStyleID: "hljs-light"),
        .dark: Expected(
            isDark: true, background: "#0d1117", foreground: "#f0f6fc", mutedForeground: "#9198a1",
            accent: "#4493f8", mutedBackground: "#151b23", border: "#3d444d",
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
        XCTAssertEqual(MarkdownViewerTheme.parse("  Solarized-Light \n"), .solarizedLight)
        for bad: Any? in ["solarised", "", "solarized", 3, true, nil, ["solarized-light"]] {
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
}
