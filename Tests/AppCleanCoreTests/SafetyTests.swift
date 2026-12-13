import Foundation
import Testing
@testable import AppCleanCore

@Suite struct PathValidatorTests {
    @Test(arguments: ["/System/Library/Foo", "/bin/ls", "/sbin/x", "/usr/local/foo", "/usr/lib/x",
                      "/private/etc/hosts", "/private/var/db/x", "/Library/Apple/x", "/Library/Extensions/x",
                      "/Library/LaunchDaemons/com.x.plist", "/Library/PrivilegedHelperTools/x",
                      "/Library/Caches/com.example.foo", "/etc/hosts"])
    func deniedSystemLocations(path: String) throws {
        let box = try Sandbox()
        #expect(PathValidator.check(path, context: box.context).blockReason != nil)
    }

    @Test func rejectsDotDotTraversal() throws {
        let box = try Sandbox()
        try touch(box.library("Preferences/com.example.foo.plist"))
        let sneaky = box.library("Caches").path + "/../Preferences/com.example.foo.plist"
        #expect(PathValidator.check(sneaky, context: box.context).blockReason?.contains("..") == true)
    }

    @Test func rejectsRelativeAndEmptyPaths() throws {
        let box = try Sandbox()
        #expect(PathValidator.check("", context: box.context).blockReason != nil)
        #expect(PathValidator.check("Library/Caches/x", context: box.context).blockReason != nil)
    }

    @Test func rejectsOtherUsersHome() throws {
        let box = try Sandbox()
        let reason = PathValidator.check("/Users/someoneelse/Library/Caches/com.example.foo", context: box.context).blockReason
        #expect(reason != nil)
    }

    @Test func rejectsSymlinkedLeaf() throws {
        let box = try Sandbox()
        let victim = box.root.appendingPathComponent("victim")
        try mkdir(victim)
        try FileManager.default.createSymbolicLink(at: box.library("Caches/com.example.foo"), withDestinationURL: victim)
        #expect(PathValidator.check(box.library("Caches/com.example.foo").path, context: box.context).blockReason?.contains("symlink") == true)
    }

    @Test func rejectsSymlinkedParent() throws {
        let box = try Sandbox()
        let elsewhere = box.root.appendingPathComponent("elsewhere")
        try touch(elsewhere.appendingPathComponent("com.example.foo"))
        try FileManager.default.removeItem(at: box.library("Caches"))
        try FileManager.default.createSymbolicLink(at: box.library("Caches"), withDestinationURL: elsewhere)
        #expect(PathValidator.check(box.library("Caches/com.example.foo").path, context: box.context).blockReason?.contains("symlink") == true)
    }

    @Test func rejectsNestedAndRootPaths() throws {
        let box = try Sandbox()
        try touch(box.library("Application Support/Vendor/com.example.foo"))
        #expect(PathValidator.check(box.library("Application Support/Vendor/com.example.foo").path, context: box.context).blockReason != nil)
        #expect(PathValidator.check(box.library("Caches").path, context: box.context).blockReason != nil)
        #expect(PathValidator.check(box.library("Preferences/ByHost").path, context: box.context).blockReason != nil)
    }

    @Test func rejectsFilesOwnedByAnotherUser() throws {
        let box = try Sandbox(uid: getuid() + 1)
        try touch(box.library("Caches/com.example.foo"))
        #expect(PathValidator.check(box.library("Caches/com.example.foo").path, context: box.context).blockReason?.contains("owned") == true)
    }

    @Test func rejectsChangedIdentity() throws {
        let box = try Sandbox()
        let url = box.library("Caches/com.example.foo")
        try touch(url)
        guard case .ok(let first) = PathValidator.check(url.path, context: box.context) else { Issue.record("expected ok"); return }
        try FileManager.default.moveItem(at: url, to: box.root.appendingPathComponent("original")) // keeps the inode alive
        try touch(url)
        let reason = PathValidator.check(url.path, context: box.context, expectedIdentity: first.identity).blockReason
        #expect(reason?.contains("changed") == true)
    }

    @Test func acceptsDirectChildOfApprovedRoot() throws {
        let box = try Sandbox()
        try touch(box.library("Caches/com.example.foo"))
        guard case .ok(let ok) = PathValidator.check(box.library("Caches/com.example.foo").path, context: box.context) else {
            Issue.record("expected ok"); return
        }
        #expect(ok.root.path == box.library("Caches").path)
    }
}

@Suite struct SafetyPolicyTests {
    @Test func approvesHighConfidenceAppSpecificEntry() throws {
        let box = try Sandbox()
        try touch(box.library("Preferences/com.example.foo.plist"))
        let result = SafetyPolicy.evaluate(path: box.library("Preferences/com.example.foo.plist").path, app: box.app, context: box.context, duplicates: [])
        #expect(result.decision == .approved)
        #expect(result.evidence?.kind == .bundleIDFile)
    }

    @Test func approvesTheAppsRecentDocumentsList() throws {
        let box = try Sandbox()
        let list = box.library("Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/com.example.foo.sfl3")
        try touch(list)
        #expect(SafetyPolicy.evaluate(path: list.path, app: box.app, context: box.context, duplicates: []).decision == .approved)
    }

