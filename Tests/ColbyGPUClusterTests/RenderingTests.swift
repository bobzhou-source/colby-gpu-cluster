import CoreGraphics
import XCTest
@testable import ColbyGPUCluster
import Foundation
import SwiftUI
import Synchronization

@MainActor
final class CityBaseLayerTests: XCTestCase {
    func testIslandClassesAtProvinceScale() throws {
        let first = try IslandClasses.measure(), second = try IslandClasses.measure()
        for (pose, set) in first.thumbs {
            for (kind, stamp) in set {
                XCTAssertTrue(stamp == second.thumbs[pose]?[kind], "\(pose) \(kind): non-identical grayscale or coverage") } }
        let rungs: [(CivicLandform.Kind,Double)] = [(.crag,45),(.mesa,79),(.survey,143),(.pier,169),(.bastion,190),(.cascade,218),(.atoll,240)]
        for pose in ["rest","half","lift"] {
            let set = try XCTUnwrap(first.thumbs[pose])
            for (i,a) in rungs.enumerated() {
                let thumb = try XCTUnwrap(set[a.0])
                for b in rungs.prefix(i) {
                    let d = thumb.distance(try XCTUnwrap(set[b.0]))
                    XCTAssertGreaterThanOrEqual(d,18,"\(pose) \(a.0)–\(b.0)") } }
        }
        var prior = -1.0
        for (kind,value) in rungs {
            XCTAssertEqual(try XCTUnwrap(first.noon[kind]), value, accuracy:12, "\(kind)")
            let night = try XCTUnwrap(first.night[kind]); XCTAssertGreaterThan(night,prior,"\(kind)"); prior = night
            if kind != .survey { XCTAssertGreaterThanOrEqual(try XCTUnwrap(first.peak[kind]),150,"\(kind)") }
        }
    }
    func testIslandMachineryHasPhysicalSupportAndShapedLight() throws {
        for health in [0, 4, 8] {
            let lens = CityVoxelProps.liftLantern(health: health, flashing: true).rasterize()
            let lit = lens.pixels.filter { $0.emission > 0 }
            XCTAssertFalse(lit.isEmpty)
            XCTAssertTrue(lens.pixels.contains { $0.alpha == 0 })
            XCTAssertTrue(lens.pixels.contains { $0.alpha > 0 && $0.emission == 0 })
        }
        let cargo = CityVoxelProps.cargoPallet(9).rasterize().pixels.filter { $0.alpha > 0 }
        XCTAssertGreaterThan(try XCTUnwrap(cargo.map(\.z).max()), 24)
        XCTAssertGreaterThan(Set(cargo.map(\.color)).count, 4)
        let plots = CityScape.build(snapshot: IslandClasses.fixture).plots.filter(\.isCivic)
        for p in plots {
            let rack = try XCTUnwrap(p.civicLandform.pallet, p.id)
            XCTAssertTrue(rack.cityCorners.allSatisfy { p.civicLandform.plateau($0, margin: 0.3) })
            XCTAssertFalse(p.civicLandform.sockets.contains { rack.intersects($0.rect) })
            XCTAssertEqual(p.footprint.size, p.capacity.size)
            XCTAssertLessThanOrEqual(CityStateStyle.Progression.crew.count(p.capacity, p.capacity.cores, jobs: 100), p.capacity.stations)
        }
    }
    func testIslandClassesReserveMassPadAndWalkableDeck() throws {
        let city = CityScape.build(snapshot:IslandClasses.fixture), graph = CitySceneStaticPaths(scape:city).pathGraph
        let plots = city.plots.filter(\.isCivic)
        XCTAssertEqual(plots.count,8)
        XCTAssertEqual(Set(plots.map { $0.civicLandform.kind }), Set(CivicLandform.Kind.allCases))
        for plot in plots {
            let form = plot.civicLandform, pad = CivicArchetype.shuttleLanding(on:plot.footprint)
            XCTAssertEqual(CityVoxelCivic.placementViolations(for:plot), [], plot.id)
            let mass = CGRect(x:1.2,y:1.7,width:21.5,height:14.8).intersection(.init(x:0,y:0,width:plot.w,height:plot.d))
            let p = CGPoint(x:pad.x-plot.x,y:pad.y-plot.y), apron = CGRect(x:p.x-1.9,y:plot.d-3.5,width:3.8,height:3.5)
            for rect in [mass,apron] {
                var errors = 0
                for x in stride(from:rect.minX,to:rect.maxX,by:0.1) { for y in stride(from:rect.minY,to:rect.maxY,by:0.1) {
                    if form.relief(.init(x:x,y:y)) != 0 { errors += 1 } } }
                XCTAssertEqual(errors,0,"\(plot.id) \(rect)") }
            let walk = form.promenade
            for socket in form.sockets {
                let hull = socket.rect.cityInset(-CityScale.walkerClearance)
                XCTAssertFalse(walk.indices.contains { i in
                    citySegmentIntersects(walk[i], walk[(i + 1) % walk.count], hull)
                }, "\(plot.id) landmark cuts the perimeter into a dead end")
                XCTAssertLessThanOrEqual(socket.height,7)
                XCTAssertGreaterThanOrEqual(socket.center.cityDistance(p),socket.radius+3,"\(plot.id)")
                XCTAssertFalse(mass.intersects(socket.rect.cityInset(-0.6)),"\(plot.id) \(socket)")
                for i in 0..<24 { let a = CGFloat(i)*CGFloat.pi/12
                    let q = socket.center.cityShift(CGVector(dx:cos(a),dy:sin(a)), socket.radius+0.6)
                    XCTAssertEqual(form.relief(q),0,"\(plot.id) \(socket) at \(q)") } }
            let start = try XCTUnwrap(graph.deckPad(forPlot:plot.id)), ord = graph.nodes[start].deckOrd
            XCTAssertEqual(graph.nodes[start].point,pad,"\(plot.id)")
            var reached = Set<Int>(), stack = [start]
            while let id = stack.popLast() {
                guard reached.insert(id).inserted else { continue }
                let q = graph.nodes[id].point
                XCTAssertTrue(form.plateau(.init(x:q.x-plot.x,y:q.y-plot.y), margin:0.5999),"\(plot.id) \(q)")
                stack += graph.neighbors[id].filter { !graph.isAir(id,$0) } }
            XCTAssertEqual(reached,Set(graph.nodes.indices.filter { graph.nodes[$0].deckOrd == ord }),"\(plot.id) disconnected rail")
        }
    }
    func testLeasedUFOClearsRoofs() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        let snapshot = CityScenario.fixture(.colby, date: date), city = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: city), sim = CityWorldSimulation()
        var next = date
        for plot in city.plots where !plot.isCivic {
            var leased = snapshot.leasing(plot); leased.generatedAt = next
            let scape = city.updatingActivity(from: leased)
            let boxes = scape.plots.flatMap { p in p.buildings.map { CityVoxelBuildings.worldBounds(plot: p, building: $0) } }
            XCTAssertFalse(boxes.isEmpty)
            sim.reconcile(scape: scape, date: next, reduceMotion: false, observation: .init(snapshot: leased))
            let (arrival, at) = try sim.leaseProofFrame(scape, paths, plotID: plot.id, at: next)
            XCTAssertEqual(arrival.directives.world.crews.first { $0.role == .ufo }?.plot, plot.id)
            let area = plot.leaseCourt.citySquare(4.1)
            let roof = boxes.filter { $0.footprint.intersects(area) }.map(\.maxZ).max() ?? 0
            for offset in [0.0, 1.43, 2.86, 4.2857] {
                let frame = offset == 0 ? arrival : sim.frame(scape: scape, staticPaths: paths, date: at + offset, band: .street, reduceMotion: false)
                XCTAssertTrue(frame.ufo.visible); XCTAssertEqual(frame.ufo.worldCenter, plot.leaseCourt)
                let box = CityVoxelAerial.ufoBox(frame.ufo)
                XCTAssertGreaterThanOrEqual(box.minZ, roof + 0.5, plot.id)
                XCTAssertLessThanOrEqual(box.footprint.width, 7.6)
                for b in boxes where b.footprint.intersects(box.footprint) {
                    XCTAssertEqual(CityWorldBox.isBehind(box, b), false, plot.id)
                }
            }
            next = at + 4.5
        }
    }
    func testSkyCeilingGroundsLowAerials() {
        func order(tower: CGFloat, heights: [CGFloat]) -> [Int] {
            var scene = CityDepthScene<Int>()
            scene.add(.init(sortKey: 0, box: .init(x: 1, y: 1, w: 6, d: 6, z1: tower)), payload: 0)
            for (i, z) in heights.enumerated() {
                let box = CityWorldBox(x: -3, y: -3, w: 3, d: 3, z0: z, z1: z + 3)
                scene.add(.init(layer: .aerial, sortKey: -z, box: box), payload: i + 1)
            }
            return scene.paintOrder()
        }
        XCTAssertEqual(order(tower: 10, heights: [5]), [1, 0])
        XCTAssertEqual(order(tower: 10, heights: [12]), [0, 1])
        XCTAssertEqual(order(tower: 4, heights: [5]), [0, 1])
        XCTAssertEqual(order(tower: 10, heights: [5, 12]), [1, 0, 2])
    }
    func testPavilionCoursesFillAnnexAndKeepRevealAndGlazing() throws {
        let node = ClusterNode(name: "annex", gres: [], state: "allocated", status: .busy, stateLabel: "Allocated", jobs: [])
        let building = BuildingSpec(ox: 2, oy: 2, bw: 6, bd: 5, h: 9, crackSeed: false,
            facade: RGB(r: 198, g: 175, b: 147), tiers: [.init(f0: 0, f1: 0.6, inset: 0), .init(f0: 0.6, f1: 1, inset: 0.5)], revealStage: 1)
        let plot = CityPlot(node: node, gpuIndex: 0, gpuCount: 1, x: 9, y: 12, w: 12, d: 10, mode: .lit, buildings: [building], hasCrane: false)
        let slot = try XCTUnwrap((0..<10).first { CityVoxelBuildings.Design(plot: plot, building: building, slot: $0).crossWing })
        func plan(course: UInt8, remodel: Bool, stage: Int = CityDensity.stageCount, previous: BuildingPlan? = nil) -> BuildingPlan {
            CityVoxelBuildings.plan(for: plot, building: building, slot: slot, stage: stage,
                condition: .init(course: course, remodel: remodel), era: .idle, host: false, previous: previous)
        }
        let origin = CityVoxelBuildings.origin(plot: plot, building: building)
        let campus = plan(course: 0, remodel: false)
        XCTAssertNil(campus.scaffold)
        let partial = try XCTUnwrap(plan(course: 0, remodel: false, stage: 1).pavilion)
        var previous = campus, annexArea = 0
        for course in UInt8(0)...3 {
            let changing = plan(course: course, remodel: true, previous: previous)
            let masonry = try XCTUnwrap(changing.pavilion)
            XCTAssertEqual(masonry.tiers.count, building.tiers.count + Int(course))
            let ground = try XCTUnwrap(masonry.tiers.first)
            let filledArea = ground.halls.reduce(0) { $0 + $1.span.w * $1.span.d }
            XCTAssertGreaterThan(filledArea, annexArea)
            if course == 3 { XCTAssertEqual(filledArea, ground.span.w * ground.span.d) }
            annexArea = filledArea
            let site = try XCTUnwrap(changing.scaffold)
            XCTAssertTrue(site.hasLift)
            XCTAssertEqual(site.workDeckTop, masonry.height - 2)
            let light = CityWindowLight(darkness: 1)
            let emission = RoomEmissionMask(plan: changing, powered: true, light: light, busy: 1)
            XCTAssertEqual(emission.litCount, changing.rooms.count)
            let renderer = CityRenderer.VoxelPavilion(design: masonry.design,
                activity: .init(state: .allocated, heat: 4, owner: false, emission: emission, remodel: true),
                height: masonry.height, complete: masonry.complete, plan: changing)
            let stack = renderer.stack(building: building)
            let visual = stack.worldBox(at: origin)
            XCTAssertEqual(BuildingPlan.envelope(changing.solids), changing.physicalBounds)
            XCTAssertTrue(visual.footprint.cityInset(-0.001).contains(changing.physicalBounds.footprint))
            XCTAssertEqual(visual.maxZ, changing.physicalBounds.maxZ, accuracy: 0.001)
            XCTAssertTrue(changing.solids.contains { $0.minY >= building.oy + plot.y + building.bd })
            if course == 3 {
                let shell = renderer.stack(building: building, layer: .shell).rasterize(stride: 4)
                XCTAssertTrue(shell.pixels.contains { $0.material == .glass && emission.contains(Int($0.emissionGroup)) })
            }
            let stillPartial = try XCTUnwrap(plan(course: course, remodel: true, stage: 1).pavilion)
            XCTAssertEqual(stillPartial.height, partial.height)
            XCTAssertFalse(stillPartial.complete)
            XCTAssertEqual(stillPartial.tiers.count, 1)
            previous = changing
        }
        let tower = plan(course: 3, remodel: false, previous: previous)
        XCTAssertNil(tower.scaffold)
        XCTAssertEqual(tower.rooms, previous.rooms)
        XCTAssertGreaterThan(tower.physicalBounds.maxZ, campus.physicalBounds.maxZ + 4)
        let shrunk = plan(course: 0, remodel: false, previous: tower)
        XCTAssertEqual(shrunk.physicalBounds, campus.physicalBounds)
        XCTAssertEqual(shrunk.rooms, campus.rooms)
    }

    func testSettledTowerBoundsMatchRetainedProvincePlate() throws {
        let scape = CityDioramaFixture.scape, paths = CityDioramaFixture.paths, snapshot = CityDioramaFixture.snapshot
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.mode == .lit && !$0.buildings.isEmpty })
        let building = try XCTUnwrap(plot.buildings.first), stage = CityDensity.stageCount
        let tower = CityVoxelBuildings.plan(for: plot, building: building, slot: 0, stage: stage,
            condition: .init(course: 3), era: .idle, host: false)
        let date = snapshot.generatedAt, sample = CityPalette.sample(t: 0.5), sim = CityWorldSimulation()
        sim.reconcile(scape: scape, date: date, reduceMotion: true, observation: .init(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty))
        let source = sim.frame(scape: scape, staticPaths: paths, date: date, band: .province, reduceMotion: true, sample: sample)
        var plans = source.buildingPlans
        plans[tower.id] = tower
        let frame = CityFrameState(vitals: source.vitals, mood: source.mood, policy: source.policy, cloudTravel: source.cloudTravel,
            identity: source.identity, telemetry: source.telemetry, agents: source.agents, vehicles: source.vehicles,
            buildingPlans: plans, occupiedRooms: source.occupiedRooms, sitePoses: source.sitePoses, ruinAprons: source.ruinAprons,
            roadCondition: source.roadCondition, rowboat: source.rowboat, campground: source.campground, campfireStokes: source.campfireStokes,
            ferryHorn: source.ferryHorn, cpuPending: source.cpuPending, titanWake: source.titanWake, titanLoad: source.titanLoad,
            titanReasonText: source.titanReasonText, titanWatchPoint: source.titanWatchPoint, directives: source.directives,
            titanWinkUntil: source.titanWinkUntil, gentlePuffsByPlot: source.gentlePuffsByPlot, hazardSighsByPlot: source.hazardSighsByPlot,
            arrivalsByPlot: source.arrivalsByPlot, lightningFlashOverride: source.lightningFlashOverride, runtimeEras: source.runtimeEras, festivalLights: source.festivalLights)
        let viewport = CGSize(width: 200, height: 150)
        let camera = CityCamera.centered(on: tower.physicalBounds.projectedBounds.cityCenter, scale: 0.7, in: viewport)
        func hit(interacting: Bool) throws -> CitySceneEntity {
            let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true, densityStages: [plot.id: stage], isInteracting: interacting)
            let sink = CitySceneHitSink()
            let size = viewport
            let picture = CityInk.image(size: size, scale: 1) { context in
                renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: sample, palette: AppTheme.graphite.palette,
                    camera: camera, band: .province, frame: frame, refreshState: .fresh,
                    hoverPoint: nil, selectedPlotID: nil, bubble: nil, hitSink: sink)
            }
            _ = try XCTUnwrap(picture)
            return try XCTUnwrap(sink.entities.first { $0.id == "pavilion.\(plot.id).0" })
        }
        let live = try hit(interacting: true), retained = try hit(interacting: false)
        let audit = CityLiveQueue.audit
        defer { CityLiveQueue.audit = audit }
        var repainted = false
        CityLiveQueue.audit = { if $0.id == retained.id { repainted = true } }
        XCTAssertEqual(try hit(interacting: false), retained)
        XCTAssertFalse(repainted, "The same retained plate must supply the settled tower hit.")
        XCTAssertEqual(retained, live)
        XCTAssertEqual(retained.box, tower.physicalBounds)
        XCTAssertEqual(retained.visualBounds, camera.placing(tower.physicalBounds.projectedBounds))
    }

    func testCanyonWaterCastProjectsTheRockBelowItsDeckWithoutDither() throws {
        let light = CityLighting.sample(palette: CityPalette.sample(t: 0.5))
        var hull = CityVoxelStack()
        hull.box(-36, -36, -12, 72, 72, 12, 0x54576B, material: .slate)
        let shadow = try XCTUnwrap(hull.shadow(lighting: light, elevation: 16, layer: .waterCast))
        let image = shadow.image, data = try XCTUnwrap(image.dataProvider?.data), pixels = try XCTUnwrap(CFDataGetBytePtr(data))
        for y in (image.height / 2 - 2)...(image.height / 2 + 2) {
            for x in (image.width / 2 - 2)...(image.width / 2 + 2) {
                XCTAssertEqual(pixels[y * image.bytesPerRow + x * 4 + 3], 255)
            }
        }
        XCTAssertNil(hull.shadow(lighting: light, elevation: 0, layer: .waterCast), "A fully submerged hull cannot shade the surface")
    }
    func testThreeStopTour() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let result = try CityRenderBenchmark.tour(directory: dir, limit: 3, frames: 5)
        XCTAssertEqual(result["violations"] as? [String], [])
        XCTAssertEqual((result["frames"] as? [String: Double])?["n"], 15)
        XCTAssertEqual(result["parcelsAnalytic"] as? UInt32, 0)
        let counts = try XCTUnwrap(result["combatCounts"] as? [String: Int])
        var observed: [String: Int] = [:]
        for stop in try XCTUnwrap(result["stops"] as? [[String: Any]]) {
            observed.merge(try XCTUnwrap(stop["combatCounts"] as? [String: Int]), uniquingKeysWith: +)
        }
        for (event, n) in observed { XCTAssertLessThanOrEqual(n, counts[event, default: 0]) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".png") }.count, 3)
    }

    func testTourCaptureAppendsLivePublications() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = CityScenario.fixture(.colby), sim = CityWorldSimulation()
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape)
        sim.reconcile(scape: scape, date: snapshot.generatedAt, reduceMotion: false,
                      observation: .init(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty))
        let size = CGSize(width: 600, height: 400)
        for index in 0..<2 {
            let pub = CityScenePublication(director: sim, scape: scape, paths: paths, date: snapshot.generatedAt + Double(index) * 8,
                                           band: .street, reduceMotion: false, preview: nil)
            let p = try XCTUnwrap(scape.plots.first)
            let stop = CityRenderBenchmark.Stop(kind: "reservation", id: p.id, focus: p.footprint.cityCenter.cityProjection)
            let camera = CityCamera.centered(on: stop.focus, scale: CityRenderBenchmark.scales[index], in: size)
            try CityRenderBenchmark.capture(stop, pub, scape, paths, camera, size, 1, snapshot, dir)
        }
        let rows = try String(contentsOf: dir.appendingPathComponent("tour.jsonl"), encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 2)
        for (i, line) in rows.enumerated() {
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            XCTAssertEqual(obj["scale"] as? Double, CityRenderBenchmark.scales[i])
            XCTAssertEqual(obj["violations"] as? [String], [])
            XCTAssertNotNil(NSImage(contentsOf: dir.appendingPathComponent(try XCTUnwrap(obj["png"] as? String))))
        }
    }

    func testUnpaintedFieldRevisionKeepsItsOwnDecalsDuringCatchUp() {
        var field = WorldField(w: 4, h: 4)
        field.depositRubble(0, 255)
        field.refresh(at: 0)
        let earlier = field
        field.depositRubble(15, 255)
        field.refresh(at: 0.5)
        let last = field.center(15).cityProjection
        XCTAssertEqual(earlier.decals[0]?[.rubble(true)]?.1.contains(last), false)
        XCTAssertEqual(field.decals[0]?[.rubble(true)]?.1.contains(last), true)
    }

    func testPlotsOnlyDrawTheirOwnDecals() throws {
        let scape = CityScape.build(snapshot: CityScenario.fixture(.colby))
        var field = WorldField(scape: scape, paths: CitySceneStaticPaths(scape: scape))
        let a = try XCTUnwrap(field.plot.firstIndex { $0 > 0 }), first = field.plot[a]
        let b = try XCTUnwrap(field.plot.firstIndex { $0 > 0 && $0 != first }), second = field.plot[b]
        field.depositRubble(a, 255); field.depositRubble(b, 100)
        field.water[a] = 1
        field.refresh(at: 0)
        XCTAssertNotNil(field.decals[first]?[.wet(false)])
        XCTAssertNil(field.decals[second]?[.wet(false)])
        XCTAssertEqual(Set(field.decals.keys), [first, second])
        for (i, ordinal, dense) in [(a, first, true), (b, second, false)] {
            let bucket = try XCTUnwrap(field.decals[ordinal])
            let (path, bounds) = try XCTUnwrap(bucket[.rubble(dense)])
            let p = field.center(i)
            XCTAssertEqual(path.boundingRect, bounds)
            XCTAssertTrue(bounds.contains(IsoProjection.project(p.x, p.y)))
            XCTAssertNil(bucket[.rubble(!dense)])
        }
    }

    func testCachedProjectedTileUsesCurrentCameraAfterPanAndZoom() {
        let tile = CGRect(x: 13.5, y: 13.5, width: 20, height: 10)
        let rendered = CityCamera(scale: 2, translation: CGSize(width: 13, height: -7))
        let displayed = CityCamera(scale: 3, translation: CGSize(width: 31, height: 17))

        XCTAssertEqual(CityBaseLayerPolicy.destinationRect(tile: tile, camera: rendered),
                       CGRect(x: 40, y: 20, width: 40, height: 20))
        XCTAssertEqual(CityBaseLayerPolicy.destinationRect(tile: tile, camera: displayed),
                       CGRect(x: 71.5, y: 57.5, width: 60, height: 30))
    }

    func testInvalidCameraScalesHaveNoVisibleProjectedRect() {
        let viewport = CGSize(width: 800, height: 600)
        for scale: CGFloat in [.nan, .infinity, 0, -1] {
            let camera = CityCamera(scale: scale, translation: .zero)
            XCTAssertTrue(CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport).isNull)
        }
    }

    func testKeyIgnoresOccupancyAndCameraNudgesWithinTheSameRasterBucket() {
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let node = ClusterNode(
            name: "n4", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed",
            jobs: [], cpu: SchedulerAllocation(total: 64, allocated: 8),
            memoryMB: SchedulerAllocation(total: 100, allocated: 20), kind: .cpu
        )
        let snapshot = ClusterSnapshot(generatedAt: date, nodes: [], pending: [], cpuNodes: [node])
        let busyNode = ClusterNode(
            name: "n4", gres: [], state: "MIXED", status: .busy, stateLabel: "Busy",
            jobs: [],
            cpu: SchedulerAllocation(total: 64, allocated: 40),
            memoryMB: SchedulerAllocation(total: 100, allocated: 90), kind: .cpu
        )
        let busy = ClusterSnapshot(generatedAt: date, nodes: [], pending: [], cpuNodes: [busyNode])
        let viewport = CGSize(width: 800, height: 600)
        let camera = CityCamera(scale: 1.1, translation: CGSize(width: 12, height: -4))
        let moved = CityCamera(scale: 1.15, translation: CGSize(width: 40, height: 18))

        let idleKey = CityBaseRenderKey.make(
            geometrySignature: CityScape.geometrySignature(of: snapshot),
            viewport: viewport, displayScale: 2, paletteBucket: 40,
            camera: camera, band: .province, storm: false
        )
        let jobKey = CityBaseRenderKey.make(
            geometrySignature: CityScape.geometrySignature(of: busy),
            viewport: viewport, displayScale: 2, paletteBucket: 40,
            camera: moved, band: .province, storm: false
        )
        XCTAssertEqual(idleKey.geometrySignature, jobKey.geometrySignature)
        XCTAssertFalse(idleKey.geometrySignature.contains("occupancy"))
        // A small camera nudge that stays inside the same scale bucket and
        // snapped tile must not change the plate key. Occupancy changes never do.
        if idleKey.scaleBucket == jobKey.scaleBucket, idleKey.tile == jobKey.tile {
            XCTAssertEqual(idleKey, jobKey)
        } else {
            XCTAssertEqual(idleKey.geometrySignature, jobKey.geometrySignature)
            XCTAssertEqual(idleKey.paletteBucket, jobKey.paletteBucket)
        }

        let jobOnly = CityBaseRenderKey.make(
            geometrySignature: CityScape.geometrySignature(of: busy),
            viewport: viewport, displayScale: 2, paletteBucket: 40,
            camera: camera, band: .province, storm: false
        )
        XCTAssertEqual(idleKey, jobOnly, "occupancy-only snapshot change must keep the plate key")
    }

    func testKeyTracksBandAndStormAtTheSameScaleBucket() {
        let viewport = CGSize(width: 800, height: 600)
        // 1.15 sits inside the city→province hysteresis window, so either
        // band may be displayed at the very same scale bucket.
        let camera = CityCamera(scale: 1.15, translation: .zero)
        func key(_ band: ZoomBand, storm: Bool) -> CityBaseRenderKey {
            CityBaseRenderKey.make(
                geometrySignature: "fixture", viewport: viewport,
                displayScale: 2, paletteBucket: 40, camera: camera, band: band, storm: storm
            )
        }
        let province = key(.province, storm: false)
        let city = key(.city, storm: false)
        let stormy = key(.province, storm: true)
        XCTAssertEqual(province.scaleBucket, city.scaleBucket)
        XCTAssertEqual(province.scaleBucket, stormy.scaleBucket)
        XCTAssertEqual(province.tile, city.tile)
        XCTAssertNotEqual(province, city)
        XCTAssertNotEqual(province, stormy)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        XCTAssertTrue(CityBaseLayerPolicy.needsRequest(displayed: province, desired: city, visible: visible, scale: 1.15))
        XCTAssertTrue(CityBaseLayerPolicy.needsRequest(displayed: province, desired: stormy, visible: visible, scale: 1.15))
        XCTAssertFalse(CityBaseLayerPolicy.needsRequest(displayed: stormy, desired: stormy, visible: visible, scale: 1.15))
    }

    func testRequestOnlyOnTileExitOrScaleDivergence() {
        let camera = CityCamera(scale: 1, translation: .zero)
        let viewport = CGSize(width: 800, height: 600)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let key = CityBaseRenderKey(
            geometrySignature: "campus",
            paletteBucket: 12,
            displayScale: 2,
            scaleBucket: CityBaseLayerPolicy.scaleBucket(for: 1),
            tile: CityBaseLayerPolicy.tileRect(visible: visible, content: .infinite),
            content: .infinite, band: .city, storm: false
        )
        XCTAssertFalse(
            CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: visible, scale: 1)
        )

        let ribbon = CGSize(width: 800, height: 640)
        let ribbonVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: ribbon)
        XCTAssertFalse(
            CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: ribbonVisible, scale: 1),
            "ribbon-sized viewport growth must stay inside the cached tile margin"
        )

        let panned = CityCamera(scale: 1, translation: CGSize(width: 900, height: 0))
        let pannedVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: panned, viewport: viewport)
        XCTAssertTrue(
            CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: pannedVisible, scale: 1)
        )

        XCTAssertFalse(CityBaseLayerPolicy.scaleDiverges(1, from: 1.3))
        XCTAssertTrue(CityBaseLayerPolicy.scaleDiverges(1, from: 1.5))
        XCTAssertTrue(
            CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: visible, scale: 1.5)
        )
    }

    func testCoverageRequiresWholeVisibleTileAndCompatibleGeometry() {
        let landed = key(scale: 1)
        let visible = CGRect(x: 100, y: 20, width: 300, height: 260)
        XCTAssertTrue(CityBaseLayerPolicy.canDisplay(landed, for: landed, visible: visible))
        XCTAssertFalse(CityBaseLayerPolicy.canDisplay(landed, for: landed, visible: visible.offsetBy(dx: 0.1, dy: 0)))
        for (topology, content) in [("different", CGRect.infinite), ("campus", landed.tile)] {
            let incompatible = CityBaseRenderKey(geometrySignature: topology, paletteBucket: 42, displayScale: 2,
                                                 scaleBucket: 1, tile: landed.tile, content: content, band: .city, storm: false)
            XCTAssertFalse(CityBaseLayerPolicy.canDisplay(landed, for: incompatible, visible: visible))
        }
    }

    func testSameRungZoomRefinesToDeviceScaleAndBandAndCoverageBypassSettleDelay() {
        let original = key(scale: 1.4)
        let landed = CityBaseFrame(key: original, image: Self.image(color: 1), pixelScale: 2.2)
        let visible = CGRect(x: 80, y: 80, width: 160, height: 140)
        func delay(_ key: CityBaseRenderKey, _ scale: CGFloat, _ moving: Bool = true, dx: CGFloat = 0) -> Duration? {
            CityBaseLayerPolicy.requestDelay(displayed: landed, desired: key, visible: visible.offsetBy(dx: dx, dy: 0),
                                             scale: scale, interacting: moving)
        }
        XCTAssertNil(delay(original, 1.1))
        XCTAssertEqual(delay(original, 1.16), .milliseconds(100))
        XCTAssertEqual(delay(original, 1.16, false), .zero)
        XCTAssertEqual(delay(original, 1.1, dx: 161), .zero)
        let band = CityBaseRenderKey(geometrySignature: "campus", paletteBucket: 42, displayScale: 2,
                                     scaleBucket: 1.4, tile: original.tile, content: .infinite, band: .province, storm: false)
        XCTAssertEqual(delay(band, 1.1), .zero)
    }

    func testDetailFollowsDisplayedPixelsNotAtlasScaleOrLabelBand() {
        let low = CityDetail(scale: 1.6, display: 1), high = CityDetail(scale: 1.6, display: 2)
        XCTAssertEqual(low.person, .mark)
        XCTAssertEqual(high.person, .full)
        XCTAssertEqual(high, CityDetail(scale: 3.2, display: 1))
        XCTAssertGreaterThan(low.stride(modelScale: 1), high.stride(modelScale: 1))
        XCTAssertLessThan(low.fittings, high.fittings)
        func key(_ scale: CGFloat) -> CityBaseRenderKey {
            .make(geometrySignature: "retina", viewport: CGSize(width: 400, height: 300), displayScale: 2,
                  paletteBucket: 42, camera: CityCamera(scale: scale, translation: .zero), band: .city)
        }
        // Same label and raster bucket, but an apron fitting crosses two pixels.
        let near = key(1.12), far = key(1.07)
        XCTAssertEqual(near.scaleBucket, far.scaleBucket)
        XCTAssertFalse(near.hasSamePaint(as: far))
        XCTAssertTrue(near.hasSamePaint(as: key(1.16)))
    }

    func testRetinaVoxelStrideDoesNotChangeWhenDragBeginsOrEnds() {
        let sample = CityPalette.sample(t: 0.5)
        let state = CityWorldSimulation().frame(scape: CityDioramaFixture.scape,
            staticPaths: CityDioramaFixture.paths, date: CityDioramaFixture.snapshot.generatedAt,
            band: .city, reduceMotion: true, sample: sample)
        for (scale, display, stride) in [(0.9, 1.0, 3), (0.9, 2, 2), (1.5, 2, 1)] {
            let strides = [false, true, false].map {
                CityVoxelFrame(sample: sample, frame: state, time: 0, flash: 0, cameraScale: CGFloat(scale),
                               interacting: $0, displayScale: CGFloat(display)).rasterStride }
            XCTAssertEqual(strides, [stride, stride, stride])
        }
    }

    func testRasterPaddingDoesNotStretchPixelsAtFractionalZoom() throws {
        let tile = CGRect(x: -13, y: -18, width: 31.21, height: 17.067)
        let key = CityBaseRenderKey(geometrySignature: "fixture", paletteBucket: 48, displayScale: 2,
                                    scaleBucket: 1.4, tile: tile, content: .infinite, band: .city, storm: false)
        let camera = CityCamera(scale: 1.13, translation: .zero)
        let plate = try XCTUnwrap(CityGroundPlate.render(.init(scape: CityDioramaFixture.scape,
            staticPaths: CityDioramaFixture.paths, sample: CityPalette.sample(t: 0.5), key: key, cameraScale: camera.scale)))
        let destination = CityBaseLayerPolicy.destinationRect(tile: plate.projectedRect, camera: camera)
        XCTAssertEqual(destination.width * 2, CGFloat(plate.image.width), accuracy: 1e-9)
        XCTAssertEqual(destination.height * 2, CGFloat(plate.image.height), accuracy: 1e-9)
        XCTAssertEqual(plate.projectedRect.origin, tile.origin)
        XCTAssertTrue(plate.projectedRect.contains(tile))
    }

    func testNativeGroundMatchesCaptureAtFractionalZoomWithPaddedRows() throws {
        let paths = CityDioramaFixture.paths, origin = paths.projectedGroundBounds.cityCenter
        let tile = CGRect(x: origin.x - 17, y: origin.y - 14, width: 33.1, height: 27.6)
        let key = CityBaseRenderKey(geometrySignature: "native", paletteBucket: 48, displayScale: 2,
                                    scaleBucket: 1.4, tile: tile, content: .infinite, band: .city, storm: false)
        let job = CityGroundPlateRequest(scape: CityDioramaFixture.scape, staticPaths: paths,
                                         sample: CityPalette.sample(t: 0.5), key: key, cameraScale: 1.13)
        let reference = try XCTUnwrap(CityGroundPlate.render(job))
        let live = try XCTUnwrap(CityGroundPlate.render(job, reusing: nil, live: true))
        XCTAssertNotNil(live.display)
        let image = live.image
        let copy = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: reference.image.bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        copy.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let capture = try XCTUnwrap(reference.image.dataProvider?.data) as Data
        XCTAssertTrue(capture.contains { $0 != 0 })
        XCTAssertEqual(Data(bytes: try XCTUnwrap(copy.data), count: copy.bytesPerRow * image.height), capture)
    }

    func testStreetTileOpensFirstAndKeepsDetailWhenOverviewLandsWithoutMovement() async throws {
        let coordinator = CityBaseRenderCoordinator()
        let content = CGRect(x: -800, y: -200, width: 1600, height: 600)
        let detail = CityBaseRenderKey(geometrySignature: "campus", paletteBucket: 42, displayScale: 2,
                                       scaleBucket: 4, tile: CGRect(x: 0, y: 0, width: 400, height: 300),
                                       content: content, band: .street, storm: false)
        let startup = try XCTUnwrap(CityBaseDemand(desired: detail, visible: detail.tile, scale: 4,
                                                  displayed: nil, interacting: false, fit: 0.5))
        XCTAssertEqual(startup.key, detail)
        coordinator.request(key: startup.key, delay: .zero) { Self.plate(key: detail, color: 2) }
        for _ in 0..<40 where coordinator.frame == nil { try await Task.sleep(for: .milliseconds(5)) }
        let outside = detail.tile.offsetBy(dx: -450, dy: 0)
        XCTAssertEqual(coordinator.displayFrame(for: detail, visible: outside)?.key, detail, "Keep the tile until an overview exists")
        let atlas = try XCTUnwrap(CityBaseDemand(overview: detail, fit: 0.5))
        XCTAssertEqual(atlas.key.tile, content)
        XCTAssertEqual(atlas.key.band, .province)
        coordinator.request(key: atlas.key, delay: atlas.delay, background: true) { Self.plate(key: atlas.key, color: 1) }
        coordinator.cancel(primaryOnly: true)
        for _ in 0..<40 where coordinator.overview == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(coordinator.frame?.key, detail)
        var repainted = detail
        repainted.roadConditionID = UUID()
        XCTAssertEqual(coordinator.displayFrame(for: repainted, visible: detail.tile)?.key, detail)
        XCTAssertEqual(coordinator.displayFrame(for: repainted, visible: outside)?.key, atlas.key)
        XCTAssertTrue(CityBaseLayerPolicy.needsRequest(displayed: detail, desired: repainted, visible: detail.tile, scale: 4))
        let moved = CityBaseRenderKey(geometrySignature: "other", paletteBucket: 42, displayScale: 2, scaleBucket: 4,
                                      tile: detail.tile, content: content, band: .street, storm: false)
        XCTAssertNil(coordinator.displayFrame(for: moved, visible: detail.tile))
        XCTAssertNil(coordinator.displayFrame(for: moved, visible: outside))
    }

    func testStaleFrameKeepsDisplayingWhileReplacementIsPending() async {
        let coordinator = CityBaseRenderCoordinator()
        let first = key(scale: 1)
        coordinator.request(key: first, delay: .zero) { Self.plate(key: first, color: 1) }
        for _ in 0..<40 where coordinator.frame == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(coordinator.frame?.key, first)

        let second = key(scale: 2)
        coordinator.request(key: second, delay: .milliseconds(80)) {
            Thread.sleep(forTimeInterval: 0.05)
            return Self.plate(key: second, color: 2)
        }
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(coordinator.frame?.key, first, "stale plate stays visible while the next plate is pending")
        XCTAssertTrue(CityBaseLayerPolicy.canDisplay(first, for: second, visible: first.tile))

        for _ in 0..<40 where coordinator.frame?.key != second {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(coordinator.frame?.key, second)
    }

    func testCancelledRasterRetainsItsSlotAndOnlyLatestPendingCropRuns() async throws {
        let coordinator = CityBaseRenderCoordinator()
        let probe = RenderProbe()
        let release = DispatchSemaphore(value: 0), releaseCrop = DispatchSemaphore(value: 0)
        defer { release.signal(); releaseCrop.signal() }
        let content = CGRect(x: -500, y: -500, width: 1000, height: 1000)
        let first = key(scale: 1, content: content)
        coordinator.request(key: first, delay: .zero) {
            probe.record(tileX: 0, onMain: Thread.isMainThread)
            _ = release.wait(timeout: .now() + 2)
            return Self.plate(key: first, color: 1)
        }
        for _ in 0..<40 where probe.renderCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(probe.renderCount, 1)
        coordinator.cancel()
        let atlas = try XCTUnwrap(CityBaseDemand(overview: first, fit: 0.5)).key
        coordinator.request(key: atlas, delay: .zero, background: true) { Self.plate(key: atlas, color: 3) }
        for index in 1...3 {
            let crop = key(scale: 2, tileShift: CGFloat(index), content: content)
            coordinator.request(key: crop, delay: .zero) {
                probe.record(tileX: crop.tile.minX, onMain: Thread.isMainThread)
                _ = releaseCrop.wait(timeout: .now() + 2)
                return Self.plate(key: crop, color: 2)
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(probe.renderCount, 1, "Cancellation must not let a second raster run alongside the first")
        XCTAssertNil(coordinator.overview)
        release.signal()
        for _ in 0..<40 where probe.renderCount < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(coordinator.overview?.key, atlas, "Repeated crop requests must not replace the atlas")
        XCTAssertNil(coordinator.frame, "Neither a cancelled crop nor the atlas should replace detail")
        releaseCrop.signal()
        for _ in 0..<40 where coordinator.frame == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(probe.renderCount, 2)
        XCTAssertEqual(coordinator.frame?.key.tile.minX, 3)
    }

    func testDebounceCoalescesBurstsAndRenderRunsOffMainThread() async {
        let coordinator = CityBaseRenderCoordinator()
        let probe = RenderProbe()

        for index in 0..<12 {
            let requested = key(scale: 1, tileShift: CGFloat(index))
            coordinator.request(key: requested, delay: .milliseconds(80)) {
                probe.record(tileX: requested.tile.minX, onMain: Thread.isMainThread)
                return Self.plate(key: requested, color: UInt8(index))
            }
        }
        try? await Task.sleep(for: .milliseconds(220))

        XCTAssertEqual(probe.renderCount, 1, "debounce must coalesce a burst into the final request")
        XCTAssertEqual(coordinator.frame?.key.tile.minX, 11)
        XCTAssertFalse(probe.sawMainThread, "plate render work must run off the main thread")
    }

    func testReferenceViewsRasterizeOneToOneWithinTextureAndMemoryBudget() {
        let scape = CityDioramaFixture.scape
        let paths = CityDioramaFixture.paths
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: paths)
        func camera(_ size: CGSize, scale: CGFloat?, focus: String? = nil, titan: Bool = false) -> CityCamera {
            var camera = CityCamera.fitting(
                worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: paths),
                in: size,
                margin: 24,
                labelInset: 30
            )
            camera.zoom(by: (scale ?? camera.scale) / camera.scale, anchor: CGPoint(x: size.width / 2, y: size.height / 2))
            var center: CGPoint?
            if let focus, let plot = scape.plots.first(where: { $0.node.name == focus }) {
                center = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2)
            }
            if titan {
                let pivot = CityVoxelTitan.center(in: paths.groundWorldBounds, civicPlots: scape.plots.filter(\.isCivic))
                let home = CityVoxelTitan.resting.worldBox(at: pivot).footprint.cityCenter
                let anchor = IsoProjection.project(home.x, home.y, CityVoxelGolemMeadow.floorZ)
                let bounds = IsoProjection.bounds(CityVoxelTitan.resting.silhouette, at: anchor)
                center = CGPoint(x: bounds.midX, y: bounds.midY)
            }
            if let center {
                camera.translation = CGSize(
                    width: size.width / 2 - center.x * camera.scale,
                    height: size.height / 2 - center.y * camera.scale
                )
            }
            return camera
        }
        let cases: [(name: String, size: CGSize, camera: CityCamera)] = [
            ("default", CGSize(width: 1600, height: 1000), camera(CGSize(width: 1600, height: 1000), scale: nil)),
            ("panel", CGSize(width: 460, height: 420), camera(CGSize(width: 460, height: 420), scale: nil)),
            ("street-n5", CGSize(width: 1200, height: 800), camera(CGSize(width: 1200, height: 800), scale: 3.5, focus: "n5")),
            ("drained-n10", CGSize(width: 1200, height: 800), camera(CGSize(width: 1200, height: 800), scale: 3, focus: "n10")),
            ("titan", CGSize(width: 1200, height: 800), camera(CGSize(width: 1200, height: 800), scale: 2.5, titan: true)),
        ]
        for (name, size, camera) in cases {
            let key = CityBaseRenderKey.make(
                geometrySignature: "fixture", viewport: size,
                displayScale: 2, paletteBucket: 0, camera: camera, band: ZoomBand(scale: camera.scale), storm: false,
                content: content
            )
            let raster = CityBaseLayerPolicy.rasterSize(tile: key.tile, scaleBucket: camera.scale, displayScale: 2)
            XCTAssertEqual(raster.pixelScale, camera.scale * 2, accuracy: 0.000_1, "\(name) must stay 1:1")
            XCTAssertLessThanOrEqual(max(raster.width, raster.height), CityBaseLayerPolicy.maxTextureSide, name)
            if name == "default" {
                XCTAssertLessThanOrEqual(raster.width * raster.height * 4, 40 << 20, "default-fit plate must stay under 40 MB")
            }
            let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size)
            XCTAssertFalse(
                CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: visible, scale: camera.scale),
                "\(name): a freshly keyed plate must cover its own view"
            )
        }
    }

    func testRetinaStreetZoomSacrificesPanSlackBeforeVisibleResolution() {
        let viewport = CGSize(width: 1920, height: 1080)
        let camera = CityCamera(scale: 4, translation: CGSize(width: -431, height: -135))
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let key = CityBaseRenderKey.make(geometrySignature: "large",
                                         viewport: viewport, displayScale: 2, paletteBucket: 48, camera: camera,
                                         band: .street, storm: false)
        XCTAssertTrue(key.tile.contains(visible))
        let raster = CityBaseLayerPolicy.rasterSize(tile: key.tile, scaleBucket: camera.scale, displayScale: key.displayScale)
        XCTAssertEqual(raster.pixelScale, 8, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(raster.width, CityBaseLayerPolicy.maxTextureSide)
        XCTAssertTrue(CityBaseLayerPolicy.covers(key, desired: key, visible: visible, scale: camera.scale))
    }

    func testOversizedTileDropsDensityInsteadOfExceedingTextureCap() {
        let tile = CGRect(x: 0, y: 0, width: 3000, height: 1500)
        let raster = CityBaseLayerPolicy.rasterSize(tile: tile, scaleBucket: 1, displayScale: 2)
        XCTAssertEqual(raster.width, 4096)
        XCTAssertLessThanOrEqual(raster.height, 4096)
        XCTAssertEqual(raster.pixelScale, 4096.0 / 3000.0, accuracy: 0.001)
    }

    func testTileSidesClampedToContentAlwaysCover() {
        let content = CGRect(x: 0, y: 0, width: 4000, height: 3000)
        let viewport = CGSize(width: 800, height: 600)
        let nearLeft = CityCamera(scale: 1, translation: CGSize(width: 100, height: -1000))
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: nearLeft, viewport: viewport)
        let key = CityBaseRenderKey(
            geometrySignature: "campus", paletteBucket: 0, displayScale: 2, scaleBucket: 1,
            tile: CityBaseLayerPolicy.tileRect(visible: visible, content: content),
            content: content, band: .city, storm: false
        )
        XCTAssertEqual(key.tile.minX, content.minX, "tile must clamp to the content edge instead of rasterizing sky")
        XCTAssertTrue(content.contains(key.tile))

        // Panning far past the clamped left edge reveals only empty sky there.
        let pastEdge = CityCamera(scale: 1, translation: CGSize(width: 450, height: -1000))
        let pastVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: pastEdge, viewport: viewport)
        XCTAssertFalse(CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: pastVisible, scale: 1))
        let unclamped = CityBaseRenderKey(
            geometrySignature: "campus", paletteBucket: 0, displayScale: 2, scaleBucket: 1,
            tile: key.tile, content: .infinite, band: .city, storm: false
        )
        XCTAssertTrue(CityBaseLayerPolicy.needsRequest(displayed: unclamped, desired: unclamped, visible: pastVisible, scale: 1))

        // A non-clamped side still re-requests once the view nears it.
        let pannedRight = CityCamera(scale: 1, translation: CGSize(width: -200, height: -1000))
        let rightVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: pannedRight, viewport: viewport)
        XCTAssertTrue(CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: rightVisible, scale: 1))

        // A view entirely off the content needs no plate pixels at all.
        let offWorld = CityCamera(scale: 1, translation: CGSize(width: 5000, height: -1000))
        let offVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: offWorld, viewport: viewport)
        XCTAssertFalse(CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: offVisible, scale: 1))
    }

    func testKeepMarginLeavesPanSlackBeforeRerequest() {
        let viewport = CGSize(width: 800, height: 600)
        let camera = CityCamera(scale: 1, translation: .zero)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let key = CityBaseRenderKey(
            geometrySignature: "campus", paletteBucket: 0, displayScale: 2, scaleBucket: 1,
            tile: CityBaseLayerPolicy.tileRect(visible: visible, content: .infinite), content: .infinite, band: .city, storm: false
        )
        let slack = (CityBaseLayerPolicy.panMarginFraction - CityBaseLayerPolicy.keepMarginFraction) * 800
        for direction in [CGSize(width: 1, height: 0), CGSize(width: -1, height: 0), CGSize(width: 0, height: 1), CGSize(width: 0, height: -1)] {
            let small = CityCamera(scale: 1, translation: CGSize(width: direction.width * slack * 0.9, height: direction.height * slack * 0.9))
            XCTAssertFalse(CityBaseLayerPolicy.needsRequest(
                displayed: key, desired: key,
                visible: CityBaseLayerPolicy.visibleProjectedRect(camera: small, viewport: viewport), scale: 1
            ), "pan of 90% of the slack toward \(direction) must reuse the plate")
            let large = CityCamera(scale: 1, translation: CGSize(width: direction.width * 800 * 0.3, height: direction.height * 800 * 0.3))
            XCTAssertTrue(CityBaseLayerPolicy.needsRequest(
                displayed: key, desired: key,
                visible: CityBaseLayerPolicy.visibleProjectedRect(camera: large, viewport: viewport), scale: 1
            ), "pan past the pan margin toward \(direction) must re-request")
        }
    }

    func testNearestSamplingOnlyWhenPlateMapsOneToOne() {
        XCTAssertTrue(CityBaseLayerPolicy.samplesOneToOne(pixelScale: 0.5253376803078758, cameraScale: 0.2626688401539379, displayScale: 2))
        XCTAssertFalse(CityBaseLayerPolicy.samplesOneToOne(pixelScale: 2, cameraScale: 1.3, displayScale: 2))
        XCTAssertFalse(CityBaseLayerPolicy.samplesOneToOne(pixelScale: 2, cameraScale: 0.75, displayScale: 2))
    }

    func testScrolledGroundMatchesColdRasterIncludingDiagonalSeamsAndPaintChanges() throws {
        let scape = CityDioramaFixture.scape, paths = CityDioramaFixture.paths
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: paths)
        let viewport = CGSize(width: 460, height: 403)
        var camera = CityCamera.centered(on: content.cityCenter, scale: 2.925, in: viewport)
        func request(_ palette: Int) -> CityGroundPlateRequest {
            let key = CityBaseRenderKey.make(geometrySignature: "scroll", viewport: viewport, displayScale: 2,
                paletteBucket: palette, camera: camera, band: .street, content: content).aligned(at: camera.scale)
            return CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: CityPalette.sample(for: palette),
                                          key: key, cameraScale: camera.scale)
        }
        func pixels(_ frame: CityBaseFrame) throws -> Data {
            try XCTUnwrap(frame.image.dataProvider?.data) as Data
        }
        let bucket = CityPalette.frame(date: Date(timeIntervalSince1970: 1_765_400_000), demo: false).key
        let first = try XCTUnwrap(CityGroundPlate.render(request(bucket)))
        let step = CGFloat(CityGroundPlate.tilePixels) / 2
        for (dx, dy, paint) in [(step, -step, bucket), (-2 * step, 2 * step, bucket), (0, 0, bucket + 1)] {
            camera.translation.width += dx
            camera.translation.height += dy
            let next = request(paint)
            let overlap = first.key.tile.intersection(next.key.tile)
            XCTAssertFalse(overlap.isEmpty)
            XCTAssertNotEqual(overlap, next.key.tile)
            let reused = try XCTUnwrap(CityGroundPlate.render(next, reusing: first))
            let cold = try XCTUnwrap(CityGroundPlate.render(next))
            XCTAssertEqual(try pixels(reused), try pixels(cold))
        }
    }

    func testPlatePaintsNothingOutsideContentBounds() throws {
        let scape = CityDioramaFixture.scape
        let paths = CityDioramaFixture.paths
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: paths)
        let outer = content.insetBy(dx: -content.width * 0.1, dy: -content.height * 0.1)
        let key = CityBaseRenderKey(
            geometrySignature: "fixture", paletteBucket: 0, displayScale: 1, scaleBucket: 0.1,
            tile: outer, content: .infinite, band: .province, storm: false
        )
        let sample = CityPalette.frame(date: Date(timeIntervalSince1970: 1_765_400_000), demo: false).sample
        let plate = try XCTUnwrap(CityGroundPlate.render(CityGroundPlateRequest(
            scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: 0.1
        )))
        let image = plate.image
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Content rect in plate pixels (row 0 = top), padded by one pixel.
        let minX = Int(floor((content.minX - outer.minX) * plate.pixelScale)) - 1
        let maxX = Int(ceil((content.maxX - outer.minX) * plate.pixelScale)) + 1
        let minY = Int(floor((content.minY - outer.minY) * plate.pixelScale)) - 1
        let maxY = Int(ceil((content.maxY - outer.minY) * plate.pixelScale)) + 1
        var painted = 0, outside = 0
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 0 {
                painted += 1
                if x < minX || x > maxX || y < minY || y > maxY { outside += 1 }
            }
        }
        XCTAssertGreaterThan(painted, 0)
        XCTAssertEqual(outside, 0, "content bounds must enclose every painted plate pixel")
    }

    func testStormGradesExposedBedrockAndCanyonStone() throws {
        let scape = CityScape.build(snapshot: CityScenario.fixture(.colby))
        let paths = CitySceneStaticPaths(scape: scape)
        let bounds = paths.groundWorldBounds
        let canyon = try XCTUnwrap(paths.canyon)
        let chasm = canyon.rim
        let sample = CityPalette.sample(t: 0.5)

        // The exterior wall moved off the flat plate. Sample the actual
        // lit voxel stamp at the same projected points and weather grades.
        func cutReds(at points: [CGPoint], storm: Bool) throws -> [UInt8] {
            try points.map { p in
                for i in paths.terrain.visibleChunks(intersecting: CGRect(origin: p, size: CGSize(width: 1, height: 1))) {
                    let chunk = paths.terrain.chunks[i], scale = CityTerrainField.scale
                    let stamp = CityVoxelCache.shared.sprite(key: chunk.key, angle: 0, sample: sample,
                        lights: [], grade: .fixture(storm: storm), flash: 0, modelScale: Float(scale)) {
                            chunk.stack.rasterize(modelScale: Float(scale)) }
                    let rect = IsoProjection.bounds(stamp.silhouette, at: chunk.origin.cityProjection, scale: scale)
                    guard stamp.paints(p, in: rect) else { continue }
                    let image = stamp.image, data = try XCTUnwrap(image.dataProvider?.data) as Data
                    let x = Int((p.x - rect.minX) * CGFloat(image.width) / rect.width)
                    let y = Int((p.y - rect.minY) * CGFloat(image.height) / rect.height)
                    return data[y * image.bytesPerRow + x * 4]
                }
                return try XCTUnwrap(nil as UInt8?, "Missing exterior voxel face at \(p)")
            }
        }

        func reds(at points: [CGPoint], storm: Bool) throws -> [UInt8] {
            let tile = points.reduce(CGRect.null) { $0.union(CGRect(x: $1.x - 1, y: $1.y - 1, width: 2, height: 2)) }
            let key = CityBaseRenderKey(
                geometrySignature: "fixture", paletteBucket: 48, displayScale: 1, scaleBucket: 2,
                tile: tile, content: .infinite, band: .city, storm: storm
            )
            let plate = try XCTUnwrap(CityGroundPlate.render(CityGroundPlateRequest(
                scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: 2
            )))
            let data = try XCTUnwrap(plate.image.dataProvider?.data) as Data
            return points.map { point in
                let x = Int((point.x - tile.minX) * plate.pixelScale)
                let y = Int((point.y - tile.minY) * plate.pixelScale)
                return data[y * plate.image.bytesPerRow + 4 * x]
            }
        }

        let cutTop = IsoProjection.project(bounds.midX + 0.75, bounds.maxY)
        let northCliff = IsoProjection.project(chasm.midX, chasm.minY + 1.5, -2.5)
        XCTAssertTrue(canyon.opening.contains(northCliff))
        let gate = try XCTUnwrap(scape.worksGate)
        let landingTop = gate.y - 2
        let landing = IsoProjection.project(chasm.minX + 2, landingTop + 0.5 * max(1.8, chasm.minY - landingTop), 0.04)
        let samples = [
            [CGFloat(3), 11, 23, 36, 47].map { CGPoint(x: cutTop.x, y: cutTop.y + $0) },
            [CGFloat(0), 6, 17, 24].map { CGPoint(x: northCliff.x, y: northCliff.y + $0) },
            [landing],
        ]
        for (index, points) in samples.enumerated() {
            let read = index == 0 ? cutReds : reds
            let dry = try read(points, false)
            let wet = try read(points, true)
            for (clear, overcast) in zip(dry, wet) {
                XCTAssertGreaterThan(Int(clear) - Int(overcast), 10, "Exposed stone should cool in daytime storms")
            }
        }
    }

    func testCancellationBeforeDelayDoesNotRender() async {
        let coordinator = CityBaseRenderCoordinator()
        let probe = RenderProbe()
        let requestedKey = key(scale: 1)
        coordinator.request(key: requestedKey, delay: .milliseconds(80)) {
            probe.record(tileX: 0, onMain: Thread.isMainThread)
            return Self.plate(key: requestedKey, color: 1)
        }
        coordinator.cancel()
        try? await Task.sleep(for: .milliseconds(140))
        XCTAssertEqual(probe.renderCount, 0)
        XCTAssertNil(coordinator.frame)
    }

    private func key(scale: CGFloat, tileShift: CGFloat = 0, content: CGRect = .infinite) -> CityBaseRenderKey {
        CityBaseRenderKey(
            geometrySignature: "campus",
            paletteBucket: 42,
            displayScale: 2,
            scaleBucket: scale,
            tile: CGRect(x: tileShift, y: 0, width: 400, height: 300),
            content: content, band: .city, storm: false
        )
    }

    private nonisolated final class RenderProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var main = false
        var renderCount: Int { lock.withLock { count } }
        var sawMainThread: Bool { lock.withLock { main } }

        func record(tileX: CGFloat, onMain: Bool) {
            lock.lock()
            count += 1
            main = main || onMain
            lock.unlock()
            _ = tileX
        }
    }

    nonisolated private static func plate(key: CityBaseRenderKey, color: UInt8) -> CityBaseFrame {
        CityBaseFrame(key: key, image: image(color: color), pixelScale: 2)
    }

    nonisolated private static func image(color: UInt8) -> CGImage {
        let data = Data([color, color, color, 255])
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }
}

