import Foundation

enum ClusterSnapshotCache {
    private static let version = 2
    private static let maximumBytes = 16 * 1_024 * 1_024

    static var defaultURL: URL {
        URL.cachesDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "edu.colby.gpu-cluster.community", isDirectory: true)
            .appendingPathComponent("last-snapshot.json")
    }

    private struct Envelope: Codable {
        let version: Int
        let source: String
        let snapshot: ClusterSnapshot
        let fromHub: Bool?
    }

    static func load(from url: URL, source: ClusterSource) -> ClusterSnapshot? {
        loadRecord(from: url, source: source)?.snapshot
    }

    static func loadRecord(from url: URL, source: ClusterSource) -> (snapshot: ClusterSnapshot, fromHub: Bool)? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumBytes + 1), data.count <= maximumBytes,
              let entry = try? JSONDecoder().decode(Envelope.self, from: data),
              entry.version == version, entry.source == source.identity,
              isGood(entry.snapshot, fromHub: entry.fromHub == true) else { return nil }
        return (entry.snapshot, entry.fromHub == true)
    }

    static func save(_ snapshot: ClusterSnapshot, to url: URL, source: ClusterSource, fromHub: Bool = false) {
        guard isGood(snapshot, fromHub: fromHub) else { return }
        let entry = Envelope(version: version, source: source.identity, snapshot: snapshot, fromHub: fromHub ? true : nil)
        guard let data = try? JSONEncoder().encode(entry), data.count <= maximumBytes else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try data.write(to: url, options: .atomic)
        } catch {
            // The cache is best-effort; a write failure must not hide a live observation.
        }
    }

    private static func isGood(_ snapshot: ClusterSnapshot, fromHub: Bool) -> Bool {
        let incomplete = fromHub ? snapshot.hasMissingHubSchedulerData : !snapshot.incomplete.isEmpty
        guard !incomplete, snapshot.generatedAt.timeIntervalSinceReferenceDate.isFinite else {
            return false
        }
        var nodeNames = Set<String>()
        var total = 0
        for node in snapshot.nodes {
            guard node.kind == .gpu, !node.name.isEmpty,
                  nodeNames.insert(node.name).inserted, !node.gres.isEmpty else { return false }
            for resource in node.gres {
                guard resource.count >= 0 else { return false }
                if let used = resource.used, !(0...resource.count).contains(used) { return false }
                let (sum, overflow) = total.addingReportingOverflow(resource.count)
                guard !overflow else { return false }
                total = sum
            }
        }
        for node in snapshot.cpuNodes {
            guard node.kind == .cpu, !node.name.isEmpty,
                  nodeNames.insert(node.name).inserted, node.gres.isEmpty else { return false }
        }
        return true
    }
}
