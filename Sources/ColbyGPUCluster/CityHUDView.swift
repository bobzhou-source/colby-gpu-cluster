import AppKit
import SwiftUI

struct CityHUDModel: Equatable, Sendable {
    struct Meter: Equatable, Identifiable, Sendable {
        enum Kind: String, Sendable {
            case gpu = "GPU"
            case vram = "VRAM"
            case cpu = "CPU"
            case hostRAM = "Host RAM"
        }

        let kind: Kind
        let fraction: Double?
        let value: String

        var id: Kind { kind }
        var label: String { kind.rawValue }

        init(_ kind: Kind, allocated: Double?, total: Double?) {
            self.kind = kind
            guard let allocated, let total, total > 0 else {
                fraction = nil
                value = "—"
                return
            }
            fraction = allocated / total
            switch kind {
            case .vram, .hostRAM:
                value = "\(InspectorBadgeText.gibibytes(allocated)) / \(InspectorBadgeText.gibibytes(total))G"
            case .gpu, .cpu:
                value = String(format: "%.0f / %.0f", allocated, total)
            }
        }

        init(_ kind: Kind, allocation: SchedulerAllocation?) {
            self.init(kind, allocated: allocation?.allocated.map(Double.init), total: allocation?.total.map(Double.init))
        }
    }

    struct JobRow: Identifiable, Equatable, Sendable {
        let id: String
        let user: String
        let name: String
        let badgeText: String?
        let remainingText: String
        let timingDetail: String
        /// Elapsed time as a share of the wall-clock limit, not job completion.
        let progress: Double?
    }

    let nodeName: String
    let hardwareBadgeText: String
    let plotCaption: String?
    let plotDetail: String?
    let partitionText: String?
    let statusText: String
    let stateLabel: String
    let statusIcon: String
    let statusKey: NodeStatus
    let unavailabilityReason: String?
    let meters: [Meter]
    let ownJobs: [JobRow]
    let otherJobs: [JobRow]
    let command: String

    /// Per-GPU plot occupancy is a synthetic assignment: SLURM GresUsed counts
    /// don't identify hardware indices, so the plot ordinal is inferred. The
    /// caveat lives in tooltips so the rows themselves stay scannable.
    static let inferredPlotHelp = "Plot position is inferred from the scheduler's allocation count; SLURM does not report which physical GPU is in use."