/// Guards for the frame-cost work: culling must never change visible
/// pixels, and caches must keep their working set across pan frames.
@MainActor
final class CityPerformanceTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_788_998_400)

    func testCostCachePromotesHitsAndEvictsExpiredEntriesBeforePinnedEntries() {
        var cache = CityVoxelCache.CostCache<Int, Int>(byteLimit: 60, countLimit: 8, pinnedByteLimit: 140)
        cache.beginFrame()
        for key in 0..<3 { cache.insert(key, for: key, cost: 10) }
        cache.beginFrame()
        for key in 3..<5 { cache.insert(key, for: key, cost: 10) }
        XCTAssertEqual(cache.value(for: 0), 0)  // previous to current
        cache.beginFrame()
        XCTAssertEqual(cache.value(for: 2), 2)  // evictable to current
        cache.insert(5, for: 5, cost: 30)

        XCTAssertNil(cache.value(for: 1))
        cache.beginFrame()
        XCTAssertNil(cache.value(for: 3), "the oldest of the newly expired entries is removed first")
        XCTAssertEqual(cache.value(for: 4), 4)
        XCTAssertEqual(cache.value(for: 0), 0)
        XCTAssertEqual(cache.value(for: 2), 2)
        XCTAssertEqual(cache.value(for: 5), 5)
    }

    func testCostCacheHardCountEvictsLeastRecentPinnedEntry() {
        var cache = CityVoxelCache.CostCache<Int, Int>(byteLimit: 12, countLimit: 3, pinnedByteLimit: 100)
        for key in 0..<3 { cache.insert(key, for: key, cost: 4) }
        cache.beginFrame()
        XCTAssertEqual(cache.value(for: 0), 0)
        cache.insert(3, for: 3, cost: 4)
        XCTAssertNil(cache.value(for: 1))
        XCTAssertEqual(cache.value(for: 2), 2)
        XCTAssertEqual(cache.value(for: 0), 0)
        XCTAssertEqual(cache.value(for: 3), 3)
    }

    func testCostCacheReplacesWithoutChargingTheOldCostOrDroppingOtherKeys() {
        var cache = CityVoxelCache.CostCache<Int, String>(byteLimit: 20, countLimit: 2)
        cache.insert("first", for: 1, cost: 10)
        cache.insert("old", for: 2, cost: 10)
        cache.insert("new", for: 2, cost: 8)
        XCTAssertEqual(cache.value(for: 1), "first")
        XCTAssertEqual(cache.value(for: 2), "new")

        cache.insert("larger", for: 2, cost: 20)
        XCTAssertNil(cache.value(for: 1))
        XCTAssertEqual(cache.value(for: 2), "larger")
        cache.insert("too large", for: 2, cost: 21)
        XCTAssertNil(cache.value(for: 2))
        cache.insert("fits", for: 3, cost: 20)
        XCTAssertEqual(cache.value(for: 3), "fits")
    }

}

