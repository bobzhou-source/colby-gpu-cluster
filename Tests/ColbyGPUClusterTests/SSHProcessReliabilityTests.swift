import Darwin
import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class SSHProcessReliabilityTests: XCTestCase {
    func testSeparateStreamsDrainBeyondPipeCapacity() async throws {
        let fake = try FakeSSH(remote: #"""
        printf 'warning: an ssh diagnostic\n' >&2
        /usr/bin/head -c 262144 /dev/zero >&2
        /usr/bin/head -c 262144 /dev/zero | /usr/bin/tr '\000' x
        """#)
        defer { fake.remove() }

        let result = try await fake.run(timeout: 2)
        XCTAssertEqual(result.exitStatus, 0)
        XCTAssertFalse(result.timedOut)
        XCTAssertFalse(result.truncated)
        XCTAssertEqual(result.raw.utf8.count, 262144)
        XCTAssertTrue(result.raw.utf8.allSatisfy { $0 == 120 })
        XCTAssertTrue(result.stderr.hasPrefix("warning: an ssh diagnostic\n"))
        XCTAssertTrue(result.diagnostic.hasPrefix("warning: an ssh diagnostic"))
        XCTAssertLessThan(result.stderr.utf8.count, 262144)
    }

    func testExitedChildDoesNotWaitForInheritedPipes() async throws {
        let fake = try FakeSSH(remote: #"""
        /bin/sleep 3 &
        printf 'normal output\n'
        printf 'normal diagnostic\n' >&2
        """#)
        defer { fake.remove() }

        let start = ContinuousClock.now
        let result = try await fake.run(timeout: 1)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        XCTAssertEqual(result.exitStatus, 0)
        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.raw, "normal output\n")
        XCTAssertEqual(result.stderr, "normal diagnostic\n")
    }

    func testTimeoutEscalatesToKillWhenTermIsIgnored() async throws {
        let fake = try FakeSSH(remote: #"""
        trap '' TERM
        printf 'before timeout\n'
        printf 'diagnostic before timeout\n' >&2
        /bin/sleep 5
        """#)
        defer { fake.remove() }

        let start = ContinuousClock.now
        let result = try await fake.run(timeout: 0.25)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1.5))
        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(result.exitStatus, 128 + SIGKILL)
        XCTAssertEqual(result.raw, "before timeout\n")
        XCTAssertEqual(result.diagnostic, "diagnostic before timeout")
    }

    func testCancellationStopsTermIgnoringProcessWithoutRetry() async throws {
        let fake = try FakeSSH(remote: #"""
        trap '' TERM
        printf 'ready' > "$LOG.ready"
        /bin/sleep 5
        """#)
        defer { fake.remove() }
        let task = Task { try await fake.run(timeout: 4, retry: true) }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(1)
        while !fake.ready, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(fake.ready)

        let start = ContinuousClock.now
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled SSH returned output")
        } catch is CancellationError {
            XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        }
        XCTAssertEqual(try fake.events().count, 1)
    }

    func testOutputLimitDoesNotRetryAPartialResponse() async throws {
        let fake = try FakeSSH(remote: "/usr/bin/head -c 262144 /dev/zero")
        defer { fake.remove() }
        let result = try await fake.run(maxBytes: 100, retry: true)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.raw.utf8.count, 100)
        XCTAssertEqual(try fake.events().count, 1)
    }

    func testOutputLimitStillLetsTermHandlerWriteBothStreams() async throws {
        let fake = try FakeSSH(terminationGrace: 0.5, remote: #"""
        trap '
            /usr/bin/head -c 131072 /dev/zero || exit 38
            printf "handled TERM\n" >&2
            exit 37
        ' TERM
        printf '0123456789'
        # Stay in the shell so a signal racing startup cannot delay the trap
        # behind an external command.
        while :; do :; done
        """#)
        defer { fake.remove() }

        let result = try await fake.run(maxBytes: 8, retry: true)
        XCTAssertTrue(result.truncated)
        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.raw, "01234567")
        XCTAssertEqual(result.exitStatus, 37)
        XCTAssertTrue(result.stderr.hasSuffix("handled TERM\n"))
        XCTAssertEqual(try fake.events(), [fake.normal])
    }

    func testResponsiveSharedMasterIsNeverExitedAndRetryBypassesIt() async throws {
        let fake = try FakeSSH(remote: FakeSSH.failMuxed, check: "exit 0")
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)

        let result = try await fake.run(retry: true)
        XCTAssertEqual(result.raw, "clean retry\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", fake.checkEvent, "remote|none"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fake.sharedSocket))
        XCTAssertFalse(ClusterClient(runner: fake.runner).shutdown(host: FakeSSH.host))
        XCTAssertEqual(try fake.events().count, 4)
    }

    func testRefusedSharedSocketIsUnlinkedAndRetriesWithCleanMux() async throws {
        let fake = try FakeSSH(remote: FakeSSH.requireCleanMux, check: FakeSSH.refused)
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)

        let result = try await fake.run(retry: true)
        XCTAssertEqual(result.raw, "clean mux\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", fake.checkEvent, fake.normal])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.sharedSocket))
    }

    func testConfigLookupCanOutlastTheMuxControlTimeout() async throws {
        let fake = try FakeSSH(remote: FakeSSH.requireCleanMux, check: FakeSSH.refused,
                               configDelay: 1.1)
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)

        let result = try await fake.run(retry: true)
        XCTAssertEqual(result.raw, "clean mux\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", fake.checkEvent, fake.normal])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.sharedSocket))
    }

    func testRefusedSharedSocketIsUnlinkedWhenOpenSSHTruncatesItsPath() async throws {
        let fake = try FakeSSH(homeSuffix: FakeSSH.longHomeSuffix,
                               remote: FakeSSH.requireCleanMux, check: FakeSSH.refused)
        defer { fake.remove() }
        XCTAssertGreaterThan(fake.sharedSocket.utf8.count, 100)
        try fake.bindSocket(at: fake.sharedSocket)

        let result = try await fake.run(retry: true)
        XCTAssertEqual(result.raw, "clean mux\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", fake.checkEvent, fake.normal])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.sharedSocket))
    }

    func testOtherTruncatedControlSocketErrorsDoNotUnlinkSocket() async throws {
        let fake = try FakeSSH(homeSuffix: FakeSSH.longHomeSuffix, remote: FakeSSH.failMuxed, check: #"""
        LC_ALL=C printf 'Control socket connect(%.100s): Permission denied\n' "$4" >&2
        exit 255
        """#)
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)

        let result = try await fake.run(retry: true)
        XCTAssertEqual(result.raw, "clean retry\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", fake.checkEvent, "remote|none"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fake.sharedSocket))
    }

    func testAmbiguousCheckTimeoutNeverRemovesSharedSocket() async throws {
        let fake = try FakeSSH(remote: #"""
        if [ "$path" = none ]; then printf 'clean retry\n'; exit 0; fi
        trap '' TERM
        /bin/sleep 5
        """#, check: "trap '' TERM; /bin/sleep 5")
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)

        let start = ContinuousClock.now
        let result = try await fake.run(timeout: 0.25, retry: true)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1.5))
        XCTAssertEqual(result.raw, "clean retry\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", fake.checkEvent, "remote|none"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fake.sharedSocket))
    }

    func testSocketReplacedDuringCheckIsNotRemoved() async throws {
        let fake = try FakeSSH(remote: FakeSSH.failMuxed, check: #"""
        /bin/mv -f "$SHARED.new" "$SHARED"
        """# + "\n" + FakeSSH.refused)
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)
        let replacement = try fake.bindSocket(at: fake.sharedSocket + ".new")

        let result = try await fake.run(retry: true)
        XCTAssertEqual(result.raw, "clean retry\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", fake.checkEvent, "remote|none"])
        XCTAssertEqual(try fake.inode(at: fake.sharedSocket), replacement)
    }

    func testUnexpectedControlPathSymlinkIsNeverFollowedOrRemoved() async throws {
        let fake = try FakeSSH(remote: FakeSSH.failMuxed, check: FakeSSH.refused)
        defer { fake.remove() }
        let target = fake.sharedSocket + ".target"
        let original = try fake.bindSocket(at: target)
        try FileManager.default.createSymbolicLink(atPath: fake.sharedSocket, withDestinationPath: target)

        let result = try await fake.run(retry: true)
        XCTAssertEqual(result.raw, "clean retry\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", "remote|none"])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: fake.sharedSocket), target)
        XCTAssertEqual(try fake.inode(at: target), original)
    }

    func testRetryIsOptInAndNeverRunsMoreThanOnce() async throws {
        let fake = try FakeSSH(remote: "exit 255", check: "exit 0")
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)

        let unsafe = try await fake.run()
        XCTAssertEqual(unsafe.exitStatus, 255)
        XCTAssertEqual(try fake.events(), [fake.normal])

        let retry = try await fake.run(retry: true)
        XCTAssertEqual(retry.exitStatus, 255)
        XCTAssertEqual(try fake.events(), [fake.normal, fake.normal, "resolve", fake.checkEvent, "remote|none"])
    }

    func testPrivateMasterIsSeparateAndOnlyItsOwnerShutsItDown() async throws {
        let fake = try FakeSSH(mode: .private, remote: "exit 0", check: "exit 0")
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)
        _ = try await fake.run()
        let first = try XCTUnwrap(fake.events().first)
        let path = String(first.dropFirst("remote|".count))
        XCTAssertTrue(path.hasPrefix(fake.home.appendingPathComponent("Library/Caches/colby-gpu").path + "/"))
        try fake.bindSocket(at: path)
        let another = ClusterClient(runner: fake.makeRunner(.private))
        XCTAssertFalse(another.shutdown(host: FakeSSH.host))
        XCTAssertTrue(ClusterClient(runner: fake.runner).shutdown(host: FakeSSH.host))
        XCTAssertEqual(try fake.events(), [first, "check|/dev/null|\(path)|--|localhost", "exit|/dev/null|\(path)|--|localhost"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fake.sharedSocket))
    }
}

private struct FakeSSH: Sendable {
    static let host = "configured-alias"
    static let longHomeSuffix = String(repeating: "x", count: 50)
    static let failMuxed = #"""
    if [ "$path" != none ]; then printf 'ssh: mux failed\n' >&2; exit 255; fi
    printf 'clean retry\n'
    """#
    static let requireCleanMux = #"""
    if [ "$path" = none ] || [ -S "$SHARED" ]; then exit 255; fi
    printf 'clean mux\n'
    """#
    static let refused = #"""
    LC_ALL=C printf 'Control socket connect(%.100s): Connection refused\n' "$4" >&2
    exit 255
    """#

    let home: URL
    let runner: SSHCommandRunner
    private var executable: URL { home.appendingPathComponent("ssh-fixture") }
    private var logFile: URL { home.appendingPathComponent("events") }
    var ready: Bool { FileManager.default.fileExists(atPath: logFile.path + ".ready") }
    var sharedSocket: String { home.appendingPathComponent(".ssh/cm-test@login.example.edu:2222").path }
    var normal: String { "remote|\(home.path)/.ssh/cm-%r@%h:%p" }
    var checkEvent: String { "check|/dev/null|\(sharedSocket)|--|localhost" }

    init(mode: SSHMuxMode = .shared, homeSuffix: String = "", terminationGrace: TimeInterval = 0.05,
         remote: String, check: String = "exit 255", configDelay: TimeInterval = 0) throws {
        let home = URL(fileURLWithPath: "/tmp/cg-\(UUID().uuidString.prefix(8))\(homeSuffix)", isDirectory: true)
        self.home = home
        let executable = home.appendingPathComponent("ssh-fixture")
        runner = Self.makeRunner(mode, home: home, executable: executable, terminationGrace: terminationGrace)
        let log = home.appendingPathComponent("events").path
        let shared = home.appendingPathComponent(".ssh/cm-test@login.example.edu:2222").path
        do {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh", isDirectory: true),
                                                     withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let script = #"""
            #!/bin/sh
            LOG='\#(log)'
            SHARED='\#(shared)'
            if [ "$1" = -G ]; then
                echo resolve >> "$LOG"
                \#(configDelay > 0 ? "/bin/sleep \(configDelay)" : ":")
                printf 'host configured-alias\nhostname login.example.edu\nuser test\nport 2222\n'
                exit 0
            fi
            if [ "$1" = -F ]; then
                printf '%s|%s|%s|%s|%s\n' "$6" "$2" "$4" "$7" "$8" >> "$LOG"
                if [ "$6" = exit ]; then exit 0; fi
                \#(check)
            fi
            path=''
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    -S) path="$2"; shift 2 ;;
                    --) break ;;
                    *) shift ;;
                esac
            done
            printf 'remote|%s\n' "$path" >> "$LOG"
            \#(remote)
            """#
            try script.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
    }

    func makeRunner(_ mode: SSHMuxMode) -> SSHCommandRunner {
        Self.makeRunner(mode, home: home, executable: executable)
    }

    private static func makeRunner(_ mode: SSHMuxMode, home: URL, executable: URL,
                                   terminationGrace: TimeInterval = 0.05) -> SSHCommandRunner {
        SSHCommandRunner(muxMode: mode, executableURL: executable, homeDirectory: home,
                         controlTimeout: 0.25, terminationGrace: terminationGrace)
    }

    func run(timeout: TimeInterval = 1, maxBytes: Int = SSHCommandRunner.defaultMaxBytes,
             retry: Bool = false) async throws -> SSHCommandResult {
        try await runner.run(host: Self.host, script: "read-only command", timeout: timeout,
                             maxBytes: maxBytes, retryOnTransportFailure: retry)
    }

    func events() throws -> [String] {
        try String(contentsOf: logFile, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @discardableResult
    func bindSocket(at path: String) throws -> UInt64 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd != -1 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map(UInt8.init(bitPattern:))) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return try inode(at: path)
    }

    func inode(at path: String) throws -> UInt64 {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return info.st_ino
    }

    func remove() { try? FileManager.default.removeItem(at: home) }
}
