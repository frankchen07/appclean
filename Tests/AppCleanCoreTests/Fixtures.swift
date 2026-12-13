import Foundation
@testable import AppCleanCore

/// Temp directory with symlinks resolved (/var -> /private/var) so path checks see real paths.
func makeTempDir() throws -> URL {
    let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("appclean-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return URL(fileURLWithPath: realpath(base.path, nil).map { String(cString: $0) } ?? base.path, isDirectory: true)
}

@discardableResult
func makeApp(in dir: URL, fileName: String, info: [String: Any], embedded: [(String, String)] = []) throws -> URL {
    let app = dir.appendingPathComponent(fileName, isDirectory: true)
    try writeInfoPlist(info, bundle: app)
    for (relativePath, bundleID) in embedded {
        try writeInfoPlist(["CFBundleIdentifier": bundleID], bundle: app.appendingPathComponent("Contents/\(relativePath)"))
    }
    return app
}

private func writeInfoPlist(_ info: [String: Any], bundle: URL) throws {
    let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
}

func touch(_ url: URL, bytes: Int = 16) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 0x41, count: bytes).write(to: url)
}

func mkdir(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

/// Fake home + app root under a temp dir, plus a fixture app with the given bundle ID.
struct Sandbox {
    let root: URL
    let home: URL
    let applications: URL
    let app: AppInfo
    let context: CleanupContext

    init(bundleID: String = "com.example.foo", name: String = "FooApp", teamID: String? = nil,
         uid: uid_t = getuid(), includeNameMatches: Bool = false) throws {
        root = try makeTempDir()
        home = root.appendingPathComponent("home", isDirectory: true)
        applications = root.appendingPathComponent("Applications", isDirectory: true)
        for rel in SearchLocations.relativePaths.map(\.path) {
            try mkdir(home.appendingPathComponent("Library").appendingPathComponent(rel))
        }
        let appURL = try makeApp(in: applications, fileName: "\(name).app",
                                 info: ["CFBundleIdentifier": bundleID, "CFBundleName": name])
        var loaded = try AppInfo.load(from: appURL)
        loaded.identity.teamID = teamID
        app = loaded
        context = CleanupContext(home: home, uid: uid, appRoots: [applications], includeNameMatches: includeNameMatches)
    }

    func library(_ rel: String) -> URL { home.appendingPathComponent("Library").appendingPathComponent(rel) }
}

final class FakeTrasher: Trasher, @unchecked Sendable {
    var trashed: [String] = []
    var failPaths: Set<String> = []
    var onTrash: (() -> Void)?

    func trash(_ url: URL) throws -> URL? {
        if failPaths.contains(url.path) { throw CocoaError(.fileWriteNoPermission) }
        onTrash?()
        trashed.append(url.path)
        return URL(fileURLWithPath: "/fake/.Trash").appendingPathComponent(url.lastPathComponent)
    }
}
