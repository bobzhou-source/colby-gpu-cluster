import AppKit
import SwiftUI

/// The router question as stored preferences. The Router tab sets it and the
/// diorama's route overlay reads the same one.
struct RouterQueryPreferences: DynamicProperty {
    @AppStorage("routerMinVRAMGB") var minVRAMGB = 40
    @AppStorage("routerDurationMinutes") var durationMinutes = 30
    @AppStorage("routerRole") var role = RouterQuery.Role.train
    @AppStorage("routerGPUs") var gpus = 1
    /// 0 stores "Auto".
    @AppStorage("routerHostMemoryGB") var hostMemoryGB = 0
    @AppStorage("routerCheckpointable") var checkpointable = false

    var query: RouterQuery {
        RouterQuery(
            minVRAMGB: minVRAMGB, durationMinutes: durationMinutes, role: role, gpus: gpus,
            hostMemoryGB: hostMemoryGB, checkpointable: checkpointable
        )
    }
}

/// The Router drawer: set a job's shape on the dials and watch the Smart
/// Router's ranking play out as a race. The panel that hosts it does the reading.
struct RouterView: View {
    let store: RouterStore
    /// `nil` when the panel is not reading from mleh-hub.
    let socketPath: String?
    let sourceName: String
    let now: Date
    let palette: AppPalette
    let onUseHub: () -> Void
    let onRetry: () -> Void

    private var preferences = RouterQueryPreferences()
    @AppStorage("routerShowsLedger") private var showsLedger = false
    @State private var hoveredLane: String?
    @State private var pinnedLane: String?
    @State private var copiedCommand: String?

    init(
        store: RouterStore, socketPath: String?, sourceName: String, now: Date, palette: AppPalette,
        onUseHub: @escaping () -> Void, onRetry: @escaping () -> Void
    ) {
        self.store = store
        self.socketPath = socketPath
        self.sourceName = sourceName
        self.now = now
        self.palette = palette
        self.onUseHub = onUseHub
        self.onRetry = onRetry
    }

