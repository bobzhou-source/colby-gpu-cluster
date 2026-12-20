import Foundation
import XCTest
@testable import ColbyGPUCluster
import CoreGraphics
import SwiftUI

final class DurationTelemetryTests: XCTestCase {
    func testNodeTrendDecodesLastActiveAtWithoutRequiringItInOldSnapshots() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let present = #"{"last_active_at":"2026-08-25T23:00:00Z"}"#
        let absent = #"{"duty30m":0.25}"#

        let trend = try decoder.decode(NodeTrend.self, from: Data(present.utf8))
        XCTAssertEqual(trend.lastActiveAt, Date(timeIntervalSince1970: 1_787_698_800))
        let legacy = try decoder.decode(NodeTrend.self, from: Data(absent.utf8))
        XCTAssertNil(legacy.lastActiveAt)
        XCTAssertEqual(legacy.duty30m, 0.25)
    }

    func testHostGaugesRemainDistinctFromAllocationAndRoundTripWithoutFallbacks() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","coverage":{"node_details":{"status":"partial","observed_at":"2026-08-25T23:00:00Z"}},
         "nodes":[{"name":"g","state":"idle","gpus_total":1,"gpus_used":0,"cpu_load":0,"mem_free_mb":0,
                   "mem_alloc_mb":12,"mem_total_mb":800,"real_memory_mb":900,"boot_time":"2026-08-15T19:00:00-04:00"},
                  {"name":"old","state":"idle","gpus_total":1,"cpu_load":true,"mem_free_mb":-1,"real_memory_mb":0}],
         "cpu_nodes":[{"name":"c","state":"idle","cpus_total":2,"cpus_alloc":0,"cpu_load":12.5,"mem_free_mb":35}],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let saved = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(ClusterSnapshot.self, from: saved)
        let gpu = try XCTUnwrap(decoded.nodes.first { $0.name == "g" })
        XCTAssertEqual(gpu.hostTelemetry?.loadAverage, 0)
        XCTAssertEqual(gpu.hostTelemetry?.freeMB, 0)
        XCTAssertEqual(gpu.hostTelemetry?.configuredMB, 900)
        XCTAssertEqual(gpu.hostTelemetry?.bootTime, ISO8601Parsing.date("2026-08-15T23:00:00Z"))
        XCTAssertEqual(gpu.hostTelemetry?.observedAt, ISO8601Parsing.date("2026-08-25T23:00:00Z"))
        XCTAssertEqual(gpu.memoryMB?.allocated, 12)
        XCTAssertEqual(gpu.memoryMB?.total, 800)
        XCTAssertNil(decoded.nodes.first { $0.name == "old" }?.hostTelemetry)
        let island = try XCTUnwrap(CityScape.build(snapshot: decoded).plots.first { $0.node.name == "c" })
        XCTAssertEqual(island.facts.hostTelemetry?.loadAverage, 12.5)
        XCTAssertEqual(island.facts.allocatedCompute, 0)
        let unavailable = payload.replacingOccurrences(of: "partial", with: "unavailable")
        let missing = try StatusFeedMapper.snapshot(from: Data(unavailable.utf8))
        XCTAssertTrue(missing.nodes.allSatisfy { $0.hostTelemetry == nil })
    }

    func testMemoryThermometerRequiresItsOwnSensor() throws {
        let payload = """
        {"timestamp":"2026-08-25T23:00:00Z","nodes":[{"node":"g","gpus":[
          {"index":0,"temperature_celsius":90,"power_draw_watts":0},
          {"index":1,"temperature_memory_celsius":61.5,"power_draw_watts":200,"power_limit_watts":400},
          {"index":2,"temperature_memory_celsius":"N/A"},
          {"index":3,"temperature_celsius":72,"temperature_memory_celsius":null}]}]}
        """
        let readings = try GPUTelemetryReader.snapshot(from: Data(payload.utf8), sourcePath: nil)
        let host = try XCTUnwrap(readings.nodes["g"])
        let first = SlotTelemetry(device: try XCTUnwrap(host.device(at: 0)))
        XCTAssertNil(first.memoryTemperatureCelsius)
        XCTAssertEqual(first.powerWattsPerDevice, 0)
        XCTAssertTrue(first.memoryThermometer.contains("unavailable (not collected)"))
        let second = SlotTelemetry(device: try XCTUnwrap(host.device(at: 1)))
        XCTAssertNil(second.temperatureCelsius)
        XCTAssertEqual(second.memoryTemperatureCelsius, 61.5)
        XCTAssertEqual(second.limitWattsPerDevice, 400)
        XCTAssertEqual(SlotTelemetry(node: host).memoryTemperatureCelsius, 61.5)
        XCTAssertNil(try XCTUnwrap(host.device(at: 2)).memoryTemperatureCelsius)
        let unsupported = SlotTelemetry(device: try XCTUnwrap(host.device(at: 3)))
        XCTAssertNil(unsupported.memoryTemperatureCelsius)
        XCTAssertTrue(unsupported.memoryThermometer.contains("unavailable (not collected)"))
    }

    func testStatusFeedKeepsLastActiveAtWhenItIsTheOnlyTrend() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"n15","state":"reserved","gpus_total":4,"gpus_used":4,
           "trend":{"last_active_at":"2026-08-25T19:00:00.500000-04:00"}},
          {"name":"n16","state":"idle","gpus_total":4,"gpus_used":0}
        ],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8),
                                                      now: Date(timeIntervalSince1970: 1_787_763_600))
        let updated = try XCTUnwrap(snapshot.nodes.first { $0.name == "n15" })
        let legacy = try XCTUnwrap(snapshot.nodes.first { $0.name == "n16" })
        XCTAssertEqual(updated.trend?.lastActiveAt, Date(timeIntervalSince1970: 1_787_698_800.5))
        XCTAssertNil(legacy.trend)
    }

    func testDurationDepthAndBlendIncreaseFromMinutesToMonths() {
        var duration = DurationIntegrator()
        for seconds: Double in [60, 3_600, 86_400, 604_800, 2_592_000] {
            let before = duration
            duration.step(drive: 1, dt: seconds - before.age, decayHalfLife: 60)
            XCTAssertEqual(duration.age, seconds)
            XCTAssertGreaterThan(duration.depth(tau: 60), before.depth(tau: 60))
            XCTAssertGreaterThan(duration.blend(tau: 60), before.blend(tau: 60))
            XCTAssertLessThan(duration.blend(tau: 60), 1)
        }
    }

    func testDurationDecaysByElapsedTimeAndSettlesAtZero() {
        var duration = DurationIntegrator()
        duration.seed(8)
        duration.step(drive: 0, dt: 5, decayHalfLife: 10)
        XCTAssertEqual(duration.age, 8 / sqrt(2), accuracy: 1e-12)
        duration.step(drive: -1, dt: 5, decayHalfLife: 10)
        XCTAssertEqual(duration.age, 4, accuracy: 1e-12)
        duration.step(drive: 0, dt: 210, decayHalfLife: 10)
        XCTAssertEqual(duration.age, 4 / 2_097_152, accuracy: 1e-12)
        duration.step(drive: 0, dt: 10, decayHalfLife: 10)
        XCTAssertEqual(duration.age, 0)
        XCTAssertEqual(duration.blend(tau: 60), 0)
    }

    func testDurationPreservesAnEighteenHourColdSeed() {
        let capturedAt = Date(timeIntervalSince1970: 1_787_763_600)
        let lastActiveAt = Date(timeIntervalSince1970: 1_787_698_800)
        var duration = DurationIntegrator()
        duration.seed(capturedAt.timeIntervalSince(lastActiveAt))
        XCTAssertEqual(duration.age, 64_800)
        XCTAssertEqual(duration.depth(tau: 3_600), log(19), accuracy: 1e-12)
        duration.seed(.infinity)
        duration.seed(.nan)
        XCTAssertEqual(duration.age, 64_800)
        duration.step(drive: 0.5, dt: 10, riseScale: 2, decayHalfLife: 60)
        XCTAssertEqual(duration.age, 64_810)
        duration.seed(-1)
        XCTAssertEqual(duration.age, 0)
    }

    func testDurationBankAxesStayIndependentAndUnwindToZero() {
        var bank = DurationBank.zero
        for axis in DurationBank.Axis.allCases {
            XCTAssertEqual(bank[axis].blend(tau: 60), 0)
            bank[axis].step(drive: 0, dt: 60, decayHalfLife: 10)
            bank[axis].step(drive: 0.25, dt: Double(axis.rawValue + 1) / (axis.rawValue < 7 ? 1 : 3), decayHalfLife: 10)
        }
        for axis in DurationBank.Axis.allCases {
            XCTAssertEqual(bank[axis].age, 0.25 * Double(axis.rawValue + 1) / (axis.rawValue < 7 ? 1 : 3))
            XCTAssertGreaterThan(bank[axis].blend(tau: 60), 0)
            XCTAssertLessThan(bank[axis].blend(tau: 60), 0.03)
            bank[axis].step(drive: 0, dt: 210, decayHalfLife: 10)
        }
        XCTAssertEqual(bank, .zero)
        bank[.eval].seed(0)
        var next = bank
        next[.eval].sync(60, dt: 0)
        next[.parked].sync(60, dt: 0)
        XCTAssertEqual(next[.eval].age, 0)
        XCTAssertEqual(next[.parked].age, 60)
        XCTAssertEqual(bank[.parked].age, 0)
        next[.eval] = .init()
        next[.eval].sync(60, dt: 0)
        XCTAssertEqual(next[.eval].age, 60)
    }
}

