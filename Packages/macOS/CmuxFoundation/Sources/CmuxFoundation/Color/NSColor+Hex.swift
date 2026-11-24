public import AppKit

extension NSColor {
    /// Converts the color to sRGB before using AppKit's RGB-only component APIs.
    ///
    /// `getHue`, `getRed`, and the component properties raise an Objective-C
    /// exception when called on catalog, grayscale, pattern, or other colors
    /// that are not represented in an RGB color space. AppKit returns `nil`
    /// when that conversion is unavailable, which gives callers a safe fallback
    /// instead of allowing an exception to cross into SwiftUI rendering.
    private var cmuxSRGBColor: NSColor? {
        usingColorSpace(.sRGB)
    }

    /// Creates a color from a 6-digit hex string (with or without a leading
    /// `#`), or `nil` when the string is not a valid 6-digit hex color.
    public convenience init?(hex: String) {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")

        var rgb: UInt64 = 0
        guard Scanner(string: hexSanitized).scanHexInt64(&rgb) else {
            return nil
        }

        let r, g, b: CGFloat
        if hexSanitized.count == 6 {
            r = CGFloat((rgb & 0xFF0000) >> 16) / 255.0
            g = CGFloat((rgb & 0x00FF00) >> 8) / 255.0
            b = CGFloat(rgb & 0x0000FF) / 255.0
        } else {
            return nil
        }

        self.init(red: r, green: g, blue: b, alpha: 1.0)
    }

    /// Whether the color reads as light (relative luminance above 0.5).
    public var isLightColor: Bool {
        luminance > 0.5
    }

    /// The perceptual relative luminance of the color in sRGB, or `0` when the
    /// color cannot be converted to sRGB.
    public var luminance: Double {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0

        guard let rgb = cmuxSRGBColor else { return 0 }
        rgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (0.299 * r) + (0.587 * g) + (0.114 * b)
    }

    /// Returns a darkened copy of the color, reducing brightness by `amount`
    /// (0...1) in HSB space. Returns the original color when it cannot be
    /// converted to sRGB.
    public func darken(by amount: CGFloat) -> NSColor {
        guard let rgb = cmuxSRGBColor else { return self }

        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(
            hue: h,
            saturation: s,
            brightness: min(b * (1 - amount), 1),
            alpha: a
        )
    }

    /// The color as a `#`-prefixed, uppercased sRGB hex string. Returns a 6-digit
    /// `#RRGGBB` string, or an 8-digit `#RRGGBBAA` string when `includeAlpha` is
    /// `true`. The inverse of ``init(hex:)``. Returns black when the color cannot
    /// be converted to sRGB.
    public func hexString(includeAlpha: Bool = false) -> String {
        let fallback = includeAlpha ? "#000000FF" : "#000000"
        guard let color = cmuxSRGBColor else { return fallback }
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let redByte = min(255, max(0, Int(red * 255)))
        let greenByte = min(255, max(0, Int(green * 255)))
        let blueByte = min(255, max(0, Int(blue * 255)))
        if includeAlpha {
            let alphaByte = min(255, max(0, Int(alpha * 255)))
            return String(format: "#%02X%02X%02X%02X", redByte, greenByte, blueByte, alphaByte)
        }
        return String(format: "#%02X%02X%02X", redByte, greenByte, blueByte)
    }

    /// Whether the color is an RGB component color in the Display P3 color space.
    public var isDisplayP3: Bool {
        type == .componentBased && colorSpace == .displayP3
    }

    /// The color's own components as a `#`-prefixed, uppercased `#RRGGBB` string.
    ///
    /// For a Display P3 color this is the P3 components, the value a
    /// `window-colorspace = display-p3` config named, rather than the clipped
    /// sRGB conversion ``hexString(includeAlpha:)`` returns. Every other color
    /// returns exactly ``hexString(includeAlpha:)``. Use it where a color is
    /// reported back to a terminal program, which expects the configured value.
    public func componentHexString() -> String {
        guard isDisplayP3 else { return hexString() }
        let bytes = [redComponent, greenComponent, blueComponent].map { component in
            min(255, max(0, Int((component * 255).rounded())))
        }
        return String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }

    /// A string that identifies the color for change detection.
    ///
    /// Two Display P3 colors outside sRGB can share a clipped sRGB hex, and a
    /// P3 color can share its hex with an sRGB one, so comparing
    /// ``hexString(includeAlpha:)`` misses those changes. This returns the
    /// color's own components with a `p3:` prefix for a Display P3 color, and
    /// exactly ``hexString(includeAlpha:)`` for every other color, so sRGB
    /// comparisons behave as before.
    ///
    /// - Parameter includeAlpha: Whether the alpha byte is part of the identity.
    public func colorIdentity(includeAlpha: Bool = false) -> String {
        guard isDisplayP3 else { return hexString(includeAlpha: includeAlpha) }
        var hex = componentHexString()
        if includeAlpha {
            hex += String(format: "%02X", min(255, max(0, Int((alphaComponent * 255).rounded()))))
        }
        return "p3:" + hex
    }
}
