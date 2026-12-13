import AppCleanCore
import AppKit
import SwiftUI

enum Formatting {
    /// "~/Library/Caches/x" instead of the full home path.
    static func path(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

/// One audit record: outcome, original path, reason, and a way to find it in the Trash.
struct RecordRow: View {
    let record: TrashRecord

    var body: some View {
        HStack {
            Image(systemName: record.result == .trashed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(record.result == .trashed ? .green : .orange)
            VStack(alignment: .leading) {
                Text(Formatting.path(record.originalPath))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(record.originalPath)
                if let reason = record.reason {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let trashed = record.trashedPath {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: trashed)])
                }
            }
        }
    }
}
