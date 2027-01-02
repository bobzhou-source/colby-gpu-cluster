import Foundation
import simd
import VoxelEngine
import WorldSim

/// Value snapshot: the pointer never calls back into the running crowd.
public struct SpawnGround: Sendable {
    public let land: Land, seed: UInt64
    private var bodies: [SIMD4<Float>] = []
    public init(land: Land, seed: UInt64 = 0) { self.land = land; self.seed = seed }
    public func places(_ species: String, at p: SIMD2<Float>, amount: Int, brush: Brush, seed: UInt64) -> [SIMD3<Float>] {
        var stroke = Stroke("hand.spawn." + species, at: p, brush: brush); stroke.amount = amount
        return SpawnPlan.make(species, stroke: stroke, on: self, seed: seed).compactMap { $0.failure == nil ? $0.place : nil }
    }
    public init(_ r: Realm) {
        land = r.land
        // Unchanged while time passes; a fresh coat for the next click.
        let made = (r.counts["spawned"] ?? 0) + (r.counts["stocked"] ?? 0)
        seed = made == 0 ? r.plan.seed : Dice.hash(r.plan.seed, UInt64(made))
        let world = r.people as? CrowdWorld
        bodies.reserveCapacity(r.souls.count)
        for row in 0..<r.people.rows {
            guard let b = r.people.being(row), !b.isIndoors, !b.isDead else { continue }
            let room = world?.bodyRoom(b) ?? BodyRoom(b.kind)
            bodies.append(SIMD4(b.place, room.radius))
        }
    }
    /// Match the brush's outdoor targets without looking up live bodies on the pointer thread.
    func people(under s: Stroke, tiles: [Int]) -> Int {
        if !s.chosen.isEmpty { return s.chosen.count }
        let footprint = tiles.count > 1 ? Set(tiles) : nil
        var count = 0
        for b in bodies {
            guard let i = land.index(SIMD2(b.x, b.y)) else { continue }
            if footprint?.contains(i) ?? (tiles.first == i) { count += 1 }
        }
        return count == 0 ? s.beings.count : count
    }
    static func root(_ g: Growth, _ t: Tile, _ i: Int, _ stage: UInt8) -> SIMD3<Float>? {
        let b = t.strain == .none ? t.biome : t.strain
        guard let shape = Picture.trunk(g, b, Int(Dice.hash(UInt64(i), 77) % 3)) else { return nil }
        let yaw = Picture.plantYaw(g, i)
        return Picture.orient(shape, yaw) * (Picture.plantScale(g, stage < 70 ? 0 : stage < 150 ? 1 : 2) / 36)
    }
    public func admits(_ g: Growth, at i: Int, stage: UInt8) -> Bool {
        let t = land[i]; guard !t.isBuilt, !t.isBarred else { return false }
        guard let foot = Self.root(g, t, i, stage) else { return true }
        guard Picture.furniture(t.cover, 0) == nil else { return false }
        let p = land.middle(i) + Picture.plantOffset(g, i), half = SIMD2(foot.x, foot.y)
        let top = Float(t.rise) * 0.25 + foot.z
        for b in bodies where b.z < top {
            let q = SIMD2(b.x, b.y)
            if all(simd_abs(q - p) .< half + b.w) { return false }
        }
        return true
    }
    public func isFree(_ low: SIMD2<Float>, _ high: SIMD2<Float>) -> Bool {
        let l = land
        guard all(low .> l.origin + 0.7), all(high .< l.origin + SIMD2(Float(l.width), Float(l.depth)) - 0.7),
              all(low .<= high), let a = l.index(low), let b = l.index(high) else { return false }
        var bottom = Float.infinity, top = -Float.infinity
        for y in a / l.width...b / l.width { for x in a % l.width...b % l.width {
            let i = y * l.width + x, t = l[i]
            guard !t.isBuilt, !t.isBarred, t.water <= 102 || t.isFrozen, Picture.furniture(t.cover, 0) == nil,
                  Self.root(t.growth, t, i, t.stage) == nil else { return false }
            bottom = min(bottom, Float(t.rise)); top = max(top, Float(t.rise))
        } }
        return top - bottom < 3.6
    }
    private func clear(_ q: SIMD2<Float>, radius: Float, flying: Float) -> Bool {
        let l = land, a = q - l.origin, reach = radius + 0.15
        let x0 = max(0, Int(a.x - reach)), x1 = min(l.width - 1, Int(a.x + reach))
        let y0 = max(0, Int(a.y - reach)), y1 = min(l.depth - 1, Int(a.y + reach))
        func touches(_ p: SIMD2<Float>, _ half: SIMD2<Float>) -> Bool {
            all(simd_abs(q - p) .< half + radius)
        }
        for y in y0...y1 { for x in x0...x1 {
            let i = y * l.width + x, t = l[i], m = l.middle(i)
            if t.isBuilt, touches(m, [0.5, 0.5]) { return false }
            if t.cover != .none {
                var links = 0
                if t.cover.isWall { l.around(i) { j in if l[j].cover.isWall { links |= abs(j - i) == 1 ? 1 : 4 } } }
                if let a = Picture.furniture(t.cover, links), a.z / 36 > flying, touches(m, SIMD2(a.x, a.y) / 36) { return false }
            }
            if t.growth != .none, let f = Self.root(t.growth, t, i, t.stage), f.z > flying,
               touches(m + Picture.plantOffset(t.growth, i), SIMD2(f.x, f.y)) { return false }
        } }
        return true
    }
    func spot(_ p: SIMD2<Float>, _ s: Species, _ room: BodyRoom, avoiding others: [SpawnPlan]) -> SIMD3<Float>? {
        let l = land, edge = max(0.7, room.radius), low = l.origin + edge, high = l.origin + SIMD2(Float(l.width), Float(l.depth)) - edge
        guard l.index(p) != nil, all(low .< high) else { return nil }
        let wet = s.habitat == .water, air = s.habitat == .air
        return BodyRoom.nearest(simd_clamp(p, low, high), within: wet ? 12 : 6) { q in
            guard all(q .>= low), all(q .<= high), let i = l.index(q) else { return nil }
            let t = l[i], depth: Float = t.hasPool && !t.isFrozen ? Float(t.water) * (0.75 / 255) : 0
            if s.habitat == .land && (depth > 0.3 || t.soil == .summit) || wet && depth <= 0.12 { return nil }
            guard clear(q, radius: room.radius, flying: air ? room.hover : 0) else { return nil }
            let z = Float(t.rise) * 0.25 + room.hover + (air ? depth : wet ? max(0, depth - 0.2) : 0)
            for b in bodies where abs(z - b.z) < max(0.5, room.height) {
                let d = room.radius + b.w
                if simd_distance_squared(q, SIMD2(b.x, b.y)) < d * d { return nil }
            }
            for b in others where b.failure == nil {
                if simd_distance_squared(q, SIMD2(b.place.x, b.place.y)) < 4 * room.radius * room.radius { return nil }
            }
            let cells = GroundCells(t, fresh: false) { dx, dy in
                guard let j = l.index(l.middle(i) + SIMD2(Float(dx), Float(dy))) else { return nil }
                let o = l[j]; return o.hasPool || o.isBarred ? nil : Int(o.rise)
            }
            let m = l.middle(i), floor = cells.heights[(q.x < m.x ? 0 : 1) + (q.y < m.y ? 0 : 2)]
            return floor + room.hover + (air ? depth : wet ? max(0, depth - 0.2) : 0)
        }
    }
}

