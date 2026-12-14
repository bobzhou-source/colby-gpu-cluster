import Darwin
import Dispatch
import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class HubSocketClientTests: XCTestCase {
    func testContentLengthMapsPrivateSnapshotAndCachedTelemetry() async throws {
        let body = Self.privateSnapshot()
        let (snapshot, request) = try await withServer({ peer in
            try peer.sendContentLength(body)
            // Content-Length must complete the response without waiting for EOF.
            try peer.expectEOF("completed Content-Length response")
        }) { path in
            try await HubSocketClient().fetch(socketPath: path, fresh: false, timeout: 2)
        }
        XCTAssertEqual(request.line, "GET /v1/snapshot HTTP/1.1")
        XCTAssertEqual(request.headers["accept"], "application/json")
        XCTAssertTrue(snapshot.queuePublished)
        XCTAssertEqual(snapshot.jobsScope, "owned_queue")
        XCTAssertEqual(snapshot.freeGPUs, 3)
        XCTAssertEqual(snapshot.busyCount, 1)
        let node = try XCTUnwrap(snapshot.nodes.first)
        XCTAssertEqual(node.name, "n1")
        XCTAssertEqual(node.cpu, SchedulerAllocation(total: 64, allocated: 16))
        XCTAssertEqual(node.memoryMB, SchedulerAllocation(total: 512_000, allocated: 131_072))
        let running = try XCTUnwrap(node.jobs.first)
        XCTAssertEqual(running.id, "110")
        XCTAssertEqual(running.user, "local-owner")
        XCTAssertEqual(running.name, "unmasked résumé")
        XCTAssertEqual(running.remainingSeconds, 50)
        XCTAssertEqual(running.requestedGPUCount, 1)
        let pending = try XCTUnwrap(snapshot.pending.first)
        XCTAssertEqual(pending.user, "local-owner")
        XCTAssertEqual(pending.name, "queued calibration")
        XCTAssertEqual(pending.requestedGPUCount, 2)

        XCTAssertEqual(snapshot.leases?.map(\.id), ["lease-current"])
        let lease = try XCTUnwrap(snapshot.leases?.first)
        XCTAssertEqual(lease.state, "active")
        XCTAssertEqual(lease.jobID, "110")
        XCTAssertEqual(lease.node, "n1")
        XCTAssertEqual(lease.expiresAt, snapshot.generatedAt.addingTimeInterval(3_600))
        XCTAssertEqual(snapshot.staleLeases?.map(\.id), ["lease-missing"])
        XCTAssertEqual(snapshot.staleLeases?.first?.state, "stale")

        let telemetry = try XCTUnwrap(snapshot.telemetry)
        XCTAssertEqual(telemetry.sampledAt, snapshot.generatedAt.addingTimeInterval(-65))
        XCTAssertNil(telemetry.readError)
        let gpu = try XCTUnwrap(telemetry.nodes["n1"]?.devices.first)
        XCTAssertEqual(gpu.name, "NVIDIA H200")
        XCTAssertEqual(gpu.utilizationPercent, 48)
        XCTAssertEqual(gpu.memoryUsedMiB, 9_216)
        XCTAssertEqual(node.vramGB, 139)
    }

    func testChunkedSnapshotHandlesFragmentationTrailerAndStaleLeaseAlias() async throws {
        let body = Self.privateSnapshot(staleKey: "mleh_stale_leases")
        let (snapshot, _) = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nTransfer-Enc")
            Thread.sleep(forTimeInterval: 0.01)
            try peer.send("oding: chunked\r\nTrailer: X-Test-Trailer\r\n\r\n")
            let split = body.count / 2
            let first = body.prefix(split)
            try peer.send(String(first.count, radix: 16) + ";test=fragmented\r")
            Thread.sleep(forTimeInterval: 0.01)
            try peer.send("\n")
            try peer.send(first)
            try peer.send("\r\n")
            try peer.sendChunk(body.dropFirst(split))
            try peer.send("0\r\nX-Test-Trailer: done\r\n\r\n")
        }) { path in
            try await HubSocketClient().fetch(socketPath: path, fresh: false, timeout: 2)
        }
        XCTAssertEqual(snapshot.nodes.first?.jobs.first?.name, "unmasked résumé")
        XCTAssertEqual(snapshot.staleLeases?.map(\.id), ["lease-missing"])
    }

    func testInfersStaleLeasesFromActiveHubRowsOnlyWhenNoExplicitListIsPublished() async throws {
        let body = Data("""
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","nodes":[],"jobs":[],
         "mleh_leases":[
            {"lease_id":"terminal","state":"active","current_job_state":"COMPLETED"},
            {"lease_id":"replaced","state":"active","current_job_state":"FAILED","successor_job_id":5,"successor_job_state":"PENDING"},
            {"lease_id":"unverified","state":"active","current_job_state":"TIMEOUT","successor_job_id":"6"},
            {"lease_id":"retirable","state":"active","current_job_state":"PREEMPTED","successor_job_id":"7","successor_job_state":"CANCELLED"},
            {"lease_id":"no-proof","state":"active","current_job_state":null}]}
        """.utf8)
        let (snapshot, _) = try await withServer({ try $0.sendContentLength(body) }) { path in
            try await HubSocketClient().fetch(socketPath: path)
        }
        XCTAssertEqual(snapshot.staleLeases?.map(\.id), ["terminal", "retirable"])
        let explicitEmpty = Data((String(decoding: body.dropLast(), as: UTF8.self) + ",\"stale_leases\":[]}").utf8)
        let (authoritative, _) = try await withServer({ try $0.sendContentLength(explicitEmpty) }) { path in
            try await HubSocketClient().fetch(socketPath: path)
        }
        XCTAssertEqual(authoritative.staleLeases, [])
    }

    func testFreshFetchUsesFreshPathAndJSONHeadersWithEOFTermination() async throws {
        let body = Self.snapshotJSON(node: "n7")
        let (snapshot, request) = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n" + body)
        }) { path in
            try await HubSocketClient().fetch(socketPath: path, fresh: true, timeout: 2)
        }
        XCTAssertEqual(snapshot.nodes.map(\.name), ["n7"])
        XCTAssertEqual(request.line, "GET /v1/snapshot?fresh=1 HTTP/1.1")
        XCTAssertEqual(request.headers["host"], "localhost")
        XCTAssertEqual(request.headers["accept"], "application/json")
        XCTAssertEqual(request.headers["connection"]?.lowercased(), "close")
    }

    func testHealthMapsOnlyPublishedFields() async throws {
        let (health, request) = try await withServer({ peer in
            try peer.sendContentLength(Data(#"{"ok":true,"pid":1234,"uptime_s":81.5,"last_poll_age_s":2.25,"active_sse_clients":3}"#.utf8))
        }) { path in
            try await HubSocketClient().health(socketPath: path, timeout: 2)
        }
        XCTAssertEqual(request.line, "GET /v1/health HTTP/1.1")
        XCTAssertEqual(request.headers["accept"], "application/json")
        XCTAssertEqual(health.ok, true)
        XCTAssertEqual(health.pid, 1234)
        XCTAssertEqual(health.uptimeSeconds, 81.5)
        XCTAssertEqual(health.lastPollAgeSeconds, 2.25)
        XCTAssertEqual(health.activeSSEClients, 3)
    }

    func testMissingSocketAndNon200ResponseAreRejected() async throws {
        await expectFetchFailure("/tmp/cgc-test-\(UUID().uuidString.prefix(12)).sock")

        let body = Self.snapshotJSON(node: "not-a-success")
        for status in [201, 503] {
            _ = try await withServer({ peer in
                try peer.send("HTTP/1.1 \(status) Test\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
            }) { path in
                await expectFetchFailure(path, as: .badStatus(status))
            }
        }
    }

    func testDeclaredOversizeIsRejectedBeforeAnyBodyArrives() async throws {
        _ = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2097153\r\n\r\n")
            try peer.expectEOF("oversized declared body")
        }) { path in
            // The server's shorter deadline prevents a read timeout from passing this test.
            await expectFetchFailure(path, timeout: 6, as: .payloadTooLarge)
        }
    }

    func testStreamingRunawayIsRejectedBeforeServerCloses() async throws {
        _ = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n")
            let block = Data(repeating: 0x20, count: 16 * 1_024)
            for _ in 0..<128 { try peer.send(block) }
            try peer.send(" ") // One byte beyond 2 MiB; no declared length or EOF.
            try peer.expectEOF("streaming body over the size limit")
        }) { path in
            await expectFetchFailure(path, timeout: 6, as: .payloadTooLarge)
        }
    }

    func testTimeoutClosesAnIncompleteResponse() async throws {
        _ = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100\r\n\r\n{")
            try peer.expectEOF("timed-out request")
        }) { path in
            await expectFetchFailure(path, timeout: 0.25, as: .timedOut)
        }
    }

    func testMalformedUTF8AndMalformedJSONAreRejected() async throws {
        let text = Self.snapshotJSON(node: "bad-byte")
        var invalidUTF8 = Data(text.replacingOccurrences(of: "bad-byte", with: "\u{7f}").utf8)
        let invalidIndex = try XCTUnwrap(invalidUTF8.firstIndex(of: 0x7f))
        invalidUTF8[invalidIndex] = 0xff
        for body in [invalidUTF8, Data("{\"schema\":\"colby-gpu-status/1\",]".utf8)] {
            _ = try await withServer({ peer in
                try peer.sendContentLength(body)
            }) { path in
                await expectFetchFailure(path)
            }
        }
    }

    func testSocketPathBoundaryUsesUTF8ByteCount() async throws {
        let body = Data(Self.snapshotJSON(node: "at-limit").utf8)
        let (snapshot, _) = try await withServer(pathBytes: 103, { peer in
            try peer.sendContentLength(body)
        }) { path in
            let tooLong = path + "x"
            XCTAssertEqual(path.utf8.count, 103)
            XCTAssertEqual(tooLong.utf8.count, 104)
            XCTAssertLessThan(tooLong.count, 104)
            // The valid prefix is listening, so silently truncating the path would succeed.
            await expectFetchFailure(tooLong, as: .invalidSocketPath(tooLong))
            return try await HubSocketClient().fetch(socketPath: path, fresh: false, timeout: 2)
        }
        XCTAssertEqual(snapshot.nodes.map(\.name), ["at-limit"])
    }

    func testChunkedSSEYieldsTwoSnapshotsWithCommentHeartbeats() async throws {
        let first = Self.snapshotJSON(node: "n1")
        let second = Self.snapshotJSON(node: "n2")
        let (_, request) = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n")
            try peer.sendChunk(Data(": connected\r\n\r\nevent: snapshot\r\ndata: \(first.prefix(31))".utf8))
            try peer.sendChunk(Data("\(first.dropFirst(31))\r\n\r".utf8))
            let last = "\n: heartbeat\r\n\r\nevent: snapshot\r\ndata: \(second)\r\n\r\n"
            try peer.send("\(String(last.utf8.count, radix: 16))\r\n\(last)\r\n0\r\n\r\n")
        }) { path in
            let delivered = expectation(description: "two decoded SSE snapshots")
            var nodes: [[String]] = []
            let consumer = Task {
                do {
                    for try await snapshot in HubSocketClient().streamSnapshots(socketPath: path) {
                        nodes.append(snapshot.nodes.map(\.name))
                        if nodes.count == 2 { break }
                    }
                } catch {
                    XCTFail("SSE failed: \(error)")
                }
                delivered.fulfill()
            }
            defer { consumer.cancel() }
            await fulfillment(of: [delivered], timeout: 2)
            XCTAssertEqual(nodes, [["n1"], ["n2"]])
        }
        XCTAssertEqual(request.line, "GET /v1/events HTTP/1.1")
        XCTAssertEqual(request.headers["accept"], "text/event-stream")
        XCTAssertEqual(request.headers["connection"], "keep-alive")
    }

    func testMixedEventsSocketSubscribesToWatchAndDeliversTerminalBeforeSnapshot() async throws {
        let terminal = #"{"schema":"mleh-hub-event/v1","type":"job.terminal","details":{"job_id":"42","state":"FAILED"}}"#
        let snapshot = Self.snapshotJSON(node: "n1")
        let unhandled = #"{"schema":"mleh-hub-event/v1","type":"job.state","hub_epoch":"epoch-a"}"#
        let (messages, request) = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n")
            try peer.send("id: 10\nevent: watch\ndata: \(unhandled)\n\nid: 11\nevent: watch\ndata: \(terminal)\n\nevent: snapshot\ndata: \(snapshot)\n\n")
        }) { path in
            var messages: [HubStreamEvent] = []
            for try await message in HubSocketClient().streamEvents(socketPath: path, after: 9) { messages.append(message) }
            return messages
        }
        XCTAssertEqual(request.line, "GET /v1/events?types=snapshot,watch&since_id=9 HTTP/1.1")
        XCTAssertEqual(messages.count, 3)
        guard messages.count == 3, case let .watch(event) = messages[1], case let .snapshot(update) = messages[2] else {
            return XCTFail("Expected the cursor, terminal proof, then the corresponding scheduler snapshot")
        }
        XCTAssertEqual(messages[0], .watchCursor(.init(eventID: 10, epoch: "epoch-a")))
        XCTAssertEqual(event.eventID, 11)
        XCTAssertEqual(event.jobID, "42")
        XCTAssertEqual(event.state, "FAILED")
        XCTAssertEqual(update.nodes.map(\.name), ["n1"])
    }

    func testBurstCoalescesOnlySnapshotsAndKeepsEveryLifecycleFrameInOrder() async throws {
        let stream = HubEventStream { inbox, signal in
            do {
                for id in 1...100 {
                    let snapshot = ClusterSnapshot(generatedAt: Date(timeIntervalSince1970: Double(id)),
                                                   nodes: [], pending: [])
                    try inbox.append(.snapshot(snapshot), signal: signal)
                    var watch = HubWatchEvent(type: .leaseClosed, leaseID: "lease-\(id)")
                    watch.eventID = id
                    try inbox.append(.watch(watch), signal: signal)
                }
                signal.finish()
            } catch {
                signal.finish(throwing: error)
            }
            return {}
        }

        var ids: [Int] = []
        var snapshots: [Date] = []
        for try await event in stream {
            switch event {
            case let .watch(watch): ids.append(try XCTUnwrap(watch.eventID))
            case let .snapshot(snapshot):
                XCTAssertEqual(ids.last, 99, "The retained snapshot must not move past a later lifecycle frame")
                snapshots.append(snapshot.generatedAt)
            case .watchCursor: XCTFail("Unexpected unhandled watch record")
            }
        }
        XCTAssertEqual(ids, Array(1...100))
        XCTAssertEqual(snapshots, [Date(timeIntervalSince1970: 100)])
    }

    func testCancellingSSEConsumerClosesAStillOpenSocket() async throws {
        let body = Self.snapshotJSON(node: "held-open")
        let cancelRequested = DispatchSemaphore(value: 0)
        _ = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\nevent: snapshot\r\ndata: " + body + "\r\n\r\n")
            try peer.expectEOF("SSE consumer cancellation")
            guard cancelRequested.wait(timeout: .now()) == .success else {
                throw SocketTestError(description: "SSE socket closed before cancellation")
            }
        }) { path in
            let didReceive = expectation(description: "snapshot before cancellation")
            let didExit = expectation(description: "SSE consumer exits")
            let consumer = Task {
                defer { didExit.fulfill() }
                do {
                    for try await snapshot in HubSocketClient().streamSnapshots(socketPath: path) {
                        XCTAssertEqual(snapshot.nodes.map(\.name), ["held-open"])
                        didReceive.fulfill()
                    }
                } catch {
                    if !Task.isCancelled { XCTFail("SSE failed before cancellation: \(error)") }
                }
            }
            await fulfillment(of: [didReceive], timeout: 2)
            cancelRequested.signal()
            consumer.cancel()
            await fulfillment(of: [didExit], timeout: 2)
        }
    }

    func testRouterStateAsksTheQueryEndpointAndDecodesTheRanking() async throws {
        let query = RouterQuery(minVRAMGB: 40, durationMinutes: 30, role: .train, gpus: 1, hostMemoryGB: 10)
        let (state, request) = try await withServer({ peer in
            try peer.sendContentLength(Data(RouterModelsTests.wrappedState.utf8))
        }) { path in
            try await HubSocketClient().routerState(socketPath: path, query: query)
        }
        XCTAssertEqual(
            request.line,
            "GET /v1/router/state?min_vram_gb=40&duration_minutes=30&gpus=1&role=train&host_mem_mib=10240 HTTP/1.1"
        )
        XCTAssertEqual(request.headers["accept"], "application/json")
        XCTAssertEqual(state.estimate.candidates.map(\.gpuProfile), ["rtxpro6000", "a100", "h200"])
    }

    func testLeaseAndBoardEndpointsDecodeTheirPayloads() async throws {
        let (leases, leaseRequest) = try await withServer({ peer in
            try peer.sendContentLength(Data(RouterModelsTests.leaseStatus.utf8))
        }) { path in
            try await HubSocketClient().leaseStatus(socketPath: path)
        }
        XCTAssertEqual(leaseRequest.line, "GET /v1/leases/status HTTP/1.1")
        XCTAssertEqual(leases?.leases.map(\.id), ["lease-a", "lease-b", "lease-c", "lease-d"])

        let (board, boardRequest) = try await withServer({ peer in
            try peer.sendContentLength(Data(RouterModelsTests.boardBrief.utf8))
        }) { path in
            try await HubSocketClient().boardBrief(socketPath: path)
        }
        XCTAssertEqual(boardRequest.line, "GET /v1/board/brief HTTP/1.1")
        XCTAssertEqual(board?.claims.map(\.title), ["FACTMASK-SFT-12B"])
    }

    func testLeaseAndBoardEndpointsReadAsAbsentWhenTheHubAnswers404Or503() async throws {
        for status in [404, 503] {
            let (leases, _) = try await withServer({ peer in try peer.send(Self.emptyResponse(status)) }) { path in
                try await HubSocketClient().leaseStatus(socketPath: path)
            }
            XCTAssertNil(leases, "HTTP \(status)")
            let (board, _) = try await withServer({ peer in try peer.send(Self.emptyResponse(status)) }) { path in
                try await HubSocketClient().boardBrief(socketPath: path)
            }
            XCTAssertNil(board, "HTTP \(status)")
        }
    }

    func testOnlyTheOptionalEndpointsForgiveAMissingSource() async throws {
        _ = try await withServer({ peer in try peer.send(Self.emptyResponse(500)) }) { path in
            do {
                _ = try await HubSocketClient().leaseStatus(socketPath: path)
                XCTFail("A 500 from the lease registry is a failure, not an absent registry")
            } catch {
                XCTAssertEqual(error as? HubSocketError, .badStatus(500))
            }
        }
        for status in [400, 503] {
            _ = try await withServer({ peer in try peer.send(Self.emptyResponse(status)) }) { path in
                do {
                    _ = try await HubSocketClient().routerState(socketPath: path, query: RouterQuery())
                    XCTFail("The router endpoint has no optional reading")
                } catch {
                    XCTAssertEqual(error as? HubSocketError, .badStatus(status))
                }
            }
        }
    }

    func testCancellingARouterRequestClosesItsSocketLongBeforeTheTimeout() async throws {
        let requestArrived = expectation(description: "router request reached the hub")
        _ = try await withServer({ peer in
            requestArrived.fulfill()
            try peer.expectEOF("router request cancellation")
        }) { path in
            let started = ContinuousClock.now
            let request = Task {
                try await HubSocketClient().routerState(socketPath: path, query: RouterQuery(), timeout: 3)
            }
            await fulfillment(of: [requestArrived], timeout: 2)
            request.cancel()
            do {
                _ = try await request.value
                XCTFail("A cancelled router request must not produce a ranking")
            } catch {
                XCTAssertTrue(error is CancellationError, "\(error)")
            }
            XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
        }
    }

    private nonisolated static func emptyResponse(_ status: Int) -> String {
        "HTTP/1.1 \(status) Test\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"
    }

    private func withServer<Value>(
        pathBytes: Int? = nil,
        _ respond: @escaping @Sendable (SocketTestPeer) throws -> Void,
        operation: (String) async throws -> Value
    ) async throws -> (Value, SocketTestRequest) {
        let server = try SocketTestServer(pathBytes: pathBytes, respond: respond)
        let value: Value
        do {
            value = try await operation(server.path)
        } catch {
            // Join even on failure so the descriptor and path are always reclaimed.
            _ = await server.finished.result
            throw error
        }
        return (value, try await server.finished.value)
    }

    private func expectFetchFailure(
        _ path: String, timeout: TimeInterval = 2, as expected: HubSocketError? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            _ = try await HubSocketClient().fetch(socketPath: path, fresh: false, timeout: timeout)
            XCTFail("Expected the socket fetch to fail", file: file, line: line)
        } catch {
            if let expected { XCTAssertEqual(error as? HubSocketError, expected, file: file, line: line) }
        }
    }

    private static func snapshotJSON(node: String) -> String {
        #"{"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","nodes":[{"name":"\#(node)","state":"idle","gpu_type":"L4","gpus_total":1,"gpus_used":0}],"jobs":[]}"#
    }

    private static func privateSnapshot(staleKey: String = "stale_leases") -> Data {
        Data("""
        {
          "schema":"colby-gpu-status/1", "generated_at":"2026-12-05T14:00:00Z", "jobs_scope":"owned_queue",
          "nodes":[{"name":"n1","state":"mixed","gpus":[{"type":"H200","total":4,"used":1}],
                    "cpus_total":64,"cpus_alloc":16,"mem_total_mb":512000,"mem_alloc_mb":131072}],
          "jobs":[
            {"id":110,"state":"RUNNING","user":"local-owner","name":"unmasked résumé","nodes":["n1"],"gpus":1,"elapsed_s":10,"time_limit_s":60},
            {"id":111,"state":"PENDING","user":"local-owner","name":"queued calibration","gpus":2,"reason":"Resources"}
          ],
          "mleh_leases":[{"lease_id":"lease-current","profile":"h200","state":"active","current_job_id":110,
                          "current_job_state":"RUNNING","current_node":"n1","expires_at":"2026-12-05T15:00:00Z"}],
          "\(staleKey)":[{"lease_id":"lease-missing","profile":"h200","state":"stale","current_job_id":"109"}],
          "mleh_telemetry":{"timestamp":"2026-12-05T13:58:55Z","nodes":[{"node":"n1","gpus":[
            {"index":0,"name":"NVIDIA H200","utilization_percent":48,"memory_used_mib":9216,"memory_total_mib":142336}
          ]}]}
        }
        """.utf8)
    }
}

