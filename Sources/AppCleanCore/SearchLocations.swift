import Foundation

public enum SearchLocations {
    /// Current-user Library subdirectories that are scanned. Only direct children are ever candidates.
    /// Group Containers are shared between apps: discoverable, never removable.
    public static let relativePaths: [(path: String, removable: Bool)] = [
        ("Application Support", true),
        ("Caches", true),
        ("Preferences", true),
        ("Preferences/ByHost", true),
        ("Containers", true),
        ("Saved Application State", true),
        ("Logs", true),
        ("Cookies", true),
        ("HTTPStorages", true),
        ("WebKit", true),
        ("Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments", true),
        ("Group Containers", false),
    ]
}

public struct SearchRoot: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case library(removable: Bool)
        case applications
    }

    public var url: URL
    public var kind: Kind
}

/// Everything removal decisions depend on, injected so tests can use a fake home.
public struct CleanupContext: Sendable {
    public var home: URL
    public var uid: uid_t
    public var appRoots: [URL]
    public var includeNameMatches: Bool

    public init(home: URL, uid: uid_t, appRoots: [URL], includeNameMatches: Bool = false) {
        self.home = home
        self.uid = uid
        self.appRoots = appRoots
        self.includeNameMatches = includeNameMatches
    }

    public var roots: [SearchRoot] {
        let library = home.appendingPathComponent("Library", isDirectory: true)
        return SearchLocations.relativePaths.map {
            SearchRoot(url: library.appendingPathComponent($0.path, isDirectory: true), kind: .library(removable: $0.removable))
        } + appRoots.map { SearchRoot(url: $0, kind: .applications) }
    }

    /// Home comes from the password database rather than $HOME so the environment can't redirect it.
    public static func current(includeNameMatches: Bool = false) -> CleanupContext {
        let uid = getuid()
        var home = NSHomeDirectory()
        if let pw = getpwuid(uid), let dir = pw.pointee.pw_dir {
            home = String(cString: dir)
        }
        if let resolved = realpath(home, nil) {
            home = String(cString: resolved)
            free(resolved)
        }
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        return CleanupContext(
            home: homeURL,
            uid: uid,
            appRoots: [URL(fileURLWithPath: "/Applications", isDirectory: true),
                       homeURL.appendingPathComponent("Applications", isDirectory: true)],
            includeNameMatches: includeNameMatches
        )
    }
}