/// The preview and the actual stroke use the same distribution, colours and facing.
public struct SpawnPlan: Sendable, Equatable {
    public let place: SIMD3<Float>, look: UInt16, yaw, size: Float, sex: Sex, failure: String?
    static func lifespan(_ species: String) -> Double {
        let e = Lore.find(.species, species)
        return max(1, Double((Stats.plain[.lifespan] + (e?.add[.lifespan] ?? 0)) * (e?.times[.lifespan] ?? 1)))
    }
    public static func make(_ species: String, stroke s: Stroke, on ground: SpawnGround, seed: UInt64,
                            starts: [SIMD2<Float>]? = nil) -> [Self] {
        guard let k = Lore.species[species] else { return [] }
        let count = s.value?["count"]?.number.map { Int($0.rounded()) }
        let n: Int
        if let starts { n = starts.count } else { switch s.power {
        case "hand.family": n = 2 + min(20, max(0, count ?? 3))
        case "hand.army": n = min(200, max(1, count ?? 12))
        case "hand.village", "hand.kingdom": n = min(200, max(2, count ?? (s.power == "hand.village" ? 12 : 24)))
        default: n = min(200, max(1, s.isFirst ? s.amount : s.amount / 10))
        } }
        let entry = Lore.find(.species, species)
        var add = entry?.add[.size] ?? 0, times = entry?.times[.size] ?? 1
        for trait in Set(k.traits + (s.value?["traits"]?.picks ?? [])).sorted() {
            let e = Lore.find(.trait, trait); add += e?.add[.size] ?? 0; times *= e?.times[.size] ?? 1
        }
        let size = Figures.stature(max(0, (Stats.plain[.size] + add) * times), species: species), adult = BodyRoom(k.kind, size: size)
        let age = s.value?["age"]?.number ?? -1
        let young = age >= 0 && age < lifespan(species) * 0.18 && k.birth != .made && k.birth != .none
        let egg = s.value?["egg"]?.isOn == true
        let centre = s.at, key = Dice.hash(seed, UInt64(centre.x.bitPattern) << 32 | UInt64(centre.y.bitPattern))
        let start = Float(key & 65535) * (.pi / 32768)
        let radius = max(Float(s.brush.radius), adult.radius * Float(n).squareRoot() * 1.12)
        var out: [Self] = []; out.reserveCapacity(n)
        for j in 0..<n {
            let bits = Dice.hash(key, UInt64(j)), yaw = Float(bits & 65535) * (.pi / 32768)
            let child = young || s.power == "hand.family" && j >= 2 && k.birth != .made && k.birth != .none
            let stage: Figures.Stage = egg ? .egg : child ? .young : .grown
            let scale = FiguresPeoples.dresses(k.kind) || Figures.hasYoung(k.kind) || stage == .grown ? size : Figures.stature(size * 0.55, species: species)
            let roomSize = stage != .grown && FiguresPeoples.dresses(k.kind) ? scale * 0.75 : scale
            let room = roomSize == size ? adult : BodyRoom(k.kind, size: roomSize)
            var look = Figures.look(UInt16(truncatingIfNeeded: bits >> 16), k.kind, stage)
            if let x = s.value?["look"]?.number, x >= 0 { look = look & 0xff00 | UInt16(x.rounded().truncatingRemainder(dividingBy: 256)) }
            let sex: Sex
            if k.birth != .live && k.birth != .eggs { sex = .none }
            else if s.power == "hand.family" && j < 2 { sex = j == 0 ? .female : .male }
            else if s.value?["sex"]?.pick == "female" { sex = .female }
            else if s.value?["sex"]?.pick == "male" { sex = .male }
            else { sex = bits >> 63 == 0 ? .female : .male }
            if FiguresPeoples.dresses(k.kind) {
                let wear = Figures.plainWear(sex, stage == .grown, look)
                look = UInt16(wear.byte) << 8 | look & 0xff
            }
            var p = centre
            if let starts { p = starts[j] } else if n > 1 {
                let a = start + Float(j) * 2.3999632, u = SIMD2(cos(a), sin(a))
                var r = radius * ((Float(j) + 0.5) / Float(n)).squareRoot()
                switch s.brush.shape {
                case .square: r /= max(abs(u.x), abs(u.y))
                case .diamond: r /= abs(u.x) + abs(u.y)
                case .spray: r *= 0.75 + Float(bits >> 48) / 262140
                case .round: break
                }
                p += u * r
            }
            let place = ground.spot(p, k, room, avoiding: out)
            out.append(Self(place: place ?? SIMD3(p, 0), look: look, yaw: yaw, size: scale, sex: sex,
                            failure: place != nil ? nil : k.habitat == .water ? "No water nearby." : "No room nearby."))
        }
        return out
    }
}
// Bringing somebody into the world: one kind at a click, made to measure, or a whole family, army, village or kingdom at once.
// A set-up is `Value.fields`; its keys are the names of the controls in `setUp`.

