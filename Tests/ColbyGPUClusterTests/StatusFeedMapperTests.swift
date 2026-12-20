import Foundation
import XCTest
@testable import ColbyGPUCluster

/// Decoding of the published `colby-gpu-status/1` contract into the app's
/// snapshot model. The fixture is the captured sample copied into the test
/// bundle; nothing here opens a socket.
final class StatusFeedMapperTests: XCTestCase {
    private func fixtureData(_ name: String = "demo-status") throws -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Resources")
            ?? Bundle.module.url(forResource: name, withExtension: "json")
        return try Data(contentsOf: try XCTUnwrap(url, "missing fixture \(name).json"))
    }

    private func fixtureSnapshot() throws -> ClusterSnapshot {
        try StatusFeedMapper.snapshot(from: fixtureData(), now: Date(timeIntervalSince1970: 0))
    }

    // MARK: - Fixture mapping

    func testAllocationHistoryAndDeviceBindingsSurviveSnapshotCache() throws {
        let data = Data(#"""
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-18T00:01:00Z",
         "nodes":[{"name":"n1","state":"MIXED","gpu_type":"h200","gpus_total":4,"gpus_used":2,
           "allocation_history":{"resource":"gpu","as_of":"2026-12-18T00:00:00Z","covered_from":"2026-12-11T00:00:00Z",
             "last_alloc_start_at":"2026-12-17T23:15:00Z","last_alloc_end_at":null,
             "windows":{"24h":{"status":"complete","covered_seconds":86400,"jobs":3,"users":2,"starts":2,
                         "allocated_unit_seconds":7200,"idle_seconds":81900,"idle_tail_seconds":0,"eligible_seconds":null},
                        "7d":{"status":"complete","covered_seconds":604800,"jobs":20,"users":null,"starts":17,
                         "allocated_unit_seconds":null,"idle_seconds":111111,"idle_tail_seconds":0}}}},
          {"name":"n2","state":"idle","gpus_total":1,"gpus_used":0}],
         "cpu_nodes":[{"name":"c1","state":"idle","cpus_total":32,"cpus_alloc":0,
           "allocation_history":{"resource":"cpu","as_of":"2026-12-18T00:00:00Z","covered_from":"2026-12-17T00:00:00Z",
             "last_alloc_start_at":null,"last_alloc_end_at":"2026-12-17T12:00:00Z",
             "windows":{"24h":{"status":"complete","covered_seconds":86400,"jobs":1,"users":1,"starts":1,
                         "allocated_unit_seconds":14400,"idle_seconds":82800,"idle_tail_seconds":43200},
                        "7d":{"status":"partial","covered_seconds":86400,"jobs":1,"users":1,"idle_seconds":82800}}}},
          {"name":"c2","state":"idle","cpus_total":32,"cpus_alloc":0,
           "allocation_history":{"resource":"cpu","as_of":"2026-12-18T00:00:00Z","covered_from":"2026-12-17T12:00:00Z",
             "windows":{"24h":{"status":"partial","covered_seconds":43200,"users":0,"idle_seconds":0},
                        "7d":{"status":"unavailable","covered_seconds":null,"idle_tail_seconds":0}}}}],
         "jobs":[{"id":"42","nodes":["n1"],"user":"alice","state":"RUNNING","gpus":2,"gpu_indices":{"n1":[1,3]}}]}
        """#.utf8)
        let snapshot = try StatusFeedMapper.snapshot(from: data)
        let host = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        let gpu = try XCTUnwrap(host.allocationHistory)
        XCTAssertEqual(gpu.resource, .gpu)
        XCTAssertEqual(gpu.day.complete?.jobs, 3); XCTAssertEqual(gpu.day.users, 2); XCTAssertEqual(gpu.day.starts, 2)
        XCTAssertEqual(gpu.day.allocatedUnitSeconds, 7200); XCTAssertEqual(gpu.day.idleTailSeconds, 0)
        XCTAssertEqual(gpu.week.complete?.idleSeconds, 111111); XCTAssertNil(gpu.week.users)
        XCTAssertNil(gpu.week.allocatedUnitSeconds); XCTAssertNil(gpu.day.eligibleSeconds)
        XCTAssertEqual(gpu.lastAllocStartAt, gpu.asOf - 2700); XCTAssertNil(gpu.lastAllocEndAt)
        XCTAssertNil(snapshot.nodes.first { $0.name == "n2" }?.allocationHistory)
        XCTAssertEqual(host.jobs.first?.gpuIndices?["n1"], [1, 3])
        let cpu = try XCTUnwrap(snapshot.cpuNodes.first { $0.name == "c1" }?.allocationHistory)
        XCTAssertEqual(cpu.resource, .cpu); XCTAssertEqual(cpu.day.complete?.idleTailSeconds, 43200)
        XCTAssertEqual(cpu.lastAllocEndAt, cpu.asOf - 43200)
        XCTAssertEqual(cpu.week.status, .partial); XCTAssertNil(cpu.week.complete); XCTAssertNil(cpu.week.idleSeconds)
        let incomplete = try XCTUnwrap(snapshot.cpuNodes.first { $0.name == "c2" }?.allocationHistory)
        XCTAssertEqual(incomplete.week.status, .unavailable); XCTAssertNil(incomplete.week.idleTailSeconds)
        XCTAssertNil(incomplete.day.users); XCTAssertNil(incomplete.day.idleSeconds)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = ClusterSource.statusPage(url: "https://example.edu/status.json")
        ClusterSnapshotCache.save(snapshot, to: url, source: source, fromHub: true)
        XCTAssertEqual(ClusterSnapshotCache.load(from: url, source: source), snapshot)
    }

    func testLegacyFeedKeepsSnapshotBytesAndRoundTrips() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"legacy","state":"idle","gpu_type":"L4","gpus_total":2,"gpus_used":0}
        ],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8),
                                                     now: Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertNil(snapshot.queue10m)
        XCTAssertNil(try XCTUnwrap(snapshot.nodes.first).trend)

        // Sorted W32 cache bytes for this row; absent signals must not add even null keys.
        let expected = #"{"cpuNodes":[],"cpuPending":[],"generatedAt":0,"incomplete":[],"nodes":["#
            + #"{"gres":[{"count":2,"gpuType":"L4","profile":"l4","used":0,"vramGB":24}],"#
            + #""jobs":[],"kind":"gpu","name":"legacy","partitions":[],"schedulerState":"idle","#
            + #""state":"idle","stateLabel":"Idle","status":"idle"}],"pending":[],"queuePublished":true}"#
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let encoded = try encoder.encode(snapshot)
        XCTAssertEqual(encoded, Data(expected.utf8))
        XCTAssertEqual(try JSONDecoder().decode(ClusterSnapshot.self, from: encoded), snapshot)
    }

    func testW43EfficiencyAndFaults() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[{"name":"n1","state":"mixed","gpus_total":2,"gpus_used":1,
        "trend":{"hw_fault":1,"faults_2d":2.25,"fault_last_at":"2026-11-01T02:03:04Z"}}],
        "jobs":[{"id":"7","state":"RUNNING","nodes":"n1","efficiency":{"cpu_efficiency":1.3,
        "disk_write_bps":400,"disk_read_bps":60,"req_mem_mb":32000,"rss_mb":2000,"restarts":2}}]}
        """
        let node = try XCTUnwrap(StatusFeedMapper.snapshot(from: Data(payload.utf8)).nodes.first)
        XCTAssertEqual(node.trend?.faults2d, 2.25)
        XCTAssertNotNil(node.trend?.faultLastAt)
        XCTAssertEqual(node.trend?.hwFault, 1)
        XCTAssertEqual(node.jobs.first?.efficiency?.diskBps, 460)
        XCTAssertEqual(node.jobs.first?.efficiency?.cpuEfficiency, 1.3)
    }

    func testPartialNodeTrendKeepsOnlyPublishedDuty() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"n1","state":"mixed","gpus_total":2,"gpus_used":1,
           "trend":{"duty_30m":0.82}}
        ],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        XCTAssertEqual(snapshot.nodes.first?.trend,
                       NodeTrend(duty30m: 0.82, duty3d: nil, wear24h: nil, thermal30m: nil, downSince: nil))
        XCTAssertNil(snapshot.queue10m)
    }

    func testDirtyNodeTrendsDropInvalidFieldsAndClampNumbers() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"mixed-trend","state":"down","gpus_total":1,"gpus_used":0,
           "trend":{"duty_30m":-1,"duty_3d":7,"wear_24h":0.44,"thermal_30m":0.58,
                    "down_since":"2001-01-01T00:00:00-05:00"}},
          {"name":"invalid-trend","state":"down","gpus_total":1,"gpus_used":0,
           "trend":{"duty_30m":"NaN","duty_3d":"0.5","wear_24h":{"sample":0.8},
                    "thermal_30m":true,"down_since":"not a timestamp","future_key":0.25}}
        ],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let mixed = try XCTUnwrap(snapshot.nodes.first { $0.name == "mixed-trend" })
        XCTAssertEqual(mixed.trend, NodeTrend(duty30m: 0, duty3d: 1, wear24h: 0.44, thermal30m: 0.58,
                                             downSince: Date(timeIntervalSinceReferenceDate: 18_000)))
        XCTAssertNil(try XCTUnwrap(snapshot.nodes.first { $0.name == "invalid-trend" }).trend)
    }

    func testQueueTrendAcceptsOnlyNumbersAndClampsItsRange() throws {
        let cases: [(json: String, expected: Double?)] = [
            ("0.37", 0.37), ("-1", 0), ("7", 2), (#""0.37""#, nil), ("true", nil), ("{}", nil)
        ]
        for row in cases {
            let payload = """
            {"schema":"colby-gpu-status/1","nodes":[],"jobs":[],"cluster_trend":{"queue_10m":\(row.json)}}
            """
            let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
            XCTAssertEqual(snapshot.queue10m, row.expected, row.json)
        }
    }

    func testFixtureDecodesTierOccupancyAndStates() throws {
        let snapshot = try fixtureSnapshot()

        XCTAssertEqual(snapshot.nodes.count, 7)
        XCTAssertEqual(snapshot.totalGPUs, 16)
        // Draining and reserved nodes publish no free GPUs even when idle.
        XCTAssertEqual(snapshot.freeGPUs, 3)
        XCTAssertEqual(snapshot.busyCount, 7)

        let partial = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        XCTAssertEqual(partial.status, .partial)
        XCTAssertEqual(partial.stateLabel, "Partial")
        XCTAssertEqual(partial.gpuType, "A100")
        XCTAssertEqual(partial.profile, "a100")
        XCTAssertEqual(partial.gpuCount, 2)
        XCTAssertEqual(partial.freeGPUCount, 1)
    }

    func testDrainedNodeKeepsSchedulerReasonVerbatim() throws {
        let snapshot = try fixtureSnapshot()

        let drained = try XCTUnwrap(snapshot.nodes.first { $0.name == "n10" })
        XCTAssertEqual(drained.status, .drain)
        XCTAssertEqual(drained.stateLabel, "Drain")
        XCTAssertEqual(drained.freeGPUCount, 0)

        let reserved = try XCTUnwrap(snapshot.nodes.first { $0.name == "n15" })
        XCTAssertEqual(reserved.status, .drain)
        XCTAssertEqual(reserved.stateLabel, "Reserved")
    }

    func testUnknownGPUNameStillRendersUnderItsOwnProfile() throws {
        let snapshot = try fixtureSnapshot()

        let exotic = try XCTUnwrap(snapshot.nodes.first { $0.name == "n16" })
        XCTAssertEqual(exotic.gpuType, "RTX PRO 6000")
        XCTAssertEqual(exotic.profile, "rtxpro6000")
        XCTAssertEqual(exotic.vramGB, 96)
    }

    /// The publisher reports a MIG slice by its GRES type (`1g.20gb`), not the
    /// word "MIG", so the mapper has to recognise the slice spelling too.
    func testMIGSliceNamesMapOntoTheMIGTier() throws {
        XCTAssertEqual(GPUHardwareProfile.lookup("1g.20gb").profile, "mig")
        XCTAssertEqual(GPUHardwareProfile.lookup("1g.20gb").vramGB, 20)
        XCTAssertEqual(GPUHardwareProfile.lookup("1g.20gb+me").profile, "mig")
        XCTAssertEqual(GPUHardwareProfile.lookup("1g.20gb+me").vramGB, 20)
        XCTAssertEqual(GPUHardwareProfile.lookup("3g.40gb").profile, "mig")

        let payload = """
        {
          "schema": "colby-gpu-status/1",
          "nodes": [
            {"name": "n30", "state": "mixed", "gpu_type": "1g.20gb", "gpus_total": 7, "gpus_used": 3}
          ],
          "jobs": []
        }
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let node = try XCTUnwrap(snapshot.nodes.first)
        XCTAssertEqual(node.profile, "mig")
        XCTAssertEqual(node.gpuCount, 7)
        XCTAssertEqual(node.freeGPUCount, 4)
    }

    func testAdditiveMixedGRESOverridesLegacyAndKeepsFutureTypesVisible() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","topology_fingerprint":"abc123",
         "nodes":[
           {"name":"n16","state":"mixed","gpu_type":"A100","gpus_total":1,"gpus_used":1,
            "gpus":[{"type":"1g.20gb","total":4,"used":2},{"type":"A100","total":1,"used":1}]},
           {"name":"n17","state":"idle","gpu_type":"B200","gpus_total":2,"gpus_used":0,
            "gpus":[{"type":"B200","total":1,"used":0},{"type":"1g35gb","total":3,"used":1}]}
         ],"jobs":[{"id":86234,"state":"RUNNING","nodes":["n16"],"gpus":2},
                   {"id":86235,"state":"PENDING","gpus":1}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        XCTAssertEqual(snapshot.topologyFingerprint, "abc123")
        let mixed = try XCTUnwrap(snapshot.nodes.first { $0.name == "n16" })
        XCTAssertEqual(mixed.gres.map(\.gpuType), ["A100", "1g.20gb"])
        XCTAssertEqual(mixed.gres.map(\.count), [1, 4])
        XCTAssertEqual(mixed.gres.map(\.used), [1, 2])
        XCTAssertEqual(mixed.totalGPUCount, 5)
        XCTAssertEqual(mixed.jobs.first?.requestedGPUCount, 2)
        XCTAssertEqual(snapshot.pending.first?.requestedGPUCount, 1)
        let future = try XCTUnwrap(snapshot.nodes.first { $0.name == "n17" })
        XCTAssertEqual(future.gres.map(\.gpuType), ["B200", "1g35gb"])
        XCTAssertEqual(future.gres.map(\.vramGB), [0, 35])
        XCTAssertEqual(snapshot.tierSections.last?.tier, .other)
    }

    func testNullAndMissingUsageStayUnknownWhileExplicitZeroIsFree() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"modern","state":"mixed","gpus_used":0,"gpus":[
            {"type":"A100","total":4,"used":2},{"type":"1g.20gb","total":3,"used":null},
            {"type":"HEQ","total":2},{"type":"L4","total":1,"used":0}
          ]},
          {"name":"legacy-null","state":"idle","gpu_type":"H200","gpus_total":2,"gpus_used":null},
          {"name":"legacy-missing","state":"idle","gpu_type":"H200","gpus_total":2},
          {"name":"legacy-zero","state":"idle","gpu_type":"H200","gpus_total":1,"gpus_used":0}
        ],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let byName = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.name, $0) })
        let modern = try XCTUnwrap(byName["modern"])
        let byType = Dictionary(uniqueKeysWithValues: modern.gres.map { ($0.gpuType, $0) })
        XCTAssertNil(try XCTUnwrap(byType["1g.20gb"]).used)
        XCTAssertNil(try XCTUnwrap(byType["HEQ"]).free)
        XCTAssertEqual(try XCTUnwrap(byType["L4"]).used, 0)
        XCTAssertEqual(try XCTUnwrap(byType["L4"]).free, 1)
        XCTAssertNil(try XCTUnwrap(byName["legacy-null"]?.gres.first).used)
        XCTAssertNil(try XCTUnwrap(byName["legacy-missing"]?.gres.first).free)
        XCTAssertEqual(try XCTUnwrap(byName["legacy-zero"]?.gres.first).free, 1)
        XCTAssertEqual(snapshot.totalGPUs, 15)
        XCTAssertEqual(snapshot.freeGPUs, 4)
        XCTAssertEqual(snapshot.busyCount, 2)
        XCTAssertEqual(snapshot.unknownGPUs, 9)
        XCTAssertEqual(modern.freeInText, "3 known free · 5 unknown")
        XCTAssertEqual(snapshot.menuBarAvailabilityText, "4/15 · 9 unknown")
    }

    func testIncompleteNodeCapacityInvalidatesUsageWithoutDiscardingTopologyOrJobs() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","incomplete":["capacity.nodes"],"nodes":[
          {"name":"modern","state":"allocated","gpus":[{"type":"A100","total":2,"used":2}]},
          {"name":"legacy","state":"idle","gpu_type":"H200","gpus_total":2,"gpus_used":0}
        ],"jobs":[{"id":42,"state":"RUNNING","nodes":["modern"],"elapsed_s":10,"time_limit_s":60}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        XCTAssertEqual(snapshot.nodes.count, 2)
        XCTAssertEqual(snapshot.nodes.flatMap(\.gres).map(\.used), [nil, nil])
        XCTAssertEqual(snapshot.totalGPUs, 4)
        XCTAssertEqual(snapshot.unknownGPUs, 4)
        XCTAssertEqual(snapshot.freeGPUs, 0)
        XCTAssertEqual(snapshot.busyCount, 0)
        XCTAssertEqual(snapshot.nodes.first { $0.name == "modern" }?.jobs.first?.id, "42")
        XCTAssertTrue(snapshot.tierSections.allSatisfy { $0.soonestFreeSeconds == nil })
        XCTAssertEqual(snapshot.headline.statusKey, .unknown)
        XCTAssertEqual(snapshot.menuBarAvailabilityText, "Unknown")
    }

    func testTelemetryEnrichesMatchingUnknownTypesWithoutCrossAttribution() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T12:00:00Z","nodes":[
          {"name":"n1","state":"idle","gpus":[{"type":"B200","total":1,"used":null},
                                               {"type":"heq","total":1,"used":0}]},
          {"name":"n2","state":"idle","gpus":[{"type":null,"total":2,"used":0}]}
        ],"jobs":[],"mleh_telemetry":{
          "timestamp":"2026-12-05T12:00:00Z",
          "nodes":[{"node":"n1","gpus":[{"index":0,"name":"NVIDIA B200","memory_total_mib":184320},
                                        {"index":1,"name":"unidentified","memory_total_mib":81920}]},
                   {"node":"n2","gpus":[{"index":0,"name":"GPU","memory_total_mib":49152},
                                        {"index":1,"name":"GPU","memory_total_mib":49152}]}]
        }}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8), localPath: "/tmp/fixture.json")
        let mixed = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        XCTAssertEqual(mixed.gres.first { $0.gpuType == "B200" }?.vramGB, 180)
        XCTAssertNil(try XCTUnwrap(mixed.gres.first { $0.gpuType == "B200" }).used)
        XCTAssertEqual(mixed.gres.first { $0.gpuType == "heq" }?.vramGB, 0)
        let untyped = try XCTUnwrap(snapshot.nodes.first { $0.name == "n2" })
        XCTAssertEqual(untyped.gres.first?.gpuType, "GPU")
        XCTAssertEqual(untyped.gres.first?.vramGB, 48)
        XCTAssertEqual(untyped.totalGPUCount, 2)

        var standalone = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        standalone.removeValue(forKey: "mleh_telemetry")
        let scheduler = try StatusFeedMapper.snapshot(from: JSONSerialization.data(withJSONObject: standalone))
        let enriched = StatusFeedMapper.enrichingVRAM(scheduler, with: try XCTUnwrap(snapshot.telemetry))
        let b200 = try XCTUnwrap(enriched.nodes.first { $0.name == "n1" }?.gres.first { $0.gpuType == "B200" })
        XCTAssertEqual(b200.vramGB, 180)
        XCTAssertNil(b200.used)
    }

    func testRunningJobsAttachToTheirNodesAndPendingJobsSortById() throws {
        let snapshot = try fixtureSnapshot()

        let n1 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        XCTAssertEqual(n1.jobs.map(\.id), ["17251"])
        XCTAssertEqual(n1.jobs.first?.user, "alice")
        XCTAssertEqual(n1.jobs.first?.remainingSeconds, 34_000)

        let n16 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n16" })
        XCTAssertEqual(n16.jobs.map(\.id), ["17254", "17255"])

        XCTAssertEqual(snapshot.pending.map(\.id), ["17256", "17257"])
        XCTAssertEqual(snapshot.pending.first?.reason, "Resources")
        XCTAssertEqual(snapshot.pending.first?.limitSeconds, 86_400)
    }

    func testPendingRouteMetadataSurvivesPublishedStatusMapping() throws {
        let document = """
        {"schema":"colby-gpu-status/1","nodes":[],"jobs":[
          {"id":"2","state":"PD","reason":"(Dependency)","dependency":"afterok:1","partition":"gpu",
           "gres":"cpu=16,gres/gpu=4,gres/gpu:A100=4","req_nodes":["n[15-16]"],"sched_nodes":"n[8-10]",
           "requested_nodes":2,"submit_time":"2026-12-06T14:00:00-05:00",
           "start_time":"2026-12-06T20:00:00Z","begin_time":"2026-12-06T19:15:00Z"},
          {"id":"3","state":"PENDING","reason":"(BeginTime)","reservation":"workshop","partition":"gpu",
           "gres":"gpu:1","req_nodes":"(null)","begin_time":"2026-12-06T20:30:00Z"}
        ],"reservations":[{"name":"workshop","nodes":["n[15-16]"],
                           "start":"2026-12-06T20:00:00Z","end":"2026-12-06T22:00:00Z"},
                          {"name":"legacy","nodes":"n14"}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(document.utf8))
        let targeted = try XCTUnwrap(snapshot.pending.first { $0.id == "2" })
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-06T20:00:00Z"))
        XCTAssertEqual(targeted.dependency, "afterok:1")
        XCTAssertEqual(targeted.reason, "Dependency")
        XCTAssertEqual(targeted.reqNodes, ["n15", "n16"])
        XCTAssertEqual(targeted.schedNodes, ["n8", "n9", "n10"])
        XCTAssertEqual(targeted.requestedNodes, 2)
        XCTAssertEqual(targeted.submittedAt, start.addingTimeInterval(-3_600))
        XCTAssertEqual(targeted.startEstimate, start)
        XCTAssertEqual(targeted.gpuRequests, [JobGPURequest(type: "A100", count: 4)])
        let wildcard = try XCTUnwrap(snapshot.pending.first { $0.id == "3" })
        XCTAssertEqual(wildcard.reservation, "workshop")
        XCTAssertEqual(wildcard.startEstimate, start.addingTimeInterval(1_800))
        XCTAssertNil(wildcard.reqNodes)
        XCTAssertNil(wildcard.schedNodes)
        XCTAssertEqual(snapshot.reservationNodes?["legacy"], ["n14"])
        XCTAssertEqual(snapshot.reservations, [
            ClusterReservation(name: "workshop", nodes: ["n15", "n16"], start: start, end: start.addingTimeInterval(7_200)),
        ])
        let encoded = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(ClusterSnapshot.self, from: encoded), snapshot)
    }

    func testGeneratedAtUsesTheDocumentTimestamp() throws {
        let snapshot = try fixtureSnapshot()

        let expected = try XCTUnwrap(
            ISO8601DateFormatter().date(from: "2026-10-05T14:30:00-04:00")
        )
        XCTAssertEqual(snapshot.generatedAt, expected)
    }

    // MARK: - Publisher cross-check

    /// The document actually emitted by `publisher/publish_status.py` from its
    /// captured command fixtures. This is the end-to-end contract check: if
    /// either side changes shape, this fails.
    func testPublisherFixtureOutputMapsCleanly() throws {
        let snapshot = try StatusFeedMapper.snapshot(from: fixtureData("publisher-status"))

        XCTAssertEqual(snapshot.nodes.count, 7)
        XCTAssertEqual(snapshot.pending.count, 2)

        let h200 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n15" })
        XCTAssertEqual(h200.status, .idle)
        XCTAssertEqual(h200.profile, "h200")
        XCTAssertEqual(h200.gpuCount, 4)

        let mig = try XCTUnwrap(snapshot.nodes.first { $0.name == "n30" })
        XCTAssertEqual(mig.profile, "mig")
        XCTAssertEqual(mig.gpuType, "1g.20gb")
        XCTAssertEqual(mig.gpuCount, 7)

        let a100 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n20" })
        XCTAssertEqual(a100.status, .busy)
        XCTAssertEqual(a100.gpuCount, 2)
        XCTAssertEqual(a100.freeGPUCount, 0)

        XCTAssertEqual(snapshot.pending.map(\.id), ["1004", "1005"])
    }

    // MARK: - Tolerance

    func testUnknownFieldsAreIgnoredAndMissingOptionalFieldsTolerated() throws {
        let payload = """
        {
          "schema": "colby-gpu-status/1",
          "cluster": "Colby HPC",
          "generated_at": "2026-10-05T14:30:00-04:00",
          "future_field": {"nested": [1, 2, 3]},
          "nodes": [
            {"name": "n1", "state": "idle", "gpu_type": "H200", "gpus_total": 4}
          ],
          "jobs": [],
          "reservations": []
        }
        """

        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let node = try XCTUnwrap(snapshot.nodes.first)
        XCTAssertEqual(node.name, "n1")
        XCTAssertEqual(node.status, .idle)
        XCTAssertEqual(node.gpuCount, 4)
        XCTAssertNil(try XCTUnwrap(node.gres.first).used)
        XCTAssertEqual(node.freeGPUCount, 0)
        XCTAssertEqual(node.freeInText, "GPU usage unknown")
        XCTAssertTrue(node.jobs.isEmpty)
    }

    func testUsedCountNeverExceedsTotal() throws {
        let payload = """
        {
          "schema": "colby-gpu-status/1",
          "nodes": [
            {"name": "n1", "state": "allocated", "gpu_type": "L4", "gpus_total": 2, "gpus_used": 99}
          ],
          "jobs": []
        }
        """

        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let node = try XCTUnwrap(snapshot.nodes.first)
        XCTAssertEqual(node.gpuCount, 2)
        XCTAssertEqual(node.freeGPUCount, 0)
    }

    func testAnEmptyFeedIsValidNotAnError() throws {
        let payload = """
        {"schema": "colby-gpu-status/1", "cluster": "Colby HPC", "nodes": [], "jobs": [], "reservations": []}
        """

        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        XCTAssertTrue(snapshot.nodes.isEmpty)
        XCTAssertTrue(snapshot.pending.isEmpty)
    }

    func testHubCPUSectionsOwnTheirNodesAndQueues() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z",
         "nodes":[{"name":"g1","state":"mixed","partitions":["gpu"],"gpus_total":2,"gpus_used":1}],
         "cpu_nodes":[
           {"name":"c03","state":"mixed","partitions":["normal","debug"],"cpus_total":64,"cpus_alloc":32,
            "mem_total_mb":262144,"mem_alloc_mb":180224},
           {"name":"c04","state":"down+not_responding","partitions":["normal"],"reason":"unreachable"}],
         "jobs":[
           {"id":101,"state":"RUNNING","nodes":["g1","c03"],"gpus":1,"partition":"gpu"},
           {"id":102,"state":"RUNNING","nodes":["c03"],"gpus":0,"partition":"normal"},
           {"id":103,"state":"PENDING","gpus":1,"partition":"normal"},
           {"id":104,"state":"PENDING","gpus":0,"partition":"normal"}],
         "cpu_jobs":[
           {"id":201,"state":"RUNNING","nodes":["c[03-04]","g1"],"gpus":0,
            "partition":"normal","cpus":24,"mem_mb":131072},
           {"id":202,"state":"PENDING","gpus":0,"partition":"debug","cpus":8,"mem_mb":4096,"reason":"Priority"},
           {"id":203,"state":"PENDING","gpus":2,"partition":"normal"}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8), localPath: "/tmp/test-hub.sock")
        XCTAssertEqual(snapshot.nodes.map(\.name), ["g1"])
        XCTAssertEqual(snapshot.nodes.first?.jobs.map(\.id), ["101"])
        XCTAssertEqual(snapshot.cpuNodes.map(\.name), ["c03", "c04"])
        let cpu = try XCTUnwrap(snapshot.cpuNodes.first)
        XCTAssertEqual(cpu.kind, .cpu)
        XCTAssertTrue(cpu.gres.isEmpty)
        XCTAssertEqual(cpu.partitions, ["normal", "debug"])
        XCTAssertEqual(cpu.cpu, .init(total: 64, allocated: 32))
        XCTAssertEqual(cpu.memoryMB, .init(total: 262_144, allocated: 180_224))
        XCTAssertEqual(cpu.jobs.map(\.id), ["201"])
        XCTAssertEqual(cpu.jobs.first?.partition, "normal")
        XCTAssertEqual(cpu.jobs.first?.cpus, 24)
        XCTAssertEqual(cpu.jobs.first?.memoryMB, 131_072)
        XCTAssertEqual(snapshot.cpuNodes.last?.jobs.map(\.id), ["201"])
        XCTAssertEqual(snapshot.cpuNodes.last?.status, .drain)
        XCTAssertEqual(snapshot.pending.map(\.id), ["103"])
        XCTAssertEqual(snapshot.cpuPending.map(\.id), ["202"])
        XCTAssertEqual(snapshot.cpuPending.first?.requestedGPUCount, 0)
        XCTAssertEqual(snapshot.cpuPending.first?.partition, "debug")
        XCTAssertEqual(snapshot.cpuPending.first?.cpus, 8)
        XCTAssertEqual(snapshot.cpuPending.first?.memoryMB, 4_096)
        XCTAssertEqual(snapshot.headline.secondary, "1 commuter at the bridge")
    }

    func testLegacyCPURoutingWorksOnlyWhenCPUJobsSectionIsAbsent() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z",
         "nodes":[
           {"name":"c03","state":"mixed","partitions":["normal*"],"gpus":0},
           {"name":"c04","state":"idle","partitions":["normal,debug*"]},
           {"name":"g1","state":"mixed","partitions":["normal","debug"],"gpus_total":2,"gpus_used":1}],
         "jobs":[
           {"id":101,"state":"RUNNING","nodes":["c03"],"gpus":0,"partition":"gpu"},
           {"id":102,"state":"RUNNING","nodes":["c04"],"gpus":2,"partition":"normal"},
           {"id":103,"state":"PENDING","gpus":0,"partition":"normal*,debug"},
           {"id":104,"state":"PENDING","gpus":0},
           {"id":105,"state":"PENDING","nodes":["c03"],"gpus":2,"partition":"normal"},
           {"id":106,"state":"PENDING","gpus":0,"partition":"normal,gpu*"},
           {"id":107,"state":"PENDING","nodes":["c03"],"gpus":0,"partition":"gpu"}]
        """
        let legacy = try StatusFeedMapper.snapshot(from: Data((payload + "}").utf8))
        XCTAssertEqual(legacy.nodes.map(\.name), ["g1"])
        XCTAssertEqual(legacy.cpuNodes.map(\.name), ["c03", "c04"])
        XCTAssertEqual(legacy.cpuNodes.last?.partitions, ["normal", "debug"])
        XCTAssertTrue(legacy.cpuNodes.allSatisfy { $0.gres.isEmpty })
        XCTAssertEqual(legacy.cpuNodes.first?.jobs.map(\.id), ["101"])
        XCTAssertTrue(legacy.cpuNodes.last?.jobs.isEmpty == true)
        XCTAssertEqual(legacy.pending.map(\.id), ["104", "105", "106"])
        XCTAssertEqual(legacy.cpuPending.map(\.id), ["103", "107"])

        let modern = try StatusFeedMapper.snapshot(from: Data((payload + #","cpu_jobs":[]}"#).utf8))
        XCTAssertTrue(modern.cpuNodes.allSatisfy { $0.jobs.isEmpty })
        XCTAssertTrue(modern.cpuPending.isEmpty)
        XCTAssertEqual(modern.pending, legacy.pending)
    }

    func testCPUProbeSurvivesCacheRoundTripWithoutLabelingUnprobedHosts() throws {
        let data = Data("""
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","cpu_nodes":[
          {"name":"n11","state":"idle","cpus_total":64,"mem_total_mb":1500000,"cpu_hardware":{
            "vendor":"GenuineIntel","model":"Xeon Platinum 8562Y+","class_label":"Xeon 8562Y+",
            "microarchitecture":"Emerald Rapids","physical_cores":64,"isa":["avx512f","amx_tile"]}},
          {"name":"webmo-1","state":"idle","cpus_total":4}]}
        """.utf8)
        let snapshot = try StatusFeedMapper.snapshot(from: data)
        let cached = try JSONDecoder().decode(ClusterSnapshot.self, from: JSONEncoder().encode(snapshot))
        let node = try XCTUnwrap(cached.cpuNodes.first { $0.name == "n11" })
        XCTAssertEqual(node.cpuHardware?.manufacturer, "Intel")
        XCTAssertEqual(node.cpuHardware?.classLabel, "Xeon 8562Y+")
        XCTAssertEqual(CityVoxelCivic.Foundry(node)?.lanes, 2)
        XCTAssertNil(CityVoxelCivic.Foundry(try XCTUnwrap(cached.cpuNodes.first { $0.name == "webmo-1" })))
    }

    func testHubCPUOnlySnapshotDoesNotRequireGPUNodesOrJobs() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z",
         "cpu_nodes":[{"name":"c03","state":"idle","partitions":["normal"],"cpus_total":64,"cpus_alloc":0}],
         "cpu_jobs":[{"id":"201","state":"PENDING","gpus":0}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8), localPath: "/tmp/test-hub.sock")
        XCTAssertTrue(snapshot.nodes.isEmpty)
        XCTAssertEqual(snapshot.cpuNodes.map(\.name), ["c03"])
        XCTAssertTrue(snapshot.queuePublished)
        XCTAssertTrue(snapshot.gpuPending.isEmpty)
        XCTAssertEqual(snapshot.allCPUPending.map(\.id), ["201"])
        XCTAssertEqual(snapshot.menuBarAvailabilityText, ClusterSnapshot.empty.menuBarAvailabilityText)
        XCTAssertEqual(snapshot.headline, ClusterSnapshot.empty.headline)
    }

    func testPublisherCensusPreservesHealthAllocationAndCoverageSeparately() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:04Z",
         "coverage":{
           "nodes":{"status":"complete","observed_at":"2026-12-05T14:00:00Z"},
           "jobs":{"status":"complete","observed_at":"2026-12-05T14:00:01Z"},
           "node_details":{"status":"partial","observed_at":"2026-12-05T14:00:04Z"},
           "reservations":{"status":"unavailable","observed_at":null}},
         "nodes":[
           {"name":"g1","state":"mixed+maint","gpus":[{"type":"H200","total":4,"used":2}],
            "gpu_usage_source":"slurm_gres_used","last_busy_at":"2026-12-05T13:59:00Z"},
           {"name":"g2","state":"idle*@","gpus_total":2,"gpus_used":0},
           {"name":"g3","state":"idle-","gpus_total":2,"gpus_used":0},
           {"name":"c1","state":"idle","partitions":["normal"],"gpus_total":0,
            "cpus_total":64,"cpus_alloc":0,"cpus_idle":48,"mem_total_mb":512000,"mem_alloc_mb":null}],
         "jobs":[
           {"id":"1","state":"COMPLETING","nodes":["g1","g1"],"partition":"gpu","gres":"gres/gpu:H200:2",
            "allocated_gpus":{"g1":[{"index":0,"type":"H200"},{"index":3,"type":"H200"}]}},
           {"id":"2","state":"SUSPENDED","nodes":["c1"],"partition":"normal","gpus":0},
           {"id":"3","state":"PENDING","partition":"normal","gpus":0,"start_estimate":"2026-12-05T15:00:00Z"}],
         "reservations":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8), localPath: "/tmp/status.json")
        XCTAssertFalse(snapshot.hasMissingHubSchedulerData)
        XCTAssertTrue(snapshot.queuePublished)
        XCTAssertNil(snapshot.reservationNodes)
        XCTAssertNil(snapshot.reservations)
        XCTAssertEqual(snapshot.coverage?["nodes"]?.observedAt, snapshot.generatedAt.addingTimeInterval(-4))
        let gpu = try XCTUnwrap(snapshot.nodes.first { $0.name == "g1" })
        XCTAssertEqual(gpu.schedulerState, "mixed+maint")
        XCTAssertEqual(gpu.stateLabel, "Maintenance")
        XCTAssertEqual(gpu.lastBusyAt, snapshot.generatedAt.addingTimeInterval(-64))
        XCTAssertEqual(gpu.gpuUsageSource, "slurm_gres_used")
        XCTAssertEqual(gpu.jobs.map(\.id), ["1"])
        let job = try XCTUnwrap(gpu.jobs.first)
        XCTAssertEqual(job.gpuRequests, [.init(type: "H200", count: 2)])
        XCTAssertEqual(job.allocatedGPUs?["g1"]?.compactMap(\.index), [0, 3])
        XCTAssertEqual(snapshot.nodes.first { $0.name == "g2" }?.stateLabel, "Not responding")
        XCTAssertEqual(snapshot.nodes.first { $0.name == "g3" }?.stateLabel, "Idle · held for a queued job")
        let cpu = try XCTUnwrap(snapshot.cpuNodes.first)
        XCTAssertEqual(cpu.cpu?.free, 48)
        XCTAssertEqual(cpu.memoryMB, .init(total: 512000, allocated: nil))
        XCTAssertEqual(cpu.jobs.first?.state, "SUSPENDED")
        XCTAssertNil(cpu.jobs.first?.allocatedGPUs)
        XCTAssertEqual(snapshot.cpuPending.first?.startEstimate, ISO8601Parsing.date("2026-12-05T15:00:00Z"))
    }

    func testIncompleteCensusDoesNotRepresentPublishedRowsAsACompleteQueue() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z",
         "coverage":{"nodes":{"status":"complete","observed_at":"2026-12-05T14:00:00Z"},
                     "jobs":{"status":"partial","observed_at":"2026-12-05T14:00:00Z","partitions":["debug"]}},
         "nodes":[],"jobs":[{"id":1,"state":"PENDING","partition":"debug","gpus":0}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        XCTAssertEqual(snapshot.missingHubSchedulerFields, ["snapshot.jobs"])
        XCTAssertEqual(snapshot.coverage?["jobs"]?.partitions, ["debug"])
        XCTAssertFalse(snapshot.queuePublished)
        XCTAssertEqual(snapshot.cpuPending.map(\.id), ["1"])
    }

    // MARK: - Rejections

    func testUnsupportedSchemaIsRejected() {
        let payload = #"{"schema": "colby-gpu-status/2", "nodes": []}"#
        XCTAssertThrowsError(try StatusFeedMapper.snapshot(from: Data(payload.utf8))) { error in
            guard case .unsupportedSchema = error as? StatusFeedError else {
                return XCTFail("expected unsupportedSchema, got \(error)")
            }
        }
    }

    func testMalformedJSONIsRejected() {
        XCTAssertThrowsError(try StatusFeedMapper.snapshot(from: Data("{not json".utf8))) { error in
            guard case .malformedJSON = error as? StatusFeedError else {
                return XCTFail("expected malformedJSON, got \(error)")
            }
        }
    }

    func testNonObjectRootIsRejected() {
        XCTAssertThrowsError(try StatusFeedMapper.snapshot(from: Data("[1, 2]".utf8))) { error in
            XCTAssertEqual(error as? StatusFeedError, .unsupportedRoot)
        }
    }

    func testHTTPClientRejectsAnUnusableURLWithoutTouchingTheNetwork() async {
        do {
            _ = try await HTTPStatusClient().fetch(urlString: "not a url")
            XCTFail("expected a rejection")
        } catch {
            guard case .invalidURL = error as? StatusFeedError else {
                return XCTFail("expected invalidURL, got \(error)")
            }
        }
    }
}

// MARK: - Source selection and polling policy

final class ClusterSourceTests: XCTestCase {
    func testBlankStatusPageDoesNotFallBackToSSH() {
        let source = ClusterSourceResolution.source(kind: "statusPage", url: "   ", host: "login.example.edu")
        XCTAssertEqual(source, .statusPage(url: ""))
        XCTAssertFalse(source.isConfigured)
    }

    func testStatusPageKindUsesTheURLEvenWhenAnSSHHostExists() {
        let source = ClusterSourceResolution.source(
            kind: "statusPage",
            url: "https://example.edu/status.json",
            host: "login.example.edu"
        )
        XCTAssertEqual(source, .statusPage(url: "https://example.edu/status.json"))
        XCTAssertNil(source.sshHost)
        XCTAssertFalse(source.usesSSH)
        XCTAssertTrue(source.isConfigured)
    }

    func testSSHKindIgnoresAConfiguredStatusPage() {
        let source = ClusterSourceResolution.source(
            kind: "ssh",
            url: "https://example.edu/status.json",
            host: "login.example.edu"
        )
        XCTAssertEqual(source, .ssh(host: "login.example.edu"))
        XCTAssertTrue(source.usesSSH)
    }

    func testUnconfiguredSourcesAreNotConfigured() {
        XCTAssertFalse(ClusterSource.ssh(host: "  ").isConfigured)
        XCTAssertFalse(ClusterSource.statusPage(url: "  ").isConfigured)
        XCTAssertFalse(ClusterSource.statusPage(url: "example.edu/status.json").isConfigured)
        XCTAssertTrue(ClusterSource.statusPage(url: "https://example.edu/status.json").isConfigured)
    }

    func testHTTPPollsFasterThanSSHAndBackoffStillCapsAtFifteenMinutes() {
        XCTAssertEqual(RefreshLoopPolicy.minimumInterval(forSource: .ssh(host: "h")), 60)
        XCTAssertEqual(RefreshLoopPolicy.minimumInterval(forSource: .statusPage(url: "https://e/status.json")), 30)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 20, consecutiveFailures: 0, minimum: 30), 30)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 20, consecutiveFailures: 1, minimum: 30), 60)

        XCTAssertEqual(
            RefreshLoopPolicy.effectiveInterval(5, minimum: RefreshLoopPolicy.minimumInterval(forSource: .statusPage(url: "u"))),
            30
        )
        XCTAssertEqual(
            RefreshLoopPolicy.effectiveInterval(45, minimum: RefreshLoopPolicy.minimumInterval(forSource: .statusPage(url: "u"))),
            45
        )
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 30, consecutiveFailures: 6), 900)
    }

    func testConfiguredStatusPageSchedulesAndAnUnsetOneDoesNot() {
        XCTAssertTrue(RefreshConfiguration(
            source: .statusPage(url: "https://example.edu/status.json"), enabled: true, interval: 30
        ).schedulesRefresh)
        XCTAssertFalse(RefreshConfiguration(
            source: .statusPage(url: "  "), enabled: true, interval: 30
        ).schedulesRefresh)
    }
}
