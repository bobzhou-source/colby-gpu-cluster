import ServiceManagement
import SwiftUI

enum LaunchAtLoginServiceStatus {
    case enabled
    case requiresApproval
    case disabled
}

enum LaunchAtLoginToggleState: Equatable {
    case enabled
    case approvalPending
    case disabled

    init(serviceStatus: LaunchAtLoginServiceStatus) {
        switch serviceStatus {
        case .enabled:
            self = .enabled
        case .requiresApproval:
            self = .approvalPending
        case .disabled:
            self = .disabled
        }
    }

    var isOn: Bool {
        self != .disabled
    }

    static var current: Self {
        switch SMAppService.mainApp.status {
        case .enabled:
            .enabled
        case .requiresApproval:
            .approvalPending
        default:
            .disabled
        }
    }
}


struct AppSettingsView: View {
    @AppStorage("sshHost") private var sshHost = ""
    @AppStorage(ClusterIdentity.preferenceKey) private var clusterUsername = ""
    @AppStorage("statusPageURL") private var statusPageURL = ClusterSourceDefaults.statusPageURL
    @AppStorage("dataSourceKind") private var dataSourceKind = ClusterSourceKind.statusPage.rawValue
    @AppStorage("localSnapshotPath") private var localSnapshotPath = ClusterSourceDefaults.localSnapshotPath
    @AppStorage("hubSocketPath") private var hubSocketPath = ClusterSourceDefaults.hubSocketPath
    @AppStorage("preferHubSocket") private var preferHubSocket = true
    @AppStorage("privateSSHMux") private var privateSSHMux = false
    @AppStorage("fallbackToStatusPage") private var fallbackToStatusPage = false
    @AppStorage("autoRefresh") private var autoRefresh = true
    @AppStorage("refreshInterval") private var refreshInterval = 60
    @AppStorage("appTheme") private var appTheme = AppTheme.graphite.rawValue
    @AppStorage("cityCycleDemo") private var cityCycleDemo = false
    @AppStorage(GPUTelemetrySettings.pathKey) private var gpuTelemetryPath = ""
    @AppStorage(GPUTelemetrySettings.hostKey) private var gpuTelemetryHost = GPUTelemetrySettings.defaultHost
    @State private var launchAtLoginState = LaunchAtLoginToggleState.current
    @State private var launchAtLoginError: String?
    @State private var store = ClusterStore.shared
    @State private var telemetryReloadTask: Task<Void, Never>?

    private var source: ClusterSource {
        ClusterSourceResolution.source(
            kind: dataSourceKind, url: statusPageURL, host: sshHost,
            localPath: localSnapshotPath, privateMux: privateSSHMux, hubPath: hubSocketPath
        )
    }

    private var isHubSource: Bool {
        if case .hubSocket = source { true } else { false }
    }

    private var usesHubSocket: Bool {
        isHubSource || (source.usesSSH && preferHubSocket)
    }

    private var refreshMinimum: Int {
        RefreshLoopPolicy.minimumInterval(forSource: source)
    }

    private var activeSourceDescription: String {
        if source == store.activeSource {
            if let badge = store.activeTransportBadge { return badge }
            if let fallback = store.statusPageFallbackMessage { return fallback }
        }
        guard source.isConfigured else { return "Not configured" }
        if source.usesSSH { return "SSH · \(source.displayName)" }
        if let path = source.localSnapshotPath { return path }
        if let path = source.hubSocketPath { return "Local hub · \(path)" }
        return "Status page · \(source.displayName)"
    }

    private var effectiveRefreshInterval: Int {
        RefreshLoopPolicy.effectiveInterval(refreshInterval, minimum: refreshMinimum)
    }

    private var refreshIntervalBinding: Binding<Int> {
        Binding(
            get: { effectiveRefreshInterval },
            set: { refreshInterval = $0 }
        )
    }

