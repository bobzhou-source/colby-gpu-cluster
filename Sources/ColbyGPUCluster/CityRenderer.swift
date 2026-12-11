import AppKit
import SwiftUI

@MainActor
struct CityRenderer {
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let reduceMotion: Bool
    /// Measured node-level readings, independent of scheduler allocation.
    var gpuTelemetry: GPUTelemetrySnapshot = .empty
    /// Local user identity for distinguishing own-job citizen sprites.
    var identity: ClusterIdentity = ClusterIdentity()
    /// Thread-safe sprite atlas; absent keys seamlessly fall back to procedural rendering.
    var spriteAtlas: CitySpriteAtlas = .shared {
        didSet { rebuildOcclusionField() }
    }
    /// Settled per-plot density stages (0...10); missing plots are baseline.
    var densityStages: [String: Int] = [:] {
        didSet { rebuildOcclusionField() }
    }
    private var _occlusionField: CityOcclusionField
    private var _occlusionFieldHasTitanSprite: Bool

    var occlusionField: CityOcclusionField {
        let hideHoist = hidesIncompleteHoistOccluders
        if hasTitanSprite == _occlusionFieldHasTitanSprite {
            return _occlusionField
        }
        return CityOcclusionField(
            occluders: effectiveStaticOccluders(),
            densityStages: densityStages,
            hideIncompleteHoistOccluders: hideHoist
        )
    }

    init(
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        reduceMotion: Bool,
        densityStages: [String: Int] = [:],
        spriteAtlas: CitySpriteAtlas = .shared
    ) {
        self.scape = scape
        self.staticPaths = staticPaths
        self.reduceMotion = reduceMotion
        self.densityStages = densityStages
        self.spriteAtlas = spriteAtlas
        let titanSpriteActive = Self.hasTitanSprite(in: spriteAtlas)
        self._occlusionFieldHasTitanSprite = titanSpriteActive
        self._occlusionField = CityOcclusionField(
            occluders: titanSpriteActive ? staticPaths.nonTitanOccluders : staticPaths.occluders,
            densityStages: densityStages,
            hideIncompleteHoistOccluders: Self.hidesIncompleteHoistOccluders(in: spriteAtlas)
        )
    }

    private mutating func rebuildOcclusionField() {
        let titanSpriteActive = hasTitanSprite
        _occlusionFieldHasTitanSprite = titanSpriteActive
        _occlusionField = CityOcclusionField(
            occluders: titanSpriteActive ? staticPaths.nonTitanOccluders : staticPaths.occluders,
            densityStages: densityStages,
            hideIncompleteHoistOccluders: hidesIncompleteHoistOccluders
        )
    }

    private var hidesIncompleteHoistOccluders: Bool {
        Self.hidesIncompleteHoistOccluders(in: spriteAtlas)
    }

    private static func hidesIncompleteHoistOccluders(in atlas: CitySpriteAtlas) -> Bool {
        atlas.hasSprite(key: "prop.hoist") || atlas.hasSprite(key: "prop.hoist.anim")
    }

    private func effectiveStaticOccluders() -> [CitySceneStaticPaths.CachedOccluder] {
        hasTitanSprite ? staticPaths.nonTitanOccluders : staticPaths.occluders
    }

    static func hasTitanSprite(in atlas: CitySpriteAtlas) -> Bool {
        atlas.firstAvailableKey([
            "landmark.titan.awake",
            "landmark.titan.sleeping",
            "landmark.titan",
        ]) != nil
    }

    private func densityStage(for plot: CityPlot) -> Int {
        densityStages[plot.id] ?? 0
    }

    /// Buildings revealed on this plot at its settled density stage.
    func visiblePavilions(for plot: CityPlot) -> [BuildingSpec] {
        let stage = densityStage(for: plot)
        return plot.buildings.filter { CityDensity.isRevealed($0.revealStage, at: stage) }
    }

    /// The plot's tallest revealed pavilion, but only once every one of its
    /// massing tiers has landed - live smoke and gauges anchor to a finished
    /// chimney mouth, never a rising shell.
    func completedChimneyHost(for plot: CityPlot) -> BuildingSpec? {
        let stage = densityStage(for: plot)
        guard let building = visiblePavilions(for: plot).max(by: { $0.h < $1.h }) else { return nil }
        let tierCount = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: stage)
        return visible >= tierCount ? building : nil
    }
    struct WindowGrid: Equatable {
        let rows: Int
        let frontColumns: Int
        let sideColumns: Int
    }

    struct LifeScale {
        let smokeRadius: CGFloat
        let fireworkRadius: CGFloat
    }


    enum ActorRole: String {
        case researcher
        case own
        case agent
        case shopper
    }

    enum ActorActionState: String, Sendable, Equatable {
        case walk
        case idle
        case sit
        case work
        case wait
        case cheer
    }

    private var hasTitanSprite: Bool {
        Self.hasTitanSprite(in: spriteAtlas)
    }

    static func titanSpriteWorldOffset(
        for golemPose: CityIsometricTitanGeometry,
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        spriteAtlas: CitySpriteAtlas = .shared
    ) -> CGSize {
        let islandPlots = scape.plots.filter { civicIslandSpriteKey(for: $0, spriteAtlas: spriteAtlas) != nil }
        guard !islandPlots.isEmpty else { return .zero }
        let footprint = golemPose.worldFootprintBounds
        let maxShiftX = max(0, staticPaths.groundWorldBounds.maxX - 3.0 - footprint.maxX)
        let maxShiftY = max(0, staticPaths.groundWorldBounds.maxY - 3.0 - footprint.maxY)
        var neededY: CGFloat = 10.0
        for plot in islandPlots {
            let plotRect = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            if footprint.maxX + 10.0 > plotRect.minX - 4.0 && footprint.minX < plotRect.maxX + 4.0 {
                neededY = max(neededY, (plotRect.maxY + 10.0) - footprint.minY)
            }
        }
        return CGSize(
            width: min(maxShiftX, 10.0),
            height: min(maxShiftY, max(10.0, neededY))
        )
    }

    private func titanSpriteWorldOffset(for golemPose: CityIsometricTitanGeometry) -> CGSize {
        Self.titanSpriteWorldOffset(for: golemPose, scape: scape, staticPaths: staticPaths, spriteAtlas: spriteAtlas)
    }

    private func civicIslandFloatZ(for plot: CityPlot) -> CGFloat {
        1.9 - 0.14 * CGFloat(plot.cpuBucket ?? 0)
    }

    private func worksChasmBounds() -> CGRect? {
        let floatingCivic = scape.plots.filter { $0.isCivic && civicIslandSpriteKey(for: $0) != nil }
        guard !floatingCivic.isEmpty else { return nil }
        let civicBounds = floatingCivic.reduce(CGRect.null) { rect, plot in
            rect.union(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d))
        }
        let safeTerrain = staticPaths.groundWorldBounds.insetBy(dx: 3.5, dy: 3.5)
        let gateMinX = scape.worksGate.map { $0.x + 2.8 } ?? (civicBounds.minX - 4.0)
        let minX = max(safeTerrain.minX, max(gateMinX, civicBounds.minX - 4.5))
        let minY = max(safeTerrain.minY, civicBounds.minY - 2.6)
        let maxX = min(safeTerrain.maxX, civicBounds.maxX + 4.5)
        let maxY = min(safeTerrain.maxY, civicBounds.maxY + 3.0)
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func isCivicRoadPoint(_ point: (CGFloat, CGFloat), chasm: CGRect?) -> Bool {
        guard let chasm else { return false }
        if chasm.insetBy(dx: -0.5, dy: -0.5).contains(CGPoint(x: point.0, y: point.1)) {
            return true
        }
        if let gate = scape.worksGate, point.1 >= gate.y - 1.2, point.0 >= gate.x - 1.5 {
            return true
        }
        return false
    }

    private func civicIslandSiloOffset(for plot: CityPlot, islandKey: String?) -> (dx: CGFloat, dy: CGFloat) {
        guard let islandKey else { return (0, 0) }
        switch islandKey {
        case "island.courtyard", "island.ood":
            return (-7.4, -12.4)
        case "island.debug":
            return (-6.2, -8.5)
        case "island.workshop":
            return (-5.5, -5.8)
        default:
            return (-5.2, -5.2)
        }
    }

    static func civicIslandSpriteKey(for plot: CityPlot, spriteAtlas: CitySpriteAtlas) -> String? {
        guard plot.isCivic else { return nil }
        let isOOD = plot.node.partitions.contains { $0.localizedCaseInsensitiveContains("ood") }
            || plot.node.name.localizedCaseInsensitiveContains("ood")
        let isDebug = plot.node.partitions.contains { $0.localizedCaseInsensitiveContains("debug") }
            || plot.node.name.localizedCaseInsensitiveContains("debug")
        let archetypeKey = "island.\(plot.civicArchetype.rawValue)"
        var candidates: [String] = []
        if isOOD { candidates.append("island.ood") }
        if isDebug { candidates.append("island.debug") }
        candidates.append(archetypeKey)
        return spriteAtlas.firstAvailableKey(candidates)
    }

    private func civicIslandSpriteKey(for plot: CityPlot) -> String? {
        Self.civicIslandSpriteKey(for: plot, spriteAtlas: spriteAtlas)
    }

    private func buildingSpriteKey(for plot: CityPlot, buildingIndex: Int) -> String? {
        guard !plot.isCivic else { return nil }
        let district = CityAtlasLayout.kind(for: plot.node)
        let state = CalmCityStyle.buildingState(for: plot)
        let variant = buildingIndex % 3
        return spriteAtlas.firstAvailableKey([
            "building.\(district.rawValue).v\(variant).\(state.rawValue)",
            "building.\(district.rawValue).\(state.rawValue)",
        ])
    }

    enum WorldDepthKind: Equatable {
        case forestTree
        case campground
        case plotSlab
        case building
        case plotTree
        case civicPlot
        case lamp
        case prop
        case parkedCar
        case titan
    }

    /// Every stationary vertical object of the world. Each one becomes a
    /// box in the per-frame `CityDepthScene`, interleaved with the live
    /// actors, vehicles and landmarks.
    enum WorldDepthItem {
        case forestTree(Tree)
        case campground(CitySceneStaticPaths.Campground)
        case plotSlab(CityPlot)
        case building(CityPlot, BuildingSpec)
        case plotTree(CityPlot, Tree, lollipop: Bool, z: CGFloat)
        case civicPlot(CityPlot)
        case lamp(CGPoint)
        case prop(CityPlacementPlan.Prop)
        case parkedCar(CityPlacementPlan.ParkedCar)
        case titan(CityIsometricTitanGeometry, CityTitanSolid)

        var kind: WorldDepthKind {
            switch self {
            case .forestTree: .forestTree
            case .campground: .campground
            case .plotSlab: .plotSlab
            case .building: .building
            case .plotTree: .plotTree
            case .civicPlot: .civicPlot
            case .lamp: .lamp
            case .prop: .prop
            case .parkedCar: .parkedCar
            case .titan: .titan
            }
        }
    }

    struct WorldDepthEntry {
        let box: CityWorldBox
        let screenBounds: CGRect?
        let priority: CGFloat
        let item: WorldDepthItem
    }

    private nonisolated static func byteHash(_ value: String) -> Int {
        value.utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 }
    }

    private static let starPositions: [(x: CGFloat, y: CGFloat)] = (0..<90).map { index in
        (
            CGFloat(Self.byteHash("57A7-x-\(index)") & 0xffff) / 65_535,
            CGFloat(Self.byteHash("57A7-y-\(index)") & 0xffff) / 65_535
        )
    }

    private static var cachedStarTwinkles: (step: Int, values: [Double])?
    private static var cachedWaterShimmer: (step: Int, values: [(distribution: Double, opacity: Double)])?

    private static func starTwinkles(for date: Date) -> [Double] {
        let step = Int(floor(date.timeIntervalSinceReferenceDate / 0.3))
        if let cachedStarTwinkles, cachedStarTwinkles.step == step { return cachedStarTwinkles.values }
        let values = (0..<90).map { index in CityWhimsy.starTwinkle(index: index, date: date) }
        cachedStarTwinkles = (step, values)
        return values
    }

    private static func waterShimmerValues(for date: Date) -> [(distribution: Double, opacity: Double)] {
        let step = Int(floor(date.timeIntervalSinceReferenceDate / 0.3))
        if let cachedWaterShimmer, cachedWaterShimmer.step == step { return cachedWaterShimmer.values }
        let values = (0..<36).map { index in
            (
                Double(Self.byteHash("shimmer-\(index)-\(step)") & 0xffff) / 65_535,
                Double(Self.byteHash("shimmer-alpha-\(index)-\(step)") & 0xffff) / 65_535
            )
        }
        cachedWaterShimmer = (step, values)
        return values
    }

    static func drawsFarTraffic(in _: ZoomBand) -> Bool { true }

    /// Province actors are roughly a pixel wide, so their cached screen bounds are sufficient.
    static func actorOcclusionUsesBoundsOnly(in band: ZoomBand) -> Bool { band == .province }


    /// Crane geometry is plot equipment; activity state may style it but must not include/exclude it.
    static func drawsCrane(hasCrane: Bool, mode _: CityMode) -> Bool {
        hasCrane
    }

    static func runningJobCount(in block: CityBlock, plots: [CityPlot]) -> Int {
        let plotIDs = Set(block.plotIDs)
        return plots
            .filter { plotIDs.contains($0.id) }
            .flatMap(\.node.jobs)
            .filter { $0.state == "RUNNING" }
            .reduce(into: Set<String>()) { seen, job in
                _ = seen.insert(job.id)
            }
            .count
    }

    static func shopStops(in block: CityBlock, plots: [CityPlot]) -> [(CGFloat, CGFloat)] {
        let plotIDs = Set(block.plotIDs)
        return plots
            .filter { plotIDs.contains($0.id) && ($0.mode == .lit || $0.mode == .half) }
            .flatMap(\.shops)
            .map { ($0.x, $0.y) }
    }

    static func localStreets(in block: CityBlock, scape: CityScape) -> [[(CGFloat, CGFloat)]] {
        let blockRect = CGRect(
            x: block.bounds.x,
            y: block.bounds.y - 4.1,
            width: block.bounds.w,
            height: block.bounds.d + 4.2
        )
        return scape.localStreets.filter { street in
            street.contains { point in
                blockRect.contains(CGPoint(x: point.0, y: point.1))
            }
        }
    }

    static func block(containing plotID: String, scape: CityScape) -> CityBlock? {
        scape.blocks.first { $0.plotIDs.contains(plotID) }
    }

    static func lifeScale(in band: ZoomBand) -> LifeScale {
        band == .province
            ? LifeScale(smokeRadius: 0.6, fireworkRadius: 0.7)
            : LifeScale(smokeRadius: 1, fireworkRadius: 1)
    }
    static func visibleCourierCount(runningJobs: Int, reduceMotion: Bool) -> Int {
        reduceMotion ? 0 : min(max(runningJobs, 0), 3)
    }
    nonisolated static let humanWorldHeight: CGFloat = 0.48
    nonisolated static let maxBuildingWorldHeight: CGFloat = 20



    private static func crownHeight(for building: BuildingSpec, tallest: BuildingSpec?, district: CityDistrict) -> CGFloat {
        (district == .metropolis || district == .large) && building.tiers.count >= 2 && building == tallest ? 0.9 : 0
    }

    static func pavilionWindowIsLit(
        plotID: String,
        building: BuildingSpec,
        sequence: Int,
        t: Double,
        jobPressure: Double
    ) -> Bool {
        let seed = byteHash("\(plotID)-\(building.ox)-\(building.oy)")
        return CityWindows.isLit(
            buildingSeed: seed,
            sequence: sequence,
            t: t,
            load: jobPressure
        )
    }

    nonisolated private static func dynamicActorCount(fullCount: Int, lod: CityDetailLevel) -> Int {
        guard fullCount > 0 else { return 0 }
        return Int(Double(fullCount) * lod.fade(CityDetailLevel.actors))
    }

    static func dynamicActorOpacity(lod: CityDetailLevel) -> Double {
        let range = CityDetailLevel.actors
        let bottomRampUpperBound = range.lowerBound + (range.upperBound - range.lowerBound) * 0.2
        return lod.fade(range.lowerBound...bottomRampUpperBound)
    }

    static func windowGrid(scale: CGFloat, h: CGFloat, bw: CGFloat, bd: CGFloat) -> WindowGrid? {
        // The voxel restyle makes each grid pitch 1.6× roomier; the renderer
        // then fills 80% of that pitch with a saturated facade cell.
        let city = WindowGrid(rows: max(1, Int(h / (2.8 * 1.6))), frontColumns: min(3, max(1, Int(bw / (1.6 * 1.6)))), sideColumns: min(2, max(1, Int(bd / (1.8 * 1.6)))))
        let street = WindowGrid(rows: max(1, Int(h / (2.2 * 1.6))), frontColumns: max(1, Int(bw / (1.25 * 1.6))), sideColumns: max(1, Int(bd / (1.25 * 1.6))))
        let quantizedScale = (scale * 4).rounded() / 4
        let progress = min(1, max(0, (quantizedScale - 1.9) / (3.2 - 1.9)))
        func interpolate(_ low: Int, _ high: Int) -> Int {
            Int((CGFloat(low) + CGFloat(high - low) * progress).rounded())
        }
        return WindowGrid(
            rows: interpolate(city.rows, street.rows),
            frontColumns: interpolate(city.frontColumns, street.frontColumns),
            sideColumns: interpolate(city.sideColumns, street.sideColumns)
        )
    }

    static func voxelTreeCanopyCount(x: CGFloat, y: CGFloat) -> Int {
        Int(UInt(bitPattern: Self.byteHash("\(x)-\(y)-canopy")) % 3) + 1
    }

    static func nonOverlappingLabelRects(_ candidates: [CGRect]) -> [CGRect] {
        candidates.reduce(into: []) { placed, candidate in
            if !placed.contains(where: { $0.intersects(candidate) }) { placed.append(candidate) }
        }
    }

    static func shadowQuad(x: CGFloat, y: CGFloat, bw: CGFloat, bd: CGFloat, h: CGFloat) -> [CGPoint] {
        let b0 = IsoProjection.project(x, y + bd)
        let b1 = IsoProjection.project(x + bw, y + bd)
        let height = min(26, abs(IsoProjection.project(x, y, h).y - IsoProjection.project(x, y).y))
        let offset = CGSize(width: height * 0.34, height: height * 0.18)
        return [b0, b1, CGPoint(x: b1.x + offset.width, y: b1.y + offset.height), CGPoint(x: b0.x + offset.width, y: b0.y + offset.height)]
    }

    /// Projected ground hull for one sunlight cast shadow. Height only scales
    /// the bounded world-space offset; it never changes the footprint.
    static func realtimeShadowQuad(
        x: CGFloat,
        y: CGFloat,
        bw: CGFloat,
        bd: CGFloat,
        h: CGFloat,
        lighting: CityLighting.Sample,
        offsetScale: CGFloat = 1
    ) -> [CGPoint]? {
        guard lighting.shadowOpacity > 0, h > 0, bw > 0, bd > 0 else { return nil }
        let heightScale = min(1, h / 10)
        let dx = CGFloat(lighting.shadowOffset.width) * heightScale * offsetScale
        let dy = CGFloat(lighting.shadowOffset.height) * heightScale * offsetScale
        return [
            IsoProjection.project(x, y, 0.71),
            IsoProjection.project(x + bw, y, 0.71),
            IsoProjection.project(x + bw + dx, y + dy, 0.71),
            IsoProjection.project(x + bw + dx, y + bd + dy, 0.71),
            IsoProjection.project(x + dx, y + bd + dy, 0.71),
            IsoProjection.project(x, y + bd, 0.71),
        ]
    }


    static func pedestrianHeading(
        routeMetrics: CityWhimsy.RouteMetrics,
        progress: CGFloat,
        isReturning: Bool
    ) -> CGSize {
        guard let segment = routeMetrics.segmentEndpoints(progress: progress) else { return CGSize(width: 1, height: 0) }
        let projectedStart = IsoProjection.project(segment.start.x, segment.start.y)
        let projectedEnd = IsoProjection.project(segment.end.x, segment.end.y)
        let direction: CGFloat = isReturning ? -1 : 1
        return CGSize(
            width: (projectedEnd.x - projectedStart.x) * direction,
            height: (projectedEnd.y - projectedStart.y) * direction
        )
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

    private func nightColor(_ r: Double, _ g: Double, _ b: Double, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
        CityPalette.nightify(RGB(r: r, g: g, b: b), night: sample.night * attenuation).color
    }

    private func surfaceColor(day: RGB, night: RGB, sample: CityPalette.Sample, attenuation: Double = 1, daylightLift: Double = CityPalette.surfaceDaylightLift) -> Color {
        CityPalette.surface(day: day, night: night, sample: sample, nightAttenuation: attenuation, daylightLift: daylightLift).color
    }

    /// Keyline: a fine, slightly open ink line so faces read as printed
    /// planes with a drawn edge rather than as sticker outlines.
    static let outlineInk = CalmCityStyle.ink.color.opacity(0.66)

    /// Mixes two token colors in the 0...255 domain.
    nonisolated private static func mixed(_ lower: RGB, _ upper: RGB, _ amount: Double) -> RGB {
        RGB(
            r: lower.r + (upper.r - lower.r) * amount,
            g: lower.g + (upper.g - lower.g) * amount,
            b: lower.b + (upper.b - lower.b) * amount
        )
    }

    /// A world-surface token darkened toward the plum night for the sample.
    private func nightified(_ token: RGB, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
        CityPalette.nightify(token, night: sample.night * attenuation).color
    }

    /// The sheet behind the plate. A bokashi wash runs from the hour's
    /// zenith pigment to bare paper by mid-frame, so the land sits on paper
    /// like a printed map rather than hovering in a gradient.
    func drawBackdrop(
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        date: Date = Date(timeIntervalSinceReferenceDate: 0),
        allocationFraction: Double = 0
    ) {
        // The lower sheet stays close to bare paper at every daylight hour;
        // only the band behind the far rim takes the hour's pigment.
        let sheet = Self.mixed(sample.skyHorizon, CalmCityStyle.paper, 0.78 * (1 - sample.night))
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: sample.skyTop.color, location: 0),
                    .init(color: Self.mixed(sample.skyTop, sample.skyHorizon, 0.58).color, location: 0.22),
                    .init(color: sample.skyHorizon.color, location: 0.44),
                    .init(color: sheet.color, location: 0.7),
                    .init(color: sheet.color, location: 1),
                ]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
        let unit = min(size.width, size.height)
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        if sample.night > 0.3 {
            // A fixed scatter of small stars; the count stays low so the
            // night reads as dyed cloth, not a planetarium.
            let strength = min(1, (sample.night - 0.3) / 0.5)
            for star in 0..<46 {
                let hash = UInt(bitPattern: Self.byteHash("atlas-star-\(star)"))
                let x = CGFloat(hash % 997) / 997 * size.width
                let y = CGFloat((hash >> 10) % 991) / 991 * size.height * 0.46
                let r = unit * (0.0011 + CGFloat((hash >> 20) % 3) * 0.0005)
                let fade = 1 - Double(y / (size.height * 0.46)) * 0.6
                let starRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                context.fill(
                    pixelArtActive ? Path(starRect) : Path(ellipseIn: starRect),
                    with: .color(CalmCityStyle.moon.color.opacity(0.62 * strength * fade))
                )
            }
        }
        if let cloudKey = reactiveCloudSpriteKey(allocationFraction: allocationFraction) {
            drawReactiveCloudSprites(
                cloudKey: cloudKey,
                context: &context,
                size: size,
                sample: sample,
                date: date,
                allocationFraction: allocationFraction
            )
        } else {
            // Suyari-gasumi: stepped mist, each bank a stack of touching bars
            // fused into one flat shape. It takes the horizon pigment, so it is
            // paper by day, amber at golden hour, and a paler indigo at night.
            let mist = Self.mixed(sample.skyHorizon, sample.night > 0.5 ? CalmCityStyle.lavender : CalmCityStyle.paper, 0.35)
            let bar = unit * 0.0105
            let banks: [(x: CGFloat, y: CGFloat, bars: [(dx: CGFloat, w: CGFloat)])] = [
                (-0.04, 0.150, [(0.10, 0.20), (0.0, 0.36), (0.05, 0.24), (0.16, 0.10)]),
                (0.60, 0.080, [(0.0, 0.22), (0.05, 0.46), (0.12, 0.20)]),
                (0.76, 0.262, [(0.05, 0.30), (0.0, 0.18)]),
            ]
            var fog = Path()
            for bank in banks {
                for (row, piece) in bank.bars.enumerated() {
                    fog.addRoundedRect(
                        in: CGRect(
                            x: size.width * (bank.x + piece.dx),
                            y: size.height * bank.y + CGFloat(row) * bar,
                            width: size.width * piece.w,
                            height: bar + 0.5
                        ),
                        cornerSize: CGSize(width: bar / 2, height: bar / 2)
                    )
                }
            }
            context.fill(fog, with: .color(mist.color.opacity(0.74 - 0.5 * sample.night)))
        }
        drawSheetKey(context: &context, size: size, sample: sample)
        if sample.t > 0.25 && sample.t < 0.75 {
            drawCelestialBody(context: &context, size: size, sample: sample, pixelStepped: pixelArtActive)
            return
        }
        // The moon prints only once the sky has gone to indigo, so it never
        // shows as a pale disc against the dusk wash.
        let presence = min(1, max(0, (sample.night - 0.3) / 0.3))
        if presence > 0 {
            let diameter = unit * 0.11
            let position = CityLighting.celestialPosition(palette: sample)
            let center = CGPoint(x: size.width * position.x, y: size.height * position.y)
            if pixelArtActive {
                let pixelSize = max(2.0, (diameter / 14.0).rounded())
                let moonPath = Self.pixelDiscPath(center: center, diameter: diameter, pixelSize: pixelSize)
                context.fill(moonPath, with: .color(CalmCityStyle.moon.color.opacity(0.86 * presence)))
            } else {
                let disc = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
                context.fill(Path(ellipseIn: disc), with: .color(CalmCityStyle.moon.color.opacity(0.86 * presence)))
            }
        }
    }

    private func reactiveCloudSpriteKey(allocationFraction: Double) -> String? {
        let clampedLoad = min(1, max(0, allocationFraction))
        let candidates: [String]
        if clampedLoad >= 0.75 {
            candidates = ["weather.cloud.storm", "weather.cloud.active", "weather.cloud.calm"]
        } else if clampedLoad >= 0.35 {
            candidates = ["weather.cloud.active", "weather.cloud.calm"]
        } else {
            candidates = ["weather.cloud.calm"]
        }
        return spriteAtlas.firstAvailableKey(candidates)
    }

    private func drawReactiveCloudSprites(
        cloudKey: String,
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        date: Date,
        allocationFraction: Double
    ) {
        let clampedLoad = min(1, max(0, allocationFraction))

        let driftTime = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let cloudRows: [(seed: Double, yFrac: CGFloat, speedScale: Double, scale: CGFloat, opacity: Double)] = [
            (0.14, 0.10, 0.85, 0.85, 0.80),
            (0.78, 0.14, 1.05, 0.95, 0.85),
            (0.34, 0.22, 0.95, 0.75, 0.72),
        ]
        let swayAmp = Double(size.width) * 0.032
        let freq = 0.07 + 0.14 * clampedLoad
        for (idx, row) in cloudRows.enumerated() {
            let sway = reduceMotion
                ? 0
                : sin(driftTime * freq * row.speedScale + Double(idx) * 2.1) * swayAmp
            let x = size.width * CGFloat(row.seed) + CGFloat(sway)
            let y = size.height * row.yFrac
            let effectiveOpacity = row.opacity * (1.0 - sample.night) + 0.42 * sample.night
            _ = spriteAtlas.drawAnySprite(
                key: cloudKey,
                context: &context,
                at: CGPoint(x: x, y: y),
                flipX: idx % 2 == 1,
                time: driftTime,
                phaseOffset: Double(idx) * 1.3,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: clampedLoad >= 0.75 ? 0.8 : 0.15,
                opacity: effectiveOpacity,
                scaleMultiplier: row.scale
            )
        }
    }

    /// The plate's printed key in the lower-right margin: one pigment square
    /// per node state, set in the sheet's own ink. The land covers it once
    /// the reader zooms past the province plate.
    private func drawSheetKey(context: inout GraphicsContext, size: CGSize, sample: CityPalette.Sample) {
        guard size.width >= 300, size.height >= 300 else { return }
        let ink = Self.mixed(CalmCityStyle.ink, CalmCityStyle.paper, min(1, sample.night * 1.4))
        let entries: [(String, RGB)] = [
            ("allocated", CalmCityStyle.coral),
            ("partly free", CalmCityStyle.marigold),
            ("available", CalmCityStyle.spruce),
            ("drained", CalmCityStyle.lavender),
        ]
        let mark: CGFloat = 5.5
        var right = size.width - 14
        let baseline = size.height - 16
        for (word, pigment) in entries.reversed() {
            let text = context.resolve(Text(word).font(Self.labelFont(size: 9.5, weight: .regular)).foregroundStyle(ink.color.opacity(0.62)))
            let measured = text.measure(in: CGSize(width: 160, height: 20))
            context.draw(text, at: CGPoint(x: right, y: baseline), anchor: .trailing)
            right -= measured.width + 4 + mark
            context.fill(
                Path(CGRect(x: right, y: baseline - mark / 2, width: mark, height: mark)),
                with: .color(pigment.color.opacity(0.92))
            )
            right -= 10
        }
    }

    private static func pixelDiscPath(center: CGPoint, diameter: CGFloat, pixelSize: CGFloat) -> Path {
        let step = max(2.0, pixelSize)
        let radius = diameter * 0.5
        let halfCells = max(1, Int((radius / step).rounded(.down)))
        var path = Path()
        for row in -halfCells...halfCells {
            let dy = (CGFloat(row) + 0.0) * step
            let sq = max(0, radius * radius - dy * dy)
            let spanSteps = Int((sq.squareRoot() / step).rounded())
            guard spanSteps > 0 else { continue }
            let halfW = min(radius, CGFloat(spanSteps) * step)
            let topY = center.y + dy - step * 0.5
            let clampedTop = max(center.y - radius, topY)
            let clampedBottom = min(center.y + radius, topY + step)
            guard clampedBottom > clampedTop else { continue }
            path.addRect(CGRect(
                x: center.x - halfW,
                y: clampedTop,
                width: halfW * 2,
                height: clampedBottom - clampedTop
            ))
        }
        return path
    }

    /// A flat printed sun: one disc, no halo, no gradient. It is ochre when
    /// high and reddens toward vermilion as the hour's tint deepens.
    func drawCelestialBody(
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        pixelStepped: Bool = false
    ) {
        guard sample.t > 0.25 && sample.t < 0.75 else { return }
        let diameter = min(size.width, size.height) * 0.064
        let position = CityLighting.celestialPosition(palette: sample)
        let center = CGPoint(x: size.width * position.x, y: size.height * position.y)
        let pigment = Self.mixed(CalmCityStyle.sun, CalmCityStyle.coral, min(0.9, sample.tintAmount * 2.6))
        if pixelStepped {
            let step = max(2.0, (diameter / 12.0).rounded())
            let sunPath = Self.pixelDiscPath(center: center, diameter: diameter, pixelSize: step)
            context.fill(sunPath, with: .color(pigment.color))
            let highlight = Self.pixelDiscPath(
                center: CGPoint(x: center.x - step, y: center.y - step),
                diameter: diameter * 0.58,
                pixelSize: step
            )
            context.fill(highlight, with: .color(CalmCityStyle.paper.color.opacity(0.26)))
        } else {
            let disc = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
            context.fill(Path(ellipseIn: disc), with: .color(pigment.color))
        }
    }

    /// Confetti drifts of wildflowers scattered across open meadow, cleared
    /// of plots, streets, and the river. Tiny fills, no strokes; they give
    /// the empty middle distance a storybook meadow texture at every zoom.
    private func drawWildflowerDrifts(context: inout GraphicsContext, sample: CityPalette.Sample, chasm: CGRect?) {
        let bounds = staticPaths.groundWorldBounds
        let polylines = [scape.avenue] + scape.localStreets + [scape.river]
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        func clearOfInfrastructure(_ x: CGFloat, _ y: CGFloat) -> Bool {
            if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).contains(CGPoint(x: x, y: y)) {
                return false
            }
            for polyline in polylines {
                for point in polyline where abs(point.0 - x) < 8 && abs(point.1 - y) < 8 {
                    if hypot(point.0 - x, point.1 - y) < 2.6 { return false }
                }
            }
            return !scape.plots.contains {
                $0.x - 2 <= x && x <= $0.x + $0.w + 2 && $0.y - 2 <= y && y <= $0.y + $0.d + 2
            }
        }
        for drift in 0..<9 {
            let hash = UInt(bitPattern: Self.byteHash("wildflower-drift-\(drift)"))
            let cx = bounds.minX + 8 + CGFloat(hash % 941) / 941 * (bounds.width - 16)
            let cy = bounds.minY + 8 + CGFloat((hash >> 10) % 947) / 947 * (bounds.height - 16)
            guard clearOfInfrastructure(cx, cy) else { continue }
            let petals = 7 + Int((hash >> 20) % 6)
            for petal in 0..<petals {
                let phash = UInt(bitPattern: Self.byteHash("wildflower-\(drift)-\(petal)"))
                let px = cx + (CGFloat(phash % 89) / 89 - 0.5) * 9
                let py = cy + (CGFloat((phash >> 7) % 83) / 83 - 0.5) * 9
                guard clearOfInfrastructure(px, py) else { continue }
                let tonePick = (phash >> 13) % 3
                let tone = tonePick == 0 ? CalmCityStyle.blossom : tonePick == 1 ? CalmCityStyle.marigold : CalmCityStyle.paper
                let p = IsoProjection.project(px, py, 0.02)
                let r = 0.55 + CGFloat((phash >> 20) % 3) * 0.2
                let rect = CGRect(x: p.x - r, y: p.y - r * 0.62, width: r * 2, height: r * 1.24)
                context.fill(
                    pixelArtActive ? Path(rect) : Path(ellipseIn: rect),
                    with: .color(nightified(tone, sample: sample).opacity(0.75))
                )
            }
        }
    }

    /// The plate's cut edge on the two near rims: a thin shaded lip under the
    /// field, then pale board over a darker core, with one soft contact
    /// shadow on the paper. Drawn before the ground fill so the field caps
    /// it. Geometry-only, so the retained base stays byte-identical when
    /// jobs change.
    private func drawDioramaBase(context: inout GraphicsContext, sample: CityPalette.Sample) {
        let bounds = staticPaths.groundWorldBounds
        let southwest = IsoProjection.project(bounds.minX, bounds.maxY)
        let near = IsoProjection.project(bounds.maxX, bounds.maxY)
        let southeast = IsoProjection.project(bounds.maxX, bounds.minY)
        let shadowStrength = 0.35 + 0.65 * sample.dayAmount
        func band(_ a: CGPoint, _ b: CGPoint, _ top: CGFloat, _ bottom: CGFloat) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: a.x, y: a.y + top))
            path.addLine(to: CGPoint(x: b.x, y: b.y + top))
            path.addLine(to: CGPoint(x: b.x, y: b.y + bottom))
            path.addLine(to: CGPoint(x: a.x, y: a.y + bottom))
            path.closeSubpath()
            return path
        }

        guard spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0 else {
            let depth: CGFloat = 10
            context.fill(
                staticPaths.ground.offsetBy(dx: 0, dy: depth * 1.7),
                with: .color(CalmCityStyle.ink.color.opacity(0.07 * shadowStrength))
            )
            for (a, b, shade) in [(southwest, near, 0.0), (near, southeast, 0.16)] as [(CGPoint, CGPoint, Double)] {
                let lip = Self.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.22 + shade)
                let board = Self.mixed(CalmCityStyle.soilTop, CalmCityStyle.ink, shade)
                let core = Self.mixed(CalmCityStyle.soilDeep, CalmCityStyle.ink, shade)
                context.fill(band(a, b, 0, 1.6), with: .color(nightified(lip, sample: sample)))
                context.fill(band(a, b, 1.6, depth * 0.62), with: .color(nightified(board, sample: sample)))
                context.fill(band(a, b, depth * 0.62, depth), with: .color(nightified(core, sample: sample)))
            }
            return
        }

        // Layered 4-strata pixel cut diorama cliff matching our Sky Island rock palettes:
        // 0..0.9 wu crisp green turf lip, 0.9..2.6 wu warm ochre soil seam,
        // 2.6..9.5 wu stepped slate bedrock strata, and dark shaded corner seam.
        let fz = IsoProjection.fz
        let lipBottom = 0.9 * fz
        let soilBottom = 2.6 * fz
        let bedrockMid = 5.8 * fz
        let bedrockLower = 7.9 * fz
        let bedrockBottom = 9.5 * fz

        context.fill(
            staticPaths.ground.offsetBy(dx: 0, dy: bedrockBottom + 11),
            with: .color(CalmCityStyle.ink.color.opacity(0.08 * shadowStrength))
        )

        let turfLight = Self.mixed(CalmCityStyle.leaf, CalmCityStyle.ground, 0.28)
        let soilOchre = RGB(r: 170, g: 126, b: 80)
        let slateUpper = RGB(r: 92, g: 98, b: 118)
        let slateMid = RGB(r: 68, g: 74, b: 94)
        let slateDeep = RGB(r: 48, g: 54, b: 72)

        for (faceIdx, (a, b, shade)) in [(southwest, near, 0.0), (near, southeast, 0.18)].enumerated() {
            let turfTone = Self.mixed(turfLight, CalmCityStyle.ink, shade * 0.8)
            let soilTone = Self.mixed(soilOchre, CalmCityStyle.ink, shade)
            let rockTopTone = Self.mixed(slateUpper, CalmCityStyle.ink, shade)
            let rockMidTone = Self.mixed(slateMid, CalmCityStyle.ink, shade)
            let rockDeepTone = Self.mixed(slateDeep, CalmCityStyle.ink, shade)

            // Bedrock strata (2.6..9.5 wu) + stepped rock crag blocks
            context.fill(band(a, b, soilBottom, bedrockMid), with: .color(nightified(rockTopTone, sample: sample)))
            context.fill(band(a, b, bedrockMid, bedrockLower), with: .color(nightified(rockMidTone, sample: sample)))
            context.fill(band(a, b, bedrockLower, bedrockBottom), with: .color(nightified(rockDeepTone, sample: sample)))

            // Stepped bedrock masonry/crag facets & moss pockets along the cliff wall
            let segmentCount = 26
            for seg in 0..<segmentCount {
                let h = UInt(bitPattern: Self.byteHash("diorama-cliff-\(faceIdx)-\(seg)"))
                let t0 = CGFloat(seg) / CGFloat(segmentCount)
                let t1 = CGFloat(seg + 1) / CGFloat(segmentCount)
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if h % 3 == 0 {
                    let topOff = soilBottom + CGFloat((h >> 3) % 4) * 2.2
                    let botOff = min(bedrockBottom - 1.5, topOff + 7.5 + CGFloat((h >> 6) % 3) * 3.0)
                    let facetShade = h % 2 == 0 ? rockMidTone : Self.mixed(rockTopTone, CalmCityStyle.paper, 0.12)
                    context.fill(band(p0, p1, topOff, botOff), with: .color(nightified(facetShade, sample: sample)))
                }
                // Warm ochre soil root/pebble notch
                if h % 4 == 1 {
                    context.fill(
                        band(p0, p1, lipBottom + 2.0, soilBottom - 1.5),
                        with: .color(nightified(Self.mixed(soilTone, CalmCityStyle.ink, 0.18), sample: sample))
                    )
                }
                // Hanging green moss tufts below the turf overhang
                if h % 5 == 2 {
                    let tuftDrop = soilBottom + 2.5 + CGFloat((h >> 9) % 3) * 1.8
                    context.fill(band(p0, p1, lipBottom, tuftDrop), with: .color(nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.ink, shade), sample: sample)))
                }
                // Stepped crisp dark rock under-lip along bottom edge
                if h % 2 == 0 {
                    context.fill(
                        band(p0, p1, bedrockBottom - 2.2, bedrockBottom + 1.2),
                        with: .color(nightified(Self.mixed(rockDeepTone, CalmCityStyle.ink, 0.32), sample: sample))
                    )
                }
            }

            // Warm ochre soil seam (0.9..2.6 wu)
            context.fill(band(a, b, lipBottom, soilBottom), with: .color(nightified(soilTone, sample: sample)))
            context.fill(
                band(a, b, lipBottom, lipBottom + 1.4),
                with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.32))
            )

            // Crisp green turf overhanging lip (0..0.9 wu) with stepped grass teeth
            context.fill(band(a, b, 0, lipBottom), with: .color(nightified(turfTone, sample: sample)))
            for tooth in 0..<32 where tooth % 3 != 0 {
                let th = UInt(bitPattern: Self.byteHash("turf-tooth-\(faceIdx)-\(tooth)"))
                let t0 = CGFloat(tooth) / 32.0
                let t1 = CGFloat(tooth + 1) / 32.0
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                let extra = CGFloat(1 + th % 2) * 1.4
                context.fill(band(p0, p1, lipBottom, lipBottom + extra), with: .color(nightified(turfTone, sample: sample)))
            }

            // Crisp stratum divider lines & outer keyline
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + bedrockBottom), CGPoint(x: b.x, y: b.y + bedrockBottom)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.68),
                width: 1.2
            )
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + soilBottom), CGPoint(x: b.x, y: b.y + soilBottom)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.35),
                width: 0.7
            )
        }

        // Dark shaded corner seam at near vertex + outer corner lines
        let seamInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.75)
        for corner in [southwest, near, southeast] {
            stroke(
                context: &context,
                [corner, CGPoint(x: corner.x, y: corner.y + bedrockBottom)],
                color: corner == near ? seamInk : seamInk.opacity(0.6),
                width: corner == near ? 1.6 : 1.0
            )
        }
    }

    /// Field parcels: the open land is surveyed into strip fields, row by
    /// row, each strip a pale wash with a ruled furrow hatch and a balk
    /// between neighbours. This gives the empty middle distance the
    /// structure of a cadastral plate. Pure scape geometry, so the retained
    /// base stays byte-identical when jobs change.
    private func drawFieldParcels(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        band: ZoomBand,
        chasm: CGRect?
    ) {
        let bounds = staticPaths.groundWorldBounds.insetBy(dx: 4, dy: 4)
        let blockers: Set<CityOccupancy.Tag> = [
            .road, .entryPath, .avenue, .river, .bridge, .plotCore, .building, .campground, .terrain, .tree,
        ]
        let hasPastureSprite = spriteAtlas.hasSprite(key: "ground.pasture")
        let pixelArtActive = hasPastureSprite || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        let washes = [
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.leaf, 0.42),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.46),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.marigold, 0.30),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.26),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.22),
        ]
        let softWashes = [
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.leaf, 0.22),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.16),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.marigold, 0.14),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.16),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.spruce, 0.12),
        ]
        let rule = nightified(Self.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.42), sample: sample)
        let lineOpacity = 0.55 - 0.2 * sample.night
        let balk: CGFloat = 0.9
        var y = bounds.minY
        var row = 0
        while y < bounds.maxY - 5 {
            let rowHash = UInt(bitPattern: Self.byteHash("field-row-\(row)"))
            let d = min(6 + CGFloat(rowHash % 3) * 2.5, bounds.maxY - y)
            var x = bounds.minX + CGFloat((rowHash >> 5) % 6)
            var column = 0
            while x < bounds.maxX - 6 {
                let hash = UInt(bitPattern: Self.byteHash("field-parcel-\(row)-\(column)"))
                let w = min(8 + CGFloat((hash >> 4) % 12), bounds.maxX - x)
                let rect = CGRect(x: x, y: y, width: w, height: d)
                x += w + balk
                column += 1
                // Fallow gaps keep the cadastre from tiling the whole sheet.
                guard (hash >> 17) % 100 < 58,
                      staticPaths.occupancy.isClear(rect: rect.insetBy(dx: -1.2, dy: -1.2), blockedBy: blockers) else { continue }
                if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).intersects(rect) {
                    continue
                }
                if pixelArtActive {
                    // Softer organic chamfered pasture patches instead of rigid rectangles
                    let chamfer = min(min(w, d) * 0.28, 1.4 + CGFloat((hash >> 8) % 3) * 0.45)
                    let pts = [
                        IsoProjection.project(rect.minX + chamfer, rect.minY, 0.004),
                        IsoProjection.project(rect.maxX - chamfer, rect.minY, 0.004),
                        IsoProjection.project(rect.maxX, rect.minY + chamfer, 0.004),
                        IsoProjection.project(rect.maxX, rect.maxY - chamfer, 0.004),
                        IsoProjection.project(rect.maxX - chamfer, rect.maxY, 0.004),
                        IsoProjection.project(rect.minX + chamfer, rect.maxY, 0.004),
                        IsoProjection.project(rect.minX, rect.maxY - chamfer, 0.004),
                        IsoProjection.project(rect.minX, rect.minY + chamfer, 0.004),
                    ]
                    var patchPath = Path()
                    patchPath.addLines(pts)
                    patchPath.closeSubpath()
                    if hasPastureSprite {
                        _ = spriteAtlas.drawTiledTexture(
                            key: "ground.pasture",
                            context: &context,
                            in: patchPath,
                            sample: sample,
                            opacity: 0.45
                        )
                    } else {
                        context.fill(
                            patchPath,
                            with: .color(nightified(softWashes[Int(hash % 5)], sample: sample).opacity(0.45))
                        )
                    }
                    if band != .province {
                        var furrows = Path()
                        let alongX = (hash >> 2) % 3 != 0
                        let pitch: CGFloat = 1.6 + CGFloat((hash >> 6) % 3) * 0.55
                        var offset = pitch
                        while offset < (alongX ? rect.height : rect.width) - 0.5 {
                            if alongX {
                                furrows.move(to: IsoProjection.project(rect.minX + chamfer * 0.7, rect.minY + offset, 0.005))
                                furrows.addLine(to: IsoProjection.project(rect.maxX - chamfer * 0.7, rect.minY + offset, 0.005))
                            } else {
                                furrows.move(to: IsoProjection.project(rect.minX + offset, rect.minY + chamfer * 0.7, 0.005))
                                furrows.addLine(to: IsoProjection.project(rect.minX + offset, rect.maxY - chamfer * 0.7, 0.005))
                            }
                            offset += pitch
                        }
                        context.stroke(furrows, with: .color(rule.opacity(lineOpacity * 0.34)), lineWidth: 0.35)
                    }
                    continue
                }
                let corners = [
                    IsoProjection.project(rect.minX, rect.minY, 0.004),
                    IsoProjection.project(rect.maxX, rect.minY, 0.004),
                    IsoProjection.project(rect.maxX, rect.maxY, 0.004),
                    IsoProjection.project(rect.minX, rect.maxY, 0.004),
                ]
                fill(context: &context, corners, color: nightified(washes[Int(hash % 5)], sample: sample).opacity(0.86))
                var furrows = Path()
                let alongX = (hash >> 2) % 3 != 0
                let pitch: CGFloat = 1.25 + CGFloat((hash >> 6) % 3) * 0.5
                var offset = pitch
                while offset < (alongX ? rect.height : rect.width) - 0.2 {
                    if alongX {
                        furrows.move(to: IsoProjection.project(rect.minX + 0.4, rect.minY + offset, 0.005))
                        furrows.addLine(to: IsoProjection.project(rect.maxX - 0.4, rect.minY + offset, 0.005))
                    } else {
                        furrows.move(to: IsoProjection.project(rect.minX + offset, rect.minY + 0.4, 0.005))
                        furrows.addLine(to: IsoProjection.project(rect.minX + offset, rect.maxY - 0.4, 0.005))
                    }
                    offset += pitch
                }
                context.stroke(furrows, with: .color(rule.opacity(lineOpacity * 0.6)), lineWidth: 0.3)
                stroke(context: &context, corners + [corners[0]], color: rule.opacity(lineOpacity), width: 0.4)
            }
            y += d + balk
            row += 1
        }
    }

    func drawBaseWorld(
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        camera: CityCamera,
        band: ZoomBand
    ) {
        context.concatenate(
            CGAffineTransform(translationX: camera.translation.width, y: camera.translation.height)
                .scaledBy(x: camera.scale, y: camera.scale)
        )
        let plan = CityRenderPlan(
            scape: scape,
            staticPaths: staticPaths,
            camera: camera,
            size: size,
            band: band
        )
        let lighting = CityLighting.sample(palette: sample)
        let chasm = worksChasmBounds()
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        drawDioramaBase(context: &context, sample: sample)
        if !spriteAtlas.drawTiledTexture(
            key: "ground.meadow",
            context: &context,
            in: staticPaths.ground,
            sample: sample
        ) {
            // Aerial perspective baked into the lawn itself: the far rim washes
            // toward the horizon sky while the near rim settles a half-step
            // deeper, so the diorama reads depth before any object is drawn.
            let worldBounds = staticPaths.groundWorldBounds
            let farCorner = IsoProjection.project(worldBounds.minX, worldBounds.minY)
            let nearCorner = IsoProjection.project(worldBounds.maxX, worldBounds.maxY)
            let horizonWash = Self.mixed(sample.skyHorizon, sample.skyTop, 0.3)
            let farGround = Self.mixed(CalmCityStyle.ground, horizonWash, 0.34)
            let nearGround = Self.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.06)
            context.fill(
                staticPaths.ground,
                with: .linearGradient(
                    Gradient(colors: [
                        nightified(farGround, sample: sample, attenuation: 0.85),
                        nightified(nearGround, sample: sample),
                    ]),
                    startPoint: farCorner,
                    endPoint: nearCorner
                )
            )
        }
        drawFieldParcels(context: &context, sample: sample, band: band, chasm: chasm)
        drawWildflowerDrifts(context: &context, sample: sample, chasm: chasm)
        drawHills(context: &context, sample: sample, visibleRect: plan.visibleRect, chasm: chasm)
        drawMountains(context: &context, sample: sample, visibleRect: plan.visibleRect)

        let hasBridgeSprite = spriteAtlas.hasSprite(key: "prop.bridge")
        if hasBridgeSprite || pixelArtActive {
            drawMainlandRoads(context: &context, sample: sample, chasm: chasm, cleanBridgeApproach: hasBridgeSprite)
            drawWater(context: &context, sample: sample, band: band)
            drawBridge(context: &context, sample: sample, roadFill: nightified(CalmCityStyle.road, sample: sample))
        } else {
            drawWater(context: &context, sample: sample, band: band)
            drawMainlandRoads(context: &context, sample: sample, chasm: chasm, cleanBridgeApproach: false)
            drawBridge(context: &context, sample: sample, roadFill: nightified(CalmCityStyle.road, sample: sample))
        }
        drawCityDetail(context: &context, staticPaths: staticPaths, plan: plan, sample: sample, chasm: chasm)
        if band != .province {
            drawStreetLampPools(
                context: &context,
                visibleRect: plan.visibleRect,
                lighting: lighting,
                multiplier: band == .street ? 1 : 0.7,
                chasm: chasm
            )
        }
        if let chasm {
            drawWorksSkyChasm(context: &context, chasm: chasm, sample: sample, band: band)
        }
        drawWorldGroundShadows(context: &context, plan: plan, sample: sample, chasm: chasm)
    }

    /// Layer 0 holds only the ground: every vertical object (buildings,
    /// civic islands, trees, lamps, props, parked cars, golem masses)
    /// paints in the per-frame depth pass. Their ground shadows and contact
    /// patches stay here, under everything that stands.
    private func drawWorldGroundShadows(
        context: inout GraphicsContext,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        chasm: CGRect?
    ) {
        let forestCullRect = plan.visibleRect.insetBy(dx: -24, dy: -24)
        for tree in staticPaths.forest + Self.riverIslandTrees {
            if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).contains(CGPoint(x: tree.x, y: tree.y)) { continue }
            guard forestCullRect.contains(IsoProjection.project(tree.x, tree.y, 0)) else { continue }
            drawTreeShadow(context: &context, tree: tree, sample: sample)
        }
        for plot in plan.visiblePlots where plot.isCivic && civicIslandSpriteKey(for: plot) != nil {
            let floatZ = civicIslandFloatZ(for: plot)
            let groundCenter = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, 0.02)
            let shadowScale = max(0.84, 1.0 - (floatZ - 1.3) * 0.08)
            let shadowRX = max(8, plot.w * 2.4 * shadowScale)
            let shadowRY = max(4, plot.d * 1.3 * shadowScale)
            context.fill(
                Path(ellipseIn: CGRect(
                    x: groundCenter.x - shadowRX,
                    y: groundCenter.y - shadowRY,
                    width: shadowRX * 2,
                    height: shadowRY * 2
                )),
                with: .color(CalmCityStyle.ink.color.opacity(0.22))
            )
        }
        let titan = sleepingTitanGeometry()
        if !hasTitanSprite && plan.visibleRect.intersects(titan.renderBounds) {
            drawTitanContacts(context: &context, geometry: titan)
        }
    }

    private func drawMainlandRoads(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        chasm: CGRect?,
        cleanBridgeApproach: Bool
    ) {
        let roadFill = nightified(CalmCityStyle.road, sample: sample)
        let hasGravel = spriteAtlas.hasSprite(key: "ground.gravel")
        let pixelArtActive = hasGravel || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        var combinedRoad = Path()
        for road in staticPaths.roads {
            if chasm != nil && road.isCivicEntry { continue }
            if cleanBridgeApproach && road.isNorthRiverCrossing { continue }
            if hasGravel || pixelArtActive {
                combinedRoad.addPath(road.fill)
            } else {
                context.fill(road.fill, with: .color(roadFill))
            }
        }
        if cleanBridgeApproach {
            // Route north-bank avenue cleanly along dry land to the bridge's north abutment (78, 70)
            let approach: [(CGFloat, CGFloat)] = [(60, 60), (60, 67), (78, 67), (78, 74)]
            let halfWidth: CGFloat = 3.0
            for pair in zip(approach, approach.dropFirst()) {
                let dx = pair.1.0 - pair.0.0, dy = pair.1.1 - pair.0.1
                let length = max(1, hypot(dx, dy))
                let nx = -dy / length * halfWidth, ny = dx / length * halfWidth
                let points = [
                    (pair.0.0 + nx, pair.0.1 + ny),
                    (pair.1.0 + nx, pair.1.1 + ny),
                    (pair.1.0 - nx, pair.1.1 - ny),
                    (pair.0.0 - nx, pair.0.1 - ny),
                ].map { IsoProjection.project($0.0, $0.1) }
                var strip = Path()
                strip.addLines(points)
                strip.closeSubpath()
                combinedRoad.addPath(strip)
            }
        }
        if pixelArtActive && !combinedRoad.isEmpty {
            let mossyShoulder = nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.ground, 0.42), sample: sample)
            context.stroke(
                combinedRoad,
                with: .color(mossyShoulder.opacity(0.65)),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .square, lineJoin: .miter)
            )
            if !spriteAtlas.drawTiledTexture(
                key: "ground.gravel",
                context: &context,
                in: combinedRoad,
                sample: sample
            ) {
                context.fill(combinedRoad, with: .color(roadFill))
            }
        }
    }

    private func drawBridge(context: inout GraphicsContext, sample: CityPalette.Sample, roadFill: Color) {
        let deck = scape.bridgeDeck
        if spriteAtlas.hasSprite(key: "prop.bridge") {
            let bridgeCenter = IsoProjection.project(78, 81.2, 0.05)
            if spriteAtlas.drawStaticSprite(
                key: "prop.bridge",
                context: &context,
                at: bridgeCenter,
                sample: sample,
                litFraction: sample.night > 0.2 ? 1.0 : 0.35,
                scaleMultiplier: 1.50,
                flipX: true
            ) {
                return
            }
        }
        let bridgeCenter = IsoProjection.project(
            (deck.min.0 + deck.max.0) / 2,
            (deck.min.1 + deck.max.1) / 2,
            0.05
        )
        if !spriteAtlas.drawStaticSprite(
            key: "prop.bridge",
            context: &context,
            at: bridgeCenter,
            sample: sample,
            litFraction: sample.night > 0.2 ? 1.0 : 0.35,
            flipX: true
        ) {
            context.fill(staticPaths.bridgeTop, with: .color(nightified(CalmCityStyle.paper, sample: sample)))
            context.fill(staticPaths.bridgeSoutheast, with: .color(roadFill))
            context.fill(staticPaths.bridgeSouthwest, with: .color(roadFill))
        }
    }

    private func drawWorksSkyChasm(
        context: inout GraphicsContext,
        chasm: CGRect,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        let nw = IsoProjection.project(chasm.minX, chasm.minY, 0)
        let ne = IsoProjection.project(chasm.maxX, chasm.minY, 0)
        let se = IsoProjection.project(chasm.maxX, chasm.maxY, 0)
        let sw = IsoProjection.project(chasm.minX, chasm.maxY, 0)
        var chasmPath = Path()
        chasmPath.addLines([nw, ne, se, sw])
        chasmPath.closeSubpath()

        // 1. Recessed sky-chasm basin (lighter than island rock undersides at night)
        let dayChasmTop = Self.mixed(sample.skyTop, CalmCityStyle.water, 0.22)
        let dayChasmBottom = Self.mixed(sample.skyHorizon, CalmCityStyle.skyTop, 0.52)
        let nightChasmTop = RGB(r: 44, g: 60, b: 106)
        let nightChasmBottom = RGB(r: 62, g: 82, b: 134)
        let chasmTop = Self.mixed(dayChasmTop, nightChasmTop, sample.night).color
        let chasmBottom = Self.mixed(dayChasmBottom, nightChasmBottom, sample.night).color
        context.fill(
            chasmPath,
            with: .linearGradient(
                Gradient(colors: [chasmTop, chasmBottom]),
                startPoint: nw,
                endPoint: se
            )
        )

        // 2. Interior stepped cut-limestone cliff rim & bedrock walls (north & west faces)
        var chasmClip = context
        chasmClip.clip(to: chasmPath)
        let fz = IsoProjection.fz
        let corniceH = 0.65 * fz
        let ashlarH = 2.1 * fz
        let cliffBottom = 5.4 * fz

        func wallQuad(_ a: CGPoint, _ b: CGPoint, _ top: CGFloat, _ bottom: CGFloat) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: a.x, y: a.y + top))
            p.addLine(to: CGPoint(x: b.x, y: b.y + top))
            p.addLine(to: CGPoint(x: b.x, y: b.y + bottom))
            p.addLine(to: CGPoint(x: a.x, y: a.y + bottom))
            p.closeSubpath()
            return p
        }

        for (faceIdx, (a, b, shade)) in [(nw, ne, 0.0), (nw, sw, 0.16)].enumerated() {
            let cornice = Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.ink, shade * 0.7)
            let ashlar = Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.soilDeep, 0.25 + shade)
            let rockUpper = Self.mixed(RGB(r: 86, g: 92, b: 112), CalmCityStyle.ink, shade)
            let rockLower = Self.mixed(RGB(r: 62, g: 68, b: 88), CalmCityStyle.ink, shade)

            chasmClip.fill(wallQuad(a, b, ashlarH, cliffBottom * 0.72), with: .color(nightified(rockUpper, sample: sample)))
            chasmClip.fill(wallQuad(a, b, cliffBottom * 0.72, cliffBottom), with: .color(nightified(rockLower, sample: sample)))
            chasmClip.fill(wallQuad(a, b, corniceH, ashlarH), with: .color(nightified(ashlar, sample: sample)))
            chasmClip.fill(wallQuad(a, b, 0, corniceH), with: .color(nightified(cornice, sample: sample)))

            let blocks = 18
            for idx in 0..<blocks {
                let bh = UInt(bitPattern: Self.byteHash("chasm-wall-\(faceIdx)-\(idx)"))
                let t0 = CGFloat(idx) / CGFloat(blocks)
                let t1 = CGFloat(idx + 1) / CGFloat(blocks)
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if bh % 3 == 0 {
                    chasmClip.fill(
                        wallQuad(p0, p1, ashlarH, cliffBottom - CGFloat(bh % 4) * 2.5),
                        with: .color(nightified(Self.mixed(rockUpper, CalmCityStyle.ink, 0.22), sample: sample))
                    )
                }
                if bh % 4 == 1 {
                    chasmClip.fill(
                        wallQuad(p0, p1, corniceH, corniceH + 2.4),
                        with: .color(nightified(CalmCityStyle.leafDeep, sample: sample))
                    )
                }
            }
            stroke(
                context: &chasmClip,
                [CGPoint(x: a.x, y: a.y + corniceH), CGPoint(x: b.x, y: b.y + corniceH)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.35),
                width: 0.7
            )
            stroke(
                context: &chasmClip,
                [CGPoint(x: a.x, y: a.y + ashlarH), CGPoint(x: b.x, y: b.y + ashlarH)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.45),
                width: 0.8
            )
        }
        stroke(
            context: &chasmClip,
            [nw, CGPoint(x: nw.x, y: nw.y + cliffBottom)],
            color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.55),
            width: 1.2
        )

        // 3. Layered stepped-pixel chasm mist / cloud-sea banks underneath the Sky Islands
        let mistKeys = ["chasm.mist.0", "chasm.mist.1"].filter { spriteAtlas.hasSprite(key: $0) }
        if !mistKeys.isEmpty {
            let cols = 4
            let rows = 3
            for r in 0..<rows {
                for c in 0..<cols {
                    let mh = UInt(bitPattern: Self.byteHash("chasm-mist-\(r)-\(c)"))
                    let mx = chasm.minX + chasm.width * (CGFloat(c) + 0.5 + (CGFloat(mh % 41) / 41 - 0.5) * 0.35) / CGFloat(cols)
                    let my = chasm.minY + chasm.height * (CGFloat(r) + 0.55 + (CGFloat((mh >> 6) % 41) / 41 - 0.5) * 0.30) / CGFloat(rows)
                    let key = mistKeys[Int(mh % UInt(mistKeys.count))]
                    _ = spriteAtlas.drawStaticSprite(
                        key: key,
                        context: &chasmClip,
                        at: IsoProjection.project(mx, my, -0.6),
                        sample: sample,
                        litFraction: 0.15,
                        opacity: 0.74 - 0.32 * sample.night,
                        scaleMultiplier: 1.05 + CGFloat((mh >> 12) % 5) * 0.10,
                        flipX: (mh >> 16) % 2 == 1
                    )
                }
            }
        } else {
            // Soft layered pixel cloud-sea fallback underneath the Sky Islands
            let cloudShadow = Self.mixed(sample.skyTop, CalmCityStyle.lavender, 0.45)
            let cloudBody = Self.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.45)
            let cloudHighlight = Self.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.15)
            let nightFade = 1.0 - 0.48 * sample.night

            let veilColor = Self.mixed(dayChasmBottom, cloudBody, 0.50)
            chasmClip.fill(
                chasmPath,
                with: .linearGradient(
                    Gradient(colors: [
                        veilColor.color.opacity(0.06),
                        nightified(veilColor, sample: sample, attenuation: 0.45).opacity(0.38 * nightFade),
                    ]),
                    startPoint: nw,
                    endPoint: se
                )
            )

            let bankRows = 3
            let bankCols = 3
            let px: CGFloat = 2.0
            func snap(_ v: CGFloat) -> CGFloat { (v / px).rounded() * px }
            for r in 0..<bankRows {
                for c in 0..<bankCols {
                    let bh = UInt(bitPattern: Self.byteHash("chasm-cloud-bank-\(r)-\(c)"))
                    let wx = chasm.minX + chasm.width * (CGFloat(c) + 0.5 + (CGFloat(bh % 47) / 47 - 0.5) * 0.46) / CGFloat(bankCols)
                    let wy = chasm.minY + chasm.height * (0.28 + 0.64 * (CGFloat(r) + 0.4 + (CGFloat((bh >> 7) % 43) / 43 - 0.5) * 0.36) / CGFloat(bankRows))
                    let origin = IsoProjection.project(wx, wy, -0.5)
                    let puffCount = 3 + Int((bh >> 11) % 3)
                    var shadowPath = Path()
                    var bodyPath = Path()
                    var hiPath = Path()
                    for p in 0..<puffCount {
                        let ph = UInt(bitPattern: Self.byteHash("chasm-puff-\(r)-\(c)-\(p)"))
                        let lobeDX = snap((CGFloat(ph % 41) / 41 - 0.5) * 64.0)
                        let lobeDY = snap((CGFloat((ph >> 6) % 29) / 29 - 0.5) * 14.0)
                        let rx = snap(18.0 + CGFloat((ph >> 12) % 5) * 5.0)
                        let ry = snap(5.0 + CGFloat((ph >> 15) % 3) * 2.0)
                        var yOff: CGFloat = -ry
                        while yOff <= ry {
                            let norm = max(-1.0, min(1.0, yOff / ry))
                            let halfW = snap(rx * sqrt(max(0.0, 1.0 - norm * norm)))
                            if halfW >= px {
                                let rowX = snap(origin.x + lobeDX) - halfW
                                let rowY = snap(origin.y + lobeDY + yOff)
                                let rowW = halfW * 2
                                bodyPath.addRect(CGRect(x: rowX, y: rowY, width: rowW, height: px))
                                if yOff >= ry * 0.25 {
                                    shadowPath.addRect(CGRect(x: rowX + px, y: rowY + px, width: rowW, height: px))
                                } else if yOff <= -ry * 0.45 {
                                    hiPath.addRect(CGRect(x: rowX + px, y: rowY, width: max(px, rowW - px * 2), height: px))
                                }
                            }
                            yOff += px
                        }
                    }
                    chasmClip.fill(shadowPath, with: .color(nightified(cloudShadow, sample: sample, attenuation: 0.48).opacity(0.32 * nightFade)))
                    chasmClip.fill(bodyPath, with: .color(nightified(cloudBody, sample: sample, attenuation: 0.42).opacity(0.42 * nightFade)))
                    chasmClip.fill(hiPath, with: .color(nightified(cloudHighlight, sample: sample, attenuation: 0.36).opacity(0.36 * nightFade)))
                }
            }
        }

        // 4. Stone landing terrace cleanly meeting the WORKS gate outside the chasm coping
        if let gate = scape.worksGate {
            let landing = CGRect(
                x: min(gate.x - 2.2, chasm.minX),
                y: gate.y - 2.0,
                width: max(3.5, (chasm.minX + 5.5) - min(gate.x - 2.2, chasm.minX)),
                height: max(1.8, chasm.minY - (gate.y - 2.0))
            )
            let landingPath = Path { p in
                p.addLines([
                    IsoProjection.project(landing.minX, landing.minY, 0.04),
                    IsoProjection.project(landing.maxX, landing.minY, 0.04),
                    IsoProjection.project(landing.maxX, landing.maxY, 0.04),
                    IsoProjection.project(landing.minX, landing.maxY, 0.04),
                ])
                p.closeSubpath()
            }
            if !spriteAtlas.drawTiledTexture(
                key: "ground.plaza",
                context: &context,
                in: landingPath,
                sample: sample
            ) {
                context.fill(landingPath, with: .color(nightified(DistrictStyle.Civic.plazaTop, sample: sample)))
            }
            context.stroke(
                landingPath,
                with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.24)),
                lineWidth: 0.9
            )
        }

        let copingTone = nightified(DistrictStyle.Civic.limestone, sample: sample)
        let copingInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.45)
        context.stroke(chasmPath, with: .color(copingInk), style: StrokeStyle(lineWidth: 4.8, lineJoin: .miter))
        context.stroke(chasmPath, with: .color(copingTone), style: StrokeStyle(lineWidth: 3.2, lineJoin: .miter))

        // Stone overlook balustrade along North (minY) and East (maxX) borders
        let postSpacing: CGFloat = 4.0
        let railBaseZ: CGFloat = 0.48
        let railTopZ: CGFloat = 0.72
        let northRailStart = IsoProjection.project(chasm.minX, chasm.minY, railTopZ)
        let northRailEnd = IsoProjection.project(chasm.maxX, chasm.minY, railTopZ)
        let eastRailEnd = IsoProjection.project(chasm.maxX, chasm.maxY, railTopZ)
        let railColor = nightified(DistrictStyle.Civic.trimPaper, sample: sample, attenuation: 0.88)
        let railShadow = nightified(Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.ink, 0.25), sample: sample)

        for (p0, p1) in [(northRailStart, northRailEnd), (northRailEnd, eastRailEnd)] {
            stroke(
                context: &context,
                [CGPoint(x: p0.x, y: p0.y + 1.4), CGPoint(x: p1.x, y: p1.y + 1.4)],
                color: railShadow.opacity(0.85),
                width: 1.5
            )
            stroke(context: &context, [p0, p1], color: railColor, width: 1.2)
        }

        let pillarFaces = CityPalette.faceColors(base: DistrictStyle.Civic.limestone, sample: sample, nightAttenuation: 0.92)
        let stepX = max(1, Int((chasm.width / postSpacing).rounded()))
        for i in 0...stepX {
            let px = chasm.minX + chasm.width * CGFloat(i) / CGFloat(stepX)
            box(
                context: &context,
                x: px - 0.22,
                y: chasm.minY - 0.22,
                w: 0.44,
                d: 0.44,
                h: band == .province ? 0.85 : 0.95,
                z0: 0,
                top: pillarFaces.top.color,
                se: pillarFaces.right.color,
                sw: pillarFaces.left.color,
                topStroke: copingInk
            )
            _ = railBaseZ
        }
        let stepY = max(1, Int((chasm.height / postSpacing).rounded()))
        for j in 1...stepY {
            let py = chasm.minY + chasm.height * CGFloat(j) / CGFloat(stepY)
            box(
                context: &context,
                x: chasm.maxX - 0.22,
                y: py - 0.22,
                w: 0.44,
                d: 0.44,
                h: band == .province ? 0.85 : 0.95,
                z0: 0,
                top: pillarFaces.top.color,
                se: pillarFaces.right.color,
                sw: pillarFaces.left.color,
                topStroke: copingInk
            )
        }
    }

    nonisolated static func parkedCarID(_ car: CityPlacementPlan.ParkedCar) -> String {
        "parked-\(car.plotID)-\(car.hash)"
    }

    /// Drain and recovery rings spread across the ground from the plot:
    /// amber for a drain, emerald for a recovery.
    private func drawDirectorGroundEvents(
        context: inout GraphicsContext,
        director: CityDirector,
        date: Date,
        sample: CityPalette.Sample
    ) {
        let plotsByID = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, $0) })
        for (plotID, ring) in director.statusRingsByPlot.sorted(by: { $0.key < $1.key }) {
            guard let plot = plotsByID[plotID],
                  let progress = CityDirector.eventProgress(since: ring.start, duration: CityDirector.statusRingDuration, at: date)
            else { continue }
            let status: StatusRing = ring.drained ? .amber : .emerald
            let waves = reduceMotion ? [0.55] : [progress, progress - 0.3].filter { $0 > 0 }
            for wave in waves {
                let grow = 1 + 6 * CGFloat(wave)
                let corners = [
                    IsoProjection.project(plot.x - grow, plot.y - grow, 0.72),
                    IsoProjection.project(plot.x + plot.w + grow, plot.y - grow, 0.72),
                    IsoProjection.project(plot.x + plot.w + grow, plot.y + plot.d + grow, 0.72),
                    IsoProjection.project(plot.x - grow, plot.y + plot.d + grow, 0.72),
                ]
                var path = Path()
                path.addLines(corners)
                path.closeSubpath()
                let fade = reduceMotion ? 0.6 : (1 - wave)
                context.stroke(path, with: .color(status.pigment.color.opacity(0.85 * fade)), lineWidth: 1.6)
                context.fill(path, with: .color(status.pigment.color.opacity(0.10 * fade)))
            }
            CityWeatherFX.drawStatusRingPulse(
                context: &context,
                at: IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, 0.72),
                progress: reduceMotion ? 0.55 : progress,
                color: status
            )
        }
    }

    /// Job starts (pad dust + flare), clicked buildings (load pulse),
    /// shaken trees (leaf burst) and honking cars (headlight flash).
    private func enqueueDirectorEvents(
        queue: inout CityLiveQueue,
        director: CityDirector,
        date: Date,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        let plotsByID = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, $0) })
        for (plotID, start) in director.arrivalsByPlot.sorted(by: { $0.key < $1.key }) {
            guard let plot = plotsByID[plotID], !plot.isCivic,
                  let progress = CityDirector.eventProgress(since: start, duration: CityDirector.arrivalDuration, at: date)
            else { continue }
            let p = reduceMotion ? 0.35 : progress
            let fx = plot.x + plot.w * 0.5, fy = plot.y + plot.d
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "arrival-\(plotID)",
                    layer: .world,
                    anchor: CityWorldAnchor(x: fx, y: fy, z: 0.7),
                    sortKey: IsoProjection.sortKey(x: fx, y: fy),
                    box: CityWorldBox(x: plot.x, y: fy, w: plot.w, d: 0.8, z0: 0, z1: 1.6)
                )
            ) { ctx in
                // Dust kicked up along the pad's front edge, plus the
                // entrance flare climbing the door.
                for i in 0..<3 {
                    let along = (CGFloat(i) + 0.5) / 3
                    CityWeatherFX.drawArrivalDust(
                        context: &ctx,
                        at: IsoProjection.project(plot.x + plot.w * along, fy + 0.3, 0.7),
                        progress: p
                    )
                }
                CityWeatherFX.drawEntranceFlare(
                    context: &ctx,
                    at: IsoProjection.project(fx, fy + 0.2, 0.7),
                    progress: p
                )
            }
        }
        for (plotID, start) in director.plotPulseByPlot.sorted(by: { $0.key < $1.key }) {
            guard let plot = plotsByID[plotID],
                  let progress = CityDirector.eventProgress(since: start, duration: CityDirector.plotPulseDuration, at: date)
            else { continue }
            let p = reduceMotion ? 0.3 : progress
            let load = plot.isCivic
                ? Double(plot.cpuBucket ?? 0) / 4
                : Double(plot.node.allocatedGPUCount) / Double(max(1, plot.node.totalGPUCount))
            let height = 0.7 + CGFloat(p) * (3 + 16 * CGFloat(load))
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "pulse-\(plotID)",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: plot.x, y: plot.y, z: height),
                    sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d)
                )
            ) { ctx in
                // A ring climbs the tower to the node's current load.
                CityWeatherFX.drawLoadPulse(
                    context: &ctx,
                    footprintCorners: [
                        IsoProjection.project(plot.x, plot.y, height),
                        IsoProjection.project(plot.x + plot.w, plot.y, height),
                        IsoProjection.project(plot.x + plot.w, plot.y + plot.d, height),
                        IsoProjection.project(plot.x, plot.y + plot.d, height),
                    ],
                    progress: p
                )
            }
        }
        for (index, burst) in director.leafBursts.enumerated() {
            guard let progress = CityDirector.eventProgress(since: burst.start, duration: CityDirector.leafBurstDuration, at: date) else { continue }
            let p = reduceMotion ? 0.4 : progress
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "leaves-\(index)",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: burst.x, y: burst.y, z: burst.z),
                    sortKey: IsoProjection.sortKey(x: burst.x, y: burst.y)
                )
            ) { ctx in
                CityWeatherFX.drawLeafBurst(
                    context: &ctx,
                    at: IsoProjection.project(burst.x, burst.y, burst.z),
                    progress: p,
                    petals: index.isMultiple(of: 2)
                )
            }
        }
        if !director.carHonks.isEmpty {
            for car in staticPaths.placement.parkedCars {
                guard let start = director.carHonks[Self.parkedCarID(car)],
                      let progress = CityDirector.eventProgress(since: start, duration: CityDirector.carHonkDuration, at: date)
                else { continue }
                let p = reduceMotion ? 0.3 : progress
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "honk-\(Self.parkedCarID(car))",
                        layer: .aerial,
                        anchor: CityWorldAnchor(x: car.x, y: car.y, z: 0.6),
                        sortKey: IsoProjection.sortKey(x: car.x, y: car.y)
                    )
                ) { ctx in
                    // Headlights point down-right along +x in screen space.
                    CityWeatherFX.drawHeadlightFlash(
                        context: &ctx,
                        at: IsoProjection.project(car.x + 0.9, car.y + 0.2, 0.4),
                        headingRadians: atan2(Double(IsoProjection.fy), Double(IsoProjection.s)),
                        progress: p
                    )
                    CityWeatherFX.drawHornSpark(
                        context: &ctx,
                        at: IsoProjection.project(car.x, car.y, 1.2),
                        progress: p
                    )
                }
            }
        }
    }

    // MARK: Cluster mood

    /// Ground decals of the weather: cloud shadows always drift; surge and
    /// storm add puddle ripples on sidewalks and plazas.
    private func drawMoodGround(
        context: inout GraphicsContext,
        mood: ClusterMood,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        time: TimeInterval
    ) {
        let shadows = CityWeatherFX.cloudShadows(
            time: time,
            tier: mood.tier,
            wind: mood.wind,
            worldBounds: staticPaths.groundWorldBounds
        )
        CityWeatherFX.drawCloudShadows(shadows, in: &context, sample: sample)
        guard mood.tier >= .surge else { return }
        let visible = plan.visibleRect.insetBy(dx: -12, dy: -12)
        var anchors: [CGPoint] = []
        for plot in plan.visiblePlots where !plot.isCivic {
            for corner in [(plot.x - 0.6, plot.y + plot.d + 0.6), (plot.x + plot.w + 0.6, plot.y + plot.d * 0.5)] {
                if visible.contains(IsoProjection.project(corner.0, corner.1, 0)) {
                    anchors.append(CGPoint(x: corner.0, y: corner.1))
                }
            }
        }
        let ripples = CityWeatherFX.puddleRipples(
            time: time,
            anchors: anchors,
            intensity: mood.tier == .storm ? 1.0 : 0.5
        )
        CityWeatherFX.drawPuddleRipples(ripples, in: &context, sample: sample)
    }

    /// Per-node mood: own-job beacons, hot steam and dome arcs, drained
    /// hazard sites, and sky-island crystals with data packets streaming
    /// down to busy towers.
    private func enqueueNodeMoodFX(
        queue: inout CityLiveQueue,
        mood: ClusterMood,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        time: TimeInterval,
        band: ZoomBand
    ) {
        var islandTops: [(plot: CityPlot, top: CGPoint, load: Double)] = []
        for plot in plan.visiblePlots {
            if plot.isCivic {
                guard civicIslandSpriteKey(for: plot) != nil else { continue }
                let load = mood.cpuLoadByPlotID[plot.id] ?? 0
                let floatZ = civicIslandFloatZ(for: plot)
                let cx = plot.x + plot.w * 0.5
                let cy = plot.y + plot.d * 0.5
                islandTops.append((plot, IsoProjection.project(cx, cy, floatZ + 2.4), load))
                let crystalX = plot.x + plot.w - 1.2
                let crystalY = plot.y + plot.d - 1.2
                queue.add(
                    box: .around(x: crystalX, y: crystalY, radius: 0.4, z0: floatZ + 1.0, z1: floatZ + 2.6),
                    screenBounds: nil,
                    priority: plot.x + plot.y + 0.05
                ) { ctx in
                    CityWeatherFX.drawIslandCrystalGlow(
                        context: &ctx,
                        at: IsoProjection.project(crystalX, crystalY, floatZ + 1.4),
                        load: load,
                        time: time
                    )
                }
                continue
            }
            guard let node = mood.nodesByPlotID[plot.id],
                  node.hasOwnJob || node.isHot || node.isDrained || node.hasDome
            else { continue }
            let towers = visiblePavilions(for: plot)
            guard let tower = towers.max(by: { $0.h < $1.h }) else { continue }
            let height = min(tower.h, Self.maxBuildingWorldHeight)
            let roofZ = 0.7 + height + 1.4
            let tx = plot.x + tower.ox + tower.bw * 0.5
            let ty = plot.y + tower.oy + tower.bd * 0.5
            let roof = IsoProjection.project(tx, ty, 0.7 + height + 0.5)
            // Sits on the tower's roof: z-separated from the tower below,
            // and its footprint makes anything in front of the tower front
            // of the FX too.
            queue.add(
                box: CityWorldBox(x: plot.x + tower.ox, y: plot.y + tower.oy, w: tower.bw, d: tower.bd, z0: roofZ, z1: roofZ + 4),
                screenBounds: nil,
                priority: plot.x + plot.y + 0.1
            ) { [self] ctx in
                if node.isDrained {
                    for index in 0..<4 {
                        let along = 0.2 + 0.2 * CGFloat(index)
                        CityWeatherFX.drawWindowFlicker(
                            context: &ctx,
                            at: IsoProjection.project(
                                plot.x + tower.ox + tower.bw * along,
                                plot.y + tower.oy + tower.bd,
                                0.7 + height * (0.35 + 0.12 * CGFloat(index % 2))
                            ),
                            time: time + Double(index) * 0.37,
                            sample: sample,
                            reduceMotion: reduceMotion
                        )
                    }
                    CityWeatherFX.drawGreySmoke(context: &ctx, at: roof, time: time, reduceMotion: reduceMotion)
                }
                if node.isHot {
                    CityWeatherFX.drawSteamPlume(
                        context: &ctx,
                        atlas: spriteAtlas,
                        at: roof,
                        time: time,
                        wind: mood.wind,
                        sample: sample,
                        reduceMotion: reduceMotion
                    )
                }
                if node.hasDome && (node.isHot || node.load >= 0.5) {
                    CityWeatherFX.drawDomeArcs(
                        context: &ctx,
                        center: CGPoint(x: roof.x, y: roof.y - 4),
                        radius: band == .province ? 14 : 22,
                        time: time
                    )
                }
                if node.hasOwnJob {
                    CityWeatherFX.drawOwnBeacon(
                        context: &ctx,
                        roofTop: CGPoint(x: roof.x, y: roof.y - 6),
                        time: time,
                        sample: sample,
                        reduceMotion: reduceMotion
                    )
                }
            }
            if node.isDrained {
                // Barricade and cones on the pad's front edge.
                let hx = plot.x + plot.w * 0.5
                let hy = plot.y + plot.d + 0.3
                queue.add(
                    box: .around(x: hx, y: hy, radius: 0.9, z0: 0, z1: 1.6),
                    screenBounds: nil,
                    priority: hx + hy
                ) { [self] ctx in
                    CityWeatherFX.drawHazardSite(
                        context: &ctx,
                        atlas: spriteAtlas,
                        at: IsoProjection.project(hx, hy, 0.72),
                        time: time,
                        sample: sample,
                        reduceMotion: reduceMotion
                    )
                }
            }
        }
        // Data packets arc from the nearest sky island to each busy tower.
        guard !islandTops.isEmpty else { return }
        var streams = 0
        for plotID in mood.activePlotIDs {
            guard streams < 8,
                  let node = mood.nodesByPlotID[plotID],
                  let plot = plan.visiblePlots.first(where: { $0.id == plotID }),
                  let tower = visiblePavilions(for: plot).max(by: { $0.h < $1.h })
            else { continue }
            let target = IsoProjection.project(
                plot.x + tower.ox + tower.bw * 0.5,
                plot.y + tower.oy + tower.bd * 0.5,
                0.7 + min(tower.h, Self.maxBuildingWorldHeight) + 0.6
            )
            guard let island = islandTops.min(by: {
                hypot($0.top.x - target.x, $0.top.y - target.y) < hypot($1.top.x - target.x, $1.top.y - target.y)
            }) else { continue }
            streams += 1
            let hue = node.hasOwnJob ? CalmCityStyle.marigold : CalmCityStyle.water
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "data-packets-\(plotID)",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: plot.x, y: plot.y, z: 24),
                    sortKey: IsoProjection.sortKey(x: plot.x, y: plot.y)
                )
            ) { ctx in
                CityWeatherFX.drawDataPacketStream(
                    context: &ctx,
                    from: island.top,
                    to: target,
                    time: time,
                    intensity: max(0.25, node.load),
                    hue: hue
                )
            }
        }
    }

    /// `landmark.kaiju` manifest geometry: 18 world units tall, frames
    /// 104×101.5 px, anchored at (0.5, 0.94).
    private static let kaijuSpriteWorldHeight: CGFloat = 18
    private static let kaijuSpriteAspect: CGFloat = 104 / 101.5
    /// Painted back plates, head to tail, as frame fractions (facing right).
    private static let kaijuPlateFractions: [CGPoint] = [
        CGPoint(x: 0.62, y: 0.07), CGPoint(x: 0.53, y: 0.05), CGPoint(x: 0.43, y: 0.10),
        CGPoint(x: 0.35, y: 0.22), CGPoint(x: 0.31, y: 0.35), CGPoint(x: 0.27, y: 0.56),
        CGPoint(x: 0.24, y: 0.70), CGPoint(x: 0.13, y: 0.72),
    ]

    /// Kaiju energy: stomp dust, cyan dorsal plates scaled by load, and an
    /// atomic beam with a roar shockwave at ≥ 85% load or on click.
    private func drawKaijuMoodFX(
        context: inout GraphicsContext,
        pose: CityWhimsy.KaijuPose,
        load: Double,
        roarProgress: Double?,
        time: TimeInterval
    ) {
        let bounds = CityCreatureGeometry.kaijuProjectedBounds(for: pose)
        guard !bounds.isNull, bounds.width > 1 else { return }
        let facing: CGFloat = pose.heading >= 0 ? 1 : -1
        let ground = IsoProjection.project(pose.x, pose.y, 0.05)
        // Stride dust: one puff per footfall, two footfalls per cycle.
        let footfall = Double(pose.step * 2).truncatingRemainder(dividingBy: 1)
        CityWeatherFX.drawArrivalDust(
            context: &context,
            at: CGPoint(x: ground.x + facing * (footfall < 0.5 ? 6 : -4), y: ground.y + 2),
            progress: footfall
        )
        // Dorsal plates run along the back, behind the head. With the
        // landmark sheet, follow its painted plates (fractions of the frame,
        // drawn facing right; mirrored when the sprite flips).
        let ridge: [CGPoint]
        let mouth: CGPoint
        if spriteAtlas.firstAvailableKey(["landmark.kaiju"]) != nil {
            let foot = IsoProjection.project(pose.x, pose.y, pose.bob)
            let height = Self.kaijuSpriteWorldHeight * IsoProjection.fz
            let width = height * Self.kaijuSpriteAspect
            let frame = CGRect(x: foot.x - 0.5 * width, y: foot.y - 0.94 * height, width: width, height: height)
            func place(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                CGPoint(x: frame.minX + frame.width * (facing > 0 ? u : 1 - u), y: frame.minY + frame.height * v)
            }
            ridge = Self.kaijuPlateFractions.map { place($0.x, $0.y) }
            mouth = place(0.86, 0.20)
        } else {
            ridge = (0..<6).map { index -> CGPoint in
                let u = CGFloat(index) / 5
                let x = facing > 0
                    ? bounds.minX + bounds.width * (0.30 + 0.38 * u)
                    : bounds.maxX - bounds.width * (0.30 + 0.38 * u)
                return CGPoint(x: x, y: bounds.minY + bounds.height * (0.30 - 0.12 * u * (1 - u)))
            }
            mouth = CGPoint(
                x: facing > 0 ? bounds.maxX - bounds.width * 0.08 : bounds.minX + bounds.width * 0.08,
                y: bounds.minY + bounds.height * 0.2
            )
        }
        let charged = load >= 0.85
        CityWeatherFX.drawDorsalGlow(
            context: &context,
            points: ridge,
            intensity: max(Double(pose.roar), 0.25 + 0.75 * min(1, load)),
            time: time
        )
        // At high load the beam fires on a slow cycle; a click roar fires it now.
        let cycle = time.truncatingRemainder(dividingBy: 9) / 9
        let beamProgress = roarProgress ?? (charged && (reduceMotion || cycle < 0.3) ? (reduceMotion ? 0.4 : cycle / 0.3) : nil)
        guard let beamProgress else { return }
        CityWeatherFX.drawAtomicBeam(
            context: &context,
            mouth: mouth,
            direction: CGVector(dx: facing * IsoProjection.s, dy: IsoProjection.fy * 0.6),
            length: 40 + 50 * CGFloat(min(1, beamProgress * 2)),
            time: time,
            intensity: 1 - beamProgress * 0.5
        )
        CityWeatherFX.drawRoarShockwave(context: &context, center: ground, progress: beamProgress)
    }

    /// Golem runes: glowing eyes and core, orbiting pebbles, and on a
    /// click-wink a ground ripple with hearts.
    private func enqueueGolemMoodFX(
        queue: inout CityLiveQueue,
        golemPose: CityIsometricTitanGeometry,
        spriteOffset: CGSize,
        wake: Double,
        load: Double,
        winkProgress: Double?,
        time: TimeInterval
    ) {
        let head = golemPose.head.worldBounds.offsetBy(dx: spriteOffset.width, dy: spriteOffset.height)
        let torso = golemPose.torso.worldBounds.offsetBy(dx: spriteOffset.width, dy: spriteOffset.height)
        let eye = golemPose.eyeOpen.worldBounds.offsetBy(dx: spriteOffset.width, dy: spriteOffset.height)
        let headTop = golemPose.head.baseZ + golemPose.head.height + golemPose.head.domePeak
        let torsoTop = golemPose.torso.baseZ + golemPose.torso.height
        let eyeZ = golemPose.eyeOpen.baseZ + golemPose.eyeOpen.height
        let glow = 0.35 + 0.65 * max(wake, load)
        // Runes sit on the head and torso surfaces, so the item hovers just
        // above them; anything standing in front of the golem stays in front.
        queue.add(
            box: CityWorldBox(x: head.minX, y: head.minY, w: head.width, d: head.height, z0: headTop, z1: headTop + 3),
            screenBounds: nil,
            priority: head.maxX + head.maxY + 0.1
        ) { [reduceMotion] ctx in
            CityWeatherFX.drawRuneGlow(
                context: &ctx,
                at: IsoProjection.project(eye.midX, eye.midY, eyeZ),
                radius: 5,
                intensity: winkProgress != nil ? 1 : glow
            )
            CityWeatherFX.drawRuneGlow(
                context: &ctx,
                at: IsoProjection.project(torso.midX, torso.midY, torsoTop),
                radius: 9,
                intensity: glow * 0.8
            )
            CityWeatherFX.drawRunePebbles(
                context: &ctx,
                center: IsoProjection.project(head.midX, head.midY, headTop + 0.8),
                radius: 14,
                time: reduceMotion ? 0.6 : time,
                count: 4 + Int((load * 6).rounded()),
                intensity: glow
            )
            if let winkProgress {
                CityWeatherFX.drawStatusRingPulse(
                    context: &ctx,
                    at: IsoProjection.project(torso.midX, torso.maxY + 1, 0.1),
                    progress: winkProgress,
                    color: .emerald
                )
                CityWeatherFX.drawHeartBurst(
                    context: &ctx,
                    at: IsoProjection.project(head.midX, head.midY, headTop + 1),
                    progress: winkProgress
                )
            }
        }
    }

    private static let umbrellaCanopies: [RGB] = [
        CalmCityStyle.coral, CalmCityStyle.marigold, CalmCityStyle.water, CalmCityStyle.blossom, CalmCityStyle.leaf,
    ]

    /// The walking crowd: one depth item per agent. Sprites resolve through
    /// `firstAvailableKey`; a missing sheet falls back to the voxel blob.
    private func enqueueAgents(
        queue: inout CityLiveQueue,
        frames: [CityAgentFrame],
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        date: Date
    ) {
        let visible = plan.visibleRect.insetBy(dx: -12, dy: -16)
        for frame in frames {
            let foot = IsoProjection.project(frame.x, frame.y, frame.z)
            guard visible.contains(foot) else { continue }
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "agent-\(frame.id)",
                    layer: .world,
                    anchor: CityWorldAnchor(x: frame.x, y: frame.y, z: frame.z),
                    sortKey: IsoProjection.sortKey(x: frame.x, y: frame.y),
                    box: .around(x: frame.x, y: frame.y, radius: 0.22, z0: frame.z, z1: frame.z + 1.3)
                )
            ) { [self] ctx in
                drawAgent(frame, context: &ctx, at: foot, sample: sample, date: date)
            }
        }
    }

    private func drawAgent(
        _ frame: CityAgentFrame,
        context: inout GraphicsContext,
        at foot: CGPoint,
        sample: CityPalette.Sample,
        date: Date
    ) {
        let sprite = CityAgentSystem.spriteCandidates(archetype: frame.archetype, state: frame.state, heading: frame.heading)
        let time = date.timeIntervalSinceReferenceDate
        let tempo: Double = switch frame.state {
        case .hurry: 1.7
        case .umbrellaWalk: 1.2
        case .cheer: 1.6
        default: 1.0
        }
        if frame.archetype == .corgi {
            let leap = frame.state == .cheer && !reduceMotion ? 0.55 * CGFloat(abs(sin(time * 7.5))) : 0
            let point = IsoProjection.project(frame.x, frame.y, frame.z + 0.05 + leap)
            if let key = spriteAtlas.firstAvailableKey(sprite.candidates.filter { $0.hasPrefix("prop.corgi") }),
               spriteAtlas.drawAnySprite(
                   key: key,
                   context: &context,
                   at: point,
                   flipX: sprite.flipX,
                   time: time,
                   phaseOffset: frame.animationPhase,
                   speedMultiplier: frame.speed > 0 ? 2.0 : 1.0,
                   reduceMotion: reduceMotion,
                   sample: sample,
                   litFraction: 0
               ) {
            } else {
                drawOutlinedVoxelBox(
                    context: &context, at: point, w: 0.34, d: 0.18, h: 0.2, z0: 0,
                    top: nightColor(214, 150, 84, sample: sample),
                    se: nightColor(184, 120, 64, sample: sample),
                    sw: nightColor(150, 98, 52, sample: sample),
                    ink: Self.outlineInk
                )
            }
            if let emote = frame.emote {
                drawEmoteBubble(key: emote, context: &context, at: point, aboveWorldHeight: 1.1, date: date, sample: sample, phaseSeed: frame.animationPhase)
            }
            return
        }
        let accent = frame.archetype == .own
            ? nil
            : Color(hue: frame.accentHue, saturation: 0.55, brightness: 0.86)
        let drawnKey = spriteAtlas.firstAvailableKey(sprite.candidates)
        var drewSprite = false
        if let drawnKey {
            context.fill(
                Path(ellipseIn: CGRect(x: foot.x - 0.27, y: foot.y - 0.10, width: 0.54, height: 0.20)),
                with: .color(.black.opacity(0.30))
            )
            drewSprite = spriteAtlas.drawAnySprite(
                key: drawnKey,
                context: &context,
                at: foot,
                flipX: sprite.flipX,
                time: time,
                phaseOffset: frame.animationPhase,
                speedMultiplier: tempo,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: (frame.state == .work || frame.state == .repair || frame.state == .cheer) ? 1.0 : 0.35,
                accentColor: accent
            )
        }
        if !drewSprite {
            let role: ActorRole = switch frame.archetype {
            case .own: .own
            case .courier, .worker: .agent
            case .visitor: .shopper
            default: .researcher
            }
            let action: ActorActionState = switch frame.state {
            case .walk, .umbrellaWalk, .hurry: .walk
            case .idle, .chat: .idle
            case .sit: .sit
            case .wait: .wait
            case .work, .repair: .work
            case .cheer: .cheer
            }
            let heading: CGSize = switch frame.heading {
            case .se: CGSize(width: 1, height: 0)
            case .sw: CGSize(width: 0, height: 1)
            case .ne: CGSize(width: 0, height: -1)
            case .nw: CGSize(width: -1, height: 0)
            }
            drawBlob(
                context: &context,
                at: foot,
                key: frame.id,
                heading: heading,
                date: date,
                sample: sample,
                shirtColor: accent,
                role: role,
                action: action,
                speedMultiplier: tempo
            )
        }
        if sprite.wantsUmbrellaOverlay && drawnKey != "actor.researcher.umbrella" {
            CityWeatherFX.drawPixelUmbrella(
                context: &context,
                headTop: IsoProjection.project(frame.x, frame.y, frame.z + Self.humanWorldHeight + 0.55),
                hue: Self.umbrellaCanopies[min(Self.umbrellaCanopies.count - 1, max(0, Int(frame.accentHue * Double(Self.umbrellaCanopies.count))))],
                scale: 0.55
            )
        }
        if let emote = frame.emote {
            let height: CGFloat = frame.state == .sit ? 1.55 : (frame.state == .cheer ? 2.10 : 1.85)
            drawEmoteBubble(key: emote, context: &context, at: foot, aboveWorldHeight: height, date: date, sample: sample, phaseSeed: frame.animationPhase)
        }
    }

    /// Screen-space weather above the world: rain at surge/storm, ambient
    /// motes, and storm lightning (never under Reduce Motion).
    private func drawMoodSky(
        worldContext: inout GraphicsContext,
        screenContext: inout GraphicsContext,
        size: CGSize,
        mood: ClusterMood,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        time: TimeInterval,
        cameraScale: CGFloat
    ) {
        let anchors = staticPaths.forest.lazy
            .map { CGPoint(x: $0.x, y: $0.y + 0.6) }
            .filter { plan.visibleRect.contains(IsoProjection.project($0.x, $0.y, 0)) }
            .prefix(40)
        let particles = CityWeatherFX.ambientParticles(
            time: time,
            tier: mood.tier,
            wind: mood.wind,
            sample: sample,
            anchors: Array(anchors)
        )
        // Motes keep roughly one screen size: at street zoom a world-sized
        // petal would read as a blocky decal on the canopy.
        CityWeatherFX.drawAmbientParticles(
            particles,
            in: &worldContext,
            sample: sample,
            pixelScale: min(1, 1.6 / max(0.01, cameraScale))
        )
        let overcast: Double = switch mood.tier {
        case .storm: 0.20
        case .surge: 0.07
        default: 0
        }
        if overcast > 0 {
            screenContext.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .color(CalmCityStyle.ink.color.opacity(overcast))
            )
        }
        let rain: Double = switch mood.tier {
        case .storm: 1.0
        case .surge: 0.4
        default: 0
        }
        CityWeatherFX.drawRainScreen(context: &screenContext, size: size, time: time, intensity: rain, reduceMotion: reduceMotion)
        CityWeatherFX.drawLightningScreen(
            context: &screenContext,
            size: size,
            flash: CityWeatherFX.lightningFlash(time: time, tier: mood.tier, reduceMotion: reduceMotion)
        )
    }

    nonisolated static func farTrafficDescriptor(
        for car: CityWhimsy.FarCar,
        index: Int
    ) -> CityLiveItemDescriptor {
        let x = car.x - car.dirY * 0.45
        let y = car.y + car.dirX * 0.45
        return CityLiveItemDescriptor(
            id: "far-traffic-\(index)",
            layer: .world,
            anchor: CityWorldAnchor(x: x, y: y, z: 0.15),
            sortKey: IsoProjection.sortKey(x: x, y: y),
            box: .around(x: x, y: y, radius: 0.3, z0: 0.15, z1: 0.6),
            screenBounds: nil
        )
    }

    /// A car body: 2wu long along its heading, 0.8wu wide, 0.9wu tall.
    nonisolated static func carDepthBox(x: CGFloat, y: CGFloat, alongX: Bool) -> CityWorldBox {
        alongX
            ? CityWorldBox(x: x - 1.0, y: y - 0.4, w: 2.0, d: 0.8, z0: 0, z1: 0.9)
            : CityWorldBox(x: x - 0.4, y: y - 1.0, w: 0.8, d: 2.0, z0: 0, z1: 0.9)
    }

    func drawLiveOverlay(
        context: inout GraphicsContext,
        size: CGSize,
        date: Date,
        sample: CityPalette.Sample,
        palette: AppPalette,
        camera: CityCamera,
        band: ZoomBand,
        director: CityDirector,
        refreshState: SnapshotRefreshState,
        pending: [PendingJob],
        cpuPending: [PendingJob] = [],
        hoverPoint: CGPoint?,
        hoveredPlotID: String?,
        selectedPlotID: String?,
        bubble: (plotID: String, agentID: String, text: String, shownAt: Date)?,
        construction: [String: CityDirector.DensityTransition] = [:],
        route: CityRoute? = nil
    ) {
        var overlayContext = context
        context.concatenate(
            CGAffineTransform(translationX: camera.translation.width, y: camera.translation.height)
                .scaledBy(x: camera.scale, y: camera.scale)
        )
        let plan = CityRenderPlan(
            scape: scape,
            staticPaths: staticPaths,
            camera: camera,
            size: size,
            band: band
        )
        let smokePhase = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let lighting = CityLighting.sample(palette: sample)
        let lod = CityDetailLevel(scale: camera.scale, band: band)
        // Cluster-wide vitals drive the data vignettes: titan wake, UFO scan
        // targets, kaiju energy, balloon festival, idle fireflies.
        let vitals = Self.clusterVitals(scape: scape, pendingCount: pending.count)
        let wake = reduceMotion ? director.titanWakeTarget : director.titanWake(at: date)
        var ufoMission = CityWhimsy.UFOMission()
        ufoMission.scanTarget = vitals.busiestAnchor
        ufoMission.scanIntensity = vitals.busiestJobPressure
        if vitals.pendingJobs > 0, let anchor = scape.commuterQueueAnchors(count: 1).first {
            ufoMission.queueTarget = CGPoint(x: anchor.0, y: anchor.1)
            ufoMission.queueDepth = vitals.pendingJobs
        }
        // The golem's pose is resolved once per overlay pass so the posed
        // masses, their occluders, and their capture phases all agree.
        // Under Reduce Motion the breath phase pins to mid-swell: the
        // data-dependent wake pose stays valid, idle oscillation stops,
        // and two captures 120s apart render the identical settled golem.
        let golemSeconds = date.timeIntervalSinceReferenceDate
        let golemBreath: CGFloat = reduceMotion ? 0.5 : CGFloat(0.5 + 0.5 * sin(golemSeconds * 0.9))
        let golemPose = Self.sleepingTitanGeometry(
            worldBounds: staticPaths.groundWorldBounds,
            wake: CGFloat(wake),
            breath: golemBreath
        )
        // Ambient world life: animated river sparkle and distant avenue traffic.
        let riverTempo = 1.0 + 1.2 * vitals.allocationFraction
        drawWaterShimmer(context: &context, date: date, sample: sample, speedMultiplier: riverTempo)
        let chasm = worksChasmBounds()
        // Layer 1: one depth-sorted pass for every vertical object. The
        // stationary world (buildings, civic islands, trees, lamps, props,
        // parked cars, golem masses) joins the live actors here, so nothing
        // is clipped, skipped or punched: nearer objects paint later.
        var queue = CityLiveQueue()
        // One cluster mood drives weather, node FX, wind and walkers.
        let mood = ClusterMood.build(
            scape: scape,
            identity: identity,
            telemetry: gpuTelemetry,
            pendingGPU: pending.count,
            pendingCPU: cpuPending.count,
            now: date
        )
        let fxTime = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let windSpeed = (0.55 + 2.0 * vitals.allocationFraction) * mood.windSpeedMultiplier
        drawMoodGround(context: &context, mood: mood, plan: plan, sample: sample, time: fxTime)
        enqueueNodeMoodFX(queue: &queue, mood: mood, plan: plan, sample: sample, time: fxTime, band: band)
        let agents = director.agentSystem(scape: scape, staticPaths: staticPaths)
        agents.advance(
            to: date,
            drivers: CityAgentDrivers(
                isStorm: mood.tier == .storm,
                briskness: mood.walkBriskness,
                pendingGPU: pending.count,
                pendingCPU: cpuPending.count,
                ownJobPlotIDs: mood.ownJobPlotIDs,
                activePlotIDs: mood.activePlotIDs,
                drainedPlotIDs: mood.drainedPlotIDs,
                hoistPlotIDs: construction.keys.sorted(),
                civicPlotIDs: scape.plots.filter(\.isCivic).map(\.id),
                celebrations: director.celebrationsByPlot.merging(director.plotPulseByPlot) { max($0, $1) },
                arrivals: director.arrivalsByPlot,
                reduceMotion: reduceMotion
            )
        )
        enqueueAgents(queue: &queue, frames: agents.frames, plan: plan, sample: sample, date: date)
        enqueueStaticWorld(
            queue: &queue,
            plan: plan,
            sample: sample,
            lighting: lighting,
            band: band,
            chasm: chasm,
            wind: TreeWind(date: date, speed: windSpeed),
            golemPose: golemPose
        )
        let farTrafficRadius = max(0.5, 1.0 / max(camera.scale, 0.01))
        for (index, car) in CityWhimsy.farTraffic(
            routeMetrics: scape.trafficRouteMetrics,
            date: date,
            reduceMotion: reduceMotion
        ).enumerated() {
            if isCivicRoadPoint((car.x, car.y), chasm: chasm) { continue }
            let descriptor = Self.farTrafficDescriptor(for: car, index: index)
            let point = IsoProjection.project(
                descriptor.anchor.x,
                descriptor.anchor.y,
                descriptor.anchor.z
            )
            guard plan.visibleRect
                .insetBy(dx: -farTrafficRadius, dy: -farTrafficRadius)
                .contains(point)
            else { continue }
            queue.enqueue(descriptor) { [self] ctx in
                var context = ctx
                drawFarTrafficSprite(
                    context: &context,
                    car: car,
                    sample: sample,
                    radius: farTrafficRadius,
                    band: band
                )
            }
        }

        let hasAnimatedFountain = band != .province && spriteAtlas.hasSprite(key: "prop.fountain.anim")
        let hasAnimatedHoist = spriteAtlas.hasSprite(key: "prop.hoist.anim")
        let hasCampfireAnim = spriteAtlas.hasSprite(key: "prop.campfire.anim")
        let hasWaterfallAnim = spriteAtlas.hasSprite(key: "fx.waterfall.anim")
        let hasVentAnim = band != .province && spriteAtlas.hasSprite(key: "fx.vent.anim")

        for plot in plan.visiblePlots {
            // Row 1: Construction
            if !plot.isCivic, let transition = construction[plot.id] {
                // The site's box is the union of its rising shells (plus the
                // crane and crew margin), so settled towers on the same pad
                // still separate from it on a world axis.
                let rising = Self.constructionRising(plot: plot, transition: transition)
                let site = rising.reduce(CGRect.null) { union, item in
                    union.union(CGRect(
                        x: plot.x + item.building.ox, y: plot.y + item.building.oy,
                        width: item.building.bw, height: item.building.bd
                    ))
                }
                let siteRect = site.isNull ? CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d) : site
                let siteTop = 0.7 + (rising.map(\.to).max() ?? 4) + 1.4
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "construction-\(plot.id)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: siteRect.minX, y: siteRect.minY, z: 0),
                        sortKey: IsoProjection.sortKey(x: siteRect.midX, y: siteRect.midY),
                        box: CityWorldBox(
                            x: siteRect.minX, y: siteRect.minY, w: siteRect.width, d: siteRect.height,
                            z0: 0.7, z1: siteTop
                        ),
                        screenBounds: CityWorldBox(
                            x: siteRect.minX - 1, y: siteRect.minY - 1, w: siteRect.width + 2.6, d: siteRect.height + 2,
                            z0: 0, z1: max(siteTop, 5)
                        ).projectedBounds
                    )
                ) { [self] ctx in
                    var context = ctx
                    drawConstruction(
                        context: &context,
                        plot: plot,
                        transition: transition,
                        date: date,
                        sample: sample,
                        lighting: lighting,
                        band: band,
                        speedMultiplier: 0.75 + 0.9 * vitals.allocationFraction
                    )
                }
            }

            // Animated GPU-core hoists for settled incomplete density pads
            if !plot.isCivic, hasAnimatedHoist {
                let stage = densityStage(for: plot)
                let pavilions = visiblePavilions(for: plot)
                for (bIdx, building) in pavilions.enumerated() {
                    let tierCount = max(1, building.tiers.count)
                    let visibleTiers = CityDensity.visibleTierCount(
                        revealStage: building.revealStage,
                        tierCount: tierCount,
                        stage: stage
                    )
                    guard visibleTiers < tierCount else { continue }
                    let bx = plot.x + building.ox + building.bw / 2
                    let by = plot.y + building.oy + building.bd / 2
                    let hoistPt = IsoProjection.project(bx, by, 0)
                    guard plan.visibleRect.insetBy(dx: -24, dy: -24).contains(hoistPt) else { continue }
                    let hoistScale = max(0.35, (building.bw + building.bd) / 10.0)
                    let hoistPhase = Double(abs(Self.byteHash("\(plot.id)-hoist-\(bIdx)")) % 29) * 0.22
                    let hoistSpeed = 0.75 + 0.9 * vitals.allocationFraction
                    queue.enqueue(
                        CityLiveItemDescriptor(
                            id: "pad-hoist-\(plot.id)-\(bIdx)",
                            layer: .world,
                            anchor: CityWorldAnchor(x: bx, y: by, z: 0),
                            sortKey: IsoProjection.sortKey(x: bx, y: by),
                            box: CityWorldBox(
                                x: plot.x + building.ox, y: plot.y + building.oy,
                                w: building.bw, d: building.bd, z0: 0.7, z1: 4.2
                            ),
                            screenBounds: CGRect(x: hoistPt.x - 18, y: hoistPt.y - 34, width: 36, height: 38)
                        )
                    ) { [self] ctx in
                        var context = ctx
                        _ = spriteAtlas.drawAnySprite(
                            key: "prop.hoist.anim",
                            context: &context,
                            at: hoistPt,
                            time: date.timeIntervalSinceReferenceDate,
                            phaseOffset: hoistPhase,
                            speedMultiplier: hoistSpeed,
                            reduceMotion: reduceMotion,
                            sample: sample,
                            litFraction: sample.night > 0.2 ? 0.9 : 0.45,
                            scaleMultiplier: hoistScale
                        )
                    }
                }
            }

            // Animated rooftop/pad compute exhaust vents on allocated GPU plots (anchored to a completed building)
            if hasVentAnim, !plot.isCivic, CalmCityStyle.buildingState(for: plot) == .allocated,
               let primary = completedChimneyHost(for: plot) {
                let candidateA = CGPoint(
                    x: min(plot.x + plot.w - 1.1, plot.x + primary.ox + primary.bw + 0.45),
                    y: min(plot.y + plot.d - 1.1, max(plot.y + 1.1, plot.y + primary.oy + primary.bd * 0.68))
                )
                let otherBuildings = plot.buildings.filter { $0 != primary }.map {
                    CGRect(x: plot.x + $0.ox - 0.3, y: plot.y + $0.oy - 0.3, width: $0.bw + 0.6, height: $0.bd + 0.6)
                }
                let vx: CGFloat
                let vy: CGFloat
                if !otherBuildings.contains(where: { $0.contains(candidateA) }) {
                    vx = candidateA.x
                    vy = candidateA.y
                } else {
                    vx = min(plot.x + plot.w - 1.0, plot.x + primary.ox + primary.bw * 0.78)
                    vy = min(plot.y + plot.d - 0.85, plot.y + primary.oy + primary.bd + 0.35)
                }
                let ventPt = IsoProjection.project(vx, vy, 0.72)
                if plan.visibleRect.insetBy(dx: -24, dy: -24).contains(ventPt) {
                    let telemetryUtil = gpuTelemetry.nodes[plot.node.name]?.utilizationPercent ?? 0
                    let utilFrac = telemetryUtil > 0
                        ? min(1.0, max(0.0, telemetryUtil / 100.0))
                        : CityWindows.runningJobPressure(for: plot.node)
                    let ventSpeed = 0.5 + 2.2 * utilFrac
                    let ventPhase = Double(abs(Self.byteHash("\(plot.id)-vent")) % 23) * 0.25
                    let heavyArc = utilFrac > 0.70 || (plot.mode == .lit && utilFrac > 0.55)
                    queue.enqueue(
                        CityLiveItemDescriptor(
                            id: "compute-vent-\(plot.id)",
                            layer: .world,
                            anchor: CityWorldAnchor(x: vx, y: vy, z: 0.72),
                            sortKey: IsoProjection.sortKey(x: vx, y: vy) + 0.04,
                            box: .around(x: vx, y: vy, radius: 0.3, z0: 0.72, z1: 2.6),
                            screenBounds: CGRect(x: ventPt.x - 10, y: ventPt.y - 26, width: 20, height: 28)
                        )
                    ) { [self] ctx in
                        var context = ctx
                        _ = spriteAtlas.drawAnySprite(
                            key: "fx.vent.anim",
                            context: &context,
                            at: ventPt,
                            time: date.timeIntervalSinceReferenceDate,
                            phaseOffset: ventPhase,
                            speedMultiplier: ventSpeed,
                            reduceMotion: reduceMotion,
                            sample: sample,
                            litFraction: max(0.30, utilFrac),
                            scaleMultiplier: 0.85
                        )
                        if heavyArc {
                            let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                            for arcIdx in 0..<3 {
                                let flicker = reduceMotion ? 0.85 : (0.5 + 0.5 * sin(t * (9.0 + Double(arcIdx) * 3.1) + ventPhase + Double(arcIdx)))
                                guard flicker > 0.35 else { continue }
                                let ax = ventPt.x + CGFloat((arcIdx - 1) * 4) + CGFloat(sin(t * 14.0 + Double(arcIdx))) * 1.5
                                let ay = ventPt.y - 8.5 - CGFloat(arcIdx % 2) * 2.5
                                context.fill(
                                    Path(CGRect(x: ax - 0.8, y: ay - 0.8, width: 1.6, height: 1.6)),
                                    with: .color(Color(red: 1.0, green: 0.86, blue: 0.32).opacity(0.9 * flicker))
                                )
                            }
                            let sparkSlot = !reduceMotion && ((Int(floor(t / 4.0)) + abs(Self.byteHash(plot.id))) % 4 == 0)
                            if sparkSlot {
                                drawEmoteBubble(
                                    key: "emote.spark",
                                    context: &context,
                                    at: ventPt,
                                    aboveWorldHeight: 1.5,
                                    date: date,
                                    sample: sample,
                                    scaleMultiplier: 0.85,
                                    phaseSeed: ventPhase
                                )
                            }
                        }
                    }
                }
            }
            
            
            if plot.isCivic {
                let islandKey = civicIslandSpriteKey(for: plot)
                let floatZ: CGFloat = islandKey != nil ? civicIslandFloatZ(for: plot) : 0
                enqueueCivicMachinery(
                    queue: &queue,
                    plot: plot,
                    phase: smokePhase,
                    sample: sample,
                    floatZ: floatZ,
                    onFloatingIsland: islandKey != nil
                )
                if let islandKey {
                    let midX = plot.x + plot.w / 2
                    let midY = plot.y + plot.d / 2
                    let islandEntry = spriteAtlas.entry(forKey: islandKey)
                    let scaleMult = islandEntry?.footprintWidth.map {
                        $0 > 0 ? (plot.w + plot.d) / CGFloat($0) : 1
                    } ?? 1
                    let islandW = CGFloat(islandEntry?.worldWidth ?? 27.5) * IsoProjection.s * scaleMult
                    let aspect = CGFloat(islandEntry?.pixelHeight ?? 503) / CGFloat(max(1, islandEntry?.pixelWidth ?? 616))
                    let islandH = islandW * aspect
                    let anchorPt = IsoProjection.project(midX, midY, floatZ)

                    if islandKey == "island.assembly", hasWaterfallAnim {
                        let wfPt = CGPoint(x: anchorPt.x + 0.293 * islandW, y: anchorPt.y + 0.125 * islandH)
                        if plan.visibleRect.insetBy(dx: -24, dy: -24).contains(wfPt) {
                            let wfSpeed = 1.0 + 0.35 * Double(plot.cpuBucket ?? 0)
                            let wfPhase = Double(abs(Self.byteHash("\(plot.id)-wf")) % 19) * 0.2
                            queue.enqueue(
                                CityLiveItemDescriptor(
                                    id: "island-waterfall-\(plot.id)",
                                    layer: .world,
                                    anchor: CityWorldAnchor(x: plot.x + plot.w, y: plot.y + plot.d, z: floatZ),
                                    sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.02,
                                    box: Self.islandFrontBox(plot: plot, floatZ: floatZ),
                                    screenBounds: CGRect(x: wfPt.x - 14, y: wfPt.y - 8, width: 28, height: 46)
                                )
                            ) { [self] ctx in
                                var context = ctx
                                _ = spriteAtlas.drawAnySprite(
                                    key: "fx.waterfall.anim",
                                    context: &context,
                                    at: wfPt,
                                    time: date.timeIntervalSinceReferenceDate,
                                    phaseOffset: wfPhase,
                                    speedMultiplier: wfSpeed,
                                    reduceMotion: reduceMotion,
                                    sample: sample,
                                    litFraction: 0.0,
                                    scaleMultiplier: scaleMult * 0.95
                                )
                            }
                        }
                    }

                    if band != .province, hasWaterfallAnim,
                       (plot.cpuBucket ?? 0) > 0,
                       islandKey == "island.ood" || islandKey == "island.courtyard" {
                        let runePt = CGPoint(x: anchorPt.x, y: anchorPt.y + 0.20 * islandH)
                        if plan.visibleRect.insetBy(dx: -24, dy: -24).contains(runePt) {
                            queue.enqueue(
                                CityLiveItemDescriptor(
                                    id: "island-rune-\(plot.id)",
                                    layer: .world,
                                    anchor: CityWorldAnchor(x: plot.x + plot.w, y: plot.y + plot.d, z: floatZ),
                                    sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.03,
                                    box: Self.islandFrontBox(plot: plot, floatZ: floatZ),
                                    screenBounds: CGRect(x: runePt.x - 6, y: runePt.y - 4, width: 12, height: 10)
                                )
                            ) { [self] ctx in
                                let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                                let pulse = reduceMotion ? 0.75 : (0.45 + 0.55 * sin(t * 2.8 + Double(abs(Self.byteHash(plot.id)) % 13)))
                                let glow = Color(red: 1.0, green: 0.78, blue: 0.28).opacity(0.85 * pulse)
                                for (dx, dy) in [(-4.0, -2.0), (4.0, 1.0), (0.0, 4.5)] as [(CGFloat, CGFloat)] {
                                    ctx.fill(
                                        Path(CGRect(x: runePt.x + dx - 0.8, y: runePt.y + dy - 0.8, width: 1.6, height: 1.6)),
                                        with: .color(glow)
                                    )
                                }
                            }
                        }
                    }
                }
            } else if plot.mode == .lit || plot.mode == .half,
               UInt(bitPattern: Self.byteHash("\(plot.id)-smokes")) % 2 == 0,
               let building = completedChimneyHost(for: plot) {
                let height = min(building.h, Self.maxBuildingWorldHeight)
                let crown = Self.crownHeight(for: building, tallest: building, district: CityAtlasLayout.kind(for: plot.node))
                let sx = plot.x + building.ox + building.bw * 0.28
                let sy = plot.y + building.oy + building.bd * 0.30
                enqueueSmoke(queue: &queue, id: plot.id, x: sx, y: sy, z: height + crown + 1.35,
                             period: 1 / (0.22 * 3), phase: smokePhase, sample: sample)
            }
            
            // Row 5: Activities
            if !plot.isCivic, let scene = staticPaths.placement.activities[plot.id] {
                let corgiJoyful = director.isCorgiJoyful(plotID: plot.id, at: date)
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "activity-\(plot.id)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: scene.x, y: scene.y, z: scene.z + 0.05),
                        sortKey: IsoProjection.sortKey(x: scene.x, y: scene.y),
                        box: .around(x: scene.x, y: scene.y, radius: 1.2, z0: scene.z, z1: scene.z + 1.6),
                        screenBounds: nil
                    )
                ) { [self] ctx in
                    var context = ctx
                    drawActivities(
                        context: &context,
                        plot: plot,
                        scene: scene,
                        date: date,
                        sample: sample,
                        band: band,
                        lod: lod,
                        windAllocation: vitals.allocationFraction,
                        corgiJoyful: corgiJoyful,
                        hoverPoint: hoverPoint,
                        camera: camera
                    )
                }
            }
            if !plot.isCivic, sample.night > 0.3, plot.node.jobs.isEmpty,
               plot.node.totalGPUCount > 0,
               plot.node.freeGPUCount == plot.node.totalGPUCount {
                let moteScale: CGFloat = band == .province ? 1.8 : 1
                let anchor = (x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
                let flies = CityWhimsy.fireflies(
                    plotID: plot.id,
                    anchor: anchor,
                    count: 2,
                    date: date,
                    reduceMotion: reduceMotion
                )
                for (i, fly) in flies.enumerated() {
                    let point = IsoProjection.project(fly.x, fly.y, fly.z)
                    let spriteBounds = CGRect(
                        x: point.x - 2.3 * moteScale,
                        y: point.y - 2.3 * moteScale,
                        width: 4.6 * moteScale,
                        height: 4.6 * moteScale
                    )
                    queue.enqueue(
                        CityLiveItemDescriptor(
                            id: "firefly-\(plot.id)-\(i)",
                            layer: .world,
                            anchor: CityWorldAnchor(x: fly.x, y: fly.y, z: fly.z),
                            sortKey: IsoProjection.sortKey(x: fly.x, y: fly.y),
                            screenBounds: spriteBounds
                        )
                    ) { ctx in
                        let context = ctx
                        let glowRadius: CGFloat = 2.3 * moteScale
                        context.fill(
                            Path(ellipseIn: CGRect(
                                x: point.x - glowRadius,
                                y: point.y - glowRadius,
                                width: glowRadius * 2,
                                height: glowRadius * 2
                            )),
                            with: .color(fly.tint.color.opacity(0.10 * fly.opacity * sample.night))
                        )
                        let core = 0.85 * moteScale
                        context.fill(
                            Path(ellipseIn: CGRect(x: point.x - core, y: point.y - core, width: core * 2, height: core * 2)),
                            with: .color(fly.tint.color.opacity(0.85 * fly.opacity))
                        )
                    }
                }
            }
            
            
            // Row 8: Cars - per-car extraction
            if band == .street && !(chasm != nil && plot.isCivic) {
                let cone = CityRenderPolicies.headlightCone(band: band)
                var parkedSlot = 0
                let spaced = director.spacedCarPositions(plotID: plot.id, scape: scape, date: date)
                for car in director.cars where car.plotID == plot.id {
                    var seat: (x: CGFloat, y: CGFloat, alongX: Bool)?
                    if case .parked = car.phase {
                        if let spots = staticPaths.placement.commuteSpots[plot.id],
                           parkedSlot < spots.count {
                            let spot = spots[parkedSlot]
                            seat = (spot.x, spot.y, true)
                        }
                        parkedSlot += 1
                    } else if let position = spaced[car.id] {
                        seat = position
                    }
                    if let seat {
                        queue.enqueue(
                            CityLiveItemDescriptor(
                                id: "car-\(car.id)",
                                layer: .world,
                                anchor: CityWorldAnchor(x: seat.x, y: seat.y, z: 0.5),
                                sortKey: IsoProjection.sortKey(x: seat.x, y: seat.y),
                                box: Self.carDepthBox(x: seat.x, y: seat.y, alongX: seat.alongX),
                                screenBounds: nil
                            )
                        ) { [self] ctx in
                            var context = ctx
                            let hash = stableByteHash(car.id) & Int.max
                            let kind = Self.carKind(forHash: hash)
                            drawCar(
                                context: &context,
                                at: (seat.x, seat.y),
                                alongX: seat.alongX,
                                colorToken: car.colorToken,
                                sample: sample,
                                kind: kind,
                                bodyToken: kind == .van ? Self.carBodyTokens[(hash / 10) % Self.carBodyTokens.count] : nil
                            )
                            if let cone { drawHeadlightCone(context: &context, at: (seat.x, seat.y), alongX: seat.alongX, cone: cone) }
                        }
                    }
                }
            }
            // Row 17: Searchlight
            if !plot.isCivic, band != .province,
               plot.mode == .lit, GPUTier(rawValue: plot.node.profile) == .h200,
               let tallest = plot.buildings.max(by: { $0.h < $1.h }),
               let angle = CityWhimsy.searchlightAngle(plotID: plot.id, date: date) {
                let tallestIndex = plot.buildings.firstIndex(of: tallest) ?? 0
                let plotStage = densityStage(for: plot)
                let tallestTiers = max(1, tallest.tiers.count)
                let tallestComplete = CityDensity.visibleTierCount(
                    revealStage: tallest.revealStage,
                    tierCount: tallestTiers,
                    stage: plotStage
                ) >= tallestTiers
                let tallestSpriteRendered = tallestComplete && buildingSpriteKey(for: plot, buildingIndex: tallestIndex) != nil
                let height = tallest.h
                let cx = plot.x + plot.w / 2
                let cy = plot.y + plot.d / 2
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "searchlight-\(plot.id)",
                        layer: .aerial,
                        anchor: CityWorldAnchor(x: cx, y: cy, z: height),
                        sortKey: IsoProjection.sortKey(x: cx, y: cy),
                        screenBounds: nil
                    )
                ) { [self] ctx in
                    var context = ctx
                    drawSearchlight(
                        context: &context,
                        plot: plot,
                        building: tallest,
                        angle: angle,
                        visibleRect: plan.visibleRect,
                        cameraScale: camera.scale,
                        sample: sample,
                        hideProjectorBox: tallestSpriteRendered
                    )
                }
            }

            // Cluster-reactive living world touches: thermal load sparks,
            // own-job lantern/blossom motes, and lease courier patrols.
            let hasOwnJob = plot.node.jobs.contains { identity.isOwn($0.user) }
            if !plot.isCivic {
                let plotState = CalmCityStyle.buildingState(for: plot)
                let telemetryUtil = gpuTelemetry.nodes[plot.node.name]?.utilizationPercent ?? 0
                if plotState == .allocated && (vitals.allocationFraction > 0.35 || telemetryUtil > 60) {
                    let sparkCount = telemetryUtil > 85 ? 6 : 4
                    let tallest = plot.buildings.max(by: { $0.h < $1.h })
                    let anchorX = plot.x + (tallest.map { $0.ox + $0.bw * 0.5 } ?? plot.w * 0.5)
                    let anchorY = plot.y + (tallest.map { $0.oy + $0.bd * 0.5 } ?? plot.d * 0.5)
                    let baseZ = min((tallest?.h ?? 4.0) * 0.65, Self.maxBuildingWorldHeight * 0.65)
                    queue.enqueue(
                        CityLiveItemDescriptor(
                            id: "thermal-motes-\(plot.id)",
                            layer: .aerial,
                            anchor: CityWorldAnchor(x: anchorX, y: anchorY, z: baseZ),
                            sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.05,
                            screenBounds: nil
                        )
                    ) { [self] ctx in
                        let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                        let pixelSize: CGFloat = 1.5
                        for i in 0..<sparkCount {
                            let h = UInt(bitPattern: Self.byteHash("thermal-\(plot.id)-\(i)"))
                            let frac = reduceMotion
                                ? Double((h >> 4) % 100) / 100.0
                                : ((t * (0.45 + Double(h % 13) * 0.03) + Double(h % 97) / 97.0)).truncatingRemainder(dividingBy: 1.0)
                            let ox = CGFloat(Double((h >> 8) % 100) / 100.0 - 0.5) * plot.w * 0.45
                            let oy = CGFloat(Double((h >> 16) % 100) / 100.0 - 0.5) * plot.d * 0.45
                            let driftX = CGFloat(sin(frac * .pi * 2 + Double(i))) * 0.35
                            let z = baseZ + CGFloat(frac) * 3.6
                            let p = IsoProjection.project(anchorX + ox + driftX, anchorY + oy, z)
                            let fade = sin(min(1, max(0, frac)) * .pi)
                            let sparkColor = (i % 2 == 0)
                                ? Color(red: 1.0, green: 0.74, blue: 0.24)
                                : Color(red: 1.0, green: 0.88, blue: 0.46)
                            ctx.fill(
                                Path(CGRect(x: p.x - pixelSize * 0.5, y: p.y - pixelSize * 0.5, width: pixelSize, height: pixelSize)),
                                with: .color(sparkColor.opacity(0.75 * fade))
                            )
                        }
                    }
                }

            }

            if hasOwnJob {
                let midX = plot.x + plot.w * 0.5
                let midY = plot.y + plot.d * 0.5
                let radiusX = max(2.2, plot.w * 0.38)
                let radiusY = max(2.0, plot.d * 0.38)
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "own-job-motes-\(plot.id)",
                        layer: .aerial,
                        anchor: CityWorldAnchor(x: midX, y: midY, z: 2.0),
                        sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.12,
                        screenBounds: nil
                    )
                ) { [self] ctx in
                    let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                    let pixelSize: CGFloat = 1.5
                    let isNight = sample.night > 0.25
                    for i in 0..<5 {
                        let angle = t * (isNight ? 0.65 : 0.45) + Double(i) * (Double.pi * 2.0 / 5.0)
                        let mx = midX + CGFloat(cos(angle)) * radiusX
                        let my = midY + CGFloat(sin(angle)) * radiusY
                        let mz: CGFloat = 1.6 + CGFloat(0.9 + 0.7 * sin(t * 1.4 + Double(i) * 1.1))
                        let p = IsoProjection.project(mx, my, mz)
                        let pulse = reduceMotion ? 0.85 : (0.55 + 0.45 * sin(t * 2.6 + Double(i) * 1.7))
                        if isNight {
                            let gold = Color(red: 1.0, green: 0.84, blue: 0.30)
                            ctx.fill(
                                Path(CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3.0, height: 3.0)),
                                with: .color(gold.opacity(0.24 * pulse))
                            )
                            ctx.fill(
                                Path(CGRect(x: p.x - pixelSize * 0.5, y: p.y - pixelSize * 0.5, width: pixelSize, height: pixelSize)),
                                with: .color(gold.opacity(0.92 * pulse))
                            )
                        } else {
                            let blossom = (i % 2 == 0)
                                ? Color(red: 0.99, green: 0.82, blue: 0.87)
                                : Color(red: 1.0, green: 0.94, blue: 0.95)
                            ctx.fill(
                                Path(CGRect(x: p.x - pixelSize * 0.5, y: p.y - pixelSize * 0.5, width: pixelSize, height: pixelSize)),
                                with: .color(blossom.opacity(0.88 * pulse))
                            )
                        }
                    }
                }
            }
            
            // Row 18: Fireworks - per-spark extraction
            if band != .province, let launch = director.celebrationsByPlot[plot.id] {
                let fireworkScale = plan.lifeScale.fireworkRadius
                for (sparkIndex, spark) in CityWhimsy.fireworkParticles(
                    plotID: plot.id,
                    plotOrigin: CGPoint(x: plot.x, y: plot.y),
                    sinceLaunch: date.timeIntervalSince(launch),
                    reduceMotion: reduceMotion
                ).enumerated() {
                    queue.enqueue(
                        CityLiveItemDescriptor(
                            id: "firework-\(plot.id)-\(sparkIndex)",
                            layer: .aerial,
                            anchor: CityWorldAnchor(x: spark.x, y: spark.y, z: spark.z),
                            sortKey: IsoProjection.sortKey(x: spark.x, y: spark.y),
                            screenBounds: nil
                        )
                    ) { ctx in
                        let context = ctx
                        let point = IsoProjection.project(spark.x, spark.y, spark.z)
                        let radius = spark.radius * fireworkScale
                        context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)), with: .color(spark.tint.color))
                    }
                }
            }
        }
        
        // Row 11: Shopper Bustle - per-actor/table/cart extraction
        let actorOpacity = Self.dynamicActorOpacity(lod: lod)
        if actorOpacity > 0 {
            let shops = scape.plots
                .filter { $0.mode == .lit || $0.mode == .half }
                .flatMap(\.shops)
            for (shopIndex, shop) in shops.enumerated() where shop.kind == .cafe {
                let outward = shop.facingX ? (x: CGFloat(0), y: CGFloat(0.9)) : (x: CGFloat(0.9), y: CGFloat(0))
                let seatAxis = shop.facingX ? (x: CGFloat(0.7), y: CGFloat(0)) : (x: CGFloat(0), y: CGFloat(0.7))
                let tableWorld = (x: shop.x + outward.x, y: shop.y + outward.y)
                let tableProjected = IsoProjection.project(tableWorld.x, tableWorld.y, 0.2)
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "cafe-table-\(shopIndex)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: tableWorld.x, y: tableWorld.y, z: 0.2),
                        sortKey: IsoProjection.sortKey(x: tableWorld.x, y: tableWorld.y),
                        screenBounds: nil
                    )
                ) { ctx in
                    var context = ctx
                    context.opacity *= actorOpacity
                    context.fill(Path(ellipseIn: CGRect(x: tableProjected.x - 1.5, y: tableProjected.y - 1.0, width: 3, height: 1.5)), with: .color(Color(red: 0.35, green: 0.22, blue: 0.13)))
                }
                let patronCount = Self.dynamicActorCount(fullCount: 2, lod: lod)
                let tNow = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                for side in Array<CGFloat>([-1, 1]).prefix(patronCount) {
                    let patronWorld = (x: tableWorld.x + seatAxis.x * side, y: tableWorld.y + seatAxis.y * side)
                    queue.enqueue(
                        CityLiveItemDescriptor(
                            id: "cafe-patron-\(shopIndex)-\(side)",
                            layer: .world,
                            anchor: CityWorldAnchor(x: patronWorld.x, y: patronWorld.y, z: 0.05),
                            sortKey: IsoProjection.sortKey(x: patronWorld.x, y: patronWorld.y),
                            screenBounds: nil
                        )
                    ) { [self] ctx in
                        var context = ctx
                        let patron = IsoProjection.project(patronWorld.x, patronWorld.y, 0.05)
                        let screenP = camera.apply(patron)
                        let nearPointer = hoverPoint.map { hypot($0.x - screenP.x, $0.y - screenP.y) <= 24.0 } ?? false
                        let heading = nearPointer
                            ? CGSize(width: (hoverPoint?.x ?? screenP.x) - screenP.x, height: 0)
                            : CGSize(width: tableProjected.x - patron.x, height: tableProjected.y - patron.y)
                        let periodicSlot = !reduceMotion && ((Int(floor(tNow / 4.5)) + shopIndex + (side > 0 ? 1 : 0)) % 6 == 0)
                        let emote: String? = nearPointer ? "emote.heart" : (periodicSlot ? "emote.coffee" : nil)
                        drawBlob(
                            context: &context,
                            at: patron,
                            key: "cafe-patron-\(shopIndex)-\(side)",
                            heading: heading,
                            date: date,
                            sample: sample,
                            opacity: actorOpacity,
                            role: .shopper,
                            action: nearPointer ? .cheer : .sit,
                            emoteKey: emote
                        )
                    }
                }
            }
            
            for (plazaIndex, plaza) in scape.plazas.enumerated() {
                let fountainPt = IsoProjection.project(plaza.x, plaza.y, 0.05)
                if hasAnimatedFountain, plan.visibleRect.insetBy(dx: -24, dy: -24).contains(fountainPt) {
                    let fountainSpeed = 0.6 + 1.8 * vitals.allocationFraction
                    let fountainPhase = Double(plazaIndex) * 0.45
                    queue.enqueue(
                        CityLiveItemDescriptor(
                            id: "plaza-fountain-\(plazaIndex)",
                            layer: .world,
                            anchor: CityWorldAnchor(x: plaza.x, y: plaza.y, z: 0.05),
                            sortKey: IsoProjection.sortKey(x: plaza.x, y: plaza.y),
                            box: .around(x: plaza.x, y: plaza.y, radius: 1.2, z0: 0, z1: 2.5),
                            screenBounds: CGRect(x: fountainPt.x - 14, y: fountainPt.y - 22, width: 28, height: 28)
                        )
                    ) { [self] ctx in
                        var context = ctx
                        _ = spriteAtlas.drawAnySprite(
                            key: "prop.fountain.anim",
                            context: &context,
                            at: fountainPt,
                            time: date.timeIntervalSinceReferenceDate,
                            phaseOffset: fountainPhase,
                            speedMultiplier: fountainSpeed,
                            reduceMotion: reduceMotion,
                            sample: sample,
                            litFraction: sample.night > 0.2 ? 0.6 : 0.0,
                            opacity: actorOpacity
                        )
                    }
                }
                let cartX = hasAnimatedFountain ? plaza.x + 1.85 : plaza.x
                let cartY = hasAnimatedFountain ? plaza.y + 1.05 : plaza.y
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "plaza-cart-\(plazaIndex)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: cartX, y: cartY, z: 0.2),
                        sortKey: IsoProjection.sortKey(x: cartX, y: cartY),
                        box: .around(x: cartX, y: cartY, radius: 0.5, z0: 0, z1: 1.6),
                        screenBounds: nil
                    )
                ) { ctx in
                    var context = ctx
                    if let cartKey = spriteAtlas.firstAvailableKey(["prop.cart"]),
                       spriteAtlas.drawAnySprite(
                           key: cartKey,
                           context: &context,
                           at: IsoProjection.project(cartX, cartY, 0.05),
                           time: date.timeIntervalSinceReferenceDate,
                           reduceMotion: reduceMotion,
                           sample: sample,
                           litFraction: sample.night > 0.2 ? 1.0 : 0.25,
                           opacity: actorOpacity
                       ) {
                        return
                    }
                    let cart = IsoProjection.project(cartX, cartY, 0.2)
                    let basket = CGRect(x: cart.x - 1.7, y: cart.y - 1.1, width: 3.4, height: 1.8)
                    context.opacity *= actorOpacity
                    context.fill(Path(roundedRect: basket, cornerRadius: 0.35), with: .color(Color(red: 0.38, green: 0.22, blue: 0.12)))
                    for (index, offset) in [-1.4, 0, 1.4].enumerated() {
                        let balloon = CGPoint(x: cart.x + offset, y: cart.y - 5.4 - CGFloat(index % 2) * 0.7)
                        context.fill(Path(ellipseIn: CGRect(x: balloon.x - 1.15, y: balloon.y - 1.55, width: 2.3, height: 3.1)), with: .color([Color(red: 1, green: 0.58, blue: 0.24), Color(red: 0.32, green: 0.90, blue: 0.58), Color(red: 0.96, green: 0.34, blue: 0.50)][index].opacity(0.92)))
                        stroke(context: &context, [CGPoint(x: balloon.x, y: balloon.y + 1.55), CGPoint(x: basket.midX, y: basket.minY)], color: .white.opacity(0.5), width: 0.45)
                    }
                }
            }
        }
        
        // Row 12: Commuters - per-car extraction + waiting queue crowd
        // Province waiters and the GPU-queue line are agents now; queued
        // cars still idle along the commuter lane at city and street zoom.
        if band != .province {
            for (index, anchor) in scape.commuterQueueAnchors(count: queueCarCount(pending: pending)).enumerated() {
                let job = pending[index]
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "commuter-\(index)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: anchor.0, y: anchor.1, z: 0.5),
                        sortKey: IsoProjection.sortKey(x: anchor.0, y: anchor.1),
                        box: Self.carDepthBox(x: anchor.0, y: anchor.1, alongX: false),
                        screenBounds: nil
                    )
                ) { [self] ctx in
                    var context = ctx
                    drawCar(context: &context, at: anchor, alongX: false, colorToken: carColorRGB(for: job.user), sample: sample)
                    if let cone = CityRenderPolicies.headlightCone(band: band) { drawHeadlightCone(context: &context, at: anchor, alongX: false, cone: cone) }
                    // Queued cars idle with hazard blinkers on.
                    CityWeatherFX.drawHazardBlinker(
                        context: &context,
                        at: IsoProjection.project(anchor.0, anchor.1, 0.95),
                        time: reduceMotion ? 0.1 : date.timeIntervalSinceReferenceDate + Double(index) * 0.17
                    )
                }
            }
        }

        if let gate = scape.worksGate {
            enqueueWorksEntrance(queue: &queue, gate: gate, pending: cpuPending, camera: camera, band: band,
                                 date: date, sample: sample, lighting: lighting, visibleRect: plan.visibleRect)
        }

        // Animated crackling campfires on visible campgrounds
        if hasCampfireAnim {
            let hasCampSprite = spriteAtlas.hasSprite(key: "prop.campground")
            for (campIdx, campground) in staticPaths.campgrounds.enumerated() {
                if let chasm, chasm.insetBy(dx: -6, dy: -6).contains(campground.center) { continue }
                let basePt = IsoProjection.project(campground.center.x, campground.center.y, hasCampSprite ? 0.0 : 0.06)
                let firePt = hasCampSprite ? CGPoint(x: basePt.x, y: basePt.y - 3.2) : basePt
                guard plan.visibleRect.insetBy(dx: -24, dy: -24).contains(firePt) else { continue }
                let firePhase = Double(campIdx) * 0.35
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "campground-fire-\(campIdx)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: campground.center.x, y: campground.center.y, z: 0.06),
                        sortKey: IsoProjection.sortKey(x: campground.center.x, y: campground.center.y) + 0.02,
                        box: .around(x: campground.center.x, y: campground.center.y, radius: 0.4, z0: 0.06, z1: 1.5),
                        screenBounds: nil
                    )
                ) { [self] ctx in
                    var context = ctx
                    _ = spriteAtlas.drawAnySprite(
                        key: "prop.campfire.anim",
                        context: &context,
                        at: firePt,
                        time: date.timeIntervalSinceReferenceDate,
                        phaseOffset: firePhase,
                        speedMultiplier: 0.9 + 0.4 * vitals.allocationFraction,
                        reduceMotion: reduceMotion,
                        sample: sample,
                        litFraction: sample.night > 0.2 ? 1.0 : 0.75,
                        scaleMultiplier: hasCampSprite ? 0.96 : 1.0
                    )
                    let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                    for emberIdx in 0..<3 {
                        let frac = reduceMotion ? (0.3 + Double(emberIdx) * 0.22) : ((t * 0.7 + Double(emberIdx) * 0.33 + firePhase).truncatingRemainder(dividingBy: 1.0))
                        let ex = firePt.x + CGFloat(sin(frac * .pi * 2 + Double(emberIdx) * 2.0)) * 2.2
                        let ey = firePt.y - 4.0 - CGFloat(frac) * 9.0
                        let fade = sin(min(1, max(0, frac)) * .pi)
                        context.fill(
                            Path(CGRect(x: ex - 0.75, y: ey - 0.75, width: 1.5, height: 1.5)),
                            with: .color(Color(red: 1.0, green: 0.72, blue: 0.24).opacity(0.85 * fade))
                        )
                    }
                }
            }
        }

        // Row 13: Strollers - per-stroller extraction
        if CityRenderPolicies.shouldDrawStrollers(band: band) {
            let strollerOpacity = Self.dynamicActorOpacity(lod: lod)
            let mainlandStreets: [[(CGFloat, CGFloat)]]
            if let chasm {
                mainlandStreets = scape.localStreets.filter { street in
                    !street.contains { isCivicRoadPoint($0, chasm: chasm) }
                }
            } else {
                mainlandStreets = scape.localStreets
            }
            for (strollerIndex, stroller) in CityWhimsy.strollers(
                localStreets: mainlandStreets,
                runningJobCount: scape.runningJobs.count,
                date: date,
                reduceMotion: reduceMotion
            ).enumerated() {
                let point = IsoProjection.project(stroller.x, stroller.y, 0.05)
                guard plan.visibleRect.insetBy(dx: -2, dy: -2).contains(point) else { continue }
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "stroller-\(strollerIndex)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: stroller.x, y: stroller.y, z: 0.05),
                        sortKey: IsoProjection.sortKey(x: stroller.x, y: stroller.y),
                        screenBounds: nil
                    )
                ) { [self] ctx in
                    var context = ctx
                    let point = IsoProjection.project(stroller.x, stroller.y, 0.05)
                    let headingPoint = IsoProjection.project(
                        stroller.x + stroller.headingX,
                        stroller.y + stroller.headingY,
                        0.05
                    )
                    drawBlob(
                        context: &context,
                        at: point,
                        key: stroller.colorKey,
                        heading: CGSize(
                            width: headingPoint.x - point.x,
                            height: headingPoint.y - point.y
                        ),
                        date: date,
                        sample: sample,
                        opacity: strollerOpacity,
                        role: .shopper,
                        action: .walk,
                        speedMultiplier: 0.9 + 0.4 * vitals.allocationFraction
                    )
                }
            }
        }
        
        // Row 13: Woodland Runners - per-runner extraction
        if band != .province {
            let runnerOpacity = Self.dynamicActorOpacity(lod: lod)
            let centers = staticPaths.campgrounds.map(\.center)
            for (runnerIndex, runner) in CityWhimsy.woodlandRunners(
                centers: centers,
                date: date,
                reduceMotion: reduceMotion
            ).enumerated() {
                let point = IsoProjection.project(runner.x, runner.y, 0.05)
                guard plan.visibleRect.insetBy(dx: -3, dy: -3).contains(point) else { continue }
                queue.enqueue(
                    CityLiveItemDescriptor(
                        id: "runner-\(runnerIndex)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: runner.x, y: runner.y, z: 0.05),
                        sortKey: IsoProjection.sortKey(x: runner.x, y: runner.y),
                        screenBounds: nil
                    )
                ) { [self] ctx in
                    var context = ctx
                    let point = IsoProjection.project(runner.x, runner.y, 0.05)
                    let headingPoint = IsoProjection.project(
                        runner.x + runner.headingX,
                        runner.y + runner.headingY,
                        0.05
                    )
                    drawBlob(
                        context: &context,
                        at: point,
                        key: runner.colorKey,
                        heading: CGSize(
                            width: headingPoint.x - point.x,
                            height: headingPoint.y - point.y
                        ),
                        date: date,
                        sample: sample,
                        opacity: runnerOpacity,
                        action: .walk,
                        speedMultiplier: 1.25 + 0.35 * vitals.allocationFraction
                    )
                }
            }
        }
        
        if let ferryKey = spriteAtlas.firstAvailableKey(["vehicle.ferry"]) {
            let ferry = CityWhimsy.ferry(date: date, reduceMotion: reduceMotion, speedMultiplier: riverTempo)
            let progress = min(1, max(0, (ferry.y - 10) / 80))
            let s = 0.06 + 0.88 * progress
            let pos = CityScape.riverCenter(s)
            let dirS: CGFloat = (ferry.wake.first.map { $0.end.y <= ferry.y } ?? true) ? 1 : -1
            let ahead = CityScape.riverCenter(min(1, max(0, s + 0.02 * dirS)))
            let behind = CityScape.riverCenter(min(1, max(0, s - 0.02 * dirS)))
            let theta = CitySpriteAtlas.headingRadians(dx: ahead.x - pos.x, dy: ahead.y - pos.y)
            let ferryPoint = IsoProjection.project(pos.x, pos.y, 0.05)
            let aheadPoint = IsoProjection.project(ahead.x, ahead.y, 0.04)
            let behindPoint = IsoProjection.project(behind.x, behind.y, 0.04)
            let wakeCount = 3 + Int(round(vitals.allocationFraction * 4))
            let loadFraction = CGFloat(vitals.allocationFraction)
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "river-ferry",
                    layer: .world,
                    anchor: CityWorldAnchor(x: pos.x, y: pos.y, z: 0.05),
                    sortKey: IsoProjection.sortKey(x: pos.x, y: pos.y),
                    box: .around(x: pos.x, y: pos.y, radius: 1.0, z0: 0, z1: 1.0),
                    screenBounds: CGRect(x: ferryPoint.x - 16, y: ferryPoint.y - 16, width: 32, height: 32)
                )
            ) { [self] ctx in
                var context = ctx
                // The ferry passes under the bridge: the deck stays on top.
                var deck = staticPaths.bridgeTop
                deck.addPath(staticPaths.bridgeSoutheast)
                deck.addPath(staticPaths.bridgeSouthwest)
                context.clip(to: deck, options: .inverse)
                let rawTrailX = behindPoint.x - aheadPoint.x
                let rawTrailY = behindPoint.y - aheadPoint.y
                let trailLen = hypot(rawTrailX, rawTrailY)
                if trailLen > 0.001 {
                    let tx = rawTrailX / trailLen
                    let ty = rawTrailY / trailLen
                    let px = -ty
                    let py = tx
                    let foamColor = nightified(
                        Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.82),
                        sample: sample,
                        attenuation: 0.78
                    )
                    for step in 0..<wakeCount {
                        let tStep = CGFloat(step)
                        let dist = 8.0 + tStep * (2.6 + 0.9 * loadFraction)
                        let spread = 2.0 + tStep * (0.9 + 0.7 * loadFraction)
                        let fade = 1.0 - Double(step) / Double(max(1, wakeCount)) * 0.72
                        let dashW = (2.4 + 1.0 * loadFraction) * CGFloat(0.65 + 0.35 * fade)
                        let dashH: CGFloat = 1.15
                        let color = foamColor.opacity(0.78 * fade)
                        for side: CGFloat in [-1, 1] {
                            let cx = (ferryPoint.x + tx * dist + px * spread * side).rounded()
                            let cy = (ferryPoint.y + ty * dist + py * spread * side).rounded()
                            context.fill(
                                Path(CGRect(x: cx - dashW * 0.5, y: cy - dashH * 0.5, width: dashW, height: dashH)),
                                with: .color(color)
                            )
                        }
                        if step < 2 {
                            let cx = (ferryPoint.x + tx * (dist - 1.2)).rounded()
                            let cy = (ferryPoint.y + ty * (dist - 1.2)).rounded()
                            context.fill(
                                Path(CGRect(x: cx - 1.1, y: cy - 0.55, width: 2.2, height: 1.1)),
                                with: .color(foamColor.opacity(0.60 * fade))
                            )
                        }
                    }
                }
                _ = spriteAtlas.drawAnySprite(
                    key: ferryKey,
                    context: &context,
                    at: ferryPoint,
                    headingRadians: theta,
                    time: date.timeIntervalSinceReferenceDate,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: sample.night > 0.2 ? 1.0 : 0.4
                )
            }
        }

        // Rows 14-16: Creature Events (Kaiju, UFO Beam, UFO Hull)
        let bounds = staticPaths.groundWorldBounds
        let kaijuRoaring = director.isKaijuRoaring(at: date)
        let kaiju = CityWhimsy.kaijuPose(date: date, reduceMotion: reduceMotion, bounds: bounds, energy: vitals.allocationFraction)
        if plan.visibleRect.intersects(CityCreatureGeometry.kaijuProjectedBounds(for: kaiju)) {
            let kaijuBounds = CityCreatureGeometry.kaijuProjectedBounds(for: kaiju)
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "kaiju",
                    layer: .world,
                    anchor: CityWorldAnchor(x: kaiju.x, y: kaiju.y, z: 0),
                    sortKey: IsoProjection.sortKey(x: kaiju.x, y: kaiju.y),
                    box: .around(x: kaiju.x, y: kaiju.y, radius: 3.0, z0: 0, z1: 10),
                    screenBounds: kaijuBounds
                )
            ) { [self] ctx in
                var context = ctx
                drawKaiju(
                    context: &context,
                    pose: kaiju,
                    sample: sample,
                    detail: CityCreatureDetail(band: band),
                    isRoaring: kaijuRoaring,
                    date: date
                )
                drawKaijuMoodFX(
                    context: &context,
                    pose: kaiju,
                    load: vitals.allocationFraction,
                    roarProgress: director.kaijuRoarUntil.flatMap {
                        CityDirector.eventProgress(since: $0.addingTimeInterval(-2.6), duration: 2.6, at: date)
                    },
                    time: fxTime
                )
            }
        }
        
        let ufo = CityWhimsy.ufoEvent(date: date, reduceMotion: reduceMotion, bounds: bounds, mission: ufoMission)
        if plan.visibleRect.intersects(CityCreatureGeometry.ufoProjectedBounds(for: ufo)) {
            let detail = CityCreatureDetail(band: band)
            
            // Row 15: UFO Beam - compute actual frustum bounds and exclusion
            let center = CGPoint(x: ufo.x, y: ufo.y)
            let groundSize = (detail == .silhouette ? 10.5 : 6.2) * (0.75 + 0.5 * ufo.beam)
            let topSize: CGFloat = 2.2
            let topRect = CityActorFootprints.orientedRectangle(
                center: center,
                heading: CGVector(dx: 1, dy: 0),
                length: topSize,
                width: topSize
            )
            let bottomRect = CityActorFootprints.orientedRectangle(
                center: center,
                heading: CGVector(dx: 1, dy: 0),
                length: groundSize,
                width: groundSize
            )
            let groundShadowEllipse = CGRect(
                x: IsoProjection.project(ufo.x, ufo.y, 0.02).x - 16,
                y: IsoProjection.project(ufo.x, ufo.y, 0.02).y - 4.5,
                width: 32,
                height: 9
            )
            let beamProjectedPoints = bottomRect.map { IsoProjection.project($0.x, $0.y, 0.04) } + topRect.map { IsoProjection.project($0.x, $0.y, ufo.altitude - 0.8) }
            let beamBounds = beamProjectedPoints.reduce(groundShadowEllipse) { $0.union(CGRect(origin: $1, size: .zero)) }
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "ufo-beam",
                    layer: .world,
                    anchor: CityWorldAnchor(x: ufo.x, y: ufo.y, z: 0),
                    sortKey: IsoProjection.sortKey(x: ufo.x, y: ufo.y),
                    box: .around(x: ufo.x, y: ufo.y, radius: 1.1, z0: 0, z1: max(1, ufo.altitude - 0.8)),
                    screenBounds: beamBounds
                )
            ) { [self] ctx in
                var context = ctx
                drawUFOBeam(context: &context, event: ufo, sample: sample, detail: detail)
            }
            
            // Row 16: UFO Hull (aerial layer, skip)
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "ufo-hull",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: ufo.x, y: ufo.y, z: ufo.altitude),
                    sortKey: IsoProjection.sortKey(x: ufo.x, y: ufo.y),
                    screenBounds: nil
                )
            ) { [self] ctx in
                var context = ctx
                drawUFOHull(context: &context, event: ufo, date: date, sample: sample, detail: detail)
            }
        }
        
        // Row 22: Golem. Every posed mass is a static depth item (see
        // `enqueueStaticWorld`); the neck and head assembly draw here as
        // one item so the neck never paints over the face.
        let titanWinking = director.isTitanWinking(at: date)
        let effectiveTitanWake = titanWinking ? max(wake, 1.0) : wake
        if let titanKey = spriteAtlas.firstAvailableKey([
            effectiveTitanWake > 0.35 ? "landmark.titan.awake" : "landmark.titan.sleeping",
            "landmark.titan",
        ]) {
            let titanOffset = titanSpriteWorldOffset(for: golemPose)
            let offsetX = titanOffset.width
            let offsetY = titanOffset.height
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "titan-sprite",
                    layer: .world,
                    anchor: CityWorldAnchor(
                        x: golemPose.worldFootprintBounds.maxX + offsetX,
                        y: golemPose.worldFootprintBounds.maxY + offsetY,
                        z: 0
                    ),
                    sortKey: golemPose.nearSortKey + offsetX + offsetY,
                    box: {
                        let footprint = golemPose.worldFootprintBounds.offsetBy(dx: offsetX, dy: offsetY)
                        return CityWorldBox(x: footprint.minX, y: footprint.minY, w: footprint.width, d: footprint.height, z0: 0, z1: 5)
                    }(),
                    screenBounds: golemPose.renderBounds.offsetBy(
                        dx: (offsetX - offsetY) * IsoProjection.s,
                        dy: (offsetX + offsetY) * IsoProjection.fy
                    )
                )
            ) { [self] ctx in
                var context = ctx
                let anchor = IsoProjection.project(
                    golemPose.worldFootprintBounds.midX + offsetX,
                    golemPose.worldFootprintBounds.midY + offsetY,
                    0
                )
                _ = spriteAtlas.drawAnySprite(
                    key: titanKey,
                    context: &context,
                    at: anchor,
                    time: date.timeIntervalSinceReferenceDate,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: effectiveTitanWake
                )
                if titanWinking {
                    let headPt = CGPoint(x: anchor.x - 16, y: anchor.y - 36)
                    drawEmoteBubble(
                        key: "emote.spark",
                        context: &context,
                        at: headPt,
                        aboveWorldHeight: 2.0,
                        date: date,
                        sample: sample,
                        scaleMultiplier: 1.5
                    )
                    let t = reduceMotion ? 0.4 : date.timeIntervalSinceReferenceDate
                    for leafIdx in 0..<7 {
                        let frac = reduceMotion ? (0.2 + Double(leafIdx) * 0.1) : ((t * 0.65 + Double(leafIdx) * 0.14).truncatingRemainder(dividingBy: 1.0))
                        let lx = anchor.x + CGFloat(leafIdx - 3) * 7.5 + CGFloat(sin(frac * .pi * 2 + Double(leafIdx))) * 3.0
                        let ly = anchor.y - 42 + CGFloat(frac) * 34.0
                        let fade = sin(min(1, max(0, frac)) * .pi)
                        let leafColor = leafIdx.isMultiple(of: 2)
                            ? nightified(CalmCityStyle.leaf, sample: sample)
                            : nightified(CalmCityStyle.spruce, sample: sample)
                        context.fill(
                            Path(CGRect(x: lx - 1.0, y: ly - 0.8, width: 2.0, height: 1.6)),
                            with: .color(leafColor.opacity(0.9 * fade))
                        )
                    }
                }
            }
        } else {
            let titanHeadBounds = golemPose.head.facets.flatMap(\.projectedPoints).reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            let titanNearSortKey = golemPose.head.worldBounds.maxX + golemPose.head.worldBounds.maxY
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "titan-head",
                    layer: .world,
                    anchor: CityWorldAnchor(
                        x: golemPose.head.worldBounds.maxX,
                        y: golemPose.head.worldBounds.maxY,
                        z: 0
                    ),
                    sortKey: titanNearSortKey,
                    box: CityWorldBox(
                        x: min(golemPose.neck.worldBounds.minX, golemPose.head.worldBounds.minX),
                        y: min(golemPose.neck.worldBounds.minY, golemPose.head.worldBounds.minY),
                        w: max(golemPose.neck.worldBounds.maxX, golemPose.head.worldBounds.maxX)
                            - min(golemPose.neck.worldBounds.minX, golemPose.head.worldBounds.minX),
                        d: max(golemPose.neck.worldBounds.maxY, golemPose.head.worldBounds.maxY)
                            - min(golemPose.neck.worldBounds.minY, golemPose.head.worldBounds.minY),
                        z0: min(golemPose.neck.baseZ, golemPose.head.baseZ),
                        z1: max(golemPose.neck.baseZ + golemPose.neck.height, golemPose.head.baseZ + golemPose.head.height + golemPose.head.domePeak)
                    ),
                    screenBounds: titanHeadBounds
                )
            ) { [self] ctx in
                var context = ctx
                drawTitanHead(
                    context: &context,
                    sample: sample,
                    date: date,
                    geometry: golemPose,
                    wake: effectiveTitanWake,
                    band: band
                )
            }
        }
        
        enqueueGolemMoodFX(
            queue: &queue,
            golemPose: golemPose,
            spriteOffset: spriteAtlas.firstAvailableKey(["landmark.titan.awake", "landmark.titan.sleeping", "landmark.titan"]) != nil
                ? titanSpriteWorldOffset(for: golemPose)
                : .zero,
            wake: effectiveTitanWake,
            load: vitals.allocationFraction,
            winkProgress: director.titanWinkUntil.flatMap {
                CityDirector.eventProgress(since: $0.addingTimeInterval(-3.5), duration: 3.5, at: date)
            },
            time: fxTime
        )

        // Rows 19-21: Balloon shadow, envelope, and birds
        let balloon = CityWhimsy.balloon(date: date, reduceMotion: reduceMotion, celebration: wake)
        let balloonGeometry = Self.balloonGeometry(model: balloon, bounds: bounds)
        // Ground decal: painted now, before the depth pass draws anything
        // that stands on the ground.
        drawBalloonGroundShadow(context: &context, geometry: balloonGeometry, sample: sample, visibleRect: plan.visibleRect)
        drawDirectorGroundEvents(context: &context, director: director, date: date, sample: sample)
        enqueueDirectorEvents(queue: &queue, director: director, date: date, sample: sample, band: band)
        
        // Row 19: Balloon envelope
        queue.enqueue(
            CityLiveItemDescriptor(
                id: "balloon",
                layer: .aerial,
                anchor: CityWorldAnchor(x: balloonGeometry.x, y: balloonGeometry.y, z: balloonGeometry.z),
                sortKey: IsoProjection.sortKey(x: balloonGeometry.x, y: balloonGeometry.y),
                screenBounds: nil
            )
        ) { [self] ctx in
            var context = ctx
            drawHotAirBalloon(context: &context, visibleRect: plan.visibleRect, date: date, sample: sample, lighting: lighting, band: band, celebration: wake)
        }
        
        // Row 21: Birds - per-bird extraction without calling drawSkyWhimsy
        let ink = nightified(CalmCityStyle.ink, sample: sample).opacity(0.90)
        for (birdIndex, bird) in CityWhimsy.birds(date: date, reduceMotion: reduceMotion).enumerated() {
            let wx = bounds.minX + (bird.x + 20) / 200 * bounds.width
            let wy = bounds.minY + (bird.y - 6) / 48 * bounds.height
            let point = IsoProjection.project(wx, wy, bird.z)
            guard plan.visibleRect.insetBy(dx: -2, dy: -2).contains(point) else { continue }
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: "bird-\(birdIndex)",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: wx, y: wy, z: bird.z),
                    sortKey: IsoProjection.sortKey(x: wx, y: wy),
                    screenBounds: nil
                )
            ) { ctx in
                var context = ctx
                let point = IsoProjection.project(wx, wy, bird.z)
                let wing = CGFloat(0.42 + 0.22 * sin(bird.flapPhase))
                drawOutlinedVoxelBox(
                    context: &context,
                    at: point,
                    w: 0.9,
                    d: 0.46 + wing * 0.4,
                    h: 0.18,
                    z0: 0,
                    top: .white.opacity(0.68),
                    se: .white.opacity(0.48),
                    sw: .white.opacity(0.36),
                    ink: ink
                )
            }
        }
        
        // Draw the unified queue
        queue.draw(context: &context)
        drawMoodSky(
            worldContext: &context,
            screenContext: &overlayContext,
            size: size,
            mood: mood,
            plan: plan,
            sample: sample,
            time: fxTime,
            cameraScale: camera.scale
        )
        
        
        // Unchanged overlay UI tail
        let baseTitan = sleepingTitanGeometry()
        let titanOffset = hasTitanSprite ? titanSpriteWorldOffset(for: baseTitan) : .zero
        let titanRenderBounds = baseTitan.renderBounds.offsetBy(
            dx: (titanOffset.width - titanOffset.height) * IsoProjection.s,
            dy: (titanOffset.width + titanOffset.height) * IsoProjection.fy
        )
        let titanScreenOrigin = camera.apply(titanRenderBounds.origin)
        let titanLabelExclusion = CGRect(
            x: titanScreenOrigin.x,
            y: titanScreenOrigin.y,
            width: titanRenderBounds.width * camera.scale,
            height: titanRenderBounds.height * camera.scale
        ).insetBy(dx: -8, dy: -8)
        let routeStops = route.map { routeStops(for: $0, camera: camera) } ?? []
        let pennants = routePennants(context: overlayContext, stops: routeStops)
        drawRouteStakes(context: &overlayContext, stops: routeStops)
        drawLabels(
            context: &context,
            overlayContext: &overlayContext,
            plots: plan.visiblePlots,
            scale: camera.scale,
            date: date,
            camera: camera,
            band: band,
            palette: palette,
            visibleRect: plan.visibleRect,
            // A label gives way to the titan and to a route pennant rather than run under either.
            exclusionRects: (band == .province ? [titanLabelExclusion] : []) + pennants.map(\.reach),
            hoveredPlotID: hoveredPlotID
        )
        drawRoutePennants(context: &overlayContext, pennants: pennants)
        drawHoverTooltip(context: &overlayContext, point: hoverPoint, plotID: hoveredPlotID, scape: scape, band: band, size: size)
        if let selectedPlotID, let selectedPlot = scape.plots.first(where: { $0.id == selectedPlotID }) {
            drawSelectionOutline(context: &context, plot: selectedPlot)
        }
        if let bubble, let agent = agents.frames.first(where: { $0.id == bubble.agentID }) {
            drawAgentBubble(context: &overlayContext, agent: agent, text: bubble.text, shownAt: bubble.shownAt, date: date, camera: camera, size: size)
        }
        drawFreshnessOverlay(context: &overlayContext, size: size, state: refreshState, date: date)
    }

    // One clock and draw operation per stack. The phasing is stable for the
    // life of the node; Reduce Motion retains two legible, stationary puffs.
    private func enqueueSmoke(queue: inout CityLiveQueue, id: String, x: CGFloat, y: CGFloat, z: CGFloat,
                              period: TimeInterval, phase: TimeInterval, sample: CityPalette.Sample,
                              sortKeyOverride: CGFloat? = nil) {
        let seed = Double(UInt(bitPattern: Self.byteHash("\(id)-smoke-seed")) % 997) / 997
        let tip = IsoProjection.project(x, y, z)
        let descriptor = CityLiveItemDescriptor(
            id: "smoke-\(id)", layer: .world, 
            anchor: CityWorldAnchor(x: x, y: y, z: z),
            // Smoke leaves the top of its own stack's box: the large
            // priority only settles that interpenetrating pair.
            sortKey: (sortKeyOverride ?? IsoProjection.sortKey(x: x, y: y)) + 50,
            box: .around(x: x, y: y, radius: 0.3, z0: z, z1: z + 3.2),
            screenBounds: CGRect(x: tip.x - 9, y: tip.y - 32, width: 15, height: 37)
        )
        queue.enqueue(descriptor) { ctx in
            for i in 0..<(reduceMotion ? 2 : 3) {
                let life = reduceMotion ? (i == 0 ? 0.35 : 0.70)
                    : (phase / (3 * period) + Double(i) / 3 + seed).truncatingRemainder(dividingBy: 1)
                let f = CGFloat(life)
                let p = IsoProjection.project(x - f * 1.6, y - f * 0.9, z + f * 3.2)
                let r = 1.1 + f * 2.6
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                         with: .color(CalmCityStyle.paper.color.opacity((1 - life) * (0.50 - 0.22 * sample.night))))
            }
        }
    }

    static let annexVents = [CGPoint(x: 4.6, y: 13.2), CGPoint(x: 7.4, y: 13.2)]

    private func enqueueCivicMachinery(
        queue: inout CityLiveQueue,
        plot: CityPlot,
        phase: TimeInterval,
        sample: CityPalette.Sample,
        floatZ: CGFloat = 0,
        onFloatingIsland: Bool = false
    ) {
        guard plot.mode == .half || plot.mode == .lit else { return }
        let archetype = plot.civicArchetype
        let islandSortKey: CGFloat? = onFloatingIsland
            ? IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.01
            : nil
        if let bucket = plot.cpuBucket, bucket > 0 {
            let period: TimeInterval = bucket >= 3 ? 1.8 : 3.2
            let silo = archetype.silo
            let stack = archetype.chimney ?? silo
            let islandKey = onFloatingIsland ? civicIslandSpriteKey(for: plot) : nil
            let siloOffset = civicIslandSiloOffset(for: plot, islandKey: islandKey)
            let stackOffsetX: CGFloat = onFloatingIsland ? (archetype.chimney == nil ? siloOffset.dx : -0.8) : 0
            let stackOffsetY: CGFloat = onFloatingIsland ? (archetype.chimney == nil ? siloOffset.dy : -0.8) : 0
            enqueueSmoke(
                queue: &queue,
                id: plot.id,
                x: plot.x + stack.x + stackOffsetX + stack.w / 2,
                y: plot.y + stack.y + stackOffsetY + stack.d / 2,
                z: CivicArchetype.slabHeight + stack.roofH + floatZ,
                period: period,
                phase: phase,
                sample: sample,
                sortKeyOverride: islandSortKey
            )
            if bucket >= 3, archetype == .assembly {
                enqueueSmoke(
                    queue: &queue,
                    id: "\(plot.id)-silo",
                    x: plot.x + silo.x + siloOffset.dx + silo.w / 2,
                    y: plot.y + silo.y + siloOffset.dy + silo.d / 2,
                    z: CivicArchetype.slabHeight + silo.roofH + floatZ,
                    period: period,
                    phase: phase,
                    sample: sample,
                    sortKeyOverride: islandSortKey
                )
            }
        }
        guard archetype == .assembly, plot.mode == .lit else { return }
        let angle = reduceMotion ? 0 : phase * 2 * .pi * 0.6
        let dx = 0.32 * CGFloat(cos(angle)), dy = 0.32 * CGFloat(sin(angle))
        for (i, vent) in Self.annexVents.enumerated() {
            let x = plot.x + vent.x, y = plot.y + vent.y, z = CivicArchetype.slabHeight + 2.5 + floatZ
            let p = IsoProjection.project(x, y, z)
            queue.enqueue(.init(
                id: "fan-\(plot.id)-\(i)",
                layer: .world,
                anchor: .init(x: x, y: y, z: z),
                sortKey: islandSortKey ?? IsoProjection.sortKey(x: x, y: y),
                box: .around(x: x, y: y, radius: 0.35, z0: z, z1: z + 0.2),
                screenBounds: CGRect(x: p.x - 4, y: p.y - 3, width: 8, height: 6)
            )) { ctx in
                stroke(context: &ctx, [IsoProjection.project(x - dx, y - dy, z), IsoProjection.project(x + dx, y + dy, z)],
                       color: Self.outlineInk, width: 0.8)
            }
        }
    }

    private func enqueueWorksEntrance(queue: inout CityLiveQueue, gate: CGPoint, pending: [PendingJob],
                                      camera: CityCamera, band: ZoomBand, date: Date, sample: CityPalette.Sample,
                                      lighting: CityLighting.Sample, visibleRect: CGRect) {
        let x = gate.x, y = gate.y
        let p = IsoProjection.project(x, y)
        let bounds = CGRect(x: p.x - 32, y: p.y - 40, width: 75, height: 50)
        guard visibleRect.intersects(bounds) else { return }
        queue.enqueue(.init(id: "works-gate", layer: .world, anchor: .init(x: x, y: y, z: 0),
                            sortKey: IsoProjection.sortKey(x: x, y: y),
                            box: CityWorldBox(x: x - 1.6, y: y - 0.25, w: 3.2, d: 0.5, z0: 0, z1: 3.0),
                            screenBounds: bounds)) { ctx in
            for offset: CGFloat in [-1.6, 1.2] {
                civicBox(context: &ctx, x: x + offset, y: y - 0.2, w: 0.4, d: 0.4, bottom: 0, top: 2.6,
                         token: DistrictStyle.Civic.clayBrick, sample: sample, lighting: lighting)
            }
            civicBox(context: &ctx, x: x - 1.6, y: y - 0.25, w: 3.2, d: 0.5, bottom: 2.6, top: 3.0,
                     token: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
            if band != .province {
                let anchor = IsoProjection.project(x, y + 0.25, 2.8)
                var sign = ctx
                sign.concatenate(CGAffineTransform(translationX: anchor.x, y: anchor.y)
                    .scaledBy(x: 1 / camera.scale, y: 1 / camera.scale))
                let label = sign.resolve(Text("WORKS").font(.caption2.monospaced().weight(.bold)).foregroundStyle(CalmCityStyle.ink.color))
                let size = label.measure(in: CGSize(width: 90, height: 24))
                let plate = CGRect(x: -size.width / 2 - 2, y: -size.height / 2, width: size.width + 4, height: size.height)
                sign.fill(Path(roundedRect: plate, cornerRadius: 2), with: .color(CalmCityStyle.paper.color))
                sign.draw(label, at: .zero, anchor: .center)
            }
        }
        let visibleCPUWaiters = min(pending.count, 24)
        let doubleFile = pending.count > 8
        let queueSpeed = 1.0 + min(1.2, Double(pending.count) * 0.03)
        let tNow = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        for i in 0..<visibleCPUWaiters {
            let job = pending[i]
            let laneOffset: CGFloat = doubleFile ? (i.isMultiple(of: 2) ? -0.42 : 0.42) : 0.0
            let row = CGFloat(doubleFile ? (i / 2) : i)
            let qx = x + laneOffset
            let qy = y - (row + 1) * (doubleFile ? 0.92 : 1.15)
            let point = IsoProjection.project(qx, qy, 0.05)
            let showClock = !reduceMotion && ((Int(floor(tNow / 3.0)) + i) % 4 == 0)
            let emote: String? = showClock ? (identity.isOwn(job.user) ? "emote.spark" : "emote.clock") : nil
            queue.enqueue(.init(id: "works-queue-\(job.id)", layer: .world, 
                                anchor: .init(x: qx, y: qy, z: 0.05), sortKey: IsoProjection.sortKey(x: qx, y: qy),
                                screenBounds: Self.humanSpriteBounds(at: point, spriteAtlas: spriteAtlas))) { ctx in
                drawBlob(
                    context: &ctx,
                    at: point,
                    key: job.user,
                    heading: CGSize(width: -1, height: 1),
                    date: date,
                    sample: sample,
                    shirtColor: carColorRGB(for: job.user).color,
                    role: identity.isOwn(job.user) ? .own : .researcher,
                    action: .wait,
                    speedMultiplier: queueSpeed,
                    emoteKey: emote
                )
            }
        }
    }

    /// Buildings gaining tiers across a density transition, in the settled
    /// plot's array order, with their start and end heights.
    nonisolated static func constructionRising(
        plot: CityPlot,
        transition: CityDirector.DensityTransition
    ) -> [(building: BuildingSpec, from: CGFloat, to: CGFloat)] {
        func height(_ building: BuildingSpec, tiers visibleTiers: Int, of tierCount: Int) -> CGFloat {
            guard visibleTiers > 0 else { return 0 }
            let fraction: CGFloat = visibleTiers >= tierCount
                ? 1
                : building.tiers.indices.contains(visibleTiers - 1) ? building.tiers[visibleTiers - 1].f1 : 1
            return min(building.h, maxBuildingWorldHeight) * fraction
        }
        // Rising shells keep the settled plot's array order: the base layer
        // draws revealed buildings in the same sequence, so construction
        // never disagrees with the painter order the plot settles into.
        var rising: [(building: BuildingSpec, from: CGFloat, to: CGFloat)] = []
        for building in plot.buildings where CityDensity.isRevealed(building.revealStage, at: transition.toStage) {
            let tierCount = max(1, building.tiers.count)
            let fromTiers = CityDensity.isRevealed(building.revealStage, at: transition.fromStage)
                ? CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: transition.fromStage)
                : 0
            let toTiers = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: transition.toStage)
            guard toTiers > fromTiers else { continue }
            rising.append((
                building,
                height(building, tiers: fromTiers, of: tierCount),
                height(building, tiers: toTiers, of: tierCount)
            ))
        }
        return rising
    }

    /// Buildings gained between a transition's stages rise out of the pad in
    /// the live overlay while the retained base keeps the settled city. The
    /// geometry and colors mirror `drawBasePlot` exactly, so the animation's
    /// final frame matches the next settled base render pixel-for-pixel.
    private func drawConstruction(
        context: inout GraphicsContext,
        plot: CityPlot,
        transition: CityDirector.DensityTransition,
        date: Date,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        speedMultiplier: Double = 1.0
    ) {
        let raw = date.timeIntervalSince(transition.start) / CityDirector.densityTransitionDuration
        let progress = CGFloat(min(max(raw, 0), 1))
        let rising = Self.constructionRising(plot: plot, transition: transition)
        if getenv("CITY_CONSTRUCT_DEBUG") != nil {
            FileHandle.standardError.write("construct-debug plot=\(plot.id) buildings=\(plot.buildings.count) rising=\(rising.count) from=\(transition.fromStage) to=\(transition.toStage)\n".data(using: .utf8)!)
        }
        guard !rising.isEmpty else { return }
        if band != .province {
            for item in rising {
                drawConstructionTape(context: &context, plot: plot, building: item.building, sample: sample, band: band)
            }
            drawConstructionCrew(context: &context, plot: plot, rising: rising, layer: .behindShells, date: date, sample: sample)
        }
        for (slot, item) in rising.enumerated() {
            // Staggered rise: earlier slots break ground first, everyone
            // lands together by the end of the transition window.
            let delay = rising.count > 1 ? 0.4 * CGFloat(slot) / CGFloat(rising.count - 1) : 0
            let local = min(max((progress - delay) / max(0.001, 1 - delay), 0), 1)
            let eased = local * local * (3 - 2 * local)
            let lift = reduceMotion ? item.to : item.from + (item.to - item.from) * eased
            guard lift > 0.01 else { continue }
            let base = CalmCityStyle.pavilionBase(facade: item.building.facade)
            let faces = CityPalette.faceColors(base: base, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            let wrapBase = Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.22)
            let wrapFaces = CityPalette.faceColors(base: wrapBase, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            let drawShell: (inout GraphicsContext) -> Void = { ctx in
                outlinedVoxelBox(
                    context: &ctx,
                    x: plot.x + item.building.ox,
                    y: plot.y + item.building.oy,
                    w: item.building.bw,
                    d: item.building.bd,
                    h: lift,
                    top: faces.top.color,
                    se: faces.right.color,
                    sw: faces.left.color,
                    outlineWidth: 0.8
                )
                // Kraft wrap band on the rising shell: unfinished towers wear
                // a paper cap until their final tier lands.
                if lift > 1.2 {
                    outlinedVoxelBox(
                        context: &ctx,
                        x: plot.x + item.building.ox - 0.05,
                        y: plot.y + item.building.oy - 0.05,
                        w: item.building.bw + 0.1,
                        d: item.building.bd + 0.1,
                        h: lift + 0.1,
                        z0: lift - min(0.85, lift - 0.2),
                        top: wrapFaces.top.color,
                        se: wrapFaces.right.color,
                        sw: wrapFaces.left.color,
                        outlineWidth: 0.5
                    )
                }
            }
            var layer = context
            if reduceMotion {
                // Reduced motion swaps the vertical rise for a quiet fade-in.
                layer.opacity = Double(eased)
            }
            drawShell(&layer)
        }
        if band != .province {
            drawConstructionCrew(context: &context, plot: plot, rising: rising, layer: .inFrontOfShells, date: date, sample: sample)
            drawConstructionSiteProps(context: &context, plot: plot, rising: rising, date: date, sample: sample, speedMultiplier: speedMultiplier)
            if let craneKey = spriteAtlas.firstAvailableKey(["prop.crane"]),
               let first = rising.first {
                let b = first.building
                let cx = plot.x + b.ox + b.bw + 0.9
                let cy = plot.y + b.oy + 0.4
                let cranePt = IsoProjection.project(cx, cy, 0)
                let drawCrane: (inout GraphicsContext) -> Void = { ctx in
                    _ = spriteAtlas.drawAnySprite(
                        key: craneKey,
                        context: &ctx,
                        at: cranePt,
                        time: date.timeIntervalSinceReferenceDate,
                        reduceMotion: reduceMotion,
                        sample: sample,
                        litFraction: 0.25
                    )
                }
                drawCrane(&context)
            }
        }
    }

    private func drawConstructionTape(
        context: inout GraphicsContext,
        plot: CityPlot,
        building: BuildingSpec,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        // City band halves the stripe count and thickens strokes so the
        // tape survives the smaller on-screen footprint.
        let detailScale: CGFloat = band == .street ? 1 : 1.7
        let bx = plot.x + building.ox
        let by = plot.y + building.oy
        let geometry = CityConstructionTapeGeometry(
            x: bx,
            y: by,
            width: building.bw,
            depth: building.bd,
            piecesPerEdge: band == .street ? 6 : 3
        )
        let ink = nightified(CalmCityStyle.ink, sample: sample).opacity(0.92)
        let yellow = nightified(CalmCityStyle.marigold, sample: sample)
        // Traffic cones guard the taped corners: stacked coral/paper bands
        // read as striped cones from street zoom down to city.
        let coneCoral = nightified(CalmCityStyle.coral, sample: sample)
        let coneStripe = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.05)
        let drawBody: (inout GraphicsContext) -> Void = { ctx in
            for post in geometry.posts {
                let conePoint = IsoProjection.project(post.point.x, post.point.y, 0.02)
                drawOutlinedVoxelBox(
                    context: &ctx, at: conePoint, w: 0.34, d: 0.34, h: 0.10, z0: 0,
                    top: coneCoral, se: coneCoral.opacity(0.75), sw: coneCoral.opacity(0.58), ink: Self.outlineInk
                )
                drawOutlinedVoxelBox(
                    context: &ctx, at: conePoint, w: 0.22, d: 0.22, h: 0.09, z0: 0.10,
                    top: coneStripe, se: coneStripe.opacity(0.78), sw: coneStripe.opacity(0.6), ink: Self.outlineInk
                )
                drawOutlinedVoxelBox(
                    context: &ctx, at: conePoint, w: 0.12, d: 0.12, h: 0.11, z0: 0.19,
                    top: coneCoral, se: coneCoral.opacity(0.78), sw: coneCoral.opacity(0.6), ink: Self.outlineInk
                )
            }
            for post in geometry.posts {
                stroke(
                    context: &ctx,
                    [
                        IsoProjection.project(post.point.x, post.point.y, post.baseZ),
                        IsoProjection.project(post.point.x, post.point.y, post.topZ),
                    ],
                    color: ink,
                    width: 1.15 * detailScale
                )
            }
            for segment in geometry.tapeSegments {
                stroke(
                    context: &ctx,
                    [
                        IsoProjection.project(segment.start.x, segment.start.y, segment.startZ),
                        IsoProjection.project(segment.end.x, segment.end.y, segment.endZ),
                    ],
                    color: segment.stripe == .yellow ? yellow.opacity(0.98) : ink,
                    width: 1.7 * detailScale
                )
            }
            // Pennant flag on each post top: the flutter sells an active site.
            for (index, post) in geometry.posts.enumerated() {
                let top = IsoProjection.project(post.point.x, post.point.y, post.topZ)
                let flag = nightified(index.isMultiple(of: 2) ? CalmCityStyle.coral : CalmCityStyle.marigold, sample: sample)
                fill(
                    context: &ctx,
                    [
                        CGPoint(x: top.x, y: top.y - 0.5),
                        CGPoint(x: top.x, y: top.y + 0.35),
                        CGPoint(x: top.x + 1.5, y: top.y - 0.05),
                    ],
                    color: flag.opacity(0.95)
                )
            }
        }
        drawBody(&context)
    }


    /// Which side of the rising shells a crew member draws on, so workers
    /// pass behind the shell on the far lap and in front on the near lap.
    private enum CrewLayer {
        case behindShells
        case inFrontOfShells
    }

    /// Hard-hat crew working the rising shells: a walker laps the tape line
    /// while a second hammers the south face with dust puffs. All motion is
    /// deterministic from `date` alone.
    private func drawConstructionCrew(
        context: inout GraphicsContext,
        plot: CityPlot,
        rising: [(building: BuildingSpec, from: CGFloat, to: CGFloat)],
        layer: CrewLayer,
        date: Date,
        sample: CityPalette.Sample
    ) {
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        var workerSlots = 0
        for (buildingIndex, item) in rising.enumerated() where workerSlots < 3 {
            let building = item.building
            let bx = plot.x + building.ox
            let by = plot.y + building.oy
            // Walkers lap the tape line, which stands pad 1.2 off the walls.
            let pad: CGFloat = 1.2
            let perimeter = 2 * (building.bw + 2 * pad) + 2 * (building.bd + 2 * pad)
            guard perimeter > 0.01 else { continue }
            let lapDistance = CGFloat((time * 0.9 + Double(buildingIndex) * 2.3).truncatingRemainder(dividingBy: Double(perimeter)))
            let walker = perimeterPoint(
                x: bx - pad,
                y: by - pad,
                w: building.bw + 2 * pad,
                d: building.bd + 2 * pad,
                distance: lapDistance
            )
            let walkerInFront = walker.y > by + building.bd / 2
            if walkerInFront == (layer == .inFrontOfShells) {
                let wp = IsoProjection.project(walker.x, walker.y, 0.05)
                drawWorkerBlob(
                    context: &context,
                    at: wp,
                    heading: walker.heading,
                    date: date,
                    sample: sample
                )
            }
            workerSlots += 1
            // Hammerer on the first rising shell: bouncing strikes at the
            // south face plus a cycling dust puff at the strike point.
            if buildingIndex == 0, workerSlots < 3, layer == .inFrontOfShells {
                let hx = bx + building.bw / 2
                let hy = by + building.bd + 0.62
                let strike = reduceMotion ? 0 : abs(sin(time * 7.0)) * 0.14
                let hp = IsoProjection.project(hx, hy, 0.05 + strike)
                drawWorkerBlob(
                    context: &context,
                    at: hp,
                    heading: CGSize(width: 0, height: -1),
                    date: date,
                    sample: sample
                )
                workerSlots += 1
                if !reduceMotion {
                    let age = CGFloat((time + 0.35).truncatingRemainder(dividingBy: 0.9) / 0.9)
                    let puffCenter = IsoProjection.project(hx, by + building.bd - 0.05, 0.25)
                    let radius = 0.25 + age * 0.85
                    let puffRect = CGRect(x: puffCenter.x - radius, y: puffCenter.y - radius * 0.72, width: radius * 2, height: radius * 1.44)
                    let puffColor = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.18).opacity(Double(1 - age) * 0.4)
                    context.fill(Path(ellipseIn: puffRect), with: .color(puffColor))
                }
            }
        }
    }

    /// Maps a distance along a rectangle's perimeter to a world point and
    /// travel heading; used by the lapping construction walker.
    private func perimeterPoint(x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, distance: CGFloat) -> (x: CGFloat, y: CGFloat, heading: CGSize) {
        let perimeter = 2 * w + 2 * d
        var s = distance.truncatingRemainder(dividingBy: perimeter)
        if s < 0 { s += perimeter }
        if s < w { return (x + s, y, CGSize(width: 1, height: 0)) }
        s -= w
        if s < d { return (x + w, y + s, CGSize(width: 0, height: 1)) }
        s -= d
        if s < w { return (x + w - s, y + d, CGSize(width: -1, height: 0)) }
        s -= w
        return (x, y + d - s, CGSize(width: 0, height: -1))
    }

    /// Staged site props: a materials pallet with crates beside the first
    /// rising shell, kept to one stack per plot so busy sites stay readable.
    private func drawConstructionSiteProps(
        context: inout GraphicsContext,
        plot: CityPlot,
        rising: [(building: BuildingSpec, from: CGFloat, to: CGFloat)],
        date: Date,
        sample: CityPalette.Sample,
        speedMultiplier: Double = 1.0
    ) {
        guard let first = rising.first else { return }
        let b = first.building
        let px = plot.x + b.ox + b.bw + 0.95
        let py = plot.y + b.oy + b.bd * 0.35
        if let hoistKey = spriteAtlas.firstAvailableKey(["prop.hoist.anim", "prop.hoist"]) {
            let hoistPt = IsoProjection.project(px, py, 0)
            let phaseOffset = Double(abs(Self.byteHash(plot.id)) % 31) * 0.2
            let drawHoist: (inout GraphicsContext) -> Void = { ctx in
                _ = spriteAtlas.drawAnySprite(
                    key: hoistKey,
                    context: &ctx,
                    at: hoistPt,
                    time: date.timeIntervalSinceReferenceDate,
                    phaseOffset: phaseOffset,
                    speedMultiplier: speedMultiplier,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: sample.night > 0.2 ? 0.85 : 0.45
                )
            }
            drawHoist(&context)
            return
        }
        let wood = nightified(CalmCityStyle.road, sample: sample, attenuation: 0.05)
        let crate = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.08)
        let ink = Self.outlineInk
        let drawStack: (inout GraphicsContext) -> Void = { ctx in
            drawOutlinedVoxelBox(
                context: &ctx, at: IsoProjection.project(px, py, 0.02), w: 0.9, d: 0.7, h: 0.09, z0: 0,
                top: wood, se: wood.opacity(0.75), sw: wood.opacity(0.58), ink: ink
            )
            drawOutlinedVoxelBox(
                context: &ctx, at: IsoProjection.project(px, py, 0.02), w: 0.5, d: 0.42, h: 0.34, z0: 0.09,
                top: crate, se: crate.opacity(0.78), sw: crate.opacity(0.6), ink: ink
            )
            drawOutlinedVoxelBox(
                context: &ctx, at: IsoProjection.project(px + 0.1, py - 0.06, 0.02), w: 0.34, d: 0.3, h: 0.26, z0: 0.43,
                top: crate.opacity(0.95), se: crate.opacity(0.7), sw: crate.opacity(0.55), ink: ink
            )
        }
        drawStack(&context)
    }

    /// Blob figure in the construction uniform: hi-vis vest with a
    /// reflective chest band and a hard hat with a brim ring.
    private func drawWorkerBlob(
        context: inout GraphicsContext,
        at point: CGPoint,
        heading: CGSize,
        date: Date,
        sample: CityPalette.Sample
    ) {
        if let workerKey = spriteAtlas.firstAvailableKey(["actor.worker.work"]) {
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - 0.27, y: point.y - 0.10, width: 0.54, height: 0.20)),
                with: .color(.black.opacity(0.30))
            )
            if spriteAtlas.drawAnySprite(
                key: workerKey,
                context: &context,
                at: point,
                headingRadians: Double(atan2(heading.height, heading.width)),
                flipX: CityRenderPolicies.shouldMirrorBlob(heading: heading),
                time: date.timeIntervalSinceReferenceDate,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: 1.0
            ) {
                return
            }
        }
        let blink = !reduceMotion
            && (date.timeIntervalSinceReferenceDate + 0.6)
                .truncatingRemainder(dividingBy: 3.1) < 0.12
        let heightScale: CGFloat = blink ? 0.90 : 1
        let vest = nightified(CalmCityStyle.marigold, sample: sample)
        let hat = nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.10)
        let ink = Self.outlineInk
        let skin = Color(red: 0.99, green: 0.80, blue: 0.62)
        var figureContext = context
        if CityRenderPolicies.shouldMirrorBlob(heading: heading) {
            figureContext.concatenate(CGAffineTransform(translationX: point.x, y: 0).scaledBy(x: -1, y: 1).translatedBy(x: -point.x, y: 0))
        }
        figureContext.fill(
            Path(ellipseIn: CGRect(x: point.x - 0.27, y: point.y - 0.10, width: 0.54, height: 0.20)),
            with: .color(.black.opacity(0.30))
        )
        let bodyHeight = Self.humanWorldHeight * 0.625 * heightScale
        let headHeight = Self.humanWorldHeight * 0.375 * heightScale
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.28, d: 0.24, h: bodyHeight, z0: 0,
            top: vest, se: vest.opacity(0.75), sw: vest.opacity(0.58), ink: ink
        )
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.30, d: 0.26, h: 0.07, z0: bodyHeight * 0.55,
            top: .white.opacity(0.85), se: .white.opacity(0.65), sw: .white.opacity(0.5), ink: ink
        )
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.19, d: 0.19, h: headHeight, z0: bodyHeight,
            top: hat, se: skin.opacity(0.86), sw: skin.opacity(0.72), ink: ink
        )
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.27, d: 0.27, h: 0.055, z0: bodyHeight + headHeight,
            top: hat, se: hat.opacity(0.75), sw: hat.opacity(0.58), ink: ink
        )
    }

    /// Civic plot as one depth item: the floating sky island (its ground
    /// shadow lives in the ground layer) or the plaza slab with its halls.
    private func drawBasePlot(
        context: inout GraphicsContext,
        plot: CityPlot,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        wind: TreeWind? = nil
    ) {
        if plot.isCivic, let islandKey = civicIslandSpriteKey(for: plot) {
            let bucket = Double(plot.cpuBucket ?? 0)
            let floatZ = civicIslandFloatZ(for: plot)
            let midX = plot.x + plot.w / 2
            let midY = plot.y + plot.d / 2
            var lifted = context
            lifted.translateBy(x: 0, y: -floatZ * IsoProjection.fz)
            let islandEntry = spriteAtlas.entry(forKey: islandKey)
            let scaleMult = islandEntry?.footprintWidth.map {
                $0 > 0 ? (plot.w + plot.d) / CGFloat($0) : 1
            } ?? 1
            _ = spriteAtlas.drawAnySprite(
                key: islandKey,
                context: &lifted,
                at: IsoProjection.project(midX, midY, 0),
                sample: sample,
                litFraction: max(0.15, bucket / 4.0),
                scaleMultiplier: scaleMult
            )
            drawCivicPlot(
                context: &lifted,
                plot: plot,
                sample: sample,
                lighting: lighting,
                band: band,
                wind: wind
            )
            return
        }
        drawPlotSlab(context: &context, plot: plot, sample: sample, lighting: lighting, band: band, wind: wind)
    }

    /// Plot podium: the 0.7wu slab with its plaza surface, cobble flecks,
    /// building ground shadows, light pools, tree shadows, flowers and
    /// corner planters. Buildings and trees stand on it as separate items.
    private func drawPlotSlab(
        context: inout GraphicsContext,
        plot: CityPlot,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        wind: TreeWind? = nil
    ) {
        let hasPlazaTexture = !plot.isCivic && spriteAtlas.hasSprite(key: "ground.plaza")
        let pixelArtActive = hasPlazaTexture || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        let stoneSideBase = Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.road, 0.55)
        box(
            context: &context,
            x: plot.x,
            y: plot.y,
            w: plot.w,
            d: plot.d,
            h: 0.7,
            top: nightified(plot.isCivic ? DistrictStyle.Civic.plazaTop : CalmCityStyle.paper, sample: sample),
            se: nightified(pixelArtActive ? stoneSideBase : CalmCityStyle.road, sample: sample),
            sw: nightified(pixelArtActive ? stoneSideBase : CalmCityStyle.road, sample: sample, attenuation: 1.06)
        )
        if !plot.isCivic && (hasPlazaTexture || pixelArtActive) {
            var plazaTop = Path()
            plazaTop.addLines([
                IsoProjection.project(plot.x, plot.y, 0.7),
                IsoProjection.project(plot.x + plot.w, plot.y, 0.7),
                IsoProjection.project(plot.x + plot.w, plot.y + plot.d, 0.7),
                IsoProjection.project(plot.x, plot.y + plot.d, 0.7),
            ])
            plazaTop.closeSubpath()
            if hasPlazaTexture {
                _ = spriteAtlas.drawTiledTexture(
                    key: "ground.plaza",
                    context: &context,
                    in: plazaTop,
                    sample: sample
                )
            } else {
                let settTop = Self.mixed(DistrictStyle.Civic.plazaTop, CalmCityStyle.paper, 0.35)
                context.fill(plazaTop, with: .color(nightified(settTop, sample: sample)))
                if band != .province {
                    var joints = Path()
                    let step: CGFloat = 3.2
                    var gx = plot.x + step
                    while gx < plot.x + plot.w - 0.5 {
                        joints.move(to: IsoProjection.project(gx, plot.y + 0.3, 0.705))
                        joints.addLine(to: IsoProjection.project(gx, plot.y + plot.d - 0.3, 0.705))
                        gx += step
                    }
                    var gy = plot.y + step
                    while gy < plot.y + plot.d - 0.5 {
                        joints.move(to: IsoProjection.project(plot.x + 0.3, gy, 0.705))
                        joints.addLine(to: IsoProjection.project(plot.x + plot.w - 0.3, gy, 0.705))
                        gy += step
                    }
                    context.stroke(joints, with: .color(CalmCityStyle.ink.color.opacity(0.065)), lineWidth: 0.45)
                }
            }
            context.stroke(plazaTop, with: .color(CalmCityStyle.ink.color.opacity(0.18)), lineWidth: 0.9)
        }
        let x = plot.x + 0.25, y = plot.y + 0.25
        let farX = plot.x + plot.w - 0.25, farY = plot.y + plot.d - 0.25
        stroke(context: &context, [IsoProjection.project(x, y, 0.71), IsoProjection.project(farX, y, 0.71),
                                   IsoProjection.project(farX, farY, 0.71), IsoProjection.project(x, farY, 0.71),
                                   IsoProjection.project(x, y, 0.71)],
               color: (hasPlazaTexture || pixelArtActive)
                ? CalmCityStyle.ink.color.opacity(0.18)
                : nightified(Self.mixed(CalmCityStyle.road, CalmCityStyle.paper, 0.4), sample: sample),
               width: 0.6)
        if plot.isCivic {
            drawCivicPlot(context: &context, plot: plot, sample: sample, lighting: lighting, band: band, wind: wind)
            return
        }
        // Same pavilion set at every zoom band: culling to the tallest at
        // province made buildings visibly pop out of existence on zoom-out.
        // Density stages reveal extras beyond the baseline silhouette.
        let stage = densityStage(for: plot)
        let pavilions = visiblePavilions(for: plot)
        let hasHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist")
        let hasAnimatedHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist.anim")
        if band != .province, !hasPlazaTexture,
           pavilions.indices.contains(where: { buildingSpriteKey(for: plot, buildingIndex: $0) != nil }) {
            let fleckColor = CalmCityStyle.ink.color.opacity(0.055)
            let footprints = pavilions.map {
                CGRect(x: plot.x + $0.ox - 0.3, y: plot.y + $0.oy - 0.3, width: $0.bw + 0.6, height: $0.bd + 0.6)
            }
            var placed = 0
            for candidate in 0..<18 where placed < 5 {
                let hash = UInt(bitPattern: Self.byteHash("\(plot.id)-cobble-\(candidate)"))
                let fx = plot.x + 0.8 + CGFloat(hash % 991) / 991 * max(0.5, plot.w - 2.2)
                let fy = plot.y + 0.8 + CGFloat((hash >> 10) % 983) / 983 * max(0.5, plot.d - 2.2)
                guard !footprints.contains(where: { $0.contains(CGPoint(x: fx, y: fy)) }) else { continue }
                let cw: CGFloat = 0.42 + CGFloat((hash >> 20) % 5) * 0.06
                let cd: CGFloat = 0.34 + CGFloat((hash >> 23) % 4) * 0.05
                fill(
                    context: &context,
                    [
                        IsoProjection.project(fx, fy, 0.71),
                        IsoProjection.project(fx + cw, fy, 0.71),
                        IsoProjection.project(fx + cw, fy + cd, 0.71),
                        IsoProjection.project(fx, fy + cd, 0.71),
                    ],
                    color: fleckColor
                )
                placed += 1
            }
        }
        let visibleCompletePavilions = pavilions.filter { building in
            let tierCount = max(1, building.tiers.count)
            let visibleTiers = CityDensity.visibleTierCount(
                revealStage: building.revealStage,
                tierCount: tierCount,
                stage: stage
            )
            let complete = visibleTiers >= tierCount
            return complete || !(hasHoistSprite || hasAnimatedHoistSprite)
        }
        for building in visibleCompletePavilions {
            let x = plot.x + building.ox, y = plot.y + building.oy, w = building.bw, d = building.bd
            fill(context: &context, [IsoProjection.project(x + w, y, 0.71), IsoProjection.project(x + w + 0.6, y, 0.71),
                                     IsoProjection.project(x + w + 0.6, y + d + 0.6, 0.71), IsoProjection.project(x, y + d + 0.6, 0.71),
                                     IsoProjection.project(x, y + d, 0.71), IsoProjection.project(x + w, y + d, 0.71)],
                 color: CalmCityStyle.ink.color.opacity(0.10 * (1 - 0.5 * sample.night)))
        }
        drawBuildingLightPools(
            context: &context,
            pavilions: visibleCompletePavilions,
            plot: plot,
            lighting: lighting,
            sample: sample,
            band: band
        )
        let shadowCasterCount = CityRenderPolicies.shadowCasterCount(
            buildingCount: pavilions.count,
            band: band
        )
        for building in pavilions.prefix(shadowCasterCount) {
            let tierCount = max(1, building.tiers.count)
            let visibleTiers = CityDensity.visibleTierCount(
                revealStage: building.revealStage,
                tierCount: tierCount,
                stage: stage
            )
            let complete = visibleTiers >= tierCount
            let buildingIndex = plot.buildings.firstIndex(of: building) ?? 0
            let hasBuildingSprite = complete && buildingSpriteKey(for: plot, buildingIndex: buildingIndex) != nil
            let hoistReplacement = !complete && (hasHoistSprite || hasAnimatedHoistSprite)
            if hoistReplacement { continue }
            let fraction: CGFloat = complete
                ? 1
                : building.tiers.indices.contains(visibleTiers - 1) ? building.tiers[visibleTiers - 1].f1 : 1
            if let shadow = Self.realtimeShadowQuad(
                x: plot.x + building.ox,
                y: plot.y + building.oy,
                bw: building.bw,
                bd: building.bd,
                h: min(building.h, Self.maxBuildingWorldHeight) * fraction,
                lighting: lighting,
                offsetScale: hasBuildingSprite ? 0.42 : 1.0
            ) {
                fill(
                    context: &context,
                    shadow,
                    color: CalmCityStyle.ink.color.opacity(lighting.shadowOpacity * (hasBuildingSprite ? 0.50 : 1.0))
                )
            }
        }
        for tree in plot.trees where CityDensity.isRevealed(tree.revealStage, at: stage) {
            drawTreeShadow(context: &context, tree: tree, sample: sample)
        }
        if band != .province {
            drawFlowerDots(context: &context, plot: plot, sample: sample)
            drawCornerPlanters(context: &context, plot: plot, sample: sample, lighting: lighting)
        }
    }

    /// One pavilion standing on its podium: pixel-art sprite, hoist, or
    /// the voxel tower with lid, crown, chimney, roof clutter, windows and
    /// operation dressing.
    private func drawPlotBuilding(
        context: inout GraphicsContext,
        plot: CityPlot,
        building: BuildingSpec,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        wind: TreeWind? = nil
    ) {
        let stage = densityStage(for: plot)
        let chimneyHost = visiblePavilions(for: plot).max(by: { $0.h < $1.h })
        let district = CityAtlasLayout.kind(for: plot.node)
        let hasHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist")
        let hasAnimatedHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist.anim")
        let state = CalmCityStyle.buildingState(for: plot)
        let tierCount = max(1, building.tiers.count)
        let visibleTiers = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: stage)
        let complete = visibleTiers >= tierCount
        let sx = plot.x + building.ox, sy = plot.y + building.oy
        let buildingIndex = plot.buildings.firstIndex(of: building) ?? 0
        let spriteKey = buildingSpriteKey(for: plot, buildingIndex: buildingIndex)
        if complete, let spriteKey {
            let jobPressure = state == .allocated ? CityWindows.runningJobPressure(for: plot.node) : 0
            let litFraction = (state == .allocated && jobPressure > 0)
                ? max(0.25, 0.35 * jobPressure + 0.65 * CityWindows.occupancyFraction(jobPressure: jobPressure, t: sample.t))
                : 0
            let entry = spriteAtlas.entry(forKey: spriteKey)
            let scaleMult = entry?.footprintWidth.map { $0 > 0 ? (building.bw + building.bd) / CGFloat($0) : 1 } ?? 1
            let anchor = IsoProjection.project(sx + building.bw / 2, sy + building.bd / 2, 0)
            if let entry {
                drawSpriteContactSeam(
                    context: &context,
                    at: anchor,
                    entry: entry,
                    scaleMultiplier: scaleMult,
                    opacity: 0.28
                )
            }
            if spriteAtlas.drawStaticSprite(
                key: spriteKey,
                context: &context,
                at: anchor,
                sample: sample,
                litFraction: litFraction,
                scaleMultiplier: scaleMult
            ) {
                return
            }
        } else if !complete, hasAnimatedHoistSprite {
            // Rendered in drawLiveOverlay via prop.hoist.anim.
            return
        } else if !complete, hasHoistSprite {
            let anchor = IsoProjection.project(sx + building.bw / 2, sy + building.bd / 2, 0)
            let hoistScale = max(0.35, (building.bw + building.bd) / 10.0)
            if spriteAtlas.drawStaticSprite(
                key: "prop.hoist",
                context: &context,
                at: anchor,
                sample: sample,
                litFraction: 0.25,
                scaleMultiplier: hoistScale
            ) {
                return
            }
        }
        let facade = state == .unknown
            ? Self.mixed(building.facade, RGB(r: 151, g: 158, b: 164), 0.88)
            : building.facade
        let base = CalmCityStyle.pavilionBase(facade: facade)
        var faces = CityPalette.faceColors(base: base, sample: sample, lighting: lighting, nightAttenuation: 0.92)
        let jobPressure = state == .allocated ? CityWindows.runningJobPressure(for: plot.node) : 0
        let occupancy = CityWindows.occupancyFraction(jobPressure: jobPressure, t: sample.t)
        faces.left = CityPalette.localLightLift(faces.left, lighting: lighting, utilization: occupancy)
        faces.right = CityPalette.localLightLift(faces.right, lighting: lighting, utilization: occupancy)
        if !complete {
            // A rising shell is wrapped in unbleached site sheeting, so
            // it reads as work in progress rather than a blank volume.
            let sheeting = Self.mixed(CalmCityStyle.paper, CalmCityStyle.soilDeep, 0.38)
            faces = CityPalette.faceColors(base: sheeting, sample: sample, lighting: lighting, nightAttenuation: 0.92)
        }
        let heightFraction: CGFloat = complete
            ? 1
            : building.tiers.indices.contains(visibleTiers - 1) ? building.tiers[visibleTiers - 1].f1 : 1
        let height = min(building.h, Self.maxBuildingWorldHeight) * heightFraction
        let crown = Self.crownHeight(for: building, tallest: chimneyHost, district: district)
        outlinedVoxelBox(
            context: &context,
            x: plot.x + building.ox,
            y: plot.y + building.oy,
            w: building.bw,
            d: building.bd,
            h: height,
            top: faces.top.color,
            se: faces.right.color,
            sw: faces.left.color,
            outlineWidth: 0.8
        )
        // Tile cap: a slightly overhanging kawara-toned roof slab. Every
        // district shares the tile, so the skyline reads as one town.
        // Rising density buildings stay capless until their final tier
        // lands, so they read as under construction.
        if complete {
            let lidBase = CalmCityStyle.roofBase(wall: base)
            let lidFaces = CityPalette.faceColors(base: lidBase, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            let overhang: CGFloat = 0.22
            outlinedVoxelBox(
                context: &context,
                x: sx - overhang,
                y: sy - overhang,
                w: building.bw + overhang * 2,
                d: building.bd + overhang * 2,
                h: height + 0.5,
                z0: height,
                top: lidFaces.top.color,
                se: lidFaces.right.color,
                sw: lidFaces.left.color,
                outlineWidth: 0.8
            )
            let lidZ = height + 0.5
            let near = IsoProjection.project(sx + building.bw + overhang, sy + building.bd + overhang, lidZ)
            let sunEdge = sample.diffuseLeft >= sample.diffuseRight
                ? IsoProjection.project(sx - overhang, sy + building.bd + overhang, lidZ)
                : IsoProjection.project(sx + building.bw + overhang, sy - overhang, lidZ)
            stroke(context: &context, [near, sunEdge], color: CalmCityStyle.paper.color.opacity(0.35 - 0.23 * sample.night), width: 0.6)
            if crown > 0 {
                outlinedVoxelBox(context: &context, x: sx + building.bw * 0.14, y: sy + building.bd * 0.14,
                                 w: building.bw * 0.72, d: building.bd * 0.72, h: lidZ + crown, z0: lidZ,
                                 top: lidFaces.top.color, se: lidFaces.right.color, sw: lidFaces.left.color, outlineWidth: 0.8)
            }
        } else if height > 0.6 {
            // Unfinished pavilion: an indigo site-cloth band under the
            // open top plus scaffold poles along the front face, so
            // settled mid-rise shells read as active construction sites
            // rather than capless boxes.
            let wrapBase = Self.mixed(CalmCityStyle.tile, CalmCityStyle.paper, 0.42)
            let wrapFaces = CityPalette.faceColors(base: wrapBase, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            outlinedVoxelBox(
                context: &context,
                x: sx - 0.05,
                y: sy - 0.05,
                w: building.bw + 0.1,
                d: building.bd + 0.1,
                h: height + 0.1,
                z0: height - min(0.55, height - 0.2),
                top: wrapFaces.top.color,
                se: wrapFaces.right.color,
                sw: wrapFaces.left.color,
                outlineWidth: 0.5
            )
            // Bare frame: floor slabs ruled across both visible faces.
            var frame = Path()
            var slabZ: CGFloat = 1.5
            while slabZ < height - 0.75 {
                frame.move(to: IsoProjection.project(sx, sy + building.bd, slabZ))
                frame.addLine(to: IsoProjection.project(sx + building.bw, sy + building.bd, slabZ))
                frame.addLine(to: IsoProjection.project(sx + building.bw, sy, slabZ))
                slabZ += 1.5
            }
            context.stroke(frame, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.42)), lineWidth: 0.35)
            let poleCount = max(2, Int(building.bw / 1.9))
            let woodTop = nightColor(150, 112, 70, sample: sample)
            let woodSe = nightColor(118, 86, 52, sample: sample)
            let woodSw = nightColor(100, 72, 44, sample: sample)
            for poleIndex in 0..<poleCount {
                let px = sx + 0.45 + CGFloat(poleIndex) * (building.bw - 0.9) / CGFloat(max(1, poleCount - 1))
                box(
                    context: &context,
                    x: px,
                    y: sy + building.bd + 0.18,
                    w: 0.09,
                    d: 0.09,
                    h: height + 0.5,
                    top: woodTop,
                    se: woodSe,
                    sw: woodSw
                )
            }
        }
        // Brick chimney on the plot's tallest pavilion: anchors the live
        // smoke puffs. Geometry-only (plot-id hash), so the retained base
        // stays byte-identical when jobs change.
        if complete, building == chimneyHost,
           UInt(bitPattern: Self.byteHash("\(plot.id)-smokes")) % 2 == 0 {
            let brick = Self.mixed(CalmCityStyle.coral, base, 0.35)
            let brickFaces = CityPalette.faceColors(base: brick, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            outlinedVoxelBox(
                context: &context,
                x: sx + building.bw * 0.28 - 0.35,
                y: sy + building.bd * 0.30 - 0.35,
                w: 0.7,
                d: 0.7,
                h: height + crown + 1.35,
                z0: height + crown + 0.4,
                top: brickFaces.top.color,
                se: brickFaces.right.color,
                sw: brickFaces.left.color,
                outlineWidth: 0.8
            )
        }
        // Roof clutter: a hashed AC unit (and sometimes a slim vent) on
        // wider roofs breaks up the empty lid slabs. Geometry-only.
        let clutterHash = UInt(bitPattern: Self.byteHash("\(plot.id)-roof-\(building.ox)-\(building.oy)"))
        if complete, building.bw > 2.4, clutterHash % 4 != 0 {
            let grey = Self.mixed(CalmCityStyle.ink, CalmCityStyle.paper, 0.72)
            let greyFaces = CityPalette.faceColors(base: grey, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            let inset: CGFloat = crown > 0 ? 0.14 : 0
            let roofW = building.bw * (1 - 2 * inset), roofD = building.bd * (1 - 2 * inset)
            let ux = sx + building.bw * inset + 0.15 + CGFloat(clutterHash % 61) / 61 * max(0, roofW - 1.8)
            let uy = sy + building.bd * inset + 0.15 + CGFloat((clutterHash >> 8) % 61) / 61 * max(0, roofD - 1.15)
            outlinedVoxelBox(
                context: &context,
                x: ux, y: uy, w: 0.85, d: 0.85,
                h: height + crown + 1.05, z0: height + crown + 0.5,
                top: greyFaces.top.color, se: greyFaces.right.color, sw: greyFaces.left.color,
                outlineWidth: 0.55
            )
            if clutterHash % 3 == 0 {
                outlinedVoxelBox(
                    context: &context,
                    x: ux + 1.1, y: uy + 0.15, w: 0.4, d: 0.4,
                    h: height + crown + 1.45, z0: height + crown + 0.5,
                    top: greyFaces.top.color, se: greyFaces.right.color, sw: greyFaces.left.color,
                    outlineWidth: 0.55
                )
            }
        }
        if complete {
            drawPavilionWindows(context: &context, plot: plot, building: building, height: height, sample: sample)
            drawBuildingOperation(context: &context, plot: plot, x: sx, y: sy, w: building.bw, d: building.bd, height: height, sample: sample)
        }
    }

    /// Emissive glazing bypasses diffuse wall shading; unlit glass follows the same palette night bucket.
    private struct CivicGlazing {
        let litCount: Int
        let warm: Color
        let cool: Color

        init(plot: CityPlot, sample: CityPalette.Sample) {
            // Integer ceil(n*b/4); adjacent measurements in the same bucket
            // must bake exactly the same glass and therefore the same image.
            litCount = (plot.civicArchetype.paneCount * (plot.cpuBucket ?? 0) + 3) / 4
            warm = CityRenderer.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.45 + 0.55 * sample.night).color
            cool = CityRenderer.mixed(DistrictStyle.Civic.glassDay, DistrictStyle.Civic.glassNight, sample.night).color
        }

        func pane(_ index: Int) -> Color { index < litCount ? warm : cool }
    }

    private func drawSpriteContactSeam(
        context: inout GraphicsContext,
        at anchor: CGPoint,
        entry: CitySpriteAtlas.SpriteEntry,
        scaleMultiplier: CGFloat = 1,
        opacity: Double
    ) {
        let wPt = CGFloat(entry.worldWidth ?? 9.5) * IsoProjection.s * scaleMultiplier
        let aspect = CGFloat(entry.pixelHeight ?? 280) / CGFloat(max(1, entry.pixelWidth ?? 240))
        let hPt = wPt * aspect
        let ay = CGFloat(entry.anchorY ?? 0.85)
        let bottomY = anchor.y + (1 - ay) * hPt + 0.7
        let halfW = wPt * 0.49
        let halfH = halfW * (IsoProjection.fy / IsoProjection.s)
        fill(
            context: &context,
            [
                CGPoint(x: anchor.x, y: bottomY - halfH * 2),
                CGPoint(x: anchor.x + halfW, y: bottomY - halfH),
                CGPoint(x: anchor.x, y: bottomY),
                CGPoint(x: anchor.x - halfW, y: bottomY - halfH),
            ],
            color: CalmCityStyle.ink.color.opacity(opacity)
        )
    }

    private func drawCivicHallContactSeam(
        context: inout GraphicsContext,
        type: CivicArchetype,
        halls: [CivicMass],
        center: CGPoint,
        entry: CitySpriteAtlas.SpriteEntry,
        opacity: Double
    ) {
        guard type == .workshop, halls.count >= 2 else {
            drawSpriteContactSeam(context: &context, at: center, entry: entry, opacity: opacity)
            return
        }
        let wPt = CGFloat(entry.worldWidth ?? 14.8) * IsoProjection.s
        let aspect = CGFloat(entry.pixelHeight ?? 269) / CGFloat(max(1, entry.pixelWidth ?? 320))
        let hPt = wPt * aspect
        let ay = CGFloat(entry.anchorY ?? 0.8)
        let bottomY = center.y + (1 - ay) * hPt + 0.7
        // Workshop has two parallel wings with an open front courtyard notch.
        for (dxFrac, dyFrac, wFrac) in [(-0.22, -0.05, 0.25), (0.14, 0.0, 0.34)] as [(CGFloat, CGFloat, CGFloat)] {
            let cx = center.x + wPt * dxFrac
            let by = bottomY + hPt * dyFrac
            let halfW = wPt * wFrac
            let halfH = halfW * (IsoProjection.fy / IsoProjection.s)
            fill(
                context: &context,
                [
                    CGPoint(x: cx, y: by - halfH * 2),
                    CGPoint(x: cx + halfW, y: by - halfH),
                    CGPoint(x: cx, y: by),
                    CGPoint(x: cx - halfW, y: by - halfH),
                ],
                color: CalmCityStyle.ink.color.opacity(opacity)
            )
        }
    }

    /// Work in lot-local xy and z above the plinth. The layout's solids are
    /// also the occluder footprints and the anchors used by live machinery.
    private func drawCivicPlot(context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample,
                               lighting: CityLighting.Sample, band: ZoomBand, wind: TreeWind? = nil) {
        let type = plot.civicArchetype, halls = type.halls
        let glass = CivicGlazing(plot: plot, sample: sample)
        let state = CalmCityStyle.buildingState(for: plot)
        let onFloatingIsland = civicIslandSpriteKey(for: plot) != nil
        let hallNudge: CGFloat = onFloatingIsland ? -0.8 : 0
        let civicKey = spriteAtlas.firstAvailableKey([
            "building.civic.\(type.rawValue).\(state.rawValue)",
            "building.civic.\(type.rawValue)",
        ])
        if civicKey != nil && onFloatingIsland {
            let minX = halls.map(\.x).min() ?? 0
            let maxX = halls.map { $0.x + $0.w }.max() ?? 22
            let minY = halls.map(\.y).min() ?? 0
            let maxY = halls.map { $0.y + $0.d }.max() ?? 16
            let midX = (minX + maxX) / 2
            let midY = (minY + maxY) / 2
            let spanWorld = (maxX - minX) + (maxY - minY)
            let spriteWorld = CGFloat(spriteAtlas.entry(forKey: civicKey ?? "")?.worldWidth ?? 14.8)
            let footprintScale = spanWorld > 0 ? min(1.0, (spriteWorld / spanWorld) * 0.92) : 0.56
            for mass in halls {
                let sw = mass.w * footprintScale
                let sd = mass.d * footprintScale
                let sx = midX + (mass.x - midX) * footprintScale + hallNudge
                let sy = midY + (mass.y - midY) * footprintScale + hallNudge
                if let shadow = Self.realtimeShadowQuad(
                    x: plot.x + sx,
                    y: plot.y + sy,
                    bw: sw,
                    bd: sd,
                    h: mass.roofH,
                    lighting: lighting,
                    offsetScale: 0.38
                ) {
                    fill(context: &context, shadow, color: CalmCityStyle.ink.color.opacity(lighting.shadowOpacity * 0.45))
                }
            }
        } else {
            for mass in halls {
                if let shadow = Self.realtimeShadowQuad(
                    x: plot.x + mass.x,
                    y: plot.y + mass.y,
                    bw: mass.w,
                    bd: mass.d,
                    h: mass.roofH,
                    lighting: lighting,
                    offsetScale: civicKey != nil ? 0.42 : 1.0
                ) {
                    fill(
                        context: &context,
                        shadow,
                        color: CalmCityStyle.ink.color.opacity(lighting.shadowOpacity * (civicKey != nil ? 0.50 : 1.0))
                    )
                }
            }
        }
        var ctx = context
        ctx.translateBy(x: (plot.x - plot.y) * IsoProjection.s,
                        y: (plot.x + plot.y) * IsoProjection.fy - CivicArchetype.slabHeight * IsoProjection.fz)
        func shell(_ mass: CivicMass, flatLid: Bool) {
            civicBox(context: &ctx, x: mass.x, y: mass.y, w: mass.w, d: mass.d, bottom: 0, top: mass.h,
                     token: CalmCityStyle.pavilionBase(facade: mass.facade), sample: sample, lighting: lighting)
            if flatLid {
                civicBox(context: &ctx, x: mass.x, y: mass.y, w: mass.w, d: mass.d, bottom: mass.h, top: mass.roofH,
                         token: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
            }
        }
        func operation(_ mass: CivicMass, main: Bool) {
            if state == .unknown || (state == .drained && main) {
                // The original repair decks / fog are authored with a 0.72wu
                // podium. Rebase that origin to this hall's plaza surface.
                var ops = ctx
                ops.translateBy(x: 0, y: 0.72 * IsoProjection.fz)
                drawBuildingOperation(context: &ops, plot: plot, x: mass.x, y: mass.y, w: mass.w, d: mass.d,
                                      height: mass.h + 0.72, sample: sample)
            } else {
                drawCivicDoor(context: &ctx, mass: mass, mode: plot.mode, sample: sample)
            }
        }
        func chimney(_ mass: CivicMass, from roof: CGFloat) {
            // The lower flue is inside the hall, not a brick overprint of the
            // roof. Only the portion protruding above the roof is visible.
            civicBox(context: &ctx, x: mass.x, y: mass.y, w: mass.w, d: mass.d, bottom: roof, top: mass.h - 0.2,
                     token: Self.mixed(DistrictStyle.Civic.clayBrick, CalmCityStyle.ink, 0.2), sample: sample, lighting: lighting)
            civicBox(context: &ctx, x: mass.x - 0.1, y: mass.y - 0.1, w: mass.w + 0.2, d: mass.d + 0.2,
                     bottom: mass.h - 0.2, top: mass.h, token: Self.mixed(CalmCityStyle.ink, CalmCityStyle.paper, 0.3),
                     sample: sample, lighting: lighting)
        }
        func tree(_ tree: Tree, formal: Bool) {
            drawTree(context: &ctx, tree: Tree(x: tree.x - plot.x, y: tree.y - plot.y, size: tree.size), sample: sample, lollipop: formal, band: band, wind: wind)
        }
        var drewCivicSprite = false
        if let civicKey {
            let minX = halls.map(\.x).min() ?? 0
            let maxX = halls.map { $0.x + $0.w }.max() ?? 22
            let minY = halls.map(\.y).min() ?? 0
            let maxY = halls.map { $0.y + $0.d }.max() ?? 16
            let center = IsoProjection.project((minX + maxX) / 2 + hallNudge, (minY + maxY) / 2 + hallNudge, 0)
            let cpuBucket = plot.cpuBucket ?? 0
            let litFraction = (state == .allocated && cpuBucket > 0) ? max(0.25, Double(cpuBucket) / 4.0) : 0
            if let entry = spriteAtlas.entry(forKey: civicKey) {
                drawCivicHallContactSeam(
                    context: &ctx,
                    type: type,
                    halls: halls,
                    center: center,
                    entry: entry,
                    opacity: 0.30
                )
            }
            if spriteAtlas.drawStaticSprite(key: civicKey, context: &ctx, at: center, sample: sample, litFraction: litFraction) {
                for t in plot.trees {
                    if onFloatingIsland {
                        let lx = plot.w * 0.5 + (t.x - plot.x - plot.w * 0.5) * 0.62
                        let ly = plot.d * 0.5 + (t.y - plot.y - plot.d * 0.5) * 0.62
                        drawTree(
                            context: &ctx,
                            tree: Tree(x: lx, y: ly, size: t.size * 0.85),
                            sample: sample,
                            lollipop: t.y >= plot.y + 12,
                            band: band,
                            wind: wind
                        )
                    } else {
                        tree(t, formal: t.y >= plot.y + 12)
                    }
                }
                drewCivicSprite = true
            }
        }
        if !drewCivicSprite {
            switch type {
            case .assembly:
                let hall = halls[0], annex = halls[1]
                shell(hall, flatLid: false)
                outlinedSawtoothRow(context: &ctx, x: hall.x, y: hall.y, w: hall.w, d: hall.d, baseH: hall.h,
                                    toothH: hall.roofH - hall.h, teeth: type.paneCount, glass: glass, sample: sample, lighting: lighting)
                if let stack = type.chimney {
                    let pitch = hall.w / CGFloat(type.paneCount)
                    let run = (stack.x + stack.w / 2 - hall.x).truncatingRemainder(dividingBy: pitch) / pitch
                    chimney(stack, from: hall.h + run * (hall.roofH - hall.h))
                }
                operation(hall, main: true)
                shell(annex, flatLid: true)
                for vent in Self.annexVents {
                    civicBox(context: &ctx, x: vent.x - 0.35, y: vent.y - 0.35, w: 0.7, d: 0.7, bottom: annex.roofH,
                             top: annex.roofH + 0.5, token: DistrictStyle.Civic.roofZinc, sample: sample, lighting: lighting)
                }
                operation(annex, main: false)

            case .workshop:
                // Shed one, linking passage, then shed two (nearer camera).
                for i in [0, 2, 1] {
                    let shed = halls[i]
                    shell(shed, flatLid: i == 2)
                    if i != 2 {
                        outlinedGablePrism(context: &ctx, x: shed.x, y: shed.y, w: shed.w, d: shed.d, eaveH: shed.h,
                                           ridgeH: shed.roofH, ridgeAxis: .vertical, facade: shed.facade, sample: sample, lighting: lighting)
                        drawWorkshopGlazing(context: &ctx, shed: shed, offset: i * 3, glass: glass, sample: sample)
                        if i == 1, let stack = type.chimney {
                            let fromRidge = abs(stack.x + stack.w / 2 - (shed.x + shed.w / 2)) / (shed.w / 2)
                            chimney(stack, from: shed.roofH - fromRidge * (shed.roofH - shed.h))
                        }
                    }
                    operation(shed, main: i == 0)
                }

            case .courtyard:
                let back = halls[0], left = halls[1], right = halls[2]
                shell(back, flatLid: true)
                civicBox(context: &ctx, x: 7, y: 3.4, w: 8, d: 1.8, bottom: 2.2, top: 2.9,
                         token: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
                for i in 0..<3 {
                    let start = 7 + CGFloat(i) * 8 / 3
                    civicFace(context: &ctx, x: start + 0.07, y: 5.2, w: 8 / 3.0 - 0.14, bottom: 2.24, top: 2.85, color: glass.pane(i))
                }
                operation(back, main: true)
                shell(left, flatLid: true)
                operation(left, main: false)
                if band != .province && spriteAtlas.hasSprite(key: "prop.fountain.anim") {
                    // Animated brass gear-fountain renders in drawLiveOverlay.
                } else if let fountainKey = spriteAtlas.firstAvailableKey(["prop.fountain"]) {
                    _ = spriteAtlas.drawStaticSprite(
                        key: fountainKey,
                        context: &ctx,
                        at: IsoProjection.project(11, 10.6, 0),
                        sample: sample,
                        litFraction: sample.night > 0.2 ? 0.5 : 0.0
                    )
                } else {
                    let fountain = Self.civicEllipse(x: 11, y: 10.6, z: 0.04, width: 1.2, height: 0.6, vertical: false)
                    ctx.fill(fountain, with: .color(nightified(CalmCityStyle.water, sample: sample)))
                    ctx.stroke(fountain, with: .color(Self.outlineInk), lineWidth: 0.8)
                }
                for t in plot.trees where t.y < plot.y + 12 { tree(t, formal: false) }
                shell(right, flatLid: true)
                operation(right, main: false)
            }
            for t in plot.trees where t.y >= plot.y + 12 { tree(t, formal: true) }
        }
        let silo = type.silo
        let islandKey = civicIslandSpriteKey(for: plot)
        let siloOffset = civicIslandSiloOffset(for: plot, islandKey: islandKey)
        let shiftedSilo = CivicMass(
            x: silo.x + siloOffset.dx,
            y: silo.y + siloOffset.dy,
            w: silo.w,
            d: silo.d,
            h: silo.h,
            roofH: silo.roofH,
            facade: silo.facade
        )
        if let siloKey = spriteAtlas.firstAvailableKey([
            "building.civic.silo.\(state.rawValue)",
            "building.civic.silo",
        ]) {
            let siloCenter = IsoProjection.project(
                shiftedSilo.x + shiftedSilo.w / 2,
                shiftedSilo.y + shiftedSilo.d / 2,
                0
            )
            let memLit = Double(plot.memoryBucket ?? 0) / 4.0
            if let siloEntry = spriteAtlas.entry(forKey: siloKey) {
                let wPt = CGFloat(siloEntry.worldWidth ?? 2.8) * IsoProjection.s
                let aspect = CGFloat(siloEntry.pixelHeight ?? 320) / CGFloat(max(1, siloEntry.pixelWidth ?? 138))
                let hPt = wPt * aspect
                let ay = CGFloat(siloEntry.anchorY ?? 0.88)
                let bottomY = siloCenter.y + (1 - ay) * hPt + 0.7
                let rx = wPt * 0.52
                let ry = rx * (IsoProjection.fy / IsoProjection.s) * 0.65
                ctx.fill(
                    Path(ellipseIn: CGRect(x: siloCenter.x - rx, y: bottomY - ry * 1.9, width: rx * 2, height: ry * 2)),
                    with: .color(CalmCityStyle.ink.color.opacity(0.30))
                )
            }
            if !spriteAtlas.drawStaticSprite(key: siloKey, context: &ctx, at: siloCenter, sample: sample, litFraction: memLit) {
                drawCivicSilo(context: &ctx, silo: shiftedSilo, memoryBucket: plot.memoryBucket, sample: sample, lighting: lighting)
            }
        } else {
            drawCivicSilo(context: &ctx, silo: shiftedSilo, memoryBucket: plot.memoryBucket, sample: sample, lighting: lighting)
        }
        if band != .province, !onFloatingIsland {
            drawFlowerDots(context: &context, plot: plot, sample: sample)
            drawCornerPlanters(context: &context, plot: plot, sample: sample, lighting: lighting)
        }
    }

    private func drawCivicDoor(context: inout GraphicsContext, mass: CivicMass, mode: CityMode, sample: CityPalette.Sample) {
        let x = mass.x + (mass.w - 1.6) / 2, y = mass.y + mass.d, h = min(1.6, mass.h * 0.62)
        let trim = nightified(DistrictStyle.Civic.trimPaper, sample: sample)
        let ink = nightified(CalmCityStyle.ink, sample: sample)
        civicFace(context: &context, x: x - 0.15, y: y, w: 1.9, bottom: 0, top: h + 0.15, color: trim)
        civicFace(context: &context, x: x, y: y, w: 1.6, bottom: 0, top: h,
                  color: mode == .vacant ? ink.opacity(0.55) : trim)
        if mode == .vacant {
            for direction: CGFloat in [-1, 1] {
                let hinge = direction < 0 ? x : x + 1.6
                outlinedFacet(context: &context, [IsoProjection.project(hinge, y), IsoProjection.project(hinge + direction * 0.18, y + 0.6),
                                                  IsoProjection.project(hinge + direction * 0.18, y + 0.6, h), IsoProjection.project(hinge, y, h)],
                              color: trim)
            }
        } else {
            stroke(context: &context, [IsoProjection.project(x + 0.8, y), IsoProjection.project(x + 0.8, y, h)],
                   color: Self.outlineInk, width: 0.6)
            if mode == .lit {
                civicFace(context: &context, x: x + 0.08, y: y, w: 1.44, bottom: h * 0.73, top: h - 0.05,
                          color: CalmCityStyle.marigold.color)
            }
        }
    }

    private func drawWorkshopGlazing(context: inout GraphicsContext, shed: CivicMass, offset: Int,
                                     glass: CivicGlazing, sample: CityPalette.Sample) {
        let ridge = shed.x + shed.w / 2
        let edgeZ = shed.roofH - 0.3 * (shed.roofH - shed.h) / (shed.w / 2)
        // Split the strip at the ridge so both halves follow the tile pitch.
        // Near (+y) panes project farther left on the screen.
        for i in 0..<3 {
            let y = shed.y + CGFloat(2 - i) * shed.d / 3 + 0.09, end = y + shed.d / 3 - 0.18
            let color = glass.pane(offset + i)
            for edge in [ridge - 0.3, ridge + 0.3] {
                fill(context: &context, [IsoProjection.project(edge, y, edgeZ), IsoProjection.project(ridge, y, shed.roofH),
                                         IsoProjection.project(ridge, end, shed.roofH), IsoProjection.project(edge, end, edgeZ)], color: color)
            }
        }
        let y = shed.y + shed.d
        let frame = Self.civicEllipse(x: ridge, y: y, z: 2.7, width: 1.2, height: 1.2, vertical: true)
        context.fill(frame, with: .color(nightified(DistrictStyle.Civic.trimPaper, sample: sample)))
        context.stroke(frame, with: .color(Self.outlineInk), lineWidth: 0.8)
        context.fill(Self.civicEllipse(x: ridge, y: y, z: 2.7, width: 0.7, height: 0.7, vertical: true), with: .color(glass.cool))
    }

    private func drawCivicSilo(context: inout GraphicsContext, silo: CivicMass, memoryBucket: Int?,
                               sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        let x = silo.x, y = silo.y, w = silo.w, d = silo.d, h = silo.h
        civicBox(context: &context, x: x, y: y, w: w, d: d, bottom: 0, top: h,
                 token: CalmCityStyle.pavilionBase(facade: silo.facade), sample: sample, lighting: lighting)
        let roof = CityPalette.faceColors(base: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
        let a = IsoProjection.project(x, y, h), b = IsoProjection.project(x + w, y, h)
        let c = IsoProjection.project(x + w, y + d, h), e = IsoProjection.project(x, y + d, h)
        let peak = IsoProjection.project(x + w / 2, y + d / 2, silo.roofH)
        outlinedFacet(context: &context, [a, b, peak], color: roof.top.color)
        outlinedFacet(context: &context, [e, a, peak], color: roof.top.color)
        outlinedFacet(context: &context, [b, c, peak], color: roof.right.color)
        outlinedFacet(context: &context, [c, e, peak], color: roof.left.color)
        let bucket = memoryBucket ?? 0
        let level = 0.3 + (h - 0.6) * CGFloat(bucket) / 4
        if bucket < 4 {
            civicFace(context: &context, x: x + 0.18, y: y + d, w: w - 0.36, bottom: level, top: h - 0.3,
                      color: CalmCityStyle.ink.color.opacity(0.18))
        }
        // Kiln is the civic district accent; its clay-brick facade is a separate token.
        if bucket > 0 {
            let token = bucket >= 3 ? CalmCityStyle.coral : Self.kiln
            civicFace(context: &context, x: x + 0.18, y: y + d, w: w - 0.36, bottom: 0.3, top: level,
                      color: nightified(token, sample: sample, attenuation: 0.6))
        }
    }

    private static let kiln = DistrictStyle.style(for: .civic).accent

    /// Operational state is painted with its host, not over nearer architecture.
    private func drawBuildingOperation(
        context: inout GraphicsContext,
        plot: CityPlot,
        x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat,
        height: CGFloat,
        sample: CityPalette.Sample
    ) {
        let state = CalmCityStyle.buildingState(for: plot)
        let frontY = y + d + 0.06
        let ink = nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.55)
        let trim = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.55)
        let steel = nightified(RGB(r: 113, g: 132, b: 141), sample: sample, attenuation: 0.6)
        let amber = nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.45)
        func facade(_ side: Bool, _ a: CGFloat, _ b: CGFloat, _ bottom: CGFloat, _ top: CGFloat) -> [CGPoint] {
            if side {
                return [
                    IsoProjection.project(x + w + 0.06, y + d * a, bottom),
                    IsoProjection.project(x + w + 0.06, y + d * b, bottom),
                    IsoProjection.project(x + w + 0.06, y + d * b, top),
                    IsoProjection.project(x + w + 0.06, y + d * a, top),
                ]
            }
            return [
                IsoProjection.project(x + w * a, frontY, bottom),
                IsoProjection.project(x + w * b, frontY, bottom),
                IsoProjection.project(x + w * b, frontY, top),
                IsoProjection.project(x + w * a, frontY, top),
            ]
        }
        let doorHeight = min(3.0, height * 0.36)
        let door = facade(false, 0.32, 0.68, 0.72, doorHeight)

        switch state {
        case .allocated, .free:
            // Broad workshop glazing reads at province scale; a quiet building
            // retains its intact glass and open entrance rather than looking ruined.
            for side in [false, true] {
                for row in 0..<2 {
                    let bottom = height * (0.40 + CGFloat(row) * 0.26)
                    let windows = facade(side, 0.14, 0.86, bottom, bottom + height * 0.14)
                    fill(context: &context, windows, color: ink)
                    let glass = state == .allocated
                        ? Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.10 + 0.52 * sample.night).color.opacity(0.9 + 0.08 * sample.night)
                        : nightified(CalmCityStyle.water, sample: sample, attenuation: 0.8).opacity(0.65)
                    fill(context: &context, facade(side, 0.17, 0.83, bottom + 0.13, bottom + height * 0.14 - 0.13), color: glass)
                    for column in 1..<4 {
                        let fraction = 0.14 + CGFloat(column) * 0.18
                        let mullion = side
                            ? [IsoProjection.project(x + w + 0.08, y + d * fraction, bottom), IsoProjection.project(x + w + 0.08, y + d * fraction, bottom + height * 0.14)]
                            : [IsoProjection.project(x + w * fraction, frontY + 0.02, bottom), IsoProjection.project(x + w * fraction, frontY + 0.02, bottom + height * 0.14)]
                        stroke(context: &context, mullion, color: ink, width: 0.8)
                    }
                }
            }
            fill(context: &context, door, color: ink)
            stroke(context: &context, door + [door[0]], color: trim, width: 1.2)
            if state == .free {
                // Two folded-back loading doors, leaving an unobstructed opening.
                for edge: CGFloat in [0.32, 0.68] {
                    let outward: CGFloat = edge < 0.5 ? -0.10 : 0.10
                    fill(context: &context, [
                        IsoProjection.project(x + w * edge, frontY, 0.72),
                        IsoProjection.project(x + w * (edge + outward), frontY + 0.55, 0.72),
                        IsoProjection.project(x + w * (edge + outward), frontY + 0.55, doorHeight),
                        IsoProjection.project(x + w * edge, frontY, doorHeight),
                    ], color: trim)
                }
            } else {
                fill(context: &context, facade(false, 0.36, 0.64, 0.82, doorHeight - 0.15), color: CalmCityStyle.marigold.color.opacity(0.9))
                // Raised rooftop extractors give operating buildings a distinct
                // industrial silhouette even when individual windows are subpixel.
                for vent in 0..<3 {
                    let vx = x + w * (0.20 + CGFloat(vent) * 0.22)
                    outlinedVoxelBox(
                        context: &context, x: vx, y: y + d * 0.50,
                        w: w * 0.13, d: d * 0.22, h: height + 1.35, z0: height + 0.5,
                        top: trim, se: steel, sw: ink, outlineWidth: 0.7
                    )
                }
            }
        case .drained:
            // A repair site around an intact shell: real scaffold depth,
            // boarded access, working decks, and only a partial safety wrap.
            let timber = nightified(RGB(r: 181, g: 146, b: 98), sample: sample, attenuation: 0.58)
            let timberEdge = nightified(RGB(r: 116, g: 91, b: 66), sample: sample, attenuation: 0.58)
            let tube = nightified(RGB(r: 159, g: 174, b: 170), sample: sample, attenuation: 0.48)
            let net = nightified(RGB(r: 68, g: 115, b: 107), sample: sample, attenuation: 0.48)
            let outer: CGFloat = 0.95
            let levels = min(4, max(2, Int(height / 3.5)))
            let deckTop = height - 0.35
            func sitePoint(_ across: CGFloat, _ depth: CGFloat, _ z: CGFloat) -> CGPoint {
                IsoProjection.project(x + w * across, frontY + depth, z)
            }

            fill(context: &context, facade(false, 0.18, 0.82, 0.75, height * 0.61), color: ink)
            fill(context: &context, facade(false, 0.21, 0.79, 0.78, height * 0.59), color: steel)
            for slat in 1..<6 {
                let z = 0.8 + CGFloat(slat) * (height * 0.59 - 0.8) / 6
                stroke(context: &context, [sitePoint(0.21, 0.02, z), sitePoint(0.79, 0.02, z)], color: ink.opacity(0.6), width: 0.55)
            }
            // Individual plywood sheets close a side opening without making
            // the intact shell look shattered or abandoned.
            fill(context: &context, facade(true, 0.26, 0.74, height * 0.34, height * 0.61), color: ink)
            fill(context: &context, facade(true, 0.29, 0.71, height * 0.35, height * 0.60), color: timber)
            for joint: CGFloat in [0.43, 0.57] {
                stroke(context: &context, [
                    IsoProjection.project(x + w + 0.09, y + d * joint, height * 0.35),
                    IsoProjection.project(x + w + 0.09, y + d * joint, height * 0.60),
                ], color: timberEdge, width: 0.55)
            }

            // Stacked roof timbers have gaps and a cross-laid upper layer;
            // a solid green rectangle here reads as a solar panel, not supplies.
            for sleeper in 0..<2 {
                outlinedVoxelBox(
                    context: &context, x: x + w * (0.17 + CGFloat(sleeper) * 0.30), y: y + d * 0.23,
                    w: w * 0.07, d: d * 0.34, h: height + 0.72, z0: height + 0.52,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.4
                )
            }
            for plank in 0..<3 {
                outlinedVoxelBox(
                    context: &context, x: x + w * 0.12, y: y + d * (0.24 + CGFloat(plank) * 0.13),
                    w: w * 0.48, d: d * 0.09, h: height + 0.94, z0: height + 0.72,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.4
                )
            }

            // The right bay is wrapped; the left stays open so platforms,
            // wall ties and the gap between scaffold and facade remain legible.
            fill(context: &context, [
                sitePoint(0.51, outer - 0.08, height * 0.29),
                sitePoint(0.91, outer - 0.08, height * 0.29),
                sitePoint(0.91, outer - 0.08, deckTop + 0.65),
                sitePoint(0.51, outer - 0.08, deckTop + 0.65),
            ], color: net.opacity(0.84))
            for seam in 1..<4 {
                let a = 0.51 + CGFloat(seam) * 0.10
                stroke(context: &context, [sitePoint(a, outer - 0.06, height * 0.29), sitePoint(a, outer - 0.06, deckTop + 0.65)], color: tube.opacity(0.23), width: 0.4)
            }
            // Rear uprights first; the front structure is drawn after decks.
            for a: CGFloat in [0.09, 0.50, 0.91] {
                stroke(context: &context, [sitePoint(a, 0.12, 0.72), sitePoint(a, 0.12, deckTop + 1.0)], color: steel, width: 0.85)
            }
            for level in 1...levels {
                let z = 0.72 + CGFloat(level) * (deckTop - 0.72) / CGFloat(levels)
                let previous = 0.72 + CGFloat(level - 1) * (deckTop - 0.72) / CGFloat(levels)
                // The deck casts a small contact shadow on its host wall.
                fill(context: &context, [
                    sitePoint(0.07, 0.01, z - 0.38), sitePoint(0.94, 0.01, z - 0.38),
                    sitePoint(0.94, 0.01, z), sitePoint(0.07, 0.01, z),
                ], color: ink.opacity(0.22))
                outlinedVoxelBox(
                    context: &context, x: x + w * 0.06, y: frontY + 0.08,
                    w: w * 0.89, d: outer + 0.12, h: z, z0: z - 0.16,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.45
                )
                for a: CGFloat in [0.09, 0.50, 0.91] {
                    stroke(context: &context, [sitePoint(a, 0.12, z + 0.07), sitePoint(a, outer, z + 0.07)], color: tube, width: 0.65)
                }
                stroke(context: &context, [sitePoint(0.09, outer, z + 0.78), sitePoint(0.91, outer, z + 0.78)], color: tube, width: 0.85)
                // Alternating single diagonals keep the frame structural,
                // avoiding the repeated white-X lattice of the old treatment.
                let left: CGFloat = level.isMultiple(of: 2) ? 0.09 : 0.50
                let right: CGFloat = level.isMultiple(of: 2) ? 0.50 : 0.91
                stroke(context: &context, [sitePoint(left, outer, previous + 0.12), sitePoint(right, outer, z - 0.12)], color: steel, width: 0.8)
            }
            // A slightly raked access ladder occupies the unwrapped bay.
            for rail: CGFloat in [0.14, 0.26] {
                stroke(context: &context, [
                    sitePoint(rail, outer + 0.04, 0.76),
                    sitePoint(rail + 0.06, outer + 0.04, deckTop + 0.35),
                ], color: tube, width: 0.95)
            }
            let rungs = min(12, max(4, Int(height / 1.2)))
            for rung in 1..<rungs {
                let fraction = CGFloat(rung) / CGFloat(rungs)
                let z = 0.76 + fraction * (deckTop + 0.35 - 0.76)
                stroke(context: &context, [
                    sitePoint(0.14 + fraction * 0.06, outer + 0.05, z),
                    sitePoint(0.26 + fraction * 0.06, outer + 0.05, z),
                ], color: tube, width: 0.7)
            }
            for a: CGFloat in [0.09, 0.50, 0.91] {
                let px = x + w * a
                outlinedVoxelBox(
                    context: &context, x: px - 0.18, y: frontY + outer - 0.18,
                    w: 0.36, d: 0.36, h: 0.87, z0: 0.72,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.35
                )
                outlinedVoxelBox(
                    context: &context, x: px - 0.055, y: frontY + outer - 0.055,
                    w: 0.11, d: 0.11, h: deckTop + 1.0, z0: 0.87,
                    top: tube, se: steel, sw: tube, outlineWidth: 0.3
                )
            }
            // A freestanding striped barrier blocks the shuttered entrance.
            let barrierY = outer + 0.22
            for a: CGFloat in [0.25, 0.75] {
                stroke(context: &context, [sitePoint(a, barrierY, 0.72), sitePoint(a, barrierY, 2.12)], color: timberEdge, width: 1.5)
            }
            fill(context: &context, [
                sitePoint(0.20, barrierY, 1.15), sitePoint(0.80, barrierY, 1.15),
                sitePoint(0.80, barrierY, 1.95), sitePoint(0.20, barrierY, 1.95),
            ], color: amber)
            for stripe in 0..<5 {
                let a = 0.23 + CGFloat(stripe) * 0.10
                fill(context: &context, [
                    sitePoint(a, barrierY + 0.01, 1.15), sitePoint(a + 0.045, barrierY + 0.01, 1.15),
                    sitePoint(a + 0.10, barrierY + 0.01, 1.95), sitePoint(a + 0.055, barrierY + 0.01, 1.95),
                ], color: ink)
            }
        case .unknown:
            // Architectural detail recedes behind frosted faces and a low
            // roof-hugging veil. No invented damage or asserted occupation.
            let fog = RGB(r: 185, g: 199, b: 203)
            for side in [false, true] {
                var face = Path()
                face.addLines(facade(side, 0, 1, 0.72, height + 0.4))
                face.closeSubpath()
                context.fill(face, with: .linearGradient(
                    Gradient(colors: [
                        nightified(fog, sample: sample, attenuation: 0.35).opacity(0.86),
                        nightified(fog, sample: sample, attenuation: 0.5).opacity(0.40),
                    ]),
                    startPoint: IsoProjection.project(x + w / 2, frontY, height),
                    endPoint: IsoProjection.project(x + w / 2, frontY, 0.72)
                ))
            }
            fill(context: &context, [
                IsoProjection.project(x - 0.1, y - 0.1, height + 0.65),
                IsoProjection.project(x + w + 0.1, y - 0.1, height + 0.65),
                IsoProjection.project(x + w + 0.1, y + d + 0.1, height + 0.65),
                IsoProjection.project(x - 0.1, y + d + 0.1, height + 0.65),
            ], color: nightified(fog, sample: sample, attenuation: 0.35).opacity(0.85))
        }
    }



    /// Boxy street-corner planters with a leafy mound soften the empty plot
    /// aprons. Placement is pure plot geometry, so the retained base stays
    /// byte-identical when jobs change.
    private func drawCornerPlanters(
        context: inout GraphicsContext,
        plot: CityPlot,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample
    ) {
        let planterTone = Self.mixed(CalmCityStyle.paper, CalmCityStyle.coral, 0.35)
        let faces = CityPalette.faceColors(base: planterTone, sample: sample, lighting: lighting, nightAttenuation: 0.92)
        for corner in 0..<2 {
            let hash = UInt(bitPattern: Self.byteHash("\(plot.id)-planter-\(corner)"))
            guard hash % 3 != 0 else { continue }
            let px = corner == 0 ? plot.x + 0.55 : plot.x + plot.w - 1.3
            let py = plot.y + plot.d - 1.3
            outlinedVoxelBox(
                context: &context,
                x: px, y: py, w: 0.75, d: 0.75,
                h: 1.25, z0: 0.7,
                top: faces.top.color, se: faces.right.color, sw: faces.left.color,
                outlineWidth: 0.55
            )
            let mound = IsoProjection.project(px + 0.38, py + 0.38, 1.55)
            let leaf = hash % 2 == 0 ? CalmCityStyle.leaf : CalmCityStyle.blossom
            context.fill(
                Path(ellipseIn: CGRect(x: mound.x - 0.95, y: mound.y - 0.85, width: 1.9, height: 1.7)),
                with: .color(nightified(leaf, sample: sample, attenuation: 0.6))
            )
        }
    }

    /// A pinch of confetti flora on the plot apron. Positions hash from the
    /// stable plot id, so the retained base stays byte-identical when jobs
    /// change.
    private func drawFlowerDots(
        context: inout GraphicsContext,
        plot: CityPlot,
        sample: CityPalette.Sample
    ) {
        let tokens = [CalmCityStyle.coral, CalmCityStyle.marigold, CalmCityStyle.blossom]
        for index in 0..<6 {
            let hash = UInt(bitPattern: Self.byteHash("\(plot.id)-flower-\(index)"))
            let fx = plot.x + 0.8 + CGFloat(hash % 997) / 997 * (plot.w - 1.6)
            let fy = plot.y + plot.d - 0.55 - CGFloat((hash >> 10) % 97) / 97 * 0.5
            let p = IsoProjection.project(fx, fy, 0.74)
            let color = tokens[Int(hash % 3)]
            context.fill(
                Path(ellipseIn: CGRect(x: p.x - 0.8, y: p.y - 0.8, width: 1.6, height: 1.6)),
                with: .color(nightified(color, sample: sample, attenuation: 0.6))
            )
        }
    }

    /// Batched structural window cells whose warm subset follows deterministic
    /// GPU occupancy. The retained base key includes the occupancy signature.
    private func drawPavilionWindows(
        context: inout GraphicsContext,
        plot: CityPlot,
        building: BuildingSpec,
        height: CGFloat,
        sample: CityPalette.Sample
    ) {
        let rows = min(4, max(2, Int(height / 3.2)))
        let frontColumns = min(4, max(2, Int(building.bw / 1.8)))
        let sideColumns = min(3, max(1, Int(building.bd / 2.2)))
        let x = plot.x + building.ox, y = plot.y + building.oy
        let warm = Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.45 + 0.55 * sample.night)
        let cool = Self.mixed(CalmCityStyle.paper, CalmCityStyle.water, 0.45)
        let state = CalmCityStyle.buildingState(for: plot)
        let jobPressure = state == .allocated ? CityWindows.runningJobPressure(for: plot.node) : 0
        var warmCells = Path()
        var coolCells = Path()
        for row in 0..<rows {
            let wz = height - (CGFloat(row) + 0.7) * height / CGFloat(rows + 1)
            for column in 0..<frontColumns {
                let front = IsoProjection.project(x + (CGFloat(column) + 0.5) * building.bw / CGFloat(frontColumns), y + building.bd + 0.02, wz)
                let sequence = row * (frontColumns + sideColumns) + column
                let lit = state == .allocated && Self.pavilionWindowIsLit(
                    plotID: plot.id,
                    building: building,
                    sequence: sequence,
                    t: sample.t,
                    jobPressure: jobPressure
                )
                if lit {
                    Self.addFacadeCell(&warmCells, center: front, halfW: 0.72, halfH: 0.95, sideFace: false)
                } else {
                    Self.addFacadeCell(&coolCells, center: front, halfW: 0.72, halfH: 0.95, sideFace: false)
                }
            }
            for column in 0..<sideColumns {
                let side = IsoProjection.project(x + building.bw + 0.02, y + (CGFloat(column) + 0.5) * building.bd / CGFloat(sideColumns), wz)
                let sequence = row * (frontColumns + sideColumns) + frontColumns + column
                if state == .allocated && Self.pavilionWindowIsLit(
                    plotID: plot.id,
                    building: building,
                    sequence: sequence,
                    t: sample.t,
                    jobPressure: jobPressure
                ) {
                    Self.addFacadeCell(&warmCells, center: side, halfW: 0.72, halfH: 0.95, sideFace: true)
                } else {
                    Self.addFacadeCell(&coolCells, center: side, halfW: 0.72, halfH: 0.95, sideFace: true)
                }
            }
        }
        context.fill(warmCells, with: .color(warm.color.opacity(0.95)))
        context.fill(coolCells, with: .color(nightified(cool, sample: sample, attenuation: 0.6).opacity(state == .unknown ? 0.15 : 0.55)))
    }





    private func drawFreshnessOverlay(context: inout GraphicsContext, size: CGSize, state: SnapshotRefreshState, date: Date) {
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


    /// Designed toy water for the meandering river: sandy shore ring under
    /// the fill, a darker deep channel tracing the thalweg, a braided island
    /// with its own trees, a downstream lagoon, hashed ripple dashes, lily
    /// pads, one moored rowboat, and station-hashed quiet life (lily
    /// clusters, reed clumps, one small wooden dock). Pure scape geometry
    /// + palette sample,
    /// so the retained base stays byte-identical when jobs change. Props
    /// keep to along-flow windows clear of the bridge corridor
    /// (s ~ 0.38...0.66) and >= 0.03 in s away from the pinned
    /// river-separation sample stations.
    private func drawWater(context: inout GraphicsContext, sample: CityPalette.Sample, band: ZoomBand = .province) {
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        // Shore band first: a widened warm stroke reads as sandy banks.
        let shore = Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.16)
        context.stroke(
            staticPaths.river,
            with: .color(nightified(shore, sample: sample)),
            style: StrokeStyle(lineWidth: 7, lineCap: pixelArtActive ? .square : .round, lineJoin: pixelArtActive ? .miter : .round)
        )
        context.fill(staticPaths.river, with: .color(nightified(CalmCityStyle.water, sample: sample)))
        // Shallow rim: a light, sand-warmed band hugging the banks inside the
        // fill, so the water ramps shore -> shallow -> open -> deep channel
        // instead of reading as one flat sticker.
        var shallowLayer = context
        shallowLayer.clip(to: staticPaths.river)
        if pixelArtActive {
            let shelfOuter = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.38)
            let shelfInner = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.20)
            shallowLayer.stroke(
                staticPaths.river,
                with: .color(nightified(shelfOuter, sample: sample).opacity(0.88)),
                style: StrokeStyle(lineWidth: 6.5, lineCap: .square, lineJoin: .miter)
            )
            shallowLayer.stroke(
                staticPaths.river,
                with: .color(nightified(shelfInner, sample: sample).opacity(0.76)),
                style: StrokeStyle(lineWidth: 3.4, lineCap: .square, lineJoin: .miter)
            )
        } else {
            let shallow = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.36)
            shallowLayer.stroke(
                staticPaths.river,
                with: .color(nightified(shallow, sample: sample).opacity(0.85)),
                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
            )
        }
        let stations = CityScape.riverStations
        guard stations.count > 2 else { return }
        func spot(_ s: CGFloat, _ lateral: CGFloat) -> CGPoint {
            let world = CityScape.riverPoint(s, lateral: lateral)
            return IsoProjection.project(world.x, world.y, 0)
        }
        func bankOffsets(_ s: CGFloat) -> (west: CGFloat, east: CGFloat) {
            (-CityScape.riverHalfWidth(s), CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s))
        }
        // Deep channel: follows the meander down the middle and pinches
        // around the island's west shore, so the water reads as depth
        // instead of a flat sticker.
        let deep = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.24), sample: sample)
        func channelEast(_ station: CityScape.RiverStation) -> CGFloat {
            min(-station.west * 0.45, CityScape.riverIslandLateral - CityScape.riverIslandHalfLens(station.s) - 0.9)
        }
        var channel = Path()
        channel.move(to: spot(stations[0].s, stations[0].west * 0.45))
        for station in stations.dropFirst() {
            channel.addLine(to: spot(station.s, station.west * 0.45))
        }
        for station in stations.reversed() {
            channel.addLine(to: spot(station.s, channelEast(station)))
        }
        channel.closeSubpath()
        context.fill(channel, with: .color(deep.opacity(0.85)))
        context.stroke(
            staticPaths.river,
            with: .color(nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.35), sample: sample)),
            lineWidth: 1.2
        )
        // Braided island: sand ring, meadow center, and a couple of trees.
        context.fill(staticPaths.riverIsland, with: .color(nightified(shore, sample: sample)))
        context.stroke(
            staticPaths.riverIsland,
            with: .color(nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.35), sample: sample)),
            lineWidth: 1
        )
        let islandMid = (CityScape.riverIslandRange.lowerBound + CityScape.riverIslandRange.upperBound) / 2
        let meadowCenter = spot(islandMid, CityScape.riverIslandLateral)
        context.fill(
            Path(ellipseIn: CGRect(x: meadowCenter.x - 9, y: meadowCenter.y - 4, width: 18, height: 8)),
            with: .color(nightified(CalmCityStyle.ground, sample: sample).opacity(0.9))
        )
        // The island's two trees stand in the world depth pass
        // (`riverIslandTrees`); their shadows join the ground layer's.
        // Static toy-water ripples / stepped pixel current streaks: pale hashed dashes, no animation cost.
        let rippleWindows: [(s0: CGFloat, s1: CGFloat, f0: CGFloat, f1: CGFloat)] = [
            (0.13, 0.30, -0.65, -0.30),
            (0.36, 0.41, -0.45, 0.45),
            (0.62, 0.67, -0.45, 0.45),
            (0.78, 0.82, -0.45, 0.45),
            (0.83, 0.89, 0.25, 0.70),
        ]
        let ripple = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.55), sample: sample)
        if pixelArtActive {
            let brightFoam = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.80), sample: sample)
            var midStreaks = Path()
            var foamStreaks = Path()
            for index in 0..<18 {
                let hash = UInt(bitPattern: Self.byteHash("ripple-\(index)"))
                let window = rippleWindows[index % rippleWindows.count]
                let s = window.s0 + (window.s1 - window.s0) * CGFloat(hash % 89) / 89
                let fraction = window.f0 + (window.f1 - window.f0) * CGFloat((hash >> 8) % 71) / 71
                let offsets = bankOffsets(s)
                let lateral = fraction * ((fraction < 0 ? -offsets.west : offsets.east) - 1.2)
                let point = spot(s, lateral)
                let px = point.x.rounded()
                let py = point.y.rounded()
                let segW: CGFloat = 2.0 + CGFloat((hash >> 16) % 2)
                midStreaks.addRect(CGRect(x: px - segW, y: py, width: segW * 2, height: 1.0))
                midStreaks.addRect(CGRect(x: px + segW * 0.6, y: py - 0.8, width: segW, height: 1.0))
                if index % 2 == 0 {
                    foamStreaks.addRect(CGRect(x: px - segW * 0.5, y: py, width: segW, height: 1.0))
                }
            }
            context.fill(midStreaks, with: .color(ripple.opacity(0.68)))
            context.fill(foamStreaks, with: .color(brightFoam.opacity(0.72)))
        } else {
            var dashes = Path()
            for index in 0..<12 {
                let hash = UInt(bitPattern: Self.byteHash("ripple-\(index)"))
                let window = rippleWindows[index % rippleWindows.count]
                let s = window.s0 + (window.s1 - window.s0) * CGFloat(hash % 89) / 89
                let fraction = window.f0 + (window.f1 - window.f0) * CGFloat((hash >> 8) % 71) / 71
                let offsets = bankOffsets(s)
                let lateral = fraction * ((fraction < 0 ? -offsets.west : offsets.east) - 1.2)
                let point = spot(s, lateral)
                let half = 2.2 + CGFloat((hash >> 16) % 5) * 0.55
                dashes.move(to: CGPoint(x: point.x - half, y: point.y))
                dashes.addLine(to: CGPoint(x: point.x + half, y: point.y))
            }
            context.stroke(dashes, with: .color(ripple.opacity(0.7)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        }
        // Lily pads cluster on the island fringe and in the lagoon. Full
        // night attenuation so they go dark with the wild water.
        for index in 0..<8 {
            let hash = UInt(bitPattern: Self.byteHash("lily-\(index)"))
            let s: CGFloat
            let lateral: CGFloat
            if index % 2 == 0 {
                s = CityScape.riverIslandRange.lowerBound
                    + (CityScape.riverIslandRange.upperBound - CityScape.riverIslandRange.lowerBound)
                    * CGFloat(hash % 83) / 83
                lateral = CityScape.riverIslandLateral + CityScape.riverIslandHalfLens(s) + 1.4 + CGFloat((hash >> 8) % 5) * 0.35
            } else {
                s = 0.83 + 0.06 * CGFloat(hash % 83) / 83
                lateral = bankOffsets(s).east * (0.35 + CGFloat((hash >> 8) % 5) * 0.08)
            }
            let point = spot(s, lateral)
            context.fill(Path(ellipseIn: CGRect(x: point.x - 2.6, y: point.y - 1.5, width: 5.2, height: 3)), with: .color(nightified(CalmCityStyle.leafDeep, sample: sample)))
            context.fill(Path(ellipseIn: CGRect(x: point.x - 1.6, y: point.y - 1.1, width: 3.2, height: 1.9)), with: .color(nightified(CalmCityStyle.leaf, sample: sample)))
            if hash % 3 == 0 {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 0.8, y: point.y - 0.9, width: 1.6, height: 1.6)), with: .color(nightified(CalmCityStyle.blossom, sample: sample)))
            }
        }
        // One moored rowboat rests in the lagoon.
        let boatHash = UInt(bitPattern: Self.byteHash("rowboat"))
        let boatS = 0.85 + CGFloat(boatHash % 5) * 0.008
        let boat = spot(boatS, bankOffsets(boatS).east * 0.55)
        if let boatKey = spriteAtlas.firstAvailableKey(["vehicle.rowboat"]),
           spriteAtlas.drawAnySprite(
               key: boatKey,
               context: &context,
               at: boat,
               headingRadians: Double.pi / 4,
               sample: sample,
               litFraction: 0.0
           ) {
            // Rendered via sprite atlas.
        } else {
            let hull = CGRect(x: boat.x - 4.6, y: boat.y - 2.1, width: 9.2, height: 4.2)
            context.fill(Path(ellipseIn: hull), with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.85)))
            context.stroke(Path(ellipseIn: hull), with: .color(nightified(CalmCityStyle.coral, sample: sample, attenuation: 0.85)), lineWidth: 1)
            var bench = Path()
            bench.move(to: CGPoint(x: boat.x - 2.2, y: boat.y))
            bench.addLine(to: CGPoint(x: boat.x + 2.2, y: boat.y))
            context.stroke(bench, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.7)), lineWidth: 1)
        }
        // Station-hashed quiet life: lily clusters, reed clumps, one dock.
        drawRiverBankLife(context: &context, sample: sample)
    }

    /// One quiet-life sample station on the river centerline. Stations are
    /// spaced 2.5 world units apart along the polyline; the station index
    /// hash picks the feature (0-2 lily cluster, 3 reeds, 4 ripple ring,
    /// 5 none), so the static base pass and the live overlay agree on
    /// placement.
    private func riverLifeStations() -> [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat)] {
        let stations = CityScape.riverStations
        var result: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat)] = []
        var nextMark: CGFloat = 0
        var travelled: CGFloat = 0
        var index = 0
        for (a, b) in zip(stations, stations.dropFirst()) {
            let segment = ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
            while segment > 0, travelled + segment >= nextMark {
                let t = (nextMark - travelled) / segment
                result.append((
                    index: index,
                    s: a.s + (b.s - a.s) * t,
                    x: a.x + (b.x - a.x) * t,
                    y: a.y + (b.y - a.y) * t
                ))
                index += 1
                nextMark += 2.5
            }
            travelled += segment
        }
        return result
    }

    /// The bridge deck hides the river beneath it: nothing is placed within
    /// 6 world units of the deck centerline.
    private func riverLifeNearBridge(x: CGFloat, y: CGFloat) -> Bool {
        let deck = scape.bridgeDeck
        let midY = (deck.min.1 + deck.max.1) / 2
        let clampedX = min(max(x, deck.min.0), deck.max.0)
        let dx = x - clampedX, dy = y - midY
        return dx * dx + dy * dy < 36
    }

    /// Projected length of one ground-plane world unit (pre-camera), for
    /// sizing screen-space sprites in world terms.
    private var riverLifeUnit: CGFloat {
        (IsoProjection.s * IsoProjection.s + IsoProjection.fy * IsoProjection.fy).squareRoot()
    }

    /// Hash-jittered open-water lateral offset that stays clear of the
    /// braided island lens (same clamp as the sparkle pass).
    private func riverLifeOpenLateral(s: CGFloat, hash: UInt) -> CGFloat {
        let fraction = CGFloat((hash >> 12) % 101) / 101
        var lateral = (fraction - 0.5) * 2 * (CityScape.riverHalfWidth(s) - 1.5)
        let lens = CityScape.riverIslandHalfLens(s)
        if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
            lateral = CityScape.riverIslandLateral - lens - 1.5
        }
        return lateral
    }

    /// Static station life for the base pass: lily clusters on open water
    /// and reed clumps leaning on the banks, then one small dock. All
    /// placement is station-hash derived, so the retained base stays
    /// byte-identical when jobs change; tones dim with the night palette.
    private func drawRiverBankLife(context: inout GraphicsContext, sample: CityPalette.Sample) {
        let unit = riverLifeUnit
        let padColor = nightified(Self.mixed(CalmCityStyle.leaf, CalmCityStyle.water, 0.25), sample: sample, attenuation: 0.8)
        let blossomColor = nightified(CalmCityStyle.blossom, sample: sample, attenuation: 0.8)
        let reedColor = nightified(CalmCityStyle.spruce, sample: sample, attenuation: 0.8).opacity(0.8)
        let cattailColor = nightified(Self.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, 0.3), sample: sample, attenuation: 0.8)
        // Reed tips lean 0.08 down-sun: west at sunrise, east at sunset.
        let lean = (x: 0.08 * CGFloat(sample.sunProgress * 2 - 1), y: CGFloat(0.03))
        for station in riverLifeStations() {
            guard !riverLifeNearBridge(x: station.x, y: station.y) else { continue }
            let hash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)"))
            switch hash % 6 {
            case 0, 1, 2:
                // Lily cluster: 2-4 small pads scattered around the station.
                let count = 2 + Int((hash >> 6) % 3)
                let baseLateral = riverLifeOpenLateral(s: station.s, hash: hash)
                for pad in 0..<count {
                    let padHash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)-pad-\(pad)"))
                    let lateral = baseLateral + (CGFloat((padHash >> 4) % 61) / 61 - 0.5) * 1.6
                    let along = (CGFloat((padHash >> 10) % 61) / 61 - 0.5) * 1.8
                    let width = (0.3 + CGFloat((padHash >> 16) % 41) / 41 * 0.2) * unit
                    let world = CityScape.riverPoint(station.s, lateral: lateral)
                    let point = IsoProjection.project(world.x, world.y + along, 0.02)
                    context.fill(
                        Path(ellipseIn: CGRect(x: point.x - width / 2, y: point.y - width * 0.31, width: width, height: width * 0.62)),
                        with: .color(padColor)
                    )
                    if padHash % 5 == 0 {
                        let dot = 0.12 * unit
                        context.fill(
                            Path(ellipseIn: CGRect(x: point.x - dot / 2, y: point.y - dot * 0.31, width: dot, height: dot * 0.62)),
                            with: .color(blossomColor)
                        )
                    }
                }
            case 3:
                // Reed clump: 4 thin stems on the hash-picked bank, some
                // tipped with a cattail.
                let side: CGFloat = (hash >> 9) % 2 == 0 ? -1 : 1
                let bankLateral = side * (CityScape.riverHalfWidth(station.s) + 0.15)
                let world = CityScape.riverPoint(station.s, lateral: bankLateral)
                for stem in 0..<4 {
                    let stemHash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)-reed-\(stem)"))
                    let spread = (CGFloat((stemHash >> 4) % 61) / 61 - 0.5) * 0.7
                    let height = 0.6 + CGFloat((stemHash >> 10) % 41) / 41 * 0.4
                    let base = IsoProjection.project(world.x, world.y + spread, 0)
                    let tip = IsoProjection.project(world.x + lean.x * height, world.y + spread + lean.y * height, height)
                    stroke(context: &context, [base, tip], color: reedColor, width: 0.7)
                    if stemHash % 10 < 3 {
                        context.fill(
                            Path(ellipseIn: CGRect(x: tip.x - 0.55, y: tip.y - 2.1, width: 1.1, height: 2.2)),
                            with: .color(cattailColor)
                        )
                    }
                }
            default:
                break
            }
        }
        drawRiverDock(context: &context, stations: riverLifeStations(), sample: sample)
    }

    /// One small wooden dock on a hash-picked station: a 1.6 x 1.0 plank
    /// platform on four posts, reaching from the bank into the water
    /// perpendicular to the shore. Wood tones match the tree trunks.
    private func drawRiverDock(
        context: inout GraphicsContext,
        stations: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat)],
        sample: CityPalette.Sample
    ) {
        let eligible = stations.filter { !riverLifeNearBridge(x: $0.x, y: $0.y) }
        guard !eligible.isEmpty else { return }
        let hash = UInt(bitPattern: Self.byteHash("river-life-dock"))
        let station = eligible[Int(hash % UInt(eligible.count))]
        let side: CGFloat = (hash >> 8) % 2 == 0 ? -1 : 1
        // The lagoon bulge widens the east bank; the dock must meet dry land.
        let bulge = side > 0 ? CityScape.riverLagoonBulge(station.s) : 0
        let bankLateral = side * (CityScape.riverHalfWidth(station.s) + bulge + 0.15)
        let anchor = CityScape.riverPoint(station.s, lateral: bankLateral)
        if let dockKey = spriteAtlas.firstAvailableKey(["prop.dock"]),
           spriteAtlas.drawAnySprite(
               key: dockKey,
               context: &context,
               at: IsoProjection.project(anchor.x, anchor.y, 0),
               headingRadians: side > 0 ? 0 : Double.pi,
               flipX: side < 0,
               sample: sample,
               litFraction: 0.0
           ) {
            return
        }
        let length: CGFloat = 1.6, width: CGFloat = 1.0
        let px = side > 0 ? anchor.x - length + 0.25 : anchor.x - 0.25
        let py = anchor.y - width / 2
        let postTop = nightColor(120, 90, 56, sample: sample, attenuation: 0.8)
        let postSE = nightColor(96, 72, 45, sample: sample, attenuation: 0.8)
        let postSW = nightColor(80, 60, 38, sample: sample, attenuation: 0.8)
        for (ox, oy) in [(0.05, 0.05), (0.05, 0.85), (1.45, 0.05), (1.45, 0.85)] as [(CGFloat, CGFloat)] {
            box(context: &context, x: px + ox, y: py + oy, w: 0.1, d: 0.1, h: 0.13, z0: 0, top: postTop, se: postSE, sw: postSW)
        }
        box(
            context: &context, x: px, y: py, w: length, d: width, h: 0.25, z0: 0.13,
            top: nightColor(150, 112, 70, sample: sample, attenuation: 0.8),
            se: nightColor(120, 90, 56, sample: sample, attenuation: 0.8),
            sw: nightColor(100, 75, 47, sample: sample, attenuation: 0.8)
        )
        // Three plank seam lines across the deck.
        let seamColor = nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.8).opacity(0.15)
        for seam in 1...3 {
            let sx = px + length * CGFloat(seam) / 4
            stroke(
                context: &context,
                [IsoProjection.project(sx, py + 0.05, 0.26), IsoProjection.project(sx, py + width - 0.05, 0.26)],
                color: seamColor,
                width: 0.5
            )
        }
    }

    /// Low faceted world-space foothills separate the town meadow from the
    /// horizon mountains. Static source coordinates keep retained rendering
    /// deterministic when job data changes.
    private func drawHills(context: inout GraphicsContext, sample: CityPalette.Sample, visibleRect: CGRect, chasm: CGRect?) {
        if spriteAtlas.hasSprite(key: "ground.meadow") { return }
        let sunward = Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.07)
        let middle = Self.mixed(CalmCityStyle.ground, CalmCityStyle.spruce, 0.08)
        let shaded = Self.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.035)
        for hill in staticPaths.hills {
            if let chasm, chasm.insetBy(dx: -hill.radius, dy: -hill.radius).contains(CGPoint(x: hill.x, y: hill.y)) {
                continue
            }
            let geometry = CityIsometricMoundGeometry(
                x: hill.x,
                y: hill.y,
                height: hill.height * 0.82,
                radius: hill.radius * 0.90
            )
            guard visibleRect.insetBy(dx: -24, dy: -24).intersects(geometry.projectedBounds) else { continue }

            context.fill(
                geometry.contactShadowPath,
                with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.08))
            )
            for facet in geometry.facets {
                let token: RGB
                switch facet.light {
                case .top:
                    token = sunward
                case .left:
                    token = shaded
                case .right:
                    token = middle
                }
                context.fill(facet.path, with: .color(nightified(token, sample: sample)))
            }
        }
    }

    nonisolated static func sleepingTitanGeometry(
        worldBounds: CGRect,
        wake: CGFloat = 0,
        breath: CGFloat = 0
    ) -> CityIsometricTitanGeometry {
        let scale = CityIsometricTitanGeometry.modelScale
        return CityIsometricTitanGeometry(
            x: worldBounds.maxX - 12 - 25 * scale,
            y: worldBounds.maxY - 10 - 25 * scale,
            wake: wake,
            breath: breath
        )
    }

    nonisolated static func titanEyeGlowCenter(
        for geometry: CityIsometricTitanGeometry
    ) -> CGPoint {
        let points = geometry.pupil.facets.flatMap(\.projectedPoints)
        return points.reduce(CGPoint.zero) {
            CGPoint(
                x: $0.x + $1.x / CGFloat(points.count),
                y: $0.y + $1.y / CGFloat(points.count)
            )
        }
    }

    private func sleepingTitanGeometry() -> CityIsometricTitanGeometry {
        Self.sleepingTitanGeometry(worldBounds: staticPaths.groundWorldBounds)
    }

    /// Contact patches belong below every world-depth primitive; otherwise a
    /// nearer tree or structure can be darkened by a later titan mass.
    /// Only masses that actually rest on the ground in every pose bake a
    /// patch here — elevated joint cores would otherwise leave a shadow
    /// floating under thin air, and the posed masses paint their own
    /// patches live so nothing stale is left behind when they move.
    private func drawTitanContacts(
        context: inout GraphicsContext,
        geometry: CityIsometricTitanGeometry
    ) {
        for solid in geometry.groundedSolids where solid.baseZ <= 0.001 {
            drawTitanContactPatch(context: &context, solid: solid, opacity: 0.08)
        }
    }

    /// One ground patch under a golem mass, at the mass's current posed
    /// footprint so a moving mass never leaves its shadow behind.
    private func drawTitanContactPatch(
        context: inout GraphicsContext,
        solid: CityTitanSolid,
        opacity: Double
    ) {
        let points = solid.worldFootprint.map {
            CityWorldPoint3D(x: $0.x, y: $0.y, z: 0.02)
        }
        var contact = Path()
        if let first = points.first?.projected {
            contact.move(to: first)
            for point in points.dropFirst() {
                contact.addLine(to: point.projected)
            }
            contact.closeSubpath()
        }
        context.fill(contact, with: .color(Color.black.opacity(opacity)))
    }

    /// Paint role for a golem mass. The anatomy only reads if the shoulder
    /// cap, limbs, hands, and feet carry their own tone; one shared
    /// lavender turns the whole figure into rubble. The golem lies on its
    /// side, so the limb split is ground-side against sky-side rather than
    /// far against near.
    private enum TitanPaint {
        case body
        case cap
        /// Ground-side limb, crushed against the terrain in shadow.
        case limbGround
        /// Sky-side limb, draped on top and catching the light.
        case limbSky
        case extremity
        /// Darker stone socket where two masses meet.
        case joint
    }

    /// Resolves a mass back to its named part. Unknown masses fall back
    /// to the body stone, so a new solid is always painted, never dropped.
    private static func titanPaint(
        for solid: CityTitanSolid,
        in geometry: CityIsometricTitanGeometry
    ) -> TitanPaint {
        switch solid {
        case geometry.torso:
            return .body
        case geometry.shoulderUp:
            return .cap
        case geometry.thighDown, geometry.shinDown,
             geometry.upperArmDown, geometry.forearmDown:
            return .limbGround
        case geometry.thighUp, geometry.shinUp,
             geometry.upperArmUp, geometry.forearmUp:
            return .limbSky
        case geometry.footDown, geometry.footUp, geometry.handDown, geometry.handUp:
            return .extremity
        case geometry.hipCoreDown, geometry.hipCoreUp,
             geometry.kneeCoreDown, geometry.kneeCoreUp,
             geometry.ankleCoreDown, geometry.ankleCoreUp,
             geometry.wristCoreDown, geometry.wristCoreUp,
             geometry.elbowCoreDown, geometry.elbowCoreUp,
             geometry.shoulderCoreUp:
            return .joint
        default:
            return .body
        }
    }

    /// A golem mass is painted independently so ordinary world geometry
    /// can interleave between the reclining body parts. Serves both the
    /// baked static masses and the per-frame posed overlay masses.
    private func drawTitanSolid(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        geometry: CityIsometricTitanGeometry,
        solid: CityTitanSolid
    ) {
        let stone = Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ground, 0.18)
        let tint: RGB
        switch Self.titanPaint(for: solid, in: geometry) {
        case .body:
            tint = stone
        case .cap:
            // The sky-side shoulder catches the light above the trunk.
            tint = Self.mixed(stone, CalmCityStyle.paper, 0.10)
        case .limbGround:
            // The ground-side limbs sink into shadow under the body.
            tint = Self.mixed(stone, CalmCityStyle.ink, 0.10)
        case .limbSky:
            tint = Self.mixed(stone, CalmCityStyle.paper, 0.08)
        case .extremity:
            // Hands and feet catch the sky, lifting off the body mass.
            tint = Self.mixed(stone, CalmCityStyle.paper, 0.12)
        case .joint:
            // Joint sockets sink a step below limb stone so the
            // connected articulation reads as carved, not stacked.
            tint = Self.mixed(stone, CalmCityStyle.ink, 0.14)
        }
        fillTitanFacets(context: &context, sample: sample, facets: solid.facets, tint: tint)
    }

    /// Facet shading carries the stone volume. Only the outer crown gets
    /// a quiet crease; outlining every bevel made limbs read as stacked plates.
    private func fillTitanFacets(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        facets: [CityProjectedFacet],
        tint: RGB? = nil
    ) {
        let base = tint ?? Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ground, 0.18)
        for facet in facets {
            let token: RGB
            switch facet.light {
            case .top:
                token = Self.mixed(base, CalmCityStyle.paper, 0.24)
            case .left:
                token = Self.mixed(base, CalmCityStyle.ink, 0.34)
            case .right:
                token = Self.mixed(base, CalmCityStyle.ink, 0.22)
            }
            // Pale stone retains ambient moonlight so the landmark's
            // silhouette and joints remain readable without emissive trim.
            context.fill(facet.path, with: .color(nightified(token, sample: sample, attenuation: 0.68)))
            if facet.light == .top && facet.panel == 0 {
                context.stroke(
                    facet.path,
                    with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.12)),
                    lineWidth: 0.35
                )
            }
        }
    }

    /// The golem's head lives in the live overlay so wakefulness animates
    /// per frame: it lifts off its slumped rest as the cluster fills, the
    /// closed eye slit gives way to an open eye that glows softly at night,
    /// breath keeps a slow bob, and Zzz drifts off the face while it sleeps.
    /// Receives the shared per-pass pose so its geometry, its occluders,
    /// and the posed-mass items all render the same breath phase.
    private func drawTitanHead(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        date: Date,
        geometry: CityIsometricTitanGeometry,
        wake: Double,
        band: ZoomBand
    ) {
        let seconds = date.timeIntervalSinceReferenceDate
        // Ground patch first: as the head lifts off its slumped rest, its
        // shadow stays behind and deepens, which is what makes the
        // elevation read.
        let headContact = geometry.head.worldFootprint.map {
            CityWorldPoint3D(x: $0.x, y: $0.y, z: 0.02)
        }
        var headShadow = Path()
        if let first = headContact.first?.projected {
            headShadow.move(to: first)
            for point in headContact.dropFirst() {
                headShadow.addLine(to: point.projected)
            }
            headShadow.closeSubpath()
        }
        context.fill(headShadow, with: .color(Color.black.opacity(0.05 + 0.07 * wake)))
        // The neck fills the chest-to-head wedge as the head lifts; it
        // belongs to the live pose, so it draws with the head assembly.
        // Face plane tints: the head reads one shade lighter than the
        // body, and the neck sinks darker so head, face, and chest never
        // fuse into one mass.
        let headTint = Self.mixed(CalmCityStyle.lavender, CalmCityStyle.paper, 0.30)
        fillTitanFacets(
            context: &context,
            sample: sample,
            facets: geometry.neck.facets,
            tint: Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ink, 0.30)
        )
        fillTitanFacets(context: &context, sample: sample, facets: geometry.head.facets, tint: headTint)
        fillTitanFacets(context: &context, sample: sample, facets: geometry.brow.facets, tint: headTint)
        // Face features are inlaid stone, not decals: dark solids slightly
        // proud of the face plane, so they hold a crisp edge at every zoom.
        let inlay = Self.mixed(CalmCityStyle.ink, CalmCityStyle.lavender, 0.22)
        fillTitanFacets(context: &context, sample: sample, facets: geometry.mouth.facets, tint: inlay)
        fillTitanFacets(context: &context, sample: sample, facets: geometry.eyeSlit.facets, tint: inlay)
        // Carve the sleep features: the closed eye slit, the mouth seam,
        // and the heavy brow overhang get ink outlines so the face reads as
        // chiseled stone whether the golem drowses or wakes.
        let featureInk = nightified(CalmCityStyle.ink, sample: sample)
        if let slitTop = geometry.eyeSlit.facets.first(where: { $0.light == .top }) {
            context.stroke(slitTop.path, with: .color(featureInk.opacity(0.60)), lineWidth: 0.75)
        }
        if let mouthTop = geometry.mouth.facets.first(where: { $0.light == .top }) {
            context.stroke(mouthTop.path, with: .color(featureInk.opacity(0.50)), lineWidth: 0.65)
        }
        if let browTop = geometry.brow.facets.first(where: { $0.light == .top }) {
            context.stroke(browTop.path, with: .color(featureInk.opacity(0.32)), lineWidth: 0.55)
        }
        if wake > 0.1 {
            let openness = min(1, (wake - 0.1) / 0.35)
            let gaze = CityTitanGaze.pupilOffset(
                seconds: seconds,
                wake: wake,
                reduceMotion: reduceMotion
            )
            let eyeCenter = Self.titanEyeGlowCenter(for: geometry)
            fillTitanFacets(context: &context, sample: sample, facets: geometry.eyeOpen.facets, tint: inlay)
            // The head lies on its cheek, so the sockets stack along the
            // world up axis: the pupil pair separates vertically and the
            // neck's ground-plane yaw never tilts that separation.
            let eyeOffset = geometry.eyeSocketOffset
            for side in [CGFloat(-1), CGFloat(1)] {
                let offset = CGPoint(x: gaze.x + side * eyeOffset.x, y: gaze.y + side * eyeOffset.y)
                let gazeCenter = CGPoint(x: eyeCenter.x + offset.x, y: eyeCenter.y + offset.y)
                if sample.night > 0.02 {
                    let glowRadius = 2.4 + 5.5 * openness
                    context.fill(
                        Path(ellipseIn: CGRect(
                            x: gazeCenter.x - glowRadius, y: gazeCenter.y - glowRadius,
                            width: glowRadius * 2, height: glowRadius * 2
                        )),
                        with: .radialGradient(
                            Gradient(colors: [
                                Color(red: 1, green: 0.72, blue: 0.35).opacity(0.50 * sample.night * openness),
                                .clear,
                            ]),
                            center: gazeCenter, startRadius: 0, endRadius: glowRadius
                        )
                    )
                }
                var gazeContext = context
                gazeContext.translateBy(x: offset.x, y: offset.y)
                fillTitanFacets(
                    context: &gazeContext, sample: sample, facets: geometry.pupil.facets,
                    tint: RGB(r: 235, g: 168, b: 82)
                )
            }
        }
        // A stone bridge divides the recessed eye strip into two sockets.
        fillTitanFacets(
            context: &context, sample: sample, facets: geometry.nose.facets,
            tint: headTint
        )
        // Zzz drifts up from the face while the cluster drowses.
        // No band gate: the golem reads as a province landmark, so its sleep
        // charms must survive the fully-zoomed-out view too.
        if wake < 0.3 {
            let footprint = geometry.head.worldFootprint
            let minX = footprint.map(\.x).min() ?? 0
            let maxX = footprint.map(\.x).max() ?? 0
            let minY = footprint.map(\.y).min() ?? 0
            let maxY = footprint.map(\.y).max() ?? 0
            let faceZ = geometry.head.baseZ + geometry.head.height + geometry.head.domePeak
            let drowse = (0.3 - wake) / 0.3
            for index in 0..<3 {
                // Snore glyphs freeze at a fixed drifting trail under
                // Reduce Motion: no idle oscillation, but the settled
                // sleep charm still reads identically at any timestamp.
                let cycle: CGFloat = reduceMotion
                    ? 0.18 + CGFloat(index) * 0.24
                    : CGFloat((seconds / 3.2 + Double(index) / 3)
                        .truncatingRemainder(dividingBy: 1))
                let opacity = (1 - cycle) * 0.78 * drowse
                guard opacity > 0.01 else { continue }
                let point = IsoProjection.project(
                    (minX + maxX) / 2 + CGFloat(cycle) * 1.7,
                    // The face is the head's camera-facing plane, so the
                    // glyphs rise off that side, not the back of the skull.
                    maxY - (maxY - minY) * 0.25,
                    faceZ + CGFloat(cycle) * 5.4
                )
                // World-unit size: scales with the camera like the titan
                // itself instead of shrinking as you zoom in.
                let size = 8 + 3.6 * cycle
                context.draw(
                    Text("z")
                        .font(.system(size: size, weight: .bold, design: .rounded))
                        .foregroundStyle(nightified(CalmCityStyle.ink, sample: sample).opacity(opacity)),
                    at: point,
                    anchor: .center
                )
            }
        }
    }



    /// Cluster-wide signals for the data-driven vignettes, computed once per
    /// overlay pass from the scape and the pending queue.
    struct ClusterVitals: Equatable, Sendable {
        /// Share allocated among GPUs with known availability.
        var allocationFraction: Double = 0
        var runningJobs: Int = 0
        var pendingJobs: Int = 0
        var busiestPlotID: String?
        var busiestAnchor: CGPoint?
        var busiestJobPressure: Double = 0
    }

    static func clusterVitals(scape: CityScape, pendingCount: Int) -> ClusterVitals {
        var vitals = ClusterVitals(pendingJobs: pendingCount)
        var total = 0
        var used = 0
        var seen = Set<String>()
        var best: (anchor: CGPoint, jobs: Int, jobPressure: Double, plotID: String)?
        for plot in scape.plots where !plot.isCivic {
            if seen.insert(plot.node.name).inserted {
                vitals.runningJobs += plot.node.jobs.count
            }
            if plot.mode == .vacant { total += 1 }
            guard plot.mode == .lit || plot.mode == .half else { continue }
            total += 1
            used += 1
            let jobs = plot.node.jobs.count
            guard jobs > 0 else { continue }
            let jobPressure = CityWindows.runningJobPressure(for: plot.node)
            let anchor = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
            if best == nil || jobs > best!.jobs || (jobs == best!.jobs && jobPressure > best!.jobPressure) {
                best = (anchor, jobs, jobPressure, plot.id)
            }
        }
        vitals.allocationFraction = total > 0 ? Double(used) / Double(total) : 0
        vitals.busiestPlotID = best?.plotID
        vitals.busiestAnchor = best?.anchor
        vitals.busiestJobPressure = best?.jobPressure ?? 0
        return vitals
    }

    /// Stylized far-rim mountains: flat screen-space prisms with split
    /// light/shadow faces, a jagged snow cap, and a haze mix toward the
    /// horizon so they read as distant scenery behind the town. Pure static
    /// geometry - the retained base stays byte-identical when jobs change.
    private func drawMountains(context: inout GraphicsContext, sample: CityPalette.Sample, visibleRect: CGRect) {
        // Distant ranges are indigo, the far-blue of a landscape print.
        let range = Self.mixed(CalmCityStyle.tile, CalmCityStyle.water, 0.4)
        let leftColor = Self.mixed(range, CalmCityStyle.ink, 0.12)
        let rightColor = Self.mixed(range, CalmCityStyle.paper, 0.40)
        let leftSnow = Self.mixed(CalmCityStyle.paper, CalmCityStyle.tile, 0.12)
        let rightSnow = CalmCityStyle.paper

        func point(from apex: CGPoint, toward base: CGPoint, amount: CGFloat) -> CGPoint {
            CGPoint(
                x: apex.x + (base.x - apex.x) * amount,
                y: apex.y + (base.y - apex.y) * amount
            )
        }

        // Atmospheric perspective: mountains sit on the far north/west rims,
        // so x+y is a stable depth proxy (smaller = farther from camera).
        // Farther massifs wash toward the horizon sky and lose outline
        // contrast; nearer ones stay saturated. Far-to-near paint order keeps
        // overlaps correct.
        let minDepth = staticPaths.mountains.first.map { $0.x + $0.y } ?? 0
        let maxDepth = staticPaths.mountains.last.map { $0.x + $0.y } ?? 0
        let depthSpan = max(maxDepth - minDepth, 0.001)
        let horizon = Self.mixed(
            CalmCityStyle.skyHorizon,
            CalmCityStyle.skyTop,
            0.35
        )
        let rockPool = ["rock.mountain.0", "rock.mountain.1", "rock.mountain.2", "rock.mountain", "rock.boulder.0"]
            .filter { spriteAtlas.hasSprite(key: $0) }
        for (mountainIndex, mountain) in staticPaths.mountains.enumerated() {
            let haze = 0.15 + 0.5 * (
                1 - (mountain.x + mountain.y - minDepth) / depthSpan
            )
            let geometry = mountain.geometry
            guard visibleRect.insetBy(
                dx: -24,
                dy: -24
            ).intersects(mountain.projectedBounds) else {
                continue
            }

            if !rockPool.isEmpty {
                let mHash = UInt(bitPattern: Self.byteHash("mountain-\(mountain.x)-\(mountain.y)"))
                // Keep natural mountain pass gaps along the rim instead of a uniform stamp wall
                if mountainIndex > 1 && mountainIndex < staticPaths.mountains.count - 2 && mHash % 7 == 3 {
                    continue
                }
                let rockKey = rockPool[Int(mHash % UInt(rockPool.count))]
                let scaleJitter = 0.88 + CGFloat((mHash >> 5) % 9) * 0.032
                if spriteAtlas.drawStaticSprite(
                    key: rockKey,
                    context: &context,
                    at: IsoProjection.project(mountain.x, mountain.y, 0),
                    sample: sample,
                    litFraction: 0.0,
                    opacity: max(0.55, Double(1 - haze * 0.45)),
                    scaleMultiplier: (mountain.height / 10.0) * scaleJitter,
                    flipX: (mHash >> 3) % 2 == 1
                ) {
                    continue
                }
            }

            context.fill(
                mountain.foothillSkirt,
                with: .color(nightified(
                    Self.mixed(
                        CalmCityStyle.leafDeep,
                        CalmCityStyle.tile,
                        0.40
                    ),
                    sample: sample
                ))
            )

            // One massif = jagged faces + summit ridge + snow cap; the loop
            // below draws a smaller companion peak behind the main one so
            // clusters read as multi-summit ranges instead of lone pyramids.
            func drawMassif(_ geometry: CityMountainGeometry) {
                func flank(_ shoulders: [CGPoint], corner: CGPoint) -> Path {
                    var path = Path()
                    path.move(to: geometry.apex)
                    for shoulder in shoulders { path.addLine(to: shoulder) }
                    path.addLine(to: corner)
                    path.addLine(to: geometry.near)
                    path.closeSubpath()
                    return path
                }
                let leftFace = flank(geometry.leftShoulders, corner: geometry.left)
                let rightFace = flank(geometry.rightShoulders, corner: geometry.right)
                // Faces shade from lit summit to grounded base with a
                // gradient: depth comes from value falloff instead of a
                // pasted shade wedge.
                let leftBaseMid = CGPoint(
                    x: (geometry.left.x + geometry.near.x) / 2,
                    y: (geometry.left.y + geometry.near.y) / 2
                )
                let rightBaseMid = CGPoint(
                    x: (geometry.right.x + geometry.near.x) / 2,
                    y: (geometry.right.y + geometry.near.y) / 2
                )
                let leftTop = nightified(Self.mixed(leftColor, horizon, haze), sample: sample)
                let leftBottom = nightified(
                    Self.mixed(Self.mixed(leftColor, CalmCityStyle.ink, 0.30), horizon, haze),
                    sample: sample
                )
                let rightTop = nightified(Self.mixed(rightColor, horizon, haze), sample: sample)
                let rightBottom = nightified(
                    Self.mixed(Self.mixed(rightColor, CalmCityStyle.ink, 0.16), horizon, haze),
                    sample: sample
                )
                context.fill(
                    leftFace,
                    with: .linearGradient(
                        Gradient(colors: [leftTop, leftBottom]),
                        startPoint: geometry.apex,
                        endPoint: leftBaseMid
                    )
                )
                context.fill(
                    rightFace,
                    with: .linearGradient(
                        Gradient(colors: [rightTop, rightBottom]),
                        startPoint: geometry.apex,
                        endPoint: rightBaseMid
                    )
                )
                // Jagged snow cap: notch points pushed further down-slope
                // break the cap's lower edge so it reads as wind-carved snow
                // rather than two pasted triangles.
                let capAmount: CGFloat = 0.30
                let capLeft = point(from: geometry.apex, toward: geometry.left, amount: capAmount * 1.08)
                let capNear = point(from: geometry.apex, toward: geometry.near, amount: capAmount * 0.92)
                let capRight = point(from: geometry.apex, toward: geometry.right, amount: capAmount)
                func notch(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
                    let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    return CGPoint(
                        x: mid.x + (mid.x - geometry.apex.x) * 0.42,
                        y: mid.y + (mid.y - geometry.apex.y) * 0.42
                    )
                }
                var leftCap = Path()
                leftCap.move(to: geometry.apex)
                leftCap.addLine(to: capNear)
                leftCap.addLine(to: notch(capNear, capLeft))
                leftCap.addLine(to: capLeft)
                leftCap.closeSubpath()
                var rightCap = Path()
                rightCap.move(to: geometry.apex)
                rightCap.addLine(to: capRight)
                rightCap.addLine(to: notch(capRight, capNear))
                rightCap.addLine(to: capNear)
                rightCap.closeSubpath()
                context.fill(
                    leftCap,
                    with: .color(nightified(Self.mixed(leftSnow, horizon, haze * 0.6), sample: sample, attenuation: 0.72))
                )
                context.fill(
                    rightCap,
                    with: .color(nightified(Self.mixed(rightSnow, horizon, haze * 0.6), sample: sample, attenuation: 0.72))
                )
            }

            // The companion summit is retained with the static scene.
            drawMassif(mountain.companionGeometry)
            drawMassif(geometry)
            // Darker base band grounds each massif against the terrain.
            let bandLeft = point(from: geometry.apex, toward: geometry.left, amount: 0.72)
            let bandNear = point(from: geometry.apex, toward: geometry.near, amount: 0.72)
            let bandRight = point(from: geometry.apex, toward: geometry.right, amount: 0.72)
            var band = Path()
            band.move(to: bandLeft)
            band.addLine(to: bandNear)
            band.addLine(to: bandRight)
            band.addLine(to: geometry.right)
            band.addLine(to: geometry.near)
            band.addLine(to: geometry.left)
            band.closeSubpath()
            context.fill(band, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.08 * Double(1 - haze))))
        }
    }

    private func drawCityDetail(
        context: inout GraphicsContext,
        staticPaths: CitySceneStaticPaths,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        chasm: CGRect?
    ) {
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        let asphalt = pixelArtActive
            ? surfaceColor(day: RGB(r: 126, g: 124, b: 122), night: RGB(r: 36, g: 42, b: 64), sample: sample)
            : surfaceColor(day: RGB(r: 166, g: 160, b: 152), night: RGB(r: 38, g: 44, b: 68), sample: sample)
        let curbStone = surfaceColor(day: RGB(r: 196, g: 192, b: 184), night: RGB(r: 54, g: 60, b: 86), sample: sample)
        let curbInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.28)
        let laneMarkingOpacity = plan.band == .province ? 0.45 : 0.85
        for (street, laneMarkings) in zip(staticPaths.localStreets, staticPaths.laneMarkings) where street.bounds.intersects(plan.visibleRect) {
            if chasm != nil && street.isCivic { continue }
            if pixelArtActive {
                context.stroke(street.path, with: .color(curbInk), style: StrokeStyle(lineWidth: 7.0, lineCap: .square, lineJoin: .miter))
                context.stroke(street.path, with: .color(curbStone), style: StrokeStyle(lineWidth: 6.2, lineCap: .square, lineJoin: .miter))
                context.stroke(street.path, with: .color(asphalt), style: StrokeStyle(lineWidth: 4.8, lineCap: .square, lineJoin: .miter))
                if laneMarkingOpacity > 0 {
                    context.stroke(
                        laneMarkings.path,
                        with: .color(CalmCityStyle.paper.color.opacity(laneMarkingOpacity * 0.72)),
                        style: StrokeStyle(lineWidth: 0.9, lineCap: .square, dash: [6.0, 4.5])
                    )
                }
            } else {
                context.stroke(street.path, with: .color(asphalt), lineWidth: 5.0)
                if laneMarkingOpacity > 0 {
                    context.stroke(
                        laneMarkings.path,
                        with: .color(CalmCityStyle.paper.color.opacity(laneMarkingOpacity * 0.8)),
                        style: StrokeStyle(lineWidth: 0.9, dash: [7.2, 4.2])
                    )
                }
            }
        }
        if pixelArtActive && plan.band != .province {
            let fleckLight = surfaceColor(day: RGB(r: 164, g: 160, b: 154), night: RGB(r: 58, g: 66, b: 96), sample: sample).opacity(0.55)
            let fleckDark = nightified(CalmCityStyle.ink, sample: sample).opacity(0.20)
            var lightFlecks = Path()
            var darkFlecks = Path()
            for (streetIndex, street) in scape.localStreets.enumerated() where street.count > 1 {
                if chasm != nil && street.contains(where: { isCivicRoadPoint($0, chasm: chasm) }) { continue }
                for segIndex in 0..<(street.count - 1) {
                    let a = street[segIndex], b = street[segIndex + 1]
                    let len = hypot(b.0 - a.0, b.1 - a.1)
                    guard len > 1 else { continue }
                    let count = min(12, max(2, Int(len / 3.2)))
                    for i in 0..<count {
                        let fh = UInt(bitPattern: Self.byteHash("asphalt-fleck-\(streetIndex)-\(segIndex)-\(i)"))
                        let t = CGFloat(fh % 97) / 97.0
                        let lat = (CGFloat((fh >> 7) % 100) / 100.0 - 0.5) * 0.65
                        let dx = (b.0 - a.0) / len
                        let dy = (b.1 - a.1) / len
                        let wx = a.0 + (b.0 - a.0) * t - dy * lat
                        let wy = a.1 + (b.1 - a.1) * t + dx * lat
                        let p = IsoProjection.project(wx, wy, 0.05)
                        guard plan.visibleRect.contains(p) else { continue }
                        let dot = CGRect(x: p.x.rounded() - 0.5, y: p.y.rounded() - 0.4, width: 1.0, height: 0.8)
                        if (fh >> 14) % 2 == 0 {
                            lightFlecks.addRect(dot)
                        } else {
                            darkFlecks.addRect(dot)
                        }
                    }
                }
            }
            context.fill(lightFlecks, with: .color(fleckLight))
            context.fill(darkFlecks, with: .color(fleckDark))
        }
        // Manhole dots at street midpoints: the smallest street-furniture
        // mark, only worth its ink at street zoom.
        if plan.band == .street {
            let manholeInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.16)
            for street in scape.localStreets where street.count > 1 {
                if chasm != nil && street.contains(where: { isCivicRoadPoint($0, chasm: chasm) }) { continue }
                for index in 0..<(street.count - 1) {
                    let a = street[index], b = street[index + 1]
                    let mid = IsoProjection.project((a.0 + b.0) / 2, (a.1 + b.1) / 2, 0.04)
                    guard plan.visibleRect.contains(mid) else { continue }
                    context.fill(
                        Path(ellipseIn: CGRect(x: mid.x - 1.1, y: mid.y - 0.55, width: 2.2, height: 1.1)),
                        with: .color(manholeInk)
                    )
                }
            }
        }
    }

    /// Sidewalk furniture for the street band: benches and planters alternate
    /// along the local-street sidewalks, hydrants hug intersection corners,
    /// and mailboxes stand at every second plot corner. Placement derives only
    /// from world geometry (streets, plots, lamps) so the set is stable
    /// regardless of job data. Drawn from the depth-sorted pass so props in
    /// front of a plot podium paint over it instead of being buried.
    private func drawStreetProp(
        context: inout GraphicsContext,
        prop: CityPlacementPlan.Prop,
        sample: CityPalette.Sample
    ) {
        switch prop.kind {
        case let .bench(alongX, rearX, rearY):
            drawStreetPropBench(context: &context, x: prop.x, y: prop.y, alongX: alongX, rearX: rearX, rearY: rearY, sample: sample)
        case let .planter(seed):
            drawStreetPropPlanter(context: &context, x: prop.x, y: prop.y, seed: seed, sample: sample)
        case .hydrant:
            drawStreetPropHydrant(context: &context, x: prop.x, y: prop.y, sample: sample)
        case .mailbox:
            drawStreetPropMailbox(context: &context, x: prop.x, y: prop.y, sample: sample)
        }
    }
    /// Tiny ink contact shadow: world radii mapped through the iso scale so
    /// the ellipse hugs the prop footprint at every zoom.
    private func streetPropShadow(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat,
        worldRX: CGFloat, worldRY: CGFloat,
        sample: CityPalette.Sample
    ) {
        let center = IsoProjection.project(x, y, 0.01)
        let radiusX = worldRX * IsoProjection.s, radiusY = worldRY * IsoProjection.fy
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - radiusX, y: center.y - radiusY, width: radiusX * 2, height: radiusY * 2)),
            with: .color(nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.8).opacity(0.12))
        )
    }

    /// Wood-slat bench facing the road: a seat box on two stubby legs with a
    /// back slat standing at the edge away from the asphalt.
    private func drawStreetPropBench(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat,
        alongX: Bool,
        rearX: CGFloat, rearY: CGFloat,
        sample: CityPalette.Sample
    ) {
        let wood = Self.mixed(CalmCityStyle.marigold, CalmCityStyle.soilTop, 0.45)
        let leg = nightified(Self.mixed(wood, CalmCityStyle.ink, 0.3), sample: sample, attenuation: 0.8)
        let top = nightified(wood, sample: sample, attenuation: 0.8)
        let se = nightified(Self.mixed(wood, CalmCityStyle.ink, 0.22), sample: sample, attenuation: 0.8)
        let sw = nightified(Self.mixed(wood, CalmCityStyle.ink, 0.34), sample: sample, attenuation: 0.8)
        streetPropShadow(context: &context, x: x, y: y, worldRX: 0.6, worldRY: 0.25, sample: sample)
        let halfLength: CGFloat = 0.5, halfDepth: CGFloat = 0.175, legSize: CGFloat = 0.08
        for end in [-1 as CGFloat, 1] {
            let legX = alongX ? x + end * (halfLength - 0.06 - legSize) : x - legSize / 2
            let legY = alongX ? y - legSize / 2 : y + end * (halfLength - 0.06 - legSize)
            box(context: &context, x: legX, y: legY, w: legSize, d: legSize, h: 0.28, top: leg, se: leg, sw: leg)
        }
        box(
            context: &context,
            x: alongX ? x - halfLength : x - halfDepth,
            y: alongX ? y - halfDepth : y - halfLength,
            w: alongX ? halfLength * 2 : halfDepth * 2,
            d: alongX ? halfDepth * 2 : halfLength * 2,
            h: 0.40, z0: 0.28, top: top, se: se, sw: sw
        )
        let backCenterX = x + rearX * (halfDepth - 0.05), backCenterY = y + rearY * (halfDepth - 0.05)
        box(
            context: &context,
            x: alongX ? backCenterX - halfLength : backCenterX - 0.05,
            y: alongX ? backCenterY - 0.05 : backCenterY - halfLength,
            w: alongX ? halfLength * 2 : 0.1,
            d: alongX ? 0.1 : halfLength * 2,
            h: 0.75, z0: 0.40, top: top, se: se, sw: sw
        )
    }

    /// Paper-tone planter tub with tiny leaf tufts and a single blossom dot;
    /// tuft offsets derive from the placement hash so each pot differs.
    private func drawStreetPropPlanter(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat,
        seed: Int,
        sample: CityPalette.Sample
    ) {
        let tub = Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.3)
        let top = nightified(tub, sample: sample, attenuation: 0.8)
        let se = nightified(Self.mixed(tub, CalmCityStyle.ink, 0.22), sample: sample, attenuation: 0.8)
        let sw = nightified(Self.mixed(tub, CalmCityStyle.ink, 0.34), sample: sample, attenuation: 0.8)
        streetPropShadow(context: &context, x: x, y: y, worldRX: 0.3, worldRY: 0.2, sample: sample)
        box(context: &context, x: x - 0.225, y: y - 0.225, w: 0.45, d: 0.45, h: 0.35, top: top, se: se, sw: sw)
        let leaf = nightified(CalmCityStyle.leaf, sample: sample, attenuation: 0.8)
        let leafDeep = nightified(CalmCityStyle.leafDeep, sample: sample, attenuation: 0.8)
        for tuft in 0..<3 {
            let dx = (CGFloat((seed >> (tuft * 5)) % 13) / 13 - 0.5) * 0.24
            let dy = (CGFloat((seed >> (tuft * 5 + 7)) % 11) / 11 - 0.5) * 0.24
            let z = 0.5 + CGFloat((seed >> (tuft * 3 + 12)) % 5) / 5 * 0.2
            let point = IsoProjection.project(x + dx, y + dy, z)
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - 0.8, y: point.y - 0.45, width: 1.6, height: 0.9)),
                with: .color(tuft % 2 == 0 ? leaf : leafDeep)
            )
        }
        let bloom = IsoProjection.project(x, y, 0.68)
        context.fill(
            Path(ellipseIn: CGRect(x: bloom.x - 0.5, y: bloom.y - 0.5, width: 1, height: 1)),
            with: .color(nightified(CalmCityStyle.blossom, sample: sample, attenuation: 0.8))
        )
    }

    /// Coral hydrant: a small voxel body with a dome cap and two side nubs.
    private func drawStreetPropHydrant(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat,
        sample: CityPalette.Sample
    ) {
        let coral = Self.mixed(CalmCityStyle.coral, CalmCityStyle.ink, 0.1)
        let top = nightified(Self.mixed(CalmCityStyle.coral, CalmCityStyle.paper, 0.2), sample: sample, attenuation: 0.8)
        let body = nightified(coral, sample: sample, attenuation: 0.8)
        let se = nightified(Self.mixed(coral, CalmCityStyle.ink, 0.25), sample: sample, attenuation: 0.8)
        let sw = nightified(Self.mixed(coral, CalmCityStyle.ink, 0.38), sample: sample, attenuation: 0.8)
        streetPropShadow(context: &context, x: x, y: y, worldRX: 0.16, worldRY: 0.12, sample: sample)
        box(context: &context, x: x - 0.11, y: y - 0.11, w: 0.22, d: 0.22, h: 0.5, top: body, se: se, sw: sw)
        box(context: &context, x: x - 0.07, y: y - 0.07, w: 0.14, d: 0.14, h: 0.62, z0: 0.5, top: top, se: se, sw: sw)
        box(context: &context, x: x + 0.11, y: y - 0.03, w: 0.06, d: 0.06, h: 0.36, z0: 0.28, top: top, se: se, sw: sw)
        box(context: &context, x: x - 0.03, y: y + 0.11, w: 0.06, d: 0.06, h: 0.36, z0: 0.28, top: top, se: se, sw: sw)
    }

    /// Water-blue mailbox on a dark ink-blue post with a tiny paper flag.
    private func drawStreetPropMailbox(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat,
        sample: CityPalette.Sample
    ) {
        let post = nightified(Self.mixed(CalmCityStyle.ink, CalmCityStyle.water, 0.2), sample: sample, attenuation: 0.8)
        let top = nightified(CalmCityStyle.water, sample: sample, attenuation: 0.8)
        let se = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.22), sample: sample, attenuation: 0.8)
        let sw = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.34), sample: sample, attenuation: 0.8)
        let flag = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.8)
        streetPropShadow(context: &context, x: x, y: y, worldRX: 0.15, worldRY: 0.1, sample: sample)
        box(context: &context, x: x - 0.035, y: y - 0.035, w: 0.07, d: 0.07, h: 0.55, top: post, se: post, sw: post)
        box(context: &context, x: x - 0.17, y: y - 0.12, w: 0.34, d: 0.24, h: 0.79, z0: 0.55, top: top, se: se, sw: sw)
        box(context: &context, x: x + 0.15, y: y - 0.015, w: 0.03, d: 0.03, h: 0.93, z0: 0.79, top: flag, se: flag, sw: flag)
        box(context: &context, x: x + 0.15, y: y - 0.015, w: 0.11, d: 0.03, h: 0.95, z0: 0.92, top: flag, se: flag, sw: flag)
    }

    /// One row of a plot's label slip. Rows fade with their zoom band and
    /// give up their height as they go, so the slip closes around them.
    private struct SlipRow {
        let text: String
        let font: Font
        let alpha: Double
        var mark: Color?
    }

    /// A slip's rows, measured and stacked; the pennants plan around its frame before anything is drawn.
    private struct SlipLayout {
        var rows: [(text: GraphicsContext.ResolvedText, size: CGSize, y: CGFloat, mark: Color?, alpha: Double)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
        var lead: CGFloat = 0
        var strongest = 0.0

        static let markSide: CGFloat = 5.5
        static let markGap: CGFloat = 4

        /// The slip's paper, for rows laid from `anchor`.
        func frame(at anchor: CGPoint) -> CGRect {
            CGRect(x: anchor.x - width / 2 - 6, y: anchor.y - lead - 3, width: width + 12, height: height + 7)
        }
    }

    private func layoutSlip(context: GraphicsContext, rows: [SlipRow], leadingRowSitsAbove: Bool) -> SlipLayout? {
        let visible = rows.filter { $0.alpha > 0.01 }
        guard let strongest = visible.map(\.alpha).max() else { return nil }
        var layout = SlipLayout(strongest: strongest)
        for (index, row) in visible.enumerated() {
            let text = context.resolve(Text(row.text).font(row.font).foregroundStyle(CalmCityStyle.ink.color.opacity(row.alpha)))
            let size = text.measure(in: CGSize(width: 420, height: 24))
            layout.rows.append((text, size, layout.height, row.mark, row.alpha))
            layout.width = max(layout.width, size.width + (row.mark == nil ? 0 : SlipLayout.markSide + SlipLayout.markGap))
            let advance = (size.height - 1) * CGFloat(min(1, row.alpha / 0.25))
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
        context.fill(shape, with: .color(CalmCityStyle.paper.color.opacity(0.96 * presence)))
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

    private func drawLabels(
        context: inout GraphicsContext,
        overlayContext: inout GraphicsContext,
        plots: [CityPlot],
        scale: CGFloat,
        date: Date,
        camera: CityCamera,
        band: ZoomBand,
        palette: AppPalette,
        visibleRect: CGRect,
        exclusionRects: [CGRect],
        hoveredPlotID: String? = nil
    ) {
        var activityLabels: [String: String?] = [:]
        let labels = plots.enumerated().map { index, plot in
            let activity = plot.isCivic ? nil : (activityLabels[plot.node.name] ?? gpuActivityLabel(nodeName: plot.node.name, at: date))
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
            let showsPlate = plateOpacity > 0
            if showsPlate {
                rows.append(SlipRow(
                    text: plotLabel(for: plot),
                    font: .system(size: 11.5, weight: .semibold, design: .serif),
                    alpha: plateOpacity
                ))
            }
            rows.append(SlipRow(text: Self.hardwareSignText(for: plot), font: Self.labelFont(weight: .medium), alpha: signageOpacity))
            if band == .street {
                for line in Self.jobPlateLines(node: plot.node) {
                    rows.append(SlipRow(text: line, font: Self.labelFont(weight: .regular), alpha: 0.78))
                }
            }
            if showsPlate {
                let status = plateStatus(for: plot, palette: palette)
                rows.append(SlipRow(text: status.0, font: Self.labelFont(weight: .medium), alpha: plateOpacity, mark: status.1))
                // One measured cue per visible node, never per inferred GPU plot.
                if let activity = label.activity, telemetryNodes.insert(plot.node.name).inserted {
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
        let jobLineCount = band == .street ? Self.jobPlateLines(node: plot.node).count : 0
        let lines = [
            plotLabel(for: plot),
            Self.hardwareSignText(for: plot),
            plot.mode == .unknown ? "usage unknown" : plot.node.stateLabel,
            activity ?? "",
        ] + (band == .street ? Self.jobPlateLines(node: plot.node) : [])
        let width = CGFloat(lines.map(\.count).max() ?? 0) * 7 + 4
        let minY = sign.y - 14
        let maxY = sign.y + 24 + CGFloat(jobLineCount) * 10 + 12
        return CGRect(x: sign.x - width / 2, y: minY, width: width, height: maxY - minY)
    }

    /// One measured row per node. A retained older reading is still shown,
    /// carrying its age so it cannot be mistaken for current; with no usable
    /// reading the row is omitted rather than printing "unknown" everywhere.
    private func gpuActivityLabel(nodeName: String, at date: Date) -> String? {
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

    private func drawSmoke(context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec, windowFill: Double, date: Date, scale: CGFloat) {
        var stackLift: CGFloat = 0, stackDX: CGFloat = 0, stackDY: CGFloat = 0
        for fixture in building.fixtures { if case let .smokestack(dx, dy) = fixture { stackLift = 1.5; stackDX = dx; stackDY = dy } }
        for puff in CityWhimsy.smokePuffs(plotID: plot.id, plotOrigin: CGPoint(x: plot.x, y: plot.y), building: building, load: windowFill, date: date, reduceMotion: reduceMotion) {
            let point = IsoProjection.project(puff.x + stackDX, puff.y + stackDY, puff.z + stackLift)
            let radius = puff.radius * scale
            context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)), with: .color(Color(white: 0.85).opacity(puff.opacity * 0.5)))
        }
    }



    private func drawHoverTooltip(
        context: inout GraphicsContext,
        point: CGPoint?,
        plotID: String?,
        scape: CityScape,
        band: ZoomBand,
        size: CGSize
    ) {
        guard let point,
              let plotID,
              let plot = scape.plots.first(where: { $0.id == plotID }) else { return }
        let text: String
        if plot.isCivic {
            let allocated = plot.node.cpu?.allocated.map(String.init) ?? "?"
            let total = plot.node.cpu?.total.map(String.init) ?? "?"
            let state = plot.mode == .unknown ? "usage unknown" : plot.node.stateLabel
            text = "\(plot.node.name) · \(allocated)/\(total) cores · \(state)"
        } else if band == .province {
            text = "\(plot.node.name) · \(plot.node.jobs.count { $0.state == "RUNNING" }) running · \(plot.node.freeInText)"
        } else {
            let name = plot.gpuCount > 1 ? "\(plot.node.name) · GPU \(plot.gpuIndex) of \(plot.gpuCount)" : plot.node.name
            text = "\(name) · \(CalmCityStyle.buildingState(for: plot).rawValue)"
        }
        let resolved = context.resolve(Text(text).font(Self.labelFont(size: 10.5, weight: .medium)).foregroundStyle(CityTooltipStyle.foreground.color))
        let measured = resolved.measure(in: CGSize(width: size.width - 8, height: size.height))
        let plate = CityTooltipLayout.plate(
            preferredSize: CGSize(width: measured.width + 14, height: max(22, measured.height + 8)),
            anchoredAt: point,
            canvasSize: size
        )
        context.fill(Path(roundedRect: plate, cornerRadius: 3), with: .color(CalmCityStyle.ink.color.opacity(0.94)))
        context.draw(resolved, at: CGPoint(x: plate.minX + 7, y: plate.midY), anchor: .leading)
    }

    private func drawSelectionOutline(context: inout GraphicsContext, plot: CityPlot) {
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
    private struct RouteStop {
        let stop: CityRoute.Stop
        let hasGap: Bool
        let ground: [CGPoint]
        let roof: CGPoint
    }

    /// Every node of a shortlisted GPU profile, leading rank first.
    private func routeStops(for route: CityRoute, camera: CityCamera) -> [RouteStop] {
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
    private func drawRouteStakes(context: inout GraphicsContext, stops: [RouteStop]) {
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
    private struct RoutePennant {
        let stop: RouteStop
        let slip: SlipLayout
        /// The top of the staff, where the slip is planted.
        var foot: CGPoint

        var anchor: CGPoint { CGPoint(x: foot.x, y: foot.y - slip.height - 3) }
        var frame: CGRect { slip.frame(at: anchor) }
        /// The slip and the staff beneath it.
        var reach: CGRect {
            CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(frame.height, stop.roof.y - frame.minY))
                .insetBy(dx: -3, dy: -3)
        }
    }

    /// One pennant per shortlisted tier, on a roof of its gap node if it has
    /// one, in the labels' own paper and ink. The pick is planted first, where
    /// it belongs; a pennant that would cover another flies from a taller staff.
    private func routePennants(context: GraphicsContext, stops: [RouteStop]) -> [RoutePennant] {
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
    private func drawRoutePennants(context: inout GraphicsContext, pennants: [RoutePennant]) {
        for pennant in pennants.reversed() {
            var staff = Path()
            staff.move(to: pennant.stop.roof)
            staff.addLine(to: pennant.foot)
            context.stroke(staff, with: .color(CalmCityStyle.ink.color.opacity(0.9)), lineWidth: 1)
            drawSlip(context: &context, at: pennant.anchor, layout: pennant.slip)
        }
    }

    private func drawAgentBubble(
        context: inout GraphicsContext,
        agent: CityAgentFrame,
        text: String,
        shownAt: Date,
        date: Date,
        camera: CityCamera,
        size: CGSize
    ) {
        let opacity = CityBubbleTiming.opacity(shownAt: shownAt, now: date)
        guard opacity > 0 else { return }
        let anchor = camera.apply(IsoProjection.project(agent.x, agent.y, agent.z + 1.75))
        let resolved = context.resolve(Text(text).font(.caption2.monospaced().weight(.semibold)).foregroundStyle(CalmCityStyle.paper.color))
        let measured = resolved.measure(in: CGSize(width: size.width - 8, height: size.height))
        let plate = CityTooltipLayout.plate(
            preferredSize: CGSize(width: measured.width + 14, height: max(22, measured.height + 8)),
            anchoredAt: anchor,
            canvasSize: size
        )
        context.fill(Path(roundedRect: plate, cornerRadius: 5), with: .color(CalmCityStyle.ink.color.opacity(0.94 * opacity)))
        let tailBase = CGPoint(x: min(max(plate.minX + 8, anchor.x), plate.maxX - 8), y: plate.maxY)
        var tail = Path()
        tail.move(to: CGPoint(x: tailBase.x - 4, y: tailBase.y))
        tail.addLine(to: CGPoint(x: tailBase.x + 4, y: tailBase.y))
        tail.addLine(to: anchor)
        tail.closeSubpath()
        context.fill(tail, with: .color(CalmCityStyle.ink.color.opacity(0.94 * opacity)))
        context.opacity = opacity
        context.draw(resolved, at: CGPoint(x: plate.minX + 7, y: plate.midY), anchor: .leading)
        context.opacity = 1
    }

    private func drawZoomBandBadge(context: inout GraphicsContext, size: CGSize, band: ZoomBand, phase: String) {
        let name: String = switch band {
        case .province: "PROVINCE"
        case .city: "CITY"
        case .street: "STREET"
        }
        let hint = band == .province ? " · scroll or ⊕ to zoom" : ""
        drawText(
            context: &context,
            "\(name) · \(phase)\(hint)",
            at: CGPoint(x: 12, y: size.height - 14),
            font: .caption2.monospaced().weight(.bold),
            color: CalmCityStyle.paper.color.opacity(band == .province ? 0.36 : 0.5),
            anchor: .bottomLeading
        )
    }




    private func drawEmoteBubble(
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
        _ = spriteAtlas.drawStaticSprite(
            key: key,
            context: &context,
            at: anchor,
            sample: sample,
            litFraction: 0.0,
            opacity: opacity,
            scaleMultiplier: scaleMultiplier
        )
    }

    static func actorSpriteCandidates(role: ActorRole, action: ActorActionState) -> [String] {
        switch (role, action) {
        case (.own, .walk):
            ["actor.own.walk", "actor.researcher.walk"]
        case (.own, .work):
            ["actor.own.work", "actor.researcher.work", "actor.own.walk", "actor.researcher.walk"]
        case (.own, .cheer):
            ["actor.own.cheer", "actor.researcher.cheer", "actor.own.walk", "actor.researcher.walk"]
        case (.own, .idle):
            ["actor.researcher.idle", "actor.own.work", "actor.researcher.walk"]
        case (.own, .sit):
            ["actor.researcher.sit", "actor.own.work", "actor.researcher.walk"]
        case (.own, .wait):
            ["actor.researcher.wait", "actor.own.work", "actor.researcher.walk"]
        case (.agent, .walk):
            ["actor.agent.walk", "actor.researcher.walk"]
        case (.agent, .work):
            ["actor.agent.walk", "actor.researcher.work", "actor.researcher.walk"]
        case (.agent, .idle):
            ["actor.researcher.idle", "actor.agent.walk", "actor.researcher.walk"]
        case (.agent, .sit):
            ["actor.researcher.sit", "actor.agent.walk", "actor.researcher.walk"]
        case (.agent, .wait):
            ["actor.researcher.wait", "actor.agent.walk", "actor.researcher.walk"]
        case (.agent, .cheer):
            ["actor.researcher.cheer", "actor.agent.walk", "actor.researcher.walk"]
        case (.shopper, .walk):
            ["actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .idle):
            ["actor.researcher.idle", "actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .sit):
            ["actor.researcher.sit", "actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .wait):
            ["actor.researcher.wait", "actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .work):
            ["actor.researcher.work", "actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .cheer):
            ["actor.researcher.cheer", "actor.shopper.walk", "actor.researcher.walk"]
        case (.researcher, .walk):
            ["actor.researcher.walk"]
        case (.researcher, .idle):
            ["actor.researcher.idle", "actor.researcher.walk"]
        case (.researcher, .sit):
            ["actor.researcher.sit", "actor.researcher.walk"]
        case (.researcher, .work):
            ["actor.researcher.work", "actor.researcher.walk"]
        case (.researcher, .wait):
            ["actor.researcher.wait", "actor.researcher.walk"]
        case (.researcher, .cheer):
            ["actor.researcher.cheer", "actor.researcher.walk"]
        }
    }

    /// Jacket colours researchers are recoloured into (see
    /// `CitySpriteAtlas.accentRecolorKeyPrefix`), in hue order: yellow,
    /// green, blue, violet, pink.
    static let actorShirtPalette: [Color] = [
        Color(red: 1, green: 0.82, blue: 0.25),
        Color(red: 0.45, green: 0.78, blue: 0.35),
        Color(red: 0.30, green: 0.52, blue: 0.95),
        Color(red: 0.62, green: 0.42, blue: 0.92),
        Color(red: 1, green: 0.31, blue: 0.63),
    ]

    /// Palette indexes for a paired activity (picnic sitters, ball players):
    /// two or three steps apart around the hue wheel, so the pair never
    /// shares or neighbours a hue; seeded by plot so pairs vary by city.
    static func pairedShirtIndexes(plotID: String) -> (Int, Int) {
        let count = actorShirtPalette.count
        let first = (byteHash("\(plotID)-pair-shirt") & Int.max) % count
        let step = 2 + (byteHash("\(plotID)-pair-step") & Int.max) % 2
        return (first, (first + step) % count)
    }

    static func pairedShirts(plotID: String) -> (Color, Color) {
        let (a, b) = pairedShirtIndexes(plotID: plotID)
        return (actorShirtPalette[a], actorShirtPalette[b])
    }

    private func drawBlob(
        context: inout GraphicsContext,
        at point: CGPoint,
        key: String,
        heading: CGSize,
        date: Date,
        sample: CityPalette.Sample,
        opacity: Double = 1,
        shirtColor: Color? = nil,
        role: ActorRole = .researcher,
        action: ActorActionState = .idle,
        fpsOverride: Double? = nil,
        speedMultiplier: Double = 1.0,
        emoteKey: String? = nil
    ) {
        guard opacity > 0 else { return }
        let hash = stableByteHash(key)
        let resolvedRole: ActorRole = (role == .researcher && identity.isOwn(key)) ? .own : role
        let actorKeys = Self.actorSpriteCandidates(role: resolvedRole, action: action)
        if let actorKey = spriteAtlas.firstAvailableKey(actorKeys) {
            let shirt = shirtColor ?? Self.actorShirtPalette[(hash & Int.max) % Self.actorShirtPalette.count]
            var spriteContext = context
            spriteContext.opacity *= opacity
            spriteContext.fill(
                Path(ellipseIn: CGRect(x: point.x - 0.27, y: point.y - 0.10, width: 0.54, height: 0.20)),
                with: .color(.black.opacity(0.30))
            )
            let phaseOffset = Double(abs(hash) % 97) / 17.0
            if spriteAtlas.drawAnySprite(
                key: actorKey,
                context: &spriteContext,
                at: point,
                headingRadians: Double(atan2(heading.height, heading.width)),
                flipX: CityRenderPolicies.shouldMirrorBlob(heading: heading),
                time: date.timeIntervalSinceReferenceDate,
                phaseOffset: phaseOffset,
                fpsOverride: fpsOverride,
                speedMultiplier: speedMultiplier,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: (action == .work || action == .cheer) ? 1.0 : 0.35,
                // The operator's own avatar keeps its authored marigold kit.
                accentColor: resolvedRole == .own ? nil : shirt
            ) {
                if let emoteKey {
                    let bubbleHeight: CGFloat = action == .sit ? 1.55 : (action == .cheer ? 2.10 : 1.85)
                    drawEmoteBubble(
                        key: emoteKey,
                        context: &context,
                        at: point,
                        aboveWorldHeight: bubbleHeight,
                        date: date,
                        sample: sample,
                        opacity: opacity,
                        phaseSeed: phaseOffset
                    )
                }
                return
            }
        }
        let blink = !reduceMotion
            && (date.timeIntervalSinceReferenceDate + Double(hash % 97) / 9)
                .truncatingRemainder(dividingBy: 3.8) < 0.12
        let heightScale: CGFloat = blink ? 0.90 : 1
        let shirt = shirtColor ?? [
            Color(red: 1, green: 0.31, blue: 0.63),
            Color(red: 0.30, green: 0.52, blue: 0.95),
            Color(red: 1, green: 0.82, blue: 0.25),
            Color(red: 0.45, green: 0.78, blue: 0.35),
            Color(red: 1, green: 0.55, blue: 0.20),
        ][(hash & Int.max) % 5]
        let ink = Self.outlineInk
        let skin = Color(red: 0.99, green: 0.80, blue: 0.62)
        let hair = Color(red: 0.16, green: 0.12, blue: 0.10)
        _ = sample
        var figureContext = context
        figureContext.opacity *= opacity
        if CityRenderPolicies.shouldMirrorBlob(heading: heading) {
            figureContext.concatenate(CGAffineTransform(translationX: point.x, y: 0).scaledBy(x: -1, y: 1).translatedBy(x: -point.x, y: 0))
        }
        figureContext.fill(
            Path(ellipseIn: CGRect(x: point.x - 0.27, y: point.y - 0.10, width: 0.54, height: 0.20)),
            with: .color(.black.opacity(0.30))
        )
        let bodyHeight = Self.humanWorldHeight * 0.625 * heightScale
        let headHeight = Self.humanWorldHeight * 0.375 * heightScale
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.28, d: 0.24, h: bodyHeight, z0: 0,
            top: shirt, se: shirt.opacity(0.75), sw: shirt.opacity(0.58), ink: ink
        )
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.19, d: 0.19, h: headHeight, z0: bodyHeight,
            top: hair, se: skin.opacity(0.86), sw: skin.opacity(0.72), ink: ink
        )
    }



    /// Bipedal kaiju assembled from tapered world solids: broad haunches over
    /// bent knees, a hip mass leaning forward into a raised ribcage, a pale
    /// belly slung beneath it, short folded arms, a dorsal crest that grows
    /// from the tail tip to the shoulders, and a browed skull with a tapering
    /// muzzle over a dark maw. Parts paint in world-depth order, so the
    /// silhouette reads the same whichever way the creature patrols.
    func drawKaiju(
        context: inout GraphicsContext,
        pose: CityWhimsy.KaijuPose,
        sample: CityPalette.Sample,
        detail: CityCreatureDetail,
        clay: Bool = false,
        isRoaring: Bool = false,
        date: Date = .distantPast
    ) {
        let heading = pose.heading >= 0 ? CGFloat(1) : -1
        let forward = CGVector(dx: heading, dy: 0)
        let attenuation = detail == .silhouette ? 0.52 : 0.58
        let bodyBase = detail == .silhouette
            ? Self.mixed(CalmCityStyle.spruce, CalmCityStyle.ink, 0.54)
            : Self.mixed(CalmCityStyle.spruce, CalmCityStyle.leaf, 0.56)
        func tone(
            _ base: RGB,
            deepen: Double = 0
        ) -> (top: RGB, left: RGB, right: RGB) {
            CityPalette.faceColors(
                base: base,
                sample: sample,
                nightAttenuation: attenuation + deepen
            )
        }
        let clayPalette: (top: RGB, left: RGB, right: RGB) = (
            top: RGB(r: 232, g: 228, b: 222),
            left: RGB(r: 148, g: 142, b: 136),
            right: RGB(r: 192, g: 186, b: 178)
        )
        let bodyFaces = clay ? clayPalette : tone(bodyBase)
        let hideFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.ink, 0.14))
        let tailFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.ink, 0.22))
        let bellyFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.paper, 0.38))
        let scuteFaces = clay ? clayPalette : tone(
            Self.mixed(Self.mixed(bodyBase, CalmCityStyle.paper, 0.60), CalmCityStyle.marigold, 0.14),
            deepen: 0.10
        )
        let headFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.paper, 0.10))
        let jawFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.ink, 0.28), deepen: 0.18)
        let mawFaces = clay ? (top: RGB(r: 120, g: 115, b: 110), left: RGB(r: 96, g: 92, b: 88), right: RGB(r: 110, g: 105, b: 100)) : tone(Self.mixed(CalmCityStyle.ink, CalmCityStyle.coral, 0.22), deepen: 0.10)
        let boneFaces = clay ? clayPalette : tone(Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.14), deepen: 0.12)
        let eyeFaces = clay ? clayPalette : tone(CalmCityStyle.paper, deepen: 0.20)
        let pupilFaces = clay ? clayPalette : tone(CalmCityStyle.ink)
        let plateFaces = clay ? (top: RGB(r: 222, g: 218, b: 212), left: RGB(r: 142, g: 136, b: 130), right: RGB(r: 184, g: 178, b: 170)) : CityPalette.faceColors(
            base: Self.mixed(CalmCityStyle.marigold, CalmCityStyle.paper, Double(pose.roar) * 0.3),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.38 : 0.48
        )
        let rig = CityActorFootprints.kaiju(
            center: CGPoint(x: pose.x, y: pose.y),
            heading: heading,
            bob: pose.bob,
            step: pose.step,
            tailPhase: pose.tailPhase,
            jawDrop: pose.jawDrop,
            headRear: pose.headRear,
            liveliness: pose.liveliness,
            stride: pose.stride,
            sway: pose.sway
        )

        if !clay {
            let shadowCenter = IsoProjection.project(pose.x, pose.y, 0.02)
            context.fill(
                Path(ellipseIn: CGRect(
                    x: shadowCenter.x - 20,
                    y: shadowCenter.y - 6,
                    width: 40,
                    height: 12
                )),
                with: .color(
                    nightified(CalmCityStyle.ink, sample: sample)
                        .opacity(CityCreatureGeometry.Kaiju.shadowOpacity)
                )
            )
        }

        if !clay, let kaijuKey = spriteAtlas.firstAvailableKey(["landmark.kaiju"]),
           spriteAtlas.drawAnySprite(
               key: kaijuKey,
               context: &context,
               at: IsoProjection.project(pose.x, pose.y, pose.bob),
               headingRadians: pose.heading >= 0 ? Double.pi / 4 : -3 * Double.pi / 4,
               flipX: pose.heading < 0,
               time: isRoaring ? date.timeIntervalSinceReferenceDate : Double(pose.step),
               speedMultiplier: isRoaring ? 2.4 : 1.0,
               reduceMotion: reduceMotion,
               sample: sample,
               litFraction: isRoaring ? 1.0 : max(0.25, Double(pose.roar))
           ) {
            if isRoaring {
                let headAnchor = IsoProjection.project(pose.x + (pose.heading >= 0 ? 1.4 : -1.4), pose.y - 0.8, 16.5 + pose.bob)
                drawEmoteBubble(
                    key: "emote.spark",
                    context: &context,
                    at: headAnchor,
                    aboveWorldHeight: 2.2,
                    date: date,
                    sample: sample,
                    scaleMultiplier: 1.65
                )
                let burstT = reduceMotion ? 0.45 : date.timeIntervalSinceReferenceDate
                for i in 0..<10 {
                    let angle = Double(i) * (Double.pi * 2 / 10) + burstT * 3.2
                    let dist = CGFloat(6.0 + 10.0 * (0.5 + 0.5 * sin(burstT * 6.5 + Double(i))))
                    let sx = headAnchor.x + CGFloat(cos(angle)) * dist
                    let sy = headAnchor.y - 8 + CGFloat(sin(angle)) * dist * 0.72
                    let sparkColor = i.isMultiple(of: 2)
                        ? Color(red: 1.0, green: 0.82, blue: 0.25)
                        : Color(red: 1.0, green: 0.94, blue: 0.58)
                    context.fill(
                        Path(CGRect(x: sx - 1.2, y: sy - 1.2, width: 2.4, height: 2.4)),
                        with: .color(sparkColor.opacity(0.92))
                    )
                }
            }
            return
        }

        // Stomp dust: a puff blooms at each foot right after it lands.
        if !clay, detail != .silhouette {
            for (index, foot) in rig.feet.enumerated() {
                let landPhase: CGFloat = index == 0 ? 0.5 : 0.0
                let rawAge = (pose.step - landPhase).truncatingRemainder(dividingBy: 1)
                let age = rawAge < 0 ? rawAge + 1 : rawAge
                guard age < 0.18 else { continue }
                let t = age / 0.18
                let puffCenter = IsoProjection.project(
                    foot.center.x + heading * 1.4,
                    foot.center.y,
                    0.08
                )
                let radius = 1.2 + t * 3.4
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: puffCenter.x - radius,
                        y: puffCenter.y - radius * 0.55,
                        width: radius * 2,
                        height: radius * 1.1
                    )),
                    with: .color(
                        nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.18)
                            .opacity(Double(1 - t) * 0.35 * Double(pose.liveliness))
                    )
                )
            }
        }

        /// Paints an actor solid as a lofted prism: the rounded lower ring
        /// at `lowerZ` skews into the rounded upper ring at `upperZ`, so a
        /// leaning limb reads as a diagonal slab with a visible knee joint
        /// instead of a vertical column. Solids without an upper ring
        /// extrude straight up. `peak` keeps the beveled crown that stops
        /// parts from ending in flat prisms.
        func sculpt(_ solid: CityActorSolid, peak: CGFloat = 0.22) -> [CityProjectedFacet] {
            func rounded(_ ring: [CGPoint]) -> [CGPoint] {
                var outline: [CGPoint] = []
                outline.reserveCapacity(ring.count * 2)
                for index in ring.indices {
                    let point = ring[index]
                    let previous = ring[(index + ring.count - 1) % ring.count]
                    let next = ring[(index + 1) % ring.count]
                    outline.append(CGPoint(x: point.x * 0.82 + previous.x * 0.18, y: point.y * 0.82 + previous.y * 0.18))
                    outline.append(CGPoint(x: point.x * 0.82 + next.x * 0.18, y: point.y * 0.82 + next.y * 0.18))
                }
                return outline
            }
            func ringCenter(_ ring: [CGPoint]) -> CGPoint {
                let xs = ring.map(\.x)
                let ys = ring.map(\.y)
                return CGPoint(
                    x: ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2,
                    y: ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2
                )
            }
            let base = rounded(solid.vertices)
            guard base.count >= 3 else { return [] }
            let crown: [CGPoint] = {
                guard
                    let upper = solid.upperVertices,
                    upper.count == solid.vertices.count
                else { return base }
                return rounded(upper)
            }()
            let height = max(0, solid.upperZ - solid.lowerZ)
            let z0 = solid.lowerZ
            let z1 = solid.lowerZ + height * (1 - peak)
            let baseCenter = ringCenter(base)
            let crownCenter = ringCenter(crown)
            // Shoulder ring: the crown pulled toward its own centroid, so
            // the sides slope inward under a beveled cap.
            let inset: CGFloat = peak > 0 ? 0.20 : 0
            let shoulder = crown.map { point in
                CGPoint(
                    x: point.x + (crownCenter.x - point.x) * inset,
                    y: point.y + (crownCenter.y - point.y) * inset
                )
            }
            var facets: [CityProjectedFacet] = base.indices.map { index in
                let next = (index + 1) % base.count
                let edgeX = (base[index].x + base[next].x) / 2
                let edgeY = (base[index].y + base[next].y) / 2
                let light: CityFacetLight = edgeX - baseCenter.x >= edgeY - baseCenter.y ? .right : .left
                return CityProjectedFacet(
                    worldPoints: [
                        CityWorldPoint3D(x: base[index].x, y: base[index].y, z: z0),
                        CityWorldPoint3D(x: base[next].x, y: base[next].y, z: z0),
                        CityWorldPoint3D(x: shoulder[next].x, y: shoulder[next].y, z: z1),
                        CityWorldPoint3D(x: shoulder[index].x, y: shoulder[index].y, z: z1),
                    ],
                    panel: index + 1,
                    light: light
                )
            }
            func facetDepth(_ facet: CityProjectedFacet) -> CGFloat {
                facet.worldPoints.reduce(CGFloat(0)) { $0 + $1.x + $1.y }
            }
            facets.sort { facetDepth($0) < facetDepth($1) }
            if peak > 0 {
                let apex = CityWorldPoint3D(
                    x: crownCenter.x, y: crownCenter.y, z: z1 + height * peak
                )
                for index in shoulder.indices {
                    let next = (index + 1) % shoulder.count
                    let edgeX = (shoulder[index].x + shoulder[next].x) / 2
                    let edgeY = (shoulder[index].y + shoulder[next].y) / 2
                    let light: CityFacetLight = edgeX - crownCenter.x >= edgeY - crownCenter.y ? .right : .left
                    facets.append(CityProjectedFacet(
                        worldPoints: [
                            CityWorldPoint3D(x: shoulder[index].x, y: shoulder[index].y, z: z1),
                            CityWorldPoint3D(x: shoulder[next].x, y: shoulder[next].y, z: z1),
                            apex,
                        ],
                        panel: 0,
                        light: light
                    ))
                }
            } else {
                facets.append(CityProjectedFacet(
                    worldPoints: shoulder.map { CityWorldPoint3D(x: $0.x, y: $0.y, z: z1) },
                    panel: 0,
                    light: .top
                ))
            }
            return facets
        }

        func paint(
            _ solid: CityActorSolid,
            _ faces: (top: RGB, left: RGB, right: RGB),
            rimWidth: CGFloat = 0.35,
            peak: CGFloat = 0.22,
            prepared: [CityProjectedFacet]? = nil
        ) {
            let facets = prepared ?? sculpt(solid, peak: peak)
            for facet in facets {
                let side = facet.light == .right ? faces.right : faces.left
                let color = facet.panel == 0 ? Self.mixed(faces.top, side, 0.18) : side
                context.fill(facet.path, with: .color(color.color))
                if facet.panel == 0, rimWidth > 0 {
                    context.stroke(facet.path, with: .color(faces.left.color.opacity(0.16)), lineWidth: rimWidth * 0.5)
                }
            }
        }

        /// Paints a tapered block in world space; `x`/`y` are absolute.
        func paintBlock(
            x: CGFloat,
            y: CGFloat,
            length: CGFloat,
            backWidth: CGFloat,
            frontWidth: CGFloat,
            lowerZ: CGFloat,
            upperZ: CGFloat,
            faces: (top: RGB, left: RGB, right: RGB),
            rimWidth: CGFloat = 0.14,
            peak: CGFloat = 0.22
        ) {
            let vertices = CityActorFootprints.taperedRectangle(
                center: CGPoint(x: x, y: y), heading: forward,
                length: length, backWidth: backWidth, frontWidth: frontWidth
            )
            paint(
                CityActorSolid(center: CGPoint(x: x, y: y), vertices: vertices, lowerZ: lowerZ, upperZ: max(lowerZ, upperZ)),
                faces, rimWidth: rimWidth, peak: peak
            )
        }

        let torsoFacets = sculpt(rig.torso)
        let chestFacets = sculpt(rig.chest)

        // Dorsal crest: blades rooted in the actual spine surface, largest
        // over the hip-to-ribcage transition and tapering toward the neck.
        // Root z derives from whichever back solid owns that station (bob
        // and head lift included), sunk by an embed depth so every blade
        // grows out of the body instead of hovering over the domed back.
        let crest: [(x: CGFloat, y: CGFloat, root: CGFloat, height: CGFloat, length: CGFloat, back: CGFloat, front: CGFloat)] = {
            let spec: [(x: CGFloat, y: CGFloat, height: CGFloat, length: CGFloat, back: CGFloat, front: CGFloat)] = [
                (-2.0, -0.15, 2.5, 1.15, 0.62, 0.30),
                (-0.9, -0.12, 3.0, 1.30, 0.66, 0.32),
                (0.6, -0.10, 2.1, 1.20, 0.60, 0.30),
                (1.9, -0.08, 1.8, 1.00, 0.52, 0.26),
            ]
            // Intersect the actual beveled roof, not a footprint's maximum
            // height: near a tapered edge those are different surfaces.
            let roof = (torsoFacets + chestFacets).filter { $0.panel == 0 }
            func spineTop(at point: CGPoint) -> CGFloat? {
                var top: CGFloat?
                for facet in roof {
                    let a = facet.worldPoints[0], b = facet.worldPoints[1], c = facet.worldPoints[2]
                    let denominator = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
                    guard abs(denominator) > 0.000001 else { continue }
                    let wa = ((b.y - c.y) * (point.x - c.x) + (c.x - b.x) * (point.y - c.y)) / denominator
                    let wb = ((c.y - a.y) * (point.x - c.x) + (a.x - c.x) * (point.y - c.y)) / denominator
                    let wc = 1 - wa - wb
                    guard min(wa, wb, wc) >= -0.000001 else { continue }
                    let z = wa * a.z + wb * b.z + wc * c.z
                    top = max(top ?? z, z)
                }
                return top
            }
            return spec.compactMap { blade in
                let station = CGPoint(x: pose.x + heading * blade.x, y: pose.y + blade.y)
                guard let top = spineTop(at: station) else { return nil }
                return (blade.x, blade.y, top - 0.55, blade.height, blade.length, blade.back, blade.front)
            }
        }()
        // Tail blades ride their segment, so the crest wags with the tail.
        let tailBlades: [(height: CGFloat, length: CGFloat, back: CGFloat, front: CGFloat)] = [
            (1.9, 1.15, 0.62, 0.30),
            (1.5, 1.00, 0.54, 0.26),
            (1.05, 0.86, 0.46, 0.22),
            (0.60, 0.72, 0.38, 0.18),
        ]

        enum Part {
            case tail(Int)
            case crest(Int)
            case foot(Int)
            case leg(Int)
            case joint(Int)
            case arm(Int)
            case torso
            case belly
            case scutes
            case chest
            case neck
            case head
            case muzzle
        }

        let scuteCenter = CGPoint(
            x: rig.belly.center.x,
            y: (rig.belly.vertices.map(\.y).max() ?? rig.belly.center.y) + 0.02
        )
        var parts: [(key: CGFloat, order: Int, part: Part)] = []
        func schedule(_ part: Part, at point: CGPoint) {
            parts.append((
                key: IsoProjection.sortKey(x: point.x, y: point.y),
                order: parts.count,
                part: part
            ))
        }
        for index in rig.tail.indices { schedule(.tail(index), at: rig.tail[index].center) }
        for index in crest.indices {
            schedule(.crest(index), at: CGPoint(
                x: pose.x + heading * crest[index].x,
                y: pose.y + crest[index].y
            ))
        }
        for index in rig.feet.indices { schedule(.foot(index), at: rig.feet[index].center) }
        for index in rig.legs.indices { schedule(.leg(index), at: rig.legs[index].center) }
        for index in rig.arms.indices { schedule(.arm(index), at: rig.arms[index].center) }
        schedule(.torso, at: rig.torso.center)
        for index in rig.joints.indices { schedule(.joint(index), at: rig.joints[index].center) }
        schedule(.belly, at: rig.belly.center)
        schedule(.chest, at: rig.chest.center)
        if detail != .silhouette { schedule(.scutes, at: scuteCenter) }
        schedule(.neck, at: rig.neck.center)
        schedule(.head, at: rig.head.center)
        schedule(.muzzle, at: rig.snout.center)
        parts.sort { $0.key == $1.key ? $0.order < $1.order : $0.key < $1.key }

        for entry in parts {
            switch entry.part {
            case let .tail(index):
                let segment = rig.tail[index]
                paint(segment, tailFaces, rimWidth: 0.25, peak: 0.10)
                guard index < tailBlades.count else { continue }
                let blade = tailBlades[index]
                paintBlock(
                    x: segment.center.x,
                    y: segment.center.y,
                    length: blade.length,
                    backWidth: blade.back,
                    frontWidth: blade.front,
                    lowerZ: segment.upperZ - 0.25,
                    upperZ: segment.upperZ + blade.height,
                    faces: plateFaces, peak: 0.85
                )
            case let .crest(index):
                let blade = crest[index]
                paintBlock(
                    x: pose.x + heading * blade.x,
                    y: pose.y + blade.y,
                    length: blade.length,
                    backWidth: blade.back,
                    frontWidth: blade.front,
                    lowerZ: blade.root,
                    upperZ: blade.root + blade.height,
                    faces: plateFaces,
                    rimWidth: 0.18, peak: 0.85
                )
            case let .foot(index):
                let foot = rig.feet[index]
                paint(foot, hideFaces, peak: 0)
                guard detail != .silhouette else { continue }
                // Three separated toes fan off the front of each planted
                // foot — the middle toe longest — each carrying a bone claw,
                // so the weight-bearing stance reads three-toed, not hooved.
                for toe in [(offset: CGFloat(-0.70), length: CGFloat(1.45)),
                            (offset: CGFloat(0), length: CGFloat(1.7)),
                            (offset: CGFloat(0.70), length: CGFloat(1.45))] {
                    paintBlock(
                        x: foot.center.x + heading * 1.30,
                        y: foot.center.y + toe.offset,
                        length: toe.length,
                        backWidth: 0.66,
                        frontWidth: 0.50,
                        lowerZ: foot.lowerZ,
                        upperZ: foot.lowerZ + 0.92,
                        faces: hideFaces,
                        rimWidth: 0.14, peak: 0.10
                    )
                    paintBlock(
                        x: foot.center.x + heading * (1.30 + toe.length * 0.5 + 0.28),
                        y: foot.center.y + toe.offset,
                        length: 0.62,
                        backWidth: 0.42,
                        frontWidth: 0.16,
                        lowerZ: foot.lowerZ + 0.04,
                        upperZ: foot.lowerZ + 0.50,
                        faces: boneFaces,
                        rimWidth: 0.08
                    )
                }
            case let .leg(index):
                paint(rig.legs[index], hideFaces)
            case let .joint(index):
                // Visible hinge band wrapping the shared joint, flat-topped
                // so it reads as a socket collar rather than another prism.
                paint(rig.joints[index], boneFaces, rimWidth: 0.16, peak: 0)
            case let .arm(index):
                paint(rig.arms[index], hideFaces, rimWidth: 0.28)
            case .torso:
                paint(rig.torso, bodyFaces, rimWidth: 0.45, prepared: torsoFacets)
            case .belly:
                paint(rig.belly, bellyFaces, rimWidth: 0.30)
            case .chest:
                paint(rig.chest, bodyFaces, rimWidth: 0.45, prepared: chestFacets)
            case .scutes:
                // Belly plating: shallow pale bands that hug the underside
                // with hairline gaps, so the belly reads segmented instead
                // of wearing three separate slats.
                for index in 0..<3 {
                    let lower = 8.9 + CGFloat(index) * 1.24
                    paintBlock(
                        x: scuteCenter.x - heading * CGFloat(index) * 0.18,
                        y: scuteCenter.y,
                        length: 3.1 - CGFloat(index) * 0.45,
                        backWidth: 0.22,
                        frontWidth: 0.16,
                        lowerZ: lower,
                        upperZ: lower + 1.08 + pose.bob * 0.5,
                        faces: scuteFaces,
                        rimWidth: 0.10, peak: 0
                    )
                }
            case .neck:
                paint(rig.neck, hideFaces, rimWidth: 0.30)
            case .head:
                paint(rig.head, headFaces, rimWidth: 0.45)
                paint(rig.brow, hideFaces, rimWidth: 0.30)
                // Eyeball and pupil are shallow solids proud of the skull's
                // camera-facing cheek, tucked under the brow overhang.
                let cheekY = (rig.head.vertices.map(\.y).max() ?? rig.head.center.y) - 0.12
                let eyeX = rig.head.center.x + heading * 0.85
                let eyeTop = rig.head.upperZ - 1.20
                paintBlock(
                    x: eyeX,
                    y: cheekY,
                    length: 1.35,
                    backWidth: 0.74,
                    frontWidth: 0.54,
                    lowerZ: eyeTop - 1.05,
                    upperZ: eyeTop,
                    faces: eyeFaces,
                    rimWidth: 0.10
                )
                paintBlock(
                    x: eyeX + heading * 0.24,
                    y: cheekY + 0.24,
                    length: 0.52,
                    backWidth: 0.44,
                    frontWidth: 0.34,
                    lowerZ: eyeTop - 0.80,
                    upperZ: eyeTop - 0.22,
                    faces: pupilFaces,
                    rimWidth: 0
                )
            case .muzzle:
                // The maw is a dark solid between jaw and muzzle: dropping the
                // jaw opens a real mouth instead of widening a painted line.
                paintBlock(
                    x: rig.jaw.center.x,
                    y: rig.jaw.center.y,
                    length: 2.3,
                    backWidth: 1.80,
                    frontWidth: 1.25,
                    lowerZ: rig.jaw.upperZ - 0.20,
                    upperZ: rig.snout.lowerZ + 0.12,
                    faces: mawFaces,
                    rimWidth: 0
                )
                paint(rig.jaw, jawFaces, rimWidth: 0.25)
                paint(rig.snout, headFaces, rimWidth: 0.30)
                guard detail != .silhouette else { continue }
                let lipY = (rig.jaw.vertices.map(\.y).max() ?? rig.jaw.center.y) - 0.06
                for (index, offset) in [CGFloat(-0.62), 0.02, 0.60].enumerated() {
                    let scale = 1 - CGFloat(index) * 0.14
                    paintBlock(
                        x: rig.snout.center.x + heading * offset,
                        y: lipY,
                        length: 0.36 * scale,
                        backWidth: 0.30,
                        frontWidth: 0.18,
                        lowerZ: rig.snout.lowerZ - 0.66 * scale,
                        upperZ: rig.snout.lowerZ + 0.06,
                        faces: boneFaces,
                        rimWidth: 0.08
                    )
                }
                for offset in [CGFloat(-0.35), 0.42] {
                    paintBlock(
                        x: rig.jaw.center.x + heading * offset,
                        y: lipY,
                        length: 0.30,
                        backWidth: 0.26,
                        frontWidth: 0.16,
                        lowerZ: rig.jaw.upperZ - 0.06,
                        upperZ: rig.jaw.upperZ + 0.42,
                        faces: boneFaces,
                        rimWidth: 0.08
                    )
                }
                // Nostril pit near the blunt end of the muzzle.
                let snoutFaceY = (rig.snout.vertices.map(\.y).max() ?? rig.snout.center.y) - 0.05
                paintBlock(
                    x: rig.snout.center.x + heading * 0.92,
                    y: snoutFaceY,
                    length: 0.36,
                    backWidth: 0.30,
                    frontWidth: 0.24,
                    lowerZ: rig.snout.upperZ - 0.80,
                    upperZ: rig.snout.upperZ - 0.40,
                    faces: mawFaces,
                    rimWidth: 0
                )
            }
        }

        // Roar dressing: the tall crest blades glow from the spine up, and a
        // pastel breath cloud puffs out of the muzzle.
        guard !clay, pose.roar > 0.03 else { return }
        for blade in crest where blade.height >= 2.0 {
            let glowCenter = IsoProjection.project(
                pose.x + heading * blade.x,
                pose.y + blade.y,
                blade.root + blade.height
            )
            let glowRadius = 1.8 + pose.roar * 3.2
            context.fill(
                Path(ellipseIn: CGRect(
                    x: glowCenter.x - glowRadius,
                    y: glowCenter.y - glowRadius,
                    width: glowRadius * 2,
                    height: glowRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1, green: 0.72, blue: 0.35).opacity(Double(pose.roar) * (0.38 + 0.2 * sample.night)),
                        .clear,
                    ]),
                    center: glowCenter,
                    startRadius: 0,
                    endRadius: glowRadius
                )
            )
        }
        if detail != .silhouette {
            let breathColor = nightified(
                Self.mixed(CalmCityStyle.coral, CalmCityStyle.paper, 0.45),
                sample: sample,
                attenuation: 0.12
            )
            for index in 0..<3 {
                let drift = 1.2 + CGFloat(index) * 1.3 + pose.roar * 1.4
                let puffCenter = IsoProjection.project(
                    pose.x + heading * (8.0 + drift),
                    rig.snout.center.y,
                    16.9 + pose.bob + pose.headRear
                )
                let radius = (1.6 + CGFloat(index) * 1.1) * (0.6 + 0.7 * pose.roar)
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: puffCenter.x - radius,
                        y: puffCenter.y - radius * 0.8,
                        width: radius * 2,
                        height: radius * 1.6
                    )),
                    with: .color(breathColor.opacity(Double(pose.roar) * (0.42 - Double(index) * 0.11)))
                )
            }
        }
    }

    private func drawUFOBeam(
        context: inout GraphicsContext,
        event: CityWhimsy.UFOEvent,
        sample: CityPalette.Sample,
        detail: CityCreatureDetail
    ) {
        let policy = CityCreatureRenderPolicy.ufo(detail: detail, night: sample.night)
        let center = CGPoint(x: event.x, y: event.y)
        let ground = IsoProjection.project(event.x, event.y, 0.02)
        let ink = nightified(CalmCityStyle.ink, sample: sample)
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0

        if pixelArtActive {
            let shadowRect = CGRect(
                x: (ground.x - 15).rounded(),
                y: (ground.y - 4).rounded(),
                width: 30,
                height: 8
            )
            context.fill(Path(shadowRect), with: .color(ink.opacity(CityCreatureGeometry.UFO.shadowOpacity)))
        } else {
            context.fill(
                Path(ellipseIn: CGRect(
                    x: ground.x - 16,
                    y: ground.y - 4.5,
                    width: 32,
                    height: 9
                )),
                with: .color(ink.opacity(CityCreatureGeometry.UFO.shadowOpacity))
            )
        }

        func drawBeamFrustum(
            topSize: CGFloat,
            groundSize: CGFloat,
            color: Color,
            opacity: Double
        ) {
            let top = CityActorFootprints.orientedRectangle(
                center: center,
                heading: CGVector(dx: 1, dy: 0),
                length: topSize,
                width: topSize
            )
            let bottom = CityActorFootprints.orientedRectangle(
                center: center,
                heading: CGVector(dx: 1, dy: 0),
                length: groundSize,
                width: groundSize
            )
            fill(
                context: &context,
                bottom.map { point in
                    IsoProjection.project(point.x, point.y, 0.04)
                },
                color: color.opacity(opacity * 0.72)
            )
            for edge in [1, 2] {
                let next = (edge + 1) % 4
                fill(
                    context: &context,
                    [
                        IsoProjection.project(top[edge].x, top[edge].y, event.altitude - 1.45),
                        IsoProjection.project(top[next].x, top[next].y, event.altitude - 1.45),
                        IsoProjection.project(bottom[next].x, bottom[next].y, 0.04),
                        IsoProjection.project(bottom[edge].x, bottom[edge].y, 0.04),
                    ],
                    color: color.opacity(opacity)
                )
            }
        }

        if policy.drawBeam {
            let maxGroundSize = (detail == .silhouette ? 10.5 : 6.2) * (0.75 + 0.5 * event.beam)
            let beamColor = nightified(
                detail == .silhouette ? CalmCityStyle.coral : CalmCityStyle.marigold,
                sample: sample,
                attenuation: 0.05
            )
            let baseOpacity = detail == .silhouette
                ? 0.24
                : event.beam * (0.16 + 0.11 * sample.night)

            if pixelArtActive {
                // Crisp 3-step pixel bands descending from UFO emitter to ground pool
                let zTop = max(1.0, event.altitude - 1.45)
                let zBot: CGFloat = 0.04
                let steps: [(z0: CGFloat, z1: CGFloat, w0: CGFloat, w1: CGFloat, alphaScale: Double)] = [
                    (zTop, zTop * 0.66 + zBot * 0.34, 2.0, 2.0 + (maxGroundSize - 2.0) * 0.32, 1.05),
                    (zTop * 0.66 + zBot * 0.34, zTop * 0.32 + zBot * 0.68, 2.0 + (maxGroundSize - 2.0) * 0.38, 2.0 + (maxGroundSize - 2.0) * 0.68, 0.75),
                    (zTop * 0.32 + zBot * 0.68, zBot, 2.0 + (maxGroundSize - 2.0) * 0.72, maxGroundSize, 0.48),
                ]
                for step in steps {
                    let topRect = CityActorFootprints.orientedRectangle(center: center, heading: CGVector(dx: 1, dy: 0), length: step.w0, width: step.w0)
                    let botRect = CityActorFootprints.orientedRectangle(center: center, heading: CGVector(dx: 1, dy: 0), length: step.w1, width: step.w1)
                    let bandColor = beamColor.opacity(baseOpacity * step.alphaScale)
                    for edge in [1, 2] {
                        let next = (edge + 1) % 4
                        fill(
                            context: &context,
                            [
                                IsoProjection.project(topRect[edge].x, topRect[edge].y, step.z0),
                                IsoProjection.project(topRect[next].x, topRect[next].y, step.z0),
                                IsoProjection.project(botRect[next].x, botRect[next].y, step.z1),
                                IsoProjection.project(botRect[edge].x, botRect[edge].y, step.z1),
                            ],
                            color: bandColor
                        )
                    }
                }
                let poolOuter = CityActorFootprints.orientedRectangle(center: center, heading: CGVector(dx: 1, dy: 0), length: maxGroundSize, width: maxGroundSize)
                fill(context: &context, poolOuter.map { IsoProjection.project($0.x, $0.y, 0.04) }, color: beamColor.opacity(baseOpacity * 0.65))
                if policy.drawBeamCore {
                    let coreColor = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.08)
                    let corePool = CityActorFootprints.orientedRectangle(center: center, heading: CGVector(dx: 1, dy: 0), length: 2.6, width: 2.6)
                    fill(context: &context, corePool.map { IsoProjection.project($0.x, $0.y, 0.05) }, color: coreColor.opacity(min(event.beam * (0.14 + 0.08 * sample.night), 0.20)))
                }
                return
            }

            drawBeamFrustum(
                topSize: 2.2,
                groundSize: maxGroundSize,
                color: beamColor,
                opacity: baseOpacity
            )
            if policy.drawBeamCore {
                drawBeamFrustum(
                    topSize: 0.9,
                    groundSize: 2.8,
                    color: nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.08),
                    opacity: min(event.beam * (0.12 + 0.08 * sample.night), 0.18)
                )
            }
        }
    }

    /// Saucer built as a stack of octagonal rings that shrink away from a
    /// widest equator: the belly slopes down to a small underside plate, the
    /// upper hull slopes in to a collar, and a faceted glass canopy steps up
    /// from it. Ring scales and heights stay inside the culled dome height.
    func drawUFOHull(
        context: inout GraphicsContext,
        event: CityWhimsy.UFOEvent,
        date: Date,
        sample: CityPalette.Sample,
        detail: CityCreatureDetail,
        clay: Bool = false
    ) {
        if !clay, let ufoKey = spriteAtlas.firstAvailableKey(["landmark.ufo"]),
           spriteAtlas.drawAnySprite(
               key: ufoKey,
               context: &context,
               at: IsoProjection.project(event.x, event.y, event.altitude),
               headingRadians: reduceMotion ? 0 : date.timeIntervalSinceReferenceDate * 0.8,
               time: date.timeIntervalSinceReferenceDate,
               reduceMotion: reduceMotion,
               sample: sample,
               litFraction: max(0.3, Double(event.beam))
           ) {
            return
        }
        let policy = CityCreatureRenderPolicy.ufo(detail: detail, night: sample.night)
        let center = CGPoint(x: event.x, y: event.y)
        let diameter = CityCreatureGeometry.UFO.diameter * 0.86
        let rig = CityActorFootprints.ufo(center: center, diameter: diameter)
        let ink = nightified(CalmCityStyle.ink, sample: sample)
        let hullBase = Self.mixed(CalmCityStyle.lavender, CalmCityStyle.paper, 0.12)
        let clayPalette: (top: RGB, left: RGB, right: RGB) = (
            top: RGB(r: 232, g: 228, b: 222),
            left: RGB(r: 148, g: 142, b: 136),
            right: RGB(r: 192, g: 186, b: 178)
        )
        let hullFaces = clay ? clayPalette : CityPalette.faceColors(
            base: hullBase,
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.62 : 0.74
        )
        let deckFaces = clay ? clayPalette : CityPalette.faceColors(
            base: Self.mixed(hullBase, CalmCityStyle.paper, 0.16),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.60 : 0.72
        )
        let undersideFaces = clay ? clayPalette : CityPalette.faceColors(
            base: Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ink, 0.48),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.72 : 0.82
        )
        let keelFaces = clay ? clayPalette : CityPalette.faceColors(
            base: Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ink, 0.66),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.76 : 0.86
        )
        let collarFaces = clay ? clayPalette : CityPalette.faceColors(
            base: Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ink, 0.58),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.74 : 0.84
        )
        let cockpitFaces = clay ? (top: RGB(r: 220, g: 216, b: 210), left: RGB(r: 162, g: 156, b: 150), right: RGB(r: 198, g: 192, b: 184)) : CityPalette.faceColors(
            base: CalmCityStyle.water,
            sample: sample,
            nightAttenuation: 0.72
        )

        /// Octagonal ring concentric with the hull, scaled about the center.
        func ring(_ scale: CGFloat) -> [CGPoint] {
            rig.lowerHull.map { point in
                CGPoint(
                    x: center.x + (point.x - center.x) * scale,
                    y: center.y + (point.y - center.y) * scale
                )
            }
        }
        func band(
            _ vertices: [CGPoint],
            _ lowerZ: CGFloat,
            _ upperZ: CGFloat,
            _ faces: (top: RGB, left: RGB, right: RGB),
            rimWidth: CGFloat = 0.35,
            opacity: Double = 1,
            top: [CGPoint]? = nil
        ) {
            let upper = top ?? vertices
            let facets = vertices.indices.map { index in
                let next = (index + 1) % vertices.count
                let edgeX = (vertices[index].x + vertices[next].x) / 2 - center.x
                let edgeY = (vertices[index].y + vertices[next].y) / 2 - center.y
                return CityProjectedFacet(
                    worldPoints: [
                        CityWorldPoint3D(x: vertices[index].x, y: vertices[index].y, z: event.altitude + lowerZ),
                        CityWorldPoint3D(x: vertices[next].x, y: vertices[next].y, z: event.altitude + lowerZ),
                        CityWorldPoint3D(x: upper[next].x, y: upper[next].y, z: event.altitude + upperZ),
                        CityWorldPoint3D(x: upper[index].x, y: upper[index].y, z: event.altitude + upperZ),
                    ],
                    panel: index, light: edgeX >= edgeY ? .right : .left
                )
            }.sorted { $0.depth < $1.depth }
            for facet in facets {
                let color = facet.light == .right ? faces.right : faces.left
                context.fill(facet.path, with: .color(color.color.opacity(opacity)))
            }
            let lid = upper.map { IsoProjection.project($0.x, $0.y, event.altitude + upperZ) }
            fill(context: &context, lid, color: faces.top.color.opacity(opacity))
            if rimWidth > 0 {
                stroke(context: &context, lid + [lid[0]], color: ink.opacity(0.24), width: rimWidth)
            }
        }

        // Belly: three rings sloping down and in from the equator.
        band(ring(0.42), -1.55, -1.18, keelFaces, rimWidth: 0.20, top: ring(0.70))
        band(ring(0.70), -1.18, -0.74, keelFaces, rimWidth: 0.26, top: ring(0.90))
        band(ring(0.90), -0.74, -0.30, undersideFaces, rimWidth: 0.34, top: rig.lowerHull)
        // Equator: the widest ring, the ledge the whole profile hangs off.
        band(rig.lowerHull, -0.30, 0.25, undersideFaces, rimWidth: 0.45)
        // Upper hull: two rings sloping in toward the canopy collar.
        band(rig.lowerHull, 0.25, 0.72, hullFaces, rimWidth: 0.42, top: ring(0.88))
        band(ring(0.88), 0.72, 1.10, deckFaces, rimWidth: 0.40, top: rig.upperHull)
        band(ring(0.46), 1.10, 1.32, collarFaces, rimWidth: 0.28)
        // True sloping glass surfaces, not nested vertical-sided blocks.
        // The collar must stay behind the dome: painting its opaque lid last
        // would flatten the entire canopy back into a cyan plate.
        let glassFaces = clay ? (
            top: RGB(r: 224, g: 220, b: 214),
            left: RGB(r: 160, g: 154, b: 148),
            right: RGB(r: 196, g: 190, b: 182)
        ) : (
            top: Self.mixed(cockpitFaces.top, CalmCityStyle.paper, 0.48 * sample.dayAmount),
            left: Self.mixed(cockpitFaces.left, CalmCityStyle.ink, 0.28),
            right: Self.mixed(cockpitFaces.right, CalmCityStyle.paper, 0.14 * sample.dayAmount)
        )
        let canopyOpacity: Double = clay ? 0.96 : (detail == .silhouette ? 0.90 : 0.82)
        band(rig.cockpit, 1.32, 1.74, glassFaces, rimWidth: 0.25, opacity: canopyOpacity, top: ring(0.25))
        band(ring(0.25), 1.74, 2.03, glassFaces, rimWidth: 0.20, opacity: canopyOpacity, top: ring(0.16))
        band(ring(0.16), 2.03, 2.22, glassFaces, rimWidth: 0.15, opacity: canopyOpacity, top: ring(0.08))
        band(ring(0.08), 2.22, 2.36, glassFaces, rimWidth: 0.10, opacity: canopyOpacity, top: ring(0.015))

        if detail != .silhouette {
            // Crew read at distance: when the actual pilot figures are too
            // small to draw, two ink pits on the canopy's sunny face stand in.
            let canopyFrontY = center.y + diameter / 2 * 0.30
            for side in policy.drawAlien ? [] : [-1.0, 1.0] {
                let eyeX = center.x + CGFloat(side) * 0.24
                fill(
                    context: &context,
                    [
                        IsoProjection.project(eyeX - 0.08, canopyFrontY + 0.02, event.altitude + 1.62),
                        IsoProjection.project(eyeX + 0.08, canopyFrontY + 0.02, event.altitude + 1.62),
                        IsoProjection.project(eyeX + 0.08, canopyFrontY + 0.02, event.altitude + 1.84),
                        IsoProjection.project(eyeX - 0.08, canopyFrontY + 0.02, event.altitude + 1.84),
                    ],
                    color: ink
                )
            }
            // One crisp glass shine along the canopy's lit shoulder.
            stroke(
                context: &context,
                [
                    IsoProjection.project(center.x - 0.46, canopyFrontY, event.altitude + 2.06),
                    IsoProjection.project(center.x + 0.46, canopyFrontY, event.altitude + 2.06),
                ],
                color: nightified(CalmCityStyle.paper, sample: sample).opacity(0.55),
                width: 0.45
            )
        }

        guard !clay, detail != .silhouette else { return }

        let lightTokens = [
            CalmCityStyle.marigold,
            CalmCityStyle.coral,
            CalmCityStyle.spruce,
        ]
        if policy.drawLights {
            // Lamps recessed just under the equator ledge, where the belly
            // slope shades them.
            let lightIndices = [0, 1, 2, 4, 5, 6]
            for (index, vertexIndex) in lightIndices.enumerated() {
                let hullPoint = rig.lowerHull[vertexIndex]
                let inset = CGPoint(
                    x: center.x + (hullPoint.x - center.x) * 0.80,
                    y: center.y + (hullPoint.y - center.y) * 0.80
                )
                drawExtrudedFootprint(
                    context: &context,
                    vertices: CityActorFootprints.orientedRectangle(
                        center: inset,
                        heading: CGVector(dx: 1, dy: 0),
                        length: 0.58,
                        width: 0.58
                    ),
                    lowerZ: event.altitude - 0.62,
                    upperZ: event.altitude - 0.18,
                    top: nightified(lightTokens[index % lightTokens.count], sample: sample),
                    right: nightified(lightTokens[index % lightTokens.count], sample: sample, attenuation: 0.18),
                    left: nightified(lightTokens[index % lightTokens.count], sample: sample, attenuation: 0.28),
                    rimWidth: 0.18
                )
            }
        }

        if policy.drawAlien {
            let animSeconds = reduceMotion ? 0.0 : date.timeIntervalSinceReferenceDate
            // Cockpit crew: two small mint pilots standing on the canopy
            // floor inside the glass; the left one waves when its arm cycle
            // swings high. Sized so their antenna tips stay under the culled
            // canopy ceiling.
            let bobA = CGFloat(sin(animSeconds * 2.1)) * 0.05
            let bobB = CGFloat(sin(animSeconds * 2.1 + 2.4)) * 0.05
            let wave = max(0, CGFloat(sin(animSeconds * 3.2)))
            drawAlienFigure(
                context: &context,
                sample: sample,
                ink: ink,
                wx: center.x - 0.46,
                wy: center.y + 0.26,
                z0: event.altitude + 1.36 + bobA,
                size: 0.86,
                wave: wave,
                rider: false,
                seconds: animSeconds
            )
            drawAlienFigure(
                context: &context,
                sample: sample,
                ink: ink,
                wx: center.x + 0.54,
                wy: center.y - 0.04,
                z0: event.altitude + 1.34 + bobB,
                size: 0.78,
                wave: 0,
                rider: false,
                seconds: animSeconds
            )
            // Beam rider: a third alien floats down the beam and back while
            // the beam is strong enough to surf.
            if event.beam > 0.42 {
                let rideRaw = (animSeconds / 7.5).truncatingRemainder(dividingBy: 1)
                let rideWrapped = rideRaw < 0 ? rideRaw + 1 : rideRaw
                let ride = CGFloat(1 - abs(2 * rideWrapped - 1))
                let riderZ = (event.altitude - 3.1) * (1 - ride) + 1.3 * ride
                drawAlienFigure(
                    context: &context,
                    sample: sample,
                    ink: ink,
                    wx: center.x + CGFloat(sin(animSeconds * 1.3)) * 0.35,
                    wy: center.y + CGFloat(cos(animSeconds * 1.1)) * 0.25,
                    z0: riderZ,
                    size: 1.5,
                    wave: 0,
                    rider: true,
                    seconds: animSeconds
                )
            }
        }

        let rawPhase = reduceMotion
            ? 0.35
            : date.timeIntervalSinceReferenceDate / 3
        let remainder = rawPhase.truncatingRemainder(dividingBy: 1)
        let phase = remainder < 0 ? remainder + 1 : remainder
        for index in 0..<policy.particleCount {
            let fraction = CGFloat(
                (phase + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
            )
            let moteCenter = CGPoint(
                x: center.x + CGFloat(index - 1) * 0.80,
                y: center.y + (fraction - 0.5) * 2.2
            )
            drawExtrudedFootprint(
                context: &context,
                vertices: CityActorFootprints.orientedRectangle(
                    center: moteCenter,
                    heading: CGVector(dx: 1, dy: 0),
                    length: 0.24,
                    width: 0.24
                ),
                lowerZ: event.altitude - 5.0 - fraction * 4.0,
                upperZ: event.altitude - 4.65 - fraction * 4.0,
                top: nightified(CalmCityStyle.paper, sample: sample).opacity(0.72),
                right: nightified(CalmCityStyle.marigold, sample: sample).opacity(0.62),
                left: nightified(CalmCityStyle.coral, sample: sample).opacity(0.54)
            )
        }
    }

    /// A lil mint alien in the voxel grammar: body, big head, ink eyes on
    /// the sunny face, and a marigold antenna bulb that glows after dark.
    /// `wave` raises one arm (0..1); `rider` adds outstretched flapping arms
    /// and kicking legs for the beam-surfing pose.
    private func drawAlienFigure(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        ink: Color,
        wx: CGFloat,
        wy: CGFloat,
        z0: CGFloat,
        size s: CGFloat,
        wave: CGFloat,
        rider: Bool,
        seconds: Double
    ) {
        let mint = Self.mixed(CalmCityStyle.leaf, CalmCityStyle.paper, 0.42)
        let faces = CityPalette.faceColors(
            base: mint,
            sample: sample,
            nightAttenuation: 0.3
        )
        let forward = CGVector(dx: 1, dy: 0)
        func box(
            _ cx: CGFloat,
            _ cy: CGFloat,
            _ length: CGFloat,
            _ width: CGFloat,
            _ lowerZ: CGFloat,
            _ upperZ: CGFloat,
            rimWidth: CGFloat = 0.14
        ) {
            drawExtrudedFootprint(
                context: &context,
                vertices: CityActorFootprints.orientedRectangle(
                    center: CGPoint(x: cx, y: cy),
                    heading: forward,
                    length: length,
                    width: width
                ),
                lowerZ: lowerZ,
                upperZ: upperZ,
                top: faces.top.color,
                right: faces.right.color,
                left: faces.left.color,
                rimWidth: rimWidth
            )
        }

        box(wx, wy, 0.34 * s, 0.30 * s, z0, z0 + 0.42 * s) // body
        box(wx, wy, 0.42 * s, 0.38 * s, z0 + 0.40 * s, z0 + 0.82 * s) // head

        // Eyes on the +y (viewer-facing) head face.
        let face = wy + 0.19 * s + 0.01
        for side in [-1.0, 1.0] {
            let eyeX = wx + CGFloat(side) * 0.10 * s
            fill(
                context: &context,
                [
                    IsoProjection.project(eyeX - 0.045 * s, face, z0 + 0.56 * s),
                    IsoProjection.project(eyeX + 0.045 * s, face, z0 + 0.56 * s),
                    IsoProjection.project(eyeX + 0.045 * s, face, z0 + 0.68 * s),
                    IsoProjection.project(eyeX - 0.045 * s, face, z0 + 0.68 * s),
                ],
                color: ink
            )
        }

        // Antenna: dark stem, marigold bulb, soft glow at night.
        box(wx, wy, 0.05 * s, 0.05 * s, z0 + 0.82 * s, z0 + 0.97 * s, rimWidth: 0.05)
        drawExtrudedFootprint(
            context: &context,
            vertices: CityActorFootprints.orientedRectangle(
                center: CGPoint(x: wx, y: wy),
                heading: forward,
                length: 0.12 * s,
                width: 0.12 * s
            ),
            lowerZ: z0 + 0.97 * s,
            upperZ: z0 + 1.09 * s,
            top: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.08),
            right: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.20),
            left: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.30),
            rimWidth: 0.05
        )
        if sample.night > 0.25 {
            let tip = IsoProjection.project(wx, wy, z0 + 1.12 * s)
            let glowRadius = 1.3 * s
            context.fill(
                Path(ellipseIn: CGRect(
                    x: tip.x - glowRadius,
                    y: tip.y - glowRadius,
                    width: glowRadius * 2,
                    height: glowRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1, green: 0.72, blue: 0.35).opacity(0.5 * sample.night),
                        .clear,
                    ]),
                    center: tip,
                    startRadius: 0,
                    endRadius: glowRadius
                )
            )
        }

        if wave > 0 {
            let lift = wave * 0.28 * s
            box(
                wx + 0.26 * s,
                wy + 0.06 * s,
                0.20 * s,
                0.09 * s,
                z0 + 0.44 * s + lift,
                z0 + 0.58 * s + lift,
                rimWidth: 0.08
            )
        }
        if rider {
            let flap = CGFloat(sin(seconds * 4.2)) * 0.06 * s
            box(wx - 0.30 * s, wy + 0.02 * s, 0.24 * s, 0.09 * s, z0 + 0.38 * s + flap, z0 + 0.50 * s + flap, rimWidth: 0.08)
            box(wx + 0.30 * s, wy + 0.02 * s, 0.24 * s, 0.09 * s, z0 + 0.38 * s - flap, z0 + 0.50 * s - flap, rimWidth: 0.08)
            let kick = CGFloat(sin(seconds * 3.4)) * 0.05 * s
            box(wx - 0.09 * s, wy - 0.01 * s + kick, 0.10 * s, 0.10 * s, z0 - 0.14 * s, z0 + 0.02 * s, rimWidth: 0.06)
            box(wx + 0.09 * s, wy - 0.01 * s - kick, 0.10 * s, 0.10 * s, z0 - 0.14 * s, z0 + 0.02 * s, rimWidth: 0.06)
        }
    }

    static func balloonGeometry(
        model: CityWhimsy.Balloon,
        bounds: CGRect
    ) -> CityIsometricBalloonGeometry {
        let flightProgress = (model.x + 10) / 180
        return CityIsometricBalloonGeometry(
            x: bounds.minX + (0.12 + 0.76 * flightProgress) * bounds.width,
            y: bounds.minY + (0.78 - 0.56 * flightProgress) * bounds.height,
            z: model.z + model.bob + 2.2,
            radius: 5.0
        )
    }

    private func drawBalloonGroundShadow(
        context: inout GraphicsContext,
        geometry: CityIsometricBalloonGeometry,
        sample: CityPalette.Sample,
        visibleRect: CGRect
    ) {
        let shadowRX = 2.2 * IsoProjection.s
        let shadowRY = 1.1 * IsoProjection.s
        let shadowCenter = IsoProjection.project(geometry.x, geometry.y, 0)
        let shadowRect = CGRect(
            x: shadowCenter.x - shadowRX,
            y: shadowCenter.y - shadowRY,
            width: shadowRX * 2,
            height: shadowRY * 2
        )
        if visibleRect.insetBy(dx: -12, dy: -12).intersects(shadowRect) {
            context.fill(
                Path(ellipseIn: shadowRect),
                with: .color(CalmCityStyle.ink.color.opacity(0.10 * (0.4 + 0.6 * sample.dayAmount)))
            )
        }
    }


    /// Warm hot-air balloon on its endless crossing. The envelope is five
    /// vertical gore panels shaded by sun azimuth — gores facing the sun
    /// (which crosses upper-right to lower-left through the day) lift toward
    /// lit paper while opposite gores sink toward ink — under a vertical
    /// gradient that keeps the silhouette round. At night every gore deepens
    /// toward ink, a warm burner glow blooms under the envelope mouth, and a
    /// soft pool of light gathers inside the basket rim. A soft ink shadow
    /// rides the terrain beneath, and the basket sways like a pendulum on
    /// four rim tension lines. Flight path, culling, and band behavior are
    /// unchanged.
    func drawHotAirBalloon(
        context: inout GraphicsContext,
        visibleRect: CGRect,
        date: Date,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        celebration: Double,
        clayGeometry: CityIsometricBalloonGeometry? = nil
    ) {
        let clay = clayGeometry != nil
        let ink = nightified(CalmCityStyle.ink, sample: sample).opacity(0.90)
        let bounds = staticPaths.groundWorldBounds
        let balloon = CityWhimsy.balloon(date: date, reduceMotion: reduceMotion, celebration: celebration)
        let geometry = clayGeometry ?? Self.balloonGeometry(model: balloon, bounds: bounds)

        guard clay || visibleRect.insetBy(dx: -64, dy: -64).intersects(geometry.projectedBounds) else { return }

        if !clay, let balloonKey = spriteAtlas.firstAvailableKey(["landmark.balloon"]) {
            let basketBottomZ = geometry.z - geometry.radius * 1.45
            if spriteAtlas.drawAnySprite(
                key: balloonKey,
                context: &context,
                at: IsoProjection.project(geometry.x, geometry.y, basketBottomZ),
                time: date.timeIntervalSinceReferenceDate,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: max(0.25, celebration)
            ) {
                return
            }
        }

        let basket = Self.mixed(CalmCityStyle.road, CalmCityStyle.coral, 0.1)
        let directionalBasketFaces = CityPalette.faceColors(
            base: basket,
            sample: sample,
            lighting: lighting,
            nightAttenuation: 0.70
        )
        let basketFaces = clay ? (
            top: RGB(r: 232, g: 228, b: 222),
            left: RGB(r: 148, g: 142, b: 136),
            right: RGB(r: 192, g: 186, b: 178)
        ) : (
            top: Self.mixed(basket, directionalBasketFaces.top, 0.62),
            left: Self.mixed(basket, directionalBasketFaces.left, 0.62),
            right: Self.mixed(basket, directionalBasketFaces.right, 0.62)
        )
        let closeDetail = band == .city || band == .street

        // Envelope silhouette rows run crown -> mouth. Each row is a real
        // horizontal circle on the envelope and its ends are that circle's
        // exact screen extremes, so seams and tapes can follow the inflated
        // profile instead of three straight anchor chords.
        let rows = geometry.envelopeRows
        guard let crownRow = rows.first, let mouthRow = rows.last else { return }
        /// Recovers the world circle behind a silhouette row: the ends sit at
        /// theta = 135 deg and theta = -45 deg on that circle.
        func circle(
            _ row: CityWorldSegment3D
        ) -> (cx: CGFloat, cy: CGFloat, radius: CGFloat, z: CGFloat) {
            (
                cx: (row.start.x + row.end.x) / 2,
                cy: (row.start.y + row.end.y) / 2,
                radius: max(0, (row.end.x - row.start.x) / 1.414_213_6),
                z: row.start.z
            )
        }
        /// Screen point at `theta` radians on a row circle. The camera-facing
        /// half spans -pi/4 (right extreme) to 3pi/4 (left extreme).
        func rowPoint(_ row: CityWorldSegment3D, _ theta: CGFloat) -> CGPoint {
            let ring = circle(row)
            return IsoProjection.project(
                ring.cx + ring.radius * cos(theta),
                ring.cy + ring.radius * sin(theta),
                ring.z
            )
        }
        let crownRing = circle(crownRow)
        let mouthRing = circle(mouthRow)
        let crown = IsoProjection.project(crownRing.cx, crownRing.cy, crownRing.z)
        let mouth = IsoProjection.project(mouthRing.cx, mouthRing.cy, mouthRing.z)
        let neckL = mouthRow.start.projected
        let neckR = mouthRow.end.projected

        // Sun-azimuth panel response: a gore's horizontal position against
        // the sun's side of the sky picks lit paper or ink shade; at night
        // all gores deepen uniformly toward ink.
        let panelBase = Self.mixed(CalmCityStyle.coral, CalmCityStyle.paper, 0.38)
        let sunH = 1 - sample.sunProgress
        let daylight = sample.dayAmount
        let panelCount = 8
        func panelColor(_ litFactor: Double) -> RGB {
            var dayPanel = Self.mixed(panelBase, CalmCityStyle.ink, 0.30 * (1 - litFactor))
            dayPanel = Self.mixed(dayPanel, CalmCityStyle.paper, 0.25 * litFactor)
            let nightPanel = Self.mixed(panelBase, CalmCityStyle.ink, 0.45 + 0.25 * sample.night)
            return Self.mixed(nightPanel, dayPanel, daylight)
        }
        func panelLit(_ panel: Int) -> Double {
            let across = (Double(panel) + 0.5) / Double(panelCount)
            return max(0, min(1, 1 - abs(across - sunH) * 1.8))
        }

        // Rear veil sits behind the complete envelope.
        if !clay && closeDetail {
            let cloud = geometry.cloudBackBounds
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX,
                    y: cloud.minY + cloud.height * 0.36,
                    width: cloud.width * 0.56,
                    height: cloud.height * 0.44
                )),
                with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.35).opacity(0.14))
            )
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX + cloud.width * 0.27,
                    y: cloud.minY + cloud.height * 0.13,
                    width: cloud.width * 0.58,
                    height: cloud.height * 0.59
                )),
                with: .color(nightified(CalmCityStyle.lavender, sample: sample, attenuation: 0.28).opacity(0.10))
            )
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX + cloud.width * 0.61,
                    y: cloud.minY + cloud.height * 0.34,
                    width: cloud.width * 0.39,
                    height: cloud.height * 0.43
                )),
                with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.38).opacity(0.11))
            )
        }

        // Envelope skin: the geometry's camera-facing quads, already sorted
        // far -> near. Panel index picks the gore's sun response; the facet's
        // own light picks how far that gore turns away from the camera.
        for facet in geometry.facets {
            let shade: Double
            switch facet.light {
            case .top:
                shade = 0
            case .right:
                shade = 0.10
            case .left:
                shade = 0.20
            }
            let fillRGB: RGB
            if clay {
                switch facet.light {
                case .top: fillRGB = RGB(r: 232, g: 228, b: 222)
                case .right: fillRGB = RGB(r: 192, g: 186, b: 178)
                case .left: fillRGB = RGB(r: 148, g: 142, b: 136)
                }
            } else {
                fillRGB = Self.mixed(panelColor(panelLit(facet.panel)), CalmCityStyle.ink, shade)
            }
            context.fill(
                facet.path,
                with: .color(fillRGB.color)
            )
        }

        // Vertical wash from the lit crown to the shaded mouth ties the
        // faceted gores into one inflated volume. The wash covers the union
        // of the painted facets, not a chord polygon, so it still fits when
        // upper back meridians project above the crown apex.
        if !clay {
            let mouthShade = panelColor(0)
            var envelopeOutline = Path()
            for facet in geometry.facets {
                envelopeOutline.addPath(facet.path)
            }
            context.fill(
                envelopeOutline,
                with: .linearGradient(
                    Gradient(colors: [
                        panelColor(1).color.opacity(0.20),
                        RGB(r: mouthShade.r * 0.9, g: mouthShade.g * 0.9, b: mouthShade.b * 0.9).color.opacity(0.26)
                    ]),
                    startPoint: crown,
                    endPoint: mouth
                )
            )
        }

        // Stitched fabric definition: ink seams run crown to mouth along the
        // panel meridians, and two load tapes ride the near half of their
        // row circles, so both curve with the envelope.
        if closeDetail {
            let stitch = nightified(CalmCityStyle.ink, sample: sample)
            for panel in 1..<panelCount {
                let theta = -CGFloat.pi / 4 + .pi * CGFloat(panel) / CGFloat(panelCount)
                stroke(
                    context: &context,
                    rows.map { rowPoint($0, theta) },
                    color: stitch.opacity(0.20),
                    width: 0.5
                )
            }
            for rowIndex in [rows.count / 3, (rows.count * 2) / 3] where rowIndex < rows.count {
                let row = rows[rowIndex]
                let arc = (0...8).map { step -> CGPoint in
                    rowPoint(row, -CGFloat.pi / 4 + .pi * CGFloat(step) / 8)
                }
                stroke(
                    context: &context,
                    arc,
                    color: stitch.opacity(0.16),
                    width: 0.6
                )
            }
        }

        if !clay && closeDetail {
            let cloud = geometry.cloudFrontBounds
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX,
                    y: cloud.minY + cloud.height * 0.34,
                    width: cloud.width * 0.62,
                    height: cloud.height * 0.47
                )),
                with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.30).opacity(0.17))
            )
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX + cloud.width * 0.36,
                    y: cloud.minY + cloud.height * 0.10,
                    width: cloud.width * 0.64,
                    height: cloud.height * 0.64
                )),
                with: .color(nightified(CalmCityStyle.lavender, sample: sample, attenuation: 0.25).opacity(0.14))
            )
        }

        guard let basketTopFacet = geometry.basket.first(where: { $0.light == .top }) else { return }
        let topCorners = basketTopFacet.worldPoints

        // Pendulum sway: the basket and everything it carries slides
        // laterally along world x on a slow sine, frozen under reduceMotion.
        let swayPhase: CGFloat = reduceMotion ? 0 : CGFloat(sin(date.timeIntervalSinceReferenceDate * 0.7))
        let sway = CGSize(
            width: 0.3 * swayPhase * IsoProjection.s,
            height: 0.3 * swayPhase * IsoProjection.fy
        )
        func swayed(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x + sway.width, y: point.y + sway.height)
        }

        // Four tension lines fan from the narrow neck row down to every
        // basket top corner.
        let rigging: [(anchor: CGPoint, corner: CGPoint)] = [
            (neckL, topCorners[3].projected),
            (neckL, topCorners[0].projected),
            (neckR, topCorners[1].projected),
            (neckR, topCorners[2].projected)
        ]
        for line in rigging {
            stroke(
                context: &context,
                [line.anchor, swayed(line.corner)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.55),
                width: 0.45
            )
        }

        // Cross-brace across the basket mouth stiffens the suspension
        // read: the rim reads framed, not just outlined.
        for brace in [(0, 2), (1, 3)] {
            stroke(
                context: &context,
                [
                    swayed(topCorners[brace.0].projected),
                    swayed(topCorners[brace.1].projected)
                ],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.35),
                width: 0.4
            )
        }

        // Burner glow: a warm radial light under the envelope mouth that
        // blooms as night falls.
        if !clay, sample.night > 0.02 {
            let glowRadius = 1.2 * IsoProjection.s
            context.fill(
                Path(ellipseIn: CGRect(
                    x: mouth.x - glowRadius,
                    y: mouth.y - glowRadius,
                    width: glowRadius * 2,
                    height: glowRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1, green: 0.62, blue: 0.25).opacity(0.35 * sample.night),
                        .clear
                    ]),
                    center: mouth,
                    startRadius: 0,
                    endRadius: glowRadius
                )
            )
        }

        let burner = swayed(geometry.burnerCenter.projected)
        let basketTop = swayed(geometry.basketTopCenter.projected)
        let localLight = lighting.localLightIntensity
        let haloOpacity = 0.04 + 0.20 * localLight
        fill(
            context: &context,
            [
                CGPoint(x: burner.x, y: burner.y - 3.0),
                CGPoint(x: burner.x + 2.15, y: burner.y),
                CGPoint(x: burner.x, y: burner.y + 2.35),
                CGPoint(x: burner.x - 2.15, y: burner.y)
            ],
            color: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.20).opacity(haloOpacity)
        )
        let housing = CGRect(x: burner.x - 1.45, y: burner.y - 0.25, width: 2.9, height: 1.55)
        context.fill(
            Path(roundedRect: housing, cornerRadius: 0.35),
            with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.88))
        )
        fill(
            context: &context,
            [
                CGPoint(x: burner.x, y: burner.y - 2.05),
                CGPoint(x: burner.x + 0.92, y: burner.y - 0.28),
                CGPoint(x: burner.x, y: burner.y + 0.78),
                CGPoint(x: burner.x - 0.92, y: burner.y - 0.28)
            ],
            color: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.15).opacity(0.32 + 0.68 * localLight)
        )
        if closeDetail {
            let phase = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            let travel = geometry.radius * 0.42
            for index in 0..<2 {
                let offset = Double(index) * 1.7
                let rise = CGFloat((sin(phase * 1.15 + offset) + 1) * 0.5) * travel
                let start = CGPoint(
                    x: burner.x + CGFloat(sin(phase * 0.7 + offset)) * 0.55,
                    y: burner.y - 2.35 - rise
                )
                let middle = CGPoint(x: start.x + 0.52, y: start.y - 1.05)
                let end = CGPoint(x: middle.x - 0.30, y: middle.y - 0.86)
                let wispColor = index == 0
                    ? nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.30)
                    : nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.35)
                stroke(
                    context: &context,
                    [start, middle, end],
                    color: wispColor.opacity(0.14 + 0.30 * localLight),
                    width: 0.38
                )
            }
        }

        context.fill(
            basketTopFacet.path.offsetBy(dx: sway.width, dy: sway.height),
            with: .color(basketFaces.top.color)
        )
        context.fill(
            basketTopFacet.path.offsetBy(dx: sway.width, dy: sway.height),
            with: .color(nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.25).opacity(0.05 + 0.19 * localLight))
        )

        // A small pool of burner light gathers inside the basket rim.
        if !clay, sample.night > 0.02 {
            let poolRadius: CGFloat = 4.0
            context.fill(
                Path(ellipseIn: CGRect(
                    x: basketTop.x - poolRadius,
                    y: basketTop.y - poolRadius,
                    width: poolRadius * 2,
                    height: poolRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1, green: 0.62, blue: 0.25).opacity(0.25 * sample.night),
                        .clear
                    ]),
                    center: basketTop,
                    startRadius: 0,
                    endRadius: poolRadius
                )
            )
        }
        if closeDetail {
            for (index, offset) in [-1.00, 0.94].enumerated() {
                let x = basketTop.x + offset
                let body = CGRect(x: x - 0.48, y: basketTop.y - 1.55, width: 0.96, height: 2.55)
                context.fill(
                    Path(roundedRect: body, cornerRadius: 0.35),
                    with: .color(ink.opacity(0.82))
                )
                let head = CGRect(x: x - 0.58, y: basketTop.y - 2.55 - CGFloat(index) * 0.14, width: 1.16, height: 1.16)
                context.fill(
                    Path(ellipseIn: head),
                    with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.50).opacity(0.86))
                )
            }
        }
        for facet in geometry.basket where facet.light != .top {
            let color: RGB
            switch facet.light {
            case .top:
                color = basketFaces.top
            case .left:
                color = basketFaces.left
            case .right:
                color = basketFaces.right
            }
            context.fill(
                facet.path.offsetBy(dx: sway.width, dy: sway.height),
                with: .color(color.color)
            )
            // Woven wicker: pale horizontal weave lines across each
            // visible side, interpolated between the bottom edge and the
            // top rim of the facet quad.
            if closeDetail {
                let points = facet.projectedPoints
                guard points.count >= 4 else { continue }
                let weave = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.50).opacity(0.45)
                for fraction in [0.38, 0.72] {
                    let bottomA = points[0]
                    let bottomB = points[1]
                    let topA = points[3]
                    let topB = points[2]
                    stroke(
                        context: &context,
                        [
                            CGPoint(
                                x: bottomA.x + (topA.x - bottomA.x) * CGFloat(fraction),
                                y: bottomA.y + (topA.y - bottomA.y) * CGFloat(fraction)
                            ),
                            CGPoint(
                                x: bottomB.x + (topB.x - bottomB.x) * CGFloat(fraction),
                                y: bottomB.y + (topB.y - bottomB.y) * CGFloat(fraction)
                            ),
                        ],
                        color: weave,
                        width: 0.45
                    )
                }
            }
        }

        // Darker rim band crowning the wood basket's visible top edges.
        let rimDrop = geometry.radius * 0.05
        let rimColor = nightified(
            Self.mixed(CalmCityStyle.road, CalmCityStyle.ink, 0.45),
            sample: sample,
            attenuation: 0.7
        )
        func rimBand(_ a: CityWorldPoint3D, _ b: CityWorldPoint3D) {
            fill(
                context: &context,
                [
                    swayed(a.projected),
                    swayed(b.projected),
                    swayed(IsoProjection.project(b.x, b.y, b.z - rimDrop)),
                    swayed(IsoProjection.project(a.x, a.y, a.z - rimDrop))
                ],
                color: rimColor
            )
        }
        rimBand(topCorners[3], topCorners[2])
        rimBand(topCorners[1], topCorners[2])

        if closeDetail {
            stroke(
                context: &context,
                [
                    swayed(geometry.basketFrontBand.start.projected),
                    swayed(geometry.basketFrontBand.end.projected)
                ],
                color: nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.40).opacity(0.50),
                width: 0.76
            )
        }

        // Festival pennant: when every GPU is taken the balloon tows a
        // string of small flags that sag and flutter on a deterministic wind.
        if !clay, balloon.celebration > 0.01 {
            let phase = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            let anchor = swayed(geometry.basketTopCenter.projected)
            let tints = [
                CalmCityStyle.coral, CalmCityStyle.marigold, CalmCityStyle.spruce,
                CalmCityStyle.lavender, CalmCityStyle.water, CalmCityStyle.paper,
            ]
            let flags = 5
            func pennantPoint(_ index: Int) -> CGPoint {
                let t = CGFloat(index) / CGFloat(flags)
                let flutter = CGFloat(sin(phase * 2.1 + Double(index) * 0.9)) * 1.2 * t
                return CGPoint(
                    x: anchor.x - t * 30,
                    y: anchor.y + 2.0 + t * 8.5 + flutter
                )
            }
            stroke(
                context: &context,
                (0...flags).map(pennantPoint),
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.55 * balloon.celebration),
                width: 1.1
            )
            for index in 0..<flags {
                let t = (CGFloat(index) + 0.5) / CGFloat(flags)
                let flutter = CGFloat(sin(phase * 2.1 + Double(index) * 0.9 + 0.45)) * 1.2 * t
                let cx = anchor.x - t * 30
                let cy = anchor.y + 2.0 + t * 8.5 + flutter
                fill(
                    context: &context,
                    [
                        CGPoint(x: cx - 2.2, y: cy),
                        CGPoint(x: cx + 2.2, y: cy),
                        CGPoint(x: cx, y: cy + 4.2),
                    ],
                    color: nightified(tints[index % tints.count], sample: sample).opacity(0.92 * balloon.celebration)
                )
            }
        }
    }

    private func drawSearchlight(
        context: inout GraphicsContext,
        plot: CityPlot,
        building: BuildingSpec,
        angle: Angle,
        visibleRect: CGRect,
        cameraScale: CGFloat,
        sample: CityPalette.Sample,
        hideProjectorBox: Bool = false
    ) {
        let roof = (
            x: plot.x + building.ox + building.bw / 2,
            y: plot.y + building.oy + building.bd / 2,
            z: building.h + 0.3
        )
        let apex = IsoProjection.project(roof.x, roof.y, roof.z)
        guard CityRenderPolicies.shouldDrawSearchlight(apex: apex, in: visibleRect) else { return }

        let geometry = CityRenderPolicies.searchlightGeometry(apex: apex, angle: angle, cameraScale: cameraScale)
        let teal = Color(red: 0.31, green: 0.89, blue: 0.76)
        // The hero light of the night: a layered wedge — soft outer edge, hot
        // core, and a near-white spine — bright enough to read at 1x while the
        // capped geometry keeps its bounded screen footprint. Daylight relaxes it.
        let nightBoost = 0.35 + 0.65 * sample.night
        // Beams fade to clear at the tip: a beam that ends mid-air should
        // dissolve, not stop, and neighboring rooftops it crosses stay
        // readable instead of taking a hard teal band.
        var wedge = Path()
        wedge.move(to: apex)
        wedge.addLine(to: geometry.left)
        wedge.addLine(to: geometry.right)
        wedge.closeSubpath()
        context.fill(
            wedge,
            with: .linearGradient(
                Gradient(colors: [teal.opacity(0.16 * nightBoost), teal.opacity(0)]),
                startPoint: apex,
                endPoint: geometry.tip
            )
        )
        let coreLeft = CGPoint(x: geometry.tip.x + (geometry.left.x - geometry.tip.x) * 0.45, y: geometry.tip.y + (geometry.left.y - geometry.tip.y) * 0.45)
        let coreRight = CGPoint(x: geometry.tip.x + (geometry.right.x - geometry.tip.x) * 0.45, y: geometry.tip.y + (geometry.right.y - geometry.tip.y) * 0.45)
        var core = Path()
        core.move(to: apex)
        core.addLine(to: coreLeft)
        core.addLine(to: coreRight)
        core.closeSubpath()
        context.fill(
            core,
            with: .linearGradient(
                Gradient(colors: [Color(red: 0.62, green: 0.97, blue: 0.88).opacity(0.22 * nightBoost), Color(red: 0.62, green: 0.97, blue: 0.88).opacity(0)]),
                startPoint: apex,
                endPoint: geometry.tip
            )
        )
        // Spine as a fading ribbon: strokes cannot gradient, so a narrow
        // triangle standing in for the line lets the hot core dissolve too.
        let spineAngle = atan2(geometry.tip.y - apex.y, geometry.tip.x - apex.x)
        let spineHalf = (0.55 / max(cameraScale, 0.01))
        let perp = CGPoint(x: -sin(spineAngle) * spineHalf, y: cos(spineAngle) * spineHalf)
        var spine = Path()
        spine.move(to: apex)
        spine.addLine(to: CGPoint(x: geometry.tip.x + perp.x, y: geometry.tip.y + perp.y))
        spine.addLine(to: CGPoint(x: geometry.tip.x - perp.x, y: geometry.tip.y - perp.y))
        spine.closeSubpath()
        context.fill(
            spine,
            with: .linearGradient(
                Gradient(colors: [Color(red: 0.91, green: 0.97, blue: 0.96).opacity(0.5 * nightBoost), Color(red: 0.91, green: 0.97, blue: 0.96).opacity(0)]),
                startPoint: apex,
                endPoint: geometry.tip
            )
        )

        if !hideProjectorBox {
            let ink = Color(red: 0.02, green: 0.03, blue: 0.09).opacity(0.9)
            let fixtureScale = 1 / max(cameraScale, 0.01)
            drawOutlinedVoxelBox(
                context: &context,
                at: apex,
                w: 1.12 * fixtureScale,
                d: 0.94 * fixtureScale,
                h: 0.20 * fixtureScale,
                z0: -0.65 * fixtureScale,
                top: Color(red: 0.22, green: 0.68, blue: 0.67),
                se: Color(red: 0.10, green: 0.30, blue: 0.34),
                sw: Color(red: 0.07, green: 0.22, blue: 0.28),
                ink: ink,
                outlineWidth: fixtureScale
            )
            drawOutlinedVoxelBox(
                context: &context,
                at: apex,
                w: 0.62 * fixtureScale,
                d: 0.54 * fixtureScale,
                h: 0.45 * fixtureScale,
                z0: -0.45 * fixtureScale,
                top: Color(red: 0.91, green: 0.97, blue: 0.96),
                se: teal.opacity(0.86),
                sw: Color(red: 0.20, green: 0.61, blue: 0.63),
                ink: ink,
                outlineWidth: fixtureScale
            )
        }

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

    func renderBounds(for plot: CityPlot) -> CGRect {
        let maximumHeight = max(10, plot.buildings.map { $0.h * constructionGrowScaleMaximum }.max() ?? 0)
        return projectedBounds(for: [
            IsoProjection.project(plot.x, plot.y),
            IsoProjection.project(plot.x + plot.w, plot.y),
            IsoProjection.project(plot.x, plot.y + plot.d),
            IsoProjection.project(plot.x + plot.w, plot.y + plot.d),
            IsoProjection.project(plot.x, plot.y, maximumHeight),
            IsoProjection.project(plot.x + plot.w, plot.y, maximumHeight),
            IsoProjection.project(plot.x, plot.y + plot.d, maximumHeight),
            IsoProjection.project(plot.x + plot.w, plot.y + plot.d, maximumHeight),
        ])
    }

    private func projectedBounds(for points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }



    private func drawStaticPlot(
        context: inout GraphicsContext,
        overlayContext: inout GraphicsContext,
        plot: CityPlot,
        date: Date,
        sample: CityPalette.Sample,
        scale: CGFloat,
        camera: CityCamera,
        band: ZoomBand,
        lod: CityDetailLevel
    ) {
        if band != .province {
            for building in plot.buildings {
                fill(context: &context, Self.shadowQuad(x: plot.x + building.ox, y: plot.y + building.oy, bw: building.bw, bd: building.bd, h: building.h), color: .black.opacity(0.20))
            }
        }
        let closed = plot.mode == .closed
        box(context: &context, x: plot.x, y: plot.y, w: plot.w, d: plot.d, h: 0.7, top: surfaceColor(day: RGB(r: 118, g: 126, b: 136), night: RGB(r: 34, g: 40, b: 48), sample: sample, attenuation: 0.75), se: surfaceColor(day: RGB(r: 104, g: 112, b: 122), night: RGB(r: 26, g: 30, b: 36), sample: sample, attenuation: 0.75), sw: surfaceColor(day: RGB(r: 96, g: 104, b: 114), night: RGB(r: 21, g: 25, b: 30), sample: sample, attenuation: 0.75))
        if plot.mode == .vacant { dashedPlot(context: &context, plot: plot) }
        if plot.mode == .lit, plot.node.jobs.contains(where: { $0.state == "RUNNING" }) {
            let corners = [
                IsoProjection.project(plot.x, plot.y, 0.7),
                IsoProjection.project(plot.x + plot.w, plot.y, 0.7),
                IsoProjection.project(plot.x + plot.w, plot.y + plot.d, 0.7),
                IsoProjection.project(plot.x, plot.y + plot.d, 0.7),
            ]
            stroke(context: &context, corners + [corners[0]], color: Color(red: 0.31, green: 0.89, blue: 0.76).opacity(0.30), width: 0.8)
        }
        for (index, building) in plot.buildings.enumerated() {
            drawStaticBuilding(context: &context, building: building, plot: plot, index: index, date: date, sample: sample, windowFill: CityWindows.runningJobPressure(for: plot.node), cameraScale: scale, band: band, lod: lod)
        }
        drawShops(context: &context, plot: plot, date: date, sample: sample, band: band, lod: lod)
        if plot.mode != .closed {
            for tree in plot.trees { drawTree(context: &context, tree: tree, sample: sample) }
        }
        if closed { drawClosedMarkers(context: &context, plot: plot) }
    }

    private func fillSoftRadialEllipse(
        context: inout GraphicsContext,
        center: CGPoint,
        radiusX: CGFloat,
        radiusY: CGFloat,
        color: Color
    ) {
        guard radiusX > 0, radiusY > 0 else { return }
        var ellipseContext = context
        ellipseContext.concatenate(
            CGAffineTransform(translationX: center.x, y: center.y)
                .scaledBy(x: 1, y: radiusY / radiusX)
                .translatedBy(x: -center.x, y: -center.y)
        )
        ellipseContext.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - radiusX,
                    y: center.y - radiusX,
                    width: radiusX * 2,
                    height: radiusX * 2
                )
            ),
            with: .radialGradient(
                Gradient(colors: [color, .clear]),
                center: center,
                startRadius: 0,
                endRadius: radiusX
            )
        )
    }

    /// Footprint radius of a tree trunk in the depth scene: narrow, so a
    /// tree beside a wall never reads as interpenetrating it, while the
    /// screen bounds below stay canopy-sized for overlap detection.
    nonisolated static let treeTrunkDepthRadius: CGFloat = 0.35

    nonisolated static func treeDepthBox(x: CGFloat, y: CGFloat, size: CGFloat, baseZ: CGFloat) -> (box: CityWorldBox, screen: CGRect) {
        let canopy = 0.65 + size * 0.6
        let height = 1.2 + canopy * 1.6
        let box = CityWorldBox.around(x: x, y: y, radius: treeTrunkDepthRadius, z0: baseZ, z1: baseZ + height)
        let screen = CityWorldBox.around(x: x, y: y, radius: canopy * 1.1, z0: baseZ, z1: baseZ + height + canopy)
            .projectedBounds
        return (box, screen)
    }

    /// Depth entries for every stationary vertical object. Plot podiums are
    /// 0.7wu slabs; their buildings and trees stand on top (z >= 0.7), so
    /// the slab always paints first and anything north of it paints behind.
    nonisolated static func worldDepthEntries(
        plots: [CityPlot],
        forest: [Tree],
        lamps: [CGPoint],
        campgrounds: [CitySceneStaticPaths.Campground] = [],
        props: [CityPlacementPlan.Prop] = [],
        parkedCars: [CityPlacementPlan.ParkedCar] = [],
        titan: CityIsometricTitanGeometry? = nil,
        titanSolids: [CityTitanSolid] = [],
        pavilions: (CityPlot) -> [BuildingSpec] = { $0.buildings },
        plotTrees: (CityPlot) -> [Tree] = { $0.trees },
        civicFloatZ: (CityPlot) -> CGFloat? = { _ in nil }
    ) -> [WorldDepthEntry] {
        var entries: [WorldDepthEntry] = []
        entries.reserveCapacity(plots.count * 6 + forest.count + lamps.count + campgrounds.count + props.count + parkedCars.count + titanSolids.count)
        for plot in plots {
            if plot.isCivic {
                let floatZ = civicFloatZ(plot)
                let z0: CGFloat = floatZ.map { $0 - 3.5 } ?? 0
                let z1: CGFloat = (floatZ ?? 0) + 14
                let box = CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: z0, z1: z1)
                entries.append(WorldDepthEntry(
                    box: box,
                    screenBounds: box.projectedBounds.insetBy(dx: -18, dy: -14),
                    priority: plot.x + plot.y,
                    item: .civicPlot(plot)
                ))
                continue
            }
            entries.append(WorldDepthEntry(
                box: CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: 0, z1: 0.7),
                screenBounds: nil,
                priority: plot.x + plot.y,
                item: .plotSlab(plot)
            ))
            for building in pavilions(plot) {
                let height = min(building.h, maxBuildingWorldHeight)
                let box = CityWorldBox(
                    x: plot.x + building.ox,
                    y: plot.y + building.oy,
                    w: building.bw,
                    d: building.bd,
                    z0: 0.7,
                    z1: 0.7 + height + 1.4
                )
                entries.append(WorldDepthEntry(
                    box: box,
                    // Pixel-art roofs and gables overhang the extruded box.
                    screenBounds: box.projectedBounds.insetBy(dx: -4, dy: -8),
                    priority: box.centroidKey,
                    item: .building(plot, building)
                ))
            }
            for tree in plotTrees(plot) {
                let geometry = treeDepthBox(x: tree.x, y: tree.y, size: tree.size, baseZ: 0.7)
                entries.append(WorldDepthEntry(
                    box: geometry.box,
                    screenBounds: geometry.screen,
                    priority: geometry.box.centroidKey,
                    item: .plotTree(plot, tree, lollipop: false, z: 0)
                ))
            }
        }
        for tree in forest {
            let geometry = treeDepthBox(x: tree.x, y: tree.y, size: tree.size, baseZ: 0)
            entries.append(WorldDepthEntry(
                box: geometry.box,
                screenBounds: geometry.screen,
                priority: geometry.box.centroidKey,
                item: .forestTree(tree)
            ))
        }
        for campground in campgrounds {
            entries.append(WorldDepthEntry(
                box: .around(x: campground.center.x, y: campground.center.y, radius: 2.0, z0: 0, z1: 1.8),
                screenBounds: nil,
                priority: campground.center.x + campground.center.y,
                item: .campground(campground)
            ))
        }
        for lamp in lamps {
            let box = CityWorldBox.around(x: lamp.x, y: lamp.y, radius: 0.15, z0: 0, z1: 3.2)
            entries.append(WorldDepthEntry(
                box: box,
                screenBounds: box.projectedBounds.insetBy(dx: -4, dy: -4),
                priority: box.centroidKey,
                item: .lamp(lamp)
            ))
        }
        for prop in props {
            let box = CityWorldBox.around(x: prop.x, y: prop.y, radius: 0.35, z0: 0, z1: 1.0)
            entries.append(WorldDepthEntry(box: box, screenBounds: nil, priority: box.centroidKey, item: .prop(prop)))
        }
        for car in parkedCars {
            let footprint = CityPlacementResolver.curbCarFootprint(x: car.x, y: car.y)
            let box = CityWorldBox(x: footprint.minX, y: footprint.minY, w: footprint.width, d: footprint.height, z0: 0, z1: 0.9)
            entries.append(WorldDepthEntry(
                box: box,
                screenBounds: box.projectedBounds.insetBy(dx: -3, dy: -3),
                priority: box.centroidKey,
                item: .parkedCar(car)
            ))
        }
        if let titan {
            for solid in titanSolids {
                entries.append(WorldDepthEntry(
                    box: titanDepthBox(solid),
                    screenBounds: solid.facets.flatMap(\.projectedPoints).reduce(CGRect.null) {
                        $0.union(CGRect(origin: $1, size: .zero))
                    },
                    priority: solid.sortKey,
                    item: .titan(titan, solid)
                ))
            }
        }
        return entries
    }

    /// A thin slab just past the sky island's +x face, so waterfalls,
    /// runes and fans hanging off the island's front always paint after it.
    nonisolated static func islandFrontBox(plot: CityPlot, floatZ: CGFloat) -> CityWorldBox {
        CityWorldBox(x: plot.x + plot.w, y: plot.y, w: 0.4, d: plot.d, z0: floatZ - 3.5, z1: floatZ + 1)
    }

    nonisolated static func titanDepthBox(_ solid: CityTitanSolid) -> CityWorldBox {
        let bounds = solid.worldBounds
        return CityWorldBox(
            x: bounds.minX,
            y: bounds.minY,
            w: bounds.width,
            d: bounds.height,
            z0: solid.baseZ,
            z1: solid.baseZ + solid.height + solid.domePeak
        )
    }

    /// Paint order of the stationary world alone (tests and diagnostics).
    nonisolated static func worldDepthPaintOrder(_ entries: [WorldDepthEntry]) -> [WorldDepthItem] {
        var scene = CityDepthScene<WorldDepthItem>(reservingCapacity: entries.count)
        for entry in entries {
            scene.add(box: entry.box, screenBounds: entry.screenBounds, priority: entry.priority, payload: entry.item)
        }
        return scene.paintOrder().map { scene.items[$0].payload }
    }

    /// Culls the stationary world to the viewport and adds it to the
    /// frame's depth scene alongside the live items.
    private func enqueueStaticWorld(
        queue: inout CityLiveQueue,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        chasm: CGRect?,
        wind: TreeWind,
        golemPose: CityIsometricTitanGeometry
    ) {
        let forestCullRect = plan.visibleRect.insetBy(dx: -24, dy: -24)
        let forest = (staticPaths.forest + Self.riverIslandTrees).filter { tree in
            if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).contains(CGPoint(x: tree.x, y: tree.y)) {
                return false
            }
            return forestCullRect.contains(IsoProjection.project(tree.x, tree.y, 0))
        }
        var lamps: [CGPoint] = []
        if band != .province {
            let cullRect = plan.visibleRect.insetBy(dx: -4, dy: -4)
            lamps = scape.lamps.compactMap { lamp in
                if isCivicRoadPoint(lamp, chasm: chasm) { return nil }
                let point = CGPoint(x: lamp.0, y: lamp.1)
                return cullRect.contains(IsoProjection.project(point.x, point.y, 0)) ? point : nil
            }
        }
        var props: [CityPlacementPlan.Prop] = []
        if band == .street {
            let cullRect = plan.visibleRect.insetBy(dx: -6, dy: -6)
            props = staticPaths.placement.props.filter { prop in
                if isCivicRoadPoint((prop.x, prop.y), chasm: chasm) { return false }
                return cullRect.contains(IsoProjection.project(prop.x, prop.y, 0))
            }
        }
        let civicPlotIDs: Set<String> = chasm != nil
            ? Set(scape.plots.filter(\.isCivic).map(\.id))
            : []
        let visiblePlotIDs = Set(plan.visiblePlots.map(\.id))
        let parkedCars = band == .street
            ? staticPaths.placement.parkedCars.filter { car in
                if civicPlotIDs.contains(car.plotID) || isCivicRoadPoint((car.x, car.y), chasm: chasm) {
                    return false
                }
                return visiblePlotIDs.contains(car.plotID)
            }
            : []
        let titanVisible = !hasTitanSprite && plan.visibleRect.intersects(golemPose.renderBounds)
        let titanSolids = titanVisible
            ? (golemPose.groundedSolids + golemPose.dynamicSolids).filter { $0 != golemPose.neck && $0 != golemPose.head }
            : []
        let entries = Self.worldDepthEntries(
            plots: plan.visiblePlots,
            forest: forest,
            lamps: lamps,
            campgrounds: staticPaths.campgrounds.filter {
                if let chasm, chasm.insetBy(dx: -6, dy: -6).contains($0.center) { return false }
                return plan.visibleRect.insetBy(dx: -16, dy: -10).contains(
                    IsoProjection.project($0.center.x, $0.center.y, 0)
                )
            },
            props: props,
            parkedCars: parkedCars,
            titan: titanVisible ? golemPose : nil,
            titanSolids: titanSolids,
            pavilions: { visiblePavilions(for: $0) },
            plotTrees: { plot in
                let stage = densityStage(for: plot)
                return plot.trees.filter { CityDensity.isRevealed($0.revealStage, at: stage) }
            },
            civicFloatZ: { plot in
                civicIslandSpriteKey(for: plot) != nil ? civicIslandFloatZ(for: plot) : nil
            }
        )
        for entry in entries {
            let item = entry.item
            queue.add(box: entry.box, screenBounds: entry.screenBounds, priority: entry.priority) { [self] ctx in
                drawWorldDepthItem(item, context: &ctx, sample: sample, lighting: lighting, band: band, wind: wind)
            }
        }
    }

    /// The two trees on the braided river island, which stand on the water
    /// layer's sand ring.
    nonisolated static let riverIslandTrees: [Tree] = {
        let islandMid = (CityScape.riverIslandRange.lowerBound + CityScape.riverIslandRange.upperBound) / 2
        return [(CGFloat(-1.4), CGFloat(0.8)), (CGFloat(1.6), CGFloat(0.6))].map { offset, size in
            let world = CityScape.riverPoint(islandMid + offset * 0.012, lateral: CityScape.riverIslandLateral + offset)
            return Tree(x: world.x, y: world.y, size: size)
        }
    }()

    private func drawWorldDepthItem(
        _ item: WorldDepthItem,
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        wind: TreeWind?
    ) {
        switch item {
        case let .forestTree(tree):
            // Forest ground shadows are part of the retained ground layer.
            drawTree(context: &context, tree: tree, sample: sample, nightAttenuation: 1, band: band, wind: wind, includeShadow: false)
        case let .campground(campground):
            drawCampground(context: &context, campground: campground, sample: sample, lighting: lighting, band: band)
        case let .plotSlab(plot):
            drawPlotSlab(context: &context, plot: plot, sample: sample, lighting: lighting, band: band)
        case let .building(plot, building):
            drawPlotBuilding(context: &context, plot: plot, building: building, sample: sample, lighting: lighting, wind: wind)
        case let .plotTree(_, tree, lollipop, _):
            // The podium item paints this tree's shadow onto the slab top.
            drawTree(context: &context, tree: tree, sample: sample, lollipop: lollipop, band: band, wind: wind, includeShadow: false)
        case let .civicPlot(plot):
            drawBasePlot(context: &context, plot: plot, sample: sample, lighting: lighting, band: band, wind: wind)
        case let .lamp(point):
            drawStreetLampFixture(
                context: &context,
                point: point,
                sample: sample,
                lighting: lighting,
                multiplier: band == .street ? 1 : 0.7
            )
        case let .prop(prop):
            drawStreetProp(context: &context, prop: prop, sample: sample)
        case let .parkedCar(car):
            let token = Self.carBodyTokens[(car.hash / 10) % Self.carBodyTokens.count]
            drawCar(
                context: &context,
                at: (car.x, car.y),
                alongX: true,
                colorToken: token,
                sample: sample,
                kind: Self.carKind(forHash: car.hash),
                bodyToken: token,
                desaturate: 0.25
            )
        case let .titan(geometry, solid):
            if solid.baseZ > 0.001 {
                drawTitanContactPatch(context: &context, solid: solid, opacity: 0.05)
            }
            drawTitanSolid(context: &context, sample: sample, geometry: geometry, solid: solid)
        }
    }

    private func drawCampground(
        context: inout GraphicsContext,
        campground: CitySceneStaticPaths.Campground,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand
    ) {
        let center = campground.center
        let projectedCenter = IsoProjection.project(center.x, center.y, 0)
        let clearing = Path(ellipseIn: CGRect(
            x: projectedCenter.x - 6.5,
            y: projectedCenter.y - 3.1,
            width: 13,
            height: 6.2
        ))
        context.fill(
            clearing,
            with: .color(
                nightified(
                    Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.14),
                    sample: sample
                ).opacity(0.82)
            )
        )
        if let campgroundKey = spriteAtlas.firstAvailableKey(["prop.campground"]),
           spriteAtlas.drawStaticSprite(
               key: campgroundKey,
               context: &context,
               at: projectedCenter,
               sample: sample,
               litFraction: sample.night > 0.3 ? 1.0 : 0.45
           ) {
            return
        }

        let cosine = cos(campground.heading)
        let sine = sin(campground.heading)
        func worldPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(
                x: center.x + x * cosine - y * sine,
                y: center.y + x * sine + y * cosine
            )
        }

        let tentOffsets = [
            CGPoint(x: -2.2, y: -0.8),
            CGPoint(x: 2.2, y: -0.4),
            CGPoint(x: 0.8, y: 1.9),
        ]
        if band == .province {
            // Far zoom keeps only soft tent silhouettes on the clearing.
            for index in 0..<min(2, min(campground.tentCount, tentOffsets.count)) {
                let offset = tentOffsets[index]
                let tent = worldPoint(offset.x, offset.y)
                let north = IsoProjection.project(tent.x, tent.y - 0.8, 0.04)
                let east = IsoProjection.project(tent.x + 1.0, tent.y, 0.04)
                let south = IsoProjection.project(tent.x, tent.y + 0.8, 0.04)
                let west = IsoProjection.project(tent.x - 1.0, tent.y, 0.04)
                let peak = IsoProjection.project(tent.x, tent.y, 1.45)
                let faces = CityPalette.faceColors(
                    base: campgroundTentAccent(seed: campground.seed, index: index),
                    sample: sample,
                    lighting: lighting,
                    nightAttenuation: 0.76
                )
                fill(context: &context, [north, east, peak], color: faces.right.color)
                fill(context: &context, [east, south, peak], color: faces.right.color.opacity(0.88))
                fill(context: &context, [south, west, peak], color: faces.left.color)
                fill(context: &context, [west, north, peak], color: faces.top.color)
            }
            return
        }

        // Painter order inside the camp: far tents, the central fire, near
        // tents, then the bench arc on the camera-near rim.
        let fireWorld = worldPoint(0, 0)
        let fireKey = fireWorld.x + fireWorld.y
        var tents: [(index: Int, world: CGPoint, key: CGFloat)] = []
        for index in 0..<min(campground.tentCount, tentOffsets.count) {
            let world = worldPoint(tentOffsets[index].x, tentOffsets[index].y)
            tents.append((index, world, world.x + world.y))
        }
        tents.sort { $0.key < $1.key }

        var fireDrawn = false
        for tent in tents {
            if !fireDrawn, tent.key >= fireKey {
                drawCampgroundFire(context: &context, center: fireWorld, seed: campground.seed, sample: sample)
                fireDrawn = true
            }
            drawCampgroundRidgeTent(
                context: &context,
                center: tent.world,
                heading: campground.heading,
                accent: campgroundTentAccent(seed: campground.seed, index: tent.index),
                sample: sample,
                band: band
            )
            if tent.index == 1 {
                drawCampgroundBackpack(context: &context, center: worldPoint(2.0, 0.55), sample: sample)
            }
        }
        if !fireDrawn {
            drawCampgroundFire(context: &context, center: fireWorld, seed: campground.seed, sample: sample)
        }

        // Two log benches arc the camera-near side at radius 2.2, each
        // rotated to face the fire: long axis tangent to its radius. The
        // 14/76-degree spread keeps one bench in the open sight channel at
        // densely forested sites, where near-rim canopies (painted after
        // the whole camp) overhang the clearing's near edge.
        for degrees in [14.0, 76.0] {
            let angle = CGFloat(degrees) * .pi / 180
            drawCampgroundRotatedBox(
                context: &context,
                cx: center.x + cos(angle) * 2.2,
                cy: center.y + sin(angle) * 2.2,
                z0: 0.02,
                w: 1.1,
                d: 0.3,
                h: 0.25,
                angle: angle + .pi / 2,
                top: nightColor(168, 128, 80, sample: sample, attenuation: 0.9),
                se: nightColor(150, 112, 70, sample: sample),
                sw: nightColor(132, 96, 58, sample: sample)
            )
        }
    }

    /// Per-tent canvas accent, shared across zoom bands so a tent keeps its
    /// color while the camera dives from province to street.
    private func campgroundTentAccent(seed: Int, index: Int) -> RGB {
        let accents = [CalmCityStyle.coral, CalmCityStyle.water, CalmCityStyle.marigold]
        return accents[(seed % 3 + index) % accents.count]
    }

    /// One crafted ridge tent: two-tone fabric panels over a wooden ridge
    /// pole with uprights, an ink door triangle on the near panel, guy ropes
    /// with stake dots (street zoom), and a soft groundsheet underneath.
    private func drawCampgroundRidgeTent(
        context: inout GraphicsContext,
        center: CGPoint,
        heading: CGFloat,
        accent: RGB,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        let halfLength: CGFloat = 0.95
        let halfDepth: CGFloat = 0.7
        let ridgeHeight: CGFloat = 1.1
        let eaveZ: CGFloat = 0.03
        let cosine = cos(heading)
        let sine = sin(heading)
        func point(_ lx: CGFloat, _ ly: CGFloat, _ z: CGFloat) -> CGPoint {
            IsoProjection.project(
                center.x + lx * cosine - ly * sine,
                center.y + lx * sine + ly * cosine,
                z
            )
        }

        // Soft groundsheet peeking out from under the canvas.
        let sheet = point(0, 0, 0.02)
        context.fill(
            Path(ellipseIn: CGRect(x: sheet.x - 10.5, y: sheet.y - 5.6, width: 21, height: 11.2)),
            with: .color(
                nightified(Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.5), sample: sample)
                    .opacity(0.5)
            )
        )

        let ridgeA = point(-halfLength, 0, ridgeHeight)
        let ridgeB = point(halfLength, 0, ridgeHeight)
        let eaveNW = point(-halfLength, -halfDepth, eaveZ)
        let eaveNE = point(halfLength, -halfDepth, eaveZ)
        let eaveSW = point(-halfLength, halfDepth, eaveZ)
        let eaveSE = point(halfLength, halfDepth, eaveZ)

        let southNear = (eaveSW.y + eaveSE.y) / 2 > (eaveNW.y + eaveNE.y) / 2
        let westNear = (eaveNW.y + eaveSW.y) / 2 > (eaveNE.y + eaveSE.y) / 2
        let nearPanelColor = nightified(Self.mixed(CalmCityStyle.paper, accent, 0.55), sample: sample, attenuation: 0.85)
        let farPanelColor = nightified(Self.mixed(CalmCityStyle.paper, accent, 0.72), sample: sample, attenuation: 0.95)
        let nearGableColor = nightified(Self.mixed(CalmCityStyle.paper, accent, 0.62), sample: sample, attenuation: 0.9)
        let farGableColor = nightified(Self.mixed(CalmCityStyle.paper, accent, 0.72), sample: sample, attenuation: 1)
        let wood = nightColor(150, 112, 70, sample: sample)

        // Far upright first so the canvas overlaps its foot.
        let farUprightX = westNear ? halfLength + 0.05 : -halfLength - 0.05
        stroke(
            context: &context,
            [point(farUprightX, 0, 0.02), point(farUprightX, 0, ridgeHeight + 0.05)],
            color: wood,
            width: 0.55
        )

        fill(context: &context, westNear ? [eaveSE, eaveNE, ridgeB] : [eaveNW, eaveSW, ridgeA], color: farGableColor)
        fill(context: &context, southNear ? [eaveNW, eaveNE, ridgeB, ridgeA] : [eaveSW, eaveSE, ridgeB, ridgeA], color: farPanelColor)
        fill(context: &context, southNear ? [eaveSW, eaveSE, ridgeB, ridgeA] : [eaveNW, eaveNE, ridgeB, ridgeA], color: nearPanelColor)
        fill(context: &context, westNear ? [eaveNW, eaveSW, ridgeA] : [eaveSE, eaveNE, ridgeB], color: nearGableColor)

        // Ink door triangle sitting on the near panel's slope.
        let side: CGFloat = southNear ? 1 : -1
        func panelPoint(_ lx: CGFloat, _ fraction: CGFloat) -> CGPoint {
            point(
                lx,
                side * halfDepth * (1 - fraction),
                eaveZ + fraction * (ridgeHeight - eaveZ)
            )
        }
        fill(
            context: &context,
            [panelPoint(-0.225, 0.02), panelPoint(0.225, 0.02), panelPoint(0, 0.68)],
            color: nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.8).opacity(0.55)
        )

        // Street zoom adds guy ropes from each ridge end to a stake set
        // 0.55 out beyond the near corner, dotted with an ink stake.
        if band == .street {
            let ropeColor = nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.75).opacity(0.5)
            for end in [-halfLength, halfLength] {
                let corner = CGPoint(x: end, y: side * halfDepth)
                let length = hypot(corner.x, corner.y)
                let stake = CGPoint(
                    x: corner.x + corner.x / length * 0.55,
                    y: corner.y + corner.y / length * 0.55
                )
                let stakePoint = point(stake.x, stake.y, 0.02)
                stroke(
                    context: &context,
                    [point(end, 0, ridgeHeight), stakePoint],
                    color: ropeColor,
                    width: 0.4
                )
                context.fill(
                    Path(ellipseIn: CGRect(x: stakePoint.x - 0.22, y: stakePoint.y - 0.12, width: 0.44, height: 0.24)),
                    with: .color(nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.75).opacity(0.65))
                )
            }
        }

        // Near upright and the ridge pole with its 0.25 overhang per end.
        let nearUprightX = westNear ? -halfLength - 0.05 : halfLength + 0.05
        stroke(
            context: &context,
            [point(nearUprightX, 0, 0.02), point(nearUprightX, 0, ridgeHeight + 0.05)],
            color: wood,
            width: 0.55
        )
        stroke(
            context: &context,
            [point(-halfLength - 0.25, 0, ridgeHeight + 0.04), point(halfLength + 0.25, 0, ridgeHeight + 0.04)],
            color: wood,
            width: 0.6
        )
    }

    /// Stone-ring campfire at the clearing's heart: six stones, two crossed
    /// logs, and once dusk settles an ember glow with two flame teardrops
    /// over a warm ground pool. Both the site and palette bucket are stable
    /// retained-base inputs; a wall clock must never enter this draw.
    private func drawCampgroundFire(
        context: inout GraphicsContext,
        center: CGPoint,
        seed: Int,
        sample: CityPalette.Sample
    ) {
        let hearth = IsoProjection.project(center.x, center.y, 0.06)
        let night = sample.night
        let ember = min(max((night - 0.3) / 0.7, 0), 1)

        if night > 0.3 {
            fillSoftRadialEllipse(
                context: &context,
                center: IsoProjection.project(center.x, center.y, 0.02),
                radiusX: 13.75,
                radiusY: 6.9,
                color: Color(red: 1, green: 0.62, blue: 0.30).opacity(0.10 * night)
            )
            fillSoftRadialEllipse(
                context: &context,
                center: hearth,
                radiusX: 8.8,
                radiusY: 4.4,
                color: Color(red: 1, green: 0.55, blue: 0.2).opacity(0.5 * ember)
            )
        }

        // Ring of six small stone boxes.
        let stoneTop = nightColor(158, 156, 168, sample: sample, attenuation: 0.9)
        let stoneSE = nightColor(150, 148, 160, sample: sample)
        let stoneSW = nightColor(128, 126, 140, sample: sample)
        let ringOffset = CGFloat(seed % 60) * .pi / 180
        for index in 0..<6 {
            let angle = ringOffset + CGFloat(index) * .pi / 3
            let sx = center.x + cos(angle) * 0.5
            let sy = center.y + sin(angle) * 0.5
            box(
                context: &context,
                x: sx - 0.08,
                y: sy - 0.08,
                w: 0.16,
                d: 0.16,
                h: 0.18,
                z0: 0.02,
                top: stoneTop,
                se: stoneSE,
                sw: stoneSW
            )
        }

        // Two crossed logs, rotated 60 degrees apart.
        let logTop = nightColor(136, 100, 62, sample: sample, attenuation: 0.9)
        let logSE = nightColor(118, 84, 50, sample: sample)
        let logSW = nightColor(104, 72, 42, sample: sample)
        let logAngle = CGFloat((seed >> 5) % 60) * .pi / 180
        for index in 0..<2 {
            drawCampgroundRotatedBox(
                context: &context,
                cx: center.x,
                cy: center.y,
                z0: 0.04 + CGFloat(index) * 0.05,
                w: 0.7,
                d: 0.14,
                h: 0.14,
                angle: logAngle + CGFloat(index) * .pi / 3,
                top: logTop,
                se: logSE,
                sw: logSW
            )
        }

        guard night > 0.3 else { return }
        // Two teardrop flames flickering with a deterministic per-site phase.
        let phase = Double(seed % 6_283) / 1_000
        for index in 0..<2 {
            let flicker = 1 + 0.15 * sin(sample.t * 2 * .pi + phase + Double(index) * 2.1)
            let height = CGFloat(1.375 * flicker)
            let halfWidth = CGFloat(0.42 * flicker)
            let base = CGPoint(
                x: hearth.x + (index == 0 ? -0.5 : 0.5),
                y: hearth.y - 1.1 + CGFloat(index) * 0.25
            )
            var flame = Path()
            flame.move(to: base)
            flame.addCurve(
                to: CGPoint(x: base.x, y: base.y - height),
                control1: CGPoint(x: base.x + halfWidth, y: base.y - height * 0.2),
                control2: CGPoint(x: base.x + halfWidth * 0.5, y: base.y - height * 0.75)
            )
            flame.addCurve(
                to: base,
                control1: CGPoint(x: base.x - halfWidth * 0.5, y: base.y - height * 0.75),
                control2: CGPoint(x: base.x - halfWidth, y: base.y - height * 0.2)
            )
            context.fill(
                flame,
                with: .color(Color(red: 1, green: 0.72, blue: 0.30).opacity(0.9 * ember))
            )
        }
    }

    /// A little coral backpack resting beside one tent, darker flap on top.
    private func drawCampgroundBackpack(
        context: inout GraphicsContext,
        center: CGPoint,
        sample: CityPalette.Sample
    ) {
        box(
            context: &context,
            x: center.x - 0.15,
            y: center.y - 0.11,
            w: 0.3,
            d: 0.22,
            h: 0.4,
            z0: 0.02,
            top: nightified(Self.mixed(CalmCityStyle.coral, CalmCityStyle.ink, 0.3), sample: sample, attenuation: 0.9),
            se: nightified(CalmCityStyle.coral, sample: sample, attenuation: 0.85),
            sw: nightified(CalmCityStyle.coral, sample: sample)
        )
    }

    /// A small axis-free box: top plus the two camera-facing sides, used for
    /// benches and fire logs that sit rotated on the clearing floor.
    private func drawCampgroundRotatedBox(
        context: inout GraphicsContext,
        cx: CGFloat,
        cy: CGFloat,
        z0: CGFloat,
        w: CGFloat,
        d: CGFloat,
        h: CGFloat,
        angle: CGFloat,
        top: Color,
        se: Color,
        sw: Color
    ) {
        let cosine = cos(angle)
        let sine = sin(angle)
        let hw = w / 2
        let hd = d / 2
        let corners: [(x: CGFloat, y: CGFloat)] = [(hw, hd), (-hw, hd), (-hw, -hd), (hw, -hd)]
        func world(_ local: (x: CGFloat, y: CGFloat)) -> CGPoint {
            CGPoint(
                x: cx + local.x * cosine - local.y * sine,
                y: cy + local.x * sine + local.y * cosine
            )
        }
        let topFace = corners.map { IsoProjection.project(world($0).x, world($0).y, z0 + h) }
        let bottomFace = corners.map { IsoProjection.project(world($0).x, world($0).y, z0) }
        // Edges 0-1, 1-2, 2-3, 3-0 carry outward normals for the local
        // +y, -x, -y, +x faces; a face is visible when its world normal
        // points toward the camera at (+x, +y).
        let faces: [(from: Int, to: Int, normalX: CGFloat, normalY: CGFloat, isSE: Bool)] = [
            (0, 1, -sine, cosine, false),
            (1, 2, -cosine, -sine, true),
            (2, 3, sine, -cosine, false),
            (3, 0, cosine, sine, true),
        ]
        for face in faces where face.normalX + face.normalY > 0 {
            fill(
                context: &context,
                [bottomFace[face.from], bottomFace[face.to], topFace[face.to], topFace[face.from]],
                color: face.isSE ? se : sw
            )
        }
        fill(context: &context, topFace, color: top)
    }

    private func drawStreetLampPools(
        context: inout GraphicsContext,
        visibleRect: CGRect,
        lighting: CityLighting.Sample,
        multiplier: Double,
        chasm: CGRect?
    ) {
        let usesPixelPools = spriteAtlas.hasSprite(key: "prop.lantern")
        let poolColor = Color(red: 1, green: 0.80, blue: 0.47)
        for lamp in scape.lamps {
            if isCivicRoadPoint(lamp, chasm: chasm) { continue }
            let ground = IsoProjection.project(lamp.0, lamp.1, 0)
            guard visibleRect.insetBy(dx: -8, dy: -8).contains(ground) else { continue }
            let poolOpacity = CityLighting.streetLampPoolOpacity(
                for: lighting,
                detailScale: multiplier
            )
            if usesPixelPools {
                let outerRX = 5.5 * multiplier
                let outerRY = 3.0 * multiplier
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: ground.x - outerRX,
                        y: ground.y - outerRY,
                        width: outerRX * 2,
                        height: outerRY * 2
                    )),
                    with: .color(poolColor.opacity(poolOpacity * 0.45))
                )
                let innerRX = 2.8 * multiplier
                let innerRY = 1.5 * multiplier
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: ground.x - innerRX,
                        y: ground.y - innerRY,
                        width: innerRX * 2,
                        height: innerRY * 2
                    )),
                    with: .color(poolColor.opacity(poolOpacity * 0.85))
                )
            } else {
                fillSoftRadialEllipse(
                    context: &context,
                    center: ground,
                    radiusX: 8 * multiplier,
                    radiusY: 4 * multiplier,
                    color: poolColor.opacity(poolOpacity)
                )
            }
        }
    }

    private func drawStreetLampFixture(
        context: inout GraphicsContext,
        point: CGPoint,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        multiplier: Double
    ) {
        let ground = IsoProjection.project(point.x, point.y, 0)
        let top = IsoProjection.project(point.x, point.y, 2.6)
        let headGlow = IsoProjection.project(point.x, point.y, 3.1)
        let haloRadius = 3.2 * multiplier
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: headGlow.x - haloRadius,
                    y: headGlow.y - haloRadius,
                    width: haloRadius * 2,
                    height: haloRadius * 2
                )
            ),
            with: .radialGradient(
                Gradient(colors: [
                    Color(red: 1, green: 0.74, blue: 0.30).opacity(
                        CityLighting.streetLampHeadOpacity(for: lighting, detailScale: multiplier)
                    ),
                    .clear,
                ]),
                center: headGlow,
                startRadius: 0,
                endRadius: haloRadius
            )
        )
        if let lanternKey = spriteAtlas.firstAvailableKey(["prop.lantern"]),
           spriteAtlas.drawStaticSprite(
               key: lanternKey,
               context: &context,
               at: ground,
               sample: sample,
               litFraction: lighting.localLightIntensity,
               scaleMultiplier: CGFloat(multiplier)
           ) {
            return
        }
        stroke(
            context: &context,
            [ground, top],
            color: Color(red: 0.10, green: 0.09, blue: 0.13).opacity(0.95),
            width: 1.05 * multiplier
        )
        let head = 0.62 * multiplier
        outlinedVoxelBox(
            context: &context,
            x: point.x - head / 2,
            y: point.y - head / 2,
            w: head,
            d: head,
            h: 2.6 + head,
            z0: 2.6,
            top: Color(red: 1, green: 0.80, blue: 0.38)
                .opacity(0.70 + 0.30 * lighting.localLightIntensity),
            se: Color(red: 0.98, green: 0.60, blue: 0.20)
                .opacity(0.70 + 0.30 * lighting.localLightIntensity),
            sw: Color(red: 0.80, green: 0.44, blue: 0.12)
                .opacity(0.70 + 0.30 * lighting.localLightIntensity),
            outlineWidth: 0.8 * multiplier
        )
        // Dark lantern cap: a small hat above the emissive head so the lamp
        // reads as one object even when the pole thins out at distance.
        let cap = 0.40 * multiplier
        outlinedVoxelBox(
            context: &context,
            x: point.x - cap / 2,
            y: point.y - cap / 2,
            w: cap,
            d: cap,
            h: 2.6 + head + 0.16,
            z0: 2.6 + head,
            top: Color(red: 0.22, green: 0.20, blue: 0.26).opacity(0.95),
            se: Color(red: 0.15, green: 0.13, blue: 0.18).opacity(0.95),
            sw: Color(red: 0.12, green: 0.10, blue: 0.15).opacity(0.95),
            outlineWidth: 0.5 * multiplier
        )
    }

    private func drawBuildingLightPools(
        context: inout GraphicsContext,
        pavilions: [BuildingSpec],
        plot: CityPlot,
        lighting: CityLighting.Sample,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        guard band != .province, plot.mode == .lit || plot.mode == .half else { return }
        let detailScale = band == .street ? 1.0 : 0.65
        let occupancy = CityWindows.occupancyFraction(
            jobPressure: CityWindows.runningJobPressure(for: plot.node),
            t: sample.t
        )
        let opacity = CityLighting.windowPoolOpacity(
            for: lighting,
            utilization: occupancy,
            detailScale: detailScale
        )
        guard opacity > 0.01 else { return }

        for (index, building) in pavilions.enumerated() where plot.mode == .lit || index == 0 {
            let center = IsoProjection.project(
                plot.x + building.ox + building.bw * 0.5,
                plot.y + building.oy + building.bd + 0.55,
                0.72
            )
            let radius = max(4, min(10, (building.bw + building.bd) * 0.65))
            fillSoftRadialEllipse(
                context: &context,
                center: center,
                radiusX: radius,
                radiusY: radius * 0.38,
                color: Color(red: 1, green: 0.64, blue: 0.28).opacity(opacity)
            )
        }
    }

    private func drawStaticBuilding(context: inout GraphicsContext, building: BuildingSpec, plot: CityPlot, index: Int, date: Date, sample: CityPalette.Sample, windowFill: Double, cameraScale: CGFloat, band: ZoomBand, lod: CityDetailLevel) {
        let x = plot.x + building.ox, y = plot.y + building.oy
        let lit = plot.mode == .lit || plot.mode == .half
        let cracked = (plot.mode == .vacant || plot.mode == .closed) && building.crackSeed
        let halfLit = plot.mode == .half && index == 0
        let scale: CGFloat = 1
        let base = CityPalette.buildingBase(lit: lit, sample: sample, facade: building.facade)
        let faces = CityPalette.faceColors(base: base, sample: sample, nightAttenuation: 0.92)
        let outlineWidth: CGFloat = switch band {
        case .province: 0.3
        case .city: 0.55
        case .street: 0.9
        }
        for tier in building.tiers {
            let h1 = building.h * tier.f1 * scale
            guard h1 - building.h * tier.f0 * scale > 0.01 else { continue }
            let inset = tier.inset
            outlinedVoxelBox(
                context: &context,
                x: x + inset, y: y + inset, w: building.bw - inset * 2, d: building.bd - inset * 2, h: h1,
                top: faces.top.color, se: faces.right.color, sw: faces.left.color, outlineWidth: outlineWidth
            )
        }
        let seed = stableByteHash("\(plot.id)-\(index)")
        let progress = plot.node.determiningJob.flatMap { $0.state == "RUNNING" ? $0.progress : nil }
        let windowFade = CityRenderPolicies.windowFacadeOpacity(lod: lod)
        guard windowFade > 0,
              let grid = Self.windowGrid(scale: cameraScale, h: building.h, bw: building.bw, bd: building.bd) else {
            if cracked { drawBuildingCracks(context: &context, building: building, plot: plot, index: index) }
            drawRoofFixtures(context: &context, building: building, plot: plot, date: date, sample: sample, band: band)
            drawBuildingNeon(context: &context, building: building, plot: plot, index: index, date: date, sample: sample)
            return
        }
        var litWindows = Path(), unlitWindows = Path()
        // Lantern light is one family: marigold through paper. Closed
        // nodes burn vermilion; idle glass takes the tile indigo.
        let windowColor: Color = switch plot.mode {
        case .closed:
            CalmCityStyle.coral.color
        case .vacant, .unknown:
            CalmCityStyle.tile.color
        case .lit, .half:
            stableByteHash("\(plot.id)-\(index)-window-hue") % 10 < 6
                ? Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.62).color
                : Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.22).color
        }
        let facades: [(plane: Int, columns: Int)] = [(0, grid.frontColumns), (1, grid.sideColumns)]
        for (plane, columns) in facades {
            for row in 0..<grid.rows {
                for column in 0..<columns {
                    let sequence = plane * 1000 + row * columns + column
                    let enabled = lit && (!halfLit || column < columns / 2)
                    let rowFraction = 1 - (Double(row) + 0.7) / Double(grid.rows + 1)
                    let effectiveLoad = min(1, windowFill * CityWindows.floorLoadMultiplier(progress: progress, rowFraction: rowFraction))
                    let on = enabled && CityWindows.isLit(buildingSeed: seed, sequence: sequence, t: sample.t, load: effectiveLoad)
                    let wz = building.h - (CGFloat(row) + 0.7) * building.h / CGFloat(grid.rows + 1)
                    let fraction = wz / max(building.h, 0.001)
                    let inset = building.tiers.first(where: { fraction >= $0.f0 && fraction <= $0.f1 })?.inset ?? building.tiers.last?.inset ?? 0
                    let p = plane == 0
                        ? IsoProjection.project(x + inset + (CGFloat(column) + 0.5) * (building.bw - inset * 2) / CGFloat(columns), y + building.bd - inset + 0.02, wz)
                        : IsoProjection.project(x + building.bw - inset + 0.02, y + inset + (CGFloat(column) + 0.5) * (building.bd - inset * 2) / CGFloat(columns), wz)
                    let pitch = (1.4 + min(1, max(0, (cameraScale - 1.9) / (3.2 - 1.9))) * 0.3) * 1.6
                    if on { Self.addFacadeCell(&litWindows, center: p, halfW: pitch * 0.8 / 2, halfH: pitch * 0.8 / 2, sideFace: plane == 1) } else { Self.addFacadeCell(&unlitWindows, center: p, halfW: pitch * 0.8 / 2, halfH: pitch * 0.8 / 2, sideFace: plane == 1) }
                }
            }
        }
        context.fill(litWindows, with: .color(windowColor.opacity(0.95 * windowFade)))
        context.fill(unlitWindows, with: .color(CalmCityStyle.tile.color.opacity((plot.mode == .vacant ? 0.28 : 0.12) * windowFade)))
        if cracked { drawBuildingCracks(context: &context, building: building, plot: plot, index: index) }
        drawRoofFixtures(context: &context, building: building, plot: plot, date: date, sample: sample, band: band); drawBuildingNeon(context: &context, building: building, plot: plot, index: index, date: date, sample: sample)
    }

    private func drawBuildingCracks(context: inout GraphicsContext, building: BuildingSpec, plot: CityPlot, index: Int) {
        let x = plot.x + building.ox
        let y = plot.y + building.oy
        let seed = stableByteHash("\(plot.id)-\(index)-crack")
        let normalizedSeed = seed & Int.max
        let sideFace = normalizedSeed.isMultiple(of: 2)
        let phase = CGFloat(normalizedSeed % 997) / 997
        let lower = building.h * (0.22 + 0.08 * phase)
        let upper = min(building.h - 0.18, building.h * (0.70 + 0.10 * phase))
        guard upper > lower else { return }
        let mid = (lower + upper) / 2
        let points: [CGPoint]
        if sideFace {
            let y0 = y + building.bd * (0.28 + 0.36 * phase)
            points = [
                IsoProjection.project(x + building.bw + 0.035, y0, upper),
                IsoProjection.project(x + building.bw + 0.035, min(y + building.bd, y0 + 0.42), mid),
                IsoProjection.project(x + building.bw + 0.035, max(y, y0 - 0.36), lower),
            ]
        } else {
            let x0 = x + building.bw * (0.26 + 0.38 * phase)
            points = [
                IsoProjection.project(x0, y + building.bd + 0.035, upper),
                IsoProjection.project(min(x + building.bw, x0 + 0.45), y + building.bd + 0.035, mid),
                IsoProjection.project(max(x, x0 - 0.34), y + building.bd + 0.035, lower),
            ]
        }
        stroke(context: &context, points, color: Color(red: 0.02, green: 0.025, blue: 0.035).opacity(0.55), width: 0.5)
    }

    func outlinedVoxelBox(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, h: CGFloat, z0: CGFloat = 0,
        top: Color, se: Color, sw: Color, outlineWidth: CGFloat
    ) {
        let a = IsoProjection.project(x, y, h), b = IsoProjection.project(x + w, y, h)
        let c = IsoProjection.project(x + w, y + d, h), e = IsoProjection.project(x, y + d, h)
        let b0 = IsoProjection.project(x + w, y, z0), c0 = IsoProjection.project(x + w, y + d, z0)
        let e0 = IsoProjection.project(x, y + d, z0)
        let topFace = [a, b, c, e], rightFace = [b, b0, c0, c], leftFace = [e, c, c0, e0]
        fill(context: &context, topFace, color: top)
        fill(context: &context, rightFace, color: se)
        fill(context: &context, leftFace, color: sw)
        stroke(context: &context, [a, b, c, e, a], color: Self.outlineInk, width: outlineWidth)
        stroke(context: &context, [b, b0, c0, e0, e], color: Self.outlineInk, width: outlineWidth)
        stroke(context: &context, [c, c0], color: Self.outlineInk, width: outlineWidth)
    }

    private func civicBox(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat,
                          bottom: CGFloat, top: CGFloat, token: RGB, sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        let faces = CityPalette.faceColors(base: token, sample: sample, lighting: lighting)
        outlinedVoxelBox(context: &context, x: x, y: y, w: w, d: d, h: top, z0: bottom,
                         top: faces.top.color, se: faces.right.color, sw: faces.left.color, outlineWidth: 0.8)
    }

    func outlinedFacet(context: inout GraphicsContext, _ points: [CGPoint], color: Color) {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        context.fill(path, with: .color(color))
        context.stroke(path, with: .color(Self.outlineInk), lineWidth: 0.8)
    }

    private func civicFace(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat,
                           bottom: CGFloat, top: CGFloat, color: Color) {
        fill(context: &context, [IsoProjection.project(x, y, bottom), IsoProjection.project(x + w, y, bottom),
                                 IsoProjection.project(x + w, y, top), IsoProjection.project(x, y, top)], color: color)
    }

    /// Circle/ellipse in a real architectural plane, not a screen-space oval.
    private static func civicEllipse(x: CGFloat, y: CGFloat, z: CGFloat, width: CGFloat, height: CGFloat, vertical: Bool) -> Path {
        let p = IsoProjection.project(x, y, z)
        let transform = CGAffineTransform(a: IsoProjection.s, b: IsoProjection.fy,
                                          c: vertical ? 0 : -IsoProjection.s, d: vertical ? -IsoProjection.fz : IsoProjection.fy,
                                          tx: p.x, ty: p.y)
        return Path(ellipseIn: CGRect(x: -width / 2, y: -height / 2, width: width, height: height)).applying(transform)
    }

    private func outlinedGablePrism(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat,
                                    eaveH: CGFloat, ridgeH: CGFloat, ridgeAxis: Axis, facade: RGB,
                                    sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        let alongY = ridgeAxis == .vertical
        let span = alongY ? w : d, run = alongY ? d : w
        func p(_ across: CGFloat, _ along: CGFloat, _ h: CGFloat) -> CGPoint {
            IsoProjection.project(x + (alongY ? across : along), y + (alongY ? along : across), h)
        }
        let ridge0 = p(span / 2, 0, ridgeH), ridge1 = p(span / 2, run, ridgeH)
        let nearL = p(0, run, eaveH), nearR = p(span, run, eaveH)
        let roof = CityPalette.faceColors(base: DistrictStyle.Civic.roofTile, sample: sample, lighting: lighting)
        let wall = CityPalette.faceColors(base: CalmCityStyle.pavilionBase(facade: facade), sample: sample, lighting: lighting)
        outlinedFacet(context: &context, [p(0, 0, eaveH), ridge0, ridge1, nearL], color: roof.top.color)
        outlinedFacet(context: &context, [nearL, nearR, ridge1], color: (alongY ? wall.left : wall.right).color)
        outlinedFacet(context: &context, [ridge0, p(span, 0, eaveH), nearR, ridge1], color: (alongY ? roof.right : roof.left).color)
    }

    private func outlinedSawtoothRow(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat,
                                     baseH: CGFloat, toothH: CGFloat, teeth: Int, glass: CivicGlazing,
                                     sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        let pitch = w / CGFloat(teeth), high = baseH + toothH, front = y + d
        let zinc = CityPalette.faceColors(base: DistrictStyle.Civic.roofZinc, sample: sample, lighting: lighting)
        let slate = CityPalette.faceColors(base: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
        for i in 0..<teeth {
            let start = x + CGFloat(i) * pitch, end = start + pitch
            let low = IsoProjection.project(start, front, baseH), peak = IsoProjection.project(end, front, high)
            let sill = IsoProjection.project(end, front, baseH), ridge = IsoProjection.project(end, y, high)
            outlinedFacet(context: &context, [IsoProjection.project(start, y, baseH), ridge, peak, low], color: zinc.top.color)
            outlinedFacet(context: &context, [ridge, IsoProjection.project(end, y, baseH), sill, peak], color: slate.right.color)
            outlinedFacet(context: &context, [low, sill, peak], color: slate.left.color)
            let paneEnd = end - 0.14
            fill(context: &context, [IsoProjection.project(start + 0.50, front, baseH + 0.12),
                                     IsoProjection.project(paneEnd, front, baseH + 0.12),
                                     IsoProjection.project(paneEnd, front, baseH + 1.02)],
                 color: glass.pane(i))
        }
    }

    private func avenuePath() -> Path {
        var path = Path()
        let points = scape.avenue.map { IsoProjection.project($0.0, $0.1, 0.06) }
        if let first = points.first { path.move(to: first); path.addLines(Array(points.dropFirst())) }
        return path
    }

    private func drawForegroundStars(context: inout GraphicsContext, size: CGSize, sample: CityPalette.Sample) {
        let yellow = Color(red: 1, green: 0.82, blue: 0.25).opacity(0.84 * sample.night)
        for point in [
            CGPoint(x: size.width * 0.18, y: size.height * 0.09),
            CGPoint(x: size.width * 0.38, y: size.height * 0.15),
            CGPoint(x: size.width * 0.58, y: size.height * 0.07),
        ] {
            context.fill(Path(CGRect(x: point.x - 2.2, y: point.y - 0.4, width: 4.4, height: 0.8)), with: .color(yellow))
            context.fill(Path(CGRect(x: point.x - 0.4, y: point.y - 2.2, width: 0.8, height: 4.4)), with: .color(yellow))
        }
    }



    private func drawWaterShimmer(
        context: inout GraphicsContext,
        date: Date,
        sample: CityPalette.Sample,
        speedMultiplier: Double = 1.0
    ) {
        guard CityRenderPolicies.canDrawWaterShimmer(scape.river) else { return }
        let tempoDate = reduceMotion ? date : Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate * max(0.1, speedMultiplier))
        for (index, value) in Self.waterShimmerValues(for: tempoDate).enumerated() {
            let hash = value.distribution
            guard hash >= 0.5 else { continue }
            let s = (CGFloat(Double(index % 9)) / 9 + CGFloat(hash) * 0.08).truncatingRemainder(dividingBy: 1)
            // The bridge deck hides the corridor stretch; skip unseen sparkle.
            if (0.46...0.62).contains(s) { continue }
            var lateral = (CGFloat(hash) - 0.5) * 2 * (CityScape.riverHalfWidth(s) - 1.5)
            // Keep sparkle off the island lens.
            let lens = CityScape.riverIslandHalfLens(s)
            if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
                lateral = CityScape.riverIslandLateral - lens - 1.5
            }
            let world = CityScape.riverPoint(s, lateral: lateral)
            let point = IsoProjection.project(world.x, world.y, 0.02)
            context.fill(Path(CGRect(x: point.x, y: point.y, width: 1.8 + 3.2 * hash, height: 1.1)), with: .color(Color(red: 0.745, green: 0.839, blue: 1).opacity(0.08 + 0.26 * value.opacity)))
        }
        drawRiverRippleRings(context: &context, date: tempoDate)
        drawRiverDucks(context: &context, date: date, sample: sample, speedMultiplier: speedMultiplier)
    }

    /// Expanding-fading ripple rings at the hash-picked ripple stations:
    /// two concentric ink rings per station, radius looping 0.3 -> 0.9
    /// world units over 3 s, phased by the station hash. Reduced motion
    /// swaps the loop for a pair of static faint rings.
    private func drawRiverRippleRings(context: inout GraphicsContext, date: Date) {
        let seconds = date.timeIntervalSinceReferenceDate
        let ink = CalmCityStyle.ink.color
        for station in riverLifeStations() {
            let hash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)"))
            guard hash % 6 == 4, !riverLifeNearBridge(x: station.x, y: station.y) else { continue }
            let world = CityScape.riverPoint(station.s, lateral: riverLifeOpenLateral(s: station.s, hash: hash))
            let center = IsoProjection.project(world.x, world.y, 0.02)
            if reduceMotion {
                for (radius, opacity) in [(0.5, 0.05), (0.85, 0.03)] as [(CGFloat, Double)] {
                    context.stroke(
                        Path(ellipseIn: riverLifeRingRect(center: center, radius: radius)),
                        with: .color(ink.opacity(opacity)),
                        lineWidth: 0.6
                    )
                }
            } else {
                let phase = seconds / 3 + Double((hash >> 8) % 97) / 97
                for ring in 0..<2 {
                    let progress = CGFloat((phase + Double(ring) * 0.5).truncatingRemainder(dividingBy: 1))
                    let radius = 0.3 + 0.6 * progress
                    let opacity = (ring == 0 ? 0.10 : 0.06) * Double(1 - progress * 0.75)
                    context.stroke(
                        Path(ellipseIn: riverLifeRingRect(center: center, radius: radius)),
                        with: .color(ink.opacity(opacity)),
                        lineWidth: 0.6
                    )
                }
            }
        }
    }

    /// Ground-plane circle of `radius` world units as a screen-space ellipse rect.
    private func riverLifeRingRect(center: CGPoint, radius: CGFloat) -> CGRect {
        let rx = radius * IsoProjection.s * 1.414_213_562
        let ry = radius * IsoProjection.fy * 1.414_213_562
        return CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
    }

    /// Three toy ducks drifting slowly down-river, each on its own hashed
    /// lane: paper body, head dot ahead along the travel direction, tiny
    /// marigold beak, and a soft fading V wake. The drift loops the river
    /// in ~250 s; reduced motion freezes the flock at evenly spaced
    /// stations. The bridge deck hides the corridor stretch, so a duck
    /// under it is skipped like the sparkle. Ducks darken slightly toward
    /// dusk (ink mix scaled by the night amount).
    private func drawRiverDucks(
        context: inout GraphicsContext,
        date: Date,
        sample: CityPalette.Sample,
        speedMultiplier: Double = 1.0
    ) {
        let tempo = max(0.1, speedMultiplier)
        let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate * tempo
        let unit = riverLifeUnit
        let duskMix = 0.15 * sample.night
        let bodyColor = Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, duskMix).color
        let headColor = Self.mixed(Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.2), CalmCityStyle.ink, duskMix).color
        let beakColor = Self.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, duskMix).color
        let wakeColor = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.5).color
        let duckKey = spriteAtlas.firstAvailableKey(["prop.duck.anim"])
        for duck in 0..<3 {
            let hash = UInt(bitPattern: Self.byteHash("river-duck-\(duck)"))
            let phase = reduceMotion
                ? Double(duck) / 3
                : (Double(duck) / 3 + seconds * 0.004).truncatingRemainder(dividingBy: 1)
            let s = CGFloat(phase)
            var lateral = (CGFloat((hash >> 6) % 81) / 81 - 0.5) * (CityScape.riverHalfWidth(s) - 2)
            let lens = CityScape.riverIslandHalfLens(s)
            if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
                lateral = CityScape.riverIslandLateral - lens - 1.5
            }
            let world = CityScape.riverPoint(s, lateral: lateral)
            guard !riverLifeNearBridge(x: world.x, y: world.y) else { continue }
            let point = IsoProjection.project(world.x, world.y, 0.02)
            // Screen-space heading from the flow direction at this station.
            let aheadWorld = CityScape.riverPoint(min(1, s + 0.01), lateral: lateral)
            let behindWorld = CityScape.riverPoint(max(0, s - 0.01), lateral: lateral)
            let ahead = IsoProjection.project(aheadWorld.x, aheadWorld.y, 0.02)
            let behind = IsoProjection.project(behindWorld.x, behindWorld.y, 0.02)
            let rawDir = CGPoint(x: ahead.x - behind.x, y: ahead.y - behind.y)
            let dirLen = (rawDir.x * rawDir.x + rawDir.y * rawDir.y).squareRoot()
            guard dirLen > 0.001 else { continue }
            let dir = CGPoint(x: rawDir.x / dirLen, y: rawDir.y / dirLen)
            let perp = CGPoint(x: -dir.y, y: dir.x)
            // Soft V wake trailing from the rear, fading outward.
            let rear = CGPoint(x: point.x - dir.x * 0.2 * unit, y: point.y - dir.y * 0.2 * unit)
            for side in [-1.0, 1.0] as [Double] {
                let sign = CGFloat(side)
                let mid = CGPoint(
                    x: rear.x - dir.x * 0.25 * unit + perp.x * sign * 0.07 * unit,
                    y: rear.y - dir.y * 0.25 * unit + perp.y * sign * 0.07 * unit
                )
                let tip = CGPoint(
                    x: rear.x - dir.x * 0.5 * unit + perp.x * sign * 0.18 * unit,
                    y: rear.y - dir.y * 0.5 * unit + perp.y * sign * 0.18 * unit
                )
                stroke(context: &context, [rear, mid], color: wakeColor.opacity(0.5), width: 0.8)
                stroke(context: &context, [mid, tip], color: wakeColor.opacity(0.2), width: 0.7)
            }
            if let duckKey {
                let bob = reduceMotion ? 0 : CGFloat(sin(date.timeIntervalSinceReferenceDate * 3.2 + Double(duck) * 1.9)) * 0.45
                if spriteAtlas.drawAnySprite(
                    key: duckKey,
                    context: &context,
                    at: CGPoint(x: point.x, y: point.y + bob),
                    flipX: dir.x > 0,
                    time: date.timeIntervalSinceReferenceDate,
                    phaseOffset: Double(duck) * 0.85,
                    speedMultiplier: tempo,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: 0.0
                ) {
                    continue
                }
            }
            // Body, head, beak.
            let bodyW = 0.4 * unit, bodyH = 0.25 * unit
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - bodyW / 2, y: point.y - bodyH / 2, width: bodyW, height: bodyH)),
                with: .color(bodyColor)
            )
            let head = CGPoint(x: point.x + dir.x * 0.28 * unit, y: point.y + dir.y * 0.28 * unit - 0.05 * unit)
            let headR = 0.08 * unit
            context.fill(
                Path(ellipseIn: CGRect(x: head.x - headR, y: head.y - headR * 0.9, width: headR * 2, height: headR * 1.8)),
                with: .color(headColor)
            )
            var beak = Path()
            let beakBase = CGPoint(x: head.x + dir.x * headR * 0.8, y: head.y + dir.y * headR * 0.8)
            let beakTip = CGPoint(x: head.x + dir.x * (headR + 0.08 * unit), y: head.y + dir.y * (headR + 0.08 * unit))
            beak.move(to: CGPoint(x: beakBase.x + perp.x * 0.03 * unit, y: beakBase.y + perp.y * 0.03 * unit))
            beak.addLine(to: CGPoint(x: beakBase.x - perp.x * 0.03 * unit, y: beakBase.y - perp.y * 0.03 * unit))
            beak.addLine(to: beakTip)
            beak.closeSubpath()
            context.fill(beak, with: .color(beakColor))
        }
    }

    private func drawFarTrafficSprite(
        context: inout GraphicsContext,
        car: CityWhimsy.FarCar,
        sample: CityPalette.Sample,
        radius: CGFloat,
        band: ZoomBand
    ) {
        let point = IsoProjection.project(
            car.x - car.dirY * 0.45,
            car.y + car.dirX * 0.45,
            0.15
        )
        let rect = CGRect(
            x: point.x - radius * 0.75,
            y: point.y - radius * 0.75,
            width: radius * 1.5,
            height: radius * 1.5
        )
        let color = car.forward
            ? Color(red: 1, green: 0.957, blue: 0.82)
            : Color(red: 1, green: 0.36, blue: 0.29)
        context.fill(
            Path(rect),
            with: .color(
                color.opacity((0.20 + 0.25 * sample.night) * car.brightness)
            )
        )
        if band != .province, sample.night >= 0.3 {
            if spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0 {
                let haloRect = rect.insetBy(dx: -1.2, dy: -1.2)
                context.fill(Path(haloRect), with: .color(color.opacity(0.20 * sample.night)))
            } else {
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: 2.2))
                    layer.fill(
                        Path(rect),
                        with: .color(color.opacity(0.35 * sample.night))
                    )
                }
            }
        }
    }

    private func drawRoofFixtures(context: inout GraphicsContext, building: BuildingSpec, plot: CityPlot, date: Date, sample: CityPalette.Sample, band: ZoomBand) {
        let x = plot.x + building.ox + building.bw / 2, y = plot.y + building.oy + building.bd / 2, z = building.h
        for fixture in building.fixtures {
            switch fixture {
            case let .waterTower(dx, dy): box(context: &context, x: x + dx - 0.45, y: y + dy - 0.45, w: 0.9, d: 0.9, h: z + 1.35, z0: z, top: nightColor(96, 74, 56, sample: sample), se: nightColor(122, 96, 72, sample: sample), sw: nightColor(74, 58, 44, sample: sample))
            case let .acUnit(dx, dy): box(context: &context, x: x + dx - 0.3, y: y + dy - 0.25, w: 0.6, d: 0.5, h: z + 0.35, z0: z, top: nightColor(150, 158, 170, sample: sample), se: nightColor(96, 104, 116, sample: sample), sw: nightColor(80, 88, 100, sample: sample))
            case let .antennaMast(height): let base = IsoProjection.project(x, y, z); let tip = IsoProjection.project(x, y, z + height); stroke(context: &context, [base, tip], color: .white.opacity(0.4), width: 0.7); stroke(context: &context, [CGPoint(x: tip.x - 0.7, y: tip.y + height * 0.35), CGPoint(x: tip.x + 0.7, y: tip.y + height * 0.35)], color: .white.opacity(0.4), width: 0.7)
            case let .smokestack(dx, dy): box(context: &context, x: x + dx - 0.175, y: y + dy - 0.175, w: 0.35, d: 0.35, h: z + 1.5, z0: z, top: nightColor(112, 118, 130, sample: sample), se: nightColor(70, 74, 84, sample: sample), sw: nightColor(70, 74, 84, sample: sample))
            case let .radarDish(dx, dy): let p = IsoProjection.project(x + dx, y + dy, z + 0.3); let angle = reduceMotion ? 1.2 : date.timeIntervalSinceReferenceDate * .pi * 2 / 5.5; context.stroke(Path(ellipseIn: CGRect(x: p.x - 2.6, y: p.y - 1.1, width: 5.2, height: 2.2)), with: .color(.white.opacity(0.5 + 0.3 * sample.night)), lineWidth: 1); let end = CGPoint(x: p.x + CGFloat(cos(angle)) * 3.4, y: p.y + CGFloat(sin(angle)) * 3.4); stroke(context: &context, [p, end], color: .white.opacity(0.5 + 0.3 * sample.night), width: 1); context.fill(Path(CGRect(x: end.x - 0.5, y: end.y - 0.5, width: 1, height: 1)), with: .color(.white.opacity(0.9)))
            }
        }
    }

    private func drawBuildingNeon(context: inout GraphicsContext, building: BuildingSpec, plot: CityPlot, index: Int, date: Date, sample: CityPalette.Sample) {
        guard !plot.isCivic, (plot.mode == .lit || plot.mode == .half), let sign = building.neonSign else { return }
        let color = sign.usesMagenta ? Color(red: 1, green: 0.36, blue: 0.54) : Color(red: 0.31, green: 0.89, blue: 0.76)
        let alpha = 0.9 * CityWhimsy.neonFlicker(seed: stableByteHash("\(plot.id)-\(index)"), broken: sign.broken, date: date) * (0.35 + 0.65 * sample.night)
        var panels = Path()
        // Horizontal marquee band: cells run along the southeast parapet just
        // under the roofline, so signs read as storefront marquees rather
        // than a vertical stripe climbing the corner edge.
        let count = max(2, min(sign.segments, 5))
        let zSign = max(1.4, building.h - 0.45)
        let yFace = plot.y + building.oy + building.bd + 0.03
        let xStart = plot.x + building.ox + 0.9
        let xStride = max(0.9, (building.bw - 1.8) / CGFloat(max(1, count - 1)))
        for segment in 0..<count {
            let p = IsoProjection.project(xStart + CGFloat(segment) * xStride, yFace, zSign)
            Self.addFacadeCell(&panels, center: p, halfW: 1.05, halfH: 0.8, sideFace: true)
        }
        context.drawLayer { layer in layer.addFilter(.blur(radius: 2)); layer.fill(panels, with: .color(color.opacity(alpha * 0.5))) }
        context.fill(panels, with: .color(color.opacity(alpha)))
    }

    /// Toy woodland trees with deterministic species variety keyed off the
    /// stable position hash: spruces, poplars, and birches join the original
    /// candy lollipop (which keeps its blooming pink quarter) so plots and
    /// forest belts read as mixed woodland. All species share the sun-tracking
    /// contact shadow, keep canopies anchored to their trunk tips, and
    /// night-attenuate with the renderer's attenuation.
    static func treeSpecies(for tree: Tree, lollipop: Bool = false) -> (speciesKey: Int, blooming: Bool, isGiant: Bool, staticKeys: [String], animatedKey: String?) {
        let speciesKey = lollipop ? 19 : Int(UInt(bitPattern: Self.byteHash("\(tree.x)-\(tree.y)-species")) % 20)
        let blooming = speciesKey > 10 && tree.size < 4 && Int(UInt(bitPattern: Self.byteHash("\(tree.x)-\(tree.y)-blossom")) % 4) == 0
        let isGiant = tree.size >= 10
        if isGiant {
            return (speciesKey, blooming, true, ["tree.giant"], nil)
        }
        switch speciesKey {
        case 0...4:
            return (speciesKey, blooming, false, ["tree.pine"], "tree.pine.anim")
        case 5...7:
            return (speciesKey, blooming, false, ["tree.poplar"], nil)
        case 8...10:
            return (speciesKey, blooming, false, ["tree.birch"], nil)
        default:
            if blooming {
                return (speciesKey, true, false, ["tree.blossom"], "tree.blossom.anim")
            }
            return (speciesKey, false, false, ["tree.lollipop", "tree.oak", "tree.canopy"], nil)
        }
    }

    private func drawTreeShadow(context: inout GraphicsContext, tree: Tree, sample: CityPalette.Sample, z: CGFloat = 0.02) {
        let canopySize = 0.65 + tree.size * 0.6
        let plumpness = CGFloat(Self.voxelTreeCanopyCount(x: tree.x, y: tree.y))
        let sunSkew = (0.5 - sample.sunProgress) * 2 * sample.dayAmount
        let nightShrink = 1 - 0.45 * sample.night
        let shadowLean = 0.22 * nightShrink
        let shadowCenter = IsoProjection.project(
            tree.x + shadowLean * (1 - 0.7 * sunSkew),
            tree.y + shadowLean * (1 + 0.7 * sunSkew),
            z
        )
        let shadowR = canopySize * (2.0 + plumpness * 0.35) * nightShrink
        context.fill(
            Path(ellipseIn: CGRect(x: shadowCenter.x - shadowR, y: shadowCenter.y - shadowR * 0.5, width: shadowR * 2, height: shadowR)),
            with: .color(CalmCityStyle.ink.color.opacity(0.07 + 0.12 * sample.dayAmount))
        )
    }

    /// Wind clock for animated tree sheets; nil renders the settled frame.
    struct TreeWind {
        let date: Date
        let speed: Double
    }

    /// Every species draws at every band. At city and street zoom, pine and
    /// blossom trees play their wind-sway sheet (driven by `wind`, scaled
    /// by cluster load); everywhere else they use the static sprite or the
    /// procedural voxel tree, so no zoom level can drop a tree.
    private func drawTree(
        context: inout GraphicsContext,
        tree: Tree,
        sample: CityPalette.Sample,
        nightAttenuation: Double = 0.6,
        lollipop: Bool = false,
        band: ZoomBand = .province,
        wind: TreeWind? = nil,
        includeShadow: Bool = true
    ) {
        let species = Self.treeSpecies(for: tree, lollipop: lollipop)
        let canopySize = 0.65 + tree.size * 0.6
        if includeShadow { drawTreeShadow(context: &context, tree: tree, sample: sample) }
        if band != .province, let animKey = species.animatedKey, spriteAtlas.hasSprite(key: animKey) {
            let phase = Double(abs(stableByteHash("\(tree.x)-\(tree.y)-wind")) % 41) * 0.17
            if spriteAtlas.drawAnySprite(
                key: animKey,
                context: &context,
                at: IsoProjection.project(tree.x, tree.y, 0),
                time: wind?.date.timeIntervalSinceReferenceDate ?? 0,
                phaseOffset: phase,
                speedMultiplier: wind?.speed ?? 1,
                reduceMotion: reduceMotion || wind == nil,
                sample: sample,
                litFraction: 0.0,
                scaleMultiplier: species.isGiant ? 1.0 : max(0.65, canopySize / 2.75)
            ) {
                return
            }
        }
        let plumpness = CGFloat(Self.voxelTreeCanopyCount(x: tree.x, y: tree.y))
        let landmarkGrowth = max(0, tree.size - 3)
        let trunk: CGFloat = 0.12 + landmarkGrowth * 0.07
        let trunkHeight: CGFloat = 0.95 + landmarkGrowth * 0.22
        let sunSkew = (0.5 - sample.sunProgress) * 2 * sample.dayAmount
        let speciesKey = species.speciesKey
        let isGiant = species.isGiant
        let candidateTreeKeys = species.staticKeys
        if let treeKey = spriteAtlas.firstAvailableKey(candidateTreeKeys),
           spriteAtlas.drawStaticSprite(
               key: treeKey,
               context: &context,
               at: IsoProjection.project(tree.x, tree.y, 0),
               sample: sample,
               litFraction: 0.0,
               scaleMultiplier: isGiant ? 1.0 : max(0.65, canopySize / 2.75)
           ) {
            return
        }
        switch speciesKey {
        case 0...4:
            // Pine/spruce: three stacked triangles of decreasing width on a
            // short dark trunk, bottom tier darkest, with a faint paper
            // snow-dust facet on the top tier's sun-side slope by day.
            let pineTrunk = 0.14 + landmarkGrowth * 0.07
            let pineTrunkHeight = 0.8 + landmarkGrowth * 0.22
            outlinedVoxelBox(
                context: &context, x: tree.x - pineTrunk / 2, y: tree.y - pineTrunk / 2, w: pineTrunk, d: pineTrunk, h: pineTrunkHeight,
                top: nightColor(126, 92, 66, sample: sample, attenuation: nightAttenuation),
                se: nightColor(101, 72, 50, sample: sample, attenuation: nightAttenuation),
                sw: nightColor(84, 60, 42, sample: sample, attenuation: nightAttenuation),
                outlineWidth: 0.55
            )
            let trunkTip = IsoProjection.project(tree.x, tree.y, pineTrunkHeight)
            let tierHeight = canopySize * 0.9
            let tierStep = tierHeight - canopySize * 0.25
            let tierWidths: [CGFloat] = [2.2, 1.7, 1.2]
            let tierTones = [0.5, 0.3, 0.15]
            for tier in 0..<3 {
                let baseY = trunkTip.y - CGFloat(tier) * tierStep
                let halfW = canopySize * tierWidths[tier]
                var triangle = Path()
                triangle.move(to: CGPoint(x: trunkTip.x, y: baseY - tierHeight))
                triangle.addLine(to: CGPoint(x: trunkTip.x - halfW, y: baseY))
                triangle.addLine(to: CGPoint(x: trunkTip.x + halfW, y: baseY))
                triangle.closeSubpath()
                context.fill(
                    triangle,
                    with: .color(nightified(Self.mixed(CalmCityStyle.spruce, CalmCityStyle.leafDeep, tierTones[tier]), sample: sample, attenuation: nightAttenuation))
                )
            }
            if sample.dayAmount > 0.01 {
                let topBaseY = trunkTip.y - 2 * tierStep
                let topApexY = topBaseY - tierHeight
                let topHalfW = canopySize * 1.2
                // Sun side mirrors the contact-shadow lean direction below.
                let sunDirX = -(1 - 0.7 * sunSkew)
                var facet = Path()
                facet.move(to: CGPoint(x: trunkTip.x, y: topApexY))
                facet.addLine(to: CGPoint(x: trunkTip.x + sunDirX * topHalfW * 0.55, y: topApexY + tierHeight * 0.45))
                facet.addLine(to: CGPoint(x: trunkTip.x + sunDirX * topHalfW * 0.14, y: topApexY + tierHeight * 0.34))
                facet.closeSubpath()
                context.fill(
                    facet,
                    with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: nightAttenuation).opacity(0.18 * sample.dayAmount))
                )
            }
        case 5...7:
            // Poplar/cypress: a tall narrow column on a slim trunk, with a
            // paler stripe ellipse offset toward the sun.
            let poplarTrunk = 0.1 + landmarkGrowth * 0.07
            let poplarTrunkHeight = 0.8 + landmarkGrowth * 0.22
            outlinedVoxelBox(
                context: &context, x: tree.x - poplarTrunk / 2, y: tree.y - poplarTrunk / 2, w: poplarTrunk, d: poplarTrunk, h: poplarTrunkHeight,
                top: nightColor(126, 92, 66, sample: sample, attenuation: nightAttenuation),
                se: nightColor(101, 72, 50, sample: sample, attenuation: nightAttenuation),
                sw: nightColor(84, 60, 42, sample: sample, attenuation: nightAttenuation),
                outlineWidth: 0.55
            )
            let trunkTip = IsoProjection.project(tree.x, tree.y, poplarTrunkHeight)
            let halfW = canopySize * 0.55
            let halfH = canopySize * 1.6 * (0.9 + tree.size * 0.2)
            // The column bottom sits well under the trunk tip so the ellipse
            // visibly overlaps its stick and never floats.
            let columnBottom = IsoProjection.project(tree.x, tree.y, poplarTrunkHeight - 0.18)
            let center = CGPoint(x: trunkTip.x, y: columnBottom.y - halfH)
            let column = CGRect(x: center.x - halfW, y: center.y - halfH, width: halfW * 2, height: halfH * 2)
            context.fill(
                Path(ellipseIn: column),
                with: .color(nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.spruce, 0.4), sample: sample, attenuation: nightAttenuation))
            )
            let sunDirX = -(1 - 0.7 * sunSkew)
            let sunDirY = -(1 + 0.7 * sunSkew)
            let stripe = CGRect(
                x: center.x - halfW * 0.22 + sunDirX * halfW * 0.3,
                y: center.y - halfH * 0.9 + sunDirY * halfH * 0.1,
                width: halfW * 0.44,
                height: halfH * 1.8
            )
            context.fill(
                Path(ellipseIn: stripe),
                with: .color(nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.paper, 0.15), sample: sample, attenuation: nightAttenuation))
            )
        case 8...10:
            // Birch: smaller, paler round canopy on a paper-white trunk
            // carrying three tiny ink tick marks, alternating sides.
            outlinedVoxelBox(
                context: &context, x: tree.x - trunk / 2, y: tree.y - trunk / 2, w: trunk, d: trunk, h: trunkHeight,
                top: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.05), sample: sample, attenuation: nightAttenuation),
                se: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.14), sample: sample, attenuation: nightAttenuation),
                sw: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.22), sample: sample, attenuation: nightAttenuation),
                outlineWidth: 0.55
            )
            let tickInk = nightified(CalmCityStyle.ink, sample: sample, attenuation: nightAttenuation).opacity(0.55)
            // Heights sit on the visible part of every trunk size: the
            // canopy seat swallows the upper trunk, so the three dashes
            // live on the lower half where they stay readable.
            let tickFractions: [CGFloat] = [0.22, 0.36, 0.5]
            for (index, fraction) in tickFractions.enumerated() {
                let edge = IsoProjection.project(tree.x + trunk / 2, tree.y + trunk / 2, trunkHeight * fraction)
                let side: CGFloat = index.isMultiple(of: 2) ? -1 : 1
                context.fill(
                    Path(ellipseIn: CGRect(x: edge.x + side * 0.2 - 0.29, y: edge.y - 0.09, width: 0.58, height: 0.18)),
                    with: .color(tickInk)
                )
            }
            let trunkTip = IsoProjection.project(tree.x, tree.y, trunkHeight)
            let radius = canopySize * (2.4 + plumpness * 0.5) * 0.75
            // Seat matches the lollipop's 30%-radius overlap, but never less
            // than the trunk top diamond's drop plus margin, so even the
            // smallest pale canopy visibly swallows its stick (no floating).
            let seat = max(radius * 0.3, 2 * trunk * IsoProjection.fy + 0.35)
            let center = CGPoint(x: trunkTip.x, y: trunkTip.y - radius + seat)
            let bright = nightified(Self.mixed(CalmCityStyle.leaf, CalmCityStyle.paper, 0.35), sample: sample, attenuation: nightAttenuation)
            let deep = nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.paper, 0.35), sample: sample, attenuation: nightAttenuation)
            let canopyRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fill(
                Path(ellipseIn: canopyRect.offsetBy(dx: radius * 0.16, dy: radius * 0.18)),
                with: .color(deep)
            )
            context.fill(Path(ellipseIn: canopyRect), with: .color(bright))
            let dimple = CGRect(x: center.x - radius * 0.42, y: center.y - radius * 0.52, width: radius * 0.5, height: radius * 0.4)
            context.fill(Path(ellipseIn: dimple), with: .color(.white.opacity(0.16)))
        default:
            // Candy lollipop: a round canopy on a stubby trunk, with a
            // deterministic quarter blooming pink so plots read as playful
            // gardens.
            outlinedVoxelBox(
                context: &context, x: tree.x - trunk / 2, y: tree.y - trunk / 2, w: trunk, d: trunk, h: trunkHeight,
                top: nightColor(126, 92, 66, sample: sample), se: nightColor(101, 72, 50, sample: sample), sw: nightColor(84, 60, 42, sample: sample),
                outlineWidth: 0.55
            )
            let blooming = tree.size < 4
                && Int(UInt(bitPattern: Self.byteHash("\(tree.x)-\(tree.y)-blossom")) % 4) == 0
            let brightToken = blooming ? CalmCityStyle.blossom : CalmCityStyle.leaf
            let deepToken = blooming ? Self.mixed(CalmCityStyle.blossom, CalmCityStyle.ink, 0.22) : CalmCityStyle.leafDeep
            let radius = canopySize * (2.4 + plumpness * 0.5)
            // Anchor the canopy to the trunk tip: the ball's bottom overlaps
            // the trunk by ~30% of its radius, so the lollipop never floats
            // free of its stick regardless of size/plumpness combination.
            let trunkTip = IsoProjection.project(tree.x, tree.y, trunkHeight)
            let center = CGPoint(x: trunkTip.x, y: trunkTip.y - radius * 0.7)
            let bright = nightified(brightToken, sample: sample, attenuation: nightAttenuation)
            let deep = nightified(deepToken, sample: sample, attenuation: nightAttenuation)
            let canopyRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fill(
                Path(ellipseIn: canopyRect.offsetBy(dx: radius * 0.16, dy: radius * 0.18)),
                with: .color(deep)
            )
            context.fill(Path(ellipseIn: canopyRect), with: .color(bright))
            let dimple = CGRect(x: center.x - radius * 0.42, y: center.y - radius * 0.52, width: radius * 0.5, height: radius * 0.4)
            context.fill(Path(ellipseIn: dimple), with: .color(.white.opacity(0.16)))
        }
    }


    private func drawCrane(context: inout GraphicsContext, plot: CityPlot, phase: TimeInterval) {
        guard !plot.isCivic else { return }
        let x = plot.x + plot.w - 2, y = plot.y + 2, bob = reduceMotion ? 0 : CGFloat(sin(phase * 1.3)) * 0.4
        stroke(context: &context, [IsoProjection.project(x, y, 0.5), IsoProjection.project(x, y, 9)], color: Color(red: 0.85, green: 0.63, blue: 0.24), width: 1.5)
        stroke(context: &context, [IsoProjection.project(x - 4, y, 8.5), IsoProjection.project(x + 2, y, 8.5)], color: Color(red: 0.85, green: 0.63, blue: 0.24), width: 1.4)
        stroke(context: &context, [IsoProjection.project(x + 1, y, 8.5), IsoProjection.project(x + 1, y, 4 + bob)], color: .white.opacity(0.46), width: 0.7)
        let load = IsoProjection.project(x + 1, y, 3.5 + bob)
        context.fill(Path(CGRect(x: load.x - 2, y: load.y - 1, width: 4, height: 2)), with: .color(Color(red: 0.85, green: 0.63, blue: 0.24)))
    }

    private func drawClosedMarkers(context: inout GraphicsContext, plot: CityPlot) {
        let a = IsoProjection.project(plot.x + 0.5, plot.y + plot.d / 2, 1), b = IsoProjection.project(plot.x + plot.w - 0.5, plot.y + plot.d / 2, 1)
        stroke(context: &context, [a, b], color: Color(red: 0.89, green: 0.76, blue: 0.24), width: 2)
        for x in [plot.x + 1.5, plot.x + plot.w - 1.5] { let p = IsoProjection.project(x, plot.y + plot.d - 1, 1); context.fill(Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)), with: .color(Color(red: 0.88, green: 0.54, blue: 0.24))) }
    }


    private func drawHeadlightCone(context: inout GraphicsContext, at world: (CGFloat, CGFloat), alongX: Bool, cone: CityRenderPolicies.HeadlightCone) {
        let forward: (CGFloat, CGFloat) = alongX ? (cone.length, 0) : (0, cone.length)
        let lateral: (CGFloat, CGFloat) = alongX ? (0, cone.length * 0.36) : (cone.length * 0.36, 0)
        let coneColor = Color(red: 1, green: 0.86, blue: 0.48)
        if spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0 {
            let bands: [(f0: CGFloat, f1: CGFloat, w0: CGFloat, w1: CGFloat, alphaScale: Double)] = [
                (0.05, 0.38, 0.16, 0.42, 1.0),
                (0.38, 0.72, 0.46, 0.74, 0.68),
                (0.72, 1.00, 0.78, 1.00, 0.38),
            ]
            for band in bands {
                let pts = [
                    IsoProjection.project(world.0 + forward.0 * band.f0 + lateral.0 * band.w0, world.1 + forward.1 * band.f0 + lateral.1 * band.w0, 0.08),
                    IsoProjection.project(world.0 + forward.0 * band.f1 + lateral.0 * band.w1, world.1 + forward.1 * band.f1 + lateral.1 * band.w1, 0.08),
                    IsoProjection.project(world.0 + forward.0 * band.f1 - lateral.0 * band.w1, world.1 + forward.1 * band.f1 - lateral.1 * band.w1, 0.08),
                    IsoProjection.project(world.0 + forward.0 * band.f0 - lateral.0 * band.w0, world.1 + forward.1 * band.f0 - lateral.1 * band.w0, 0.08),
                ]
                fill(context: &context, pts, color: coneColor.opacity(cone.alpha * band.alphaScale))
            }
            return
        }
        let points = [
            IsoProjection.project(world.0, world.1, 0.08),
            IsoProjection.project(world.0 + forward.0 + lateral.0, world.1 + forward.1 + lateral.1, 0.08),
            IsoProjection.project(world.0 + forward.0 - lateral.0, world.1 + forward.1 - lateral.1, 0.08),
        ]
        fill(context: &context, points, color: coneColor.opacity(cone.alpha))
    }


    /// One car silhouette, split off the car hash into calm sedans, marigold
    /// taxis with a roof sign, and two-tone delivery vans. `desaturate`
    /// pulls curb-parked bodies toward paper so moving traffic keeps the
    /// brighter job-driven colors; wheels and ground shadow stay identical
    /// across kinds.
    private func drawCar(
        context: inout GraphicsContext,
        at world: (CGFloat, CGFloat),
        alongX: Bool,
        colorToken: RGB,
        sample: CityPalette.Sample,
        kind: CarKind = .sedan,
        bodyToken: RGB? = nil,
        desaturate: Double = 0
    ) {
        let center = CGPoint(x: world.0, y: world.1)
        let carScale = CityActorFootprints.carScale
        let bodyRGB = bodyToken.map { desaturate > 0 ? Self.mixed($0, CalmCityStyle.paper, desaturate) : $0 }
        let bodyTokenResolved: RGB
        switch kind {
        case .sedan, .van:
            bodyTokenResolved = bodyRGB ?? colorToken
        case .taxi:
            bodyTokenResolved = Self.mixed(Self.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, 0.05), CalmCityStyle.paper, desaturate)
        }
        // Bodies join the nocturne; only lamps and headlight cones stay emissive.
        let bodyColor = nightified(bodyTokenResolved, sample: sample, attenuation: 0.85).opacity(0.98)
        let glassToken = kind == .taxi ? Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.3) : CalmCityStyle.water
        let glass = nightified(glassToken, sample: sample, attenuation: 0.7)
        let ink = nightified(CalmCityStyle.ink, sample: sample).opacity(0.92)

        let ground = IsoProjection.project(world.0, world.1, 0.02)
        context.fill(
            Path(ellipseIn: CGRect(x: ground.x - 8.5 * carScale, y: ground.y - 1.6 * carScale, width: 17 * carScale, height: 4.4 * carScale)),
            with: .color(Color.black.opacity(0.22))
        )

        let kindName: String
        switch kind {
        case .sedan: kindName = "sedan"
        case .taxi: kindName = "taxi"
        case .van: kindName = "van"
        }
        if let carKey = spriteAtlas.firstAvailableKey(["vehicle.\(kindName)", "vehicle.sedan"]),
           spriteAtlas.drawAnySprite(
               key: carKey,
               context: &context,
               at: IsoProjection.project(world.0, world.1, 0),
               headingRadians: alongX ? (Double.pi / 4) : (3 * Double.pi / 4),
               flipX: !alongX,
               sample: sample,
               litFraction: sample.night > 0.2 ? 1.0 : 0.25,
               opacity: desaturate > 0 ? 0.90 : 1.0,
               accentColor: bodyColor
           ) {
            return
        }

        for wheel in CityActorFootprints.carVisibleWheelCenters(center: center, alongX: alongX) {
            let point = IsoProjection.project(wheel.x, wheel.y, 0.22 * carScale)
            let tire = CGRect(x: point.x - 1.7 * carScale, y: point.y - 1.9 * carScale, width: 3.4 * carScale, height: 3.8 * carScale)
            context.fill(Path(ellipseIn: tire), with: .color(ink))
            context.fill(
                Path(ellipseIn: tire.insetBy(dx: 1.05 * carScale, dy: 1.2 * carScale)),
                with: .color(Color(red: 0.58, green: 0.63, blue: 0.68).opacity(0.95))
            )
        }

        let body = CityActorFootprints.carBody(center: center, alongX: alongX)
        drawExtrudedFootprint(
            context: &context,
            vertices: body,
            lowerZ: 0.14 * carScale,
            upperZ: 0.70 * carScale,
            top: bodyColor,
            right: bodyColor.opacity(0.78),
            left: bodyColor.opacity(0.62),
            rimWidth: 0.50
        )

        switch kind {
        case .sedan, .taxi:
            let cabin = CityActorFootprints.carCabin(center: center, alongX: alongX)
            drawExtrudedFootprint(
                context: &context,
                vertices: cabin,
                lowerZ: 0.70 * carScale,
                upperZ: 1.12 * carScale,
                top: bodyColor,
                right: glass.opacity(0.92),
                left: glass.opacity(0.78),
                rimWidth: 0.45
            )

            let cabinSolid = CityExtrudedFootprint(vertices: cabin, lowerZ: 0.70 * carScale, upperZ: 1.12 * carScale)
            for side in cabinSolid.visibleSides {
                guard side.points.count == 4 else { continue }
                let dividerTop = CGPoint(
                    x: (side.points[0].x + side.points[3].x) * 0.5,
                    y: (side.points[0].y + side.points[3].y) * 0.5
                )
                let dividerBottom = CGPoint(
                    x: (side.points[1].x + side.points[2].x) * 0.5,
                    y: (side.points[1].y + side.points[2].y) * 0.5
                )
                stroke(context: &context, [dividerTop, dividerBottom], color: ink.opacity(0.72), width: 0.65)
            }

            if kind == .taxi {
                // Tiny paper roof sign with an ink dot, centered on the cabin top.
                let signLength: CGFloat = 0.3 * carScale
                let signWidth: CGFloat = 0.18 * carScale
                box(
                    context: &context,
                    x: world.0 - (alongX ? signLength : signWidth) / 2,
                    y: world.1 - (alongX ? signWidth : signLength) / 2,
                    w: alongX ? signLength : signWidth,
                    d: alongX ? signWidth : signLength,
                    h: (1.12 + 0.12) * carScale,
                    z0: 1.12 * carScale,
                    top: nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.75),
                    se: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.10), sample: sample, attenuation: 0.75),
                    sw: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.18), sample: sample, attenuation: 0.75)
                )
                let signTop = IsoProjection.project(world.0, world.1, (1.12 + 0.13) * carScale)
                context.fill(
                    Path(ellipseIn: CGRect(x: signTop.x - 0.6 * carScale, y: signTop.y - 0.35 * carScale, width: 1.2 * carScale, height: 0.7 * carScale)),
                    with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.6))
                )
            }
        case .van:
            // Boxy cargo over the rear 60% of the body footprint; the cab
            // keeps the body color with one windshield band up front and no
            // glass divider.
            let heading = CGVector(dx: alongX ? 1 : 0, dy: alongX ? 0 : 1)
            let cargo = CityActorFootprints.orientedRectangle(
                center: CGPoint(x: center.x - heading.dx * 0.46 * carScale, y: center.y - heading.dy * 0.46 * carScale),
                heading: heading,
                length: 1.38 * carScale,
                width: 0.96 * carScale
            )
            let cargoColor = nightified(bodyRGB.map { Self.mixed(CalmCityStyle.paper, $0, 0.55) } ?? CalmCityStyle.paper, sample: sample, attenuation: 0.85)
            drawExtrudedFootprint(
                context: &context,
                vertices: cargo,
                lowerZ: 0.70 * carScale,
                upperZ: 1.35 * carScale,
                top: cargoColor,
                right: cargoColor.opacity(0.78),
                left: cargoColor.opacity(0.62),
                rimWidth: 0.45
            )
            let cab = CityActorFootprints.orientedRectangle(
                center: CGPoint(x: center.x + heading.dx * 0.60 * carScale, y: center.y + heading.dy * 0.60 * carScale),
                heading: heading,
                length: 0.70 * carScale,
                width: 0.68 * carScale
            )
            drawExtrudedFootprint(
                context: &context,
                vertices: cab,
                lowerZ: 0.70 * carScale,
                upperZ: 1.35 * carScale,
                top: bodyColor,
                right: bodyColor.opacity(0.78),
                left: bodyColor.opacity(0.62),
                rimWidth: 0.45
            )
            let face = CGPoint(x: center.x + heading.dx * 0.96 * carScale, y: center.y + heading.dy * 0.96 * carScale)
            let side = CGVector(dx: -heading.dy * 0.28 * carScale, dy: heading.dx * 0.28 * carScale)
            fill(
                context: &context,
                [
                    IsoProjection.project(face.x + side.dx, face.y + side.dy, 0.94 * carScale),
                    IsoProjection.project(face.x - side.dx, face.y - side.dy, 0.94 * carScale),
                    IsoProjection.project(face.x - side.dx, face.y - side.dy, 1.24 * carScale),
                    IsoProjection.project(face.x + side.dx, face.y + side.dy, 1.24 * carScale),
                ],
                color: glass.opacity(0.85)
            )
        }

        let length: CGFloat = 2.30 * carScale
        let width: CGFloat = 1.0 * carScale
        let front = alongX
            ? (x: world.0 + length / 2 + 0.03, y: world.1)
            : (x: world.0, y: world.1 + length / 2 + 0.03)
        let rear = alongX
            ? (x: world.0 - length / 2 - 0.03, y: world.1)
            : (x: world.0, y: world.1 - length / 2 - 0.03)
        let lateral: (CGFloat, CGFloat) = alongX
            ? (0, width * 0.28)
            : (width * 0.28, 0)
        for multiplier: CGFloat in [-1, 1] {
            drawCarLamp(
                context: &context,
                at: (front.x + lateral.0 * multiplier, front.y + lateral.1 * multiplier),
                sideFace: alongX,
                color: Color(red: 1, green: 0.88, blue: 0.55)
            )
            drawCarLamp(
                context: &context,
                at: (rear.x + lateral.0 * multiplier, rear.y + lateral.1 * multiplier),
                sideFace: alongX,
                color: Color(red: 1, green: 0.30, blue: 0.20)
            )
        }
    }

    /// Vehicle silhouette keyed off the stable car hash: roughly 60% calm
    /// sedans, 20% taxis, 20% delivery vans.
    private enum CarKind: Equatable {
        case sedan
        case taxi
        case van
    }

    /// The `carColor(for:)` palette restated as 0...255 RGB tokens so van
    /// two-tone and curb desaturation mixes stay in token space.
    private static let carBodyTokens: [RGB] = [
        RGB(r: 63.75, g: 224.4, b: 234.6),
        RGB(r: 255, g: 79.05, b: 160.65),
        RGB(r: 255, g: 209.1, b: 63.75),
        RGB(r: 234.6, g: 239.7, b: 249.9),
        RGB(r: 76.5, g: 132.6, b: 242.25),
    ]

    /// Hash % 10 split: 0-5 sedan, 6-7 taxi, 8-9 van.
    private static func carKind(forHash hash: Int) -> CarKind {
        switch (hash & Int.max) % 10 {
        case 0...5: return .sedan
        case 6...7: return .taxi
        default: return .van
        }
    }


    /// Street endpoints, corners, and axis crossings — the spots curb
    /// parking must yield to.

    private func drawExtrudedFootprint(
        context: inout GraphicsContext,
        vertices: [CGPoint],
        lowerZ: CGFloat,
        upperZ: CGFloat,
        top: Color,
        right: Color,
        left: Color,
        rimWidth: CGFloat = 0
    ) {
        let solid = CityExtrudedFootprint(
            vertices: vertices,
            lowerZ: lowerZ,
            upperZ: upperZ
        )
        fill(context: &context, solid.projectedTop, color: top)
        for side in solid.visibleSides {
            fill(
                context: &context,
                side.points,
                color: side.shade == .right ? right : left
            )
        }
        if rimWidth > 0, let first = solid.projectedTop.first {
            stroke(
                context: &context,
                solid.projectedTop + [first],
                color: .white.opacity(0.16),
                width: rimWidth
            )
        }
    }

    private func drawCarLamp(context: inout GraphicsContext, at world: (CGFloat, CGFloat), sideFace: Bool, color: Color) {
        let lampScale = CityActorFootprints.carScale
        let point = IsoProjection.project(world.0, world.1, 0.42 * lampScale)
        var lamp = Path()
        Self.addFacadeCell(&lamp, center: point, halfW: 0.22 * lampScale, halfH: 0.22 * lampScale, sideFace: sideFace)
        context.fill(lamp, with: .color(color))
    }

    private func drawOutlinedVoxelBox(
        context: inout GraphicsContext,
        x: CGFloat,
        y: CGFloat,
        w: CGFloat,
        d: CGFloat,
        h: CGFloat,
        z0: CGFloat = 0,
        top: Color,
        se: Color,
        sw: Color,
        ink: Color
    ) {
        let a = IsoProjection.project(x, y, z0 + h)
        let b = IsoProjection.project(x + w, y, z0 + h)
        let c = IsoProjection.project(x + w, y + d, z0 + h)
        let e = IsoProjection.project(x, y + d, z0 + h)
        let b0 = IsoProjection.project(x + w, y, z0)
        let c0 = IsoProjection.project(x + w, y + d, z0)
        let e0 = IsoProjection.project(x, y + d, z0)
        for (face, color) in [
            ([a, b, c, e], top),
            ([b, b0, c0, c], se),
            ([e, c, c0, e0], sw),
        ] {
            fill(context: &context, face, color: color)
            stroke(context: &context, face + [face[0]], color: ink, width: 0.7)
        }
    }

    private func drawOutlinedVoxelBox(
        context: inout GraphicsContext,
        at point: CGPoint,
        w: CGFloat,
        d: CGFloat,
        h: CGFloat,
        z0: CGFloat,
        top: Color,
        se: Color,
        sw: Color,
        ink: Color,
        outlineWidth: CGFloat = 0.9
    ) {
        let origin = IsoProjection.project(0, 0)
        let xEnd = IsoProjection.project(w / 2, 0)
        let yEnd = IsoProjection.project(0, d / 2)
        let zEnd = IsoProjection.project(0, 0, z0)
        let hEnd = IsoProjection.project(0, 0, h)
        let xAxis = CGSize(width: xEnd.x - origin.x, height: xEnd.y - origin.y)
        let yAxis = CGSize(width: yEnd.x - origin.x, height: yEnd.y - origin.y)
        let zAxis = CGSize(width: zEnd.x - origin.x, height: zEnd.y - origin.y)
        let hAxis = CGSize(width: hEnd.x - origin.x, height: hEnd.y - origin.y)
        let base = CGPoint(x: point.x - xAxis.width - yAxis.width, y: point.y - xAxis.height - yAxis.height)
        let a = CGPoint(x: base.x + zAxis.width + hAxis.width, y: base.y + zAxis.height + hAxis.height)
        let b = CGPoint(x: a.x + xAxis.width * 2, y: a.y + xAxis.height * 2)
        let c = CGPoint(x: b.x + yAxis.width * 2, y: b.y + yAxis.height * 2)
        let e = CGPoint(x: a.x + yAxis.width * 2, y: a.y + yAxis.height * 2)
        let b0 = CGPoint(x: base.x + zAxis.width + xAxis.width * 2, y: base.y + zAxis.height + xAxis.height * 2)
        let c0 = CGPoint(x: b0.x + yAxis.width * 2, y: b0.y + yAxis.height * 2)
        let e0 = CGPoint(x: base.x + zAxis.width + yAxis.width * 2, y: base.y + zAxis.height + yAxis.height * 2)
        for (face, color) in [
            ([a, b, c, e], top),
            ([b, b0, c0, c], se),
            ([e, c, c0, e0], sw),
        ] {
            fill(context: &context, face, color: color)
        }
        stroke(context: &context, [a, b, c, e, a], color: .white.opacity(0.16), width: outlineWidth)
    }

    /// Appends a parallelogram lying in a building facade plane: `sideFace` selects the
    /// x-constant (northeast/southeast-right) face shear; otherwise the y-constant front face.
    static func addFacadeCell(_ path: inout Path, center p: CGPoint, halfW: CGFloat, halfH: CGFloat, sideFace: Bool) {
        let shear = halfW * IsoProjection.fy / IsoProjection.s * (sideFace ? -1 : 1)
        path.move(to: CGPoint(x: p.x - halfW, y: p.y - shear - halfH))
        path.addLine(to: CGPoint(x: p.x + halfW, y: p.y + shear - halfH))
        path.addLine(to: CGPoint(x: p.x + halfW, y: p.y + shear + halfH))
        path.addLine(to: CGPoint(x: p.x - halfW, y: p.y - shear + halfH))
        path.closeSubpath()
    }


    private static let actorSpriteKeys = [
        "actor.researcher.walk",
        "actor.own.walk",
        "actor.agent.walk",
        "actor.worker.work",
    ]

    static func humanSpriteBounds(at point: CGPoint, spriteAtlas: CitySpriteAtlas = .shared) -> CGRect {
        if spriteAtlas.firstAvailableKey(actorSpriteKeys) != nil {
            return CGRect(x: point.x - 4.2, y: point.y - 10.8, width: 8.4, height: 11.4)
        }
        return CGRect(x: point.x - 1.6, y: point.y - 4.1, width: 3.2, height: 4.7)
    }



    static func residentActionState(
        plot: CityPlot,
        index: Int,
        date: Date,
        isCelebrating: Bool = false,
        reduceMotion: Bool = false
    ) -> ActorActionState {
        if isCelebrating { return .cheer }
        if plot.mode == .vacant {
            let sitRoll = abs(byteHash("\(plot.id)-vacant-sit-\(index)")) % 2 == 0
            return sitRoll ? .sit : .idle
        }
        guard !reduceMotion else { return .work }
        let period = 14.0
        let seed = Double(abs(byteHash("\(plot.id)-resident-\(index)")) % 97) / 97.0
        let raw = (date.timeIntervalSinceReferenceDate / period) + seed
        let norm = raw - floor(raw)
        if norm < 0.65 { return .work }
        if norm < 0.82 { return .idle }
        return .walk
    }

    /// Leisure vignettes - picnics, kites, dog walks, ball games, gardening -
    /// one deterministic scene per plot apron so districts feel lived-in even
    /// between jobs. Motion derives only from the frame date.
    private func drawActivities(
        context: inout GraphicsContext,
        plot: CityPlot,
        scene: CityWhimsy.ActivityScene,
        date: Date,
        sample: CityPalette.Sample,
        band: ZoomBand,
        lod: CityDetailLevel,
        windAllocation: Double = 0.5,
        corgiJoyful: Bool = false,
        hoverPoint: CGPoint? = nil,
        camera: CityCamera? = nil
    ) {
        guard plot.mode != .closed else { return }
        let opacity = Self.dynamicActorOpacity(lod: lod)
        guard opacity > 0 else { return }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        switch scene.kind {
        case .picnic:
            drawPicnic(
                context: &context,
                scene: scene,
                plotID: plot.id,
                date: date,
                sample: sample,
                opacity: opacity,
                windAllocation: windAllocation,
                corgiJoyful: corgiJoyful,
                hoverPoint: hoverPoint,
                camera: camera
            )
        case .kite:
            drawKite(
                context: &context,
                scene: scene,
                plotID: plot.id,
                time: time,
                date: date,
                sample: sample,
                opacity: opacity,
                windAllocation: windAllocation
            )
        case .dogWalk:
            drawDogWalk(
                context: &context,
                scene: scene,
                plotID: plot.id,
                time: time,
                date: date,
                sample: sample,
                opacity: opacity,
                windAllocation: windAllocation,
                corgiJoyful: corgiJoyful
            )
        case .ballGame:
            drawBallGame(context: &context, scene: scene, plotID: plot.id, time: time, date: date, sample: sample, opacity: opacity)
        case .gardening:
            drawGardening(context: &context, scene: scene, plotID: plot.id, date: date, sample: sample, opacity: opacity)
        }
    }

    static func activityCorgiWorldPoint(
        scene: CityWhimsy.ActivityScene,
        plotID: String,
        time: TimeInterval,
        z: CGFloat = 0.05
    ) -> CGPoint? {
        switch scene.kind {
        case .picnic:
            return IsoProjection.project(scene.x + 0.35, scene.y + 1.55, z)
        case .dogWalk:
            let angle = time * 0.45 + Double(Self.stableByteHash("\(plotID)-dog") % 13)
            let wx = scene.x + CGFloat(cos(angle)) * 1.1
            let wy = scene.y + CGFloat(sin(angle)) * 0.7
            let dogX = wx + CGFloat(cos(angle + 0.9))
            let dogY = wy + CGFloat(sin(angle + 0.9)) * 0.7
            return IsoProjection.project(dogX, dogY, z)
        default:
            return nil
        }
    }

    private func drawPicnic(
        context: inout GraphicsContext,
        scene: CityWhimsy.ActivityScene,
        plotID: String,
        date: Date,
        sample: CityPalette.Sample,
        opacity: Double,
        windAllocation: Double = 0.5,
        corgiJoyful: Bool = false,
        hoverPoint: CGPoint? = nil,
        camera: CityCamera? = nil
    ) {
        if let blanketKey = spriteAtlas.firstAvailableKey(["prop.picnic.blanket"]),
           spriteAtlas.drawStaticSprite(
               key: blanketKey,
               context: &context,
               at: IsoProjection.project(scene.x, scene.y, scene.z + 0.02),
               sample: sample,
               litFraction: 0.0,
               opacity: opacity
           ) {
            let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            let sitSeed = abs(Self.byteHash("\(plotID)-picnic-emote"))
            let shirts = Self.pairedShirts(plotID: plotID)
            let sitterOffsets: [(dx: CGFloat, dy: CGFloat, faceX: CGFloat, label: String)] = [
                (-1.15, 1.15, 1, "w"),
                (1.15, -1.15, -1, "e"),
            ]
            for (idx, sitter) in sitterOffsets.enumerated() {
                let p = IsoProjection.project(scene.x + sitter.dx, scene.y + sitter.dy, scene.z + 0.05)
                let screenP = camera?.apply(p) ?? p
                let nearPointer = hoverPoint.map { hypot($0.x - screenP.x, $0.y - screenP.y) <= 24.0 } ?? false
                let heading = nearPointer
                    ? CGSize(width: (hoverPoint?.x ?? screenP.x) - screenP.x, height: 0)
                    : CGSize(width: sitter.faceX, height: 0)
                let action: ActorActionState = nearPointer ? .cheer : .sit
                let periodicSlot = !reduceMotion && ((Int(floor(t / 4.5)) + sitSeed + idx) % 6 == 0)
                let emote: String? = nearPointer ? "emote.heart" : (periodicSlot ? (idx == 0 ? "emote.coffee" : "emote.heart") : nil)
                drawBlob(
                    context: &context,
                    at: p,
                    key: "\(plotID)-picnic-\(sitter.label)",
                    heading: heading,
                    date: date,
                    sample: sample,
                    opacity: opacity,
                    shirtColor: idx == 0 ? shirts.0 : shirts.1,
                    action: action,
                    emoteKey: emote
                )
            }
            if let corgiKey = spriteAtlas.firstAvailableKey(["prop.corgi.anim"]) {
                // A clicked corgi leaps: two quick hops off the blanket.
                let leap = corgiJoyful && !reduceMotion ? 0.55 * CGFloat(abs(sin(t * 7.5))) : 0
                let corgiPt = IsoProjection.project(scene.x + 0.35, scene.y + 1.55, scene.z + 0.05 + leap)
                let corgiScreen = camera?.apply(corgiPt) ?? corgiPt
                let nearCorgi = hoverPoint.map { hypot($0.x - corgiScreen.x, $0.y - corgiScreen.y) <= 24.0 } ?? false
                let excited = corgiJoyful || nearCorgi
                let corgiPhase = Double(sitSeed % 23) * 0.25
                _ = spriteAtlas.drawAnySprite(
                    key: corgiKey,
                    context: &context,
                    at: corgiPt,
                    flipX: true,
                    time: date.timeIntervalSinceReferenceDate,
                    phaseOffset: corgiPhase,
                    speedMultiplier: excited ? 2.0 : 1.0,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: 0.0,
                    opacity: opacity
                )
                let periodicHeart = !reduceMotion && ((Int(floor(t / 5.5)) + sitSeed) % 5 == 0)
                if excited || periodicHeart {
                    drawEmoteBubble(
                        key: "emote.heart",
                        context: &context,
                        at: corgiPt,
                        aboveWorldHeight: 1.25,
                        date: date,
                        sample: sample,
                        opacity: opacity,
                        phaseSeed: corgiPhase
                    )
                }
            }
            if let kiteKey = spriteAtlas.firstAvailableKey(["prop.kite.anim"]) {
                let windSpeed = 0.65 + 1.6 * windAllocation
                let stakePt = IsoProjection.project(scene.x + 1.25, scene.y - 0.25, scene.z + 0.02)
                context.fill(
                    Path(CGRect(x: stakePt.x - 0.9, y: stakePt.y - 3.0, width: 1.8, height: 3.4)),
                    with: .color(nightColor(124, 86, 52, sample: sample).opacity(opacity))
                )
                let kSeed = Double(abs(Self.byteHash("\(plotID)-kite")) % 19)
                let sway = CGFloat(sin(t * 1.35 * windSpeed + kSeed)) * 0.45
                // Joy launches the kite higher and into a wider figure-eight.
                let bob = 3.05 + (corgiJoyful ? 1.6 : 0) + (corgiJoyful ? 0.7 : 0.32) * CGFloat(sin(t * 2.1 * windSpeed + kSeed))
                let kitePt = IsoProjection.project(scene.x + 1.85 + sway, scene.y - 0.75, scene.z + bob)
                var tether = Path()
                tether.move(to: CGPoint(x: stakePt.x, y: stakePt.y - 2.6))
                tether.addLine(to: CGPoint(x: kitePt.x - 1.1, y: kitePt.y - 3.5))
                context.stroke(tether, with: .color(Self.outlineInk.opacity(0.65 * opacity)), lineWidth: 1.0)
                _ = spriteAtlas.drawAnySprite(
                    key: kiteKey,
                    context: &context,
                    at: kitePt,
                    time: date.timeIntervalSinceReferenceDate,
                    phaseOffset: kSeed * 0.25,
                    speedMultiplier: windSpeed,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: 0.0,
                    opacity: opacity
                )
            }
            return
        }
        let corners = [(-1.4, -1.0), (1.4, -1.0), (1.4, 1.0), (-1.4, 1.0)].map {
            IsoProjection.project(scene.x + CGFloat($0.0), scene.y + CGFloat($0.1), scene.z + 0.02)
        }
        var blanket = Path()
        blanket.addLines(corners)
        blanket.closeSubpath()
        context.fill(blanket, with: .color(Color(red: 1, green: 0.62, blue: 0.66).opacity(0.9 * opacity)))
        context.stroke(blanket, with: .color(Self.outlineInk.opacity(0.7 * opacity)), lineWidth: 0.7)
        let basket = IsoProjection.project(scene.x, scene.y, scene.z + 0.18)
        context.fill(
            Path(ellipseIn: CGRect(x: basket.x - 1.1, y: basket.y - 0.85, width: 2.2, height: 1.7)),
            with: .color(Color(red: 0.72, green: 0.42, blue: 0.18).opacity(opacity))
        )
        for side: CGFloat in [-1.35, 1.35] {
            let p = IsoProjection.project(scene.x + side, scene.y, scene.z + 0.05)
            let shirts = Self.pairedShirts(plotID: plotID)
            drawBlob(context: &context, at: p, key: "\(plotID)-picnic-\(side > 0 ? "e" : "w")", heading: CGSize(width: -side, height: 0), date: date, sample: sample, opacity: opacity, shirtColor: side > 0 ? shirts.1 : shirts.0, action: .sit)
        }
    }

    private func drawKite(
        context: inout GraphicsContext,
        scene: CityWhimsy.ActivityScene,
        plotID: String,
        time: TimeInterval,
        date: Date,
        sample: CityPalette.Sample,
        opacity: Double,
        windAllocation: Double = 0.5
    ) {
        let anchor = IsoProjection.project(scene.x, scene.y, scene.z + 0.05)
        let windSpeed = 0.65 + 1.6 * windAllocation
        let seed = Double(abs(Self.byteHash("\(plotID)-kite")) % 7)
        let gust = !reduceMotion && sin(time * 0.9 + seed) > 0.75
        drawBlob(
            context: &context,
            at: anchor,
            key: "\(plotID)-kite-flyer",
            heading: CGSize(width: 1, height: 0),
            date: date,
            sample: sample,
            opacity: opacity,
            action: gust ? .cheer : .idle
        )
        let sway = CGFloat(sin(time * 0.8 * windSpeed + seed)) * 1.1
        let lift = 4.6 + 0.4 * CGFloat(sin(time * 1.7 * windSpeed + seed))
        let tip = IsoProjection.project(scene.x + 1.6 + sway, scene.y - 0.6, scene.z + lift)
        let kiteKey = spriteAtlas.firstAvailableKey(["prop.kite.anim"])
        var string = Path()
        string.move(to: CGPoint(x: anchor.x, y: anchor.y - 4.4))
        string.addLine(to: kiteKey != nil ? CGPoint(x: tip.x - 1.1, y: tip.y - 3.5) : CGPoint(x: tip.x, y: tip.y + 1.8))
        context.stroke(string, with: .color(Self.outlineInk.opacity(0.45 * opacity)), lineWidth: 1.0)
        if let kiteKey,
           spriteAtlas.drawAnySprite(
               key: kiteKey,
               context: &context,
               at: tip,
               time: date.timeIntervalSinceReferenceDate,
               phaseOffset: seed * 0.3,
               speedMultiplier: windSpeed,
               reduceMotion: reduceMotion,
               sample: sample,
               litFraction: 0.0,
               opacity: opacity
           ) {
            return
        }
        var kite = Path()
        kite.move(to: CGPoint(x: tip.x, y: tip.y - 3.4))
        kite.addLine(to: CGPoint(x: tip.x + 2.4, y: tip.y))
        kite.addLine(to: CGPoint(x: tip.x, y: tip.y + 3.4))
        kite.addLine(to: CGPoint(x: tip.x - 2.4, y: tip.y))
        kite.closeSubpath()
        context.fill(kite, with: .color(Color(red: 1, green: 0.55, blue: 0.20).opacity(opacity)))
        context.stroke(kite, with: .color(Self.outlineInk.opacity(0.8 * opacity)), lineWidth: 0.7)
    }

    private func drawDogWalk(
        context: inout GraphicsContext,
        scene: CityWhimsy.ActivityScene,
        plotID: String,
        time: TimeInterval,
        date: Date,
        sample: CityPalette.Sample,
        opacity: Double,
        windAllocation: Double = 0.5,
        corgiJoyful: Bool = false
    ) {
        let angle = time * 0.45 + Double(stableByteHash("\(plotID)-dog") % 13)
        let wx = scene.x + CGFloat(cos(angle)) * 1.1
        let wy = scene.y + CGFloat(sin(angle)) * 0.7
        let walker = IsoProjection.project(wx, wy, scene.z + 0.05)
        let dogX = wx + CGFloat(cos(angle + 0.9))
        let dogY = wy + CGFloat(sin(angle + 0.9)) * 0.7
        let dog = IsoProjection.project(dogX, dogY, scene.z + 0.05)
        let prevDog = IsoProjection.project(
            wx + CGFloat(cos(angle + 0.75)),
            wy + CGFloat(sin(angle + 0.75)) * 0.7,
            scene.z + 0.05
        )
        var leash = Path()
        leash.move(to: CGPoint(x: walker.x, y: walker.y - 2.2))
        leash.addLine(to: CGPoint(x: dog.x, y: dog.y - 0.8))
        context.stroke(leash, with: .color(Self.outlineInk.opacity(0.4 * opacity)), lineWidth: 0.5)
        drawBlob(
            context: &context,
            at: walker,
            key: "\(plotID)-dog-walker",
            heading: CGSize(width: dog.x - walker.x, height: dog.y - walker.y),
            date: date,
            sample: sample,
            opacity: opacity,
            action: .walk,
            speedMultiplier: 0.85 + 0.5 * windAllocation
        )
        if let corgiKey = spriteAtlas.firstAvailableKey(["prop.corgi.anim"]),
           spriteAtlas.drawAnySprite(
               key: corgiKey,
               context: &context,
               at: dog,
               flipX: dog.x < prevDog.x,
               time: date.timeIntervalSinceReferenceDate,
               phaseOffset: Double(abs(Self.byteHash(plotID)) % 17) * 0.2,
               speedMultiplier: corgiJoyful ? 2.0 : 1.15,
               reduceMotion: reduceMotion,
               sample: sample,
               litFraction: 0.0,
               opacity: opacity
           ) {
            if corgiJoyful {
                drawEmoteBubble(
                    key: "emote.heart",
                    context: &context,
                    at: dog,
                    aboveWorldHeight: 1.25,
                    date: date,
                    sample: sample,
                    opacity: opacity
                )
            }
            return
        }
        drawOutlinedVoxelBox(
            context: &context,
            at: dog,
            w: 0.7,
            d: 0.45,
            h: 0.42,
            z0: scene.z + 0.02,
            top: Color(red: 0.72, green: 0.5, blue: 0.28).opacity(opacity),
            se: Color(red: 0.6, green: 0.4, blue: 0.2).opacity(opacity),
            sw: Color(red: 0.52, green: 0.34, blue: 0.16).opacity(opacity),
            ink: Self.outlineInk.opacity(0.8 * opacity),
            outlineWidth: 0.6
        )
    }

    private func drawBallGame(context: inout GraphicsContext, scene: CityWhimsy.ActivityScene, plotID: String, time: TimeInterval, date: Date, sample: CityPalette.Sample, opacity: Double) {
        let west = IsoProjection.project(scene.x - 1.9, scene.y, scene.z + 0.05)
        let east = IsoProjection.project(scene.x + 1.9, scene.y, scene.z + 0.05)
        let cycle = CityWhimsy.positiveRemainder(time * 0.55, 1)
        let shuttle = reduceMotion ? 0.5 : CGFloat(cycle < 0.5 ? cycle * 2 : (1 - cycle) * 2)
        let westAction: ActorActionState = (!reduceMotion && shuttle < 0.18) ? .cheer : .idle
        let eastAction: ActorActionState = (!reduceMotion && shuttle > 0.82) ? .cheer : .idle
        let shirts = Self.pairedShirts(plotID: plotID)
        drawBlob(context: &context, at: west, key: "\(plotID)-ball-w", heading: CGSize(width: east.x - west.x, height: east.y - west.y), date: date, sample: sample, opacity: opacity, shirtColor: shirts.0, action: westAction)
        drawBlob(context: &context, at: east, key: "\(plotID)-ball-e", heading: CGSize(width: west.x - east.x, height: west.y - east.y), date: date, sample: sample, opacity: opacity, shirtColor: shirts.1, action: eastAction)
        let ballX = scene.x - 1.9 + 3.8 * shuttle
        let ballZ = 0.6 + 1.8 * 4 * shuttle * (1 - shuttle)
        let ball = IsoProjection.project(ballX, scene.y, scene.z + ballZ)
        let rect = CGRect(x: ball.x - 0.9, y: ball.y - 0.9, width: 1.8, height: 1.8)
        context.fill(Path(ellipseIn: rect), with: .color(Color(red: 1, green: 0.82, blue: 0.25).opacity(opacity)))
        context.stroke(Path(ellipseIn: rect), with: .color(Self.outlineInk.opacity(0.8 * opacity)), lineWidth: 0.5)
    }

    private func drawGardening(context: inout GraphicsContext, scene: CityWhimsy.ActivityScene, plotID: String, date: Date, sample: CityPalette.Sample, opacity: Double) {
        let gardener = IsoProjection.project(scene.x, scene.y, scene.z + 0.05)
        let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let seed = abs(Self.byteHash("\(plotID)-garden"))
        let showEmote = !reduceMotion && ((Int(floor(t / 5.0)) + seed) % 5 == 0)
        drawBlob(
            context: &context,
            at: gardener,
            key: "\(plotID)-gardener",
            heading: CGSize(width: 1, height: 0.4),
            date: date,
            sample: sample,
            opacity: opacity,
            action: .work,
            speedMultiplier: 0.75,
            emoteKey: showEmote ? "emote.heart" : nil
        )
        for index in 0..<3 {
            let sprout = IsoProjection.project(scene.x + 1.0 + CGFloat(index) * 0.7, scene.y + 0.7, scene.z + 0.16)
            let color = index == 1
                ? Color(red: 1, green: 0.62, blue: 0.24)
                : Color(red: 0.42, green: 0.76, blue: 0.34)
            let rect = CGRect(x: sprout.x - 0.7, y: sprout.y - 0.7, width: 1.4, height: 1.4)
            context.fill(Path(ellipseIn: rect), with: .color(color.opacity(opacity)))
            context.stroke(Path(ellipseIn: rect), with: .color(Self.outlineInk.opacity(0.7 * opacity)), lineWidth: 0.5)
        }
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

    private func drawNeon(context: inout GraphicsContext, plot: CityPlot, phase: TimeInterval, band: ZoomBand) {
        guard !plot.isCivic, plot.mode == .vacant || plot.mode == .half else { return }
        let flicker = reduceMotion ? 1.0 : (sin(phase * 5.3 + Double(neonPhaseOffset(for: plot.id))) > -0.45 ? 1.0 : 0.55)
        let p = IsoProjection.project(plot.x + plot.w / 2, plot.y + 1, 6)
        let label = plot.mode == .vacant ? "VACANT" : "ROOM"
        let green = Color(red: 0.32, green: 0.90, blue: 0.58).opacity(flicker)
        if band == .province {
            context.fill(Path(CGRect(x: p.x - 1.2, y: p.y - 1.2, width: 2.4, height: 2.4)), with: .color(green))
            return
        }
        let plateSize = label == "VACANT" ? CGSize(width: 46, height: 16) : CGSize(width: 32, height: 16)
        let plate = CGRect(x: p.x - plateSize.width / 2, y: p.y - plateSize.height / 2, width: plateSize.width, height: plateSize.height)
        context.fill(Path(roundedRect: plate, cornerRadius: 3), with: .color(Color(red: 0.04, green: 0.08, blue: 0.07).opacity(0.94)))
        context.stroke(Path(roundedRect: plate, cornerRadius: 3), with: .color(green.opacity(0.8)), lineWidth: 0.8)
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 2))
            drawText(context: &layer, label, at: p, font: .caption2.monospaced().weight(.bold), color: green.opacity(0.8), anchor: .center)
        }
        drawText(context: &context, label, at: p, font: .caption2.monospaced().weight(.bold), color: green, anchor: .center)
    }


    private func box(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, h: CGFloat, z0: CGFloat = 0, top: Color, se: Color, sw: Color, topStroke: Color? = nil) {
        let a = IsoProjection.project(x, y, h), b = IsoProjection.project(x + w, y, h), c = IsoProjection.project(x + w, y + d, h), e = IsoProjection.project(x, y + d, h)
        let b0 = IsoProjection.project(x + w, y, z0), c0 = IsoProjection.project(x + w, y + d, z0), e0 = IsoProjection.project(x, y + d, z0)
        fill(context: &context, [a, b, c, e], color: top); fill(context: &context, [b, b0, c0, c], color: se); fill(context: &context, [e, c, c0, e0], color: sw)
        if let topStroke { stroke(context: &context, [a, b, c, e, a], color: topStroke, width: 0.6) }
    }

    private func dashedPlot(context: inout GraphicsContext, plot: CityPlot) {
        let corners = [IsoProjection.project(plot.x, plot.y, 0.8), IsoProjection.project(plot.x + plot.w, plot.y, 0.8), IsoProjection.project(plot.x + plot.w, plot.y + plot.d, 0.8), IsoProjection.project(plot.x, plot.y + plot.d, 0.8)]
        var path = Path(); path.addLines(corners + [corners[0]])
        context.stroke(path, with: .color(Color(red: 0.32, green: 0.90, blue: 0.58).opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }

    func fill(context: inout GraphicsContext, _ points: [CGPoint], color: Color) { var path = Path(); path.addLines(points); path.closeSubpath(); context.fill(path, with: .color(color)) }
    func stroke(context: inout GraphicsContext, _ points: [CGPoint], color: Color, width: CGFloat) { var path = Path(); path.addLines(points); context.stroke(path, with: .color(color), lineWidth: width) }
    private func drawText(context: inout GraphicsContext, _ string: String, at point: CGPoint, font: Font, color: Color, anchor: UnitPoint) { context.draw(Text(string).font(font).foregroundStyle(color), at: point, anchor: anchor) }
private func stableByteHash(_ value: String) -> Int {
    Self.stableByteHash(value)
}

private static func stableByteHash(_ value: String) -> Int {
    value.utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 }
}
}

struct CityMountainGeometry {
    let apex: CGPoint
    let far: CGPoint
    let right: CGPoint
    let near: CGPoint
    let left: CGPoint
    /// Silhouette shoulders descending the apex->left screen edge, apex-first.
    /// Each sits on the isometric flank with its height nudged off the straight
    /// slope, so the outline reads as a folded massif instead of a clean pyramid.
    let leftShoulders: [CGPoint]
    /// Silhouette shoulders descending the apex->right screen edge, apex-first.
    let rightShoulders: [CGPoint]

    init(x: CGFloat, y: CGFloat, height: CGFloat, radius: CGFloat) {
        apex = IsoProjection.project(x, y, height)
        far = IsoProjection.project(x - radius, y - radius)
        right = IsoProjection.project(x + radius, y - radius)
        near = IsoProjection.project(x + radius, y + radius)
        left = IsoProjection.project(x - radius, y + radius)

        // Deterministic per-massif seed: same mountain always folds the same
        // way, so the retained base render stays byte-identical.
        let seed = "\(x)-\(y)".utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 }
        func unit(_ shift: Int) -> CGFloat { CGFloat((seed >> shift) & 0xff) / 255 }
        // Shoulders zigzag down each flank: knuckles stay near the straight
        // slope while notches bite well below it, so every massif gets a
        // craggy stepped outline regardless of seed. All folds stay below the
        // 0.30 snow-cap boundary ((1 - t) * lift <= 0.68).
        func shoulders(toX: CGFloat, toY: CGFloat, phase: Int) -> [CGPoint] {
            let stops: [(t: CGFloat, knuckle: Bool, lane: Int)] = [
                (0.40, true, 0), (0.52, false, 1), (0.66, true, 2), (0.82, false, 3),
            ]
            return stops.map { stop in
                let lift = stop.knuckle
                    ? 0.94 + 0.14 * unit(phase + stop.lane * 5)
                    : 0.34 + 0.26 * unit(phase + stop.lane * 5)
                let wx = x + (toX - x) * stop.t
                let wy = y + (toY - y) * stop.t
                return IsoProjection.project(wx, wy, height * (1 - stop.t) * lift)
            }
        }
        leftShoulders = shoulders(toX: x - radius, toY: y + radius, phase: 0)
        rightShoulders = shoulders(toX: x + radius, toY: y - radius, phase: 13)
    }

    /// Full projected outline: apex down the right flank to the near corner
    /// and back up the left. Shared by terrain drawing and actor occlusion.
    var outlinePath: Path {
        var path = Path()
        path.move(to: apex)
        path.addLines(rightShoulders)
        path.addLine(to: right)
        path.addLine(to: near)
        path.addLine(to: left)
        path.addLines(leftShoulders.reversed())
        path.closeSubpath()
        return path
    }

    var footprintBounds: CGRect {
        [far, right, near, left].reduce(CGRect.null) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }

    var bounds: CGRect {
        ([apex, far, right, near, left] + leftShoulders + rightShoulders)
            .reduce(CGRect.null) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
    }
}

struct CitySearchlightGeometry {
    let tip: CGPoint
    let left: CGPoint
    let right: CGPoint
    let screenLength: CGFloat
    let screenHalfWidth: CGFloat
}

extension CityRenderPolicies {
    static let searchlightMaximumScreenLength: CGFloat = 80
    static let searchlightMaximumScreenHalfWidth: CGFloat = 5.5

    static func searchlightGeometry(apex: CGPoint, angle: Angle, cameraScale: CGFloat) -> CitySearchlightGeometry {
        let radians = angle.radians
        let dx = CGFloat(cos(radians))
        let dy = CGFloat(sin(radians))
        let origin = IsoProjection.project(0, 0, 0)
        let baseTip = IsoProjection.project(dx * 26, dy * 26, 6)
        let baseLeft = IsoProjection.project(dx * 26 - dy * 1.5, dy * 26 + dx * 1.5, 6)
        let tipOffset = CGSize(width: baseTip.x - origin.x, height: baseTip.y - origin.y)
        let halfWidthOffset = CGSize(width: baseLeft.x - baseTip.x, height: baseLeft.y - baseTip.y)
        let baseLength = (tipOffset.width * tipOffset.width + tipOffset.height * tipOffset.height).squareRoot()
        let baseHalfWidth = (halfWidthOffset.width * halfWidthOffset.width + halfWidthOffset.height * halfWidthOffset.height).squareRoot()
        let scale = max(cameraScale, 0.000_001)
        let lengthRatio = min(1, searchlightMaximumScreenLength / (baseLength * scale))
        let widthRatio = min(1, searchlightMaximumScreenHalfWidth / (baseHalfWidth * scale))
        let cappedTipOffset = CGSize(width: tipOffset.width * lengthRatio, height: tipOffset.height * lengthRatio)
        let cappedHalfWidthOffset = CGSize(width: halfWidthOffset.width * widthRatio, height: halfWidthOffset.height * widthRatio)
        let tip = CGPoint(x: apex.x + cappedTipOffset.width, y: apex.y + cappedTipOffset.height)

        return CitySearchlightGeometry(
            tip: tip,
            left: CGPoint(x: tip.x + cappedHalfWidthOffset.width, y: tip.y + cappedHalfWidthOffset.height),
            right: CGPoint(x: tip.x - cappedHalfWidthOffset.width, y: tip.y - cappedHalfWidthOffset.height),
            screenLength: baseLength * lengthRatio * scale,
            screenHalfWidth: baseHalfWidth * widthRatio * scale
        )
    }

    static func shouldDrawSearchlight(apex: CGPoint, in visibleWorldRect: CGRect) -> Bool {
        visibleWorldRect.contains(apex)
    }

    struct HeadlightCone: Equatable {
        let length: CGFloat
        let alpha: Double
    }

    /// Headlight cones exist only at street zoom: province and city cars are a
    /// few pixels wide, and a glowing cone per car would outrank the flagship
    /// searchlight in the night light hierarchy.
    static func headlightCone(band: ZoomBand) -> HeadlightCone? {
        band == .street ? HeadlightCone(length: 1.4, alpha: 0.10) : nil
    }

}
