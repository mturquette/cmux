import XCTest
import AppKit
import PDFKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Printing a Markdown viewer: always light, from a copy that is never shown
/// (BACKLOG 20, roadmap item 7, R5 to R8; tests T3 and T4, A2 and A9).
@MainActor
final class MarkdownPrintTests: XCTestCase {
    // MARK: Routing

    func testAMarkdownViewerPrints() {
        XCTAssertEqual(PanePrintRouter.target(for: .markdown), .markdown)
    }

    // MARK: T3, the printout's theme

    func testEveryViewerThemePrintsWithTheLightPalette() {
        let light = MarkdownWebTheme.resolve(theme: .light, backgroundColor: .white)
        for theme in MarkdownViewerTheme.allCases {
            let printed = MarkdownPrintSettings.webTheme(viewerTheme: theme)
            XCTAssertFalse(printed.isDark, "\(theme)")
            XCTAssertEqual(printed, light, "\(theme)")
            XCTAssertEqual(printed.highlightStyleID, "hljs-light", "\(theme)")
        }
    }

    func testThePrintoutFillsThePageWidth() {
        XCTAssertEqual(MarkdownPrintSettings.maxContentWidth, MarkdownMaxWidthSettings.maximumCSSPixels)
    }

    // MARK: T4 and A9, a dark page printed

    func testADarkPagePrintsBlackOnWhiteWithItsDiagramAcrossPages() async throws {
        let paragraphs = (1...120).map { "Paragraph \($0) of the print check." }.joined(separator: "\n\n")
        let markdown = """
        # Print check

        ```swift
        let answer = 42
        ```

        ```mermaid
        graph TD
          Alpha --> Beta
        ```

        \(paragraphs)
        """
        let openBefore = MarkdownPrintCopy.openCount
        let copy = MarkdownPrintCopy(
            markdown: markdown,
            filePath: NSTemporaryDirectory() + "cmux-print-check.md",
            viewerTheme: .solarizedDark,
            fontSize: MarkdownFontSizeSettings.defaultPointSize,
            fontFamily: "",
            pageWidth: 468
        )
        XCTAssertEqual(MarkdownPrintCopy.openCount, openBefore + 1)
        let settled = await copy.waitUntilRendered(timeout: .seconds(20))
        XCTAssertTrue(settled, "the diagram did not finish drawing")

        // WebKit leaves page backgrounds out of a printout, so a white page alone proves
        // nothing; the copy's own text colour and diagram theme must be the light ones.
        let textColor = try await copy.webView.evaluateJavaScript(
            "getComputedStyle(document.getElementById('content')).color"
        ) as? String
        XCTAssertEqual(textColor, "rgb(31, 35, 40)", "the copy's text is not the light palette's")
        let diagramTheme = try await copy.webView.evaluateJavaScript(
            "var el = document.querySelector('.cmux-mermaid'); el ? el.getAttribute('data-theme') : null"
        ) as? String
        XCTAssertEqual(diagramTheme, "default", "the diagram was not drawn in its light theme")

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-md-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: output) }
        let printInfo = NSPrintInfo()
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = output
        let operation = copy.printOperation(printInfo: printInfo)
        let didPrint: Bool = await withCheckedContinuation { continuation in
            PanePrinter.run(operation, in: copy.hostWindow, showingPanel: false) {
                continuation.resume(returning: $0)
            }
        }
        XCTAssertTrue(didPrint)
        copy.close()
        XCTAssertEqual(MarkdownPrintCopy.openCount, openBefore)

        let printed = try XCTUnwrap(PDFDocument(url: output))
        XCTAssertGreaterThan(printed.pageCount, 1)
        let text = printed.string ?? ""
        XCTAssertTrue(text.contains("Print check"))
        XCTAssertTrue(text.contains("Alpha"), "the diagram's label is missing")
        XCTAssertFalse(text.contains("Alpha --> Beta"), "the diagram printed as its source")

        let page = try XCTUnwrap(printed.page(at: 0))
        let pixels = try bitmap(of: page)
        let corner = try XCTUnwrap(pixels.colorAt(x: 4, y: 4)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(corner.brightnessComponent, 0.95, "the page is not white")
        XCTAssertLessThan(darkestBrightness(in: pixels), 0.35, "no dark text on the page")
    }

    private func bitmap(of page: PDFPage) throws -> NSBitmapImageRep {
        let bounds = page.bounds(for: .mediaBox)
        let image = page.thumbnail(of: bounds.size, for: .mediaBox)
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        return NSBitmapImageRep(cgImage: cgImage)
    }

    private func darkestBrightness(in pixels: NSBitmapImageRep) -> CGFloat {
        var darkest: CGFloat = 1
        for y in stride(from: 0, to: pixels.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: pixels.pixelsWide, by: 2) {
                if let color = pixels.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                    darkest = min(darkest, color.brightnessComponent)
                }
            }
        }
        return darkest
    }
}
