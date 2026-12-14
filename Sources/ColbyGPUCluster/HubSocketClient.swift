import Darwin
import Dispatch
import Foundation

struct HubHealth: Decodable, Equatable, Sendable {
    let ok: Bool
    let pid: Int
    let uptimeSeconds: TimeInterval
    let lastPollAgeSeconds: TimeInterval?
    let activeSSEClients: Int

    private enum CodingKeys: String, CodingKey {
        case ok, pid
        case uptimeSeconds = "uptime_s"
        case lastPollAgeSeconds = "last_poll_age_s"
        case activeSSEClients = "active_sse_clients"
    }
}

enum HubSocketError: LocalizedError, Equatable, Sendable {
    case invalidSocketPath(String)
    case systemCall(String, Int32)
    case timedOut
    case invalidHTTPResponse
    case badStatus(Int)
    case unexpectedEOF
    case payloadTooLarge
    case invalidUTF8
    case watchBacklog

    var errorDescription: String? {
        switch self {
        case let .invalidSocketPath(path): "Not a usable hub socket path: \(path)"
        case let .systemCall(operation, code): "Hub socket \(operation) failed (errno \(code))."
        case .timedOut: "The hub socket timed out."
        case .invalidHTTPResponse: "The hub returned a malformed HTTP response."
        case let .badStatus(code): "The hub returned HTTP \(code)."
        case .unexpectedEOF: "The hub closed the connection before its response was complete."
        case .payloadTooLarge: "The hub payload exceeds the 2 MiB limit."
        case .invalidUTF8: "The hub payload is not valid UTF-8."
        case .watchBacklog: "The hub delivered lifecycle events faster than they could be consumed."
        }
    }
}

struct HubWatchEvent: Equatable, Sendable, Decodable {
    enum Kind: String, Decodable, Sendable {
        case jobTerminal = "job.terminal"
        case leaseClosed = "lease.closed"
        case leaseExpiring = "lease.expiring"
    }

    let type: Kind
    var jobID: String? = nil
    var state: String? = nil
    var leaseID: String? = nil
    var node: String? = nil
    var profile: String? = nil
    var expiresAt: Date? = nil
    var remainingSeconds: Int? = nil
    var observedAt: Date? = nil
    var eventID: Int? = nil
    var hubEpoch: String? = nil

    init(type: Kind, jobID: String? = nil, state: String? = nil, leaseID: String? = nil,
         node: String? = nil, profile: String? = nil, expiresAt: Date? = nil) {
        self.type = type
        self.jobID = jobID
        self.state = state
        self.leaseID = leaseID
        self.node = node
        self.profile = profile
        self.expiresAt = expiresAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        guard values.text("schema") == "mleh-hub-event/v1" else {
            throw DecodingError.dataCorruptedError(forKey: "schema", in: values, debugDescription: "Unsupported watch event schema")
        }
        type = try values.decode(Kind.self, forKey: "type")
        let details = values.child("details")
        func text(_ keys: HubKey...) -> String? {
            for key in keys {
                if let value = details?.text(key) ?? values.text(key) { return value }
            }
            return nil
        }
        jobID = text("job_id", "jobID", "jobId", "current_job_id", "slurm_job_id")
        state = text("job_state", "jobState", "scheduler_state", "state", "final_state")
        leaseID = text("lease_id", "leaseID", "leaseId")
        node = text("node", "current_node", "node_name")
        profile = text("profile")
        let expiry = text("expires_at", "expiresAt")
        expiresAt = ISO8601Parsing.date(expiry) ?? expiry.flatMap(Double.init).flatMap {
            $0.isFinite ? Date(timeIntervalSince1970: $0) : nil
        }
        remainingSeconds = text("remaining_s", "remainingSeconds").flatMap(Int.init)
        observedAt = values.date("observed_at") ?? values.date("observedAt")
        eventID = values.integer("event_id") ?? values.integer("eventID")
        hubEpoch = values.text("hub_epoch") ?? values.text("hubEpoch")
    }
}

struct HubWatchCursor: Equatable, Sendable {
    let eventID: Int
    let epoch: String?
}

enum HubStreamEvent: Equatable, Sendable {
    case snapshot(ClusterSnapshot)
    case watch(HubWatchEvent)
    /// The server sequences event types the city intentionally does not display.
    case watchCursor(HubWatchCursor)
}

