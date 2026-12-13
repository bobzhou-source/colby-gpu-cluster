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
    /// Every site keeps this much open meadow around its footprint.
    static let siteGap: CGFloat = 0.5

    var fairyRing: CGPoint?
    var crater: CGPoint?
    var landing: Landing?

    /// Footprints the placement audit checks, by name.
    var footprints: [(name: String, rect: CGRect)] {
        var out: [(String, CGRect)] = []
        if let fairyRing { out.append(("fairy-ring", Self.square(fairyRing, Self.fairyHalf))) }
        if let crater { out.append(("meteor-crater", Self.square(crater, Self.craterHalf))) }
        if let landing { out.append(("alien-landing", Self.square(landing.center, Self.landingHalf))) }
        return out
    }

    static func square(_ center: CGPoint, _ half: CGFloat) -> CGRect {
        CGRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fairyRing == rhs.fairyRing && lhs.crater == rhs.crater && lhs.landing == rhs.landing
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
    /// Radius of the golem's ground ward ring, in world units.
    let wardRadius: CGFloat
    let drainedPlotIDs: [String]

    static let lampKeepAway: CGFloat = 1.7
    static let shambleSpeed: CGFloat = 0.42

    @MainActor static func make(scape: CityScape, staticPaths: CitySceneStaticPaths, graph: CityNavGraph,
                     drainedPlotIDs: [String]) -> CityFantasyLayout {
        let sites = staticPaths.placement.fantasy
        let bounds = staticPaths.groundWorldBounds
        let golem = CityRenderer.sleepingTitanGeometry(worldBounds: bounds)
        let offset = CityRenderer.titanSpriteWorldOffset(for: golem, scape: scape, staticPaths: staticPaths)
        let titan = golem.worldFootprintBounds.offsetBy(dx: offset.width, dy: offset.height)
        let ward = CGPoint(x: titan.midX, y: titan.midY)
        let wardRadius = hypot(titan.width, titan.height) * 0.31 + 1.5
        let lamps = scape.lamps.map { CGPoint(x: $0.0, y: $0.1) }

        // Shambler beats: from drained plots, else the town's outskirts.
        var seeds: [CGPoint] = drainedPlotIDs.compactMap { id in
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

        // The dragon rides the thermals over the northern ridge, crosses the
        // river and sails off over the far ridge.
        let mountains = staticPaths.mountains.sorted { ($0.x + $0.y, $0.x) < ($1.x + $1.y, $1.x) }
        let river = CityScape.riverCenter(0.12)
        let west = mountains.first.map { CGPoint(x: $0.x - 6, y: $0.y + 4) } ?? CGPoint(x: bounds.minX + 20, y: bounds.minY + 30)
        let east = mountains.dropFirst().first.map { CGPoint(x: $0.x + 4, y: $0.y - 6) }
            ?? CGPoint(x: bounds.maxX - 30, y: bounds.minY + 10)
        let dragon = [
            CGPoint(x: west.x - 18, y: west.y + 10), west,
            CGPoint(x: river.x, y: river.y), east,
            CGPoint(x: east.x + 18, y: east.y - 10),
        ]
        return CityFantasyLayout(sites: sites, zombieRoutes: routes, studySpots: spots,
                                 dragonPath: dragon, wardCenter: ward, wardRadius: wardRadius,
                                 drainedPlotIDs: drainedPlotIDs)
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
    }

    struct Meteor: Sendable, Equatable {
        let site: CGPoint
        /// 0...1 while the fireball falls.
        let fall: Double?
        /// 0...1 dust and spark ring after impact.
        let impact: Double?
        /// 0...1 crater visibility; fades back to meadow as it cools.
        let crater: Double
        /// 1 white-hot, 0 cold glass.
        let heat: Double
        let elapsed: TimeInterval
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
    }

    struct Golem: Sendable, Equatable {
        var runes: Double = 0
        var birds = 0
        var ward: Double = 0
        /// Ward ring center and radius in world units.
        var center: CGPoint = .zero
        var radius: CGFloat = 0
    }

    struct Dragon: Sendable, Equatable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let heading: CGFloat
        let wing: Double
        let opacity: Double
    }

    struct FairyRing: Sendable, Equatable {
        let center: CGPoint
        let glow: Double
    }

    var alien: AlienVisit?
    var meteor: Meteor?
    var stars: [ShootingStar] = []
    var zombies: [Zombie] = []
    var kaiju = Kaiju()
    var golem = Golem()
    var dragon: Dragon?
    var fairy: FairyRing?
    /// Walkers near these points hurry away with a "!".
    var startle: [CGPoint] = []
    /// Scholars walk over to study this crater while it smokes.
    var studySite: CGPoint?

    static let empty = CityFantasyFrame()

    /// True when nothing but the always-on quiet details (golem runes and
    /// birds, the daytime mushroom ring) is showing.
    var isQuiet: Bool {
        alien == nil && meteor == nil && stars.isEmpty && zombies.isEmpty && kaiju.skyBeam == 0
            && golem.ward == 0 && dragon == nil && (fairy?.glow ?? 0) == 0
    }
}

