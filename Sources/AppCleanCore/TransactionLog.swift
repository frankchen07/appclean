import Foundation

public struct TrashRecord: Codable, Equatable, Sendable {
    public enum Result: String, Codable, Sendable {
        case trashed, blocked, failed
    }

    public var timestamp: Date
    public var appBundleID: String
    /// nil for leftovers of an app that was already gone.
    public var appPath: String?
    public var originalPath: String
    public var trashedPath: String?
    public var action: String
    public var result: Result
    public var reason: String?
}

/// Append-only JSON Lines audit log.
public struct TransactionLog: Sendable {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public static func `default`(home: URL) -> TransactionLog {
        TransactionLog(url: home.appendingPathComponent("Library/Application Support/appclean/history.jsonl"))
    }

    /// Fails before any removal if the log can't be written, so no action goes unrecorded.
    public func prepare() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
        }
        try FileHandle(forWritingTo: url).close() // proves it's a writable file, not just present
    }

    public func append(_ record: TrashRecord) throws {
        try prepare()
        var line = try Self.encoder.encode(record)
        line.append(0x0A)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    public func readAll() throws -> [TrashRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let text = try String(contentsOf: url, encoding: .utf8)
        return try text.split(separator: "\n").map { try Self.decoder.decode(TrashRecord.self, from: Data($0.utf8)) }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
