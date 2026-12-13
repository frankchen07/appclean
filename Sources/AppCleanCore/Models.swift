import Foundation

public enum Confidence: String, Codable, Comparable, Sendable {
    case low, medium, high

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }

    public static func < (lhs: Confidence, rhs: Confidence) -> Bool { lhs.rank < rhs.rank }
}

/// Identity fields of an app that matching relies on.
public struct AppIdentity: Codable, Equatable, Sendable {
    public var bundleID: String
    public var name: String
    public var executableName: String?
    /// nil when the app is unsigned or the signature can't be verified; never inferred.
    public var teamID: String?
    /// Bundle IDs of helpers/XPC services/login items shipped inside the app.
    public var embeddedBundleIDs: [String]

    public init(bundleID: String, name: String, executableName: String?, teamID: String?, embeddedBundleIDs: [String] = []) {
        self.bundleID = bundleID
        self.name = name
        self.executableName = executableName
        self.teamID = teamID
        self.embeddedBundleIDs = embeddedBundleIDs
    }

    /// Every bundle ID that means "this app is running".
    public var allBundleIDs: [String] { [bundleID] + embeddedBundleIDs }
}

/// Why a filesystem entry is associated with an app. Association is not authorization.
public struct MatchEvidence: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case appBundle
        case exactBundleID
        case bundleIDFile
        case embeddedBundleID
        case bundleIDDescendant
        case teamIDPrefixed
        case appName
        case executableName
    }

    public var kind: Kind
    public var confidence: Confidence

    public init(kind: Kind, confidence: Confidence) {
        self.kind = kind
        self.confidence = confidence
    }
}

/// Device + inode pair captured with lstat; used to detect a path being swapped between scan and removal.
public struct FileIdentity: Codable, Equatable, Hashable, Sendable {
    public var device: UInt64
    public var inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

public enum SafetyDecision: Codable, Equatable, Sendable {
    case approved
    case blocked(String)

    public var isApproved: Bool { self == .approved }

    public var blockReason: String? {
        if case .blocked(let reason) = self { return reason }
        return nil
    }

    private enum CodingKeys: String, CodingKey { case status, reason }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let status = try container.decode(String.self, forKey: .status)
        self = status == "approved" ? .approved : .blocked(try container.decode(String.self, forKey: .reason))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isApproved ? "approved" : "blocked", forKey: .status)
        try container.encodeIfPresent(blockReason, forKey: .reason)
    }
}

/// A scanned entry with its evidence and safety decision kept separate.
public struct Candidate: Codable, Equatable, Sendable {
    public var path: String
    public var identity: FileIdentity?
    public var sizeBytes: UInt64?
    public var evidence: MatchEvidence?
    public var decision: SafetyDecision

    public init(path: String, identity: FileIdentity?, sizeBytes: UInt64?, evidence: MatchEvidence?, decision: SafetyDecision) {
        self.path = path
        self.identity = identity
        self.sizeBytes = sizeBytes
        self.evidence = evidence
        self.decision = decision
    }
}
