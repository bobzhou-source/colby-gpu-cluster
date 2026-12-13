import AppKit
import SwiftUI

func sceneDimming(for state: SnapshotRefreshState) -> Double {
    switch state {
    case .fresh, .refreshing: 0
    case .stale: 0.35
    case .unavailable: 1
    }
}

struct CityWhyBubble {
    let target: CityHitTarget
    let entityID: String
    let shownAt: Date
}

enum CityWhyText {
    static func text(for target: CityHitTarget, frame: CityFrameState, scape: CityScape, band: ZoomBand) -> String? {
        switch target {
        case let .plot(id), let .civicIsland(id):
            return scape.plots.first(where: { $0.id == id }).map {
                plotTooltipText(for: $0, band: band, reading: frame.directives.telemetry[$0.id])
            }
        case let .agent(id):
            guard let agent = frame.agents.first(where: { $0.id == id }) else { return nil }
            guard let jobID = agent.pendingJobID, let cue = frame.directives.telemetry.queue[jobID] else { return agent.reasonText }
            return agent.reasonText + queueTargetText(cue, scape: scape)
        case let .commuteCar(id):
            for cars in frame.vehicles.commuteByPlotID.values {
                if let car = cars.first(where: { $0.id == id }) { return car.reasonText }
            }
            return nil
        case let .queuedCar(id):
            guard let car = frame.vehicles.queue.first(where: { $0.id == id }) else { return nil }
            guard let jobID = car.pendingJobID, let cue = frame.directives.telemetry.queue[jobID] else { return car.reasonText }
            return car.reasonText + queueTargetText(cue, scape: scape)
        case .campground: return frame.campground.reasonText
        case .kaiju: return frame.kaijuReasonText
        case .titan: return frame.titanReasonText
        case .ufo: return frame.ufoReasonText
        case .ferry: return frame.vehicles.ferry.reasonText
        case .balloon:
            if frame.balloon.burnerProgress != nil { return "Balloon · firing the burner" }
            if frame.mood.tier == .storm { return "Balloon · buffeted by storm winds" }
            if frame.balloon.celebration > 0.5 { return "Balloon · flying the festival pennants" }
            return "Balloon · drifting with the wind"
        case .duck: return "Duck · drifting downriver"
        case .worksGate:
            guard let first = frame.cpuPending.first else { return "Works Gate · no CPU jobs queued" }
            let count = frame.cpuPending.count
            return "\(count) CPU \(count == 1 ? "job" : "jobs") queued · \(first.reason)"
        case let .picnic(id):
            return CityWorldDirector.activityKind(plotID: id) == .dogWalk ? "Corgi · out for a walk" : "Picnic · taking a break"
        case .activity(.picnic): return "Picnic · taking a break"
        case .activity(.kite): return "Kite · catching the breeze"
        case .activity(.dogWalk): return "Corgi · out for a walk"
        case .activity(.ballGame): return "Ball game · playing catch"
        case .activity(.gardening): return "Gardening · tending the sprouts"
        case let .fantasy(kind): return frame.fantasy.reasonText(for: kind)
        case .tree, .parkedCar: return nil
        }
    }

    private static func queueTargetText(_ cue: CityTelemetryDirectives.QueueCue, scape: CityScape) -> String {
        guard !cue.targetPlotIDs.isEmpty else { return "" }
        var seen = Set<String>()
        let names = cue.targetPlotIDs.compactMap { id -> String? in
            guard let name = scape.plots.first(where: { $0.id == id })?.node.name,
                  seen.insert(name).inserted else { return nil }
            return name
        }
        return names.isEmpty ? "" : " · \(names.joined(separator: ", "))"
    }

