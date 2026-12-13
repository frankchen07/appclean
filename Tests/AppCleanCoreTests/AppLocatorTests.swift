import Foundation
import Testing
@testable import AppCleanCore

@Suite struct AppLocatorTests {
    @Test func explicitPathIsUsedAsIs() throws {
        let dir = try makeTempDir()
        let app = try makeApp(in: dir, fileName: "Foo.app", info: ["CFBundleIdentifier": "com.example.foo"])
        #expect(try AppLocator.locate(app.path, appRoots: [], spotlight: { _ in [] }).path == app.path)
    }

    @Test func missingExplicitPathThrows() throws {
        #expect(throws: AppLocatorError.self) {
            try AppLocator.locate("/nope/Missing.app", appRoots: [], spotlight: { _ in [] })
        }
    }

    @Test func findsByFileNameOrDisplayNameCaseInsensitively() throws {
        let dir = try makeTempDir()
        let foo = try makeApp(in: dir, fileName: "Foo.app", info: ["CFBundleIdentifier": "com.example.foo"])
        let bar = try makeApp(in: dir, fileName: "bar-installer-name.app", info: ["CFBundleIdentifier": "com.example.bar", "CFBundleDisplayName": "Bar"])
        #expect(try AppLocator.locate("foo", appRoots: [dir], spotlight: { _ in [] }).path == foo.path)
        #expect(try AppLocator.locate("Bar", appRoots: [dir], spotlight: { _ in [] }).path == bar.path)
    }

    @Test func mergesSpotlightResultsAndRejectsAmbiguity() throws {
        let dir = try makeTempDir()
        let other = try makeTempDir()
        let a = try makeApp(in: dir, fileName: "Foo.app", info: ["CFBundleIdentifier": "com.example.foo"])
        let b = try makeApp(in: other, fileName: "Foo.app", info: ["CFBundleIdentifier": "com.example.foo2"])
        #expect(throws: AppLocatorError.ambiguous("Foo", [a.path, b.path].sorted())) {
            try AppLocator.locate("Foo", appRoots: [dir], spotlight: { _ in [b, a] })
        }
    }

    @Test func notFoundThrows() throws {
        let dir = try makeTempDir()
        #expect(throws: AppLocatorError.notFound("Ghost")) {
            try AppLocator.locate("Ghost", appRoots: [dir], spotlight: { _ in [] })
        }
    }

    @Test func spotlightQueryEscapesQuotes() {
        let query = AppLocator.spotlightQuery(for: #"Fo"o\"#)
        #expect(query.contains(#"Fo\"o\\"#))
    }
}
