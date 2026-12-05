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
        XCTAssertEqual(snapshot.menuBarSummary.text, "4/15 · 9 unknown")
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
        XCTAssertEqual(snapshot.menuBarSummary.text, "Unknown")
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
        XCTAssertEqual(
            RefreshLoopPolicy(configuration: RefreshConfiguration(
                source: .statusPage(url: "https://example.edu/status.json"),
                enabled: true,
                interval: 30
            )),
            .refreshAndSchedule
        )
        XCTAssertEqual(
            RefreshLoopPolicy(configuration: RefreshConfiguration(
                source: .statusPage(url: "  "),
                enabled: true,
                interval: 30
            )),
            .refreshOnce
        )
    }
}