final class GPUTelemetryParsingTests: XCTestCase {
    func testW43FieldsBackCompatAndIndependentDeepExpiry() throws {
        func sample(_ seconds: Int, _ fields: String) throws -> GPUTelemetrySnapshot {
            let data = Data("""
            {"timestamp":"2026-12-01T00:00:00Z","nodes":[{"node":"n1","peers":[[0,1,18],[1,0,2],[0,2,-1]],
            "gpus":[{"index":0,"name":"GPU"\(fields)}]}]}
            """.utf8)
            var snapshot = try GPUTelemetryReader.snapshot(from: data, sourcePath: nil)
            snapshot.sampledAt = snapshot.sampledAt?.addingTimeInterval(Double(seconds))
            return snapshot
        }
        let deep = try sample(0, #","clock_mhz":900,"clock_max_mhz":1800,"throttle_mask":4,"apps":[{"archetype":"train","used_mib":80}],"nvlink_tx_bps":200"#)
        let device = try XCTUnwrap(deep.nodes["n1"]?.device(at: 0))
        XCTAssertFalse(device.hasReading)
        XCTAssertEqual(device.clockRatio, 0.5)
        XCTAssertEqual(device.apps, [.init(archetype: .train, usedMiB: 80)])
        XCTAssertEqual(deep.nodes["n1"]?.peers, [.init(a: 0, b: 1, lanes: 18)])
        var middle = try sample(60, #","throttle_mask":8"#)
        middle.mergeDeep(from: deep)
        var last = try sample(90, "")
        XCTAssertNil(last.nodes["n1"]?.devices.first?.clockMHz)
        last.mergeDeep(from: middle)
        XCTAssertEqual(last.nodes["n1"]?.devices.first?.nvlinkTxBps, 200)
        var expired = try sample(91, "")
        expired.mergeDeep(from: last)
        XCTAssertNil(expired.nodes["n1"]?.devices.first?.nvlinkTxBps)
        XCTAssertEqual(expired.nodes["n1"]?.devices.first?.throttleMask, 8)
    }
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
        for part in ["90/100 GB VRAM", "OOM risk", "160 W", "Host only", "room"] {
            XCTAssertTrue(tooltip.contains(part), tooltip)
        }
        XCTAssertFalse(tooltip.contains("Queue · "))
        XCTAssertFalse(tooltip.contains("% VRAM"))
        XCTAssertFalse(tooltip.contains("Stalled"))
        let vacant = try XCTUnwrap(CityWhyText.text(for: .plot(slots[3].id), frame: fresh, scape: scape, band: .province))
        XCTAssertTrue(vacant.contains("Vacant"), vacant)
        XCTAssertFalse(vacant.contains("running"), vacant)
        XCTAssertTrue(vacant.contains("40 W"), vacant)

        let stale = frame(at: date.addingTimeInterval(GPUTelemetrySnapshot.freshWindow + 1))
        let previousSlot = try XCTUnwrap(stale.directives.telemetry[slots[2].id])
        XCTAssertTrue(previousSlot.isStale)
        XCTAssertFalse(previousSlot.isStalled)
        XCTAssertNil(previousSlot.activity.vramFraction)
        XCTAssertNil(previousSlot.powerWattsPerDevice)
        let unmeasured = try XCTUnwrap(scape.plots.first { $0.node.name == "n2" })
        XCTAssertEqual(stale.directives.telemetry[unmeasured.id]?.isStale, false)
        let staleText = try XCTUnwrap(CityWhyText.text(for: .plot(slots[2].id), frame: stale, scape: scape, band: .city))
        XCTAssertTrue(staleText.contains("GPU telemetry stale"), staleText)
        XCTAssertFalse(staleText.contains("OOM risk"), staleText)
        XCTAssertFalse(staleText.contains("90/100 GB VRAM"), staleText)
    }

    func testPowerFallbackUsesPhysicalDeviceCountRatherThanTotalOrLogicalSlots() throws {
        let snapshot = ClusterSnapshot(generatedAt: date, nodes: [node("n1", count: 4, used: 4)], pending: [])
        let scape = CityScape.build(snapshot: snapshot)
        let telemetry = GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [
            device(nil, util: 80, memory: 40, watts: 200), device(nil, util: 80, memory: 80, watts: 400),
        ])])
        let mood = ClusterMood.build(scape: scape, identity: identity, telemetry: telemetry, now: date)
        let signals = CityTelemetryDirectives.make(scape: scape, mood: mood, telemetry: telemetry, date: date,
                                                  observation: WorldObservation(snapshot: snapshot), identity: identity)
        XCTAssertEqual(Set(signals.plots.values.compactMap(\.powerWattsPerDevice)), [300])
        XCTAssertTrue(signals.plots.values.allSatisfy(\.isHostReading))
        XCTAssertNil(CityWorldDirector.KaijuLure.hottest(in: scape, mood: mood), "An unattributed host mean cannot trigger a device-local thermal blast")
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
                       nodeList: "n4", startEstimate: date.addingTimeInterval(600), submittedAt: date - 8_000),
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
        XCTAssertEqual(signals.queue["res"]?.targetPlotIDs, [])
        XCTAssertEqual(signals.queue["quota"]?.isQuota, true)
        XCTAssertEqual(signals.queue["partition"]?.isQuota, false)
        XCTAssertEqual(signals.queue["cpu"]?.kind, .blocked)
        XCTAssertNil(signals.queue["plain"])
        XCTAssertEqual(signals.queue["clock"]?.kind, .reservation)
        XCTAssertEqual(signals.queue["clock"]?.targetPlotIDs, [])
        XCTAssertEqual(signals.queue["clock"]?.startEstimate, date.addingTimeInterval(600))
        XCTAssertEqual(signals.ledger.entries["clock"]?.wait(at: date), .locked)
        XCTAssertTrue(signals.queueReservationPlotIDs.isEmpty)
        XCTAssertEqual(signals[first]?.freeingSoonSeconds, 1_799)
        XCTAssertEqual(signals[first]?.isOwn, true)
        XCTAssertEqual(signals[reserved]?.freeingSoonSeconds, 1_800)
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

    func testRainKeepsThePhysicalDistributedJobBridge() {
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
                                    densityStages: stages)
        for tier in [WeatherTier.active, .surge, .storm] {
            let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: true,
                                    moodOverride: world.mood.withWeatherTier(tier), sample: sample)
            XCTAssertEqual(frame.directives.telemetry.links.map(\.jobID), ["42"])
            renderer.voxelFrame = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0,
                                                 cameraScale: camera.scale, interacting: false)
            var queue = CityLiveQueue()
            renderer.enqueueTelemetry(queue: &queue, plan: plan, frame: frame, sample: sample, date: date)
            let spans = queue.entities.filter { $0.hitTarget == .telemetryLink("42") }
            XCTAssertFalse(spans.isEmpty, "\(tier)")
            XCTAssertTrue(spans.allSatisfy { $0.layer == .world && $0.box.minZ > CityScale.plotSlabHeight })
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
        GPUDeviceTelemetry(index: index, name: "GPU", utilizationPercent: util, memoryUsedMiB: memory * 1024,
                           memoryTotalMiB: 102_400, powerDrawWatts: watts, temperatureCelsius: 65)
    }
}