private extension CityBaseRenderKey {
    init(geometrySignature: String, paletteBucket: Int, displayScale: CGFloat, scaleBucket: CGFloat,
         tile: CGRect, content: CGRect, band: ZoomBand, storm: Bool) {
        self.init(geometrySignature: geometrySignature, paletteBucket: paletteBucket, displayScale: displayScale,
                  scaleBucket: scaleBucket, tile: tile, content: content, band: band,
                  grade: Grade.fixture(storm: storm).plate, terrain: CityDetail(scale: scaleBucket, display: displayScale).terrain)
    }
    static func make(geometrySignature: String, viewport: CGSize, displayScale: CGFloat, paletteBucket: Int,
                     camera: CityCamera, band: ZoomBand, storm: Bool, content: CGRect = .infinite,
                     roadConditionID: UUID? = nil) -> Self {
        make(geometrySignature: geometrySignature, viewport: viewport, displayScale: displayScale,
             paletteBucket: paletteBucket, camera: camera, band: band, grade: .fixture(storm: storm),
             content: content, roadConditionID: roadConditionID)
    }
}

final class CitySoundscapeTests: XCTestCase {
    private typealias Sound = CitySoundscape

    private func calm(_ zoom: Float, time: Double) -> Sound.Slot {
        var slot = Sound.Slot()
        slot.scene.simTime = time
        slot.scene.volume = 1
        slot.scene.halfW = 90
        slot.scene.zoom = zoom
        slot.scene.density = 12
        slot.scene.stepRate = 12
        slot.scene.wind = 0.36
        slot.scene.river = 0.45
        slot.scene.riverPan = -0.42
        slot.scene.cafes = 1.8
        slot.scene.trafficFar = 4
        for i in 0..<18 {
            let pan = Float(i % 9 - 4) * 0.2, dist = Float(9 + i * 3)
            let kind: Sound.EmitterKind = i < 4 ? .vehicle : i < 8 ? .hum : .walker
            slot.add(.init(kind: kind, pan: pan, dist: dist, speed: 1.4,
                           level: 0.7, seed: UInt32(i + 1), thermal: 0.6, power: 0.55))
        }
        return slot
    }

