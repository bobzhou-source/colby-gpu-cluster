import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityWorldDirectorTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private struct Fixture {
        let name: String
        let scape: CityScape
        let paths: CitySceneStaticPaths
        let layout: CityFantasyLayout

        /// First GPU plot: the node the fault tests haunt.
        var gpuPlot: CityPlot { scape.plots.first { !$0.isCivic }! }
        var gpuPlotCenter: CGPoint { CGPoint(x: gpuPlot.x + gpuPlot.w / 2, y: gpuPlot.y + gpuPlot.d / 2) }
    }

    private func fixture(_ name: String, _ snapshot: ClusterSnapshot, hauntFirstPlot: Bool = false) -> Fixture {
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let haunted = hauntFirstPlot ? scape.plots.filter { !$0.isCivic }.prefix(1).map(\.id) : []
        let layout = CityWorldSimulation().fantasyLayout(scape: scape, staticPaths: paths, haunted: haunted)
        return Fixture(name: name, scape: scape, paths: paths, layout: layout)
    }

    private lazy var colby = fixture("Colby", CityRenderHarness.colbySnapshot(date: now))
    private lazy var demo = fixture("Demo", CityRenderHarness.demoSnapshot(date: now))
    private lazy var colbyHaunted = fixture("Colby haunted", CityRenderHarness.colbySnapshot(date: now),
                                            hauntFirstPlot: true)

    /// Half of 16 GPUs free, nothing queued, no faults: a healthy cluster.
    private func healthy(tier: WeatherTier = .calm) -> CityMythicSignals {
        CityMythicSignals(totalGPUs: 16, usedGPUs: 8, pendingGPU: 0, load: 0.5, tier: tier)
    }

    private func frame(_ f: Fixture, at offset: TimeInterval, t: Double, night: Double,
                       tier: WeatherTier = .calm, signals: CityMythicSignals = CityMythicSignals(),
                       showcase: CityFantasyShowcase? = nil) -> CityFantasyFrame {
        let date = now.addingTimeInterval(offset)
        let policy = CityWorldPolicy(night: night, weatherTier: tier, storm: tier == .storm, wind: 0.2, dayFraction: t)
        let bounds = f.paths.groundWorldBounds
        let sky = CityWorldDirector.Sky(policy: policy, signals: signals, date: date, showcase: showcase, reduceMotion: false)
        return CityWorldDirector.vignettes(
            layout: f.layout, date: date, sky: sky, showcase: showcase,
            reduceMotion: false,
            patrol: CityWorldDirector.ufoEvent(date: date, reduceMotion: false, bounds: bounds),
            kaiju: CityWorldDirector.KaijuPose(x: bounds.midX, y: bounds.midY, heading: -1, bob: 0),
            plots: f.scape.plots
        )
    }

    func testQuietClusterOnACalmDayStaysSerene() {
        for f in [colby, demo] {
            for offset in stride(from: 0.0, to: 3_600, by: 7) {
                let out = frame(f, at: offset, t: 0.55, night: 0)
                XCTAssertTrue(out.isQuiet, "\(f.name) +\(offset)s: a vignette fired with no cluster signal")
                XCTAssertTrue(out.startle.isEmpty && out.studySite == nil, f.name)
                XCTAssertEqual(out.fairy?.glow ?? 0, 0, f.name)
                XCTAssertNotNil(out.fairy, "\(f.name): the mushroom ring is a quiet daytime detail")
            }
        }
    }

    func testHealthyIdleHasNoEldritchABrightFairyRingAndCalmRunes() {
        for f in [colby, demo] {
            for (t, night) in [(0.55, 0.0), (0.0, 1.0)] {
                for offset in stride(from: 0.0, to: 1_800, by: 9) {
                    let out = frame(f, at: offset, t: t, night: night, signals: healthy())
                    XCTAssertFalse(out.hasEldritch, "\(f.name) t \(t) +\(offset)s: eldritch on a healthy cluster")
                    XCTAssertNil(out.cthulhu)
                    XCTAssertNil(out.yellowKing)
                    XCTAssertNil(out.reasonText(for: .zombie))
                    XCTAssertEqual(out.golem.ward, 0)
                    XCTAssertEqual(out.golem.runes, 1, "Healthy clusters keep the golem's runes calm")
                    XCTAssertEqual(out.golem.reasonText, "Moss Golem · calm runes · cluster healthy (0 faults)")
                    XCTAssertGreaterThanOrEqual(out.fairy?.glow ?? 0, night > 0.5 ? 0.99 : 0.35,
                                                "Half the GPUs free lights the fairy ring")
                    XCTAssertEqual(out.fairy?.reasonText, "Fairy Ring · 8 GPUs free")
                }
            }
        }
        // The glow follows headroom: a full cluster leaves the ring dark.
        var full = healthy()
        full.usedGPUs = 16
        let dim = frame(colby, at: 0, t: 0, night: 1, signals: full)
        XCTAssertEqual(dim.fairy?.glow ?? 1, 0)
        XCTAssertEqual(dim.fairy?.reasonText, "Fairy Ring · dormant · every GPU busy")
    }

    func testStormQueueOrHeatRaisesCthulhu() {
        var storm = healthy(tier: .storm)
        storm.usedGPUs = 15
        storm.load = 0.94
        var queued = healthy(tier: .active)
        queued.pendingGPU = 7
        var hot = healthy(tier: .active)
        hot.hot = [.init(plotID: colby.gpuPlot.id, node: "n15", celsius: 76),
                   .init(plotID: colby.gpuPlot.id, node: "n15", celsius: 79)]
        let cases: [(String, CityMythicSignals, WeatherTier, String)] = [
            ("storm", storm, .storm, "Cthulhu risen · 15/16 GPUs"),
            ("queue", queued, .active, "Cthulhu risen · 8/16 GPUs · 7 queued"),
            ("heat", hot, .active, "Cthulhu risen · 8/16 GPUs · 2 hot GPUs (79°C)"),
        ]
        for f in [colby, demo] {
            for (name, signals, tier, text) in cases {
                let out = frame(f, at: 0, t: 0.02, night: 1, tier: tier, signals: signals)
                XCTAssertEqual(out.cthulhu?.stage, .risen, "\(f.name) \(name)")
                XCTAssertEqual(out.cthulhu?.site, f.layout.abyss, "\(f.name) \(name)")
                XCTAssertTrue(out.reasonText(for: .cthulhu)?.hasPrefix(text) == true,
                              "\(f.name) \(name): \(out.reasonText(for: .cthulhu) ?? "nil")")
                XCTAssertEqual(out.golem.ward, 1, "\(f.name) \(name): the golem wards against Cthulhu")
                XCTAssertTrue(out.golem.reasonText?.contains("risen Cthulhu") == true, f.name)
            }
        }
        var stirring = healthy(tier: .active)
        stirring.hot = [.init(plotID: colby.gpuPlot.id, node: "n15", celsius: 76)]
        let out = frame(colby, at: 0, t: 0.55, night: 0, tier: .active, signals: stirring)
        XCTAssertEqual(out.cthulhu?.stage, .stirring)
        XCTAssertEqual(out.cthulhu?.reasonText, "Cthulhu stirring · 1 hot GPU (76°C)")
    }

    func testOnlyCollapseSummonsTheKingAndDarkBlocksExposeNightInfection() throws {
        let f = colbyHaunted
        let plot = f.gpuPlot
        let node = plot.node.name
        let center = f.gpuPlotCenter
        var signals = healthy()
        signals.faults = [.init(kind: .lease, plotID: plot.id, label: "lease exp 9m"),
                          .init(kind: .failedJob, plotID: plot.id, label: "job 96199 FAILED")]
        signals.ruinTiers[plot.id] = .quarantined
        XCTAssertFalse(frame(f, at: 0, t: 0, night: 1, signals: signals).hasEldritch)
        signals.faults.append(.init(kind: .drained, plotID: plot.id, label: "\(node) drained"))
        signals.ruinTiers[plot.id] = .abandoned
        XCTAssertFalse(frame(f, at: 0, t: 0.55, night: 0, signals: signals).hasEldritch)
        let night = frame(f, at: 0, t: 0, night: 1, signals: signals)
        XCTAssertNil(night.yellowKing)
        XCTAssertEqual(night.reasonText(for: .zombie), "Shamblers · \(node) drained")
        signals.faults.append(.init(kind: .down, plotID: plot.id, label: "\(node) down"))
        signals.ruinTiers[plot.id] = .collapsed
        let collapse = frame(f, at: 0, t: 0, night: 1, signals: signals)
        let king = try XCTUnwrap(collapse.yellowKing)
        XCTAssertEqual(CGPoint(x: king.x, y: king.y), f.layout.kingSites[plot.id])
        XCTAssertLessThan(hypot(king.x - center.x, king.y - center.y), 17)
        XCTAssertEqual(collapse.reasonText(for: .yellowKing), "The Yellow King · \(node) down")
        XCTAssertEqual(collapse.reasonText(for: .zombie), "Shamblers · \(node) down")
        XCTAssertFalse(collapse.doomsday)
        XCTAssertEqual(collapse.golem.ward, 1)
        XCTAssertEqual(collapse.golem.runes, 0)
    }

    func testJobStartedDropsAMeteor() {
        var signals = healthy()
        for offset in stride(from: 0.0, to: 3_600, by: 5) {
            XCTAssertNil(frame(colby, at: offset, t: 0, night: 1, signals: signals).meteor,
                         "+\(offset)s: no meteor without a job launch")
        }
        signals.started = .init(jobID: "96211", user: "akim27", gpus: 2, own: false, plotIDs: [colby.gpuPlot.id],
                                at: now.addingTimeInterval(-1))
        XCTAssertNil(frame(colby, at: 0, t: 0.55, night: 0, signals: signals).meteor)
        XCTAssertNil(frame(colby, at: 0, t: 0, night: 1, tier: .storm, signals: signals).meteor)
        let falling = frame(colby, at: 0, t: 0, night: 1, signals: signals)
        XCTAssertNotNil(falling.meteor?.fall)
        XCTAssertEqual(falling.meteor?.grand, true, "Multi-GPU launches strike big")
        XCTAssertEqual(falling.reasonText(for: .meteor), "Meteor · job 96211 launched (akim27) · 2 GPUs")
        XCTAssertNotNil(frame(colby, at: 60, t: 0, night: 1, signals: signals).meteor?.crater)
        XCTAssertNil(frame(colby, at: CityWorldDirector.meteorLife, t: 0, night: 1, signals: signals).meteor)
    }

    func testJobCompletedSendsTheDragonAndStars() {
        var signals = healthy()
        signals.usedGPUs = 16
        for offset in stride(from: 0.0, to: 1_800, by: 3) {
            let out = frame(colby, at: offset, t: 0, night: 1, signals: signals)
            XCTAssertNil(out.dragon, "+\(offset)s: no dragon on a full cluster without a completion")
            XCTAssertTrue(out.stars.isEmpty, "+\(offset)s: no stars without open GPUs or a completion")
        }
        signals.completed = .init(jobID: "96180", user: "qzhou29", gpus: 1, own: true, plotIDs: [colby.gpuPlot.id],
                                  at: now)
        let night = frame(colby, at: 0.5, t: 0, night: 1, signals: signals)
        XCTAssertNil(night.dragon)
        XCTAssertFalse(night.stars.isEmpty, "A completion on a clear night streaks shooting stars")
        let dusk = frame(colby, at: 0.5, t: 0.77, night: 0.4, signals: signals)
        XCTAssertEqual(dusk.reasonText(for: .dragon), "Sky-Dragon · job 96180 completed")
        XCTAssertNil(frame(colby, at: CityWorldDirector.dragonFlight + 1, t: 0.77, night: 0.4, signals: signals).dragon)
    }

    func testOpenGPUsAtNightBringStarsAndAlienRecon() {
        var stars = false, alien = false
        for offset in stride(from: 0.0, to: 3_600, by: 2) {
            let out = frame(colby, at: offset, t: 0.0, night: 1, signals: healthy())
            stars = stars || !out.stars.isEmpty
            if let visit = out.alien {
                alien = true
                XCTAssertEqual(visit.reasonText, "Alien scouts · scanning 8 free GPUs")
            }
            XCTAssertNil(out.meteor)
            XCTAssertNil(out.reasonText(for: .zombie))
        }
        XCTAssertTrue(stars && alien, "stars \(stars) alien \(alien)")
        // Queued work brings the scouts out even by day.
        var queued = healthy(tier: .active)
        queued.pendingGPU = 2
        queued.queuedAt = now.addingTimeInterval(-5)
        let visit = frame(colby, at: 0, t: 0.55, night: 0, tier: .active, signals: queued).alien
        XCTAssertEqual(visit?.reasonText, "Alien scouts · tracking 2 queued GPU jobs")
    }

    func testStormsGroundSkyEventsAndRaiseTheGolemWard() {
        let signals = healthy(tier: .storm)
        for offset in stride(from: 0.0, to: 3_600, by: 5) {
            let out = frame(colby, at: offset, t: 0.02, night: 1, tier: .storm, signals: signals)
            XCTAssertTrue(out.stars.isEmpty, "No shooting stars in a storm")
            XCTAssertNil(out.alien)
            XCTAssertNil(out.meteor)
            XCTAssertNil(out.dragon)
            XCTAssertGreaterThan(out.golem.ward, 0.5, "+\(offset)s: storms raise the golem ward")
            XCTAssertEqual(out.golem.birds, 0, "Birds shelter in storms")
        }
    }

    func testKaijuChargesWithUtilizationAndBreathesUnderLoad() {
        var cool = healthy()
        cool.load = 0.3
        cool.utilization = 0.3
        XCTAssertEqual(frame(colby, at: 0, t: 0.55, night: 0, signals: cool).kaiju.charge, 0)
        var warm = healthy()
        warm.utilization = 0.65
        let charging = frame(colby, at: 0, t: 0.55, night: 0, signals: warm)
        XCTAssertGreaterThan(charging.kaiju.charge, 0)
        XCTAssertEqual(charging.kaiju.skyBeam, 0)
        XCTAssertEqual(charging.kaiju.reasonText, "Kaiju · dorsal plates charging · GPU util 65%")
        var blazing = healthy()
        blazing.utilization = 0.9
        var beam = false
        for offset in stride(from: 0.0, to: CityWorldDirector.kaijuBeamPeriod, by: 0.5) {
            beam = beam || frame(colby, at: offset, t: 0.55, night: 0, signals: blazing).kaiju.skyBeam > 0
        }
        XCTAssertTrue(beam, "Util >= 0.78 fires the sky-breath")
    }

    func testEveryMythicKindHasLiveHoverText() {
        var signals = healthy()
        signals.pendingGPU = 7
        signals.faults = [.init(kind: .drained, plotID: colbyHaunted.gpuPlot.id, label: "n8 drained"),
                          .init(kind: .down, plotID: "other", label: "n9 down")]
        signals.ruinTiers = [colbyHaunted.gpuPlot.id: .abandoned, "other": .collapsed]
        signals.started = .init(jobID: "96211", user: "akim27", gpus: 1, own: false, plotIDs: [], at: now)
        signals.completed = .init(jobID: "96180", user: "qzhou29", gpus: 1, own: true, plotIDs: [], at: now)
        signals.queuedAt = now
        let out = frame(colbyHaunted, at: 1, t: 0.0, night: 1, signals: signals)
        let dusk = frame(colbyHaunted, at: 1, t: 0.77, night: 0.4, signals: signals)
        for kind in CityFantasyKind.allCases {
            let text = (kind == .dragon ? dusk : out).reasonText(for: kind)
            XCTAssertFalse(text?.isEmpty ?? true, "\(kind) has no hover text")
        }
        XCTAssertNil(CityFantasyFrame().reasonText(for: .cthulhu), "No text once an entity has gone")
    }

    func testFantasySitesAreClearOnColbyAndDemo() {
        for f in [colby, demo] {
            let sites = f.layout.sites
            XCTAssertNotNil(sites.fairyRing, f.name)
            XCTAssertNotNil(sites.crater, f.name)
            XCTAssertNotNil(sites.landing, f.name)
            XCTAssertNotNil(sites.omen, f.name)
            let bounds = f.paths.groundWorldBounds
            var violations: [String] = []
            for site in sites.footprints {
                let padded = site.rect.insetBy(dx: -CityFantasySites.siteGap, dy: -CityFantasySites.siteGap)
                XCTAssertTrue(bounds.contains(padded), "\(f.name) \(site.name) leaves the ground plate")
                for footprint in f.paths.occupancy.footprints
                where CityWorldDirector.meadowActivityBlockers.contains(footprint.tag) && footprint.rect != site.rect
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

    func testEldritchSitesClearBridgeFerryPortAndGolem() {
        let colbyAll = fixture("Colby all haunted", CityRenderHarness.colbySnapshot(date: now))
        let everyPlot = colbyAll.scape.plots.filter { !$0.isCivic }.map(\.id)
        let demoScape = demo.scape
        let demoAll = CityWorldSimulation().fantasyLayout(
            scape: demoScape, staticPaths: demo.paths, haunted: demoScape.plots.filter { !$0.isCivic }.map(\.id))
        let colbyLayout = CityWorldSimulation().fantasyLayout(scape: colbyAll.scape, staticPaths: colbyAll.paths,
                                                              haunted: everyPlot)
        for (name, layout, paths) in [("Colby", colbyLayout, colbyAll.paths), ("Demo", demoAll, demo.paths)] {
            XCTAssertNotNil(layout.abyss, "\(name): Cthulhu needs open lagoon water")
            XCTAssertEqual(layout.eldritchViolations(occupancy: paths.occupancy, bounds: paths.groundWorldBounds), [],
                           name)
            XCTAssertFalse(layout.kingSites.isEmpty, name)
            if let abyss = layout.abyss {
                XCTAssertTrue(paths.occupancy.touchesWater(CGRect(x: abyss.x - 0.1, y: abyss.y - 0.1, width: 0.2,
                                                                  height: 0.2), margin: 0),
                              "\(name): Cthulhu rises from water")
                XCTAssertGreaterThan(hypot(abyss.x - layout.wardCenter.x, abyss.y - layout.wardCenter.y),
                                     layout.wardRadius + CityFantasyLayout.abyssRadius, name)
            }
        }
    }

    func testEveryShowcaseProducesItsVignette() {
        for showcase in CityFantasyShowcase.allCases {
            let out = frame(colbyHaunted, at: 0, t: 0.02, night: 1, showcase: showcase)
            switch showcase {
            case .alien:
                XCTAssertNotNil(out.alien)
                XCTAssertTrue((1...2).contains(out.alien?.scouts.count ?? 0))
            case .meteor: XCTAssertNotNil(out.meteor)
            case .zombies: XCTAssertNotNil(out.reasonText(for: .zombie))
            case .kaijuBeam: XCTAssertGreaterThan(out.kaiju.skyBeam, 0)
            case .golemWard: XCTAssertGreaterThan(out.golem.ward, 0)
            case .dragon: XCTAssertNotNil(out.dragon)
            case .cthulhu:
                XCTAssertEqual(out.cthulhu?.stage, .risen)
                XCTAssertNil(out.yellowKing)
            case .yellowKing:
                XCTAssertNotNil(out.yellowKing)
                XCTAssertNil(out.cthulhu)
            case .eldritch:
                XCTAssertEqual(out.cthulhu?.stage, .risen)
                XCTAssertNotNil(out.yellowKing)
                XCTAssertEqual(out.golem.ward, 1)
                XCTAssertGreaterThan(out.kaiju.skyBeam, 0)
            }
        }
    }

}

final class CityWorldPolicyTests: XCTestCase {
    func testDaylightAndWeatherMatrix() {
        let scenarios: [(name: String, night: Double, tier: WeatherTier, storm: Bool,
                         lawn: Double, cafe: Double, fire: Double, birds: Bool, headlamps: Bool, pace: Double)] = [
            ("Clear day", 0, .calm, false, 1, 1, 0.55, true, false, 1),
            ("Early dusk", 0.30, .calm, false, 1, 1, 2.0 / 3, true, true, 1),
            ("Late dusk", 0.60, .calm, false, 0.648, 1, 1, false, true, 1),
            ("Midnight", 1, .calm, false, 0, 0.25, 1, false, true, 1),
            ("Day rain", 0, .surge, false, 0, 0, 0.22, false, true, 1.35),
            ("Day storm flag", 0, .calm, true, 0, 0, 0.22, false, true, 1.6),
            ("Night storm", 1, .storm, true, 0, 0, 0.22, false, true, 1.6),
        ]
        for scenario in scenarios {
            let p = CityWorldPolicy(night: scenario.night, weatherTier: scenario.tier, storm: scenario.storm, wind: 0.3)
            let wet = scenario.pace > 1
            XCTAssertEqual(p.night, scenario.night, scenario.name)
            XCTAssertEqual(p.wet, wet, scenario.name)
            XCTAssertEqual(p.lawnLeisureOpacity, scenario.lawn, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.cafePatronOpacity, scenario.cafe, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.campfireIntensity, scenario.fire, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.campersOutside, !wet, scenario.name)
            XCTAssertEqual(p.balloonsFlying, !wet, scenario.name)
            XCTAssertEqual(p.kitesFlying, scenario.lawn > 0, scenario.name)
            XCTAssertEqual(p.birdsActive, scenario.birds, scenario.name)
            XCTAssertEqual(p.rowboatActive, !wet, scenario.name)
            XCTAssertEqual(p.vehicleHeadlightsOn, scenario.headlamps, scenario.name)
            XCTAssertEqual(p.pedestrianUmbrellas, wet, scenario.name)
            XCTAssertEqual(p.pedestrianHurryFactor, scenario.pace, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.permitsScaffoldWork(brownout: false), !scenario.storm, scenario.name)
            XCTAssertFalse(p.permitsScaffoldWork(brownout: true), scenario.name)
            XCTAssertEqual(p.scaffoldWorkLampsOn, scenario.night >= 0.25 || scenario.storm, scenario.name)
        }
    }

    func testStormTierSuspendsWorkEvenWithoutAFlashFlag() {
        let storm = CityWorldPolicy(night: 0, weatherTier: .storm, storm: false, wind: 0.6)
        XCTAssertFalse(storm.kitesFlying, "Storm weather grounds kites even between flashes.")
        XCTAssertFalse(storm.permitsScaffoldWork(brownout: false))
        XCTAssertTrue(storm.scaffoldWorkLampsOn)
    }

    func testHighWindGroundsBalloonsWithoutMakingTheCityWet() {
        func policy(at wind: Double) -> CityWorldPolicy {
            CityWorldPolicy(night: 0, weatherTier: .active, storm: false, wind: wind)
        }
        XCTAssertTrue(policy(at: 0.85).balloonsFlying)
        XCTAssertTrue(policy(at: 0.85).kitesFlying)
        let gust = policy(at: 0.86)
        XCTAssertFalse(gust.balloonsFlying)
        XCTAssertFalse(gust.kitesFlying)
        XCTAssertTrue(gust.birdsActive)
        XCTAssertTrue(gust.rowboatActive)
        XCTAssertEqual(gust.lawnLeisureOpacity, 1)
    }

    func testLawnLeisureFadeIsStrictlyMonotonicBetweenDuskEndpoints() {
        let fade = (52...72).map { night in
            CityWorldPolicy(night: Double(night) / 100, weatherTier: .calm, storm: false, wind: 0).lawnLeisureOpacity
        }
        XCTAssertEqual(fade[0], 1)
        XCTAssertEqual(fade[20], 0)
        XCTAssertEqual(fade[10], 0.5, accuracy: 1e-9)
        for (earlier, later) in zip(fade, fade.dropFirst()) {
            XCTAssertGreaterThan(earlier, later)
        }
    }

    func testRoadHeadlightsStartAtQuarterNightWhileHazardsRemainIndependent() {
        let car = CityVehicle(id: "queued", x: 0, y: 0, kind: .queued(RGB(r: 180, g: 85, b: 42)))
        func beams(night: Double, tier: WeatherTier) -> [Int?] {
            let policy = CityWorldPolicy(night: night, weatherTier: tier, storm: false, wind: 0)
            var beams: [Int?] = []
            CityVoxelVehicles.forEachLight(for: car, headlightsOn: policy.vehicleHeadlightsOn, hazardOn: true) {
                _, _, _, _, beam in beams.append(beam)
            }
            return beams
        }
        XCTAssertEqual(beams(night: 0.249, tier: .calm), [nil, nil])
        XCTAssertEqual(beams(night: 0.25, tier: .calm), [0, 8, nil, nil])
        XCTAssertEqual(beams(night: 0, tier: .surge), [0, 8, nil, nil])
    }
}

@MainActor
final class CityReactivityCampVehiclesTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 100)

    private func pending(_ id: String, gpu: Bool = true) -> PendingJob {
        PendingJob(id: id, user: "alice", name: "train", reason: "Resources",
                   limitSeconds: 3600, partition: gpu ? "gpu" : "cpu")
    }

    private func job(_ id: String) -> ClusterJob {
        ClusterJob(id: id, user: "alice", name: "train", state: "RUNNING", elapsedSeconds: 10,
                   limitSeconds: 3600, remainingSeconds: 3590, nodeList: "n15", reason: "")
    }

    private func snapshot(jobs: [ClusterJob] = [], queue: [PendingJob] = [], drained: Bool = false,
                          date: Date) -> ClusterSnapshot {
        let status: NodeStatus = drained ? .drain : jobs.isEmpty ? .idle : .busy
        let node = ClusterNode(name: "n15",
                               gres: [GPUResource(gpuType: "H200", profile: "h200", vramGB: 141,
                                                 count: 1, used: jobs.isEmpty ? 0 : 1)],
                               state: drained ? "drain" : jobs.isEmpty ? "idle" : "allocated",
                               status: status, stateLabel: drained ? "Draining" : status.rawValue, jobs: jobs)
        return ClusterSnapshot(generatedAt: date, nodes: [node], pending: queue)
    }

    func testTentsTrackBothQueuesAndCapAtThree() {
        for (pendingCount, expected) in [(0, 0), (1, 1), (2, 1), (3, 2), (4, 2), (5, 3), (10, 3)] {
            let jobs = (0..<pendingCount).map { pending(String($0), gpu: $0.isMultiple(of: 2)) }
            let queue = CityCampgroundQueue(gpu: jobs.filter { $0.queueKind == .gpu },
                                            cpu: jobs.filter { $0.queueKind == .cpu })
            XCTAssertEqual(queue.tentCount, expected, "pending=\(pendingCount)")
            XCTAssertEqual(queue.pendingGPU + queue.pendingCPU, pendingCount)
        }
        let queue = CityCampgroundQueue(gpu: (0..<6).map { pending(String($0)) }, cpu: [])
        XCTAssertEqual(queue.reasonText, "6 GPU queued · Resources (3 tents)")
    }

    func testCampfireLightUsesWallClockAndOnlyBurnsWithCampers() throws {
        let queue = CityCampgroundQueue(gpu: [], cpu: [pending("cpu-1", gpu: false)])
        let center = CGPoint(x: 10, y: 20)
        let night = CityPalette.sample(t: 0).night
        let day = CityPalette.sample(t: 0.5).night
        func sample(_ time: TimeInterval, night: Double, tier: WeatherTier = .calm, still: Bool = false,
                    queue: CityCampgroundQueue = queue, stokedAt: Date? = nil) -> CityCampgroundState {
            let policy = CityWorldPolicy(night: night, weatherTier: tier, storm: tier == .storm, wind: 0)
            return CityCampgroundState(queue: queue, center: center, seed: 42, policy: policy,
                                       date: now.addingTimeInterval(time), stokedAt: stokedAt, reduceMotion: still)
        }
        XCTAssertNil(sample(0, night: night, tier: .storm, queue: .empty).light)
        let daytime = try XCTUnwrap(sample(0, night: day).light)
        let rainy = try XCTUnwrap(sample(0, night: day, tier: .surge).light)
        let a = try XCTUnwrap(sample(0, night: night).light)
        XCTAssertLessThan(daytime.intensity, a.intensity)
        XCTAssertLessThan(rainy.intensity, daytime.intensity)
        XCTAssertLessThan(rainy.position.z, daytime.position.z)
        let b = try XCTUnwrap(sample(0.15, night: night).light)
        XCTAssertEqual(a.position, b.position)
        XCTAssertNotEqual(a.intensity, b.intensity)
        XCTAssertEqual(sample(0, night: night, still: true).light, sample(0.15, night: night, still: true).light)
        let stoked = sample(0.2, night: night, stokedAt: now)
        XCTAssertNotNil(stoked.stokeProgress)
        XCTAssertGreaterThan(try XCTUnwrap(stoked.light).intensity, try XCTUnwrap(sample(0.2, night: night).light).intensity)
        XCTAssertNil(sample(1.2, night: night, stokedAt: now).stokeProgress)
    }

    func testQueueCarKeepsPoseOnDispatchAndDropsPassengerAtItsParkingSpot() throws {
        let waiting = snapshot(queue: [pending("94883"), pending("94884")], date: now)
        let scape = CityScape.build(snapshot: waiting)
        let paths = CitySceneStaticPaths(scape: scape)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: waiting))
        let dispatch = now.addingTimeInterval(3)
        let queued = director.frame(scape: scape, staticPaths: paths, date: dispatch, band: .city, reduceMotion: false).vehicles.queue
        let anchors = paths.placement.queueAnchors
        XCTAssertGreaterThanOrEqual(anchors.count, 2)
        XCTAssertEqual(queued.map(\.worldPosition), Array(anchors.prefix(2)))

        let active = snapshot(jobs: [job("94883")], queue: [pending("94884")], date: dispatch)
        let running = scape.updatingActivity(from: active)
        director.reconcile(scape: running, date: dispatch, reduceMotion: false, observation: .init(snapshot: active))
        func frame(_ time: TimeInterval, band: ZoomBand = .city) -> CityFrameState {
            director.frame(scape: running, staticPaths: paths, date: dispatch.addingTimeInterval(time), band: band, reduceMotion: false)
        }
        let initial = frame(0)
        let plotID = try XCTUnwrap(running.plots.first?.id)
        let car = try XCTUnwrap(initial.vehicles.commuteByPlotID[plotID]?.first)
        XCTAssertEqual(car.id, queued.first?.id)
        XCTAssertEqual(car.worldPosition, queued.first?.worldPosition)
        XCTAssertEqual(car.voxelHeading, queued.first?.voxelHeading)
        XCTAssertEqual(car.groundFootprint, queued.first?.groundFootprint)
        XCTAssertEqual(car.roadStyleHash, queued.first?.roadStyleHash)
        XCTAssertTrue(car.reasonText.hasPrefix("Arriving at n15 · 94883"))
        let atCar = IsoProjection.project(car.x, car.y)
        let camera = CityCamera(scale: 1, translation: CGSize(width: 40 - atCar.x, height: 40 - atCar.y))
        let plan = CityRenderPlan(scape: running, staticPaths: paths, camera: camera, size: CGSize(width: 80, height: 80), band: .city)
        let renderer = CityRenderer(scape: running, staticPaths: paths, reduceMotion: false)
        var depth = CityLiveQueue()
        renderer.enqueueCommuteCars(queue: &depth, plan: plan, chasm: nil, frame: initial,
                                     sample: CityPalette.sample(t: 0.5), band: .city, date: dispatch, hitSink: CitySceneHitSink())
        XCTAssertTrue(depth.entities.contains { $0.hitTarget == .commuteCar(car.id) })
        XCTAssertEqual(initial.vehicles.queue.first, queued.last, "The follower does not snap to the head")
        let drivable = paths.occupancy.footprints.filter { [.road, .avenue, .bridge, .parkingLot, .parkingDriveway].contains($0.tag) }
        let spots = try XCTUnwrap(paths.placement.commuteSpots[plotID])
        let spot = try XCTUnwrap(spots.first)
        let slabs = paths.occupancy.footprints.filter { $0.tag == .plot }.map(\.rect)
        func assertDrivable(_ vehicle: CityVehicle, at time: TimeInterval) {
            XCTAssertTrue(drivable.contains { $0.rect.insetBy(dx: -0.001, dy: -0.001).contains(vehicle.worldPosition) },
                          "\(time): \(vehicle.worldPosition) is off asphalt")
            XCTAssertFalse(slabs.contains { $0.intersects(vehicle.groundFootprint) }, "\(time): \(vehicle.id) clips a podium")
            XCTAssertEqual(vehicle.surfaceZ, CityBridge.shared.surfaceZ(at: vehicle.worldPosition), accuracy: 1e-8)
        }
        let rear = try XCTUnwrap(queued.last)
        var sawFollowerRolling = false
        var lastY = rear.y
        var advanceTime: TimeInterval = 0
        for sample in 1...100 {
            advanceTime = Double(sample) * 0.04
            let live = frame(advanceTime).vehicles
            let moving = try XCTUnwrap(live.commuteByPlotID[plotID]?.first)
            let follower = try XCTUnwrap(live.queue.first)
            assertDrivable(moving, at: advanceTime)
            XCTAssertEqual(follower.id, rear.id)
            XCTAssertGreaterThanOrEqual(follower.y, lastY)
            XCTAssertLessThanOrEqual(follower.y, anchors[0].y)
            XCTAssertFalse(follower.groundFootprint.intersects(moving.groundFootprint), "Queue must wait for the head to clear")
            if follower.worldPosition == anchors[0] { break }
            if follower.y > lastY { sawFollowerRolling = true }
            lastY = follower.y
        }
        XCTAssertTrue(sawFollowerRolling, "Once the departing body clears, the follower rolls rather than snapping into the head berth")
        let acrossZoom = frame(advanceTime, band: .province).vehicles
        XCTAssertEqual(acrossZoom.queue.first?.worldPosition, anchors.first)
        XCTAssertEqual(acrossZoom.commuteByPlotID[plotID]?.first?.id, car.id)
        XCTAssertTrue(initial.vehicles.recentDropoffs.isEmpty)

        var parkTime = advanceTime
        while frame(parkTime).vehicles.commuteByPlotID[plotID]?.first?.parked != true, parkTime < 60 { parkTime += 0.1 }
        let curb = frame(parkTime).vehicles
        let parked = try XCTUnwrap(curb.commuteByPlotID[plotID]?.first)
        XCTAssertTrue(parked.parked, "parks within a minute of dispatch")
        XCTAssertEqual(parked.id, car.id)
        XCTAssertEqual(parked.worldPosition, spot.center)
        XCTAssertEqual(parked.voxelHeading.direction, spot.heading)
        XCTAssertEqual(parked.surfaceZ, 0)
        XCTAssertEqual(CityVoxelVehicles.depthBox(for: parked).minZ, 0)
        XCTAssertTrue(spot.footprint.contains(parked.groundFootprint))
        XCTAssertEqual(curb.recentDropoffs.map(\.position), [parked.worldPosition])
        XCTAssertEqual(curb.recentDropoffs.map(\.jobID), ["94883"])
        XCTAssertEqual(frame(parkTime + 0.6).vehicles.recentDropoffs, curb.recentDropoffs)

        let exitDate = dispatch.addingTimeInterval(parkTime + 1.6)
        let drained = snapshot(jobs: [job("94883")], queue: [pending("94884")], drained: true, date: exitDate)
        let closed = running.updatingActivity(from: drained)
        director.reconcile(scape: closed, date: exitDate, reduceMotion: false, observation: .init(snapshot: drained))
        let leavingFrame = director.frame(scape: closed, staticPaths: paths, date: exitDate, band: .city, reduceMotion: false)
        let leaving = try XCTUnwrap(leavingFrame.vehicles.commuteByPlotID[plotID]?.first)
        XCTAssertEqual(leaving.worldPosition, parked.worldPosition)
        XCTAssertTrue(leaving.reasonText.hasPrefix("Leaving n15 · 94883"))
        for sample in 1..<60 {
            let step = Double(sample) * 0.04
            let moving = try XCTUnwrap(director.frame(scape: closed, staticPaths: paths, date: exitDate + step,
                                                     band: .city, reduceMotion: false).vehicles.commuteByPlotID[plotID]?.first)
            assertDrivable(moving, at: step)
        }
        var departTime = 2.4
        func departed(_ time: TimeInterval) -> Bool {
            director.frame(scape: closed, staticPaths: paths, date: exitDate.addingTimeInterval(time), band: .city, reduceMotion: false)
                .vehicles.commuteByPlotID[plotID]?.contains(where: { $0.id == car.id }) != true
        }
        while !departed(departTime), departTime < 60 { departTime += 0.1 }
        XCTAssertTrue(departed(departTime), "departs within a minute")
    }

    func testAmbientTrafficRespondsToRunningLoads() {
        let idle = CityScape.build(snapshot: snapshot(date: now))
        let paths = CitySceneStaticPaths(scape: idle)
        var vehicles = CityVehicleSystem()
        func population(_ jobs: [ClusterJob]) -> Int {
            let scape = idle.updatingActivity(from: snapshot(jobs: jobs, date: now))
            return vehicles.frame(scape: scape, placement: paths.placement, date: now, reduceMotion: false,
                                  riverTempo: 1).ambient.count
        }
        XCTAssertEqual(population([]), 0)
        let low = population([job("1")])
        let high = population((1...9).map { job(String($0)) })
        XCTAssertGreaterThan(low, 0)
        XCTAssertGreaterThan(high, low)
    }

    func testFerryMoorsAtTheDockOnBothLegsForThreeAndAHalfSeconds() throws {
        func ferry(_ seconds: TimeInterval, speed: Double = 1) -> CityVehicle {
            CityVehicleSystem.ferry(date: Date(timeIntervalSinceReferenceDate: seconds),
                                    reduceMotion: false, speedMultiplier: speed)
        }
        let mooring = CityVehicleSystem.ferryDock.mooring
        for (start, speed) in [(5.0, 1.0), (38.5, 1.0), (2.5, 2.0)] {
            XCTAssertFalse(ferry(start - 0.02, speed: speed).isDocked)
            let moored = ferry(start + 0.02, speed: speed)
            XCTAssertTrue(moored.isDocked)
            XCTAssertEqual(moored.worldPosition, mooring)
            XCTAssertEqual(moored.remainingDockTime, 3.48, accuracy: 1e-8)
            let departing = ferry(start + 3.48, speed: speed)
            XCTAssertEqual(departing.remainingDockTime, 0.02, accuracy: 1e-8)
            XCTAssertEqual(departing.kind, moored.kind)
            XCTAssertEqual(departing.worldPosition, mooring)
            XCTAssertTrue(departing.isDocked)
            XCTAssertFalse(ferry(start + 3.52, speed: speed).isDocked)
        }
        let boat = ferry(6)
        let light = try XCTUnwrap(CityVoxelVehicles.ferryLantern(for: boat, night: 1))
        XCTAssertGreaterThan(light.position.z, 0)
        XCTAssertNil(CityVoxelVehicles.ferryLantern(for: boat, night: 0))
    }

    func testFerryLoadChangePreservesCurrentMooringPause() {
        let scape = CityScape.build(snapshot: snapshot(date: now))
        let paths = CitySceneStaticPaths(scape: scape)
        var vehicles = CityVehicleSystem()
        func pose(_ seconds: TimeInterval, speed: Double) -> CityVehicle {
            vehicles.frame(scape: scape, placement: paths.placement, date: Date(timeIntervalSinceReferenceDate: seconds),
                           reduceMotion: false, riverTempo: speed).ferry
        }
        let docked = pose(5.25, speed: 1)
        XCTAssertTrue(docked.isDocked)
        for time in [6.0, 8.49] {
            let stationary = pose(time, speed: 2.2)
            XCTAssertEqual(stationary.kind, docked.kind)
            XCTAssertEqual(stationary.worldPosition, docked.worldPosition)
            XCTAssertTrue(stationary.isDocked)
            XCTAssertEqual(stationary.remainingDockTime, 8.5 - time, accuracy: 1e-8)
        }
        XCTAssertFalse(pose(8.51, speed: 2.2).isDocked)
    }
}