    init(
        plot: CityPlot,
        sshHost: String = "",
        identity: ClusterIdentity = ClusterIdentity(),
        telemetry: GPUNodeTelemetry? = nil
    ) {
        let node = plot.node
        let isGPU = node.kind == .gpu
        nodeName = node.name
        hardwareBadgeText = InspectorBadgeText.hardware(node)
        partitionText = !isGPU && !node.partitions.isEmpty
            ? "Partition \(node.partitions.joined(separator: ", "))"
            : nil
        statusText = node.freeInText
        stateLabel = node.stateLabel
        let unknown = isGPU ? node.unknownGPUCount : 0
        if node.acceptsAllocations, unknown > 0 {
            statusKey = unknown == node.totalGPUCount ? .unknown : .partial
        } else {
            statusKey = node.status
        }
        statusIcon = Self.statusIcon(for: statusKey)

        if isGPU, plot.gpuCount > 1, let resource = plot.gres {
            plotCaption = "Plot \(plot.gpuIndex) of \(plot.gpuCount)"
            let use = Self.plotUseText(plot.mode)
            plotDetail = "\(resource.gpuType) · \(use)\n\(Self.inferredPlotHelp)"
        } else {
            plotCaption = nil
            plotDetail = nil
        }

        var meters: [Meter] = []
        if isGPU {
            meters.append(Meter(.gpu, allocated: Self.reportedGPUUsage(node).map(Double.init), total: Double(node.totalGPUCount)))
            if let telemetry, !telemetry.devices.isEmpty {
                meters.append(Meter(.vram, allocated: telemetry.memoryUsedMiB, total: telemetry.memoryTotalMiB))
            }
        }
        meters.append(Meter(.cpu, allocation: node.cpu))
        meters.append(Meter(.hostRAM, allocation: node.memoryMB))
        self.meters = meters

        var ownJobs: [JobRow] = []
        var otherJobs: [JobRow] = []
        for job in node.jobs {
            let row = JobRow(
                id: job.id,
                user: job.user,
                name: job.name,
                badgeText: InspectorBadgeText.job(
                    gpuRequests: isGPU ? job.gpuRequests : nil,
                    cpus: job.cpus,
                    memoryMB: job.memoryMB
                ),
                remainingText: job.remainingSeconds.map(DurationText.compact) ?? "—",
                timingDetail: Self.jobTimingDetail(job, includesGPURequests: isGPU),
                progress: job.progress
            )
            if identity.isOwn(job.user) {
                ownJobs.append(row)
            } else {
                otherJobs.append(row)
            }
        }
        self.ownJobs = ownJobs
        self.otherJobs = otherJobs

        let remoteCommand: String
        if isGPU {
            remoteCommand = "sinfo -p gpu -N -h"
        } else {
            let nodeArgument = node.name.wholeMatch(of: #/[a-zA-Z0-9._-]+/#) != nil
                ? node.name
                : Self.shellQuote(node.name)
            remoteCommand = "sinfo -p normal -n \(nodeArgument) -N -h"
        }
        command = "ssh \(Self.shellQuote(sshHost)) \(Self.shellQuote(remoteCommand))"
        switch node.status {
        case .drain:
            unavailabilityReason = node.stateLabel
        case .unknown:
            unavailabilityReason = node.state.isEmpty
                ? "Scheduler did not report a state"
                : "Unrecognized scheduler state: \(node.stateLabel)"
        default:
            unavailabilityReason = nil
        }
    }

    private static func reportedGPUUsage(_ node: ClusterNode) -> Int? {
        guard node.status != .unknown else { return nil }
        var allocated = 0
        for resource in node.gres {
            guard let used = resource.used else { return nil }
            allocated += used
        }
        return allocated
    }

    private static func plotUseText(_ mode: CityMode) -> String {
        switch mode {
        case .vacant: "Free"
        case .lit, .half: "Allocated"
        case .closed: "Unavailable"
        case .unknown: "Usage unknown"
        }
    }

    /// Elapsed/limit is a wall-clock bound, not measured completion: the
    /// hover text labels the time-limit fraction explicitly.
    static func jobTimingDetail(_ job: ClusterJob, includesGPURequests: Bool = true) -> String {
        let elapsed = job.elapsedSeconds.map(DurationText.compact) ?? "Unknown time"
        let timing: String
        if let limitSeconds = job.limitSeconds, limitSeconds > 0 {
            timing = "\(elapsed) elapsed · \(DurationText.compact(limitSeconds)) wall-clock limit"
        } else {
            timing = "\(elapsed) elapsed · no time limit reported"
        }
        guard includesGPURequests, let count = job.requestedGPUCount, count > 0 else { return timing }
        return "\(timing) · requests \(count) GPU\(count == 1 ? "" : "s")"
    }

    static func statusIcon(for status: NodeStatus) -> String {
        switch status {
        case .idle: "checkmark.circle"
        case .partial: "circle.lefthalf.filled"
        case .busy: "person.wave.2"
        case .drain: "minus.circle"
        case .unknown: "questionmark.circle"
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

private enum InspectorBadgeText {
    static func hardware(_ node: ClusterNode) -> String {
        if node.kind == .cpu {
            return cpu(cpus: node.cpu?.total, memoryMB: node.memoryMB?.total) ?? "CPU"
        }
        let label = shortGPUName(profile: node.profile, fallback: node.gpuType)
        return "\(node.gpuCount)× \(label)"
    }

    static func job(gpuRequests: [JobGPURequest]?, cpus: Int?, memoryMB: Int?) -> String? {
        var count = 0
        var label: String?
        for request in gpuRequests ?? [] where request.count > 0 {
            let type = request.type.map {
                shortGPUName(profile: GPUHardwareProfile.lookup($0).profile, fallback: $0)
            } ?? "GPU"
            label = count == 0 || label == type ? type : "GPU"
            count += request.count
        }
        if let label { return "\(count)× \(label)" }
        return cpu(cpus: cpus, memoryMB: memoryMB)
    }

    private static func shortGPUName(profile: String, fallback: String) -> String {
        guard let tier = GPUTier(rawValue: profile), tier != .other else { return fallback }
        return tier.shortLabel
    }

    static func gibibytes(_ mib: Double) -> String {
        String(format: "%.0f", (mib / 1_024).rounded())
    }

    private static func cpu(cpus: Int?, memoryMB: Int?) -> String? {
        let cores = cpus.flatMap { $0 > 0 ? "\($0)c" : nil }
        let memory = memoryMB.flatMap { $0 > 0 ? "\(gibibytes(Double($0)))G" : nil }
        if let cores, let memory { return "\(cores) · \(memory)" }
        return cores ?? memory
    }
}

struct HardwareBadge: View {
    let text: String
    let kind: NodeComputeKind
    let palette: AppPalette

    init(node: ClusterNode, palette: AppPalette) {
        self.init(text: InspectorBadgeText.hardware(node), kind: node.kind, palette: palette)
    }

    init(text: String, kind: NodeComputeKind, palette: AppPalette) {
        self.text = text
        self.kind = kind
        self.palette = palette
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(kind == .cpu ? palette.cpu : palette.primary)
            .background(palette.elevated, in: Capsule())
            .fixedSize()
    }
}

struct JobBadge: View {
    let text: String?
    let palette: AppPalette

    init(gpuRequests: [JobGPURequest]?, cpus: Int?, memoryMB: Int?, palette: AppPalette) {
        self.init(text: InspectorBadgeText.job(gpuRequests: gpuRequests, cpus: cpus, memoryMB: memoryMB), palette: palette)
    }

    init(text: String?, palette: AppPalette) {
        self.text = text
        self.palette = palette
    }

    var body: some View {
        if let text {
            Text(text)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .foregroundStyle(palette.primary)
                .background(palette.elevated, in: Capsule())
                .fixedSize()
        }
    }
}

struct UtilizationBar: View {
    let fraction: Double?
    let color: Color
    let track: Color

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(track)
                .overlay(alignment: .leading) {
                    if let fraction, fraction > 0 {
                        Capsule()
                            .fill(color)
                            .frame(width: proxy.size.width * min(fraction, 1))
                    }
                }
        }
        .accessibilityHidden(true)
    }
}

/// Measured `nvidia-smi` telemetry for one scheduler node, rendered natively so
/// the inspector and standalone captures share one truthful presentation.
///
/// Map plot ordinals are inferred from GresUsed counts while sampled GPU
/// indices are hardware facts, so the two are never joined: every number here
/// is node-scoped and labelled as such. Missing values stay missing — nothing
/// is substituted with zero, and no bar implies job completion.
struct GPUTelemetrySummaryView: View {
    let snapshot: GPUTelemetrySnapshot
    let nodeName: String
    let palette: AppPalette
    let now: Date

    init(snapshot: GPUTelemetrySnapshot, nodeName: String, palette: AppPalette, now: Date = Date()) {
        self.snapshot = snapshot
        self.nodeName = nodeName
        self.palette = palette
        self.now = now
    }

    var body: some View {
        let node = snapshot.nodes[nodeName]
        let hasMeasurements = node?.devices.isEmpty == false
        let sampledAt = hasMeasurements ? snapshot.sampledAt : nil
        let freshness = hasMeasurements ? snapshot.freshness(at: now) : .unavailable
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Node GPU activity")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.secondary)
                    .help("Whole-node nvidia-smi reading for \(nodeName); individual plots are not measured.")
                Spacer(minLength: 8)
                Text(Self.compactSampleText(freshness: freshness, sampledAt: sampledAt, now: now))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Self.tint(freshness, palette: palette, hasReadError: snapshot.readError != nil))
                    .lineLimit(1)
                    .help(Self.sampleStatusText(freshness: freshness, sampledAt: sampledAt, now: now))
            }

            if let node {
                TelemetryRow(label: "Utilization", value: Self.utilizationText(node), palette: palette)
                    .help(node.utilizationPercent == nil
                          ? "No sampled GPU on this node reported utilization"
                          : "Mean of the sampled GPUs that reported utilization")
                if node.isPartial {
                    TelemetryRow(label: "Reporting", value: Self.coverageText(node), palette: palette)
                }
                ForEach(Self.metricRows(node), id: \.label) { row in
                    TelemetryRow(label: row.label, value: row.value, palette: palette)
                }
            } else {
                Text("No sample for this node")
                    .font(.caption)
                    .foregroundStyle(palette.secondary)
            }

            if let readError = snapshot.readError {
                Label("Source unreadable", systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(Self.tint(.unavailable, palette: palette))
                    .help(readError)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(palette.primary)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Measured GPU telemetry for node \(nodeName)")
    }

    static func tint(_ freshness: GPUTelemetryFreshness, palette: AppPalette, hasReadError: Bool = false) -> Color {
        if hasReadError { return palette.status(.unknown) }
        return switch freshness {
        case .fresh: palette.status(.idle)
        case .stale: palette.status(.partial)
        case .unavailable: palette.status(.unknown)
        }
    }

    /// Current reading versus a retained older one: the wording never claims
    /// "now" for a sample the reader could not confirm as current.
    static func sampleStatusText(
        freshness: GPUTelemetryFreshness,
        sampledAt: Date?,
        now: Date
    ) -> String {
        guard let sampledAt else { return "No sample time reported — measurement unknown" }
        let age = ageText(sampledAt: sampledAt, now: now)
        switch freshness {
        case .fresh: return "Current · sampled \(age)"
        case .stale: return "Last known · sampled \(age)"
        case .unavailable: return "Not current · sampled \(age)"
        }
    }

    /// Row-sized age for the section header; the full sentence stays on hover.
    static func compactSampleText(
        freshness: GPUTelemetryFreshness,
        sampledAt: Date?,
        now: Date
    ) -> String {
        guard let sampledAt else { return "No sample" }
        let age = ageText(sampledAt: sampledAt, now: now)
        switch freshness {
        case .fresh: return "Live · \(age)"
        case .stale: return "Last known · \(age)"
        case .unavailable: return "Not current"
        }
    }

    /// Ages against the caller's timeline date, not the wall clock, so frozen
    /// and captured frames report the age their own frame represents.
    static func ageText(sampledAt: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(sampledAt)
        guard seconds >= 0 else { return "\(DurationText.compact(Int(-seconds))) ahead of this Mac's clock" }
        return "\(DurationText.compact(Int(seconds))) ago"
    }

    static func utilizationText(_ node: GPUNodeTelemetry) -> String {
        guard let utilization = node.utilizationPercent else { return "Not reported" }
        return String(format: "%.0f%%", utilization)
    }

    /// Shown only for partial coverage: with every GPU reporting there is
    /// nothing to qualify.
    static func coverageText(_ node: GPUNodeTelemetry) -> String {
        "\(node.reportingDeviceCount) of \(node.deviceCount) GPUs"
    }

    /// Only aggregates the telemetry model already vouched for as complete.
    static func metricRows(_ node: GPUNodeTelemetry) -> [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        if let power = node.powerDrawWatts {
            rows.append(("Power", String(format: "%.0f W", power)))
        }
        if let temperature = node.temperatureCelsius {
            rows.append(("Peak temp", String(format: "%.0f °C", temperature)))
        }
        return rows
    }
}

private struct TelemetryRow: View {
    let label: String
    let value: String
    let palette: AppPalette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(palette.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
        }
    }

}

private struct UtilizationMeters: View {
    let meters: [CityHUDModel.Meter]
    let palette: AppPalette

