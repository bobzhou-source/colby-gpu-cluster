import Foundation
import CoreGraphics
/// Static ground the fantasy vignettes own. Resolved once with the rest of
/// placement, registered in `CityOccupancy` as `.activity`, so hills, the
/// nav graph and walkers yield to them, and audited like every prop.
struct CityFantasySites: Sendable, Equatable {
    enum InspectKind: String, Sendable, Equatable {
        case lease, crater, brownout, freeGPU, queue
    }

    struct Landing: Sendable, Equatable {
        /// Clear meadow under the hovering saucer.
        let center: CGPoint
        /// What the scouts came to look at.
        let target: CGPoint
        let kind: InspectKind
        /// Where the scouts stand while they scan the target.
        let inspect: CGPoint
    }

    static let fairyHalf: CGFloat = 1.25
    static let craterHalf: CGFloat = 1.7
    static let landingHalf: CGFloat = 1.6
    /// The Yellow King's fallback plaza omen site.
    static let omenHalf: CGFloat = CityFantasyLayout.kingHalf
    /// Every site keeps this much open meadow around its footprint.
    static let siteGap: CGFloat = 0.5

    var fairyRing: CGPoint?
    var crater: CGPoint?
    var landing: Landing?
    var omen: CGPoint?

    /// Footprints the placement audit checks, by name.
    var footprints: [(name: String, rect: CGRect)] {
        var out: [(String, CGRect)] = []
        if let fairyRing { out.append(("fairy-ring", Self.square(fairyRing, Self.fairyHalf))) }
        if let crater { out.append(("meteor-crater", Self.square(crater, Self.craterHalf))) }
        if let landing { out.append(("alien-landing", Self.square(landing.center, Self.landingHalf))) }
        if let omen { out.append(("yellow-king-omen", Self.square(omen, Self.omenHalf))) }
        return out
    }

    static func square(_ center: CGPoint, _ half: CGFloat) -> CGRect {
        CGRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fairyRing == rhs.fairyRing && lhs.crater == rhs.crater && lhs.landing == rhs.landing && lhs.omen == rhs.omen
    }

