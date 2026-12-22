import SwiftUI
import XCTest
@testable import ColbyGPUCluster

/// Keep the expensive immutable survey shared. Every test gets its own mutable simulation or field.
@MainActor
enum SmallCity {
    static let now = Date(timeIntervalSince1970: 1_700_000_000)
    static let mesa = CPUHardware(vendor: "GenuineIntel", model: "Intel Xeon E5-2680 v4", classLabel: "Xeon",
                                             microarchitecture: "Broadwell", physicalCores: 28, isa: [])
    static let observation: WorldObservation = {
        let history = AllocationHistory(resource: .gpu, asOf: now, coveredFrom: now - 604_800,
            lastAllocStartAt: now - 1_080, lastAllocEndAt: now - 3_600,
            day: .init(status: .complete, coveredSeconds: 86_400, jobs: 11, users: 3, allocatedUnitSeconds: 129_240, idleSeconds: 6_480),
            week: .init(status: .complete, coveredSeconds: 604_800, jobs: 105, users: 3, allocatedUnitSeconds: 756_000, idleSeconds: 16_560))
        let running = ClusterJob(id: "94883", user: "alice", name: "train-cats", state: "RUNNING", elapsedSeconds: 1_080,
                                 limitSeconds: 3_600, remainingSeconds: 2_520, nodeList: "n1", reason: "")
        let gpu = ClusterNode(name: "n1", gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 2, used: 2)],
                              state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [running], allocationHistory: history)
        let cpu = ClusterNode(name: "c1", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                              cpu: .init(total: 64, allocated: 32), kind: .cpu)
        var foundry = ClusterNode(name: "c2", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                                  cpu: .init(total: 64, allocated: 32), memoryMB: .init(total: 131_072, allocated: 0), kind: .cpu)
        foundry.cpuHardware = mesa
        let gpuPending = PendingJob(id: "q1", user: "carol", name: "embed", reason: "Resources", limitSeconds: 3_600)
        let cpuPending = PendingJob(id: "q2", user: "dave", name: "preprocess", reason: "Priority", limitSeconds: 3_600)
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [gpu], pending: [gpuPending], cpuNodes: [cpu, foundry], cpuPending: [cpuPending])
        let devices = [
            GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 17, memoryUsedMiB: 10_240, memoryTotalMiB: 144_384,
                               powerDrawWatts: 57, temperatureCelsius: 52, powerLimitWatts: 700),
            GPUDeviceTelemetry(index: 1, name: "H200", utilizationPercent: 91, memoryUsedMiB: 11_264, memoryTotalMiB: 144_384,
                               powerDrawWatts: 300, temperatureCelsius: 78),
        ]
        let telemetry = GPUTelemetrySnapshot(sampledAt: now, nodes: ["n1": .init(name: "n1", devices: devices)])
        return WorldObservation(snapshot: snapshot, telemetry: telemetry)
    }()
    static let scape = CityScape.build(snapshot: observation.snapshot)
    static let paths = CitySceneStaticPaths(scape: scape)
    static let frame: CityFrameState = {
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: now, reduceMotion: true,
                           identity: ClusterIdentity(clusterUsername: "alice", localUsername: "local-test"),
                           observation: observation)
        return director.frame(scape: scape, staticPaths: paths, date: now, band: .city, reduceMotion: true)
    }()
}

