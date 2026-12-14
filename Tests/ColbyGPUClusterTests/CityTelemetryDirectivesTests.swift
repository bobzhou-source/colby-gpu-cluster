import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityTelemetryDirectivesTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_700_000_000)
    private let identity = ClusterIdentity(clusterUsername: "qzhou29", localUsername: "test-user")

    func testSlotThresholdsClearOnStaleWithoutTaintingUnmeasuredNodes() throws {
        let snapshot = ClusterSnapshot(generatedAt: date, nodes: [
            node("n1", count: 4, used: 3), node("n2", count: 1, used: 1),
        ], pending: [])
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let telemetry = GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [
            device(0, util: 2, memory: 59, watts: 80), device(1, util: 10, memory: 60, watts: 120),
            device(2, util: 4, memory: 90, watts: 160), device(3, util: 0, memory: 99, watts: 40),
        ])])
        let world = CityWorldSimulation()
        let observation = WorldObservation(snapshot: snapshot, telemetry: telemetry)
        world.reconcile(scape: scape, date: date, reduceMotion: true, identity: identity, observation: observation)
        func frame(at time: Date) -> CityFrameState {
            world.frame(scape: scape, staticPaths: paths, date: time, band: .city, reduceMotion: true)
        }
        let fresh = frame(at: date)
        let slots = scape.plots.filter { $0.node.name == "n1" }.sorted { $0.gpuIndex < $1.gpuIndex }
        let readings = try slots.map { try XCTUnwrap(fresh.directives.telemetry[$0.id]) }
        XCTAssertEqual(readings.map(\.vramBand), [.normal, .warm, .critical, .critical])
        XCTAssertEqual(readings.map(\.isStalled), [false, false, false, false])
        XCTAssertEqual(readings.map(\.powerWattsPerDevice), [80, 120, 160, 40])
        let tooltip = try XCTUnwrap(CityWhyText.text(for: .plot(slots[2].id), frame: fresh, scape: scape, band: .city))
        for part in ["90% VRAM", "OOM risk", "160 W/GPU", "Host only"] { XCTAssertTrue(tooltip.contains(part), tooltip) }
        XCTAssertFalse(tooltip.contains("Stalled"))
        let vacant = try XCTUnwrap(CityWhyText.text(for: .plot(slots[3].id), frame: fresh, scape: scape, band: .province))
        XCTAssertTrue(vacant.contains("Vacant"), vacant)
        XCTAssertFalse(vacant.contains("running"), vacant)
        XCTAssertTrue(vacant.contains("40 W/GPU"), vacant)

        let stale = frame(at: date.addingTimeInterval(GPUTelemetrySnapshot.freshWindow + 1))
        let previousSlot = try XCTUnwrap(stale.directives.telemetry[slots[2].id])
        XCTAssertTrue(previousSlot.isStale)
        XCTAssertFalse(previousSlot.isStalled)
        XCTAssertNil(previousSlot.vramFraction)
        XCTAssertNil(previousSlot.powerWattsPerDevice)
        let unmeasured = try XCTUnwrap(scape.plots.first { $0.node.name == "n2" })
        XCTAssertEqual(stale.directives.telemetry[unmeasured.id]?.isStale, false)
        let staleText = try XCTUnwrap(CityWhyText.text(for: .plot(slots[2].id), frame: stale, scape: scape, band: .city))
        XCTAssertTrue(staleText.contains("GPU telemetry stale"), staleText)
        XCTAssertFalse(staleText.contains("OOM risk"), staleText)
    }

    func testPowerFallbackUsesPhysicalDeviceCountRatherThanTotalOrLogicalSlots() throws {
        let snapshot = ClusterSnapshot(generatedAt: date, nodes: [node("n1", count: 4, used: 4)], pending: [])
        let scape = CityScape.build(snapshot: snapshot)
        let telemetry = GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [
            device(nil, util: 80, memory: 40, watts: 200), device(nil, util: 80, memory: 80, watts: 400),
        ])])
        let mood = ClusterMood.build(scape: scape, identity: identity, telemetry: telemetry, pendingGPU: 0, pendingCPU: 0, now: date)
        let signals = CityTelemetryDirectives.make(scape: scape, mood: mood, telemetry: telemetry, date: date,
                                                  observation: WorldObservation(snapshot: snapshot), identity: identity)
        XCTAssertEqual(Set(signals.plots.values.compactMap(\.powerWattsPerDevice)), [300])
        XCTAssertTrue(signals.plots.values.allSatisfy(\.isHostReading))
        let lure = try XCTUnwrap(CityWorldDirector.KaijuLure.hottest(in: scape, mood: mood,
            vitals: ClusterVitals.build(scape: scape, pendingCount: 0)))
        XCTAssertEqual(lure.dorsalCharge, 0.65 * 0.80 + 0.35 * 0.75, accuracy: 0.0001)
    }

    func testDistributedQueueAndTierSignalsFollowTheirOwnSchedulerTargets() throws {
        let shared = running("42", user: "qzhou29", hosts: "n[1-2]", remaining: 1_799)
        let boundary = running("43", user: "peer", hosts: "n3", remaining: 1_800)
        let pending = [
            PendingJob(id: "dep", user: "peer", name: "eval", reason: "Dependency", limitSeconds: nil,
                       dependency: "afterok:42(unfulfilled)?afterany:999"),
            PendingJob(id: "bare", user: "qzhou29", name: "unknown parent", reason: "Dependency", limitSeconds: nil),
            PendingJob(id: "res", user: "peer", name: "reserved", reason: "Reservation", limitSeconds: nil,
                       reservation: "workshop"),
            PendingJob(id: "quota", user: "peer", name: "quota", reason: "AssocGrpGRES", limitSeconds: nil),
            PendingJob(id: "partition", user: "peer", name: "partition", reason: "PartitionDown", limitSeconds: nil),
            PendingJob(id: "plain", user: "peer", name: "resources", reason: "Resources", limitSeconds: nil),
            PendingJob(id: "clock", user: "peer", name: "later", reason: "(BeginTime)", limitSeconds: nil,
                       nodeList: "n4", startEstimate: date.addingTimeInterval(600)),
        ]
        let cpuPending = PendingJob(id: "cpu", user: "peer", name: "unavailable", reason: "ReqNodeNotAvail, UnavailableNodes:c1",
                                    limitSeconds: nil, partition: "normal")
        let snapshot = ClusterSnapshot(generatedAt: date, nodes: [
            node("n1", count: 2, used: 2, jobs: [shared]), node("n2", count: 1, used: 1, jobs: [shared]),
            node("n3", profile: "a100", count: 1, used: 1, jobs: [boundary]),
            node("n4", count: 1, used: 0),
        ], pending: pending, cpuPending: [cpuPending], reservationNodes: ["workshop": ["n3"]])
        var h200 = RouterCandidate(gpuProfile: "h200")
        h200.releaseSeconds = 1_200
        h200.quotaThrottled = true
        h200.quotaReason = "Test quota"
        let observation = WorldObservation(snapshot: snapshot, router: RouterState(estimate: RouterEstimate(candidates: [h200])))
        let scape = CityScape.build(snapshot: snapshot)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true, identity: identity, observation: observation)
        let frame = world.frame(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape), date: date,
                                band: .city, reduceMotion: true)
        let signals = frame.directives.telemetry
        func plotID(_ host: String) throws -> String { try XCTUnwrap(scape.plots.first { $0.node.name == host }?.id) }
        let first = try plotID("n1"), second = try plotID("n2"), reserved = try plotID("n3"), open = try plotID("n4")
        XCTAssertEqual(signals.links, [.init(jobID: "42", sourcePlotID: first, destinationPlotID: second)])
        XCTAssertEqual(signals.queue["dep"]?.kind, .dependency)
        XCTAssertEqual(signals.queue["dep"]?.targetPlotIDs, [first, second])
        XCTAssertEqual(signals.queue["bare"]?.targetPlotIDs, [])
        XCTAssertEqual(signals.queue["res"]?.kind, .reservation)
        XCTAssertEqual(signals.queue["res"]?.targetPlotIDs, [reserved])
        XCTAssertEqual(signals.queue["quota"]?.isQuota, true)
        XCTAssertEqual(signals.queue["partition"]?.isQuota, false)
        XCTAssertEqual(signals.queue["cpu"]?.kind, .blocked)
        XCTAssertNil(signals.queue["plain"])
        XCTAssertEqual(signals.queue["clock"]?.kind, .reservation)
        XCTAssertEqual(signals.queue["clock"]?.targetPlotIDs, [open])
        XCTAssertEqual(signals.queue["clock"]?.startEstimate, date.addingTimeInterval(600))
        XCTAssertEqual(signals[first]?.freeingSoonSeconds, 1_799)
        XCTAssertEqual(signals[first]?.isOwn, true)
        XCTAssertNil(signals[reserved]?.freeingSoonSeconds)
        XCTAssertNil(signals[open]?.freeingSoonSeconds)
        XCTAssertEqual(signals[open]?.tierSoonestFreeSeconds, 1_799)
        XCTAssertEqual(signals[open]?.routerQuotaReason, "Test quota")
        XCTAssertEqual(signals[open]?.routerReleaseSeconds, 1_200)
        XCTAssertEqual(signals[reserved]?.tierSoonestFreeSeconds, 1_800)
        XCTAssertNil(signals[reserved]?.routerQuotaReason)
        XCTAssertNil(signals[reserved]?.routerReleaseSeconds)
        let text = try XCTUnwrap(CityWhyText.text(for: .queuedCar("commuter-dep"), frame: frame, scape: scape, band: .city))
        XCTAssertTrue(text.contains("Dependency · n1, n2"), text)
    }

    func testLeaseRegistryAndBoardExposeDistinctFactsAndSuppressStaleRows() throws {
        let registry = try JSONDecoder().decode(HarnessLeaseStatus.self, from: Data("""
        {"leases":[{"lease_id":"a","profile":"h200","current_node":"n1","job_label":"Gradient sweep","expires_at":"2023-11-14T22:13:40Z"},
                   {"lease_id":"b","profile":"h200","current_node":"n2","job_label":"Old work"}],
         "stale_lease_ids":["b"]}
        """.utf8))
        let board = try JSONDecoder().decode(BoardBrief.self, from: Data("""
        {"gpus":[{"lease_id":"a","owner":"qzhou29","board_meta":{"purpose":"Calibration"}},
                 {"lease_id":"b","owner":"qzhou29","board_meta":{"purpose":"Already gone"}}]}
        """.utf8))
        let snapshot = ClusterSnapshot(generatedAt: date, nodes: [node("n1", used: 1), node("n2", used: 1)], pending: [])
        let scape = CityScape.build(snapshot: snapshot)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true, identity: identity,
                        observation: WorldObservation(snapshot: snapshot, harness: registry, board: board))
        let frame = world.frame(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape), date: date,
                                band: .city, reduceMotion: true)
        let first = try XCTUnwrap(scape.plots.first { $0.node.name == "n1" })
        let second = try XCTUnwrap(scape.plots.first { $0.node.name == "n2" })
        XCTAssertEqual(frame.directives.telemetry[first.id]?.isOwn, true)
        XCTAssertEqual(frame.directives.telemetry[second.id]?.isOwn, false)
        XCTAssertEqual(frame.directives.telemetry[second.id]?.leases, [])
        let tooltip = try XCTUnwrap(CityWhyText.text(for: .plot(first.id), frame: frame, scape: scape, band: .city))
        for part in ["Gradient sweep", "Calibration", "qzhou29"] { XCTAssertTrue(tooltip.contains(part), tooltip) }
        let expired = world.frame(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape),
                                  date: date.addingTimeInterval(20), band: .city, reduceMotion: true)
        XCTAssertEqual(expired.directives.telemetry[first.id]?.leases, [])
        XCTAssertEqual(expired.directives.telemetry[first.id]?.isOwn, false)
    }

    func testRainGroundsPacketArcsWithoutLosingDistributedJobData() {
        let job = running("42", user: "qzhou29", hosts: "n[1-2]", remaining: 1_799)
        let snapshot = ClusterSnapshot(generatedAt: date, nodes: [
            node("n1", used: 1, jobs: [job]), node("n2", used: 1, jobs: [job])
        ], pending: [])
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true, identity: identity,
                        observation: WorldObservation(snapshot: snapshot))
        let size = CGSize(width: 960, height: 720)
        let camera = CityCamera.fitting(worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: paths),
                                        in: size, margin: 24, labelInset: 20)
        let plan = CityRenderPlan(scape: scape, staticPaths: paths, camera: camera, size: size, band: .city)
        let sample = CityPalette.sample(t: 0.5)
        let stages = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, CityDensity.stageCount) })
        var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true,
                                    densityStages: stages, renderStyle: .voxel)
        for tier in [WeatherTier.active, .surge, .storm] {
            let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: true,
                                    moodOverride: world.mood.withWeatherTier(tier), sample: sample)
            XCTAssertEqual(frame.directives.telemetry.links.map(\.jobID), ["42"])
            renderer.voxelFrame = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0,
                                                 cameraScale: camera.scale, interacting: false)
            var queue = CityLiveQueue()
            renderer.enqueueTelemetry(queue: &queue, plan: plan, frame: frame, sample: sample, band: .city, date: date)
            let arcs = queue.sortedItems().filter { $0.id.hasPrefix("telemetry-link-") }
            XCTAssertEqual(arcs.count, tier == .active ? 1 : 0, "\(tier)")
        }
    }

    private func node(_ name: String, profile: String = "h200", count: Int = 1, used: Int,
                      jobs: [ClusterJob] = []) -> ClusterNode {
        let status: NodeStatus = used == 0 ? .idle : used == count ? .busy : .partial
        return ClusterNode(name: name, gres: [.init(gpuType: profile.uppercased(), profile: profile, vramGB: 80,
                                                   count: count, used: used)],
                           state: status.rawValue, status: status, stateLabel: status.rawValue, jobs: jobs)
    }

    private func running(_ id: String, user: String, hosts: String, remaining: Int) -> ClusterJob {
        ClusterJob(id: id, user: user, name: "distributed", state: "RUNNING", elapsedSeconds: 3_600,
                   limitSeconds: 3_600 + remaining, remainingSeconds: remaining, nodeList: hosts, reason: "")
    }

    private func device(_ index: Int?, util: Double?, memory: Double, watts: Double) -> GPUDeviceTelemetry {
        GPUDeviceTelemetry(index: index, name: "GPU", utilizationPercent: util, memoryUsedMiB: memory,
                           memoryTotalMiB: 100, powerDrawWatts: watts, temperatureCelsius: 65)
    }
}
