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
        return CityFantasyDirector.frame(
            layout: f.layout, date: date, dayFraction: t, policy: policy, signals: signals, showcase: showcase,
            reduceMotion: false,
            patrol: CityWhimsy.ufoEvent(date: date, reduceMotion: false, bounds: bounds),
            kaiju: CityWhimsy.KaijuPose(x: bounds.midX, y: bounds.midY, heading: -1, bob: 0),
            ferry: nil
        )
    }

    // MARK: Live bindings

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
                    XCTAssertTrue(out.zombies.isEmpty)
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

    func testDrainFailureOrLeaseSummonsTheYellowKing() {
        let f = colbyHaunted
        let plot = f.gpuPlot
        let node = plot.node.name
        let center = f.gpuPlotCenter
        let kingSite = f.layout.kingSites[plot.id]
        XCTAssertNotNil(kingSite, "The haunted node needs a clear meadow for the Yellow King")
        let date = now
        let drain = CityMythicSignals.Fault(kind: .drained, plotID: plot.id, label: "\(node) drained")
        let failure = CityMythicSignals.Fault(kind: .failedJob, plotID: plot.id, label: "job 96199 FAILED",
                                              at: date.addingTimeInterval(-120))
        let lease = CityMythicSignals.Fault(kind: .lease, plotID: plot.id, label: "lease exp 9m",
                                            at: date.addingTimeInterval(-10))
        for (name, fault, shamblers) in [("drain", drain, true), ("failure", failure, true), ("lease", lease, false)] {
            var signals = healthy()
            signals.faults = [fault]
            let out = frame(f, at: 0, t: 0.55, night: 0, signals: signals)
            let king = try? XCTUnwrap(out.yellowKing, name)
            XCTAssertEqual(king.map { CGPoint(x: $0.x, y: $0.y) }, kingSite, name)
            XCTAssertLessThan(hypot((king?.x ?? 0) - center.x, (king?.y ?? 0) - center.y), 17,
                              "\(name): the Yellow King hovers beside \(node)")
            XCTAssertEqual(out.reasonText(for: .yellowKing), "The Yellow King · \(fault.label)", name)
            XCTAssertEqual(out.golem.ward, 1, "\(name): the golem wards against the Yellow King")
            XCTAssertEqual(out.golem.runes, 0)
            if shamblers {
                XCTAssertTrue((2...4).contains(out.zombies.count), "\(name): \(out.zombies.count) shamblers")
                let nearest = out.zombies.map { hypot($0.actor.x - center.x, $0.actor.y - center.y) }.min() ?? .infinity
                XCTAssertLessThan(nearest, 26, "\(name): shamblers walk near \(node)")
                XCTAssertEqual(out.reasonText(for: .zombie),
                               fault.kind == .drained ? "Drained shamblers · \(node) drained" : "Shamblers · job 96199 FAILED")
            } else {
                XCTAssertTrue(out.zombies.isEmpty, "A lapsing lease is an omen, not a haunting")
            }
        }

        // Intensity scales with the fault count; the text lists two and counts the rest.
        var many = healthy()
        many.faults = [drain, failure, lease]
        let crowded = frame(f, at: 0, t: 0.55, night: 0, signals: many)
        var one = healthy()
        one.faults = [drain]
        XCTAssertGreaterThan(crowded.yellowKing?.intensity ?? 0, frame(f, at: 0, t: 0.55, night: 0, signals: one)
            .yellowKing?.intensity ?? 1)
        XCTAssertEqual(crowded.reasonText(for: .yellowKing),
                       "The Yellow King · \(node) drained · job 96199 FAILED · +1 more")

        // A failure past the 15-minute window leaves the ground quiet; stale
        // telemetry alone brings the King to the omen site without shamblers.
        var stale = healthy()
        stale.faults = [.init(kind: .staleTelemetry, plotID: nil, label: "telemetry stale")]
        let omen = frame(f, at: 0, t: 0.55, night: 0, signals: stale)
        XCTAssertEqual(omen.yellowKing.map { CGPoint(x: $0.x, y: $0.y) }, f.layout.sites.omen)
        XCTAssertTrue(omen.zombies.isEmpty)
        var signals = healthy()
        signals.faults = [failure]
        let later = frame(f, at: CityMythicSignals.failureWindow, t: 0.55, night: 0, signals: signals)
        XCTAssertTrue(later.zombies.isEmpty, "Shamblers lapse with the failure window")
    }

    func testJobStartedDropsAMeteor() {
        var signals = healthy()
        for offset in stride(from: 0.0, to: 3_600, by: 5) {
            XCTAssertNil(frame(colby, at: offset, t: 0, night: 1, signals: signals).meteor,
                         "+\(offset)s: no meteor without a job launch")
        }
        signals.started = .init(jobID: "96211", user: "akim27", gpus: 2, own: false, plotIDs: [colby.gpuPlot.id],
                                at: now.addingTimeInterval(-1))
        let falling = frame(colby, at: 0, t: 0.55, night: 0, signals: signals)
        XCTAssertNotNil(falling.meteor?.fall, "The launch meteor falls by day too")
        XCTAssertEqual(falling.meteor?.grand, true, "Multi-GPU launches strike big")
        XCTAssertEqual(falling.reasonText(for: .meteor), "Meteor · job 96211 launched (akim27) · 2 GPUs")
        XCTAssertNotNil(frame(colby, at: 60, t: 0.55, night: 0, signals: signals).meteor?.crater)
        XCTAssertNil(frame(colby, at: CityFantasyDirector.meteorLife, t: 0.55, night: 0, signals: signals).meteor)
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
        let out = frame(colby, at: 0.5, t: 0, night: 1, signals: signals)
        XCTAssertNotNil(out.dragon)
        XCTAssertEqual(out.reasonText(for: .dragon), "Sky-Dragon · job 96180 completed")
        XCTAssertFalse(out.stars.isEmpty, "A completion on a clear night streaks shooting stars")
        XCTAssertNil(frame(colby, at: CityFantasyDirector.dragonFlight + 1, t: 0, night: 1, signals: signals).dragon)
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
            XCTAssertTrue(out.zombies.isEmpty)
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
        for offset in stride(from: 0.0, to: CityFantasyDirector.kaijuBeamPeriod, by: 0.5) {
            beam = beam || frame(colby, at: offset, t: 0.55, night: 0, signals: blazing).kaiju.skyBeam > 0
        }
        XCTAssertTrue(beam, "Util >= 0.78 fires the sky-breath")
    }

    func testEveryMythicKindHasLiveHoverText() {
        var signals = healthy()
        signals.pendingGPU = 7
        signals.faults = [.init(kind: .drained, plotID: colbyHaunted.gpuPlot.id, label: "n8 drained")]
        signals.started = .init(jobID: "96211", user: "akim27", gpus: 1, own: false, plotIDs: [], at: now)
        signals.completed = .init(jobID: "96180", user: "qzhou29", gpus: 1, own: true, plotIDs: [], at: now)
        signals.queuedAt = now
        let out = frame(colbyHaunted, at: 1, t: 0.0, night: 1, signals: signals)
        for kind in CityFantasyKind.allCases {
            let text = out.reasonText(for: kind)
            XCTAssertFalse(text?.isEmpty ?? true, "\(kind) has no hover text")
        }
        XCTAssertNil(CityFantasyFrame().reasonText(for: .cthulhu), "No text once an entity has gone")
    }

    // MARK: Occupancy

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

    func testShamblersKeepToWalkwaysAndOutsideLampsAndWards() {
        let f = colbyHaunted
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
        let a = fixture("A", CityRenderHarness.colbySnapshot(date: now), hauntFirstPlot: true)
        let b = fixture("B", CityRenderHarness.colbySnapshot(date: now), hauntFirstPlot: true)
        XCTAssertEqual(a.layout.sites, b.layout.sites)
        XCTAssertEqual(a.layout.zombieRoutes, b.layout.zombieRoutes)
        XCTAssertEqual(a.layout.abyss, b.layout.abyss)
        XCTAssertEqual(a.layout.kingSites, b.layout.kingSites)
        var signals = healthy()
        signals.faults = [.init(kind: .drained, plotID: a.gpuPlot.id, label: "drained")]
        signals.pendingGPU = 4
        for offset in stride(from: 0.0, to: 1_800, by: 13) {
            for (t, night) in [(0.0, 1.0), (0.78, 0.4), (0.55, 0.0)] {
                XCTAssertEqual(frame(a, at: offset, t: t, night: night, signals: signals),
                               frame(b, at: offset, t: t, night: night, signals: signals))
            }
            for showcase in CityFantasyShowcase.allCases {
                XCTAssertEqual(frame(a, at: offset, t: 0.02, night: 1, showcase: showcase),
                               frame(b, at: offset, t: 0.02, night: 1, showcase: showcase))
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
            case .zombies: XCTAssertTrue((2...4).contains(out.zombies.count), "\(out.zombies.count)")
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

    func testCthulhuStaysAtTheWaterlineWithRoomForBothWings() {
        let scale = CityVoxelEldritch.cthulhuScale
        let extent = CityVoxelEldritch.cthulhuBody(beat: 2)
        XCTAssertEqual(extent.worldBottom, 0)
        XCTAssertLessThanOrEqual(extent.groundFootHalfExtent * scale, CityVoxelEldritch.cthulhuRadius + 0.01)
        XCTAssertEqual(extent.worldExtent.height * scale, CityVoxelEldritch.cthulhuHeight, accuracy: 0.01)
        XCTAssertGreaterThan(extent.worldExtent.halfY * scale, CityVoxelEldritch.cthulhuRadius * 1.7)
    }

    func testRisenCthulhuShowsSixSeparateSeafoamEyes() {
        let front = CityVoxelStack.angleStep(heading: .pi / 4)
        let face = CityVoxelEldritch.cthulhuBody(beat: 0).rasterize(angle: front)
        var remaining = Set(face.pixels.indices.filter {
            let pixel = face.pixels[$0]
            return pixel.material == .glass && pixel.emission >= 200 && pixel.alpha > 0
        })
        var eyeCount = 0
        while let seed = remaining.first {
            remaining.remove(seed)
            eyeCount += 1
            var edge = [seed]
            while let i = edge.popLast() {
                let x = i % face.width
                let neighbors = [x > 0 ? i - 1 : -1, x < face.width - 1 ? i + 1 : -1, i - face.width, i + face.width]
                for j in neighbors where remaining.remove(j) != nil { edge.append(j) }
            }
        }
        XCTAssertEqual(eyeCount, 6, "Eyebrows, cheeks and tentacles leave all six luminous eyes visible")
    }

    func testYellowKingLoomsWithoutExtendingTheSiteAndCarriesADetachedSign() {
        let scale = CityVoxelEldritch.yellowKingScale
        let unit = CitySpriteAtlas.groundTexelsPerWorldUnit
        for beat in 0..<4 {
            let king = CityVoxelEldritch.yellowKing(beat: beat)
            let height = king.worldExtent.height * scale
            XCTAssertEqual(height, CityVoxelEldritch.yellowKingHeight, accuracy: 0.01)
            XCTAssertGreaterThan(height, 31 * 4 / unit * 1.75, "The king is substantially taller than the old figure")
            XCTAssertLessThanOrEqual(king.worldExtent.halfX * scale, CityFantasyLayout.kingHalf)
            XCTAssertLessThanOrEqual(king.worldExtent.halfY * scale, CityFantasyLayout.kingHalf)
        }
        let sign = CityVoxelEldritch.yellowSign()
        XCTAssertGreaterThan(CityVoxelEldritch.yellowSignLift + sign.worldBottom * scale - 0.16,
                             CityVoxelEldritch.yellowKingHeight, "The sign never dips into the crown")
        XCTAssertEqual(sign.worldExtent.height * scale, CityVoxelEldritch.yellowSignHeight, accuracy: 0.01)
        let stamp = sign.rasterize(angle: 2, stride: 6)
        XCTAssertTrue(stamp.pixels.contains { $0.alpha > 0 && $0.emission > 180 },
                      "The raised gold face survives overview sampling")
    }
}
