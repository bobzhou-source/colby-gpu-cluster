import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CrewLedgerTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let clear = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)

    private func job(_ id: String, on hosts: String, gpus: Int = 1, cores: Int? = nil) -> ClusterJob {
        ClusterJob(id: id, user: "researcher", name: "run", state: "RUNNING", elapsedSeconds: 7_200,
                   limitSeconds: 14_400, remainingSeconds: 7_200, nodeList: hosts, reason: "",
                   gpuRequests: gpus > 0 ? [.init(type: nil, count: gpus)] : nil,
                   partition: gpus > 0 ? "gpu" : "cpu", cpus: cores)
    }

    private func node(_ name: String, _ jobs: [ClusterJob], gpus: Int = 1) -> ClusterNode {
        ClusterNode(name: name, gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: gpus, used: gpus)],
                    state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: jobs)
    }

    private func plans(_ city: CityScape, stage: Int = CityDensity.stageCount, ruin: RuinTier? = nil) -> [String: [BuildingPlan]] {
        Dictionary(uniqueKeysWithValues: city.plots.map { ($0.id, BuildingPlan.plans(for: $0, stage: stage, ruin: ruin)) })
    }

    private func fleet(_ asset: CityVehicleAsset? = nil, dropoff: CityVehicleSystem.Dropoff? = nil) -> CityVehicleFrame {
        CityVehicleFrame(assets: asset.map { [$0.id: $0] } ?? [:], commuteByPlotID: [:], queue: [], ambient: [],
                         ferry: CityVehicleSystem.ferry(date: now, reduceMotion: true),
                         recentDropoffs: dropoff.map { [$0] } ?? [], repairDeployments: [:])
    }

    private func assertConserved(_ ledger: CrewLedger, file: StaticString = #filePath, line: UInt = #line) {
        let residents = ledger.crews.values.flatMap(\.members) + ledger.anonymous.values.flatMap { $0 }
        XCTAssertEqual(residents.count, Set(residents).count, file: file, line: line)
        XCTAssertEqual(Set(residents), Set(ledger.locations.keys), file: file, line: line)
        XCTAssertEqual(ledger.arrivals - ledger.departures, residents.count, file: file, line: line)
        let atWork = ledger.locations.values.compactMap { location -> RoomID? in
            if case let .working(room) = location { return room }
            return nil
        }
        XCTAssertEqual(atWork.count, ledger.occupiedRooms.count, file: file, line: line)
        XCTAssertEqual(Set(atWork), ledger.occupiedRooms, file: file, line: line)
    }

    func testFourCrewsShareEightDevicesWithoutCloningOrReordering() throws {
        let jobs = (1...4).map { job(String($0), on: "n1", gpus: 2) }
        let city = CityScape.build(snapshot: .init(generatedAt: now, nodes: [node("n1", jobs, gpus: 8)], pending: []))
        let rooms = plans(city)
        let ledger = CrewLedger()
        ledger.reconcile(scape: city, plans: rooms, pending: [])
        XCTAssertEqual(ledger.crews.count, 4)
        XCTAssertEqual(ledger.occupiedRooms, Set(rooms.values.flatMap { $0.flatMap { $0.operationalRooms.map(\.id) } }))
        XCTAssertFalse(ledger.occupiedRooms.isEmpty)
        for crew in ledger.crews.values {
            XCTAssertEqual(crew.allocations.count, 1)
            let plots = try XCTUnwrap(crew.allocations.first?.plotIDs)
            XCTAssertEqual(plots.count, 2)
            XCTAssertEqual(crew.members.count, plots.reduce(0) { $0 + (rooms[$1] ?? []).reduce(0) { $0 + $1.rooms.count } })
        }
        let original = ledger.locations
        let shuffled = city.updatingActivity(from: .init(generatedAt: now, nodes: [node("n1", jobs.reversed(), gpus: 8)], pending: []))
        ledger.reconcile(scape: shuffled, plans: rooms.mapValues { Array($0.reversed()) }, pending: [])
        XCTAssertEqual(ledger.locations, original)
        let cold = CrewLedger()
        cold.reconcile(scape: shuffled, plans: rooms.mapValues { Array($0.reversed()) }, pending: [])
        XCTAssertEqual(cold.locations, original)
        assertConserved(ledger)
    }

    func testMultiHostEntitlementSurvivesConstructionAndDemolition() throws {
        let allocation = job("41", on: "n[1-3]")
        let hosts = ["n1", "n2", "n3"].map { node($0, [allocation]) }
        let city = CityScape.build(snapshot: .init(generatedAt: now, nodes: hosts, pending: []))
        let ledger = CrewLedger()
        let initial = plans(city, stage: 0)
        ledger.reconcile(scape: city, plans: initial, pending: [])
        let crew = try XCTUnwrap(ledger.crews[allocation.id])
        XCTAssertEqual(ledger.crews.count, 1)
        XCTAssertEqual(crew.allocations.map(\.host), ["n1", "n2", "n3"])
        let startingRooms = ledger.occupiedRooms
        XCTAssertLessThan(startingRooms.count, crew.members.count)
        let full = plans(city)
        ledger.reconcile(scape: city, plans: full, pending: [])
        XCTAssertEqual(ledger.crews[allocation.id]?.members, crew.members)
        XCTAssertTrue(startingRooms.isSubset(of: ledger.occupiedRooms))
        XCTAssertGreaterThan(ledger.occupiedRooms.count, startingRooms.count)
        ledger.reconcile(scape: city, plans: plans(city, ruin: .abandoned), pending: [])
        XCTAssertTrue(ledger.occupiedRooms.isEmpty)
        XCTAssertEqual(ledger.locations.count, crew.members.count)
        XCTAssertTrue(ledger.locations.values.allSatisfy { if case .sheltered = $0 { return true }; return false })
        XCTAssertEqual(ledger.departures, 0)
        assertConserved(ledger)
    }

    func testCivicCapacityUsesCoreSharesAndDoesNotAttributeUnknownCores() throws {
        XCTAssertEqual(CrewLedger.apportion(7, weights: ["b": 2, "a": 2, "c": 1]), ["a": 3, "b": 3, "c": 1])
        XCTAssertEqual(CrewLedger.apportion(5, weights: ["b": 1, "a": 1]), ["a": 3, "b": 2])
        func city(_ cores: Int?) -> CityScape {
            let cpu = ClusterNode(name: "c1", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed",
                                  jobs: [job("a", on: "c1", gpus: 0, cores: 12), job("b", on: "c1", gpus: 0, cores: cores)],
                                  cpu: .init(total: 32, allocated: 16), kind: .cpu)
            return .build(snapshot: .init(generatedAt: now, nodes: [], pending: [], cpuNodes: [cpu]))
        }
        let known = city(4)
        let ledger = CrewLedger()
        let full = plans(known)
        let plan = try XCTUnwrap(full.values.first?.first)
        let units = Int((Double(plan.rooms.count) / 2).rounded())
        XCTAssertGreaterThan(units, 2)
        ledger.reconcile(scape: known, plans: full, pending: [])
        XCTAssertEqual(ledger.occupiedRooms.count, units)
        XCTAssertEqual(ledger.crews.mapValues { $0.members.count }, CrewLedger.apportion(units, weights: ["a": 12, "b": 4]))
        let previous = ledger.locations
        ledger.reconcile(scape: city(nil), plans: full, pending: [])
        XCTAssertEqual(ledger.crews["b"]?.members, [])
        XCTAssertFalse(ledger.anonymous.isEmpty)
        XCTAssertEqual(ledger.occupiedRooms.count, units)
        for id in try XCTUnwrap(ledger.crews["a"]?.members) where previous[id] != nil {
            XCTAssertEqual(previous[id], ledger.locations[id])
        }
        assertConserved(ledger)
    }

    func testCafeAndRepairTransferActualWorkersAndLeaveTheirCarParked() throws {
        let city = CityDioramaFixture.scape
        let agents = CityAgentSystem(scape: city, graph: CityDioramaFixture.graph, placement: CityDioramaFixture.paths.placement)
        let plot = try XCTUnwrap(city.plots.first { $0.mode == .lit && agents.cafeSeats[$0.id]?.isEmpty == false })
        let ledger = CrewLedger()
        let buildings = BuildingPlan.plans(for: plot, stage: CityDensity.stageCount, ruin: nil)
        ledger.reconcile(scape: city, plans: [plot.id: buildings], pending: [])
        let indoor = ledger.occupiedRooms
        let population = ledger.locations.count
        let parked = CityVehicleAsset(id: "car", jobID: plot.node.jobs.first?.id, plotID: plot.id,
                                      phase: .parked, position: .zero, spot: nil)
        let vehicles = fleet(parked)
        func sample(_ policy: CityWorldPolicy, evacuate: Bool = false, activities: [CityActivityCitizen] = []) -> [CityActivityCitizen] {
            ledger.advance(vehicles: vehicles, activities: activities, openCafes: [plot.id], policy: policy,
                           population: .init(evacuating: evacuate), agents: agents, at: now)
        }
        let customers = sample(clear)
        XCTAssertFalse(customers.isEmpty)
        XCTAssertEqual(customers.count, indoor.count - ledger.occupiedRooms.count)
        for person in customers {
            guard case .cafe? = ledger.locations[person.id] else { return XCTFail("Not an exclusive seat") }
        }
        let night = CityWorldPolicy(night: 1, weatherTier: .calm, storm: false, wind: 0)
        XCTAssertEqual(sample(night).map(\.id), customers.map(\.id))
        let rain = CityWorldPolicy(night: 0, weatherTier: .surge, storm: false, wind: 0)
        XCTAssertTrue(sample(rain).isEmpty)
        XCTAssertEqual(ledger.occupiedRooms, indoor)
        let scaffold = CityActivityCitizen(id: "hoist", role: .worker, slot: 0,
                                           pose: .init(kind: .scaffold, foot: .init(x: plot.x, y: plot.y, z: 1),
                                                       state: .workRepair, plotID: plot.id, reason: "Repair"))
        let worker = try XCTUnwrap(sample(rain, activities: [scaffold]).first)
        XCTAssertEqual(ledger.locations[worker.id], .repairing(scaffold.id))
        XCTAssertTrue(sample(clear, evacuate: true).isEmpty)
        XCTAssertEqual(ledger.occupiedRooms, indoor, "Indoor workrooms already shelter their workers")
        var hoist = scaffold
        let design = CityVoxelBuildings.Design(plot: plot, building: try XCTUnwrap(plot.buildings.first), slot: 0)
        let site = try XCTUnwrap(CityVoxelBuildings.scaffold(for: design, state: .building, height: design.height,
                                                            complete: true, era: .idle))
        let lift = try XCTUnwrap(CityRenderer.scaffoldLift(for: site, origin: CGPoint(x: plot.x, y: plot.y),
                                                         time: 2, reduceMotion: false))
        hoist.pose.scaffoldLift = lift
        hoist.pose.foot = lift.foot
        let riding = sample(clear, evacuate: true, activities: [hoist])
        agents.advance(to: now, drivers: .init(coupledCrew: true), population: .init(evacuating: true),
                       policy: clear, activityCitizens: riding)
        let rider = try XCTUnwrap(agents.frames.first { $0.scaffoldLift == lift })
        XCTAssertEqual(ledger.locations[rider.id], .repairing(hoist.id))
        XCTAssertEqual(rider.z, lift.top)
        XCTAssertTrue(sample(clear, evacuate: true).isEmpty)
        XCTAssertEqual(ledger.occupiedRooms, indoor)
        XCTAssertTrue(sample(rain).isEmpty)
        XCTAssertEqual(ledger.occupiedRooms, indoor)
        XCTAssertEqual(ledger.locations.count, population)
        XCTAssertEqual(vehicles.assets[parked.id]?.phase, .parked)
        assertConserved(ledger)
    }

    func testQueueToVehicleToSidewalkToWorkAndDeparturePreservesIdentity() throws {
        let running = job("501", on: "n1")
        let active = ClusterSnapshot(generatedAt: now, nodes: [node("n1", [running])], pending: [])
        let city = CityScape.build(snapshot: active)
        let paths = CitySceneStaticPaths(scape: city)
        let agents = CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: paths)
        let plot = try XCTUnwrap(city.plots.first)
        let ledger = CrewLedger()
        let queued = CityScape.build(snapshot: .init(generatedAt: now, nodes: [], pending: [running.pendingJob]))
        ledger.reconcile(scape: queued, plans: [:], pending: [running.pendingJob])
        let id = try XCTUnwrap(ledger.crews[running.id]?.members.first)
        XCTAssertEqual(ledger.locations[id], .queued(running.id))
        ledger.reconcile(scape: city, plans: plans(city), pending: [])
        let crew = try XCTUnwrap(ledger.crews[running.id])
        XCTAssertEqual(crew.members.first, id)
        let graph = agents.navGraph
        let curb = try XCTUnwrap(graph.nodes.first { $0.kind == .sidewalk })
        let access = CGPoint(x: curb.x, y: curb.y)
        let dropoff = CityVehicleSystem.Dropoff(jobID: running.id, plotID: plot.id, position: access, walkAccess: access, date: now)
        func sample(_ phase: CityVehicleAsset.Phase?, at seconds: TimeInterval, unload: Bool = false) {
            let car = phase.map { CityVehicleAsset(id: "car", jobID: running.id, plotID: plot.id, phase: $0, position: access, spot: nil) }
            let date = now.addingTimeInterval(seconds)
            let street = ledger.advance(vehicles: fleet(car, dropoff: unload ? dropoff : nil), activities: [], openCafes: [],
                                        policy: clear, population: .init(), agents: agents, at: date)
            agents.advance(to: date, drivers: .init(coupledCrew: true), policy: clear, activityCitizens: street)
            assertConserved(ledger)
        }
        sample(.queued, at: 0)
        XCTAssertEqual(ledger.locations[id], .queued("car"))
        XCTAssertTrue(ledger.occupiedRooms.isEmpty)
        sample(.driving, at: 0)
        XCTAssertTrue(ledger.locations.values.allSatisfy { $0 == .travelling("car") })
        XCTAssertTrue(ledger.occupiedRooms.isEmpty)
        XCTAssertFalse(agents.frames.contains { $0.id == id })
        sample(.parked, at: 0, unload: true)
        XCTAssertEqual(ledger.locations[id], .walking(id))
        XCTAssertEqual(agents.frames.filter { $0.id == id }.count, 1)
        XCTAssertTrue(ledger.occupiedRooms.isEmpty)
        sample(.parked, at: 1_800)
        sample(.parked, at: 1_801)
        guard case .working? = ledger.locations[id] else { return XCTFail("Passenger not admitted after arrival") }
        XCTAssertFalse(agents.frames.contains { $0.id == id })
        ledger.reconcile(scape: queued, plans: [:], pending: [])
        sample(.departing, at: 1_802)
        XCTAssertEqual(ledger.locations[id], .departing)
        XCTAssertTrue(ledger.occupiedRooms.isEmpty)
        sample(nil, at: 1_809)
        XCTAssertTrue(ledger.locations.isEmpty)
        XCTAssertEqual(ledger.departures, crew.members.count)
    }
}
