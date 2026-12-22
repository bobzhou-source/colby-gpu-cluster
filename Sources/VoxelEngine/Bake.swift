import Compression
import Foundation
import simd

enum BakeFormat {
    static let magic: UInt64 = 0x314B_4142_4C58_4F56 // "VOXLBAK1"
    /// Raise `file` when the bytes on disk change shape, `builder` when the same boxes would give other bricks.
    static let file: UInt32 = 1, builder: UInt32 = 1
    static let header = 64
}

/// Compressed bytes with what is needed to reserve room for them before they are unpacked.
struct Packed {
    enum Source { case memory(Data), file(BakeFile, offset: Int, size: Int, sum: UInt64) }
    /// Counts of the unpacked content: grid cells, bricks, palette, paints; for slabs only the first is used.
    struct Shape: Equatable { var cells: UInt32 = 0, bricks: UInt32 = 0, palette: UInt32 = 0, paints: UInt32 = 0, raw: UInt32 = 0
        var gpuBytes: Int { let fixed = Int(cells) * 4 + Int(bricks) * 136; return palette > 65535 ? fixed + Int(paints) * 8 : fixed + Int(palette) * 8 + Int(paints) * 2 } }
    var source: Source, shape: Shape
    var memory: Int { if case .memory(let d) = source { d.count } else { 0 } }

    /// The unpacked bytes, or nil if the file is damaged here.
    func unpack<T>(_ body: (UnsafeRawBufferPointer) -> T?) -> T? {
        let n = Int(shape.raw), raw = UnsafeMutableRawPointer.allocate(byteCount: max(n, 16), alignment: 16); defer { raw.deallocate() }
        func inflate(_ p: UnsafeRawBufferPointer) -> Bool { n == 0 || compression_decode_buffer(raw.assumingMemoryBound(to: UInt8.self), n, p.bindMemory(to: UInt8.self).baseAddress!, p.count, nil, COMPRESSION_LZFSE) == n }
        let good: Bool = switch source {
        case .memory(let d): d.withUnsafeBytes(inflate)
        case .file(let f, let offset, let size, let sum): f.data.withUnsafeBytes { let p = UnsafeRawBufferPointer(rebasing: $0[offset..<offset + size]); return ContentHash(bytes: p).a == sum && inflate(p) } }
        return good ? body(UnsafeRawBufferPointer(start: raw, count: n)) : nil }