@MainActor
final class CityMobilityGraphTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func snapshot(count: Int) -> ClusterSnapshot {
        let jobs = (0..<count).map { i in
            ClusterJob(id: "ride-\(i)", user: "alice", name: "training", state: "RUNNING", elapsedSeconds: 10,
                       limitSeconds: 3600, remainingSeconds: 3590, nodeList: "n15", reason: "")
        }
        let gpu = GPUResource(gpuType: "H200", profile: "h200", vramGB: 141, count: count, used: count)
        let node = ClusterNode(name: "n15", gres: [gpu], state: "allocated", status: .busy, stateLabel: "Busy", jobs: jobs)
        return ClusterSnapshot(generatedAt: start, nodes: [node], pending: [])
    }

    func testBlockedSeparationSlidesAlongGateWithoutCrossingIt() {
        let field = WorldField(w: 16, h: 16)
        var motion = Locomotion()
        motion.gatePiers = [CGRect(x: 9, y: 8, width: 1, height: 4)]
        var body = Locomotion.Body(id: 1, kind: .civilian, plot: 0, p: .init(10.01, 10, 0), hp: 1)
        let other = Locomotion.Body(id: 2, kind: .civilian, plot: 0, p: .init(10.15, 10, 0), hp: 1)
        motion.citizens = [body, other]
        motion.indexBodies([])
        XCTAssertTrue(motion.occupancy.overlapsDisc(body))
        motion.displace(&body, field, dt: Float(WorldClock.dt))
        XCTAssertGreaterThan(body.p.x, 10)
        XCTAssertGreaterThan(abs(body.p.y - 10), 0.01)
        XCTAssertTrue(motion.walkable(from: body.prev, to: body.p, field: field))
    }

    func testRightHandGradeAndSharedLaneLookupAcrossDifferentRouteOrigins() throws {
        let world = CityScape.build(snapshot: snapshot(count: 1))
        let graph = CityPathGraph(network: world.roadNetwork)
        let x = CityBridge.centerX, y = CityBridge.crownY
        let from = CGPoint(x: x, y: y - 4), to = CGPoint(x: x, y: y + 4)
        let south = try XCTUnwrap(graph.path(centerline: [from, to]))
        let north = try XCTUnwrap(graph.path(centerline: [to, from]))
        let separation = trafficHeadway(.taxi, .van) + 0.10
        let joined = try XCTUnwrap(graph.path(centerline: [CGPoint(x: x, y: from.y + separation), to]))
        let down = try XCTUnwrap(south.edges.first)
        let up = try XCTUnwrap(north.edges.first)
        XCTAssertEqual(down.start.x, CityRoadNetwork.commuteLaneEntry.x, accuracy: 1e-8)
        XCTAssertLessThan(down.start.x + CityScale.Vehicle.serviceTruck.width / 2, x - CityRoadNetwork.boulevardPaintHalfWidth)
        XCTAssertGreaterThan(up.start.x - CityScale.Vehicle.serviceTruck.width / 2, x)
        XCTAssertLessThan(up.start.x + CityScale.Vehicle.serviceTruck.width / 2, CityBridge.deck.maxX - CityBridge.walkwayWidth)
        let startZ = CityBridge.shared.surfaceZ(at: down.point(0))
        let crownZ = CityBridge.shared.surfaceZ(at: down.point(4))
        XCTAssertEqual(crownZ, CityBridge.deckCrownZ, accuracy: 1e-8)
        XCTAssertLessThan(startZ, crownZ)
        XCTAssertEqual(down.id, joined.edges.first?.id)
        XCTAssertNotEqual(down.id, up.id)
        let a = Locomotion.Lane(path: south, style: .van, cruise: 4, start: start)
        let b = Locomotion.Lane(path: north, style: .sedan, cruise: 4, start: start)
        let c = Locomotion.Lane(path: joined, style: .taxi, cruise: 4, start: start)
        var cars = [a, b, c]
        var reservations = CityTrafficControl.RoadState()
        let nearby = WorldSpace(cars.map(\.position))
        let rules = CityTrafficControl(network: .empty)
        let limits = rules.limits(["a", "b", "c"], &cars, state: &reservations, nearby: nearby,
                                  pedestrians: [], at: start, dt: 1 / 30)
        XCTAssertEqual(limits[0].gap, c.station - a.station - trafficHeadway(c.style, a.style), accuracy: 1e-8)
        XCTAssertEqual(limits[1].gap, .infinity)
        XCTAssertEqual(limits[2].gap, .infinity)

        let tight = try XCTUnwrap(graph.path(centerline: [CGPoint(x: x, y: from.y + separation - 0.2), to]))
        cars[2] = .init(path: tight, style: .taxi, cruise: 4, start: start)
        let bumper = rules.limits(["a", "b", "c"], &cars, state: &reservations, nearby: WorldSpace(cars.map(\.position)),
                                  pedestrians: [], at: start, dt: 1 / 30)[0]
        XCTAssertEqual(bumper.gap, 0)
        XCTAssertEqual(bumper.speed, 0)
    }
    private var scape: CityScape { SmallCity.scape }
    private var graph: CityPathGraph { SmallCity.paths.pathGraph }

    func testGraphIsConnectedAndEveryPlotHasADoorway() {
        let graph = self.graph
        XCTAssertEqual(graph.neighbors.count, graph.nodes.count)
        for (index, node) in graph.nodes.enumerated() {
            XCTAssertEqual(node.id, index)
        }
        guard let hub = graph.transitHub else {
            XCTFail("missing transit hub")
            return
        }
        XCTAssertEqual(graph.nodes[hub].kind, .transit)

        var seen = Set<Int>()
        var stack = [hub]
        while let id = stack.popLast() {
            guard seen.insert(id).inserted else { continue }
            stack.append(contentsOf: graph.neighbors[id])
        }
        XCTAssertEqual(seen.count, graph.nodes.count, "hub component \(seen.count) of \(graph.nodes.count)")

        for (index, list) in graph.neighbors.enumerated() {
            XCTAssertEqual(list, list.sorted())
            XCTAssertEqual(Set(list).count, list.count)
            for next in list {
                XCTAssertNotEqual(next, index)
                XCTAssertTrue(graph.neighbors[next].contains(index))
            }
        }

        var missing: [String] = []
        var misplaced: [String] = []
        for plot in scape.plots where !plot.isCivic {
            guard let id = graph.doorway(forPlot: plot.id) else {
                missing.append(plot.id)
                continue
            }
            let node = graph.nodes[id]
            let near = CGRect(x: plot.x - 1.5, y: plot.y - 1.5, width: plot.w + 3, height: plot.d + 3)
            if node.kind != .doorway || abs(node.z - CityScale.plotSlabHeight) > 0.01 || !near.contains(CGPoint(x: node.x, y: node.y)) {
                misplaced.append("\(plot.id)@\(node.x),\(node.y) z=\(node.z) \(node.kind)")
            }
        }
        XCTAssertTrue(missing.isEmpty, "missing doorways \(missing.prefix(12))")
        XCTAssertTrue(misplaced.isEmpty, "bad doorways \(misplaced.prefix(8))")
        XCTAssertNil(graph.islandLanding(forPlot: "no-such-plot"))
        XCTAssertNil(graph.doorway(forPlot: "no-such-plot"))
        for plot in scape.plots where plot.isCivic {
            XCTAssertNotNil(graph.islandLanding(forPlot: plot.id), "civic \(plot.id)")
        }
    }

    func testEveryIslandDeckIsWalkableAndReachedOnlyByAir() throws {
        let graph = self.graph
        for plot in scape.plots where plot.isCivic {
            let pad = try XCTUnwrap(graph.deckPad(forPlot: plot.id), plot.id), landing = try XCTUnwrap(graph.islandLanding(forPlot: plot.id))
            let door = try XCTUnwrap(graph.doorway(forPlot: plot.id)), ord = graph.nodes[pad].deckOrd
            XCTAssertNotEqual(ord, 0, plot.id)
            XCTAssertEqual(graph.nodes[pad].kind, .deckPad)
            XCTAssertTrue(graph.neighbors[pad].contains(landing), plot.id)
            XCTAssertTrue(graph.isAir(pad, landing))
            XCTAssertEqual(graph.mode(pad, landing) & CityPathGraph.walkMode, 0, "the canyon is crossed by shuttle, never on foot")
            XCTAssertEqual(graph.nodes[door].deckOrd, ord, "civic staff enter halls from the deck, not the canyon floor")
            var seen = Set<Int>(), stack = [door]
            while let id = stack.popLast() {
                guard seen.insert(id).inserted else { continue }
                stack += graph.neighbors[id].filter { !graph.isAir(id, $0) } }
            XCTAssertTrue(seen.contains(pad), "deck of \(plot.id) is one walkable component")
            XCTAssertTrue(seen.allSatisfy { graph.nodes[$0].deckOrd == ord }, "walk edges never leave deck \(plot.id)")
            XCTAssertGreaterThan(seen.count, 8, plot.id) }
    }

    func testParkingAislesConnectToSidewalksAndGPUDoorways() throws {
        let graph = self.graph
        let doorway = try XCTUnwrap(scape.plots.lazy.filter { !$0.isCivic }.compactMap { graph.doorway(forPlot: $0.id) }.first)
        XCTAssertFalse(scape.parkingLots.isEmpty)
        for lot in scape.parkingLots {
            let aisle = try XCTUnwrap(graph.nodes.first {
                $0.kind == .apron && lot.aisleRect.insetBy(dx: -0.001, dy: -0.001).contains(CGPoint(x: $0.x, y: $0.y))
            }, "\(lot.id) has no walkable aisle")
            XCTAssertEqual(aisle.z, 0, lot.id)
            let route = try XCTUnwrap(graph.path(from: aisle.id, to: doorway), "\(lot.id) is disconnected from the GPU city")
            XCTAssertTrue(route.contains { graph.nodes[$0].kind == .sidewalk }, "\(lot.id) has no route via a sidewalk")
        }
    }
}

