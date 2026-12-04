import XCTest

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The PDF preview's toolbar carries the open button that other previews show in their
/// header (BACKLOG 20, roadmap item 7, R11 and R12).
@MainActor
final class FilePreviewPDFChromeOpenButtonTests: XCTestCase {
    private let fileURL = URL(fileURLWithPath: "/tmp/cmux-pdf-open-button.pdf")

    func testEveryToolbarStyleShowsTheOpenButtonForAFileOnDisk() {
        for variant in FilePreviewPDFChromeStyleVariant.allCases {
            XCTAssertEqual(
                FilePreviewPDFZoomChromeView.trailingButtons(variant: variant, fileURL: fileURL),
                [.refresh, .share, .open],
                "\(variant)"
            )
        }
    }

    func testNoToolbarStyleShowsTheOpenButtonWithoutAFile() {
        for variant in FilePreviewPDFChromeStyleVariant.allCases {
            let buttons = FilePreviewPDFZoomChromeView.trailingButtons(variant: variant, fileURL: nil)
            XCTAssertFalse(buttons.contains(.open), "\(variant)")
            XCTAssertFalse(buttons.contains(.share), "\(variant)")
        }
    }

    func testTheControlGroupStyleKeepsRefreshWithoutAFile() {
        XCTAssertEqual(
            FilePreviewPDFZoomChromeView.trailingButtons(variant: .systemControlGroup, fileURL: nil),
            [.refresh]
        )
        XCTAssertEqual(
            FilePreviewPDFZoomChromeView.trailingButtons(variant: .plainToolbar, fileURL: nil),
            []
        )
    }

    /// The open button sits beside Share in the PDF toolbar, so it draws a different symbol
    /// (review F117). The header style keeps the symbol other previews use.
    func testTheToolbarOpenButtonDrawsAnotherSymbolThanShare() {
        XCTAssertNotEqual(FileExternalOpenMenuStyle.chrome.symbolName, FilePreviewPDFShareButton.symbolName)
        XCTAssertEqual(FileExternalOpenMenuStyle.header.symbolName, "square.and.arrow.up")
    }
}
