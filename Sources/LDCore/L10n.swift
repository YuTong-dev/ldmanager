import Foundation

/// Controls localization of user-facing strings produced by `LDCore`.
///
/// Off by default so the `ldm` CLI, `LDManagerHelper`, and unit tests always
/// emit stable English output regardless of the host macOS locale.
/// The GUI app enables it at launch via `CoreLocalization.isEnabled = true`.
public enum CoreLocalization {
    private static let lock = NSLock()
    private static var _isEnabled = false
    private static var _preferredLocale: Locale?
    @TaskLocal private static var taskOverride: (enabled: Bool, locale: Locale?)?

    public static var isEnabled: Bool {
        get { taskOverride?.enabled ?? lock.withLock { _isEnabled } }
        set { lock.withLock { _isEnabled = newValue } }
    }

    /// Optional locale override (primarily for tests). When nil and `isEnabled` is true,
    /// the current system/app locale is used.
    public static var preferredLocale: Locale? {
        get {
            if let override = taskOverride { return override.locale }
            return lock.withLock { _preferredLocale }
        }
        set { lock.withLock { _preferredLocale = newValue } }
    }

    /// Runs `body` with a task-local localization override (safe under parallel tests).
    public static func with<T>(enabled: Bool, locale: Locale? = nil, _ body: () throws -> T) rethrows -> T {
        try $taskOverride.withValue((enabled, locale), operation: body)
    }

    private final class BundleToken {}

    /// Safely locates the SwiftPM resource bundle without ever crashing if a standalone
    /// binary (`ldm`, `LDManagerHelper`) runs without a sidecar `.bundle`.
    static let resourceBundle: Bundle? = {
        let bundleName = "LDManager_LDCore.bundle"
        let tokenBundle = Bundle(for: BundleToken.self)
        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent(bundleName),
            Bundle.main.bundleURL.appendingPathComponent(bundleName),
            tokenBundle.resourceURL?.appendingPathComponent(bundleName),
            tokenBundle.bundleURL.appendingPathComponent(bundleName),
            tokenBundle.bundleURL.deletingLastPathComponent().appendingPathComponent(bundleName),
            Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent(bundleName),
        ]
        for case let url? in candidates {
            if let b = Bundle(url: url) { return b }
        }
        return nil
    }()

    /// Resolves a specific `.lproj` sub-bundle inside `resourceBundle` for an explicit locale.
    private static func localizedBundle(for identifier: String) -> Bundle? {
        guard let root = resourceBundle else { return nil }
        let matched = Bundle.preferredLocalizations(from: root.localizations, forPreferences: [identifier])
        for lang in matched + [identifier] {
            if let path = root.path(forResource: lang, ofType: "lproj"), let b = Bundle(path: path) {
                return b
            }
        }
        return nil
    }

    /// Bundle to pass to `String(localized:bundle:locale:)`.
    /// Note: Foundation chooses the `.lproj` table from `bundle` (not `locale`), so when
    /// disabled we return `en.lproj` (or a bundle without translations) to guarantee English
    /// even on non-English macOS systems, and when `preferredLocale` is set we return its `.lproj`.
    static var bundle: Bundle {
        guard isEnabled else {
            return localizedBundle(for: "en") ?? .main
        }
        if let override = preferredLocale {
            return localizedBundle(for: override.identifier) ?? resourceBundle ?? .main
        }
        return resourceBundle ?? .main
    }

    /// Locale to pass to `String(localized:bundle:locale:)` for number/date formatting.
    static var locale: Locale {
        if let override = taskOverride {
            if let loc = override.locale { return loc }
            return override.enabled ? .autoupdatingCurrent : Locale(identifier: "en")
        }
        return lock.withLock {
            if let override = _preferredLocale { return override }
            if _isEnabled { return .autoupdatingCurrent }
            return Locale(identifier: "en")
        }
    }

    /// True when currently rendering in a non-English language.
    public static var isNonEnglish: Bool {
        guard isEnabled else { return false }
        if let override = preferredLocale {
            return override.language.languageCode?.identifier != "en"
        }
        guard let root = resourceBundle else { return false }
        return root.preferredLocalizations.first?.hasPrefix("en") == false
    }
}