extension HandDomain {
    static let everybody: [Species] = Lore.species.values.sorted { ($0.kind.rawValue, $0.id) < ($1.kind.rawValue, $1.id) }
    static func isBoat(_ s: Species) -> Bool { [.boat, .fishingBoat, .tradeBoat, .ferryBoat].contains(s.kind) }
    static let spawnPowers: [Power] = everybody.map { s in let e = Lore.find(.species, s.id), t = e?.tags ?? []
        let group = isBoat(s) ? "Boats" : t.contains(.giant) ? "Giants" : s.isSapient ? "Peoples" : t.contains(.undead) ? "Undead" : t.contains(.monster) || t.contains(.spirit) ? "Monsters" : t.contains(.insect) ? "Small things" : t.contains(.person) ? "Characters" : t.contains(.machine) || t.contains(.mechanical) ? "Machines" : s.habitat == .water ? "Water animals" : "Animals"
        return Power("hand.spawn.\(s.id)", s.isSapient ? .peoples : .life, group, e?.name ?? s.id, e?.line ?? "", .brush, icon: e?.icon.count == 8 ? e!.icon : []) }
    static let madePowers: [Power] = [
        Power("hand.made", .life, "Made to measure", "Made to measure", "Set somebody up in every detail, then put them down.", .basket),
        Power("hand.kept", .life, "Made to measure", "Kept set-up", "Puts down the set-up chosen on the world's page.", .brush),
        Power("hand.family", .peoples, "Whole groups", "Family", "Two parents, their children, one opinion each.", .basket),
        Power("hand.army", .peoples, "Whole groups", "Army", "A captain and everybody who does as he says.", .basket),
        Power("hand.village", .peoples, "Whole groups", "Village", "A dozen people who already know whose turn it is.", .basket),
        Power("hand.kingdom", .peoples, "Whole groups", "Kingdom", "A capital, a crown and a guard to keep both.", .basket)]
    static func name(_ s: Species) -> String { Words.species(s.id) }
    static func choices(_ k: Entry.Kind) -> [(id: String, name: String)] { Lore.all(k).map { ($0.id, $0.name) }.sorted { $0.name < $1.name } }
    static let peoples = everybody.filter(\.isSapient)

