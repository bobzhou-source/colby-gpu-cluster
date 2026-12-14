import AppKit
import CoreText
import SwiftUI

// Both the retained plate and Canvas captures paint directly into Quartz.
extension CGContext {
    struct Pigment {
        let value: CGColor
        static func color(_ color: Color) -> Self {
            let c = color.resolve(in: EnvironmentValues())
            return Self(value: CGColor(srgbRed: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue), alpha: CGFloat(c.opacity)))
        }
    }
    func clip(to shape: Path) { addPath(shape.cgPath); clip() }
    func fill(_ shape: Path, with pigment: Pigment) {
        setFillColor(pigment.value)
        addPath(shape.cgPath)
        fillPath()
    }
    func stroke(_ shape: Path, with pigment: Pigment, lineWidth: CGFloat) {
        stroke(shape, with: pigment, style: StrokeStyle(lineWidth: lineWidth))
    }
    func stroke(_ shape: Path, with pigment: Pigment, style: StrokeStyle) {
        setStrokeColor(pigment.value)
        setLineWidth(style.lineWidth)
        setLineCap(style.lineCap)
        setLineJoin(style.lineJoin)
        setMiterLimit(style.miterLimit)
        setLineDash(phase: style.dashPhase, lengths: style.dash)
        addPath(shape.cgPath)
        strokePath()
    }
}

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
                plotTooltipText(for: $0, band: band, reading: frame.directives.telemetry[id],
                                site: frame.directives.sites[id], pose: frame.sitePoses[id], ruin: frame.directives.ruinTiers[id])
            }
        case let .telemetryProp(prop, id): guard let plot = scape.plots.first(where: { $0.id == id }) else { return nil }
            return telemetryPropText(prop, plot: plot, frame: frame)
        case let .telemetryLink(jobID):
            guard frame.directives.telemetry.links.contains(where: { $0.jobID == jobID }) else { return nil }
            return "Packet traffic · Distributed job \(jobID)"
        case let .agent(id): guard let agent = frame.agents.first(where: { $0.id == id }) else { return nil }
            if agent.activity == .telemetry, let id = agent.plotID,
               let plot = scape.plots.first(where: { $0.id == id }) {
                let host = plotName(plot)
                switch agent.archetype {
                case .worker: return "Stalled worker · \(host) · Sustained low GPU utilization"
                case .courier: let jobs = targetedJobs(.dependency, at: plot.id, frame: frame)
                    return "Dependency courier · \(host)" + jobs
                default: break
                }
            }
            guard let jobID = agent.pendingJobID, let cue = frame.directives.telemetry.queue[jobID] else { return agent.reasonText }
            return agent.reasonText + queueTargetText(cue, scape: scape)
        case let .commuteCar(id):
            guard let plotID = frame.vehicles.assets[id]?.plotID,
                  let car = frame.vehicles.commuteByPlotID[plotID]?.first(where: { $0.id == id }) else { return nil }
            if case .service(packing: true) = car.kind, let seconds = frame.directives.telemetry[plotID]?.freeingSoonSeconds {
                return (car.parked ? "Dispatch pickup · " : "") + car.reasonText + " · " + releaseText(seconds)
            }
            return car.reasonText
        case let .queuedCar(id): guard let car = frame.vehicles.queue.first(where: { $0.id == id }) else { return nil }
            guard let jobID = car.pendingJobID, let cue = frame.directives.telemetry.queue[jobID] else { return car.reasonText }
            return car.reasonText + queueTargetText(cue, scape: scape)
        case .campground: return frame.campground.reasonText
        case .kaiju: return frame.kaijuReasonText
        case .titan: return frame.titanReasonText
        case .ufo: return frame.ufoReasonText
        case .ferry: return frame.vehicles.ferry.reasonText
        case .ferryPier, .ferryTicketBooth: let place = target == .ferryPier ? "Ferry pier" : "Ferry ticket booth"
            let status = switch frame.vehicles.ferry.portCall {
            case .docked: "Ferry boarding at the pier"
            case .crossing: "Ferry crossing the river"
            case .diverted: "Ferry diverted from the pier"
            }
            return "\(place) · \(status)"
        case .abyssMonolith: return frame.fantasy.cthulhu.map { "Abyss monolith · " + $0.reasonText }
        case .balloon: if frame.balloon.burnerProgress != nil { return "Balloon · firing the burner" }
            if frame.mood.tier == .storm { return "Balloon · buffeted by storm winds" }
            if frame.balloon.celebration > 0.5 { return "Balloon · flying the festival pennants" }
            return "Balloon · drifting with the wind"
        case .duck: return "Duck · drifting downriver"
        case .worksGate: guard let first = frame.cpuPending.first else { return "Works Gate · no CPU jobs queued" }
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
        case .tree: return nil
        }
    }

    private static func plotName(_ plot: CityPlot) -> String {
        plot.gpuCount > 1 ? "\(plot.node.name) · GPU plot \(plot.gpuIndex)/\(plot.gpuCount)" : plot.node.name
    }

    private static func releaseText(_ seconds: Int) -> String { "Opening soon (~\(DurationText.compact(seconds)))" }

    private static func targetedJobs(_ kind: CityTelemetryDirectives.QueueCue.Kind, at id: String, frame: CityFrameState) -> String {
        let cues = frame.directives.telemetry.queue
        var first: String?
        var count = 0
        for (jobID, cue) in cues where cue.kind == kind && cue.targetPlotIDs.contains(id) {
            count += 1
            if first.map({ jobID < $0 }) ?? true { first = jobID }
        }
        guard let first, let cue = cues[first] else { return "" }
        let more = count > 1 ? " (+\(count - 1) more)" : ""
        let start = cue.startEstimate.map { " · Expected start \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        return " · Job \(first)\(more) · \(cue.reason)\(start)"
    }

    private static func telemetryPropText(_ prop: CityTelemetryProp, plot: CityPlot, frame: CityFrameState) -> String? {
        let reading = frame.directives.telemetry[plot.id]
        let host = plotName(plot)
        switch prop {
        case .dispatchCrates, .releaseBeacon: guard let seconds = reading?.freeingSoonSeconds else { return nil }
            let title = prop == .dispatchCrates ? "Dispatch crates" : "Release beacon"
            return "\(title) · \(host) · \(releaseText(seconds))"
        case .reservationStanchions: return "Reservation stanchions · \(host)" + targetedJobs(.reservation, at: plot.id, frame: frame)
        case .vramTank: guard let reading, let fraction = reading.vramFraction else { return nil }
            let signal = reading.isHostReading ? " · Host telemetry" : ""
            let risk = reading.vramBand == .critical ? " · OOM risk" : ""
            return "VRAM tank · \(host) · \(RouterText.percent(fraction)) VRAM\(signal)\(risk)"
        case .ownPennant: guard reading?.isOwn == true else { return nil }
            return "Own job pennant · \(host)" + leaseText(reading)
        }
    }

    private static func queueTargetText(_ cue: CityTelemetryDirectives.QueueCue, scape: CityScape) -> String {
        let arrival = cue.startEstimate.map { " · Expected start \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        guard !cue.targetPlotIDs.isEmpty else { return arrival }
        var seen = Set<String>()
        let names = cue.targetPlotIDs.compactMap { id -> String? in
            guard let name = scape.plots.first(where: { $0.id == id })?.node.name,
                  seen.insert(name).inserted else { return nil }
            return name
        }
        return (names.isEmpty ? "" : " · \(names.joined(separator: ", "))") + arrival
    }

    private static func plotTooltipText(for plot: CityPlot, band: ZoomBand, reading: CityTelemetryDirectives.Plot?,
                                        site: SiteLifecycle?, pose: SitePose?, ruin: RuinTier?) -> String {
        var lifecycle = ""
        if let site {
            if site.uncertain { lifecycle += " · Last known, status uncertain" }
            if site.abandonment != .maintained { lifecycle += " · \(String(describing: site.abandonment).capitalized)" }
            if site.verifiedIdle >= 1 { lifecycle += " · \(DurationText.compact(Int(site.verifiedIdle))) verified idle" }
        }
        if plot.isCivic {
            let allocated = plot.node.cpu?.allocated.map(String.init) ?? "?"
            let total = plot.node.cpu?.total.map(String.init) ?? "?"
            let state = plot.mode == .unknown ? "usage unknown" : plot.node.stateLabel
            let era = CityRuntimeEra.label(for: plot.node).map { " · \($0)" } ?? ""
            var text = "\(plot.node.name) · \(allocated)/\(total) cores · \(state)"
            if let pose {
                text += pose.powered ? " · Floating CPU site"
                    : ruin == .collapsed ? " · Crashed CPU site" : " · CPU site resting on bedrock"
            }
            text += era
            if band == .street { for job in CityRenderer.jobPlateLines(node: plot.node) { text += " · \(job)" } }
            return text + lifecycle + leaseText(reading)
        }
        var text = plotName(plot)
        if band == .street {
            let resource = plot.gres
            text += " · " + CityRenderer.hardwareSignText(gpuIndex: 1, gpuCount: 1,
                gpuType: resource?.gpuType ?? plot.node.gpuType, vramGB: resource?.vramGB ?? plot.node.vramGB)
        }
        if let job = plot.node.jobs.first(where: { $0.state == "RUNNING" }) {
            if band == .street { text += " · Job \(job.id)" }
            text += " · \(plot.bindingConfidence.label)"
            if band == .province { text += " · \(plot.node.jobs.count { $0.state == "RUNNING" }) running" }
            text += " · \(job.name) · \(job.user)"
            if let era = CityRuntimeEra.label(for: plot.node) { text += " · \(era)" }
            if let remaining = job.remainingSeconds { text += " · \(DurationText.compact(remaining)) left" }
        } else {
            switch plot.mode {
            case .vacant:
                text += site?.occupancy == .reserved || reading?.leases.isEmpty == false ? " · Reserved capacity" : " · Vacant"
                if plot.node.allocatedGPUCount > 0 { text += " · Estimated placement" }
            case .lit, .half:
                if let job = plot.node.jobs.first {
                    text += " · \(plot.bindingConfidence.label) · \(job.name) · \(job.state)"
                } else { text += " · Allocated · Host only, job unreported" }
            case .closed: text += " · \(plot.node.stateLabel)"
            case .unknown: text += " · Usage unknown"
            }
        }
        if let reading {
            if reading.isHostReading {
                text += " · Host telemetry"
            } else if reading.utilizationPercent != nil || reading.temperatureCelsius != nil ||
                        reading.vramFraction != nil || reading.powerWattsPerDevice != nil {
                text += " · Device #\(plot.gpuIndex - 1)"
            }
            func metric(_ value: Double?, _ unit: String) {
                if let value, value.isFinite { text += " · \(value.formatted(.number.precision(.fractionLength(0))))\(unit)" }
            }
            metric(reading.utilizationPercent, "% util")
            metric(reading.temperatureCelsius, "°C")
            if let vram = reading.vramFraction {
                text += " · \(RouterText.percent(vram)) VRAM\(reading.vramBand == .critical ? " (OOM risk)" : "")"
            }
            metric(reading.powerWattsPerDevice, " W/GPU")
            if reading.isStalled { text += " · Sustained low utilization" }
            if reading.isStale { text += " · GPU telemetry stale" }
            if let seconds = reading.freeingSoonSeconds {
                text += " · " + releaseText(seconds)
            } else if let seconds = reading.tierSoonestFreeSeconds, seconds >= 0, seconds < 1_800 {
                let tier = GPUTier(rawValue: plot.gres?.profile ?? plot.node.profile)?.shortLabel ?? plot.node.gpuType
                text += " · Next \(tier) wall limit ~\(DurationText.compact(seconds))"
            }
            if let seconds = reading.routerReleaseSeconds, let rounded = Int(exactly: seconds.rounded(.up)), rounded >= 0 {
                text += " · Router tier release ~\(DurationText.compact(rounded))"
            }
            if let quota = reading.routerQuotaReason { text += " · Router: \(quota)" }
        }
        return text + lifecycle + leaseText(reading)
    }

    private static func leaseText(_ reading: CityTelemetryDirectives.Plot?) -> String {
        guard let reading else { return "" }
        var text = reading.isOwn ? " · Own" : ""
        for lease in reading.leases {
            let label = "Lease: \(lease.jobLabel ?? lease.id)" + (lease.state.map { " (\($0))" } ?? "")
            let purpose = lease.purpose.flatMap { $0 == lease.jobLabel ? nil : "Purpose: \($0)" }
            let owner = lease.owner.map { "Owner: \($0)" }
            for part in [label, purpose, owner].compactMap({ $0 }) { text += " · \(part)" }
        }
        return text
    }
}

extension CityRenderer {
    static func reserveLabel(_ frame: CGRect, inside screen: CGRect, reserved: inout [CGRect]) -> Bool {
        guard screen.contains(frame), !reserved.contains(where: { $0.intersects(frame) }) else { return false }
        reserved.append(frame.insetBy(dx: -6, dy: -3))
        return true
    }

    nonisolated static func jobPlateLines(node: ClusterNode) -> [String] {
        let runningJobs = node.jobs.filter { $0.state == "RUNNING" }
        var lines = runningJobs.prefix(2).map { job in
            let elapsed = job.elapsedSeconds.map(DurationText.compact) ?? "0m"
            let remaining = job.remainingSeconds.map { "\(DurationText.compact($0)) left" } ?? "no wall"
            return "\(job.id) \(job.user) · \(elapsed) · \(remaining)"
        }
        if runningJobs.count > lines.count { lines.append("+\(runningJobs.count - lines.count) more") }
        return lines
    }

    /// The single hardware/VRAM fact for a plot, stated once — with the GPU
    /// ordinal only when the node actually has more than one unit.
    nonisolated static func hardwareSignText(gpuIndex: Int, gpuCount: Int, gpuType: String, vramGB: Double) -> String {
        let hardware = vramGB > 0 ? "\(gpuType) · POP \(Int(vramGB)) GB" : "\(gpuType) · POP unknown"
        return gpuCount > 1 ? "GPU \(gpuIndex)/\(gpuCount) · \(hardware)" : hardware
    }

    func drawFreshnessOverlay(context: inout GraphicsContext, size: CGSize, state: SnapshotRefreshState, date: Date) {
        let dimming = sceneDimming(for: state)
        guard dimming > 0 else { return }
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.02, green: 0.04, blue: 0.07).opacity(dimming)))
        if state == .unavailable {
            context.draw(Text("PROVINCE UNAVAILABLE").font(.caption.monospaced().weight(.bold))
                .foregroundStyle(CalmCityStyle.paper.color.opacity(0.72)), at: CGPoint(x: size.width / 2, y: size.height / 2))
        }
    }

    /// One row of a route pennant.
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
        static let markSide: CGFloat = 5.5
        static let markGap: CGFloat = 4

        /// The slip's paper, for rows laid from `anchor`.
        func frame(at anchor: CGPoint) -> CGRect {
            CGRect(x: anchor.x - width / 2 - 6, y: anchor.y - 3, width: width + 12, height: height + 7)
        }
    }

    private func layoutSlip(context: GraphicsContext, rows: [SlipRow]) -> SlipLayout {
        var layout = SlipLayout()
        for row in rows {
            let text = context.resolve(Text(row.text).font(row.font).foregroundStyle(CalmCityStyle.ink.color.opacity(row.alpha)))
            let size = text.measure(in: CGSize(width: 420, height: 24))
            layout.rows.append((text, size, layout.height, row.mark, row.alpha))
            layout.width = max(layout.width, size.width + (row.mark == nil ? 0 : SlipLayout.markSide + SlipLayout.markGap))
            layout.height += size.height - 1
        }
        return layout
    }

    private func drawSlip(context: inout GraphicsContext, at anchor: CGPoint, layout: SlipLayout) {
        let origin = CGPoint(x: anchor.x - layout.width / 2, y: anchor.y)
        let shape = Path(roundedRect: layout.frame(at: anchor), cornerRadius: 2.5)
        context.fill(shape, with: .color(CalmCityStyle.paper.color))
        context.stroke(shape, with: .color(CalmCityStyle.ink.color.opacity(0.34)), lineWidth: 0.5)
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
    static func labelFont(size: CGFloat = 10, weight: Font.Weight) -> Font { .system(size: size, weight: weight).monospacedDigit() }

    /// Persistent labels identify a site. The hit-tested tooltip owns volatile
    /// facts (timers, users, thermal readings), so none churn the badge cache.
    private struct BadgeKey: Hashable {
        let host: String
        let ordinal, count: Int
        let mark: Color
        let scale: CGFloat
    }

    private struct Badge {
        let image: Image
        let size: CGSize
    }

    private static var badges = CityVoxelCache.CostCache<BadgeKey, Badge>(byteLimit: 4 << 20, countLimit: 512)

    private static func badge(_ key: BadgeKey) -> Badge? {
        if let cached = badges.value(for: key) { return cached }
        let title = key.count > 1 ? "\(key.host) · \(key.ordinal)/\(key.count)" : key.host
        let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let ink = NSColor(CalmCityStyle.ink.color)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: [
            .font: font, .foregroundColor: ink,
        ]))
        let width = ceil(CTLineGetTypographicBounds(line, nil, nil, nil)) + 20
        let size = CGSize(width: width, height: 17)
        let pixels = Int(width * key.scale)
        let height = Int(size.height * key.scale)
        guard pixels <= 2048, let canvas = CGContext(data: nil, width: pixels, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        canvas.scaleBy(x: key.scale, y: key.scale)
        canvas.setFillColor(NSColor(CalmCityStyle.paper.color).withAlphaComponent(0.94).cgColor)
        canvas.setStrokeColor(ink.withAlphaComponent(0.3).cgColor)
        canvas.setLineWidth(0.5)
        canvas.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5),
                              cornerWidth: 3, cornerHeight: 3, transform: nil))
        canvas.drawPath(using: .fillStroke)
        canvas.setFillColor(NSColor(key.mark).cgColor)
        canvas.fill(CGRect(x: 5, y: 6, width: 5, height: 5))
        canvas.textPosition = CGPoint(x: 14, y: 5)
        CTLineDraw(line, canvas)
        guard let bitmap = canvas.makeImage() else { return nil }
        let badge = Badge(image: Image(decorative: bitmap, scale: key.scale), size: size)
        badges.insert(badge, for: key, cost: bitmap.bytesPerRow * bitmap.height)
        return badge
    }

    func drawLabels(overlayContext: inout GraphicsContext, plots: [CityPlot], scale: CGFloat,
        camera: CityCamera, band: ZoomBand, palette: AppPalette, visibleRect: CGRect, exclusionRects: [CGRect]) {
        guard band != .province, scale > 0.8 else { return }
        let screen = CGRect(origin: .zero, size: CGSize(width: visibleRect.width * scale,
                                                       height: visibleRect.height * scale)).insetBy(dx: 5, dy: 5)
        let rasterScale = max(1, overlayContext.environment.displayScale.rounded(.up))
        var reserved = exclusionRects
        reserved.reserveCapacity(reserved.count + plots.count)
        var layer = overlayContext
        layer.opacity *= min(1, Double((scale - 0.8) / 0.7))
        for plot in plots {
            // Hang the badge just beyond the front edge, not over the roof.
            let z = plot.isCivic ? sitePose(for: plot).deckZ : CityScale.plotSlabHeight
            let foot = camera.apply(IsoProjection.project(plot.x + plot.w, plot.y + plot.d, z))
            guard screen.contains(foot) else { continue }
            let key = BadgeKey(host: plot.node.name, ordinal: plot.gpuIndex, count: plot.gpuCount,
                               mark: statusMark(for: plot, palette: palette), scale: rasterScale)
            guard let badge = Self.badge(key) else { continue }
            let origin = CGPoint(x: (foot.x - badge.size.width * 0.5).rounded(), y: (foot.y + 2).rounded())
            let frame = CGRect(origin: origin, size: badge.size)
            guard Self.reserveLabel(frame, inside: screen, reserved: &reserved) else { continue }
            layer.draw(badge.image, in: frame)
        }
    }

    /// An explicit locator for temporarily hidden street equipment. Only
    /// the drawn sign is clickable; its tether and the facade behind it are not.
    func drawTelemetryLocators(context: inout GraphicsContext, sink: CitySceneHitSink,
                               size: CGSize, avoiding hud: [CGRect]) -> [CGRect] {
        let viewport = CGRect(origin: .zero, size: size)
        let usable = viewport.insetBy(dx: 4, dy: 4)
        let grid = CityPixelGrid.screen
        let ink = Color(red: 0.12, green: 0.18, blue: 0.17)
        let paper = Color(red: 0.99, green: 0.95, blue: 0.82)
        var placed: [CGRect] = []
        sink.forEachHiddenLocator(revision: scape.observationID, viewport: viewport) { entity, style, foot in
            let bodyTop = entity.visualBounds.minY
            let width: CGFloat = 18, height: CGFloat = 14
            let side = entity.visualBounds.width / 2 + 14
            let positions = [CGPoint(x: foot.x, y: bodyTop - 20),
                             CGPoint(x: foot.x - side, y: bodyTop - 16),
                             CGPoint(x: foot.x + side, y: bodyTop - 16),
                             CGPoint(x: foot.x, y: entity.visualBounds.maxY + 16)]
            guard let plate = positions.lazy.map({ grid.rect($0.x - width / 2, $0.y - height / 2, width, height) })
                .first(where: { rect in
                    usable.contains(rect) && !hud.contains(where: { $0.intersects(rect) })
                        && !placed.contains(where: { $0.intersects(rect.insetBy(dx: -2, dy: -2)) })
                }) else { return }

            var tether = Path()
            grid.addLine(&tether, from: CGPoint(x: plate.midX, y: plate.midY), to: foot, dash: 2, gap: 2)
            grid.addCell(&tether, at: foot, cells: 3)
            context.fill(tether, with: .color(paper.opacity(0.88)))
            context.fill(Path(plate), with: .color(ink))
            context.fill(Path(plate.insetBy(dx: 1, dy: 1)), with: .color(paper))
            var glyph = Path()
            func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
                glyph.addRect(grid.rect(plate.minX + x, plate.minY + y, w, h))
            }
            let pigment: Color
            switch style {
            case .reservation: bar(4, 4, 2, 6); bar(12, 4, 2, 6); bar(6, 6, 6, 2)
                pigment = Color(red: 0.60, green: 0.27, blue: 0.09)
            case .pickup: bar(3, 6, 12, 3); bar(10, 4, 4, 2); bar(5, 9, 2, 2); bar(11, 9, 2, 2)
                pigment = Color(red: 0.17, green: 0.40, blue: 0.34)
            }
            context.fill(glyph, with: .color(pigment))
            placed.append(plate)
            sink.recordLocator(for: entity, in: plate)
        }
        return placed
    }

    func drawWhyBubble(context: inout GraphicsContext, text: String, at anchor: CGPoint, size: CGSize, avoiding hud: [CGRect],
        opacity: Double = 1, pointer: Bool = false) {
        guard !text.isEmpty else { return }
        let font = Self.labelFont(size: 10.5, weight: .medium)
        let resolved = context.resolve(Text(text).font(font).foregroundStyle(CityTooltipStyle.foreground.color))
        guard let plate = CityTooltipLayout.plate(anchoredAt: anchor, canvasSize: size, avoiding: hud, measure: { width in
            let measured = resolved.measure(in: CGSize(width: width - 14, height: .infinity))
            return CGSize(width: min(width, ceil(measured.width) + 14), height: max(22, ceil(measured.height) + 8))
        }) else { return }
        var layer = context
        layer.opacity *= opacity
        let paper = CalmCityStyle.ink.color.opacity(0.94)
        layer.fill(Path(roundedRect: plate, cornerRadius: 3), with: .color(paper))
        if pointer, plate.maxY < anchor.y, anchor.y - plate.maxY <= 20 {
            let tailX = min(max(plate.minX + 7, anchor.x), plate.maxX - 7)
            let tailBounds = CGRect(x: min(tailX - 4, anchor.x), y: plate.maxY,
                                    width: max(tailX + 4, anchor.x) - min(tailX - 4, anchor.x), height: anchor.y - plate.maxY)
            if abs(tailX - anchor.x) <= 20, !hud.contains(where: { $0.intersects(tailBounds) }) {
                var tail = Path()
                tail.addLines([CGPoint(x: tailX - 4, y: plate.maxY), CGPoint(x: tailX + 4, y: plate.maxY), anchor])
                tail.closeSubpath()
                layer.fill(tail, with: .color(paper))
            }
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
        var outline = Path()
        outline.addLines(corners)
        outline.closeSubpath()
        context.stroke(outline, with: .color(CalmCityStyle.ink.color.opacity(0.9)), lineWidth: 3.2)
        context.stroke(outline, with: .color(CalmCityStyle.marigold.color), lineWidth: 1.6)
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
                        plot.x + building.ox + building.bw / 2, plot.y + building.oy + building.bd / 2, building.h)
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
            let pick = stop.stop.rank == 1, grid = CityPixelGrid.screen
            let marked = pick || stop.stop.isRacer
            var ink = Path(), dashes = Path()
            if marked {
                grid.addPolyline(&ink, stop.ground, closed: true, cells: 3)
                context.fill(ink, with: .color(CalmCityStyle.ink.color.opacity(pick ? 0.85 : 0.6)))
            }
            grid.addPolyline(&dashes, stop.ground, closed: true, dash: pick ? 6 : 2, gap: 3)
            context.fill(dashes, with: .color(marked ? CalmCityStyle.marigold.color : CalmCityStyle.paper.color.opacity(0.75)))
            guard pick else { continue }
            var stakes = Path(), heads = Path()
            for corner in stop.ground {
                grid.addCell(&stakes, at: corner, cells: 5)
                grid.addCell(&heads, at: corner, cells: 3)
            }
            context.fill(stakes, with: .color(CalmCityStyle.ink.color))
            context.fill(heads, with: .color(CalmCityStyle.marigold.color))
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
                rows.append(SlipRow(text: "idle gap", font: Self.labelFont(size: 9, weight: .medium), alpha: 0.86,
                    mark: CalmCityStyle.spruce.color
                ))
            }
            let slip = layoutSlip(context: context, rows: rows)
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

    func drawEmoteBubble(key: String, context: inout GraphicsContext, at point: CGPoint, aboveWorldHeight: CGFloat = 1.85, date: Date,
        sample: CityPalette.Sample, opacity: Double = 1.0, scaleMultiplier: CGFloat = 1.0, phaseSeed: Double = 0.0) {
        guard opacity > 0.01 else { return }
        let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let bob = reduceMotion ? 0 : CGFloat(sin(t * 4.2 + phaseSeed)) * 0.75
        let anchor = CGPoint(x: point.x, y: point.y - aboveWorldHeight * IsoProjection.fz - 1.2 + bob)
        guard let glyph = CityFantasyFX.Glyph(emoteKey: key) else { return }
        CityFantasyFX.drawGlyphEmote(glyph, context: &context, at: anchor, opacity: opacity, scale: scaleMultiplier)
    }

    private func statusMark(for plot: CityPlot, palette: AppPalette) -> Color {
        switch CalmCityStyle.buildingState(for: plot) {
        case .free: palette.status(.idle)
        case .allocated: palette.status(plot.mode == .lit ? .busy : .partial)
        case .drained: palette.status(.drain)
        case .unknown: palette.status(.unknown)
        }
    }
}
