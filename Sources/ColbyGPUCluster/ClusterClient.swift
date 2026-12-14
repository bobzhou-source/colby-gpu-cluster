import CryptoKit
import Darwin
import Dispatch
import Foundation

enum ClusterClientError: LocalizedError, Sendable {
    case sshFailed(code: Int32, message: String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case let .sshFailed(code, message): "SSH exited with status \(code): \(message)"
        case let .invalidResponse(message): message
        }
    }
}

private func socketWorker<Value: Sendable>(
    _ operation: @escaping @Sendable (IOCancellation) throws -> Value
) async throws -> Value {
    try Task.checkCancellation()
    let cancellation = try IOCancellation()
    let result = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try cancellation.check()
                    let result = try operation(cancellation)
                    try cancellation.check()
                    return result
                })
            }
        }
    } onCancel: {
        cancellation.cancel()
    }
    try Task.checkCancellation()
    return result
}

struct SSHCommandResult: Sendable {
    let raw: String
    var stderr = ""
    let exitStatus: Int32
    let timedOut: Bool
    let truncated: Bool
    let diagnostic: String
}

private final class SSHCapturePipe {
    let reader: Int32
    let writer: Int32
    private let maxBytes: Int
    private var writerOpen = true
    private var data = Data()
    private(set) var eof = false
    private(set) var truncated = false

    init(maxBytes: Int) throws {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else { throw sshPOSIXError(errno) }
        guard fcntl(descriptors[0], F_SETFL, O_NONBLOCK) != -1,
              fcntl(descriptors[0], F_SETFD, FD_CLOEXEC) != -1,
              fcntl(descriptors[1], F_SETFD, FD_CLOEXEC) != -1 else {
            let error = sshPOSIXError(errno)
            close(descriptors[0])
            close(descriptors[1])
            throw error
        }
        self.reader = descriptors[0]
        self.writer = descriptors[1]
        self.maxBytes = max(0, maxBytes)
    }

    deinit {
        close(reader)
        closeWriter()
    }

    func closeWriter() {
        guard writerOpen else { return }
        writerOpen = false
        close(writer)
    }

    /// Never wait for EOF: an ssh master or ProxyCommand can inherit a writer.
    /// Limit work per pass so a continuously noisy writer can't delay a deadline.
    func drain() {
        guard !eof else { return }
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16_384) { buffer in
            for _ in 0..<16 {
                let count = Darwin.read(reader, buffer.baseAddress!, buffer.count)
                if count < 0, errno == EINTR { continue }
                if count <= 0 {
                    eof = count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK)
                    break
                }
                let retained = min(count, maxBytes - data.count)
                if retained > 0 { data.append(buffer.baseAddress!, count: retained) }
                if retained < count { truncated = true }
            }
        }
    }

    var text: String { String(decoding: data, as: UTF8.self) }
}

private func sshPOSIXError(_ code: Int32) -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
}

private struct SSHSubprocess: Sendable {
    let executableURL: URL
    let terminationGrace: TimeInterval

