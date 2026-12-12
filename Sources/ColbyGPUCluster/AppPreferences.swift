import Foundation
import Observation

enum CityRenderStyle: String, Sendable {
    case voxel, sprites
}

/// The app's live settings. Only connection and scheduling settings reconfigure
/// the refresh loop; appearance, telemetry and Router controls have their own consumers.
@MainActor
@Observable
final class AppPreferences {
    static let shared = AppPreferences()

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored var onRefreshConfigurationChanged: ((RefreshConfiguration) -> Void)?

    var sshHost: String { didSet { save(sshHost, oldValue, "sshHost", refresh: true) } }
    var statusPageURL: String { didSet { save(statusPageURL, oldValue, "statusPageURL", refresh: true) } }
    var dataSourceKind: ClusterSourceKind {
        didSet { save(dataSourceKind.rawValue, oldValue.rawValue, "dataSourceKind", refresh: true) }
    }
    var localSnapshotPath: String { didSet { save(localSnapshotPath, oldValue, "localSnapshotPath", refresh: true) } }
    var hubSocketPath: String { didSet { save(hubSocketPath, oldValue, "hubSocketPath", refresh: true) } }
    var preferHubSocket: Bool { didSet { save(preferHubSocket, oldValue, "preferHubSocket", refresh: true) } }
    var privateSSHMux: Bool { didSet { save(privateSSHMux, oldValue, "privateSSHMux", refresh: true) } }
    var fallbackToStatusPage: Bool {
        didSet { save(fallbackToStatusPage, oldValue, "fallbackToStatusPage", refresh: true) }
    }
    var autoRefresh: Bool { didSet { save(autoRefresh, oldValue, "autoRefresh", refresh: true) } }
    var refreshInterval: Int { didSet { save(refreshInterval, oldValue, "refreshInterval", refresh: true) } }

    var clusterUsername: String { didSet { save(clusterUsername, oldValue, ClusterIdentity.preferenceKey) } }
    var appTheme: AppTheme { didSet { save(appTheme.rawValue, oldValue.rawValue, "appTheme") } }
    var cityRenderStyle: CityRenderStyle {
        didSet { save(cityRenderStyle.rawValue, oldValue.rawValue, "cityRenderStyle") }
    }
    var cityCycleDemo: Bool { didSet { save(cityCycleDemo, oldValue, "cityCycleDemo") } }
    var mode: PanelViewMode { didSet { save(mode.rawValue, oldValue.rawValue, "panelViewMode") } }
    var queueScope: QueueLaneScope { didSet { save(queueScope.rawValue, oldValue.rawValue, "queueLaneScope") } }
    var dioramaShowsRoute: Bool { didSet { save(dioramaShowsRoute, oldValue, "dioramaShowsRoute") } }

    var gpuTelemetryPath: String { didSet { save(gpuTelemetryPath, oldValue, GPUTelemetrySettings.pathKey) } }
    var gpuTelemetryHost: String { didSet { save(gpuTelemetryHost, oldValue, GPUTelemetrySettings.hostKey) } }

    var routerMinVRAMGB: Int { didSet { save(routerMinVRAMGB, oldValue, "routerMinVRAMGB") } }
    var routerDurationMinutes: Int { didSet { save(routerDurationMinutes, oldValue, "routerDurationMinutes") } }
    var routerRole: RouterQuery.Role { didSet { save(routerRole.rawValue, oldValue.rawValue, "routerRole") } }
    var routerGPUs: Int { didSet { save(routerGPUs, oldValue, "routerGPUs") } }
    /// 0 stores "Auto".
    var routerHostMemoryGB: Int { didSet { save(routerHostMemoryGB, oldValue, "routerHostMemoryGB") } }
    var routerCheckpointable: Bool { didSet { save(routerCheckpointable, oldValue, "routerCheckpointable") } }
    var routerShowsLedger: Bool { didSet { save(routerShowsLedger, oldValue, "routerShowsLedger") } }

    /// A nil defaults store is in-memory only (for fixtures and previews).
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        func value<T>(_ key: String, _ fallback: T) -> T { defaults?.object(forKey: key) as? T ?? fallback }
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            guard let raw = defaults?.string(forKey: key) else { return fallback }
            return T(rawValue: raw) ?? fallback
        }

        sshHost = value("sshHost", "")
        statusPageURL = value("statusPageURL", ClusterSourceDefaults.statusPageURL)
        dataSourceKind = choice("dataSourceKind", .statusPage)
        localSnapshotPath = value("localSnapshotPath", ClusterSourceDefaults.localSnapshotPath)
        hubSocketPath = value("hubSocketPath", ClusterSourceDefaults.hubSocketPath)
        preferHubSocket = value("preferHubSocket", true)
        privateSSHMux = value("privateSSHMux", false)
        fallbackToStatusPage = value("fallbackToStatusPage", false)
        autoRefresh = value("autoRefresh", true)
        refreshInterval = value("refreshInterval", 60)
        clusterUsername = value(ClusterIdentity.preferenceKey, "")
        appTheme = choice("appTheme", .graphite)
        cityRenderStyle = choice("cityRenderStyle", .voxel)
        cityCycleDemo = value("cityCycleDemo", false)
        mode = choice("panelViewMode", .diorama)
        queueScope = choice("queueLaneScope", .gpu)
        dioramaShowsRoute = value("dioramaShowsRoute", true)
        gpuTelemetryPath = value(GPUTelemetrySettings.pathKey, "")
        gpuTelemetryHost = value(GPUTelemetrySettings.hostKey, GPUTelemetrySettings.defaultHost)
        routerMinVRAMGB = value("routerMinVRAMGB", 40)
        routerDurationMinutes = value("routerDurationMinutes", 30)
        routerRole = choice("routerRole", .train)
        routerGPUs = value("routerGPUs", 1)
        routerHostMemoryGB = value("routerHostMemoryGB", 0)
        routerCheckpointable = value("routerCheckpointable", false)
        routerShowsLedger = value("routerShowsLedger", false)
    }

    var source: ClusterSource {
        ClusterSourceResolution.source(
            kind: dataSourceKind.rawValue, url: statusPageURL, host: sshHost,
            localPath: localSnapshotPath, privateMux: privateSSHMux, hubPath: hubSocketPath
        )
    }

    var refreshConfiguration: RefreshConfiguration {
        RefreshConfiguration(
            source: source, enabled: autoRefresh, interval: refreshInterval,
            fallbackToStatusPage: fallbackToStatusPage, hubSocketPath: hubSocketPath,
            preferHubSocket: preferHubSocket, sshHost: sshHost, privateSSHMux: privateSSHMux
        )
    }

    var routerQuery: RouterQuery {
        RouterQuery(
            minVRAMGB: routerMinVRAMGB, durationMinutes: routerDurationMinutes,
            role: routerRole, gpus: routerGPUs, hostMemoryGB: routerHostMemoryGB,
            checkpointable: routerCheckpointable
        )
    }

    private func save<T: Equatable>(_ value: T, _ previous: T, _ key: String, refresh: Bool = false) {
        guard value != previous else { return }
        defaults?.set(value, forKey: key)
        if refresh { onRefreshConfigurationChanged?(refreshConfiguration) }
    }
}
