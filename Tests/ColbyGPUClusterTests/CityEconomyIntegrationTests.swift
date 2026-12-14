import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityEconomyIntegrationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_788_998_400)

    func testOneVehicleAndCrewPerJobAcrossEightGPUs() throws {
        let snapshot = CityRenderHarness.demoSnapshot(date: now)
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: snapshot))
        let host = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        let jobs = Set(host.jobs.map(\.id))
        XCTAssertEqual(host.gpuCount, 8)
        XCTAssertEqual(jobs.count, 4)
        let frame = world.frame(scape: scape, staticPaths: paths, date: now, band: .province, reduceMotion: false)
        let commuting = frame.vehicles.assets.values.compactMap(\.jobID).filter(jobs.contains)
        XCTAssertEqual(commuting.sorted(), jobs.sorted())
        let crews = world.crewLedger.crews.values.filter { jobs.contains($0.jobID) }
        XCTAssertEqual(crews.count, 4)
        let residents = crews.flatMap(\.members)
        XCTAssertFalse(residents.isEmpty)
        XCTAssertEqual(Set(residents).count, residents.count)
        XCTAssertTrue(residents.allSatisfy { world.crewLedger.locations[$0] != nil })
        let night = world.frame(scape: scape, staticPaths: paths, date: now.addingTimeInterval(1_800),
                                band: .street, reduceMotion: false, sample: CityPalette.sample(t: 0.95))
        XCTAssertEqual(night.vehicles.assets.values.compactMap(\.jobID).filter(jobs.contains).sorted(), jobs.sorted())
        let working = world.crewLedger.locations.values.compactMap { location -> RoomID? in
            guard case let .working(room) = location else { return nil }
            return room
        }
        XCTAssertFalse(working.isEmpty)
        XCTAssertEqual(working.count, night.occupiedRooms.count)
        XCTAssertEqual(Set(working), night.occupiedRooms)
        let glazed = Set(night.buildingPlans.values.flatMap { $0.apertures.map(\.room) })
        XCTAssertTrue(night.occupiedRooms.isSubset(of: glazed))
        XCTAssertEqual(world.crewLedger.arrivals - world.crewLedger.departures, world.crewLedger.locations.count)
    }

    func testTelemetryOnlyObservationRestaffsTheSameGPUAndStaleDataStopsDrivingRooms() throws {
        let job = ClusterJob(id: "60", user: "analyst", name: "run", state: "RUNNING", elapsedSeconds: 60_000,
                             limitSeconds: 86_400, remainingSeconds: 26_400, nodeList: "n1", reason: "",
                             gpuRequests: [.init(type: nil, count: 1)], allocatedGPUs: ["n1": [.init(index: 0, type: "H200")]])
        let node = ClusterNode(name: "n1", gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 1, used: 1)],
                               state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [job])
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node], pending: [])
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        func report(_ utilization: Double, at seconds: TimeInterval) {
            let date = now.addingTimeInterval(seconds)
            let telemetry = GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [
                .init(index: 0, name: "H200", utilizationPercent: utilization, memoryUsedMiB: 32, memoryTotalMiB: 1_024),
            ])])
            world.reconcile(scape: scape, date: date, reduceMotion: true, observation: .init(snapshot: snapshot, telemetry: telemetry))
        }
        report(97, at: 0)
        let full = world.crewLedger.occupiedRooms
        report(4, at: 5)
        let quiet = world.crewLedger.occupiedRooms
        XCTAssertFalse(quiet.isEmpty)
        XCTAssertTrue(quiet.isStrictSubset(of: full))
        let expired = world.frame(scape: scape, staticPaths: paths, date: now.addingTimeInterval(66),
                                  band: .street, reduceMotion: true)
        XCTAssertGreaterThan(expired.occupiedRooms.count, quiet.count)
        XCTAssertEqual(expired.directives.telemetry[try XCTUnwrap(scape.plots.first).id]?.isStale, true)
    }

    func testSuccessiveDeviceReleasesRemoveOnlyReclaimedInventory() throws {
        let world = CityWorldSimulation(durations: .init(weathered: 1, overgrown: 2, derelict: 3, reclaimed: 4))
        var scape = CityScape.build(snapshot: CityRenderHarness.decaySnapshot(date: now, used: 5))
        for step in 0...4 {
            let instant = now.addingTimeInterval(Double(step))
            let sample = CityRenderHarness.decaySnapshot(date: instant, used: 5 - step)
            scape = scape.updatingActivity(from: sample)
            world.reconcile(scape: scape, date: instant, reduceMotion: false,
                            observation: .init(snapshot: sample, telemetry: try XCTUnwrap(sample.telemetry)))
        }
        let frame = world.frame(scape: scape, staticPaths: .init(scape: scape), date: now.addingTimeInterval(4),
                                band: .city, reduceMotion: false)
        let free = scape.plots.filter { $0.mode == .vacant }.sorted { $0.gpuIndex < $1.gpuIndex }
        XCTAssertEqual(free.compactMap { world.sites[$0.id]?.abandonment }, AbandonmentStage.allCases)
        for plot in free {
            XCTAssertTrue(plot.node.jobs.isEmpty)
            XCTAssertEqual(frame.runtimeEra(plotID: plot.id), .idle)
            XCTAssertFalse(frame.occupiedRooms.contains { $0.building.plotID == plot.id })
        }
        let reclaimed = try XCTUnwrap(free.last)
        XCTAssertFalse(frame.buildingPlans.keys.contains { $0.plotID == reclaimed.id })
        XCTAssertNil(frame.festivalLights[reclaimed.id])
        XCTAssertNil(frame.directives.ruinTiers[reclaimed.id])
    }
}