    /// The window before the first stroke. `now`: what was entered so far.
    public static func setUp(_ power: String, _ now: Value?) -> Page? {
        func text(_ k: String, _ label: String, _ was: String = "") -> Page.Line { .init(label, power: k, control: .text(now?[k]?.text ?? was)) }
        func number(_ k: String, _ label: String, _ was: Double, _ range: ClosedRange<Double>) -> Page.Line {
            var value = now?[k]?.number ?? was
            if k == "look", value > 255 { value = value.truncatingRemainder(dividingBy: 256) }
            return .init(label, power: k, control: .number(value, min(range.lowerBound, value)...max(range.upperBound, value)))
        }
        func one(_ k: String, _ label: String, _ all: [(id: String, name: String)], _ was: String) -> Page.Line { .init(label, power: k, control: .choice(all, now: [now?[k]?.pick ?? was], many: false)) }
        func many(_ k: String, _ label: String, _ all: [(id: String, name: String)]) -> Page.Line { .init(label, power: k, control: .choice(all, now: now?[k]?.picks ?? [], many: true)) }
        func kinds(_ a: [Species]) -> [(id: String, name: String)] { a.map { ($0.id, name($0)) }.sorted { $0.1 < $1.1 } }
        let gear = choices(.item), stuff = [("", "Usual")] + choices(.material)
        switch power {
        case "hand.made": return Page(nil, "Made to measure", "Everything left alone comes as it usually does.", [
            Page.Section("Who", [one("species", "Kind", kinds(everybody), "human"), text("name", "Name"), one("sex", "Sex", [("", "Either"), ("female", "Female"), ("male", "Male")], ""), number("age", "Age in years", -1, -1...1000), number("look", "Looks", -1, -1...255), number("level", "Level", 1, 1...200), number("money", "Money", 0, 0...1_000_000), number("mood", "Mood", 0, -1...1), .init("Favourite", power: "favourite", control: .toggle(now?["favourite"]?.isOn ?? false)), .init("An egg", power: "egg", control: .toggle(now?["egg"]?.isOn ?? false))]),
            Page.Section("Traits", [many("traits", "Traits", choices(.trait))]), Page.Section("Statuses", [many("statuses", "Under", choices(.status))]), Page.Section("Gear", [many("items", "Wears", gear), one("material", "Made of", stuff, "")]), Page.Section("Magic", [many("spells", "Knows", choices(.spell))]), Page.Section("Belongs", [text("village", "Village, by name"), many("offices", "Is", [("king", "King"), ("leader", "Village leader")])])])
        case "hand.family": return Page(nil, "Family", "", [Page.Section("Who", [one("species", "Kind", kinds(everybody.filter { $0.birth == .live || $0.birth == .eggs }), "human"), text("name", "Family name"), number("count", "Children", 3, 0...20)])])
        case "hand.army": return Page(nil, "Army", "", [Page.Section("Who", [one("species", "Kind", kinds(peoples), "human"), text("name", "Name"), number("count", "Soldiers", 12, 1...200), many("items", "Each carries", gear), one("material", "Made of", stuff, "")])])
        case "hand.village", "hand.kingdom": return Page(nil, power == "hand.village" ? "Village" : "Kingdom", "", [Page.Section("Who", [one("species", "People", kinds(peoples), "human"), text("name", "Name"), number("count", "Inhabitants", power == "hand.village" ? 12 : 24, 2...200)])])
        case "hand.traits": return Page(nil, "Basket of traits", "Tip it over anybody.", [Page.Section("In it", [many("give", "Give", choices(.trait)), many("take", "Take away", choices(.trait))])])
        case "hand.statuses": return Page(nil, "Basket of statuses", "Tip it over anybody.", [Page.Section("In it", [many("give", "Give", choices(.status)), many("take", "Cure", choices(.status)), number("years", "Lasting, in months", 6, 1...1200)])])
        case "hand.items": return Page(nil, "Basket of gear", "Tip it over anybody, or over the bare ground.", [Page.Section("In it", [many("give", "Give", gear), one("material", "Made of", stuff, "")])])
        case "hand.turn": return Page(nil, "Change of kind", "Same person, other feet.", [Page.Section("Into", [one("species", "Kind", kinds(everybody), "wolf"), number("months", "Months, 0 for good", 0, 0...1200)])])
        case "hand.groups": return Page(nil, "New papers", "Whoever is under it belongs elsewhere from now on.", [Page.Section("Into", [one("kind", "What", GroupKind.belonging.map { ("\($0)", Words.title("\($0)")) }, "village"), text("name", "Its name; empty: none")])])
        default: return nil } }
    /// What a being would be entered as: to keep somebody as a set-up.
    func mould(of id: BodyID, _ r: Realm) -> Value? { guard let x = r.souls[id] else { return nil }; let kinds = x.items.sorted { $0.key.rawValue < $1.key.rawValue }.compactMap { r.items[$0.value] }
        var f: [String: Value] = ["species": .text(x.species), "name": .text(x.name), "sex": .text(x.sex == .none ? "" : "\(x.sex)"), "age": .number((r.years - x.born).rounded()), "look": .number(Double((r.people.being(id)?.look ?? 0) & 0xff)), "level": .number(Double(x.level)), "money": .number(Double(x.money)), "mood": .number(Double(x.mood)), "traits": .list(x.traits.sorted()), "statuses": .list(x.statuses.filter { $0.value > 1e9 }.keys.sorted()), "items": .list(kinds.map(\.kind)), "material": .text(kinds.first?.material ?? ""), "spells": .list(x.spells.sorted()), "favourite": .switched(x.isFavourite)]
        if let v = r.groups[x[.village]] { f["village"] = .text(v.name) }; if x.office == "king" || x.office == "leader" { f["offices"] = .list([x.office]) }; return .fields(f) }

