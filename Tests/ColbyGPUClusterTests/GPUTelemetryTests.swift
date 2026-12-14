import Foundation
import XCTest
@testable import ColbyGPUCluster

final class GPUTelemetryParsingTests: XCTestCase {
    /// A state ledger shaped as `telemetry.last_poll.result.samples`, with a
    /// device that reported no utilization and devices that legitimately reported zero.
    private let ledgerJSON = """
    {
      "run_id": "example-poll",
      "schema_version": 1,
      "updated_at": 1788968455.64473,
      "telemetry": {
        "poll_count": 41,
        "last_poll": {
          "observed_at": 1787701369.510228,
          "outcome": "success",
          "result": {
            "sample_count": 1,
            "samples": [
              {
                "timestamp": "2026-08-25T23:42:49.503911+00:00",
                "gpu_count": 4,
                "node_count": 2,
                "nodes": [
                  {
                    "node": "n1",
                    "gpu_count": 2,
                    "gpus": [
                      {"index": 0, "name": "NVIDIA A100 80GB PCIe", "utilization_percent": 0.0,
                       "memory_used_mib": 39913.0, "memory_total_mib": 81920.0,
                       "power_draw_watts": 66.75, "temperature_celsius": 44.0},
                      {"index": 1, "name": "NVIDIA A100 80GB PCIe", "utilization_percent": 0.0,
                       "memory_used_mib": 0.0, "memory_total_mib": 81920.0,
                       "power_draw_watts": 47.25, "temperature_celsius": 51.0}
                    ]
                  },
                  {
                    "node": "n10",
                    "gpu_count": 2,
                    "gpus": [
                      {"index": 0, "name": "NVIDIA A100 80GB PCIe", "utilization_percent": null,
                       "memory_used_mib": 136.0, "memory_total_mib": 81920.0,
                       "power_draw_watts": 41.59, "temperature_celsius": 23.0},
                      {"index": 1, "name": "NVIDIA A100 80GB PCIe", "utilization_percent": 98.0,
                       "memory_used_mib": 80585.0, "memory_total_mib": 81920.0,
                       "power_draw_watts": 309.62, "temperature_celsius": 64.0}
                    ]
                  }
                ]
              }
            ]
          }
        }
      }
    }
    """

    func testNestedLedgerProjectionParsesSampleTimestampAndNodes() throws {
        let snapshot = try GPUTelemetryReader.snapshot(
            from: Data(ledgerJSON.utf8),
            sourcePath: "/tmp/example-telemetry.json"
        )

        // The sample's own timestamp, not the ledger's much newer `updated_at`.
        XCTAssertEqual(
            snapshot.sampledAt?.timeIntervalSince1970 ?? .nan,
            1_787_701_369.503911,
            accuracy: 0.0005
        )
        XCTAssertEqual(snapshot.nodes.keys.sorted(), ["n1", "n10"])
        XCTAssertNil(snapshot.readError)
    }

    func testReportedZeroUtilizationIsMeasuredNotMissing() throws {
        let snapshot = try GPUTelemetryReader.snapshot(from: Data(ledgerJSON.utf8), sourcePath: nil)
        let node = try XCTUnwrap(snapshot.nodes["n1"])

        XCTAssertEqual(node.utilizationPercent, 0)
        XCTAssertEqual(node.reportingDeviceCount, 2)
        XCTAssertFalse(node.isPartial)
        // A device sitting at 0 MiB used is a measurement, not an absent reading.
        XCTAssertEqual(node.devices[1].memoryUsedMiB, 0)
        XCTAssertEqual(node.memoryUsedMiB, 39_913)
        XCTAssertEqual(node.memoryTotalMiB, 163_840)
    }