/// One replaceable snapshot and a bounded FIFO of lifecycle frames. The wake
/// stream is only a signal: dropping a redundant signal cannot drop an event.
struct HubEventStream: AsyncSequence, Sendable {
    typealias Element = HubStreamEvent

    fileprivate final class Lifetime: Sendable {
        let stop: @Sendable () -> Void

        init(stop: @escaping @Sendable () -> Void) { self.stop = stop }
        deinit { stop() }
    }

    private let signals: AsyncThrowingStream<Void, Error>
    private let inbox: HubEventInbox
    private let lifetime: Lifetime

    init(start: (HubEventInbox, AsyncThrowingStream<Void, Error>.Continuation) -> @Sendable () -> Void) {
        let (signals, signal) = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let inbox = HubEventInbox()
        self.signals = signals
        self.inbox = inbox
        let stop = start(inbox, signal)
        lifetime = Lifetime(stop: stop)
        signal.onTermination = { _ in stop() }
    }

    func cancel() { lifetime.stop() }

    func makeAsyncIterator() -> Iterator {
        Iterator(signals: signals.makeAsyncIterator(), inbox: inbox, lifetime: lifetime)
    }

    struct Iterator: AsyncIteratorProtocol {
        fileprivate var signals: AsyncThrowingStream<Void, Error>.Iterator
        fileprivate let inbox: HubEventInbox
        fileprivate let lifetime: Lifetime

        mutating func next() async throws -> HubStreamEvent? {
            while !Task.isCancelled {
                if let event = inbox.pop() { return event }
                guard try await signals.next() != nil else { return nil }
            }
            throw CancellationError()
        }
    }
}

final class HubEventInbox: @unchecked Sendable {
    /// Accommodate a full replay from the hub's 500-record history.
    private static let watchLimit = 512
    private enum WatchFrame {
        case watch(HubWatchEvent)
        case cursor(HubWatchCursor)
    }

    private let lock = NSLock()
    private var lifecycle: [WatchFrame] = []
    private var head = 0
    private var latest: ClusterSnapshot?
    private var snapshotAfter = 0

    func append(_ event: HubStreamEvent, signal: AsyncThrowingStream<Void, Error>.Continuation) throws {
        try lock.withLock {
            switch event {
            case let .snapshot(snapshot):
                latest = snapshot
                snapshotAfter = lifecycle.count
            case let .watch(watch):
                try push(.watch(watch))
            case let .watchCursor(cursor):
                try push(.cursor(cursor))
            }
        }
        if case .terminated = signal.yield(()) { throw CancellationError() }
    }

    private func push(_ frame: WatchFrame) throws {
        guard lifecycle.count - head < Self.watchLimit else { throw HubSocketError.watchBacklog }
        lifecycle.append(frame)
    }

    fileprivate func pop() -> HubStreamEvent? {
        lock.withLock {
            if let latest, snapshotAfter <= head {
                self.latest = nil
                return .snapshot(latest)
            }
            guard head < lifecycle.count else { return nil }
            let frame = lifecycle[head]
            head += 1
            if head == lifecycle.count || head == Self.watchLimit {
                lifecycle.removeFirst(head)
                snapshotAfter = max(0, snapshotAfter - head)
                head = 0
            }
            switch frame {
            case let .watch(watch): return .watch(watch)
            case let .cursor(cursor): return .watchCursor(cursor)
            }
        }
    }
}

struct HubSocketClient: Sendable {
    fileprivate static let maximumPayloadBytes = 2 * 1_024 * 1_024
    private static let streamConnectTimeout: TimeInterval = 2