    // MARK: Putting down
    /// With its line of descent: near its like it joins theirs, elsewhere it begins a new one.
    @discardableResult func bring(_ species: String, at p: SIMD2<Float>, _ v: Value? = nil, _ r: Realm, parents: (BodyID, BodyID)? = nil, arrival: SpawnPlan? = nil) -> BodyID? { guard let k = Lore.species[species] else { return nil }; let was = r.placing; r.placing = true; defer { r.placing = was }; let life = r.lifespan(species), age = v?["age"]?.number.flatMap { $0 < 0 ? nil : $0 }
        let old = age ?? (parents != nil ? Double(r.dice.roll()) * life * 0.15 : life * (0.22 + 0.2 * Double(r.dice.roll()))), kin = r.makeNear(species, p)
        guard let id = r.create(species, at: p, arrival: arrival, shape: { s in s.born = r.years - old; s.isGrown = old >= life * 0.18 || k.birth == .none || k.birth == .made; if let x = v?["sex"]?.pick, s.sex != .none { if x == "female" { s.sex = .female } else if x == "male" { s.sex = .male } }
            if let n = v?["name"]?.text, !n.isEmpty { s.name = String(n.prefix(30)); s.isTouched = true }; if let t = v?["traits"]?.picks { s.traits.formUnion(t.filter { Lore.find(.trait, $0) != nil }) }; if let t = v?["spells"]?.picks { s.spells.formUnion(t) }
            if let x = v?["level"]?.number { s.level = max(1, Int(x.rounded())) }; if let x = v?["money"]?.number { s.money = max(0, Int(x.rounded())) }; if let x = v?["mood"]?.number { s.mood = max(-1, min(1, Float(x))) }; s.isFavourite = v?["favourite"]?.isOn ?? false; if v?["egg"]?.isOn == true { s.isEgg = true; s.isGrown = false; s.born = r.years }
            if let (a, b) = parents { (s.mother, s.father) = (a, b); s.generation = (r.souls[a]?.generation ?? 0) + 1 } }) else { return nil }
        // A set of traits may hold two that exclude each other: the later one wins, as on a page.
        if let t = v?["traits"]?.picks { for x in t { r.lose(id, x); r.gain(id, x) } }
        if let x = v?["look"]?.number, x >= 0, let b = r.people.being(id) { r.people.turn(id, into: k.kind, look: (b.look & 0xff00) | UInt16(x.rounded().truncatingRemainder(dividingBy: 256))) }
        if r.souls[id]![.make] == 0, k.birth != .none { let m = kin ?? r.found(.make, "\(Words.species(species)) of \(r.christen(.make, by: id))", by: nil) { $0.make = Make(species: species, diet: k.diet); $0.middle = p }; r.join(id, .make, m) }
        if r.souls[id]!.name.isEmpty { r.souls[id]!.name = k.isSapient ? r.christen(.make, by: id) : "" }
        for x in v?["statuses"]?.picks ?? [] { r.afflict(id, x, for: 0) }; let stuff = v?["material"]?.pick ?? ""; for x in v?["items"]?.picks ?? [] { equip(id, x, stuff, r) }
        if let n = v?["village"]?.text, !n.isEmpty, let g = r.groups.values.filter({ $0.kind == .village && $0.ended == nil && $0.name.caseInsensitiveCompare(n) == .orderedSame }).min(by: { $0.id < $1.id }) { settle(id, .village, g.id, r) }
        // Without a place to rule, the land it stands on may have one.
        lacking = ""; if let all = v?["offices"]?.picks, !all.isEmpty { if r.souls[id]![.village] == 0 { let g = r.owner(at: p); if r.groups[g]?.kind == .village, r.groups[g]?.ended == nil { settle(id, .village, g, r) } }
            for o in all.sorted() where r.souls[id]!.office != o { let why = enthrone(id, o, r); if r.souls[id]!.office != o, lacking.isEmpty { lacking = why ?? "" } } }
        if v == nil { r.afflict(id, "newcomer", for: 60) }; return id }
    func equip(_ id: BodyID, _ item: String, _ stuff: String, _ r: Realm) { make(item, stuff, .being(id), r) }
    /// Copper unless the god or the thing itself says otherwise.
    @discardableResult func make(_ item: String, _ stuff: String, _ to: Item.Holder, _ r: Realm) -> Ref? { guard let e = Lore.find(.item, item) else { return nil }; guard let m = [stuff, "copper"].first(where: { !$0.isEmpty && Things.isMade(e, of: $0) }) ?? Lore.all(.material).map(\.id).sorted().first(where: { Things.isMade(e, of: $0) }) else { return nil }; return r.part(GiftsDomain.self).forge(item, of: m, for: to, r) }
    private func arrive(_ species: String, _ plan: SpawnPlan, _ v: Value?, _ r: Realm, parents: (BodyID, BodyID)? = nil) -> BodyID? {
        guard plan.failure == nil, let id = bring(species, at: SIMD2(plan.place.x, plan.place.y), v, r, parents: parents, arrival: plan) else { return nil }
        _ = r.build(id)
        return id
    }
    func spawn(_ species: String, _ s: Stroke, _ r: Realm, _ v: Value? = nil) -> String? { guard Lore.species[species] != nil else { return "Nobody knows this kind." }
        // A trail is thinner than the first handful.
        var stroke = s; if let v { stroke.value = v }
        let ground = SpawnGround(r), plan = SpawnPlan.make(species, stroke: stroke, on: ground, seed: ground.seed)
        let made = plan.compactMap { arrive(species, $0, v, r) }; r.counts["spawned", default: 0] += made.count
        if made.isEmpty { return "\(Words.species(species)) cannot stand here." }; if !lacking.isEmpty { return lacking }; return s.isFirst ? made.count == 1 ? "\(Words.species(species)): \(r.groups[r.souls[made[0]]![.make]]?.name ?? "one of a kind")." : "\(made.count) arrive." : nil }
    /// A wandering relative is not a reason to point across the map.
    public func foretell(_ s: Stroke, _ r: Realm) -> String? { let part = s.power.split(separator: ".").map(String.init); guard part.first == "hand", part.count > 1 else { return nil }
        let kind: String? = switch part[1] { case "spawn": part.count > 2 ? part[2] : nil; case "made", "family", "army", "village", "kingdom": s.value?["species"]?.pick ?? "human"; case "kept": keptNow?.value["species"]?.pick; default: nil }
        if let kind, let k = Lore.species[kind] { guard r.people.footing(near: s.at) != nil || k.habitat != .land && r.land.index(s.at).map({ r.land[$0].soil.isSea }) == true else { return "\(Words.species(kind)) cannot stand here." }
            guard k.birth != .none else { return "One of a kind, wherever it stands." }
            if let m = r.makeNear(kind, s.at), let g = r.groups[m] {
                return simd_distance_squared(g.middle, s.at) <= 36 ? "Joins \(g.name)." : nil
            }
            return "Begins a new line of \(Words.species(kind))." }
        let n = { self.meant(s, r).count }
        switch part[1] { case "magnet", "pack": let k = loose(s, r).count; return k == 0 ? "Nothing loose here." : "\(k) to pick up."
        case "clone", "erase", "kill", "heal", "revive", "traits", "statuses", "turn", "groups", "home", "favourite": let k = n() + (part[1] == "revive" ? r.part(GoreDomain.self).fresh(s, r).count : 0); return k == 0 ? "Nobody here." : k == 1 ? "One is meant." : "\(k) are meant."
        case "unpack": return basket.isEmpty ? "The basket is empty." : "\(basket[0].name(r)) comes out first."; case "stamp": return cut == nil ? "Copy some land first." : "Lays \(cut!.tiles.count) tiles down."
        case "send": return r.people.footing(near: s.at) == nil ? "Nobody can stand there." : nil; default: return nil } }