@MainActor
final class ClusterMoodTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)
    private static let identity = ClusterIdentity(
        clusterUsername: "avery",
        localUsername: "mood-fx-test"
    )
    private static let scape = CityScape.build(snapshot: CityScenario.fixture(.demo))

    private func mood(telemetry: GPUTelemetrySnapshot = .empty, now: Date = ClusterMoodTests.now) -> ClusterMood {
        ClusterMood.build(scape: Self.scape, identity: Self.identity, telemetry: telemetry, now: now)
    }

    private func plots(named name: String, in mood: ClusterMood) -> [NodeMood] {
        Self.scape.plots.filter { $0.node.name == name }.compactMap { mood.nodesByPlotID[$0.id] }
    }

    func testWeatherTierThresholdsAreInclusiveAtTheirLowerBound() {
        let boundaries: [(Double, WeatherTier, WeatherTier)] = [
            (0.25, .calm, .active), (0.5, .active, .surge), (0.75, .surge, .storm)
        ]
        for (storm, lower, upper) in boundaries {
            XCTAssertEqual(WeatherTier(storm: storm.nextDown), lower, "just below \(storm)")
            XCTAssertEqual(WeatherTier(storm: storm), upper, "at \(storm)")
            XCTAssertEqual(WeatherTier(storm: storm.nextUp), upper, "just above \(storm)")
        }
    }

    func testQueueWeatherRisesAndFallsWithoutBeingResetByOverride() {
        let world = CityWorldSimulation(), paths = CitySceneStaticPaths(scape: Self.scape)
        var snapshot = CityScenario.fixture(.demo, date: Self.now)
        func render(_ offset: Double, queue: Double? = nil, override: WeatherTier? = nil) -> CityFrameState {
            let date = Self.now + offset
            if let queue { (snapshot.generatedAt, snapshot.queue10m) = (date, queue) }
            if let clock = world.worldState?.clock, clock.beat(at: date) - clock.simTime > WorldClock.dt {
                // Skip catch-up physics so each input is sampled on one fixed step.
                world.worldState.advance(to: date - WorldClock.dt, paused: true)
            }
            world.reconcile(scape: Self.scape, date: date, reduceMotion: true, observation: .init(snapshot: snapshot))
            return world.frame(scape: Self.scape, staticPaths: paths, date: date, band: .city, reduceMotion: true,
                               moodOverride: override.map { world.mood.withWeatherTier($0) })
        }
        let samples: [(Double, Double?, WeatherTier)] = [
            (0, 0, .calm), (1, 0.68, .calm), (20, nil, .calm), (40, nil, .active),
            (121, nil, .surge), (241, nil, .surge), (241.25, 0.35, .surge),
            (361.25, nil, .surge), (361.5, 0.28, .surge)
        ]
        for (offset, queue, tier) in samples {
            let frame = render(offset, queue: queue)
            XCTAssertEqual(frame.directives.world.sky.tier, tier, "at \(offset)")
            XCTAssertEqual(frame.mood.tier, tier, "tier is published on the same step")
            XCTAssertEqual(frame.policy.wet, tier >= .surge)
        }
        let forced = render(481.5, override: .storm)
        XCTAssertEqual(forced.directives.world.sky.tier, .active)
        XCTAssertEqual(forced.mood.tier, .storm)
        XCTAssertGreaterThan(forced.directives.world.sky.storm, 1)
        XCTAssertTrue(forced.policy.wet)
        let resumed = render(481.75)
        XCTAssertEqual(resumed.directives.world.sky.tier, .active)
        XCTAssertEqual(resumed.mood.tier, .active)
        XCTAssertLessThan(resumed.directives.world.sky.storm, 0.5)
        XCTAssertFalse(resumed.policy.wet)
    }

    func testLegacyQueuePressureUsesRequestedGPUsRatherThanJobCount() {
        var snapshot = CityScenario.fixture(.demo, date: Self.now)
        let request = JobGPURequest(type: nil, count: snapshot.totalGPUs / 2)
        snapshot.pending = [.init(id: "gpu", user: "peer", name: "wide", reason: "Resources", limitSeconds: nil, gpuRequests: [request]),
                            .init(id: "cpu", user: "peer", name: "cpu", reason: "Resources", limitSeconds: nil)]
        XCTAssertEqual(SiteState.queue(snapshot), Double(request.count) / Double(snapshot.totalGPUs), accuracy: 1e-9)
        snapshot.queue10m = 0
        XCTAssertEqual(SiteState.queue(snapshot), 0, "A published zero must suppress the legacy estimate")
    }

    func testWindIsMonotonicInTierAndLoad() {
        let loads = [0.0, 0.2, 0.34, 0.5, 0.74, 0.75, 0.9, 1.0]
        for load in loads {
            var previous = -0.01
            for tier in WeatherTier.allCases {
                let gust = ClusterMood.wind(tier: tier, load: load)
                XCTAssertGreaterThan(gust, previous, "tier \(tier) load \(load)")
                XCTAssertGreaterThanOrEqual(gust, 0)
                XCTAssertLessThanOrEqual(gust, 1)
                previous = gust
            }
        }
        for tier in WeatherTier.allCases {
            XCTAssertLessThan(
                ClusterMood.wind(tier: tier, load: 0.1),
                ClusterMood.wind(tier: tier, load: 0.9)
            )
        }
    }

    func testWindSpeedFollowsTier() {
        for tier in WeatherTier.allCases {
            let sample = ClusterMood(
                load: 0.2,
                tier: tier,
                wind: ClusterMood.wind(tier: tier, load: 0.2),
                nodesByPlotID: [:],
                cpuLoadByPlotID: [:],
                ownJobPlotIDs: [], activePlotIDs: [], drainedPlotIDs: []
            )
            XCTAssertEqual(sample.windSpeedMultiplier, paceMultiplier(tier))
        }
        XCTAssertEqual(ClusterMood.calm.windSpeedMultiplier, 1)
        XCTAssertEqual(ClusterMood.calm.load, 0)
        XCTAssertTrue(ClusterMood.calm.nodesByPlotID.isEmpty)
    }

    func testDemoScapeNodeMoods() {
        let built = mood()
        XCTAssertEqual(built.wind, ClusterMood.wind(tier: .calm, load: built.load), accuracy: 1e-9)
        XCTAssertEqual(built.nodesByPlotID.count, Self.scape.plots.count)
        XCTAssertTrue(built.cpuLoadByPlotID.isEmpty)

        let own = plots(named: "n1", in: built)
        XCTAssertFalse(own.isEmpty)
        XCTAssertTrue(own.allSatisfy {
            !$0.isHot && !$0.hasDome && $0.runningJobs <= 1 && $0.activity.hostAllocation == 1
        })
        XCTAssertEqual(own.reduce(0) { $0 + $1.runningJobs }, 4)
        XCTAssertEqual(own.count(where: \.hasOwnJob), 1)
        let second = plots(named: "n2", in: built)
        XCTAssertTrue(second.allSatisfy { !$0.isHot && abs(($0.activity.hostAllocation ?? .nan) - 0.625) < 1e-9 })
        XCTAssertEqual(second.count(where: \.hasOwnJob), 1)
        XCTAssertTrue(plots(named: "n3", in: built).allSatisfy { !$0.hasOwnJob })
        XCTAssertTrue(built.hotPlotIDs.isEmpty, "Scheduler allocation is not heat evidence")
        XCTAssertTrue(plots(named: "n8", in: built).allSatisfy { $0.isDrained && !$0.isHot && $0.runningJobs == 0 })
        XCTAssertTrue(plots(named: "n4", in: built).allSatisfy { !$0.isHot && !$0.hasDome && $0.utilization == nil && $0.runningJobs == 0 })

        let nodes = built.nodesByPlotID
        XCTAssertEqual(built.ownJobPlotIDs, nodes.filter { $0.value.hasOwnJob }.keys.sorted())
        XCTAssertEqual(built.hotPlotIDs, nodes.filter { $0.value.isHot }.keys.sorted())
        XCTAssertEqual(built.drainedPlotIDs, nodes.filter { $0.value.isDrained }.keys.sorted())
        let active = Self.scape.plots.filter { !$0.isCivic && (nodes[$0.id]?.runningJobs ?? 0) > 0 }
        XCTAssertEqual(built.activePlotIDs, active.map(\.id).sorted())
        XCTAssertTrue(nodes.values.allSatisfy { !$0.hasDome || $0.isHot })
    }

    @MainActor
    func testLoadMatchesClusterVitals() {
        let built = mood()
        let expected = ClusterVitals.build(scape: Self.scape, pendingCount: 0).allocationFraction
        XCTAssertEqual(built.load, expected, accuracy: 1e-9)
    }

    func testPowerBudgetFollowsMeterAndNeverInventsAPartialHostLimit() throws {
        let plot = try XCTUnwrap(Self.scape.plots.first { $0.node.name == "n4" })
        var board = GPUDeviceTelemetry(index: plot.gpuIndex - 1, name: "metered", utilizationPercent: 0,
                                       powerDrawWatts: 180, powerLimitWatts: 200)
        let sample = SiteActivity(plot, slot: .init(device: board))
        XCTAssertEqual(sample.heat, 0.855, accuracy: 0.0001)
        XCTAssertEqual(sample.powerFraction, 0.9)
        XCTAssertTrue(sample.isHot)
        XCTAssertFalse(sample.isBusy)
        XCTAssertEqual(sample.burnDrive, 0, "A hot but parked board is not evidence of workers burning out")
        board.index = nil
        var second = board
        second.powerLimitWatts = 400
        let host = GPUNodeTelemetry(name: plot.node.name, devices: [board, second])
        let aggregate = SiteActivity(plot, slot: .init(node: host))
        XCTAssertEqual(aggregate.powerFraction, 0.6)
        XCTAssertFalse(aggregate.isHot)
        XCTAssertNil(aggregate.verifiedCompute)
        for invalid: Double? in [nil, 0, -1, .nan] {
            second.powerLimitWatts = invalid
            XCTAssertNil(GPUNodeTelemetry(name: "mixed", devices: [board, second]).meanPowerLimitWatts)
        }
    }

    func testPartialHostDoesNotLightAllSlotsOrInventMeasurements() throws {
        let entries = plots(named: "n2", in: mood())
        XCTAssertEqual(entries.count, 8)
        XCTAssertEqual(entries.count { $0.activity.isBusy }, 5)
        XCTAssertTrue(entries.allSatisfy { $0.activity.measuredCompute == nil && $0.activity.verifiedCompute == nil })
        XCTAssertTrue(entries.allSatisfy { $0.activity.burnDrive == 0 })
    }

    func testHeatNeedsAFreshTemperatureEvenWhenUtilizationIsHigh() {
        let hot = mood(telemetry: telemetry(node: "n4", percent: 2, temperature: 72, age: 10))
        XCTAssertEqual(hot.hotPlotIDs, ["n4-gpu1"])
        XCTAssertEqual(hot.nodesByPlotID["n4-gpu1"]?.hasDome, true)
        for temperature in [nil, 71.9] {
            let warm = mood(telemetry: telemetry(node: "n4", percent: 99, temperature: temperature, age: 10))
            XCTAssertEqual(warm.nodesByPlotID["n4-gpu1"]?.utilization, 0.99)
            XCTAssertTrue(warm.hotPlotIDs.isEmpty)
        }
        let stale = mood(telemetry: telemetry(node: "n4", percent: 99, temperature: 90, age: 120))
        XCTAssertNil(stale.nodesByPlotID["n4-gpu1"]?.temperatureCelsius)
        XCTAssertTrue(stale.hotPlotIDs.isEmpty)
    }

    func testWeatherGeometryIsDeterministic() throws {
        let bounds = CGRect(x: 10, y: 20, width: 200, height: 120)
        let time: TimeInterval = 12.5
        for cover in [0.12, 0.48, 0.76, 0.95, 1] {
            let shadows = CityWeatherFX.cloudShadows(time: time, cloud: cover, wind: 0.4, worldBounds: bounds)
            XCTAssertEqual(shadows.isEmpty, cover >= 0.95, "\(cover)")
            let replay = CityWeatherFX.cloudShadows(time: time, cloud: cover, wind: 0.4, worldBounds: bounds)
            XCTAssertTrue(shadows.elementsEqual(replay, by: ==))
        }
        let calm = CityWeatherFX.cloudShadows(time: time, cloud: 0.12, wind: 0.4, worldBounds: bounds)
        let active = CityWeatherFX.cloudShadows(time: time, cloud: 0.48, wind: 0.4, worldBounds: bounds)
        XCTAssertGreaterThan(try XCTUnwrap(active.map(\.darkness).min()), try XCTUnwrap(calm.map(\.darkness).max()))
        XCTAssertGreaterThan(try XCTUnwrap(active.map(\.alpha).max()), try XCTUnwrap(calm.map(\.alpha).max()))
        let later = CityWeatherFX.cloudShadows(time: time + 30, cloud: 0.48, wind: 0.5, worldBounds: bounds)
        let earlier = CityWeatherFX.cloudShadows(time: time, cloud: 0.48, wind: 0.5, worldBounds: bounds)
        XCTAssertNotEqual(earlier.map(\.x), later.map(\.x))

        func rain(_ time: Double, intensity: Double = 0.8, still: Bool = false) throws -> Data {
            let canvas = try XCTUnwrap(CityInk.image(size: CGSize(width: 160, height: 96), scale: 1) { context in
                Self.paintRain(&context, time: time, intensity: intensity, still: still)
            })
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let target = try XCTUnwrap(CGContext(data: nil, width: 160, height: 96, bitsPerComponent: 8,
                bytesPerRow: 160 * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            target.draw(canvas, in: CGRect(x: 0, y: 0, width: 160, height: 96))
            return Data(bytes: try XCTUnwrap(target.data), count: target.bytesPerRow * target.height)
        }
        let wet = try rain(4)
        XCTAssertNotEqual(wet, try rain(4, intensity: 0))
        XCTAssertEqual(wet, try rain(4))
        XCTAssertNotEqual(wet, try rain(5))
        XCTAssertEqual(try rain(1, still: true), try rain(40, still: true))

        let anchors = [CGPoint(x: 12, y: 18), CGPoint(x: 40, y: 22)]
        let pavement = anchors.map { CityRoadNetwork.Puddle(center: $0, radius: 0.8, z: 0) }
        XCTAssertTrue(CityWeatherFX.puddleRipples(time: 3, anchors: pavement, intensity: 0).isEmpty)
        let ripples = CityWeatherFX.puddleRipples(time: 3, anchors: pavement, intensity: 0.8)
        let ripplesAgain = CityWeatherFX.puddleRipples(time: 3, anchors: pavement, intensity: 0.8)
        XCTAssertFalse(ripples.isEmpty)
        XCTAssertEqual(ripples.count, ripplesAgain.count)
        for (lhs, rhs) in zip(ripples, ripplesAgain) {
            XCTAssertEqual(lhs.center, rhs.center)
            XCTAssertEqual(lhs.radius, rhs.radius, accuracy: 0.0001)
            XCTAssertEqual(lhs.alpha, rhs.alpha, accuracy: 1e-9)
        }

        let day = CityPalette.sample(t: 0.5)
        let night = CityPalette.sample(t: 0)
        let butterflies = CityWeatherFX.ambientParticles(time: 4, atmosphere: .init(wind: .zero), sample: day, anchors: anchors)
        let replay = CityWeatherFX.ambientParticles(time: 4, atmosphere: .init(wind: .zero), sample: day, anchors: anchors)
        XCTAssertTrue(butterflies.elementsEqual(replay) { a, b in
            (a.x, a.y, a.z, a.kind, a.alpha, a.sizeTexels) == (b.x, b.y, b.z, b.kind, b.alpha, b.sizeTexels)
                && a.tint == b.tint
        })
        XCTAssertFalse(butterflies.isEmpty)
        XCTAssertTrue(butterflies.allSatisfy { $0.kind == .butterfly })
        let flies = CityWeatherFX.ambientParticles(time: 4, atmosphere: .init(wind: .zero), sample: night, anchors: anchors)
        XCTAssertFalse(flies.isEmpty)
        XCTAssertTrue(flies.allSatisfy { $0.kind == .firefly })
        let wetMotes = CityWeatherFX.ambientParticles(time: 4, atmosphere: .init(tempC: 10, precip: 0.07, autumn: 1, wind: .init(0.95, 0)), sample: night, anchors: anchors)
        XCTAssertTrue(wetMotes.contains { $0.kind == .leaf })
        XCTAssertFalse(wetMotes.contains { $0.kind == .firefly })
        let wetDay = CityWeatherFX.ambientParticles(time: 4, atmosphere: .init(precip: 0.8), sample: day, anchors: anchors)
        XCTAssertFalse(wetDay.contains { $0.kind == .butterfly })

        let slowEarly = leaves(wind: 0.45, time: 2, sample: day, anchors: anchors)
        let slowLate = leaves(wind: 0.45, time: 4, sample: day, anchors: anchors)
        let fastEarly = leaves(wind: 0.95, time: 2, sample: day, anchors: anchors)
        let fastLate = leaves(wind: 0.95, time: 4, sample: day, anchors: anchors)
        XCTAssertGreaterThan(fastEarly.count, slowEarly.count)
        XCTAssertEqual(slowEarly.count, slowLate.count)
        XCTAssertEqual(fastEarly.count, fastLate.count)
        XCTAssertGreaterThan(meanDrift(fastEarly, fastLate), meanDrift(slowEarly, slowLate))
    }

    func testSmokeHasSteppedShouldersNotAUniformTranslucentSquare() {
        var billow = Path()
        CityFantasyFX.addBillow(&billow, .zero, 40)
        let bounds = billow.boundingRect
        XCTAssertTrue(billow.contains(CGPoint(x: bounds.midX, y: bounds.midY)))
        let inset = CityWeatherFX.fxTexel
        for x in [bounds.minX + inset, bounds.maxX - inset] {
            for y in [bounds.minY + inset, bounds.maxY - inset] {
                XCTAssertFalse(billow.contains(CGPoint(x: x, y: y)))
            }
        }
    }

    func testShortArcPaletteCoversDenseAndFeatheredPixels() throws {
        var field = VolumetricPlume.Field()
        field.add(.zero, 0.75, 8)
        let image = field.raster([0, 0x9FD8FF], pitch: 0.18).0
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        var painted = 0
        for pixel in stride(from: 0, to: bytes.count, by: 4) where bytes[pixel + 3] != 0 {
            guard bytes[pixel] == 0x9F, bytes[pixel + 1] == 0xD8, bytes[pixel + 2] == 0xFF else {
                return XCTFail("Arc pixel \(pixel / 4) sampled outside its colour ramp")
            }
            painted += 1
        }
        XCTAssertGreaterThan(painted, 0)
    }

    func testCombustionHasAnimatedSilhouettesAndFeatheredBillows() throws {
        func bytes(_ image: CGImage) throws -> [UInt8] {
            Array(try XCTUnwrap(image.dataProvider?.data) as Data)
        }
        var silhouettes = Set<Data>()
        for i in 0..<16 {
            var fire = VolumetricPlume(Double(i) / 12, 0.3).tongues(.zero, 1, sampleStride: 1)
            let image = fire.raster(VolumetricPlume.flame, pitch: 0.18).0
            let rgba = try bytes(image)
            silhouettes.insert(Data(stride(from: 3, to: rgba.count, by: 4).map { rgba[$0] }))
            let filled = stride(from: 0, to: rgba.count, by: 4).filter { rgba[$0 + 3] == 255 }
            XCTAssertTrue(filled.contains { rgba[$0] == 255 && rgba[$0 + 1] >= 245 && $0 / image.bytesPerRow > image.height * 2 / 3 })
            XCTAssertTrue(filled.contains { rgba[$0] > 225 && (90...180).contains(rgba[$0 + 1]) })
            XCTAssertTrue(filled.contains { (72...180).contains(rgba[$0]) && rgba[$0 + 1] < 40 })
        }
        XCTAssertGreaterThanOrEqual(silhouettes.count, 8)
        for radius in [0.47, 0.79, 1.12] {
            var smoke = VolumetricPlume(0, 0.3).billows(.zero, radius, sampleStride: 1)
            let image = smoke.raster(VolumetricPlume.soot, pitch: 0.18, diffuse: true).0
            let rgba = try bytes(image), cells = stride(from: 0, to: rgba.count, by: 4)
            let filled = cells.filter { rgba[$0 + 3] > 0 }
            XCTAssertTrue(filled.allSatisfy { rgba[$0 + 3] < 255 })
            XCTAssertGreaterThan(Set(filled.map { rgba[$0 + 3] }).count, 4)
            XCTAssertTrue(filled.contains { rgba[$0] > rgba[$0 + 2] && $0 / image.bytesPerRow > image.height * 2 / 3 })
            XCTAssertTrue(filled.contains { rgba[$0] < rgba[$0 + 2] && $0 / image.bytesPerRow < image.height / 3 })
            XCTAssertEqual(rgba[3], 0)
        }
    }

    private static func paintRain(_ context: inout CityInk, time: Double, intensity: Double, still: Bool) {
        let climate = CityAtmosphere(precip: intensity)
        var batch = PrecipBatch()
        CityWeatherFX.precipitation(time: time, atmosphere: climate, window: CGRect(x: 0, y: 0, width: 24, height: 24),
                                    field: WorldField(w: 16, h: 16), scale: 1, reduceMotion: still, into: &batch)
        // Precipitation vertices are projected world coordinates, not Canvas pixels.
        let centre = IsoProjection.project(12, 12, 4)
        context.translateBy(x: 16, y: 16)
        context.scaleBy(x: 0.2, y: 0.2)
        context.translateBy(x: -centre.x, y: -centre.y)
        let sky = CityPixelLighting.Sky(CityPalette.sample(t: 0.5), grade: climate.grade, peak: 16)
        CityWeatherFX.drawPrecipitation(batch, in: &context, atmosphere: climate, sky: sky, reduceMotion: still)
    }

    func testStormDropsDoNotMoveWhenOnlyTheCameraMoves() {
        let field = WorldField(w: 32, h: 32)
        for air in [-12.0, 16.0] {
            let weather = CityAtmosphere(tempC: air, precip: 1, wind: .init(0.6, -0.3))
            func sample(_ window: CGRect) -> Set<SIMD3<Double>> {
                var drops = Set<SIMD3<Double>>()
                PrecipKernel.emit(time: 4, atmosphere: weather, window: window, field: field,
                                  world: nil, terrain: nil, viewport: nil) { p, z, floor, _, _, _, _, _, _ in
                    XCTAssertGreaterThanOrEqual(z, floor)
                    if (10..<20).contains(p.x), (10..<20).contains(p.y) {
                        drops.insert(SIMD3(p.x, p.y, z))
                    }
                }
                return drops
            }
            let frame = CGRect(x: 0, y: 0, width: 26, height: 26), first = sample(frame)
            XCTAssertFalse(first.isEmpty)
            XCTAssertEqual(first, sample(frame.offsetBy(dx: 6.75, dy: -4.5)))
        }
    }

    func testRipplesAreSmallAndStayInPhaseWhenOtherPavementLeavesTheViewport() {
        let first = CityRoadNetwork.Puddle(center: CGPoint(x: 6, y: 1), radius: 0.7, z: 0)
        let second = CityRoadNetwork.Puddle(center: CGPoint(x: 12, y: 5), radius: 0.8, z: CityScale.plotSlabHeight)
        for t in [0.1, 1.7, 3.9] {
            let both = CityWeatherFX.puddleRipples(time: t, anchors: [first, second], intensity: 1)
                .filter { $0.z == second.z }
            let single = CityWeatherFX.puddleRipples(time: t, anchors: [second], intensity: 1)
            XCTAssertFalse(single.isEmpty)
            XCTAssertEqual(both.count, single.count)
            for (a, b) in zip(both, single) {
                XCTAssertEqual(a.center, b.center)
                XCTAssertEqual(a.radius, b.radius)
                XCTAssertEqual(a.alpha, b.alpha)
                let offset = hypot(a.center.x - second.center.x, a.center.y - second.center.y)
                XCTAssertLessThan(offset + a.radius + CityScale.world(2), second.radius)
                XCTAssertLessThan(a.radius, second.radius / 2)
            }
        }
    }

    func testLightningObeysStrikeRateAndReducedMotion() {
        var time = 0.0
        while time < 90 {
            XCTAssertEqual(CityWeatherFX.lightningFlash(time: time, rate: 0, reduceMotion: false), 0)
            XCTAssertEqual(CityWeatherFX.lightningFlash(time: time, rate: 1, reduceMotion: true), 0)
            time += 0.1
        }
        var peak = 0.0
        var cursor = 0.0
        while cursor < 400 && peak == 0 {
            peak = CityWeatherFX.lightningFlash(time: cursor, rate: 1, reduceMotion: false)
            cursor += 0.05
        }
        XCTAssertGreaterThan(peak, 0)
        XCTAssertLessThanOrEqual(peak, 1)
    }

    @MainActor
    func testRainIntensityZeroDrawsNothing() throws {
        guard let blank = Self.raster(draw: { _, _ in }),
              let dry = Self.raster(draw: { context, size in
                  Self.paintRain(&context, time: 9, intensity: 0, still: false)
              }),
              let wet = Self.raster(draw: { context, size in
                  Self.paintRain(&context, time: 9, intensity: 1, still: false)
                  CityWeatherFX.drawLightningScreen(context: &context, size: size, flash: 0)
              }) else {
            throw XCTSkip("CityInk produced no bitmap.")
        }
        XCTAssertEqual(blank, dry)
        XCTAssertNotEqual(blank, wet)
    }

    private func telemetry(node: String, percent: Double, temperature: Double?, age: TimeInterval) -> GPUTelemetrySnapshot {
        GPUTelemetrySnapshot(
            sampledAt: Self.now.addingTimeInterval(-age),
            nodes: [
                node: GPUNodeTelemetry(
                    name: node,
                    devices: [GPUDeviceTelemetry(index: 0, name: node, utilizationPercent: percent, temperatureCelsius: temperature)]
                ),
            ]
        )
    }

    private func leaves(wind: Double, time: TimeInterval, sample: CityPalette.Sample, anchors: [CGPoint]) -> [AmbientParticle] {
        CityWeatherFX.ambientParticles(time: time, atmosphere: .init(autumn: 1, wind: .init(wind, 0)), sample: sample, anchors: anchors)
            .filter { $0.kind == .leaf }
    }

    private func meanDrift(_ early: [AmbientParticle], _ late: [AmbientParticle]) -> CGFloat {
        guard early.count == late.count, !early.isEmpty else { return 0 }
        let total = zip(early, late).reduce(CGFloat(0)) { partial, pair in
            partial + hypot(pair.1.x - pair.0.x, pair.1.y - pair.0.y)
        }
        return total / CGFloat(early.count)
    }

    private func paceMultiplier(_ tier: WeatherTier) -> Double {
        switch tier {
        case .calm: 1
        case .active: 1.5
        case .surge: 1.8
        case .storm: 2.4
        }
    }

    @MainActor
    private static func raster(draw: @escaping (inout CityInk, CGSize) -> Void) -> Data? {
        let size = CGSize(width: 32, height: 32)
        guard let image = CityInk.image(size: size, scale: 1, { context in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            draw(&context, size)
        }), let data = image.dataProvider?.data else { return nil }
        return data as Data
    }
}
