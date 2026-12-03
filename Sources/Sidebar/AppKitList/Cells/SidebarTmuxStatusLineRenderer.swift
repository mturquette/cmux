import AppKit
import CmuxRemoteSession
import Foundation

/// Draws a mirror workspace's tmux status line for its sidebar row (BACKLOG 3 and 10): one
/// line, `status-left` then `status-right` with a small gap, in tmux's colours, cut in the
/// middle when it is too long (Q-T1 (a), Q-T2 (a)). The text uses an installed Nerd Font,
/// Meslo first, so powerline arrows draw instead of showing as boxes (Q-T5 (a)).
enum SidebarTmuxStatusLineRenderer {
    /// The attributed line, or nil when there is nothing to show.
    static func attributedString(
        for line: RemoteTmuxStatusLine,
        fontSize: CGFloat,
        defaultColor: NSColor
    ) -> NSAttributedString? {
        if RemoteTmuxControlConnection.statusLineRedStub { return nil } // RED STUB: draw nothing.
        guard !line.isEmpty else { return nil }
        let font = statusFont(size: fontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let result = NSMutableAttributedString()
        let sides = [line.left, line.right].filter { !$0.isEmpty }
        for (index, side) in sides.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "  ", attributes: [.font: font]))
            }
            for run in side.runs {
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: run.bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font,
                    .foregroundColor: run.foreground.map(nsColor) ?? defaultColor,
                ]
                if let background = run.background { attributes[.backgroundColor] = nsColor(background) }
                if run.underscore { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if run.dim, let color = attributes[.foregroundColor] as? NSColor {
                    attributes[.foregroundColor] = color.withAlphaComponent(0.6)
                }
                if run.italics { attributes[.obliqueness] = 0.15 }
                result.append(NSAttributedString(string: run.text, attributes: attributes))
            }
        }
        result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        return result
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

    /// tmux's colours in sRGB: the xterm values for the 16 named colours, the 6×6×6 cube for
    /// 16-231 and the grey ramp for 232-255, as tmux maps them.
    static func nsColor(_ color: TmuxStyledText.Color) -> NSColor {
        switch color {
        case let .rgb(red, green, blue):
            return NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
        case let .palette(index):
            let (r, g, b) = paletteRGB(index)
            return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }
    }

    static func paletteRGB(_ index: Int) -> (Int, Int, Int) {
        let named: [(Int, Int, Int)] = [
            (0, 0, 0), (205, 0, 0), (0, 205, 0), (205, 205, 0),
            (0, 0, 238), (205, 0, 205), (0, 205, 205), (229, 229, 229),
            (127, 127, 127), (255, 0, 0), (0, 255, 0), (255, 255, 0),
            (92, 92, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255),
        ]
        if (0..<16).contains(index) { return named[index] }
        if (16..<232).contains(index) {
            let levels = [0, 95, 135, 175, 215, 255]
            let n = index - 16
            return (levels[n / 36], levels[(n / 6) % 6], levels[n % 6])
        }
        let grey = 8 + 10 * (max(232, min(255, index)) - 232)
        return (grey, grey, grey)
    }
}
