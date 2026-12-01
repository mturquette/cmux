import AppKit
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Review F59: switching from Light or Dark back to Automatic puts the bundle icon back, checked
/// against the real `NSApplication` in the test host rather than a fake environment.
@MainActor
@Suite(.serialized)
struct AppIconLiveRestoreTests {
    /// The live environment, with launch treated as finished and no Dock tile notification.
    private func liveEnvironment() -> AppIconSettings.Environment {
        let live = AppIconSettings.Environment.live()
        return AppIconSettings.Environment(
            isApplicationFinishedLaunching: { true },
            imageForMode: live.imageForMode,
            setApplicationIconImage: live.setApplicationIconImage,
            notifyDockTilePlugin: {},
            bundleIconHasAppearances: { true },
            startAppearanceObservation: live.startAppearanceObservation,
            stopAppearanceObservation: live.stopAppearanceObservation
        )
    }

    @Test(arguments: [AppIconMode.light, .dark])
    func switchingFromAForcedImageToAutomaticPutsTheBundleIconBack(forced: AppIconMode) throws {
        let environment = liveEnvironment()
        defer { AppIconSettings.applyIcon(.automatic, environment: environment) }
        let forcedImage = try #require(environment.imageForMode(forced))

        let forcedData = try #require(forcedImage.tiffRepresentation)

        AppIconSettings.applyIcon(forced, environment: environment)
        #expect(NSApplication.shared.applicationIconImage?.tiffRepresentation == forcedData)

        AppIconSettings.applyIcon(.automatic, environment: environment)
        #expect(NSApplication.shared.applicationIconImage?.tiffRepresentation != forcedData)
    }
}