    static func resolvedPath(_ path: String) -> String {
        (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
    }

    func fetch(socketPath: String, fresh: Bool = false, timeout: TimeInterval = 2) async throws -> ClusterSnapshot {
        let path = Self.resolvedPath(socketPath)
        return try await Self.run { cancellation in
            let data = try Self.body(
                path: path, endpoint: fresh ? "/v1/snapshot?fresh=1" : "/v1/snapshot",
                timeout: timeout, cancellation: cancellation
            )
            return try StatusFeedMapper.snapshot(from: data, localPath: path, inferStaleLeases: true)
        }
    }

    func health(socketPath: String, timeout: TimeInterval = 2) async throws -> HubHealth {
        try await json(socketPath: socketPath, endpoint: "/v1/health", timeout: timeout)
    }

    /// Ranks GPU profiles for `query` against the hub's current observation.
    func routerState(socketPath: String, query: RouterQuery, timeout: TimeInterval = 2) async throws -> RouterState {
        try await json(socketPath: socketPath, endpoint: query.endpoint, timeout: timeout)
    }

    /// Retained leases, or `nil` when this hub has no lease registry to report.
    func leaseStatus(socketPath: String, timeout: TimeInterval = 2) async throws -> HarnessLeaseStatus? {
        try await optionalJSON(socketPath: socketPath, endpoint: "/v1/leases/status", timeout: timeout)
    }

    /// The coordination board's brief, or `nil` when this hub does not publish one.
    func boardBrief(socketPath: String, timeout: TimeInterval = 2) async throws -> BoardBrief? {
        try await optionalJSON(socketPath: socketPath, endpoint: "/v1/board/brief", timeout: timeout)
    }

    /// Reads and decodes on the socket worker, never on the caller's actor.
    private func json<Value: Decodable & Sendable>(
        socketPath: String, endpoint: String, timeout: TimeInterval
    ) async throws -> Value {
        let path = Self.resolvedPath(socketPath)
        return try await Self.run { cancellation in
            let data = try Self.body(path: path, endpoint: endpoint, timeout: timeout, cancellation: cancellation)
            return try JSONDecoder().decode(Value.self, from: data)
        }
    }

    /// Hubs answer 404 for an endpoint they predate and 503 while its source is unavailable.
    private func optionalJSON<Value: Decodable & Sendable>(
        socketPath: String, endpoint: String, timeout: TimeInterval
    ) async throws -> Value? {
        do {
            return try await json(socketPath: socketPath, endpoint: endpoint, timeout: timeout)
        } catch HubSocketError.badStatus(404), HubSocketError.badStatus(503) {
            return nil
        }
    }

    func streamSnapshots(socketPath: String) -> AsyncThrowingStream<ClusterSnapshot, Error> {
        let path = Self.resolvedPath(socketPath)
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let stop = startStream(path: path, watch: false, after: nil, emit: { event in
                if case let .snapshot(snapshot) = event, case .terminated = continuation.yield(snapshot) {
                    throw CancellationError()
                }
            }, finish: { error in continuation.finish(throwing: error) })
            continuation.onTermination = { _ in stop() }
        }
    }

    func streamEvents(socketPath: String, after eventID: Int? = nil) -> HubEventStream {
        let path = Self.resolvedPath(socketPath)
        return HubEventStream { inbox, signal in
            startStream(path: path, watch: true, after: eventID, emit: { event in
                try inbox.append(event, signal: signal)
            }, finish: { error in signal.finish(throwing: error) })
        }
    }

    private func startStream(
        path: String, watch: Bool, after eventID: Int?,
        emit: @escaping @Sendable (HubStreamEvent) throws -> Void,
        finish: @escaping @Sendable (Error?) -> Void
    ) -> @Sendable () -> Void {
        let cancellation: HubSocketCancellation
        do {
            cancellation = try HubSocketCancellation()
        } catch {
            finish(error)
            return {}
        }
        DispatchQueue.global(qos: .utility).async {
            do {
                func consume(_ endpoint: String) throws {
                    let connection = try HubHTTPConnection.open(
                        path: path, timeout: Self.streamConnectTimeout, cancellation: cancellation
                    )
                    let framing = try connection.request(endpoint, accept: "text/event-stream", keepAlive: true)
                    connection.beginStreaming()
                    var decoder = HubSSEDecoder()
                    try connection.readBody(framing) { bytes in
                        try decoder.feed(bytes) { message in
                            switch message {
                            case let .snapshot(data):
                                // Do not let Foundation infer a non-UTF-8 JSON encoding.
                                guard !data.contains(0) else { throw HubSocketError.invalidUTF8 }
                                try emit(.snapshot(StatusFeedMapper.snapshot(
                                    from: data, localPath: path, inferStaleLeases: true
                                )))
                            case let .watch(event):
                                if watch { try emit(.watch(event)) }
                            case let .watchCursor(cursor):
                                if watch { try emit(.watchCursor(cursor)) }
                            }
                        }
                    }
                    try decoder.finish()
                }
                if watch {
                    let resume = eventID.map { "&since_id=\($0)" } ?? ""
                    do {
                        try consume("/v1/events?types=snapshot,watch" + resume)
                    } catch HubSocketError.badStatus(400), HubSocketError.badStatus(404) {
                        try consume("/v1/events")
                    }
                } else {
                    try consume("/v1/events")
                }
                finish(nil)
            } catch {
                finish(error)
            }
        }
        return { cancellation.cancel() }
    }

