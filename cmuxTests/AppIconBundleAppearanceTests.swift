import AppKit
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The app icon follows the bundle icon in Automatic mode (BACKLOG 11, ICON-PLAN.md R4 to R6).
///
/// The bundle icon now carries light, dark and tinted appearances, and macOS picks among them
/// for Cmd-Tab, Finder, Spotlight and the Dock. In Automatic mode cmux therefore puts the bundle
/// icon back instead of swapping its own images, so every place shows the same artwork, including
/// the DEV band of dev builds. The Light and Dark settings still force their image.
@Suite(.serialized)
struct AppIconBundleAppearanceTests {
    private final class Harness {
        var applied: [String?] = []
        var startObservationCount = 0
        var stopObservationCount = 0
        var dockTileNotifications = 0

        lazy var environment = AppIconSettings.Environment(
            isApplicationFinishedLaunching: { true },
            imageForMode: { mode in
                guard let name = mode.imageName else { return nil }
                let image = NSImage(size: NSSize(width: 1, height: 1))
                _ = image.setName(name)
                return image
            },
            setApplicationIconImage: { [unowned self] image in
                self.applied.append(image?.name())
            },
            startAppearanceObservation: { [unowned self] in self.startObservationCount += 1 },
            stopAppearanceObservation: { [unowned self] in self.stopObservationCount += 1 },
            notifyDockTilePlugin: { [unowned self] in self.dockTileNotifications += 1 }
        )
    }

    // R4: Automatic puts the bundle icon back and swaps nothing at runtime.
    @Test func automaticRestoresTheBundleIcon() {
        let harness = Harness()

        AppIconSettings.applyIcon(.automatic, environment: harness.environment)

        #expect(harness.applied == [nil])
        #expect(harness.startObservationCount == 0)
        #expect(harness.dockTileNotifications == 1)
    }

    // R5, A4: Light and Dark still force their image, whatever the system appearance.
    @Test(arguments: [(AppIconMode.light, "AppIconLight"), (.dark, "AppIconDark")])
    func lightAndDarkForceTheirImage(mode: AppIconMode, image: String) {
        let harness = Harness()

        AppIconSettings.applyIcon(mode, environment: harness.environment)

        #expect(harness.applied == [image])
        #expect(harness.startObservationCount == 0)
    }

    // A2: going back from a forced image to Automatic restores the bundle icon.
    @Test func switchingBackToAutomaticRestoresTheBundleIcon() {
        let harness = Harness()

        AppIconSettings.applyIcon(.dark, environment: harness.environment)
        AppIconSettings.applyIcon(.automatic, environment: harness.environment)

        #expect(harness.applied == ["AppIconDark", nil])
        #expect(harness.startObservationCount == 0)
    }

    // R6, R8: the Dock tile plug-in shows the bundle icon in Automatic mode, and so leaves no
    // custom icon on the bundle; Light and Dark keep their image.
    @Test(arguments: [nil, "automatic", "unknown"] as [String?])
    func theDockTileShowsTheBundleIconInAutomaticMode(modeValue: String?) {
        #expect(AppBundleIconPersistencePolicy.dockTileImageName(modeValue: modeValue, isDarkAppearance: true) == nil)
        #expect(AppBundleIconPersistencePolicy.dockTileImageName(modeValue: modeValue, isDarkAppearance: false) == nil)
    }

    @Test(arguments: [("light", "AppIconLight"), ("dark", "AppIconDark")])
    func theDockTileKeepsAForcedImage(modeValue: String, image: String) {
        #expect(AppBundleIconPersistencePolicy.dockTileImageName(modeValue: modeValue, isDarkAppearance: true) == image)
        #expect(AppBundleIconPersistencePolicy.dockTileImageName(modeValue: modeValue, isDarkAppearance: false) == image)
    }
}