    // MARK: Whole groups
    func raise(_ what: String, _ s: Stroke, _ r: Realm) -> String? { let v = s.value, species = v?["species"]?.pick ?? "human", called = v?["name"]?.text ?? ""; guard Lore.species[species] != nil else { return "Nobody knows this kind." }
        guard r.people.footing(near: s.at) != nil else { return "Nobody can stand here." }
        let ground = SpawnGround(r), plan = SpawnPlan.make(species, stroke: s, on: ground, seed: ground.seed)
        let before = r.souls.count
        defer { r.counts["spawned", default: 0] += max(0, r.souls.count - before) }
        func crowd() -> [BodyID] { plan.compactMap { arrive(species, $0, nil, r) } }
        switch what {
        case "family": guard plan.count >= 2, plan[1].failure == nil, let a = arrive(species, plan[0], .fields(["sex": .text("female")]), r), let b = arrive(species, plan[1], .fields(["sex": .text("male")]), r) else { return "There is no room here." }
            let g = r.found(.family, called.isEmpty ? r.christen(.family, by: a) : called, by: a); r.souls[a]!.lover = b; r.souls[b]!.lover = a; r.feel(a, for: b, 0.8); r.feel(b, for: a, 0.8); var all = [a, b]
            for p in plan.dropFirst(2) { if let c = arrive(species, p, nil, r, parents: (a, b)) { all.append(c); r.souls[a]!.children += 1; r.souls[b]!.children += 1; r.feel(a, for: c, 0.7); r.feel(c, for: a, 0.7); r.feel(b, for: c, 0.7) } }
            for id in all { r.join(id, .family, g) }; return "The family \(r.groups[g]!.name) moves in."
        case "army": let all = crowd(); guard !all.isEmpty else { return "There is no room here." }; let own = r.owner(at: s.at)
            // Soldiers without a village to come home to go their own ways: in the wild they pitch one.
            let home = r.groups[own]?.kind == .village ? own : settleHere(all, at: s.at, "", r); guard home != 0 else { return "\(all.count) arrive, but an army needs a village and none can stand here." }; let king = r.groups[home]!.parent, c = all.first { r.souls[$0]!.office.isEmpty } ?? all[0]
            let g = r.found(.army, called.isEmpty ? "\(Words.species(species)) company" : called, by: c) { $0.parent = king; $0.seat = home }; r.souls[c]!.office = "captain"; let gear = v?["items"]?.picks ?? ["sword"], stuff = v?["material"]?.pick ?? ""
            for id in all { settle(id, .army, g, r); for x in gear { equip(id, x, stuff, r) }; r.renew(id) }
            return "\(r.groups[g]!.name): \(all.count) strong, in the service of \(r.groups[king]?.name ?? r.groups[home]!.name)."
        default: let all = crowd(); guard let first = all.first else { return "There is no room here." }
            let g = settleHere(all, at: s.at, called, r); guard g != 0 else { return "A village cannot stand here." }
            guard what == "kingdom" else { return "\(r.groups[g]!.name) is founded." }
            var k = r.groups[g]!.parent; if k == 0 { let st = r.part(StatesDomain.self); _ = st.found(.kingdom, by: first, r); k = r.groups[g]!.parent }; guard k != 0 else { return "\(r.groups[g]!.name) is founded, but it will not have a king." }
            if !called.isEmpty { r.heed(.group(k)); r.groups[k]!.name = called }; if r.groups[k]!.leader == nil { enthrone(first, "king", r) }
            for id in all.suffix(all.count / 4) { equip(id, "sword", "", r) }; return "\(r.groups[k]!.name) begins, with \(all.count) people and a crown." } }
    /// A village of these people here; 0 if it cannot be.
    func settleHere(_ ids: [BodyID], at p: SIMD2<Float>, _ called: String, _ r: Realm) -> Ref { var s = Stroke("towns.found", at: p); s.chosen = ids; s.from = ids.first.map(Subject.being); _ = r.ask(s); let g: Ref = ids.compactMap { r.souls[$0]?[.village] }.first { $0 != 0 } ?? 0; guard g != 0 else { return 0 }
        for id in ids where r.souls[id]?[.village] != g { settle(id, .village, g, r) }; if !called.isEmpty { r.heed(.group(g)); r.groups[g]!.name = called }; return g }

