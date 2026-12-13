import AppCleanCore
import AppKit
import SwiftUI

struct HistoryView: View {
    @State private var records: [TrashRecord] = []
    @State private var loadError: String?

    var body: some View {
        VStack(spacing: 0) {
            if let loadError {
                Text(loadError).foregroundStyle(.red).padding()
            }
            List(records) { record in
                HStack(alignment: .firstTextBaseline) {
                    Text(record.timestamp, format: .dateTime.year().month().day().hour().minute())
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 140, alignment: .leading)
                    RecordRow(record: record)
                }
            }
        }
        .frame(minWidth: 640, minHeight: 320)
        .toolbar {
            ToolbarItem {
                Button { reload() } label: { Label("Reload", systemImage: "arrow.clockwise") }
            }
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        do {
            let log = TransactionLog.default(home: CleanupContext.current().home)
            records = try log.readAll().reversed()
            loadError = nil
        } catch {
            loadError = "Could not read history: \(error.localizedDescription)"
        }
    }
}

extension TrashRecord: Identifiable {
    public var id: String { "\(timestamp.timeIntervalSince1970)|\(originalPath)" }
}
