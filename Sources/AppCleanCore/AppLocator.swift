import Foundation

public enum AppLocatorError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case ambiguous(String, [String])

    public var description: String {
        switch self {
        case .notFound(let query): "no app found for \"\(query)\"; pass the full path to the .app"
        case .ambiguous(let query, let paths):
            "\"\(query)\" matches several apps; pass one path explicitly:\n" + paths.map { "  \($0)" }.joined(separator: "\n")
        }
    }
}

/// Resolves a CLI argument to exactly one .app bundle, or fails.
public enum AppLocator {
    public static func locate(_ query: String, appRoots: [URL],
                              spotlight: (String) -> [URL] = AppLocator.spotlightSearch) throws -> URL {
        if query.contains("/") || query.lowercased().hasSuffix(".app") {
            let url = URL(fileURLWithPath: query)
            guard FileManager.default.fileExists(atPath: url.path) else { throw AppLocatorError.notFound(query) }
            return url
        }

        var candidates: [URL] = []
        for root in appRoots {
            let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            candidates += entries.filter { $0.pathExtension == "app" }
        }
        candidates += spotlight(query)

        var seen = Set<String>()
        let matches = candidates
            .filter { seen.insert($0.path).inserted && isMatch($0, query) }
            .map(\.path)
            .sorted()
        guard let first = matches.first else { throw AppLocatorError.notFound(query) }
        guard matches.count == 1 else { throw AppLocatorError.ambiguous(query, matches) }
        return URL(fileURLWithPath: first)
    }

    static func isMatch(_ url: URL, _ query: String) -> Bool {
        let query = query.lowercased()
        if url.deletingPathExtension().lastPathComponent.lowercased() == query { return true }
        return AppInfo.quickIdentity(of: url)?.name.lowercased() == query
    }

    /// Other bundles in the Applications folders (top level, plus Spotlight for nested folders)
    /// that claim the app's bundle ID. Bundles elsewhere on disk (updater caches, Downloads) aren't
    /// counted: they can't be the selected app, and leftovers are only cleaned for apps in these roots.
    public static func otherInstalls(of app: AppInfo, appRoots: [URL],
                                     spotlight: (String, [URL]) -> [URL] = AppLocator.spotlightBundleIDSearch) -> [String] {
        var urls: [URL] = []
        for root in appRoots {
            let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            urls += entries.filter { $0.pathExtension == "app" }
        }
        urls += spotlight(app.identity.bundleID, appRoots)
        let bundleID = app.identity.bundleID.lowercased()
        let paths = urls.map(\.path).filter { path in
            path != app.url.path && appRoots.contains { PathValidator.isUnder(path, $0.path) }
                && AppInfo.quickIdentity(of: URL(fileURLWithPath: path))?.bundleID?.lowercased() == bundleID
        }
        return Array(Set(paths)).sorted()
    }

    static func spotlightQuery(for name: String) -> String {
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "kMDItemContentType == \"com.apple.application-bundle\" && "
            + "(kMDItemFSName == \"\(escaped).app\"c || kMDItemDisplayName == \"\(escaped)\"c)"
    }

    /// Spotlight may be disabled or stale; an empty result just falls back to the app-root listing.
    public static func spotlightSearch(_ name: String) -> [URL] {
        mdfind([spotlightQuery(for: name)])
    }

    public static func spotlightBundleIDSearch(_ bundleID: String, in roots: [URL]) -> [URL] {
        let escaped = bundleID.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return mdfind(roots.flatMap { ["-onlyin", $0.path] } + ["kMDItemCFBundleIdentifier == \"\(escaped)\"c"])
    }

    private static func mdfind(_ arguments: [String]) -> [URL] {
        (Subprocess.output("/usr/bin/mdfind", arguments) ?? "")
            .split(separator: "\n")
            .map { URL(fileURLWithPath: String($0)) }
    }
}
