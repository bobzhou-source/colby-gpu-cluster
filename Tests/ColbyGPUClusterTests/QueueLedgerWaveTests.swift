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
                     state: used == 0 ? "IDLE" : used == 4 ? "ALLOCATED" : "MIXED",
                     status: used == 0 ? .idle : used == 4 ? .busy : .partial, stateLabel: "fixture", jobs: jobs)
    }

    private func pending(_ id: String, count: Int = 1, type: String? = nil, hosts: Set<String>? = nil,
                         reason: String = "Resources", age: Double = 20, user: String = "peer") -> PendingJob {
        .init(id: id, user: user, name: "fixture", reason: reason, limitSeconds: nil, gpuRequests: [.init(type: type, count: count)],
              reqNodes: hosts, submittedAt: now - age)
    }

    func testSkybridgeRequiresOpposingFacadesAndClearsItsEntireWidth() throws {
        typealias Span = CityVoxelBuildings.Skybridge
        func dock(_ x: CGFloat, _ y: CGFloat, _ h: CGFloat = 9) -> Span.Dock {
            .init(box: .init(x: x, y: y, w: 4, d: 4, z1: h), eave: h) }
        let a = dock(0, 0), b = dock(18, 1, 7), cross = dock(8, 1), alternate = dock(0, 12), south = dock(2, 20)
        XCTAssertNil(Span.route(from: [a], to: [dock(18, 3)], past: []))
        XCTAssertNil(Span.route(from: [a], to: [b], past: [cross.box]))
        XCTAssertNil(Span.route(from: [a], to: [b], past: [dock(8, -2).box]), "The centerline clears but the cornice does not")
        XCTAssertNil(Span.route(from: [b], to: [a], past: [dock(8, 1, 2).box]), "Don't fly over a low roof either")
        XCTAssertNil(Span.route(from: [a], to: [dock(0, 90)], past: []))
        let bridge = try XCTUnwrap(Span.route(from: [b], to: [a], past: [a.box, b.box, dock(8, 7).box]))
        XCTAssertEqual(bridge.start.x, a.box.maxX)
        XCTAssertEqual(bridge.end.x, b.box.minX)
        XCTAssertEqual(bridge.start.y, bridge.end.y)
        XCTAssertEqual(bridge.start.z, bridge.end.z)
        XCTAssertEqual(bridge.bounds.maxZ, b.eave - CityScale.world(18), accuracy: 1e-8)
        XCTAssertEqual(bridge.section(0, of: 2).end, bridge.section(1, of: 2).start)
        let other = try XCTUnwrap(Span.route(from: [a, alternate], to: [b, south], past: [cross.box]))
        XCTAssertEqual(other.start.y, alternate.box.maxY)
        XCTAssertEqual(other.end.y, south.box.minY)
        XCTAssertEqual(other.start.x, other.end.x)
    }

    func testSkybridgeCapClearsBothEavesAndDocksIntoTheSetbackFacade() throws {
        typealias Span = CityVoxelBuildings.Skybridge
        let tiers: [Tier] = [.init(f0: 0, f1: 0.58, inset: 0), .init(f0: 0.58, f1: 1, inset: 0.5)]
        func dock(_ x: CGFloat, height: CGFloat) -> Span.Dock {
            let spec = BuildingSpec(ox: 0, oy: 0, bw: 3.5, bd: 3.5, h: height, crackSeed: false, facade: cityRGB(0x95897A), tiers: tiers)
            let plot = CityPlot(node: node("n1", "H200"), gpuIndex: 1, gpuCount: 1, x: x, y: 0, w: 3.5, d: 3.5,
                               mode: .lit, buildings: [spec], hasCrane: false)
            let design = CityVoxelBuildings.Design(plot: plot, building: spec, slot: 0, construction: false)
            return .init(box: .init(x: x, y: 0, w: 3.5, d: 3.5, z1: height + 3),
                         eave: CityScale.world(design.wing.z - 4), design: design, tiers: tiers)
        }
        let tall = dock(0, height: 12), short = dock(18, height: 8)
        let bridge = try XCTUnwrap(Span.route(from: [short], to: [tall], past: [tall.box, short.box]))
        let from = CGPoint(x: bridge.start.x, y: bridge.start.y)
        let cap = bridge.stack(front: true, light: .night).worldBox(at: from, z: bridge.start.z).maxZ
        let terraceEave = CityScale.world(CityScale.plotSlabHeightTexels + CityScale.texels(12 * 0.58) - 4)
        XCTAssertEqual(cap, terraceEave - CityScale.world(18), accuracy: 1e-8)
        XCTAssertLessThan(cap, short.eave)
        XCTAssertEqual(cap, bridge.bounds.maxZ, accuracy: 1e-8)
        XCTAssertEqual(bridge.start.x, tall.box.maxX)
        let upper = try XCTUnwrap(short.design).tier(inset: 0.5, z: 0)
        XCTAssertEqual(bridge.end.x, short.box.minX + CityScale.world(upper.x), accuracy: 1e-8)
    }

    func testSharedStopCountsUniquePendingRowsWithoutAssigningThemToHosts() throws {
        let row = pending("tier", type: "H200"), generic = pending("generic")
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200"), node("n16", "H200")],
                                       pending: [row, generic, row])
        let city = CityScape.build(snapshot: snapshot), queue = QueueLedger(snapshot: snapshot, scape: city, date: now)
        XCTAssertEqual(queue.gpu.map(\.job.id), [row.id, generic.id])
        for plot in city.plots {
            XCTAssertEqual(queue.stagingDepth(plot.id), 0)
            let notice = try XCTUnwrap(queue.sharedStop(for: plot))
            XCTAssertEqual(notice.rows, 2)
            XCTAssertEqual(notice.typed, 1)
            XCTAssertEqual(notice.generic, 1)
        }
    }

    func testOnlyRequiredDestinationsUseLocalQueuePositions() throws {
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
        XCTAssertEqual(ledger.highway.map(\.job.id), ["typed", "wild", "a100"])
        XCTAssertNil(ledger.entries["typed"]?.primaryHost)
        XCTAssertNil(ledger.entries["a100"]?.primaryHost)
        XCTAssertEqual(ledger.entries["mine"]?.position, 2)
        XCTAssertEqual(ledger.entries["old"]?.wait(at: now), .locked)
        XCTAssertEqual(ledger.entries["heavy"]?.wait(at: now), .boarding)
        XCTAssertEqual(ledger.entries["typed"]?.wait(at: now), .moderate)
        XCTAssertEqual(ledger.entries["held"]?.wait(at: now), .held)

        var vehicles = CityVehicleSystem()
        vehicles.setQueue(ledger.gpu, own: owner, at: now, reduceMotion: true)
        let paths = CitySceneStaticPaths(scape: scape)
        let frame = vehicles.frame(scape: scape, graph: paths.pathGraph, placement: paths.placement, date: now,
                                   reduceMotion: true, riverTempo: 1, telemetry: .init(plots: [:], links: [], queue: [:], nextLeaseExpiry: nil, ledger: ledger))
        let convoy = try XCTUnwrap(frame.queue.first { $0.pendingJobID == "heavy" }), tandem = try XCTUnwrap(frame.queue.first { $0.pendingJobID == "typed" })
        let mine = try XCTUnwrap(frame.queue.first { $0.pendingJobID == "mine" })
        XCTAssertEqual(convoy.staging?.trailers, 2)
        XCTAssertEqual(tandem.staging?.trailers, 1)
        XCTAssertTrue(try XCTUnwrap(convoy.staging?.imminent))
        XCTAssertTrue(try XCTUnwrap(mine.staging?.own))
        XCTAssertEqual(mine.staging?.position, 2)
        XCTAssertNotEqual(mine.x, CityVehicleSystem.queueHead.x)
        XCTAssertFalse(convoy.groundFootprint.intersects(tandem.groundFootprint))
    }

    func testTierQueueStaysSharedButCanHandOffOnEither() throws {
        func running(_ host: String, remaining: Int) -> ClusterJob {
            .init(id: host, user: "peer", name: "run", state: "RUNNING", elapsedSeconds: 100, limitSeconds: 1_900,
                  remainingSeconds: remaining, nodeList: host, reason: "", gpuRequests: [.init(type: "H200", count: 4)])
        }
        let pending = (0..<4).map { self.pending("tier-\($0)", type: "H200", age: 8_000) }
        for (left, right, expected) in [(1_800, 900, "n16"), (900, 1_800, "n15"), (900, 900, "n15")] {
            let snapshot = ClusterSnapshot(generatedAt: now, nodes: [
                node("n16", "H200", used: 4, jobs: [running("n16", remaining: right)]),
                node("n15", "H200", used: 4, jobs: [running("n15", remaining: left)]),
                node("n17", "A100"),
            ], pending: pending)
            let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape)
            let ledger = QueueLedger(snapshot: snapshot, scape: scape, date: now)
            let primary = try XCTUnwrap(scape.allocations.plotIDsByHost[expected]?.first)
            XCTAssertEqual(ledger.highway.map(\.job.id), pending.map(\.id))
            XCTAssertTrue(ledger.gpu.allSatisfy { $0.primaryHost == nil && $0.primaryPlotID == nil })
            XCTAssertEqual(ledger.stagingDepth(primary), 0)
            XCTAssertEqual(ledger.gpu.map(\.position), [0, 1, 2, 3])
            for site in scape.plots where site.node.name != "n17" {
                XCTAssertEqual(ledger.depth(site.id), 4)
                XCTAssertTrue(ledger.hasHandoffCandidate(site.id))
                XCTAssertTrue(ledger.handoff(site.id))
                if site.id != primary { XCTAssertEqual(ledger.stagingDepth(site.id), 0) }
            }
            for destination in ["n15", "n16"] {
                var vehicles = CityVehicleSystem()
                vehicles.setQueue(ledger.gpu, own: owner, at: now, reduceMotion: true)
                let staged = vehicles.frame(scape: scape, graph: paths.pathGraph, placement: paths.placement, date: now, reduceMotion: true, riverTempo: 1)
                let ready = try XCTUnwrap(staged.queue.first)
                XCTAssertNil(ready.staging?.plotID)
                XCTAssertEqual(ready.staging?.wait, .locked)
                XCTAssertFalse(ready.queueLights(night: false, at: now, still: true).headlights)
                let job = ClusterJob(id: pending[0].id, user: "peer", name: "run", state: "RUNNING", elapsedSeconds: 0, limitSeconds: 1_900,
                                     remainingSeconds: 1_900, nodeList: destination, reason: "", gpuRequests: [.init(type: "H200", count: 1)])
                let after = ClusterSnapshot(generatedAt: now + 1, nodes: [node(destination, "H200", used: 1, jobs: [job])], pending: [])
                let live = CityScape.build(snapshot: after)
                let site = try XCTUnwrap(live.allocations.primaryPlotID(for: job.id))
                let event = ClusterWorldEvent.jobStarted(job: job, plotIDs: [site], fromQueue: true, isOwn: false)
                XCTAssertEqual(vehicles.promoteQueuedCars(for: [event], scape: live, at: now + 1, reduceMotion: true)[site]?[job.id]?.id, ready.id)
            }
        }
    }

    func testForecastBoardingSupersedesLongWaitAtTheThirtyMinuteBoundaryButNotHolds() throws {
        var ready = pending("ready", hosts: ["n15"], reason: "BeginTime", age: 8_000)
        ready.startEstimate = now + 1_801
        var held = pending("held", hosts: ["n16"], reason: "JobHeldUser", age: 8_000)
        held.startEstimate = now + 300
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200"), node("n16", "A100")], pending: [ready, held])
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape)
        let before = QueueLedger(snapshot: snapshot, scape: scape, date: now)
        let after = QueueLedger(snapshot: snapshot, scape: scape, date: now + 1)
        XCTAssertEqual(before.entries[ready.id]?.wait(at: now), .locked)
        XCTAssertEqual(before.nextBoundary, now + 1)
        XCTAssertEqual(after.entries[ready.id]?.wait(at: now + 1), .boarding)
        XCTAssertEqual(after.entries[held.id]?.wait(at: now + 1), .held)
        let holdPlot = try XCTUnwrap(after.entries[held.id]?.primaryPlotID)
        XCTAssertFalse(after.hasHandoffCandidate(holdPlot))
        var vehicles = CityVehicleSystem()
        vehicles.setQueue(after.gpu, at: now + 1, reduceMotion: true)
        let car = try XCTUnwrap(vehicles.frame(scape: scape, graph: paths.pathGraph, placement: paths.placement, date: now + 1, reduceMotion: true, riverTempo: 1)
            .queue.first { $0.pendingJobID == ready.id })
        XCTAssertEqual(car.staging?.imminent, true)
        XCTAssertTrue(car.queueLights(night: false, at: now + 1, still: true).headlights)
    }

    func testExactTargetReadoutInNodeHoverAndQueueHUDOnlyWhenPartiallyFree() throws {
        let expected = "1 queued (4g) · waiting for full node (2/4 free)"
        for used in [2, 4, 0] {
            let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200", used: used), node("n16", "H200")],
                                           pending: [pending("head", count: 4, hosts: ["n15"])])
            let city = CityScape.build(snapshot: snapshot), world = CityWorldSimulation()
            let target = try XCTUnwrap(city.plots.first { $0.node.name == "n15" })
            let other = try XCTUnwrap(city.plots.first { $0.node.name == "n16" })
            world.reconcile(scape: city, date: now, reduceMotion: true, observation: .init(snapshot: snapshot, telemetry: .empty))
            let frame = world.frame(scape: city, staticPaths: .init(scape: city), date: now, band: .city, reduceMotion: true)
            let ledger = frame.directives.telemetry.ledger
            let tooltip = try XCTUnwrap(CityWhyText.text(for: .plot(target.id), frame: frame, scape: city, band: .city))
            let queueHUD = QueueLedger.fullNodeBlockers(snapshot: snapshot, gpu: snapshot.gpuPending)
            XCTAssertEqual(ledger.depth(target.id), 1)
            XCTAssertNil(ledger.fullNodeBlocker(for: other))
            if used == 2 {
                XCTAssertEqual(ledger.fullNodeBlocker(for: target)?.text, expected)
                XCTAssertEqual(queueHUD.map(\.text), [expected])
                XCTAssertTrue(tooltip.contains("Queue · 1 (4g)"), tooltip)
                XCTAssertTrue(tooltip.contains("2/4 GPUs"), tooltip)
            } else {
                XCTAssertNil(ledger.fullNodeBlocker(for: target))
                XCTAssertTrue(queueHUD.isEmpty)
                XCTAssertFalse(tooltip.contains("waiting for full node"), tooltip)
                XCTAssertTrue(tooltip.contains("Queue · 1"), tooltip)
                XCTAssertFalse(tooltip.contains("(4g)"), tooltip)
            }
        }
    }

    func testTierBlockerUsesItsHeadAndDoesNotClaimOtherEligibleCapacity() {
        let jobs = [pending("other-tier", type: "A100"), pending("large", count: 4, type: "H200"), pending("small", type: "H200")]
        var snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200", used: 2), node("n17", "A100")], pending: jobs)
        func labels() -> [String] { QueueLedger.fullNodeBlockers(snapshot: snapshot, gpu: snapshot.gpuPending).map(\.text) }
        XCTAssertEqual(labels(), ["2 queued (4g) · waiting for full node (2/4 free)"])
        snapshot.nodes.append(node("n18", "H200"))
        XCTAssertTrue(labels().isEmpty, "Another H200 node can already fit the tier request")
        snapshot.nodes.removeLast()
        snapshot.pending = [jobs[0], jobs[2], jobs[1]]
        XCTAssertTrue(labels().isEmpty, "A large request behind a fitting head is not a head-of-line blocker")
    }

    func testExplicitHostBeatsForecastAndForecastBeatsTierInference() throws {
        var req = pending("req", type: "NVIDIA RTX PRO 6000", hosts: ["n16"])
        req.schedNodes = ["n15"]
        var scheduled = pending("forecast", type: "H200")
        scheduled.schedNodes = ["n15", "n18"]
        scheduled.requestedNodes = 2
        let pendingUnknown = pending("unknown", hosts: ["no-inventory"])
        var planned = node("n19", "H200")
        planned.schedulerState = "IDLE-"
        let drained = ClusterNode(name: "n20", gres: planned.gres, state: "DRAIN", status: .drain, stateLabel: "fixture", jobs: [])
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200"), node("n16", "RTX_PRO_6000"), node("n18", "H200"), planned, drained],
                                       pending: [req, scheduled, pendingUnknown, pending("planned", hosts: ["n19"]),
                                                 pending("drained", hosts: ["n20"]), pending("wrong-tier", type: "A100", hosts: ["n15"]),
                                                 pending("too-large", count: 5, type: "H200")])
        let scape = CityScape.build(snapshot: snapshot), ledger = QueueLedger(snapshot: snapshot, scape: scape, date: now)
        XCTAssertEqual(ledger.entries["req"]?.primaryHost, "n16")
        let n18 = try XCTUnwrap(scape.allocations.plotIDsByHost["n18"]?.first)
        XCTAssertEqual(ledger.depth(n18), 1)
        XCTAssertNil(ledger.entries["forecast"]?.primaryHost)
        XCTAssertNil(ledger.entries["forecast"]?.primaryPlotID)
        for id in ["unknown", "planned", "drained", "wrong-tier", "too-large"] {
            XCTAssertEqual(ledger.entries[id]?.plotIDs, [], id)
        }
        XCTAssertEqual(ledger.highway.map(\.job.id), ["forecast", "unknown", "planned", "drained", "wrong-tier", "too-large"])
    }

    func testCPUQueueUsesBothMatchingIslandsAndCapsPhysicalBoatsAtThree() throws {
        func island(_ host: String, partition: String, total: Int, remaining: Int) -> ClusterNode {
            let job = ClusterJob(id: host, user: "peer", name: "busy", state: "RUNNING", elapsedSeconds: 2, limitSeconds: 400,
                                 remainingSeconds: remaining, nodeList: host, reason: "", partition: partition, cpus: total)
            return .init(name: host, gres: [], state: "ALLOCATED", status: .busy, stateLabel: "fixture", jobs: [job],
                         cpu: .init(total: total, allocated: total), kind: .cpu, partitions: [partition])
        }
        let waiting: [PendingJob] = (0..<300).map { i in
            .init(id: "cpu-\(i)", user: "qzhou29", name: "fixture", reason: "Resources", limitSeconds: nil, partition: "normal", cpus: 16, submittedAt: now)
        }
        let islands = [island("c1", partition: "normal", total: 64, remaining: 3_600),
                       island("c2", partition: "normal", total: 64, remaining: 100),
                       island("c3", partition: "large", total: 64, remaining: 20),
                       island("c4", partition: "normal", total: 8, remaining: 30)]
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200")], pending: [], cpuNodes: islands, cpuPending: waiting)
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape)
        let eligible = try ["c1", "c2"].map { try XCTUnwrap(scape.allocations.plotIDsByHost[$0]?.first) }
        let primary = eligible[1], alternate = eligible[0]
        let ledger = QueueLedger(snapshot: snapshot, scape: scape, date: now)
        XCTAssertEqual(ledger.gpu.count, 0)
        XCTAssertEqual(ledger.cpu.count, 300)
        XCTAssertEqual(eligible.map(ledger.depth), [300, 300])
        XCTAssertTrue(eligible.allSatisfy(ledger.hasHandoffCandidate))
        XCTAssertTrue(ledger.handoff(primary))
        XCTAssertFalse(ledger.handoff(alternate))
        XCTAssertEqual(ledger.entries[waiting[0].id]?.plotIDs, [primary, alternate])
        XCTAssertEqual(ledger.stagingDepth(alternate), 0)
        XCTAssertEqual(ledger.stagingDepth(primary), 0)
        let boats = ledger.moorings(canyon: paths.canyon, time: 0, identity: owner)
        XCTAssertEqual(boats.count, 3)
        XCTAssertTrue(boats.allSatisfy { $0.entry.primaryPlotID == nil })
        XCTAssertEqual(boats.map(\.entry.position), [0, 1, 2])
        XCTAssertEqual(Set(boats.map { CityFootKey($0.foot.cityFoot) }).count, 3)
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
        XCTAssertNil(upcoming.entries["multi"]?.primaryHost)
        XCTAssertEqual(upcoming.entries["next"]?.position, 0)
        XCTAssertEqual(upcoming.depth(a), 1)
        XCTAssertEqual(upcoming.depth(b), 2)
        XCTAssertEqual(upcoming.reservations[a]?.phase, .upcoming)
        XCTAssertFalse(upcoming.reserved(a))
        XCTAssertEqual(simulation.nextWorldBoundary, start)
        func frame(_ at: Date) -> WorldSnapshot {
            simulation.frame(scape: scape, staticPaths: paths, date: at, band: .street, reduceMotion: true).directives.world
        }
        XCTAssertNil(frame(start - 0.25).containments[a])
        let active = stage(start)
        XCTAssertTrue(active.reserved(c))
        XCTAssertTrue(active.fortified(c))
        XCTAssertTrue(active.fortified(a) && active.fortified(b))
        _ = frame(start)
        let holding = frame(start + 1)
        XCTAssertEqual(holding.phase(a), .lockdown)
        let plan = try XCTUnwrap(holding.containments[a]?.blueprint)
        XCTAssertFalse(plan.isEmpty)
        XCTAssertTrue(plan.allSatisfy { holding.field.sealed[$0] == 0 })
        let roadCells = plan.filter { holding.field.flags[$0] & WorldField.road != 0 }
        XCTAssertFalse(roadCells.isEmpty, "the class cordon must cross a road")
        // A single 30-minute gap is a wake and coalesces to eight ticks, skipping the crew's approach.
        // Drive the live cordon build at the fixed cadence before checking the reservation's end boundary.
        let beforeEnd = reservation.end - WorldClock.dt
        var observed = start + 1, building = holding
        while observed < beforeEnd && !roadCells.contains(where: { building.field.sealed[$0] > 0 }) {
            observed += WorldClock.dt
            building = frame(observed)
        }
        let stillReserved = observed == beforeEnd ? building : frame(beforeEnd)
        XCTAssertEqual(stillReserved.phase(a), .lockdown)
        let wall = try XCTUnwrap(roadCells.first { stillReserved.field.sealed[$0] > 0 },
                                 "utility crews must seal a road cell before the reservation ends")
        let point = holding.field.center(wall)
        XCTAssertFalse(holding.field.closures.blocks(point, point))
        XCTAssertNotEqual(stillReserved.field.flags[wall] & WorldField.barrier, 0)
        XCTAssertTrue(stillReserved.field.blocksDriving(wall))
        XCTAssertTrue(stillReserved.field.closures.blocks(point, point))
        let road = try XCTUnwrap(simulation.roadCondition(scape: scape, staticPaths: paths))
        XCTAssertTrue(road.closures.blocks(point, point))

        let ended = stage(reservation.end)
        XCTAssertFalse(ended.reserved(a))
        XCTAssertTrue(ended.reserved(c))
        let releasing = frame(reservation.end + WorldClock.dt)
        XCTAssertEqual(releasing.phase(a), .cleared)
        XCTAssertTrue(releasing.log.events.contains(.containment(a, .cleared)))
        // A worker can already remove this wall on the first release tick. Traffic
        // must follow the remaining physical seal, not the reservation phase.
        XCTAssertEqual(releasing.field.closures.blocks(point, point), releasing.field.sealed[wall] > 0)
        // Let the removal crew work through the teardown rather than skipping it on a wake.
        _ = frame(reservation.end + 100)
        _ = frame(reservation.end + 200)
        let released = frame(reservation.end + 300)
        XCTAssertEqual(Set(released.containments.keys), Set(holding.containments.keys.filter(ended.fortified)))
        for (id, zone) in holding.containments where !ended.fortified(id) {
            XCTAssertTrue(zone.blueprint.allSatisfy { released.field.sealed[$0] == 0 && released.field.barrierRefs[$0] == nil }, id)
        }
        XCTAssertNil(released.phase(a))
        XCTAssertFalse(released.field.closures.blocks(point, point))
        XCTAssertEqual(released.phase(c), .lockdown)
    }
}
