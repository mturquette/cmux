import AppKit
import CmuxFoundation
import Foundation
import SwiftUI

/// The Markdown viewer's page theme (`markdown.theme` in cmux.json).
///
/// `app` follows the terminal background, as the viewer always has. The other values draw an
/// opaque page in a fixed palette (``MarkdownPalette``), whatever the terminal theme, so
/// Markdown can be light while terminals are dark. The names and the first three values match
/// cmux NEXT's `markdown.theme`; the Settings picker lists `MarkdownCatalogSection.themeValues`,
/// which a unit test keeps equal to `allCases`.
enum MarkdownViewerTheme: String, CaseIterable, Sendable {
    case app
    case light
    case dark
    case solarizedLight = "solarized-light"
    case solarizedDark = "solarized-dark"

    /// UserDefaults / cmux.json key (`markdown.theme`).
    static let key = "markdown.theme"
    static let defaultTheme: MarkdownViewerTheme = .app

    /// The theme a cmux.json or defaults value names, or `nil` when it names none. Only the
    /// exact lowercase names count, as the schema's `enum` says.
    static func parse(_ raw: Any?) -> MarkdownViewerTheme? {
        guard let string = raw as? String else { return nil }
        return MarkdownViewerTheme(rawValue: string)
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

    /// The colour behind the page: what WebKit shows past the page edges and before the
    /// shell loads. A named theme uses its page colour; `app` keeps the terminal's.
    func panelBackgroundColor(terminalBackground: NSColor) -> NSColor {
        palette?.backgroundColor ?? terminalBackground
    }

    /// The light or dark side of what SwiftUI draws over the page (the find bar, banners).
    func colorScheme(terminalBackground: NSColor) -> ColorScheme {
        if let palette { return palette.isDark ? .dark : .light }
        return terminalBackground.isLightColor ? .light : .dark
    }
}