    func testNullUtilizationIsExcludedFromMeanAndFlaggedPartial() throws {
        let snapshot = try GPUTelemetryReader.snapshot(from: Data(ledgerJSON.utf8), sourcePath: nil)
        let node = try XCTUnwrap(snapshot.nodes["n10"])

        XCTAssertNil(node.devices[0].utilizationPercent)
        XCTAssertEqual(node.utilizationPercent, 98)
        XCTAssertEqual(node.reportingDeviceCount, 1)
        XCTAssertEqual(node.deviceCount, 2)
        XCTAssertTrue(node.isPartial)
        // Memory and power coverage is complete even though utilization coverage is not.
        XCTAssertEqual(node.memoryUsedMiB, 80_721)
        XCTAssertEqual(try XCTUnwrap(node.powerDrawWatts), 351.21, accuracy: 0.001)
        XCTAssertEqual(node.temperatureCelsius, 64)
    }

    func testIncompleteMetricCoverageWithholdsSumsInsteadOfTreatingNullAsZero() {
        let node = GPUNodeTelemetry(
            name: "n7",
            devices: [
                GPUDeviceTelemetry(
                    index: 0,
                    name: "L4",
                    utilizationPercent: 10,
                    memoryUsedMiB: 100,
                    memoryTotalMiB: 23_034,
                    powerDrawWatts: 15.8,
                    temperatureCelsius: 27
                ),
                GPUDeviceTelemetry(
                    index: 1,
                    name: "L4",
                    utilizationPercent: 30,
                    memoryUsedMiB: 200,
                    memoryTotalMiB: nil,
                    powerDrawWatts: nil,
                    temperatureCelsius: nil
                ),
            ]
        )

        XCTAssertEqual(node.utilizationPercent, 20)
        XCTAssertFalse(node.isPartial)
        XCTAssertNil(node.memoryUsedMiB)
        XCTAssertNil(node.memoryTotalMiB)
        XCTAssertNil(node.powerDrawWatts)
        XCTAssertEqual(node.reportedPower?.watts, 15.8)
        XCTAssertEqual(node.reportedPower?.count, 1)
        XCTAssertEqual(node.reportedMemory?.used, 100)
        XCTAssertEqual(node.reportedMemory?.total, 23_034)
        XCTAssertEqual(node.reportedMemory?.count, 1)
        // A maximum stays meaningful under partial coverage.
        XCTAssertEqual(node.temperatureCelsius, 27)
    }

    func testNewestSampleChosenByTimestampNotArrayOrder() throws {
        let payload = """
        {"samples": [
          {"timestamp": "2026-08-25T23:42:49.503911+00:00",
           "nodes": [{"node": "newest", "gpus": [{"index": 0, "utilization_percent": 42.0}]}]},
          {"timestamp": "2026-08-25T23:00:00.000000+00:00",
           "nodes": [{"node": "middle", "gpus": [{"index": 0, "utilization_percent": 1.0}]}]},
          {"timestamp": "2026-08-25T22:00:00.000000+00:00",
           "nodes": [{"node": "oldest", "gpus": [{"index": 0, "utilization_percent": 2.0}]}]}
        ]}
        """

        let snapshot = try GPUTelemetryReader.snapshot(from: Data(payload.utf8), sourcePath: nil)

        XCTAssertEqual(snapshot.nodes.keys.sorted(), ["newest"])
        XCTAssertEqual(
            snapshot.sampledAt?.timeIntervalSince1970 ?? .nan,
            1_787_701_369.503911,
            accuracy: 0.0005
        )
    }

    func testBareSampleIsSupported() throws {
        let bare = """
        {"timestamp": "2026-08-25T23:00:00Z",
         "nodes": [{"node": "n2", "gpus": [{"index": 0, "utilization_percent": 5.0}]}]}
        """

        let snapshot = try GPUTelemetryReader.snapshot(from: Data(bare.utf8), sourcePath: nil)

        XCTAssertEqual(snapshot.nodes["n2"]?.utilizationPercent, 5)
        XCTAssertEqual(snapshot.sampledAt, Date(timeIntervalSince1970: 1_787_698_800))
    }

