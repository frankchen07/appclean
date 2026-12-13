import Foundation
import Testing
@testable import AppCleanCore

@Suite struct SelectionTests {
    private func scanned() throws -> (Sandbox, ScanResult) {
        let box = try Sandbox()
        try touch(box.library("Preferences/com.example.foo.plist"))
        try mkdir(box.library("Caches/com.example.foo"))
        try mkdir(box.library("Application Support/FooApp")) // blocked: name-only
        return (box, Scanner.scan(app: box.app, context: box.context, spotlight: { _, _ in [] }))
    }

    @Test func defaultsToEveryApprovedCandidate() throws {
        let (box, result) = try scanned()
        let paths = Set(result.removalTargets(deselected: []).map(\.path))
        #expect(paths == [box.app.url.path, box.library("Preferences/com.example.foo.plist").path, box.library("Caches/com.example.foo").path])
    }

    @Test func deselectingOnlyShrinksTheSet() throws {
        let (box, result) = try scanned()
        let pref = box.library("Preferences/com.example.foo.plist").path
        let paths = Set(result.removalTargets(deselected: [pref, "/not/a/candidate"]).map(\.path))
        #expect(!paths.contains(pref))
        #expect(paths.count == 2)
    }

    @Test func blockedCandidatesAreNeverTargets() throws {
        let (box, result) = try scanned()
        let blocked = box.library("Application Support/FooApp").path
        #expect(result.candidates.contains { $0.path == blocked && !$0.decision.isApproved })
        #expect(!result.removalTargets(deselected: []).contains { $0.path == blocked })
    }

    @Test func targetsCarryScanTimeIdentity() throws {
        let (_, result) = try scanned()
        for target in result.removalTargets(deselected: []) {
            #expect(result.candidates.first { $0.path == target.path }?.identity == target.identity)
        }
    }
}

@Suite struct SelectionCarryOverTests {
    @Test func rescanKeepsDeselectionsForPathsStillPresent() throws {
        let box = try Sandbox()
        let pref = box.library("Preferences/com.example.foo.plist")
        let cache = box.library("Caches/com.example.foo")
        try touch(pref)
        try mkdir(cache)
        let first = Scanner.scan(app: box.app, context: box.context, spotlight: { _, _ in [] })
        let deselected: Set<String> = [pref.path, cache.path]
        try FileManager.default.moveItem(at: cache, to: box.root.appendingPathComponent("moved"))
        let second = Scanner.scan(app: box.app, context: box.context, spotlight: { _, _ in [] })
        #expect(second.carryOver(deselected: deselected) == [pref.path])
        #expect(first.carryOver(deselected: deselected) == deselected)
    }

    @Test func selectedBytesMatchesRemovalTargets() throws {
        let box = try Sandbox()
        try touch(box.library("Preferences/com.example.foo.plist"), bytes: 5000)
        try touch(box.library("Caches/com.example.foo/x"), bytes: 9000)
        let result = Scanner.scan(app: box.app, context: box.context, spotlight: { _, _ in [] })
        let deselected: Set<String> = [box.library("Caches/com.example.foo").path]
        let targetPaths = Set(result.removalTargets(deselected: deselected).map(\.path))
        let expected = result.candidates.filter { targetPaths.contains($0.path) }.reduce(UInt64(0)) { $0 + ($1.sizeBytes ?? 0) }
        #expect(result.selectedBytes(deselected: deselected) == expected)
    }
}

@Suite struct DisplayFormatTests {
    @Test func bytesNeverSaysZeroKB() {
        #expect(DisplayFormat.bytes(0) == "0 bytes")
        #expect(DisplayFormat.bytes(nil) == "?")
    }

    @Test func evidenceLabel() {
        #expect(DisplayFormat.evidence(MatchEvidence(kind: .appName, confidence: .low)) == "low: appName")
        #expect(DisplayFormat.evidence(nil) == "no match")
    }
}