    init(source: Source, shape: Shape) { (self.source, self.shape) = (source, shape) }
    private init(_ raw: [UInt8], _ s: Shape) { shape = s; shape.raw = UInt32(raw.count); let cap = raw.count + 4096
        var out = Data(count: cap); let n = out.withUnsafeMutableBytes { compression_encode_buffer($0.bindMemory(to: UInt8.self).baseAddress!, cap, raw, raw.count, nil, COMPRESSION_LZFSE) }
        precondition(n > 0 || raw.isEmpty); // a copy: a slice would keep the whole scratch buffer alive
        source = .memory(out.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: n) }) }

    /// Values are written column by column and as small differences, which is where most of the compression comes from.
    init(_ b: Block) {
        var raw: [UInt8] = []; func put<T: FixedWidthInteger>(_ v: some Sequence<T>) { for x in v { withUnsafeBytes(of: x) { raw.append(contentsOf: $0) } } }
        put([b.origin.x, b.origin.y, b.origin.z, b.dims.x, b.dims.y, b.dims.z].map(Int32.init)); put([UInt32(b.level), 0])
        put(b.palette)
        // Bricks are numbered as they first appear: "the next new one" is one symbol for all of them.
        var next: UInt32 = 2; put(b.grid.map { g -> UInt32 in if g < 2 { return g }; if g == next { next += 1; return 2 }; return next - g + 2 })
        let n = b.count, w = Block.words
        for k in 0..<16 { put((0..<n).map { b.bricks[$0 * w + k] }) }
        for k in 0..<16 { put((0..<n).map { b.bricks[$0 * w + k] ^ b.bricks[$0 * w + 16 + k] }) }
        put((0..<n).map { UInt8(b.bricks[$0 * w + 33]) })
        if b.wide { put(b.paints) } else { put(b.paints.map { UInt8($0 & 255) }); put(b.paints.map { UInt8($0 >> 8) }) }
        self.init(raw, Shape(cells: UInt32(b.grid.count), bricks: UInt32(n), palette: UInt32(b.palette.count), paints: UInt32(b.paints.count))) }

    init(_ slabs: [Slab]) { var raw: [UInt8] = []; func put<T: FixedWidthInteger>(_ v: [T]) { v.withUnsafeBytes { raw.append(contentsOf: $0) } }
        for k in 0..<3 { put(slabs.map { $0.low[k] }) }; for k in 0..<3 { put(slabs.map { $0.high[k] &- $0.low[k] }) }
        put(slabs.map { UInt32(truncatingIfNeeded: $0.paint) }); put(slabs.map { UInt32($0.paint >> 32) })
        self.init(raw, Shape(cells: UInt32(slabs.count))) }

    func slabs() -> [Slab]? { let n = Int(shape.cells); guard Int(shape.raw) == n * 20 else { return nil }
        return unpack { p in [Slab](unsafeUninitializedCapacity: n) { out, count in count = n
            @inline(__always) func v(_ k: Int, _ i: Int) -> Int16 { p.loadUnaligned(fromByteOffset: (k * n + i) * 2, as: Int16.self) }
            for i in 0..<n { let lo = SIMD3(v(0, i), v(1, i), v(2, i)), hi = lo &+ SIMD3(v(3, i), v(4, i), v(5, i))
                let paint = Paint(p.loadUnaligned(fromByteOffset: n * 12 + i * 4, as: UInt32.self)) | Paint(p.loadUnaligned(fromByteOffset: n * 16 + i * 4, as: UInt32.self)) << 32
                (out.baseAddress! + i).initialize(to: Slab(low: lo, high: hi, paint: paint)) } } } }

    /// Where the parts of an unpacked block go: the pool's buffers, or arrays.
    struct Target { var grid: UnsafeMutablePointer<UInt32>, bricks: UnsafeMutablePointer<UInt32>, palette: UnsafeMutablePointer<Paint>, indices: UnsafeMutablePointer<UInt16>?, whole: UnsafeMutablePointer<UInt32>? }
    var wide: Bool { shape.palette > 65535 }
    /// Expand into place. Returns origin and size, or nil if damaged; then the target holds rubbish and must not be shown.
    func expand(_ t: Target) -> (origin: SIMD3<Int>, dims: SIMD3<Int>, level: Int)? {
        let cells = Int(shape.cells), n = Int(shape.bricks), colours = Int(shape.palette), m = Int(shape.paints)
        guard Int(shape.raw) == 32 + colours * 8 + cells * 4 + n * 129 + m * (wide ? 4 : 2) else { return nil }
        return unpack { p in let q = p.baseAddress!; var at = 32
            func word(_ i: Int) -> Int { Int(q.loadUnaligned(fromByteOffset: i * 4, as: Int32.self)) }
            memcpy(t.palette, q + at, colours * 8); at += colours * 8
            var next: UInt32 = 2
            for i in 0..<cells { let c = q.loadUnaligned(fromByteOffset: at + i * 4, as: UInt32.self)
                if c < 2 { t.grid[i] = c } else if c == 2 { t.grid[i] = next; next += 1 } else { t.grid[i] = next &+ 2 &- c } }
            at += cells * 4; let w = Block.words
            for k in 0..<16 { let a = q + at + k * n * 4, b = a + n * 64
                for i in 0..<n { let o = a.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self); t.bricks[i * w + k] = o; t.bricks[i * w + 16 + k] = o ^ b.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self) } }
            at += n * 128; var first: UInt32 = 0
            for i in 0..<n { let flags = UInt32(q.load(fromByteOffset: at + i, as: UInt8.self)); t.bricks[i * w + 32] = first; t.bricks[i * w + 33] = flags
                if flags & 1 != 0 { first += 1 } else { var c = 0; for k in 16..<32 { c += t.bricks[i * w + k].nonzeroBitCount }; first += UInt32(c) } }
            at += n
            if let whole = t.whole { for i in 0..<m { whole[i] = wide ? q.loadUnaligned(fromByteOffset: at + i * 4, as: UInt32.self) : UInt32(q.load(fromByteOffset: at + i, as: UInt8.self)) | UInt32(q.load(fromByteOffset: at + m + i, as: UInt8.self)) << 8 } }
            else if let short = t.indices { for i in 0..<m { short[i] = UInt16(q.load(fromByteOffset: at + i, as: UInt8.self)) | UInt16(q.load(fromByteOffset: at + m + i, as: UInt8.self)) << 8 } }
            return (SIMD3(word(0), word(1), word(2)), SIMD3(word(3), word(4), word(5)), word(6)) } }

    func block() -> Block? { var b = Block()
        b.grid = [UInt32](repeating: 0, count: Int(shape.cells)); b.bricks = [UInt32](repeating: 0, count: Int(shape.bricks) * Block.words)
        b.palette = [Paint](repeating: 0, count: Int(shape.palette)); b.paints = [UInt32](repeating: 0, count: Int(shape.paints))
        let head = b.grid.withUnsafeMutableBufferPointer { g in b.bricks.withUnsafeMutableBufferPointer { k in b.palette.withUnsafeMutableBufferPointer { c in b.paints.withUnsafeMutableBufferPointer { i in
            // an empty model has no bricks, and an empty array no address
            var none: UInt32 = 0
            return withUnsafeMutablePointer(to: &none) { z in expand(Target(grid: g.baseAddress ?? z, bricks: k.baseAddress ?? z, palette: c.baseAddress!, indices: nil, whole: i.baseAddress ?? z)) } } } } }
        guard let head else { return nil }; (b.origin, b.dims, b.level) = head; return b }
}

