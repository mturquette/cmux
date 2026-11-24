public import AppKit
public import GhosttyKit

/// The color space Ghostty interprets terminal colors in, from the
/// `window-colorspace` config key.
///
/// Ghostty's renderer reads every configured color, and every direct color a
/// program sends, in this space. cmux paints its own terminal-matching chrome
/// (the host layer behind the text, split backdrops, the window and the
/// sidebar) from the same color values, so it builds those colors in the same
/// space; otherwise a Display P3 background is drawn by Ghostty as P3 and by
/// cmux as sRGB, and the two visibly disagree.
///
/// ```swift
/// let space = GhosttyWindowColorspace(ghosttyConfig: config)
/// let background = space.color(red: 0x00 / 255, green: 0x2b / 255, blue: 0x36 / 255)
/// ```
public enum GhosttyWindowColorspace: String, Sendable, Equatable {
    /// Colors are sRGB. Ghostty's default.
    case srgb
    /// Colors are Display P3.
    case displayP3 = "display-p3"

    /// The `window-colorspace` config key.
    public static let configKey = "window-colorspace"

    /// Reads `window-colorspace` from a loaded Ghostty config.
    ///
    /// - Parameter config: The Ghostty config handle, or `nil`.
    /// Falls back to ``srgb`` when the handle is `nil` or the key cannot be
    /// read, which is Ghostty's own default.
    public init(ghosttyConfig config: ghostty_config_t?) {
        guard let config else {
            self = .srgb
            return
        }
        // Ghostty's C API returns an enum setting as a pointer to its tag
        // name (`src/config/c_get.zig`, the `.@"enum"` branch).
        var value: UnsafePointer<CChar>?
        let key = Self.configKey
        guard ghostty_config_get(config, &value, key, UInt(key.lengthOfBytes(using: .utf8))),
              let value else {
            self = .srgb
            return
        }
        self = Self(rawValue: String(cString: value)) ?? .srgb
    }

    /// Returns a color whose components are interpreted in this space.
    ///
    /// - Parameters:
    ///   - red: The red component, 0...1.
    ///   - green: The green component, 0...1.
    ///   - blue: The blue component, 0...1.
    ///   - alpha: The opacity, 0...1.
    /// - Returns: An sRGB color for ``srgb``, a Display P3 color for ``displayP3``.
    public func color(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) -> NSColor {
        switch self {
        case .srgb:
            NSColor(red: red, green: green, blue: blue, alpha: alpha)
        case .displayP3:
            NSColor(displayP3Red: red, green: green, blue: blue, alpha: alpha)
        }
    }

    /// Returns `color` with its RGB components reinterpreted in this space.
    ///
    /// Config colors are parsed as sRGB before the `window-colorspace` line
    /// that governs them may have been read, so loading re-tags them
    /// afterwards. The components are kept, not converted: Display P3
    /// `#002b36` stays `0x00, 0x2b, 0x36`, as Ghostty's renderer reads it.
    /// Colors already in this space, and colors that are not RGB component
    /// colors, are returned unchanged, so re-tagging twice is harmless.
    ///
    /// - Parameter color: A color parsed from the config.
    /// - Returns: The same components in this space.
    public func tagging(_ color: NSColor) -> NSColor {
        guard self == .displayP3,
              color.type == .componentBased,
              color.colorSpace.colorSpaceModel == .rgb,
              color.colorSpace != .displayP3,
              let components = color.usingColorSpace(.extendedSRGB) else {
            return color
        }
        return self.color(
            red: components.redComponent,
            green: components.greenComponent,
            blue: components.blueComponent,
            alpha: components.alphaComponent
        )
    }
}