@MainActor final class LocomotionTests: XCTestCase {
    func testKaijuShortcutCannotCrossAParkedRowEvenWhenBothEndsAreClear() {
        let field = WorldField(w: 32, h: 32)
        var motion = Locomotion()
        let a = CGPoint(x: 12, y: 32), b = CGPoint(x: 52, y: 32)
        motion.occupancy.insert(.init(center: CGPoint(x: 32, y: 32), heading: .init(dx: 1, dy: 0), style: .sedan))
        XCTAssertTrue(motion.kaijuWalkable(from: a, to: a, field: field))
        XCTAssertTrue(motion.kaijuWalkable(from: b, to: b, field: field))
        XCTAssertFalse(motion.kaijuWalkable(from: a, to: b, field: field))
        let path = CityPathGraph.walkerRoute(from: a, to: b, role: .kaiju, field: field,
            kaijuSweep: { motion.kaijuWalkable(from: $0, to: $1, field: field) })
        XCTAssertEqual(path.last?.end, b)
        for edge in path {
            XCTAssertGreaterThan(cityPointSegmentDistance(CGPoint(x: 32, y: 32), edge.start, edge.end), CityScale.kaijuRadius)
        }
    }

    func testKaijuCannotTakeThePaddedHalfCellBeyondTheCliff() {
        let field = WorldField(w: 24, h: 24), motion = Locomotion()
        let r = CityScale.kaijuRadius, edge = field.groundBounds.maxX
        let start = CGPoint(x: edge - 2 * r, y: field.groundBounds.midY)
        let near = CGPoint(x: edge - r - field.cell / 4, y: start.y)
        let overhang = CGPoint(x: edge - r + field.cell / 4, y: start.y)
        XCTAssertTrue(motion.kaijuWalkable(from: start, to: near, field: field))
        XCTAssertFalse(motion.kaijuWalkable(from: start, to: overhang, field: field))
        XCTAssertTrue(motion.kaijuWalkable(from: overhang, to: near, field: field), "Always allow an inward escape")
    }
}

