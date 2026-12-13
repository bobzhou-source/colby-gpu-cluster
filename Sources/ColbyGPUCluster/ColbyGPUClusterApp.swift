import AppKit
import Darwin
import Network
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var previewWindow: NSWindow?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var networkMonitor: NWPathMonitor?

    func applicationWillTerminate(_ notification: Notification) {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        ClusterStore.shared.preferences.onRefreshConfigurationChanged = nil
        networkMonitor?.cancel()
        ClusterStore.shared.shutdown()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let status = CityRenderHarness.runIfRequested() ?? CityRenderBenchmark.runIfRequested() {
            exit(status)
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { ClusterStore.shared.systemWillSleep() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { _ = ClusterStore.shared.systemDidWake() }
        }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let satisfied = path.status == .satisfied
            MainActor.assumeIsolated { _ = ClusterStore.shared.networkPathChanged(isSatisfied: satisfied) }
        }
        monitor.start(queue: .main)
        networkMonitor = monitor

        let store = ClusterStore.shared
        store.preferences.onRefreshConfigurationChanged = { [weak store] configuration in
            store?.configureRefresh(configuration)
        }
        store.configureRefresh(store.preferences.refreshConfiguration)
        store.startMenuBarClock()

        guard ProcessInfo.processInfo.arguments.contains("--preview") else { return }

        let controller = NSHostingController(
            rootView: MenuBarPanel(store: .shared)
                .frame(width: 460, height: 600)
        )
        let window = NSWindow(contentViewController: controller)
        window.title = "Colby GPU Cluster Preview"
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(width: 460, height: 600))
        window.center()
        window.makeKeyAndOrderFront(nil)
        previewWindow = window
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct ColbyGPUClusterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = ClusterStore.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel(store: store)
        } label: {
            MenuBarStatusLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            AppSettingsView()
        }
    }
}
