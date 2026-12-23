import simd
import VoxelEngine

// Flat tops of buildings as ground of their own. Nobody walks up from the street: a machine's people go in at their door below
// and come out on top. Whoever has no room in the streets spends the day up there.

/// What a phase may know about the roofs. `Columns.goal` says whose roof somebody is on, `Columns.seat` is the place there.
struct RoofView: @unchecked Sendable {
    /// `out`: the way off the roof for those who stand near the edge, or zero.
    struct Place { var at: SIMD2<Float>, z: Float, node: Int32, out: SIMD2<Float>, piece: UInt16 = 0 }
    let places: UnsafeMutablePointer<Place>, first, count: UnsafeMutablePointer<Int32>
    /// Free places, the living up there and the horde up there, as last counted.
    let room, prey, horde: UnsafeMutablePointer<Int32>
    /// In `Columns.goal`: up on the roof of a machine. No place in the streets has such a number.
    private static let base: UInt16 = 61_000
    @inline(__always) static func goal(_ home: Int) -> UInt16 { base + UInt16(home) }
    @inline(__always) static func isUp(_ goal: UInt16) -> Bool { goal >= base && Int(goal) < Int(base) + CrowdWorld.homes }
    @inline(__always) static func roof(_ goal: UInt16) -> Int { Int(goal - base) }
    @inline(__always) func place(_ home: UInt16, _ seat: UInt16) -> Place? {
        guard Int(home) < CrowdWorld.homes, Int32(seat) < count[Int(home)] else { return nil }
        return places[Int(first[Int(home)]) + Int(seat)]
    }
}

final class Roofs {
    /// The least width of a roof, the least headroom, and how far above its machine's ground it starts.
    static let width: Float = 3, headroom: Float = 1.8, lowest: Float = 1.5, limit = 16_384
    let view: RoofView
    /// Per place, whether somebody has it. Counted anew every step.
    let taken: UnsafeMutablePointer<Bool>
    private(set) var used = 0
    /// Square units of roof found for each machine, its ground when it was looked at, and when.
    private(set) var area: [Float] = []
    /// Which piece of roof a node belongs to, with the slopes that lead up to it, plus one; and whose each piece is.
    private var owner: [UInt16] = []; var homes: [UInt16] = []
    func piece(_ node: Int) -> Int? { node < owner.count && owner[node] > 0 ? Int(owner[node]) - 1 : nil }
    func home(_ piece: Int) -> Int { Int(homes[piece]) }
    var pieces: Int { homes.count }
    /// Goes up whenever roofs were looked for again.
    private(set) var version = 0
    private var level: [Float] = [], looked: [UInt64] = [], short: [Bool] = [], ground: [SIMD4<Float>] = []

    init() {
        view = RoofView(places: .allocate(capacity: Self.limit), first: .allocate(capacity: CrowdWorld.homes), count: .allocate(capacity: CrowdWorld.homes), room: .allocate(capacity: CrowdWorld.homes), prey: .allocate(capacity: CrowdWorld.homes), horde: .allocate(capacity: CrowdWorld.homes))
        view.room.initialize(repeating: 0, count: CrowdWorld.homes); view.prey.initialize(repeating: 0, count: CrowdWorld.homes); view.horde.initialize(repeating: 0, count: CrowdWorld.homes)
        view.places.initialize(repeating: .init(at: .zero, z: 0, node: 0, out: .zero), count: Self.limit)
        view.first.initialize(repeating: 0, count: CrowdWorld.homes); view.count.initialize(repeating: 0, count: CrowdWorld.homes)
        taken = .allocate(capacity: Self.limit); taken.initialize(repeating: false, count: Self.limit)
    }
    deinit { view.places.deallocate(); view.first.deallocate(); view.count.deallocate(); view.room.deallocate(); view.prey.deallocate(); view.horde.deallocate(); taken.deallocate() }
    var bytes: Int { Self.limit * (MemoryLayout<RoofView.Place>.stride + 1) + CrowdWorld.homes * 20 + owner.count * 2 }