/// A model ready to load: its place, all levels, and its slabs for edits.
struct BakedModel { var frame: Frame3, levels: [Packed], slabs: Packed
    init(frame: Frame3, levels: [Packed], slabs: Packed) { (self.frame, self.levels, self.slabs) = (frame, levels, slabs) }
    init(_ s: [Slab]) { frame = Frame3(s); levels = Bricks.build(s, frame).map(Packed.init); slabs = Packed(s) }
}

/// Memory-mapped bricks of many models. Names and contents are found by hash, so nothing is parsed when it opens.
///
///   header 64: magic 8, file version 4, builder version 4, length 8, directory sum 8, models 4, names 4
///   names, sorted: hash 16, model index 4, 0 4
///   models, sorted by content: hash 16, low and high 6 x int32, then 7 parts (levels 0...5, slabs) of offset 8, size 8, sum 8, shape 5 x 4, 0 4
///   parts, coarsest level first, so the first picture reads one short run at the front
final class BakeFile: @unchecked Sendable { // immutable once open
    let data: Data; let models, names: Int
    static let nameSize = 24, partSize = 48, modelSize = 40 + 7 * 48
    private var modelsAt: Int { BakeFormat.header + names * Self.nameSize }

    /// Nil when the file is missing, from another version, cut short, or its directory is damaged: the caller then builds from boxes.
    init?(_ url: URL) {
        guard let d = try? Data(contentsOf: url, options: .alwaysMapped), d.count >= BakeFormat.header else { return nil }
        let head = d.withUnsafeBytes { p -> (Int, Int)? in
            guard p.loadUnaligned(as: UInt64.self) == BakeFormat.magic, p.loadUnaligned(fromByteOffset: 8, as: UInt32.self) == BakeFormat.file,
                  p.loadUnaligned(fromByteOffset: 12, as: UInt32.self) == BakeFormat.builder, p.loadUnaligned(fromByteOffset: 16, as: UInt64.self) == UInt64(d.count) else { return nil }
            let m = Int(p.loadUnaligned(fromByteOffset: 32, as: UInt32.self)), n = Int(p.loadUnaligned(fromByteOffset: 36, as: UInt32.self)), end = BakeFormat.header + n * Self.nameSize + m * Self.modelSize
            guard end <= d.count, ContentHash(bytes: UnsafeRawBufferPointer(rebasing: p[32..<end])).a == p.loadUnaligned(fromByteOffset: 24, as: UInt64.self) else { return nil }
            return (m, n) }
        guard let head else { return nil }
        data = d; (models, names) = head }

