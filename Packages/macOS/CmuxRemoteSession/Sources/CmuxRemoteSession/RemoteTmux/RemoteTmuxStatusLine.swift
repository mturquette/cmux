import Foundation

/// One tmux window's status line as tmux expands it for cmux's control client: `status-left`
/// and `status-right`, each parsed from tmux style markup. Shown once on the session's sidebar
/// row, for the window of the tab selected in cmux (BACKLOG 3 and 10).
public struct RemoteTmuxStatusLine: Equatable, Sendable {
    public var left: TmuxStyledText
    public var right: TmuxStyledText
    /// tmux's `status-style`: the colours of text with no colour of its own (review F91).
    public var baseStyle: TmuxStyledText.Run? = nil

    public init(left: TmuxStyledText = TmuxStyledText(runs: []), right: TmuxStyledText = TmuxStyledText(runs: [])) {
        self.left = left
        self.right = right
    }

    /// Both sides are empty, for example before a `#()` command has printed anything.
    public var isEmpty: Bool { left.isEmpty && right.isEmpty }

    /// The whole line as plain text, left first, for the hover text and the custom sidebar.
    public var plainText: String {
        [left.plainText, right.plainText].filter { !$0.isEmpty }.joined(separator: "  ")
    }
}
