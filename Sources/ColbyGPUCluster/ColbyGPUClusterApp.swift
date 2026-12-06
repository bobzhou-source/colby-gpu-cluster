import AppKit
import Network
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var previewWindow: NSWindow?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var networkMonitor: NWPathMonitor?
    private var defaultsObserver: NSObjectProtocol?

    func applicationWillTerminate(_ notification: Notification) {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        networkMonitor?.cancel()
        ClusterStore.shared.shutdown()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CityRenderHarness.runIfRequested() {
            NSApp.terminate(nil)
            return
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

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in Self.applyRefreshPreferences() }
        }
        Self.applyRefreshPreferences()
        ClusterStore.shared.startMenuBarClock()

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

    private static func applyRefreshPreferences() {
        let defaults = UserDefaults.standard
        let sshHost = defaults.string(forKey: "sshHost") ?? ""
        let privateSSHMux = defaults.bool(forKey: "privateSSHMux")
        let hubPath = defaults.string(forKey: "hubSocketPath") ?? ClusterSourceDefaults.hubSocketPath
        let source = ClusterSourceResolution.source(
            kind: defaults.string(forKey: "dataSourceKind") ?? ClusterSourceKind.statusPage.rawValue,
            url: defaults.string(forKey: "statusPageURL") ?? ClusterSourceDefaults.statusPageURL,
            host: sshHost,
            localPath: defaults.string(forKey: "localSnapshotPath") ?? ClusterSourceDefaults.localSnapshotPath,
            privateMux: privateSSHMux,
            hubPath: hubPath
        )
        ClusterStore.shared.configureRefresh(.init(
            source: source,
            enabled: defaults.object(forKey: "autoRefresh") as? Bool ?? true,
            interval: defaults.object(forKey: "refreshInterval") as? Int ?? 60,
            fallbackToStatusPage: defaults.bool(forKey: "fallbackToStatusPage"),
            hubSocketPath: hubPath,
            preferHubSocket: defaults.object(forKey: "preferHubSocket") as? Bool ?? true,
            sshHost: sshHost,
            privateSSHMux: privateSSHMux
        ))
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