    /// Another just like it, a stranger to its home, its crown and its love. The original counts as its parent.
    func double(_ id: BodyID, at p: SIMD2<Float>, _ r: Realm) -> BodyID? { let was = r.placing; r.placing = true; defer { r.placing = was }; guard let x = r.souls[id], let b = r.people.being(id), let n = r.create(x.species, at: p, shape: { s in s = x; s.isFounder = nil; s.groups = .zero; s.items = [:]; s.lover = nil; s.job = ""; s.office = ""; s.home = 0; s.urge = ""; s.task = ""; s.nearly = []; s.rests = [:]; s.memories = x.memories; s.mother = id; s.father = nil; s.children = 0; s.kills = 0; s.isTouched = true
            s.bond = nil; s.murders = nil; s.trialCase = nil; s.levied = nil; s.tableYear = nil
            for k in ["possessed", "carried", "ordered", "follower"] { s.statuses[k] = nil } }) else { return nil }
        r.people.turn(n, into: b.kind, look: b.look); for k in [GroupKind.make, .clan, .family, .culture, .religion, .language] where x[k] != 0 { r.join(n, k, x[k]) }
        for i in x.items.values.sorted() { guard var c = r.items[i] else { continue }; c.id = r.ref(); c.holder = .ground(0); c.past = []; c.isFavourite = false; r.items[c.id] = c; r.give(c.id, to: n) }
        for q in Part.allCases where x.lost & q.mark != 0 { r.people.sever(n, q, velocity: .zero) }; if b.health < 1, b.health > 0 { r.people.hurt(n, 1 - b.health, push: .zero, cause: .hand) }; r.cheer(n, -0.05, "There is another one of me."); r.cheer(id, 0.02, "Somebody finally understands me."); return n }
}
extension GroupKind { /// Those that people are in, as opposed to wars, plots and books.
    static let belonging: [GroupKind] = [.village, .kingdom, .clan, .family, .culture, .religion, .language, .army, .make] }
extension Realm { /// Years a kind usually lives, before traits and genes.
    func lifespan(_ species: String) -> Double { SpawnPlan.lifespan(species) } }
