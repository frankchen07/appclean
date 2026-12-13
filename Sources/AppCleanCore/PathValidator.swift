import Foundation

public enum PathCheck: Equatable, Sendable {
    public struct Accepted: Equatable, Sendable {
        public var root: URL
        public var rootKind: SearchRoot.Kind
        public var identity: FileIdentity
    }

    case ok(Accepted)
    case blocked(String)

    public var blockReason: String? {
        if case .blocked(let reason) = self { return reason }
        return nil
    }
}

/// Path-level eligibility. Works on raw path strings: URL standardization rewrites /private/var to /var
/// and resolves components, which would hide exactly what this needs to see.
public enum PathValidator {
    public static let deniedPrefixes = [
        "/System", "/bin", "/sbin", "/usr", "/etc", "/var", "/private/etc", "/private/var/db",
        "/Library/Apple", "/Library/Extensions", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools",
        "/Library",
    ]

    public static func check(_ path: String, context: CleanupContext, roots: [SearchRoot]? = nil,
                             expectedIdentity: FileIdentity? = nil) -> PathCheck {
        guard path.hasPrefix("/") else { return .blocked("path is not absolute") }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard !components.isEmpty, !components.contains(where: { $0.isEmpty }) else {
            return .blocked("path has empty components")
        }
        if components.contains(where: { $0 == "." || $0 == ".." }) {
            return .blocked("path contains '.' or '..' components")
        }

        let home = context.home.path
        if let denied = deniedPrefixes.first(where: { isUnder(path, $0) }), !isUnder(path, home) {
            return .blocked("protected system location (\(denied))")
        }
        if isUnder(path, "/Users"), !isUnder(path, home) {
            return .blocked("inside another user's home")
        }

        let roots = roots ?? context.roots
        if roots.contains(where: { $0.url.path == path }) {
            return .blocked("is an approved search root itself, not an app-specific item")
        }
        let parent = String(path[..<path.lastIndex(of: "/")!])
        guard let root = roots.first(where: { $0.url.path == parent }) else {
            return .blocked("not a direct child of an approved cleanup root")
        }

        // lstat every component so a symlink anywhere in the chain is caught, not resolved.
        var prefix = ""
        var rootDevice: UInt64?
        var target = stat()
        for component in components {
            prefix += "/" + component
            var info = stat()
            guard lstat(prefix, &info) == 0 else { return .blocked("cannot stat \(prefix): \(String(cString: strerror(errno)))") }
            if (info.st_mode & S_IFMT) == S_IFLNK { return .blocked("symlink in path at \(prefix)") }
            if prefix == parent { rootDevice = UInt64(info.st_dev) }
            target = info
        }

        let identity = FileIdentity(device: UInt64(target.st_dev), inode: UInt64(target.st_ino))
        if rootDevice != identity.device {
            return .blocked("on a different filesystem than its root (mount point?)")
        }
        if target.st_uid != context.uid {
            return .blocked("not owned by the current user (uid \(target.st_uid))")
        }
        if let expectedIdentity, expectedIdentity != identity {
            return .blocked("file changed since scan (identity mismatch)")
        }
        return .ok(.init(root: root.url, rootKind: root.kind, identity: identity))
    }

    static func isUnder(_ path: String, _ prefix: String) -> Bool {
        path == prefix || path.hasPrefix(prefix.hasSuffix("/") ? prefix : prefix + "/")
    }
}
