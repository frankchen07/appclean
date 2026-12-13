import Foundation

public struct ScanResult: Codable, Equatable, Sendable {
    public var app: AppInfo
    public var candidates: [Candidate]
    public var warnings: [String]

    public var approved: [Candidate] { candidates.filter(\.decision.isApproved) }
    public var blocked: [Candidate] { candidates.filter { !$0.decision.isApproved } }

    /// Approved candidates minus the ones the user unchecked. Selection can only shrink the set;
    /// blocked candidates can never become targets.
    public func removalTargets(deselected: Set<String>) -> [RemovalTarget] {
        selected(deselected: deselected).compactMap { candidate in
            candidate.identity.map { RemovalTarget(path: candidate.path, identity: $0) }
        }
    }

    public func selectedBytes(deselected: Set<String>) -> UInt64 {
        selected(deselected: deselected).reduce(0) { $0 + ($1.sizeBytes ?? 0) }
    }

    /// The user's unchecks that still apply after a rescan, so a rescan never re-checks anything.
    public func carryOver(deselected: Set<String>) -> Set<String> {
        deselected.intersection(candidates.map(\.path))
    }

    private func selected(deselected: Set<String>) -> [Candidate] {
        approved.filter { !deselected.contains($0.path) && $0.identity != nil }
    }
}

/// Read-only: lists direct children of each search root, never follows symlinks, never writes.
public enum Scanner {
    public static func scan(app: AppInfo, context: CleanupContext,
                            spotlight: (String, [URL]) -> [URL] = AppLocator.spotlightBundleIDSearch) -> ScanResult {
        let duplicates = AppLocator.otherInstalls(of: app, appRoots: context.appRoots, spotlight: spotlight)
        var candidates = [candidate(at: app.url.path, app: app, context: context, duplicates: duplicates)]
        var warnings: [String] = []

        for root in context.roots where root.kind != .applications {
            for name in entries(of: root.url, warnings: &warnings).sorted() where Matcher.match(entryName: name, app: app.identity) != nil {
                candidates.append(candidate(at: root.url.appendingPathComponent(name).path, app: app, context: context, duplicates: duplicates))
            }
        }
        return ScanResult(app: app, candidates: candidates, warnings: warnings)
    }

    /// Names directly inside a root; empty if it doesn't exist, and a warning if it's a symlink or unreadable.
    static func entries(of root: URL, warnings: inout [String]) -> [String] {
        var info = stat()
        guard lstat(root.path, &info) == 0 else { return [] }
        if (info.st_mode & S_IFMT) == S_IFLNK {
            warnings.append("skipped \(root.path): it is a symlink")
            return []
        }
        do {
            return try FileManager.default.contentsOfDirectory(atPath: root.path)
        } catch {
            warnings.append("could not list \(root.path): \(error.localizedDescription)")
            return []
        }
    }

    static func candidate(at path: String, app: AppInfo, context: CleanupContext, duplicates: [String]) -> Candidate {
        let evaluation = SafetyPolicy.evaluate(path: path, app: app, context: context, duplicates: duplicates)
        return Candidate(path: path, identity: evaluation.identity, sizeBytes: allocatedSize(path),
                         evidence: evaluation.evidence, decision: evaluation.decision)
    }

    /// Allocated bytes; directories are summed without following symlinks. nil if unreadable.
    static func allocatedSize(_ path: String) -> UInt64? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var total = UInt64(info.st_blocks) * 512
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return total }
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: path, isDirectory: true), includingPropertiesForKeys: keys,
            options: [], errorHandler: { _, _ in true }
        ) else { return total }
        for case let url as URL in enumerator {
            total += UInt64((try? url.resourceValues(forKeys: Set(keys)).totalFileAllocatedSize) ?? 0)
        }
        return total
    }
}