    func testImplausibleOrNonNumericReadingsBecomeUnknownWhileTheDeviceStaysVisible() throws {
        let payload = """
        {"timestamp": "2026-08-25T23:00:00Z",
         "nodes": [{"node": "n2", "gpus": [
           {"index": 0, "name": "A100", "utilization_percent": 128.0, "memory_used_mib": -1.0},
           {"index": 1, "name": "A100", "utilization_percent": "98"}
         ]}]}
        """

        let snapshot = try GPUTelemetryReader.snapshot(from: Data(payload.utf8), sourcePath: nil)
        let node = try XCTUnwrap(snapshot.nodes["n2"])

        XCTAssertEqual(node.deviceCount, 2)
        XCTAssertEqual(node.reportingDeviceCount, 0)
        XCTAssertNil(node.utilizationPercent)
        XCTAssertNil(node.devices[0].memoryUsedMiB)
        XCTAssertTrue(node.isPartial)
    }

    func testMissingFractionalAndInvalidIndicesNeverClaimAPhysicalSlot() throws {
        let payload = """
        {"timestamp": "2026-08-25T23:00:00Z", "nodes": [
          {"node":"n2","gpus":[{"utilization_percent":10},{"index":1.9,"utilization_percent":20},
            {"index":-3,"utilization_percent":30},{"index":0,"utilization_percent":80}]}
        ]}
        """
        let snapshot = try GPUTelemetryReader.snapshot(from: Data(payload.utf8), sourcePath: nil)
        let node = try XCTUnwrap(snapshot.nodes["n2"])
        XCTAssertEqual(node.utilizationPercent, 35)
        XCTAssertEqual(node.device(at: 0)?.utilizationPercent, 80)
        XCTAssertNil(node.device(at: 1))
        XCTAssertEqual(node.devices.compactMap(\.index), [0])
    }

    func testDuplicateNodeAndDeviceEntriesDoNotDoubleCountCoverage() throws {
        let payload = """
        {"timestamp": "2026-08-25T23:00:00Z", "nodes": [
          {"node": "n2", "gpus": [
            {"index": 0, "utilization_percent": 50.0, "memory_used_mib": 10.0, "memory_total_mib": 100.0}
          ]},
          {"node": "n2", "gpus": [
            {"index": 0, "utilization_percent": 50.0, "memory_used_mib": 10.0, "memory_total_mib": 100.0},
            {"index": 1, "utilization_percent": 100.0, "memory_used_mib": 20.0, "memory_total_mib": 100.0}
          ]}
        ]}
        """

        let snapshot = try GPUTelemetryReader.snapshot(from: Data(payload.utf8), sourcePath: nil)
        let node = try XCTUnwrap(snapshot.nodes["n2"])

        XCTAssertEqual(node.deviceCount, 2)
        XCTAssertEqual(node.devices.map(\.index), [0, 1])
        XCTAssertEqual(node.utilizationPercent, 75)
        XCTAssertEqual(node.memoryUsedMiB, 30)
    }

    func testUnsupportedShapeIsReportedRatherThanReturningEmptyData() {
        let payload = #"{"jobs": [], "nodes": {"n1": "idle"}}"#

        XCTAssertThrowsError(
            try GPUTelemetryReader.snapshot(from: Data(payload.utf8), sourcePath: nil)
        ) { error in
            guard case .unsupportedShape = error as? GPUTelemetryError else {
                return XCTFail("expected unsupportedShape, got \(error)")
            }
        }
    }

    func testMalformedJSONIsReported() {
        XCTAssertThrowsError(
            try GPUTelemetryReader.snapshot(from: Data("{not json".utf8), sourcePath: nil)
        ) { error in
            guard case .malformedJSON = error as? GPUTelemetryError else {
                return XCTFail("expected malformedJSON, got \(error)")
            }
        }
    }

    func testLedgerWithoutRecordedPollIsEmptyNotAnError() throws {
        let payload = #"{"telemetry": {"poll_count": 0, "last_poll": null}, "updated_at": 1788968455.6}"#

        let snapshot = try GPUTelemetryReader.snapshot(from: Data(payload.utf8), sourcePath: nil)

        XCTAssertNil(snapshot.sampledAt)
        XCTAssertTrue(snapshot.nodes.isEmpty)
        XCTAssertEqual(snapshot.freshness(at: Date()), .unavailable)
    }

    func testMissingFileIsReportedAsAReadFailure() async {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString).json").path

