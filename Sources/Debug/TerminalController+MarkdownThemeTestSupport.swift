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
                    return try await webView.evaluateJavaScript(markdownStyleProbeJS) as? String
                }
            }
        }
        return nil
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
      return JSON.stringify({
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
