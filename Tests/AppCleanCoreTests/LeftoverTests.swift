import Foundation
import Testing
@testable import AppCleanCore

private struct Home {
    let box: Sandbox

    init() throws {
        box = try Sandbox()
        try mkdir(box.library("Application Scripts"))
        try mkdir(box.library("LaunchAgents"))
    }

    var context: CleanupContext { box.context }

    @discardableResult
    func dir(_ rel: String) throws -> URL {
        let url = box.library(rel)
        try mkdir(url)
        return url
    }

    @discardableResult
    func file(_ rel: String) throws -> URL {
        let url = box.library(rel)
        try touch(url)
        return url
    }

    func agent(_ label: String, program: String) throws -> URL {
        let url = box.library("LaunchAgents/\(label).plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["Label": label, "ProgramArguments": [program]], format: .xml, options: 0)
        try data.write(to: url)
        return url
    }

    func evaluate(_ url: URL, _ index: OwnershipIndex = OwnershipIndex()) -> Leftover {
        LeftoverPolicy.evaluate(path: url.path, index: index, context: context)
    }
}

private let weekAgo = Date().addingTimeInterval(-7 * 86_400)

private func age(_ url: URL, recursive: Bool = true, to date: Date = Date(timeIntervalSince1970: 1_700_000_000)) throws {
    let old: [FileAttributeKey: Any] = [.modificationDate: date]
    if recursive, let children = FileManager.default.enumerator(atPath: url.path) {
        for case let child as String in children {
            try FileManager.default.setAttributes(old, ofItemAtPath: url.appendingPathComponent(child).path)
        }
    }
    try FileManager.default.setAttributes(old, ofItemAtPath: url.path)
}

@Suite struct LeftoverOwnerIDTests {
    @Test(arguments: [
        ("com.foo.bar", "com.foo.bar"),
        ("com.Foo.Bar.plist", "com.foo.bar"),
        ("com.foo.bar.savedState", "com.foo.bar"),
        ("com.foo.bar.binarycookies", "com.foo.bar"),
        ("com.foo.bar.01234567-89ab-cdef-0123-456789abcdef.plist", "com.foo.bar"),
        ("2BUA8C4S2C.com.agilebits", "com.agilebits"),
        ("group.com.facebook.family", "com.facebook.family"),
        ("md.obsidian", "md.obsidian"),
        ("homebrew.mxcl.tailscale.plist", "homebrew.mxcl.tailscale"),
        ("ABCDEFGHIJ.com.agilebits", "com.agilebits"),
        ("com.foo.bar.sfl3", "com.foo.bar"),
    ])
    func parsesReverseDNSNames(name: String, expected: String) {
        #expect(LeftoverPolicy.ownerID(entryName: name)?.id == expected)
    }

    @Test(arguments: ["Spotify", "copilot", "Google", "something.db", "Code Cache", ".DS_Store", "a..b.c"])
    func plainNamesProveNothing(name: String) {
        #expect(LeftoverPolicy.ownerID(entryName: name) == nil)
    }

    @Test func keepsTeamAndGroupMarkers() {
        let team = LeftoverPolicy.ownerID(entryName: "2BUA8C4S2C.com.agilebits")
        #expect(team?.teamID == "2bua8c4s2c")
        #expect(LeftoverPolicy.ownerID(entryName: "group.com.facebook.family")?.isGroup == true)
    }
}

@Suite struct LeftoverPolicyTests {
    @Test func unownedInAppOnlyRootIsReady() throws {
        let home = try Home()
        let leftover = home.evaluate(try home.dir("Containers/com.gone.app"))
        #expect(leftover.tier == .ready)
        #expect(leftover.ownerID == "com.gone.app")
        #expect(leftover.identity != nil)
    }

    @Test func unownedInMixedRootNeedsReview() throws {
        let home = try Home()
        #expect(home.evaluate(try home.dir("Caches/com.vercel.cli")).tier == .review)
        #expect(home.evaluate(try home.file("Preferences/com.qtproject.plist")).tier == .review)
    }

    @Test func appUninstalledByAppcleanIsReadyEvenInMixedRoot() throws {
        let home = try Home()
        let index = OwnershipIndex(deletedApps: OwnershipIndex.deletedApps(
            remembered: [], trashed: [], uninstalled: ["com.gone.app": Date()], installed: [], isRegisteredApp: { _ in false }))
        #expect(home.evaluate(try home.dir("Caches/com.gone.app"), index).tier == .ready)
    }

    @Test func unclaimedGroupContainerNeedsReview() throws {
        let home = try Home()
        #expect(home.evaluate(try home.dir("Group Containers/group.com.facebook.family")).tier == .review)
        #expect(home.evaluate(try home.dir("Application Scripts/group.com.facebook.family")).tier == .review)
    }

    @Test func degradedIndexNeverMarksReady() throws {
        let home = try Home()
        let index = OwnershipIndex(degraded: ["Spotlight returned too few apps"])
        #expect(home.evaluate(try home.dir("Containers/com.gone.app"), index).tier == .review)
    }

    @Test func runningRelativeOfOwnerBlocks() throws {
        let home = try Home()
        let index = OwnershipIndex(running: ["com.foo.app"])
        #expect(home.evaluate(try home.dir("Caches/com.foo.app.shipit"), index).tier == .blocked)
        #expect(home.evaluate(try home.dir("Caches/com.foo"), index).tier == .blocked)
    }

    @Test(arguments: [
        "Caches/com.docker.docker",          // installed exactly
        "Caches/com.docker.docker.helper",   // descendant of an installed ID
        "Caches/com.docker",                 // ancestor of an installed ID
        "Application Support/com.docker.install", // same vendor installed
    ])
    func installedOwnerBlocks(rel: String) throws {
        let home = try Home()
        let index = OwnershipIndex(bundleIDs: ["com.docker.docker"], appBundleIDs: ["com.docker.docker"])
        let leftover = home.evaluate(try home.dir(rel), index)
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("com.docker"))
    }

    @Test func embeddedFrameworkDoesNotClaimItsWholeVendor() throws {
        let home = try Home()
        let index = OwnershipIndex(bundleIDs: ["com.google.gtmsessionfetcher"])
        #expect(home.evaluate(try home.dir("Caches/com.google.chrome"), index).tier == .review)
    }

