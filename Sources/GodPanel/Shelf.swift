import Foundation
import GodWorld

/// A world somebody kept: what the shelf shows, without opening the world itself.
public struct KeptWorld: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID(), name: String, date: Date, year: Double, souls: Int, age: Age, shape: WorldPlan.Shape
    /// The small map as it was, 0xRRGGBB, in rows of `mapWidth`.
    public var map: [UInt32] = [], mapWidth = 0
    /// Kept by itself, for this world.
    public var autosaveOf: UUID?
    /// The projection-space centre, independent of the window size or monitor.
    public struct Camera: Codable, Sendable, Equatable {
        public let middle: CGPoint, scale: CGFloat
        public init(middle: CGPoint, scale: CGFloat) { self.middle = middle; self.scale = scale }
    }
    public var camera: Camera?
    public init(name: String, date: Date, year: Double, souls: Int, age: Age, shape: WorldPlan.Shape) { (self.name, self.date, self.year, self.souls, self.age, self.shape) = (name, date, year, souls, age, shape) }
    public var summary: String { "Year \(Int(year)) · \(souls.formatted()) alive · \(age.title)" } }

/// The worlds on disk, one file each: a mark, the shelf's line, the city it stands in, the world.
public struct Shelf: Sendable {
    public enum Trouble: LocalizedError { case full, notAWorld
        public var errorDescription: String? { switch self { case .full: "All \(Shelf.room) places are taken. Delete a world to make room."; case .notAWorld: "That file does not hold a world." } } }
    public static let room = 60, autosaves = 10
    private static let mark = Data("GODBOX2\n".utf8)
    public let folder: URL
    public init(folder: URL) { self.folder = folder }
    public static var usual: Shelf { Shelf(folder: URL.applicationSupportDirectory.appending(path: "ColbyGPUCluster/God Box worlds", directoryHint: .isDirectory)) }
    func file(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).world") }
    /// A duplicate or a rename is not the last world played. Older shelves have no bookmark.
    private var bookmark: URL { folder.appending(path: "Last played") }
    public var lastPlayed: KeptWorld? {
        guard let data = try? Data(contentsOf: bookmark), let w = try? JSONDecoder().decode(KeptWorld.self, from: data) else { return list().first }
        return list().first { $0.id == w.id } ?? w
    }
    public func lastWorld() throws -> GodStart? {
        guard let w = lastPlayed else { return nil }
        let (city, world) = try open(w)
        return .kept(w, city: city, world: world)
    }
    func backup(for w: KeptWorld) -> KeptWorld? {
        let id = w.autosaveOf ?? w.id
        return list().first { $0.id != w.id && ($0.autosaveOf == id || $0.id == id) }
    }
    @discardableResult func duplicate(_ source: KeptWorld) throws -> KeptWorld {
        let (city, world) = try open(source)
        if !FileManager.default.fileExists(atPath: bookmark.path), let previous = list().first {
            try JSONEncoder().encode(previous).write(to: bookmark, options: .atomic)
        }
        var copy = source
        copy.id = UUID(); copy.name = String(copy.name.prefix(25)) + " copy"; copy.autosaveOf = nil; copy.date = .now
        try save(copy, city: city, world: world)
        return copy
    }
    /// Newest first. Files that hold no world are passed over.
    public func list() -> [KeptWorld] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "world" }.compactMap { url in
            guard let h = try? FileHandle(forReadingFrom: url) else { return nil }; defer { try? h.close() }
            guard (try? h.read(upToCount: Self.mark.count)) == Self.mark, let n = (try? h.read(upToCount: 4)).flatMap({ $0 }).flatMap(Self.length), let head = try? h.read(upToCount: n) else { return nil }
            return try? JSONDecoder().decode(KeptWorld.self, from: head)
        }.sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) } }
    /// Whole or not at all: a crash in between leaves the older file. The same `id` replaces.
    /// `city`: what the app needs to put up the same city again, if the world stands in one.
    public func save(_ w: KeptWorld, city: Data?, world: Data, played: Bool = false) throws {
        let there = list().filter { $0.id != w.id }
        if w.autosaveOf == nil { guard there.lazy.filter({ $0.autosaveOf == nil }).count < Self.room else { throw Trouble.full } }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let head = try JSONEncoder().encode(w), city = city ?? Data(); var out = Self.mark; out.reserveCapacity(head.count + city.count + world.count + 16)
        out.append(Self.bytes(head.count)); out.append(head); out.append(Self.bytes(city.count)); out.append(city); out.append(world)
        try out.write(to: file(w.id), options: .atomic)
        if played { try head.write(to: bookmark, options: .atomic) }
        if w.autosaveOf != nil { for old in there.filter({ $0.autosaveOf != nil }).dropFirst(Self.autosaves - 1) { try? delete(old) } } }
    public func open(_ w: KeptWorld) throws -> (city: Data?, world: Data) {
        let parts = try Self.read(file(w.id))
        return (parts.city, parts.world) }
    /// Read a copy outside the shelf, without assuming its filename still matches its id.
    public static func read(_ url: URL) throws -> (header: Data, city: Data?, world: Data) {
        let d = try Data(contentsOf: url); var at = d.startIndex
        func take(_ n: Int) throws -> Data { guard n >= 0, at + n <= d.endIndex else { throw Trouble.notAWorld }; defer { at += n }; return Data(d[at..<at + n]) }
        func piece() throws -> Data { guard let n = Self.length(try take(4)) else { throw Trouble.notAWorld }; return try take(n) }
        guard try take(Self.mark.count) == Self.mark else { throw Trouble.notAWorld }
        let header = try piece(), city = try piece(), world = try take(d.endIndex - at)
        guard !world.isEmpty else { throw Trouble.notAWorld }
        return (header, city.isEmpty ? nil : city, world) }
    public func rename(_ w: KeptWorld, _ name: String) throws { let (city, world) = try open(w); var w = w; w.name = name; try save(w, city: city, world: world) }
    public func delete(_ w: KeptWorld) throws {
        try FileManager.default.removeItem(at: file(w.id))
        if let data = try? Data(contentsOf: bookmark), (try? JSONDecoder().decode(KeptWorld.self, from: data))?.id == w.id {
            try FileManager.default.removeItem(at: bookmark)
        }
    }
    private static func bytes(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) } }
    private static func length(_ d: Data) -> Int? { d.count == 4 ? d.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) } : nil }
}