enum CityFantasyDirector {
    static let alienPeriod: TimeInterval = 300
    static let alienVisit: TimeInterval = 40
    static let meteorPeriod: TimeInterval = 600
    static let meteorLife: TimeInterval = 190
    static let kaijuBeamPeriod: TimeInterval = 26
    static let dragonPeriod: TimeInterval = 90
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

    static func frame(
        layout: CityFantasyLayout,
        date: Date,
        dayFraction t: Double,
        policy: CityWorldPolicy,
        mood: ClusterMood,
        showcase: CityFantasyShowcase?,
        reduceMotion: Bool,
        patrol: CityWhimsy.UFOEvent,
        kaiju: CityWhimsy.KaijuPose,
        ferry: CGPoint?
    ) -> CityFantasyFrame {
        var out = CityFantasyFrame()
        let now = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let sites = layout.sites

        // Alien scouts.
        if let landing = sites.landing {
            let cycle = Int(floor(now / alienPeriod))
            var elapsed: TimeInterval?
            if showcase == .alien {
                elapsed = 18
            } else if showcase == nil, policy.alienVisitsAllowed, !reduceMotion, hash("alien", cycle) < 0.5 {
                let into = now - Double(cycle) * alienPeriod
                if into < alienVisit { elapsed = into }
            }
            if let elapsed {
                let scoutCount = showcase == .alien ? 2 : 1 + Int(hash("scouts", cycle) * 2)
                out.alien = alienFrame(landing: landing, elapsed: elapsed, patrol: patrol, scouts: scoutCount)
                for scout in out.alien!.scouts where scout.opacity > 0.5 && scout.z < 0.1 {
                    out.startle.append(CGPoint(x: scout.x, y: scout.y))
                }
            }
        }

        // Shooting stars (drawn by the backdrop) and the meteor.
        out.stars = shootingStars(date: date, policy: policy, showcase: showcase, reduceMotion: reduceMotion)
        if let site = sites.crater {
            var elapsed: TimeInterval?
            if showcase == .meteor {
                elapsed = 42
            } else if showcase == nil, policy.meteorsAllowed || (policy.night > 0.3 && !policy.wet) {
                let cycle = Int(floor(now / meteorPeriod))
                let into = now - Double(cycle) * meteorPeriod
                // Only a strike that began inside a starry window lands.
                if into < meteorLife, hash("meteor", cycle) < 0.5,
                   policy.meteorsAllowed || into > 4 {
                    elapsed = into
                }
            }
            if let elapsed {
                let fall = elapsed < 2.2 ? elapsed / 2.2 : nil
                let impact = elapsed >= 2.2 && elapsed < 4.6 ? (elapsed - 2.2) / 2.4 : nil
                let crater = elapsed < 2.2 ? 0 : 1 - window(elapsed, 150, meteorLife)
                let heat = elapsed < 2.2 ? 1 : 1 - 0.85 * window(elapsed, 4, 150)
                out.meteor = .init(site: site, fall: fall, impact: impact, crater: crater, heat: heat, elapsed: elapsed)
                if elapsed > 6 && elapsed < 150 { out.studySite = site }
            }
        }

        // Shamblers.
        let zombieWindow = zombieRemaining(now: now, t: t, policy: policy, drained: !layout.drainedPlotIDs.isEmpty)
        let zombiesOn = showcase == .zombies || (showcase == nil && !reduceMotion && zombieWindow != nil)
        if zombiesOn, !layout.zombieRoutes.isEmpty {
            let remaining = showcase == .zombies ? 60 : zombieWindow ?? 0
            let poof = remaining < 3.5 ? 1 - remaining / 3.5 : nil
            let count = min(4, max(2, 2 + layout.drainedPlotIDs.count))
            let clock = showcase == .zombies ? 31.0 : now
            for index in 0..<count {
                let route = layout.zombieRoutes[index % layout.zombieRoutes.count]
                let offset = CGFloat(index / layout.zombieRoutes.count) * 3.1 + CGFloat(index) * 1.3
                let actor = shamble(route: route, distance: CGFloat(clock) * CityFantasyLayout.shambleSpeed + offset,
                                    phase: clock * 0.9 + Double(index) * 0.37)
                out.zombies.append(.init(actor: actor, poof: poof))
                if poof == nil { out.startle.append(CGPoint(x: actor.x, y: actor.y)) }
            }
        }

        // Kaiju: dorsal charge and a skyward atomic beam under heavy load.
        if showcase == .kaijuBeam {
            out.kaiju.skyBeam = 0.95
            out.kaiju.charge = 1
        } else if showcase == nil, policy.kaijuSkyBeam, !reduceMotion, kaiju.state != .roarSalute {
            let into = now.truncatingRemainder(dividingBy: kaijuBeamPeriod)
            out.kaiju.charge = window(into, 0, 2) * (1 - window(into, 5.5, 7))
            if into > 2, into < 5.5 { out.kaiju.skyBeam = CGFloat(sin((into - 2) / 3.5 * .pi)) }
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

        // Moss Golem.
        let ward = policy.golemStormWard || !out.zombies.isEmpty || showcase == .golemWard
        out.golem.ward = ward ? 1 : 0
        out.golem.center = layout.wardCenter
        out.golem.radius = layout.wardRadius
        out.golem.runes = policy.golemRunes && !ward ? 1 : (showcase == .golemWard ? 0.6 : 0)
        out.golem.birds = policy.golemBirds && !ward ? 2 : 0

        // Golden-hour sky dragon.
        let glide = showcase == .dragon ? 1 : (showcase == nil && !reduceMotion ? policy.dragonGlide : 0)
        if glide > 0, layout.dragonPath.count >= 2 {
            let into = showcase == .dragon ? dragonFlight * 0.46 : now.truncatingRemainder(dividingBy: dragonPeriod)
            if into < dragonFlight {
                let u = into / dragonFlight
                let (point, tangent) = along(layout.dragonPath, fraction: u)
                let fade = window(u, 0, 0.08) * (1 - window(u, 0.92, 1))
                out.dragon = .init(x: point.x, y: point.y,
                                   z: 17 + 1.6 * CGFloat(sin(into * 0.7)),
                                   heading: atan2(tangent.dy, tangent.dx),
                                   wing: (into * 0.85).truncatingRemainder(dividingBy: 1),
                                   opacity: fade * glide)
            }
        }

        if let ring = sites.fairyRing {
            out.fairy = .init(center: ring, glow: policy.fairyGlow)
        }
        return out
    }

    /// Pixel shooting stars for the backdrop: clear starry nights only.
    /// Normalized screen coordinates; pure in (date, policy, showcase).
    static func shootingStars(date: Date, policy: CityWorldPolicy, showcase: CityFantasyShowcase?,
                              reduceMotion: Bool) -> [CityFantasyFrame.ShootingStar] {
        let staged = showcase == .meteor || showcase == .alien
        guard policy.shootingStars || staged, !reduceMotion || staged else { return [] }
        let clock = staged ? 4.5 : date.timeIntervalSinceReferenceDate
        var stars: [CityFantasyFrame.ShootingStar] = []
        for (slot, period) in [11.0, 17.0].enumerated() {
            let cycle = Int(floor(clock / period))
            let into = clock - Double(cycle) * period
            guard into < 1.1 else { continue }
            let seed = hash("star\(slot)", cycle)
            let sx = 0.12 + 0.76 * seed
            let sy = 0.04 + 0.16 * hash("stary\(slot)", cycle)
            let dir: CGFloat = seed < 0.5 ? 1 : -1
            let length = 0.10 + 0.08 * hash("starl\(slot)", cycle)
            stars.append(.init(start: CGPoint(x: sx, y: sy),
                               end: CGPoint(x: sx + Double(dir) * length, y: sy + length * 0.42),
                               progress: into / 1.1))
        }
        return stars
    }

    /// Seconds left in the current shambler window, or nil outside one.
    /// A drained node keeps them out all deep night (gently pulsed); with
    /// no drain they only appear in a short window around midnight.
    static func zombieRemaining(now: TimeInterval, t: Double, policy: CityWorldPolicy, drained: Bool) -> TimeInterval? {
        guard policy.zombieHour else { return nil }
        let t = t - t.rounded(.down)
        let dawn = t < 0.5 ? (0.21 - t) * 86_400 : .infinity
        let period: TimeInterval = drained ? 960 : 1_200
        let open: TimeInterval = drained ? 600 : 300
        if !drained, !(t >= 0.965 || t < 0.04) { return nil }
        let into = now.truncatingRemainder(dividingBy: period)
        guard into < open else { return nil }
        return min(open - into, dawn)
    }

    static func alienFrame(landing: CityFantasySites.Landing, elapsed e: TimeInterval,
                           patrol: CityWhimsy.UFOEvent, scouts count: Int) -> CityFantasyFrame.AlienVisit {
        let hoverZ: CGFloat = 13
        let approach = ease(window(e, 0, 5)) * (1 - ease(window(e, 35, 40)))
        let ufo = CityWhimsy.UFOEvent(
            x: patrol.x + (landing.center.x - patrol.x) * approach,
            y: patrol.y + (landing.center.y - patrol.y) * approach,
            altitude: patrol.altitude + (hoverZ - patrol.altitude) * approach,
            beam: CGFloat(max(0.5 * window(e, 5, 6.2) * (1 - window(e, 33.5, 35)), patrol.beam * (1 - approach))),
            tint: .cyan,
            reasonText: "Landing a scout party"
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
        return .init(landing: landing, ufo: ufo, beam: beam, scouts: scouts, elapsed: e)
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
