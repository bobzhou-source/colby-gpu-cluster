import Foundation
import CoreGraphics

/// Deterministic capture hooks for the render harness. Live scenes never set
/// one; each forces a single vignette to a readable phase.
enum CityFantasyShowcase: String, CaseIterable, Sendable {
    case alien
    case meteor
    case zombies
    case kaijuBeam = "kaiju-beam"
    case golemWard = "golem-ward"
    case dragon
    case cthulhu
    case yellowKing = "yellow-king"
    /// Cthulhu, the Yellow King, the golem ward and the kaiju's sky-breath together.
    case eldritch
}

/// Static ground the fantasy vignettes own. Resolved once with the rest of
/// placement, registered in `CityOccupancy` as `.activity`, so hills, the
/// nav graph and walkers yield to them, and audited like every prop.
struct CityFantasySites: Sendable, Equatable {
    enum InspectKind: String, Sendable, Equatable {
        case corgi, hydrant, streetlamp, landmark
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
        groundBounds: CGRect,
        activities: [String: CityWhimsy.ActivityScene],
        props: [CityPlacementPlan.Prop]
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
                                     blockedBy: CityWhimsy.meadowActivityBlockers)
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

        // Landing zone beside a corgi vignette, else a hydrant, else any
        // open meadow (the scouts then study a landmark of their own).
        var landing: Landing?
        let corgiScenes = activities.keys.sorted().compactMap { key -> CityWhimsy.ActivityScene? in
            guard let scene = activities[key], scene.kind == .dogWalk || scene.kind == .picnic, scene.z == 0 else { return nil }
            return scene
        }
        let walkClear: [CityOccupancy.Tag: CGFloat] = [
            .building: 0.3, .shop: 0.3, .tree: 0.3, .woodland: 0.1, .terrain: 0.3, .plot: 0.3, .river: 0.4,
            .campground: 0.3, .parkedCar: 0.3, .fixture: 0.3, .lamp: 0.3, .road: 0.2, .avenue: 0.3,
        ]
        func tryLanding(target: CGPoint, kind: InspectKind, standOff: CGFloat) -> Landing? {
            // Land on the far side of the subject so the scouts walk toward
            // the viewer and their faces read.
            let candidates = [4.2, 5.2, 6.4].flatMap { radius in
                ring(around: target, radii: [CGFloat(radius)], steps: 12)
                    .sorted { ($0.x + $0.y, $0.x) < ($1.x + $1.y, $1.x) }
            }
            for point in candidates where clear(point, landingHalf) {
                let dx = point.x - target.x, dy = point.y - target.y
                let length = max(0.001, hypot(dx, dy))
                let inspect = CGPoint(x: target.x + dx / length * standOff, y: target.y + dy / length * standOff)
                guard occupancy.isClear(segmentFrom: point, to: inspect, clearances: walkClear) else { continue }
                return Landing(center: point, target: target, kind: kind, inspect: inspect)
            }
            return nil
        }
        // A hydrant stands still for its inspection.
        for prop in props where prop.kind == .hydrant && prop.z == 0 {
            if let found = tryLanding(target: CGPoint(x: prop.x, y: prop.y), kind: .hydrant, standOff: 0.75) {
                landing = found
                break
            }
        }
        // Night is when scouts visit and corgis are home, so a lit
        // streetlamp at the meadow edge is the usual curiosity.
        if landing == nil {
            let lamps = occupancy.footprints.filter { $0.tag == .lamp }
                .map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) }
                .sorted { (hypot($0.x - hub.x, $0.y - hub.y), $0.x, $0.y) < (hypot($1.x - hub.x, $1.y - hub.y), $1.x, $1.y) }
            for lamp in lamps {
                if let found = tryLanding(target: lamp, kind: .streetlamp, standOff: 0.8) {
                    landing = found
                    break
                }
            }
        }
        if landing == nil {
            for scene in corgiScenes {
                if let found = tryLanding(target: CGPoint(x: scene.x, y: scene.y), kind: .corgi, standOff: 1.9) {
                    landing = found
                    break
                }
            }
        }
        if landing == nil {
            for point in ring(around: hub, radii: stride(from: 12, through: 90, by: 3).map { CGFloat($0) }, steps: 16)
            where clear(point, landingHalf) {
                let target = CGPoint(x: point.x + 2.4, y: point.y)
                landing = Landing(center: point, target: target, kind: .landmark,
                                  inspect: CGPoint(x: point.x + 1.4, y: point.y))
                break
            }
        }
        if let landing {
            sites.landing = landing
            occupancy.register(rect: square(landing.center, landingHalf), tag: .activity)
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

        var spots: [StudySpot] = []
        if let crater = sites.crater {
            var used = Set<Int>()
            let clearances: [CityOccupancy.Tag: CGFloat] = CityNavGraph.blockers.filter { $0.key != .activity }
            for i in 0..<8 {
                let a = CGFloat(i) / 8 * 2 * .pi + 0.3
                let spot = CGPoint(x: crater.x + cos(a) * 2.35, y: crater.y + sin(a) * 2.35)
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
        return CityFantasyLayout(sites: sites, zombieRoutes: routes, studySpots: spots,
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
    static let kingBlockers = CityWhimsy.plazaActivityBlockers.union([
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
        var blockers = CityWhimsy.meadowActivityBlockers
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

/// What every fantasy vignette is doing this frame. Pure data: the
/// renderer only paints it, the simulation only reacts to it.
struct CityFantasyFrame: Sendable, Equatable {
    enum Emote: Sendable, Equatable { case question, alarm }

    struct Actor: Sendable, Equatable {
        var x: CGFloat
        var y: CGFloat
        var z: CGFloat
        /// World heading in radians (0 = +X).
        var heading: CGFloat
        /// Walk/bob clock 0...1.
        var phase: Double
        var opacity: Double = 1
        var emote: Emote?
        var walking = false
    }

    struct AlienVisit: Sendable, Equatable {
        let landing: CityFantasySites.Landing
        let ufo: CityWhimsy.UFOEvent
        /// 0...1 tractor beam strength.
        let beam: Double
        let scouts: [Actor]
        let elapsed: TimeInterval
        /// Why they came, e.g. "Alien scouts · lease exp 12m".
        var reasonText = ""
    }

    struct CropCircle: Sendable, Equatable {
        let center: CGPoint
        /// Pressed blades recover after the saucer leaves.
        let opacity: Double
    }

    struct Meteor: Sendable, Equatable {
        let site: CGPoint
        /// 0...1 while the fireball falls.
        let fall: Double?
        /// 0...1 time through the initial dust and spark burst.
        let impact: Double?
        /// 0...1 visibility of the crater and its surrounding blast scar.
        let crater: Double
        /// 1 white-hot, 0 cold glass.
        let heat: Double
        let reentrySmoke: Double
        let steam: Double
        let elapsed: TimeInterval
        /// A multi-GPU or own job lands a bigger fireball.
        var grand = false
        var reasonText = ""
    }

    struct ShootingStar: Sendable, Equatable {
        /// Normalised viewport coordinates.
        let start: CGPoint
        let end: CGPoint
        let progress: Double
    }

    struct Zombie: Sendable, Equatable {
        var actor: Actor
        /// 0...1 dawn poof; nil while shambling.
        var poof: Double?
    }

    struct Kaiju: Sendable, Equatable {
        var skyBeam: CGFloat = 0
        var charge: Double = 0
        var glance = 0
        /// Live GPU heat behind the charge; nil leaves the kaiju's own reason.
        var reasonText: String?
    }

    struct Golem: Sendable, Equatable {
        var runes: Double = 0
        var birds = 0
        var ward: Double = 0
        /// Center and radius of the golem's defended terrace in world units.
        var center: CGPoint = .zero
        var radius: CGFloat = 0
        var reasonText: String?
    }

    struct Cthulhu: Sendable, Equatable {
        enum Stage: Sendable, Equatable { case stirring, risen }
        let site: CGPoint
        let stage: Stage
        /// 0...1 how far the body has breached the surface.
        let rise: Double
        /// Animation clock in seconds (0 under reduce motion).
        let clock: Double
        let reasonText: String
        var monoliths: [CityAbyssMonolith] = []
    }

    struct YellowKing: Sendable, Equatable {
        let x: CGFloat
        let y: CGFloat
        /// Hover height of the hem above the ground.
        let z: CGFloat
        /// 0...1 with the number of live faults.
        let intensity: Double
        let clock: Double
        let reasonText: String
    }

    struct Dragon: Sendable, Equatable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let heading: CGFloat
        let wing: Double
        let opacity: Double
        var reasonText = ""
    }

    struct FairyRing: Sendable, Equatable {
        let center: CGPoint
        let glow: Double
        var reasonText = ""
    }

    var alien: AlienVisit?
    var cropCircle: CropCircle?
    var meteor: Meteor?
    var stars: [ShootingStar] = []
    var zombies: [Zombie] = []
    var kaiju = Kaiju()
    var golem = Golem()
    var dragon: Dragon?
    var fairy: FairyRing?
    var cthulhu: Cthulhu?
    var yellowKing: YellowKing?
    /// Shambler hover text, shared by the whole pack.
    var zombieReasonText = ""
    /// Walkers near these points hurry away with a "!".
    var startle: [CGPoint] = []
    var startleReason = ""
    /// Scholars walk over to study this crater while it smokes.
    var studySite: CGPoint?

    static let empty = CityFantasyFrame()

    /// Cthulhu, the Yellow King or shamblers: the cluster is in trouble.
    var hasEldritch: Bool { cthulhu != nil || yellowKing != nil || !zombies.isEmpty }

    /// True when nothing but the always-on quiet details (golem runes and
    /// birds, the fairy grove's insects) is showing.
    var isQuiet: Bool {
        alien == nil && cropCircle == nil && meteor == nil && stars.isEmpty && !hasEldritch && kaiju.skyBeam == 0
            && golem.ward == 0 && dragon == nil
    }

    /// Live hover text for a painted mythic entity; nil once it has gone.
    func reasonText(for kind: CityFantasyKind) -> String? {
        let text: String? = switch kind {
        case .cthulhu: cthulhu?.reasonText
        case .yellowKing: yellowKing?.reasonText
        case .meteor: meteor?.reasonText
        case .dragon: dragon?.reasonText
        case .alien: alien?.reasonText
        case .zombie: zombies.isEmpty ? nil : zombieReasonText
        case .fairyRing: fairy?.reasonText
        }
        return text?.isEmpty == false ? text : nil
    }
}

/// Mythic entities that carry hover/tap text.
enum CityFantasyKind: String, CaseIterable, Sendable {
    case cthulhu, yellowKing, meteor, dragon, alien, zombie, fairyRing
}

enum CityFantasyDirector {
    static let alienPeriod: TimeInterval = 300
    static let alienVisit: TimeInterval = 40
    private static let cropCircleLife: TimeInterval = 55
    static let meteorFallDuration: TimeInterval = 2.2
    static let meteorLife: TimeInterval = 190
    static let kaijuBeamPeriod: TimeInterval = 26
    static let dragonFlight: TimeInterval = 56
    /// Alien scouts are 22 texels; shamblers are exact human height.
    static let scoutTexels = 22
    static let zombieTexels = CityScale.humanHeightTexels

    private static func hash(_ tag: String, _ cycle: Int) -> Double {
        CityWhimsy.unitSeed("\(tag)#\(cycle)")
    }

    private static func ease(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func window(_ x: Double, _ a: Double, _ b: Double) -> Double {
        min(max((x - a) / (b - a), 0), 1)
    }

    /// Live cadences: each only runs while its cluster condition holds.
    static let pendingVisitPeriod: TimeInterval = 150
    static let headroomDragonPeriod: TimeInterval = 180
    static let completionStarBurst: TimeInterval = 8

    static func frame(
        layout: CityFantasyLayout,
        date: Date,
        dayFraction t: Double,
        policy: CityWorldPolicy,
        signals: CityMythicSignals,
        showcase: CityFantasyShowcase?,
        reduceMotion: Bool,
        patrol: CityWhimsy.UFOEvent,
        patrolBusy: Bool = false,
        kaiju: CityWhimsy.KaijuPose,
        ferry: CGPoint?
    ) -> CityFantasyFrame {
        var out = CityFantasyFrame()
        let now = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let sites = layout.sites
        let live = showcase == nil
        let eldritch = showcase == .eldritch
        func age(_ at: Date?) -> TimeInterval? {
            guard let at else { return nil }
            let seconds = date.timeIntervalSince(at)
            return seconds >= 0 ? seconds : nil
        }

        // Alien scouts: an expiring lease, queued GPU work, or night recon
        // over open GPUs. Only a full storm grounds the saucer, and a saucer
        // already investigating (a lease, a launch, a drain) is never recalled.
        if let landing = sites.landing {
            var visit: (elapsed: TimeInterval, scouts: Int, reason: String)?
            var pressed = 0.0
            func consider(_ elapsed: TimeInterval, _ scouts: Int, _ reason: @autoclosure () -> String) {
                guard elapsed < cropCircleLife else { return }
                if elapsed < alienVisit {
                    guard visit == nil else { return }
                    visit = (elapsed, scouts, reason())
                }
                // No longer an active visit once the hull rejoins the patrol,
                // but the meadow can still show the mark it left behind.
                pressed = max(pressed, ease(window(elapsed, 5, 9))
                    * (1 - ease(window(elapsed, alienVisit + 2, cropCircleLife))))
            }

            let pending = signals.pendingGPU
            let queueText = pending > 0
                ? "Alien scouts · tracking \(pending) queued GPU \(pending == 1 ? "job" : "jobs")"
                : "Alien scouts · a job just queued"
            let reconText = "Alien scouts · scanning \(signals.freeGPUs) free \(signals.freeGPUs == 1 ? "GPU" : "GPUs")"
            if showcase == .alien {
                consider(18, 2, signals.leaseMinutes.map { "Alien scouts · lease exp \($0)m" }
                    ?? (pending > 0 ? queueText : reconText))
            } else if live, !reduceMotion, !patrolBusy, signals.tier < .storm, !policy.golemStormWard {
                // The patrol saucer answers the lease warning itself; scouts
                // land as a reminder every period while it is still expiring.
                if let leaseAge = age(signals.leaseAt), leaseAge >= alienPeriod, let minutes = signals.leaseMinutes {
                    consider(leaseAge.truncatingRemainder(dividingBy: alienPeriod), 2, "Alien scouts · lease exp \(minutes)m")
                }
                if let into = age(signals.queuedAt) {
                    consider(into, pending > 1 ? 2 : 1, queueText)
                }
                if pending > 0 {
                    consider(now.truncatingRemainder(dividingBy: pendingVisitPeriod), pending > 1 ? 2 : 1, queueText)
                }
                if signals.freeGPUs > 0, policy.alienVisitsAllowed {
                    consider(now.truncatingRemainder(dividingBy: alienPeriod), signals.freeGPUs >= 4 ? 2 : 1, reconText)
                }
            }
            if pressed > 0 { out.cropCircle = .init(center: landing.center, opacity: pressed) }
            if let visit {
                let active = alienFrame(landing: landing, elapsed: visit.elapsed, patrol: patrol, scouts: visit.scouts,
                                        reason: visit.reason)
                out.alien = active
                for scout in active.scouts where scout.opacity > 0.5 && scout.z < 0.1 {
                    out.startle.append(CGPoint(x: scout.x, y: scout.y))
                }
            }
        }

        // Shooting stars (drawn by the backdrop) and the launch meteor.
        out.stars = shootingStars(date: date, policy: policy, signals: signals, showcase: showcase,
                                  reduceMotion: reduceMotion)
        if let site = sites.crater {
            var strike: (elapsed: TimeInterval, grand: Bool, reason: String)?
            if showcase == .meteor {
                // The crater has settled, but its steam and the entry trail are both still visible.
                strike = (7, true, signals.started.map(meteorText) ?? "Meteor · awaiting the next job launch")
            } else if live, let started = signals.started, let elapsed = age(started.at), elapsed < meteorLife {
                strike = (elapsed, started.gpus >= 2 || started.own, meteorText(started))
            }
            if let strike {
                let (elapsed, grand, reason) = strike
                let landingTime = meteorFallDuration
                let burstEnd = landingTime + 2.4
                let fall = elapsed < landingTime ? elapsed / landingTime : nil
                let impact = elapsed >= landingTime && elapsed < burstEnd ? window(elapsed, landingTime, burstEnd) : nil
                let crater = elapsed < landingTime ? 0 : 1 - window(elapsed, 150, meteorLife)
                let heat = 1 - 0.85 * window(elapsed, 4, 150)
                let smoke = window(elapsed, 0, 0.35) * (1 - ease(window(elapsed, burstEnd, 12)))
                let steam = ease(window(elapsed, landingTime, 3.8)) * (1 - ease(window(elapsed, 38, 145)))
                out.meteor = .init(site: site, fall: fall, impact: impact, crater: crater, heat: heat,
                                   reentrySmoke: smoke, steam: steam, elapsed: elapsed, grand: grand, reasonText: reason)
                if elapsed > 6 && elapsed < 150 { out.studySite = site }
            }
        }

        // Shamblers: only a drained/down node or a recent failure raises them.
        let haunting = signals.faults.filter(\.haunts)
        var remaining: TimeInterval?
        if showcase == .zombies {
            remaining = 60
        } else if live || showcase == .yellowKing || eldritch, !haunting.isEmpty {
            remaining = signals.hauntRemaining(at: date) ?? .infinity
        } else if live, let since = age(signals.recoveredAt), since < 3.5 {
            remaining = 3.5 - since
        }
        if let remaining, remaining > 0, !layout.zombieRoutes.isEmpty, !(reduceMotion && live && haunting.isEmpty) {
            let poof = remaining < 3.5 ? 1 - remaining / 3.5 : nil
            let count = min(4, max(2, 1 + haunting.count))
            let clock = live ? now : 31.0
            for index in 0..<count {
                let route = layout.zombieRoutes[index % layout.zombieRoutes.count]
                let offset = CGFloat(index / layout.zombieRoutes.count) * 3.1 + CGFloat(index) * 1.3
                let actor = shamble(route: route, distance: CGFloat(clock) * CityFantasyLayout.shambleSpeed + offset,
                                    phase: clock * 0.9 + Double(index) * 0.37)
                out.zombies.append(.init(actor: actor, poof: poof))
                if poof == nil { out.startle.append(CGPoint(x: actor.x, y: actor.y)) }
            }
            if let fault = haunting.first {
                out.zombieReasonText = fault.kind == .drained ? "Drained shamblers · \(fault.label)" : "Shamblers · \(fault.label)"
            } else {
                out.zombieReasonText = poof != nil ? "Shamblers · node recovered" : "Shamblers · a drained node"
            }
        }

        // Kaiju: dorsal charge with GPU heat; sky-breath under heavy load.
        let heat = max(signals.load, signals.utilization ?? 0)
        let charge = ease(window(heat, 0.5, 0.78))
        let breath = heat >= 0.78 || signals.tier >= .surge
        if showcase == .kaijuBeam || eldritch {
            out.kaiju.skyBeam = 0.95
            out.kaiju.charge = 1
        } else if live, charge > 0 || breath, kaiju.state != .roarSalute {
            if reduceMotion {
                out.kaiju.charge = charge
            } else if breath {
                let into = now.truncatingRemainder(dividingBy: kaijuBeamPeriod)
                out.kaiju.charge = max(0.6 * charge, window(into, 0, 2) * (1 - window(into, 5.5, 7)))
                if into > 2, into < 5.5 { out.kaiju.skyBeam = CGFloat(sin((into - 2) / 3.5 * .pi)) }
            } else {
                out.kaiju.charge = charge * (0.7 + 0.3 * sin(now * 1.3))
            }
        }
        if out.kaiju.charge > 0 || out.kaiju.skyBeam > 0 {
            let gauge = signals.utilization.map { "GPU util \(Int(($0 * 100).rounded()))%" }
                ?? "\(signals.usedGPUs)/\(signals.totalGPUs) GPUs allocated"
            let own = signals.ownJobs > 0 ? " · \(signals.ownJobs) own \(signals.ownJobs == 1 ? "job" : "jobs")" : ""
            out.kaiju.reasonText = "Kaiju · \(breath || eldritch || showcase == .kaijuBeam ? "sky-breath" : "dorsal plates charging")"
                + " · \(gauge)\(own)"
        }
        let facing = CGVector(dx: kaiju.heading < 0 ? 0 : 1, dy: kaiju.heading < 0 ? 1 : 0)
        let ufoPoint = out.alien.map { CGPoint(x: $0.ufo.x, y: $0.ufo.y) } ?? CGPoint(x: patrol.x, y: patrol.y)
        for target in [ufoPoint, ferry].compactMap({ $0 }) {
            let dx = target.x - kaiju.x, dy = target.y - kaiju.y
            let distance = hypot(dx, dy)
            guard distance > 3, distance < 45 else { continue }
            let cross = facing.dx * dy - facing.dy * dx
            let dot = facing.dx * dx + facing.dy * dy
            if dot > -distance * 0.2, abs(cross) > distance * 0.26 {
                out.kaiju.glance = cross > 0 ? 1 : -1
                break
            }
        }

        // Cthulhu: rises from the lagoon as load, queue and heat climb.
        let omens = CitySkyOmens(signals: signals, showcase: showcase)
        if let stage = omens.abyss, let site = layout.abyss {
            out.cthulhu = .init(site: site, stage: stage, rise: stage == .risen ? 1 : 0.3, clock: now,
                                reasonText: cthulhuText(stage, signals), monoliths: layout.abyssMonoliths)
        }

        // The Yellow King: drained or failed work, a lapsing lease, or stale
        // telemetry. He hovers beside the first faulted node, else the omen.
        if omens.carcosa {
            let site = signals.faults.lazy.compactMap { $0.plotID.flatMap { layout.kingSites[$0] } }.first ?? sites.omen
            if let site {
                let count = signals.faults.count
                let labels = signals.faults.prefix(2).map(\.label)
                var reason = labels.isEmpty ? "The Yellow King · watching the plaza"
                    : "The Yellow King · " + labels.joined(separator: " · ")
                if count > 2 { reason += " · +\(count - 2) more" }
                out.yellowKing = .init(x: site.x, y: site.y,
                                       z: 0.34 + (reduceMotion ? 0 : 0.1 * CGFloat(sin(now * 1.1))),
                                       intensity: count == 0 ? 0.8 : min(1, 0.45 + 0.2 * Double(count - 1)),
                                       clock: now, reasonText: reason)
                out.startle.append(site)
            }
        }

        // Moss Golem: wards against the eldritch and storms; calm runes and
        // songbirds only while the cluster is healthy.
        var threats: [String] = []
        if let cthulhu = out.cthulhu { threats.append(cthulhu.stage == .risen ? "risen Cthulhu" : "stirring Cthulhu") }
        if out.yellowKing != nil { threats.append("the Yellow King") }
        if !out.zombies.isEmpty { threats.append("shamblers") }
        if policy.golemStormWard { threats.append("the storm") }
        let ward = !threats.isEmpty || showcase == .golemWard
        let healthy = signals.faults.isEmpty && signals.tier <= .active && !policy.wet
        out.golem.ward = ward ? 1 : 0
        out.golem.center = layout.wardCenter
        out.golem.radius = layout.wardRadius
        out.golem.runes = healthy && !ward ? 1 : (showcase == .golemWard ? 0.6 : 0)
        out.golem.birds = healthy && policy.golemBirds && !ward ? 2 : 0
        if ward {
            out.golem.reasonText = threats.isEmpty ? "Moss Golem · warding the town"
                : "Moss Golem · warding against \(threats.joined(separator: ", "))"
        } else if out.golem.runes > 0 {
            out.golem.reasonText = "Moss Golem · calm runes · cluster healthy (0 faults)"
        }

        // Sky-Dragon: a clean completion, or a lap of healthy headroom.
        var flight: (into: TimeInterval, reason: String)?
        let headroomText = "Sky-Dragon · \(signals.freeGPUs)/\(signals.totalGPUs) GPUs free"
        if showcase == .dragon {
            flight = (dragonFlight * 0.807, signals.completed.map { "Sky-Dragon · job \($0.jobID) completed" } ?? headroomText)
        } else if live, !reduceMotion, policy.balloonsFlying {
            if let into = age(signals.completed?.at), into < dragonFlight, let job = signals.completed {
                flight = (into, "Sky-Dragon · job \(job.jobID) completed")
            } else if signals.totalGPUs > 0, signals.freeFraction >= 0.25, signals.faults.isEmpty {
                let into = now.truncatingRemainder(dividingBy: headroomDragonPeriod)
                if into < dragonFlight { flight = (into, headroomText) }
            }
        }
        if let flight, layout.dragonPath.count >= 2 {
            let u = flight.into / dragonFlight
            let (point, tangent) = along(layout.dragonPath, fraction: u)
            let fade = window(u, 0, 0.08) * (1 - window(u, 0.92, 1))
            out.dragon = .init(x: point.x, y: point.y,
                               z: 26 + 1.6 * CGFloat(sin(flight.into * 0.7)),
                               heading: atan2(tangent.dy, tangent.dx),
                               wing: (flight.into * 0.85).truncatingRemainder(dividingBy: 1),
                               opacity: fade, reasonText: flight.reason)
        }

        // Free headroom controls the size of the dancing swarm.
        if let ring = sites.fairyRing {
            let free = signals.freeGPUs
            let share = signals.totalGPUs > 0 ? ease(window(signals.freeFraction, 0, 0.5)) : 0
            out.fairy = .init(center: ring, glow: share * max(0.35, policy.fairyGlow),
                              reasonText: free > 0 ? "Fairy Ring · \(free) \(free == 1 ? "GPU" : "GPUs") free"
                                  : "Fairy Ring · dormant · every GPU busy")
        }

        if !out.zombies.isEmpty {
            out.startleReason = "Hurrying away from a shambler"
        } else if out.yellowKing != nil {
            out.startleReason = "Keeping clear of the Yellow King"
        } else if out.alien != nil {
            out.startleReason = "Spotted an alien scout"
        }
        return out
    }

    static func meteorText(_ job: CityMythicSignals.JobBeat) -> String {
        "Meteor · job \(job.jobID) launched (\(job.user))" + (job.gpus > 1 ? " · \(job.gpus) GPUs" : "")
    }

    static func cthulhuText(_ stage: CityFantasyFrame.Cthulhu.Stage, _ signals: CityMythicSignals) -> String {
        var parts: [String] = []
        let gpus = signals.totalGPUs > 0 ? "\(signals.usedGPUs)/\(signals.totalGPUs) GPUs" : nil
        let hot = signals.hottest.map { hottest in
            let n = signals.hot.count
            return "\(n) hot \(n == 1 ? "GPU" : "GPUs") (\(Int(hottest.celsius.rounded()))°C)"
        }
        let queued = signals.pendingGPU > 0 ? "\(signals.pendingGPU) queued" : nil
        if stage == .risen {
            parts = [gpus, queued, hot].compactMap { $0 }
        } else {
            parts = [hot, signals.pendingGPU >= 3 ? queued : nil].compactMap { $0 }
            if parts.isEmpty, let gpus { parts.append(gpus) }
        }
        if parts.isEmpty { parts.append(signals.tier == .storm ? "storm tide" : "the deep stirs") }
        return "Cthulhu \(stage == .risen ? "risen" : "stirring") · " + parts.joined(separator: " · ")
    }

    /// Pixel shooting stars for the backdrop: a burst when a job completes
    /// on a clear night, and a steady trickle while GPUs stand open. Pure in
    /// (date, policy, signals, showcase).
    static func shootingStars(date: Date, policy: CityWorldPolicy, signals: CityMythicSignals,
                              showcase: CityFantasyShowcase?, reduceMotion: Bool) -> [CityFantasyFrame.ShootingStar] {
        let staged = showcase == .meteor || showcase == .alien
        guard !reduceMotion || staged else { return [] }
        var stars: [CityFantasyFrame.ShootingStar] = []
        func star(slot: String, cycle: Int, progress: Double) {
            let seed = hash("star\(slot)", cycle)
            let sx = 0.12 + 0.76 * seed
            let sy = 0.04 + 0.16 * hash("stary\(slot)", cycle)
            let dir: CGFloat = seed < 0.5 ? 1 : -1
            let length = 0.10 + 0.08 * hash("starl\(slot)", cycle)
            stars.append(.init(start: CGPoint(x: sx, y: sy),
                               end: CGPoint(x: sx + Double(dir) * length, y: sy + length * 0.42),
                               progress: progress))
        }
        if showcase == nil, !policy.wet, policy.night >= 0.35, let job = signals.completed {
            let since = date.timeIntervalSince(job.at)
            if since >= 0, since < completionStarBurst {
                let cycle = Int(job.at.timeIntervalSinceReferenceDate)
                for k in 0..<3 {
                    let into = since - Double(k) * 0.7
                    if into >= 0, into < 1.1 { star(slot: "done\(k)", cycle: cycle, progress: into / 1.1) }
                }
            }
        }
        let open = signals.freeGPUs > 0
        guard staged || (showcase == nil && policy.shootingStars && open) else { return stars }
        let clock = staged ? 4.5 : date.timeIntervalSinceReferenceDate
        let slots = staged || signals.freeFraction >= 0.5 ? 2 : 1
        for (slot, period) in [11.0, 17.0].prefix(slots).enumerated() {
            let cycle = Int(floor(clock / period))
            let into = clock - Double(cycle) * period
            guard into < 1.1 else { continue }
            star(slot: "\(slot)", cycle: cycle, progress: into / 1.1)
        }
        return stars
    }

    static func alienFrame(landing: CityFantasySites.Landing, elapsed e: TimeInterval,
                           patrol: CityWhimsy.UFOEvent, scouts count: Int,
                           reason: String) -> CityFantasyFrame.AlienVisit {
        let hoverZ: CGFloat = 13
        let approach = ease(window(e, 0, 5)) * (1 - ease(window(e, 35, 40)))
        let ufo = CityWhimsy.UFOEvent(
            x: patrol.x + (landing.center.x - patrol.x) * approach,
            y: patrol.y + (landing.center.y - patrol.y) * approach,
            altitude: patrol.altitude + (hoverZ - patrol.altitude) * approach,
            beam: CGFloat(max(0.5 * window(e, 5, 6.2) * (1 - window(e, 33.5, 35)), patrol.beam * (1 - approach))),
            tint: .cyan,
            reasonText: reason
        )
        let beam = window(e, 5, 6.2) * (1 - window(e, 33.5, 35))
        let dx = landing.inspect.x - landing.center.x, dy = landing.inspect.y - landing.center.y
        let length = max(0.001, hypot(dx, dy))
        let side = CGVector(dx: -dy / length, dy: dx / length)
        var scouts: [CityFantasyFrame.Actor] = []
        for index in 0..<count {
            let lane: CGFloat = count == 1 ? 0 : (index == 0 ? -0.42 : 0.42)
            let down = window(e, 5.4 + Double(index), 7.4 + Double(index))
            let up = window(e, 31 + Double(index) * 0.6, 33 + Double(index) * 0.6)
            let out = ease(window(e, 8.5, 15))
            let back = ease(window(e, 25, 30.5))
            let travel = out * (1 - back)
            let walking = (e > 8.5 && e < 15) || (e > 25 && e < 30.5)
            let x = landing.center.x + dx * CGFloat(travel) + side.dx * lane
            let y = landing.center.y + dy * CGFloat(travel) + side.dy * lane
            let heading: CGFloat = e > 25 && e < 30.5 ? atan2(-dy, -dx) : atan2(dy, dx)
            let inspecting = e >= 15 && e < 25
            let emote: CityFantasyFrame.Emote? = inspecting && (index == 0 || e > 18) ? .question : nil
            let lift = CGFloat(1 - down) * 5 + CGFloat(up) * 5
            scouts.append(.init(x: x, y: y, z: lift, heading: heading,
                                phase: (e * 1.6 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1),
                                opacity: down * (1 - up), emote: emote, walking: walking))
        }
        return .init(landing: landing, ufo: ufo, beam: beam, scouts: scouts, elapsed: e, reasonText: reason)
    }

    /// Ping-pong along a lamp-free run: a shambler reaching the light turns
    /// back into the dark.
    static func shamble(route: [CGPoint], distance: CGFloat, phase: Double) -> CityFantasyFrame.Actor {
        let length = CGFloat(max(1, route.count - 1)) * 0.25
        let lap = distance.truncatingRemainder(dividingBy: 2 * length)
        let forward = lap <= length
        let along = forward ? lap : 2 * length - lap
        let index = min(route.count - 1, max(0, Int(along / 0.25)))
        let next = min(route.count - 1, index + 1)
        let p = route[index], q = route[next]
        let u = min(1, max(0, along / 0.25 - CGFloat(index)))
        let dx = (q.x - p.x) * (forward ? 1 : -1), dy = (q.y - p.y) * (forward ? 1 : -1)
        return .init(x: p.x + (q.x - p.x) * u, y: p.y + (q.y - p.y) * u, z: 0, heading: atan2(dy, dx),
                     phase: phase.truncatingRemainder(dividingBy: 1), walking: true)
    }

    static func along(_ path: [CGPoint], fraction: Double) -> (CGPoint, CGVector) {
        var lengths: [CGFloat] = []
        for (a, b) in zip(path, path.dropFirst()) { lengths.append(hypot(b.x - a.x, b.y - a.y)) }
        let total = lengths.reduce(0, +)
        var remaining = CGFloat(min(max(fraction, 0), 1)) * total
        for (index, length) in lengths.enumerated() {
            let a = path[index], b = path[index + 1]
            if remaining <= length || index == lengths.count - 1 {
                let u = length > 0 ? min(1, remaining / length) : 0
                return (CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u),
                        CGVector(dx: b.x - a.x, dy: b.y - a.y))
            }
            remaining -= length
        }
        return (path.last ?? .zero, CGVector(dx: 1, dy: 0))
    }
}