    private func find(_ h: ContentHash, at: Int, stride: Int, count: Int) -> Int? {
        data.withUnsafeBytes { p in var lo = 0, hi = count
            while lo < hi { let mid = (lo + hi) / 2, o = at + mid * stride; var k = ContentHash(); k.a = p.loadUnaligned(fromByteOffset: o, as: UInt64.self); k.b = p.loadUnaligned(fromByteOffset: o + 8, as: UInt64.self)
                if k == h { return mid }; if k < h { lo = mid + 1 } else { hi = mid } }
            return nil } }
    /// The content baked under a name.
    func content(of name: String) -> ContentHash? {
        guard let i = find(ContentHash(name: name), at: BakeFormat.header, stride: Self.nameSize, count: names) else { return nil }
        return data.withUnsafeBytes { p in let m = Int(p.loadUnaligned(fromByteOffset: BakeFormat.header + i * Self.nameSize + 16, as: UInt32.self)); guard m < models else { return nil }
            var k = ContentHash(); k.a = p.loadUnaligned(fromByteOffset: modelsAt + m * Self.modelSize, as: UInt64.self); k.b = p.loadUnaligned(fromByteOffset: modelsAt + m * Self.modelSize + 8, as: UInt64.self); return k } }
    func model(_ h: ContentHash) -> BakedModel? {
        guard let i = find(h, at: modelsAt, stride: Self.modelSize, count: models) else { return nil }
        return data.withUnsafeBytes { p in let o = modelsAt + i * Self.modelSize
            func int(_ k: Int) -> Int { Int(p.loadUnaligned(fromByteOffset: o + 16 + k * 4, as: Int32.self)) }
            var parts: [Packed] = []
            for k in 0..<7 { let e = o + 40 + k * Self.partSize; func u(_ at: Int) -> UInt32 { p.loadUnaligned(fromByteOffset: e + 24 + at * 4, as: UInt32.self) }
                let offset = p.loadUnaligned(fromByteOffset: e, as: UInt64.self), size = p.loadUnaligned(fromByteOffset: e + 8, as: UInt64.self), end = offset.addingReportingOverflow(size)
                guard !end.overflow, end.partialValue <= UInt64(data.count) else { return nil }
                parts.append(Packed(source: .file(self, offset: Int(offset), size: Int(size), sum: p.loadUnaligned(fromByteOffset: e + 16, as: UInt64.self)), shape: .init(cells: u(0), bricks: u(1), palette: u(2), paints: u(3), raw: u(4)))) }
            return BakedModel(frame: Frame3(low: SIMD3(int(0), int(1), int(2)), high: SIMD3(int(3), int(4), int(5))), levels: Array(parts[0..<6]), slabs: parts[6]) } }

    /// Names from `list` whose content is not in here. Names are not enough: a model keeps its name when its boxes change.
    func missing(_ list: [BoxList.Entry]) -> [String] { list.filter { model(ContentHash($0.boxes().compactMap(Slab.init))) == nil }.map(\.name) }