    @Test func approvesTheSelectedAppBundleOnly() throws {
        let box = try Sandbox()
        #expect(SafetyPolicy.evaluate(path: box.app.url.path, app: box.app, context: box.context, duplicates: []).decision == .approved)
        let other = try makeApp(in: box.applications, fileName: "Other.app", info: ["CFBundleIdentifier": "com.example.other"])
        #expect(SafetyPolicy.evaluate(path: other.path, app: box.app, context: box.context, duplicates: []).decision.blockReason?.contains("other than the selected") == true)
    }

    @Test func blocksGroupContainersEvenWhenHighConfidence() throws {
        let box = try Sandbox()
        try mkdir(box.library("Group Containers/com.example.foo"))
        let result = SafetyPolicy.evaluate(path: box.library("Group Containers/com.example.foo").path, app: box.app, context: box.context, duplicates: [])
        #expect(result.evidence?.confidence == .high)
        #expect(result.decision.blockReason?.contains("shared") == true)
    }

    @Test func blocksMediumConfidence() throws {
        let box = try Sandbox()
        try mkdir(box.library("Application Support/com.example.foo.beta"))
        let result = SafetyPolicy.evaluate(path: box.library("Application Support/com.example.foo.beta").path, app: box.app, context: box.context, duplicates: [])
        #expect(result.evidence?.confidence == .medium)
        #expect(result.decision.blockReason?.contains("medium confidence") == true)
    }

    @Test func blocksNameMatchesByDefault() throws {
        let box = try Sandbox()
        try mkdir(box.library("Application Support/FooApp"))
        let result = SafetyPolicy.evaluate(path: box.library("Application Support/FooApp").path, app: box.app, context: box.context, duplicates: [])
        #expect(result.evidence?.confidence == .low)
        #expect(result.decision.blockReason?.contains("low confidence") == true)
    }

    @Test func nameMatchOptInApprovesOnlyCleanNameMatches() throws {
        let box = try Sandbox(includeNameMatches: true)
        try mkdir(box.library("Application Support/FooApp"))
        #expect(SafetyPolicy.evaluate(path: box.library("Application Support/FooApp").path, app: box.app, context: box.context, duplicates: []).decision == .approved)
        // opt-in cannot override a hard block
        let victim = box.root.appendingPathComponent("victim")
        try mkdir(victim)
        try FileManager.default.createSymbolicLink(at: box.library("Caches/FooApp"), withDestinationURL: victim)
        #expect(SafetyPolicy.evaluate(path: box.library("Caches/FooApp").path, app: box.app, context: box.context, duplicates: []).decision.blockReason?.contains("symlink") == true)
        // nor medium-confidence matches
        try mkdir(box.library("Application Support/com.example.foo.beta"))
        #expect(SafetyPolicy.evaluate(path: box.library("Application Support/com.example.foo.beta").path, app: box.app, context: box.context, duplicates: []).decision.blockReason?.contains("medium confidence") == true)
    }

    @Test func blocksUnassociatedEntries() throws {
        let box = try Sandbox()
        try mkdir(box.library("Caches/com.other.thing"))
        let result = SafetyPolicy.evaluate(path: box.library("Caches/com.other.thing").path, app: box.app, context: box.context, duplicates: [])
        #expect(result.evidence == nil)
        #expect(result.decision.blockReason?.contains("no association") == true)
    }

    @Test func blocksAppleApps() throws {
        let box = try Sandbox(bundleID: "com.apple.Safari", name: "Safari")
        try touch(box.library("Preferences/com.apple.Safari.plist"))
        #expect(SafetyPolicy.evaluate(path: box.app.url.path, app: box.app, context: box.context, duplicates: []).decision.blockReason != nil)
        #expect(SafetyPolicy.evaluate(path: box.library("Preferences/com.apple.Safari.plist").path, app: box.app, context: box.context, duplicates: []).decision.blockReason != nil)
    }

    @Test func appBundleOutsideApplicationsIsNotApprovedAndItsLeftoversAreBlocked() throws {
        let box = try Sandbox()
        let stray = try AppInfo.load(from: makeApp(in: box.library("Caches"), fileName: "Stray.app",
                                                   info: ["CFBundleIdentifier": "com.example.stray"]))
        let bundle = SafetyPolicy.evaluate(path: stray.url.path, app: stray, context: box.context, duplicates: [])
        #expect(bundle.decision.blockReason != nil)
        #expect(bundle.evidence?.kind != .appBundle || bundle.decision.blockReason != nil)
        try touch(box.library("Preferences/com.example.stray.plist"))
        let pref = SafetyPolicy.evaluate(path: box.library("Preferences/com.example.stray.plist").path, app: stray, context: box.context, duplicates: [])
        #expect(pref.decision.blockReason?.contains("not in an Applications folder") == true)
    }

    @Test func duplicateBundleIDBlocksLeftoversButNotTheSelectedBundle() throws {
        let box = try Sandbox()
        let copy = try makeApp(in: box.applications, fileName: "FooApp copy.app", info: ["CFBundleIdentifier": "com.example.foo"])
        try touch(box.library("Preferences/com.example.foo.plist"))
        let duplicates = AppLocator.otherInstalls(of: box.app, appRoots: box.context.appRoots, spotlight: { _, _ in [] })
        #expect(duplicates == [copy.path])
        let pref = SafetyPolicy.evaluate(path: box.library("Preferences/com.example.foo.plist").path, app: box.app, context: box.context, duplicates: duplicates)
        #expect(pref.decision.blockReason?.contains("same bundle ID") == true)
        #expect(SafetyPolicy.evaluate(path: box.app.url.path, app: box.app, context: box.context, duplicates: duplicates).decision == .approved)
    }
}
