import Foundation
import simd
import VoxelEngine
import WorldSim

// What creeps: the four nests with their unseen workers, bitrot, and the four things nobody can resist. And the stone that remembers.

struct Walker: Codable { var tile, way, left: Int }
struct Nest: Codable { var kind: String, walkers: [Walker] = [], hatch: Double, brood: [BodyID] = [], held = 0
    /// Who has seen it and not been home since; villages that know; when each of them last sent people.
    var seen: [BodyID]?, known: [Ref]?, sent: [Ref: Double]? }
/// How one nest differs from another: mostly in how its workers walk, which gives each its own shape on the map.
struct NestKind: Sendable { let id: String, cover: Cover, guest: String, workers, limit: Int
    /// Steps of the world between two of a worker's; months between two of the brood.
    let pace: Int, brood: Double, loot: [Good: Int]
    static let all: [String: NestKind] = Dictionary(uniqueKeysWithValues: [
        NestKind(id: "tangle", cover: .tangle, guest: "fleshbeast", workers: 2, limit: 12, pace: 10, brood: 1, loot: [.copper: 12, .meat: 6]),
        NestKind(id: "slumber", cover: .slumber, guest: "manyeyes", workers: 4, limit: 26, pace: 24, brood: 1.6, loot: [.herbs: 12, .dreams: 6]),
        NestKind(id: "gourd", cover: .vines, guest: "pumpkinling", workers: 3, limit: 22, pace: 18, brood: 1.4, loot: [.fruit: 20, .sweets: 8]),
        NestKind(id: "foundry", cover: .tracks, guest: "assembler", workers: 6, limit: 40, pace: 30, brood: 2, loot: [.brass: 12, .cobalt: 4])].map { ($0.id, $0) })
    static let ofCover: [Cover: NestKind] = Dictionary(uniqueKeysWithValues: all.values.map { ($0.cover, $0) }) }
struct Follower: Codable { var thing, village, kingdom: Ref }
/// The ground round a memory stone as it was.
struct Memories: Codable { var places: [Int], ground: [Tile], at = 0
    init(places: [Int], ground: [Tile]) { (self.places, self.ground) = (places, ground) }
    enum Key: CodingKey { case places, ground, at }
    init(from d: any Decoder) throws { let c = try d.container(keyedBy: Key.self); places = try c.decode([Int].self, forKey: .places); at = try c.decode(Int.self, forKey: .at); let b = try c.decode(Data.self, forKey: .ground), n = places.count
        guard b.count == n * MemoryLayout<Tile>.stride else { throw CocoaError(.fileReadCorruptFile) }; ground = [Tile](unsafeUninitializedCapacity: n) { p, k in b.copyBytes(to: UnsafeMutableRawBufferPointer(p)); k = n } }
    func encode(to e: any Encoder) throws { var c = e.container(keyedBy: Key.self); try c.encode(places, forKey: .places); try c.encode(at, forKey: .at); try c.encode(ground.withUnsafeBytes { Data($0) }, forKey: .ground) } }

extension RuinDomain {
    static let desires = ["egg", "harp", "mould", "screen"]
    /// A thing on its own ground, `side` tiles wide. Nil where it does not fit.
    func erect(_ kind: String, at p: SIMD2<Float>, side: Int, _ r: Realm) -> Ref? { let low = SIMD2((p.x - Float(side - 1) / 2).rounded(.down), (p.y - Float(side - 1) / 2).rounded(.down)), high = low + Float(side)
        guard r.people.isFree(low, high), !r.structures.values.contains(where: { all($0.low .< high) && all($0.high .> low) }) else { return nil }
        for y in 0..<side { for x in 0..<side { guard let i = r.land.index(low + SIMD2(Float(x), Float(y)) + 0.5), isPlaceable(i, r) else { return nil } } }
        let s = Structure(id: r.ref(), kind: kind, low: low, high: high); r.structures[s.id] = s; ours.append(s.id); r.tell(Tiding(.built, at: s.middle, word: kind, subject: .structure(s.id)))
        let ref = s.id
        r.onUndo { [weak self] r in
            self?.kept.nests[ref] = nil; self?.kept.memories[ref] = nil
            for id in r.souls.keys where r.souls[id]?.maker == ref { r.souls[id]?.maker = 0 }
        }
        return ref }
    func under(_ s: Structure, _ r: Realm) -> [Int] { var all: [Int] = []; var y = s.low.y + 0.5; while y < s.high.y { var x = s.low.x + 0.5; while x < s.high.x { if let i = r.land.index([x, y]) { all.append(i) }; x += 1 }; y += 1 }; return all }

