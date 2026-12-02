import Foundation

/// Settings under the dotted-id prefix `markdown.*`.
///
/// Controls the built-in markdown viewer that `cmux markdown open` and the file
/// explorer use. The viewer renders into a WKWebView and scales with
/// `WKWebView.pageZoom`, so ``fontSize`` is the body font size in points.
/// ``fontFamily`` optionally overrides the prose font stack, and
/// ``maxWidth`` caps the reading column width.
public struct MarkdownCatalogSection: SettingCatalogSection {
    /// Default body font size, in points, for newly opened markdown viewers.
    ///
    /// Each viewer can still be zoomed live with the Markdown Viewer zoom
    /// shortcuts; this is the size every new viewer starts at and the size that
    /// "Actual Size" resets to. Per-invocation overrides come from
    /// `cmux markdown open --font-size <points>`.
    public let fontSize = DefaultsKey<Int>(
        id: "markdown.fontSize",
        defaultValue: 15,
        userDefaultsKey: "markdown.fontSize"
    )

    /// Default body prose font family for newly opened markdown viewers.
    ///
    /// Empty means the System/GitHub markdown stack. Code blocks continue to use
    /// the viewer's monospace stack.
    public let fontFamily = DefaultsKey<String>(
        id: "markdown.fontFamily",
        defaultValue: "",
        userDefaultsKey: "markdown.fontFamily"
    )

    /// Default maximum reading column width, in CSS pixels, for newly opened
    /// markdown viewers.
    public let maxWidth = DefaultsKey<Int>(
        id: "markdown.maxWidth",
        defaultValue: 980,
        userDefaultsKey: "markdown.maxWidth"
    )

    /// Page colours of markdown viewers: `app` follows the terminal theme; `light`, `dark`,
    /// `solarized-light` and `solarized-dark` keep their own palette whatever the terminal uses.
    public let theme = DefaultsKey<String>(
        id: "markdown.theme",
        defaultValue: "app",
        userDefaultsKey: "markdown.theme"
    )

    /// The values of ``theme``, in the order the Settings picker lists them. The app's
    /// `MarkdownViewerTheme.allCases` and the schema's `enum` are tested against this list.
    public static let themeValues = ["app", "light", "dark", "solarized-light", "solarized-dark"]

    /// Creates the markdown settings section with its default keys.
    public init() {}
}