    var body: some View {
        VStack(spacing: 6) {
            ForEach(meters) { meter in
                HStack(spacing: 8) {
                    Text(meter.label)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondary)
                        .frame(width: 58, alignment: .leading)
                    UtilizationBar(fraction: meter.fraction, color: fill(for: meter), track: palette.track)
                        .frame(height: 6)
                    Text(meter.value)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(palette.primary)
                        .lineLimit(1)
                        .frame(width: 74, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func fill(for meter: CityHUDModel.Meter) -> Color {
        if let fraction = meter.fraction, fraction >= 0.95 { return palette.status(.busy) }
        return switch meter.kind {
        case .gpu: palette.gpu
        case .vram: palette.gpu.opacity(0.75)
        case .cpu: palette.cpu
        case .hostRAM: palette.cpu.opacity(0.75)
        }
    }
}

private struct JobList: View {
    let model: CityHUDModel
    let palette: AppPalette
    @Binding var showsOtherJobs: Bool

    private static let collapsedCount = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.ownJobs.isEmpty {
                sectionTitle("Yours")
                ForEach(model.ownJobs, content: ownRow)
            }
            if !model.otherJobs.isEmpty {
                sectionTitle("Others (\(model.otherJobs.count))")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.otherJobs.prefix(showsOtherJobs ? model.otherJobs.count : Self.collapsedCount), content: otherRow)
                }
                let hidden = model.otherJobs.count - Self.collapsedCount
                if hidden > 0 {
                    Button {
                        showsOtherJobs.toggle()
                    } label: {
                        Label(showsOtherJobs ? "Show fewer" : "Show \(hidden) more",
                              systemImage: showsOtherJobs ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(.plain)
                }
            } else if model.ownJobs.isEmpty {
                HStack {
                    sectionTitle("Jobs")
                    Spacer()
                    Text(noJobsText)
                        .font(.caption2)
                        .foregroundStyle(palette.secondary)
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(palette.secondary)
    }

    private func ownRow(_ job: CityHUDModel.JobRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text("You")
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .foregroundStyle(palette.own)
                    .background(palette.own.opacity(0.22), in: Capsule())
                Text(job.name)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                JobBadge(text: job.badgeText, palette: palette)
            }
            HStack(spacing: 6) {
                UtilizationBar(fraction: job.progress, color: palette.own, track: palette.track)
                    .frame(height: 3)
                remainingTime(job)
            }
        }
        .padding(.leading, 8)
        .frame(height: 34)
        .overlay(alignment: .leading) {
            Rectangle().fill(palette.own).frame(width: 2)
        }
        .help(jobHelp(job))
        .accessibilityElement(children: .combine)
    }

    private func otherRow(_ job: CityHUDModel.JobRow) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(carColor(for: job.user))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text("\(job.user) · \(job.name)")
                .font(.system(size: 11))
                .lineLimit(1)
            Spacer(minLength: 0)
            JobBadge(text: job.badgeText, palette: palette)
            remainingTime(job)
        }
        .frame(height: 20)
        .help(jobHelp(job))
        .accessibilityElement(children: .combine)
    }

    private func remainingTime(_ job: CityHUDModel.JobRow) -> some View {
        Text(job.remainingText)
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(palette.secondary)
            .fixedSize()
            .accessibilityLabel(job.remainingText == "—" ? "Remaining time unknown" : "\(job.remainingText) wall-clock limit left")
    }

    private func jobHelp(_ job: CityHUDModel.JobRow) -> String {
        "\(job.user) · \(job.name)\n\(job.timingDetail)"
    }

    private var noJobsText: String {
        switch model.statusKey {
        case .drain: "None reported"
        case .unknown: "Unknown"
        case .busy, .partial: "Not reported"
        case .idle: "None"
        }
    }
}

struct CityHUDView: View {
    static let cardWidth: CGFloat = 272

