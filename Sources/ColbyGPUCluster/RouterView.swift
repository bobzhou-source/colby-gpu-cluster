import AppKit
import SwiftUI

/// The Router drawer: ask the harness's Smart Router where a job would start
/// soonest, and see the retained leases and board claims it reasons about.
/// It reads the hub only while it is on screen.
struct RouterView: View {
    let store: RouterStore
    /// `nil` when the panel is not reading from mleh-hub.
    let socketPath: String?
    let sourceName: String
    /// Moves whenever the hub publishes a new observation.
    let tick: Date?
    let refreshToken: Int
    let now: Date
    let palette: AppPalette
    let onUseHub: () -> Void
    let onRetry: () -> Void

    @AppStorage("routerMinVRAMGB") private var minVRAMGB = 40
    @AppStorage("routerDurationMinutes") private var durationMinutes = 30
    @AppStorage("routerRole") private var role = RouterQuery.Role.train
    @AppStorage("routerGPUs") private var gpus = 1
    /// 0 stores "Auto".
    @AppStorage("routerHostMemoryGB") private var hostMemoryGB = 0
    @AppStorage("routerShowsHarness") private var showsHarness = true
    @State private var isWindowVisible = true
    @State private var expandedProfile: String?
    @State private var copiedCommand: String?

    private struct Request: Hashable {
        let socketPath: String
        var query: RouterQuery?
        let tick: Date?
        let refreshToken: Int
    }

    private var query: RouterQuery {
        RouterQuery(
            minVRAMGB: minVRAMGB, durationMinutes: durationMinutes, role: role, gpus: gpus, hostMemoryGB: hostMemoryGB
        )
    }

    /// `nil` while hidden, so a closed panel neither fetches nor reschedules.
    private func request(query: RouterQuery?) -> Request? {
        guard isWindowVisible, let socketPath else { return nil }
        return Request(socketPath: socketPath, query: query, tick: tick, refreshToken: refreshToken)
    }

    var body: some View {
        let query = query
        Group {
            if socketPath == nil {
                notice
            } else {
                VStack(spacing: 0) {
                    queryStrip
                    Hairline(palette: palette)
                    ScrollView {
                        VStack(spacing: 0) {
                            ranking(query: query)
                            harness
                        }
                        .padding(.bottom, 8)
                    }
                }
            }
        }
        .background(WindowVisibilityReader(isVisible: $isWindowVisible))
        .task(id: request(query: query)) {
            guard let request = request(query: query) else { return }
            await store.route(query, socketPath: request.socketPath)
        }
        .task(id: request(query: nil)) {
            guard let request = request(query: nil) else { return }
            await store.refreshHarness(socketPath: request.socketPath)
        }
    }

    // MARK: Not on the hub

