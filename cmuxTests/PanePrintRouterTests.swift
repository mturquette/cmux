import XCTest
import AppKit
import PDFKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The Print command: which panes print, its shortcut, and the PDF preview's print operation
/// (BACKLOG 20, roadmap item 7, R1 to R4, R9 and R10; tests T1, T2 and T6).
@MainActor
final class PanePrintRouterTests: XCTestCase {
    // MARK: T1, which panes can print

    func testALoadedPDFPreviewPrints() {
        XCTAssertEqual(
            PanePrintRouter.target(for: .filePreview(mode: .pdf, isFileUnavailable: false, printablePDF: true)),
            .pdfPreview
        )
    }

    func testAPDFThatIsMissingUnloadedOrLockedDoesNotPrint() {
        XCTAssertNil(PanePrintRouter.target(for: .filePreview(mode: .pdf, isFileUnavailable: true, printablePDF: true)))
        XCTAssertNil(PanePrintRouter.target(for: .filePreview(mode: .pdf, isFileUnavailable: false, printablePDF: false)))
    }

    /// Q-X1 (a): a browser pane prints with the site's own print layout (R13).
    func testABrowserPanePrints() {
        XCTAssertEqual(PanePrintRouter.target(for: .browser), .browser)
    }

    func testOtherPreviewsTerminalsAndNoPaneDoNotPrint() {
        XCTAssertNil(PanePrintRouter.target(for: .filePreview(mode: .text, isFileUnavailable: false, printablePDF: false)))
        XCTAssertNil(PanePrintRouter.target(for: .filePreview(mode: .image, isFileUnavailable: false, printablePDF: false)))
        XCTAssertNil(PanePrintRouter.target(for: .other))
        XCTAssertNil(PanePrintRouter.target(for: nil))
    }

    // MARK: T2, the shortcut

    func testTheShortcutDefaultsToCommandOptionP() {
        let expected = StoredShortcut(key: "p", command: true, shift: false, option: true, control: false)
        XCTAssertEqual(KeyboardShortcutSettings.Action.printFocusedPane.defaultShortcut, expected)
        XCTAssertEqual(KeyboardShortcutSettings.Action.printFocusedPane.label, "Print…")
    }

    func testNoOtherDefaultShortcutIsCommandOptionP() {
        let print = KeyboardShortcutSettings.Action.printFocusedPane.defaultShortcut
        for action in KeyboardShortcutSettings.Action.allCases where action != .printFocusedPane {
            XCTAssertNotEqual(action.defaultShortcut, print, "\(action)")
        }
    }

    // MARK: T6, the PDF printout

    func testThePDFPrintoutHasEveryPageAndStartsOnTheFirstPageSize() throws {
        let document = try makeDocument(pageCount: 3, size: CGSize(width: 300, height: 500))
        document.page(at: 1)?.rotation = 90
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: output) }

        let printInfo = NSPrintInfo()
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = output
        let operation = try XCTUnwrap(PanePrinter.pdfOperation(for: document, printInfo: printInfo))
        XCTAssertEqual(operation.printInfo.paperSize, CGSize(width: 300, height: 500))
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        XCTAssertTrue(operation.run())

        let printed = try XCTUnwrap(PDFDocument(url: output))
        XCTAssertEqual(printed.pageCount, 3)
    }

    /// R9 (review F121): page 2, rotated in the preview, prints rotated. The source pages carry
    /// one wide bar; on the printed page 2 that bar stands upright.
    func testARotatedPagePrintsRotated() throws {
        let document = try makeDocument(pageCount: 3, size: CGSize(width: 300, height: 500))
        document.page(at: 1)?.rotation = 90
        let printed = try printToFile(document)
        XCTAssertEqual(printed.pageCount, 3)
        let upright = try darkBox(of: XCTUnwrap(printed.page(at: 0)))
        let rotated = try darkBox(of: XCTUnwrap(printed.page(at: 1)))
        XCTAssertGreaterThan(upright.width, upright.height, "page 1's bar should lie flat")
        XCTAssertGreaterThan(rotated.height, rotated.width, "page 2's bar should stand upright")
    }

    /// Review F122: a PDF that forbids printing is refused, as Preview refuses it.
    func testAPDFThatForbidsPrintingIsRefused() throws {
        let document = try makeDocument(pageCount: 1, size: CGSize(width: 300, height: 500), allowsPrinting: false)
        XCTAssertFalse(document.allowsPrinting)
        XCTAssertNil(PanePrinter.pdfOperation(for: document, printInfo: NSPrintInfo()))
    }

    /// A5: a 500-page PDF prints every page.
    func testALongPDFPrintsEveryPage() throws {
        let printed = try printToFile(makeDocument(pageCount: 500, size: CGSize(width: 300, height: 500)))
        XCTAssertEqual(printed.pageCount, 500)
    }

    /// A3: while a Markdown printout is being prepared for a window, a second request for that
    /// window is not started.
    func testOnlyOnePrintoutIsPreparedPerWindow() {
        let window = NSWindow()
        let other = NSWindow()
        XCTAssertTrue(PanePrinter.beginPreparing(window))
        XCTAssertFalse(PanePrinter.beginPreparing(window))
        XCTAssertTrue(PanePrinter.beginPreparing(other))
        PanePrinter.endPreparing(window)
        PanePrinter.endPreparing(other)
        XCTAssertTrue(PanePrinter.beginPreparing(window))
        PanePrinter.endPreparing(window)
    }

    /// A7: a window that is not a main window, such as Settings, has nothing to print.
    func testAWindowThatIsNotAMainWindowCannotPrint() throws {
        let app = try XCTUnwrap(AppDelegate.shared)
        XCTAssertNil(app.focusedPanePrintTarget(in: NSWindow()))
        XCTAssertNil(app.focusedPanePrintTarget(in: nil))
    }

    private func printToFile(_ document: PDFDocument) throws -> PDFDocument {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: output) }
        let printInfo = NSPrintInfo()
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = output
        let operation = try XCTUnwrap(PanePrinter.pdfOperation(for: document, printInfo: printInfo))
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        XCTAssertTrue(operation.run())
        let data = try Data(contentsOf: output)
        return try XCTUnwrap(PDFDocument(data: data))
    }

    /// The bounding box of the page's dark pixels, in bitmap pixels.
    private func darkBox(of page: PDFPage) throws -> CGRect {
        let size = page.bounds(for: .mediaBox).size
        let image = page.thumbnail(of: size, for: .mediaBox)
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let pixels = NSBitmapImageRep(cgImage: cgImage)
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<pixels.pixelsHigh {
            for x in 0..<pixels.pixelsWide {
                guard let color = pixels.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      color.brightnessComponent < 0.5 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        XCTAssertGreaterThanOrEqual(maxX, 0, "no dark pixels on the page")
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private func makeDocument(pageCount: Int, size: CGSize, allowsPrinting: Bool = true) throws -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        var info: [CFString: Any] = [:]
        if !allowsPrinting {
            info[kCGPDFContextOwnerPassword] = "owner"
            info[kCGPDFContextAllowsPrinting] = false
        }
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary))
        for index in 0..<pageCount {
            context.beginPDFPage(nil)
            context.setFillColor(NSColor.black.cgColor)
            context.fill(CGRect(x: 20, y: 20 + CGFloat(index % 10) * 30, width: 100, height: 20))
            context.endPDFPage()
        }
        context.closePDF()
        return try XCTUnwrap(PDFDocument(data: data as Data))
    }
}