    let plot: CityPlot
    let isStale: Bool
    let lastSuccessfulAt: Date?
    let sshHost: String
    let palette: AppPalette
    let identity: ClusterIdentity
    let availableHeight: CGFloat
    let gpuTelemetry: GPUTelemetrySnapshot
    /// The ready-made SSH status command is hidden for a published status feed,
    /// which has no SSH host to run it against. Measured telemetry comes from a
    /// local file the user picks, so `showsTelemetry` follows the reading
    /// itself rather than the cluster source.
    let showsSSHCommand: Bool
    let showsTelemetry: Bool
    let now: Date
    let onDismiss: () -> Void

    @State private var copiedAt: Date?
    @State private var showsOtherJobs = false

    init(
        plot: CityPlot,
        isStale: Bool,
        lastSuccessfulAt: Date? = nil,
        sshHost: String,
        palette: AppPalette,
        identity: ClusterIdentity,
        availableHeight: CGFloat,
        gpuTelemetry: GPUTelemetrySnapshot = .empty,
        showsSSHCommand: Bool = true,
        showsTelemetry: Bool = true,
        now: Date = Date(),
        onDismiss: @escaping () -> Void
    ) {
        self.plot = plot
        self.isStale = isStale
        self.lastSuccessfulAt = lastSuccessfulAt
        self.sshHost = sshHost
        self.palette = palette
        self.identity = identity
        self.availableHeight = availableHeight
        self.gpuTelemetry = gpuTelemetry
        self.showsSSHCommand = showsSSHCommand
        self.showsTelemetry = showsTelemetry
        self.now = now
        self.onDismiss = onDismiss
    }