    private var notice: some View {
        VStack(spacing: 8) {
            Text("The router lives in the local hub")
                .font(palette.display(17))
            Text("Smart Router rankings, retained leases and the coordination board are read from mleh-hub's local socket. This panel is reading \(sourceName).")
                .font(palette.text(12))
                .foregroundStyle(palette.secondary)
                .lineLimit(4)
            HStack(spacing: 8) {
                Button(action: onUseHub) {
                    Text("Use local hub")
                        .font(palette.text(12, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(palette.divider) }
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
                .help("Switch the data source to mleh-hub's local socket")
                SettingsLink {
                    Text("Open Settings…")
                        .font(palette.text(12, weight: .medium))
                        .foregroundStyle(palette.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
            }
            .padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Query strip

    private var queryStrip: some View {
        let labelWidth: CGFloat = 62
        return VStack(spacing: 2) {
            HStack(spacing: 0) {
                RouterPillGroup(
                    label: "VRAM", options: RouterQuery.vramOptions.map { ($0, "\($0)G") },
                    selection: $minVRAMGB, palette: palette, labelWidth: labelWidth
                )
                Spacer(minLength: 8)
                RouterPillGroup(
                    label: "GPUs", options: RouterQuery.gpuOptions.map { ($0, "\($0)") },
                    selection: $gpus, palette: palette
                )
            }
            HStack(spacing: 0) {
                RouterPillGroup(
                    label: "Time",
                    options: RouterQuery.durationOptions.map { ($0, RouterText.duration(Double($0 * 60))) },
                    selection: $durationMinutes, palette: palette, labelWidth: labelWidth
                )
                Spacer(minLength: 8)
                RouterPillGroup(
                    label: "Role", options: RouterQuery.Role.allCases.map { ($0, $0.title) },
                    selection: $role, palette: palette
                )
            }
            HStack(spacing: 0) {
                RouterPillGroup(
                    label: "Host RAM",
                    options: RouterQuery.hostMemoryOptions.map { ($0 ?? 0, $0.map { "\($0)G" } ?? "Auto") },
                    selection: $hostMemoryGB, palette: palette, labelWidth: labelWidth
                )
                Spacer(minLength: 8)
                if let observedAt = store.routing?.observedAt {
                    Text("observed \(AppShellTimestampLabel.age(from: observedAt, to: now)) ago")
                        .font(palette.text(11))
                        .foregroundStyle(palette.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.leading, panelInset)
        .padding(.trailing, panelInset - 4)
        .padding(.vertical, 6)
    }

    // MARK: Ranking

    @ViewBuilder
    private func ranking(query: RouterQuery) -> some View {
        if let routing = store.routing {
            if let error = store.routerError {
                HStack(spacing: 6) {
                    PlotMark(color: palette.status(.busy))
                    Text("\(error) Showing the last ranking.")
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .font(palette.text(11.5))
                .foregroundStyle(palette.secondary)
                .padding(.horizontal, panelInset)
                .padding(.vertical, 6)
                .background(palette.elevated)
            }
            if let pick = routing.estimate.recommended {
                recommendation(pick, estimate: routing.estimate, query: query)
                Hairline(palette: palette).padding(.horizontal, panelInset)
                candidates(routing.estimate)
            } else {
                message(
                    "No GPU profile fits this request",
                    detail: routing.estimate.unqualifiedGRES.isEmpty
                        ? "Lower the VRAM or GPU count to see candidates."
                        : "Not yet qualified for routing: \(routing.estimate.unqualifiedGRES.joined(separator: ", "))."
                )
            }
            Hairline(palette: palette).padding(.horizontal, panelInset)
            calibration(routing)
        } else if let error = store.routerError {
            message("The router is out of reach", detail: error, retry: true)
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking the router")
                    .font(palette.text(12))
                    .foregroundStyle(palette.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private func message(_ title: String, detail: String, retry: Bool = false) -> some View {
        VStack(spacing: 6) {
            Text(title).font(palette.display(15))
            Text(detail)
                .font(palette.text(12))
                .foregroundStyle(palette.secondary)
                .lineLimit(3)
            if retry {
                Button(action: onRetry) {
                    Text("Retry")
                        .font(palette.text(12, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(palette.divider) }
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
                .padding(.top, 2)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, minHeight: 120)
    }

    private func recommendation(_ pick: RouterCandidate, estimate: RouterEstimate, query: RouterQuery) -> some View {
        let command = query.cliCommand
        let copied = copiedCommand == command
        let hedge = estimate.hedgeK.map { " · Hedge k=\($0)" } ?? ""
        let breakdown = "wait \(RouterText.duration(pick.waitSeconds)) + compute \(RouterText.duration(pick.computeSeconds))"
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    MicroLabel("Recommended", palette: palette)
                    HStack(alignment: .center, spacing: 7) {
                        Text(RouterText.profile(pick.gpuProfile))
                            .font(palette.display(21))
                        RouterBadge(text: pick.status.rawValue, tint: tint(pick.status))
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    MicroLabel("Modeled total", palette: palette)
                    Text(RouterText.duration(pick.totalSeconds))
                        .font(palette.display(21))
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "Recommended: \(RouterText.profile(pick.gpuProfile)), \(pick.status.rawValue.lowercased()), modeled total \(RouterText.duration(pick.totalSeconds))"
            )
            Text(breakdown + hedge)
                .font(Self.mono(11))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
            HStack(alignment: .center, spacing: 6) {
                Text(command)
                    .font(Self.mono(10))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    copy(command)
                } label: {
                    // Sized for the longer word, so confirming never reflows the command.
                    ZStack {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark")
                            Text("Copied")
                        }
                        .opacity(copied ? 1 : 0)
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                            Text("Copy")
                        }
                        .opacity(copied ? 0 : 1)
                    }
                    .font(palette.text(11, weight: .medium))
                    .foregroundStyle(copied ? palette.status(.idle) : palette.primary)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                }
                .buttonStyle(AtlasButtonStyle(palette: palette))
                .accessibilityLabel("Copy smart acquire command")
                .help("Copy the command that acquires this lease")
            }
            .padding(.leading, 9)
            .padding(.trailing, 4)
            .padding(.vertical, 5)
            .background { RoundedRectangle(cornerRadius: 4).fill(palette.background) }
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(palette.divider) }
        }
        .padding(.horizontal, panelInset)
        .padding(.top, 9)
        .padding(.bottom, 10)
    }

    private func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copiedCommand = command
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if copiedCommand == command { copiedCommand = nil }
        }
    }

    private func candidates(_ estimate: RouterEstimate) -> some View {
        let scale = estimate.scoreScale
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                MicroLabel("Ranked by score", palette: palette)
                Spacer(minLength: 8)
                legend("wait", palette.routerWait)
                legend("compute", palette.routerCompute)
                legend("penalty", palette.routerPenalty)
            }
            .padding(.horizontal, panelInset)
            .frame(height: 27)
            ForEach(Array(estimate.candidates.enumerated()), id: \.element.id) { index, candidate in
                candidateRow(candidate, rank: index + 1, scale: scale)
            }
        }
        .padding(.bottom, 4)
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            PlotMark(color: color)
            Text(title)
                .font(palette.text(10.5))
                .foregroundStyle(palette.tertiary)
        }
        .accessibilityHidden(true)
    }

    private func candidateRow(_ candidate: RouterCandidate, rank: Int, scale: Double) -> some View {
        let expanded = expandedProfile == candidate.id
        let indent: CGFloat = 19
        return Button {
            expandedProfile = expanded ? nil : candidate.id
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 7) {
                    Text("\(rank)")
                        .font(palette.text(11, weight: .semibold))
                        .foregroundStyle(rank == 1 ? palette.accent : palette.tertiary)
                        .frame(width: indent - 7, alignment: .leading)
                    Text(RouterText.profile(candidate.gpuProfile))
                        .font(palette.text(13, weight: .semibold))
                    RouterBadge(text: candidate.status.rawValue, tint: tint(candidate.status))
                    if candidate.status != .backfill, let window = candidate.backfillWindows.first {
                        RouterBadge(text: backfillText(window), tint: palette.gpu)
                    }
                    Spacer(minLength: 6)
                    Text(RouterText.duration(candidate.totalSeconds))
                        .font(Self.mono(12, .medium))
                }
                .lineLimit(1)
                RouterScoreBar(fractions: candidate.barFractions(scale: scale), palette: palette)
                    .padding(.leading, indent)
                HStack(spacing: 11) {
                    metric("wait", RouterText.duration(candidate.waitSeconds))
                    metric("compute", RouterText.duration(candidate.computeSeconds))
                    if candidate.penaltySeconds > 0 {
                        metric("penalty", RouterText.duration(candidate.penaltySeconds))
                    }
                    if let free = candidate.freeGPUs { metric("free", "\(free)") }
                    if let uncertainty = candidate.uncertainty { metric("±", RouterText.percent(uncertainty), gap: 0) }
                    Spacer(minLength: 0)
                }
                .padding(.leading, indent)
                if candidate.quotaThrottled {
                    Text(candidate.quotaReason ?? "Held by a scheduler quota")
                        .font(palette.text(11))
                        .foregroundStyle(palette.status(.busy))
                        .lineLimit(2)
                        .padding(.leading, indent)
                }
                if expanded {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(detail(candidate), id: \.self) { line in
                            Text(line)
                        }
                    }
                    .font(Self.mono(10))
                    .foregroundStyle(palette.tertiary)
                    .lineLimit(1)
                    .padding(.leading, indent)
                }
            }
            .padding(.horizontal, panelInset)
            .padding(.vertical, 7)
        }
        .buttonStyle(AtlasButtonStyle(palette: palette))
        .accessibilityHint(expanded ? "Hide how this wait was modeled." : "Show how this wait was modeled.")
        .help(detail(candidate).joined(separator: "\n"))
    }

    private func metric(_ label: String, _ value: String, gap: CGFloat = 4) -> some View {
        HStack(spacing: gap) {
            Text(label).foregroundStyle(palette.tertiary)
            Text(value).foregroundStyle(palette.secondary)
        }
        .font(Self.mono(10.5))
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func backfillText(_ window: RouterBackfillWindow) -> String {
        let length = window.windowSeconds.map { " \(RouterText.duration($0))" } ?? ""
        return "BACKFILL\(window.node.map { " \($0)" } ?? "")\(length)"
    }

    /// Why the wait is what it is: live queue against the historical prior, and who is ahead.
    private func detail(_ candidate: RouterCandidate) -> [String] {
        var wait = ["wait"]
        if let live = candidate.liveWaitSeconds { wait.append("live \(RouterText.duration(live))") }
        if let hist = candidate.histWaitSeconds { wait.append("hist \(RouterText.duration(hist))") }
        if let weight = candidate.priorWeight { wait.append("prior \(RouterText.percent(weight))") }
        if let samples = candidate.observations { wait.append("n \(samples.formatted())") }
        var queue = ["pending", "own \(candidate.ownPending ?? 0)", "peer \(candidate.otherPending ?? 0)"]
        if let release = candidate.releaseSeconds, release > 0 { queue.append("release \(RouterText.duration(release))") }
        if let largest = candidate.largestFreeNodeGPUs, let most = candidate.maxNodeGPUs {
            queue.append("node \(largest)/\(most) free")
        }
        var lines = [wait, queue]
        if candidate.penaltySeconds > 0 {
            lines.append([
                "penalty", "fragmentation \(RouterText.duration(candidate.fragmentationPenaltySeconds))",
                "peer impact \(RouterText.duration(candidate.peerImpactPenaltySeconds))",
            ])
        }
        if candidate.softYieldRecommended { lines.append(["soft yield recommended"]) }
        return lines.filter { $0.count > 1 || $0 == ["soft yield recommended"] }.map { $0.joined(separator: " · ") }
    }

    private func tint(_ status: RouterCandidateStatus) -> Color {
        switch status {
        case .immediate, .freeNow: palette.status(.idle)
        case .backfill: palette.gpu
        case .quota: palette.status(.busy)
        case .queued: palette.status(.unknown)
        }
    }

    // MARK: Calibration

    private func calibration(_ routing: RouterState) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                MicroLabel("Calibration", palette: palette)
                Spacer(minLength: 8)
                if let samples = routing.observations {
                    Text("\(samples.formatted()) sacct samples")
                        .font(palette.text(11))
                        .foregroundStyle(palette.secondary)
                }
            }
            if let calibration = routing.calibration, calibration.n > 0 {
                HStack(spacing: 13) {
                    metric("n", calibration.n.formatted())
                    if let mae = calibration.maeSeconds { metric("MAE", RouterText.duration(mae)) }
                    if let bias = calibration.biasSeconds { metric("bias", RouterText.signedDuration(bias)) }
                    if let rate = calibration.within5mRate { metric("≤5m", RouterText.percent(rate)) }
                    if let rate = calibration.within2xRate { metric("≤2×", RouterText.percent(rate)) }
                    Spacer(minLength: 0)
                }
            } else {
                Text("Awaiting first calibrated smart acquisition")
                    .font(palette.text(11.5))
                    .foregroundStyle(palette.secondary)
            }
        }
        .padding(.horizontal, panelInset)
        .padding(.vertical, 9)
    }

    // MARK: Harness

    private var harness: some View {
        let rows = HarnessLeaseRow.rows(leases: store.leases, board: store.board)
        let agents = store.board?.agents ?? []
        let claims = store.board?.claims ?? []
        let summary = [
            Self.count(rows.count, "lease"), Self.count(agents.count, "agent"), Self.count(claims.count, "claim"),
        ].joined(separator: " · ")
        return VStack(spacing: 0) {
            Hairline(palette: palette).padding(.horizontal, panelInset)
            Button {
                showsHarness.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(palette.tertiary)
                        .rotationEffect(.degrees(showsHarness ? 90 : 0))
                    MicroLabel("Harness", palette: palette)
                    Spacer(minLength: 8)
                    Text(store.hasLoadedHarness ? summary : "Reading")
                        .font(palette.text(11))
                        .foregroundStyle(palette.secondary)
                }
                .padding(.horizontal, panelInset)
                .frame(height: 29)
            }
            .buttonStyle(AtlasButtonStyle(palette: palette))
            .accessibilityLabel("Harness leases and board, \(summary)")
            .accessibilityHint(showsHarness ? "Collapse" : "Expand")

            if showsHarness {
                if let error = store.harnessError {
                    harnessNote("\(error)\(rows.isEmpty ? "" : " Showing the last reading.")", status: .busy)
                }
                if store.hasLoadedHarness, store.harnessError == nil, store.leases == nil, store.board == nil {
                    harnessNote("This hub publishes no lease registry or board.", status: .unknown)
                } else if store.hasLoadedHarness {
                    if rows.isEmpty, store.harnessError == nil {
                        harnessNote("No retained leases.", status: .unknown)
                    }
                    ForEach(rows) { leaseRow($0) }
                    ForEach(agents) { agentRow($0) }
                    ForEach(claims) { claimRow($0) }
                }
            }
        }
    }

