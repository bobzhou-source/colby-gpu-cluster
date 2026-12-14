import CoreGraphics
import Foundation
import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityVoxelInteractionTests: XCTestCase {
    private let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let noon = CityPalette.sample(t: 0.5)
    private let viewport = CGSize(width: 240, height: 180)

    func testVoxelEmotesDrawVisiblePixels() throws {
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let scene = CityRenderer(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape), reduceMotion: true)
        let keys = ["emote.heart", "emote.spark", "emote.clock", "emote.coffee", "emote.reservation", "emote.dependency"]
        let size = CGSize(width: keys.count * 32, height: 32)
        let image = try render(size: size) { context, _ in
            for (index, key) in keys.enumerated() {
                scene.drawEmoteBubble(key: key, context: &context, at: CGPoint(x: index * 32 + 16, y: 28),
                                      aboveWorldHeight: 0, date: self.date, sample: self.noon, scaleMultiplier: 5)
            }
        }
        let bytes = try rgbaBytes(of: image)
        for (index, key) in keys.enumerated() {
            let start = index * 32
            let covered = (0..<image.height).reduce(into: 0) { count, y in
                for x in start..<(start + 32) where bytes[(y * image.width + x) * 4 + 3] > 128 { count += 1 }
            }
            XCTAssertGreaterThan(covered, 40, "\(key) needs a visible bubble")
        }
    }

    func testOwnJobChangesTheVisibleRoofMarker() throws {
        let snapshot = sampleSnapshot(saturated: false)
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let plot = try XCTUnwrap(scape.plots.first { $0.node.jobs.contains { $0.user == "alice" } })
        let scene = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true,
                                 densityStages: [plot.id: CityDensity.stageCount])
        let tower = try XCTUnwrap(scene.eraHost(for: plot) ?? scene.visiblePavilions(for: plot).first)
        let roof = CityVoxelBuildings.roofAnchor(plot: plot, building: tower)
        let camera = centeredCamera(at: IsoProjection.project(roof.x, roof.y, roof.z), size: viewport, scale: 2)
        let sample = CityPalette.sample(t: 0)
        let marker = CityHitTarget.telemetryProp(.ownPennant, plotID: plot.id)

        func portrait(of user: String, own: Bool) throws -> CGImage {
            let simulation = CityWorldSimulation()
            simulation.reconcile(scape: scape, date: date, reduceMotion: true,
                                 identity: ClusterIdentity(clusterUsername: user))
            let state = simulation.frame(scape: scape, staticPaths: paths, date: date, band: .city,
                                         reduceMotion: true, sample: sample)
            XCTAssertEqual(try XCTUnwrap(state.mood.nodesByPlotID[plot.id]).hasOwnJob, own)
            let hits = CitySceneHitSink()
            let image = try renderOverlay(scene: scene, frame: state, size: viewport, camera: camera,
                                          band: .city, date: date, sample: sample, hits: hits)
            XCTAssertEqual(hits.entities.contains { $0.hitTarget == marker }, own)
            return image
        }

        let stranger = try portrait(of: "someone_else", own: false)
        let owner = try portrait(of: "alice", own: true)
        XCTAssertGreaterThan(try changedPixels(stranger, owner), 0)
    }

    func testFerryTempoChangesItsPosition() {
        let travel = Date(timeIntervalSinceReferenceDate: 9.3)
        let slow = CityVehicleSystem.ferry(date: travel, reduceMotion: false, speedMultiplier: 1)
        let fast = CityVehicleSystem.ferry(date: travel, reduceMotion: false, speedMultiplier: 2.2)
        XCTAssertNotEqual(slow.y, fast.y)
    }

    func testWeatherTierAndWindChangeBackdropPixels() throws {
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let scene = CityRenderer(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape), reduceMotion: false)
        let wind = 1.0
        func sky(_ tier: WeatherTier, elapsed: TimeInterval) throws -> CGImage {
            try render(size: viewport) { context, size in
                scene.drawBackdrop(context: &context, size: size, sample: self.noon,
                                   date: self.date.addingTimeInterval(elapsed), tier: tier, wind: wind,
                                   cloudTravel: elapsed * CityWeatherFX.cloudDriftSpeed(wind: wind))
            }
        }
        let calm = try sky(.calm, elapsed: 0)
        let storm = try sky(.storm, elapsed: 0)
        let windblown = try sky(.storm, elapsed: 3)
        XCTAssertGreaterThan(try changedPixels(calm, storm), 200)
        XCTAssertGreaterThan(try changedPixels(storm, windblown), 200)
    }

    func testBaseRenderKeyIgnoresSnapshotDateAndLiveTelemetry() {
        let later = date.addingTimeInterval(5_123)
        let original = sampleSnapshot()
        let updatedDate = sampleSnapshot(generatedAt: later)
        var telemetry = updatedDate
        telemetry.telemetry = GPUTelemetrySnapshot(
            sampledAt: later,
            nodes: ["h200-0": GPUNodeTelemetry(name: "h200-0", devices: [
                GPUDeviceTelemetry(index: 0, name: "h200-0", utilizationPercent: 99,
                                   memoryUsedMiB: 130_000, memoryTotalMiB: 144_384,
                                   powerDrawWatts: 650, temperatureCelsius: 81),
            ])]
        )
        let camera = CityCamera(scale: 1.2, translation: .zero)
        func key(_ snapshot: ClusterSnapshot, paletteBucket: Int = 48) -> CityBaseRenderKey {
            CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot),
                                   viewport: CGSize(width: 800, height: 600), displayScale: 2,
                                   paletteBucket: paletteBucket, camera: camera, band: .city, storm: false)
        }
        let originalKey = key(original)
        XCTAssertEqual(originalKey, key(updatedDate), "Changing generatedAt must not invalidate the ground plate")
        XCTAssertEqual(originalKey, key(telemetry), "Changing live telemetry must not invalidate the ground plate")
        XCTAssertNotEqual(originalKey, key(original, paletteBucket: 49))
    }

    func testForestTreesStayVisibleAcrossProvinceCityAndStreetZoom() throws {
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let paths = CitySceneStaticPaths(scape: scape)
        let plotRects = scape.plots.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).insetBy(dx: -4, dy: -4) }
        let woods = paths.forest.filter { tree in
            paths.forestSurfaceZ(tree) == 0 && !plotRects.contains { $0.contains(CGPoint(x: tree.x, y: tree.y)) }
        }
        let probes: [(CityVoxelTree, Tree)] = try [CityVoxelTree.pine, .cherry].map { model in
            (model, try XCTUnwrap(woods.first { CityVoxelTree.model(for: $0) == model }))
        }
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        let scene = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        let size = CGSize(width: 160, height: 160)
        for (band, scale) in [(ZoomBand.province, CGFloat(1)), (.city, 2), (.street, 3.6)] {
            XCTAssertEqual(ZoomBand(scale: scale), band)
            let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: band,
                                    reduceMotion: true, sample: noon)
            for (model, tree) in probes {
                let trunk = IsoProjection.project(tree.x, tree.y, 0.6)
                let camera = centeredCamera(at: trunk, size: size, scale: scale)
                let hits = CitySceneHitSink()
                let image = try renderOverlay(scene: scene, frame: frame, size: size, camera: camera,
                                              band: band, date: date, sample: noon, hits: hits)
                let treeRecorded = hits.entities.contains { entity in
                    guard case let .tree(x, y, _, _)? = entity.hitTarget else { return false }
                    return x == tree.x && y == tree.y
                }
                XCTAssertTrue(treeRecorded, "\(model) must enter the depth pass at \(band) zoom")
                let bytes = try rgbaBytes(of: image)
                var opaque = 0
                for y in 76..<84 {
                    for x in 76..<84 where bytes[(y * image.width + x) * 4 + 3] > 128 { opaque += 1 }
                }
                XCTAssertGreaterThan(opaque, 8, "\(model) trunk at (\(tree.x), \(tree.y)) must paint at \(band) zoom")
            }
        }
    }

    func testSkyIslandPaintsInDepthPassAndWorksCanyonInGroundPlate() throws {
        let snapshot = sampleSnapshot()
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let plot = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        let canyon = try XCTUnwrap(paths.canyon)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        let state = world.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: true, sample: noon)
        let pose = try XCTUnwrap(state.sitePoses[plot.id])
        let footprint = pose.site.footprint
        let focus = IsoProjection.project(footprint.midX, footprint.midY, pose.undersideZ + 1)
        let size = CGSize(width: 320, height: 240)
        let camera = centeredCamera(at: focus, size: size, scale: 2)
        let scene = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        let hits = CitySceneHitSink()
        let live = try renderOverlay(scene: scene, frame: state, size: size, camera: camera,
                                      band: .city, date: date, sample: noon, hits: hits)
        let islandTarget = CityHitTarget.civicIsland(plot.id)
        let point = try XCTUnwrap(paintedPoint(for: islandTarget, in: hits, size: size))
        XCTAssertGreaterThan(try pixel(in: live, at: point).a, 128, "The picked island must paint in the live layer")

        let tile = canyon.opening.boundingRect
        let key = CityBaseRenderKey(geometrySignature: CityScape.geometrySignature(of: snapshot), paletteBucket: 96,
                                    displayScale: 1, scaleBucket: 1, tile: tile, content: tile, band: .city, storm: false)
        let ground = try XCTUnwrap(CityGroundPlate.render(CityGroundPlateRequest(
            scape: scape, staticPaths: paths, sample: noon, key: key, cameraScale: 1
        )))
        let bedrock = IsoProjection.project(canyon.rim.midX, canyon.rim.minY + 1.5, -2.5)
        XCTAssertTrue(canyon.opening.contains(bedrock))
        let bytes = try rgbaBytes(of: ground.image)
        let cliff = pixel(in: bytes, width: ground.image.width,
                          at: CGPoint(x: bedrock.x - tile.minX, y: bedrock.y - tile.minY))
        XCTAssertGreaterThan(cliff.a, 240, "The retained plate must fill the exposed canyon wall")
        var wet = 0
        scan: for y in 0..<ground.image.height {
            for x in 0..<ground.image.width {
                let p = pixel(in: bytes, width: ground.image.width, at: CGPoint(x: x, y: y))
                if p.a > 240 && Int(p.g) - Int(p.r) > 35 && Int(p.b) - Int(p.r) > 45,
                   canyon.opening.contains(CGPoint(x: tile.minX + CGFloat(x), y: tile.minY + CGFloat(y))) {
                    wet += 1
                    if wet > 100 { break scan }
                }
            }
        }
        XCTAssertGreaterThan(wet, 100, "The opaque retained canyon floor must show its channels")
    }

    func testTitanBodyIsDrawnOverTheRetainedMeadow() throws {
        let snapshot = sampleSnapshot()
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .city,
                                reduceMotion: true, sample: noon)
        let pivot = frame.fantasy.golem.center
        let focus = IsoProjection.project(pivot.x, pivot.y, CityVoxelGolemTerrace.deckZ + 3)
        let camera = centeredCamera(at: focus, size: viewport, scale: 2)
        let scene = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        let hits = CitySceneHitSink()
        let live = try renderOverlay(scene: scene, frame: frame, size: viewport, camera: camera,
                                      band: .city, date: date, sample: noon, hits: hits)
        let at = try XCTUnwrap(paintedPoint(for: .titan, in: hits, size: viewport))
        XCTAssertGreaterThan(try pixel(in: live, at: at).a, 128)

        let tile = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let key = CityBaseRenderKey(geometrySignature: CityScape.geometrySignature(of: snapshot), paletteBucket: 96,
                                    displayScale: 1, scaleBucket: 2, tile: tile, content: tile, band: .city, storm: false)
        let ground = try XCTUnwrap(CityGroundPlate.render(CityGroundPlateRequest(
            scape: scape, staticPaths: paths, sample: noon, key: key, cameraScale: camera.scale
        )))
        let bytes = try rgbaBytes(of: ground.image)
        let worldPoint = camera.invert(at)
        let groundPoint = CGPoint(x: (worldPoint.x - tile.minX) * ground.pixelScale,
                                  y: (worldPoint.y - tile.minY) * ground.pixelScale)
        let meadow = pixel(in: bytes, width: ground.image.width, at: groundPoint)
        XCTAssertEqual(meadow.a, 255)
        XCTAssertGreaterThan(meadow.g, meadow.b, "The live golem must not leave a stone silhouette baked over the meadow")
    }

    func testUnrevealedDensityBuildingsDoNotClaimTheirRoofs() throws {
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let paths = CitySceneStaticPaths(scape: scape)
        let plot = try XCTUnwrap(scape.plots.first { $0.buildings.contains { $0.revealStage > 0 } })
        let futureRoofs = plot.buildings.filter { $0.revealStage > 0 }.map { building in
            CityVoxelBuildings.roofAnchor(plot: plot, building: building)
        }
        let size = CGSize(width: 340, height: 270)
        let camera = CityCamera.fitting(worldScreenBounds: plot.screenBounds(), in: size, margin: 12)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: true, sample: noon)
        func hits(at stage: Int) throws -> CitySceneHitSink {
            let sink = CitySceneHitSink()
            let scene = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true, densityStages: [plot.id: stage])
            _ = try renderOverlay(scene: scene, frame: frame, size: size, camera: camera,
                                  band: .city, date: date, sample: noon, hits: sink)
            return sink
        }
        let emptyStage = try hits(at: 0)
        let fullStage = try hits(at: CityDensity.stageCount)
        let target = CityHitTarget.plot(plot.id)
        XCTAssertTrue(futureRoofs.contains { roof in
            let crest = camera.apply(IsoProjection.project(roof.x, roof.y, roof.z))
            for dx in -2...2 {
                for dy in 0...4 {
                    let point = CGPoint(x: crest.x + CGFloat(dx), y: crest.y + CGFloat(dy))
                    if emptyStage.target(at: point) != target && fullStage.target(at: point) == target { return true }
                }
            }
            return false
        }, "Only a roof painted by the current density stage may win the hit")
    }

    func testCitizenWorkAndWalkPosesAnimateAndRespectReduceMotion() {
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: false)
        let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false,
                                moodOverride: world.mood.withWeatherTier(.calm), sample: noon)
        let start = CityVoxelFrame(sample: noon, frame: frame, time: 0, flash: 0, cameraScale: 4, interacting: false)
        let later = CityVoxelFrame(sample: noon, frame: frame, time: 0.41, flash: 0, cameraScale: 4, interacting: false)
        func pose(_ state: AgentState, field: CityVoxelFrame, still: Bool) -> [UInt32] {
            CityVoxelActors(role: .researcher, state: state, angle: 0, seed: 0, phase: 0,
                            field: field, reduceMotion: still).build().rasterize(angle: 0)
                .pixels.map { $0.alpha == 0 ? UInt32.max : $0.color }
        }
        for state in [AgentState.work, .walk] {
            XCTAssertNotEqual(pose(state, field: start, still: false), pose(state, field: later, still: false), "\(state)")
            XCTAssertEqual(pose(state, field: start, still: true), pose(state, field: later, still: true), "\(state)")
        }
    }

    func testInteractiveReactionsAnimateWithoutChangingTheBaseKey() throws {
        let snapshot = CityRenderHarness.colbySnapshot(date: date)
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let plot = try XCTUnwrap(scape.plots.first { paths.placement.activities[$0.id]?.kind == .picnic })
        let picnic = try XCTUnwrap(paths.placement.activities[plot.id])
        let camera = centeredCamera(at: IsoProjection.project(picnic.x, picnic.y, picnic.z + 0.2), size: viewport, scale: 4.5)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: false, observation: WorldObservation(snapshot: snapshot))
        let scene = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false,
                                 densityStages: world.effectiveStages(at: date))
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: paths)
        func key(for frame: CityFrameState) -> CityBaseRenderKey {
            CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: viewport,
                                   displayScale: 2, paletteBucket: 96, camera: camera, band: .street,
                                   storm: frame.mood.tier == .storm, content: content)
        }
        func frame(at time: Date) -> CityFrameState {
            world.frame(scape: scape, staticPaths: paths, date: time, band: .street, reduceMotion: false,
                        moodOverride: world.mood.withWeatherTier(.calm), sample: noon, fantasyShowcase: .golemWard)
        }
        func image(of state: CityFrameState, at time: Date) throws -> CGImage {
            try renderOverlay(scene: scene, frame: state, size: viewport, camera: camera, band: .street,
                              date: time, sample: noon)
        }
        let before = frame(at: date)
        let corgi = try XCTUnwrap(before.agents.first {
            $0.archetype == .corgi && $0.activity == .picnic && $0.plotID == plot.id && $0.opacity > 0
        })
        let calm = try image(of: before, at: date)
        world.triggerKaijuRoar(at: date)
        world.triggerTitanWink(at: date)
        let agents = world.agentSystem(scape: scape, staticPaths: paths)
        world.triggerCorgiJoy(plotID: plot.id, at: date)
        XCTAssertEqual(world.kaijuRoarUntil, date.addingTimeInterval(2.6))
        XCTAssertEqual(world.titanWinkUntil, date.addingTimeInterval(3.5))
        XCTAssertTrue(agents.corgiLeapingPlotIDs(at: date.addingTimeInterval(1)).contains(plot.id))
        XCTAssertFalse(agents.corgiLeapingPlotIDs(at: date.addingTimeInterval(2.9)).contains(plot.id))

        let after = frame(at: date)
        let laterTime = date.addingTimeInterval(0.35)
        let later = frame(at: laterTime)
        XCTAssertTrue(after.corgiLeapingPlotIDs.contains(plot.id))
        XCTAssertEqual(after.agents.first { $0.id == corgi.id }?.state, .cheer)
        XCTAssertEqual(key(for: before), key(for: after))
        XCTAssertEqual(key(for: before), key(for: later))
        let joyful = try image(of: after, at: date)
        XCTAssertGreaterThan(try changedPixels(calm, joyful), 10)
        XCTAssertGreaterThan(try changedPixels(joyful, image(of: later, at: laterTime)), 10)
    }

    func testPendingQueueAddsVisibleCars() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: date))
        let paths = CitySceneStaticPaths(scape: scape)
        let scene = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        let pending = (0..<47).map { index in
            PendingJob(id: "q\(index)", user: index.isMultiple(of: 2) ? "alice" : "bob", name: "job-\(index)",
                       reason: "Resources", limitSeconds: 3_600)
        }
        func frame(pending: [PendingJob]) -> CityFrameState {
            let world = CityWorldSimulation()
            world.reconcile(scape: scape, date: date, reduceMotion: true, pending: pending, cpuPending: pending)
            return world.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: true,
                               moodOverride: world.mood.withWeatherTier(.calm), sample: noon)
        }
        let sparse = frame(pending: Array(pending.prefix(1)))
        let crowded = frame(pending: pending)
        let added = try XCTUnwrap(crowded.vehicles.queue.dropFirst().first)
        XCTAssertEqual(sparse.vehicles.queue.count, 1)
        XCTAssertGreaterThan(crowded.vehicles.queue.count, sparse.vehicles.queue.count)
        let camera = centeredCamera(at: IsoProjection.project(added.x, added.y, added.surfaceZ), size: viewport, scale: 3.6)
        let sparseImage = try renderOverlay(scene: scene, frame: sparse, size: viewport, camera: camera,
                                            band: .street, date: date, sample: noon)
        let hits = CitySceneHitSink()
        let crowdedImage = try renderOverlay(scene: scene, frame: crowded, size: viewport, camera: camera,
                                             band: .street, date: date, sample: noon, hits: hits)
        XCTAssertTrue(hits.entities.contains { $0.hitTarget == .queuedCar(added.id) })
        XCTAssertGreaterThan(try changedPixels(sparseImage, crowdedImage), 200)
    }

    func testHoveringAPaintedCitizenChangesTheFrame() throws {
        let waiting = PendingJob(id: "hover-job", user: "operator", name: "wait", reason: "Resources", limitSeconds: 3_600)
        var snapshot = sampleSnapshot(saturated: false)
        snapshot.pending = [waiting]
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true,
                        identity: ClusterIdentity(clusterUsername: waiting.user, localUsername: ""),
                        observation: WorldObservation(snapshot: snapshot))
        let state = world.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: true,
                                moodOverride: world.mood.withWeatherTier(.calm), sample: noon, fantasyShowcase: .golemWard)
        let neighbor = try XCTUnwrap(state.agents.first {
            $0.archetype == .own && $0.pendingJobID == waiting.id && !$0.shelteredIndoors && $0.opacity > 0
        })
        let camera = centeredCamera(at: IsoProjection.project(neighbor.x, neighbor.y, neighbor.z + 0.7), size: viewport, scale: 4)
        let scene = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        let hits = CitySceneHitSink()
        let plain = try renderOverlay(scene: scene, frame: state, size: viewport, camera: camera,
                                      band: .street, date: date, sample: noon, hits: hits)
        let target = CityHitTarget.agent(neighbor.id)
        let cursor = try XCTUnwrap(paintedPoint(for: target, in: hits, size: viewport))
        XCTAssertEqual(hits.target(at: cursor), target)
        let hovered = try renderOverlay(scene: scene, frame: state, size: viewport, camera: camera,
                                        band: .street, date: date, sample: noon, hover: cursor, hits: hits)
        XCTAssertGreaterThan(try changedPixels(plain, hovered), 500, "The picked citizen's tooltip must be painted")
    }

    private func sampleSnapshot(generatedAt: Date? = nil, saturated: Bool = true) -> ClusterSnapshot {
        let job = ClusterJob(id: "j1", user: "alice", name: "train", state: "RUNNING", elapsedSeconds: 90,
                             limitSeconds: 600, remainingSeconds: 510, nodeList: "h200-0", reason: "")
        let gpu = ClusterNode(name: "h200-0",
                              gres: [GPUResource(gpuType: "H200", profile: "h200", vramGB: 141, count: 8, used: saturated ? 8 : 1)],
                              state: saturated ? "ALLOCATED" : "MIXED", status: saturated ? .busy : .partial,
                              stateLabel: saturated ? "Allocated" : "Partial", jobs: [job])
        let cpu = ClusterNode(name: "cpu-0", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                              cpu: SchedulerAllocation(total: 64, allocated: 32),
                              memoryMB: SchedulerAllocation(total: 256_000, allocated: 128_000), kind: .cpu)
        return ClusterSnapshot(generatedAt: generatedAt ?? date, nodes: [gpu], pending: [], cpuNodes: [cpu])
    }

    private func centeredCamera(at focus: CGPoint, size: CGSize, scale: CGFloat) -> CityCamera {
        CityCamera(scale: scale, translation: CGSize(width: size.width / 2 - focus.x * scale,
                                                      height: size.height / 2 - focus.y * scale))
    }

    private func renderOverlay(scene: CityRenderer, frame: CityFrameState, size: CGSize, camera: CityCamera,
                               band: ZoomBand, date: Date, sample: CityPalette.Sample,
                               hover: CGPoint? = nil, hits: CitySceneHitSink? = nil) throws -> CGImage {
        try render(size: size) { context, size in
            scene.drawLiveOverlay(context: &context, size: size, date: date, sample: sample,
                                  palette: AppTheme.graphite.palette, camera: camera, band: band, frame: frame,
                                  refreshState: .fresh, hoverPoint: hover, selectedPlotID: nil, bubble: nil, hitSink: hits)
        }
    }

    private func render(size: CGSize, draw: @MainActor @escaping (inout GraphicsContext, CGSize) -> Void) throws -> CGImage {
        let canvas = Canvas { context, size in
            var context = context
            draw(&context, size)
        }.frame(width: size.width, height: size.height)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 1
        return try XCTUnwrap(renderer.cgImage)
    }

    private func paintedPoint(for target: CityHitTarget, in hits: CitySceneHitSink, size: CGSize) -> CGPoint? {
        let viewport = CGRect(origin: .zero, size: size)
        for entity in hits.entities.reversed() where entity.hitTarget == target {
            let bounds = entity.visualBounds.intersection(viewport)
            guard !bounds.isEmpty else { continue }
            for y in [0.5, 0.3, 0.7, 0.15, 0.85] {
                for x in [0.5, 0.3, 0.7, 0.15, 0.85] {
                    let point = CGPoint(x: bounds.minX + bounds.width * x, y: bounds.minY + bounds.height * y)
                    if hits.target(at: point) == target { return point }
                }
            }
        }
        return nil
    }

    private func changedPixels(_ lhs: CGImage, _ rhs: CGImage) throws -> Int {
        XCTAssertEqual(lhs.width, rhs.width)
        XCTAssertEqual(lhs.height, rhs.height)
        let a = try rgbaBytes(of: lhs)
        let b = try rgbaBytes(of: rhs)
        return stride(from: 0, to: min(a.count, b.count), by: 4).reduce(into: 0) { count, i in
            if (0..<4).contains(where: { abs(Int(a[i + $0]) - Int(b[i + $0])) > 4 }) { count += 1 }
        }
    }

    private func pixel(in bytes: [UInt8], width: Int, at point: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let i = (Int(point.y) * width + Int(point.x)) * 4
        return (bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3])
    }

    private func pixel(in image: CGImage, at point: CGPoint) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        pixel(in: try rgbaBytes(of: image), width: image.width, at: point)
    }

    private func rgbaBytes(of image: CGImage) throws -> [UInt8] {
        let width = image.width, height = image.height
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo))
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pointer = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: pointer, count: width * height * 4))
    }
}
