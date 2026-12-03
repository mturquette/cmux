import Foundation

/// tmux text with its `#[…]` style markup turned into styled runs, as tmux expands it for
/// `status-left` and `status-right` (BACKLOG 3 and 10, STATUS-PLAN.md).
///
/// RED STUB: keeps the raw string as one unstyled run, so the tests compile and fail.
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
    }

    /// The most characters kept from one status string; the sidebar shows far fewer.
    public static let maximumCharacters = 4_096

    public let runs: [Run]

    public init(parsing source: String) {
        runs = source.isEmpty ? [] : [Run(text: source)]
    }

    /// The text without its styles.
    public var plainText: String {
        runs.map(\.text).joined()
    }
}