    // MARK: Nests
    func settle(_ kind: String, at p: SIMD2<Float>, _ r: Realm) -> Ref? { guard let k = NestKind.all[kind], let ref = erect(kind, at: p, side: 3, r), let s = r.structures[ref] else { return nil }
        kept.nests[ref] = Nest(kind: kind, hatch: r.time + Realm.month); if !bare(r) { for i in under(s, r) { claim(i, k, ref, r) } }; return ref }
    private func claim(_ i: Int, _ k: NestKind, _ ref: Ref, _ r: Realm) { r.land.edit(i) { $0.cover = k.cover; $0.depth = 1; if $0.growth != .none, $0.growth.rawValue <= Growth.wheat.rawValue { $0.growth = .none; $0.stage = 0 }; $0.isTouched = true }; kept.creep[i] = ref }
    /// Sand and salt are a fence for all of them; nothing creeps over water, walls or the city's own streets.
    func canCreep(_ i: Int, _ k: NestKind, _ r: Realm) -> Bool { let t = r.land[i]; return isPlaceable(i, r) && t.soil != .sand && t.cover != .saltsand && t.cover != .solder && t.cover != .bitrot && !t.cover.isCharge && !(k.cover == .tracks && t.water > 40) && t.water < 140 && t.fire < 30 }