    @Test func teamPrefixedEntryOfInstalledDeveloperBlocks() throws {
        let home = try Home()
        let index = OwnershipIndex(teamIDs: ["2bua8c4s2c"])
        #expect(home.evaluate(try home.dir("Group Containers/2BUA8C4S2C.com.agilebits"), index).tier == .blocked)
    }

    @Test func groupClaimedByInstalledAppBlocks() throws {
        let home = try Home()
        let index = OwnershipIndex(appGroups: ["group.net.whatsapp.family"])
        let leftover = home.evaluate(try home.dir("Group Containers/group.net.whatsapp.family"), index)
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("app group"))
    }

    @Test(arguments: [
        "Caches/com.apple.Safari",
        "Group Containers/group.com.apple.notes",
        "Group Containers/243LU875E5.groups.com.apple.podcasts",
        "Preferences/systemgroup.com.apple.icloud.searchpartyd.sharedsettings.plist",
        "Preferences/org.cups.PrintingPrefs.plist",
        "Preferences/org.sparkle-project.Sparkle.Autoupdate.plist",
    ])
    func systemAndSharedNamespacesBlock(rel: String) throws {
        let home = try Home()
        let url = rel.hasSuffix(".plist") ? try home.file(rel) : try home.dir(rel)
        #expect(home.evaluate(url).tier == .blocked)
    }

    @Test func homebrewFormulaOwnsItsVendor() throws {
        let home = try Home()
        let index = OwnershipIndex(formulae: ["python"])
        let leftover = home.evaluate(try home.dir("Caches/org.python.python"), index)
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("Homebrew"))
    }

    @Test func npmPackageOwnsItsVendor() throws {
        let home = try Home()
        let leftover = home.evaluate(try home.dir("Application Support/com.vercel.cli"), OwnershipIndex(npmPackages: ["vercel"]))
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("npm"))
    }

    @Test func installedAppNamedLikeTheVendorBlocks() throws {
        let home = try Home()
        // Discord.app is com.hnc.Discord, but its updater still writes under com.discord.discord.
        let shipIt = try home.file("Preferences/ByHost/com.discord.discord.ShipIt.FFA36CBB-7A9A-5DA7-A7BC-425DCB181BC5.plist")
        let leftover = home.evaluate(shipIt, OwnershipIndex(appNames: ["discord"]))
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("installed app is named discord"))
    }

    @Test func homebrewServiceAgentBlocksWhileFormulaInstalled() throws {
        let home = try Home()
        let agent = try home.agent("homebrew.mxcl.tailscale", program: "/nonexistent/tailscaled")
        #expect(home.evaluate(agent, OwnershipIndex(formulae: ["tailscale"])).tier == .blocked)
    }

    @Test func loadedLaunchAgentBlocks() throws {
        let home = try Home()
        let agent = try home.agent("com.frank.screenrecording-rename", program: "/nonexistent/rename")
        let leftover = home.evaluate(agent, OwnershipIndex(loadedLabels: ["com.frank.screenrecording-rename"]))
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("loaded"))
    }

    @Test func launchAgentWhoseProgramExistsBlocks() throws {
        let home = try Home()
        let agent = try home.agent("com.gone.agent", program: "/bin/sh")
        #expect(home.evaluate(agent).tier == .blocked)
    }

    @Test func deadLaunchAgentNeedsReview() throws {
        let home = try Home()
        let agent = try home.agent("com.gone.agent", program: "/nonexistent/agent")
        #expect(home.evaluate(agent).tier == .review)
    }

    @Test func versionedHomebrewServiceBlocks() throws {
        let home = try Home()
        let agent = try home.agent("homebrew.mxcl.postgresql@18", program: "/nonexistent/postgres")
        #expect(home.evaluate(agent, OwnershipIndex(formulae: ["postgresql"])).tier == .blocked)
    }

    @Test func loadedLabelIsReadFromThePlistNotTheFileName() throws {
        let home = try Home()
        let url = home.box.library("LaunchAgents/com.gone.renamed.plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["Label": "com.gone.real", "ProgramArguments": ["/nonexistent/x"]], format: .xml, options: 0)
        try data.write(to: url)
        #expect(home.evaluate(url, OwnershipIndex(loadedLabels: ["com.gone.real"])).tier == .blocked)
    }

    @Test(arguments: ["node", "~/bin/tool"])
    func launchAgentWithUnresolvableProgramBlocks(program: String) throws {
        let home = try Home()
        #expect(home.evaluate(try home.agent("com.gone.agent", program: program)).tier == .blocked)
    }

    @Test func launchAgentProgramWeCannotCheckBlocks() throws {
        let home = try Home()
        let locked = home.box.root.appendingPathComponent("locked")
        try touch(locked.appendingPathComponent("tool"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let agent = try home.agent("com.gone.agent", program: locked.appendingPathComponent("tool").path)
        #expect(home.evaluate(agent).tier == .blocked)
    }

    @Test func unreadableLaunchAgentBlocks() throws {
        let home = try Home()
        #expect(home.evaluate(try home.file("LaunchAgents/com.gone.agent.plist")).tier == .blocked)
    }

    @Test func runningOwnerBlocks() throws {
        let home = try Home()
        let index = OwnershipIndex(running: ["com.gone.app"])
        #expect(home.evaluate(try home.dir("Containers/com.gone.app"), index).tier == .blocked)
    }

    @Test func appKnownToLaunchServicesBlocks() throws {
        let home = try Home()
        let index = OwnershipIndex(isRegisteredApp: { $0 == "com.gone.app" })
        #expect(home.evaluate(try home.dir("Containers/com.gone.app"), index).tier == .blocked)
    }

    @Test func recentlyWrittenEntryInMixedRootBlocks() throws {
        let home = try Home()
        // Spotify's Branch SDK: the folder itself is old, only a file inside is fresh.
        let cache = try home.dir("Caches/io.branch.network.cache")
        try touch(cache.appendingPathComponent("Cache.db-wal"))
        try age(cache, recursive: false)
        let leftover = home.evaluate(cache, OwnershipIndex(inUseSince: weekAgo))
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("still being written"))
    }

    @Test func oldEntryOfRememberedAppStaysInReview() throws {
        let home = try Home()
        let webKit = try home.dir("WebKit/com.superduper.superwhisper")
        try touch(webKit.appendingPathComponent("WebsiteData/x"))
        try age(webKit)
        let superwhisper = DeletedApp(identity: AppIdentity(bundleID: "com.superduper.superwhisper", name: "superwhisper",
                                                            executableName: nil, teamID: nil), confirmed: false)
        let leftover = home.evaluate(webKit, OwnershipIndex(inUseSince: weekAgo, deletedApps: [superwhisper]))
        #expect(leftover.tier == .review)
        #expect(leftover.appName == "superwhisper")
    }

    @Test func recentWritesNeverBlockReadyItems() throws {
        let home = try Home()
        let gone = DeletedApp(identity: AppIdentity(bundleID: "com.gone.app", name: "GoneApp", executableName: nil, teamID: nil),
                              confirmed: true)
        let index = OwnershipIndex(inUseSince: weekAgo, deletedApps: [gone])
        #expect(home.evaluate(try home.dir("Containers/com.gone.other"), index).tier == .ready)
        #expect(home.evaluate(try home.dir("Caches/com.gone.app"), index).tier == .ready)
    }

    @Test(arguments: [
        ("Group Containers/group.com.gone.app", true),   // confirmed app, but a shared group folder
        ("Application Support/GoneApp", true),           // confirmed app, plain name
        ("Application Support/GoneApp", false),          // remembered app, plain name
        ("Caches/com.gone.app.foo", true),               // confirmed app, descendant ID
    ])
    func recentWritesBlockEveryOtherReviewItem(rel: String, confirmed: Bool) throws {
        let home = try Home()
        let gone = DeletedApp(identity: AppIdentity(bundleID: "com.gone.app", name: "GoneApp", executableName: nil, teamID: nil),
                              confirmed: confirmed)
        let leftover = home.evaluate(try home.dir(rel), OwnershipIndex(inUseSince: weekAgo, deletedApps: [gone]))
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("still being written"))
    }

    @Test func appFoundMissingTodayKeepsItsLastWeekInReview() throws {
        let home = try Home()
        let folder = try home.dir("Application Support/GoneApp")
        try touch(folder.appendingPathComponent("state"))
        try age(folder, to: Date().addingTimeInterval(-3 * 86_400))
        let gone = DeletedApp(identity: AppIdentity(bundleID: "com.gone.app", name: "GoneApp", executableName: nil, teamID: nil),
                              confirmed: false, goneSince: Date())
        #expect(home.evaluate(folder, OwnershipIndex(inUseSince: weekAgo, deletedApps: [gone])).tier == .review)
    }

    @Test func writesAfterTheAppWentMissingBlockEvenWhenOld() throws {
        let home = try Home()
        let folder = try home.dir("Application Support/GoneApp")
        try touch(folder.appendingPathComponent("state"))
        try age(folder, to: Date().addingTimeInterval(-10 * 86_400))
        let gone = DeletedApp(identity: AppIdentity(bundleID: "com.gone.app", name: "GoneApp", executableName: nil, teamID: nil),
                              confirmed: false, goneSince: Date().addingTimeInterval(-30 * 86_400))
        let leftover = home.evaluate(folder, OwnershipIndex(inUseSince: weekAgo, deletedApps: [gone]))
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("still being written"))
    }

    /// Cursor: last run Nov 22, first noticed missing a month after the last sighting, so no trusted goneSince.
    @Test func appsLastActivityIsTheCutoffWhenItsDeletionDateIsUnknown() throws {
        let home = try Home()
        let threeDaysAgo = Date().addingTimeInterval(-3 * 86_400)
        let folder = try home.dir("Application Support/GoneApp")
        try touch(folder.appendingPathComponent("state"))
        try age(folder, to: threeDaysAgo)
        let cache = try home.dir("Caches/com.gone.app")
        try age(cache, to: threeDaysAgo)
        var gone = DeletedApp(identity: AppIdentity(bundleID: "com.gone.app", name: "GoneApp", executableName: nil, teamID: nil),
                              confirmed: false, noticedGone: Date())
        gone.lastActive = threeDaysAgo
        let index = OwnershipIndex(inUseSince: weekAgo, deletedApps: [gone])
        #expect(home.evaluate(folder, index).tier == .review)
        #expect(home.evaluate(cache, index).tier == .review)
    }

    @Test func writesAfterTheAppsLastActivityBlock() throws {
        let home = try Home()
        let folder = try home.dir("Application Support/GoneApp")
        try touch(folder.appendingPathComponent("state"))
        try age(folder, to: Date().addingTimeInterval(-2 * 86_400))
        var gone = DeletedApp(identity: AppIdentity(bundleID: "com.gone.app", name: "GoneApp", executableName: nil, teamID: nil),
                              confirmed: false, noticedGone: Date())
        gone.lastActive = Date().addingTimeInterval(-20 * 86_400)
        let leftover = home.evaluate(folder, OwnershipIndex(inUseSince: weekAgo, deletedApps: [gone]))
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("still being written"))
    }

    @Test func lastActivityAfterTheAppWentMissingIsIgnored() throws {
        let home = try Home()
        let folder = try home.dir("Application Support/GoneApp")
        try touch(folder.appendingPathComponent("state"))
        try age(folder, to: Date().addingTimeInterval(-3 * 86_400))
        var gone = DeletedApp(identity: AppIdentity(bundleID: "com.gone.app", name: "GoneApp", executableName: nil, teamID: nil),
                              confirmed: false, noticedGone: Date().addingTimeInterval(-4 * 86_400))
        gone.lastActive = Date().addingTimeInterval(-3 * 86_400)
        #expect(home.evaluate(folder, OwnershipIndex(inUseSince: weekAgo, deletedApps: [gone])).tier == .blocked)
    }

    @Test func cutoffNeverPassesTheDateTheAppWasNoticedMissing() {
        let noticed = Date(timeIntervalSince1970: 1_700_000_000)
        var gone = DeletedApp(identity: AppIdentity(bundleID: "com.gone.app", name: "GoneApp", executableName: nil, teamID: nil),
                              confirmed: false, noticedGone: noticed)
        gone.lastActive = noticed.addingTimeInterval(-60)
        #expect(gone.inUseCutoff == noticed)
        gone.lastActive = noticed.addingTimeInterval(-3600)
        #expect(gone.inUseCutoff == noticed.addingTimeInterval(-3000))
    }

    @Test func lastActivityIsTheNewestWriteToTheAppsOwnIDNamedEntries() throws {
        let home = try Home()
        let threeDaysAgo = Date(timeIntervalSince1970: Date().addingTimeInterval(-3 * 86_400).timeIntervalSince1970.rounded(.down))
        try age(try home.dir("Caches/com.gone.app"), to: threeDaysAgo)
        try age(try home.file("Preferences/com.gone.app.plist"), to: threeDaysAgo.addingTimeInterval(-86_400))
        try home.dir("Application Support/GoneApp")
        try home.dir("Caches/com.gone.app.beta")
        let identity = AppIdentity(bundleID: "com.gone.app", name: "GoneApp", executableName: nil, teamID: nil)
        let unknown = DeletedApp(identity: identity, confirmed: false, noticedGone: Date())
        let dated = DeletedApp(identity: identity, confirmed: false, goneSince: Date(), noticedGone: Date())
        let apps = LeftoverScanner.withLastActive([unknown, dated], context: home.context)
        #expect(apps.map(\.lastActive) == [threeDaysAgo, nil])
    }

    @Test func pathRulesStillApply() throws {
        let home = try Home()
        let target = home.box.root.appendingPathComponent("elsewhere")
        try mkdir(target)
        let link = home.box.library("Caches/com.gone.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let leftover = home.evaluate(link)
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("symlink"))
        #expect(home.evaluate(home.box.library("Caches")).tier == .blocked)
    }
}

