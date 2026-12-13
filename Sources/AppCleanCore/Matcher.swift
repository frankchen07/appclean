import Foundation

/// Pure association rules: entry name + app identity -> evidence. Knows nothing about paths or safety.
public enum Matcher {
    /// Remainders after "<bundleID>." that are files the app itself writes.
    static let knownSuffixes: Set<String> = ["plist", "savedstate", "binarycookies", "shipit", "sfl2", "sfl3"]

    /// Names too common to imply ownership on their own.
    static let genericNames: Set<String> = [
        "helper", "app", "application", "applications", "data", "cache", "caches", "logs", "log",
        "support", "update", "updater", "updates", "default", "temp", "tmp", "shared", "common",
        "agent", "service", "services", "launcher", "plugins", "settings", "preferences", "config",
        "user", "users", "main", "files", "documents", "library", "backup", "backups", "storage",
    ]

    private static let byHostUUID = try! NSRegularExpression(
        pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.plist$"
    )

    public static func match(entryName: String, app: AppIdentity) -> MatchEvidence? {
        let entry = entryName.lowercased()
        guard !entry.isEmpty, entry != ".", entry != ".." else { return nil }

        let bundleID = app.bundleID.lowercased()
        if !bundleID.isEmpty {
            if entry == bundleID {
                return MatchEvidence(kind: .exactBundleID, confidence: .high)
            }
            if entry.hasPrefix(bundleID + ".") {
                let remainder = String(entry.dropFirst(bundleID.count + 1))
                if isKnownFileSuffix(remainder) {
                    return MatchEvidence(kind: .bundleIDFile, confidence: .high)
                }
                for embedded in app.embeddedBundleIDs.map({ $0.lowercased() })
                where embedded.hasPrefix(bundleID + ".") {
                    if entry == embedded || (entry.hasPrefix(embedded + ".")
                        && isKnownFileSuffix(String(entry.dropFirst(embedded.count + 1)))) {
                        return MatchEvidence(kind: .embeddedBundleID, confidence: .high)
                    }
                }
                return MatchEvidence(kind: .bundleIDDescendant, confidence: .medium)
            }
        }

        if let teamID = app.teamID?.lowercased(), !teamID.isEmpty, entry.hasPrefix(teamID + ".") {
            return MatchEvidence(kind: .teamIDPrefixed, confidence: .medium)
        }

        if isSpecificName(app.name), entry == app.name.lowercased() {
            return MatchEvidence(kind: .appName, confidence: .low)
        }
        if let executable = app.executableName, isSpecificName(executable), entry == executable.lowercased() {
            return MatchEvidence(kind: .executableName, confidence: .low)
        }
        return nil
    }

    static func isKnownFileSuffix(_ remainder: String) -> Bool {
        if knownSuffixes.contains(remainder) { return true }
        let range = NSRange(remainder.startIndex..., in: remainder)
        return byHostUUID.firstMatch(in: remainder, range: range) != nil
    }

    static func isSpecificName(_ name: String) -> Bool {
        name.count >= 4 && !genericNames.contains(name.lowercased())
    }
}
