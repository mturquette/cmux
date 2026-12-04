import AppKit

/// How much of the PDF preview's floating toolbar fits in its pane (BACKLOG 34, review F131).
///
/// The full row is 444 points wide. In a narrower pane, for example with the thumbnail sidebar
/// open, Refresh, Share and Open move into one More menu; narrower still, the Zoom to Fit and
/// rotate group joins them. The title beside the toolbar shrinks first.
enum FilePreviewPDFToolbarFit: Equatable, CaseIterable {
    /// Every button in the row.
    case full
    /// The zoom and rotate groups, then a More button holding the trailing buttons.
    case trailingInMenu
    /// The zoom group, then a More button holding the rotate group and the trailing buttons.
    case actionsInMenu

    /// One three-button group with its dividers.
    static let groupWidth: CGFloat = 116
    /// The space between groups and standalone buttons.
    static let spacing: CGFloat = 10
    /// A standalone button (Refresh, Share, Open, More).
    static let buttonWidth: CGFloat = 40
    /// The styles' own insets around the row, measured: the full row with three trailing
    /// buttons needs 444 points (review F125).
    static let insets: CGFloat = 52

    /// The toolbar's width at this fit, with `trailingCount` trailing buttons in a full row.
    func width(trailingCount: Int) -> CGFloat {
        let standalone = Self.spacing + Self.buttonWidth
        switch self {
        case .full:
            return Self.insets + 2 * Self.groupWidth + Self.spacing + CGFloat(trailingCount) * standalone
        case .trailingInMenu:
            return Self.insets + 2 * Self.groupWidth + Self.spacing + (trailingCount > 0 ? standalone : 0)
        case .actionsInMenu:
            return Self.insets + Self.groupWidth + standalone
        }
    }

    /// The widest fit no wider than `availableWidth`, or the narrowest when none is. `width`
    /// gives each fit's width; the pane passes the drawn row's measured width, and the
    /// estimate above is the default.
    static func fit(
        availableWidth: CGFloat,
        trailingCount: Int,
        width: (FilePreviewPDFToolbarFit) -> CGFloat? = { _ in nil }
    ) -> FilePreviewPDFToolbarFit {
        let candidates: [FilePreviewPDFToolbarFit] = trailingCount > 0 ? [.full, .trailingInMenu] : [.full]
        return candidates.first {
            (width($0) ?? $0.width(trailingCount: trailingCount)) <= availableWidth
        } ?? .actionsInMenu
    }

    /// Whether the row shows the Zoom to Fit and rotate group.
    var showsRotateGroup: Bool { self != .actionsInMenu }

    /// The trailing buttons the row itself shows.
    func rowTrailingButtons(_ trailing: [FilePreviewPDFZoomChromeView.TrailingButton]) -> [FilePreviewPDFZoomChromeView.TrailingButton] {
        self == .full ? trailing : []
    }

    /// Whether the row ends with a More button.
    func showsMoreButton(trailingCount: Int) -> Bool {
        switch self {
        case .full: return false
        case .trailingInMenu: return trailingCount > 0
        case .actionsInMenu: return true
        }
    }
}

/// The More menu of a PDF toolbar too narrow for every button (BACKLOG 34, review F131).
@MainActor
enum FilePreviewPDFToolbarMoreMenu {
    /// What the menu's items do.
    struct Actions {
        var zoomToFit: () -> Void
        var rotateLeft: () -> Void
        var rotateRight: () -> Void
        var refresh: () -> Void
        var share: () -> Void
    }

    /// The menu for `fit`: the rotate group when the row hides it, then the trailing buttons
    /// the row hides, with Open as its usual items ("Open in …", "Reveal in Finder", "Open With").
    static func makeMenu(
        fit: FilePreviewPDFToolbarFit,
        trailing: [FilePreviewPDFZoomChromeView.TrailingButton],
        fileURL: URL?,
        actions: Actions
    ) -> NSMenu {
        let menu = NSMenu(title: String(localized: "browser.moreActions", defaultValue: "More Actions"))
        menu.autoenablesItems = false
        if !fit.showsRotateGroup {
            menu.addItem(item(String(localized: "filePreview.pdf.zoomToFit", defaultValue: "Zoom to Fit"), actions.zoomToFit))
            menu.addItem(item(String(localized: "filePreview.pdf.rotateLeft", defaultValue: "Rotate Left"), actions.rotateLeft))
            menu.addItem(item(String(localized: "filePreview.pdf.rotateRight", defaultValue: "Rotate Right"), actions.rotateRight))
        }
        let hidden = trailing.filter { !fit.rowTrailingButtons(trailing).contains($0) }
        if !hidden.isEmpty, !menu.items.isEmpty { menu.addItem(.separator()) }
        for button in hidden {
            switch button {
            case .refresh:
                menu.addItem(item(String(localized: "filePreview.refresh", defaultValue: "Refresh"), actions.refresh))
            case .share:
                menu.addItem(item(String(localized: "filePreview.share", defaultValue: "Share"), actions.share))
            case .open:
                guard let fileURL else { continue }
                let applications = FileExternalOpenApplicationResolver.live.applications(for: fileURL)
                let primary = applications.first { $0.isDefault } ?? applications.first
                let open = FileExternalOpenMenuFactory.makeMenu(
                    fileURL: fileURL,
                    primaryApplication: primary,
                    otherApplications: applications.filter { $0.id != primary?.id }
                )
                menu.addItem(.separator())
                for openItem in open.items {
                    open.removeItem(openItem)
                    menu.addItem(openItem)
                }
            }
        }
        return menu
    }

    private static func item(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
        let target = FilePreviewPDFMenuActionTarget(action)
        let item = NSMenuItem(title: title, action: #selector(FilePreviewPDFMenuActionTarget.runAction(_:)), keyEquivalent: "")
        item.target = target
        // A menu item holds its target weakly; the represented object keeps it alive.
        item.representedObject = target
        return item
    }
}

/// Runs a closure for a menu item.
@MainActor
final class FilePreviewPDFMenuActionTarget: NSObject {
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    @objc func runAction(_ sender: NSMenuItem) {
        action()
    }
}