@Suite struct LeftoverScanTests {
    @Test func listsOnlyReverseDNSNonAppleEntries() throws {
        let home = try Home()
        try home.dir("Containers/com.gone.app")
        try home.dir("Caches/com.gone.cli")
        try home.dir("Caches/com.docker.docker")
        try home.dir("Caches/Spotify")
        try home.dir("Caches/com.apple.Safari")
        let scan = LeftoverScanner.scan(context: home.context,
                                        index: OwnershipIndex(bundleIDs: ["com.docker.docker"]))
        #expect(Set(scan.candidates.map(\.ownerID)) == ["com.gone.app", "com.gone.cli", "com.docker.docker"])
        #expect(scan.ready.map(\.ownerID) == ["com.gone.app"])
        #expect(scan.review.map(\.ownerID) == ["com.gone.cli"])
        #expect(scan.blocked.map(\.ownerID) == ["com.docker.docker"])
    }

    @Test func reviewItemsStartUnchecked() throws {
        let home = try Home()
        let ready = try home.dir("Containers/com.gone.app")
        let review = try home.dir("Caches/com.gone.cli")
        let scan = LeftoverScanner.scan(context: home.context, index: OwnershipIndex())
        #expect(scan.defaultDeselection == [review.path])
        #expect(scan.removalTargets(deselected: scan.defaultDeselection).map(\.path) == [ready.path])
        #expect(Set(scan.removalTargets(deselected: []).map(\.path)) == [ready.path, review.path])
    }