    func run(
        _ arguments: [String],
        timeout: TimeInterval,
        maxBytes: Int,
        cancellation: IOCancellation? = nil
    ) throws -> SSHCommandResult {
        guard cancellation?.isCancelled != true else { throw CancellationError() }
        let stdout = try SSHCapturePipe(maxBytes: maxBytes)
        let stderr = try SSHCapturePipe(maxBytes: 16_384)
        let clock = ContinuousClock()
        let timeoutAt = clock.now + .seconds(max(0, timeout))
        let pid = try spawn(arguments, stdout: stdout.writer, stderr: stderr.writer)
        stdout.closeWriter()
        stderr.closeWriter()

        var status: Int32 = 0
        var timedOut = false
        var killAt: ContinuousClock.Instant?
        var stopAt: ContinuousClock.Instant?
        var descriptors = [pollfd(fd: stdout.reader, events: Int16(POLLIN), revents: 0),
                           pollfd(fd: stderr.reader, events: Int16(POLLIN), revents: 0),
                           pollfd(fd: cancellation?.readEnd ?? -1, events: Int16(POLLIN), revents: 0)]

        while true {
            stdout.drain()
            stderr.drain()
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid { break }
            if waited == -1, errno != EINTR { throw sshPOSIXError(errno) }

            let now = clock.now
            if let stopAt {
                if now >= stopAt {
                    // Do not hold the caller indefinitely if the kernel hasn't
                    // reaped the killed process yet. Still arrange to reap it.
                    DispatchQueue.global(qos: .utility).async {
                        var unused: Int32 = 0
                        while waitpid(pid, &unused, 0) == -1, errno == EINTR {}
                    }
                    status = SIGKILL
                    break
                }
            } else if let killAt {
                if now >= killAt {
                    kill(-pid, SIGKILL)
                    stopAt = now + .milliseconds(250)
                }
            } else if now >= timeoutAt || cancellation?.isCancelled == true || stdout.truncated {
                timedOut = now >= timeoutAt
                kill(-pid, SIGTERM)
                killAt = now + .seconds(max(0, terminationGrace))
            }

            // After truncation, keep draining nonblocking so a TERM handler can
            // still write, but don't let discarded stdout wake poll early.
            if stdout.eof || stdout.truncated { descriptors[0].fd = -1 }
            if stderr.eof { descriptors[1].fd = -1 }
            if killAt != nil { descriptors[2].fd = -1 }
            _ = poll(&descriptors, 3, 10)
        }

        // Drain bytes already in the pipes, without waiting for inherited writers.
        stdout.drain()
        stderr.drain()
        let raw = stdout.text
        let errorText = stderr.text
        let signal = status & 0x7f
        return SSHCommandResult(
            raw: raw,
            stderr: errorText,
            exitStatus: signal == 0 ? (status >> 8) & 0xff : 128 + signal,
            timedOut: timedOut,
            truncated: stdout.truncated,
            diagnostic: String((errorText.isEmpty ? raw : errorText)
                .drop(while: \.isWhitespace).prefix(400)).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func spawn(_ arguments: [String], stdout: Int32, stderr: Int32) throws -> pid_t {
        let executable = executableURL.path
        guard !executable.utf8.contains(0), !arguments.contains(where: { $0.utf8.contains(0) }) else {
            throw sshPOSIXError(EINVAL)
        }
        var argv = ([executable] + arguments).map { strdup($0) }
        defer { for argument in argv { free(argument) } }
        guard argv.allSatisfy({ $0 != nil }) else { throw sshPOSIXError(ENOMEM) }
        argv.append(nil)

        func check(_ code: Int32) throws {
            if code != 0 { throw sshPOSIXError(code) }
        }
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, stderr, STDERR_FILENO))

        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        var signals = sigset_t()
        sigemptyset(&signals)
        try check(posix_spawnattr_setsigmask(&attributes, &signals))
        sigaddset(&signals, SIGTERM)
        sigaddset(&signals, SIGPIPE)
        try check(posix_spawnattr_setsigdefault(&attributes, &signals))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        try check(posix_spawnattr_setflags(&attributes, Int16(truncatingIfNeeded:
            POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP |
            POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)))
        var pid: pid_t = 0
        try check(posix_spawn(&pid, executable, &actions, &attributes, &argv, environ))
        return pid
    }
}

enum SSHMuxMode: Sendable {
    case shared
    case `private`
}

private struct SSHSocketIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
    let created: time_t
    let createdNanoseconds: Int

    init?(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK),
              info.st_uid == geteuid() else { return nil }
        device = info.st_dev
        inode = info.st_ino
        created = info.st_birthtimespec.tv_sec
        createdNanoseconds = info.st_birthtimespec.tv_nsec
    }
}

private struct SSHMuxPolicy: Sendable {
    static let noMuxOptions = ["-o", "ControlMaster=no", "-S", "none", "-o", "ControlPersist=no"]
    let mode: SSHMuxMode
    let home: URL
    private let privatePrefix: String

    init(mode: SSHMuxMode, home: URL) {
        self.mode = mode
        self.home = home
        privatePrefix = mode == .private ? String(UUID().uuidString.prefix(8)) : ""
    }

    var directory: URL {
        switch mode {
        case .shared: home.appendingPathComponent(".ssh", isDirectory: true)
        case .private: home.appendingPathComponent("Library/Caches/colby-gpu", isDirectory: true)
        }
    }

