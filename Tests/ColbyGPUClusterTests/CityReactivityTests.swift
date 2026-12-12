import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityReactivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let identity = ClusterIdentity(clusterUsername: "alex", localUsername: "local-test")

    private func pending(_ id: String) -> PendingJob {
        PendingJob(id: id, user: "alex", name: "train", reason: "Resources", limitSeconds: 3600)
    }

    private func running(_ id: String, user: String = "someone", elapsed: Int = 60,
                         nodes: String = "n1") -> ClusterJob {
        ClusterJob(id: id, user: user, name: "train", state: "RUNNING", elapsedSeconds: elapsed,
                   limitSeconds: 3600, remainingSeconds: 3600 - elapsed, nodeList: nodes, reason: "")
    }

    private func node(_ name: String = "n1", jobs: [ClusterJob] = [], state: String? = nil,
                      status: NodeStatus? = nil, label: String? = nil) -> ClusterNode {
        let state = state ?? (jobs.isEmpty ? "idle" : "allocated")
        return ClusterNode(name: name,
                           gres: [GPUResource(gpuType: "H200", profile: "h200", vramGB: 141,
                                              count: 2, used: jobs.isEmpty ? 0 : 2)],
                           state: state, status: status ?? (jobs.isEmpty ? .idle : .busy),
                           stateLabel: label ?? state.capitalized, jobs: jobs)
    }

    private func observation(nodes: [ClusterNode], pending: [PendingJob] = [], cpu: [PendingJob] = [],
                             offset: TimeInterval = 0) -> WorldObservation {
        WorldObservation(snapshot: ClusterSnapshot(generatedAt: now.addingTimeInterval(offset), nodes: nodes,
                                                   pending: pending, cpuPending: cpu))
    }

    private func events(_ old: WorldObservation, _ next: WorldObservation,
                        from: WeatherTier = .calm, to: WeatherTier = .calm) -> [ClusterWorldEvent] {
        ClusterWorldEvent.diff(previous: old, current: next, previousTier: from, currentTier: to,
                               identity: identity, at: next.snapshot.generatedAt)
    }

    func testCPUAndGPUQueueEdgesAndMultiNodeStarts() {
        let baseline = observation(nodes: [node(), node("n2")])
        let queued = observation(nodes: [node(), node("n2")], pending: [pending("10")], cpu: [pending("11")], offset: 5)
        XCTAssertEqual(events(baseline, queued), [.jobQueued(job: pending("10")), .jobQueued(job: pending("11"))])
        XCTAssertTrue(events(queued, queued).isEmpty)

        let promoted = running("10", user: "alex", nodes: "n[1-2]")
        let immediate = running("12", nodes: "n2")
        let active = observation(nodes: [node(jobs: [promoted]), node("n2", jobs: [promoted, immediate])], offset: 10)
        let starts = events(queued, active).filter { if case .jobStarted = $0 { true } else { false } }
        XCTAssertEqual(starts, [
            .jobStarted(job: promoted, plotIDs: ["n1-gpu1", "n1-gpu2", "n2-gpu1", "n2-gpu2"], fromQueue: true, isOwn: true),
            .jobStarted(job: immediate, plotIDs: ["n2-gpu1", "n2-gpu2"], fromQueue: false, isOwn: false),
        ])
    }

    func testTerminalStateFromSnapshotHarnessAndWatch() {
        let done = running("10")
        let failed = running("11")
        let cancelled = running("12")
        let timedOut = running("13")
        let watchCompleted = running("14")
        let active = observation(nodes: [node(jobs: [done, failed, cancelled, timedOut, watchCompleted])])
        var idle = observation(nodes: [node()], offset: 5)
        idle.snapshot.staleLeases = [
            SnapshotLease(id: "one", profile: nil, state: "closed", jobID: done.id, jobState: "COMPLETED", node: "n1", expiresAt: nil),
            SnapshotLease(id: "two", profile: nil, state: "closed", jobID: failed.id, jobState: "OUT_OF_MEMORY", node: "n1", expiresAt: nil),
        ]
        idle.hubEvents = [.init(type: .jobTerminal, jobID: cancelled.id, state: "CANCELLED by 1000"),
                          .init(type: .jobTerminal, jobID: watchCompleted.id, state: "COMPLETED")]
        var harnessLease = HarnessLease(id: "three")
        harnessLease.jobID = timedOut.id
        harnessLease.schedulerState = "TIMEOUT"
        idle.harness = HarnessLeaseStatus(leases: [harnessLease])
        let exits = events(active, idle).filter {
            switch $0 { case .jobCompleted, .jobFailedOrCancelled: true; default: false }
        }
        let ids = ["n1-gpu1", "n1-gpu2"]
        XCTAssertEqual(exits, [
            .jobCompleted(job: done, plotIDs: ids, confirmed: true, isOwn: false, celebrate: true),
            .jobFailedOrCancelled(job: failed, plotIDs: ids, state: "OUT_OF_MEMORY"),
            .jobFailedOrCancelled(job: cancelled, plotIDs: ids, state: "CANCELLED"),
            .jobFailedOrCancelled(job: timedOut, plotIDs: ids, state: "TIMEOUT"),
            .jobCompleted(job: watchCompleted, plotIDs: ids, confirmed: true, isOwn: false, celebrate: true),
        ])
    }

    func testUnconfirmedShortLongAndOwnExitAndSimulationFX() {
        let short = running("10", elapsed: 599)
        let long = running("11", elapsed: 600, nodes: "n2")
        let own = running("12", user: "alex", elapsed: 10, nodes: "n3")
        let failed = running("13", nodes: "n4")
        let active = observation(nodes: [node(jobs: [short]), node("n2", jobs: [long]), node("n3", jobs: [own]), node("n4", jobs: [failed])])
        var idle = observation(nodes: [node(), node("n2"), node("n3"), node("n4")], offset: 5)
        idle.hubEvents = [.init(type: .jobTerminal, jobID: short.id, state: "GONE"),
                          .init(type: .jobTerminal, jobID: failed.id, state: "FAILED")]
        let exits = events(active, idle).filter { if case .jobCompleted = $0 { true } else { false } }
        XCTAssertEqual(exits, [
            .jobCompleted(job: short, plotIDs: ["n1-gpu1", "n1-gpu2"], confirmed: false, isOwn: false, celebrate: false),
            .jobCompleted(job: long, plotIDs: ["n2-gpu1", "n2-gpu2"], confirmed: false, isOwn: false, celebrate: true),
            .jobCompleted(job: own, plotIDs: ["n3-gpu1", "n3-gpu2"], confirmed: false, isOwn: true, celebrate: true),
        ])

        let director = CityWorldSimulation()
        let initial = CityScape.build(snapshot: active.snapshot)
        let final = initial.updatingActivity(from: idle.snapshot)
        director.reconcile(scape: initial, date: now, reduceMotion: false, identity: identity, observation: active)
        director.reconcile(scape: final, date: idle.snapshot.generatedAt, reduceMotion: false, identity: identity, observation: idle)
        XCTAssertEqual(director.gentlePuffsByPlot.keys.sorted(), ["n1-gpu1", "n1-gpu2"])
        XCTAssertEqual(director.celebrationsByPlot.keys.sorted(), ["n2-gpu1", "n2-gpu2", "n3-gpu1", "n3-gpu2"])
        XCTAssertEqual(director.hazardSighsByPlot.keys.sorted(), ["n4-gpu1", "n4-gpu2"])
    }

    func testRealTemperatureEdgeAndPerSlotReadings() throws {
        func telemetry(_ temp: Double, at date: Date, twoDevices: Bool = true) -> GPUTelemetrySnapshot {
            let first = GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 10, memoryUsedMiB: 8,
                                           memoryTotalMiB: 140, powerDrawWatts: 50, temperatureCelsius: temp)
            let second = GPUDeviceTelemetry(index: 1, name: "H200", utilizationPercent: 50, memoryUsedMiB: 21,
                                            memoryTotalMiB: 142, powerDrawWatts: 210, temperatureCelsius: 68)
            return GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: twoDevices ? [first, second] : [first])])
        }
        var old = observation(nodes: [node()])
        old.telemetry = telemetry(71.9, at: now)
        var hot = observation(nodes: [node()], offset: 5)
        hot.telemetry = telemetry(72, at: hot.snapshot.generatedAt)
        XCTAssertEqual(events(old, hot), [
            .nodeThermalHot(plotID: "n1-gpu1", tempC: 72, utilPct: 30),
            .nodeThermalHot(plotID: "n1-gpu2", tempC: 72, utilPct: 30),
        ])
        var stillHot = observation(nodes: [node()], offset: 10)
        stillHot.telemetry = telemetry(77, at: stillHot.snapshot.generatedAt)
        XCTAssertTrue(events(hot, stillHot).isEmpty)

        let scape = CityScape.build(snapshot: hot.snapshot)
        let mood = ClusterMood.build(scape: scape, identity: identity, telemetry: hot.telemetry, pendingGPU: 0,
                                     pendingCPU: 0, now: hot.snapshot.generatedAt)
        XCTAssertTrue(try XCTUnwrap(mood.nodesByPlotID["n1-gpu2"]).isHot)
        XCTAssertEqual(mood.nodesByPlotID["n1-gpu2"]?.powerDrawWatts, 260)
        XCTAssertEqual(mood.nodesByPlotID["n1-gpu2"]?.memoryUsedMiB, 29)
        XCTAssertEqual(mood.nodesByPlotID["n1-gpu2"]?.memoryTotalMiB, 282)
        let one = try XCTUnwrap(mood.slotTelemetry(plotID: "n1-gpu1"))
        let two = try XCTUnwrap(mood.slotTelemetry(plotID: "n1-gpu2"))
        XCTAssertEqual([one.utilizationPercent, one.temperatureCelsius, one.powerDrawWatts, one.memoryUsedMiB, one.memoryTotalMiB],
                       [10, 72, 50, 8, 140])
        XCTAssertEqual([two.utilizationPercent, two.temperatureCelsius, two.powerDrawWatts, two.memoryUsedMiB, two.memoryTotalMiB],
                       [50, 68, 210, 21, 142])

        let incomplete = telemetry(73, at: now, twoDevices: false)
        let fallback = ClusterMood.build(scape: scape, identity: identity, telemetry: incomplete,
                                         pendingGPU: 0, pendingCPU: 0, now: now)
        XCTAssertEqual(fallback.slotTelemetry(plotID: "n1-gpu1"), fallback.slotTelemetry(plotID: "n1-gpu2"))
        XCTAssertEqual(fallback.slotTelemetry(plotID: "n1-gpu2")?.temperatureCelsius, 73)
        let saturated = CityScape.build(snapshot: observation(nodes: [node(jobs: [running("15")])]).snapshot)
        let cool = ClusterMood.build(scape: saturated, identity: identity, telemetry: old.telemetry,
                                     pendingGPU: 0, pendingCPU: 0, now: now)
        XCTAssertFalse(try XCTUnwrap(cool.nodesByPlotID["n1-gpu1"]).isHot, "Fresh readings override high scheduled load")
    }

    func testLeaseExpiryEdgeWithoutANewSnapshotAndSuppressionBySuccessor() {
        var observed = observation(nodes: [node()])
        let expiry = now.addingTimeInterval(1900)
        observed.snapshot.leases = [SnapshotLease(id: "first", profile: "h200", state: "held", jobID: nil,
                                                  jobState: nil, node: "n1", expiresAt: expiry)]
        let director = CityWorldSimulation()
        let scape = CityScape.build(snapshot: observed.snapshot)
        director.reconcile(scape: scape, date: now, reduceMotion: false, observation: observed)
        XCTAssertEqual(director.nextLeaseBoundary, now.addingTimeInterval(100))
        let boundary = now.addingTimeInterval(100)
        director.reconcile(scape: scape, date: boundary, reduceMotion: false, observation: observed)
        XCTAssertEqual(director.recentEvents, [.init(event: .leaseExpiring(leaseID: "first", plotID: "n1-gpu1", remainingSeconds: 1800), date: boundary)])
        director.reconcile(scape: scape, date: boundary.addingTimeInterval(1), reduceMotion: false, observation: observed)
        XCTAssertEqual(director.eventSerial, 1)
        director.reconcile(scape: scape, date: boundary.addingTimeInterval(31), reduceMotion: false, observation: observed)
        XCTAssertTrue(director.recentEvents.isEmpty)
        XCTAssertEqual(director.eventSerial, 1)

        var withSuccessor = observation(nodes: [node()], offset: 101)
        withSuccessor.snapshot.leases = observed.snapshot.leases! + [
            SnapshotLease(id: "successor", profile: "h200", state: "pending", jobID: nil, jobState: nil, node: "n1",
                          expiresAt: expiry.addingTimeInterval(3600)),
        ]
        XCTAssertTrue(events(observed, withSuccessor).isEmpty)
        withSuccessor.snapshot.leases = [SnapshotLease(id: "first", profile: "h200", state: "held", jobID: nil,
                                                        jobState: nil, node: "n1", expiresAt: expiry, successorJobID: "21")]
        XCTAssertTrue(events(observed, withSuccessor).isEmpty)
    }

    func testFrameRingKeepsNewest32AndSerialCountsAllEdges() throws {
        let director = CityWorldSimulation()
        let idle = observation(nodes: [])
        let scape = CityScape.build(snapshot: idle.snapshot)
        director.reconcile(scape: scape, date: now, reduceMotion: false, observation: idle)
        let jobs = (1...40).map { pending(String($0)) }
        let queued = observation(nodes: [], pending: jobs, offset: 1)
        let date = queued.snapshot.generatedAt
        director.reconcile(scape: scape, date: date, reduceMotion: false, observation: queued)
        let paths = CitySceneStaticPaths.empty
        let recent = director.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: false)
        XCTAssertEqual(recent.eventSerial, 41, "40 queue events and one storm transition")
        XCTAssertEqual(recent.recentEvents.count, 32)
        XCTAssertEqual(recent.recentEvents.first?.event, .jobQueued(job: jobs[9]))
        XCTAssertEqual(recent.recentEvents.last?.event, .weatherTierChanged(from: .calm, to: .storm))
        let expired = director.frame(scape: scape, staticPaths: paths, date: date.addingTimeInterval(31), band: .city, reduceMotion: false)
        XCTAssertTrue(expired.recentEvents.isEmpty)
        XCTAssertEqual(expired.eventSerial, recent.eventSerial)
    }

    func testDrainDownMaintenanceAndRecoveryAreDistinct() {
        func state(_ raw: String, status: NodeStatus, label: String) -> WorldObservation {
            observation(nodes: [node(state: raw, status: status, label: label)])
        }
        let idle = observation(nodes: [node()])
        let drain = state("drng", status: .drain, label: "Drng")
        let down = state("idle+not_responding", status: .drain, label: "Not responding")
        let maint = state("maint", status: .drain, label: "Maintenance")
        XCTAssertEqual(events(idle, drain).filter(\.isDrain).count, 2)
        XCTAssertEqual(events(drain, down).filter(\.isDown).count, 2)
        XCTAssertEqual(events(down, maint).filter(\.isMaint).count, 2)
        XCTAssertEqual(events(maint, idle, from: .surge, to: .calm).filter(\.isRecovery).count, 2)
        XCTAssertEqual(events(maint, idle, from: .surge, to: .calm).last, .weatherTierChanged(from: .surge, to: .calm))
    }

    func testSSEWatchAndSnapshotCompatibility() throws {
        let watch = #"{"schema":"mleh-hub-event/v1","event_id":10,"type":"job.terminal","details":{"job_id":42,"state":"FAILED","node":"n1"}}"#
        let expiry = #"{"schema":"mleh-hub-event/v1","type":"lease.expiring","leaseID":"L42","expiresAt":"2023-11-14T22:43:20Z"}"#
        let snapshot = #"{"schema":"colby-gpu-status/1","nodes":[],"jobs":[]}"#
        func decode(_ input: String) throws -> [HubSSEDecoder.Message] {
            let bytes = Array(input.utf8)
            var decoder = HubSSEDecoder()
            var messages: [HubSSEDecoder.Message] = []
            for index in stride(from: 0, to: bytes.count, by: 17) {
                try decoder.feed(bytes[index..<min(index + 17, bytes.count)]) { messages.append($0) }
            }
            try decoder.finish()
            return messages
        }
        let snapshotSSE = "event: snapshot\r\ndata: \(snapshot)\r\n\r\n"
        XCTAssertEqual(try decode(": heartbeat\r\n\r\n" + snapshotSSE), [.snapshot(Data(snapshot.utf8))])
        let mixed = try decode("event: watch\r\ndata: \(watch)\r\n\r\nevent: watch\ndata: ignored\n\nevent: watch\ndata: \(expiry)\n\n" + snapshotSSE)
        XCTAssertEqual(mixed.count, 3)
        guard mixed.count == 3, case let .watch(terminal) = mixed[0], case let .watch(warning) = mixed[1] else {
            return XCTFail("Expected two watch records followed by the snapshot")
        }
        XCTAssertEqual(terminal.type, .jobTerminal)
        XCTAssertEqual(terminal.jobID, "42")
        XCTAssertEqual(terminal.state, "FAILED")
        XCTAssertEqual(terminal.node, "n1")
        XCTAssertEqual(terminal.eventID, 10)
        XCTAssertEqual(warning.leaseID, "L42")
        XCTAssertEqual(warning.expiresAt, now.addingTimeInterval(1800))
        XCTAssertEqual(mixed.last, .snapshot(Data(snapshot.utf8)))
    }
}
