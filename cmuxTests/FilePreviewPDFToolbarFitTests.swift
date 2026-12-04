import AppKit
import XCTest

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The PDF toolbar in a narrow pane (BACKLOG 34, review F131): the row shrinks by moving
/// Refresh, Share and Open, then the rotate group, into one More menu.
@MainActor
final class FilePreviewPDFToolbarFitTests: XCTestCase {
    private let fileURL = URL(fileURLWithPath: "/tmp/cmux-pdf-toolbar-fit.pdf")
    private let allTrailing: [FilePreviewPDFZoomChromeView.TrailingButton] = [.refresh, .share, .open]

    func testAWidePaneShowsTheFullRow() {
        XCTAssertEqual(FilePreviewPDFToolbarFit.fit(availableWidth: 800, trailingCount: 3), .full)
        XCTAssertEqual(FilePreviewPDFToolbarFit.full.width(trailingCount: 3), 444)
    }

    /// The screenshot in BACKLOG 34: a 500-point pane with the thumbnail sidebar open.
    func testA500PointPaneWithTheSidebarFoldsTheTrailingButtons() {
        let content = 500 - FilePreviewPDFSizing.defaultSidebarWidth
        let available = FilePreviewPDFContainerView.toolbarAvailableWidth(contentWidth: content)
        let fit = FilePreviewPDFToolbarFit.fit(availableWidth: available, trailingCount: 3)
        XCTAssertNotEqual(fit, .full)
        XCTAssertLessThanOrEqual(fit.width(trailingCount: 3), max(available, FilePreviewPDFToolbarFit.actionsInMenu.width(trailingCount: 3)))
    }

    func testTheChosenRowNeverOverflowsUnlessNothingSmallerExists() {
        for count in 0...3 {
            for width in stride(from: CGFloat(0), through: 900, by: 5) {
                let fit = FilePreviewPDFToolbarFit.fit(availableWidth: width, trailingCount: count)
                XCTAssertTrue(
                    fit.width(trailingCount: count) <= width || fit == .actionsInMenu,
                    "width \(width), \(count) trailing: \(fit) needs \(fit.width(trailingCount: count))"
                )
                if fit != .full {
                    XCTAssertGreaterThan(FilePreviewPDFToolbarFit.full.width(trailingCount: count), width)
                }
            }
        }
    }

    func testEveryButtonIsInTheRowOrInTheMoreMenu() {
        for fit in FilePreviewPDFToolbarFit.allCases {
            let titles = menuTitles(fit)
            let row = fit.rowTrailingButtons(allTrailing)
            XCTAssertEqual(row.contains(.refresh) || titles.contains("Refresh"), true, "\(fit) Refresh")
            XCTAssertEqual(row.contains(.share) || titles.contains("Share"), true, "\(fit) Share")
            XCTAssertEqual(row.contains(.open) || titles.contains("Reveal in Finder"), true, "\(fit) Open")
            XCTAssertEqual(fit.showsRotateGroup || titles.contains("Rotate Left"), true, "\(fit) Rotate Left")
            XCTAssertEqual(fit.showsMoreButton(trailingCount: 3), !titles.isEmpty, "\(fit) More button")
        }
        XCTAssertEqual(menuTitles(.full), [])
        XCTAssertEqual(FilePreviewPDFToolbarFit.trailingInMenu.rowTrailingButtons(allTrailing), [])
        XCTAssertFalse(menuTitles(.trailingInMenu).contains("Rotate Left"))
    }

    func testMenuItemsRunTheirActions() throws {
        var ran: [String] = []
        let menu = FilePreviewPDFToolbarMoreMenu.makeMenu(
            fit: .actionsInMenu,
            trailing: allTrailing,
            fileURL: fileURL,
            actions: .init(
                zoomToFit: { ran.append("fit") },
                rotateLeft: { ran.append("left") },
                rotateRight: { ran.append("right") },
                refresh: { ran.append("refresh") },
                share: { ran.append("share") }
            )
        )
        for title in ["Zoom to Fit", "Rotate Left", "Rotate Right", "Refresh", "Share"] {
            let item = try XCTUnwrap(menu.items.first { $0.title == title }, title)
            let index = try XCTUnwrap(menu.items.firstIndex(of: item))
            menu.performActionForItem(at: index)
        }
        XCTAssertEqual(ran, ["fit", "left", "right", "refresh", "share"])
    }

    private func menuTitles(_ fit: FilePreviewPDFToolbarFit) -> [String] {
        FilePreviewPDFToolbarMoreMenu.makeMenu(
            fit: fit,
            trailing: allTrailing,
            fileURL: fileURL,
            actions: .init(zoomToFit: {}, rotateLeft: {}, rotateRight: {}, refresh: {}, share: {})
        ).items.filter { !$0.isSeparatorItem }.map(\.title)
    }
}
