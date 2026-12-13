import Foundation

/// A Library entry whose app may be gone. Without an app to vouch for it, the only authorization is
/// finding no owner anywhere (OwnershipIndex) plus the user's explicit check.
public struct Leftover: Codable, Equatable, Sendable {
    public enum Tier: String, Codable, Sendable {
        /// Unowned, in a place only apps write to: checked by default.
        case ready
        /// Unowned, but command-line tools write here too: unchecked until the user opts in.
        case review
        case blocked
    }

    public var path: String
    public var ownerID: String?
    public var tier: Tier
    public var reason: String
    public var identity: FileIdentity?
    public var sizeBytes: UInt64?
    public var modified: Date?
    /// The deleted app this entry most likely belonged to.
    public var appID: String? = nil
    public var appName: String? = nil
}

public struct LeftoverScan: Codable, Equatable, Sendable {
    public var candidates: [Leftover]
    public var warnings: [String]

    public var ready: [Leftover] { candidates.filter { $0.tier == .ready } }
    public var review: [Leftover] { candidates.filter { $0.tier == .review } }
    public var blocked: [Leftover] { candidates.filter { $0.tier == .blocked } }

    public var defaultDeselection: Set<String> { Set(review.map(\.path)) }

    /// Items of one tier grouped by the app they belonged to, largest group first.
    public func groups(_ tier: Leftover.Tier) -> [LeftoverGroup] {
        let grouped = Dictionary(grouping: candidates.filter { $0.tier == tier }, by: { $0.appID ?? $0.ownerID })
        return grouped.map { LeftoverGroup(key: $0.key, name: $0.value.lazy.compactMap(\.appName).first, items: $0.value) }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : ($0.key ?? "") < ($1.key ?? "") }
    }

    /// The user's unchecks that still apply after a rescan, so a rescan never re-checks anything.
    public func carryOver(deselected: Set<String>) -> Set<String> {
        deselected.intersection(candidates.map(\.path))
    }

    public func removalTargets(deselected: Set<String>) -> [RemovalTarget] {
        selected(deselected: deselected).compactMap { leftover in
            leftover.identity.map { RemovalTarget(path: leftover.path, identity: $0) }
        }
    }

    public func selectedBytes(deselected: Set<String>) -> UInt64 {
        selected(deselected: deselected).reduce(0) { $0 + ($1.sizeBytes ?? 0) }
    }

    private func selected(deselected: Set<String>) -> [Leftover] {
        candidates.filter { $0.tier != .blocked && $0.identity != nil && !deselected.contains($0.path) }
    }
}

public struct LeftoverGroup: Equatable, Sendable {
    /// Bundle ID of the deleted app, or the entry's owner ID when no deleted app matched.
    public var key: String?
    public var name: String?
    public var items: [Leftover]

    public var bytes: UInt64 { items.reduce(0) { $0 + ($1.sizeBytes ?? 0) } }
}

public enum LeftoverPolicy {
    public struct OwnerName: Equatable, Sendable {
        /// Reverse-DNS ID with any team/group prefix and file suffix removed.
        public var id: String
        /// The entry name without its file suffix, as an app-group entitlement would spell it.
        public var groupName: String
        public var teamID: String?
        public var isGroup: Bool
    }

    /// Roots where only app bundles create entries; anything else may belong to a command-line tool.
    /// Group folders and LaunchAgents are excluded on purpose: both are shared or written by non-apps.
    static let appOnlyRoots: Set<String> = ["Containers", "Saved Application State", "Application Scripts"]
    /// Namespaces that belong to macOS or are shared by many apps; never attributed to one app.
    static let sharedNamespaces = ["com.apple", "org.cups", "org.sparkle-project"]
    /// Accepted first components for two-part IDs ("md.obsidian"); longer IDs need no list.
    static let twoPartPrefixes: Set<String> = ["com", "org", "net", "io", "dev", "app", "co", "me", "md", "ch", "de"]