    private static func plotTooltipText(for plot: CityPlot, band: ZoomBand, reading: CityTelemetryDirectives.Plot?) -> String {
        if plot.isCivic {
            let allocated = plot.node.cpu?.allocated.map(String.init) ?? "?"
            let total = plot.node.cpu?.total.map(String.init) ?? "?"
            let state = plot.mode == .unknown ? "usage unknown" : plot.node.stateLabel
            let era = CityRuntimeEra.label(for: plot.node).map { " · \($0)" } ?? ""
            return "\(plot.node.name) · \(allocated)/\(total) cores · \(state)\(era)" + leaseText(reading)
        }
        let name = plot.gpuCount > 1 ? "\(plot.node.name) · GPU \(plot.gpuIndex)/\(plot.gpuCount)" : plot.node.name
        var text = name
        // Slurm reports jobs on the node, not which hardware slot runs them.
        if let job = plot.node.jobs.first(where: { $0.state == "RUNNING" }) {
            if band == .province { text += " · \(plot.node.jobs.count { $0.state == "RUNNING" }) running" }
            text += " · \(job.name) · \(job.user)"
            if let era = CityRuntimeEra.label(for: plot.node) { text += " · \(era)" }
            if let remaining = job.remainingSeconds {
                text += " · \(DurationText.compact(remaining)) left"
            }
        } else {
            text += " · \(band == .province ? plot.node.freeInText : CalmCityStyle.buildingState(for: plot).rawValue)"
        }
        if let reading {
            if let utilization = reading.utilizationPercent, utilization.isFinite {
                text += " · \(utilization.formatted(.number.precision(.fractionLength(0))))% util"
            }
            if let temperature = reading.temperatureCelsius, temperature.isFinite {
                text += " · \(temperature.formatted(.number.precision(.fractionLength(0))))°C"
            }
            if let vram = reading.vramFraction {
                text += " · \(RouterText.percent(vram)) VRAM\(reading.vramBand == .critical ? " (OOM risk)" : "")"
            }
            if let watts = reading.powerWattsPerDevice, watts.isFinite {
                text += " · \(watts.formatted(.number.precision(.fractionLength(0)))) W/GPU"
            }
            if reading.isStalled { text += " · Stalled (<10% util)" }
            if reading.isStale { text += " · GPU telemetry stale" }
            if let seconds = reading.freeingSoonSeconds {
                text += " · Opening soon (~\(DurationText.compact(seconds)))"
            } else if let seconds = reading.tierSoonestFreeSeconds, seconds >= 0, seconds < 1_800 {
                let tier = GPUTier(rawValue: plot.gres?.profile ?? plot.node.profile)?.shortLabel ?? plot.node.gpuType
                text += " · Next \(tier) wall limit ~\(DurationText.compact(seconds))"
            }
            if let seconds = reading.routerReleaseSeconds, let rounded = Int(exactly: seconds.rounded(.up)), rounded >= 0 {
                text += " · Router tier release ~\(DurationText.compact(rounded))"
            }
            if let quota = reading.routerQuotaReason { text += " · Router: \(quota)" }
        }
        return text + leaseText(reading)
    }

    private static func leaseText(_ reading: CityTelemetryDirectives.Plot?) -> String {
        guard let reading else { return "" }
        var text = reading.isOwn ? " · Own" : ""
        for lease in reading.leases {
            let label = lease.jobLabel.map { "Lease: \($0)" }
            let purpose = lease.purpose.flatMap { $0 == lease.jobLabel ? nil : "Purpose: \($0)" }
            let owner = lease.owner.map { "Owner: \($0)" }
            for part in [label, purpose, owner].compactMap({ $0 }) { text += " · \(part)" }
        }
        return text
    }
}

extension CityRenderer {
    static func nonOverlappingLabelRects(_ candidates: [CGRect]) -> [CGRect] {
        candidates.reduce(into: []) { placed, candidate in
            if !placed.contains(where: { $0.intersects(candidate) }) { placed.append(candidate) }
        }
    }

    static func jobPlateLines(node: ClusterNode) -> [String] {
        let runningJobs = node.jobs.filter { $0.state == "RUNNING" }
        var lines = runningJobs.prefix(2).map { job in
            let elapsed = job.elapsedSeconds.map(DurationText.compact) ?? "0m"
            let remaining = job.remainingSeconds.map { "\(DurationText.compact($0)) left" } ?? "no wall"
            return "\(job.id) \(job.user) · \(elapsed) · \(remaining)"
        }
        if runningJobs.count > lines.count {
            lines.append("+\(runningJobs.count - lines.count) more")
        }
        return lines
    }