    func options(host: String) -> [String] {
        let template: String
        switch mode {
        case .shared:
            template = Self.literalPath(directory.path) + "/cm-%r@%h:%p"
        case .private:
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let path = privatePath(host: host)
            // OpenSSH appends a dot and 16 random characters before linking the socket.
            let capacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
            guard hasSecureDirectory, path.utf8.count + 17 < capacity else { return Self.noMuxOptions }
            template = Self.literalPath(path)
        }
        return ["-o", "ControlMaster=auto", "-S", template, "-o", "ControlPersist=8h"]
    }

    var hasSecureDirectory: Bool {
        var info = stat()
        return lstat(directory.path, &info) == 0 && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            && info.st_uid == geteuid() && info.st_mode & 0o022 == 0
    }

    func privatePath(host: String) -> String {
        let hash = SHA256.hash(data: Data(host.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("p-\(privatePrefix)-\(hash)").path
    }

    func sharedPath(resolvedConfig: String) -> String? {
        var user: Substring?
        var host: Substring?
        var port: UInt16?
        for line in resolvedConfig.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 1)
            guard fields.count == 2 else { continue }
            switch fields[0] {
            case "user": user = fields[1]
            case "hostname": host = fields[1]
            case "port": port = UInt16(fields[1])
            default: break
            }
        }
        guard let user, let host, let port, port > 0, !user.contains("/"), !host.contains("/")
        else { return nil }
        return directory.appendingPathComponent("cm-\(user)@\(host):\(port)").path
    }

    static func literalPath(_ path: String) -> String {
        path.replacingOccurrences(of: "%", with: "%%")
    }
}

struct SSHCommandRunner: Sendable {
    typealias ArgumentBuilder = @Sendable (_ host: String, _ script: String) -> [String]

    static let defaultTimeout: TimeInterval = 25
    static let defaultMaxBytes = 2 * 1_024 * 1_024
    private static let baseOptions = [
        "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
        "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
    ]

    static func defaultArguments(host: String, script: String) -> [String] {
        Self.commandArguments(host: host, script: script,
                              options: SSHMuxPolicy(mode: .shared, home: defaultHome).options(host: host))
    }

    private static var defaultHome: URL { FileManager.default.homeDirectoryForCurrentUser }
    private let process: SSHSubprocess
    private let mux: SSHMuxPolicy?
    private let controlTimeout: TimeInterval
    private let customArguments: ArgumentBuilder?

    init(
        muxMode: SSHMuxMode = .shared,
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/ssh"),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        controlTimeout: TimeInterval = 1,
        terminationGrace: TimeInterval = 0.25
    ) {
        process = SSHSubprocess(executableURL: executableURL, terminationGrace: terminationGrace)
        mux = SSHMuxPolicy(mode: muxMode, home: homeDirectory)
        self.controlTimeout = controlTimeout
        customArguments = nil
    }

    init(executableURL: URL, arguments: @escaping ArgumentBuilder) {
        process = SSHSubprocess(executableURL: executableURL, terminationGrace: 0.25)
        mux = nil
        controlTimeout = 1
        customArguments = arguments
    }

    /// Only callers whose command is safe to repeat may opt into recovery.
    func run(
        host: String,
        script: String,
        timeout: TimeInterval = Self.defaultTimeout,
        maxBytes: Int = Self.defaultMaxBytes,
        retryOnTransportFailure: Bool = false
    ) async throws -> SSHCommandResult {
        try await socketWorker { cancellation in
            let options = mux?.options(host: host) ?? []
            func run(_ options: [String]) throws -> SSHCommandResult {
                let argv = customArguments?(host, script)
                    ?? Self.commandArguments(host: host, script: script, options: options)
                return try process.run(argv, timeout: timeout, maxBytes: maxBytes, cancellation: cancellation)
            }
            let first = try run(options)
            guard retryOnTransportFailure, !first.truncated, first.timedOut || first.exitStatus == 255,
                  let mux, options != SSHMuxPolicy.noMuxOptions, !cancellation.isCancelled else { return first }
            return try run(recover(host: host, mux: mux, options: options, cancellation: cancellation)
                           ? options : SSHMuxPolicy.noMuxOptions)
        }
    }

    @discardableResult
    func shutdown(host: String) -> Bool {
        guard let mux, mux.mode == .private, mux.hasSecureDirectory else { return false }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let path = mux.privatePath(host: trimmed)
        guard let socket = SSHSocketIdentity(path),
              let check = control("check", path: path), !check.timedOut,
              SSHSocketIdentity(path) == socket else { return false }
        if check.exitStatus == 0 {
            guard let exit = control("exit", path: path) else { return false }
            return !exit.timedOut && exit.exitStatus == 0
        }
        return Self.removeStaleSocket(path, socket: socket, check: check, mux: mux)
    }

