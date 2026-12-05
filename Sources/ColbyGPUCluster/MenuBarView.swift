import AppKit
import SwiftUI

enum AppShellTimestampLabel {
    static let failurePrefix = "Failed "
    static let successPrefix = "Last updated "
}


@MainActor
struct MenuBarStatusPresentation {
    let text: String
    let symbolName: String
    let accessibilityLabel: String

    init(store: ClusterStore, source: ClusterSource? = nil, staleAfter: TimeInterval = 120, now: Date = .now) {
        let matchesSource = source == nil || store.activeSource == nil || store.activeSource == source
        let summary = matchesSource && store.hasLoaded && !store.snapshot.nodes.isEmpty
            ? store.snapshot.menuBarSummary
            : nil
        text = summary?.text ?? "—"
        if matchesSource, let error = store.errorMessage {
            symbolName = "exclamationmark.triangle"
            accessibilityLabel = summary == nil
                ? "GPU availability unavailable: \(error)"
                : "GPU availability may be outdated: \(error)"
        } else if summary != nil, store.refreshState(at: now, staleAfter: staleAfter) == .stale {
            symbolName = "clock.arrow.circlepath"
            accessibilityLabel = "Last known GPU availability: \(text)"
        } else {
            symbolName = "building.2.fill"
            accessibilityLabel = summary?.text ?? "Checking GPU availability"
        }
    }
}

struct MenuBarStatusLabel: View {
    let store: ClusterStore
    @AppStorage("sshHost") private var sshHost = ""
    @AppStorage("statusPageURL") private var statusPageURL = ClusterSourceDefaults.statusPageURL
    @AppStorage("dataSourceKind") private var dataSourceKind = ClusterSourceKind.statusPage.rawValue
    @AppStorage("localSnapshotPath") private var localSnapshotPath = ClusterSourceDefaults.localSnapshotPath
    @AppStorage("privateSSHMux") private var privateSSHMux = false
    @AppStorage("autoRefresh") private var autoRefresh = true
    @AppStorage("refreshInterval") private var refreshInterval = 60

    private var source: ClusterSource {
        ClusterSourceResolution.source(
            kind: dataSourceKind, url: statusPageURL, host: sshHost,
            localPath: localSnapshotPath, privateMux: privateSSHMux
        )
    }

    private var configuration: RefreshConfiguration {
        RefreshConfiguration(
            source: source,
            enabled: autoRefresh,
            interval: RefreshLoopPolicy.effectiveInterval(
                refreshInterval,
                minimum: RefreshLoopPolicy.minimumInterval(forSource: source)
            )
        )
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { timeline in
            let presentation = MenuBarStatusPresentation(
                store: store, source: source, staleAfter: Double(configuration.interval * 2), now: timeline.date
            )
            let matchesSource = store.activeSource == nil || store.activeSource == source
            let summary = matchesSource && store.hasLoaded && !store.snapshot.nodes.isEmpty
                ? store.snapshot.menuBarSummary
                : nil

            HStack(spacing: 4) {
                Image(systemName: presentation.symbolName)
                Text(presentation.text)
                    .monospacedDigit()
                if let summary {
                    skylineRibbon(summary)
                }
            }
            .fixedSize()
            .accessibilityLabel(presentation.accessibilityLabel)
        }
        .task(id: configuration) {
            guard !Task.isCancelled else { return }
            store.configureRefresh(configuration)
        }
    }

    @ViewBuilder
    private func skylineRibbon(_ summary: MenuBarSummary) -> some View {
        let towers = Array(summary.towers.prefix(14))
        Canvas { context, size in
            for (index, tower) in towers.enumerated() {
                let height = towerHeight(tower.tier)
                let rect = CGRect(
                    x: CGFloat(index) * 5 + 1,
                    y: size.height - height,
                    width: 3,
                    height: height
                )
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 0.75),
                    with: .color(towerColor(tower.state))
                )
            }
        }
        .frame(width: CGFloat(towers.count) * 5, height: 14)
        .accessibilityHidden(true)
    }

    private func towerHeight(_ tier: GPUTier) -> CGFloat {
        switch tier {
        case .h200: 14
        case .rtxpro6000: 12
        case .a100: 10
        case .l40s: 8
        case .l4: 6
        case .mig: 4
        case .other: 5
        }
    }

    private func towerColor(_ state: MenuBarSummary.Tower) -> Color {
        switch state {
        case .open:
            Color(red: 0.25, green: 0.78, blue: 0.48)
        case .working:
            Color(red: 0.96, green: 0.68, blue: 0.20)
        case .offline:
            .gray
        }
    }

}