@MainActor
final class CanyonTerrainTests: XCTestCase {
    private let date = Date(timeIntervalSinceReferenceDate: 700_000_000)

    func testRAMResizesAltitudeButNotFootprintOrTetherCapacity() throws {
        func snapshot(_ allocated: Int) -> ClusterSnapshot {
            let node = ClusterNode(name: "c1", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                                   cpu: .init(total: 64, allocated: 32), memoryMB: .init(total: 524_288, allocated: allocated), kind: .cpu)
            return .init(generatedAt: date, nodes: [], pending: [], cpuNodes: [node])
        }
        let idle = CityScape.build(snapshot: snapshot(0)), half = idle.updatingActivity(from: snapshot(262_144))
        let p = try XCTUnwrap(idle.plots.first), q = try XCTUnwrap(half.plots.first), site = LandingSite(plot: p)
        XCTAssertEqual(p.footprint, q.footprint)
        XCTAssertEqual(p.civicCrystalCount, q.civicCrystalCount)
        XCTAssertGreaterThan(site.pose(for: p, ruin: nil).deckZ, site.restingDeckZ)
        XCTAssertGreaterThan(site.pose(for: q, ruin: nil).deckZ, site.pose(for: p, ruin: nil).deckZ)
        XCTAssertLessThan(site.pose(for: q, ruin: nil).deckZ, LandingSite.lift)
    }
}

@MainActor
final class CivicGeometryTests: XCTestCase {
    private static let bastionCPU = CPUHardware(vendor: "AuthenticAMD", model: "AMD EPYC 9554", classLabel: "EPYC",
                                                microarchitecture: "Zen 4", physicalCores: 64, isa: [])
    private static let pierCPU = CPUHardware(vendor: "GenuineIntel", model: "Intel Xeon Gold 6526Y", classLabel: "Xeon",
                                             microarchitecture: "Emerald Rapids", physicalCores: 24, isa: [])