    /// Look for roofs on machines that have none yet, whose ground rose or sank, or that lost a part. A roof that got smaller is
    /// looked at again after a while: it may have been mended.
    /// Looks at `most` of them and answers whether that was all.
    @discardableResult func survey(_ w: CrowdWorld, _ machines: [Truth.Machine], most: Int = .max) -> Bool {
        let v = w.footing.view; var news: [Int: [RoofView.Place]] = [:], all = true
        while area.count < min(machines.count, CrowdWorld.homes) { area.append(-1); level.append(0); looked.append(0); short.append(false); ground.append(.zero) }
        for k in area.indices where k < machines.count {
            let lost = (0..<Int(view.count[k])).contains { let p = view.places[Int(view.first[k]) + $0]; return abs(Float(v.z[Int(p.node)]) - p.z) > 0.05 }
            let bounds = SIMD4(machines[k].low.x, machines[k].low.y, machines[k].high.x, machines[k].high.y)
            guard area[k] < 0 || lost || ground[k] != bounds || abs(level[k] - machines[k].low.z) > 0.01 || short[k] && w.stepCount >= looked[k] + 600 else { continue }
            if news.count == most { all = false; break }
            if owner.isEmpty { owner = Array(repeating: 0, count: w.footing.nodes) } else if homes.contains(UInt16(k)) { for n in owner.indices where owner[n] > 0 && homes[Int(owner[n]) - 1] == UInt16(k) { owner[n] = 0 } }
            let before = area[k]; (news[k], area[k]) = find(w, machines[k], k)
            short[k] = area[k] < before; level[k] = machines[k].low.z; ground[k] = bounds; looked[k] = w.stepCount
        }
        guard !news.isEmpty else { return all }
        version += 1
        var list: [RoofView.Place] = []; list.reserveCapacity(Self.limit)
        for k in area.indices {
            let own = news[k] ?? (0..<Int(view.count[k])).map { view.places[Int(view.first[k]) + $0] }, n = min(own.count, Self.limit - list.count)
            view.first[k] = Int32(list.count); view.count[k] = Int32(n); list += own.prefix(n)
        }
        for (i, p) in list.enumerated() { view.places[i] = p }
        used = list.count
        return all
    }

    private func find(_ w: CrowdWorld, _ m: Truth.Machine, _ k: Int) -> ([RoofView.Place], Float) {
        let s = w.solids, size = SIMD2(m.high.x - m.low.x, m.high.y - m.low.y), corner = SIMD2(m.low.x, m.low.y), nx = Int(size.x), ny = Int(size.y)
        guard nx > 1, ny > 1 else { return ([], 0) }
        // From the sky down, one look for each square unit; a wall or a mast is no start, only what is level all round.
        var tops = Array(repeating: -Float.infinity, count: nx * ny)
        for y in 0..<ny { for x in 0..<nx { let p = corner + SIMD2(Float(x), Float(y)) + 0.5; var sky = SIMD3(p.x, p.y, m.high.z + 1)
            while s.isSolid(sky), sky.z < m.high.z + 30 { sky.z += 1 }                // Taller than it says.
            tops[y * nx + x] = s.support(sky).z } }
        var seeds: [SIMD3<Float>] = []
        for y in 1..<max(1, ny - 1) { for x in 1..<max(1, nx - 1) { let z = tops[y * nx + x]
            if z > m.low.z + Self.lowest, [1, -1, nx, -nx].allSatisfy({ abs(tops[y * nx + x + $0] - z) < 0.1 }) { seeds.append([corner.x + Float(x) + 0.5, corner.y + Float(y) + 0.5, z]) } } }
        guard !seeds.isEmpty else { return ([], 0) }
        w.extend(seeds, high: true)
        // Pieces of level roof, each wide enough.
        let v = w.footing.view, c0 = v.cellOf(corner), c1 = v.cellOf(corner + size), x0 = c0 % v.width, y0 = c0 / v.width, across = c1 % v.width - x0 + 1, deep = c1 / v.width - y0 + 1
        var node = Array(repeating: -1, count: across * deep), places: [RoofView.Place] = [], area: Float = 0
        for y in 0..<deep { for x in 0..<across { let n = w.footing.highNode((y0 + y) * v.width + x0 + x)
            guard n >= 0, Float(v.z[n]) > m.low.z + Self.lowest else { continue }
            let p = v.center(w.footing.cell(of: n)), z = Float(v.z[n])
            if s.trace(from: [p.x, p.y, z + 0.4], to: [p.x, p.y, z + Self.headroom]) == nil { node[y * across + x] = n } } }
        let own = node; var piece: [Int] = []
        for start in node.indices where node[start] >= 0 {
            piece.removeAll(keepingCapacity: true); piece.append(start); var at = 0, widest: Int16 = 0; node[start] = -1
            while at < piece.count { let c = piece[at], x = c % across, z = Float(v.z[own[c]]); at += 1; widest = max(widest, v.clear[own[c]])
                for (d, ok) in [(1, x + 1 < across), (-1, x > 0), (across, true), (-across, true)] where ok && node.indices.contains(c + d) && node[c + d] >= 0 && abs(Float(v.z[node[c + d]]) - z) < 0.15 { piece.append(c + d); node[c + d] = -1 } }
            // The middle of the narrowest roof is a unit and a quarter from its edge.
            guard Float(piece.count) * 0.25 >= Self.width * Self.width, Float(widest) / 256 >= Self.width / 2 - 0.3 else { continue }
            guard homes.count < Int(UInt16.max) - 1 else { break }
            homes.append(UInt16(k)); let mark = UInt16(homes.count); area += Float(piece.count) * 0.25; for c in piece { owner[own[c]] = mark }
            for c in piece where (x0 + c % across) & 1 == 0 && (y0 + c / across) & 1 == 0 {
                let n = own[c], q = v.center(w.footing.cell(of: n)), z = Float(v.z[n]); guard v.clear[n] >= 160 else { continue }
                let r = w.keyed.bits(n, 0, 0, .place), away = v.clearance(q, z).away
                let at = q + SIMD2(Keyed.unit(r) - 0.5, Keyed.unit(r << 24) - 0.5) * 0.5
                // The lattice knows an edge only to half a cell.
                if v.clear[n] < 270, [SIMD2<Float>(0.35, 0), [-0.35, 0], [0, 0.35], [0, -0.35]].contains(where: { abs(s.support([at.x + $0.x, at.y + $0.y, z + 0.3]).z - z) > 0.05 }) { continue }
                places.append(.init(at: at, z: z, node: Int32(n), out: v.clear[n] < 270 ? -away : .zero, piece: mark - 1))
            }
            // The slopes about it: nobody's place, but the horde comes up over them.
            at = 0
            while at < piece.count { let c = piece[at], x = c % across, z = Float(v.z[own[c]]); at += 1
                for (d, ok) in [(1, x + 1 < across), (-1, x > 0), (across, true), (-across, true)] where ok && own.indices.contains(c + d) && own[c + d] >= 0 && owner[own[c + d]] == 0 && abs(Float(v.z[own[c + d]]) - z) < 0.4 {
                    owner[own[c + d]] = mark; piece.append(c + d) } }
        }
        return (places, area)
    }

