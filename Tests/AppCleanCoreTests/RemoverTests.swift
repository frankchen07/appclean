import Foundation
import Testing
@testable import AppCleanCore

private struct Harness {
    let box: Sandbox
    let trasher = FakeTrasher()
    let log: TransactionLog
    var running: Set<String> = []

    init(_ box: Sandbox) {
        self.box = box
        log = TransactionLog(url: box.root.appendingPathComponent("log/history.jsonl"))
    }

    func remover(uid: uid_t? = nil) -> Remover {
        var context = box.context
        if let uid { context.uid = uid }
        let running = running
        return Remover(context: context, trasher: trasher, log: log, isRunning: { running.contains($0) },
                       spotlight: { _, _ in [] })
    }

    func target(_ url: URL) throws -> RemovalTarget {
        guard case .ok(let ok) = PathValidator.check(url.path, context: box.context) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return RemovalTarget(path: url.path, identity: ok.identity)
    }
}

@Suite struct RemoverTests {
    @Test func trashesApprovedTargetsAppLastAndLogsThem() throws {
        let h = Harness(try Sandbox())
        let pref = h.box.library("Preferences/com.example.foo.plist")
        try touch(pref)
        let records = try h.remover().remove(appURL: h.box.app.url, targets: [try h.target(h.box.app.url), try h.target(pref)])
        #expect(h.trasher.trashed == [pref.path, h.box.app.url.path])
        #expect(records.allSatisfy { $0.result == .trashed && $0.trashedPath != nil })
        #expect(try h.log.readAll() == records)
    }

    @Test func failureIsRecordedWithoutPermanentFallback() throws {
        let h = Harness(try Sandbox())
        let pref = h.box.library("Preferences/com.example.foo.plist")
        try touch(pref)
        h.trasher.failPaths = [pref.path]
        let records = try h.remover().remove(appURL: h.box.app.url, targets: [try h.target(pref)])
        #expect(records.map(\.result) == [.failed])
        #expect(records[0].reason != nil)
        #expect(FileManager.default.fileExists(atPath: pref.path))
        #expect(try h.log.readAll().map(\.result) == [.failed])
    }

    @Test func revalidatesForgedTargets() throws {
        let h = Harness(try Sandbox())
        let decoy = h.box.library("Preferences/com.example.foobar.plist")
        let other = try makeApp(in: h.box.applications, fileName: "Other.app", info: ["CFBundleIdentifier": "com.other"])
        let groupContainer = h.box.library("Group Containers/com.example.foo")
        try touch(decoy)
        try mkdir(groupContainer)
        let forged = [try h.target(decoy), try h.target(other), try h.target(groupContainer),
                      RemovalTarget(path: "/etc/hosts", identity: FileIdentity(device: 0, inode: 0))]
        let records = try h.remover().remove(appURL: h.box.app.url, targets: forged)
        #expect(h.trasher.trashed.isEmpty)
        #expect(records.allSatisfy { $0.result == .blocked })
        let reasons = Dictionary(uniqueKeysWithValues: records.map { ($0.originalPath, $0.reason ?? "") })
        #expect(reasons[decoy.path]?.contains("no association") == true)
        #expect(reasons[other.path]?.contains("other than the selected") == true)
        #expect(reasons[groupContainer.path]?.contains("shared group container") == true)
        #expect(reasons["/etc/hosts"]?.contains("protected system location") == true)
    }

    @Test func refusesTargetsSwappedAfterScan() throws {
        let h = Harness(try Sandbox())
        let cache = h.box.library("Caches/com.example.foo")
        try mkdir(cache)
        let target = try h.target(cache)
        try FileManager.default.removeItem(at: cache)
        let victim = h.box.root.appendingPathComponent("victim")
        try mkdir(victim)
        try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: victim)
        let records = try h.remover().remove(appURL: h.box.app.url, targets: [target])
        #expect(h.trasher.trashed.isEmpty)
        #expect(records.map(\.result) == [.blocked])
        #expect(records[0].reason?.contains("symlink") == true)
    }

    @Test func refusesPlainDirectorySwappedAfterScan() throws {
        let h = Harness(try Sandbox())
        let cache = h.box.library("Caches/com.example.foo")
        try mkdir(cache)
        let target = try h.target(cache)
        try FileManager.default.moveItem(at: cache, to: h.box.root.appendingPathComponent("original"))
        try mkdir(cache)
        let records = try h.remover().remove(appURL: h.box.app.url, targets: [target])
        #expect(h.trasher.trashed.isEmpty)
        #expect(records[0].reason?.contains("changed since scan") == true)
    }

    @Test(arguments: ["directory", "readOnly"])
    func unwritableAuditLogStopsBeforeAnythingMoves(kind: String) throws {
        let h = Harness(try Sandbox())
        if kind == "directory" {
            try mkdir(h.log.url)
        } else {
            try touch(h.log.url, bytes: 0)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: h.log.url.path)
        }
        #expect(throws: (any Error).self) {
            try h.remover().remove(appURL: h.box.app.url, targets: [try h.target(h.box.app.url)])
        }
        #expect(h.trasher.trashed.isEmpty)
    }

    @Test func auditLogFailureMidRunStopsRemainingTargets() throws {
        let h = Harness(try Sandbox())
        let pref = h.box.library("Preferences/com.example.foo.plist")
        try touch(pref)
        let logPath = h.log.url.path
        h.trasher.onTrash = { try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: logPath) }
        #expect(throws: RemovalError.self) {
            try h.remover().remove(appURL: h.box.app.url, targets: [try h.target(pref), try h.target(h.box.app.url)])
        }
        #expect(h.trasher.trashed == [pref.path]) // app bundle never moved
    }

    @Test func refusesToRunAsRoot() throws {
        let h = Harness(try Sandbox())
        #expect(throws: RemovalError.runningAsRoot) {
            try h.remover(uid: 0).remove(appURL: h.box.app.url, targets: [try h.target(h.box.app.url)])
        }
        #expect(h.trasher.trashed.isEmpty)
    }

    @Test func refusesWhileAppIsRunning() throws {
        var h = Harness(try Sandbox())
        h.running = ["com.example.foo"]
        #expect(throws: RemovalError.appRunning("FooApp")) {
            try h.remover().remove(appURL: h.box.app.url, targets: [try h.target(h.box.app.url)])
        }
        #expect(h.trasher.trashed.isEmpty)
    }

    @Test func noPermanentDeletionAPIsInSources() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let forbidden = ["removeItem", "unlink(", "rmdir(", "remove(at", "removefile", "NSFileManager.remove"]
        for case let path as String in FileManager.default.enumerator(atPath: sources.path)! where path.hasSuffix(".swift") {
            let text = try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
            for api in forbidden {
                #expect(!text.contains(api), "\(path) uses \(api)")
            }
        }
    }
}
