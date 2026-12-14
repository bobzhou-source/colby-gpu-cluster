import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class QueueLedgerWaveTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let owner = ClusterIdentity(clusterUsername: "qzhou29", localUsername: "test")

    private func node(_ name: String, _ type: String, used: Int = 0, jobs: [ClusterJob] = []) -> ClusterNode {
        let hardware = GPUHardwareProfile.lookup(type)
        return .init(name: name, gres: [.init(gpuType: type, profile: hardware.profile, vramGB: hardware.vramGB, count: 4, used: used)],
                     state: used == 0 ? "IDLE" : "MIXED", status: used == 0 ? .idle : .partial, stateLabel: "fixture", jobs: jobs)
    }

    private func pending(_ id: String, count: Int = 1, type: String? = nil, hosts: Set<String>? = nil,
                         reason: String = "Resources", age: Double = 20, user: String = "peer") -> PendingJob {
        .init(id: id, user: user, name: "fixture", reason: reason, limitSeconds: nil, gpuRequests: [.init(type: type, count: count)],
              reqNodes: hosts, submittedAt: now - age)
    }

    func testPerNodeConvoyLeavesOtherTiersOpenAndPlacesOwnerFourth() throws {
        let running = ClusterJob(id: "active", user: "peer", name: "run", state: "RUNNING", elapsedSeconds: 200, limitSeconds: 2_000,
                                 remainingSeconds: 1_800, nodeList: "n15", reason: "", gpuRequests: [.init(type: "H200", count: 2)])
        let jobs = [pending("heavy", count: 4, hosts: ["n15"], age: 2_000), pending("typed", count: 2, type: "H200", age: 400),
                    pending("held", hosts: ["n15"], reason: "JobHeldUser"), pending("mine", hosts: ["n15"], user: "qzhou29"),
                    pending("wild"), pending("a100", type: "A100"), pending("old", hosts: ["n16"], age: 7_201)]
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200", used: 2, jobs: [running]), node("n16", "RTX_PRO_6000"),
                                      node("n17", "A100"), node("n18", "L40S")], pending: jobs)
        let scape = CityScape.build(snapshot: snapshot), ledger = QueueLedger(snapshot: snapshot, scape: scape, date: now)
        let n15 = try XCTUnwrap(scape.allocations.plotIDsByHost["n15"]), n18 = try XCTUnwrap(scape.allocations.plotIDsByHost["n18"]?.first)
        XCTAssertEqual(n15.map(ledger.depth), [4, 4, 4, 4])
        XCTAssertEqual(n15.count(where: ledger.handoff), 2)
        XCTAssertEqual(ledger.depth(n18), 0)
        XCTAssertFalse(ledger.hasHandoffCandidate(n18))
        XCTAssertEqual(ledger.highway.map(\.job.id), ["wild"])
        XCTAssertEqual(ledger.entries["typed"]?.primaryHost, "n15")
        XCTAssertEqual(ledger.entries["a100"]?.primaryHost, "n17")
        XCTAssertEqual(ledger.entries["mine"]?.position, 3)
        XCTAssertEqual(ledger.entries["old"]?.wait(at: now), .locked)
        XCTAssertEqual(ledger.entries["heavy"]?.wait(at: now), .starved)
        XCTAssertEqual(ledger.entries["typed"]?.wait(at: now), .moderate)
        XCTAssertEqual(ledger.entries["held"]?.wait(at: now), .held)

        var vehicles = CityVehicleSystem()
        vehicles.setQueue(ledger.gpu, own: owner, at: now, reduceMotion: true)
        let frame = vehicles.frame(scape: scape, placement: CitySceneStaticPaths(scape: scape).placement, date: now,
                                   reduceMotion: true, riverTempo: 1, telemetry: .init(plots: [:], links: [], queue: [:], nextLeaseExpiry: nil, ledger: ledger))
        let convoy = try XCTUnwrap(frame.queue.first { $0.pendingJobID == "heavy" }), tandem = try XCTUnwrap(frame.queue.first { $0.pendingJobID == "typed" })
        let mine = try XCTUnwrap(frame.queue.first { $0.pendingJobID == "mine" })
        XCTAssertEqual(convoy.staging?.trailers, 2)
        XCTAssertEqual(tandem.staging?.trailers, 1)
        XCTAssertTrue(try XCTUnwrap(convoy.staging?.imminent))
        XCTAssertTrue(try XCTUnwrap(mine.staging?.own))
        XCTAssertEqual(mine.staging?.position, 3)
        XCTAssertNotEqual(mine.x, CityVehicleSystem.queueHead.x)
        XCTAssertFalse(convoy.groundFootprint.intersects(tandem.groundFootprint))
    }

    func testExplicitHostBeatsForecastAndForecastBeatsTierInference() throws {
        var req = pending("req", type: "NVIDIA RTX PRO 6000", hosts: ["n16"])
        req.schedNodes = ["n15"]
        var scheduled = pending("forecast", type: "H200")
        scheduled.schedNodes = ["n15", "n18"]
        scheduled.requestedNodes = 2
        let pendingUnknown = pending("unknown", hosts: ["no-inventory"])
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200"), node("n16", "RTX_PRO_6000"), node("n18", "H200")],
                                       pending: [req, scheduled, pendingUnknown])
        let scape = CityScape.build(snapshot: snapshot), ledger = QueueLedger(snapshot: snapshot, scape: scape, date: now)
        XCTAssertEqual(ledger.entries["req"]?.primaryHost, "n16")
        let n18 = try XCTUnwrap(scape.allocations.plotIDsByHost["n18"]?.first)
        XCTAssertEqual(ledger.depth(n18), 1)
        XCTAssertEqual(ledger.entries["forecast"]?.perimeter.count, 2)
        XCTAssertTrue(ledger.entries["unknown"]?.plotIDs.isEmpty == true)
        XCTAssertTrue(ledger.highway.isEmpty)
    }

    func testCPUBoatsPreserveTheirPierAndFourDistinctQueueSlots() throws {
        let cpu = ClusterNode(name: "c1", gres: [], state: "IDLE", status: .idle, stateLabel: "fixture", jobs: [],
                              cpu: .init(total: 64, allocated: 0), kind: .cpu, partitions: ["normal"])
        let waiting: [PendingJob] = (0..<4).map { i in
            .init(id: "cpu-\(i)", user: "peer", name: "fixture", reason: "Resources", limitSeconds: nil, partition: "normal",
                  reqNodes: ["c1"], submittedAt: now)
        }
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200")], pending: [], cpuNodes: [cpu], cpuPending: waiting)
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape)
        let cpuPlot = try XCTUnwrap(scape.allocations.plotIDsByHost["c1"]?.first)
        let ledger = QueueLedger(snapshot: snapshot, scape: scape, date: now)
        XCTAssertEqual(ledger.gpuDepth, 0)
        XCTAssertEqual(ledger.cpuDepth, 4)
        XCTAssertEqual(ledger.depth(cpuPlot), 4)
        let boats = ledger.moorings(canyon: paths.canyon, time: 0, identity: owner)
        XCTAssertEqual(boats.map(\.entry.primaryPlotID), Array(repeating: cpuPlot, count: 4))
        XCTAssertEqual(boats.map(\.entry.position), [0, 1, 2, 3])
        XCTAssertEqual(Set(boats.map { CityFootKey($0.foot.cityFoot) }).count, 4)
    }

    func testReservationBoundariesAndClosureShareOneLedger() throws {
        let start = now + 3_600
        let reservation = ClusterReservation(name: "class", nodes: ["n15", "n16"], start: start, end: start + 1_800)
        let small = ClusterReservation(name: "short", nodes: ["n17"], start: start, end: start + 3_600)
        let jobs = [pending("multi", count: 2, hosts: ["n15", "n16"]), pending("next", hosts: ["n16"])]
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200"), node("n16", "H200"), node("n17", "A100")],
                                       pending: jobs, reservations: [reservation, small])
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape), simulation = CityWorldSimulation()
        let a = try XCTUnwrap(scape.allocations.plotIDsByHost["n15"]?.first), b = try XCTUnwrap(scape.allocations.plotIDsByHost["n16"]?.first)
        let c = try XCTUnwrap(scape.allocations.plotIDsByHost["n17"]?.first)
        func stage(_ date: Date) -> QueueLedger {
            simulation.reconcile(scape: scape, date: date, reduceMotion: true, observation: .init(snapshot: snapshot))
            return simulation.telemetryDirectives(scape: scape, telemetry: .empty, date: date).ledger
        }
        let upcoming = stage(now)
        XCTAssertEqual(upcoming.entries["multi"]?.size, .distributed)
        XCTAssertEqual(upcoming.entries["next"]?.position, 1)
        XCTAssertEqual(upcoming.depth(a), 1)
        XCTAssertEqual(upcoming.depth(b), 2)
        XCTAssertEqual(upcoming.reservations[a]?.phase, .upcoming)
        XCTAssertFalse(upcoming.reserved(a))
        XCTAssertEqual(simulation.nextWorldBoundary, start)
        XCTAssertTrue(simulation.roadCondition(scape: scape, staticPaths: paths)?.quarantine.isEmpty ?? true)

        let active = stage(start)
        XCTAssertTrue(active.reserved(c))
        XCTAssertFalse(active.fortified(c))
        XCTAssertTrue(active.fortified(a) && active.fortified(b))
        let road = try XCTUnwrap(simulation.roadCondition(scape: scape, staticPaths: paths))
        let patch = try XCTUnwrap(road.quarantine.first)
        XCTAssertTrue(road.closures.blocks(patch.cityCenter, patch.cityCenter))

        let ended = stage(reservation.end)
        XCTAssertFalse(ended.reserved(a))
        XCTAssertTrue(ended.reserved(c))
        XCTAssertTrue(simulation.roadCondition(scape: scape, staticPaths: paths)?.quarantine.isEmpty ?? true)
    }
}