    private static func run<T: Sendable>(
        _ operation: @escaping @Sendable (HubSocketCancellation) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let cancellation = try HubSocketCancellation()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        try cancellation.check()
                        let value = try operation(cancellation)
                        try cancellation.check()
                        continuation.resume(returning: value)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
        try Task.checkCancellation()
        return result
    }

    private static func body(
        path: String, endpoint: String, timeout: TimeInterval, cancellation: HubSocketCancellation
    ) throws -> Data {
        let connection = try HubHTTPConnection.open(path: path, timeout: timeout, cancellation: cancellation)
        let framing = try connection.request(endpoint, accept: "application/json")
        var data = Data()
        try connection.readBody(framing, limit: maximumPayloadBytes) { data.append(contentsOf: $0) }
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else {
            throw HubSocketError.invalidUTF8
        }
        return data
    }
}

// The worker owns the network socket. Cancellation only signals this pipe; the
// retained token keeps both pipe ends open until the worker and handler are done.
private final class HubSocketCancellation: @unchecked Sendable {
    let readEnd: Int32
    private let writeEnd: Int32
    private let lock = NSLock()
    private var cancelled = false

    init() throws {
        var ends: [Int32] = [-1, -1]
        guard Darwin.pipe(&ends) == 0 else { throw HubSocketError.systemCall("pipe", errno) }
        do {
            try closeOnExec(ends[0])
            try closeOnExec(ends[1])
        } catch {
            Darwin.close(ends[0])
            Darwin.close(ends[1])
            throw error
        }
        readEnd = ends[0]
        writeEnd = ends[1]
    }

    deinit {
        Darwin.close(readEnd)
        Darwin.close(writeEnd)
    }

    func cancel() {
        let shouldSignal = lock.withLock {
            guard !cancelled else { return false }
            cancelled = true
            return true
        }
        guard shouldSignal else { return }
        var byte: UInt8 = 1
        // Only one writer sends a single byte into an empty pipe; it cannot fill.
        while Darwin.write(writeEnd, &byte, 1) == -1 && errno == EINTR {}
    }

    func check() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
}

private func closeOnExec(_ descriptor: Int32) throws {
    guard Darwin.fcntl(descriptor, F_SETFD, FD_CLOEXEC) != -1 else {
        throw HubSocketError.systemCall("fcntl", errno)
    }
}

private enum HubHTTPFraming {
    case contentLength(Int)
    case chunked
    case eof
}

private final class HubHTTPConnection {
    private static let metadataLimit = 64 * 1_024
    private static let wireIdleTimeout: TimeInterval = 90
    private let descriptor: Int32
    private let cancellation: HubSocketCancellation
    private var wireDeadline: TimeInterval
    private var streaming = false
    private var buffer = [UInt8](repeating: 0, count: 16 * 1_024)
    private var cursor = 0
    private var count = 0

    private init(descriptor: Int32, deadline: TimeInterval, cancellation: HubSocketCancellation) {
        self.descriptor = descriptor
        self.wireDeadline = deadline
        self.cancellation = cancellation
    }