    private func recover(host: String, mux: SSHMuxPolicy, options: [String],
                         cancellation: IOCancellation) -> Bool {
        guard mux.hasSecureDirectory else { return false }
        let path: String
        switch mux.mode {
        case .private:
            path = mux.privatePath(host: host)
        case .shared:
            // Resolve aliases, user and port with normal config. All actual mux
            // operations below use only an exact local path, never that config.
            // Match exec runs during -G; give config evaluation its own budget.
            guard let config = try? process.run(["-G"] + options + ["--", host],
                                                timeout: 3, maxBytes: 65_536,
                                                cancellation: cancellation),
                  !config.timedOut, config.exitStatus == 0, !config.truncated,
                  let resolved = mux.sharedPath(resolvedConfig: config.raw) else { return false }
            path = resolved
        }
        guard let socket = SSHSocketIdentity(path) else {
            var info = stat()
            return lstat(path, &info) == -1 && errno == ENOENT
        }
        guard !cancellation.isCancelled,
              let check = control("check", path: path, cancellation: cancellation),
              !cancellation.isCancelled else { return false }
        // A successful or inconclusive check must not end somebody else's
        // connection. In those cases bypass multiplexing for the one retry.
        return Self.removeStaleSocket(path, socket: socket, check: check, mux: mux)
    }

    private static func removeStaleSocket(_ path: String, socket: SSHSocketIdentity,
                                          check: SSHCommandResult, mux: SSHMuxPolicy) -> Bool {
        // ECONNREFUSED is the only proof of a dead listener. An SSH mux
        // handshake failure/timeout is not proof, and a changed inode belongs
        // to a different master. No `-O exit` is sent to a shared path.
        // OpenSSH prints the path with %.100s, a byte limit rather than a
        // character limit. Decode the prefix the same way as captured stderr.
        let reportedPath = String(decoding: path.utf8.prefix(100), as: UTF8.self)
        guard !check.timedOut, check.exitStatus == 255,
              check.stderr.contains("Control socket connect(\(reportedPath)): Connection refused"),
              mux.hasSecureDirectory, SSHSocketIdentity(path) == socket else { return false }
        return unlink(path) == 0
    }

    private func control(_ operation: String, path: String,
                         cancellation: IOCancellation? = nil) -> SSHCommandResult? {
        try? process.run(["-F", "/dev/null", "-S", SSHMuxPolicy.literalPath(path),
                          "-O", operation, "--", "localhost"],
                         timeout: controlTimeout, maxBytes: 4096, cancellation: cancellation)
    }

    private static func commandArguments(host: String, script: String, options: [String]) -> [String] {
        baseOptions + options + ["--", host, script]
    }
}

struct ClusterClient: Sendable {
    static let remoteScript = """
    set -u
    echo '\(SlurmParser.allNodesMarker)'
    sinfo -N -h --Format='NodeHost:|,StateCompact:|,Gres:|,GresUsed:|,CPUsState:|,Memory:|,AllocMem:|,Partition:|,Reason:' 2>&1
    sinfo_rc=$?
    echo '\(SlurmParser.allJobsMarker)'
    squeue_data=$(squeue -h -o '%i|%u|%j|%T|%M|%l|%b|%N|%R|%P|%C|%m|%E|%v' 2>&1)
    squeue_rc=$?
    printf '%s\\n' "$squeue_data"
    echo "\(SlurmParser.rcMarker) ${sinfo_rc} ${squeue_rc}"

    if [ "$sinfo_rc" -eq 0 ] && [ "$squeue_rc" -eq 0 ] && uid=$(id -u 2>/dev/null); then
        cache_dir="/tmp/mleh-cache-${uid}"
        if [ ! -L "$cache_dir" ] && [ -d "$cache_dir" ] && [ -f "$cache_dir/telemetry-latest.json" ]; then
            python3 -I -S - "$cache_dir" 2>/dev/null <<'PY' || :
    import base64
    import os
    import stat
    import sys

    uid = os.geteuid()
    limit = \(SlurmParser.maximumTelemetryBytes)
    # Pin both opens to descriptors and check the inode actually read. Nonblocking
    # open keeps an unexpected FIFO from delaying the scheduler response.
    directory = os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        if os.fstat(directory).st_uid != uid:
            sys.exit(0)
        fd = os.open("telemetry-latest.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, "rb", buffering=0) as handle:
            info = os.fstat(handle.fileno())
            if info.st_uid != uid or not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= limit:
                sys.exit(0)
            payload = handle.read(info.st_size)
            if len(payload) != info.st_size or os.fstat(handle.fileno()).st_size != info.st_size:
                sys.exit(0)
    finally:
        os.close(directory)

    sys.stdout.buffer.write(b'\(SlurmParser.telemetryMarker)\\n' + base64.b64encode(payload)
                            + b'\\n\(SlurmParser.telemetryEndMarker)\\n')
    PY
        fi
    fi
    if [ "$sinfo_rc" -eq 0 ] && [ "$squeue_rc" -eq 0 ]; then
        case "$squeue_data" in
            *'|Reservation|'*|*'|(Reservation)|'*)
                echo '\(SlurmParser.reservationsMarker)'
                scontrol -o show reservation 2>/dev/null || :
                ;;
        esac
    fi
    """