    @Test func blockedNeverBecomesATarget() throws {
        let home = try Home()
        try home.dir("Caches/com.docker.docker")
        let scan = LeftoverScanner.scan(context: home.context, index: OwnershipIndex(bundleIDs: ["com.docker.docker"]))
        #expect(scan.removalTargets(deselected: []).isEmpty)
    }

    @Test func groupsByOwnerLargestFirst() {
        func item(_ path: String, _ owner: String?, _ size: UInt64, _ tier: Leftover.Tier = .ready) -> Leftover {
            Leftover(path: path, ownerID: owner, tier: tier, reason: "", identity: nil, sizeBytes: size, modified: nil)
        }
        let scan = LeftoverScan(candidates: [item("/a", "com.small", 1), item("/b", "com.big", 5),
                                             item("/c", "com.small", 2), item("/d", "com.big", 9, .review)], warnings: [])
        let groups = scan.groups(.ready)
        #expect(groups.map(\.key) == ["com.big", "com.small"])
        #expect(groups.map { $0.items.map(\.path) } == [["/b"], ["/a", "/c"]])
        #expect(groups.map(\.bytes) == [5, 3])
    }

    @Test func modifiedIsTheNewestWriteInside() throws {
        let home = try Home()
        let cache = try home.dir("Caches/com.gone.cli")
        try touch(cache.appendingPathComponent("fresh"))
        try age(cache, recursive: false)
        let scan = LeftoverScanner.scan(context: home.context, index: OwnershipIndex())
        #expect(try #require(scan.candidates.first?.modified) >= weekAgo)
    }

    @Test func modifiedNeverLooksThroughASymlink() throws {
        let home = try Home()
        let target = home.box.root.appendingPathComponent("elsewhere")
        try touch(target.appendingPathComponent("fresh"))
        let link = home.box.library("Caches/com.gone.link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        var old = [timeval(tv_sec: 1_700_000_000, tv_usec: 0), timeval(tv_sec: 1_700_000_000, tv_usec: 0)]
        #expect(lutimes(link.path, &old) == 0)
        #expect(try #require(home.evaluate(link).modified) < weekAgo)
    }

    @Test func carryOverKeepsUnchecksForPathsStillPresent() throws {
        let home = try Home()
        let ready = try home.dir("Containers/com.gone.app")
        let scan = LeftoverScanner.scan(context: home.context, index: OwnershipIndex())
        #expect(scan.carryOver(deselected: [ready.path, "/gone"]) == [ready.path])
    }
}

@Suite struct LeftoverRemovalTests {
    private func remover(_ home: Home, trasher: FakeTrasher, index: OwnershipIndex = OwnershipIndex(),
                         uid: uid_t? = nil) -> (Remover, TransactionLog) {
        var context = home.context
        if let uid { context.uid = uid }
        let log = TransactionLog(url: home.box.root.appendingPathComponent("log/history.jsonl"))
        return (Remover(context: context, trasher: trasher, log: log, isRunning: { _ in false },
                        spotlight: { _, _ in [] }, ownership: { index }), log)
    }

    private func targets(_ home: Home, _ index: OwnershipIndex = OwnershipIndex()) -> [RemovalTarget] {
        let scan = LeftoverScanner.scan(context: home.context, index: index)
        return scan.removalTargets(deselected: scan.defaultDeselection)
    }