    deinit { Darwin.close(descriptor) }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func open(path: String, timeout: TimeInterval, cancellation: HubSocketCancellation) throws -> HubHTTPConnection {
        try cancellation.check()
        guard timeout.isFinite, timeout > 0 else { throw HubSocketError.timedOut }
        let deadline = now + timeout
        var address = sockaddr_un()
        let length = path.utf8.count
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard length > 0, length < capacity, !path.utf8.contains(0) else {
            throw HubSocketError.invalidSocketPath(path)
        }
        let addressLength = MemoryLayout<sockaddr_un>.size - capacity + length + 1
        address.sun_len = UInt8(addressLength)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor != -1 else { throw HubSocketError.systemCall("socket", errno) }
        let connection = HubHTTPConnection(descriptor: descriptor, deadline: deadline, cancellation: cancellation)
        try closeOnExec(descriptor)
        guard Darwin.fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else {
            throw HubSocketError.systemCall("fcntl", errno)
        }
        var noSigPipe: Int32 = 1
        guard Darwin.setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw HubSocketError.systemCall("setsockopt", errno)
        }
        _ = try connection.remainingTime()
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(addressLength))
            }
        }
        if result != 0 {
            let code = errno
            guard code == EINPROGRESS || code == EINTR || code == EALREADY else {
                throw HubSocketError.systemCall("connect", code)
            }
            try connection.wait(for: Int16(POLLOUT))
            var status: Int32 = 0
            var statusSize = socklen_t(MemoryLayout<Int32>.size)
            guard Darwin.getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &status, &statusSize) == 0 else {
                throw HubSocketError.systemCall("getsockopt", errno)
            }
            guard status == 0 else { throw HubSocketError.systemCall("connect", status) }
        }
        return connection
    }

    func request(_ endpoint: String, accept: String, keepAlive: Bool = false) throws -> HubHTTPFraming {
        let connection = keepAlive ? "keep-alive" : "close"
        var request = "GET \(endpoint) HTTP/1.1\r\nHost: localhost\r\nAccept: \(accept)\r\nConnection: \(connection)\r\n\r\n"
        try request.withUTF8 { bytes in
            var written = 0
            while written < bytes.count {
                _ = try remainingTime()
                let n = Darwin.send(descriptor, bytes.baseAddress!.advanced(by: written), bytes.count - written, 0)
                if n > 0 {
                    written += n
                } else if n == 0 {
                    throw HubSocketError.unexpectedEOF
                } else {
                    let code = errno
                    if code == EINTR { continue }
                    guard code == EAGAIN || code == EWOULDBLOCK else {
                        throw HubSocketError.systemCall("send", code)
                    }
                    try wait(for: Int16(POLLOUT))
                }
            }
        }
        return try readHeaders()
    }

    func beginStreaming() {
        streaming = true
        wireDeadline = Self.now + Self.wireIdleTimeout
    }

    func readBody(
        _ framing: HubHTTPFraming, limit: Int? = nil, consume: (ArraySlice<UInt8>) throws -> Void
    ) throws {
        var budget = limit ?? Int.max
        switch framing {
        case let .contentLength(length):
            guard length <= budget else { throw HubSocketError.payloadTooLarge }
            try readExactly(length, consume: consume)
        case .chunked:
            while true {
                let line = try readHTTPLine(8 * 1_024)
                let hex = line.prefix { $0 != 59 } // Ignore chunk extensions after ';'.
                guard !hex.isEmpty, hex.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                      let size = Int(String(decoding: hex, as: UTF8.self), radix: 16) else {
                    throw HubSocketError.invalidHTTPResponse
                }
                if size == 0 {
                    try readTrailers()
                    return
                }
                guard size <= budget else { throw HubSocketError.payloadTooLarge }
                if limit != nil { budget -= size }
                try readExactly(size, consume: consume)
                guard try readHTTPLine(2).isEmpty else { throw HubSocketError.invalidHTTPResponse }
            }
        case .eof:
            while try consumeAvailable(upTo: Int.max, { bytes in
                if limit != nil {
                    guard bytes.count <= budget else { throw HubSocketError.payloadTooLarge }
                    budget -= bytes.count
                }
                try consume(bytes)
            }) > 0 {}
        }
    }

    private func readHeaders() throws -> HubHTTPFraming {
        var budget = Self.metadataLimit
        let statusLine = try readHTTPLine(budget)
        budget -= statusLine.count + 2
        guard let statusText = String(data: statusLine, encoding: .utf8) else {
            throw HubSocketError.invalidHTTPResponse
        }
        let statusParts = statusText.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard statusParts.count >= 2, statusParts[0] == "HTTP/1.1" || statusParts[0] == "HTTP/1.0",
              statusParts[1].utf8.count == 3, let status = Int(statusParts[1]), (100...599).contains(status) else {
            throw HubSocketError.invalidHTTPResponse
        }
        guard status == 200 else { throw HubSocketError.badStatus(status) }

        var contentLength: Int?
        var chunked = false
        while true {
            let bytes = try readHTTPLine(budget)
            budget -= bytes.count + 2
            if bytes.isEmpty { break }
            guard let line = String(data: bytes, encoding: .utf8),
                  let colon = line.firstIndex(of: ":"), colon != line.startIndex else {
                throw HubSocketError.invalidHTTPResponse
            }
            let field = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch field {
            case "content-length":
                for entry in value.split(separator: ",", omittingEmptySubsequences: false) {
                    let digits = entry.trimmingCharacters(in: .whitespaces)
                    guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
                          let length = Int(digits), contentLength == nil || contentLength == length else {
                        throw HubSocketError.invalidHTTPResponse
                    }
                    contentLength = length
                }
                guard !value.isEmpty else { throw HubSocketError.invalidHTTPResponse }
            case "transfer-encoding":
                guard !chunked, value.lowercased() == "chunked" else { throw HubSocketError.invalidHTTPResponse }
                chunked = true
            default:
                break
            }
        }
        if chunked {
            guard contentLength == nil else { throw HubSocketError.invalidHTTPResponse }
            return .chunked
        }
        if let contentLength { return .contentLength(contentLength) }
        return .eof
    }

    private func readTrailers() throws {
        var budget = Self.metadataLimit
        while true {
            let line = try readHTTPLine(budget)
            if line.isEmpty { return }
            budget -= line.count + 2
        }
    }

    // Only CRLF terminates HTTP framing lines; their budget includes that CRLF.
    private func readHTTPLine(_ budget: Int) throws -> Data {
        guard budget >= 2 else { throw HubSocketError.invalidHTTPResponse }
        var line = Data()
        while try refill() {
            let end = buffer[cursor..<count].firstIndex(of: 10) ?? count
            let length = end - cursor
            guard length <= budget - 1 - line.count else { throw HubSocketError.invalidHTTPResponse }
            line.append(contentsOf: buffer[cursor..<end])
            cursor = end
            if end < count {
                cursor += 1
                guard line.last == 13 else { throw HubSocketError.invalidHTTPResponse }
                line.removeLast()
                return line
            }
        }
        throw HubSocketError.unexpectedEOF
    }

    private func readExactly(_ size: Int, consume: (ArraySlice<UInt8>) throws -> Void) throws {
        var remaining = size
        while remaining > 0 {
            let n = try consumeAvailable(upTo: remaining, consume)
            guard n > 0 else { throw HubSocketError.unexpectedEOF }
            remaining -= n
        }
    }

    private func consumeAvailable(upTo limit: Int, _ consume: (ArraySlice<UInt8>) throws -> Void) throws -> Int {
        guard try refill() else { return 0 }
        let end = cursor + min(limit, count - cursor)
        try consume(buffer[cursor..<end])
        let length = end - cursor
        cursor = end
        return length
    }

    private func refill() throws -> Bool {
        _ = try remainingTime()
        if cursor < count { return true }
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress, $0.count, 0) }
            if n > 0 {
                _ = try remainingTime()
                if streaming { wireDeadline = Self.now + Self.wireIdleTimeout }
                cursor = 0
                count = n
                return true
            }
            if n == 0 { return false }
            let code = errno
            if code == EINTR {
                _ = try remainingTime()
                continue
            }
            guard code == EAGAIN || code == EWOULDBLOCK else {
                throw HubSocketError.systemCall("recv", code)
            }
            try wait(for: Int16(POLLIN))
        }
    }

    private func remainingTime() throws -> TimeInterval {
        try cancellation.check()
        let remaining = wireDeadline - Self.now
        guard remaining > 0 else { throw HubSocketError.timedOut }
        return remaining
    }

    private func wait(for events: Int16) throws {
        try withUnsafeTemporaryAllocation(of: pollfd.self, capacity: 2) { descriptors in
            let endpoints = descriptors.baseAddress!
            endpoints.initialize(to: pollfd(fd: descriptor, events: events, revents: 0))
            endpoints.advanced(by: 1).initialize(to: pollfd(fd: cancellation.readEnd, events: Int16(POLLIN), revents: 0))
            while true {
                let milliseconds = Int32(min(Double(Int32.max), ceil(try remainingTime() * 1_000)))
                let ready = Darwin.poll(endpoints, 2, milliseconds)
                if ready < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    throw HubSocketError.systemCall("poll", code)
                }
                if ready == 0 { continue }
                _ = try remainingTime()
                if descriptors[0].revents & Int16(POLLNVAL) != 0 {
                    throw HubSocketError.systemCall("poll", EBADF)
                }
                if descriptors[0].revents != 0 { return }
            }
        }
    }
}