    private let runner: SSHCommandRunner

    init(muxMode: SSHMuxMode = .shared) {
        runner = SSHCommandRunner(muxMode: muxMode)
    }

    init(runner: SSHCommandRunner) {
        self.runner = runner
    }

    @discardableResult
    func shutdown(host: String) -> Bool {
        runner.shutdown(host: host)
    }

    func fetch(host: String) async throws -> ClusterSnapshot {
        let result = try await runner.run(host: host, script: Self.remoteScript, retryOnTransportFailure: true)
        if result.timedOut {
            throw ClusterClientError.sshFailed(code: -1, message: "Timed out talking to \(host)")
        }
        if result.exitStatus != 0 && !result.raw.contains(SlurmParser.rcMarker) {
            throw ClusterClientError.sshFailed(code: result.exitStatus, message: result.diagnostic)
        }
        return try SlurmParser.parseSnapshot(result.raw, readTelemetry: !result.truncated)
    }
}


struct ClusterIdentity: Equatable, Sendable {
    static let preferenceKey = "clusterUsername"

    private let usernames: Set<String>

    init(
        clusterUsername: String = "",
        sshHost: String = "",
        resolvedSSHUser: String? = nil,
        localUsername: String = NSUserName()
    ) {
        let preference = Self.trimmed(clusterUsername)
        let host = Self.trimmed(sshHost)
        let explicitSSHUser = host.lastIndex(of: "@").flatMap { separator -> String? in
            guard host.index(after: separator) != host.endIndex else { return nil }
            let user = String(host[..<separator])
            return user.hasPrefix("ssh://") ? URLComponents(string: host)?.user : user
        }
        usernames = Set([preference, explicitSSHUser, preference.isEmpty ? resolvedSSHUser : nil, localUsername]
            .compactMap { $0.map(Self.trimmed) }
            .filter { !$0.isEmpty })
    }

    func isOwn(_ user: String) -> Bool { usernames.contains(user) }

    static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// SSH config evaluation can execute local Match rules. Bound it, keep it off
/// the UI thread, and share each lookup (including failures) across panel opens.
actor ClusterSSHUserCache {
    static let shared = ClusterSSHUserCache()

    private var lookups: [String: Task<String?, Never>] = [:]

    func username(for host: String) async -> String? {
        if let lookup = lookups[host] { return await lookup.value }
        let lookup = Task { await Self.readSSHUser(host: host) }
        lookups[host] = lookup
        return await lookup.value
    }

    private static func readSSHUser(host: String) async -> String? {
        let runner = SSHCommandRunner(executableURL: URL(fileURLWithPath: "/usr/bin/ssh")) { host, _ in
            ["-G", "--", host]
        }
        guard let result = try? await runner.run(host: host, script: "", timeout: 3, maxBytes: 65_536),
              !result.timedOut, !result.truncated, result.exitStatus == 0 else { return nil }
        return result.raw.split(whereSeparator: \.isNewline).lazy.compactMap { line -> String? in
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2, fields[0] == "user" else { return nil }
            return String(fields[1])
        }.first
    }
}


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
    private let lock = NSLock()
    private var lifecycle: [HubStreamEvent] = []
    private var head = 0
    private var latest: ClusterSnapshot?
    private var snapshotAfter = 0

