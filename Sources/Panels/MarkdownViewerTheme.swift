import AppKit
import CmuxFoundation
import Foundation
import SwiftUI

/// The Markdown viewer's page theme (`markdown.theme` in cmux.json).
///
/// `app` follows the terminal background, as the viewer always has. The other values draw an
/// opaque page in a fixed palette, whatever the terminal theme, so Markdown can be light while
/// terminals are dark. The names and the first three values match cmux NEXT's `markdown.theme`.
enum MarkdownViewerTheme: String, CaseIterable, Sendable {
    case app
    case light
    case dark
    case solarizedLight = "solarized-light"
    case solarizedDark = "solarized-dark"

    /// UserDefaults / cmux.json key (`markdown.theme`).
    static let key = "markdown.theme"
    static let defaultTheme: MarkdownViewerTheme = .app

    /// The theme a cmux.json or defaults value names, or `nil` when it names none. Case and
    /// surrounding white space are ignored.
    static func parse(_ raw: Any?) -> MarkdownViewerTheme? {
        guard let string = raw as? String else { return nil }
        return MarkdownViewerTheme(rawValue: string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// The theme new and open viewers use. A missing or invalid value is `app`.
    static func resolvedDefault(defaults: UserDefaults = .standard) -> MarkdownViewerTheme {
        parse(defaults.object(forKey: key)) ?? defaultTheme
    }

    /// The id of the highlight.js `<style>` element in `shell.html` this theme enables, or
    /// `nil` for `app`, which follows the page's light or dark side.
    var highlightStyleID: String? {
        switch self {
        case .app: return nil
        case .light: return "hljs-light"
        case .dark: return "hljs-dark"
        case .solarizedLight: return "hljs-solarized-light"
        case .solarizedDark: return "hljs-solarized-dark"
        }
    }

    /// The fixed palette of a named theme; `nil` for `app`.
    var palette: MarkdownPalette? {
        switch self {
        case .app: return nil
        case .light: return .githubLight
        case .dark: return .githubDark
        case .solarizedLight: return .solarizedLight
        case .solarizedDark: return .solarizedDark
        }
    }
}

/// The colours of a named Markdown theme, as CSS hex strings.
struct MarkdownPalette: Equatable, Sendable {
    let isDark: Bool
    let background: String
    let foreground: String
    let mutedForeground: String
    let accent: String
    let mutedBackground: String
    let neutralMutedBackground: String
    let border: String

    /// GitHub Primer's default light colours, which github-markdown.css also uses.
    static let githubLight = MarkdownPalette(
        isDark: false, background: "#ffffff", foreground: "#1f2328", mutedForeground: "#59636e",
        accent: "#0969da", mutedBackground: "#f6f8fa", neutralMutedBackground: "#818b981f",
        border: "#d1d9e0")
    /// GitHub Primer's default dark colours.
    static let githubDark = MarkdownPalette(
        isDark: true, background: "#0d1117", foreground: "#f0f6fc", mutedForeground: "#9198a1",
        accent: "#4493f8", mutedBackground: "#151b23", neutralMutedBackground: "#656c7633",
        border: "#3d444d")
    /// Ethan Schoonover's Solarized, light mode: base3 page, base00 text, base2 highlights.
    static let solarizedLight = MarkdownPalette(
        isDark: false, background: "#fdf6e3", foreground: "#657b83", mutedForeground: "#93a1a1",
        accent: "#268bd2", mutedBackground: "#eee8d5", neutralMutedBackground: "#eee8d5",
        border: "#93a1a1")
    /// Solarized, dark mode: base03 page, base0 text, base02 highlights.
    static let solarizedDark = MarkdownPalette(
        isDark: true, background: "#002b36", foreground: "#839496", mutedForeground: "#586e75",
        accent: "#268bd2", mutedBackground: "#073642", neutralMutedBackground: "#073642",
        border: "#586e75")
}

extension MarkdownWebTheme {
    /// The page theme for `theme`. `app` derives it from `backgroundColor` (the terminal's);
    /// any other theme ignores the terminal and uses its own palette on an opaque page.
    static func resolve(theme: MarkdownViewerTheme, backgroundColor: NSColor) -> MarkdownWebTheme {
        guard let palette = theme.palette else {
            return resolve(backgroundColor: backgroundColor)
        }
        return MarkdownWebTheme(
            isDark: palette.isDark,
            background: palette.background,
            mutedBackground: palette.mutedBackground,
            neutralMutedBackground: palette.neutralMutedBackground,
            border: palette.border,
            mutedBorder: palette.border,
            foreground: palette.foreground,
            mutedForeground: palette.mutedForeground,
            accent: palette.accent,
            highlightStyleID: theme.highlightStyleID
        )
    }
}

// RED STUB (review F60, F61): keeps the terminal's colour and side, as the panel does today,
// so the new tests compile and fail.

extension MarkdownViewerTheme {
    func panelBackgroundColor(terminalBackground: NSColor) -> NSColor {
        terminalBackground
    }

    func colorScheme(terminalBackground: NSColor) -> ColorScheme {
        terminalBackground.isLightColor ? .light : .dark
    }
}