        do {
            _ = try await GPUTelemetryReader.read(path: path)
            XCTFail("expected a read failure")
        } catch {
            XCTAssertEqual(error as? GPUTelemetryError, .missingFile(path: path))
        }
    }

}

final class GPUTelemetryFreshnessTests: XCTestCase {
    private let sampledAt = Date(timeIntervalSince1970: 1_787_701_369)

    private func snapshot(readError: String? = nil) -> GPUTelemetrySnapshot {
        GPUTelemetrySnapshot(
            sampledAt: sampledAt,
            nodes: ["n1": GPUNodeTelemetry(name: "n1", devices: [])],
            readError: readError
        )
    }

    func testFreshWindowBoundaries() {
        let reading = snapshot()

        XCTAssertEqual(reading.freshness(at: sampledAt.addingTimeInterval(60)), .fresh)
        XCTAssertEqual(reading.freshness(at: sampledAt.addingTimeInterval(60.5)), .stale)
        // Small clock skew is tolerated; a sample from the far future is not believable.
        XCTAssertEqual(reading.freshness(at: sampledAt.addingTimeInterval(-5)), .fresh)
        XCTAssertEqual(reading.freshness(at: sampledAt.addingTimeInterval(-6)), .unavailable)
    }

    func testReadFailureMakesAnOtherwiseLiveReadingStale() {
        let failed = snapshot().markingReadError("permission denied")

        XCTAssertEqual(failed.freshness(at: sampledAt.addingTimeInterval(1)), .stale)
        XCTAssertEqual(GPUTelemetrySnapshot.empty.freshness(at: sampledAt), .unavailable)
    }

    /// The inspector shows the telemetry section only when a reading is attached,
    /// so "nothing configured" and "configured but broken" must be distinct.
    func testEmptinessReflectsWhetherATelemetryFileIsAttached() {
        XCTAssertTrue(GPUTelemetrySnapshot.empty.isEmpty)
        XCTAssertFalse(snapshot().isEmpty)

        // A failed read still counts as attached: the user picked a file, and the
        // inspector has to be able to say it could not be read.
        let failed = GPUTelemetrySnapshot(
            readError: "no such file",
            sourcePath: "/tmp/example-telemetry.json"
        )
        XCTAssertFalse(failed.isEmpty)
    }
}

@MainActor
final class GPUTelemetryStoreTests: XCTestCase {
    private func reading(node: String, at seconds: TimeInterval = 1_787_701_369) -> GPUTelemetrySnapshot {
        GPUTelemetrySnapshot(
            sampledAt: Date(timeIntervalSince1970: seconds),
            nodes: [node: GPUNodeTelemetry(
                name: node,
                devices: [GPUDeviceTelemetry(index: 0, name: "A100", utilizationPercent: 42)]
            )]
        )
    }

    func testOrdinaryRefreshLoadsLocalFeedEvenWhenTheSchedulerFetchFails() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        preferences.gpuTelemetryPath = "/tmp/feed.json"
        let expected = reading(node: "n1")
        let store = ClusterStore(
            fetchSnapshot: { _ in throw ClusterClientError.sshFailed(code: 255, message: "unreachable") },
            preferences: preferences,
            readGPUTelemetry: { _ in expected }
        )

        await store.refresh(host: "colby")