    /// A roaming worker may extend its own nest, not start one across the sea.
    func extend(_ ref: Ref, onto i: Int, _ r: Realm) {
        guard !bare(r), let n = kept.nests[ref], let k = NestKind.all[n.kind], canCreep(i, k, r), r.land[i].cover == .none else { return }
        var touches = false
        r.land.around(i) { j in if kept.creep[j] == ref && r.land[j].cover == k.cover { touches = true } }
        if touches { claim(i, k, ref, r) }
    }
    func grow(_ r: Realm) { guard !kept.nests.isEmpty else { return }
        for ref in kept.nests.keys.sorted() { guard var n = kept.nests[ref], let k = NestKind.all[n.kind] else { continue }
            guard let s = r.structures[ref] else { kept.nests[ref] = nil; continue }; guard s.health > 0 else { continue }
            let beat = r.steps &+ UInt64(ref)
            if beat % UInt64(k.pace) == 0, !bare(r) { while n.walkers.count < k.workers { n.walkers.append(Walker(tile: r.land.index(s.middle)!, way: r.dice.below(4), left: 0)) }; for w in n.walkers.indices { walk(&n.walkers[w], w, k, ref, s, r) } }
            if beat % 30 == 0 { n.brood.removeAll { !r.isAlive($0) }; r.structures[ref]!.brood = n.brood.count; heart(k, ref, s, r)
                if (r.structures[ref]?.health ?? 0) > 0, r.time >= n.hatch { n.hatch = r.time + Realm.month * k.brood * Double(0.8 + 0.4 * r.dice.roll()); if n.brood.count < 5 { let a = r.dice.roll() * 6.28; if let id = r.create(k.guest, at: s.middle + SIMD2(cos(a), sin(a)) * 2.2, shape: { $0.maker = ref }) { n.brood.append(id); r.tell(Tiding(.hatched, id, at: s.middle, subject: .structure(ref))) } } }
            }
            kept.nests[ref] = n; if beat % 30 == 0 { report(ref, s, r) } } }
    /// One step of a worker. It turns the ground into its own and at the end of its walk begins again at the nest.
    private func walk(_ w: inout Walker, _ number: Int, _ k: NestKind, _ ref: Ref, _ s: Structure, _ r: Realm) {
        if w.left <= 0 || kept.creep[w.tile] != ref { w = Walker(tile: r.land.index(s.middle)!, way: r.dice.below(4), left: k.limit) }
        // Frost stiffens all but the foundry.
        if k.cover != .tracks, r.land[w.tile].frost > 100, r.dice.roll() < 0.8 { return }; w.left -= 1
        switch k.cover { case .tangle: if r.dice.roll() < 0.08 { w.way = r.dice.below(4) }
        case .slumber: w.way = r.dice.below(4)
        // Always round the same way, each round a little wider.
        case .vines: if (k.limit - w.left) % (2 + (k.limit - w.left) / 7) == 0 { w.way = (w.way + (number % 2 == 0 ? 1 : 3)) % 4 }
        default: if r.dice.roll() < 0.14 { w.way = (w.way + (r.dice.roll() < 0.5 ? 1 : 3)) % 4 } }
        let x = w.tile % r.land.width, y = w.tile / r.land.width, nx = x + [1, 0, -1, 0][w.way], ny = y + [0, 1, 0, -1][w.way]
        guard nx >= 0, ny >= 0, nx < r.land.width, ny < r.land.depth else { w.left = 0; return }; let i = ny * r.land.width + nx
        guard canCreep(i, k, r) else { w.way = (w.way + 1 + r.dice.below(3)) % 4; return }
        let there = r.land[i].cover; if there == k.cover { if kept.creep[i] == nil || kept.nests[kept.creep[i]!] == nil { kept.creep[i] = ref }; if kept.creep[i] == ref { w.tile = i }; return }
        if there.isCreep, let other = kept.creep[i], kept.nests[other] != nil {
            // Warm cable meets track: they fuse into a fence of brass that stops them both. The others push.
            if Set([there, k.cover]) == [.tangle, .tracks] { kept.creep[i] = nil; r.land.edit(i) { $0.cover = .wallBrass; $0.depth = 140; $0[.heat] += 0.3; $0.isTouched = true }; return }
            if r.dice.roll() < 0.6 { return } }
        claim(i, k, ref, r); w.tile = i; r.note("landmark." + k.id) }
    /// The nest itself: it mends slowly, and fire, water or rot under it hurt it.
    private func heart(_ k: NestKind, _ ref: Ref, _ s: Structure, _ r: Realm) { var harm: Float = s.fire > 0.05 && k.cover != .tracks ? 0.02 : 0; for i in under(s, r) { let t = r.land[i]; if t.fire > 25, k.cover != .tracks { harm += 0.006 }; if t.water > 40, k.cover == .tracks { harm += 0.008 }; if t.cover == .bitrot || t.cover == .etchant || t.cover == .solder && k.cover != .tracks { harm += 0.01 } }
        if s.fire > 0 { r.structures[ref]!.fire = max(0, s.fire - 0.04) }
        if harm > 0 { r.batter(ref, harm) } else { r.structures[ref]!.health = min(1, s.health + 0.002) }
        if (r.steps / 30 + UInt64(ref)) % 3 == 0 { for b in everybody(s.middle, 9, r).prefix(40) where r.has(b.id, tag: .person) { r.souls[b.id]?[.safety] -= 0.12 } } }
    /// Somebody has seen the nest, or met its young.
    func notice(_ id: BodyID, _ ref: Ref, _ r: Realm) { guard let n = kept.nests[ref], r.isAlive(id), let v = r.souls[id]?[.village], v != 0, n.known?.contains(v) != true, n.seen?.contains(id) != true, r.has(id, tag: .person) else { return }
        kept.nests[ref]!.seen = Array((n.seen ?? []).suffix(23)) + [id] }
    private static func within(_ name: String) -> String { name.hasPrefix("The ") ? "the " + name.dropFirst(4) : name }
    /// Whoever saw it tells at home. Then it is the village's business: once a month it asks itself whether it can spare enough people to end it.
    private func report(_ ref: Ref, _ s: Structure, _ r: Realm) {
        if (r.steps / 30 + UInt64(ref)) % 3 == 0 { for b in everybody(s.middle, 9, r).prefix(40) { notice(b.id, ref, r) } }
        guard let n = kept.nests[ref] else { return }; let name = Lore.find(.landmark, n.kind)?.name ?? n.kind
        for id in n.seen ?? [] { guard r.isAlive(id), let p = r.place(id), let v = r.souls[id]?[.village], v != 0, let g = r.groups[v], kept.nests[ref]!.known?.contains(v) != true else { kept.nests[ref]!.seen!.removeAll { $0 == id }; continue }
            guard r.owner(at: p) == v else { continue }
            kept.nests[ref]!.seen!.removeAll { $0 == id }; kept.nests[ref]!.known = (kept.nests[ref]!.known ?? []) + [v]; r.remember(id, "I found \(Self.within(name)) and told everybody.", about: nil, at: s.middle, weight: 0.7)
            r.record("\(name) is growing\(near(r, s.middle)). \(r.say(id)) saw it and told everybody in \(g.name).", 0xE88A3A, at: s.middle, of: .being(id)) }
        guard (r.steps / 30 + UInt64(ref)) % 5 == 0 else { return }
        for v in kept.nests[ref]!.known ?? [] where r.time - (n.sent?[v] ?? -.infinity) > 30 && menace(for: v, r) == ref { guard let g = r.groups[v], let all = r.members[v], !all.contains(where: { errands[$0]?.nest == ref && r.souls[$0]?.urge == "ruin.smash" }) else { continue }
            // Nobody goes alone: there must be more of them than it has young.
            let need = n.brood.filter(r.isAlive).count + 1, spare = r.part(TownsDomain.self).canSpare(v, r); guard spare >= need else { continue }
            let fit = all.filter { id in guard r.isAlive(id), let x = r.souls[id] else { return false }; return x.isGrown && x[.army] == 0 && x.office.isEmpty && !x.traits.contains("coward") && !["asleep", "plugged", "hired", "lured"].contains { x.statuses[$0] != nil } && (r.people.being(id)?.health ?? 0) > 0.6 && ![.now, .pressing].contains(Lore.urge[x.urge]?.layer) && r.has(id, tag: .person) }
            guard fit.count >= need else { continue }
            let party = fit.map { (id: $0, brave: r.has($0, "brave") ? 1 : 0, damage: r.stats($0)[.damage]) }.sorted { ($0.brave, $0.damage, $1.id) > ($1.brave, $1.damage, $0.id) }.prefix(min(spare, max(4, need * 2))).map(\.id)
            if n.sent?[v] == nil { r.record("\(party.count == 1 ? "One person sets" : "\(party.count) people set") out from \(g.name) to tear down \(Self.within(name)).", 0xE88A3A, at: g.middle, of: .group(v)) }
            kept.nests[ref]!.sent = (kept.nests[ref]!.sent ?? [:]).merging([v: r.time]) { $1 }; send(party, to: ref, r) } }
    /// The nest this village knows of and has to fear: what a party or an army should go for.
    func menace(for village: Ref, _ r: Realm) -> Ref? { guard let m = r.groups[village]?.middle else { return nil }; var best: Ref?, distance: Float = 40
        for (ref, n) in kept.nests where n.known?.contains(village) == true { guard let s = r.structures[ref], s.health > 0 else { continue }; let d = simd_distance(s.middle, m); if d < distance || d == distance && ref < best ?? .max { best = ref; distance = d } }; return best }
    /// They go there and tear it down, however far it is.
    func send(_ ids: [BodyID], to nest: Ref, _ r: Realm) { guard let n = kept.nests[nest], let s = r.structures[nest], s.health > 0 else { return }; let name = Lore.find(.landmark, n.kind)?.name ?? n.kind
        for id in ids { guard r.isAlive(id), let x = r.souls[id], x.isGrown, !r.held.contains(id), !r.driven.contains(id), !x.hushed.contains("ruin.smash"), Lore.urge[x.urge]?.layer != .now, (r.people.being(id)?.health ?? 0) >= 0.5 else { continue }
            errands[id] = (nest, r.time + Realm.year * 2); r.souls[id]!.urge = "ruin.smash"; r.souls[id]!.task = "On the way to tear down \(Self.within(name))" } }
    /// Ground of a nest, once a second.
    func tend(_ i: Int, _ t: Tile, _ r: Realm) { guard !bare(r), let k = NestKind.ofCover[t.cover] else { return }; let owner = kept.creep[i], isAlive = owner.map { kept.nests[$0] != nil } ?? false
        func clear(_ char: Float) { kept.creep[i] = nil; r.land.edit(i) { $0.cover = .none; $0.depth = 0; $0[.char] += char; $0.isTouched = true } }
        if !isAlive, !r.isLaw("ruin.creep"), r.dice.roll() < 0.06 { clear(0); return }
        if k.cover == .tracks { if t.water > 40, r.dice.roll() < 0.3 { clear(0); return } }
        else if t.fire > 25 || t.heat >= 70 { let isEager = k.cover == .tangle; if r.dice.roll() < (isEager ? 0.7 : 0.4) { clear(0.4); r.editNeighbours(i) { n in if r.land[n].cover.isCreep, r.land[n].cover != .tracks, r.land[n].water < 40, r.dice.roll() < (isEager ? 0.8 : 0.4) { r.land.edit(n) { $0.fire = max($0.fire, 120) } } } }; return }
        guard isAlive else { return }
        // Each leaves its own mark on the fields, and others take it from there: warmth draws giants, magic shrinks storms.
        switch k.cover { case .tangle: if t.heat < 20 { r.land.edit(i) { $0.heat += 1 } }; case .slumber: if t.magic < 70 { r.land.edit(i) { $0.magic += 2 } }; case .vines: if t.growth == .none, r.dice.roll() < 0.004 { r.land.edit(i) { $0.growth = .fruit; $0.stage = 1 } }; default: if t.heat < 35 { r.land.edit(i) { $0.heat += 1 } } } }
    /// Children born on such ground are marked by it.
    func bornOnCreep(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) { guard r.souls[id]?.maker == 0, let i = r.land.index(p), r.land[i].cover.isCreep, r.dice.roll() < 0.5 else { return }
        switch r.land[i].cover { case .tangle: r.gain(id, "regenerates"); case .slumber: r.gain(id, "slow"); case .vines: r.gain(id, "venomous"); default: r.gain(id, "currentfed") } }

