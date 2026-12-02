import AppKit
import Foundation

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
