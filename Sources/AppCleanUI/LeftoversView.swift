import AppCleanCore
import SwiftUI

struct LeftoversView: View {
    @EnvironmentObject private var model: LeftoversModel
    @State private var confirming = false

    var body: some View {
        content
            .alert("Can't continue", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            VStack(spacing: 12) {
                Text("Find files left behind by apps you already deleted.")
                    .foregroundStyle(.secondary)
                Button("Scan for leftovers") { model.start() }
                    .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .scanning:
            ProgressView("Checking what's still installed…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .preview:
            if let scan = model.scan { preview(scan) }
        case .removing:
            ProgressView("Moving to Trash…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done:
            done
        }
    }

    private func preview(_ scan: LeftoverScan) -> some View {
        VStack(spacing: 0) {
            List {
                Section("Ready to trash (\(scan.ready.count))") {
                    if scan.ready.isEmpty { Text("Nothing found.").foregroundStyle(.secondary) }
                    groups(scan.groups(.ready), groupToggle: true)
                }
                Section {
                    if scan.review.isEmpty { Text("Nothing found.").foregroundStyle(.secondary) }
                    groups(scan.groups(.review), groupToggle: false)
                } header: {
                    Text("Review (\(scan.review.count))")
                } footer: {
                    Text("No installed app claims these, but command-line tools or other apps may still use them. A recent date usually means something still uses it. Tick only what you recognize.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    DisclosureGroup("Still owned or protected (\(scan.blocked.count))") {
                        ForEach(scan.blocked, id: \.path) { leftover in
                            VStack(alignment: .leading, spacing: 2) {
                                row(leftover)
                                Text(leftover.reason).font(.caption).foregroundStyle(.orange)
                            }
                        }
                    }
                }
                if !scan.warnings.isEmpty {
                    Section("Warnings") {
                        ForEach(scan.warnings, id: \.self) { Text($0).font(.caption) }
                    }
                }
            }
            Divider()
            footer
        }
    }

    /// Review groups get no group checkbox: each review item is ticked on its own, after recognizing it.
    private func groups(_ groups: [LeftoverGroup], groupToggle: Bool) -> some View {
        ForEach(groups, id: \.key) { group in
            let header = HStack {
                Text(group.name ?? group.key ?? "Unknown owner").fontWeight(.medium)
                if group.name != nil, let key = group.key { Text(key).foregroundStyle(.secondary) }
                Text("\(group.items.count) item\(group.items.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                Spacer()
                Text(DisplayFormat.bytes(group.bytes)).monospacedDigit().frame(width: 80, alignment: .trailing)
            }
            if groupToggle {
                Toggle(isOn: selection(group.items.map(\.path))) { header }
            } else {
                header
            }
            ForEach(group.items, id: \.path) { leftover in
                Toggle(isOn: selection([leftover.path])) { row(leftover) }
                    .padding(.leading, 20)
                    .help(leftover.reason)
            }
        }
    }

    private func row(_ leftover: Leftover) -> some View {
        HStack {
            Text(Formatting.path(leftover.path))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(leftover.path)
            Spacer()
            if let modified = leftover.modified {
                Text(modified, format: .dateTime.year().month().day())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(DisplayFormat.bytes(leftover.sizeBytes))
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
        }
    }

    private var footer: some View {
        HStack {
            Button("Scan again") { model.start() }
            Spacer()
            Text(DisplayFormat.bytes(model.targetBytes)).monospacedDigit()
            Button("Move \(model.targets.count) items to Trash") { confirming = true }
                .keyboardShortcut(.defaultAction)
                .disabled(model.targets.isEmpty)
        }
        .padding()
        .confirmationDialog(
            "Move \(model.targets.count) items (\(DisplayFormat.bytes(model.targetBytes))) to Trash?",
            isPresented: $confirming
        ) {
            Button("Move to Trash", role: .destructive) { model.remove() }
        } message: {
            Text("Each item's owner is checked again right before it moves. You can restore them from the Trash.")
        }
    }

    private var done: some View {
        VStack(spacing: 0) {
            List(model.records, id: \.originalPath) { RecordRow(record: $0) }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if model.records.contains(where: { $0.result == .failed && $0.originalPath.contains("/Library/Containers/") }) {
                    Text("macOS protects app containers. To move them, give appclean Full Disk Access in System Settings › Privacy & Security, then scan again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    let moved = model.records.filter { $0.result == .trashed }.count
                    Text("\(moved) of \(model.records.count) moved to Trash")
                    Spacer()
                    Button("Scan again") { model.start() }
                }
            }
            .padding()
        }
    }

    /// On when every path is checked; setting it checks or unchecks them all.
    private func selection(_ paths: [String]) -> Binding<Bool> {
        Binding(
            get: { model.deselected.isDisjoint(with: paths) },
            set: { selected in
                if selected { model.deselected.subtract(paths) } else { model.deselected.formUnion(paths) }
            }
        )
    }
}