    /// Something of ours was broken.
    func fell(_ ref: Ref, by id: BodyID?, _ r: Realm) { guard let s = r.structures[ref], s.health <= 0 else { return }; let place = near(r, s.middle)
        func reward(_ goods: [Good: Int]) { let v = id.flatMap { r.souls[$0]?[.village] } ?? r.owner(at: s.middle); if v != 0, r.groups[v] != nil { for (g, n) in goods { r.groups[v]!.goods[g, default: 0] += n } }; if let id { r.souls[id]?.renown += 20; r.cheer(id, 0.5, "It stopped, because of me.") } }
        if let n = kept.nests[ref], let k = NestKind.all[n.kind] { kept.nests[ref] = nil; r.structures[ref] = nil; reward(k.loot)
            for x in errands.keys.sorted() where errands[x]!.nest == ref { errands[x] = nil; guard r.isAlive(x) else { continue }; r.souls[x]?.renown += 5; r.cheer(x, 0.3, "That thing is gone. We did that."); r.remember(x, "I was there when we tore down \(Self.within(Lore.find(.landmark, n.kind)?.name ?? n.kind)).", about: id == x ? nil : id, at: s.middle, weight: 0.8) }
            r.counts["nests fell", default: 0] += 1; for x in everybody(s.middle, 9, r) { r.souls[x.id]?[.safety] += 0.5 }
            for x in r.souls.keys.sorted() where r.souls[x]?.maker == ref { r.souls[x]?.maker = 0 }
            if n.kind == "tangle" || n.kind == "foundry", !kept.nests.values.contains(where: { $0.kind == n.kind }) {
                let status = n.kind == "tangle" ? "plugged" : "hired"
                for x in r.souls.keys.sorted() where r.has(status: status, x) { r.cure(x, status) }
            }
            r.record("\(Lore.find(.landmark, n.kind)?.name ?? n.kind)\(place) is dead. The ground is thinking it over.", 0x9BD45A, at: s.middle, in: .disasters) }
        else if Self.desires.contains(s.kind) { for x in kept.flock.filter({ $0.value.thing == ref }).keys.sorted() { release(x, s.kind, r) }; for x in r.souls.keys.sorted() where r.has(x, s.kind + "struck") { r.lose(x, s.kind + "struck") }; r.structures[ref] = nil; reward([:]); r.record("\(Lore.find(.landmark, s.kind)?.name ?? s.kind)\(place) is broken. Several people ask what day it is.", 0x9BD45A, at: s.middle) }
        else if s.kind == "backup" { kept.memories[ref] = nil; r.structures[ref] = nil } else if s.kind == "meteorstone" { r.structures[ref] = nil } }