    var body: some View {
        if socketPath == nil {
            notice
        } else {
            let query = preferences.query
            VStack(spacing: 0) {
                dials
                Hairline(palette: palette)
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            ranking(query: query)
                            ledger.id(Self.ledgerID)
                        }
                        .padding(.bottom, 8)
                    }
                    // An opened ledger is brought into view whole, not left under the fold.
                    .onChange(of: showsLedger) { _, isOpen in
                        guard isOpen else { return }
                        Task { @MainActor in scroll.scrollTo(Self.ledgerID, anchor: .bottom) }
                    }
                }
            }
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

    // MARK: Dials

    /// The whole question on one faceplate: six detent dials, scrubbed or clicked.
    private var dials: some View {
        HStack(spacing: 0) {
            RouterDial(
                title: "VRAM", options: RouterQuery.vramOptions, selection: preferences.$minVRAMGB,
                palette: palette, hint: "Least VRAM per GPU"
            ) { "\($0)G" }
            .frame(width: 62)
            Hairline(palette: palette, vertical: true)
            RouterDial(
                title: "Run time", options: RouterQuery.durationOptions, selection: preferences.$durationMinutes,
                palette: palette, hint: "How long the job runs on the baseline GPU"
            ) { RouterText.duration(Double($0) * 60) }
            .frame(width: 80)
            Hairline(palette: palette, vertical: true)
            RouterDial(
                title: "GPUs", options: RouterQuery.gpuOptions, selection: preferences.$gpus,
                palette: palette, hint: "GPUs on one node"
            ) { "×\($0)" }
            .frame(width: 56)
            Hairline(palette: palette, vertical: true)
            RouterDial(
                title: "Role", options: RouterQuery.Role.allCases, selection: preferences.$role,
                palette: palette, hint: "Eval jobs prefer the small tiers"
            ) { $0.title }
            .frame(width: 60)
            Hairline(palette: palette, vertical: true)
            RouterDial(
                title: "Host RAM", options: RouterQuery.hostMemoryOptions.map { $0 ?? 0 }, selection: preferences.$hostMemoryGB,
                palette: palette, hint: "Host memory; Auto takes each profile's default"
            ) { $0 > 0 ? "\($0)G" : "Auto" }
            .frame(width: 76)
            Hairline(palette: palette, vertical: true)
            RouterDial(
                title: "Checkpoint", options: [false, true], selection: preferences.$checkpointable,
                palette: palette,
                hint: "A checkpointable job may run in idle gaps of \(RouterQuery.sliceMinutes) minutes or more"
            ) { $0 ? "≥\(RouterQuery.sliceMinutes)m" : "Off" }
            .frame(maxWidth: .infinity)
        }
        .frame(height: 48)
        .padding(.horizontal, panelInset - 8)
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
            let race = RouterRace(estimate: routing.estimate, query: store.routedQuery ?? query)
            if let pick = race.winner {
                let pinned = race.lanes.first { $0.id == pinnedLane }
                let subject = pinned ?? race.lanes.first { $0.id == hoveredLane } ?? pick
                VStack(alignment: .leading, spacing: 0) {
                    verdict(race, pick: pick)
                    RouterRacePlate(
                        race: race, palette: palette, focus: hoveredLane ?? pinnedLane, pinned: pinnedLane,
                        onHover: { lane, inside in
                            if inside { hoveredLane = lane } else if hoveredLane == lane { hoveredLane = nil }
                        },
                        onPin: { pinnedLane = pinnedLane == $0 ? nil : $0 }
                    )
                    .padding(.top, 6)
                    laneDetail(subject, isOpen: pinned != nil)
                        .padding(.top, 2)
                }
                // An answer to the previous question fades until its own arrives.
                .opacity(store.routedQuery == query ? 1 : 0.5)
                command(query)
            } else {
                let asked = store.routedQuery ?? query
                let unranked = routing.estimate.unqualifiedGRES.map { RouterText.profile($0.gpuProfile, short: true) }
                message(
                    "No qualified profile fits \(asked.minVRAMGB)G \(asked.gpus == 1 ? "on one GPU" : "across \(asked.gpus) GPUs")",
                    detail: "Lower the VRAM or the GPU count to see a route."
                        + (unranked.isEmpty ? "" : " The router has not qualified \(unranked.joined(separator: ", ")), so it is never ranked.")
                )
            }
        } else if let error = store.routerError {
            message("The router is out of reach", detail: error, retry: true)
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking the router")
                    .font(palette.text(12))
                    .foregroundStyle(palette.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 160)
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
        .frame(maxWidth: .infinity, minHeight: 160)
    }

    /// The answer in display type, and one line on why.
    private func verdict(_ race: RouterRace, pick: RouterRace.Lane) -> some View {
        let name = RouterText.profile(pick.candidate.gpuProfile)
        let total = RouterText.duration(pick.finish)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    MicroLabel(race.raceK > 1 ? "Route to · race of \(race.raceK)" : "Route to", palette: palette)
                    Text(name).font(palette.display(25, weight: .bold))
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 0) {
                    MicroLabel("Done in", palette: palette)
                    Text(total).font(palette.display(25, weight: .bold))
                }
            }
            .lineLimit(1)
            Text(race.verdict)
                .font(palette.text(11.5))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, panelInset)
        .padding(.top, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Route to \(name), done in \(total). \(race.verdict)")
    }

    // MARK: Lane detail

    /// One quiet line on how a lane's wait was modeled; it follows the pointer
    /// until a lane is pinned, which opens the figures behind the estimate.
    private func laneDetail(_ lane: RouterRace.Lane, isOpen: Bool) -> some View {
        let candidate = lane.candidate
        let note = candidate.quotaThrottled
            ? candidate.quotaReason ?? "held by a scheduler quota"
            : candidate.softYieldRecommended ? "soft yield recommended" : nil
        let brief = [
            candidate.liveWaitSeconds.map { $0 < 60 ? "no queue now" : "queue \(RouterText.duration($0)) now" },
            candidate.histWaitSeconds.map { "typically \(RouterText.duration($0))" },
            candidate.uncertainty.map { "±\(RouterText.percent($0))" },
        ].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                pinnedLane = isOpen ? nil : lane.id
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(palette.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    MicroLabel("\(lane.name) · \(candidate.status.rawValue)", palette: palette, color: palette.secondary)
                        .layoutPriority(1)
                    if let note {
                        Text(note)
                            .font(palette.text(10.5))
                            .foregroundStyle(palette.status(candidate.quotaThrottled ? .busy : .partial))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if isOpen {
                        MicroLabel("Pinned", palette: palette)
                            .layoutPriority(1)
                    } else if note == nil {
                        Text(brief)
                            .font(palette.text(10.5))
                            .foregroundStyle(palette.tertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, panelInset)
                .frame(height: 22)
            }
            .buttonStyle(AtlasButtonStyle(palette: palette))
            .accessibilityLabel(
                [lane.name, candidate.status.rawValue.lowercased(), note, brief].compactMap { $0 }.joined(separator: ", ")
            )
            .accessibilityHint(isOpen ? "Collapse the figures" : "Show the figures behind the estimate")
            if isOpen { laneFigures(lane) }
        }
    }

    /// Everything the router weighed for one lane, in plain words: the wait on the left, the place on the right.
    private func laneFigures(_ lane: RouterRace.Lane) -> some View {
        let candidate = lane.candidate
        let dash = "—"
        let free = [
            candidate.freeGPUs.map { "\($0)" },
            candidate.largestFreeNodeGPUs.flatMap { most in candidate.maxNodeGPUs.map { "freest node \(most) of \($0)" } },
        ].compactMap { $0 }.joined(separator: " · ")
        let penalty = [
            candidate.fragmentationPenaltySeconds > 0
                ? "fragmenting \(RouterText.duration(candidate.fragmentationPenaltySeconds))" : nil,
            candidate.peerImpactPenaltySeconds > 0 ? "peers \(RouterText.duration(candidate.peerImpactPenaltySeconds))" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
        let gap = lane.gaps.first.map {
            "\($0.node ?? "node") \(RouterText.duration($0.seconds))\($0.sliceOnly ? " slice" : "")"
        }
        let typical = [
            candidate.histWaitSeconds.map { RouterText.duration($0) },
            candidate.uncertainty.map { "±\(RouterText.percent($0))" },
        ].compactMap { $0 }.joined(separator: " ")
        let history = [
            candidate.observations.map { "\($0.formatted()) jobs" },
            candidate.priorWeight.map { "\(RouterText.percent($0)) weight" },
        ].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 0) {
            Hairline(palette: palette)
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 0) {
                    figure("Queue now", candidate.liveWaitSeconds.map { RouterText.duration($0) } ?? dash, label: 78)
                    figure("Typical", typical.isEmpty ? dash : typical, label: 78)
                    figure("History", history.isEmpty ? dash : history, label: 78)
                    figure("Walltime", candidate.recommendedWalltimeSeconds.map { RouterText.duration($0) } ?? dash, label: 78)
                }
                VStack(spacing: 0) {
                    figure("Free GPUs", free.isEmpty ? dash : free, label: 66)
                    figure("Pending", "\(candidate.ownPending ?? 0) yours · \(candidate.otherPending ?? 0) peers", label: 66)
                    figure("Penalty", penalty.isEmpty ? "none" : penalty, label: 66)
                    figure("Idle gap", gap ?? "none", label: 66)
                }
            }
            .padding(.vertical, 3)
            Hairline(palette: palette)
        }
        .padding(.horizontal, panelInset)
        .accessibilityElement(children: .combine)
    }

    private func figure(_ title: String, _ value: String, label: CGFloat) -> some View {
        HStack(spacing: 6) {
            MicroLabel(title, palette: palette)
                .frame(width: label, alignment: .leading)
            Text(value)
                .font(palette.text(10.5, weight: .medium))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .frame(height: 15)
    }

    // MARK: Command

    private func command(_ query: RouterQuery) -> some View {
        let command = query.cliCommand
        let copied = copiedCommand == command
        return HStack(alignment: .center, spacing: 6) {
            Text(query.cliLines(width: 58))
                .font(Self.mono(9.5))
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
            .accessibilityLabel("Copy acquire command")
            .help("Copy the command that acquires this lease")
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .padding(.vertical, 5)
        .background { RoundedRectangle(cornerRadius: 4).fill(palette.background) }
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(palette.divider) }
        .padding(.horizontal, panelInset)
        .padding(.top, 7)
        .padding(.bottom, 7)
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

    // MARK: Ledger

    /// The router's bookkeeping, one line until asked for: how well its
    /// forecasts have held, and the leases and claims it reasons about.
    private var ledger: some View {
        let rows = HarnessLeaseRow.rows(leases: store.leases, board: store.board)
        let agents = store.board?.agents ?? []
        let claims = store.board?.claims ?? []
        let calibration = store.routing?.calibration.flatMap { $0.n > 0 ? $0 : nil }
        let summary = [
            calibration?.maeSeconds.map { "forecast ±\(RouterText.duration($0))" },
            store.hasLoadedHarness ? Self.count(rows.count, "lease") : nil,
            agents.isEmpty ? nil : Self.count(agents.count, "agent"),
            claims.isEmpty ? nil : Self.count(claims.count, "claim"),
            store.routing?.observedAt.map { "seen \(AppShellTimestampLabel.age(from: $0, to: now)) ago" },
        ].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 0) {
            Hairline(palette: palette).padding(.horizontal, panelInset)
            Button {
                showsLedger.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(palette.tertiary)
                        .rotationEffect(.degrees(showsLedger ? 90 : 0))
                    MicroLabel("Ledger", palette: palette)
                    Spacer(minLength: 8)
                    Text(summary)
                        .font(palette.text(11))
                        .foregroundStyle(palette.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, panelInset)
                .frame(height: 28)
            }
            .buttonStyle(AtlasButtonStyle(palette: palette))
            .accessibilityLabel("Ledger: \(summary)")
            .accessibilityHint(showsLedger ? "Collapse" : "Expand")

            if showsLedger {
                if let routing = store.routing {
                    calibrationRow(routing)
                    if store.hasLoadedHarness || store.harnessError != nil {
                        Hairline(palette: palette).padding(.horizontal, panelInset)
                    }
                }
                if let error = store.harnessError {
                    ledgerNote("\(error)\(rows.isEmpty ? "" : " Showing the last reading.")", status: .busy)
                }
                if store.hasLoadedHarness, store.harnessError == nil, store.leases == nil, store.board == nil {
                    ledgerNote("This hub publishes no lease registry or board.", status: .unknown)
                } else if store.hasLoadedHarness {
                    if rows.isEmpty, store.harnessError == nil {
                        ledgerNote("No retained leases.", status: .unknown)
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

    private static let ledgerID = "ledger"

    /// Every ledger row opens with its kind in one column, so what follows lines up down the list.
    private func ledgerKind(_ kind: String) -> some View {
        Text(kind)
            .font(Self.mono(10))
            .foregroundStyle(palette.tertiary)
            .frame(width: 50, alignment: .leading)
    }

    private func calibrationRow(_ routing: RouterState) -> some View {
        HStack(spacing: 8) {
            ledgerKind("forecast")
            if let calibration = routing.calibration, calibration.n > 0 {
                HStack(spacing: 11) {
                    metric("n", calibration.n.formatted())
                    if let mae = calibration.maeSeconds { metric("MAE", RouterText.duration(mae)) }
                    if let bias = calibration.biasSeconds { metric("bias", RouterText.signedDuration(bias)) }
                    if let rate = calibration.within5mRate { metric("≤5m", RouterText.percent(rate)) }
                    if let rate = calibration.within2xRate { metric("≤2×", RouterText.percent(rate)) }
                }
            } else {
                Text("Awaiting the first calibrated acquisition")
                    .font(palette.text(11.5))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let samples = routing.observations {
                Text("\(samples.formatted()) samples")
                    .font(palette.text(11))
                    .foregroundStyle(palette.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, panelInset)
        .frame(height: 24)
        .accessibilityElement(children: .combine)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(palette.tertiary)
            Text(value).foregroundStyle(palette.secondary)
        }
        .font(Self.mono(10.5))
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func ledgerNote(_ text: String, status: NodeStatus) -> some View {
        HStack(spacing: 8) {
            PlotMark(color: palette.status(status))
            Text(text)
                .font(palette.text(11.5))
                .foregroundStyle(palette.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, panelInset)
        .frame(minHeight: 24)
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
            ledgerKind("lease")
            Text(name.isEmpty ? "—" : name)
                .font(palette.text(12, weight: .semibold))
                .foregroundStyle(palette.primary)
                .frame(width: 84, alignment: .leading)
            Text((row.isStale ? "stale" : row.state ?? "unknown").uppercased())
                .font(palette.text(9.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(palette.status(status))
                .frame(width: 66, alignment: .leading)
            Text(row.occupancy ?? "")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.jobID.map { "#\($0)" } ?? "")
                .font(Self.mono(10.5))
                .frame(width: 58, alignment: .trailing)
            Text(expiry)
                .foregroundStyle(row.isStale ? palette.status(.busy) : palette.secondary)
                .frame(width: 70, alignment: .trailing)
        }
        .font(palette.text(11.5))
        .foregroundStyle(palette.secondary)
        .lineLimit(1)
        .padding(.horizontal, panelInset)
        .frame(height: 24)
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
            ledgerKind(kind)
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

// MARK: - Dial

/// A detent dial: the setting in bold over a ruled rail with one notch per
/// choice. Drag along it to scrub through the notches, or click one.
private struct RouterDial<Value: Hashable>: View {
    let title: String
    let options: [Value]
    @Binding var selection: Value
    let palette: AppPalette
    let hint: String
    let name: (Value) -> String

    @State private var hovered = false
    @State private var scrubbing = false

    private static var inset: CGFloat { 8 }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            VStack(alignment: .leading, spacing: 1) {
                MicroLabel(title, palette: palette)
                Text(name(selection))
                    .font(palette.display(14, weight: .bold))
                    .foregroundStyle(palette.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Canvas { context, size in
                    let base = size.height - 1
                    var rail = Path()
                    rail.move(to: CGPoint(x: 0, y: base))
                    rail.addLine(to: CGPoint(x: size.width, y: base))
                    context.stroke(rail, with: .color(palette.tertiary.opacity(0.7)), lineWidth: 0.6)
                    for index in options.indices {
                        let x = Self.notch(index, of: options.count, width: size.width)
                        if options[index] == selection {
                            context.fill(
                                Path(roundedRect: CGRect(x: x - 2, y: 0, width: 4, height: size.height), cornerRadius: 1.2),
                                with: .color(palette.accent)
                            )
                        } else {
                            var tick = Path()
                            tick.move(to: CGPoint(x: x, y: base - 4))
                            tick.addLine(to: CGPoint(x: x, y: base))
                            context.stroke(tick, with: .color(palette.secondary.opacity(0.8)), lineWidth: 0.8)
                        }
                    }
                }
                .frame(height: 8)
            }
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 6)
            .frame(width: width, height: proxy.size.height, alignment: .leading)
            .background(hovered || scrubbing ? palette.elevated : Color.clear)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // A press alone decides nothing: a click chooses on release, a drag scrubs.
                        if abs(value.translation.width) > 3 { scrubbing = true }
                        if scrubbing { select(nearest: value.location.x, width: width) }
                    }
                    .onEnded { value in
                        if !scrubbing {
                            if options.count == 2 { step(1, wraps: true) } else { select(nearest: value.location.x, width: width) }
                        }
                        scrubbing = false
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(name(selection))
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1, wraps: false)
        }
        .help(hint)
    }

    private static func notch(_ index: Int, of count: Int, width: CGFloat) -> CGFloat {
        let margin: CGFloat = 3
        guard count > 1 else { return margin }
        return margin + (width - margin * 2) * CGFloat(index) / CGFloat(count - 1)
    }

    private func select(nearest x: CGFloat, width: CGFloat) {
        let rail = width - Self.inset * 2
        let nearest = options.indices.min {
            abs(Self.notch($0, of: options.count, width: rail) + Self.inset - x)
                < abs(Self.notch($1, of: options.count, width: rail) + Self.inset - x)
        }
        if let nearest, options[nearest] != selection { selection = options[nearest] }
    }

    private func step(_ delta: Int, wraps: Bool) {
        guard !options.isEmpty else { return }
        let current = options.firstIndex(of: selection) ?? 0
        let next = wraps
            ? (current + delta + options.count) % options.count
            : min(max(0, current + delta), options.count - 1)
        if options[next] != selection { selection = options[next] }
    }
}
