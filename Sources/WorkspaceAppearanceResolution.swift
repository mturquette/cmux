import AppKit
import CmuxFoundation
import Foundation

extension WorkspaceContentView {
    static func resolveGhosttyAppearanceConfig(
        reason: String = "unspecified",
        backgroundOverride: NSColor? = nil,
        loadConfig: () -> GhosttyConfig = {
            GhosttyConfig.loadForCmux(globalFontMagnificationPercent: GlobalFontMagnification.storedPercent)
        },
        defaultBackground: () -> NSColor = { GhosttyApp.shared.defaultBackgroundColor },
        defaultForeground: () -> NSColor = { GhosttyApp.shared.defaultForegroundColor },
        defaultCursor: () -> NSColor = { GhosttyApp.shared.defaultCursorColor },
        defaultCursorText: () -> NSColor = { GhosttyApp.shared.defaultCursorTextColor },
        defaultSelectionBackground: () -> NSColor = { GhosttyApp.shared.defaultSelectionBackground },
        defaultSelectionForeground: () -> NSColor = { GhosttyApp.shared.defaultSelectionForeground },
        defaultBackgroundOpacity: () -> Double = { GhosttyApp.shared.defaultBackgroundOpacity }
    ) -> GhosttyConfig {
        var next = loadConfig()
        let loadedBackgroundHex = next.backgroundColor.hexString()
        let loadedForegroundHex = next.foregroundColor.hexString()
        let resolvedBackground = backgroundOverride ?? defaultBackground()
        let defaultBackgroundHex = backgroundOverride == nil ? resolvedBackground.hexString() : "skipped"

        next.backgroundColor = resolvedBackground
        next.foregroundColor = defaultForeground()
        next.cursorColor = defaultCursor()
        next.cursorTextColor = defaultCursorText()
        next.selectionBackground = defaultSelectionBackground()
        next.selectionForeground = defaultSelectionForeground()
        next.backgroundOpacity = defaultBackgroundOpacity()

        if GhosttyApp.shared.backgroundLogEnabled {
            GhosttyApp.shared.logBackground(
                "theme resolve reason=\(reason) loadedBg=\(loadedBackgroundHex) loadedFg=\(loadedForegroundHex) overrideBg=\(backgroundOverride?.hexString() ?? "nil") defaultBg=\(defaultBackgroundHex) defaultFg=\(next.foregroundColor.hexString()) finalBg=\(next.backgroundColor.hexString()) finalFg=\(next.foregroundColor.hexString()) opacity=\(String(format: "%.3f", next.backgroundOpacity)) theme=\(next.theme ?? "nil")"
            )
        }
        return next
    }

    static func ghosttyAppearanceSignature(_ config: GhosttyConfig, usesHostLayerBackground: Bool) -> String {
        [
            config.backgroundColor.colorIdentity(includeAlpha: true),
            config.foregroundColor.colorIdentity(includeAlpha: true),
            config.cursorColor.colorIdentity(includeAlpha: true),
            config.cursorTextColor.colorIdentity(includeAlpha: true),
            config.selectionBackground.colorIdentity(includeAlpha: true),
            config.selectionForeground.colorIdentity(includeAlpha: true),
            String(format: "%.4f", config.backgroundOpacity),
            String(describing: config.backgroundBlur),
            String(format: "%.4f", config.surfaceTabBarFontSize),
            String(format: "%.4f", config.unfocusedSplitOpacity),
            config.unfocusedSplitFill?.colorIdentity(includeAlpha: true) ?? "nil",
            config.splitDividerColor?.colorIdentity(includeAlpha: true) ?? "nil",
            String(usesHostLayerBackground),
        ].joined(separator: "|")
    }
}
