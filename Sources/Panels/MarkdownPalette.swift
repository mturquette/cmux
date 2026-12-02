import AppKit
import CmuxFoundation
import Foundation

/// The colours of a named Markdown theme (``MarkdownViewerTheme``), as CSS hex strings.
struct MarkdownPalette: Equatable, Sendable {
    let isDark: Bool
    let background: String
    let foreground: String
    let mutedForeground: String
    let accent: String
    let mutedBackground: String
    let neutralMutedBackground: String
    let border: String

    /// ``background`` as a colour, for the views behind the web page.
    var backgroundColor: NSColor {
        NSColor(hex: background) ?? (isDark ? .black : .white)
    }

    /// The bundled github-markdown-css 5.6.1, light scheme
    /// (`Resources/markdown-viewer/github-markdown.css`).
    static let githubLight = MarkdownPalette(
        isDark: false, background: "#ffffff", foreground: "#1f2328", mutedForeground: "#636c76",
        accent: "#0969da", mutedBackground: "#f6f8fa", neutralMutedBackground: "#afb8c133",
        border: "#d0d7de")
    /// The bundled github-markdown-css 5.6.1, dark scheme.
    static let githubDark = MarkdownPalette(
        isDark: true, background: "#0d1117", foreground: "#e6edf3", mutedForeground: "#8d96a0",
        accent: "#4493f8", mutedBackground: "#161b22", neutralMutedBackground: "#6e768166",
        border: "#30363d")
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
