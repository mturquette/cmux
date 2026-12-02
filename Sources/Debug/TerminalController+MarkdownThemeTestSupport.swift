#if DEBUG
import Foundation
import WebKit

extension TerminalController {
    /// `debug.markdown.style` (DEBUG only): the colours a Markdown viewer actually shows, read
    /// from the page's computed styles, so the live checks for `markdown.theme` (BACKLOG 19)
    /// assert what is drawn rather than what was asked for. Params: `path`, the viewer's file.
    /// Answers `found`, `page_background` (the first opaque background behind the text, or
    /// `transparent`), `text`, `link`, `code_background`, `highlight_sheets` (the enabled
    /// highlight.js sheets), and `dark` (whether the page is in its dark colour scheme).
    nonisolated func v2DebugMarkdownStyle(id: Any?, params: [String: Any]) -> String {
        guard let path = params["path"] as? String, !path.isEmpty else {
            return v2Error(id: id, code: "invalid_params", message: "path is required")
        }
        let wanted = (path as NSString).resolvingSymlinksInPath
        return v2VmCall(id: id, timeoutSeconds: 15) {
            guard let json = try await Self.markdownStyleJSON(forPath: wanted) else {
                return ["found": false]
            }
            guard let data = json.data(using: .utf8),
                  var object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                return ["found": true, "error": "probe returned no JSON"]
            }
            object["found"] = true
            return object
        }
    }

    /// The probe's JSON for the first Markdown viewer of `path` in any window, or `nil` when
    /// no viewer shows that file.
    @MainActor
    private static func markdownStyleJSON(forPath path: String) async throws -> String? {
        guard let app = AppDelegate.shared else { return nil }
        var managers = app.mainWindowContexts.values.map(\.tabManager)
        if let current = app.tabManager, !managers.contains(where: { $0 === current }) {
            managers.append(current)
        }
        for manager in managers {
            for workspace in manager.tabs {
                for panel in workspace.panels.values {
                    guard let markdown = panel as? MarkdownPanel,
                          (markdown.filePath as NSString).resolvingSymlinksInPath == path,
                          let webView = markdown.rendererSession.webView
                    else { continue }
                    guard let json = try await webView.evaluateJavaScript(markdownStyleProbeJS) as? String,
                          var object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
                    else { return nil }
                    // What WebKit paints past the page edges (overscroll) and before the shell
                    // loads (review F60).
                    object["under_page_background"] = hexColor(webView.underPageBackgroundColor)
                    object["layer_background"] = webView.layer?.backgroundColor
                        .flatMap { NSColor(cgColor: $0) }
                        .map(hexColor) ?? "none"
                    let data = try JSONSerialization.data(withJSONObject: object)
                    return String(data: data, encoding: .utf8)
                }
            }
        }
        return nil
    }

    /// `#rrggbb` for an opaque colour, `transparent` for a clear one, `#rrggbbaa` otherwise.
    @MainActor
    private static func hexColor(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "unknown" }
        if c.alphaComponent < 0.001 { return "transparent" }
        let rgb = String(format: "#%02x%02x%02x",
                         Int((c.redComponent * 255).rounded()),
                         Int((c.greenComponent * 255).rounded()),
                         Int((c.blueComponent * 255).rounded()))
        return c.alphaComponent > 0.999 ? rgb : rgb + String(format: "%02x", Int((c.alphaComponent * 255).rounded()))
    }

    private nonisolated static let markdownStyleProbeJS = """
    (function() {
      function effectiveBackground(el) {
        while (el) {
          var b = getComputedStyle(el).backgroundColor;
          if (b && b !== 'transparent' && b !== 'rgba(0, 0, 0, 0)') { return b; }
          el = el.parentElement;
        }
        return 'transparent';
      }
      var body = document.querySelector('.markdown-body') || document.getElementById('content');
      var link = document.querySelector('.markdown-body a');
      var pre = document.querySelector('.markdown-body pre');
      var ids = ['hljs-light', 'hljs-dark', 'hljs-solarized-light', 'hljs-solarized-dark'];
      var enabled = ids.filter(function(id) {
        var s = document.getElementById(id);
        return !!s && !s.disabled;
      });
      // The first Mermaid node's fill, and its brightness (0 to 255), so a check can tell
      // Mermaid's light theme from its dark one (review F62).
      var node = document.querySelector('.cmux-mermaid svg .node rect, .cmux-mermaid svg .node polygon, .cmux-mermaid svg .node path');
      var fill = node ? getComputedStyle(node).fill : null;
      var brightness = null;
      var m = fill && fill.match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)/);
      if (m) { brightness = Math.round((+m[1] + +m[2] + +m[3]) / 3); }
      return JSON.stringify({
        mermaid_fill: fill,
        mermaid_brightness: brightness,
        page_background: effectiveBackground(body),
        text: body ? getComputedStyle(body).color : null,
        link: link ? getComputedStyle(link).color : null,
        code_background: pre ? getComputedStyle(pre).backgroundColor : null,
        highlight_sheets: enabled,
        dark: window.matchMedia('(prefers-color-scheme: dark)').matches
      });
    })()
    """
}
#endif
