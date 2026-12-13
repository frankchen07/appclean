import Foundation
import Security

public enum AppInfoError: Error, CustomStringConvertible, Equatable {
    case notAnAppBundle(String)
    case missingBundleIdentifier(String)

    public var description: String {
        switch self {
        case .notAnAppBundle(let path): "not an app bundle: \(path)"
        case .missingBundleIdentifier(let path): "app has no CFBundleIdentifier: \(path)"
        }
    }
}

public struct AppInfo: Codable, Equatable, Sendable {
    public var url: URL
    public var identity: AppIdentity

    public init(url: URL, identity: AppIdentity) {
        self.url = url
        self.identity = identity
    }

    /// Embedded bundle locations whose IDs count as app-owned. Frameworks are excluded: shared code, shared IDs.
    static let embeddedLocations: [(dir: String, ext: String)] = [
        ("Contents/Library/LoginItems", "app"),
        ("Contents/Helpers", "app"),
        ("Contents/XPCServices", "xpc"),
        ("Contents/PlugIns", "appex"),
        ("Contents/Frameworks", "app"), // Electron-style "Foo Helper.app"
    ]

    public static func load(from url: URL) throws -> AppInfo {
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard url.pathExtension == "app",
              let info = readPlist(plistURL)
        else { throw AppInfoError.notAnAppBundle(url.path) }
        guard let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            throw AppInfoError.missingBundleIdentifier(url.path)
        }
        let identity = AppIdentity(
            bundleID: bundleID,
            name: displayName(info, url: url),
            executableName: nonEmpty(info["CFBundleExecutable"]),
            teamID: teamIdentifier(of: url),
            embeddedBundleIDs: embeddedBundleIDs(in: url)
        )
        return AppInfo(url: url, identity: identity)
    }

    /// Cheap plist-only read for lookups that don't need signature verification.
    static func quickIdentity(of url: URL) -> (bundleID: String?, name: String)? {
        guard let info = readPlist(url.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return (nonEmpty(info["CFBundleIdentifier"]), displayName(info, url: url))
    }

    /// Identity read from Info.plist alone, for apps that are only evidence (installed snapshot, Trash).
    /// teamID stays nil: AppIdentity only carries verified team IDs.
    static func unverifiedIdentity(of url: URL) -> AppIdentity? {
        guard let info = readPlist(url.appendingPathComponent("Contents/Info.plist")),
              let bundleID = nonEmpty(info["CFBundleIdentifier"]) else { return nil }
        return AppIdentity(bundleID: bundleID, name: displayName(info, url: url),
                           executableName: nonEmpty(info["CFBundleExecutable"]), teamID: nil,
                           embeddedBundleIDs: embeddedBundleIDs(in: url))
    }

    private static func displayName(_ info: [String: Any], url: URL) -> String {
        nonEmpty(info["CFBundleDisplayName"]) ?? nonEmpty(info["CFBundleName"]) ?? url.deletingPathExtension().lastPathComponent
    }

    /// Team ID from a code signature that passes static validation; nil if unsigned or unverifiable.
    static func teamIdentifier(of url: URL) -> String? {
        nonEmpty(signingInformation(url, validate: true)?[kSecCodeInfoTeamIdentifier as String])
    }

    /// Unverified team ID and app groups, for ownership checks only: a forged claim can only block more.
    static func signingClaims(of url: URL) -> (teamID: String?, appGroups: [String]) {
        guard let info = signingInformation(url, validate: false) else { return (nil, []) }
        let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        return (nonEmpty(info[kSecCodeInfoTeamIdentifier as String]),
                entitlements?["com.apple.security.application-groups"] as? [String] ?? [])
    }

    private static func signingInformation(_ url: URL, validate: Bool) -> [String: Any]? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode else { return nil }
        if validate, SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil) != errSecSuccess {
            return nil
        }
        var signingInfo: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfo) == errSecSuccess
        else { return nil }
        return signingInfo as? [String: Any]
    }

    static func embeddedBundleIDs(in appURL: URL) -> [String] {
        embeddedBundles(in: appURL).compactMap { nonEmpty(readPlist($0.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"]) }
    }

    static func embeddedBundles(in appURL: URL) -> [URL] {
        embeddedLocations.flatMap { dir, ext in
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: appURL.appendingPathComponent(dir, isDirectory: true), includingPropertiesForKeys: nil)) ?? []
            return entries.filter { $0.pathExtension == ext }
        }
    }

    private static func readPlist(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }
}