    func testColbyIslandSkirtsAndDeckToRoofSweepsStayApartInsideTheCanyon() throws {
        var snapshot = CityScenario.fixture(.colby, date: SmallCity.now)
        var models: [CPUHardware?] = [Self.bastionCPU, Self.pierCPU, SmallCity.mesa, nil]
        for generation in ["Emerald Rapids", "Cascade Lake", "Skylake"] {
            models.append(CPUHardware(vendor: "GenuineIntel", model: "Intel Xeon", classLabel: "Xeon",
                                      microarchitecture: generation, physicalCores: 64, isa: []))
        }
        for index in snapshot.cpuNodes.indices { snapshot.cpuNodes[index].cpuHardware = models[index % models.count] }
        let city = CityScape.build(snapshot: snapshot), rim = try XCTUnwrap(city.worldLayout.valley)
        let plots = city.plots.filter(\.isCivic)
        XCTAssertEqual(plots.count, 21)
        XCTAssertEqual(Set(plots.map { $0.civicLandform.kind }), Set(CivicLandform.Kind.allCases))
        var previous = [(id: String, rock: CGRect)]()
        for plot in plots {
            let site = LandingSite(plot: plot), rock = site.sweptFootprint
            let skirt = plot.civicLandform.kind.skirt
            XCTAssertTrue(rock.contains(plot.footprint.insetBy(dx: -skirt, dy: -skirt)), plot.id)
            // Project onto the ground plane along the view ray. A screen-aligned
            // bounding box would falsely reject diagonal neighbors on a diamond.
            func shadow(_ z: CGFloat) -> CGRect {
                let offset = -z * IsoProjection.raySlope
                return rock.offsetBy(dx: offset, dy: offset)
            }
            let low = shadow(site.bedrockContactZ)
            XCTAssertTrue(rim.contains(rock), plot.id)
            XCTAssertTrue(rim.contains(low), plot.id)
            for other in previous {
                XCTAssertFalse(rock.intersects(other.rock), "Skirts: \(plot.id), \(other.id)")
                // A risen island may not cover a grounded neighbour's deck anywhere along the view ray.
                let near = max(rock.minX - other.rock.maxX, rock.minY - other.rock.maxY), far = min(rock.maxX - other.rock.minX, rock.maxY - other.rock.minY)
                let sight = LandingSite.sightline * IsoProjection.raySlope
                XCTAssertFalse(max(near, -sight) < min(far, sight), "Sight lines: \(plot.id), \(other.id)")
            }
            previous.append((plot.id, rock))
        }
    }

    private func assertCivicPlan(_ plan: BuildingPlan, matches plot: CityPlot, _ message: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let landform: CivicLandform.Identity = plot.civicLandform.identity
        let expected = BuildingPlan.CivicTopology(archetype: plot.civicArchetype, landform: landform)
        let parts: [BuildingPlan.CivicPart] = plot.civicArchetype.halls.indices.map { .hall($0) }
            + [.silo] + landform.groups.map { .landmark($0) }
        XCTAssertTrue(plan.matches(civicPlot: plot), message, file: file, line: line)
        XCTAssertEqual(plan.civicTopology, expected, message, file: file, line: line)
        XCTAssertEqual(plan.masses.count, plot.civicArchetype.halls.count + 1 + landform.groups.count, message, file: file, line: line)
        XCTAssertEqual(plan.masses.map(\.civicPart), parts.map(Optional.some), message, file: file, line: line)
    }

    private func hasCivicPaint(_ image: CGImage, pixels: Data) -> Bool {
        // CityInk.image produces little-endian premultiplied-first (BGRA).
        for row in 0..<image.height {
            let start = row * image.bytesPerRow
            if stride(from: start + 3, to: start + image.width * 4, by: 4).contains(where: { pixels[$0] != 0 }) {
                return true
            }
        }
        return false
    }

    private func drawCivicMasses(_ renderer: CityRenderer, _ plot: CityPlot, shadow: Bool, look: BuildingPlan.Look,
                                            _ masses: [(offset: Int, element: BuildingPlan.Mass)]) throws -> CGImage {
        let size = CGSize(width: 440, height: 400), sample = CityPalette.sample(t: 0.5)
        let center = IsoProjection.project(plot.w / 2, plot.d / 2)
        return try XCTUnwrap(CityInk.image(size: size, scale: 1) { context in
            // The island pass draws civic masses in plot-local projected space.
            var local = context
            local.translateBy(x: size.width / 2 - center.x, y: size.height / 2 - center.y)
            for (index, mass) in masses {
                renderer.drawVoxelCivicMass(&local, plot, sample, shadow: shadow, index: index, mass: mass, look: look)
            }
        })
    }