    /// The single hardware/VRAM fact for a plot, stated once — with the GPU
    /// ordinal only when the node actually has more than one unit.
    static func hardwareSignText(gpuIndex: Int, gpuCount: Int, gpuType: String, vramGB: Double) -> String {
        let hardware = vramGB > 0 ? "\(gpuType) · POP \(Int(vramGB)) GB" : "\(gpuType) · POP unknown"
        return gpuCount > 1 ? "GPU \(gpuIndex)/\(gpuCount) · \(hardware)" : hardware
    }

    private static func hardwareSignText(for plot: CityPlot) -> String {
        if plot.isCivic {
            guard let cores = plot.node.cpu?.total else { return "CPU · cores ?" }
            let ram = plot.node.memoryMB?.total.map { "\(Int((Double($0) / 1024).rounded()))G" } ?? "RAM ?"
            return "CPU · \(cores)c · \(ram)"
        }
        return hardwareSignText(gpuIndex: plot.gpuIndex, gpuCount: plot.gpuCount,
                                gpuType: plot.gres?.gpuType ?? plot.node.gpuType,
                                vramGB: plot.gres?.vramGB ?? plot.node.vramGB)
    }

    func drawFreshnessOverlay(context: inout GraphicsContext, size: CGSize, state: SnapshotRefreshState, date: Date) {
        let dimming = sceneDimming(for: state)
        guard dimming > 0 || state == .refreshing else { return }
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.02, green: 0.04, blue: 0.07).opacity(dimming)))
        switch state {
        case .refreshing:
            break
        case .unavailable:
            drawText(context: &context, "PROVINCE UNAVAILABLE", at: CGPoint(x: size.width / 2, y: size.height / 2), font: .caption.monospaced().weight(.bold), color: CalmCityStyle.paper.color.opacity(0.72), anchor: .center)
        case .fresh, .stale:
            break
        }
    }


    /// One concise live cluster fact, hung with the title in the upper-right province sky.
    var provinceHeadline: String {
        var open = 0
        var unknown = 0
        for plot in scape.plots {
            if plot.mode == .vacant { open += 1 }
            if plot.mode == .unknown || plot.node.status == .unknown { unknown += 1 }
        }
        let availability = unknown == 0 ? "\(open)/\(scape.plots.count) GPUS OPEN" : "\(open) KNOWN OPEN · \(unknown) UNKNOWN"
        return "\(availability) · \(scape.runningJobs.count) JOBS RUNNING"
    }

    private func drawText(context: inout GraphicsContext, _ string: String, at point: CGPoint, font: Font, color: Color, anchor: UnitPoint) { context.draw(Text(string).font(font).foregroundStyle(color), at: point, anchor: anchor) }

    /// One row of a plot's label slip. Rows fade with their zoom band and
    /// give up their height as they go, so the slip closes around them.
    private struct SlipRow {
        let text: String
        let font: Font
        let alpha: Double
        var mark: Color?
    }

    /// A slip's rows, measured and stacked; the pennants plan around its frame before anything is drawn.
    fileprivate struct SlipLayout {
        var rows: [(text: GraphicsContext.ResolvedText, size: CGSize, y: CGFloat, mark: Color?, alpha: Double)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
        var lead: CGFloat = 0
        var strongest = 0.0

        /// Rows fainter than this are left off the slip entirely: a ghost
        /// row would either overlap its neighbours or spill past the paper.
        static let minimumRowAlpha = 0.25
        static let markSide: CGFloat = 5.5
        static let markGap: CGFloat = 4

        /// The slip's paper, for rows laid from `anchor`.
        func frame(at anchor: CGPoint) -> CGRect {
            CGRect(x: anchor.x - width / 2 - 6, y: anchor.y - lead - 3, width: width + 12, height: height + 7)
        }
    }

    private func layoutSlip(context: GraphicsContext, rows: [SlipRow], leadingRowSitsAbove: Bool) -> SlipLayout? {
        let visible = rows.filter { $0.alpha >= SlipLayout.minimumRowAlpha }
        guard let strongest = visible.map(\.alpha).max() else { return nil }
        var layout = SlipLayout(strongest: strongest)
        for (index, row) in visible.enumerated() {
            let text = context.resolve(Text(row.text).font(row.font).foregroundStyle(CalmCityStyle.ink.color.opacity(row.alpha)))
            let size = text.measure(in: CGSize(width: 420, height: 24))
            layout.rows.append((text, size, layout.height, row.mark, row.alpha))
            layout.width = max(layout.width, size.width + (row.mark == nil ? 0 : SlipLayout.markSide + SlipLayout.markGap))
            let advance = size.height - 1
            if index == 0, leadingRowSitsAbove { layout.lead = advance + 1 }
            layout.height += advance
        }
        return layout
    }

    /// A plot's lettering is one paper slip set in ink, like a specimen
    /// label pinned to the plate: it reads on roof, field and water at any
    /// hour without halos or drop shadows. `leadingRowSitsAbove` hangs the
    /// first row above the anchor so signage keeps its ground position.
    private func drawSlip(context: inout GraphicsContext, at anchor: CGPoint, rows: [SlipRow], leadingRowSitsAbove: Bool) {
        guard let layout = layoutSlip(context: context, rows: rows, leadingRowSitsAbove: leadingRowSitsAbove) else { return }
        drawSlip(context: &context, at: anchor, layout: layout)
    }

    private func drawSlip(context: inout GraphicsContext, at anchor: CGPoint, layout: SlipLayout) {
        let origin = CGPoint(x: anchor.x - layout.width / 2, y: anchor.y - layout.lead)
        let shape = Path(roundedRect: layout.frame(at: anchor), cornerRadius: 2.5)
        let presence = min(1, layout.strongest * 1.8)
        context.fill(shape, with: .color(CalmCityStyle.paper.color.opacity(presence)))
        context.stroke(shape, with: .color(CalmCityStyle.ink.color.opacity(0.34 * presence)), lineWidth: 0.5)
        for row in layout.rows {
            var x = origin.x
            if let mark = row.mark {
                let side = SlipLayout.markSide
                let square = CGRect(x: x, y: origin.y + row.y + (row.size.height - side) / 2, width: side, height: side)
                context.fill(Path(square), with: .color(mark.opacity(row.alpha)))
                x += side + SlipLayout.markGap
            }
            context.draw(row.text, at: CGPoint(x: x, y: origin.y + row.y), anchor: .topLeading)
        }
    }

    /// Proportional figures set tabular; the canvas shares the chrome's
    /// text face instead of a terminal monospace.
    static func labelFont(size: CGFloat = 10, weight: Font.Weight) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    func drawLabels(
        context: inout GraphicsContext,
        overlayContext: inout GraphicsContext,
        plots: [CityPlot],
        scale: CGFloat,
        date: Date,
        camera: CityCamera,
        band: ZoomBand,
        palette: AppPalette,
        visibleRect: CGRect,
        telemetry: GPUTelemetrySnapshot,
        exclusionRects: [CGRect]
    ) {
        var activityLabels: [String: String?] = [:]
        let labels = plots.enumerated().map { index, plot in
            let activity = plot.isCivic ? nil : (activityLabels[plot.node.name] ?? gpuActivityLabel(nodeName: plot.node.name, telemetry: telemetry, at: date))
            if !plot.isCivic { activityLabels[plot.node.name] = activity }
            return (index: index, activity: activity,
                    rect: labelGroupRect(for: plot, band: band, camera: camera, activity: activity))
        }
        let labelRects = labels.map(\.rect)
            .filter { rect in !exclusionRects.contains { $0.intersects(rect) } }
        var accepted = Self.nonOverlappingLabelRects(labelRects)
        // Labels whose anchor sits well outside the viewport belong to a plot
        // that is only clipped in by a corner; skip them so they never hover
        // over unrelated neighboring geometry.
        let labelCullRect = visibleRect.insetBy(dx: -110, dy: -150)
        var telemetryNodes = Set<String>()
        for label in labels {
            let plot = plots[label.index]
            guard let index = accepted.firstIndex(of: label.rect) else { continue }
            accepted.remove(at: index)
            let plateOpacity = nodeLabelOpacity(scale: scale)
            let sign = labelAnchor(for: plot)
            guard labelCullRect.contains(sign) else { continue }
            let signageOpacity = citySignageOpacity(scale: scale)
            var rows: [SlipRow] = []
            let showsPlate = plateOpacity >= SlipLayout.minimumRowAlpha
            if showsPlate {
                rows.append(SlipRow(
                    text: plotLabel(for: plot),
                    font: .system(size: 11.5, weight: .semibold, design: .serif),
                    alpha: plateOpacity
                ))
            }
            rows.append(SlipRow(text: Self.hardwareSignText(for: plot), font: Self.labelFont(weight: .medium), alpha: signageOpacity))
            let era = CityRuntimeEra.label(for: plot.node)
            if band == .street {
                for line in Self.jobPlateLines(node: plot.node) {
                    rows.append(SlipRow(text: line, font: Self.labelFont(weight: .regular), alpha: 0.78))
                }
                if let era { rows.append(SlipRow(text: era, font: Self.labelFont(weight: .medium), alpha: 0.86)) }
            }
            if showsPlate {
                let status = plateStatus(for: plot, palette: palette)
                let suffix = band != .street ? era.map { " · \($0)" } ?? "" : ""
                rows.append(SlipRow(text: status.0 + suffix, font: Self.labelFont(weight: .medium), alpha: plateOpacity, mark: status.1))
                // One measured cue per visible node, never per inferred GPU plot.
                if let activity = label.activity, plateOpacity * 0.78 >= SlipLayout.minimumRowAlpha,
                   telemetryNodes.insert(plot.node.name).inserted {
                    rows.append(SlipRow(text: activity, font: Self.labelFont(weight: .regular), alpha: plateOpacity * 0.78))
                }
            }
            drawSlip(context: &overlayContext, at: camera.apply(sign), rows: rows, leadingRowSitsAbove: showsPlate)
        }
    }

    /// Node name, hardware, optional job rows, scheduler status, and a
    /// separate measured node-GPU row share one screen-space collision box.
    /// Ground anchor for a plot's label group. The anchor rides the plot's
    /// tallest revealed pavilion so signage sits beside real mass instead of
    /// floating over the empty apron/mottle in front of the plot.
    private func labelAnchor(for plot: CityPlot) -> CGPoint {
        let pavilions = visiblePavilions(for: plot)
        if let tallest = pavilions.max(by: { $0.h < $1.h }) {
            return IsoProjection.project(
                plot.x + tallest.ox + tallest.bw / 2,
                plot.y + tallest.oy + tallest.bd + 0.8,
                1
            )
        }
        return IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d + 0.8, 1)
    }

    /// Fixed-size text requires screen-space collision bounds at every zoom.
    private func labelGroupRect(for plot: CityPlot, band: ZoomBand, camera: CityCamera, activity: String?) -> CGRect {
        let sign = camera.apply(labelAnchor(for: plot))
        let era = CityRuntimeEra.label(for: plot.node)
        let streetLines = band == .street ? Self.jobPlateLines(node: plot.node) + (era.map { [$0] } ?? []) : []
        let jobLineCount = streetLines.count
        let lines = [
            plotLabel(for: plot),
            Self.hardwareSignText(for: plot),
            (plot.mode == .unknown ? "usage unknown" : plot.node.stateLabel)
                + (band != .street ? era.map { " · \($0)" } ?? "" : ""),
            activity ?? "",
        ] + streetLines
        let width = CGFloat(lines.map(\.count).max() ?? 0) * 7 + 4
        let minY = sign.y - 14
        let maxY = sign.y + 24 + CGFloat(jobLineCount) * 10 + 12
        return CGRect(x: sign.x - width / 2, y: minY, width: width, height: maxY - minY)
    }

    /// One measured row per node. A retained older reading is still shown,
    /// carrying its age so it cannot be mistaken for current; with no usable
    /// reading the row is omitted rather than printing "unknown" everywhere.
    private func gpuActivityLabel(nodeName: String, telemetry gpuTelemetry: GPUTelemetrySnapshot, at date: Date) -> String? {
        guard let node = gpuTelemetry.nodes[nodeName],
              let value = node.utilizationPercent,
              let sampledAt = gpuTelemetry.sampledAt else {
            return nil
        }
        let coverage = node.isPartial ? " · partial" : ""
        switch gpuTelemetry.freshness(at: date) {
        case .unavailable:
            return nil
        case .stale:
            return "GPU \(Int(value.rounded()))%\(coverage) · \(GPUTelemetrySummaryView.ageText(sampledAt: sampledAt, now: date))"
        case .fresh:
            return "GPU \(Int(value.rounded()))%\(coverage)"
        }
    }




    func drawWhyBubble(
        context: inout GraphicsContext, text: String, at anchor: CGPoint, size: CGSize,
        opacity: Double = 1, pointer: Bool = false
    ) {
        let width = size.width - 22
        guard !text.isEmpty, width > 0 else { return }
        let font = Self.labelFont(size: 10.5, weight: .medium)
        let resolved = context.resolve(Text(text).font(font).foregroundStyle(CityTooltipStyle.foreground.color))
        let measured = resolved.measure(in: CGSize(width: width, height: max(14, size.height - 20)))
        let plate = CityTooltipLayout.plate(
            preferredSize: CGSize(width: measured.width + 14, height: max(22, measured.height + 8)),
            anchoredAt: anchor, canvasSize: size
        )
        var layer = context
        layer.opacity *= opacity
        let paper = CalmCityStyle.ink.color.opacity(0.94)
        layer.fill(Path(roundedRect: plate, cornerRadius: 3), with: .color(paper))
        if pointer && plate.maxY < anchor.y {
            let tailX = min(max(plate.minX + 7, anchor.x), plate.maxX - 7)
            var tail = Path()
            tail.addLines([CGPoint(x: tailX - 4, y: plate.maxY), CGPoint(x: tailX + 4, y: plate.maxY), anchor])
            tail.closeSubpath()
            layer.fill(tail, with: .color(paper))
        }
        layer.draw(resolved, in: plate.insetBy(dx: 7, dy: 4))
    }

    func drawSelectionOutline(context: inout GraphicsContext, plot: CityPlot) {
        let corners = [
            IsoProjection.project(plot.x, plot.y, 0.06),
            IsoProjection.project(plot.x + plot.w, plot.y, 0.06),
            IsoProjection.project(plot.x + plot.w, plot.y + plot.d, 0.06),
            IsoProjection.project(plot.x, plot.y + plot.d, 0.06),
        ]
        let outline = corners + [corners[0]]
        // Selection is a surveyor's mark: an ochre rule over an ink bed.
        stroke(context: &context, outline, color: CalmCityStyle.ink.color.opacity(0.9), width: 3.2)
        stroke(context: &context, outline, color: CalmCityStyle.marigold.color, width: 1.6)
    }

    /// One routed node on screen: the ground it stands on and its tallest roof.
    struct RouteStop {
        fileprivate let stop: CityRoute.Stop
        fileprivate let hasGap: Bool
        fileprivate let ground: [CGPoint]
        fileprivate let roof: CGPoint
    }

    /// Every node of a shortlisted GPU profile, leading rank first.
    func routeStops(for route: CityRoute, camera: CityCamera) -> [RouteStop] {
        var order: [String] = []
        var nodes: [String: (stop: CityRoute.Stop, plots: [CityPlot])] = [:]
        for plot in scape.plots where !plot.isCivic {
            guard let stop = route.stop(profile: plot.gres?.profile ?? plot.node.profile) else { continue }
            if nodes[plot.node.name] == nil { order.append(plot.node.name) }
            nodes[plot.node.name, default: (stop, [])].plots.append(plot)
        }
        return order.compactMap { name -> RouteStop? in
            guard let node = nodes[name], let first = node.plots.first else { return nil }
            let margin: CGFloat = 0.3
            let minX = (node.plots.map(\.x).min() ?? first.x) - margin
            let minY = (node.plots.map(\.y).min() ?? first.y) - margin
            let maxX = (node.plots.map { $0.x + $0.w }.max() ?? first.x + first.w) + margin
            let maxY = (node.plots.map { $0.y + $0.d }.max() ?? first.y + first.d) + margin
            let ground = [(minX, minY), (maxX, minY), (maxX, maxY), (minX, maxY)]
                .map { camera.apply(IsoProjection.project($0.0, $0.1, 0.06)) }
            var roof = IsoProjection.project((minX + maxX) / 2, (minY + maxY) / 2, 0)
            var height: CGFloat = -1
            for plot in node.plots {
                for building in visiblePavilions(for: plot) where building.h > height {
                    height = building.h
                    roof = IsoProjection.project(
                        plot.x + building.ox + building.bw / 2, plot.y + building.oy + building.bd / 2, building.h
                    )
                }
            }
            return RouteStop(stop: node.stop, hasGap: route.gapNodes.contains(name), ground: ground, roof: camera.apply(roof))
        }
        .sorted { $0.stop.rank > $1.stop.rank }
    }

    /// The router's shortlist staked out on the ground: a surveyor's dashed
    /// boundary round each ranked node, heaviest for the pick. Screen-space,
    /// so the line keeps its weight at every zoom.
    func drawRouteStakes(context: inout GraphicsContext, stops: [RouteStop]) {
        for stop in stops {
            var boundary = Path()
            boundary.addLines(stop.ground)
            boundary.closeSubpath()
            let isPick = stop.stop.rank == 1
            let ink = CalmCityStyle.ink.color
            if isPick || stop.stop.isRacer {
                context.stroke(boundary, with: .color(ink.opacity(isPick ? 0.85 : 0.6)), lineWidth: isPick ? 3 : 2.2)
                context.stroke(
                    boundary, with: .color(CalmCityStyle.marigold.color),
                    style: StrokeStyle(lineWidth: isPick ? 1.5 : 1, dash: isPick ? [6, 3] : [2, 3])
                )
            } else {
                context.stroke(
                    boundary, with: .color(CalmCityStyle.paper.color.opacity(0.75)),
                    style: StrokeStyle(lineWidth: 1, dash: [2, 3])
                )
            }
            guard isPick else { continue }
            for corner in stop.ground {
                let stake = Path(ellipseIn: CGRect(x: corner.x - 2.4, y: corner.y - 2.4, width: 4.8, height: 4.8))
                context.fill(stake, with: .color(CalmCityStyle.marigold.color))
                context.stroke(stake, with: .color(ink.opacity(0.9)), lineWidth: 0.9)
            }
        }
    }

    /// A route pennant planned before it is drawn, so labels and other pennants can keep clear of it.
    struct RoutePennant {
        fileprivate let stop: RouteStop
        fileprivate let slip: SlipLayout
        /// The top of the staff, where the slip is planted.
        fileprivate var foot: CGPoint

        fileprivate var anchor: CGPoint { CGPoint(x: foot.x, y: foot.y - slip.height - 3) }
        fileprivate var frame: CGRect { slip.frame(at: anchor) }
        /// The slip and the staff beneath it.
        var reach: CGRect {
            CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(frame.height, stop.roof.y - frame.minY))
                .insetBy(dx: -3, dy: -3)
        }
    }

    /// One pennant per shortlisted tier, on a roof of its gap node if it has
    /// one, in the labels' own paper and ink. The pick is planted first, where
    /// it belongs; a pennant that would cover another flies from a taller staff.
    func routePennants(context: GraphicsContext, stops: [RouteStop]) -> [RoutePennant] {
        var planted: [Int: RouteStop] = [:]
        for stop in stops {
            guard let rival = planted[stop.stop.rank] else {
                planted[stop.stop.rank] = stop
                continue
            }
            if stop.hasGap, !rival.hasGap { planted[stop.stop.rank] = stop }
        }
        var pennants: [RoutePennant] = []
        for stop in planted.values.sorted(by: { $0.stop.rank < $1.stop.rank }) {
            let isPick = stop.stop.rank == 1
            var rows = [SlipRow(
                text: "#\(stop.stop.rank) \(stop.stop.name)", font: Self.labelFont(size: isPick ? 11 : 10, weight: .bold),
                alpha: isPick || stop.stop.isRacer ? 1 : 0.72, mark: isPick ? CalmCityStyle.marigold.color : nil
            )]
            if stop.hasGap {
                rows.append(SlipRow(
                    text: "idle gap", font: Self.labelFont(size: 9, weight: .medium), alpha: 0.86,
                    mark: CalmCityStyle.spruce.color
                ))
            }
            guard let slip = layoutSlip(context: context, rows: rows, leadingRowSitsAbove: false) else { continue }
            var pennant = RoutePennant(stop: stop, slip: slip, foot: CGPoint(x: stop.roof.x, y: stop.roof.y - 11))
            // Each lift clears one planted slip, so the climb ends within the shortlist.
            for _ in pennants {
                guard let blocker = pennants.first(where: { $0.frame.insetBy(dx: -3, dy: -3).intersects(pennant.frame) })
                else { break }
                pennant.foot.y = blocker.frame.minY - 5
            }
            pennants.append(pennant)
        }
        return pennants
    }

    /// Lower ranks first, so the pick's pennant lies on top.
    func drawRoutePennants(context: inout GraphicsContext, pennants: [RoutePennant]) {
        for pennant in pennants.reversed() {
            var staff = Path()
            staff.move(to: pennant.stop.roof)
            staff.addLine(to: pennant.foot)
            context.stroke(staff, with: .color(CalmCityStyle.ink.color.opacity(0.9)), lineWidth: 1)
            drawSlip(context: &context, at: pennant.anchor, layout: pennant.slip)
        }
    }

    func drawEmoteBubble(
        key: String,
        context: inout GraphicsContext,
        at point: CGPoint,
        aboveWorldHeight: CGFloat = 1.85,
        date: Date,
        sample: CityPalette.Sample,
        opacity: Double = 1.0,
        scaleMultiplier: CGFloat = 1.0,
        phaseSeed: Double = 0.0
    ) {
        guard opacity > 0.01 else { return }
        let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let bob = reduceMotion ? 0 : CGFloat(sin(t * 4.2 + phaseSeed)) * 0.75
        let anchor = CGPoint(x: point.x, y: point.y - aboveWorldHeight * IsoProjection.fz - 1.2 + bob)
        guard let glyph = CityFantasyFX.Glyph(emoteKey: key) else { return }
        if renderStyle == .sprites, glyph.hasPaintedSprite, spriteAtlas.drawStaticSprite(
            key: key, context: &context, at: anchor, sample: sample, litFraction: 0,
            opacity: opacity, scaleMultiplier: scaleMultiplier
        ) { return }
        CityFantasyFX.drawGlyphEmote(glyph, context: &context, at: anchor, opacity: opacity, scale: scaleMultiplier)
    }

    /// Typography ramp: the diorama stays wordless at province, node plates
    /// bloom through the city band, and street zoom hands off to hardware
    /// signage and job lines as the plates retire.
    private func nodeLabelOpacity(scale: CGFloat) -> Double {
        let fadeIn = max(0, min(1, Double((scale - 0.8) / 0.7)))
        let fadeOut = max(0, min(1, Double((3.5 - scale) / 2)))
        return min(fadeIn, fadeOut)
    }

    private func citySignageOpacity(scale: CGFloat) -> Double {
        max(0, min(1, Double((scale - 2.2) / 1.2)))
    }

    private func plateStatus(for plot: CityPlot, palette: AppPalette) -> (String, Color) {
        switch CalmCityStyle.buildingState(for: plot) {
        case .free: ("available", palette.status(.idle))
        case .allocated: ("allocated", palette.status(plot.mode == .lit ? .busy : .partial))
        case .drained: (plot.node.stateLabel.lowercased(), palette.status(.drain))
        case .unknown: (plot.mode == .unknown ? "usage unknown" : "unverified", palette.status(.unknown))
        }
    }

    private func plotLabel(for plot: CityPlot) -> String {
        guard !plot.isCivic, plot.gpuCount > 1 else { return plot.node.name }
        return "\(plot.node.name) · GPU \(plot.gpuIndex)/\(plot.gpuCount)"
    }
}
