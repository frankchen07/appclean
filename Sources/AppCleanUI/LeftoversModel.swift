import AppCleanCore
import Foundation

/// UI state around LeftoverScanner and Remover.removeLeftovers. Review items start unchecked;
/// Remover re-checks every owner against a fresh index, so nothing here can widen what gets trashed.
@MainActor
final class LeftoversModel: ObservableObject {
    enum Phase: Equatable {
        case idle, scanning, preview, removing, done
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var scan: LeftoverScan?
    @Published private(set) var records: [TrashRecord] = []
    @Published var deselected: Set<String> = []
    @Published var errorMessage: String?

    var targets: [RemovalTarget] { scan?.removalTargets(deselected: deselected) ?? [] }
    var targetBytes: UInt64 { scan?.selectedBytes(deselected: deselected) ?? 0 }

    func start() {
        guard phase != .scanning, phase != .removing else { return }
        records = []
        let previous = deselected
        Task { await rescan(keepingUnchecks: previous) }
    }

    /// Review items always start unchecked; earlier unchecks still apply so a rescan never re-checks anything.
    private func rescan(keepingUnchecks previous: Set<String>) async {
        phase = .scanning
        let scanned = await Task.detached {
            let context = CleanupContext.current()
            let index = OwnershipIndex.current(context: context, log: .default(home: context.home), remember: true)
            return LeftoverScanner.scan(context: context, index: index)
        }.value
        scan = scanned
        deselected = scanned.defaultDeselection.union(scanned.carryOver(deselected: previous))
        phase = .preview
    }

    func remove() {
        guard phase == .preview else { return }
        let targets = targets
        let previous = deselected
        phase = .removing
        Task {
            do {
                records = try await Task.detached {
                    try Remover.live(context: .current()).removeLeftovers(targets: targets)
                }.value
                phase = .done
            } catch {
                report("\(error)\n\nItems moved before this point are listed in History.")
                await rescan(keepingUnchecks: previous)
            }
        }
    }

    private func report(_ message: String) {
        errorMessage = errorMessage.map { "\($0)\n\n\(message)" } ?? message
    }
}