struct MenuBarPanel: View {
    let store: ClusterStore
    @AppStorage("sshHost") private var sshHost = ""
    @AppStorage("statusPageURL") private var statusPageURL = ClusterSourceDefaults.statusPageURL
    @AppStorage("dataSourceKind") private var dataSourceKind = ClusterSourceKind.statusPage.rawValue
    @AppStorage("localSnapshotPath") private var localSnapshotPath = ClusterSourceDefaults.localSnapshotPath
    @AppStorage("privateSSHMux") private var privateSSHMux = false
    @AppStorage("appTheme") private var appTheme = AppTheme.graphite.rawValue
    @AppStorage("refreshInterval") private var refreshInterval = 60

    private var source: ClusterSource {
        ClusterSourceResolution.source(
            kind: dataSourceKind, url: statusPageURL, host: sshHost,
            localPath: localSnapshotPath, privateMux: privateSSHMux
        )
    }

    private var palette: AppPalette { (AppTheme(rawValue: appTheme) ?? .graphite).palette }
    private var matchesSource: Bool { store.activeSource == nil || store.activeSource == source }
    private var staleAfter: TimeInterval {
        Double(RefreshLoopPolicy.effectiveInterval(
            refreshInterval, minimum: RefreshLoopPolicy.minimumInterval(forSource: source)
        ) * 2)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
        VStack(spacing: 0) {
            header
            Divider().overlay(palette.divider)

            if matchesSource, let error = store.errorMessage, !store.snapshot.nodes.isEmpty {
                errorStrip(error, lastErrorAt: store.lastErrorAt)
                Divider().overlay(palette.divider)
            }
            if matchesSource, !store.snapshot.incomplete.isEmpty {
                errorStrip("Partial snapshot · \(store.snapshot.incomplete.joined(separator: ", "))", lastErrorAt: nil)
                Divider().overlay(palette.divider)
            }


            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if matchesSource, !store.snapshot.pending.isEmpty {
                QueueEntranceLane(
                    jobs: store.snapshot.pending,
                    palette: palette,
                    isLastKnown: store.refreshState(
                        at: timeline.date,
                        staleAfter: staleAfter
                    ) == .stale
                )
                Divider().overlay(palette.divider)
            }

            footer(isStale: store.refreshState(at: timeline.date, staleAfter: staleAfter) == .stale)
        }
        .frame(width: 460, height: 600)
        .background(palette.background)
        .foregroundStyle(palette.primary)
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(palette.accent.opacity(0.16))
                Image(systemName: "building.2.fill")
                    .foregroundStyle(palette.accent)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text("Colby GPU Cluster").font(.headline)
                if matchesSource, store.hasLoaded, !store.snapshot.nodes.isEmpty {
                    Text(clusterSummary)
                        .font(.caption)
                        .foregroundStyle(palette.secondary)
                    Text(gpuResourceSummary)
                        .font(.caption2)
                        .foregroundStyle(palette.secondary)
                        .lineLimit(1)
                        .help(store.snapshot.topologyFingerprint.map {
                            "\(gpuResourceSummary)\nTopology SHA-256: \($0)"
                        } ?? gpuResourceSummary)
                } else if matchesSource, store.errorMessage != nil {
                    Text("Connection unavailable · \(source.displayName)")
                        .font(.caption)
                        .foregroundStyle(palette.secondary)
                } else if matchesSource, store.hasLoaded {
                    Text("No GPU nodes reported · \(source.displayName)")
                        .font(.caption)
                        .foregroundStyle(palette.secondary)
                } else {
                    Text("Surveying the province via \(source.displayName)")
                        .font(.caption)
                        .foregroundStyle(palette.secondary)
                }
                if matchesSource, let leases = store.snapshot.leases {
                    let summary = leaseSummary(leases)
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(palette.secondary)
                        .lineLimit(1)
                        .help(summary)
                }
            }
            Spacer()
            Button {
                Task { await store.refresh(source: source) }
            } label: {
                if store.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.plain)
            .disabled(store.isRefreshing)
            .help("Refresh cluster state")
        }
        .padding(14)
        .background(palette.surface)
    }

    private var clusterSummary: String {
        let snapshot = store.snapshot
        let gpu = "\(snapshot.freeGPUs) GPUs free · \(snapshot.busyCount) allocated"
        if snapshot.queuePublished {
            let count = snapshot.pending.count
            let visibility = snapshot.jobsScope == nil ? "" : "visible "
            return "\(gpu) · \(count) \(visibility)job\(count == 1 ? "" : "s") queued"
        }
        return snapshot.jobsScope == "owned_running_gpu" ? "\(gpu) · Queue not reported" : gpu
    }

    private var gpuResourceSummary: String {
        var counts: [String: (used: Int, total: Int)] = [:]
        for node in store.snapshot.nodes {
            for resource in node.gres {
                let current = counts[resource.gpuType] ?? (0, 0)
                counts[resource.gpuType] = (current.used + resource.used, current.total + resource.count)
            }
        }
        return counts.keys.sorted().map { type in
            let count = counts[type]!
            return "\(type) \(count.used)/\(count.total)"
        }.joined(separator: " · ")
    }

    private func leaseSummary(_ leases: [SnapshotLease]) -> String {
        let counts = leases.reduce(into: [String: Int]()) { $0[$1.state, default: 0] += 1 }
        let states = counts.sorted(by: { $0.key < $1.key }).map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        let quantity = "\(leases.count) harness lease\(leases.count == 1 ? "" : "s")"
        return states.isEmpty ? quantity : "\(quantity) · \(states)"
    }

    @ViewBuilder
    private var content: some View {
        if !matchesSource || !store.hasLoaded {
            VStack(spacing: 12) {
                ProgressView()
                Text("Surveying the province via \(source.displayName)")
                    .font(.callout)
                    .foregroundStyle(palette.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.snapshot.nodes.isEmpty, store.errorMessage != nil {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                    .foregroundStyle(palette.status(.partial))
                Text("Couldn't survey the province")
                    .font(.headline)
                Text(store.errorMessage ?? "")
                    .font(.caption)
                    .foregroundStyle(palette.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                retryButton(title: "Retry")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.snapshot.nodes.isEmpty {
            ContentUnavailableView {
                Label("No GPU districts", systemImage: "building.2")
            } description: {
                Text("No GPU nodes were reported via \(source.displayName).")
            } actions: {
                retryButton(title: "Check again")
            }
        } else {
            CitySceneView(store: store, palette: palette)
                .id(source)
                .frame(minHeight: 360)
        }
    }

    private func retryButton(title: String) -> some View {
        Button {
            Task { await store.refresh(source: source) }
        } label: {
            Label(store.isRefreshing ? "Retrying…" : title, systemImage: "arrow.clockwise")
        }
        .buttonStyle(.borderedProminent)
        .disabled(store.isRefreshing)
    }

    private func footer(isStale: Bool) -> some View {
        HStack {
            SettingsLink {
                Label("Settings", systemImage: "gear")
            }
            .buttonStyle(.plain)
            Spacer()
            if matchesSource, let lastSuccessfulAt = store.lastSuccessfulAt {
                Text(isStale ? "Last known · " : AppShellTimestampLabel.successPrefix)
                    + Text(lastSuccessfulAt, style: .relative)
            }
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.plain)
            .help("Quit Colby GPU Cluster")
        }
        .font(.caption)
        .foregroundStyle(palette.secondary)
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(palette.surface)
    }

    private func errorStrip(_ message: String, lastErrorAt: Date?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.status(.partial))
            VStack(alignment: .leading, spacing: 2) {
                Text(message).font(.caption).lineLimit(2)
                if let lastErrorAt {
                    Text(AppShellTimestampLabel.failurePrefix) + Text(lastErrorAt, style: .relative)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.status(.partial).opacity(0.12))
    }
}




private struct QueueEntranceLane: View {
    let jobs: [PendingJob]
    let palette: AppPalette
    var isLastKnown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label("Entrance queue", systemImage: "signpost.right")
                if isLastKnown {
                    Label("last known", systemImage: "clock.arrow.circlepath")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(palette.status(.partial))
                }
                Spacer()
                Text("\(jobs.count) waiting")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(palette.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(jobs.prefix(5)) { job in
                        HStack(spacing: 5) {
                            Circle()
                                .fill(carColor(for: job.user))
                                .frame(width: 6, height: 6)
                            Text(job.user)
                                .foregroundStyle(palette.primary)
                            Text(job.reason)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: 160)
                        .font(.caption2)
                        .foregroundStyle(palette.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(palette.elevated, in: Capsule())
                        .help(
                            "\(job.name) — \(job.reason) — limit \(DurationText.compact(job.limitSeconds))"
                            + (job.requestedGPUCount.map { " — requests \($0) GPU\($0 == 1 ? "" : "s")" } ?? "")
                        )
                    }

                    if jobs.count > 5 {
                        Text("+\(jobs.count - 5) more")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(palette.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(palette.elevated, in: Capsule())
                    }
                }
            }
            .mask {
                // Fade the trailing edge so a cut-off chip reads as "more".
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 24)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surface)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(jobs.count) jobs waiting at the cluster entrance")
    }
}

