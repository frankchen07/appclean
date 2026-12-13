import Foundation
import Testing
@testable import AppCleanCore

@Suite struct AppInfoTests {
    @Test func readsIdentityFromInfoPlist() throws {
        let dir = try makeTempDir()
        let url = try makeApp(in: dir, fileName: "Foo.app", info: [
            "CFBundleIdentifier": "com.example.foo",
            "CFBundleName": "FooName",
            "CFBundleDisplayName": "Foo Display",
            "CFBundleExecutable": "FooExec",
        ])
        let info = try AppInfo.load(from: url)
        #expect(info.url.path == url.path)
        #expect(info.identity.bundleID == "com.example.foo")
        #expect(info.identity.name == "Foo Display")
        #expect(info.identity.executableName == "FooExec")
        #expect(info.identity.teamID == nil) // unsigned fixture
    }

    @Test func nameFallsBackToBundleNameThenFileName() throws {
        let dir = try makeTempDir()
        let a = try makeApp(in: dir, fileName: "A.app", info: ["CFBundleIdentifier": "com.example.a", "CFBundleName": "Alpha"])
        let b = try makeApp(in: dir, fileName: "Bravo.app", info: ["CFBundleIdentifier": "com.example.b"])
        #expect(try AppInfo.load(from: a).identity.name == "Alpha")
        #expect(try AppInfo.load(from: b).identity.name == "Bravo")
        #expect(try AppInfo.load(from: b).identity.executableName == nil)
    }

    @Test func missingBundleIDThrows() throws {
        let dir = try makeTempDir()
        let url = try makeApp(in: dir, fileName: "NoID.app", info: ["CFBundleName": "NoID"])
        #expect(throws: AppInfoError.self) { try AppInfo.load(from: url) }
    }

    @Test func notAnAppThrows() throws {
        let dir = try makeTempDir()
        #expect(throws: AppInfoError.self) { try AppInfo.load(from: dir.appendingPathComponent("Missing.app")) }
    }

    @Test func collectsEmbeddedHelperBundleIDs() throws {
        let dir = try makeTempDir()
        let url = try makeApp(in: dir, fileName: "Foo.app", info: ["CFBundleIdentifier": "com.example.foo"], embedded: [
            ("Library/LoginItems/Foo Helper.app", "com.example.foo.helper"),
            ("XPCServices/Fetcher.xpc", "com.example.foo.fetcher"),
            ("Frameworks/Sparkle.framework", "org.sparkle-project.Sparkle"),
        ])
        let ids = try AppInfo.load(from: url).identity.embeddedBundleIDs
        #expect(Set(ids) == ["com.example.foo.helper", "com.example.foo.fetcher"]) // frameworks excluded: shared code
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/Spotify.app")))
    func readsTeamIDFromRealSignedApp() throws {
        let info = try AppInfo.load(from: URL(fileURLWithPath: "/Applications/Spotify.app"))
        #expect(info.identity.teamID == "2FNC3A47ZF")
    }
}