    func append(_ event: HubStreamEvent, signal: AsyncThrowingStream<Void, Error>.Continuation) throws {
        try lock.withLock {
            switch event {
            case let .snapshot(snapshot):
                latest = snapshot
                snapshotAfter = lifecycle.count
            case .watch, .watchCursor:
                guard lifecycle.count - head < Self.watchLimit else { throw HubSocketError.watchBacklog }
                lifecycle.append(event)
            }
        }
        if case .terminated = signal.yield(()) { throw CancellationError() }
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
            return frame
        }
    }
}

struct HubSocketClient: Sendable {
    fileprivate static let maximumPayloadBytes = 2 * 1_024 * 1_024
    private static let streamConnectTimeout: TimeInterval = 2

    static func resolvedPath(_ path: String) -> String {
        (ClusterIdentity.trimmed(path) as NSString).expandingTildeInPath
    }

    func fetch(socketPath: String, fresh: Bool = false, timeout: TimeInterval = 2) async throws -> ClusterSnapshot {
        let path = Self.resolvedPath(socketPath)
        return try await socketWorker { cancellation in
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
        try await socketWorker { cancellation in
            try JSONDecoder().decode(Value.self, from: Self.body(
                path: Self.resolvedPath(socketPath), endpoint: endpoint, timeout: timeout, cancellation: cancellation
            ))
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
        let cancellation: IOCancellation
        do {
            cancellation = try IOCancellation()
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

    private static func body(
        path: String, endpoint: String, timeout: TimeInterval, cancellation: IOCancellation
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
private final class IOCancellation: @unchecked Sendable {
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

    var isCancelled: Bool { lock.withLock { cancelled } }

    func check() throws {
        if isCancelled { throw CancellationError() }
    }
}

private func requireSocketCall(_ result: Int32, _ operation: String) throws {
    guard result != -1 else { throw HubSocketError.systemCall(operation, errno) }
}

private func closeOnExec(_ descriptor: Int32) throws {
    try requireSocketCall(Darwin.fcntl(descriptor, F_SETFD, FD_CLOEXEC), "fcntl")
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
    private let cancellation: IOCancellation
    private var wireDeadline: TimeInterval
    private var streaming = false
    private var buffer = [UInt8](repeating: 0, count: 16 * 1_024)
    private var cursor = 0
    private var count = 0

    private init(descriptor: Int32, deadline: TimeInterval, cancellation: IOCancellation) {
        self.descriptor = descriptor
        self.wireDeadline = deadline
        self.cancellation = cancellation
    }

    deinit { Darwin.close(descriptor) }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func open(path: String, timeout: TimeInterval, cancellation: IOCancellation) throws -> HubHTTPConnection {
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
        try requireSocketCall(Darwin.fcntl(descriptor, F_SETFL, O_NONBLOCK), "fcntl")
        var noSigPipe: Int32 = 1
        let optionSize = socklen_t(MemoryLayout<Int32>.size)
        try requireSocketCall(Darwin.setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, optionSize), "setsockopt")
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
            var statusSize = optionSize
            try requireSocketCall(Darwin.getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &status, &statusSize), "getsockopt")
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
                let n = try transfer("send", waitingFor: POLLOUT) {
                    Darwin.send(descriptor, bytes.baseAddress!.advanced(by: written), bytes.count - written, 0)
                }
                guard n > 0 else { throw HubSocketError.unexpectedEOF }
                written += n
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
        let fd = descriptor
        let n = try buffer.withUnsafeMutableBytes { bytes in
            try transfer("recv", waitingFor: POLLIN) { Darwin.recv(fd, bytes.baseAddress, bytes.count, 0) }
        }
        guard n > 0 else { return false }
        _ = try remainingTime()
        if streaming { wireDeadline = Self.now + Self.wireIdleTimeout }
        (cursor, count) = (0, n)
        return true
    }

    private func transfer(_ operation: String, waitingFor events: Int32, _ call: () -> Int) throws -> Int {
        while true {
            _ = try remainingTime()
            let count = call()
            if count >= 0 { return count }
            let code = errno
            if code == EINTR { continue }
            guard code == EAGAIN || code == EWOULDBLOCK else { throw HubSocketError.systemCall(operation, code) }
            try wait(for: Int16(events))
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
