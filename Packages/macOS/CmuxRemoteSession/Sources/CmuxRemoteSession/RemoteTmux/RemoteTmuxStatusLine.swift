import Foundation

/// One tmux window's status line as tmux expands it for cmux's control client: `status-left`
/// and `status-right`, each parsed from tmux style markup, and the `status-style` they are
/// drawn on. Shown once on the session's sidebar row, for the window of the tab selected in
/// cmux (BACKLOG 3 and 10).
public struct RemoteTmuxStatusLine: Equatable, Sendable {
    /// tmux's `status-left`, parsed.
    public var left: TmuxStyledText
    /// tmux's `status-right`, parsed.
    public var right: TmuxStyledText
    /// tmux's `status-style`: the colours of text with no colour of its own, and of text after
    /// `#[default]`. Its `text` is always empty. `nil` before tmux reports it (review F91).
    public var baseStyle: TmuxStyledText.Run?

    /// A line with the given sides and base style; every part defaults to empty.
    public init(
        left: TmuxStyledText = TmuxStyledText(runs: []),
        right: TmuxStyledText = TmuxStyledText(runs: []),
        baseStyle: TmuxStyledText.Run? = nil
    ) {
        self.left = left
        self.right = right
        self.baseStyle = baseStyle
    }

    /// Both sides are empty, for example before a `#()` command has printed anything.
    public var isEmpty: Bool { left.isEmpty && right.isEmpty }

    /// The whole line as plain text, left first, for the hover text and the custom sidebar.
    public var plainText: String {
        [left.plainText, right.plainText].filter { !$0.isEmpty }.joined(separator: "  ")
    }
}