    struct Report { var models = 0, built = 0, bytes = 0, levelBytes = [Int](repeating: 0, count: 7), gpuBytes = [Int](repeating: 0, count: 6), milliseconds: [Double] = [] }
    static func write(_ list: [(name: String, boxes: [Box])], to url: URL, previous: BakeFile? = nil) throws -> Report {
        try write(list.map { m in BoxList.Entry(name: m.name, count: m.boxes.count) { m.boxes } }, to: url, previous: previous) }
    /// Bake `list`; models whose content is already in `previous` are copied, so one changed model bakes alone.
    /// A large model needs a hundred megabytes and more while it is built, so few are built side by side.
    /// Boxes are read when their model's turn comes and finished parts wait on disk: a whole city never sits in memory.
    static func write(_ list: [BoxList.Entry], to url: URL, previous: BakeFile? = nil, workers: Int = 3) throws -> Report {
        var seen = Set<ContentHash>(), work: [(hash: ContentHash, index: Int)] = [], names: [(ContentHash, ContentHash)] = []
        for (i, m) in list.enumerated() { let h = ContentHash(m.boxes().compactMap(Slab.init)); names.append((ContentHash(name: m.name), h)); if seen.insert(h).inserted { work.append((h, i)) } }
        // of two entries with one name the later wins, as `define` does
        names = Dictionary(names, uniquingKeysWith: { $1 }).map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }; work.sort { $0.hash < $1.hash }
        struct Result { var frame = Frame3(), parts: [Part] = [], ms: Double? }
        let spool = FileManager.default.temporaryDirectory.appendingPathComponent("bake-\(UUID().uuidString)"); guard FileManager.default.createFile(atPath: spool.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? FileManager.default.removeItem(at: spool) }
        let store = try FileHandle(forWritingTo: spool); nonisolated(unsafe) var spans = [[Range<Int>]](repeating: [], count: work.count), end = 0, failure: Error?
        let lock = NSLock(), jobs = work; nonisolated(unsafe) var results = [Result](repeating: Result(), count: jobs.count), next = 0
        DispatchQueue.concurrentPerform(iterations: workers) { _ in while let i = lock.withLock({ () -> Int? in guard next < jobs.count else { return nil }; defer { next += 1 }; return next }) { autoreleasepool { var r = Result()
            func bytes(_ m: BakedModel) -> [Part]? { var out: [Part] = []
                for p in m.levels + [m.slabs] { switch p.source {
                    case .memory(let d): out.append((d, p.shape))
                    case .file(let f, let o, let n, let sum): let d = f.data.subdata(in: o..<o + n); guard d.withUnsafeBytes({ ContentHash(bytes: $0).a }) == sum else { return nil }; out.append((d, p.shape)) } }
                return out }
            if let old = previous?.model(jobs[i].hash), let parts = bytes(old) { r.frame = old.frame; r.parts = parts }
            else { let t = DispatchTime.now().uptimeNanoseconds, m = BakedModel(list[jobs[i].index].boxes().compactMap(Slab.init)); r.frame = m.frame; r.parts = bytes(m)!; r.ms = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 }
            lock.withLock { do { for p in r.parts { try store.write(contentsOf: p.data); spans[i].append(end..<end + p.data.count); end += p.data.count } } catch { failure = error; next = jobs.count }
                for k in r.parts.indices { r.parts[k].data = Data() }; results[i] = r } } } }
        try store.close(); if let failure { throw failure }
        let whole = end == 0 ? Data() : try Data(contentsOf: spool, options: .alwaysMapped); for i in results.indices { for k in results[i].parts.indices { results[i].parts[k].data = whole[spans[i][k]] } }
        var report = Report(); report.models = jobs.count; report.milliseconds = results.compactMap(\.ms); report.built = report.milliseconds.count
        for r in results { for k in 0..<7 { report.levelBytes[k] += r.parts[k].data.count
            if k < 6 { report.gpuBytes[k] += r.parts[k].shape.gpuBytes } } }
        report.bytes = try assemble(names, jobs.indices.map { (jobs[$0].hash, results[$0].frame, results[$0].parts) }, to: url)
        return report }

    typealias Part = (data: Data, shape: Packed.Shape)
    /// Keep one model built while running, so the next launch finds it. Its name is its content.
    static func write(_ hash: ContentHash, _ m: BakedModel, to url: URL) throws {
        var parts: [Part] = []
        for p in m.levels + [m.slabs] { guard case .memory(let d) = p.source else { preconditionFailure("only fresh models are kept") }; parts.append((d, p.shape)) }
        _ = try assemble([], [(hash, m.frame, parts)], to: url) }
    /// Names and models must be sorted by hash.
    private static func assemble(_ names: [(ContentHash, ContentHash)], _ models: [(hash: ContentHash, frame: Frame3, parts: [Part])], to url: URL) throws -> Int {
        var end = BakeFormat.header + names.count * nameSize + models.count * modelSize, places = [[(Int, Int, UInt64)]](repeating: .init(repeating: (0, 0, 0), count: 7), count: models.count)
        for k in [5, 4, 3, 2, 1, 0, 6] { for i in models.indices { let d = models[i].parts[k].data; places[i][k] = (end, d.count, d.withUnsafeBytes { ContentHash(bytes: $0).a }); end += d.count } }
        var out = Data(); func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v) { out.append(contentsOf: $0) } }
        put(UInt32(models.count)); put(UInt32(names.count)); for _ in 0..<3 { put(UInt64(0)) }
        let place = Dictionary(uniqueKeysWithValues: models.enumerated().map { ($1.hash, UInt32($0)) })
        for n in names { put(n.0.a); put(n.0.b); put(place[n.1]!); put(UInt32(0)) }
        for i in models.indices { put(models[i].hash.a); put(models[i].hash.b); let f = models[i].frame; for v in [f.low, f.high] { for k in 0..<3 { put(Int32(v[k])) } }
            for k in 0..<7 { let (o, n, sum) = places[i][k], s = models[i].parts[k].shape; put(UInt64(o)); put(UInt64(n)); put(sum); let shape: [UInt32] = [s.cells, s.bricks, s.palette, s.paints, s.raw, 0]; for v in shape { put(v) } } }
        let directory = out, sum = directory.withUnsafeBytes { ContentHash(bytes: $0).a }; out = Data()
        put(BakeFormat.magic); put(BakeFormat.file); put(BakeFormat.builder); put(UInt64(end)); put(sum)
        // Straight to a file beside the target, which it replaces only when whole: a city's bricks need not be in memory twice.
        let part = url.appendingPathExtension("part-\(UUID().uuidString)"); guard FileManager.default.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do { let file = try FileHandle(forWritingTo: part); defer { try? file.close() }
            try file.write(contentsOf: out + directory); for k in [5, 4, 3, 2, 1, 0, 6] { for m in models { try file.write(contentsOf: m.parts[k].data) } }
            guard rename(part.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch { try? FileManager.default.removeItem(at: part); throw error }
        return end }

    /// The bake that ships with the app. Looks where the installed app, the build folder and a test bundle keep it;
    /// Bundle.module is not used because it stops the process when the bundle is not beside the executable.
    static func bundled() -> BakeFile? { resource("city.bricks").flatMap(BakeFile.init) }
    static func resource(_ name: String, in roots: [URL] = searchRoots) -> URL? {
        for root in roots { let bundle = root.appendingPathComponent("ColbyGPUCluster_VoxelEngine.bundle")
            for inner in ["Resources", "Contents/Resources/Resources"] { let u = bundle.appendingPathComponent(inner).appendingPathComponent(name); if FileManager.default.fileExists(atPath: u.path) { return u } } }
        return nil }
    static var searchRoots: [URL] { let code = Bundle(for: BakeFile.self)
        return [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent(), code.resourceURL, code.bundleURL.deletingLastPathComponent()].compactMap { $0 } }
}

