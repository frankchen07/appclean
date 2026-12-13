import AppKit
import Foundation

public struct DeletedApp: Equatable, Sendable {
    public var identity: AppIdentity
    /// Found in the Trash or uninstalled with appclean. A remembered app may only have moved to a drive
    /// that isn't plugged in, so memory never upgrades a tier; app-only roots stay ready as they are without it.
    public var confirmed: Bool
    /// appclean's exact uninstall time, or the first scan that found the app missing. A scan's date can be late,
    /// so writes between the deletion and that scan pass as the app's own: lenient, they stay in Review.
    public var goneSince: Date?
    /// The first scan that found the app missing, kept even when too late to trust as `goneSince`.
    public var noticedGone: Date?
    /// Newest write to the app's own ID-named entries: the last time it ran, as far as its files tell.
    public var lastActive: Date?

    public init(identity: AppIdentity, confirmed: Bool, goneSince: Date? = nil, noticedGone: Date? = nil) {
        self.identity = identity
        self.confirmed = confirmed
        self.goneSince = goneSince
        self.noticedGone = noticedGone
    }

    /// Writes after this can't be the app's own. Its files' last write stands in for an unknown deletion date,
    /// unless they changed after the app was noticed missing: then it still runs from somewhere.
    var inUseCutoff: Date? {
        if let goneSince { return goneSince }
        guard let lastActive, let noticedGone, lastActive < noticedGone else { return nil }
        return min(lastActive.addingTimeInterval(Self.quitSlack), noticedGone)
    }

    /// Files written while the app quits land shortly after its own last write.
    static let quitSlack: TimeInterval = 10 * 60
}

/// Everything on this Mac that could still own a leftover. Extra entries only ever block more, so
/// signatures are read without validation. A source that fails or looks too thin is recorded in
/// `degraded`, which demotes every leftover to review: a missing owner must never look like no owner.
/// All values are lowercased.
public struct OwnershipIndex: Sendable {
    /// Every installed bundle (apps, helpers, frameworks, XPC services, extensions).
    public var bundleIDs: Set<String>
    /// Installed .app bundles only; their vendor prefix ("com.docker") claims the whole namespace.
    public var appBundleIDs: Set<String>
    /// Display and executable names of installed apps; a plain-named folder matching one is still in use.
    public var appNames: Set<String>
    public var teamIDs: Set<String>
    public var appGroups: Set<String>
    /// Homebrew formula names without the "@version" suffix.
    public var formulae: Set<String>
    /// Globally installed npm package names; a scoped package ("@railway/cli") contributes its scope.
    public var npmPackages: Set<String>
    /// Command names that resolve to a real file in the usual bin folders; broken links don't count.
    public var commands: Set<String>
    public var loadedLabels: Set<String>
    public var running: Set<String>
    /// Anything written to since this date is still in use. nil skips the check.
    public var inUseSince: Date?
    /// Apps seen before (installed earlier, in the Trash, or uninstalled with appclean) that are installed nowhere now.
    public var deletedApps: [DeletedApp]
    public var degraded: [String]
    /// Problems that only cost evidence of deletion, never evidence of ownership.
    public var warnings: [String]
    /// LaunchServices fallback for apps Spotlight doesn't index.
    public var isRegisteredApp: @Sendable (String) -> Bool

    public init(bundleIDs: Set<String> = [], appBundleIDs: Set<String> = [], appNames: Set<String> = [],
                teamIDs: Set<String> = [], appGroups: Set<String> = [], formulae: Set<String> = [],
                npmPackages: Set<String> = [], commands: Set<String> = [], loadedLabels: Set<String> = [], running: Set<String> = [],
                inUseSince: Date? = nil, deletedApps: [DeletedApp] = [], degraded: [String] = [], warnings: [String] = [],
                isRegisteredApp: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.bundleIDs = bundleIDs
        self.appBundleIDs = appBundleIDs
        self.appNames = appNames
        self.teamIDs = teamIDs
        self.appGroups = appGroups
        self.formulae = formulae
        self.npmPackages = npmPackages
        self.commands = commands
        self.loadedLabels = loadedLabels
        self.running = running
        self.inUseSince = inUseSince
        self.deletedApps = deletedApps
        self.degraded = degraded
        self.warnings = warnings
        self.isRegisteredApp = isRegisteredApp
    }