    @Test func trashesAndLogsWithoutAnAppPath() throws {
        let home = try Home()
        let container = try home.dir("Containers/com.gone.app")
        try home.dir("Caches/com.gone.cli")
        let trasher = FakeTrasher()
        let (remover, log) = remover(home, trasher: trasher)
        let records = try remover.removeLeftovers(targets: targets(home))
        #expect(trasher.trashed == [container.path])
        #expect(records.count == 1)
        #expect(records[0].result == .trashed)
        #expect(records[0].appPath == nil)
        #expect(records[0].appBundleID == "com.gone.app")
        #expect(records[0].action == "trash-leftover")
        #expect(try log.readAll() == records)
    }

    @Test func ownerInstalledAfterScanBlocks() throws {
        let home = try Home()
        try home.dir("Containers/com.gone.app")
        let scanned = targets(home)
        let trasher = FakeTrasher()
        let (remover, _) = remover(home, trasher: trasher, index: OwnershipIndex(bundleIDs: ["com.gone.app"]))
        let records = try remover.removeLeftovers(targets: scanned)
        #expect(trasher.trashed.isEmpty)
        #expect(records.map(\.result) == [.blocked])
    }

    @Test func incompleteIndexAtRemovalBlocksEverything() throws {
        let home = try Home()
        try home.dir("Saved Application State/com.gone.app.savedState")
        let scanned = targets(home)
        let trasher = FakeTrasher()
        let (remover, _) = remover(home, trasher: trasher, index: OwnershipIndex(degraded: ["Spotlight is off"]))
        let records = try remover.removeLeftovers(targets: scanned)
        #expect(trasher.trashed.isEmpty)
        #expect(records.map(\.result) == [.blocked])
        #expect(records[0].reason?.contains("Spotlight is off") == true)
    }

    @Test func subprocessTimesOut() {
        let start = Date()
        #expect(Subprocess.output("/bin/sleep", ["5"], timeout: 0.2) == nil)
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test func swappedTargetBlocks() throws {
        let home = try Home()
        let container = try home.dir("Containers/com.gone.app")
        let scanned = targets(home)
        try FileManager.default.moveItem(at: container, to: home.box.root.appendingPathComponent("moved"))
        try mkdir(container)
        let trasher = FakeTrasher()
        let records = try remover(home, trasher: trasher).0.removeLeftovers(targets: scanned)
        #expect(trasher.trashed.isEmpty)
        #expect(records[0].reason?.contains("changed since scan") == true)
    }

    @Test func forgedTargetOutsideLeftoverRootsBlocks() throws {
        let home = try Home()
        let trasher = FakeTrasher()
        let forged = RemovalTarget(path: "/etc/hosts", identity: FileIdentity(device: 0, inode: 0))
        let records = try remover(home, trasher: trasher).0.removeLeftovers(targets: [forged])
        #expect(trasher.trashed.isEmpty)
        #expect(records.map(\.result) == [.blocked])
    }

    @Test func unwritableLogStopsBeforeAnythingMoves() throws {
        let home = try Home()
        try home.dir("Containers/com.gone.app")
        let trasher = FakeTrasher()
        let (remover, log) = remover(home, trasher: trasher)
        try mkdir(log.url)
        #expect(throws: (any Error).self) { try remover.removeLeftovers(targets: targets(home)) }
        #expect(trasher.trashed.isEmpty)
    }

    @Test func refusesToRunAsRoot() throws {
        let home = try Home()
        try home.dir("Containers/com.gone.app")
        let trasher = FakeTrasher()
        #expect(throws: RemovalError.runningAsRoot) {
            try remover(home, trasher: trasher, uid: 0).0.removeLeftovers(targets: targets(home))
        }
    }

    @Test func oldLogRecordsWithAppPathStillDecode() throws {
        let line = #"{"action":"trash","appBundleID":"com.x","appPath":"/Applications/X.app","originalPath":"/a","result":"trashed","timestamp":"2026-10-01T00:00:00Z"}"#
        let url = try makeTempDir().appendingPathComponent("history.jsonl")
        try Data(line.utf8).write(to: url)
        #expect(try TransactionLog(url: url).readAll().first?.appPath == "/Applications/X.app")
    }
}

@Suite struct OwnershipIndexTests {
    @Test func uninstalledAppsComeFromTrashedAppBundlesInHistory() {
        let date = Date(timeIntervalSince1970: 0)
        let records = [
            TrashRecord(timestamp: date, appBundleID: "com.gone.app", appPath: "/Applications/Gone.app",
                        originalPath: "/Applications/Gone.app", trashedPath: "/t", action: "trash", result: .trashed, reason: nil),
            TrashRecord(timestamp: date, appBundleID: "com.kept.app", appPath: "/Applications/Kept.app",
                        originalPath: "/u/Library/Caches/com.kept.app", trashedPath: "/t", action: "trash", result: .trashed, reason: nil),
            TrashRecord(timestamp: date, appBundleID: "com.failed.app", appPath: "/Applications/Failed.app",
                        originalPath: "/Applications/Failed.app", trashedPath: nil, action: "trash", result: .failed, reason: "x"),
        ]
        #expect(OwnershipIndex.uninstalledApps(in: records) == ["com.gone.app": date])
    }

    @Test func parsesLaunchctlListLabels() {
        let output = "PID\tStatus\tLabel\n-\t0\tcom.apple.progressd\n13242\t0\thomebrew.mxcl.postgresql@18\n"
        #expect(OwnershipIndex.parseLaunchctlList(output) == ["com.apple.progressd", "homebrew.mxcl.postgresql@18"])
    }

    @Test func parsesMdfindBundleIDsAndIgnoresTrash() {
        let output = """
        /Applications/Docker.app   kMDItemCFBundleIdentifier = com.docker.docker
        /Applications/Docker.app/Contents/Frameworks/X.framework   kMDItemCFBundleIdentifier = com.docker.X
        /Users/u/.Trash/Gone.app   kMDItemCFBundleIdentifier = com.gone.app
        /Users/u/Library/Old/   kMDItemCFBundleIdentifier = (null)
        """
        let parsed = OwnershipIndex.parseMdfind(output, trash: "/Users/u/.Trash")
        #expect(parsed.all == ["com.docker.docker", "com.docker.x"])
        #expect(parsed.apps == ["com.docker.docker"])
    }

