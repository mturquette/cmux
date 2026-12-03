import Foundation

/// tmux text with its `#[…]` style markup turned into styled runs, as tmux expands it for
/// `status-left` and `status-right` (BACKLOG 3 and 10, STATUS-PLAN.md).
///
/// tmux's rules, as far as a status line uses them: `#[…]` holds style tokens separated by
/// commas or spaces; `##` is a literal `#`; `fg=default` resets one colour, `default` resets the
/// whole style, and `none` clears the attributes but keeps the colours. Layout tokens (`align=`,
/// `list=`, `range=`, `fill=`, `push-default`, …) are dropped. Unknown tokens and bad values are
/// ignored and the text is kept. Terminal escape sequences, control characters and
/// bidirectional formatting characters never reach the text: tabs and line breaks become one
/// space, everything else is removed.
///
/// Parsing is linear in the input and reads at most ``maximumInputScalars`` scalars, so a
/// hostile or huge `#()` output costs a bounded amount of work.
public struct TmuxStyledText: Equatable, Sendable {
    /// A colour as tmux names it. `nil` on a run means the status line's default colour.
    public enum Color: Equatable, Sendable {
        /// One of the 256 palette colours: 0-7 are the named colours, 8-15 their bright forms.
        case palette(Int)
        /// A 24-bit colour written as `#rrggbb`.
        case rgb(red: UInt8, green: UInt8, blue: UInt8)

        /// The colour's red, green and blue components. Palette colours 0 to 15 use xterm's
        /// values, 16 to 231 the 6x6x6 colour cube, and 232 to 255 the grey ramp.
        public var rgbComponents: (red: Int, green: Int, blue: Int) {
            switch self {
            case let .rgb(red, green, blue): return (Int(red), Int(green), Int(blue))
            case let .palette(index): return Self.paletteRGB(index)
            }
        }

        /// The colour as `#rrggbb`.
        public var hexString: String {
            let (r, g, b) = rgbComponents
            return String(format: "#%02x%02x%02x", r, g, b)
        }

        /// xterm's RGB for a palette index; out-of-range indexes clamp into 0...255.
        public static func paletteRGB(_ index: Int) -> (red: Int, green: Int, blue: Int) {
            let base: [(Int, Int, Int)] = [
                (0x00, 0x00, 0x00), (0xCD, 0x00, 0x00), (0x00, 0xCD, 0x00), (0xCD, 0xCD, 0x00),
                (0x00, 0x00, 0xEE), (0xCD, 0x00, 0xCD), (0x00, 0xCD, 0xCD), (0xE5, 0xE5, 0xE5),
                (0x7F, 0x7F, 0x7F), (0xFF, 0x00, 0x00), (0x00, 0xFF, 0x00), (0xFF, 0xFF, 0x00),
                (0x5C, 0x5C, 0xFF), (0xFF, 0x00, 0xFF), (0x00, 0xFF, 0xFF), (0xFF, 0xFF, 0xFF),
            ]
            let index = min(max(index, 0), 255)
            if index < 16 { return base[index] }
            if index < 232 {
                let cube = index - 16
                let level = { (step: Int) in step == 0 ? 0 : 55 + step * 40 }
                return (level(cube / 36), level((cube / 6) % 6), level(cube % 6))
            }
            let grey = 8 + (index - 232) * 10
            return (grey, grey, grey)
        }
    }

    /// A stretch of text drawn in one style.
    public struct Run: Equatable, Sendable {
        /// The text, already sanitized.
        public var text: String
        /// The text colour, or `nil` for the status line's default.
        public var foreground: Color?
        /// The background colour, or `nil` for none.
        public var background: Color?
        /// tmux's `bold` (or `bright`) attribute.
        public var bold: Bool
        /// tmux's `dim` attribute.
        public var dim: Bool
        /// tmux's `italics` attribute.
        public var italics: Bool
        /// tmux's `underscore` attribute.
        public var underscore: Bool

        /// A run with the given text and style; every attribute defaults to off.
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

    /// The most Unicode scalars read from one status string. tmux hands over whatever a `#()`
    /// command printed, so the input is cut here, before any copy, and every later step is
    /// bounded by this number.
    public static let maximumInputScalars = 65_536

    /// The most combining marks kept on one character. More only slow text layout down.
    public static let maximumCombiningMarks = 16

    /// The styled runs, in order; adjacent runs always differ in style.
    public let runs: [Run]

    /// Parses tmux text with `#[…]` style markup. Never fails: what cannot be read is dropped.
    public init(parsing source: String) {
        var parser = Parser(source: Self.sanitized(source))
        runs = parser.parse()
    }

    /// Text made of the given runs, used as is.
    public init(runs: [Run]) {
        self.runs = runs
    }

    /// The text without its styles.
    public var plainText: String {
        runs.map(\.text).joined()
    }

    /// No text at all.
    public var isEmpty: Bool { runs.isEmpty }

    // MARK: - Sanitizing

