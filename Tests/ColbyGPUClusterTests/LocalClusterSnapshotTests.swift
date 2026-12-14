import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class LocalClusterSnapshotTests: XCTestCase {
    func testExplicitLocalSourceDefaultsToHarnessPathWithoutChangingCommunityDefault() throws {
        let page = ClusterSourceDefaults.statusPageURL
        let local = ClusterSourceResolution.source(kind: "localSnapshotFile", url: page, host: "colby", localPath: "   ")
        let expected = (ClusterSourceDefaults.localSnapshotPath as NSString).expandingTildeInPath
        XCTAssertEqual(local.localSnapshotPath, expected)
        XCTAssertTrue(local.isConfigured)
        XCTAssertFalse(local.usesSSH)
        XCTAssertEqual(ClusterSourceResolution.source(kind: "unrecognised", url: page, host: "colby"), .statusPage(url: page))
        XCTAssertEqual(ClusterSourceResolution.source(kind: "ssh", url: page, host: " colby ", privateMux: true),
                       .ssh(host: "colby", privateMux: true))
    }

    func testSharedTimestampParserKeepsFractionsAndRequiresACompleteZonedTimestamp() throws {
        let seconds = try XCTUnwrap(ISO8601Parsing.date("2026-10-05T14:30:00-04:00"))
        let fraction = try XCTUnwrap(ISO8601Parsing.date(" 2026-10-05T18:30:00.293089Z "))
        XCTAssertEqual(seconds, ISO8601Parsing.date("2026-10-05T18:30:00Z"))
        XCTAssertEqual(fraction.timeIntervalSince(seconds), 0.293089, accuracy: 0.000001)
        XCTAssertNil(ISO8601Parsing.date("2026-10-05T18:30:00.293089"))
        XCTAssertNil(ISO8601Parsing.date("2026-10-05T18:30:00Zgarbage"))
    }

    func testReadsHarnessFileAndAttributesOptionalMetricsAndLeaseDataToIt() async throws {
        let path = try makeFile("""
        {
          "schema":"colby-gpu-status/1", "generated_at":"2026-12-05T14:00:00Z",
          "jobs_scope":"owned_running_gpu", "unknown_extension":true,
          "nodes":[
            {"name":"n7", "state":"mixed", "gpu_type":"L4", "gpus_total":2, "gpus_used":1,
             "cpus_total":64, "cpus_alloc":0, "mem_total_mb":750000, "mem_alloc_mb":null},
            {"name":"n8", "state":"idle", "gpu_type":"L4", "gpus_total":2, "gpus_used":0}
          ],
          "jobs":[{"id":110, "state":"RUNNING", "nodes":["n7"], "elapsed_s":10, "time_limit_s":60}],
          "mleh_leases":[
            {"lease_id":"lease-01", "profile":"l4", "state":"active", "current_job_id":110,
             "current_job_state":"RUNNING", "current_node":"n7", "expires_at":"2026-12-05T15:00:00Z"}
          ],
          "mleh_telemetry":{
            "timestamp":"2026-12-05T13:59:59Z",
            "nodes":[{"node":"n7", "gpus":[{"index":0,"name":"L4","utilization_percent":48,"memory_used_mib":89}]}]
          },
          "incomplete":["capacity.nodes"]
        }
        """)
        let store = ClusterStore()
        await store.refresh(source: .localSnapshotFile(path: path))

        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.snapshot.queuePublished, "Running jobs alone are not a queue observation")
        XCTAssertEqual(store.snapshot.jobsScope, "owned_running_gpu")
        XCTAssertEqual(store.snapshot.incomplete, ["capacity.nodes"])
        let node = try XCTUnwrap(store.snapshot.nodes.first { $0.name == "n7" })
        XCTAssertEqual(node.cpu, SchedulerAllocation(total: 64, allocated: 0))
        XCTAssertEqual(node.memoryMB, SchedulerAllocation(total: 750_000, allocated: nil))
        XCTAssertNil(store.snapshot.nodes.first { $0.name == "n8" }?.cpu)
        XCTAssertEqual(node.jobs.first?.remainingSeconds, 50)
        let lease = try XCTUnwrap(store.snapshot.leases?.first)
        XCTAssertEqual(lease.id, "lease-01")
        XCTAssertEqual(lease.jobID, "110")
        XCTAssertEqual(lease.node, "n7")
        XCTAssertEqual(store.gpuTelemetry.sourcePath, path)
        XCTAssertEqual(store.gpuTelemetry.nodes["n7"]?.devices.first?.utilizationPercent, 48)
        let generatedAt = try XCTUnwrap(ISO8601Parsing.date("2026-12-05T14:00:00Z"))
        XCTAssertEqual(store.lastSuccessfulAt, generatedAt)
        XCTAssertEqual(store.gpuTelemetry.sampledAt, generatedAt.addingTimeInterval(-1))
        XCTAssertEqual(store.refreshState(at: generatedAt), .stale)
    }

    func testGeneratedHarnessSnapshotMapsNodeAliasesAndBlockingFlags() async throws {
        let fixture = try XCTUnwrap(Bundle.module.url(
            forResource: "harness-status", withExtension: "json", subdirectory: "Resources"
        ))
        let snapshot = try await LocalSnapshotReader.read(path: fixture.path)
        let expected: [(name: String, state: String, status: NodeStatus, label: String, free: Int)] = [
            ("n1", "mixed", .partial, "Partial", 3),
            ("n2", "allocated", .busy, "Allocated", 0),
            ("n3", "mixed", .drain, "Drain", 0),
            ("n4", "idle", .drain, "Down", 0),
            ("n5", "idle", .drain, "Not responding", 0),
            ("n6", "mixed", .drain, "Maintenance", 0),
            ("n7", "idle", .drain, "Reserved", 0),
            ("n8", "mixed", .drain, "Failing", 0),
            ("n9", "mixed", .partial, "Partial", 3),
            ("n10", "down", .drain, "Not responding", 0),
            ("n12", "idle", .drain, "Powered down", 0),
        ]
        for row in expected {
            let node = try XCTUnwrap(snapshot.nodes.first { $0.name == row.name }, row.name)
            XCTAssertEqual(node.state, row.state, row.name)
            XCTAssertEqual(node.status, row.status, row.name)
            XCTAssertEqual(node.stateLabel, row.label, row.name)
            XCTAssertEqual(node.freeGPUCount, row.free, row.name)
        }
        let drained = try XCTUnwrap(snapshot.nodes.first { $0.name == "n3" })
        XCTAssertEqual(drained.gpuCount, 4)
        XCTAssertEqual(drained.gres.first?.used, 1, "Draining must not erase existing occupancy")
        let unrecognized = try XCTUnwrap(snapshot.nodes.first { $0.name == "n11" })
        XCTAssertEqual(unrecognized.status, .unknown)
        XCTAssertNil(unrecognized.gres.first?.used, "Missing AllocTRES must stay unknown")
        XCTAssertEqual(unrecognized.unknownGPUCount, 4)
        XCTAssertEqual(unrecognized.freeGPUCount, 0, "Unknown compound flags must not expose capacity")
        XCTAssertEqual(snapshot.freeGPUs, 6)
    }

    func testLocalFileDoesNotInventFreshnessWhenThePublisherTimestampIsMissing() async throws {
        let path = try makeFile(#"{"schema":"colby-gpu-status/1","nodes":[],"jobs":[],"mleh_telemetry":null}"#)
        do {
            _ = try await LocalSnapshotReader.read(path: path)
            XCTFail("Expected invalid publisher snapshot")
        } catch {
            XCTAssertEqual(error as? StatusFeedError, .invalidSnapshot)
        }
    }

    func testOwnedQueueIsVisibleAndDisabledTelemetryRemainsAbsent() async throws {
        let path = try makeFile(#"{"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","nodes":[],"jobs_scope":"owned_queue","jobs":[{"id":"9","state":"PENDING"}],"mleh_leases":[],"mleh_telemetry":null}"#)
        let store = ClusterStore(readGPUTelemetry: { _ in
            XCTFail("A local snapshot must never read unrelated telemetry")
            return .empty
        })
        await store.refresh(source: .localSnapshotFile(path: path))
        XCTAssertTrue(store.snapshot.queuePublished)
        XCTAssertEqual(store.snapshot.pending.map(\.id), ["9"])
        XCTAssertEqual(store.snapshot.leases, [])
        XCTAssertTrue(store.gpuTelemetry.isEmpty)
    }

    func testOptionalHubSectionsDoNotMakeLocalFileStaleOrUncacheable() async throws {
        let path = try makeFile("""
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","nodes":[],"jobs":[],
         "incomplete":["capacity.topology","capacity.telemetry","leases.leases"]}
        """)
        let source = ClusterSource.localSnapshotFile(path: path)
        let cache = URL(fileURLWithPath: path + ".cache")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let store = ClusterStore(cacheURL: cache)
        await store.refresh(source: source)
        XCTAssertEqual(store.refreshState(at: store.snapshot.generatedAt), .fresh)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: source), store.snapshot)
    }

    private func makeFile(_ body: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-fixture-\(UUID()).json")
        try Data(body.utf8).write(to: url, options: .atomic)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.path
    }
}