    private static let byHostSuffix = try! NSRegularExpression(
        pattern: "\\.[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.plist$"
    )
    private static let fileSuffixes = [".plist", ".savedstate", ".binarycookies", ".sfl2", ".sfl3"]
    /// Hidden home folders that are never one app's or hold logins, whatever a deleted app was called.
    static let homeDenied: Set<String> = [".trash", ".ssh", ".gnupg", ".config", ".local", ".cache", ".aws", ".kube", ".docker"]
    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_@")

    public static func ownerID(entryName: String) -> OwnerName? {
        var name = entryName.lowercased()
        if let match = byHostSuffix.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
           let range = Range(match.range, in: name) {
            name.removeSubrange(range)
        } else if let suffix = fileSuffixes.first(where: { name.hasSuffix($0) }) {
            name.removeLast(suffix.count)
        }
        var parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(allowed.contains) }) else { return nil }

        var teamID: String?
        if parts.count > 2, parts[0].count == 10,
           parts[0].contains(where: \.isNumber) || twoPartPrefixes.union(["group", "groups"]).contains(parts[1]) {
            teamID = parts.removeFirst()
        }
        var isGroup = false
        if parts.count > 2, parts[0] == "group" || parts[0] == "groups" {
            isGroup = true
            parts.removeFirst()
        }
        guard parts.count >= 3 || (parts.count == 2 && twoPartPrefixes.contains(parts[0])) else { return nil }
        return OwnerName(id: parts.joined(separator: "."), groupName: name, teamID: teamID, isGroup: isGroup)
    }

    static func isSharedNamespace(_ name: String) -> Bool {
        let dotted = "." + name.lowercased() + "."
        return sharedNamespaces.contains { dotted.contains("." + $0 + ".") }
    }

    public static func evaluate(path: String, index: OwnershipIndex, context: CleanupContext,
                                expectedIdentity: FileIdentity? = nil) -> Leftover {
        let name = URL(fileURLWithPath: path).lastPathComponent
        // A hidden home folder is named like its app with a leading dot, and only ever matched by that name.
        let inHome = URL(fileURLWithPath: path).deletingLastPathComponent().path == context.home.path
        let plainName = inHome && name.hasPrefix(".") ? String(name.dropFirst()) : name
        let owner = inHome ? nil : ownerID(entryName: name)
        let deleted = index.deletedApp(matching: plainName)
        let deletedOwner = deleted.flatMap { ownerID(entryName: $0.app.identity.bundleID) }
        let deletedName = deleted?.app.identity.name
        func result(_ tier: Leftover.Tier, _ reason: String, _ identity: FileIdentity? = nil) -> Leftover {
            var tier = tier, reason = reason
            let written = LeftoverScanner.lastWritten(path)
            // Ready items keep their tier, so cleanup right after a deletion still works. In Review a write after
            // the app was gone (or, with no such date, a recent one) means something unnamed still uses the entry.
            if tier == .review, let recent = index.inUseSince, let written,
               case let since = deleted?.app.inUseCutoff ?? recent, written >= since {
                tier = .blocked
                reason = "still being written to (changed after \(since.formatted(date: .abbreviated, time: .omitted)))"
            }
            return Leftover(path: path, ownerID: owner?.id ?? deletedOwner?.id, tier: tier, reason: reason, identity: identity,
                            modified: written, appID: deletedOwner?.id, appName: deletedName)
        }

        let accepted: PathCheck.Accepted
        switch PathValidator.check(path, context: context, roots: LeftoverScanner.roots(context),
                                   expectedIdentity: expectedIdentity) {
        case .blocked(let reason): return result(.blocked, reason)
        case .ok(let ok): accepted = ok
        }
        if PathValidator.isUnder(path, TransactionLog.default(home: context.home).url.deletingLastPathComponent().path) {
            return result(.blocked, "appclean's own history", accepted.identity)
        }
        let rootName = accepted.root.lastPathComponent
        if inHome {
            let lower = name.lowercased()
            guard name.hasPrefix(".") else { return result(.blocked, "only hidden folders in the home folder are checked", accepted.identity) }
            if homeDenied.contains(lower) || lower.hasPrefix(".zsh") || lower.hasPrefix(".bash") {
                return result(.blocked, "shared by many tools or holds logins", accepted.identity)
            }
        }
        guard let owner else {
            guard let deleted, let deletedOwner, rootName != "LaunchAgents" else {
                return result(.blocked, "name doesn't identify an app", accepted.identity)
            }
            let plain = plainName.lowercased()
            if index.appNames.contains(plain) {
                return result(.blocked, "an installed app is named \(plainName)", accepted.identity)
            }
            if index.formulae.contains(OwnershipIndex.formulaName(plain)) {
                return result(.blocked, "Homebrew formula \(plain) is installed", accepted.identity)
            }
            if index.npmPackages.contains(plain) {
                return result(.blocked, "npm package \(plain) is installed", accepted.identity)
            }
            if index.commands.contains(plain) {
                return result(.blocked, "command \(plain) is installed", accepted.identity)
            }
            if let reason = ownerBlock(deletedOwner, index: index) {
                return result(.blocked, reason, accepted.identity)
            }
            if !index.degraded.isEmpty {
                return result(.review, "no owner found, but the installed-app check was incomplete", accepted.identity)
            }
            let gone = deleted.app.confirmed ? "was deleted" : "is no longer installed"
            return result(.review, "named like \(deleted.app.identity.name), which \(gone); other tools may use the same name",
                          accepted.identity)
        }
        if isSharedNamespace(name) {
            return result(.blocked, "part of macOS or shared by many apps", accepted.identity)
        }
        if rootName == "LaunchAgents", let reason = launchAgentBlock(path: path, fileLabel: owner.groupName, index: index) {
            return result(.blocked, reason, accepted.identity)
        }
        if let reason = ownerBlock(owner, index: index) {
            return result(.blocked, reason, accepted.identity)
        }
        if !index.degraded.isEmpty {
            return result(.review, "no owner found, but the installed-app check was incomplete", accepted.identity)
        }
        if owner.isGroup {
            return result(.review, "no installed app claims this shared group folder", accepted.identity)
        }
        if let deleted, deleted.app.confirmed, deleted.evidence.confidence == .high {
            return result(.ready, "its app \(deleted.app.identity.name) was deleted", accepted.identity)
        }
        if appOnlyRoots.contains(rootName) {
            return result(.ready, "no installed app claims it", accepted.identity)
        }
        if let deletedName {
            return result(.review, "looks like \(deletedName)'s, which is no longer installed, but command-line tools also write here",
                          accepted.identity)
        }
        return result(.review, "no installed app claims it, but command-line tools also write here", accepted.identity)
    }

    private static func ownerBlock(_ owner: OwnerName, index: OwnershipIndex) -> String? {
        let id = owner.id
        let parts = id.split(separator: ".").map(String.init)
        if let app = related(id, parts, in: index.running) { return "\(app) is running" }
        if index.appGroups.contains(owner.groupName) { return "an installed app uses this app group" }
        if let team = owner.teamID, index.teamIDs.contains(team) {
            return "an app from developer team \(team.uppercased()) is installed"
        }
        if let bundle = related(id, parts, in: index.bundleIDs) { return "installed bundle \(bundle) owns it" }
        let vendor = parts.prefix(2).joined(separator: ".")
        if let sibling = index.appBundleIDs.first(where: { $0 == vendor || $0.hasPrefix(vendor + ".") }) {
            return "another \(vendor) app is installed (\(sibling))"
        }
        let formula = OwnershipIndex.formulaName(parts.first == "homebrew" ? parts[parts.count - 1] : parts[1])
        if index.formulae.contains(formula) { return "Homebrew formula \(formula) is installed" }
        if index.npmPackages.contains(parts[1]) { return "npm package \(parts[1]) is installed" }
        if index.appNames.contains(parts[1]) { return "an installed app is named \(parts[1])" }
        if index.isRegisteredApp(id) { return "macOS still knows an installed app \(id)" }
        return nil
    }

    /// The ID itself, any ancestor of it ("com.foo.app" for "com.foo.app.helper"), or any descendant.
    private static func related(_ id: String, _ parts: [String], in set: Set<String>) -> String? {
        for count in stride(from: parts.count, through: 2, by: -1) {
            let prefix = parts.prefix(count).joined(separator: ".")
            if set.contains(prefix) { return prefix }
        }
        return set.first { $0.hasPrefix(id + ".") }
    }

    /// Blocks unless the job is provably dead: not loaded under its file name or its Label, and its
    /// program is an absolute path that doesn't exist. Any doubt (unreadable, PATH lookup, EACCES) blocks.
    private static func launchAgentBlock(path: String, fileLabel: String, index: OwnershipIndex) -> String? {
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
        else { return "can't read which program the background job runs" }
        for label in [fileLabel, (plist["Label"] as? String)?.lowercased()].compactMap({ $0 })
        where index.loadedLabels.contains(label) {
            return "background job \(label) is loaded"
        }
        guard program.hasPrefix("/") else { return "can't tell where the job's program \(program) is" }
        var info = stat()
        if lstat(program, &info) == 0 { return "the background job's program still exists (\(program))" }
        guard errno == ENOENT else { return "can't check the job's program (\(String(cString: strerror(errno))))" }
        return nil
    }
}

