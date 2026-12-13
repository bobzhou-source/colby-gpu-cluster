import CryptoKit
import Darwin
import Foundation

enum ClusterClientError: LocalizedError, Sendable {
    case sshFailed(code: Int32, message: String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case let .sshFailed(code, message):
            return "SSH exited with status \(code): \(message)"
        case let .invalidResponse(message):
            return message
        }
    }
}

private final class SSHCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

struct SSHCommandResult: Sendable {
    let raw: String
    let stderr: String
    let exitStatus: Int32
    let timedOut: Bool
    let truncated: Bool
    let diagnostic: String

    init(raw: String, stderr: String = "", exitStatus: Int32, timedOut: Bool,
         truncated: Bool, diagnostic: String) {
        self.raw = raw
        self.stderr = stderr
        self.exitStatus = exitStatus
        self.timedOut = timedOut
        self.truncated = truncated
        self.diagnostic = diagnostic
    }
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
        cancellation: SSHCancellation? = nil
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
                           pollfd(fd: stderr.reader, events: Int16(POLLIN), revents: 0)]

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
            _ = poll(&descriptors, 2, 10)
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
        let cancellation = SSHCancellation()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        let options = mux?.options(host: host) ?? []
                        let argv = customArguments?(host, script)
                            ?? Self.commandArguments(host: host, script: script, options: options)
                        let first = try process.run(argv, timeout: timeout, maxBytes: maxBytes,
                                                    cancellation: cancellation)
                        guard retryOnTransportFailure, !first.truncated,
                              first.timedOut || first.exitStatus == 255, let mux,
                              options != SSHMuxPolicy.noMuxOptions, !cancellation.isCancelled
                        else { return first }
                        let canUseMux = recover(host: host, mux: mux, options: options,
                                                cancellation: cancellation)
                        return try process.run(
                            Self.commandArguments(host: host, script: script,
                                                  options: canUseMux ? options : SSHMuxPolicy.noMuxOptions),
                            timeout: timeout, maxBytes: maxBytes, cancellation: cancellation)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
        try Task.checkCancellation()
        return result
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
                         cancellation: SSHCancellation) -> Bool {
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
                         cancellation: SSHCancellation? = nil) -> SSHCommandResult? {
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
        let result = try await runner.run(
            host: host,
            script: Self.remoteScript,
            retryOnTransportFailure: true
        )

        if result.timedOut {
            throw ClusterClientError.sshFailed(
                code: -1,
                message: "Timed out talking to \(host)"
            )
        }
        if result.exitStatus != 0 && !result.raw.contains(SlurmParser.rcMarker) {
            throw ClusterClientError.sshFailed(
                code: result.exitStatus,
                message: result.diagnostic
            )
        }
        return try SlurmParser.parseSnapshot(result.raw, readTelemetry: !result.truncated)
    }
}
