import AppCleanCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct UninstallView: View {
    @EnvironmentObject private var model: UninstallModel
    @State private var dropTargeted = false
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            dropZone
            Divider()
            content
        }
        .alert("Can't continue", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var dropZone: some View {
        HStack {
            Image(systemName: "arrow.down.app")
                .font(.title2)
            Text("Drop an app here")
            Text("or")
                .foregroundStyle(.secondary)
            Button("Choose…", action: choose)
            Spacer()
        }
        .padding()
        .background(dropTargeted ? Color.accentColor.opacity(0.15) : Color.clear)
        .disabled(model.phase == .removing)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.load(url)
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            placeholder("Drop an app to see what it left behind.")
        case .scanning:
            ProgressView("Scanning…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .preview:
            if let result = model.result { preview(result) }
        case .removing:
            ProgressView("Moving to Trash…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done:
            done
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func preview(_ result: ScanResult) -> some View {
        VStack(spacing: 0) {
            header(result)
            Divider()
            List {
                Section("Will move to Trash (\(result.approved.count))") {
                    if result.approved.isEmpty { Text("Nothing is approved for removal.").foregroundStyle(.secondary) }
                    ForEach(result.approved, id: \.path) { candidate in
                        Toggle(isOn: selection(candidate.path)) { row(candidate) }
                    }
                }
                if !result.blocked.isEmpty {
                    Section("Blocked (\(result.blocked.count))") {
                        ForEach(result.blocked, id: \.path) { candidate in
                            VStack(alignment: .leading, spacing: 2) {
                                row(candidate)
                                Text(candidate.decision.blockReason ?? "")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            .padding(.leading, 20)
                        }
                    }
                }
                if !result.warnings.isEmpty {
                    Section("Warnings") {
                        ForEach(result.warnings, id: \.self) { Text($0).font(.caption) }
                    }
                }
            }
            Divider()
            footer
        }
    }

    private func header(_ result: ScanResult) -> some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: result.app.url.path))
                .resizable()
                .frame(width: 48, height: 48)
            VStack(alignment: .leading) {
                Text(result.app.identity.name).font(.title2.bold())
                Text("\(result.app.identity.bundleID)  ·  team \(result.app.identity.teamID ?? "unverified")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Text(DisplayFormat.bytes(model.targetBytes)).font(.title3.monospacedDigit())
        }
        .padding()
    }

    private func row(_ candidate: Candidate) -> some View {
        HStack {
            Text(Formatting.path(candidate.path))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(candidate.path)
            Spacer()
            Text(DisplayFormat.evidence(candidate.evidence))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(DisplayFormat.bytes(candidate.sizeBytes))
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Even user-level data can matter (settings, licenses, local documents). Items go to Trash and can be restored from there.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Toggle("Include name-only matches", isOn: $model.includeNameMatches)
                    .help("Also approve folders named exactly like the app. Never overrides other safety checks.")
                Spacer()
                Button("Move \(model.targets.count) items to Trash") { confirming = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.targets.isEmpty)
            }
        }
        .padding()
        .confirmationDialog(
            "Move \(model.targets.count) items (\(DisplayFormat.bytes(model.targetBytes))) to Trash?",
            isPresented: $confirming
        ) {
            Button("Move to Trash", role: .destructive) { model.remove() }
        } message: {
            Text("Each item is re-checked right before it moves. You can restore them from the Trash.")
        }
    }

    private var done: some View {
        VStack(spacing: 0) {
            List(model.records, id: \.originalPath) { RecordRow(record: $0) }
            Divider()
            HStack {
                let moved = model.records.filter { $0.result == .trashed }.count
                Text("\(moved) of \(model.records.count) moved to Trash")
                Spacer()
                Button("Uninstall another app") { model.reset() }
            }
            .padding()
        }
    }

    private func selection(_ path: String) -> Binding<Bool> {
        Binding(
            get: { !model.deselected.contains(path) },
            set: { selected in
                if selected { model.deselected.remove(path) } else { model.deselected.insert(path) }
            }
        )
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.load(url) }
    }
}