    /// Bundles in the Trash don't count as installed: dragging an app there is exactly how leftovers appear.
    /// With `remember`, the installed apps are also saved to KnownApps; removal re-checks without saving.
    public static func current(context: CleanupContext, log: TransactionLog, remember: Bool = false) -> OwnershipIndex {
        let trash = context.home.appendingPathComponent(".Trash").path
        let mdfind = Subprocess.output("/usr/bin/mdfind", ["-attr", "kMDItemCFBundleIdentifier", "kMDItemCFBundleIdentifier == '*'"])
        let spotlight = parseMdfind(mdfind ?? "", trash: trash)
        let launchctl = Subprocess.output("/bin/launchctl", ["list"])
        let loadedLabels = parseLaunchctlList(launchctl ?? "")
        var degraded = degradation(spotlightCount: spotlight.all.count, launchdLabelCount: loadedLabels.count)

        let appRoots = context.appRoots + [URL(fileURLWithPath: "/System/Applications", isDirectory: true)]
        for root in appRoots where FileManager.default.fileExists(atPath: root.path)
            && !FileManager.default.isReadableFile(atPath: root.path) {
            degraded.append("couldn't list apps in \(root.path)")
        }
        let claims = installedClaims(appRoots: appRoots)
        var cellars: [String] = []
        for cellar in ["/opt/homebrew/Cellar", "/usr/local/Cellar"] where FileManager.default.fileExists(atPath: cellar) {
            do {
                cellars += try FileManager.default.contentsOfDirectory(atPath: cellar)
            } catch {
                degraded.append("couldn't list Homebrew packages in \(cellar): \(error.localizedDescription)")
            }
        }
        let nvm = context.home.appendingPathComponent(".nvm/versions/node").path
        let nodes = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).map { "\(nvm)/\($0)" }
        var npmPackages: [String] = []
        for modules in (["/opt/homebrew", "/usr/local"] + nodes).map({ "\($0)/lib/node_modules" })
        where FileManager.default.fileExists(atPath: modules) {
            do {
                npmPackages += try FileManager.default.contentsOfDirectory(atPath: modules)
            } catch {
                degraded.append("couldn't list npm packages in \(modules): \(error.localizedDescription)")
            }
        }
        var commands: [String] = []
        let homeBins = [".local/bin", "bin", ".cargo/bin", "go/bin", ".bun/bin"].map { context.home.appendingPathComponent($0).path }
        for bin in ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] + homeBins where FileManager.default.fileExists(atPath: bin) {
            do {
                commands += try FileManager.default.contentsOfDirectory(atPath: bin)
                    .filter { FileManager.default.fileExists(atPath: "\(bin)/\($0)") }
            } catch {
                degraded.append("couldn't list commands in \(bin): \(error.localizedDescription)")
            }
        }
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }
        let isRegisteredApp: @Sendable (String) -> Bool = { id in
            NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
                .contains { !PathValidator.isUnder($0.path, trash) }
        }
        let bundleIDs = spotlight.all.union(claims.bundleIDs)

        let trashed = trashedApps(home: context.home)
        var warnings = trashed.warning.map { [$0] } ?? []
        let known = KnownApps.default(log: log)
        var remembered: [KnownApp] = []
        do {
            remembered = try known.load()
        } catch {
            warnings.append("appclean's list of known apps was unreadable\(remember ? " and is being rebuilt" : ""): \(error.localizedDescription)")
        }
        if remember {
            do {
                remembered = try known.update(installed: claims.apps, elsewhere: bundleIDs)
            } catch {
                warnings.append("couldn't save appclean's list of known apps: \(error.localizedDescription)")
            }
        }
        return OwnershipIndex(
            bundleIDs: bundleIDs, appBundleIDs: spotlight.apps.union(claims.appBundleIDs), appNames: claims.appNames,
            teamIDs: claims.teamIDs, appGroups: claims.appGroups, formulae: formulaNames(cellars),
            npmPackages: npmPackageNames(npmPackages), commands: Set(commands.map { $0.lowercased() }), loadedLabels: loadedLabels, running: Set(running),
            inUseSince: Date().addingTimeInterval(-inUseWindow),
            deletedApps: LeftoverScanner.withLastActive(
                deletedApps(remembered: remembered, trashed: trashed.apps,
                            uninstalled: uninstalledApps(in: (try? log.readAll()) ?? []),
                            installed: bundleIDs, isRegisteredApp: isRegisteredApp),
                context: context),
            degraded: degraded, warnings: warnings, isRegisteredApp: isRegisteredApp
        )
    }

    /// The deleted app an entry most likely belonged to, by the same rules as uninstall matching.
    func deletedApp(matching entryName: String) -> (app: DeletedApp, evidence: MatchEvidence)? {
        deletedApps.compactMap { app in Matcher.match(entryName: entryName, app: app.identity).map { (app, $0) } }
            .max { $0.1.confidence < $1.1.confidence }
    }

    /// Without a dated reason, a write this recent means the entry is still in use.
    static let inUseWindow: TimeInterval = 7 * 86_400

    /// Merges the sources by bundle ID, keeping the richest identity. `uninstalled` maps bundle IDs of apps
    /// appclean moved to Trash to when it did; that exact time beats the date a scan noticed the app gone,
    /// unless a scan saw the app installed again after it. A scan's date is only kept when the app was seen
    /// within `inUseWindow` before, so the writes it lets pass never span more than the window itself does.
    /// Apple's own apps are left out: their data is shared with macOS.
    static func deletedApps(remembered: [KnownApp], trashed: [AppIdentity], uninstalled: [String: Date],
                            installed: Set<String>, isRegisteredApp: (String) -> Bool) -> [DeletedApp] {
        var byID: [String: DeletedApp] = [:]
        var lastSeen: [String: Date] = [:]
        for app in remembered {
            let id = app.identity.bundleID.lowercased()
            lastSeen[id] = app.lastSeen
            var goneSince: Date?
            if let gone = app.goneSince, let seen = app.lastSeen, gone.timeIntervalSince(seen) <= inUseWindow { goneSince = gone }
            byID[id] = DeletedApp(identity: app.identity, confirmed: false, goneSince: goneSince, noticedGone: app.goneSince)
        }
        for app in trashed {
            let id = app.bundleID.lowercased()
            byID[id] = DeletedApp(identity: app, confirmed: true, goneSince: byID[id]?.goneSince, noticedGone: byID[id]?.noticedGone)
        }
        for (id, date) in uninstalled {
            byID[id, default: DeletedApp(identity: AppIdentity(bundleID: id, name: id, executableName: nil, teamID: nil),
                                         confirmed: true)].confirmed = true
            if date > lastSeen[id] ?? .distantPast { byID[id]?.goneSince = date }
        }
        return byID.filter { id, _ in
            !installed.contains(id) && !LeftoverPolicy.isSharedNamespace(id) && !isRegisteredApp(id)
        }.sorted { $0.key < $1.key }.map(\.value)
    }

    /// Apps dragged to the Trash still carry their identity, but Spotlight doesn't index the Trash and
    /// macOS only lets processes with Full Disk Access list it.
    static func trashedApps(home: URL) -> (apps: [AppIdentity], warning: String?) {
        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        guard FileManager.default.fileExists(atPath: trash.path) else { return ([], nil) }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: trash.path)
        } catch {
            return ([], "couldn't look inside the Trash (\(error.localizedDescription)); with Full Disk Access appclean also recognizes apps deleted there before it first ran")
        }
        return (installedApps(appRoots: [trash]).compactMap(AppInfo.unverifiedIdentity), nil)
    }

    /// Spotlight lists thousands of bundles on any real Mac and launchd hundreds of jobs; far fewer means
    /// indexing is off or rebuilding, or launchctl ran outside the login session.
    static func degradation(spotlightCount: Int, launchdLabelCount: Int) -> [String] {
        var problems: [String] = []
        if spotlightCount < 200 {
            problems.append("Spotlight reported only \(spotlightCount) installed bundles (indexing off or rebuilding?)")
        }
        if launchdLabelCount == 0 { problems.append("couldn't list loaded background jobs") }
        return problems
    }

    struct InstalledClaims {
        var bundleIDs = Set<String>(), appBundleIDs = Set<String>(), appNames = Set<String>()
        var teamIDs = Set<String>(), appGroups = Set<String>()
        var apps: [AppIdentity] = []
    }

    /// Bundle IDs, names, team IDs and app groups of apps in the given roots (one folder deep) and of
    /// their helpers and extensions, which Spotlight doesn't index.
    static func installedClaims(appRoots: [URL]) -> InstalledClaims {
        var claims = InstalledClaims()
        for app in installedApps(appRoots: appRoots) {
            if let identity = AppInfo.unverifiedIdentity(of: app) {
                let id = identity.bundleID.lowercased()
                claims.bundleIDs.insert(id)
                claims.appBundleIDs.insert(id)
                claims.appNames.formUnion([identity.name, identity.executableName].compactMap { $0?.lowercased() })
                claims.apps.append(identity)
            }
            for bundle in [app] + AppInfo.embeddedBundles(in: app) {
                if bundle != app, let id = AppInfo.quickIdentity(of: bundle)?.bundleID?.lowercased() { claims.bundleIDs.insert(id) }
                let signing = AppInfo.signingClaims(of: bundle)
                if let team = signing.teamID { claims.teamIDs.insert(team.lowercased()) }
                claims.appGroups.formUnion(signing.appGroups.map { $0.lowercased() })
            }
        }
        return claims
    }

    /// Apps appclean itself moved to Trash: their leftovers are known orphans.
    static func uninstalledApps(in records: [TrashRecord]) -> [String: Date] {
        records.filter { $0.result == .trashed && $0.originalPath == $0.appPath }
            .reduce(into: [:]) { latest, record in
                let id = record.appBundleID.lowercased()
                latest[id] = max(latest[id] ?? record.timestamp, record.timestamp)
            }
    }

    static func parseMdfind(_ output: String, trash: String) -> (all: Set<String>, apps: Set<String>) {
        var all = Set<String>(), apps = Set<String>()
        for line in output.split(separator: "\n") {
            guard let range = line.range(of: "   kMDItemCFBundleIdentifier = ") else { continue }
            let path = String(line[..<range.lowerBound])
            let id = line[range.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
            guard !id.isEmpty, id != "(null)", !PathValidator.isUnder(path, trash) else { continue }
            all.insert(id)
            if path.hasSuffix(".app") { apps.insert(id) }
        }
        return (all, apps)
    }

    static func parseLaunchctlList(_ output: String) -> Set<String> {
        Set(output.split(separator: "\n").dropFirst().compactMap { line in
            line.split(separator: "\t", omittingEmptySubsequences: false).last.map { $0.lowercased() }
        })
    }

    static func formulaNames(_ entries: [String]) -> Set<String> {
        Set(entries.map(formulaName).filter { !$0.isEmpty })
    }

    static func formulaName(_ entry: String) -> String {
        String(entry.split(separator: "@", maxSplits: 1).first ?? "").lowercased()
    }

    static func npmPackageNames(_ entries: [String]) -> Set<String> {
        Set(entries.filter { !$0.hasPrefix(".") }.map { String($0.drop { $0 == "@" }).lowercased() })
    }

    private static func installedApps(appRoots: [URL]) -> [URL] {
        let fm = FileManager.default
        var apps: [URL] = []
        for root in appRoots {
            for entry in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                if entry.pathExtension == "app" {
                    apps.append(entry)
                } else if let nested = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                    apps += nested.filter { $0.pathExtension == "app" }
                }
            }
        }
        return apps
    }
}
