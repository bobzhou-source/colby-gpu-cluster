import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityFantasyDirectorTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private struct Fixture {
        let name: String
        let scape: CityScape
        let paths: CitySceneStaticPaths
        let layout: CityFantasyLayout
    }

    private func fixture(_ name: String, _ snapshot: ClusterSnapshot, drainFirstPlot: Bool = false) -> Fixture {
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let drained = drainFirstPlot ? scape.plots.filter { !$0.isCivic }.prefix(1).map(\.id) : []
        let layout = CityWorldSimulation().fantasyLayout(scape: scape, staticPaths: paths, drained: drained)
        return Fixture(name: name, scape: scape, paths: paths, layout: layout)
    }

    private lazy var colby = fixture("Colby", CityRenderHarness.colbySnapshot(date: now))
    private lazy var demo = fixture("Demo", CityRenderHarness.demoSnapshot(date: now))

    private func frame(_ f: Fixture, at offset: TimeInterval, t: Double, night: Double,
                       tier: WeatherTier = .calm, showcase: CityFantasyShowcase? = nil) -> CityFantasyFrame {
        let date = now.addingTimeInterval(offset)
        let policy = CityWorldPolicy(night: night, weatherTier: tier, storm: tier == .storm, wind: 0.2, dayFraction: t)
        let bounds = f.paths.groundWorldBounds
        return CityFantasyDirector.frame(
            layout: f.layout, date: date, dayFraction: t, policy: policy, mood: .calm, showcase: showcase,
            reduceMotion: false,
            patrol: CityWhimsy.ufoEvent(date: date, reduceMotion: false, bounds: bounds),
            kaiju: CityWhimsy.KaijuPose(x: bounds.midX, y: bounds.midY, heading: -1, bob: 0),
            ferry: nil
        )
    }

    // MARK: Gating

    func testCalmClearDayStaysSereneAndUncluttered() {
        let policy = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0.2, dayFraction: 0.55)
        XCTAssertFalse(policy.alienVisitsAllowed || policy.meteorsAllowed || policy.zombieHour || policy.golemStormWard
            || policy.shootingStars || policy.kaijuSkyBeam)
        XCTAssertEqual(policy.dragonGlide, 0)
        for f in [colby, demo] {
            for offset in stride(from: 0.0, to: 3_600, by: 7) {
                let out = frame(f, at: offset, t: 0.55, night: 0)
                XCTAssertTrue(out.isQuiet, "\(f.name) +\(offset)s: a fantasy vignette leaked into a calm clear day")
                XCTAssertTrue(out.startle.isEmpty && out.studySite == nil, f.name)
                XCTAssertEqual(out.fairy?.glow ?? 0, 0, f.name)
                XCTAssertNotNil(out.fairy, "\(f.name): the mushroom ring is a quiet daytime detail")
            }
        }
    }

    func testStormsBlockSkyEventsAndRaiseTheGolemWard() {
        let f = colby
        let policy = CityWorldPolicy(night: 1, weatherTier: .storm, storm: true, wind: 0.8, dayFraction: 0.02)
        XCTAssertTrue(policy.golemStormWard)
        XCTAssertFalse(policy.alienVisitsAllowed || policy.meteorsAllowed)
        for offset in stride(from: 0.0, to: 3_600, by: 5) {
            let out = frame(f, at: offset, t: 0.02, night: 1, tier: .storm)
            XCTAssertTrue(out.stars.isEmpty, "No shooting stars in a storm")
            XCTAssertNil(out.alien)
            XCTAssertNil(out.meteor)
            XCTAssertNil(out.dragon)
            XCTAssertGreaterThan(out.golem.ward, 0.5, "+\(offset)s: storms raise the golem ward")
            XCTAssertEqual(out.golem.birds, 0, "Birds shelter in storms")
        }
    }

    func testClearNightEventuallyShowsEveryNocturnalVignette() {
        let f = fixture("Colby drained", CityRenderHarness.colbySnapshot(date: now), drainFirstPlot: true)
        var stars = false, alien = false, meteor = false, zombies = false, poof = false
        for offset in stride(from: 0.0, to: 3_600, by: 2) {
            let out = frame(f, at: offset, t: 0.0, night: 1)
            stars = stars || !out.stars.isEmpty
            alien = alien || out.alien != nil
            meteor = meteor || out.meteor != nil
            zombies = zombies || !out.zombies.isEmpty
            XCTAssertNil(out.dragon, "The dragon only glides at golden hour")
            XCTAssertLessThanOrEqual(out.zombies.count, 4)
            if !out.zombies.isEmpty { XCTAssertGreaterThanOrEqual(out.zombies.count, 2) }
        }
        // Just before first light the window closes with the dawn poof.
        for offset in stride(from: 0.0, to: 1_000, by: 1) {
            let out = frame(f, at: offset, t: 0.21 - 2 / 86_400, night: 0.8)
            poof = poof || out.zombies.contains { $0.poof != nil }
        }
        XCTAssertTrue(stars && alien && meteor && zombies, "stars \(stars) alien \(alien) meteor \(meteor) zombies \(zombies)")
        XCTAssertTrue(poof, "Shamblers poof into smoke at dawn instead of vanishing")
    }

    func testZombiesAndDragonNeverAppearInDaylight() {
        for t in stride(from: 0.35, through: 0.65, by: 0.05) {
            for offset in stride(from: 0.0, to: 2_400, by: 11) {
                let out = frame(colby, at: offset, t: t, night: 0)
                XCTAssertTrue(out.zombies.isEmpty, "t \(t): zombies in daytime")
                XCTAssertNil(out.dragon, "t \(t): the dragon is a golden-hour vignette")
            }
        }
        var dragon = false
        for offset in stride(from: 0.0, to: 600, by: 3) {
            dragon = dragon || frame(colby, at: offset, t: 0.78, night: 0.4).dragon != nil
        }
        XCTAssertTrue(dragon, "The dragon glides at dusk")
    }

    // MARK: Occupancy

    func testFantasySitesAreClearOnColbyAndDemo() {
        for f in [colby, demo] {
            let sites = f.layout.sites
            XCTAssertNotNil(sites.fairyRing, f.name)
            XCTAssertNotNil(sites.crater, f.name)
            XCTAssertNotNil(sites.landing, f.name)
            let bounds = f.paths.groundWorldBounds
            var violations: [String] = []
            for site in sites.footprints {
                let padded = site.rect.insetBy(dx: -CityFantasySites.siteGap, dy: -CityFantasySites.siteGap)
                XCTAssertTrue(bounds.contains(padded), "\(f.name) \(site.name) leaves the ground plate")
                for footprint in f.paths.occupancy.footprints
                where CityWhimsy.meadowActivityBlockers.contains(footprint.tag) && footprint.rect != site.rect
                    && footprint.rect.intersects(padded) {
                    violations.append("\(site.name) x \(footprint.tag)")
                }
                if f.paths.occupancy.touchesWater(site.rect, margin: CityFantasySites.siteGap) {
                    violations.append("\(site.name) x water")
                }
            }
            XCTAssertEqual(violations, [], f.name)
            let fairy = sites.fairyRing!
            let wood = f.paths.occupancy.footprints.filter { $0.tag == .woodland }.map { footprint in
                hypot(max(footprint.rect.minX - fairy.x, 0, fairy.x - footprint.rect.maxX),
                      max(footprint.rect.minY - fairy.y, 0, fairy.y - footprint.rect.maxY))
            }.min()
            XCTAssertLessThan(wood ?? .infinity, 4, "\(f.name): the fairy ring sits in a woodland meadow")
        }
    }

    func testShamblersKeepToWalkwaysAndOutsideLampsAndWards() {
        let f = fixture("Colby drained", CityRenderHarness.colbySnapshot(date: now), drainFirstPlot: true)
        let asphalt: Set<CityOccupancy.Tag> = [.road, .avenue, .parkingLot, .parkingDriveway]
        let lamps = f.scape.lamps.map { CGPoint(x: $0.0, y: $0.1) }
        XCTAssertFalse(f.layout.zombieRoutes.isEmpty)
        for route in f.layout.zombieRoutes {
            for p in route {
                XCTAssertFalse(f.paths.occupancy.footprints.contains { asphalt.contains($0.tag) && $0.rect.contains(p) },
                               "Shambler route crosses asphalt at \(p)")
                for lamp in lamps {
                    XCTAssertGreaterThanOrEqual(hypot(lamp.x - p.x, lamp.y - p.y), CityFantasyLayout.lampKeepAway)
                }
                XCTAssertGreaterThan(hypot(p.x - f.layout.wardCenter.x, p.y - f.layout.wardCenter.y), f.layout.wardRadius)
            }
        }
    }

    // MARK: Determinism and scale

    func testFramesAreDeterministicAcrossFreshSimulations() {
        let a = fixture("A", CityRenderHarness.colbySnapshot(date: now))
        let b = fixture("B", CityRenderHarness.colbySnapshot(date: now))
        XCTAssertEqual(a.layout.sites, b.layout.sites)
        XCTAssertEqual(a.layout.zombieRoutes, b.layout.zombieRoutes)
        for offset in stride(from: 0.0, to: 1_800, by: 13) {
            for (t, night) in [(0.0, 1.0), (0.78, 0.4), (0.55, 0.0)] {
                XCTAssertEqual(frame(a, at: offset, t: t, night: night), frame(b, at: offset, t: t, night: night))
            }
            for showcase in CityFantasyShowcase.allCases {
                XCTAssertEqual(frame(a, at: offset, t: 0.02, night: 1, showcase: showcase),
                               frame(b, at: offset, t: 0.02, night: 1, showcase: showcase))
            }
        }
    }

    func testEveryShowcaseProducesItsVignette() {
        for showcase in CityFantasyShowcase.allCases {
            let out = frame(colby, at: 0, t: 0.02, night: 1, showcase: showcase)
            switch showcase {
            case .alien:
                XCTAssertNotNil(out.alien)
                XCTAssertTrue((1...2).contains(out.alien?.scouts.count ?? 0))
            case .meteor: XCTAssertNotNil(out.meteor)
            case .zombies: XCTAssertTrue((2...4).contains(out.zombies.count), "\(out.zombies.count)")
            case .kaijuBeam: XCTAssertGreaterThan(out.kaiju.skyBeam, 0)
            case .golemWard: XCTAssertGreaterThan(out.golem.ward, 0)
            case .dragon: XCTAssertNotNil(out.dragon)
            }
        }
    }

    func testActorsMatchCityScale() {
        let unit = CitySpriteAtlas.groundTexelsPerWorldUnit
        for beat in 0..<4 {
            for walking in [false, true] {
                for scanning in [false, true] {
                    let scout = CityVoxelFantasy.scout(beat: beat, walking: walking, scanning: scanning)
                    XCTAssertEqual(scout.worldExtent.height * unit, CGFloat(CityFantasyDirector.scoutTexels), accuracy: 0.01)
                }
            }
            for variant in 0..<2 {
                // Standing beats are exact human height; the bob sinks the knees one texel.
                let zombie = CityVoxelFantasy.zombie(beat: beat, variant: variant)
                let expected = CityScale.humanHeightTexels - (beat & 1)
                XCTAssertEqual(zombie.worldExtent.height * unit, CGFloat(expected), accuracy: 0.01,
                               "Shamblers stand at exact human height")
            }
        }
        XCTAssertEqual(CityFantasyDirector.scoutTexels, 22)
        XCTAssertEqual(CGFloat(CityFantasyDirector.scoutTexels) / unit, 0.61, accuracy: 0.005)
        XCTAssertEqual(CGFloat(CityScale.humanHeightTexels) / unit, 0.67, accuracy: 0.005)
    }
}
