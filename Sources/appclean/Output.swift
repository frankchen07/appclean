import AppCleanCore
import Foundation

/// JSON shape for `scan --json`. Marked unstable until the schema is frozen.
struct ScanReport: Encodable {
    let schemaVersion = "0-unstable"
    let app: AppInfoReport
    let approvedBytes: UInt64
    let candidates: [Candidate]
    let warnings: [String]

    struct AppInfoReport: Encodable {
        let path: String
        let identity: AppIdentity
    }

    init(_ result: ScanResult) {
        app = AppInfoReport(path: result.app.url.path, identity: result.app.identity)
        approvedBytes = result.approved.reduce(0) { $0 + ($1.sizeBytes ?? 0) }
        candidates = result.candidates
        warnings = result.warnings
    }
}

enum Output {
    static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func printScan(_ result: ScanResult) {
        let id = result.app.identity
        print("\(id.name)  \(id.bundleID)  team: \(id.teamID ?? "unverified")")
        print(result.app.url.path)

        let approved = result.approved
        print("\nWill move to Trash (\(approved.count), \(bytes(approved.reduce(0) { $0 + ($1.sizeBytes ?? 0) }))):")
        if approved.isEmpty { print("  (none)") }
        for candidate in approved {
            print("  \(pad(bytes(candidate.sizeBytes)))  \(candidate.path)  [\(evidence(candidate))]")
        }

        let blocked = result.blocked
        if !blocked.isEmpty {
            print("\nBlocked (\(blocked.count)):")
            for candidate in blocked {
                print("  \(pad(bytes(candidate.sizeBytes)))  \(candidate.path)  [\(evidence(candidate))]")
                print("             reason: \(candidate.decision.blockReason ?? "")")
            }
        }
        for warning in result.warnings { print("warning: \(warning)") }
        print("\nNote: even user-level data can matter (settings, licenses, local documents). Items go to Trash and can be restored from there.")
    }

    static func printLeftovers(_ scan: LeftoverScan, showBlocked: Bool) {
        let dates = DateFormatter()
        dates.dateStyle = .medium
        func row(_ leftover: Leftover) -> String {
            "    \(pad(bytes(leftover.sizeBytes)))  \(leftover.modified.map(dates.string) ?? "?")  \(leftover.path)"
        }
        func printGroups(_ tier: Leftover.Tier, reasons: Bool) {
            let groups = scan.groups(tier)
            if groups.isEmpty { print("  (none)") }
            for group in groups {
                let label = group.name.map { "\($0) (\(group.key ?? ""))" } ?? group.key ?? "unknown owner"
                print("  \(label)  \(group.items.count) item(s), \(bytes(group.bytes))")
                for leftover in group.items {
                    print(row(leftover))
                    if reasons { print("               reason: \(leftover.reason)") }
                }
            }
        }
        print("Ready to trash (\(scan.ready.count), \(bytes(scan.selectedBytes(deselected: scan.defaultDeselection)))):")
        printGroups(.ready, reasons: false)

        print("\nReview: no installed app claims these, but something else may still use them (\(scan.review.count)). Use --include-review to trash:")
        printGroups(.review, reasons: true)

        if showBlocked {
            print("\nBlocked (\(scan.blocked.count)):")
            printGroups(.blocked, reasons: true)
        } else {
            print("\n\(scan.blocked.count) more items are still owned or protected (--show-blocked to list).")
        }
        for warning in scan.warnings { print("warning: \(warning)") }
        print("\nNote: items go to Trash and can be restored from there.")
    }

    static func printRecords(_ records: [TrashRecord]) {
        let formatter = ISO8601DateFormatter()
        for record in records {
            var line = "\(formatter.string(from: record.timestamp))  \(record.result.rawValue.padding(toLength: 7, withPad: " ", startingAt: 0))  \(record.originalPath)"
            if let trashed = record.trashedPath { line += "  ->  \(trashed)" }
            if let reason = record.reason { line += "  (\(reason))" }
            print(line)
        }
    }

    private static func evidence(_ candidate: Candidate) -> String { DisplayFormat.evidence(candidate.evidence) }

    private static func bytes(_ count: UInt64?) -> String { DisplayFormat.bytes(count) }

    private static func pad(_ text: String) -> String {
        text.count >= 9 ? text : String(repeating: " ", count: 9 - text.count) + text
    }
}