@MainActor
final class StatusHTTPErrorTests: XCTestCase {
    func testHTTPFailurePreservesTheActualStatusCode() async {
        let error = await fetchError(at: "/unavailable")
        XCTAssertEqual(error as? StatusFeedError, .badStatus(503))
    }

    func testPayloadAndParseErrorsDoNotMasqueradeAsHTTPStatus() async {
        let oversized = await fetchError(at: "/oversized")
        let malformed = await fetchError(at: "/malformed")
        XCTAssertEqual(oversized as? StatusFeedError, .payloadTooLarge)
        guard case .malformedJSON = malformed as? StatusFeedError else { return XCTFail("Expected a parse error") }
    }

    func testTransportFailureIsNotReclassifiedAsAnHTTPOrParseError() async {
        let error = await fetchError(at: "/transport")
        XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        XCTAssertNil(error as? StatusFeedError)
    }

    private func fetchError(at path: String) async -> (any Error)? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StatusResponseProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            _ = try await HTTPStatusClient(session: session).fetch(urlString: "https://cluster.invalid\(path)")
            XCTFail("Expected failure for \(path)")
            return nil
        } catch {
            return error
        }
    }
}

private final class StatusResponseProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.path == "/transport" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let status = url.path == "/unavailable" ? 503 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        let body = url.path == "/oversized"
            ? Data(repeating: 0, count: HTTPStatusClient.maximumPayloadBytes + 1)
            : Data("{malformed".utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