    /// Removes terminal escape sequences, control characters and bidirectional formatting
    /// characters, and keeps at most ``maximumCombiningMarks`` marks on one character. A run of
    /// tabs and line breaks becomes one space. Reads at most ``maximumInputScalars`` scalars.
    static func sanitized(_ source: String) -> String {
        var out = String.UnicodeScalarView()
        var iterator = source.unicodeScalars.prefix(maximumInputScalars).makeIterator()
        var pendingSpace = false
        var marks = 0
        var lookahead: Unicode.Scalar?
        while let scalar = lookahead ?? iterator.next() {
            lookahead = nil
            let value = scalar.value
            if value == 0x1B {
                lookahead = skipEscape(after: &iterator)
                continue
            }
            if value == 0x09 || value == 0x0A || value == 0x0D {
                pendingSpace = true
                continue
            }
            if value < 0x20 || (0x7F...0x9F).contains(value) || isBidiControl(value) {
                continue
            }
            if pendingSpace {
                out.append(" ")
                pendingSpace = false
                marks = 0
            }
            if isCombiningMark(scalar) {
                marks += 1
                if marks > maximumCombiningMarks { continue }
            } else {
                marks = 0
            }
            out.append(scalar)
        }
        if pendingSpace { out.append(" ") }
        return String(out)
    }

    /// Characters that reorder the text around them (U+061C, U+200E, U+200F, U+202A to U+202E,
    /// U+2066 to U+2069). A status segment must never reverse the rest of the row.
    private static func isBidiControl(_ value: UInt32) -> Bool {
        value == 0x061C || value == 0x200E || value == 0x200F
            || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value)
    }

    private static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    /// Consumes the escape sequence whose ESC was just read. Returns the scalar that ended an
    /// unterminated string sequence when it starts a new escape (a second ESC not followed by
    /// `\`), so the caller handles it; otherwise `nil`.
    private static func skipEscape<I: IteratorProtocol>(after iterator: inout I) -> Unicode.Scalar?
    where I.Element == Unicode.Scalar {
        guard let introducer = iterator.next() else { return nil }
        switch introducer {
        case "[":
            // CSI: parameters and intermediates, then one final byte in 0x40...0x7E.
            while let scalar = iterator.next() {
                if (0x40...0x7E).contains(scalar.value) { return nil }
            }
            return nil
        case "]", "P", "_", "^", "X":
            // OSC, DCS, APC, PM, SOS: up to BEL or ST (ESC \).
            while let scalar = iterator.next() {
                if scalar.value == 0x07 { return nil }
                if scalar.value == 0x1B {
                    guard let after = iterator.next() else { return nil }
                    return after == "\\" ? nil : after
                }
            }
            return nil
        default:
            // A two-character escape: ESC and one more.
            return nil
        }
    }

    // MARK: - Parsing

    private struct Parser {
        let source: [Character]
        /// `closeAfter[i]` is the index of the first `]` at or after `i`, or `source.count` when
        /// there is none. One backward pass, so every `#[` finds its end in constant time.
        let closeAfter: [Int]
        var runs: [Run] = []
        var style = Run(text: "")
        var characterCount = 0

        init(source: String) {
            let characters = Array(source)
            var closeAfter = [Int](repeating: characters.count, count: characters.count + 1)
            var index = characters.count - 1
            while index >= 0 {
                closeAfter[index] = characters[index] == "]" ? index : closeAfter[index + 1]
                index -= 1
            }
            self.source = characters
            self.closeAfter = closeAfter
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
                    if next == "[", closeAfter[index + 2] < source.count {
                        let close = closeAfter[index + 2]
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
                    if let color = TmuxStyledText.parseColor(value) { style.foreground = color.color }
                } else if let value = lower.removingPrefix("bg=") {
                    if let color = TmuxStyledText.parseColor(value) { style.background = color.color }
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

    /// A colour value from `fg=` or `bg=`: a colour, or `default`/`terminal`, which resets it.
    enum ColorValue: Equatable {
        case reset
        case color(Color)

        var color: Color? {
            if case let .color(color) = self { return color }
            return nil
        }
    }

    /// Reads a colour value; `nil` when tmux would not accept it here.
    static func parseColor(_ value: String) -> ColorValue? {
        if value == "default" || value == "terminal" { return .reset }
        let names = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"]
        if let index = names.firstIndex(of: value) { return .color(.palette(index)) }
        if let bright = value.removingPrefix("bright"), let index = names.firstIndex(of: bright) {
            return .color(.palette(index + 8))
        }
        for prefix in ["colour", "color"] {
            if let number = value.removingPrefix(prefix) {
                guard let n = Int(number), (0...255).contains(n) else { return nil }
                return .color(.palette(n))
            }
        }
        if value.hasPrefix("#") {
            let hex = value.dropFirst()
            guard hex.count == 6, hex.allSatisfy(\.isHexDigit), let rgb = UInt32(hex, radix: 16) else { return nil }
            return .color(.rgb(red: UInt8((rgb >> 16) & 0xFF), green: UInt8((rgb >> 8) & 0xFF), blue: UInt8(rgb & 0xFF)))
        }
        return nil
    }
}

private extension String {
    func removingPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