    @Test func embeddedHelpersAndTheirGroupsCountAsInstalled() throws {
        let root = try makeTempDir()
        try makeApp(in: root, fileName: "Docker.app", info: ["CFBundleIdentifier": "com.docker.docker"],
                    embedded: [("Frameworks/Docker Desktop.app", "com.electron.dockerdesktop")])
        try makeApp(in: root.appendingPathComponent("Utilities"), fileName: "Tool.app", info: ["CFBundleIdentifier": "com.nested.tool"])
        let claims = OwnershipIndex.installedClaims(appRoots: [root])
        #expect(claims.bundleIDs == ["com.docker.docker", "com.electron.dockerdesktop", "com.nested.tool"])
        #expect(claims.appBundleIDs == ["com.docker.docker", "com.nested.tool"])
    }

    @Test func thinSourcesAreReportedAsDegraded() {
        #expect(OwnershipIndex.degradation(spotlightCount: 5000, launchdLabelCount: 300).isEmpty)
        #expect(OwnershipIndex.degradation(spotlightCount: 12, launchdLabelCount: 300).count == 1)
        #expect(OwnershipIndex.degradation(spotlightCount: 5000, launchdLabelCount: 0).count == 1)
    }

    @Test func degradedSourcesBecomeScanWarnings() throws {
        let home = try Home()
        let scan = LeftoverScanner.scan(context: home.context, index: OwnershipIndex(degraded: ["Spotlight is off"]))
        #expect(scan.warnings.contains { $0.contains("Spotlight is off") })
    }

    @Test func formulaBaseNamesDropVersions() {
        #expect(OwnershipIndex.formulaNames(["python@3.14", "postgresql@18", "tailscale"]) == ["python", "postgresql", "tailscale"])
    }

    @Test func npmPackageNamesKeepScopesAndSkipHiddenEntries() {
        #expect(OwnershipIndex.npmPackageNames(["vercel", "@railway", ".bin", ".package-lock.json", "Playwright"])
            == ["vercel", "railway", "playwright"])
    }
}

@Suite struct DeletedAppTests {
    private static func identity(_ id: String, _ name: String, executable: String? = nil) -> AppIdentity {
        AppIdentity(bundleID: id, name: name, executableName: executable, teamID: nil)
    }
    /// In the Trash or uninstalled with appclean: proof the app is gone.
    private let gone = DeletedApp(identity: identity("com.gone.app", "GoneApp"), confirmed: true)
    /// Only remembered from an earlier scan: it may have moved to a drive that isn't plugged in.
    private let remembered = DeletedApp(identity: identity("com.gone.app", "GoneApp"), confirmed: false)

    @Test func exactIDOfConfirmedDeletedAppIsReadyEvenInMixedRoot() throws {
        let home = try Home()
        let index = OwnershipIndex(deletedApps: [gone])
        let cache = home.evaluate(try home.dir("Caches/com.gone.app"), index)
        #expect(cache.tier == .ready)
        #expect(cache.reason.contains("GoneApp"))
        #expect(home.evaluate(try home.file("Preferences/com.gone.app.plist"), index).tier == .ready)
    }

    @Test func rememberedAppAloneNeverMakesMixedRootsReady() throws {
        let home = try Home()
        let leftover = home.evaluate(try home.dir("Caches/com.gone.app"), OwnershipIndex(deletedApps: [remembered]))
        #expect(leftover.tier == .review)
        #expect(leftover.reason.contains("GoneApp"))
    }

    @Test func rememberedAppInAppOnlyRootFollowsTheUsualRule() throws {
        let home = try Home()
        let index = OwnershipIndex(deletedApps: [remembered])
        #expect(home.evaluate(try home.dir("Saved Application State/com.gone.app.savedState"), index).tier == .ready)
    }

    @Test func reasonOnlySaysDeletedWhenConfirmed() throws {
        let home = try Home()
        let folder = try home.dir("Application Support/GoneApp")
        #expect(home.evaluate(folder, OwnershipIndex(deletedApps: [gone])).reason.contains("was deleted"))
        #expect(home.evaluate(folder, OwnershipIndex(deletedApps: [remembered])).reason.contains("no longer installed"))
    }

    @Test func descendantOfDeletedAppStaysInReview() throws {
        let home = try Home()
        #expect(home.evaluate(try home.dir("Caches/com.gone.app.foo"), OwnershipIndex(deletedApps: [gone])).tier == .review)
    }

    @Test(arguments: [
        OwnershipIndex(appBundleIDs: ["com.gone.other"]),
        OwnershipIndex(formulae: ["gone"]),
        OwnershipIndex(running: ["com.gone.app"]),
        OwnershipIndex(isRegisteredApp: { $0 == "com.gone.app" }),
    ])
    func ownershipBeatsDeletedAppEvidence(base: OwnershipIndex) throws {
        let home = try Home()
        var index = base
        index.deletedApps = [gone]
        #expect(home.evaluate(try home.dir("Caches/com.gone.app"), index).tier == .blocked)
    }

    @Test func plainNameOfDeletedAppNeedsReview() throws {
        let home = try Home()
        let leftover = home.evaluate(try home.dir("Application Support/GoneApp"), OwnershipIndex(deletedApps: [gone]))
        #expect(leftover.tier == .review)
        #expect(leftover.ownerID == "com.gone.app")
        #expect(leftover.appName == "GoneApp")
        #expect(leftover.identity != nil)
    }

    @Test func plainNameWithoutADeletedAppIsBlocked() throws {
        let home = try Home()
        #expect(home.evaluate(try home.dir("Application Support/GoneApp")).tier == .blocked)
    }

    @Test(arguments: [
        OwnershipIndex(appNames: ["goneapp"]),            // an installed app uses the same name
        OwnershipIndex(formulae: ["goneapp"]),            // a Homebrew tool uses the same name
        OwnershipIndex(appBundleIDs: ["com.gone.other"]), // same vendor still installed
        OwnershipIndex(running: ["com.gone.app"]),
        OwnershipIndex(bundleIDs: ["com.gone.app"]),
    ])
    func plainNameBlocksWhenSomethingStillOwnsIt(base: OwnershipIndex) throws {
        let home = try Home()
        var index = base
        index.deletedApps = [gone]
        #expect(home.evaluate(try home.dir("Application Support/GoneApp"), index).tier == .blocked)
    }

    @Test func appcleansOwnDataIsNeverACandidate() throws {
        let home = try Home()
        let appclean = DeletedApp(identity: Self.identity("dev.frank.appclean", "appclean"), confirmed: true)
        let leftover = home.evaluate(try home.dir("Application Support/appclean"), OwnershipIndex(deletedApps: [appclean]))
        #expect(leftover.tier == .blocked)
    }

