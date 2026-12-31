import Foundation
import simd
import VoxelEngine
import WorldSim

/// Clouds and what falls from them, lightning, moons, the order of ages.
public final class SkyDomain: Domain {
    public static let name = "sky"
    struct Kept: Codable { var wait: Float = 12, wind: Float = 0.4, last = Age.morning, chase: [Ref: BodyID] = [:], lengths: [String: Double]? }
    func duration(_ age: Age) -> Double { kept.lengths?[age.rawValue] ?? age.climate.years }
    var kept = Kept()
    /// Flashes to be shown: where, and since when.
    var flashes: [(at: SIMD2<Float>, since: Double)] = []
    /// After a change of age everybody's numbers are renewed over one second.
    private var renewing = 0
    public init() {}
    public func begin(_ r: Realm) { kept.last = r.age; r.ages.left = r.age.climate.years; before = r.ages.left }

    public func step(_ r: Realm) {
        for t in r.tidings { switch t.event { case .aged: turned(r); case .fullMoon: moonlight(r); default: break } }
        order(r); pulse(r); drift(r); if r.isLaw("sky.weather") { brew(r) }
        if !flashes.isEmpty { flashes.removeAll { r.time - $0.since > 0.5 } } }

    // MARK: Ages
    private func turned(_ r: Realm) { let was = kept.last; kept.last = r.age; renewing = 30; r.ages.left = duration(r.age)
        // Whatever stood next waits one turn: after the Yellow Sign it is always Morning.
        if was == .yellowSign, r.age != .morning, byClock { r.ages.now = (r.ages.now + r.ages.slots.count - 1) % max(1, r.ages.slots.count); r.setAge(.morning) } }
    /// True when the clock, not the god, changed the age.
    private var byClock = false, before = 20.0
    private func order(_ r: Realm) {
        byClock = before <= 1 / Realm.year && r.ages.left > before && !r.ages.isHeld && !r.ages.slots.isEmpty
        // Adjacent equal slots don't emit an age change.
        if byClock, r.age == kept.last { r.ages.left = duration(r.age) }
        before = r.ages.left
    }
    /// Everybody bears the age, see `Realm.sources`: when it changes, everybody's numbers are made anew, spread over a second.
    private func pulse(_ r: Realm) { guard renewing > 0 else { return }; renewing -= 1; for id in r.rota[Int(r.steps % 30)] { r.renew(id) } }
    /// Moonstone comes up where the light collects.
    private func moonlight(_ r: Realm) { let n = r.land.tiles.count; r.note("growth.moonstone"); for _ in 0..<(n / 1500 + 1) { let i = r.dice.below(n), t = r.land[i]; if t.isOpen, t.growth == .none, [.glasswood, .cloudbed, .lanternHollow, .toadstool].contains(t.biome) { r.land.plant(i, .moonstone) } } }

