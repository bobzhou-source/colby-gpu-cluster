import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CanyonTerrainTests: XCTestCase {
    private let date = Date(timeIntervalSinceReferenceDate: 700_000_000)

    func testAllColbyLandingsRemainClearThroughBothExtremes() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: date))
        let paths = CitySceneStaticPaths(scape: scape)
        let terrain = try XCTUnwrap(paths.canyon)
        let sites = scape.plots.filter(\.isCivic)
        XCTAssertEqual(sites.count, 21)
        XCTAssertEqual(CanyonTerrain.auditPlacement(plots: sites, terrain: terrain), 0)
        XCTAssertGreaterThan(CanyonTerrain.auditPlacement(plots: sites, terrain: nil), 0)
        let clipped = CanyonTerrain(rim: terrain.rim.insetBy(dx: terrain.rim.width / 4, dy: 0), plots: sites)
        XCTAssertGreaterThan(CanyonTerrain.auditPlacement(plots: sites, terrain: clipped), 0)
        XCTAssertGreaterThan(Set(terrain.landingSites.values.map(\.restingDeckZ)).count, 1)
        let poses = CanyonTerrain.sitePoses(plots: scape.plots, ruinTiers: [:], terrain: terrain)
        XCTAssertEqual(poses.count, sites.count)
        for plot in sites {
            let pose = try XCTUnwrap(poses[plot.id])
            let site = try XCTUnwrap(terrain.landingSites[plot.id])
            XCTAssertEqual(pose.powered, (plot.node.cpu?.allocated ?? 0) > 0 && plot.node.acceptsAllocations, plot.id)
            let idle = site.pose(powered: false), active = site.pose(powered: true)
            let contact = try XCTUnwrap(terrain.bedrockZ(at: site.contactPoint))
            XCTAssertEqual(paths.terrain.elevation(site.contactPoint.x, site.contactPoint.y), contact, accuracy: 0.0001)
            XCTAssertEqual(idle.undersideZ, contact, accuracy: 0.0001)
            XCTAssertTrue((CGFloat(1)...2).contains(idle.deckZ - contact), "settled sites crush to a shallow talus skirt")
            XCTAssertLessThan(idle.deckZ, 0)
            XCTAssertGreaterThan(active.deckZ, 0)
            XCTAssertGreaterThan(active.undersideZ, contact)
            XCTAssertNil(terrain.waterSurface(at: site.contactPoint))
            let anchor = site.powerAnchor
            XCTAssertEqual(terrain.bedrockZ(at: CGPoint(x: anchor.x, y: anchor.y)), anchor.z)
            XCTAssertEqual(active.tetherSocket.z - idle.tetherSocket.z, active.deckZ - idle.deckZ, accuracy: 0.0001)
            for other in sites where other.id != plot.id {
                XCTAssertFalse(site.sweptFootprint.intersects(try XCTUnwrap(terrain.landingSites[other.id]).sweptFootprint))
            }
            XCTAssertNil(idle.waterfall)
            if plot.civicArchetype == .assembly {
                let fall = try XCTUnwrap(active.waterfall)
                let surface = try XCTUnwrap(terrain.waterSurface(at: CGPoint(x: fall.impact.x, y: fall.impact.y)))
                XCTAssertEqual(fall.impact.z, surface)
                XCTAssertEqual(paths.terrain.elevation(fall.impact.x, fall.impact.y), surface)
                XCTAssertEqual(fall.lip.z, active.deckZ)
                let density = CityVoxelProps.islandTexelsPerUnit
                let reach = CGFloat(CityVoxelProps.islandSpillHalfWidth(depth: Int((plot.d * density).rounded()))) / density
                for offset in [-reach, reach] {
                    let splash = CGPoint(x: fall.impact.x + 0.27, y: fall.impact.y + offset)
                    XCTAssertEqual(terrain.waterSurface(at: splash), surface, "\(plot.id) spill sheet should land on water")
                }
            } else { XCTAssertNil(active.waterfall) }
        }
    }

    func testWaterfallGeometryStopsOnWaterAndNeverRunsOnFailedAssembly() throws {
        let snapshot = CityRenderHarness.colbySnapshot(date: date)
        let scape = CityScape.build(snapshot: snapshot)
        let plot = try XCTUnwrap(scape.plots.first { $0.isCivic && $0.civicArchetype == .assembly && $0.mode == .lit })
        let site = LandingSite(plot: plot)
        let pose = site.pose(for: plot, ruin: nil)
        let fall = try XCTUnwrap(pose.waterfall)
        let density = CityVoxelProps.islandTexelsPerUnit
        let span = CityVoxelProps.islandSpillHalfWidth(depth: Int((plot.d * density).rounded()))
        for phase in 0..<4 {
            let water = CityVoxelProps.islandWaterfall(halfWidth: span, drop: fall.dropTexels, phase: phase)
            XCTAssertEqual(pose.deckZ + water.worldBottom * CityScale.islandScale, CanyonTerrain.waterZ, accuracy: 0.0001)
        }
        for tier in [RuinTier.quarantined, .abandoned, .collapsed] {
            let failed = try XCTUnwrap(CanyonTerrain.sitePoses(plots: [plot], ruinTiers: [plot.id: tier])[plot.id])
            XCTAssertFalse(failed.powered)
            XCTAssertNil(failed.waterfall)
            XCTAssertEqual(failed.undersideZ, site.bedrockContactZ)
        }
        let reclaimed = try XCTUnwrap(CanyonTerrain.sitePoses(plots: [plot], ruinTiers: [:], reclaimed: [plot.id])[plot.id])
        XCTAssertEqual(reclaimed, site.pose(powered: false))
        XCTAssertLessThan(reclaimed.deckZ, 0)
        XCTAssertNil(reclaimed.waterfall)
    }

    func testBendsAndTerracesAreSharedByTheRenderedOpeningAndTerrainField() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: date))
        let paths = CitySceneStaticPaths(scape: scape)
        let canyon = try XCTUnwrap(paths.canyon)
        let rim = canyon.rim
        var beds = Set<CGFloat>()
        var wetRuns = Set<Int>()
        var firstWetXs = Set<Int>()
        for y in stride(from: rim.minY + 2, to: rim.maxY - 2, by: 1.5) {
            var runs = 0
            var wasWet = false
            var first = true
            for x in stride(from: rim.minX + 2, to: rim.maxX - 2, by: 0.5) {
                let p = CGPoint(x: x, y: y)
                guard let bed = canyon.bedrockZ(at: p) else { continue }
                beds.insert(bed)
                let wet = canyon.waterSurface(at: p) != nil
                if wet && !wasWet { runs += 1 }
                if wet && first {
                    firstWetXs.insert(Int((x * 2).rounded()))
                    first = false
                }
                wasWet = wet
                XCTAssertEqual(paths.terrain.elevation(x, y), max(bed, CanyonTerrain.waterZ))
            }
            wetRuns.insert(runs)
        }
        XCTAssertGreaterThan(beds.filter { $0 > CanyonTerrain.waterZ }.count, 8)
        XCTAssertGreaterThan(firstWetXs.count, 5, "the channel must meander, not track a single straight slot")
        XCTAssertGreaterThan(wetRuns.count, 2, "side channels should join and part around alluvial shelves")
        XCTAssertFalse(canyon.paint.water.isEmpty)
    }

    func testFramePoseControlsIslandHitsOccupantsAndEmitters() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.civicSnapshot(date: date))
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: true)
        let sample = CityPalette.sample(t: 0.94)
        var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        renderer.sitePoses = frame.sitePoses
        let field = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0, cameraScale: 1, interacting: false)
        let camera = CityCamera(scale: 1, translation: CGSize(width: 5000, height: 5000))
        let plan = CityRenderPlan(scape: scape, staticPaths: paths, camera: camera, size: CGSize(width: 10000, height: 10000), band: .street)
        renderer.voxelFrame = field
        renderer.gatherCivicLights(into: field, plan: plan)
        for plot in scape.plots where plot.isCivic {
            let pose = try XCTUnwrap(frame.sitePoses[plot.id])
            var queue = CityLiveQueue()
            renderer.enqueueVoxelCivicPlot(queue: &queue, plot: plot, sample: sample, caster: renderer.shadowPainter(field.lighting),
                                          lighting: field.lighting, band: .street, wind: .init(date: date, speed: 1),
                                          cpuLoad: plot.cpuFraction ?? 0, visible: .infinite, hitSink: CitySceneHitSink())
            let pieces = queue.sortedItems()
            let base = try XCTUnwrap(pieces.first { $0.id == "island.\(plot.id)" })
            XCTAssertEqual(base.box, pose.islandBox)
            XCTAssertEqual(base.hitTarget, .civicIsland(plot.id))
            for piece in pieces where piece.id.hasSuffix(".silo") || piece.id.contains(".hall.") {
                XCTAssertEqual(piece.box.minZ, pose.deckZ, accuracy: 0.0001)
            }
            let anchor = pose.site.powerAnchor
            let lights = field.lights(at: IsoProjection.project(anchor.x, anchor.y, anchor.z), surfaceZ: anchor.z)
            XCTAssertEqual(lights.contains { $0.color == 0x65DEFF }, pose.powered, plot.id)
        }
    }
}