    @Test func plainNameInLaunchAgentsStaysBlocked() throws {
        let home = try Home()
        #expect(home.evaluate(try home.file("LaunchAgents/GoneApp"), OwnershipIndex(deletedApps: [gone])).tier == .blocked)
    }

    @Test func incompleteIndexKeepsDeletedAppMatchesInReview() throws {
        let home = try Home()
        let index = OwnershipIndex(deletedApps: [gone], degraded: ["Spotlight is off"])
        #expect(home.evaluate(try home.dir("Caches/com.gone.app"), index).tier == .review)
        #expect(home.evaluate(try home.dir("Application Support/GoneApp"), index).tier == .review)
    }

    @Test func deletedAppsGroupFolderStillNeedsReview() throws {
        let home = try Home()
        #expect(home.evaluate(try home.dir("Group Containers/group.com.gone.app"), OwnershipIndex(deletedApps: [gone])).tier == .review)
    }

    @Test func genericAppNamesNeverMatchPlainFolders() throws {
        let home = try Home()
        let generic = DeletedApp(identity: Self.identity("com.gone.data", "Data", executable: "app"), confirmed: true)
        #expect(home.evaluate(try home.dir("Application Support/Data"), OwnershipIndex(deletedApps: [generic])).tier == .blocked)
    }

    @Test func scanListsPlainNamesOnlyWhenADeletedAppMatches() throws {
        let home = try Home()
        try home.dir("Application Support/GoneApp")
        try home.dir("Application Support/Random")
        let scan = LeftoverScanner.scan(context: home.context, index: OwnershipIndex(deletedApps: [gone]))
        #expect(scan.candidates.map { URL(fileURLWithPath: $0.path).lastPathComponent } == ["GoneApp"])
    }

    @Test func entriesOfOneDeletedAppGroupTogether() throws {
        let home = try Home()
        try home.dir("Caches/com.gone.app")
        try home.dir("Caches/com.gone.app.shipit")
        try home.dir("Application Support/GoneApp")
        let scan = LeftoverScanner.scan(context: home.context, index: OwnershipIndex(deletedApps: [gone]))
        let groups = scan.groups(.ready) + scan.groups(.review)
        #expect(Set(groups.map(\.key)) == ["com.gone.app"])
        #expect(groups.allSatisfy { $0.name == "GoneApp" })
    }

    @Test func hiddenHomeFolderOfDeletedAppNeedsReview() throws {
        let home = try Home()
        let folder = home.box.home.appendingPathComponent(".goneapp")
        try touch(folder.appendingPathComponent("extensions/x"))
        try age(folder)
        let leftover = home.evaluate(folder, OwnershipIndex(inUseSince: weekAgo, deletedApps: [gone]))
        #expect(leftover.tier == .review)
        #expect(leftover.appName == "GoneApp")
    }

    @Test func hiddenHomeFolderBlocksWhenACommandOfThatNameIsInstalled() throws {
        let home = try Home()
        let folder = home.box.home.appendingPathComponent(".goneapp")
        try mkdir(folder)
        let leftover = home.evaluate(folder, OwnershipIndex(commands: ["goneapp"], deletedApps: [gone]))
        #expect(leftover.tier == .blocked)
        #expect(leftover.reason.contains("command"))
    }

    @Test func onlyHiddenHomeEntriesAreCandidates() throws {
        let home = try Home()
        let visible = home.box.home.appendingPathComponent("GoneApp")
        try mkdir(visible)
        #expect(home.evaluate(visible, OwnershipIndex(deletedApps: [gone])).reason.contains("only hidden folders"))
        for name in ["Trash", "Docker", "zshrc"] {
            let app = DeletedApp(identity: Self.identity("com.\(name.lowercased()).app", name), confirmed: true)
            let folder = home.box.home.appendingPathComponent(".\(name)")
            try mkdir(folder)
            let leftover = home.evaluate(folder, OwnershipIndex(deletedApps: [app]))
            #expect(leftover.tier == .blocked)
            #expect(leftover.reason.contains("shared"))
        }
    }

    @Test func scanListsHiddenHomeFoldersOnlyWhenADeletedAppMatches() throws {
        let home = try Home()
        for name in [".goneapp", ".random", "GoneApp"] { try mkdir(home.box.home.appendingPathComponent(name)) }
        let scan = LeftoverScanner.scan(context: home.context, index: OwnershipIndex(deletedApps: [gone]))
        #expect(scan.candidates.map { URL(fileURLWithPath: $0.path).lastPathComponent } == [".goneapp"])
    }

    @Test func recentDocumentsListOfDeletedAppIsFound() throws {
        let home = try Home()
        try home.file("Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/com.gone.app.sfl3")
        let scan = LeftoverScanner.scan(context: home.context, index: OwnershipIndex(deletedApps: [gone]))
        #expect(scan.candidates.map(\.ownerID) == ["com.gone.app"])
        #expect(scan.blocked.isEmpty)
    }

    @Test func deletedAppsMergeSourcesAndExcludeInstalledRegisteredAndApple() {
        let deleted = OwnershipIndex.deletedApps(
            remembered: [KnownApp(identity: Self.identity("com.gone.app", "Gone"), goneSince: Self.monday, lastSeen: Self.sunday),
                         KnownApp(identity: Self.identity("com.kept.app", "Kept")),
                         KnownApp(identity: Self.identity("com.apple.garageband10", "GarageBand")),
                         KnownApp(identity: Self.identity("com.reg.app", "Reg")),
                         KnownApp(identity: Self.identity("com.old.app", "Old"), goneSince: Self.monday)],
            trashed: [Self.identity("com.trash.app", "Trash")],
            uninstalled: ["com.old.app": Self.sunday, "com.history.app": Self.sunday],
            installed: ["com.kept.app"], isRegisteredApp: { $0 == "com.reg.app" })
        #expect(deleted.map(\.identity.bundleID) == ["com.gone.app", "com.history.app", "com.old.app", "com.trash.app"])
        #expect(deleted.map(\.confirmed) == [false, true, true, true])
        #expect(deleted.first { $0.identity.bundleID == "com.old.app" }?.identity.name == "Old")
        // appclean's own uninstall record is the exact deletion time, so it beats the date a scan noticed.
        #expect(deleted.map(\.goneSince) == [Self.monday, Self.sunday, Self.sunday, nil])
    }