    // MARK: Bitrot
    /// Eats whatever is something and leaves a pit that is nothing. It starves by itself: what is eaten has nothing left to eat.
    func rot(_ i: Int, _ t: Tile, _ r: Realm) { if bare(r) { return }; let p = r.land.middle(i)
        if t.heat >= 55 || t.fire > 200 || t.soil == .deep || isRemembered(p, r) { r.land.edit(i) { $0.cover = .none; $0.depth = 0 }; return }
        r.note("cover.bitrot"); var isDozing = false; r.land.around(i) { if r.land[$0].cover == .slumber { isDozing = true } }
        r.editNeighbours(i) { n in let u = r.land[n]; guard isFood(u), r.dice.roll() < (isDozing ? 0.04 : 0.4), !isRemembered(r.land.middle(n), r) else { return }
            if let o = kept.creep[n] { kept.creep[n] = nil; if let s = r.structures[o], inside(s, r.land.middle(n)) <= 0 { r.batter(o, 0.05) } }
            r.land.edit(n) { $0.cover = .bitrot; $0.depth = 6; $0.isTouched = true } }
        if t.depth > 1 { r.land.edit(i) { $0.depth -= 1; $0.growth = .none; $0.stage = 0; $0.water = 0 } }
        else { r.land.edit(i) { $0.cover = .none; $0.depth = 0; $0.biome = .none; $0.growth = .none; $0.blood = 0; $0.water = 0; $0.rise = max(-1, $0.rise - 2); $0.char = max($0.char, 120); $0.isTouched = true } } }
    func isFood(_ t: Tile) -> Bool { if t.isBuilt || t.soil == .deep || t.soil == .ocean { return false }; switch t.cover { case .bitrot, .saltsand, .solder, .slag, .wallLight: return false; case .none: return t.biome != .none || t.growth != .none; default: return !t.cover.isCharge } }

