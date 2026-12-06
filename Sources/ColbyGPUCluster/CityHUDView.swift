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
                value = "\(InspectorText.gibibytes(allocated)) / \(InspectorText.gibibytes(total)) G"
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
        let requestText: String?
        let remainingText: String
        let timingDetail: String
        /// Elapsed time as a share of the wall-clock limit, not job completion.
        let progress: Double?
    }

    let nodeName: String
    let hardwareText: String
    let plotCaption: String?
    let plotDetail: String?
    let partitionText: String?
    let statusText: String
    let stateLabel: String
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
        hardwareText = InspectorText.hardware(node)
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
            let isOwn = identity.isOwn(job.user)
            let row = JobRow(
                id: job.id,
                user: job.user,
                name: job.name,
                requestText: InspectorText.job(
                    gpuRequests: isGPU ? job.gpuRequests : nil,
                    cpus: job.cpus,
                    memoryMB: job.memoryMB,
                    includesGPUCores: isOwn
                ),
                remainingText: job.remainingSeconds.map(DurationText.compact) ?? "—",
                timingDetail: Self.jobTimingDetail(job, includesGPURequests: isGPU),
                progress: job.progress
            )
            if isOwn {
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

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

enum InspectorText {
    static func hardware(_ node: ClusterNode) -> String {
        if node.kind == .cpu {
            return cpu(cpus: node.cpu?.total, memoryMB: node.memoryMB?.total) ?? "CPU"
        }
        let label = shortGPUName(profile: node.profile, fallback: node.gpuType)
        return "\(node.gpuCount)× \(label)"
    }

    static func job(gpuRequests: [JobGPURequest]?, cpus: Int?, memoryMB: Int?, includesGPUCores: Bool = false) -> String? {
        var count = 0
        var label: String?
        for request in gpuRequests ?? [] where request.count > 0 {
            let type = request.type.map {
                shortGPUName(profile: GPUHardwareProfile.lookup($0).profile, fallback: $0)
            } ?? "GPU"
            label = count == 0 || label == type ? type : "GPU"
            count += request.count
        }
        if let label {
            let gpu = "\(count) \(label)"
            if includesGPUCores, let cpus, cpus > 0 { return "\(gpu) · \(cpus)c" }
            return gpu
        }
        return cpu(cpus: cpus, memoryMB: memoryMB)
    }

    private static func shortGPUName(profile: String, fallback: String) -> String {
        guard let tier = GPUTier(rawValue: profile), tier != .other else { return fallback }
        return tier.shortLabel
    }

    static func gibibytes(_ mib: Double) -> String {
        String(format: "%.0f", (mib / 1_024).rounded())
    }

    static func spacedDuration(_ compact: String) -> String {
        guard let unit = compact.last, "smhd".contains(unit), compact.first?.isNumber == true else { return compact }
        return "\(compact.dropLast()) \(unit)"
    }

    private static func cpu(cpus: Int?, memoryMB: Int?) -> String? {
        let cores = cpus.flatMap { $0 > 0 ? "\($0)c" : nil }
        let memory = memoryMB.flatMap { $0 > 0 ? "\(gibibytes(Double($0)))G" : nil }
        if let cores, let memory { return "\(cores) · \(memory)" }
        return cores ?? memory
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
        let status = Self.sampleStatusText(freshness: freshness, sampledAt: sampledAt, now: now)
        let sample = Self.compactSampleText(freshness: freshness, sampledAt: sampledAt, now: now, forInspector: true)
        let utilization = node.map(Self.utilizationText)
        let reporting = node.flatMap { $0.isPartial ? Self.coverageText($0) : nil }
        let measurements = node.map(Self.metricRows) ?? []
        let sourceError = snapshot.readError
        let display = [node == nil ? "No sample for this node" : sample,
                       sourceError == nil ? nil : "Source unreadable", reporting, utilization]
            .compactMap { $0 } + measurements.map(\.value)
        let details = [status, utilization.map { "Utilization: \($0)" } ?? "No sample for this node", reporting]
            .compactMap { $0 } + measurements.map { "\($0.label): \($0.value)" }
                + (sourceError == nil ? [] : ["Source unreadable"])
        let help = ["Whole-node nvidia-smi reading for \(nodeName); individual plots are not measured."]
            + details + [sourceError].compactMap { $0 }

        HStack {
            Text(display.joined(separator: " · "))
                .font(palette.text(11))
                .foregroundStyle(freshness == .fresh && sourceError == nil ? palette.secondary : palette.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.83)
                .accessibilityLabel(details.joined(separator: ". "))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Measured GPU telemetry for node \(nodeName)")
        .help(help.joined(separator: "\n"))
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
        now: Date,
        forInspector: Bool = false
    ) -> String {
        guard let sampledAt else { return "No sample" }
        let age = ageText(sampledAt: sampledAt, now: now, spaced: forInspector)
        let separator = forInspector ? " " : " · "
        switch freshness {
        case .fresh: return "Live\(separator)\(age)"
        case .stale: return "Last known\(separator)\(age)"
        case .unavailable: return "Not current"
        }
    }

    /// Ages against the caller's timeline date, not the wall clock, so frozen
    /// and captured frames report the age their own frame represents.
    static func ageText(sampledAt: Date, now: Date, spaced: Bool = false) -> String {
        let seconds = now.timeIntervalSince(sampledAt)
        let compact = DurationText.compact(Int(abs(seconds)))
        let duration = spaced ? InspectorText.spacedDuration(compact) : compact
        return seconds < 0 ? "\(duration) ahead of this Mac's clock" : "\(duration) ago"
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
            rows.append(("Power", "\(power.formatted(.number.precision(.fractionLength(0)))) W"))
        }
        if let temperature = node.temperatureCelsius {
            rows.append(("Peak temp", String(format: "%.0f °C", temperature)))
        }
        return rows
    }
}

private struct UtilizationMeters: View {
    let meters: [CityHUDModel.Meter]
    let palette: AppPalette

    var body: some View {
        VStack(spacing: 5) {
            ForEach(meters) { meter in
                HStack(spacing: 8) {
                    Text(meter.kind == .hostRAM ? "RAM" : meter.label)
                        .foregroundStyle(palette.secondary)
                        .frame(width: 38, alignment: .leading)
                        .accessibilityLabel(meter.label)
                    MeterBar(fraction: meter.fraction ?? 0, tint: fill(for: meter), track: palette.track)
                    Text(meter.value)
                        .foregroundStyle(palette.primary)
                        .lineLimit(1)
                        .frame(width: 83, alignment: .trailing)
                }
                .font(palette.text(11))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func fill(for meter: CityHUDModel.Meter) -> Color {
        switch meter.kind {
        case .gpu, .vram: palette.gpu
        case .cpu, .hostRAM: palette.cpu
        }
    }
}

private struct JobList: View {
    let model: CityHUDModel
    let palette: AppPalette
    @Binding var showsOtherJobs: Bool

    private static let collapsedCount = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !model.ownJobs.isEmpty {
                sectionTitle("Yours")
                VStack(spacing: 0) {
                    ForEach(model.ownJobs) { job in jobRow(job, isOwn: true) }
                }
            }
            if !model.otherJobs.isEmpty {
                sectionTitle("Others")
                    .accessibilityLabel("Others (\(model.otherJobs.count))")
                VStack(spacing: 0) {
                    ForEach(model.otherJobs.prefix(showsOtherJobs ? model.otherJobs.count : Self.collapsedCount)) { job in
                        jobRow(job, isOwn: false)
                    }
                }
                let hidden = model.otherJobs.count - Self.collapsedCount
                if hidden > 0 {
                    Button {
                        showsOtherJobs.toggle()
                    } label: {
                        Text(showsOtherJobs ? "Show fewer" : "Show \(hidden) more")
                            .font(palette.text(11, weight: .medium))
                            .foregroundStyle(palette.secondary)
                            .padding(.horizontal, 5)
                            .frame(height: 26)
                    }
                    .buttonStyle(AtlasButtonStyle(palette: palette))
                }
            } else if model.ownJobs.isEmpty {
                HStack {
                    sectionTitle("Jobs")
                    Spacer()
                    Text(noJobsText)
                        .font(palette.text(11))
                        .foregroundStyle(palette.secondary)
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        MicroLabel(title, palette: palette)
            .accessibilityAddTraits(.isHeader)
    }

    private func jobRow(_ job: CityHUDModel.JobRow, isOwn: Bool) -> some View {
        HStack(spacing: 4) {
            Text(isOwn ? job.name : "\(job.user) · \(job.name)")
                .font(palette.text(11, weight: isOwn ? .semibold : .regular))
                .foregroundStyle(isOwn ? palette.primary : palette.secondary)
                .accessibilityLabel(isOwn ? "You, \(job.name)" : "\(job.user), \(job.name)")
                .truncationMode(.middle)
                .minimumScaleFactor(0.84)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let request = job.requestText {
                Text(request)
                    .font(palette.text(10))
                    .foregroundStyle(palette.tertiary)
                    .lineLimit(1)
                    .help(request)
                    .frame(maxWidth: 83, alignment: .trailing)
                    .fixedSize()
            }
            MeterBar(fraction: job.progress ?? 0, tint: isOwn ? palette.own : palette.secondary, track: palette.track)
                .frame(width: 42)
            Text(InspectorText.spacedDuration(job.remainingText))
                .font(palette.text(11))
                .foregroundStyle(palette.secondary)
                .minimumScaleFactor(0.82)
                .frame(width: 31, alignment: .trailing)
                .accessibilityLabel(job.remainingText == "—" ? "Remaining time unknown" : "\(job.remainingText) wall-clock limit left")
        }
        .lineLimit(1)
        .frame(height: 26)
        .help("\(job.user) · \(job.name)\n\(job.timingDetail)")
        .accessibilityElement(children: .combine)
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

/// Measure the unscrolled jobs first, then give just that region the finite
/// viewport. A flex frame on the card would take the whole scene proposal.
private struct InspectorColumn: Layout {
    let maximumHeight: CGFloat
    private let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews[0].sizeThatFits(.unspecified).width
        let regions = measure(width: width, subviews: subviews)
        return CGSize(width: width, height: regions.total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let regions = measure(width: bounds.width, subviews: subviews)
        func place(_ view: LayoutSubview, at y: CGFloat, height: CGFloat) {
            view.place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), anchor: .topLeading,
                       proposal: ProposedViewSize(width: bounds.width, height: height))
        }
        place(subviews[0], at: 0, height: regions.facts)
        place(subviews[1], at: regions.facts + spacing, height: regions.jobs)
        if let command = regions.command {
            place(subviews[2], at: regions.total - command, height: command)
        }
    }

    // Children are the fixed facts, the jobs viewport, and the optional command.
    private func measure(width: CGFloat, subviews: Subviews)
        -> (facts: CGFloat, jobs: CGFloat, command: CGFloat?, total: CGFloat)
    {
        let ideal = ProposedViewSize(width: width, height: nil)
        let facts = subviews[0].sizeThatFits(ideal).height
        let command = subviews.count == 3 ? subviews[2].sizeThatFits(ideal).height : nil
        let fixed = facts + spacing + (command.map { $0 + spacing } ?? 0)
        let jobs = min(subviews[1].sizeThatFits(ideal).height, max(0, maximumHeight - fixed))
        return (facts, jobs, command, fixed + jobs)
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
        let top: CGFloat = 9
        let bottom: CGFloat = 11
        InspectorColumn(maximumHeight: max(0, availableHeight - 24 - top - bottom)) {
            facts(model: model)
            let jobs = JobList(model: model, palette: palette, showsOtherJobs: $showsOtherJobs)
            ViewThatFits(in: .vertical) {
                jobs.fixedSize(horizontal: false, vertical: true)
                ScrollView(.vertical) { jobs }
            }
            if showsSSHCommand { copyButton(command: model.command) }
        }
        .padding(.horizontal, 12)
        .padding(.top, top)
        .padding(.bottom, bottom)
        .frame(width: Self.cardWidth)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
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

    private func facts(model: CityHUDModel) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            header(model: model)
            if isStale { staleBanner }
            Hairline(palette: palette)
            UtilizationMeters(meters: model.meters, palette: palette)
            if plot.node.kind == .gpu, showsTelemetry {
                GPUTelemetrySummaryView(snapshot: gpuTelemetry, nodeName: model.nodeName, palette: palette, now: now)
            }
            Hairline(palette: palette)
        }
    }

    private func header(model: CityHUDModel) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(model.nodeName)
                        .font(palette.display(20))
                        .layoutPriority(1)
                    Text(model.hardwareText)
                        .font(palette.text(12))
                        .foregroundStyle(palette.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(palette.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
                .accessibilityLabel("Dismiss inspector")
                .padding(.trailing, -4)
            }
            statusLine(model)
            if let partition = model.partitionText {
                contextText(partition, help: partition)
            }
            if let caption = model.plotCaption, let detail = model.plotDetail {
                contextText(caption, help: detail)
            }
        }
    }

    private func statusLine(_ model: CityHUDModel) -> some View {
        let allocatedPrefix = "Allocated · "
        let allocated = model.statusText.hasPrefix(allocatedPrefix)
        let state = allocated ? "Allocated" : model.stateLabel
        let detail = allocated ? String(model.statusText.dropFirst(allocatedPrefix.count)) : model.statusText
        return HStack(spacing: 5) {
            PlotMark(color: palette.status(model.statusKey))
            Text(state).foregroundStyle(palette.primary).fixedSize()
            Text("· \(detail)").foregroundStyle(palette.secondary)
        }
        .font(palette.text(11))
        .lineLimit(1)
        .minimumScaleFactor(0.9)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.stateLabel). \(model.statusText)")
        .help(model.unavailabilityReason ?? "\(model.stateLabel) · \(model.statusText)")
    }

    private func contextText(_ text: String, help: String) -> some View {
        Text(text)
            .font(palette.text(11))
            .foregroundStyle(palette.tertiary)
            .lineLimit(1)
            .help(help)
    }

    private func copyButton(command: String) -> some View {
        let copied = copiedAt != nil
        return Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copiedAt = .now
        } label: {
            HStack(spacing: 7) {
                Text(copied ? "Copied" : command)
                    .font(.system(size: 11, design: .monospaced))
                    .truncationMode(.middle)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13, weight: .regular))
            }
            .foregroundStyle(palette.secondary)
            .padding(.horizontal, 7)
            .frame(height: 26)
        }
        .buttonStyle(AtlasButtonStyle(palette: palette))
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 4))
        .accessibilityLabel(copied ? "Copied" : "Copy status command")
        .help(command)
    }

    private var staleBanner: some View {
        HStack(spacing: 5) {
            PlotMark(color: palette.status(.partial))
            if let lastSuccessfulAt {
                Text("Last known · updated \(lastSuccessfulAt, style: .relative)")
            } else {
                Text("Last known · may be outdated")
            }
        }
        .font(palette.text(11))
        .foregroundStyle(palette.secondary)
        .lineLimit(1)
    }
}