struct HubSSEDecoder {
    enum Message: Equatable {
        case snapshot(Data)
        case watch(HubWatchEvent)
        case watchCursor(HubWatchCursor)
    }

    private struct WatchEnvelope: Decodable {
        let eventID: Int?
        let epoch: String?

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: HubKey.self)
            eventID = values.integer("event_id") ?? values.integer("eventID")
            epoch = values.text("hub_epoch") ?? values.text("hubEpoch")
        }
    }

    private enum EventName { case snapshot, watch }
    private static let limit = HubSocketClient.maximumPayloadBytes
    // Permit the longest legal data line plus its field prefix and an initial BOM.
    private static let lineLimit = limit + 9
    private var line = Data()
    private var eventData = Data()
    private var hasData = false
    private var eventName: EventName?
    private var eventID: Int?
    private var firstLine = true
    private var skipLF = false

    mutating func feed(_ bytes: ArraySlice<UInt8>, emit: (Message) throws -> Void) throws {
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            if skipLF {
                skipLF = false
                if bytes[cursor] == 10 {
                    cursor += 1
                    continue
                }
            }
            let end = bytes[cursor...].firstIndex { $0 == 10 || $0 == 13 } ?? bytes.endIndex
            guard end - cursor <= Self.lineLimit - line.count else { throw HubSocketError.payloadTooLarge }
            line.append(contentsOf: bytes[cursor..<end])
            if end == bytes.endIndex { return }
            try endLine(emit: emit)
            skipLF = bytes[end] == 13
            cursor = end + 1
        }
    }

    func finish() throws {
        // An event without its blank delimiter is not dispatchable at EOF.
        guard String(data: line, encoding: .utf8) != nil else { throw HubSocketError.invalidUTF8 }
    }

    private mutating func endLine(emit: (Message) throws -> Void) throws {
        if firstLine {
            firstLine = false
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            if hasData {
                switch eventName {
                case .snapshot:
                    try emit(.snapshot(eventData))
                case .watch:
                    // Unhandled types still occupy a sequence number. Use the SSE
                    // id when available, including when the body cannot be decoded.
                    let decoder = JSONDecoder()
                    if !eventData.contains(0),
                       var watch = try? decoder.decode(HubWatchEvent.self, from: eventData) {
                        watch.eventID = eventID ?? watch.eventID
                        try emit(.watch(watch))
                    } else {
                        let envelope = try? decoder.decode(WatchEnvelope.self, from: eventData)
                        if let id = eventID ?? envelope?.eventID {
                            try emit(.watchCursor(HubWatchCursor(eventID: id, epoch: envelope?.epoch)))
                        }
                    }
                case nil:
                    break
                }
            }
            eventData.removeAll(keepingCapacity: true)
            hasData = false
            eventName = nil
            eventID = nil
            return
        }
        guard String(data: line, encoding: .utf8) != nil else { throw HubSocketError.invalidUTF8 }
        let colon = line.firstIndex(of: 58) ?? line.endIndex
        let field = line[..<colon]
        var valueStart = colon == line.endIndex ? colon : line.index(after: colon)
        if valueStart < line.endIndex && line[valueStart] == 32 { valueStart += 1 }
        let value = line[valueStart...]
        if field.elementsEqual("event".utf8) {
            if value.elementsEqual("snapshot".utf8) { eventName = .snapshot }
            else if value.elementsEqual("watch".utf8) { eventName = .watch }
            else { eventName = nil }
        } else if field.elementsEqual("id".utf8) {
            eventID = Int(String(decoding: value, as: UTF8.self)).flatMap { $0 > 0 ? $0 : nil }
        } else if field.elementsEqual("data".utf8) {
            let separator = hasData ? 1 : 0
            guard value.count <= Self.limit - eventData.count - separator else { throw HubSocketError.payloadTooLarge }
            if hasData { eventData.append(10) }
            eventData.append(value)
            hasData = true
        }
    }
}