    // MARK: Clouds
    /// A new cloud. `chasing`: a storm that follows somebody. Known kinds are the entries of kind `.weather` whose names end in "cloud".
    @discardableResult public func send(_ kind: String, at p: SIMD2<Float>, _ r: Realm, seconds: Float = 60, chasing: BodyID? = nil, size: Float? = nil) -> Ref { let n = r.ref(), k = Self.clouds[kind] ?? (3, 0.7), a = kept.wind + r.dice.roll() - 0.5
        r.clouds[n] = Cloud(id: n, kind: kind, at: SIMD3(p.x, p.y, 7 + r.dice.roll() * 2), drift: SIMD2(cos(a), sin(a) * 0.6) * k.pace * (0.7 + r.dice.roll() * 0.6), size: size ?? k.size * (0.8 + r.dice.roll() * 0.5), left: seconds); if let c = chasing { kept.chase[n] = c }; return n }
    /// Size in tiles and pace in tiles a second.
    static let clouds: [String: (size: Float, pace: Float)] = ["seedcloud": (3.5, 0.8), "raincloud": (5, 0.8), "thundercloud": (5, 0.9), "snowcloud": (5, 0.6), "sootcloud": (4.5, 0.5), "straycloud": (2.6, 1.5), "tempercloud": (3.2, 1), "embercloud": (3, 0.9), "etchcloud": (3.2, 0.7), "soldercloud": (2.6, 0.6)]
    /// The age brews its own weather: more of it over a larger world, never more than the sky can hold.
    private func brew(_ r: Realm) { kept.wait -= 1 / 30; guard kept.wait <= 0 else { return }; let c = r.age.climate, area = Float(r.land.tiles.count) / 10_000; kept.wait = c.every * (0.6 + r.dice.roll() * 0.8) / max(0.3, area)
        kept.wind += (r.dice.roll() - 0.5) * 0.5; kept.wind = max(-1.2, min(1.2, kept.wind)); guard Float(r.clouds.count) < 3 + area * 4 else { return }
        let can = c.clouds.filter { $0.0 != "seedcloud" || r.isLaw("sky.seeds") }; var x = r.dice.roll() * can.reduce(0) { $0 + $1.1 }; guard let kind = can.first(where: { x -= $0.1; return x < 0 })?.0 ?? can.last?.0 else { return }
        let w = Float(r.land.width), d = Float(r.land.depth); send(kind, at: r.land.origin + SIMD2(r.dice.roll() * w * 0.8, r.dice.roll() * d), r, seconds: 50 + r.dice.roll() * 60) }
    private func drift(_ r: Realm) { guard !r.clouds.isEmpty else { return }
        for n in r.clouds.keys.sorted() { guard var c = r.clouds[n] else { continue }; c.left -= 1 / 30
            if let id = kept.chase[n] { if let p = r.place(id), r.isAlive(id) { let d = p - SIMD2(c.at.x, c.at.y), l = simd_length(d); c.drift = l > 0.3 ? d / l * min(1.6, l) : .zero } else { kept.chase[n] = nil } }
            c.at.x += c.drift.x / 30; c.at.y += c.drift.y / 30; let q = SIMD2(c.at.x, c.at.y)
            guard c.left > 0, q.x < r.land.origin.x + Float(r.land.width) + c.size, q.x > r.land.origin.x - c.size - 1,
                  q.y < r.land.origin.y + Float(r.land.depth) + c.size, q.y > r.land.origin.y - c.size - 1 else { r.clouds[n] = nil; kept.chase[n] = nil; continue }
            r.clouds[n] = c; let beat = Int((r.steps &+ UInt64(n)) % 30); if beat % 6 == 0 { drop(c, q, r) }; if beat == 3 { reach(c, q, r) } } }
    /// Whoever is under it.
    private func reach(_ c: Cloud, _ p: SIMD2<Float>, _ r: Realm) { guard let e = Lore.find(.weather, c.kind) else { return }; var under: [BodyID] = []; r.people.near(p, c.size) { b in if !b.isIndoors, r.isAlive(b.id) { under.append(b.id) }; return under.count < 80 }
        for id in under { for x in e.rules { r.follow(x, Moment(me: id, other: nil, at: r.place(id), key: e.key)) } } }
    /// Where its drops land, five times a second.
    private func drop(_ c: Cloud, _ p: SIMD2<Float>, _ r: Realm) { let land = r.part(LandDomain.self), many = max(1, Int(c.size * c.size * ["raincloud": 1, "thundercloud": 0.6, "snowcloud": 0.7][c.kind, default: 0.12]))
        for _ in 0..<many { let a = r.dice.roll() * .pi * 2, l = c.size * r.dice.roll().squareRoot(); guard let i = r.land.index(p + SIMD2(cos(a), sin(a)) * l) else { continue }
            switch c.kind {
            case "raincloud", "thundercloud": land.rain(i, r)
            case "snowcloud": r.land.edit(i) { t in t.frost = UInt8(min(255, Int(t.frost) + 40)); if t.heat > -30 { t.heat = max(-30, t.heat - 4) }; if t.fire > 0 { t.fire = UInt8(max(0, Int(t.fire) - 60)) } }; if r.land[i].cover == .solder { land.cool(i, r) }
            case "seedcloud": seed(i, r, land)
            case "sootcloud": r.land.edit(i) { t in if t.taint < 120 { t.taint = min(120, t.taint + 5) }; if !t.isBuilt, t.char < 70 { t.char = min(70, t.char + 4) } }
            case "straycloud": r.land.edit(i) { $0.magic = UInt8(min(255, Int($0.magic) + 40)) }
            case "tempercloud": r.land.edit(i) { if $0.heat < 25 { $0.heat = min(25, $0.heat + 3) } }
            case "embercloud": if r.dice.roll() < 0.3 { land.ignite(i, r) }; r.land.edit(i) { if $0.heat < 45 { $0.heat = min(45, $0.heat + 8) } }
            case "etchcloud": if r.dice.roll() < 0.3 { land.pour(.etchant, i, 1, r) }
            case "soldercloud": if r.dice.roll() < 0.25 { land.pour(.solder, i, 2, r) }
            default: break } }
        if c.kind == "thundercloud", r.dice.roll() < 0.05 { let a = r.dice.roll() * .pi * 2; strike(p + SIMD2(cos(a), sin(a)) * c.size * r.dice.roll(), 1, r) } }
    /// Green things, and now and then somebody who eats them.
    private func seed(_ i: Int, _ r: Realm, _ land: LandDomain) { if r.land[i].isOpen { if r.land[i].growth == .none { land.sprout(i, r) } else if r.land[i].growth.isPlant { r.land.edit(i) { $0.stage = max($0.stage, UInt8(min(200, Int($0.stage) + 60))) } } }
        guard r.dice.roll() < 0.012, r.souls.count < r.land.tiles.count / 20 else { return }; let b = r.land[i].biome, isWet = r.land[i].isSwum
        let can = Lore.species.values.filter { s in (s.biomes.contains(b) || isWet && s.habitat == .water) && s.rank < 7 && (!s.isSapient || r.isLaw("sky.thoughts")) && !(Lore.find(.species, s.id)?.tags.contains(.monster) ?? true) }.sorted { $0.id < $1.id }
        if let s = r.dice.pick(can) { r.create(s.id, at: r.land.middle(i)) } }