    /// Picks the three sites on open meadow and registers them. Runs after
    /// every prop and parked car is placed, so nothing earlier moves.
    static func resolve(
        scape: CityScape,
        occupancy: inout CityOccupancy,
        groundBounds: CGRect
    ) -> CityFantasySites {
        var sites = CityFantasySites()
        let safe = groundBounds.insetBy(dx: 4, dy: 4)
        let plots = scape.plots
        let hub = plots.isEmpty
            ? CGPoint(x: groundBounds.midX, y: groundBounds.midY)
            : CGPoint(x: plots.map { $0.x + $0.w / 2 }.reduce(0, +) / CGFloat(plots.count),
                      y: plots.map { $0.y + $0.d / 2 }.reduce(0, +) / CGFloat(plots.count))
        func clear(_ point: CGPoint, _ half: CGFloat) -> Bool {
            let rect = square(point, half)
            guard safe.contains(rect) else { return false }
            return occupancy.isClear(rect: rect.insetBy(dx: -siteGap, dy: -siteGap),
                                     blockedBy: CityWorldDirector.meadowActivityBlockers)
        }
        func ring(around center: CGPoint, radii: [CGFloat], steps: Int = 12) -> [CGPoint] {
            radii.flatMap { r in
                (0..<steps).map { i in
                    let a = CGFloat(i) / CGFloat(steps) * 2 * .pi
                    return CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
                }
            }
        }

        // Fairy ring: a clearing just outside a woodland canopy, nearest
        // the town so it reads in the city frame.
        let woods = occupancy.footprints.filter { $0.tag == .woodland }
            .sorted { lhs, rhs in
                let l = hypot(lhs.rect.midX - hub.x, lhs.rect.midY - hub.y)
                let r = hypot(rhs.rect.midX - hub.x, rhs.rect.midY - hub.y)
                return l != r ? l < r : (lhs.rect.minX, lhs.rect.minY) < (rhs.rect.minX, rhs.rect.minY)
            }
        search: for wood in woods.prefix(400) {
            let reach = max(wood.rect.width, wood.rect.height) / 2 + fairyHalf + siteGap + 0.4
            for point in ring(around: CGPoint(x: wood.rect.midX, y: wood.rect.midY), radii: [reach, reach + 1.2], steps: 8)
            where clear(point, fairyHalf) {
                sites.fairyRing = point
                occupancy.register(rect: square(point, fairyHalf), tag: .activity)
                break search
            }
        }

        // Reserve the meadow, not the subject of a scan. Scouts stay within
        // this audited clearing and aim their instruments at a live anomaly.
        for point in ring(around: hub, radii: stride(from: 12, through: 90, by: 3).map { CGFloat($0) }, steps: 16)
        where clear(point, landingHalf) {
            sites.landing = Landing(center: point, target: CityVehicleSystem.queueHead, kind: .queue, inspect: point)
            occupancy.register(rect: square(point, landingHalf), tag: .activity)
            break
        }

        // Meteor crater: the open meadow nearest the town centre.
        for point in ring(around: hub, radii: stride(from: 10, through: 110, by: 2.5).map { CGFloat($0) }, steps: 20)
        where clear(point, craterHalf + 0.6) {
            sites.crater = point
            occupancy.register(rect: square(point, craterHalf), tag: .activity)
            break
        }

        // The Yellow King's omen: an open patch of plaza meadow near town,
        // used when no faulted node offers ground of its own.
        for point in ring(around: hub, radii: stride(from: 6, through: 90, by: 1.5).map { CGFloat($0) }, steps: 24)
            .sorted(by: { lhs, rhs in
                let l = hypot(lhs.x - hub.x, lhs.y - hub.y), r = hypot(rhs.x - hub.x, rhs.y - hub.y)
                return abs(l - r) > 0.01 ? l < r : (lhs.x + lhs.y, lhs.x) > (rhs.x + rhs.y, rhs.x)
            })
        where clear(point, omenHalf + 0.4) {
            sites.omen = point
            occupancy.register(rect: square(point, omenHalf), tag: .activity)
            break
        }
        return sites
    }
}

/// Per-layout precomputation: shambler beats along lamp-free sidewalk
/// runs, scholar study spots on the crater rim, and the dragon's glide.
struct CityFantasyLayout: Sendable {
    struct StudySpot: Sendable, Equatable {
        let node: Int
        let spot: CGPoint
    }

    let sites: CityFantasySites
    let zombieRoutes: [[CGPoint]]
    let studySpots: [StudySpot]
    var fairyStudySpots: [StudySpot] = []
    var cropStudySpots: [StudySpot] = []
    let dragonPath: [CGPoint]
    let wardCenter: CGPoint
    /// Radius of the protected terrace, in world units.
    let wardRadius: CGFloat
    /// Drained, down or recently failed plots, in fault order.
    let hauntedPlotIDs: [String]
    /// Deep lagoon water where Cthulhu rises; nil if no clear water exists.
    let abyss: CGPoint?
    var abyssMonoliths: [CityAbyssMonolith] = []
    /// Where the Yellow King hovers beside each haunted plot.
    let kingSites: [String: CGPoint]
    /// The raised civic (CPU) district: its decks would hide a King on the
    /// ground between them, so he hovers outside it.
    let civicKeepOut: CGRect?

    static let lampKeepAway: CGFloat = 1.7
    static let shambleSpeed: CGFloat = 0.42
    /// Cthulhu's reach on the water (tentacle ring plus a tentacle) and the
    /// open water it keeps beyond it.
    static let abyssRadius: CGFloat = CityVoxelEldritch.tentacleRing + 0.45
    static let abyssGap: CGFloat = 0.6
    /// Half-width of the Yellow King's hovering footprint.
    static let kingHalf: CGFloat = 1.4