    // MARK: The stone that remembers
    func isRemembered(_ p: SIMD2<Float>, _ r: Realm) -> Bool { kept.memories.keys.contains { r.structures[$0].map { simd_distance($0.middle, p) <= 8.5 } ?? false } }
    func remember(_ r: Realm) { guard r.steps % 10 == 4, !bare(r) else { return }; for ref in kept.memories.keys.sorted() { guard let s = r.structures[ref] else { kept.memories[ref] = nil; continue }; let m = kept.memories[ref]!
        for step in 0..<20 { let k = (m.at + step) % m.places.count, i = m.places[k], now = r.land[i], was = m.ground[k]; kept.memories[ref]!.at = k + 1
            // People's own work is no damage.
            guard !now.isBuilt, !now.cover.isCharge, !now.cover.isWall, now.fire < 30,
                  now.char > 60 && was.char < 60 || now.cover.isCreep && now.cover != was.cover || now.cover == .bitrot && was.cover != .bitrot || now.cover == .etched && was.cover != .etched || now.biome == .none && was.biome != .none || now.rise < was.rise else { continue }
            kept.creep[i] = nil; r.land.edit(i) { $0.soil = was.soil; $0.rise = was.rise; $0.biome = was.biome; $0.cover = was.cover; $0.depth = was.depth; $0.growth = was.growth; $0.stage = was.stage; $0.strain = was.strain; $0.char = was.char; $0.water = was.water }; r.note("landmark.backup"); r.batter(s.id, 0.002); break } } }