    func testS1OfflineAudioIsByteDeterministic() {
        let a = Sound.renderOffline(regime: .streetBusyDay, duration: 0.6, preroll: 0) { calm(0.83, time: $0) }
        let b = Sound.renderOffline(regime: .streetBusyDay, duration: 0.6, preroll: 0) { calm(0.83, time: $0) }
        XCTAssertEqual(a.wav, b.wav)
        XCTAssertEqual(a.metrics.sha256, b.metrics.sha256)
        XCTAssertEqual(a.wav.count, 44 + 28_800 * 4)
        XCTAssertGreaterThan(a.metrics.rmsDBFS, -40)
        XCTAssertLessThanOrEqual(a.metrics.peakDBFS, -1)
        XCTAssertNotEqual(a.wav, Sound.renderOffline(regime: .province, duration: 0.6, preroll: 0) { calm(0.05, time: $0) }.wav)
    }

    func testHospitalRecordsFullResponseAfterTurnoutAndStillRejectsMissingDispatch() {
        func record(turnout: Double) -> Sound.Rendered {
            Sound.renderOffline(regime: .outbreakHospital) { t in
                var slot = calm(0.78, time: t)
                if t >= turnout { slot.add(.init(kind: .ambulance, dist: 12, level: 1)) }
                return slot
            }
        }
        let late = record(turnout: 2)
        XCTAssertEqual(late.wav.count, 44 + 5 * Sound.sampleRate * 4)
        XCTAssertTrue((0.20...0.30).contains(late.metrics.wailModulationHz))
        XCTAssertGreaterThanOrEqual(late.metrics.wailModulationDepthHz, 35)
        let missing = record(turnout: .infinity)
        XCTAssertEqual(missing.metrics.scene.ambulanceResponding, 0)
    }

