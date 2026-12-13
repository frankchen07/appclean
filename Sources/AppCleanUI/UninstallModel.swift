import AppCleanCore
import AppKit
import Foundation

/// UI state around the same Scanner/Remover the CLI uses. Remover re-validates everything,
/// so nothing here can widen what gets trashed; selection can only shrink it.
@MainActor
final class UninstallModel: ObservableObject {
    enum Phase: Equatable {
        case idle, scanning, preview, removing, done
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var result: ScanResult?
    @Published private(set) var records: [TrashRecord] = []
    @Published var deselected: Set<String> = []
    @Published var errorMessage: String?
    @Published var includeNameMatches = false {
        didSet {
            if oldValue != includeNameMatches, phase == .preview, let url = result?.app.url {
                Task { await scan(url, keepSelection: true) }
            }
        }
    }

    private var currentURL: URL?

    var targets: [RemovalTarget] { result?.removalTargets(deselected: deselected) ?? [] }
    var targetBytes: UInt64 { result?.selectedBytes(deselected: deselected) ?? 0 }

    func load(_ url: URL) {
        guard phase != .removing else {
            errorMessage = "Wait for the current removal to finish."
            return
        }
        guard url.pathExtension == "app" else {
            errorMessage = "Drop an application (.app)."
            return
        }
        // Only this running copy; other copies of appclean are refused by Remover's is-running check.
        if url.resolvingSymlinksInPath().path == Bundle.main.bundleURL.resolvingSymlinksInPath().path {
            errorMessage = "appclean can't uninstall itself."
            return
        }
        Task { await scan(url, keepSelection: false) }
    }

    /// keepSelection: a rescan of the same app must never re-check something the user unchecked.
    private func scan(_ url: URL, keepSelection: Bool) async {
        currentURL = url
        phase = .scanning
        let previousDeselection = keepSelection ? deselected : []
        if !keepSelection {
            result = nil
            records = []
        }
        let includeNameMatches = includeNameMatches
        do {
            let scanned = try await Task.detached {
                let context = CleanupContext.current(includeNameMatches: includeNameMatches)
                return Scanner.scan(app: try AppInfo.load(from: url), context: context)
            }.value
            guard currentURL == url else { return } // a newer drop replaced this one
            result = scanned
            deselected = scanned.carryOver(deselected: previousDeselection)
            phase = .preview
        } catch {
            guard currentURL == url else { return }
            report(String(describing: error))
            result = nil
            phase = .idle
        }
    }

    func remove() {
        guard phase == .preview, let result else { return }
        let identity = result.app.identity
        if identity.allBundleIDs.contains(where: Remover.isRunningOnSystem) {
            errorMessage = "\(identity.name) is running. Quit it first, then try again."
            return
        }
        let targets = targets
        let appURL = result.app.url
        let includeNameMatches = includeNameMatches
        phase = .removing
        Task {
            do {
                records = try await Task.detached {
                    let context = CleanupContext.current(includeNameMatches: includeNameMatches)
                    return try Remover.live(context: context).remove(appURL: appURL, targets: targets)
                }.value
                phase = .done
            } catch {
                report("\(error)\n\nItems moved before this point are listed in History.")
                // Rescan so the list shows what is actually still there; keep the user's unchecks.
                if FileManager.default.fileExists(atPath: appURL.path) {
                    await scan(appURL, keepSelection: true)
                } else {
                    reset()
                }
            }
        }
    }

    func reset() {
        currentURL = nil
        result = nil
        records = []
        deselected = []
        phase = .idle
    }

    /// Appends instead of replacing, so a follow-up error can't hide the one that explains what moved.
    private func report(_ message: String) {
        errorMessage = errorMessage.map { "\($0)\n\n\(message)" } ?? message
    }
}
