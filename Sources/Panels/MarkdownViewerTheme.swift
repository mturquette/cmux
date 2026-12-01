import AppKit
import Foundation

/// The Markdown viewer's page theme (`markdown.theme` in cmux.json).
///
/// `app` follows the terminal background, as the viewer always has. The other values draw an
/// opaque page in a fixed palette, whatever the terminal theme, so Markdown can be light while
/// terminals are dark. The names and the first three values match cmux NEXT's `markdown.theme`.
///
/// RED STUB (BACKLOG 19): the cases and signatures exist so the tests compile; the behaviour
/// lands with the fix commit.
enum MarkdownViewerTheme: String, CaseIterable, Sendable {
    case app
    case light
    case dark
    case solarizedLight = "solarized-light"
    case solarizedDark = "solarized-dark"

    /// UserDefaults / cmux.json key (`markdown.theme`).
    static let key = "markdown.theme"
    static let defaultTheme: MarkdownViewerTheme = .app

    /// The theme a cmux.json or defaults value names, or `nil` when it names none.
    static func parse(_ raw: Any?) -> MarkdownViewerTheme? {
        nil
    }

    static func resolvedDefault(defaults: UserDefaults = .standard) -> MarkdownViewerTheme {
        defaultTheme
    }

    /// The id of the highlight.js `<style>` element in `shell.html` this theme enables, or
    /// `nil` for `app`, which follows the page's light or dark side.
    var highlightStyleID: String? {
        nil
    }
}

extension MarkdownWebTheme {
    /// The page theme for `theme`. `app` derives it from `backgroundColor` (the terminal's).
    static func resolve(theme: MarkdownViewerTheme, backgroundColor: NSColor) -> MarkdownWebTheme {
        resolve(backgroundColor: backgroundColor)
    }
}