/// Read-only: lists direct children of the leftover roots, never follows symlinks, never writes.
public enum LeftoverScanner {
    public static let relativePaths = SearchLocations.relativePaths.map(\.path) + ["Application Scripts", "LaunchAgents"]

    public static func roots(_ context: CleanupContext) -> [SearchRoot] {
        libraryRoots(context) + [SearchRoot(url: context.home, kind: .library(removable: true))]
    }

    private static func libraryRoots(_ context: CleanupContext) -> [SearchRoot] {
        let library = context.home.appendingPathComponent("Library", isDirectory: true)
        return relativePaths.map {
            SearchRoot(url: library.appendingPathComponent($0, isDirectory: true), kind: .library(removable: true))
        }
    }

    public static func scan(context: CleanupContext, index: OwnershipIndex) -> LeftoverScan {
        var warnings: [String] = []
        var candidates: [Leftover] = []
        for root in libraryRoots(context) {
            for name in Scanner.entries(of: root.url, warnings: &warnings).sorted()
            where !LeftoverPolicy.isSharedNamespace(name)
                && (LeftoverPolicy.ownerID(entryName: name) != nil || index.deletedApp(matching: name) != nil) {
                let path = root.url.appendingPathComponent(name).path
                var leftover = LeftoverPolicy.evaluate(path: path, index: index, context: context)
                leftover.sizeBytes = Scanner.allocatedSize(path)
                candidates.append(leftover)
            }
        }
        for name in Scanner.entries(of: context.home, warnings: &warnings).sorted()
        where name.hasPrefix(".") && index.deletedApp(matching: String(name.dropFirst())) != nil {
            let path = context.home.appendingPathComponent(name).path
            var leftover = LeftoverPolicy.evaluate(path: path, index: index, context: context)
            leftover.sizeBytes = Scanner.allocatedSize(path)
            candidates.append(leftover)
        }
        return LeftoverScan(candidates: candidates, warnings: index.degraded + index.warnings + warnings)
    }