    // MARK: Nobody can resist
    func tempt(_ r: Realm) { guard r.steps % 60 == 11 else { return }
        for s in r.structures.values.filter({ $0.health > 0 && Self.desires.contains($0.kind) }).sorted(by: { $0.id < $1.id }) { let trait = s.kind + "struck"; var count = kept.flock.values.reduce(0) { $0 + ($1.thing == s.id ? 1 : 0) }
            for b in everybody(s.middle, 9, r) where count < 12 && kept.flock[b.id] == nil && r.has(b.id, tag: .person) && r.souls[b.id]?.isGrown == true && !r.has(b.id, "strongminded") && !r.has(status: "blessed", b.id) && r.dice.roll() < 0.2 {
                kept.flock[b.id] = Follower(thing: s.id, village: r.souls[b.id]![.village], kingdom: r.souls[b.id]![.kingdom]); r.gain(b.id, trait); r.join(b.id, .village, 0); r.join(b.id, .kingdom, 0); r.note("landmark." + s.kind); count += 1 } }
        // Whoever was healed of it, or lost it, goes home.
        for (id, f) in kept.flock.sorted(by: { $0.key < $1.key }) { guard r.isAlive(id) else { kept.flock[id] = nil; continue }; guard let s = r.structures[f.thing], s.health > 0 else { for d in Self.desires where r.has(id, d + "struck") { release(id, d, r) }; kept.flock[id] = nil; continue }
            if !r.has(id, s.kind + "struck") || r.has(status: "blessed", id) { release(id, s.kind, r); continue }
            if let p = r.place(id), simd_distance(p, s.middle) < 5, let e = Lore.find(.landmark, s.kind) { for x in e.rules { r.follow(x, Moment(me: id, other: nil, at: p, key: e.key)) } } } }
    private func release(_ id: BodyID, _ kind: String, _ r: Realm) { guard let f = kept.flock.removeValue(forKey: id), r.isAlive(id) else { return }; r.lose(id, kind + "struck"); if r.souls[id]?[.village] == 0, let v = r.groups[f.village], v.ended == nil { r.join(id, .village, f.village); if let k = r.groups[f.kingdom], k.ended == nil, v.parent == f.kingdom { r.join(id, .kingdom, f.kingdom) } }; r.cheer(id, -0.2, "How long was I standing there?") }