    func testS2RandomMaximalScenesStayBelowMinusOneDBFS() {
        let offline = Sound.Offline()
        let types: [Sound.EmitterKind] = [.ambulance, .fire, .vehicle, .rotor, .hum, .walker]
        let events = Sound.EventKind.allCases.dropFirst()
        var seed: UInt64 = 0xd1b5_4a32_d192_ed03
        func random() -> Float {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Float(seed >> 40) * (1 / 16_777_216)
        }
        var peak: Float = 0
        var invalid = false
        for i in 0..<200 {
            var slot = Sound.Slot()
            let time = Double(i) * 0.5, halfW = 20 + random() * 200
            slot.scene.simTime = time
            slot.scene.volume = 1
            slot.scene.zoom = i.isMultiple(of: 4) ? 1 : random()
            slot.scene.halfW = halfW
            slot.scene.rain = random(); slot.scene.snow = random(); slot.scene.wetness = random()
            slot.scene.wind = random(); slot.scene.storm = random(); slot.scene.tide = random()
            slot.scene.dread = random(); slot.scene.throttle = random(); slot.scene.fault = random()
            slot.scene.density = 4 + random() * 160
            slot.scene.stepRate = 400; slot.scene.barrels = 40; slot.scene.cafes = 35
            slot.scene.sync = 1; slot.scene.pulseRate = 68
            for e in 0..<24 {
                slot.add(.init(kind: types[e % types.count], pan: 2 * random() - 1,
                               dist: halfW * 0.2 * random(), speed: 12 * random(), radial: 8 * random() - 4,
                               level: 1, seed: UInt32(e), thermal: random(), power: random()))
            }
            for e in 0..<16 {
                slot.add(.init(id: UInt32(i * 16 + e + 1), kind: events[events.startIndex + (e + i) % events.count],
                               pan: 2 * random() - 1, dist: halfW * 0.2 * random(), level: 2,
                               parameter: 880, simTime: time))
            }
            offline.publish(slot)
            offline.render(frames: 24_000) { l, r, n in
                for j in 0..<n {
                    let x = l.advanced(by: j).pointee, y = r.advanced(by: j).pointee
                    invalid = invalid || !x.isFinite || !y.isFinite
                    peak = max(peak, abs(x), abs(y))
                }
            }
        }
        XCTAssertFalse(invalid)
        XCTAssertGreaterThan(peak, 0.1)
        XCTAssertLessThanOrEqual(peak + 1.5 / 32_768, powf(10, -1.0 / 20))
    }