    @MainActor static func make(scape: CityScape, staticPaths: CitySceneStaticPaths, graph: CityNavGraph,
                     hauntedPlotIDs: [String]) -> CityFantasyLayout {
        let sites = staticPaths.placement.fantasy
        let bounds = staticPaths.groundWorldBounds
        let golem = CityRenderer.sleepingTitanGeometry(worldBounds: bounds)
        let offset = CityRenderer.titanSpriteWorldOffset(for: golem, scape: scape, staticPaths: staticPaths)
        let titan = golem.worldFootprintBounds.offsetBy(dx: offset.width, dy: offset.height)
        let ward = CGPoint(x: titan.midX, y: titan.midY)
        let wardRadius = hypot(titan.width, titan.height) * 0.31 + 1.5
        let lamps = scape.lamps.map { CGPoint(x: $0.0, y: $0.1) }

        // Shambler beats: from haunted plots, else the town's outskirts.
        var seeds: [CGPoint] = hauntedPlotIDs.compactMap { id in
            scape.plots.first { $0.id == id }.map { CGPoint(x: $0.x + $0.w / 2, y: $0.y + $0.d / 2) }
        }
        if seeds.isEmpty, !scape.plots.isEmpty {
            let gpu = scape.plots.filter { !$0.isCivic }
            let pool = gpu.isEmpty ? scape.plots : gpu
            let far = pool.max { ($0.x + $0.y, $0.id) < ($1.x + $1.y, $1.id) }!
            let near = pool.min { ($0.x - $0.y, $0.id) < ($1.x - $1.y, $1.id) }!
            seeds = [CGPoint(x: far.x + far.w / 2, y: far.y + far.d / 2),
                     CGPoint(x: near.x + near.w / 2, y: near.y + near.d / 2)]
        }
        var routes: [[CGPoint]] = []
        for seed in seeds.prefix(2) {
            if let route = shamblerRun(near: seed, graph: graph, occupancy: staticPaths.occupancy, lamps: lamps,
                                       ward: ward, wardRadius: wardRadius),
               !route.isEmpty {
                routes.append(route)
            }
        }

        func studySpots(around center: CGPoint?) -> [StudySpot] {
            guard let center else { return [] }
            var spots: [StudySpot] = []
            var used = Set<Int>()
            let clearances = CityNavGraph.blockers
            for i in 0..<16 {
                let a = CGFloat(i % 8) / 8 * 2 * .pi + 0.3
                let radius: CGFloat = i < 8 ? 2.35 : 3.3
                let spot = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
                guard staticPaths.occupancy.isClear(point: (spot.x, spot.y), clearances: clearances),
                      let node = graph.nearestNode(to: spot, kinds: [.park, .sidewalk, .apron]),
                      !used.contains(node) else { continue }
                let n = graph.nodes[node]
                let start = CGPoint(x: n.x, y: n.y)
                guard hypot(n.x - spot.x, n.y - spot.y) < 14,
                      staticPaths.occupancy.isClear(segmentFrom: start, to: spot, clearances: clearances) else { continue }
                used.insert(node)
                spots.append(StudySpot(node: node, spot: spot))
                if spots.count == 3 { break }
            }
            return spots
        }

        // Sweep from the GPU district across the river to the open meadow.
        // Two northern peaks can belong to the same ridge, leaving the
        // entire shadow over unoccupied scenery.
        var district = CGRect.null
        for plot in scape.plots where !plot.isCivic {
            district = district.union(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d))
        }
        let town = district.isNull ? CGPoint(x: bounds.midX, y: bounds.midY)
            : CGPoint(x: district.midX, y: district.midY)
        let meadow = sites.crater ?? CGPoint(x: bounds.maxX - 32, y: bounds.maxY - 35)
        let dragon = [
            CGPoint(x: town.x - 46, y: town.y + 26), town,
            CGPoint(x: town.x + (meadow.x - town.x) * 0.52 + 10, y: town.y + (meadow.y - town.y) * 0.52 - 10),
            meadow, CGPoint(x: meadow.x + 38, y: meadow.y - 12),
        ]
        let abyss = abyssSite(occupancy: staticPaths.occupancy, ward: ward, wardRadius: wardRadius)
        let monoliths = abyss.map {
            monolithSites(around: $0, occupancy: staticPaths.occupancy, bounds: bounds, ward: ward, wardRadius: wardRadius)
        } ?? []
        let civic = scape.plots.filter(\.isCivic).reduce(CGRect.null) {
            $0.union(CGRect(x: $1.x, y: $1.y, width: $1.w, height: $1.d))
        }
        let keepOut = civic.isNull ? nil : civic.insetBy(dx: -2, dy: -2)
        var kings: [String: CGPoint] = [:]
        for id in hauntedPlotIDs where kings[id] == nil {
            guard let plot = scape.plots.first(where: { $0.id == id }) else { continue }
            if let site = kingSite(near: CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2),
                                   occupancy: staticPaths.occupancy, bounds: bounds, keepOut: keepOut) {
                kings[id] = site
            }
        }
        return CityFantasyLayout(sites: sites, zombieRoutes: routes, studySpots: studySpots(around: sites.crater),
                                 fairyStudySpots: studySpots(around: sites.fairyRing),
                                 cropStudySpots: studySpots(around: sites.landing?.center),
                                 dragonPath: dragon, wardCenter: ward, wardRadius: wardRadius,
                                 hauntedPlotIDs: hauntedPlotIDs, abyss: abyss, abyssMonoliths: monoliths, kingSites: kings,
                                 civicKeepOut: keepOut)
    }

    // MARK: Eldritch sites (Wave 11)

    /// Every Cthulhu and Yellow King site problem, for the placement audit.
    @MainActor func eldritchViolations(occupancy: CityOccupancy, bounds: CGRect) -> [String] {
        var out: [String] = []
        if let abyss {
            out += Self.abyssViolations(abyss, occupancy: occupancy, ward: wardCenter, wardRadius: wardRadius)
            out += Self.monolithAudit(abyssMonoliths, abyss: abyss, occupancy: occupancy, bounds: bounds,
                                      ward: wardCenter, wardRadius: wardRadius)
        } else {
            out.append("cthulhu: no clear abyss site")
        }
        let safe = bounds.insetBy(dx: 3, dy: 3)
        for (id, site) in kingSites.sorted(by: { $0.key < $1.key }) {
            out += Self.kingViolations(site, occupancy: occupancy, bounds: safe, keepOut: civicKeepOut)
                .map { "\(id): \($0)" }
        }
        return out
    }

    /// Open meadow or plaza beside a faulted plot, nearest first and
    /// camera-side first, clear of every King blocker (other vignettes
    /// included). Plots deep in the civic district search farther out.
    static func kingSite(near center: CGPoint, occupancy: CityOccupancy, bounds: CGRect,
                         keepOut: CGRect?) -> CGPoint? {
        let safe = bounds.insetBy(dx: 3, dy: 3)
        for radius in stride(from: CGFloat(2.5), through: 40, by: 0.75) {
            let points = (0..<24).map { i -> CGPoint in
                let a = CGFloat(i) / 24 * 2 * .pi
                return CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
            }.sorted { ($0.x + $0.y, $0.x) > ($1.x + $1.y, $1.x) }
            for point in points where kingViolations(point, occupancy: occupancy, bounds: safe, keepOut: keepOut).isEmpty {
                return point
            }
        }
        return nil
    }

    /// The King hovers over open meadow or a paved plaza: anything a plaza
    /// activity must clear, plus water, the bridge, woods, hills and camp.
    static let kingBlockers = CityWorldDirector.plazaActivityBlockers.union([
        .river, .bridge, .woodland, .terrain, .intersection, .campground, .campClearing,
    ])

    static func kingViolations(_ point: CGPoint, occupancy: CityOccupancy, bounds: CGRect,
                               keepOut: CGRect?) -> [String] {
        let rect = CityFantasySites.square(point, kingHalf + CityFantasySites.siteGap)
        var out: [String] = []
        if !bounds.contains(rect) { out.append("yellow-king leaves the ground plate") }
        if let keepOut, keepOut.intersects(rect) { out.append("yellow-king x civic district") }
        for footprint in occupancy.footprints
        where kingBlockers.contains(footprint.tag) && footprint.rect.intersects(rect) {
            out.append("yellow-king x \(footprint.tag)")
        }
        if occupancy.touchesWater(rect, margin: 0) { out.append("yellow-king x water") }
        return out
    }

    private static let riverWater = CityOccupancy.Polygon(
        points: CityScape.riverPolygon().map { CGPoint(x: $0.0, y: $0.1) }, tag: .river)
    private static let riverIsland = CityOccupancy.Polygon(
        points: CityScape.riverIslandPolygon().map { CGPoint(x: $0.0, y: $0.1) }, tag: .river)

    /// The actual rock can lean over its base. Reserve the full stack
    /// envelope, not just its stem, against the bevel, island and traffic.
    private static let monolithGap: CGFloat = 0.35
    private static let monolithBlockers = Set(CityOccupancy.Tag.allCases).subtracting([.river])
    private static let monolithOpenWater: CityOccupancy.Polygon = {
        let stations = CityScape.riverStations
        let west = stations.map { CGPoint(x: $0.x + $0.west, y: $0.y) }
        let east = stations.reversed().map { CGPoint(x: $0.x + $0.east - CityShoreline.bevelRun, y: $0.y) }
        return .init(points: west + east, tag: .river)
    }()

    private static let monolithSearchOffsets: [(station: CGFloat, lateral: CGFloat)] = {
        var offsets: [(station: CGFloat, lateral: CGFloat, score: Int)] = []
        for along in -9...9 {
            for across in -5...2 {
                offsets.append((CGFloat(along) * 0.004, CGFloat(across) * 0.7, along * along + across * across * 3))
            }
        }
        offsets.sort { ($0.score, $0.station, $0.lateral) < ($1.score, $1.station, $1.lateral) }
        return offsets.map { ($0.station, $0.lateral) }
    }()

    /// Stagger the silhouettes along the lagoon, off the face and arms.
    /// These are event-only occupants: use the same scene registry and keep
    /// their mutual reservations out of the calm city's terrain/nav graph.
    @MainActor static func monolithSites(around abyss: CGPoint, occupancy: CityOccupancy, bounds: CGRect,
                                        ward: CGPoint, wardRadius: CGFloat) -> [CityAbyssMonolith] {
        let origin = riverCoordinates(abyss)
        let motifs: [(station: CGFloat, inset: CGFloat, bank: CGFloat)] = [
            (-0.055, 4.1, 1), (0.055, 4.8, 1), (-0.105, 3.7, -1), (0.105, 4.3, 1),
        ]
        var result: [CityAbyssMonolith] = []
        result.reserveCapacity(motifs.count)
        for (variant, motif) in motifs.enumerated() {
            search: for side in [motif.bank, -motif.bank] {
                for offset in monolithSearchOffsets {
                    let s = origin.s + motif.station + offset.station
                    guard (0.60...0.98).contains(s) else { continue }
                    let bulge = side > 0 ? CityScape.riverLagoonBulge(s) : 0
                    let lateral = side * (CityScape.riverHalfWidth(s) + bulge - motif.inset + offset.lateral)
                    let p = CityScape.riverPoint(s, lateral: lateral)
                    let rock = CityAbyssMonolith(variant: variant, center: CGPoint(x: p.x, y: p.y))
                    let pad = rock.footprint.insetBy(dx: -monolithGap, dy: -monolithGap)
                    guard !result.contains(where: { $0.footprint.intersects(pad) }),
                          monolithViolations(rock, abyss: abyss, occupancy: occupancy, bounds: bounds,
                                             ward: ward, wardRadius: wardRadius, forPlacement: true).isEmpty else { continue }
                    result.append(rock)
                    break search
                }
            }
        }
        return result
    }

    @MainActor static func monolithAudit(_ rocks: [CityAbyssMonolith], abyss: CGPoint, occupancy: CityOccupancy,
                                        bounds: CGRect, ward: CGPoint, wardRadius: CGFloat) -> [String] {
        var out: [String] = []
        if !(3...5).contains(rocks.count) { out.append("rlyeh: expected 3–5 clear monoliths, found \(rocks.count)") }
        for (i, rock) in rocks.enumerated() {
            let pad = rock.footprint.insetBy(dx: -monolithGap, dy: -monolithGap)
            if rocks[..<i].contains(where: { $0.footprint.intersects(pad) }) {
                out.append("rlyeh[\(i)] x monolith")
            }
            out += monolithViolations(rock, abyss: abyss, occupancy: occupancy, bounds: bounds,
                                      ward: ward, wardRadius: wardRadius).map { "rlyeh[\(i)] \($0)" }
        }
        return out
    }

    /// Tests the entire envelope, including the tilted top. All four corners
    /// must be in the channel and no concave bank edge may cut the rect.
    private static func monolithIsInWater(_ rect: CGRect) -> Bool {
        let polygon = monolithOpenWater
        guard polygon.contains(CGPoint(x: rect.minX, y: rect.minY)),
              polygon.contains(CGPoint(x: rect.minX, y: rect.maxY)),
              polygon.contains(CGPoint(x: rect.maxX, y: rect.minY)),
              polygon.contains(CGPoint(x: rect.maxX, y: rect.maxY)) else { return false }
        for i in polygon.points.indices {
            let a = polygon.points[i], b = polygon.points[(i + 1) % polygon.points.count]
            if citySegmentIntersects(a, b, rect) { return false }
        }
        return true
    }

    @MainActor static func monolithViolations(_ rock: CityAbyssMonolith, abyss: CGPoint, occupancy: CityOccupancy,
                                             bounds: CGRect, ward: CGPoint, wardRadius: CGFloat,
                                             forPlacement: Bool = false) -> [String] {
        var out: [String] = []
        let rect = rock.footprint.insetBy(dx: -monolithGap, dy: -monolithGap)
        func distance(_ p: CGPoint) -> CGFloat {
            hypot(max(rect.minX - p.x, 0, p.x - rect.maxX), max(rect.minY - p.y, 0, p.y - rect.maxY))
        }
        if !bounds.contains(rect) { out.append("leaves the ground plate") }
        if !monolithIsInWater(rect) { out.append("x shore") }
        let sand = CityShoreline.islandSandStep
        if riverIsland.intersects(rect: rect.insetBy(dx: -sand, dy: -sand)) { out.append("x island") }
        if CityBridge.natureClearance.intersects(rect) { out.append("x bridge") }
        if distance(abyss) < abyssRadius + abyssGap { out.append("x cthulhu") }
        if distance(ward) < wardRadius + 2 { out.append("x golem") }
        if distance(CityVoxelWaterfront.pivot) < CityShoreline.ferryDockClearance { out.append("x port") }
        let rowboat = CityScale.Watercraft.rowboat
        if distance(CityRenderer.rowboatWorldAnchor) < CityRenderer.rowboatLoopRadius + hypot(rowboat.length, rowboat.width) / 2 {
            out.append("x rowboat")
        }
        if forPlacement, !out.isEmpty { return out }
        let ferry = CityScale.Watercraft.ferry
        if monolithCrossesLane(rect, clearance: hypot(ferry.length, ferry.width) / 2, route: CityVehicleSystem.ferryPath) {
            out.append("x ferry")
        }
        for duck in 0..<CityRenderer.riverDuckCount {
            if monolithCrossesLane(rect, clearance: 0.45, route: { s in
                let point = CityScape.riverPoint(s, lateral: CityRenderer.riverDuckLateral(duck, s: s))
                return CGPoint(x: point.x, y: point.y)
            }) {
                out.append("x duck lane")
                break
            }
        }
        if CityShoreline.features.contains(where: {
            distance(CGPoint(x: $0.x, y: $0.y)) < $0.radius
        }) { out.append("x shoreline prop") }
        if forPlacement, !out.isEmpty { return out }
        if !occupancy.isClear(rect: rect, blockedBy: monolithBlockers) { out.append("x occupancy") }
        return out
    }

    private static func monolithCrossesLane(_ rect: CGRect, clearance: CGFloat,
                                           route: (CGFloat) -> CGPoint) -> Bool {
        let pad = rect.insetBy(dx: -clearance, dy: -clearance)
        // Routes follow river y; inspect only the stretch alongside the rock.
        let first = max(0, (pad.minY - 29) / 112), last = min(1, (pad.maxY - 27) / 112)
        guard last >= first else { return false }
        let steps = max(1, Int(ceil((last - first) / 0.003)))
        var a = route(first)
        for i in 1...steps {
            let b = route(first + (last - first) * CGFloat(i) / CGFloat(steps))
            if citySegmentIntersects(a, b, pad) { return true }
            a = b
        }
        return false
    }
    /// True when no river duck's lane comes within Cthulhu's reach of
    /// `point` anywhere along the stretch of river it spans.
    @MainActor private static func clearOfDucks(_ point: CGPoint) -> Bool {
        let s = riverCoordinates(point).s
        let reach = abyssRadius + 0.3
        for station in stride(from: s - 0.06, through: s + 0.06, by: 0.004) where (0...1).contains(station) {
            for duck in 0..<CityRenderer.riverDuckCount {
                let p = CityScape.riverPoint(station, lateral: CityRenderer.riverDuckLateral(duck, s: station))
                if hypot(p.x - point.x, p.y - point.y) < reach { return false }
            }
        }
        return true
    }

    /// River flow parameter and pure-x lateral offset of a world point.
    static func riverCoordinates(_ p: CGPoint) -> (s: CGFloat, lateral: CGFloat) {
        let s = (p.y - 28) / 112
        return (s, p.x - CityScape.riverCenter(s).x)
    }

    /// Lagoon water clear of banks, the island, the bridge, the ferry run,
    /// duck lanes, the rowboat's loop, the port and the golem's ward. Picks
    /// the candidate with the widest open water around it.
    @MainActor static func abyssSite(occupancy: CityOccupancy, ward: CGPoint, wardRadius: CGFloat) -> CGPoint? {
        let r = abyssRadius + abyssGap
        var candidates: [(point: CGPoint, margin: CGFloat)] = []
        for step in 0...120 {
            let s = 0.35 + CGFloat(step) * 0.005
            let half = CityScape.riverHalfWidth(s)
            let east = half + CityScape.riverLagoonBulge(s)
            // The channel runs diagonally: perpendicular widths are lateral / sqrt 2.
            for lateral in stride(from: CGFloat(4), through: east, by: 0.25) {
                let margin = min((east - lateral) / 2.squareRoot(), (half + lateral) / 2.squareRoot()) - r
                guard margin >= 0 else { continue }
                let p = CityScape.riverPoint(s, lateral: lateral)
                let point = CGPoint(x: p.x, y: p.y)
                let boat = CityRenderer.rowboatWorldAnchor, port = CityVoxelWaterfront.pivot
                guard hypot(boat.x - p.x, boat.y - p.y) >= abyssRadius + CityRenderer.rowboatLoopRadius + 1.4,
                      hypot(port.x - p.x, port.y - p.y) >= abyssRadius + 6,
                      hypot(ward.x - p.x, ward.y - p.y) >= wardRadius + abyssRadius + 2,
                      clearOfDucks(point) else { continue }
                candidates.append((point, margin))
            }
        }
        candidates.sort { $0.margin != $1.margin ? $0.margin > $1.margin : ($0.point.y, $0.point.x) < ($1.point.y, $1.point.x) }
        return candidates.first {
            abyssViolations($0.point, occupancy: occupancy, ward: ward, wardRadius: wardRadius).isEmpty
        }?.point
    }

    /// Every reason `point` cannot host Cthulhu; empty when clear. Shared by
    /// site selection, the placement audit and tests.
    @MainActor static func abyssViolations(_ point: CGPoint, occupancy: CityOccupancy, ward: CGPoint,
                                           wardRadius: CGFloat) -> [String] {
        var out: [String] = []
        let r = abyssRadius + abyssGap
        let ring = (0..<24).map { i -> CGPoint in
            let a = CGFloat(i) / 24 * 2 * .pi
            return CGPoint(x: point.x + cos(a) * r, y: point.y + sin(a) * r)
        } + [point]
        if !ring.allSatisfy(riverWater.contains) { out.append("cthulhu x shore") }
        if ring.contains(where: riverIsland.contains) { out.append("cthulhu x island") }
        if ring.contains(where: { CityRiverLife.isNearBridge(x: $0.x, y: $0.y) }) { out.append("cthulhu x bridge") }
        var blockers = CityWorldDirector.meadowActivityBlockers
        blockers.remove(.river)
        if !occupancy.isClear(rect: CityFantasySites.square(point, r), blockedBy: blockers) {
            out.append("cthulhu x occupancy")
        }
        let ferryClear = abyssRadius + 1.5
        if stride(from: CGFloat(0.06), through: 0.94, by: 0.004).contains(where: { station in
            let f = CityVehicleSystem.ferryPath(station)
            return hypot(f.x - point.x, f.y - point.y) < ferryClear
        }) {
            out.append("cthulhu x ferry")
        }
        if !clearOfDucks(point) { out.append("cthulhu x duck lane") }
        let boat = CityRenderer.rowboatWorldAnchor
        if hypot(boat.x - point.x, boat.y - point.y) < abyssRadius + CityRenderer.rowboatLoopRadius + 1.4 {
            out.append("cthulhu x rowboat")
        }
        let port = CityVoxelWaterfront.pivot
        if hypot(port.x - point.x, port.y - point.y) < abyssRadius + 6 { out.append("cthulhu x port") }
        if hypot(ward.x - point.x, ward.y - point.y) < wardRadius + abyssRadius + 2 { out.append("cthulhu x golem") }
        return out
    }

    /// The longest sidewalk run near `seed` that stays out of every warm
    /// lamp pool and the golem's ward: lamps keep shamblers at bay.
    private static func shamblerRun(near seed: CGPoint, graph: CityNavGraph, occupancy: CityOccupancy,
                                    lamps: [CGPoint], ward: CGPoint, wardRadius: CGFloat) -> [CGPoint]? {
        // Crosswalk legs leave the kerb; a shambler beat stays on it.
        let asphalt: [CityOccupancy.Tag: CGFloat] = [
            .road: 0, .avenue: 0, .intersection: 0, .parkingLot: 0, .parkingDriveway: 0, .parkingStall: 0,
        ]
        guard let start = graph.nearestNode(to: seed, kinds: [.sidewalk]) else { return nil }
        let a = graph.nodes[start]
        let candidates = graph.nodes.filter { node in
            guard node.kind == .sidewalk else { return false }
            let d = hypot(node.x - a.x, node.y - a.y)
            return d >= 9 && d <= 20
        }.sorted { lhs, rhs in
            let l = hypot(lhs.x - seed.x, lhs.y - seed.y), r = hypot(rhs.x - seed.x, rhs.y - seed.y)
            return l != r ? l < r : lhs.id < rhs.id
        }
        var best: [CGPoint] = []
        for goal in candidates.prefix(10) {
            guard let path = graph.path(from: start, to: goal.id) else { continue }
            let points = resample(graph.polyline(path), step: 0.25)
            var run: [CGPoint] = []
            func dark(_ p: CGPoint) -> Bool {
                hypot(p.x - ward.x, p.y - ward.y) > wardRadius + 1
                    && !lamps.contains { hypot($0.x - p.x, $0.y - p.y) < lampKeepAway }
                    && occupancy.isClear(point: (p.x, p.y), clearances: asphalt)
            }
            for point in points {
                if dark(point) {
                    run.append(point)
                    if run.count > best.count { best = run }
                } else {
                    run.removeAll(keepingCapacity: true)
                }
            }
            if CGFloat(best.count) * 0.25 >= 8 { break }
        }
        return CGFloat(best.count) * 0.25 >= 3 ? best : nil
    }

    static func resample(_ points: [CGPoint], step: CGFloat) -> [CGPoint] {
        guard var previous = points.first else { return [] }
        var out = [previous]
        var carry: CGFloat = 0
        for next in points.dropFirst() {
            let dx = next.x - previous.x, dy = next.y - previous.y
            let length = hypot(dx, dy)
            var along = step - carry
            while along <= length {
                out.append(CGPoint(x: previous.x + dx * along / length, y: previous.y + dy * along / length))
                along += step
            }
            carry = length - (along - step)
            previous = next
        }
        return out
    }
}
