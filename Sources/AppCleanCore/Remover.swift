import AppKit
import Foundation

public struct RemovalTarget: Codable, Equatable, Sendable {
    public var path: String
    public var identity: FileIdentity

    public init(path: String, identity: FileIdentity) {
        self.path = path
        self.identity = identity
    }
}

public enum RemovalError: Error, Equatable, CustomStringConvertible {
    case runningAsRoot
    case appRunning(String)
    case auditLogFailed(path: String, trashedTo: String?, error: String)

    public var description: String {
        switch self {
        case .runningAsRoot: "refusing to run as root; appclean only cleans the current user's files"
        case .appRunning(let name): "\(name) is running; quit it and try again"
        case .auditLogFailed(let path, let trashedTo, let error):
            "audit log write failed (\(error)); stopped. Last item \(path) was "
                + (trashedTo.map { "moved to \($0)" } ?? "not moved") + "; remaining items were left in place"
        }
    }
}

/// Moves targets to Trash. Re-derives every safety decision itself instead of trusting the caller.
public struct Remover {
    public var context: CleanupContext
    public var trasher: Trasher
    public var log: TransactionLog
    public var isRunning: (String) -> Bool
    public var spotlight: (String, [URL]) -> [URL]
    /// Rebuilt for every leftover removal so an app installed since the scan protects its files again.
    public var ownership: () -> OwnershipIndex

    public init(context: CleanupContext, trasher: Trasher, log: TransactionLog,
                isRunning: @escaping (String) -> Bool = Remover.isRunningOnSystem,
                spotlight: @escaping (String, [URL]) -> [URL] = AppLocator.spotlightBundleIDSearch,
                ownership: (() -> OwnershipIndex)? = nil) {
        self.context = context
        self.trasher = trasher
        self.log = log
        self.isRunning = isRunning
        self.spotlight = spotlight
        self.ownership = ownership ?? { OwnershipIndex.current(context: context, log: log) }
    }

    /// Real Trash, default audit log.
    public static func live(context: CleanupContext) -> Remover {
        Remover(context: context, trasher: FileManagerTrasher(), log: .default(home: context.home))
    }

    public static func isRunningOnSystem(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    public func remove(appURL: URL, targets: [RemovalTarget]) throws -> [TrashRecord] {
        try refuseRoot()
        let app = try AppInfo.load(from: appURL)
        if app.identity.allBundleIDs.contains(where: isRunning) {
            throw RemovalError.appRunning(app.identity.name)
        }
        try log.prepare()
        let duplicates = AppLocator.otherInstalls(of: app, appRoots: context.appRoots, spotlight: spotlight)

        // App bundle last: if anything fails midway, the app is still there to retry with.
        let ordered = targets.filter { $0.path != app.url.path } + targets.filter { $0.path == app.url.path }
        return try trash(ordered, appPath: app.url.path, action: "trash") { target in
            let evaluation = SafetyPolicy.evaluate(path: target.path, app: app, context: context,
                                                   duplicates: duplicates, expectedIdentity: target.identity)
            return (app.identity.bundleID, evaluation.decision.blockReason)
        }
    }

    /// Leftovers of apps that are already gone. Each target's owner is re-checked against a fresh index.
    public func removeLeftovers(targets: [RemovalTarget]) throws -> [TrashRecord] {
        try refuseRoot()
        try log.prepare()
        let index = ownership()
        return try trash(targets, appPath: nil, action: "trash-leftover") { target in
            let leftover = LeftoverPolicy.evaluate(path: target.path, index: index, context: context,
                                                   expectedIdentity: target.identity)
            if leftover.tier != .blocked, let problem = index.degraded.first {
                return (leftover.ownerID ?? "", "installed-app check is incomplete (\(problem)); try again")
            }
            return (leftover.ownerID ?? "", leftover.tier == .blocked ? leftover.reason : nil)
        }
    }

    private func refuseRoot() throws {
        guard context.uid != 0, getuid() != 0, geteuid() != 0 else { throw RemovalError.runningAsRoot }
    }

    /// evaluate returns the owning bundle ID and a block reason, or nil when the target may go to Trash.
    private func trash(_ targets: [RemovalTarget], appPath: String?, action: String,
                       evaluate: (RemovalTarget) -> (bundleID: String, blockReason: String?)) throws -> [TrashRecord] {
        var seen = Set<String>()
        var records: [TrashRecord] = []
        for target in targets where seen.insert(target.path).inserted {
            let (bundleID, blockReason) = evaluate(target)
            let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
            var record = TrashRecord(timestamp: now, appBundleID: bundleID, appPath: appPath,
                                     originalPath: target.path, trashedPath: nil, action: action,
                                     result: .blocked, reason: nil)
            if let blockReason {
                record.reason = blockReason
            } else {
                do {
                    record.trashedPath = try trasher.trash(URL(fileURLWithPath: target.path))?.path
                    record.result = .trashed
                } catch {
                    record.result = .failed
                    record.reason = error.localizedDescription
                }
            }
            records.append(record)
            do {
                try log.append(record)
            } catch {
                throw RemovalError.auditLogFailed(path: record.originalPath, trashedTo: record.trashedPath,
                                                  error: error.localizedDescription)
            }
        }
        return records
    }
}