@MainActor
final class CityReactivityCreaturesTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let identity = ClusterIdentity(clusterUsername: "alex", localUsername: "local-test")

    private func gpu(_ name: String, jobs: [ClusterJob] = [], drained: Bool = false) -> ClusterNode {
        ClusterNode(name: name, gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141,
                                              count: 2, used: jobs.isEmpty ? 0 : 2)],
                    state: drained ? "drain" : jobs.isEmpty ? "idle" : "allocated",
                    status: drained ? .drain : jobs.isEmpty ? .idle : .busy,
                    stateLabel: drained ? "Drained" : jobs.isEmpty ? "Idle" : "Allocated", jobs: jobs)
    }

    private func cpu(_ name: String, allocated: Int, total: Int) -> ClusterNode {
        ClusterNode(name: name, gres: [], state: "mixed", status: .partial, stateLabel: "Mixed", jobs: [],
                    cpu: .init(total: total, allocated: allocated), kind: .cpu)
    }

    private func snapshot(_ nodes: [ClusterNode], at date: Date) -> ClusterSnapshot {
        ClusterSnapshot(generatedAt: date, nodes: nodes, pending: [])
    }

    private func tick(_ world: CityWorldSimulation, _ scape: CityScape, _ paths: CitySceneStaticPaths,
                      _ date: Date, reduceMotion: Bool = false, flash: Double = 0) -> CityFrameState {
        world.frame(scape: scape, staticPaths: paths, date: date, band: .city,
                    reduceMotion: reduceMotion, lightningFlashOverride: flash)
    }

    func testKaijuReactsToTelemetryOwnCompletionStormAndClick() {
        let fixture = snapshot([gpu("n1"), gpu("n16")], at: now)
        let world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: fixture)
        let paths = CitySceneStaticPaths(scape: scape)
        world.reconcile(scape: scape, date: now, reduceMotion: false, identity: identity,
                        observation: .init(snapshot: fixture))
        let quiet = tick(world, scape, paths, now)
        XCTAssertEqual(quiet.kaijuReasonText, "Lounging by the river")

        let read = GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 96,
                                      memoryUsedMiB: nil, memoryTotalMiB: nil, powerDrawWatts: 360, temperatureCelsius: 76)
        var hot = WorldObservation(snapshot: fixture)
        let hotDate = now.addingTimeInterval(5)
        hot.telemetry = .init(sampledAt: hotDate, nodes: ["n16": .init(name: "n16", devices: [read])])
        world.reconcile(scape: scape, date: hotDate, reduceMotion: false, identity: identity, observation: hot)
        let patrol = tick(world, scape, paths, hotDate.addingTimeInterval(60))
        XCTAssertEqual(patrol.kaiju.state, .heatPatrol)
        XCTAssertEqual(patrol.kaijuReasonText, "Drawn to n16 · 76°C · 96% GPU")
        XCTAssertGreaterThan(patrol.kaiju.dorsalCharge, 0.85)

        let start = now.addingTimeInterval(70)
        let job = ClusterJob(id: "77", user: "alex", name: "train", state: "RUNNING", elapsedSeconds: 3,
                             limitSeconds: 300, remainingSeconds: 297, nodeList: "n1", reason: "",
                             gpuRequests: [.init(type: "H200", count: 2)])
        let running = snapshot([gpu("n1", jobs: [job]), gpu("n16")], at: start)
        let active = scape.updatingActivity(from: running)
        world.reconcile(scape: active, date: start, reduceMotion: false, identity: identity, observation: .init(snapshot: running))
        let saluting = tick(world, active, paths, start.addingTimeInterval(0.7))
        XCTAssertEqual(saluting.kaijuReasonText, "Saluting job 77")
        XCTAssertGreaterThan(saluting.kaiju.roar, 0.6)
        XCTAssertTrue(saluting.directives.panicSources.contains(CGPoint(x: saluting.kaiju.x, y: saluting.kaiju.y)))

        let finish = start.addingTimeInterval(8)
        world.reconcile(scape: scape, date: finish, reduceMotion: false, identity: identity,
                        observation: .init(snapshot: fixture, hubEvents: [.init(type: .jobTerminal, jobID: job.id, state: "COMPLETED")]))
        XCTAssertEqual(tick(world, scape, paths, finish).kaijuReasonText, "Saluting your completed job · 77")
        let flash = tick(world, scape, paths, finish.addingTimeInterval(0.3), flash: 1)
        XCTAssertEqual(flash.kaiju.state, .stormFlinch)
        XCTAssertEqual(flash.kaiju.roar, 0)
        XCTAssertEqual(flash.kaijuReasonText, "Startled by lightning")

        let click = finish.addingTimeInterval(4)
        world.triggerKaijuRoar(at: click)
        let visitor = tick(world, scape, paths, click.addingTimeInterval(0.4))
        XCTAssertEqual(visitor.kaijuReasonText, "Saluting a visitor")
        XCTAssertEqual(visitor.directives.panicElapsed ?? -1, 0.4, accuracy: 0.001)
        XCTAssertEqual(tick(world, scape, paths, click.addingTimeInterval(0.6)).leafBursts, visitor.leafBursts,
                       "One roar must not retrigger the leaf bursts every frame")
        XCTAssertEqual(tick(world, scape, paths, click.addingTimeInterval(3)).kaiju.state, .meadowLounge)

        let stormDate = click.addingTimeInterval(12)
        var surge = fixture
        surge.pending = (0..<6).map { .init(id: String($0), user: "alex", name: "train", reason: "Resources", limitSeconds: 900) }
        world.reconcile(scape: scape, date: stormDate, reduceMotion: false, identity: identity, observation: .init(snapshot: surge))
        XCTAssertEqual(tick(world, scape, paths, stormDate).kaijuReasonText, "Answering the storm")
    }

    func testTitanStirsPastFifteenPercentAndLooksAtBusyCPUIsland() throws {
        XCTAssertEqual(CityWorldSimulation.titanWakeTarget(cpuFraction: 0.15, gpuFraction: 1), 0)
        let slight = CityWorldSimulation.titanWakeTarget(cpuFraction: 0.151, gpuFraction: 0)
        XCTAssertGreaterThan(CityTitanGaze.eyelidOpenness(wake: slight), 0)
        XCTAssertLessThan(CityTitanGaze.eyelidOpenness(wake: slight), 0.5)
        XCTAssertEqual(CityTitanGaze.eyelidOpenness(wake: CityWorldSimulation.titanWakeTarget(cpuFraction: 0.45, gpuFraction: 0)), 1)
        XCTAssertEqual(CityWorldSimulation.titanWakeTarget(cpuFraction: 1, gpuFraction: 0), 1)
        XCTAssertGreaterThan(CityWorldSimulation.titanWakeTarget(cpuFraction: 0.30, gpuFraction: 1),
                             CityWorldSimulation.titanWakeTarget(cpuFraction: 0.30, gpuFraction: 0))

        var fixture = snapshot([gpu("n1")], at: now)
        fixture.cpuNodes = [cpu("c1", allocated: 320, total: 512), cpu("c2", allocated: 11, total: 480)]
        let world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: fixture)
        let paths = CitySceneStaticPaths(scape: scape)
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: fixture))
        let start = tick(world, scape, paths, now)
        let settled = tick(world, scape, paths, now.addingTimeInterval(2))
        XCTAssertEqual(start.titanWake, 0)
        XCTAssertGreaterThan(settled.titanWake, 0.23)
        XCTAssertLessThan(settled.titanWake, 0.5)
        XCTAssertEqual(settled.titanReasonText, "Guarding 331/992 CPU cores")
        let island = try XCTUnwrap(scape.plots.first { $0.node.name == "c1" })
        let target = try XCTUnwrap(settled.titanWatchPoint)
        XCTAssertEqual(target, CGPoint(x: island.x + island.w / 2, y: island.y + island.d / 2))
        let projected = CityTitanGaze.target(hover: nil, busyCPU: target, ufo: settled.ufo, kaiju: settled.kaiju, seconds: 2)
        XCTAssertEqual(projected, IsoProjection.project(target.x, target.y, CivicArchetype.slabHeight))
        let pointer = CGPoint(x: 420, y: 570)
        XCTAssertEqual(CityTitanGaze.target(hover: pointer, busyCPU: target, ufo: settled.ufo,
                                           kaiju: settled.kaiju, seconds: 2), pointer)
    }

    func testUFOInterruptsPatrolForExpiringLeaseAndLightsNearThePad() throws {
        var live = snapshot([gpu("n1"), gpu("n2")], at: now)
        let boundary = now.addingTimeInterval(100)
        live.leases = [.init(id: "first", profile: "h200", state: "held", jobID: nil, jobState: nil,
                             node: "n1", expiresAt: boundary.addingTimeInterval(1800))]
        let world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: live)
        let paths = CitySceneStaticPaths(scape: scape)
        let observation = WorldObservation(snapshot: live)
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: observation)
        world.reconcile(scape: scape, date: boundary, reduceMotion: false, observation: observation)
        let hover = tick(world, scape, paths, boundary.addingTimeInterval(5))
        let pad = try XCTUnwrap(scape.plots.first { $0.node.name == "n1" })
        XCTAssertEqual(hover.ufo.worldCenter.x, pad.x + pad.w / 2, accuracy: 1e-8)
        XCTAssertEqual(hover.ufo.worldCenter.y, pad.y + pad.d / 2, accuracy: 1e-8)
        XCTAssertEqual(hover.ufoReasonText, "Scanning expiring lease · n1")
        XCTAssertEqual(hover.ufo.tint, .amber)
        XCTAssertGreaterThan(hover.ufo.beam, 0.9)
        XCTAssertEqual(hover.directives.focalPoint, hover.ufo.projectedCenter)
        XCTAssertTrue(hover.directives.panicSources.contains(hover.ufo.worldCenter))
        let point = IsoProjection.project(hover.ufo.x, hover.ufo.y)
        let camera = CityCamera(scale: 1, translation: CGSize(width: 100 - point.x, height: 100 - point.y))
        let plan = CityRenderPlan(scape: scape, staticPaths: paths, camera: camera,
                                  size: CGSize(width: 200, height: 200), band: .city)
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0), frame: hover,
                                   time: 0, flash: 0, cameraScale: 1, interacting: false)
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false)
        renderer.gatherLights(into: field, plan: plan, band: .city, chasm: nil, frame: hover, date: boundary.addingTimeInterval(5))
        let query = try XCTUnwrap(field.lightQuery(at: point, surfaceZ: 0, around: nil))
        let lights = field.lights(query, extent: 1.8, zRange: 0...0)
        let light = try XCTUnwrap(lights.first { $0.color == CityWorldDirector.UFOBeamTint.amber.rgb })
        XCTAssertEqual(light.position.x, 0, accuracy: 0.001)
        XCTAssertEqual(light.position.y, 0, accuracy: 0.001)
        XCTAssertGreaterThan(light.position.z, 0, "Projector must light the ground from above")
        XCTAssertGreaterThan(light.intensity, 1)

        let resumed = tick(world, scape, paths, boundary.addingTimeInterval(16))
        XCTAssertNotEqual(resumed.ufo.worldCenter, hover.ufo.worldCenter)
        XCTAssertEqual(resumed.ufoReasonText, "Patrolling the river")
        world.triggerUFOInvestigate(at: boundary.addingTimeInterval(17))
        XCTAssertEqual(tick(world, scape, paths, boundary.addingTimeInterval(20)).ufoReasonText, "Investigating a visitor signal")

        let start = boundary.addingTimeInterval(25)
        let job = ClusterJob(id: "42", user: "alex", name: "train", state: "RUNNING", elapsedSeconds: 1,
                             limitSeconds: 60, remainingSeconds: 59, nodeList: "n2", reason: "",
                             gpuRequests: [.init(type: "H200", count: 1)])
        live.nodes[1] = gpu("n2", jobs: [job])
        let working = scape.updatingActivity(from: live)
        world.reconcile(scape: working, date: start, reduceMotion: false, identity: identity, observation: .init(snapshot: live))
        let own = tick(world, working, paths, start.addingTimeInterval(3))
        XCTAssertEqual(own.ufo.tint, .marigold)
        XCTAssertEqual(own.ufoReasonText, "Scanning your job · n2")
        XCTAssertNotEqual(own.kaiju.state, .roarSalute, "A single GPU job must not trigger a salute")

        let drain = start.addingTimeInterval(4)
        live.nodes[0] = gpu("n1", drained: true)
        let drained = working.updatingActivity(from: live)
        world.reconcile(scape: drained, date: drain, reduceMotion: false, identity: identity, observation: .init(snapshot: live))
        let inspection = tick(world, drained, paths, drain.addingTimeInterval(3))
        XCTAssertEqual(inspection.ufo.tint, .coral)
        XCTAssertEqual(inspection.ufoReasonText, "Scanning drained node · n1")
    }

    func testBalloonWindAndBurnerChangeTheVisibleFlight() {
        let date = now.addingTimeInterval(14)
        let still = CityWorldDirector.balloon(date: date, reduceMotion: false)
        let wind = CityWorldDirector.balloon(date: date, reduceMotion: false, wind: 0.95)
        let climbing = CityWorldDirector.balloon(date: date, reduceMotion: false, wind: 0.95, burnerSince: date.addingTimeInterval(-1.2))
        XCTAssertNotEqual(still.x, wind.x)
        XCTAssertNotEqual(still.sway, wind.sway)
        XCTAssertEqual(wind.celebration, 0, "Wind is not a celebration")
        XCTAssertGreaterThan(climbing.z, wind.z + 3)
        XCTAssertGreaterThan(climbing.burner, 0.5)
        XCTAssertEqual(CityWorldDirector.balloon(date: date, reduceMotion: false, wind: 0.95, burnerSince: date.addingTimeInterval(-4)), wind)
    }

}