final class HubMenuBarSourceRegressionTests: XCTestCase {
    func testMenuBarLabelRemainsStaticAndStoreOwnsItsClock() throws {
        let app = try source("ColbyGPUClusterApp.swift")
        XCTAssertTrue(app.contains("""
                MenuBarExtra {
                    MenuBarPanel(store: store)
                } label: {
                    MenuBarStatusLabel(store: store)
                }
                .menuBarExtraStyle(.window)
        """), "Keep the complete MenuBarExtra label limited to the status helper")
        XCTAssertTrue(app.contains("ClusterStore.shared.shutdown()"))

        let menu = try source("MenuBarView.swift")
        XCTAssertTrue(menu.contains("""
        struct MenuBarStatusLabel: View {
            let store: ClusterStore

            var body: some View {
                let presentation = store.menuBarStatus
                HStack(spacing: 4) {
                    Image(systemName: presentation.symbolName)
                    Text(presentation.text).monospacedDigit()
                }
                .accessibilityLabel(presentation.accessibilityLabel)
            }
        }
        """), "Keep timelines and dynamic builders out of the complete status label helper")

        let store = try source("AppModel.swift")
        XCTAssertTrue(store.contains("private(set) var menuBarStatus = MenuBarStatusPresentation.checking"))
        XCTAssertTrue(store.contains("@ObservationIgnored private var menuBarClock: Task<Void, Never>?"))
        XCTAssertTrue(store.contains("""
            func startMenuBarClock() {
                guard menuBarClock == nil else { return }
                menuBarClock = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(15)) } catch { return }
                        guard !Task.isCancelled, let self else { return }
                        self.updateMenuBarStatus()
                    }
                }
            }
        """), "The store's single task owns the badge clock")
        XCTAssertTrue(store.contains("if next != menuBarStatus { menuBarStatus = next }"))
        XCTAssertTrue(store.contains("""
            func shutdown() {
                menuBarClock?.cancel()
                menuBarClock = nil
        """))
    }

