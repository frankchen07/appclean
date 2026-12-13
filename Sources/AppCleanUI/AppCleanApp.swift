import AppKit
import SwiftUI

@main
struct AppCleanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = UninstallModel()
    @StateObject private var leftovers = LeftoversModel()

    var body: some Scene {
        Window("appclean", id: "main") {
            RootView()
                .environmentObject(model)
                .environmentObject(leftovers)
                .onAppear { delegate.model = model }
        }
        Window("History", id: "history") {
            HistoryView()
        }
    }
}

struct RootView: View {
    enum Mode: String, CaseIterable {
        case leftovers = "Leftovers"
        case uninstall = "Uninstall App"
    }

    @EnvironmentObject private var model: UninstallModel
    @EnvironmentObject private var leftovers: LeftoversModel
    @Environment(\.openWindow) private var openWindow
    @State private var mode = Mode.leftovers

    var body: some View {
        Group {
            switch mode {
            case .leftovers: LeftoversView()
            case .uninstall: UninstallView()
            }
        }
        .frame(minWidth: 680, minHeight: 520)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .disabled(model.phase == .removing || leftovers.phase == .removing)
            }
            ToolbarItem {
                Button { openWindow(id: "history") } label: { Label("History", systemImage: "clock.arrow.circlepath") }
            }
        }
        // An app opened from the Dock or "Open With" belongs on the Uninstall tab.
        .onChange(of: model.phase) { phase in
            if phase == .scanning { mode = .uninstall }
        }
    }
}

/// Handles apps dropped on the Dock icon or opened with "Open With", which can arrive before the window exists.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: UninstallModel? {
        didSet {
            if let url = pendingURL { model?.load(url) }
            pendingURL = nil
        }
    }
    private var pendingURL: URL?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        if let model { model.load(url) } else { pendingURL = url }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