        XCTAssertNotNil(store.errorMessage)
        XCTAssertEqual(store.gpuTelemetry, expected)
    }

    func testSeparateTelemetryEnrichesUnknownVRAMAndClearsOnUnbind() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        preferences.gpuTelemetryPath = "/tmp/feed.json"
        let payload = """
        {"schema":"colby-gpu-status/1",
         "nodes":[{"name":"n1","state":"idle","gpus":[{"type":"B200","total":1,"used":0}]}],
         "jobs":[]}
        """
        let scheduler = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let measured = GPUTelemetrySnapshot(
            sampledAt: Date(),
            nodes: ["n1": GPUNodeTelemetry(
                name: "n1", devices: [GPUDeviceTelemetry(index: 0, name: "NVIDIA B200", memoryTotalMiB: 184320)]
            )]
        )
        let store = ClusterStore(
            fetchSnapshot: { _ in scheduler }, preferences: preferences,
            readGPUTelemetry: { _ in measured }
        )
        await store.refresh(host: "colby")
        XCTAssertEqual(store.snapshot.nodes.first?.gres.first?.vramGB, 180)
        preferences.gpuTelemetryHost = ""
        await store.refreshGPUTelemetry(host: "colby")
        XCTAssertEqual(store.snapshot.nodes.first?.gres.first?.vramGB, 0)
    }

    func testSSHReadsRemoteTelemetryWithoutALocalFileAndEnrichesVRAM() async throws {
        let preferences = AppPreferences(defaults: nil)
        let now = Date(timeIntervalSince1970: 1_787_701_369)
        let remote = measuredReading(at: now.addingTimeInterval(-10), memoryMiB: 184_320)
        let scheduler = try sshSnapshot(at: now, remote: remote)
        let store = ClusterStore(
            fetchSnapshot: { _ in scheduler }, preferences: preferences,
            telemetryNow: { now },
            readGPUTelemetry: { _ in
                XCTFail("An unconfigured local file must not be read")
                return .empty
            }
        )
        await store.refresh(host: "colby")

        XCTAssertEqual(store.snapshot.telemetry, remote)
        XCTAssertEqual(store.gpuTelemetry, remote)
        XCTAssertEqual(store.gpuTelemetry.freshness(at: now), .fresh)
        XCTAssertEqual(
            GPUTelemetrySummaryView.compactSampleText(
                freshness: store.gpuTelemetry.freshness(at: now), sampledAt: store.gpuTelemetry.sampledAt, now: now
            ),
            "Live · 10s ago"
        )
        XCTAssertEqual(store.snapshot.nodes.first?.vramGB, 180)
    }

    func testSSHChoosesNewerValidSampleAndUsesTheSameReadingForVRAM() async throws {
        let now = Date(timeIntervalSince1970: 1_787_701_369)
        let local = measuredReading(at: now.addingTimeInterval(-20), memoryMiB: 163_840)
        let cases: [(String, Date, Double)] = [
            ("remote newer", now.addingTimeInterval(-10), 180),
            ("local newer", now.addingTimeInterval(-30), 160),
            ("equal timestamps", now.addingTimeInterval(-20), 160),
            ("invalid future timestamp", .distantFuture, 160),
        ]
        for (label, timestamp, expectedVRAM) in cases {
            let preferences = AppPreferences(defaults: nil)
            preferences.gpuTelemetryHost = "colby"
            preferences.gpuTelemetryPath = "/tmp/feed.json"
            let remote = measuredReading(at: timestamp, memoryMiB: 184_320)
            let scheduler = try sshSnapshot(at: now, remote: remote)
            let store = ClusterStore(
                fetchSnapshot: { _ in scheduler }, preferences: preferences,
                telemetryNow: { now },
                readGPUTelemetry: { _ in local }
            )
            await store.refresh(host: "colby")
            XCTAssertEqual(store.gpuTelemetry, expectedVRAM == 180 ? remote : local, label)
            XCTAssertEqual(store.snapshot.nodes.first?.vramGB, expectedVRAM, label)
        }
    }

    func testMissingLocalFileDoesNotMarkRemoteReadStaleAndSourceChangeDropsIt() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        preferences.gpuTelemetryPath = "/tmp/missing.json"
        let now = Date(timeIntervalSince1970: 1_787_701_369)
        let remote = measuredReading(at: now, memoryMiB: 184_320)
        let scheduler = try sshSnapshot(at: now, remote: remote)
        let store = ClusterStore(
            fetchSnapshot: { $0.sshHost == "colby" ? scheduler : .empty },
            preferences: preferences,
            telemetryNow: { now },
            readGPUTelemetry: { throw GPUTelemetryError.missingFile(path: $0) }
        )
        await store.refresh(host: "colby")
        XCTAssertEqual(store.gpuTelemetry, remote)
        XCTAssertEqual(store.gpuTelemetry.freshness(at: now), .fresh)

        await store.refresh(host: "other-cluster")
        XCTAssertEqual(store.gpuTelemetry, .empty)
        XCTAssertNil(store.snapshot.telemetry)
    }

    private func measuredReading(at date: Date, memoryMiB: Double) -> GPUTelemetrySnapshot {
        GPUTelemetrySnapshot(
            sampledAt: date,
            nodes: ["n1": GPUNodeTelemetry(
                name: "n1", devices: [GPUDeviceTelemetry(index: 0, name: "NVIDIA B200", memoryTotalMiB: memoryMiB)]
            )]
        )
    }

    private func sshSnapshot(at date: Date, remote: GPUTelemetrySnapshot) throws -> ClusterSnapshot {
        var snapshot = try SlurmParser.parseSnapshot("""
        ===SINFO===
        n1|idle|gpu:B200:1|gpu:B200:0
        ===SQUEUE===
        ===RC=== 0 0
        """, now: date)
        snapshot.telemetry = remote
        return snapshot
    }

    func testReadFailureKeepsTheLastGoodReadingVisiblyStale() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        preferences.gpuTelemetryPath = "/tmp/feed.json"
        let good = reading(node: "n1")
        let failures = FailureSwitch()
        let store = ClusterStore(
            fetchSnapshot: { _ in .empty },
            preferences: preferences,
            readGPUTelemetry: { _ in
                if await failures.shouldFail {
                    throw GPUTelemetryError.unreadable(path: "/tmp/feed.json", reason: "permission denied")
                }
                return good
            }
        )

        await store.refreshGPUTelemetry(host: "colby")
        await failures.fail()
        await store.refreshGPUTelemetry(host: "colby")

        XCTAssertEqual(store.gpuTelemetry.nodes["n1"], good.nodes["n1"])
        XCTAssertEqual(store.gpuTelemetry.sampledAt, good.sampledAt)
        XCTAssertNotNil(store.gpuTelemetry.readError)
        XCTAssertEqual(
            store.gpuTelemetry.freshness(at: Date(timeIntervalSince1970: 1_787_701_370)),
            .stale
        )
    }

    func testFeedBoundToAnotherHostIsNotShown() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        preferences.gpuTelemetryPath = "/tmp/feed.json"
        let colbyReading = reading(node: "n1")
        let store = ClusterStore(
            fetchSnapshot: { _ in .empty },
            preferences: preferences,
            readGPUTelemetry: { _ in colbyReading }
        )

        await store.refreshGPUTelemetry(host: "colby")
        XCTAssertFalse(store.gpuTelemetry.nodes.isEmpty)

        await store.refreshGPUTelemetry(host: "other-cluster")

        XCTAssertEqual(store.gpuTelemetry, .empty)
    }

    func testSourceChangeDropsOldAttributionAndIgnoresTheLateRead() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        preferences.gpuTelemetryPath = "/tmp/feed-a.json"
        let slowReadStarted = Gate()
        let releaseSlowRead = Gate()
        let oldReading = reading(node: "old-cluster-node")
        let newReading = reading(node: "new-cluster-node", at: 1_787_701_400)
        let store = ClusterStore(
            fetchSnapshot: { _ in .empty },
            preferences: preferences,
            readGPUTelemetry: { path in
                guard path == "/tmp/feed-a.json" else { return newReading }
                await slowReadStarted.open()
                await releaseSlowRead.wait()
                return oldReading
            }
        )

        let slowRefresh = Task { await store.refreshGPUTelemetry(host: "colby") }
        await slowReadStarted.wait()
        preferences.gpuTelemetryPath = "/tmp/feed-b.json"
        await store.refreshGPUTelemetry(host: "colby")
        await releaseSlowRead.open()
        await slowRefresh.value

        XCTAssertEqual(store.gpuTelemetry.nodes.keys.sorted(), ["new-cluster-node"])
        XCTAssertEqual(store.gpuTelemetry.sampledAt, newReading.sampledAt)
    }

    func testBindingChangedDuringPendingReadDropsTheLateResult() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        preferences.gpuTelemetryPath = "/tmp/feed.json"
        let slowReadStarted = Gate()
        let releaseSlowRead = Gate()
        let pendingReading = reading(node: "colby-node")
        let store = ClusterStore(
            fetchSnapshot: { _ in .empty },
            preferences: preferences,
            readGPUTelemetry: { _ in
                await slowReadStarted.open()
                await releaseSlowRead.wait()
                return pendingReading
            }
        )

        let slowRefresh = Task { await store.refreshGPUTelemetry(host: "colby") }
        await slowReadStarted.wait()
        // A read may finish after the edit but before the replacement's debounce ends.
        preferences.gpuTelemetryHost = "other-cluster"
        await releaseSlowRead.open()
        await slowRefresh.value
        XCTAssertEqual(store.gpuTelemetry, .empty)

        await store.refreshGPUTelemetry(host: "colby")
        XCTAssertEqual(store.gpuTelemetry, .empty)
    }

    func testClearedBindingHidesReadingsAndDoesNotReadTheFeed() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        preferences.gpuTelemetryPath = "/tmp/feed.json"
        let counter = ReadCounter()
        let colbyReading = reading(node: "n1")
        let store = ClusterStore(
            fetchSnapshot: { _ in .empty },
            preferences: preferences,
            readGPUTelemetry: { _ in
                _ = await counter.record()
                return colbyReading
            }
        )

        await store.refreshGPUTelemetry(host: "colby")
        XCTAssertFalse(store.gpuTelemetry.nodes.isEmpty)
        let readsWhileBound = await counter.count

        // An empty binding is unconfigured, not a wildcard.
        preferences.gpuTelemetryHost = ""
        await store.refreshGPUTelemetry(host: "colby")

        XCTAssertEqual(store.gpuTelemetry, .empty)
        let readsAfterClearing = await counter.count
        XCTAssertEqual(readsAfterClearing, readsWhileBound)
    }

    func testUnconfiguredTelemetryPathHidesReadingsAndNeverReads() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        let counter = ReadCounter()
        let value = reading(node: "n1")
        let store = ClusterStore(
            fetchSnapshot: { _ in .empty },
            preferences: preferences,
            readGPUTelemetry: { _ in
                _ = await counter.record()
                return value
            }
        )

        await store.refreshGPUTelemetry(host: "colby")

        XCTAssertEqual(store.gpuTelemetry, .empty)
        let reads = await counter.count
        XCTAssertEqual(reads, 0, "an empty telemetry path is disabled, not a default file")
    }

    func testLatestRefreshWinsWhenReadsOfTheSameSourceOverlap() async throws {
        let preferences = AppPreferences(defaults: nil)
        preferences.gpuTelemetryHost = "colby"
        preferences.gpuTelemetryPath = "/tmp/feed.json"
        let slowReadStarted = Gate()
        let releaseSlowRead = Gate()
        let order = ReadCounter()
        let stale = reading(node: "first-request", at: 1_787_701_000)
        let latest = reading(node: "second-request", at: 1_787_701_400)
        let store = ClusterStore(
            fetchSnapshot: { _ in .empty },
            preferences: preferences,
            readGPUTelemetry: { _ in
                guard await order.record() > 1 else {
                    await slowReadStarted.open()
                    await releaseSlowRead.wait()
                    return stale
                }
                return latest
            }
        )

        let firstRefresh = Task { await store.refreshGPUTelemetry(host: "colby") }
        await slowReadStarted.wait()
        await store.refreshGPUTelemetry(host: "colby")
        await releaseSlowRead.open()
        await firstRefresh.value

        XCTAssertEqual(store.gpuTelemetry.nodes.keys.sorted(), ["second-request"])
        XCTAssertEqual(store.gpuTelemetry.sampledAt, latest.sampledAt)
    }
}

private actor FailureSwitch {
    private(set) var shouldFail = false

    func fail() {
        shouldFail = true
    }
}

private actor ReadCounter {
    private(set) var count = 0

    @discardableResult
    func record() -> Int {
        count += 1
        return count
    }
}

/// One-shot async gate used to order the concurrent-read regression deterministically.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}
