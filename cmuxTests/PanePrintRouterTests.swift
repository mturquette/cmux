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

    private func makeDocument(pageCount: Int, size: CGSize) throws -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for index in 0..<pageCount {
            context.beginPDFPage(nil)
            context.setFillColor(NSColor.black.cgColor)
            context.fill(CGRect(x: 20, y: 20 + CGFloat(index) * 30, width: 100, height: 20))
            context.endPDFPage()
        }
        context.closePDF()
        return try XCTUnwrap(PDFDocument(data: data as Data))
    }
}