    // MARK: Lightning
    /// `strength` 1: a storm's; 2: the god's; 3: a great one. Wakes and stills vents, lights what is dry, runs along water and brass.
    public func strike(_ p: SIMD2<Float>, _ strength: Float, _ r: Realm) { guard let i = r.land.index(p) else { return }; let land = r.part(LandDomain.self); flashes.append((p, r.time)); r.note("weather.lightning"); r.tell(Tiding(.struck, at: p, amount: strength))
        for j in r.land.under(p, Brush(radius: Int(strength) - 1)) { r.land.edit(j) { t in t.heat = Int8(min(100, Int(t.heat) + Int(26 * strength))); t.isTouched = true }; land.ignite(j, r) }
        // Where the current goes: tiles of water, brass and copper that touch.
        var hit: Set<Int> = [i], edge = [i]; while let j = edge.popLast(), hit.count < 40 { r.land.around(j) { k in let t = r.land[k]; if !hit.contains(k), t.isSwum || t.cover == .wallBrass || t.cover == .tracks || t.growth == .copper || (t.biome == .copperleaf && t.frost == 0 && r.dice.roll() < 0.3) { hit.insert(k); edge.append(k) } } }
        var struck: [BodyID] = []; r.people.near(p, 1 + strength * 0.4) { b in if !b.isIndoors, r.isAlive(b.id) { struck.append(b.id) }; return true }
        if hit.count > 1 { r.people.near(p, 7) { b in if !b.isIndoors, !struck.contains(b.id), r.isAlive(b.id), let j = r.land.index(SIMD2(b.place.x, b.place.y)), hit.contains(j) { struck.append(b.id) }; return struck.count < 40 } }
        if let e = Lore.find(.weather, "lightning") { for id in struck { r.tell(Tiding(.struck, id, at: r.place(id), amount: strength)); for x in e.rules { r.follow(x, Moment(me: id, other: nil, at: r.place(id), key: e.key)) }
            if let q = r.place(id), r.isAlive(id) { let d = q - p, l = max(0.2, simd_length(d)); r.people.launch(id, SIMD3(d.x / l * strength, d.y / l * strength, 1.5 * strength)) } } }
        land.flip(near: p, 1.5 + strength, r) }

    public func save(_ r: Realm) throws -> Data { try JSONEncoder().encode(kept) }
    public func load(_ d: Data, _ r: Realm) throws { kept = try JSONDecoder().decode(Kept.self, from: d); kept.chase = kept.chase.compactMapValues { r.reborn[$0] }; before = r.ages.left; flashes = [] }
}
