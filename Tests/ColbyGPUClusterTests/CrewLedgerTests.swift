import XCTest
@testable import ColbyGPUCluster
import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Observation

@MainActor
final class CrewLedgerTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let clear = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)

    private func job(_ id: String, on hosts: String, gpus: Int = 1, cores: Int? = nil, elapsed: Int = 7_200, limit: Int = 14_400) -> ClusterJob {
        ClusterJob(id: id, user: "researcher", name: "run", state: "RUNNING", elapsedSeconds: elapsed,
                   limitSeconds: limit, remainingSeconds: max(0, limit - elapsed), nodeList: hosts, reason: "",
                   gpuRequests: gpus > 0 ? [.init(type: nil, count: gpus)] : nil,
                   partition: gpus > 0 ? "gpu" : "cpu", cpus: cores)
    }

    private func node(_ name: String, _ jobs: [ClusterJob], gpus: Int = 1, used: Int? = nil) -> ClusterNode {
        ClusterNode(name: name, gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: gpus, used: used ?? gpus)],
                    state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: jobs)
    }

    private func plans(_ city: CityScape, stage: Int = CityDensity.stageCount, ruin: RuinTier? = nil) -> [String: [BuildingPlan]] {
        Dictionary(uniqueKeysWithValues: city.plots.map { ($0.id, BuildingPlan.plans(for: $0, stage: stage, ruin: ruin)) })
    }

    private func telemetry(_ plot: CityPlot, compute: Double?, vram: Double?, stalled: Bool = false) -> CityTelemetryDirectives {
        .init(plots: [plot.id: .init(vramFraction: vram, utilizationPercent: compute, isStalled: stalled)],
              links: [], queue: [:], nextLeaseExpiry: nil)
    }

    private func fleet(_ asset: CityVehicleAsset? = nil, dropoff: CityVehicleSystem.Dropoff? = nil) -> CityVehicleFrame {
        CityVehicleFrame(assets: asset.map { [$0.id: $0] } ?? [:], commuteByPlotID: [:], queue: [], ambient: [],
                         ferry: CityVehicleSystem.ferry(date: now, reduceMotion: true),
                         recentDropoffs: dropoff.map { [$0] } ?? [])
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
        let available = Set(rooms.values.joined().filter(\.operational).flatMap { $0.rooms.map(\.id) })
        XCTAssertTrue(ledger.occupiedRooms.isStrictSubset(of: available))
        XCTAssertFalse(ledger.occupiedRooms.isEmpty)
        for crew in ledger.crews.values {
            XCTAssertEqual(crew.allocations.count, 1)
            let plots = try XCTUnwrap(crew.allocations.first?.plotIDs)
            XCTAssertEqual(plots.count, 2)
            let occupied = ledger.occupiedRooms.filter { plots.contains($0.building.plotID) }
            XCTAssertEqual(crew.members.count, occupied.count)
            for plot in plots {
                let supply = (rooms[plot] ?? []).reduce(0) { $0 + $1.roomCapacity }
                let site = try XCTUnwrap(city.plots.first { $0.id == plot })
                let capacity = BuildingPlan.staffingCapacity(for: site, installed: supply)
                XCTAssertEqual(occupied.count { $0.building.plotID == plot }, Int((Double(capacity) * 0.6).rounded()))
            }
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

    func testMemoryFillsRoomsWhileUtilizationChangesOnlyWorkerPace() throws {
        let city = CityScape.build(snapshot: .init(generatedAt: now, nodes: [node("n1", [job("33", on: "n1")])], pending: []))
        let plot = try XCTUnwrap(city.plots.first), supply = plans(city), ledger = CrewLedger()
        let buildings = try XCTUnwrap(supply[plot.id])
        let capacity = BuildingPlan.staffingCapacity(for: plot, installed: buildings.reduce(0) { $0 + $1.roomCapacity })
        func observe(_ util: Double, _ fill: Double) {
            ledger.reconcile(scape: city, plans: supply, pending: [], telemetry: telemetry(plot, compute: util, vram: fill))
        }
        observe(100, 1)
        let occupied = ledger.occupiedRooms, fast = try XCTUnwrap(ledger.workerPace[plot.id])
        XCTAssertEqual(occupied.count, capacity)
        observe(4, 1)
        XCTAssertEqual(ledger.occupiedRooms, occupied, "Pinned memory keeps the same rooms in use")
        XCTAssertLessThan(try XCTUnwrap(ledger.workerPace[plot.id]), fast)
        observe(4, 0.20)
        let night = CityWindowLight(darkness: 1)
        for building in buildings {
            let lit = RoomEmissionMask(plan: building, occupied: ledger.occupiedRooms, powered: true, light: night)
            let litRooms = Set(building.rooms.lazy.filter { lit.contains($0.id.index + 1) }.map(\.id))
            XCTAssertEqual(litRooms, ledger.occupiedRooms.filter { $0.building == building.id })
        }
        XCTAssertEqual(ledger.occupiedRooms.count, Int((Double(capacity) * 0.2).rounded()))
        assertConserved(ledger)
    }

    func testDeviceMemoryOrdersFixedLotSizes() {
        let devices: [(String, Double)] = [("h200", 141), ("rtxpro6000", 96), ("a100", 80), ("l40s", 48), ("l4", 24)]
        let nodes = devices.enumerated().map { i, d in
            ClusterNode(name: "n\(i)", gres: [.init(gpuType: d.0, profile: d.0, vramGB: d.1, count: 1, used: 0)],
                        state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
        }
        let city = CityScape.build(snapshot: .init(generatedAt: now, nodes: nodes, pending: []))
        let areas = city.plots.map { $0.w * $0.d }
        XCTAssertEqual(areas.count, devices.count)
        XCTAssertTrue(zip(areas, areas.dropFirst()).allSatisfy { $0 > $1 })
    }

    func testWallLimitChangesHeightWithoutMovingOrResizingTheLot() throws {
        func snapshot(_ limit: Int) -> ClusterSnapshot {
            .init(generatedAt: now, nodes: [node("n1", [job("33", on: "n1", elapsed: 60, limit: limit)])], pending: [])
        }
        let short = CityScape.build(snapshot: snapshot(3600)), long = short.updatingActivity(from: snapshot(43_200))
        let lab = try XCTUnwrap(short.plots.first), citadel = try XCTUnwrap(long.plots.first)
        XCTAssertEqual(short.layoutID, long.layoutID)
        XCTAssertEqual(lab.footprint, citadel.footprint)
        XCTAssertEqual(lab.buildings.map { $0.footprint(at: .zero) }, citadel.buildings.map { $0.footprint(at: .zero) })
        XCTAssertGreaterThan(citadel.buildings.map(\.h).max() ?? 0, (lab.buildings.map(\.h).max() ?? 0) * 2)
    }

    func testMemoryRiseParksBeforeOccupyingAndFallWalksBackToTheSameCar() throws {
        let city = CityScape.build(snapshot: .init(generatedAt: now, nodes: [node("n1", [job("33", on: "n1")])], pending: []))
        let plot = try XCTUnwrap(city.plots.first), paths = CitySceneStaticPaths(scape: city), supply = plans(city)
        let agents = CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: paths), ledger = CrewLedger()
        var cars = CityVehicleSystem()
        func observe(_ fill: Double, _ second: Int) {
            ledger.reconcile(scape: city, plans: supply, pending: [],
                             telemetry: telemetry(plot, compute: 50, vram: fill), commuteAt: now + Double(second))
        }
        let rain = CityWorldPolicy(night: 0, weatherTier: .surge, storm: false, wind: 0)
        func sample(_ second: Int) -> CityVehicleFrame {
            let date = now + Double(second)
            cars.reconcileCommutes(ledger.commuteOrders)
            let frame = cars.frame(scape: city, placement: paths.placement, date: date, reduceMotion: false, riverTempo: 1)
            let street = ledger.advance(vehicles: frame, activities: [], openCafes: [], policy: rain,
                                         agents: agents, at: date)
            agents.advance(to: date, drivers: .init(), policy: rain, activityCitizens: street)
            return frame
        }
        observe(0.10, 0)
        let occupied = ledger.occupiedRooms
        observe(0.30, 1)
        let car = try XCTUnwrap(ledger.commuteOrders.keys.first)
        XCTAssertEqual(ledger.occupiedRooms, occupied)
        XCTAssertNotEqual(sample(1).assets[car]?.phase, .parked)
        var walkingIn = false
        for t in stride(from: 3, through: 135, by: 2) {
            _ = sample(t)
            walkingIn = walkingIn || ledger.locations.values.contains(.walking(plot.id))
            if ledger.occupiedRooms.count == ledger.crews["33"]?.members.count { break }
        }
        XCTAssertTrue(walkingIn)
        XCTAssertGreaterThan(ledger.occupiedRooms.count, occupied.count)
        observe(0.10, 136)
        XCTAssertEqual(ledger.occupiedRooms, occupied)
        let pickup = sample(136)
        XCTAssertEqual(pickup.assets[car]?.phase, .parked)
        XCTAssertTrue(ledger.locations.values.contains(.walking(plot.id)))
        var droveAway = false
        for t in stride(from: 138, through: 260, by: 2) {
            droveAway = droveAway || sample(t).assets[car]?.phase == .departing
            if droveAway { break }
        }
        XCTAssertTrue(droveAway)
    }

    func testConfirmedStallKeepsAnOperatorButFreeAndIdlePlotsStayDark() throws {
        let ledger = CrewLedger()
        let running = job("27", on: "n1", elapsed: 60_000)
        let city = CityScape.build(snapshot: .init(generatedAt: now, nodes: [node("n1", [running])], pending: []))
        let plot = try XCTUnwrap(city.plots.first)
        let full = plans(city)
        let stalled = telemetry(plot, compute: 1, vram: 0.9, stalled: true)
        ledger.reconcile(scape: city, plans: full, pending: [], telemetry: stalled)
        let capacity = try XCTUnwrap(full[plot.id]).reduce(0) { $0 + $1.roomCapacity }
        let staffed = BuildingPlan.staffingCapacity(for: plot, installed: capacity)
        XCTAssertEqual(ledger.occupiedRooms.count, max(1, Int((Double(staffed) * 0.9).rounded())))
        let pavilion = try XCTUnwrap(full[plot.id]?.first { $0.roomCapacity > 0 })
        var glazing = MasonryInventory()
        glazing.add(mass: 0, floor: 0, side: false, distanceFromCorner: 0, position: .zero, width: 2, height: 2)
        let oneRoom = BuildingPlan(id: pavilion.id, inventory: glazing, origin: .init(x: plot.x, y: plot.y, z: 0),
                                   roofSockets: [], physicalBounds: pavilion.physicalBounds, look: .init(state: .allocated))
        ledger.reconcile(scape: city, plans: [plot.id: [oneRoom]], pending: [], telemetry: stalled)
        let occupied = Set(oneRoom.rooms.map(\.id))
        XCTAssertEqual(ledger.occupiedRooms, occupied)
        let agents = CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: .init(scape: city))
        let repair = CityActivityCitizen(id: "stalled-console", role: .worker,
                                         pose: .init(kind: .telemetry, foot: .init(x: plot.x, y: plot.y, z: 0),
                                                     state: .workRepair, plotID: plot.id, reason: "Checking the stalled job"))
        let dispatched = ledger.advance(vehicles: fleet(), activities: [repair], openCafes: [], policy: clear,
                                         agents: agents, at: now)
        let technician = try XCTUnwrap(dispatched.first)
        XCTAssertEqual(ledger.locations[technician.id], .repairing(repair.id))
        XCTAssertEqual(ledger.occupiedRooms, occupied)
        assertConserved(ledger)

        for used in [0, 1] {
            let idle = CityScape.build(snapshot: .init(generatedAt: now, nodes: [node("n1", [], used: used)], pending: []))
            let idlePlot = try XCTUnwrap(idle.plots.first)
            let reading = telemetry(idlePlot, compute: used == 0 ? 100 : 0, vram: 0)
            ledger.reconcile(scape: idle, plans: plans(idle), pending: [], telemetry: reading)
            XCTAssertTrue(ledger.occupiedRooms.isEmpty)
        }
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
        let plot = try XCTUnwrap(city.plots.first {
            $0.mode == .lit && !$0.node.jobs.isEmpty && agents.cafeSeats[$0.id]?.isEmpty == false
        })
        var citadelSnapshot = CityDioramaFixture.snapshot
        let host = try XCTUnwrap(citadelSnapshot.nodes.firstIndex { $0.id == plot.node.id })
        citadelSnapshot.nodes[host].jobs = [job("60", on: plot.node.name, gpus: plot.gpuCount, limit: 43_200)]
        let citadel = try XCTUnwrap(CityScape.build(snapshot: citadelSnapshot).plots.first { $0.id == plot.id })
        XCTAssertEqual(citadel.shops, plot.shops, "Job height must not change street-level café placement")
        let ledger = CrewLedger()
        let buildings = BuildingPlan.plans(for: plot, stage: CityDensity.stageCount, ruin: nil)
        ledger.reconcile(scape: city, plans: [plot.id: buildings], pending: [], telemetry: telemetry(plot, compute: 100, vram: 1))
        let indoor = ledger.occupiedRooms
        let population = ledger.locations.count
        let parked = CityVehicleAsset(id: "car", jobID: plot.node.jobs.first?.id, plotID: plot.id,
                                      phase: .parked, position: .zero, spot: nil)
        let vehicles = fleet(parked)
        func sample(_ policy: CityWorldPolicy, evacuate: Bool = false, activities: [CityActivityCitizen] = []) -> [CityActivityCitizen] {
            ledger.advance(vehicles: vehicles, activities: activities, openCafes: [plot.id], policy: policy,
                           evacuating: evacuate, agents: agents, at: now, reduceMotion: true)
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
        let scaffold = CityActivityCitizen(id: "hoist", role: .worker,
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
        agents.advance(to: now, drivers: .init(), evacuating: true,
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

    func testAStaffedSiteSendsAResidentOnFootWithoutMovingItsParkedCar() throws {
        let running = job("81", on: "n1", elapsed: 60_000)
        let city = CityScape.build(snapshot: .init(generatedAt: now, nodes: [node("n1", [running])], pending: []))
        let plot = try XCTUnwrap(city.plots.first)
        let agents = CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: .init(scape: city))
        let ledger = CrewLedger()
        ledger.reconcile(scape: city, plans: plans(city), pending: [], telemetry: telemetry(plot, compute: 100, vram: 1))
        let occupied = ledger.occupiedRooms
        let parked = CityVehicleAsset(id: "shift-car", jobID: running.id, plotID: plot.id, phase: .parked, position: .zero, spot: nil)
        let vehicles = fleet(parked)
        func sample(_ second: Int) {
            let date = now.addingTimeInterval(Double(second))
            let street = ledger.advance(vehicles: vehicles, activities: [], openCafes: [], policy: clear,
                                         agents: agents, at: date)
            agents.advance(to: date, drivers: .init(), policy: clear, activityCitizens: street)
        }
        var walking: (id: String, second: Int)?
        for second in stride(from: 0, through: 90, by: 2) {
            sample(second)
            if let walker = agents.frames.first(where: { ledger.locations[$0.id] == .walking(plot.id) }) {
                walking = (walker.id, second)
                break
            }
        }
        let walker = try XCTUnwrap(walking)
        XCTAssertEqual(ledger.occupiedRooms.count, occupied.count - 1)
        assertConserved(ledger)
        for second in (walker.second + 1)...(walker.second + 25) {
            sample(second)
            if ledger.locations[walker.id] != .walking(plot.id) { break }
        }
        guard case .working? = ledger.locations[walker.id] else { return XCTFail("Resident did not walk back indoors") }
        XCTAssertEqual(ledger.occupiedRooms, occupied)
        XCTAssertFalse(agents.frames.contains { $0.id == walker.id })
        assertConserved(ledger)
    }

    func testCampRosterStrikesThenBothWorkersWalkTheGraphAndEnterTheirPlot() throws {
        let city = CityDioramaFixture.scape, paths = CityDioramaFixture.paths
        let agents = CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: paths)
        let graph = agents.navGraph, camps = paths.campgrounds.map(\.center)
        let center = try XCTUnwrap(camps.first)
        let plot = try XCTUnwrap(city.plots.filter { !$0.isCivic && !$0.buildings.isEmpty }.min {
            center.cityDistance($0.footprint.cityCenter) < center.cityDistance($1.footprint.cityCenter)
        })
        let door = try XCTUnwrap(graph.doorway(forPlot: plot.id))
        let dusk = CityWorldPolicy(night: 0.8, weatherTier: .calm, storm: false, wind: 0)
        var drivers = CityAgentDrivers()
        func step(_ t: Double, _ policy: CityWorldPolicy) -> [CityAgentFrame] {
            agents.advance(to: now + t, drivers: drivers, policy: policy)
            return agents.frames.filter { $0.id.hasPrefix("camper-") }
        }
        drivers.roster.reconcile([plot], sites: [plot.id: .init(occupancy: .free, lastConfirmedBusyAt: now - 60)], camps: camps, date: now)
        let seated = step(0, dusk)
        XCTAssertEqual(seated.count, 2)
        XCTAssertTrue(seated.allSatisfy(\.seatedCamper))
        XCTAssertTrue(step(0.5, .init(night: 1, weatherTier: .storm, storm: true, wind: 1)).allSatisfy(\.shelteredIndoors))
        XCTAssertTrue(agents.indoors.isEmpty)
        func point(_ a: CityAgentFrame) -> CGPoint { .init(x: a.x, y: a.y) }
        let routes = try seated.map { actor in
            let seat = try XCTUnwrap(graph.campSeats.first { graph.nodes[$0].point == point(actor) })
            return graph.polyline(try XCTUnwrap(graph.path(from: seat, to: door)))
        }
        drivers.roster.reconcile([plot], sites: [plot.id: .init(occupancy: .allocated)], camps: camps, date: now + 1)
        for t in [1.0, 3.99] {
            let packing = step(t, dusk)
            XCTAssertEqual(packing.map(point), seated.map(point))
            XCTAssertTrue(packing.allSatisfy { $0.state == .workRepair && !$0.shelteredIndoors })
        }
        var previous = seated
        for t in stride(from: 4.0, through: 300, by: 0.25) {
            let pair = step(t, dusk)
            guard pair.map(\.id) == seated.map(\.id) else { return XCTFail("Lost a worker before both entered") }
            for (i, actor) in pair.enumerated() {
                let p = point(actor)
                XCTAssertLessThanOrEqual(p.cityDistance(point(previous[i])), 2.9 * 0.25 + 1e-6)
                XCTAssertTrue(routes[i].cityEdges.contains { cityPointSegmentDistance(p, $0, $1) < 1e-6 })
                if actor.shelteredIndoors { XCTAssertEqual(p, graph.nodes[door].point) }
            }
            previous = pair
            XCTAssertEqual(agents.indoors.contains(plot.id), pair.allSatisfy(\.shelteredIndoors))
            if !agents.indoors.isEmpty {
                drivers.roster.finish(agents.indoors)
                XCTAssertTrue(step(t + 0.25, dusk).isEmpty)
                return
            }
        }
        XCTFail("Workers did not finish the commute")
    }

    func testExpiredCampLeavesForWorksInsteadOfEnteringAVacantPlot() throws {
        let city = CityDioramaFixture.scape, paths = CityDioramaFixture.paths
        let agents = CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: paths)
        let graph = agents.navGraph, camps = paths.campgrounds.map(\.center)
        let plot = try XCTUnwrap(city.plots.first { !$0.isCivic })
        let destination = try XCTUnwrap(graph.nodes.first { $0.kind == .islandLanding }?.id ?? graph.transitHub)
        let sites = [plot.id: SiteLifecycle(occupancy: .free, lastConfirmedBusyAt: now - 43_199)]
        var drivers = CityAgentDrivers()
        func step(_ t: Double) -> [CityAgentFrame] {
            drivers.roster.reconcile([plot], sites: sites, camps: camps, date: now + t)
            agents.advance(to: now + t, drivers: drivers, vacantPlots: [plot.id], policy: clear)
            return agents.frames.filter { $0.id.hasPrefix("camper-") }
        }
        let campers = step(0)
        XCTAssertEqual(campers.count, 2)
        XCTAssertTrue(step(1).allSatisfy { $0.state == .workRepair })
        let arrived = step(600)
        XCTAssertEqual(arrived.map(\.id), campers.map(\.id))
        XCTAssertTrue(arrived.allSatisfy { $0.shelteredIndoors && CGPoint(x: $0.x, y: $0.y) == graph.nodes[destination].point })
        XCTAssertEqual(agents.indoors, [plot.id])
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
                                        policy: clear, agents: agents, at: date)
            agents.advance(to: date, drivers: .init(), policy: clear, activityCitizens: street)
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

@MainActor
final class CitySceneTests: XCTestCase {

    func testPavilionWindowsFollowTheOccupiedRoomNotJobPressure() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.decaySnapshot(date: .distantPast, used: 1))
        let plot = try XCTUnwrap(scape.plots.first)
        let plan = try XCTUnwrap(BuildingPlan.plans(for: plot, stage: CityDensity.stageCount, ruin: nil)
            .first { $0.roomCapacity > 0 })
        let worker = try XCTUnwrap(plan.rooms.last)
        let occupied = RoomEmissionMask(plan: plan, occupied: [worker.id], powered: true, light: .night)
        let vacant = RoomEmissionMask(plan: plan, occupied: [], powered: true, light: .night)
        let stalled = RoomEmissionMask(plan: plan, occupied: [worker.id], powered: true, light: .night,
                                       material: .init(stalled: true, running: true))
        XCTAssertTrue(occupied.hasRooms)
        XCTAssertFalse(vacant.hasRooms)
        let beacon = RoomEmissionMask(plan: plan, occupied: [worker.id], powered: true, light: .night,
                                      material: .init(owner: true))
        XCTAssertEqual(occupied.glazingOnly, beacon.glazingOnly)
        XCTAssertNotEqual(occupied.hardwareOnly, beacon.hardwareOnly)
        XCTAssertEqual(vacant.glazingOnly, .empty)
        for pane in plan.apertures {
            let group = pane.room.index + 1
            XCTAssertEqual(occupied.contains(group), pane.room == worker.id)
            XCTAssertFalse(vacant.contains(group))
            let active = occupied.emission(group, maximum: 180), repairing = stalled.emission(group, maximum: 180)
            if pane.room == worker.id {
                XCTAssertGreaterThan(repairing, 0)
                XCTAssertLessThan(repairing, active)
            } else { XCTAssertEqual(repairing, 0) }
        }
    }

    private func snapshot(sinfo: String, squeue: String = "") throws -> ClusterSnapshot {
        try SlurmParser.parseSnapshot(
            """
            ===SINFO===
            \(sinfo)
            ===SQUEUE===
            \(squeue)
            ===RC=== 0 0
            """,
            now: Date(timeIntervalSince1970: 1_000)
        )
    }

}
