import Foundation

/// An app appclean has seen installed: when a scan last saw it, and when one first found it installed nowhere.
public struct KnownApp: Codable, Equatable, Sendable {
    public var identity: AppIdentity
    /// nil while the app is installed. Only an upper bound: the app left somewhere after `lastSeen`.
    public var goneSince: Date?
    public var lastSeen: Date?

    public init(identity: AppIdentity, goneSince: Date? = nil, lastSeen: Date? = nil) {
        self.identity = identity
        self.goneSince = goneSince
        self.lastSeen = lastSeen
    }

    private enum CodingKeys: String, CodingKey { case goneSince, lastSeen }

    /// Flat on disk, so files saved before these dates existed still load.
    public init(from decoder: Decoder) throws {
        identity = try AppIdentity(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        goneSince = try container.decodeIfPresent(Date.self, forKey: .goneSince)
        lastSeen = try container.decodeIfPresent(Date.self, forKey: .lastSeen)
    }

    public func encode(to encoder: Encoder) throws {
        try identity.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(goneSince, forKey: .goneSince)
        try container.encodeIfPresent(lastSeen, forKey: .lastSeen)
    }
}

/// Every app appclean has seen installed, so an app that later disappears is still recognizable:
/// Spotlight forgets deleted apps and the Trash is unreadable without Full Disk Access.
public struct KnownApps: Sendable {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public static func `default`(log: TransactionLog) -> KnownApps {
        KnownApps(url: log.url.deletingLastPathComponent().appendingPathComponent("known-apps.json"))
    }

    public func load() throws -> [KnownApp] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([KnownApp].self, from: Data(contentsOf: url))
    }

    /// Merges the installed apps into the remembered ones (latest identity wins), saves, and returns all of them.
    /// A remembered app installed nowhere keeps its first `goneSince`, or gets `now`; `elsewhere` holds bundle IDs
    /// found outside the scanned folders (Spotlight), which aren't gone but keep their remembered identity.
    /// An unreadable file is rebuilt from scratch: it only ever adds evidence, so losing it fails safe.
    public func update(installed: [AppIdentity], elsewhere: Set<String> = [], now: Date = Date()) throws -> [KnownApp] {
        var known: [String: KnownApp] = [:]
        for var app in (try? load()) ?? [] {
            let id = app.identity.bundleID.lowercased()
            if elsewhere.contains(id) {
                app.goneSince = nil
                app.lastSeen = now
            } else {
                app.goneSince = app.goneSince ?? now
            }
            known[id] = app
        }
        for app in installed { known[app.bundleID.lowercased()] = KnownApp(identity: app, lastSeen: now) }
        let all = known.values.sorted { $0.identity.bundleID.lowercased() < $1.identity.bundleID.lowercased() }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: url, options: .atomic)
        return all
    }
}
