import Foundation

/// The status lines one tmux control client has reported, per window (BACKLOG 3 and 10).
///
/// tmux reports `status-left` and `status-right` for each subscribed window, and the text is
/// whatever a `#()` command printed. So the store cuts each value to the parser's input limit,
/// parses it away from the main thread, and parses a value shared by several windows (the usual
/// case: one `status-left` for the whole session) only once. Only the newest value reported for
/// a window's side is ever applied; a parse that finishes after a newer report is dropped.
@MainActor
public final class RemoteTmuxStatusLineStore {
    /// Which part of the status line a report is for.
    public enum Side: Sendable {
        case left
        case right
        /// `status-style`: the colours of text with no colour of its own.
        case style
    }

    private struct Slot: Hashable {
        let window: Int
        let side: Side
    }

    /// The most parsed values kept for reuse; the cache is cleared when it fills.
    static let parsedValueLimit = 64

    private let onChange: (Int) -> Void
    private var lines: [Int: RemoteTmuxStatusLine] = [:]
    private var newest: [Slot: String] = [:]
    private var parsedValues: [String: TmuxStyledText] = [:]
    private var parses: [String: Task<Void, Never>] = [:]

    /// How many values have been parsed so far.
    public private(set) var parseCount = 0

    /// Whether the last parse ran on the main thread; it never should.
    public private(set) var lastParseRanOnMainThread = false

    /// A store that calls `onChange` with a window id whenever that window's line changes.
    public init(onChange: @escaping (Int) -> Void) {
        self.onChange = onChange
    }

    /// The parsed status line for `window`, or `nil` before any report has been parsed.
    public func line(forWindow window: Int) -> RemoteTmuxStatusLine? {
        lines[window]
    }

    /// Records tmux's latest value for one side of a window's status line.
    public func report(window: Int, side: Side, value: String) {
        // A style is parsed as markup in front of one character, whose style it then is.
        let source = side == .style ? "#[\(value)] " : value
        let raw = String(source.unicodeScalars.prefix(TmuxStyledText.maximumInputScalars))
        newest[Slot(window: window, side: side)] = raw
        if let text = parsedValues[raw] {
            apply(text, window: window, side: side)
            return
        }
        guard parses[raw] == nil else { return }
        parseCount += 1
        parses[raw] = Task { [weak self] in
            let (text, onMainThread) = await Task.detached(priority: .utility) {
                Self.parse(raw)
            }.value
            self?.finishParse(raw: raw, text: text, onMainThread: onMainThread)
        }
    }

    /// Forgets `window` (closed or unsubscribed). Returns whether it had a line.
    @discardableResult
    public func removeWindow(_ window: Int) -> Bool {
        newest[Slot(window: window, side: .left)] = nil
        newest[Slot(window: window, side: .right)] = nil
        newest[Slot(window: window, side: .style)] = nil
        return lines.removeValue(forKey: window) != nil
    }

    /// Forgets every window, for a reconnect. Returns the windows that had a line.
    @discardableResult
    public func removeAll() -> [Int] {
        let windows = Array(lines.keys)
        lines.removeAll()
        newest.removeAll()
        return windows
    }

    /// Returns once every parse started so far has finished and been applied.
    public func settle() async {
        while let parse = parses.values.first {
            await parse.value
        }
    }

    private nonisolated static func parse(_ raw: String) -> (TmuxStyledText, Bool) {
        (TmuxStyledText(parsing: raw), Thread.isMainThread)
    }

    private func finishParse(raw: String, text: TmuxStyledText, onMainThread: Bool) {
        parses[raw] = nil
        lastParseRanOnMainThread = onMainThread
        if parsedValues.count >= Self.parsedValueLimit { parsedValues.removeAll(keepingCapacity: true) }
        parsedValues[raw] = text
        for (slot, value) in newest where value == raw {
            apply(text, window: slot.window, side: slot.side)
        }
    }

    private func apply(_ text: TmuxStyledText, window: Int, side: Side) {
        var line = lines[window] ?? RemoteTmuxStatusLine()
        switch side {
        case .left: line.left = text
        case .right: line.right = text
        case .style:
            line.baseStyle = text.runs.first.map { run in
                var style = run
                style.text = ""
                return style
            }
        }
        guard lines[window] != line else { return }
        lines[window] = line
        onChange(window)
    }
}