    // MARK: What people do about it
    func nearest(_ id: BodyID, _ r: Realm, within reach: Float = .infinity, _ fits: (Structure) -> Bool) -> Structure? { guard let p = r.place(id) else { return nil }; var best: Structure?, distance = reach
        for ref in ours { guard let s = r.structures[ref], s.health > 0, fits(s) else { continue }; let d = simd_distance(s.middle, p); if d < distance || (d == distance && ref < (best?.id ?? .max)) { distance = d; best = s } }; return best }
    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { guard let me = r.souls[id], let p = r.place(id) else { return .failed }
        func walk(to s: Structure, run: Bool) -> Bool { let d = inside(s, p); if d > 1.2 { let q = simd_clamp(p, s.low, s.high), edge = q + (p - q) * (0.6 / d); r.people.order(id, .go(r.people.footing(near: edge) ?? SIMD3(edge, 0), run: run)); return false }; return true }
        func hurt() -> Pursuit { guard (r.people.being(id)?.health ?? 1) < 0.35 else { return .going }; errands[id] = nil; return .done }
        switch urge {
        case "ruin.smash": let sent = errands[id]; if let sent, kept.nests[sent.nest] == nil || r.time > sent.until || me[.food] < 0.12 { errands[id] = nil; return .done }
            guard !kept.nests.isEmpty || !kept.flock.isEmpty, me.isGrown, sent != nil || !r.has(id, "coward"), let s = sent.flatMap({ r.structures[$0.nest] }) ?? nearest(id, r, within: 18, { kept.nests[$0.id] != nil || Self.desires.contains($0.kind) && kept.flock[id] == nil }) else { return .failed }
            // First its young, if they are in the way.
            if let sent, let foe = kept.nests[sent.nest]!.brood.first(where: { r.isAlive($0) && r.place($0).map { simd_distance($0, p) < 4 } ?? false }) { r.people.order(id, .attack(foe)); return hurt() }
            if inside(s, p) > 6 { _ = walk(to: s, run: false); return .going }
            if inside(s, p) > 1.4 { r.people.order(id, .strike(SIMD3(s.middle, floor(p, r)))); return .going }
            r.people.order(id, .strike(SIMD3(s.middle, floor(p, r)))); r.batter(s.id, r.stats(id)[.damage] / 1500, by: id)
            // They tear up what they stand on.
            if let i = r.land.index(p), r.land[i].cover.isCreep, !bare(r), r.dice.roll() < 0.15 { kept.creep[i] = nil; r.land.edit(i) { $0.cover = .none; $0.depth = 0 } }
            return hurt()
        case "ruin.homing": guard r.has(status: "plugged", id), let beast = Lore.species["fleshbeast"], r.hasRoom(for: beast), let s = nearest(id, r, { $0.kind == "tangle" }) else { r.cure(id, "plugged"); return .failed }
            guard walk(to: s, run: false) else { return .going }; r.cure(id, "plugged"); r.souls[id]?.maker = s.id; r.turn(id, into: "fleshbeast"); return .done
        case "ruin.shift": guard r.has(status: "hired", id), let s = nearest(id, r, { $0.kind == "foundry" }) else { r.cure(id, "hired"); return .failed }
            guard walk(to: s, run: false) else { return .going }; r.people.order(id, .strike(SIMD3(s.middle, floor(p, r)))); r.structures[s.id]!.health = min(1, s.health + 0.001); r.souls[id]?[.sleep] -= 0.004; return .going
        case "ruin.gather": guard let s = nearest(id, r, within: 24, { $0.kind == "meteorstone" }), me[.village] != 0, r.groups[me[.village]] != nil else { return .failed }
            guard walk(to: s, run: true) else { return .going }; var x = s; x.goods[.starmetal, default: 0] -= 1; r.structures[s.id] = x.goods[.starmetal]! > 0 ? x : nil; r.groups[me[.village]]!.goods[.starmetal, default: 0] += 1; r.cheer(id, 0.3, "A piece of the sky, and it is ours."); r.tell(Tiding(.discovered, id, at: p, word: "starmetal")); return .done
        default: return .failed } }
}