    private static func count(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    private func harnessNote(_ text: String, status: NodeStatus) -> some View {
        HStack(spacing: 8) {
            PlotMark(color: palette.status(status))
            Text(text)
                .font(palette.text(11.5))
                .foregroundStyle(palette.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, panelInset)
        .frame(minHeight: 26)
    }

    private func leaseRow(_ row: HarnessLeaseRow) -> some View {
        let status = Self.leaseStatus(row)
        let name = [row.profile.map { RouterText.profile($0, short: true) }, row.node].compactMap { $0 }
            .joined(separator: " · ")
        let expiry: String = if row.isStale {
            "stale"
        } else if let expiresAt = row.expiresAt {
            RouterText.remaining(until: expiresAt, now: now)
        } else {
            row.timeLeft.map { "\($0) left" } ?? "—"
        }
        return HStack(spacing: 8) {
            PlotMark(color: palette.status(status))
            Text(name.isEmpty ? "lease" : name)
                .font(palette.text(12, weight: .semibold))
                .frame(width: 96, alignment: .leading)
            RouterBadge(text: (row.isStale ? "stale" : row.state ?? "unknown").uppercased(), tint: palette.status(status))
            Text(row.occupancy ?? "")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.jobID.map { "#\($0)" } ?? "")
                .font(Self.mono(10.5))
                .fixedSize()
            Text(expiry)
                .foregroundStyle(row.isStale ? palette.status(.busy) : palette.secondary)
                .fixedSize()
        }
        .font(palette.text(11.5))
        .foregroundStyle(palette.secondary)
        .lineLimit(1)
        .padding(.horizontal, panelInset)
        .frame(height: 26)
        .accessibilityElement(children: .combine)
        .help([row.label, row.owner.map { "held by \($0)" }, row.id].compactMap { $0 }.joined(separator: " · "))
    }

    private static func leaseStatus(_ row: HarnessLeaseRow) -> NodeStatus {
        if row.isStale { return .busy }
        switch row.state?.lowercased() {
        case "held", "active", "running": return .idle
        case "acquiring", "pending", "submitted": return .partial
        case "retiring", "retired", "draining": return .drain
        default: return .unknown
        }
    }

    private func agentRow(_ agent: BoardAgent) -> some View {
        boardRow(
            kind: "agent", title: agent.id,
            detail: [agent.client, agent.project, agent.summary].compactMap { $0 }.joined(separator: " · "),
            trailing: agent.status ?? ""
        )
    }

    private func claimRow(_ claim: BoardClaim) -> some View {
        boardRow(
            kind: "claim", title: claim.title ?? claim.id,
            detail: [claim.project, claim.owner].compactMap { $0 }.joined(separator: " · "),
            trailing: claim.jobID.map { "#\($0)" } ?? claim.status ?? ""
        )
        .help([claim.id, claim.leaseID].compactMap { $0 }.joined(separator: " · "))
    }

    private func boardRow(kind: String, title: String, detail: String, trailing: String) -> some View {
        HStack(spacing: 8) {
            Text(kind)
                .font(Self.mono(10))
                .foregroundStyle(palette.tertiary)
                .frame(width: 34, alignment: .leading)
            Text(title)
                .font(palette.text(12, weight: .medium))
                .foregroundStyle(palette.primary)
                .truncationMode(.middle)
                .layoutPriority(1)
            Text(detail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(trailing)
                .font(Self.mono(10.5))
        }
        .font(palette.text(11.5))
        .foregroundStyle(palette.secondary)
        .lineLimit(1)
        .padding(.horizontal, panelInset)
        .frame(height: 24)
        .accessibilityElement(children: .combine)
    }

    private static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Marks

/// Bar pigments: ochre for time spent waiting, tile indigo for GPU time,
/// wisteria grey for modeled penalties that are not real time.
private extension AppPalette {
    var routerWait: Color { status(.partial) }
    var routerCompute: Color { gpu }
    var routerPenalty: Color { status(.drain) }
}

/// One row of mutually exclusive choices, set like keys on a plate.
private struct RouterPillGroup<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    let palette: AppPalette
    var labelWidth: CGFloat?

    var body: some View {
        HStack(spacing: 6) {
            MicroLabel(label, palette: palette)
                .frame(width: labelWidth, alignment: .leading)
                .accessibilityHidden(true)
            HStack(spacing: 2) {
                ForEach(options, id: \.value) { option in
                    let selected = selection == option.value
                    Button {
                        selection = option.value
                    } label: {
                        Text(option.title)
                            .font(palette.text(11.5, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? palette.primary : palette.secondary)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(palette.elevated)
                                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(palette.divider) }
                                }
                            }
                    }
                    .buttonStyle(AtlasButtonStyle(palette: palette))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// Small inked stamp for a state word.
private struct RouterBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.5)
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background { RoundedRectangle(cornerRadius: 3, style: .continuous).fill(tint.opacity(0.16)) }
            .fixedSize()
    }
}

/// Wait, compute and penalty laid end to end against the slowest candidate,
/// so the shortest bar is the best pick and its makeup says why.
private struct RouterScoreBar: View {
    let fractions: (wait: Double, compute: Double, penalty: Double)
    let palette: AppPalette

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            HStack(spacing: 1) {
                if fractions.wait > 0 { Rectangle().fill(palette.routerWait).frame(width: width * fractions.wait) }
                if fractions.compute > 0 { Rectangle().fill(palette.routerCompute).frame(width: width * fractions.compute) }
                if fractions.penalty > 0 { Rectangle().fill(palette.routerPenalty).frame(width: width * fractions.penalty) }
                Spacer(minLength: 0)
            }
            .background(palette.track)
        }
        .frame(height: 5)
        .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
        .accessibilityHidden(true)
    }
}
