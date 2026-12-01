import Foundation

enum AppBundleIconPersistencePolicy {
    private static let stableReleaseBundleIdentifier = "com.cmuxterm.app"
    private static let stableReleaseAppBundleName = "cmux.app"
    static let disablePersistenceArgument = "--cmux-disable-bundle-icon-persistence"
    static let disablePersistenceDefaultsKey = "cmuxDisableBundleIconPersistence"

    static func updateDisableDefault(defaults: UserDefaults, launchArguments: [String]) {
        defaults.set(
            launchArguments.contains(disablePersistenceArgument),
            forKey: disablePersistenceDefaultsKey
        )
    }

    /// The image the Dock tile plug-in shows for the App Icon setting `modeValue`, or nil for the
    /// bundle icon itself. `bundleIconHasAppearances` is true from macOS 26.
    static func dockTileImageName(
        modeValue: String?,
        isDarkAppearance: Bool = false,
        bundleIconHasAppearances: Bool = true
    ) -> String? {
        switch modeValue {
        case "light": return "AppIconLight"
        case "dark": return "AppIconDark"
        default:
            // Automatic: from macOS 26 the bundle icon has its own dark and tinted appearances;
            // before that it is light only, so the appearance picks the image.
            guard !bundleIconHasAppearances else { return nil }
            return isDarkAppearance ? "AppIconDark" : "AppIconLight"
        }
    }

    static func shouldPersist(
        bundleIdentifier: String?,
        appBundleLastPathComponent: String?,
        persistenceDisabled: Bool = false
    ) -> Bool {
        guard !persistenceDisabled else {
            return false
        }

        // Channel variants own their identity through build-time bundle metadata.
        // Persisted Finder icons would override that metadata and can leak into
        // packaged artifacts after CI smoke launches the app bundle.
        return bundleIdentifier == stableReleaseBundleIdentifier
            && appBundleLastPathComponent == stableReleaseAppBundleName
    }
}
