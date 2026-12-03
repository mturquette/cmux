import Foundation

/// tmux text with its `#[…]` style markup turned into styled runs, as tmux expands it for
/// `status-left` and `status-right` (BACKLOG 3 and 10, STATUS-PLAN.md).
///
/// tmux's rules, as far as a status line uses them: `#[…]` holds style tokens separated by
/// commas or spaces; `##` is a literal `#`; `fg=default` resets one colour, `default` resets the
/// whole style, and `none` clears the attributes but keeps the colours. Layout tokens (`align=`,
/// `list=`, `range=`, `fill=`, `push-default`, …) are dropped. Unknown tokens and bad values are
/// ignored and the text is kept. Terminal escape sequences and control characters never reach
/// the text: tabs and line breaks become one space, everything else is removed.
public struct TmuxStyledText: Equatable, Sendable {
    /// A colour as tmux names it. `nil` on a run means the terminal's default colour.
    public enum Color: Equatable, Sendable {
        /// One of the 256 palette colours: 0-7 are the named colours, 8-15 their bright forms.
        case palette(Int)
        case rgb(red: UInt8, green: UInt8, blue: UInt8)
    }

    public struct Run: Equatable, Sendable {
        public var text: String
        public var foreground: Color?
        public var background: Color?
        public var bold: Bool
        public var dim: Bool
        public var italics: Bool
        public var underscore: Bool

        public init(
            text: String,
            foreground: Color? = nil,
            background: Color? = nil,
            bold: Bool = false,
            dim: Bool = false,
            italics: Bool = false,
            underscore: Bool = false
        ) {
            self.text = text
            self.foreground = foreground
            self.background = background
            self.bold = bold
            self.dim = dim
            self.italics = italics
            self.underscore = underscore
        }

        fileprivate func hasSameStyle(as other: Run) -> Bool {
            foreground == other.foreground && background == other.background
                && bold == other.bold && dim == other.dim
                && italics == other.italics && underscore == other.underscore
        }
    }

    /// The most characters kept from one status string; the sidebar shows far fewer.
    public static let maximumCharacters = 4_096

    public let runs: [Run]

    public init(parsing source: String) {
        var parser = Parser(source: Self.sanitized(source))
        runs = parser.parse()
    }

    public init(runs: [Run]) {
        self.runs = runs
    }

    /// The text without its styles.
    public var plainText: String {
        runs.map(\.text).joined()
    }

    public var isEmpty: Bool { runs.isEmpty }

    // MARK: - Sanitizing

    /// Removes terminal escape sequences and control characters. A run of tabs and line
    /// breaks becomes one space.
    static func sanitized(_ source: String) -> String {
        let scalars = Array(source.unicodeScalars)
        var out = String.UnicodeScalarView()
        var index = 0
        var pendingSpace = false
        while index < scalars.count {
            let value = scalars[index].value
            if value == 0x1B {
                index = skipEscape(scalars, from: index)
                continue
            }
            if value == 0x09 || value == 0x0A || value == 0x0D {
                pendingSpace = true
                index += 1
                continue
            }
            if value < 0x20 || (0x7F...0x9F).contains(value) {
                index += 1
                continue
            }
            if pendingSpace {
                out.append(" ")
                pendingSpace = false
            }
            out.append(scalars[index])
            index += 1
        }
        if pendingSpace { out.append(" ") }
        return String(out)
    }

    /// The index after the escape sequence that starts at `start` (an ESC).
    private static func skipEscape(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        var index = start + 1
        guard index < scalars.count else { return index }
        switch scalars[index] {
        case "[":
            // CSI: parameters and intermediates, then one final byte in 0x40...0x7E.
            index += 1
            while index < scalars.count, !(0x40...0x7E).contains(scalars[index].value) { index += 1 }
            return min(index + 1, scalars.count)
        case "]", "P", "_", "^", "X":
            // OSC, DCS, APC, PM, SOS: up to BEL or ST (ESC \).
            index += 1
            while index < scalars.count {
                if scalars[index].value == 0x07 { return index + 1 }
                if scalars[index].value == 0x1B {
                    return index + 1 < scalars.count && scalars[index + 1] == "\\" ? index + 2 : index + 1
                }
                index += 1
            }
            return index
        default:
            return index + 1
        }
    }

    // MARK: - Parsing

    private struct Parser {
        let source: [Character]
        var runs: [Run] = []
        var style = Run(text: "")
        var characterCount = 0

        init(source: String) {
            self.source = Array(source)
        }

        mutating func parse() -> [Run] {
            var index = 0
            while index < source.count, characterCount < TmuxStyledText.maximumCharacters {
                let character = source[index]
                if character == "#", index + 1 < source.count {
                    let next = source[index + 1]
                    if next == "#" {
                        append("#")
                        index += 2
                        continue
                    }
                    if next == "[", let close = source[(index + 2)...].firstIndex(of: "]") {
                        apply(String(source[(index + 2)..<close]))
                        index = close + 1
                        continue
                    }
                }
                append(character)
                index += 1
            }
            return runs
        }

        mutating func append(_ character: Character) {
            characterCount += 1
            if var last = runs.last, last.hasSameStyle(as: style) {
                last.text.append(character)
                runs[runs.count - 1] = last
            } else {
                var run = style
                run.text = String(character)
                runs.append(run)
            }
        }

        mutating func apply(_ markup: String) {
            let tokens = markup.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            for token in tokens {
                let lower = token.lowercased()
                if let value = lower.removingPrefix("fg=") {
                    if let color = TmuxStyledText.parseColor(value) { style.foreground = color.value }
                } else if let value = lower.removingPrefix("bg=") {
                    if let color = TmuxStyledText.parseColor(value) { style.background = color.value }
                } else {
                    switch lower {
                    case "default":
                        style = Run(text: "")
                    case "none":
                        style.bold = false
                        style.dim = false
                        style.italics = false
                        style.underscore = false
                    case "bold", "bright": style.bold = true
                    case "nobold", "nobright": style.bold = false
                    case "dim": style.dim = true
                    case "nodim": style.dim = false
                    case "italics": style.italics = true
                    case "noitalics": style.italics = false
                    case "underscore": style.underscore = true
                    case "nounderscore": style.underscore = false
                    default:
                        // Layout tokens (align, list, range, fill, push/pop-default) and anything
                        // unknown change nothing that a status row draws.
                        break
                    }
                }
            }
        }
    }

    /// A parsed colour: `value` is `nil` for `default`. Returns `nil` when `value` is not a colour.
    static func parseColor(_ value: String) -> (value: Color?, valid: Bool)? {
        if value == "default" || value == "terminal" { return (nil, true) }
        let names = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"]
        if let index = names.firstIndex(of: value) { return (.palette(index), true) }
        if let bright = value.removingPrefix("bright"), let index = names.firstIndex(of: bright) {
            return (.palette(index + 8), true)
        }
        for prefix in ["colour", "color"] {
            if let number = value.removingPrefix(prefix) {
                guard let n = Int(number), (0...255).contains(n) else { return nil }
                return (.palette(n), true)
            }
        }
        if value.hasPrefix("#") {
            let hex = value.dropFirst()
            guard hex.count == 6, hex.allSatisfy(\.isHexDigit), let rgb = UInt32(hex, radix: 16) else { return nil }
            return (.rgb(red: UInt8((rgb >> 16) & 0xFF), green: UInt8((rgb >> 8) & 0xFF), blue: UInt8(rgb & 0xFF)), true)
        }
        return nil
    }
}

private extension String {
    func removingPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
