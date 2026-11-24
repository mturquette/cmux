public import AppKit

extension GhosttyConfig {
    /// Reinterprets every terminal color this config holds in ``windowColorspace``.
    ///
    /// The config is parsed in one pass, in file order, so a color can be read
    /// before the `window-colorspace` line that governs it, or in a different
    /// file. Loading calls this once, after every file and theme is read, so
    /// the result does not depend on line order. Ghostty's built-in defaults
    /// are re-tagged too, as Ghostty's renderer reads them in the same space.
    /// The sidebar colors are tagged when ``resolveSidebarBackground(preferredColorScheme:)``
    /// builds them. With ``GhosttyWindowColorspace/srgb`` nothing changes.
    public mutating func applyWindowColorspace() {
        let space = windowColorspace
        guard space != .srgb else { return }
        backgroundColor = space.tagging(backgroundColor)
        foregroundColor = space.tagging(foregroundColor)
        configuredCursorColor = configuredCursorColor.map(space.tagging)
        configuredCursorTextColor = configuredCursorTextColor.map(space.tagging)
        configuredSelectionBackground = configuredSelectionBackground.map(space.tagging)
        configuredSelectionForeground = configuredSelectionForeground.map(space.tagging)
        palette = palette.mapValues(space.tagging)
        unfocusedSplitFill = unfocusedSplitFill.map(space.tagging)
        splitDividerColor = splitDividerColor.map(space.tagging)
    }
}
