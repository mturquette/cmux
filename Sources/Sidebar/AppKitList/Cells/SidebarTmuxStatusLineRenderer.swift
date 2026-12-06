import AppKit
import CmuxRemoteSession
import Foundation

/// Draws a mirror workspace's tmux status line for its sidebar row (BACKLOG 3 and 10):
/// `status-left` then `status-right` with a small gap, in tmux's colours (Q-T2 (a)). The text
/// wraps at word boundaries, so a line too long for the sidebar continues on a second line; the
/// row's view caps it at two lines (owner decision (b), 2026-12-05, replacing Q-T1 (a)). The text uses an installed Nerd Font,
/// Meslo first, so powerline arrows draw instead of showing as boxes (Q-T5 (a)).
///
/// Text with no colour of its own is drawn in tmux's `status-style`, as tmux draws it, and
/// colours 0 to 15 come from the terminal theme when one is given (review F91).
struct SidebarTmuxStatusLineRenderer {
    /// The font size, before the Nerd Font lookup.
    let fontSize: CGFloat
    /// The text colour when neither the run nor `status-style` has one.
    let defaultColor: NSColor
    /// The terminal theme's colours for palette indexes 0 to 15; xterm's values otherwise.
    var palette: [Int: NSColor] = [:]

    /// The attributed line, or nil when there is nothing to show.
    func attributedString(for line: RemoteTmuxStatusLine) -> NSAttributedString? {
        guard !line.isEmpty else { return nil }
        let font = Self.statusFont(size: fontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let base = line.baseStyle
        let result = NSMutableAttributedString()
        let sides = [line.left, line.right].filter { !$0.isEmpty }
        for (index, side) in sides.enumerated() {
            if index > 0 {
                var gap: [NSAttributedString.Key: Any] = [.font: font]
                if let background = base?.background { gap[.backgroundColor] = color(background) }
                result.append(NSAttributedString(string: "  ", attributes: gap))
            }
            for run in side.runs {
                let foreground = (run.foreground ?? base?.foreground).map(color) ?? defaultColor
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: run.bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font,
                    .foregroundColor: run.dim ? foreground.withAlphaComponent(0.6) : foreground,
                ]
                if let background = run.background ?? base?.background { attributes[.backgroundColor] = color(background) }
                if run.underscore { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if run.italics { attributes[.obliqueness] = 0.15 }
                result.append(NSAttributedString(string: run.text, attributes: attributes))
            }
        }
        result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        return result
    }

    /// A tmux colour in sRGB, with palette colours 0 to 15 taken from the terminal theme.
    func color(_ color: TmuxStyledText.Color) -> NSColor {
        if case let .palette(index) = color, let themed = palette[index] { return themed }
        let (r, g, b) = color.rgbComponents
        return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    /// An installed Nerd Font at `size`, preferring Meslo; the monospaced system font otherwise.
    static func statusFont(size: CGFloat) -> NSFont {
        if let family = nerdFontFamily,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// The installed Nerd Font family the status line uses, looked up once.
    static let nerdFontFamily: String? = {
        let families = NSFontManager.shared.availableFontFamilies.filter { $0.contains("Nerd Font") }
        return families.first { $0.hasPrefix("Meslo") && $0.contains("Mono") }
            ?? families.first { $0.hasPrefix("Meslo") }
            ?? families.first
    }()
}
