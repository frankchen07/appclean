import Foundation

/// Text shared by the CLI and the GUI.
public enum DisplayFormat {
    public static func bytes(_ count: UInt64?) -> String {
        guard let count else { return "?" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false // "0 bytes", not "Zero KB"
        return formatter.string(fromByteCount: Int64(count))
    }

    public static func evidence(_ evidence: MatchEvidence?) -> String {
        guard let evidence else { return "no match" }
        return "\(evidence.confidence.rawValue): \(evidence.kind.rawValue)"
    }
}