    /// Fills in `lastActive` for apps whose deletion date isn't known, from entries only the app itself writes.
    static func withLastActive(_ apps: [DeletedApp], context: CleanupContext) -> [DeletedApp] {
        let pending = apps.indices.filter { apps[$0].goneSince == nil && apps[$0].noticedGone != nil }
        guard !pending.isEmpty else { return apps }
        var apps = apps
        var warnings: [String] = []
        for root in libraryRoots(context) {
            for name in Scanner.entries(of: root.url, warnings: &warnings) {
                for i in pending where Matcher.match(entryName: name, app: apps[i].identity)?.confidence == .high {
                    guard let written = lastWritten(root.url.appendingPathComponent(name).path) else { continue }
                    apps[i].lastActive = max(apps[i].lastActive ?? written, written)
                }
            }
        }
        return apps
    }

    /// Newest change to the entry or anything inside it; a folder's own date misses writes to files
    /// already in it. Symlinks aren't followed and unreadable parts are skipped.
    static func lastWritten(_ path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var newest = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard (info.st_mode & S_IFMT) == S_IFDIR, let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
        ) else { return newest }
        for case let url as URL in enumerator {
            if let date = try? url.resourceValues(forKeys: Set(keys)).contentModificationDate { newest = max(newest, date) }
        }
        return newest
    }
}