    private static let sunday = Date(timeIntervalSince1970: 1_700_000_000)
    private static let monday = sunday.addingTimeInterval(86_400)

    /// goneSince only says when a scan noticed; without a sighting shortly before, the app may have left long ago.
    @Test func goneSinceIsOnlyTrustedRightAfterASighting() {
        let deleted = OwnershipIndex.deletedApps(
            remembered: [KnownApp(identity: Self.identity("com.a.app", "A"), goneSince: Self.monday, lastSeen: Self.sunday),
                         KnownApp(identity: Self.identity("com.b.app", "B"), goneSince: Self.monday),
                         KnownApp(identity: Self.identity("com.c.app", "C"), goneSince: Self.monday,
                                  lastSeen: Self.monday.addingTimeInterval(-60 * 86_400))],
            trashed: [Self.identity("com.a.app", "A")], uninstalled: [:], installed: [], isRegisteredApp: { _ in false })
        #expect(deleted.map(\.goneSince) == [Self.monday, nil, nil])
        #expect(deleted.map(\.noticedGone) == [Self.monday, Self.monday, Self.monday])
    }

    @Test func uninstallRecordOlderThanTheLastSightingIsStale() {
        let deleted = OwnershipIndex.deletedApps(
            remembered: [KnownApp(identity: Self.identity("com.a.app", "A"), goneSince: Self.monday, lastSeen: Self.sunday)],
            trashed: [], uninstalled: ["com.a.app": Self.sunday.addingTimeInterval(-30 * 86_400)],
            installed: [], isRegisteredApp: { _ in false })
        #expect(deleted.map(\.goneSince) == [Self.monday])
    }

    @Test func missingAppsGetAGoneSinceDateThatSticksUntilTheyReturn() throws {
        let store = KnownApps(url: try makeTempDir().appendingPathComponent("known-apps.json"))
        let a = Self.identity("com.a.app", "A"), b = Self.identity("com.b.app", "B")
        func goneSince() throws -> [Date?] { try store.load().map(\.goneSince) }
        _ = try store.update(installed: [a, b], now: Self.sunday)
        #expect(try goneSince() == [nil, nil])
        _ = try store.update(installed: [b], now: Self.monday)
        #expect(try goneSince() == [Self.monday, nil])
        #expect(try store.load().map(\.lastSeen) == [Self.sunday, Self.monday])
        _ = try store.update(installed: [b], now: Self.monday.addingTimeInterval(86_400))
        #expect(try goneSince() == [Self.monday, nil])
        _ = try store.update(installed: [a, b], now: Self.monday.addingTimeInterval(86_400))
        #expect(try goneSince() == [nil, nil])
    }

    @Test func appsInstalledOutsideTheScannedFoldersAreNotGone() throws {
        let store = KnownApps(url: try makeTempDir().appendingPathComponent("known-apps.json"))
        _ = try store.update(installed: [Self.identity("com.a.app", "A")], now: Self.sunday)
        #expect(try store.update(installed: [], now: Self.monday).map(\.goneSince) == [Self.monday])
        let back = try store.update(installed: [], elsewhere: ["com.a.app"], now: Self.monday.addingTimeInterval(60))
        #expect(back.map(\.goneSince) == [nil])
        #expect(back.map(\.lastSeen) == [Self.monday.addingTimeInterval(60)])
    }

    @Test func knownAppsFilesFromBeforeGoneSinceStillLoad() throws {
        let store = KnownApps(url: try makeTempDir().appendingPathComponent("known-apps.json"))
        try JSONEncoder().encode([Self.identity("com.a.app", "A")]).write(to: store.url)
        #expect(try store.load() == [KnownApp(identity: Self.identity("com.a.app", "A"))])
    }

    @Test func knownAppsAreRememberedAcrossScans() throws {
        let store = KnownApps(url: try makeTempDir().appendingPathComponent("appclean/known-apps.json"))
        #expect(try store.load().isEmpty)
        #expect(try store.update(installed: [Self.identity("com.a.app", "A"), Self.identity("com.b.app", "B")])
            .map(\.identity.bundleID) == ["com.a.app", "com.b.app"])
        let second = try store.update(installed: [Self.identity("com.b.app", "B2")])
        #expect(second.map(\.identity.bundleID) == ["com.a.app", "com.b.app"])
        #expect(second.last?.identity.name == "B2")
        #expect(try store.load() == second)
    }

    @Test func corruptKnownAppsFileIsRebuilt() throws {
        let store = KnownApps(url: try makeTempDir().appendingPathComponent("known-apps.json"))
        try Data("not json".utf8).write(to: store.url)
        #expect(throws: (any Error).self) { try store.load() }
        #expect(try store.update(installed: [Self.identity("com.a.app", "A")]).map(\.identity.bundleID) == ["com.a.app"])
    }

    @Test func trashedAppsAreReadFromTheTrash() throws {
        let home = try makeTempDir()
        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        try makeApp(in: trash, fileName: "Gone.app", info: ["CFBundleIdentifier": "com.gone.app", "CFBundleExecutable": "GoneBin"])
        let found = OwnershipIndex.trashedApps(home: home)
        #expect(found.apps.map(\.bundleID) == ["com.gone.app"])
        #expect(found.apps.first?.name == "Gone")
        #expect(found.apps.first?.executableName == "GoneBin")
        #expect(found.warning == nil)
    }

    @Test func unreadableTrashGivesAWarning() throws {
        let home = try makeTempDir()
        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        try mkdir(trash)
        chmod(trash.path, 0)
        defer { chmod(trash.path, 0o755) }
        let found = OwnershipIndex.trashedApps(home: home)
        #expect(found.apps.isEmpty)
        #expect(found.warning != nil)
    }

    @Test func installedAppNamesAreCollected() throws {
        let root = try makeTempDir()
        try makeApp(in: root, fileName: "Docker.app", info: ["CFBundleIdentifier": "com.docker.docker", "CFBundleExecutable": "com.docker.backend"])
        let claims = OwnershipIndex.installedClaims(appRoots: [root])
        #expect(claims.appNames == ["docker", "com.docker.backend"])
        #expect(claims.apps.map(\.bundleID) == ["com.docker.docker"])
    }
}