    func testS3ZoomBusRMSDoesNotFallByMoreThanOnePointFiveDB() throws {
        var rms = [Double]()
        for i in 0...10 {
            let offline = Sound.Offline()
            offline.publish(calm(Float(i) / 10, time: 0))
            offline.render(frames: 144_000) { _, _, _ in }
            offline.resetMeters()
            offline.render(frames: 48_000) { _, _, _ in }
            let energy = offline.busRMS(frames: 48_000)
            rms.append(20 * log10(energy.x + energy.y + energy.z))
        }
        XCTAssertGreaterThan(try XCTUnwrap(rms.last) - XCTUnwrap(rms.first), 14)
        XCTAssertLessThanOrEqual(try XCTUnwrap(Sound.sweepDip(rms)), 1.5, "\(rms)")
    }

    func testS4AudioThreadSourceHasNoAllocationOrSynchronizationTokens() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/ColbyGPUCluster/CityWeatherFX.swift"), encoding: .utf8)
        let open = try XCTUnwrap(source.range(of: "// MARK: audio-thread"))
        let close = try XCTUnwrap(source.range(of: "// MARK: end audio-thread", range: open.upperBound..<source.endIndex))
        let audio = String(source[open.upperBound..<close.lowerBound])
        XCTAssertTrue(audio.contains("static func render("))
        XCTAssertTrue(audio.contains("mutating func mix("))
        let forbidden = try NSRegularExpression(pattern: #"\[|Array|String|Dictionary|DispatchQueue|Lock|Task|print|NSLog|os_log|Date|\.append|class |\.allocate|withUnsafe|Unmanaged"#)
        XCTAssertNil(forbidden.firstMatch(in: audio, range: NSRange(audio.startIndex..., in: audio)))
    }

