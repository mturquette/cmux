import CmuxRemoteSession
import Foundation
import Testing

/// The tmux style-markup parser behind the sidebar status line (STATUS-PLAN.md T3, A1, A2).
/// tmux's own rules: `#[…]` holds style tokens separated by commas or spaces, `##` is a
/// literal `#`, `fg=default` resets one colour, `default` resets the whole style, and `none`
/// clears the attributes but keeps the colours.
@Suite struct TmuxStyledTextTests {
    typealias Run = TmuxStyledText.Run

    @Test func plainTextIsOneUnstyledRun() {
        #expect(TmuxStyledText(parsing: "petit 12:04").runs == [Run(text: "petit 12:04")])
        #expect(TmuxStyledText(parsing: "").runs.isEmpty)
    }

    @Test func hexColoursSplitTheText() {
        let text = TmuxStyledText(parsing: "#[fg=#268bd2,bg=#002B36] petit #[fg=default]x")
        #expect(text.runs == [
            Run(text: " petit ", foreground: .rgb(red: 0x26, green: 0x8b, blue: 0xd2), background: .rgb(red: 0x00, green: 0x2b, blue: 0x36)),
            Run(text: "x", background: .rgb(red: 0x00, green: 0x2b, blue: 0x36)),
        ])
    }

    @Test func namedNumberedAndBrightColours() {
        #expect(TmuxStyledText(parsing: "#[fg=red]a").runs == [Run(text: "a", foreground: .palette(1))])
        #expect(TmuxStyledText(parsing: "#[fg=colour33]a").runs == [Run(text: "a", foreground: .palette(33))])
        #expect(TmuxStyledText(parsing: "#[fg=color255]a").runs == [Run(text: "a", foreground: .palette(255))])
        #expect(TmuxStyledText(parsing: "#[bg=brightred]a").runs == [Run(text: "a", background: .palette(9))])
        #expect(TmuxStyledText(parsing: "#[fg=white bg=black]a").runs == [Run(text: "a", foreground: .palette(7), background: .palette(0))])
    }

    @Test func attributesTurnOnAndOff() {
        let text = TmuxStyledText(parsing: "#[bold,italics]a#[nobold]b#[none]c")
        #expect(text.runs == [
            Run(text: "a", bold: true, italics: true),
            Run(text: "b", italics: true),
            Run(text: "c"),
        ])
    }

    @Test func noneKeepsColoursAndDefaultResetsEverything() {
        let text = TmuxStyledText(parsing: "#[fg=red,bold]a#[none]b#[default]c")
        #expect(text.runs == [
            Run(text: "a", foreground: .palette(1), bold: true),
            Run(text: "b", foreground: .palette(1)),
            Run(text: "c"),
        ])
    }

    @Test func doubleHashIsALiteralHash() {
        #expect(TmuxStyledText(parsing: "a##[fg=red]b").plainText == "a#[fg=red]b")
        #expect(TmuxStyledText(parsing: "##").plainText == "#")
    }

    @Test func layoutTokensAreDroppedAndTheirTextKept() {
        let text = TmuxStyledText(parsing: "#[align=right]#[list=on]#[range=window|1]a#[norange]#[push-default]b#[pop-default]")
        #expect(text.plainText == "ab")
    }

    @Test func unknownOrBadValuesAreIgnored() {
        #expect(TmuxStyledText(parsing: "#[fg=notacolor,blink2]a").runs == [Run(text: "a")])
        #expect(TmuxStyledText(parsing: "#[fg=colour300]a").runs == [Run(text: "a")])
        #expect(TmuxStyledText(parsing: "#[fg=#12]a").runs == [Run(text: "a")])
        #expect(TmuxStyledText(parsing: "#[nobold,,]a").runs == [Run(text: "a")])
    }

    @Test func unterminatedMarkupIsLiteralText() {
        #expect(TmuxStyledText(parsing: "a#[fg=red").plainText == "a#[fg=red")
        #expect(TmuxStyledText(parsing: "#[").plainText == "#[")
    }

    @Test func adjacentRunsWithTheSameStyleMergeAndEmptyRunsDrop() {
        let text = TmuxStyledText(parsing: "#[fg=red]a#[fg=red]b#[fg=blue]#[fg=red]c")
        #expect(text.runs == [Run(text: "abc", foreground: .palette(1))])
    }

    @Test func controlCharactersAndEscapesNeverReachTheText() {
        let text = TmuxStyledText(parsing: "a\u{1b}]0;title\u{07}b\u{1b}[31mc\u{0}d\te\r\nf")
        #expect(text.plainText == "abcd e f")
    }

    @Test func aThousandStyleChangesParseQuickly() {
        let source = String(repeating: "#[fg=red]a#[fg=blue]b", count: 1_000)
        let text = TmuxStyledText(parsing: source)
        #expect(text.runs.count == 2_000)
        #expect(text.plainText.count == 2_000)
    }

    @Test func veryLongTextIsCapped() {
        let text = TmuxStyledText(parsing: String(repeating: "x", count: 65_536))
        #expect(text.plainText.count == TmuxStyledText.maximumCharacters)
    }

    // MARK: - Hostile input (review F85 and F93; STATUS-PLAN.md A1 and A3)

    /// Parsing time for one input, in seconds.
    private func secondsToParse(_ source: String) -> (TmuxStyledText, Double) {
        let clock = ContinuousClock()
        var text = TmuxStyledText(runs: [])
        let elapsed = clock.measure { text = TmuxStyledText(parsing: source) }
        let parts = elapsed.components
        return (text, Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
    }

    /// A `#()` command that prints a megabyte must not hold up the main thread: the input is cut
    /// before it is copied.
    @Test func aMegabyteOfPlainTextParsesQuickly() {
        let (text, seconds) = secondsToParse(String(repeating: "abcdefgh", count: 131_072))
        #expect(text.plainText.count == TmuxStyledText.maximumCharacters)
        #expect(seconds < 0.25, "took \(seconds) s")
    }

    /// Unclosed `#[` used to search the rest of the string once each.
    @Test func unclosedMarkupEverywhereParsesQuickly() {
        let (text, seconds) = secondsToParse(String(repeating: "#[", count: 100_000))
        #expect(text.plainText.hasPrefix("#[#["))
        #expect(seconds < 0.25, "took \(seconds) s")
    }

    /// Markup that only closes at the very end of a long string.
    @Test func markupClosedOnlyAtTheEndParsesQuickly() {
        let (_, seconds) = secondsToParse(String(repeating: "#[", count: 100_000) + "]")
        #expect(seconds < 0.25, "took \(seconds) s")
    }

    /// One letter with a hundred thousand combining marks is one `Character`; the marks are cut.
    @Test func combiningMarksOnOneCharacterAreCut() {
        let source = "e" + String(repeating: "\u{0301}", count: 100_000) + "x"
        let (text, seconds) = secondsToParse(source)
        #expect(text.plainText.unicodeScalars.count <= 1 + 16 + 1)
        #expect(seconds < 0.25, "took \(seconds) s")
    }

    /// Direction overrides would reverse the rest of the row, `status-right` included.
    @Test func bidirectionalOverridesAreRemoved() {
        #expect(TmuxStyledText(parsing: "a\u{202E}b\u{2066}c\u{2069}d\u{200F}e").plainText == "abcde")
    }

    /// Right-to-left text, emoji sequences and accents are text, and stay.
    @Test func ordinaryUnicodeIsKept() {
        #expect(TmuxStyledText(parsing: "שלום 👩‍💻 café").plainText == "שלום 👩‍💻 café")
    }

    /// A NUL anywhere is dropped and the text around it kept.
    @Test func nulIsDropped() {
        #expect(TmuxStyledText(parsing: "a\u{0}b\u{0}").plainText == "ab")
    }

    /// An escape string that never ends swallows the rest, as a terminal would.
    @Test func unterminatedEscapeStringsEndTheText() {
        #expect(TmuxStyledText(parsing: "a\u{1b}]0;title never ends").plainText == "a")
        #expect(TmuxStyledText(parsing: "a\u{1b}[31").plainText == "a")
    }
}
