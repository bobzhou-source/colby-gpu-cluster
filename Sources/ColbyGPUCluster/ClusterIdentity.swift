import Foundation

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