    /// A free place on the roof of `home`, looked for from place `from` on; away from the edge first if `inner`.
    func free(_ home: Int, from: Int, inner: Bool = false) -> Int? {
        let n = Int(view.count[home]); guard n > 0 else { return nil }
        let base = Int(view.first[home])
        if inner { for t in 0..<n { let s = (from + t) % n; if !taken[base + s], view.places[base + s].out == .zero { return s } } }
        for t in 0..<n { let s = (from + t) % n; if !taken[base + s] { return s } }
        return nil
    }
    func isTaken(_ home: Int, _ seat: Int) -> Bool { taken[Int(view.first[home]) + seat] }
    func take(_ home: Int, _ seat: Int) { let k = Int(view.first[home]) + seat; if !taken[k] { taken[k] = true; view.room[home] -= 1 } }
    /// All of it, so that the next opening need not look at every roof again.
    func save(_ w: inout SurveyWriter) {
        let marked = owner.indices.filter { owner[$0] > 0 }
        w.put(area.count); w.put(used); w.put(homes.count); w.put(marked.count)
        w.put(area, area.count); w.put(level, level.count); w.put(ground, ground.count); w.put(homes, homes.count)
        w.put(view.first, area.count); w.put(view.count, area.count); w.put(view.places, used)
        w.put(marked.map { Int32($0) }, marked.count); w.put(marked.map { owner[$0] }, marked.count)
    }
    /// `nodes` of the ground it was found on. Every new look at a roof adds pieces and the file carries them on, so one that has
    /// grown past any city is refused, and the next world begins with none.
    func load(_ r: inout SurveyReader, nodes: Int) -> Bool {
        guard let n = r.get(), let places = r.get(), let pieces = r.get(), let marked = r.get(), (0...CrowdWorld.homes).contains(n), (0...Self.limit).contains(places), (0...Self.limit).contains(pieces), (0...nodes).contains(marked) else { return false }
        area = Array(repeating: 0, count: n); level = area; ground = Array(repeating: .zero, count: n); homes = Array(repeating: 0, count: pieces)
        looked = Array(repeating: 0, count: n); short = Array(repeating: false, count: n); used = places
        var at = Array(repeating: Int32(0), count: marked), mark = Array(repeating: UInt16(0), count: marked)
        guard r.get(&area, n), r.get(&level, n), r.get(&ground, n), r.get(&homes, pieces), r.get(view.first, n), r.get(view.count, n), r.get(view.places, places), r.get(&at, marked), r.get(&mark, marked) else { return false }
        if n > 0 { owner = Array(repeating: 0, count: nodes) }
        for (n, m) in zip(at, mark) { guard n >= 0, n < nodes, m <= pieces else { return false }; owner[Int(n)] = m }
        return true
    }
    /// What stood there has changed since it was saved.
    func forget(low: SIMD3<Float>, high: SIMD3<Float>) {
        for k in area.indices where low.x <= ground[k].z && low.y <= ground[k].w && high.x >= ground[k].x && high.y >= ground[k].y { area[k] = -1 }
    }
    /// Before everyone is counted again.
    func clear() {
        taken.update(repeating: false, count: used)
        for k in area.indices { view.room[k] = view.count[k]; view.prey[k] = 0; view.horde[k] = 0 }
    }
}

