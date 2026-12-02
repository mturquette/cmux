import Foundation
import Testing
@testable import CmuxFoundation

/// Review F70: the schema's `markdown.theme` values are the same list the app's
/// `MarkdownViewerTheme` and the Settings picker use (`MarkdownViewerThemeTests` pins those
/// two to this same list), so a value added in one place and not the others fails a test.
@Suite("cmux.json schema: markdown.theme")
struct MarkdownThemeSchemaTests {
    @Test("lists the five theme names, exactly and in order, with app as the default")
    func themeEnum() throws {
        let schema = try #require(try JSONSerialization.jsonObject(with: CmuxEmbeddedConfigSchema.data) as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let markdown = try #require(properties["markdown"] as? [String: Any])
        let theme = try #require((markdown["properties"] as? [String: Any])?["theme"] as? [String: Any])
        #expect(theme["enum"] as? [String] == ["app", "light", "dark", "solarized-light", "solarized-dark"])
        #expect(theme["default"] as? String == "app")
    }
}
