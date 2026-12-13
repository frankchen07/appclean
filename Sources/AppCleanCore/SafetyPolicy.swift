import Foundation

public enum SafetyPolicy {
    public struct Evaluation: Equatable, Sendable {
        public var evidence: MatchEvidence?
        public var decision: SafetyDecision
        public var identity: FileIdentity?
    }

    /// Re-derives evidence and eligibility from the path alone; never trusts a caller's claims about it.
    /// Hard blocks (path, ownership, shared roots, ambiguous app identity) always win over confidence.
    /// `duplicates`: other bundles in the Applications folders claiming the same bundle ID
    /// (see `AppLocator.otherInstalls`); required so a caller can't forget it and fail open.
    public static func evaluate(path: String, app: AppInfo, context: CleanupContext, duplicates: [String],
                                expectedIdentity: FileIdentity? = nil) -> Evaluation {
        let isAppBundle = path == app.url.path
        let entryName = String(path[(path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex)...])
        let nameEvidence = Matcher.match(entryName: entryName, app: app.identity)
        let displayEvidence = isAppBundle ? MatchEvidence(kind: .appBundle, confidence: .high) : nameEvidence

        func blocked(_ reason: String, _ evidence: MatchEvidence?, _ identity: FileIdentity? = nil) -> Evaluation {
            Evaluation(evidence: evidence, decision: .blocked(reason), identity: identity)
        }

        if app.identity.bundleID.lowercased().hasPrefix("com.apple.") {
            return blocked("Apple apps are part of macOS", displayEvidence)
        }
        let accepted: PathCheck.Accepted
        switch PathValidator.check(path, context: context, expectedIdentity: expectedIdentity) {
        case .blocked(let reason): return blocked(reason, displayEvidence)
        case .ok(let ok): accepted = ok
        }

        switch accepted.rootKind {
        case .applications:
            guard isAppBundle else { return blocked("an app other than the selected one", nameEvidence, accepted.identity) }
            return Evaluation(evidence: displayEvidence, decision: .approved, identity: accepted.identity)
        case .library(let removable):
            // Leftovers are keyed off the app's self-declared bundle ID, so that ID must be unambiguous.
            guard context.appRoots.contains(where: { PathValidator.isUnder(app.url.path, $0.path) }) else {
                return blocked("the selected app is not in an Applications folder", nameEvidence, accepted.identity)
            }
            if let other = duplicates.first {
                return blocked("another installed app has the same bundle ID (\(other))", nameEvidence, accepted.identity)
            }
            guard let evidence = nameEvidence else { return blocked("no association with the app", nil, accepted.identity) }
            guard removable else { return blocked("shared group container; other apps may depend on it", evidence, accepted.identity) }
            let nameOptIn = evidence.confidence == .low && context.includeNameMatches
                && (evidence.kind == .appName || evidence.kind == .executableName)
            guard evidence.confidence == .high || nameOptIn else {
                return blocked("\(evidence.confidence.rawValue) confidence (\(evidence.kind.rawValue)) does not authorize removal", evidence, accepted.identity)
            }
            return Evaluation(evidence: evidence, decision: .approved, identity: accepted.identity)
        }
    }
}
