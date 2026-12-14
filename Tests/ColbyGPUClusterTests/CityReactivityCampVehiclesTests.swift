import XCTest
@testable import ColbyGPUCluster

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
        let renderer = CityRenderer(scape: running, staticPaths: paths, reduceMotion: false, renderStyle: .voxel)
        var depth = CityLiveQueue()
        renderer.enqueueCommuteCars(queue: &depth, plan: plan, chasm: nil, frame: initial,
                                     sample: CityPalette.sample(t: 0.5), band: .city, date: dispatch, hitSink: CitySceneHitSink())
        XCTAssertTrue(depth.sortedItems().contains { $0.hitTarget == .commuteCar(car.id) })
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