    var body: some View {
        TabView {
            Form {
                Section("Data source") {
                    Picker("Source", selection: $dataSourceKind) {
                        ForEach(ClusterSourceKind.allCases, id: \.rawValue) { kind in
                            Text(kind.title).tag(kind.rawValue)
                        }
                    }
                    .pickerStyle(.menu)

                    if source.usesSSH {
                        Toggle("Prefer local hub", isOn: $preferHubSocket)
                    }
                    if usesHubSocket {
                        TextField("Hub socket path", text: $hubSocketPath, prompt: Text(ClusterSourceDefaults.hubSocketPath))
                            .textFieldStyle(.roundedBorder)
                            .help("Clear the field to use the default socket path.")
                    }

                    if source.usesSSH || isHubSource {
                        TextField(
                            source.usesSSH ? "SSH host" : "Fallback SSH host",
                            text: $sshHost,
                            prompt: Text("login-node.example.edu")
                        )
                        .textFieldStyle(.roundedBorder)
                        Toggle("Use an app-private SSH connection", isOn: $privateSSHMux)
                            .help("Otherwise, the app reuses the shared SSH connection.")
                        Toggle("Fall back to Colby’s public status page", isOn: $fallbackToStatusPage)
                            .help("Public status has GPU counts but no jobs or queue.")
                        Text(connectionDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if source.localSnapshotPath != nil {
                        TextField("Snapshot file", text: $localSnapshotPath, prompt: Text(ClusterSourceDefaults.localSnapshotPath))
                            .textFieldStyle(.roundedBorder)
                        Text("Reads an existing harness snapshot without SSH or HTTP. Clear the field to use the default path.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        TextField("Status page URL", text: $statusPageURL, prompt: Text(ClusterSourceDefaults.statusPageURL))
                            .textFieldStyle(.roundedBorder)
                        Text("Recommended. Colby HPC's public GPU page or a colby-gpu-status/1 JSON feed. No SSH login needed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("Active") {
                        Text(activeSourceDescription)
                            .font(.caption)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .foregroundStyle(source.isConfigured ? Color.secondary : Color.orange)
                    }
                }

                Section("Refresh") {
                    Toggle("Refresh automatically", isOn: $autoRefresh)
                    Stepper(
                        "Every \(effectiveRefreshInterval) seconds",
                        value: refreshIntervalBinding,
                        in: refreshMinimum...RefreshLoopPolicy.maximumInterval,
                        step: 30
                    )
                        .disabled(!autoRefresh)
                    Text("With automatic refresh on, the hub streams updates while connected. SSH polls at least 60 seconds apart; pages and files at least 30 seconds apart. Failures back off up to 15 minutes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Startup") {
                    Toggle(
                        "Start at login",
                        isOn: Binding(
                            get: { launchAtLoginState.isOn },
                            set: { setLaunchAtLogin($0) }
                        )
                    )
                    if let launchAtLoginError {
                        Text(launchAtLoginError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("Advanced") {
                    TextField("Cluster username", text: $clusterUsername, prompt: Text(NSUserName()))
                        .textFieldStyle(.roundedBorder)
                    Text("Highlights your jobs. Leave blank to detect your SSH username automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Connection", systemImage: "network") }

            Form {
                Section("Display") {
                    Picker("Theme", selection: $appTheme) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.title).tag(theme.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                    Toggle(isOn: $cityCycleDemo) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Preview day and night")
                            Text("Shows a full day in 90 seconds")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Appearance", systemImage: "paintpalette") }

            Form {
                Section("Measured GPU telemetry") {
                    if source.localSnapshotPath != nil {
                        Text("Telemetry is shown only when the harness includes a measurement in the local snapshot. The app never starts collection.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        TextField(
                            "Telemetry file",
                            text: $gpuTelemetryPath,
                            prompt: Text("~/path/to/gpu-telemetry.json")
                        )
                        .textFieldStyle(.roundedBorder)
                        Text(telemetryDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Feed's cluster", text: $gpuTelemetryHost)
                            .textFieldStyle(.roundedBorder)
                        Text("Readings only appear when the connection's host matches this one. For a status page, set it to the host the feed describes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Current source") {
                    telemetryStatus
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Telemetry", systemImage: "waveform.path.ecg") }
            .task { await store.refreshGPUTelemetry(host: telemetryHost) }
        }
        // Attached to the whole window: the connection fields live on another tab, and
        // an unselected tab's modifiers do not run.
        .onChange(of: gpuTelemetryPath) { _, _ in reloadTelemetry() }
        .onChange(of: gpuTelemetryHost) { _, _ in reloadTelemetry(afterTyping: false) }
        .onChange(of: sshHost) { _, _ in reloadTelemetry(afterTyping: false) }
        .onChange(of: statusPageURL) { _, _ in reloadTelemetry(afterTyping: false) }
        .onChange(of: dataSourceKind) { _, _ in reloadTelemetry(afterTyping: false) }
        .scenePadding()
        .frame(width: 470, height: 392)
    }

    private var connectionDescription: String {
        if isHubSource {
            return "Streams from the local hub. Leave the fallback SSH host blank to skip SSH if the hub is unavailable."
        }
        if preferHubSocket {
            return "Streams from the local hub when available; otherwise uses SSH. Ask the HPC admin before polling the login node."
        }
        return "Reads GPU and queue status and cached GPU readings. Ask the HPC admin before polling the login node."
    }

    private var telemetryDescription: String {
        if usesHubSocket {
            return "The hub can include cached GPU readings. An optional local file can supply a newer reading; the app never starts collection."
        }
        if source.usesSSH {
            return "Optional. SSH can also read a cached sample on the login node. The newer reading is shown; the app never starts collection."
        }
        return "Optional. Pick a local JSON file to show GPU measurements. The app never starts collection."
    }

    /// Source visibility: the file actually read, when its sample was taken,
    /// and why a reading is missing. Aged against a ticking timeline so an
    /// idle Settings window never keeps calling an old sample current.
    private var telemetryStatus: some View {
        TimelineView(.periodic(from: .now, by: 5)) { timeline in
            let snapshot = store.gpuTelemetry
            let freshness = snapshot.freshness(at: timeline.date)
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent("File") {
                    Text(snapshot.sourcePath ?? source.localSnapshotPath ?? GPUTelemetryReader.resolvedPath(gpuTelemetryPath))
                        .font(.caption)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                Text(GPUTelemetrySummaryView.sampleStatusText(
                    freshness: freshness,
                    sampledAt: snapshot.sampledAt,
                    now: timeline.date
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(GPUTelemetrySummaryView.tint(
                    freshness, palette: (AppTheme(rawValue: appTheme) ?? .graphite).palette,
                    hasReadError: snapshot.readError != nil
                ))
                Text(telemetryMeasurementSummary(snapshot))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let readError = snapshot.readError {
                    Text("Last read failed: \(readError)")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .lineLimit(3)
                }
                if isHostMismatched {
                    Text("Local file is ignored: its cluster must match the connection’s host.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Button("Read source again") {
                    if source.localSnapshotPath != nil {
                        Task { await store.refresh(source: source) }
                    } else {
                        reloadTelemetry(afterTyping: false)
                    }
                }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func telemetryMeasurementSummary(_ telemetry: GPUTelemetrySnapshot) -> String {
        let count = telemetry.nodes.count
        if count > 0 { return "\(count) node\(count == 1 ? "" : "s") measured" }
        if store.activeSource == source, store.snapshot.nodes.isEmpty, !store.snapshot.cpuNodes.isEmpty {
            return "This snapshot contains only CPU nodes. GPU telemetry does not apply."
        }
        return "No GPU measurements in this reading"
    }

    private var telemetryConnectionHost: String? {
        if let host = source.sshHost { return host }
        if isHubSource {
            let host = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
            if !host.isEmpty { return host }
        }
        return nil
    }

    /// The host a stored reading is attributed to, mirroring `ClusterStore`.
    private var telemetryHost: String {
        telemetryConnectionHost ?? gpuTelemetryHost.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isHostMismatched: Bool {
        guard source.localSnapshotPath == nil else { return false }
        let feed = gpuTelemetryHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !gpuTelemetryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard !feed.isEmpty else { return true }
        if let host = telemetryConnectionHost {
            return host.caseInsensitiveCompare(feed) != .orderedSame
        }
        return false
    }

    /// Settings changes only re-read the configured file; they never start a
    /// collection run on the cluster. Typed edits settle briefly first so one
    /// keystroke per character does not mean one file read per character.
    private func reloadTelemetry(afterTyping: Bool = true) {
        telemetryReloadTask?.cancel()
        let host = telemetryHost
        telemetryReloadTask = Task {
            if afterTyping {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
            }
            await store.refreshGPUTelemetry(host: host)
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginState = .current
            launchAtLoginError = nil
        } catch {
            launchAtLoginState = .current
            launchAtLoginError = error.localizedDescription
        }
    }
}