/// Models as the app hands them to scripts/bake_engine.sh, little-endian: count 8, then per model name length 8, boxes 8, name, boxes of 64 bytes:
/// low 3 x float @0, high @16, normal @32, 1 @48 when there is no normal, colour 4 @52, material 1 @56, emission 1 @57, group 2 @58, ao 1 @60.
public enum BoxList {
    /// A model of a list whose boxes are read only when asked for.
    struct Entry: Sendable { let name: String, count: Int, boxes: @Sendable () -> [Box] }
    static func read(_ url: URL) -> [(name: String, boxes: [Box])]? { open(url)?.map { ($0.name, $0.boxes()) } }
    /// Nil if the file is not a list, or a box in it is not one.
    static func open(_ url: URL) -> [Entry]? {
        guard let d = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return d.withUnsafeBytes { p in var at = 0, out: [Entry] = []
            func int() -> Int? { guard at + 8 <= p.count else { return nil }; defer { at += 8 }; let v = p.loadUnaligned(fromByteOffset: at, as: Int.self); return v >= 0 && v <= p.count ? v : nil }
            guard let models = int() else { return nil }
            for _ in 0..<models { guard let n = int(), let c = int(), at + n + c * 64 <= p.count else { return nil }
                let name = String(decoding: p[at..<at + n], as: UTF8.self), start = at + n
                for i in 0..<c where Material(rawValue: p[start + i * 64 + 56]) == nil { return nil }
                out.append(Entry(name: name, count: c) { d.withUnsafeBytes { q in (0..<c).map { box(q, start + $0 * 64) } } }); at = start + c * 64 }
            return out } }
    private static func box(_ p: UnsafeRawBufferPointer, _ o: Int) -> Box {
        func f(_ k: Int) -> SIMD3<Float> { SIMD3(p.loadUnaligned(fromByteOffset: o + k, as: Float.self), p.loadUnaligned(fromByteOffset: o + k + 4, as: Float.self), p.loadUnaligned(fromByteOffset: o + k + 8, as: Float.self)) }
        // same order as an Optional in memory: 0 means there is one
        return Box(low: f(0), high: f(16), normal: p[o + 48] == 0 ? f(32) : nil, color: p.loadUnaligned(fromByteOffset: o + 52, as: UInt32.self), material: Material(rawValue: p[o + 56])!,
                   emission: p[o + 57], emissionGroup: p.loadUnaligned(fromByteOffset: o + 58, as: UInt16.self), ao: p[o + 60]) }
    public static func write(_ list: [(name: String, boxes: [Box])], to url: URL) throws { var d = Data(); func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(list.count)
        for m in list { put(m.name.utf8.count); put(m.boxes.count); d.append(contentsOf: Array(m.name.utf8))
            for b in m.boxes { for v in [b.low, b.high, b.normal ?? .zero] { put(v.x); put(v.y); put(v.z); put(Float(0)) }; put(UInt32(b.normal == nil ? 1 : 0)); put(b.color); put(b.material.rawValue); put(b.emission); put(b.emissionGroup); put(b.ao); put(UInt8(0)); put(UInt16(0)) } }
        try d.write(to: url, options: .atomic) }
}