    private func source(_ filename: String) throws -> String {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: package.appendingPathComponent("Sources/ColbyGPUCluster/\(filename)"), encoding: .utf8)
    }
}

// One real, one-request Unix listener. Only its worker owns the accepted socket;
// nonblocking I/O and one monotonic deadline bound every exit path.
private struct SocketTestServer {
    let path: String
    let finished: Task<SocketTestRequest, any Error>

    init(pathBytes: Int?, respond: @escaping @Sendable (SocketTestPeer) throws -> Void) throws {
        let base = "/tmp/cgc-test-\(UUID().uuidString.prefix(12))"
        let padding = (pathBytes ?? (base.utf8.count + 5)) - base.utf8.count - 5
        let path = base + String(repeating: "é", count: padding / 2) + (padding.isMultiple(of: 2) ? "" : "x") + ".sock"
        let listener = try Self.listen(at: path)
        self.path = path
        self.finished = Task {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(with: Result {
                        defer {
                            Darwin.close(listener)
                            Darwin.unlink(path)
                        }
                        let deadline = DispatchTime.now().uptimeNanoseconds + 4_000_000_000
                        let listeningPeer = SocketTestPeer(fd: listener, deadline: deadline)
                        let accepted: Int32 = try listeningPeer.io(POLLIN, "accept") { Darwin.accept(listener, nil, nil) }
                        defer { Darwin.close(accepted) }
                        guard Darwin.fcntl(accepted, F_SETFL, O_NONBLOCK) == 0 else {
                            throw SocketTestError.system("fcntl accepted socket")
                        }
                        var enabled: Int32 = 1
                        guard setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                            throw SocketTestError.system("setsockopt SO_NOSIGPIPE")
                        }
                        let peer = SocketTestPeer(fd: accepted, deadline: deadline)
                        let request = try peer.readRequest()
                        try respond(peer)
                        return request
                    })
                }
            }
        }
    }

    private static func listen(at path: String) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketTestError.system("socket") }
        var bound = false
        do {
            guard Darwin.fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                throw SocketTestError.system("fcntl listener")
            }
            var address = sockaddr_un()
            let length = socklen_t(MemoryLayout<sockaddr_un>.size)
            address.sun_len = UInt8(length)
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) }
            }
            guard result == 0 else { throw SocketTestError.system("bind") }
            bound = true
            guard Darwin.listen(fd, 1) == 0 else { throw SocketTestError.system("listen") }
            return fd
        } catch {
            Darwin.close(fd)
            if bound { Darwin.unlink(path) }
            throw error
        }
    }
}

