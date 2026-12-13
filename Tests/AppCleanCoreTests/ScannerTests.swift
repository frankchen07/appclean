import Foundation
import Testing
@testable import AppCleanCore

/// Listing + mtimes + sizes of every entry, without following symlinks.
private func snapshot(_ dir: URL) throws -> [String: String] {
    var result: [String: String] = [:]
    let fm = FileManager.default
    for case let rel as String in fm.enumerator(atPath: dir.path)! {
        let attrs = try fm.attributesOfItem(atPath: dir.appendingPathComponent(rel).path)
        result[rel] = "\(attrs[.modificationDate]!)|\(attrs[.size]!)|\(attrs[.type]!)"
    }
    return result
}

@Suite struct ScannerTests {
    @Test func findsAssociatedEntriesAndReportsDispositions() throws {
        let box = try Sandbox(teamID: "ABCDE12345")
        try touch(box.library("Preferences/com.example.foo.plist"), bytes: 100)
        try touch(box.library("Caches/com.example.foo/Cache.db"), bytes: 4096)
        try touch(box.library("Saved Application State/com.example.foo.savedState/data.data"))
        try touch(box.library("Preferences/ByHost/com.example.foo.0A1B2C3D-4E5F-6789-ABCD-EF0123456789.plist"))
        try mkdir(box.library("Application Support/FooApp"))
        try mkdir(box.library("Group Containers/ABCDE12345.com.example.shared"))
        // decoys
        try touch(box.library("Preferences/com.example.foobar.plist"))
        try touch(box.library("Caches/com.other.app/x"))

        let result = Scanner.scan(app: box.app, context: box.context)
        let byPath = Dictionary(uniqueKeysWithValues: result.candidates.map { ($0.path, $0) })

        let approved = Set(result.candidates.filter(\.decision.isApproved).map(\.path))
        #expect(approved == [
            box.app.url.path,
            box.library("Preferences/com.example.foo.plist").path,
            box.library("Caches/com.example.foo").path,
            box.library("Saved Application State/com.example.foo.savedState").path,
            box.library("Preferences/ByHost/com.example.foo.0A1B2C3D-4E5F-6789-ABCD-EF0123456789.plist").path,
        ])
        #expect(byPath[box.library("Application Support/FooApp").path]?.decision.isApproved == false)
        #expect(byPath[box.library("Group Containers/ABCDE12345.com.example.shared").path]?.decision.isApproved == false)
        #expect(byPath[box.library("Preferences/com.example.foobar.plist").path] == nil)
        #expect(byPath[box.library("Caches/com.other.app").path] == nil)
        #expect((byPath[box.library("Caches/com.example.foo").path]?.sizeBytes ?? 0) >= 4096)
        #expect(byPath[box.library("Caches/com.example.foo").path]?.identity != nil)
    }

    @Test func doesNotDescendIntoCandidatesOrNestedDirs() throws {
        let box = try Sandbox()
        try touch(box.library("Application Support/Vendor/com.example.foo/x"))
        let result = Scanner.scan(app: box.app, context: box.context)
        #expect(result.candidates.allSatisfy { !$0.path.contains("/Vendor/") })
    }

    @Test func reportsSymlinkCandidatesAsBlockedWithoutFollowing() throws {
        let box = try Sandbox()
        let victim = box.root.appendingPathComponent("victim")
        try touch(victim.appendingPathComponent("big"), bytes: 10_000)
        try FileManager.default.createSymbolicLink(at: box.library("Caches/com.example.foo"), withDestinationURL: victim)
        let result = Scanner.scan(app: box.app, context: box.context)
        let candidate = try #require(result.candidates.first { $0.path == box.library("Caches/com.example.foo").path })
        #expect(candidate.decision.blockReason?.contains("symlink") == true)
        #expect((candidate.sizeBytes ?? 0) < 10_000)
    }

    @Test func skipsSymlinkedRootWithWarning() throws {
        let box = try Sandbox()
        let elsewhere = box.root.appendingPathComponent("elsewhere")
        try touch(elsewhere.appendingPathComponent("com.example.foo"))
        try FileManager.default.removeItem(at: box.library("Caches"))
        try FileManager.default.createSymbolicLink(at: box.library("Caches"), withDestinationURL: elsewhere)
        let result = Scanner.scan(app: box.app, context: box.context)
        #expect(result.candidates.allSatisfy { !$0.path.hasPrefix(box.library("Caches").path) })
        #expect(result.warnings.contains { $0.contains("Caches") })
    }

    @Test func scanMakesNoMutations() throws {
        let box = try Sandbox()
        try touch(box.library("Preferences/com.example.foo.plist"))
        try touch(box.library("Caches/com.example.foo/a/b/c"))
        let before = try snapshot(box.root)
        _ = Scanner.scan(app: box.app, context: box.context)
        #expect(try snapshot(box.root) == before)
    }
}