    func testLandformShrinkDoesNotDrawOrphanedMasses() throws {
        let scape = SmallCity.scape, frame = SmallCity.frame
        let plot = try XCTUnwrap(scape.plots.first { $0.node.name == "c1" })
        let id = BuildingID(plotID: plot.id, slot: 0), halls = plot.civicArchetype.halls.count
        var node = ClusterNode(name: "c1", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                               cpu: .init(total: 64, allocated: 32), memoryMB: .init(total: 360_000, allocated: 0), kind: .cpu)
        node.cpuHardware = Self.bastionCPU
        let earlier = CityScape.build(snapshot: .init(generatedAt: SmallCity.now, nodes: [], pending: [], cpuNodes: [node]))
        let bastion = try XCTUnwrap(earlier.plots.first)
        let stale = CityVoxelCivic.plan(for: bastion, condition: .init())
        XCTAssertEqual(bastion.id, plot.id)
        XCTAssertEqual(stale.masses.count, halls + 4)
        XCTAssertEqual(plot.civicLandform.kind, .survey)
        XCTAssertTrue(plot.civicLandform.groups.isEmpty)
        XCTAssertTrue(stale.matches(civicPlot: bastion))
        XCTAssertFalse(stale.matches(civicPlot: plot))

        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0.5), frame: frame, time: 0, flash: 0, cameraScale: 1, interacting: false)
        var renderer = CityRenderer(scape: scape, staticPaths: SmallCity.paths, reduceMotion: true).configured(frame, field)
        let installed = try XCTUnwrap(renderer.civicPlan(for: plot))
        assertCivicPlan(installed, matches: plot, "Consistent installed plan")
        renderer.buildingPlans[id] = stale

        let fresh = try XCTUnwrap(renderer.civicPlan(for: plot))
        assertCivicPlan(fresh, matches: plot, "Renderer must not pair a three-group plan with a zero-group plot")
        XCTAssertEqual(fresh.masses.count, halls + 1)

        let hall = try XCTUnwrap(fresh.masses.first)
        let orphan = BuildingPlan.Mass(form: .intact(40), footprint: hall.footprint, solids: hall.solids, civicPart: nil)
        let image = try drawCivicMasses(renderer, plot, shadow: false, look: fresh.look, [(halls + 5, orphan)])
        let pixels = try XCTUnwrap(image.dataProvider?.data) as Data
        XCTAssertFalse(hasCivicPaint(image, pixels: pixels), "An untagged, out-of-range mass must not paint")

        // Missing is not stale: a live frame with no plan still suppresses the building.
        renderer.buildingPlans[id] = nil
        XCTAssertNil(renderer.civicPlan(for: plot))
    }

    func testCivicLandmarkClampsExcessiveHeatWithoutOverflow() throws {
        let frame = SmallCity.frame
        let plot = try XCTUnwrap(SmallCity.scape.plots.first { $0.node.name == "c2" })
        XCTAssertEqual(plot.civicLandform.kind, .mesa)
        let group = try XCTUnwrap(plot.civicLandform.groups.first { $0.role == .landmark })
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0.5), frame: frame, time: 0, flash: 0, cameraScale: 1, interacting: false)
        var renderer = CityRenderer(scape: SmallCity.scape, staticPaths: SmallCity.paths, reduceMotion: true).configured(frame, field)
        let pose = try XCTUnwrap(frame.sitePoses[plot.id]), plan = try XCTUnwrap(renderer.civicPlan(for: plot))
        let landmark = try XCTUnwrap(plan.masses.enumerated().first { $0.element.civicPart == .landmark(group) })

        func paint(theta: CGFloat) throws -> Data {
            renderer.sitePoses[plot.id] = SitePose(site: pose.site, deckZ: pose.deckZ, h: pose.h, theta: theta, wreck: pose.wreck, tilt: pose.tilt)
            let image = try drawCivicMasses(renderer, plot, shadow: false, look: plan.look, [landmark])
            let pixels = try XCTUnwrap(image.dataProvider?.data) as Data
            XCTAssertTrue(hasCivicPaint(image, pixels: pixels), "The mesa landmark must paint at heat \(theta)")
            return pixels
        }

        // Before clamping, 2.5 rounds to heat bucket 8, whose glass emission overflows a byte.
        let excessive = try paint(theta: 2.5)
        XCTAssertTrue(excessive == (try paint(theta: 1)), "Excess heat must saturate at the hottest normal landmark appearance")
    }
}