    func testS5TripleBufferNeverExposesTornOrRegressingSlots() {
        final class Observations: @unchecked Sendable {
            let acknowledged = Atomic<UInt32>(0)
            var read = 0, torn = 0, regressed = 0
        }
        let bridge = Sound.Bridge(), observations = Observations(), ticks: UInt32 = 1_000_000
        DispatchQueue.concurrentPerform(iterations: 2) { lane in
            if lane == 0 {
                var slot = Sound.Slot()
                for i in 1...ticks {
                    slot.scene.simTime = Double(i)
                    slot.scene.seed = UInt64(i) &* 0xe703_7ed1_a0b4_28db
                    slot.events.0.id = i
                    slot.events.15.id = ~i
                    slot.emitters.23.seed = i ^ 0x1020_3040
                    bridge.publish(slot)
                    // Run free within a burst (including overwritten middle slots), but make
                    // overlap and real observations mandatory even on a heavily loaded machine.
                    if i.isMultiple(of: 64) {
                        while observations.acknowledged.load(ordering: .acquiring) < i { }
                    }
                }
            } else {
                var reader = Sound.Bridge.Reader(), last: UInt32 = 0
                while last < ticks {
                    _ = bridge.consume(&reader) { ptr in
                        let i = ptr.pointee.events.0.id
                        observations.read += 1
                        if !Sound.Bridge.verifies(ptr) || ptr.pointee.events.15.id != ~i ||
                            ptr.pointee.emitters.23.seed != i ^ 0x1020_3040 ||
                            ptr.pointee.scene.simTime != Double(i) {
                            observations.torn += 1
                        }
                        if i <= last { observations.regressed += 1 }
                        last = i
                        observations.acknowledged.store(i, ordering: .releasing)
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(observations.read, 15_625)
        XCTAssertEqual(observations.torn, 0)
        XCTAssertEqual(observations.regressed, 0)
    }
}