    var model: CityHUDModel {
        CityHUDModel(
            plot: plot,
            sshHost: sshHost,
            identity: identity,
            telemetry: showsTelemetry && plot.node.kind == .gpu ? gpuTelemetry.nodes[plot.node.name] : nil
        )
    }

    var body: some View {
        let model = self.model
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ViewThatFits(in: .vertical) {
            content(model: model)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView(.vertical) {
                content(model: model)
            }
        }
        .frame(width: Self.cardWidth)
        .frame(maxHeight: max(0, availableHeight - 24), alignment: .topLeading)
        .background {
            ZStack {
                shape.fill(.regularMaterial)
                shape.fill(palette.surface.opacity(0.35))
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(palette.divider, lineWidth: 0.5) }
        .foregroundStyle(palette.primary)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(model.nodeName) inspector")
        .onChange(of: plot.id) {
            copiedAt = nil
            showsOtherJobs = false
        }
        .task(id: copiedAt) {
            guard copiedAt != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copiedAt = nil }
        }
    }

    private func content(model: CityHUDModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(model: model)

            if isStale {
                staleBanner
            }

            UtilizationMeters(meters: model.meters, palette: palette)

            if plot.node.kind == .gpu, showsTelemetry {
                GPUTelemetrySummaryView(snapshot: gpuTelemetry, nodeName: model.nodeName, palette: palette, now: now)
            }

            JobList(model: model, palette: palette, showsOtherJobs: $showsOtherJobs)

            // A status-page fallback has no usable SSH host.
            if showsSSHCommand {
                palette.divider.frame(height: 0.5)
                copyButton(command: model.command)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func header(model: CityHUDModel) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(model.nodeName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                HardwareBadge(text: model.hardwareBadgeText, kind: plot.node.kind, palette: palette)
                Spacer(minLength: 0)
                Label(model.stateLabel, systemImage: model.statusIcon)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .foregroundStyle(palette.status(model.statusKey))
                    .background(palette.statusFill(model.statusKey), in: Capsule())
                    .help(model.unavailabilityReason ?? model.stateLabel)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss inspector")
            }
            Text(model.statusText)
                .font(.caption)
                .foregroundStyle(palette.status(model.statusKey))
            if let partition = model.partitionText {
                Text(partition)
                    .font(.caption)
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
                    .help(partition)
            }
            if let caption = model.plotCaption, let detail = model.plotDetail {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(palette.secondary)
                    .help(detail)
            }
        }
    }

    private func copyButton(command: String) -> some View {
        let copied = copiedAt != nil
        return Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copiedAt = .now
        } label: {
            Label(copied ? "Copied" : "Copy status command", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption)
                .foregroundStyle(palette.primary)
                .lineLimit(1)
        }
        .buttonStyle(.borderless)
        .help(command)
    }

    private var staleBanner: some View {
        Label {
            if let lastSuccessfulAt {
                Text("Last known · updated ") + Text(lastSuccessfulAt, style: .relative)
            } else {
                Text("Last known · may be outdated")
            }
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(palette.status(.partial))
        .lineLimit(1)
    }
}