private struct SocketTestError: Error, CustomStringConvertible {
    let description: String

    static func system(_ operation: String, code: Int32 = errno) -> Self {
        Self(description: "\(operation): \(String(cString: strerror(code))) (\(code))")
    }
}

private struct SocketTestRequest: Sendable {
    let line: String
    let headers: [String: String]
}

private struct SocketTestPeer: Sendable {
    let fd: Int32
    let deadline: UInt64

    func io<Value: FixedWidthInteger>(_ event: Int32, _ operation: String, _ call: () -> Value) throws -> Value {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw SocketTestError(description: "Timed out waiting for \(operation)") }
            let remainingMS = Int32((deadline - now + 999_999) / 1_000_000)
            var descriptor = pollfd(fd: fd, events: Int16(event), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, remainingMS)
            if ready == 0 { continue }
            if ready < 0 {
                let code = errno
                if code == EINTR { continue }
                throw SocketTestError.system("poll for \(operation)", code: code)
            }
            let result = call()
            if result >= 0 { return result }
            let code = errno
            if code == EINTR || code == EAGAIN || code == EWOULDBLOCK { continue }
            throw SocketTestError.system(operation, code: code)
        }
    }

    func readRequest() throws -> SocketTestRequest {
        let separator = Data("\r\n\r\n".utf8)
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while request.count < 8_192 {
            let count = try io(POLLIN, "receive HTTP request") {
                buffer.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress, $0.count, 0) }
            }
            guard count > 0 else { break }
            request.append(contentsOf: buffer.prefix(count))
            guard let end = request.range(of: separator)?.lowerBound else { continue }
            let lines = String(decoding: request.prefix(end), as: UTF8.self).components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { throw SocketTestError(description: "Malformed request header: \(line)") }
                headers[pair[0].lowercased()] = pair[1].trimmingCharacters(in: .whitespaces)
            }
            return SocketTestRequest(line: lines[0], headers: headers)
        }
        throw SocketTestError(description: "Did not receive complete HTTP request headers")
    }

    func sendContentLength(_ bytes: Data) throws {
        try send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(bytes.count)\r\n\r\n")
        try send(bytes)
    }

    func sendChunk(_ bytes: Data) throws {
        try send(String(bytes.count, radix: 16) + "\r\n")
        try send(bytes)
        try send("\r\n")
    }

    func send(_ text: String) throws { try send(Data(text.utf8)) }

    func send(_ bytes: Data) throws {
        try bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let sent = try io(POLLOUT, "send HTTP response") {
                    Darwin.send(fd, base.advanced(by: offset), buffer.count - offset, 0)
                }
                guard sent > 0 else { throw SocketTestError(description: "No progress sending HTTP response") }
                offset += sent
            }
        }
    }

    func expectEOF(_ reason: String) throws {
        var byte: UInt8 = 0
        let count = try io(POLLIN, "client EOF after \(reason)") { Darwin.recv(fd, &byte, 1, 0) }
        guard count == 0 else { throw SocketTestError(description: "Received more client data rather than EOF after \(reason)") }
    }
}