extension Frame {
    /// Up on a roof: stroll to one's place, stand at the edge or sit about, and after a while ask for a change.
    func rooftop(_ i: Int, _ p: SIMD2<Float>, _ z: Float, _ ease: Float, _ flags: inout Flags, _ posture: inout Posture) -> (SIMD2<Float>, Float) {
        guard c.seat[i] != Seat.none else { posture = .standing; return (.zero, 0) }         // `assign` will answer.
        let n = ground.node(ground.cellOf(p), z)
        guard n >= 0, ground.high[n], let place = roofs.place(UInt16(RoofView.roof(c.goal[i])), c.seat[i]) else {   // Thrown off, or the roof is gone.
            flags.remove(.lingering); c.timer[i] = 0; posture = .standing; ask(i); return (.zero, 0) }
        let to = place.at - p, l = simd_length(to)
        if !flags.contains(.lingering) {
            if l > 0.2, c.timer[i] < 90 { c.timer[i] += simd_length_squared(c.velocity[i]) < 0.02 ? 4 : 1; posture = .walking; return (to / l, min(0.7, l + 0.15)) }
            flags.insert(.lingering); c.timer[i] = UInt16(90 + keyed.bits(i, c.generation[i], step, .linger) % 500)
        }
        // Pushed off one's place: back to it.
        if l > 0.6 { flags.remove(.lingering); c.timer[i] = 0; posture = .walking; return (to / l, 0.7) }
        if isAlarmed(p) { hide(i, p, &posture); return (.zero, 0) }
        if !dread.isThere, RoofView.roof(c.goal[i]) != Int(c.home[i]) { c.timer[i] = 0 }      // Guest on another's roof: down as soon as the horde is gone.
        guard c.timer[i] > 0 else { flags.remove(.lingering); c.seat[i] = Seat.none; posture = .standing; return (.zero, 0) }
        c.timer[i] -= 1; posture = ease > 0.6 ? .seated : .standing
        if place.out != .zero { turn(i, place.out, 0.3) }
        return (.zero, 0)
    }
}

extension CrowdWorld {
    /// One in four would rather go up on the roof than out on the street, as long as half of it stays free for those who flee.
    @inline(__always) func likesRoofs(_ i: Int, _ r: UInt64) -> Bool {
        let k = Int(store.columns.home[i]); return (r >> 40) & 3 == 0 && roofs.view.room[k] * 2 > roofs.view.count[k] }
    /// Out on top of the building. False when it has no roof or no room up there.
    func goUp(_ i: Int, _ roof: Int? = nil) -> Bool {
        let c = store.columns, k = roof ?? Int(c.home[i]), lead = frame.leader(i), r = keyed.bits(i, c.generation[i], stepCount, .post)
        let beside = lead != i && c.goal[lead] == RoofView.goal(k) && c.seat[lead] <= Seat.last
        guard let s = roofs.free(k, from: beside ? Int(c.seat[lead]) + 1 : Int(r % 65_536), inner: roof != nil), let p = roofs.view.place(UInt16(k), UInt16(s)) else { return false }
        roofs.take(k, s)
        c.posture[i] = .standing; c.flags[i] = [.alive, .lingering]; c.place[i] = p.at; c.height[i] = p.z; c.velocity[i] = .zero
        c.goal[i] = RoofView.goal(k); c.seat[i] = UInt16(s); c.timer[i] = UInt16(20 + (r >> 20) % 570)
        return true
    }
    /// Another place on the same roof that lies in plain sight.
    func strollRoof(_ i: Int, _ r: UInt64) -> Bool {
        let c = store.columns, k = Int(c.home[i]), f = frame
        for t in 0..<4 { guard let s = roofs.free(k, from: Int((r >> UInt64(t * 12)) % 65_536)), let p = roofs.view.place(UInt16(k), UInt16(s)) else { return false }
            if f.open(c.place[i], c.height[i], to: p.at) { roofs.take(k, s); c.seat[i] = UInt16(s); c.timer[i] = 0; return true } }
        return false
    }
}
