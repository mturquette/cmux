import AppKit
import WebKit

/// How a Markdown viewer prints, whatever it shows on screen (BACKLOG 20, R5 and R6).
enum MarkdownPrintSettings {
    /// The page theme of the printout for a viewer showing `viewerTheme`.
    static func webTheme(viewerTheme: MarkdownViewerTheme) -> MarkdownWebTheme {
        // The light palette whatever the viewer shows, on a white page; the `viewerTheme` only
        // documents what the copy replaces.
        .resolve(theme: .light, backgroundColor: .white)
    }

    /// The text column fills the printable width of the page.
    static let maxContentWidth = MarkdownMaxWidthSettings.maximumCSSPixels

    /// The longest wait for Mermaid diagrams and charts before printing what is there (A2).
    static let renderTimeout: Duration = .seconds(10)
}

/// A light copy of a Markdown viewer's page that is never shown, rendered in its own web view
/// and printed in place of the pane, so the pane on screen keeps its theme and scroll
/// position (R7). It lives in an off-screen window so WebKit keeps rendering it.
@MainActor
final class MarkdownPrintCopy {
    /// Print copies not yet closed; the debug probe reports it (A9).
    private(set) static var openCount = 0

    private let coordinator = MarkdownWebRenderer.Coordinator()
    private let window: NSWindow
    let webView: MarkdownWebView
    /// The off-screen window the copy renders in; a printout without a panel runs for it.
    var hostWindow: NSWindow { window }
    private var renderedContinuation: CheckedContinuation<Void, Never>?
    private var hasRendered = false
    private var isClosed = false

    /// - Parameters:
    ///   - markdown: The file's text as the viewer has it when Print is pressed (A1).
    ///   - pageWidth: The printable width, so the copy lays out at the width it prints at.
    init(
        markdown: String,
        filePath: String,
        viewerTheme: MarkdownViewerTheme,
        fontSize: Double,
        fontFamily: String,
        pageWidth: CGFloat
    ) {
        let frame = NSRect(x: 0, y: 0, width: max(pageWidth, 200), height: 800)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Kept out of the Window menu, Mission Control and window cycling (review F127).
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        webView = MarkdownWebRenderer.makeWebView(coordinator: coordinator)
        webView.frame = frame
        let theme = MarkdownPrintSettings.webTheme(viewerTheme: viewerTheme)
        webView.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        window.contentView = webView
        window.orderBack(nil)
        Self.openCount += 1

        coordinator.bind(panelId: UUID(), workspaceId: UUID(), filePath: filePath)
        coordinator.webView = webView
        coordinator.onMarkdownRendered = { [weak self] in self?.markRendered() }
        coordinator.setFontSize(fontSize)
        coordinator.setFontFamily(fontFamily)
        coordinator.setMaxContentWidth(MarkdownPrintSettings.maxContentWidth)
        coordinator.loadShell(theme: theme, initialMarkdown: markdown)
    }

    /// Waits until the Markdown is on the page and every Mermaid diagram and chart has drawn
    /// or failed, or until `timeout`.
    ///
    /// - Returns: false when the time ran out first; the copy still prints what it has.
    func waitUntilRendered(timeout: Duration = MarkdownPrintSettings.renderTimeout) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        if !hasRendered {
            let timer = Task { @MainActor [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                self?.markRendered()
            }
            await withCheckedContinuation { renderedContinuation = $0 }
            timer.cancel()
        }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero, !isClosed else { return false }
        let milliseconds = Int(Double(remaining.components.seconds) * 1000
            + Double(remaining.components.attoseconds) / 1e15)
        let settled = try? await webView.callAsyncJavaScript(
            Self.diagramsSettledScript,
            arguments: ["timeoutMs": milliseconds],
            in: nil,
            contentWorld: .page
        )
        return (settled as? Bool) ?? false
    }

    /// The print operation for the copy, laid out across `printInfo`'s pages.
    func printOperation(printInfo: NSPrintInfo) -> NSPrintOperation {
        let operation = webView.printOperation(with: printInfo)
        // WebKit prints a blank page unless the operation's view has the web view's size.
        operation.view?.frame = webView.bounds
        return operation
    }

    /// Releases the web view and its window. Safe to call more than once.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        markRendered()
        coordinator.close()
        window.contentView = nil
        window.close()
        Self.openCount -= 1
    }

    private func markRendered() {
        hasRendered = true
        renderedContinuation?.resume()
        renderedContinuation = nil
    }

    /// Resolves true once every `.cmux-mermaid` and `.cmux-vega` block holds a drawing or an
    /// error box, watching the content for changes rather than checking on a timer.
    private static let diagramsSettledScript = """
    return await new Promise(function(resolve) {
      var content = document.getElementById('content');
      function settled() {
        return Array.prototype.every.call(
          document.querySelectorAll('.cmux-mermaid, .cmux-vega'),
          function(el) { return el.querySelector('svg, canvas, .cmux-render-error') !== null; }
        );
      }
      if (!content || settled()) { resolve(true); return; }
      var done = false;
      var observer = new MutationObserver(function() {
        if (!done && settled()) { done = true; observer.disconnect(); resolve(true); }
      });
      observer.observe(content, { subtree: true, childList: true });
      setTimeout(function() {
        if (!done) { done = true; observer.disconnect(); resolve(false); }
      }, timeoutMs);
    });
    """
}
