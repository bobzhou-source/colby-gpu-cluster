import Foundation
import simd
import VoxelEngine
import WorldSim

/// A power describes an action, not a cursor. In particular, many baskets and brushes act on a being.
public enum AimStyle: String, Sendable, CaseIterable { case none, ghost, person, paint, impact, pair }
public extension Power {
    var aim: AimStyle {
        switch use { case .instant, .toggle: return .none; case .pair: return .pair; case .sling, .hold: return .impact; default: break }
        switch id {
        case "hand.made", "hand.kept", "hand.army", "hand.village", "hand.kingdom", "hand.family", "hand.unpack", "hand.stamp", "land.stamp",
             "ruin.tangle", "ruin.slumber", "ruin.gourd", "ruin.foundry", "ruin.backup", "ruin.egg", "ruin.harp", "ruin.mould", "ruin.screen": return .ghost
        case "hand.copy", "land.copy", "gore.blood", "gore.wash", "states.paint", "states.scissors": return .paint
        case "gifts.rain", "land.gliderUp", "land.gliderDown", "hand.magnet", "hand.pack": return .paint
        case "hand.send", "hand.gather", "gifts.drop", "horror.reveal", "sky.lightning", "sky.great": return .impact
        case "gore.limb", "gore.brass", "gore.mend", "states.crown", "states.scheme", "states.hush", "life.rise": return .person
        default: break
        }
        if id == "life.stock" { return .ghost }
        if id.hasPrefix("land.plot.") { return .paint }
        if id.hasPrefix("hand.spawn.") || id.hasPrefix("towns.raise.") || id.hasPrefix("life.place.") || id.hasPrefix("land.plant.") || id.hasPrefix("land.vent") { return .ghost }
        if id.hasPrefix("hand.") || id.hasPrefix("gifts.") || id.hasPrefix("horror.") || id.hasPrefix("states.dust.") { return .person }
        if id.hasPrefix("ruin."), Bomb.all[String(id.dropFirst(5))] != nil { return .impact }
        return use == .brush ? .paint : .impact
    }
    func requiresPerson(second: Bool) -> Bool {
        if aim == .person || id == "hand.flick" { return true }
        if id == "hand.join" || id == "gifts.cast" { return !second }
        return use == .pair && id.hasPrefix("hand.")
    }
}

extension Stroke {
    // A spray must not be rerolled between mouse movement and the step that applies it.
    var salt: UInt64 { Dice.hash(UInt64(floor(at.x).bitPattern), UInt64(floor(at.y).bitPattern)) }
    func planting(_ g: Growth, on ground: SpawnGround, seed: UInt64) -> (UInt8, [Int]) {
        let stage: UInt8 = g == .tree || g == .wheat ? 100 : g.isPlant ? 200 : Tile.fullOre
        let land = ground.land, chance: UInt64 = g.isOre || g == .bones ? 15 : g == .tree ? 30 : 50
        let indices = land.under(at, brush, salt: salt).filter { i in
            let t = land[i]
            return t.isOpen && t.soil.isFertile && (brush.radius == 0 || Dice.hash(UInt64(i), seed ^ salt) % 100 < chance) && ground.admits(g, at: i, stage: stage)
        }
        return (stage, indices)
    }
    func glider(_ land: Land, seed: UInt64) -> [Int] {
        let turn = Dice.hash(seed, salt) & 3
        return [SIMD2<Float>(1,0), [0,-1], [-1,1], [0,1], [1,1]].compactMap { offset in
            var q = offset
            for _ in 0..<turn { q = [-q.y, q.x] }
            guard let i = land.index(at + q), !land[i].isBuilt else { return nil }
            return i
        }
    }
    var marbleVelocity: SIMD3<Float>? {
        let l = simd_length(pull)
        return l > 0.3 ? SIMD3(pull / l * min(12, l * 2), 3) : nil
    }
    func cluster(seed: UInt64, _ visit: (SIMD2<Float>) -> Void) {
        var dice = Dice(seed: salt ^ seed)
        for k in 0..<min(40, max(amount, 1 + max(0, brush.radius - 2) / 2)) {
            let a = dice.roll() * 6.28
            visit(k == 0 ? at : at + SIMD2(cos(a), sin(a)) * Float(brush.radius) * dice.roll())
        }
    }
    /// What `life.stock` would bring, so that the pointer shows the kinds that actually arrive.
    func stocking(on ground: SpawnGround) -> (Creature, [SpawnPlan])? {
        let land = ground.land, seed = ground.seed
        guard let i = land.index(at), let all = Creature.wild[land[i].biome] else { return nil }
        let here = all.compactMap { Creature.of[$0] }.filter { LifeDomain.fits($0.s.habitat, land[i]) }
        var dice = Dice(seed: Dice.hash(seed, salt))
        guard let c = dice.pick(here) else { return nil }
        let places = (0..<(c.s.isHerd ? 5 : 2)).map { _ -> SIMD2<Float> in
            let a = dice.roll() * 6.28, q = at + SIMD2(cos(a), sin(a)) * 1.5 * dice.roll()
            return land.index(q).map { LifeDomain.fits(c.s.habitat, land[$0]) } == true ? q : at
        }
        return (c, SpawnPlan.make(c.s.id, stroke: self, on: ground, seed: seed, starts: places))
    }
    func unpacking(_ land: Land, count: Int, seed: UInt64) -> [SIMD2<Float>] {
        let spots = land.under(at, brush); var dice = Dice(seed: seed ^ salt)
        return (0..<min(count, max(1, amount))).map { _ in spots.isEmpty || amount == 1 ? at : land.middle(dice.pick(spots)!) }
    }
    func site(in land: Land, here: Int, size: SIMD2<Int>, shore: Bool, fits: (Int, Int?) -> Bool) -> Int? {
        let w = land.width
        for (dx, dy) in [(0, 0), (-1, 0), (0, -1), (-1, -1), (-2, -1), (1, 0), (0, 1)] {
            let x = here % w + dx - (size.x - 1) / 2, y = here / w + dy - (size.y - 1) / 2
            guard x >= 0, x + size.x <= w, y >= 0, y + size.y <= land.depth else { continue }
            let c = y * w + x
            var side: Int?
            if shore {
                if x + size.x < w && (0..<size.y).allSatisfy({ land[c + size.x + $0 * w].soil.isSea }) { side = 0 }
                else if y + size.y < land.depth && (0..<size.x).allSatisfy({ land[c + size.y * w + $0].soil.isSea }) { side = 1 }
                else if x > 0 && (0..<size.y).allSatisfy({ land[c - 1 + $0 * w].soil.isSea }) { side = 2 }
                else if y > 0 && (0..<size.x).allSatisfy({ land[c - w + $0].soil.isSea }) { side = 3 }
                else { continue }
            }
            if fits(c, side) { return c }
        }
        return nil
    }
}

/// A small value description. The boxes are made only on a sprite cache miss, not on every motion.
public struct Ghost: Sendable {
    public var place: SIMD3<Float>, yaw: Float = 0, size: Float = 1, failure: String? = nil
    public var kind: BodyKind?, look: UInt16 = 0
    public var giant: String?
    var house: Houses.Look?, plant: Picture.Plant?, art: (any PlaceArt)?
    public var key: String {
        if let giant { return "giant.\(giant)" }
        if let h = house { return "\(h.kind).\(h.tier).\(h.people).\(h.w).\(h.d).\(h.stage).\(h.wear).\(h.seed).\(h.extra)" }
        if let p = plant { return "plant.\(p.growth).\(p.biome).\(p.variant).\(p.stage).\(p.condition)" }
        return "\(kind?.rawValue ?? 0).\(look)"
    }
    public func boxes() -> [Box] {
        if let house { return Houses.model(house, art: art, lit: false).boxes }
        if let plant { return plant.model(art: art).boxes }
        return []
    }
    public static func clothes(_ k: BodyKind, look: UInt16) -> [SceneChange] { FiguresPeoples.define(k, look: look) }
}

public struct Footprint: Sendable {
    public var ghosts: [Ghost] = [], number = 0, why: String?
    public var cells: [(Int, UInt32)] = [], impacts: [(SIMD3<Float>, Float)] = []
    public init() {}
    mutating func add(_ g: Ghost) {
        if ghosts.count < 12 { ghosts.append(g) }
        if let failure = g.failure { why = failure } else { number += 1 }
    }
}

/// Read-only simulation-side snapshot. No Realm, queue hop, or live population access during a pointer event.
public struct AimWorld: Sendable {
    let ground: SpawnGround, seed: UInt64
    var freePlaces = Int.max
    public var land: Land { ground.land }
    var next: Ref = 1, towns: [(Ref, SIMD2<Float>, Double)] = []
    /// The same names and identities for pointing, the wheel and eyedropper. Reused between publications.
    public struct Face: Sendable {
        public let id: BodyID, name, species: String, place: SIMD3<Float>
        public let dead, indoors, resists, favourite, danger: Bool
        fileprivate let clingingSlots: UInt8?
        public let kind: BodyKind, look: UInt16, health: Float, village: Ref
        public var giant: Bool { LifeDomain.giants.contains(species) }
    }
    public struct Site: Sendable {
        public let id: Ref, kind, name: String, low, high: SIMD2<Float>
        public let needsRepair, canImprove, occupied, town: Bool
        public let fireBlock: String?
        public var middle: SIMD2<Float> { (low + high) / 2 }
    }
    struct Directory: Sendable {
        var people: [Int: Face] = [:], sites: [Ref: Site] = [:]
        var groups: [Ref: (name: String, kind: GroupKind, middle: SIMD2<Float>)] = [:]
        var villages: [Ref: (String, SIMD2<Float>, Ref, Int)] = [:]
        var items: [Ref: (String, Float, Item.Holder, Bool, Item.Slot)] = [:]
        var favourites: [Subject] = []
        init() {}
        init(_ r: Realm) {
            people.reserveCapacity(r.souls.count)
            for (id, s) in r.souls {
                guard let b = r.people.being(id) else { continue }
                let dead = b.isDead || !r.isAlive(id)
                let danger = s.isFavourite && !dead && (b.health < 0.5 || s.statuses["burning"] != nil || s.statuses["bleeding"] != nil || s.statuses["starving"] != nil)
                let resists = s.traits.contains("strongminded") || (r.builds[id]?.stats[.will] ?? Lore.find(.species, s.species)?.add[.will] ?? 0) >= 10
                let blocked = dead || r.items.isEmpty ? nil : GiftsDomain.clingingSlots(id, s, r)
                people[Int(id.index)] = Face(id: id, name: s.displayName, species: s.species, place: b.place, dead: dead, indoors: b.isIndoors, resists: resists, favourite: s.isFavourite, danger: danger, clingingSlots: blocked, kind: b.kind, look: b.look, health: b.health, village: s[.village])
            }
            favourites = people.values.filter(\.favourite).map(\.id).sorted().map(Subject.being)
            let t = r.part(TownsDomain.self)
            for (id, x) in r.structures {
                let town = t.isMine(x) || t.boats[id] != nil
                let name = x.name.isEmpty ? Lore.find(.building, x.kind)?.name ?? Lore.find(.landmark, x.kind)?.name ?? Words.title(x.kind) : x.name
                let fire: String?
                if x.fire > 0 { fire = "Already on fire" }
                else if x.health <= 0 { fire = "Already a ruin" }
                else if town && !r.isLaw("towns.fires") { fire = "Fires are off" }
                else if town && t.protectedRoof(x, r) { fire = "Protected roof" }
                else if town && !t.isBurnable(x) { fire = "Stone roof" }
                else { fire = nil }
                let better = x.health <= 0 && town || x.done >= 1 && x.tier + 1 < (Blueprint.all[x.kind]?.tiers.count ?? 0)
                sites[id] = Site(id: id, kind: x.kind, name: name, low: x.low, high: x.high,
                                 needsRepair: x.health < 1 || x.done < 1 || x.fire > 0, canImprove: better,
                                 occupied: t.occupants[id]?.isEmpty == false || t.boats[id]?.riders.isEmpty == false,
                                 town: town, fireBlock: fire)
            }
            for (id, g) in r.groups where g.ended == nil {
                let centre = g.middle == .zero ? g.leader.flatMap { r.place($0) } ?? g.middle : g.middle
                groups[id] = (g.name, g.kind, centre)
                if g.kind == .village { villages[id] = (g.name, g.middle, g.parent, g.goods[.grain] ?? 0) }
            }
            for (id, i) in r.items { items[id] = (i.name, i.wear, i.holder, i.isClingy, i.slot) }
            favourites += r.groups.compactMap { $0.value.isFavourite ? $0.key : nil }.sorted().map(Subject.group)
            favourites += r.structures.compactMap { $0.value.isFavourite ? $0.key : nil }.sorted().map(Subject.structure)
            favourites += r.items.compactMap { $0.value.isFavourite ? $0.key : nil }.sorted().map(Subject.item)
        }
    }
    var names = Directory(), kept: Value?, cut: [SIMD2<Int32>: Tile]?
    public var favourites: [Subject] { names.favourites }
    public func companions(of id: BodyID, visible: (SIMD3<Float>) -> Bool) -> [BodyID] {
        guard let person = face(id) else { return [] }
        return names.people.values.compactMap {
            !$0.dead && !$0.indoors && $0.species == person.species && visible($0.place) ? $0.id : nil
        }.sorted()
    }
    public func face(row: Int, generation: UInt8) -> Face? {
        guard let f = names.people[row], UInt8(truncatingIfNeeded: f.id.generation) == generation else { return nil }
        return f
    }
    public func face(_ id: BodyID) -> Face? { names.people[Int(id.index)].flatMap { $0.id == id ? $0 : nil } }
    public func site(_ id: Ref) -> Site? { names.sites[id] }
    public func groupPlace(_ id: Ref) -> SIMD2<Float>? { names.groups[id]?.middle }
    public func groupKind(_ id: Ref) -> GroupKind? { names.groups[id]?.kind }
    public func sameKind(as subject: Subject) -> [Subject] {
        switch subject {
        case let .being(id): return names.people.values.filter { $0.species == face(id)?.species }.map(\.id).sorted().map(Subject.being)
        case let .group(id): return names.groups.compactMap { $0.value.kind == groupKind(id) ? $0.key : nil }.sorted().map(Subject.group)
        case let .structure(id): return names.sites.values.filter { $0.kind == site(id)?.kind }.map(\.id).sorted().map(Subject.structure)
        case .item: return names.items.keys.sorted().map(Subject.item)
        default: return []
        }
    }
    public func matchingNames(_ query: String) -> [Page.Line] {
        guard !query.isEmpty else { return [] }
        var results: [Page.Line] = []
        for face in names.people.values where face.name.localizedStandardContains(query) {
            let kind = Lore.species[face.species]?.isSapient == true ? "People" : "Animals"
            results.append(Page.Line(kind, face.name, link: .being(face.id)))
        }
        for (id, g) in names.groups where (g.kind == .kingdom || g.kind == .village) && g.name.localizedStandardContains(query) {
            results.append(Page.Line(g.kind == .kingdom ? "Kingdoms" : "Villages", g.name, link: .group(id)))
        }
        return results.sorted { ($0.value.count, $0.value, $0.label) < ($1.value.count, $1.value, $1.label) }
    }
    public func site(at p: SIMD2<Float>) -> Site? {
        names.sites.values.lazy.filter { all(p .>= $0.low) && all(p .< $0.high) }.min { $0.id < $1.id }
    }
    public func village(_ id: Ref) -> (name: String, middle: SIMD2<Float>, kingdom: Ref, grain: Int)? { names.villages[id] }
    public func item(_ id: Ref) -> (name: String, wear: Float, holder: Item.Holder, clingy: Bool, slot: Item.Slot)? { names.items[id] }
    public enum Offer { case ready, clinging, refused }
    public func offer(_ itemID: Ref, to id: BodyID) -> Offer {
        guard let item = item(itemID), item.holder != .being(id), let blocked = face(id)?.clingingSlots else { return .refused }
        return blocked & item.slot.bit == 0 ? .ready : .clinging
    }
    var stamp: (Int, Int, Data)?, basket: [(BodyKind, UInt16)?] = []
    private var city = false, art: (any PlaceArt)?
    public struct Parcel: Sendable {
        public let subject: Subject, at: SIMD3<Float>, above: Float, item: Item?, scale: Float
        private var boneKey: Int { if case let .tile(i) = subject { return LooseShape.boneKey(i) }; return 0 }
        public var key: String { item.map { "gear.\($0.kind).\($0.material).\($0.rarity)" } ?? "bones.\(boneKey)" }
        public func boxes() -> [Box] { item.map(LooseGear.boxes) ?? LooseShape.bones[boneKey] }
    }
    private(set) var gear: [Ref: LooseShape] = [:], bones: [Int: LooseShape] = [:]
    public private(set) var flying: [Parcel] = []
    public struct Landing: Sendable {
        public let subject: Subject, still: SIMD3<Float>, moving: SIMD3<Float>
        public func position(throwing: Bool) -> SIMD3<Float> { throwing ? moving : still }
    }
    public private(set) var landings: [Landing] = []
    public func loose(at p: SIMD2<Float>, height: Float, slope: Float) -> Subject? {
        let origin = SIMD3(p,height), inverse = SIMD3(2*slope,2*slope,1)
        var best: Float = -0.02, hit: Subject?
        for (id, shape) in gear {
            if let d = shape.hit(origin, inverse, above: best) { best = d; hit = .item(id) }
        }
        for (i, shape) in bones {
            if let d = shape.hit(origin, inverse, above: best) { best = d; hit = .tile(i) }
        }
        return hit
    }
    public func fixed(at p: SIMD2<Float>) -> Bool {
        guard let i = land.index(p) else { return false }
        let t = land[i]; return t.isBuilt || t.growth == .tree || t.growth.isOre || t.cover.isWall
    }
    init(_ land: Land, seed: UInt64) { ground = SpawnGround(land: land, seed: seed); self.seed = seed }
    init(_ r: Realm, names previous: Directory?) {
        ground = SpawnGround(r); seed = r.plan.seed; next = r.nextRef
        if let crowd = r.people as? CrowdWorld { freePlaces = crowd.freePlaces }
        city = r.plan.shape == .city; art = r.placeArt
        if let previous, previous.people.count == r.souls.count { names = previous } else { names = Directory(r) }
        let hand = r.part(HandDomain.self); kept = hand.keptNow?.value; cut = hand.cut?.tiles
        if let s = r.part(LandDomain.self).kept.stamp { stamp = (s.width, s.depth, s.tiles) }
        for x in hand.basket {
            if case let .body(id) = x, let b = r.people.being(id) { basket.append((b.kind, b.look)) } else { basket.append(nil) }
        }
        let loose = r.part(GiftsDomain.self).loose
        gear = loose.bounds; bones = loose.bones
        func show(_ load: [HandDomain.Load], _ p: SIMD2<Float>, _ h: Float) -> [Parcel] {
            load.compactMap { x in
                let at = point(p + x.offset)
                switch x.cargo {
                case let .gear(item): return Parcel(subject: .item(item.id), at: at, above: h, item: item, scale: x.scale ?? 1)
                case let .bones(i): return Parcel(subject: .tile(i), at: at, above: h, item: nil, scale: x.scale ?? 1)
                default: return nil
                }
            }
        }
        if !hand.hung.isEmpty {
            flying = show(hand.hung, hand.crane + SIMD2(Float(sin(r.seconds * 5)) * 0.12,0), HandDomain.height)
            landings = hand.hung.map { x in
                let subject: Subject = switch x.cargo {
                case let .body(id): .being(id)
                case let .part(part): .being(part.id)
                case let .gear(item): .item(item.id)
                case let .bones(i): .tile(i)
                }
                let still = hand.preview(x, velocity: .zero, r)
                return Landing(subject: subject, still: still, moving: hand.pull == .zero ? still : hand.preview(x, velocity: hand.pull, r))
            }
        }
        for f in hand.falling { let (p,h) = hand.flight(f.drop,r); flying += show(f.drop.load,p,h) }
        for v in r.part(TownsDomain.self).order { if let g = r.groups[v] { towns.append((v, g.middle, g.numbers["people"] ?? Double(BodyKind.civilian.rawValue))) } }
    }
    public func name(row: Int, generation: UInt8) -> String? {
        guard let name = face(row: row, generation: generation)?.name, !name.isEmpty else { return nil }; return name
    }
    private func surface(_ i: Int, _ tile: Tile, neighbors: (Int) -> Tile) -> GroundCells {
        let w = land.width, d = land.depth
        return GroundCells(tile, fresh: false) { dx, dy in
            let x = i % w + dx, y = i / w + dy
            guard x >= 0, y >= 0, x < w, y < d else { return nil }
            let t = neighbors(y * w + x); return t.hasPool || t.soil == .summit || t.cover.isWall ? nil : Int(t.rise)
        }
    }
    public func heights(_ i: Int) -> SIMD4<Float> {
        let cells = surface(i, land[i]) { land[$0] }
        return simd_max(cells.heights, SIMD4(repeating: cells.water))
    }
    public func point(_ p: SIMD2<Float>) -> SIMD3<Float> { SIMD3(p, land.index(p).map { heights($0).sum() * 0.25 } ?? 0) }
    public func preview(_ s: Stroke, style: AimStyle) -> Footprint {
        var out = Footprint()
        guard let i = land.index(s.at) else { return out }
        let id = s.power, kind = String(id.split(separator: ".").last ?? "")
        switch style {
        case .ghost:
            func preview(_ plan: SpawnPlan, species: String, kind: BodyKind) {
                let giant = GiantPose.usesRig(species) ? species : nil
                let failure = out.number >= freePlaces ? "This world is full. Let time pass or remove some." : plan.failure
                out.add(Ghost(place: plan.place, yaw: plan.yaw, size: giant == nil ? plan.size : 1, failure: failure, kind: kind, look: plan.look, giant: giant))
            }
            if id == "hand.stamp" || id == "land.stamp" { printStamp(s, i, &out) }
            else if id == "hand.unpack" {
                for (n,p) in s.unpacking(land, count: basket.count, seed: seed).enumerated() {
                    if let (kind, look) = basket[n] { out.add(Ghost(place: point(p), kind: kind, look: look)) }
                    else { out.impacts.append((point(p), 0.4)) }
                }
                if basket.isEmpty { out.why = "The basket is empty" }
            } else if id.hasPrefix("hand.") {
                var s = s
                if id == "hand.kept" { guard let kept else { out.why = "Keep a figure first"; return out }; s.value = kept }
                let species = id.hasPrefix("hand.spawn.") ? kind : s.value?["species"]?.pick ?? "human"
                guard let k = Lore.species[species]?.kind else { out.why = "Unknown creature"; return out }
                for x in SpawnPlan.make(species, stroke: s, on: ground, seed: ground.seed) {
                    preview(x, species: species, kind: k)
                }
            } else if id.hasPrefix("land.plant."), let g = Growth.allCases.first(where: { "\($0)" == kind }) {
                let (stage, indices) = s.planting(g, on: ground, seed: seed)
                for j in indices {
                    var t = land[j]; t.plantWithBrush(g, stage: stage)
                    let key = Picture.plantKey(t, j)
                    if key == 0 { out.cells.append((j, t.colour)) }
                    else { plant(t, key, at: j, into: &out) { land[$0] } }
                }
                if indices.isEmpty { out.why = "Needs open, fertile ground" }
            } else if id == "life.stock" {
                guard let (c, plans) = s.stocking(on: ground) else { out.why = "Nothing wild belongs to this ground"; return out }
                for plan in plans { preview(plan, species: c.s.id, kind: c.s.kind) }
                if out.number == 0 && out.why == nil { out.why = "No room to stand" }
            } else { out.add(building(kind, i, s)) }
        case .paint:
            var brush = s.brush
            if id == "land.gliderUp" || id == "land.gliderDown" {
                out.cells = s.glider(land, seed: seed).map { ($0, 0x92efcf) }
                break
            }
            if id.hasPrefix("land.plot.") {
                let k = max(9, s.brush.radius * 2)
                for j in land.under(s.at, Brush(radius: k, shape: .square)) where !land[j].isBuilt {
                    if LandDomain.isDrawn(kind, (land.middle(j) - s.at) / Float(k)) { out.cells.append((j, 0x92efcf)) }
                }
                break
            }
            if id == "land.copy" { brush.shape = .square }
            if id == "ruin.bitrot" { brush.radius = max(0, brush.radius - 1) }
            if id == "ruin.wick" { brush.radius = 0 }
            let salted = id.hasPrefix("land.") || id == "sky.rain" || id == "sky.snow" || id.hasPrefix("gore.") || id == "life.coral" || id == "hand.magnet" || id == "hand.pack"
            let tint: UInt32 = id == "land.fire" ? 0xff7448 : id == "land.water" ? 0x69cafa : 0x92efcf
            let tiles = land.under(s.at, brush, salt: salted ? s.salt : 0)
            for j in tiles where accepts(id, land[j]) { out.cells.append((j, tint)) }
            if id == "land.fire" { out.number = out.cells.count + ground.people(under: s, tiles: tiles) }
        case .impact, .pair:
            let radius: Float = switch id {
            case "ruin.gust": 3 + 2 * min(3, s.held)
            case "ruin.glass": 1.3
            case "sky.lightning": 2
            case "sky.great": 3
            case "horror.reveal": Float(s.brush.radius) + 1
            default: Bomb.all[kind]?.radius ?? 0
            }
            if ["ruin.popper", "ruin.thumper", "ruin.hermit", "ruin.shower"].contains(id) {
                s.cluster(seed: seed) { out.impacts.append((point($0), radius)) }
            } else if id == "ruin.marble", let v = s.marbleVelocity {
                var f = Faller(what: "marble", at: point(s.at) + [0,0,2], velocity: v, by: nil)
                while true {
                    let q = f.advance()
                    guard land.index(q) != nil else { break }
                    let floor = point(q)
                    if f.at.z <= floor.z, f.velocity.z < 0 {
                        f.at.z = floor.z
                        let bounced = f.bounce()
                        out.impacts.append((floor, bounced ? radius : Bomb.all["thumper"]!.radius))
                        if !bounced { break }
                    }
                }
            } else {
                let p = id == "ruin.glass" ? land.middle(i) : id == "hand.flick" ? landing(s) : s.at
                out.impacts.append((point(p), radius))
            }
        case .none, .person: break
        }
        return out
    }
    private func accepts(_ id: String, _ t: Tile) -> Bool {
        switch id {
        case "land.fire": return LandDomain.takesSpark(t)
        case "land.water": return !t.isBuilt && !t.isFrozen && (t.water < 255 || t.fire > 0 || t.cover == .solder || t.cover == .etchant)
        case "land.axe": return !t.isBuilt && t.growth == .tree
        case "land.sickle": return !t.isBuilt && t.growth.isPlant && t.growth != .tree
        case "land.pick": return !t.isBuilt && (t.growth.isOre || [.wallStone, .wallBrass, .wallGrumbling, .slag].contains(t.cover))
        case "land.road": return !t.isBuilt && !t.soil.isSea
        case "land.bucket": return t.water > 0 || t.cover == .solder || t.cover == .etchant
        case "land.spade": return !t.isBuilt && (t.biome != .none || t.growth.isPlant)
        case "land.compost": return !t.isBuilt && t.isOpen
        case "land.treefeed": return !t.isBuilt && t.isOpen && t.soil.isFertile
        case "land.raise": return !t.isBuilt && t.rise < 12
        case "land.lower": return !t.isBuilt && t.rise > -3
        case "land.saltsand": return !t.isBuilt && !t.soil.isSea && t.water < 40
        case "land.coolant", "land.heat", "land.cold", "land.sponge", "land.copy": return true
        case "states.paint": return !t.soil.isSea
        case "life.coral": return (t.soil == .shallows || t.soil == .ocean) && !t.isBuilt && t.growth != .coral
        default: break
        }
        if id.hasPrefix("land.seed.") { return !t.isBuilt && (t.soil.isFertile || t.soil == .sand) }
        if id.hasPrefix("land.wall") { return !t.isBuilt && (!t.soil.isSea || id == "land.wallIce" || id == "land.wallLight") }
        if id.hasPrefix("ruin.") { return !t.soil.isSea && !t.isBuilt && !t.isBarred }
        return !id.hasPrefix("land.") || !t.isBuilt
    }
    private func plant(_ t: Tile, _ key: UInt32, at i: Int, into out: inout Footprint, neighbors: (Int) -> Tile) {
        guard out.ghosts.count < 12 else { out.number += 1; return }
        let model = Picture.Plant(key, i), p = land.middle(i) + Picture.plantOffset(t.growth, i)
        let original = city && t.rise == 0 && t.water == 0 && t.cover != .solder && t.cover != .etchant
        let z: Float = original ? 0 : surface(i, t, neighbors: neighbors).heights.sum() * 0.25
        out.add(Ghost(place: SIMD3(p, z), yaw: Float(model.yaw) * .pi / 8, size: Picture.plantScale(t.growth, model.stage) * model.scale(art: art), plant: model, art: art))
    }
    private func building(_ kind: String, _ here: Int, _ s: Stroke) -> Ghost {
        let l = land, p = l.middle(here)
        var low = p - 0.5, high = p + 0.5, why: String?, side = 0, people = 0.0, level: Int?
        if let b = Blueprint.all[kind], s.power.hasPrefix("towns.") {
            let size = SIMD2(Float(b.size.x), Float(b.size.y))
            let fit = s.site(in: l, here: here, size: b.size, shore: b.place == .shore) { c, sea in
                let a = l.middle(c) - 0.5; var rise = 0
                for y in 0..<b.size.y { for x in 0..<b.size.x {
                    let t = l[c + y * l.width + x]; guard t.takesHouse else { return false }; rise += Int(t.rise)
                } }
                guard ground.isFree(a, a + size) else { return false }
                side = sea ?? 0; level = rise / (b.size.x * b.size.y); return true
            }
            if let fit { low = l.middle(fit) - 0.5 } else { low = p - size / 2; why = b.place == .shore ? "Needs a dry shore" : "Needs \(b.size.x) by \(b.size.y) free, dry tiles" }
            high = low + size
            let town = towns.first { $0.0 == l.owner[here] } ?? towns.min { simd_distance($0.1,s.at) < simd_distance($1.1,s.at) }
            people = Double(BodyKind.civilian.rawValue)
            if let town, town.0 == l.owner[here] || simd_distance(town.1,s.at) < 12 { people = town.2 }
        } else if s.power.hasPrefix("ruin.") {
            let n = kind == "backup" ? 1 : RuinDomain.desires.contains(kind) ? 2 : 3
            low = floor(s.at - Float(n - 1) / 2); high = low + Float(n)
            if !ground.isFree(low, high) { why = "Needs free ground" }
            for y in 0..<n { for x in 0..<n {
                guard let i = l.index(low + SIMD2(Float(x), Float(y)) + 0.5), accepts("ruin." + kind, l[i]) else { why = "Needs \(n) by \(n) dry tiles"; continue }
            } }
        } else {
            if s.power.hasPrefix("life.") {
                if kind != "beehive", !kind.hasSuffix("Lamp") { low = p - 1; high = p + 1 }
                if l[here].water > 90 || l[here].isBarred || !ground.isFree(low,high) { why = "Needs free dry ground" }
            }
            if l[here].isBuilt || l[here].soil.isSea { why = "Needs free dry ground" }
        }
        var x = Structure(id: next, kind: kind, low: low, high: high); x.numbers["sea"] = Double(side); x.numbers["people"] = people
        return Ghost(place: SIMD3(x.middle, Picture.foot(l, x, level: level)), failure: why, house: Picture.look(x), art: art)
    }
    private func printStamp(_ s: Stroke, _ c: Int, _ out: inout Footprint) {
        let w = land.width, cx = c % w, cy = c / w
        func put(_ x: Int, _ y: Int, _ t: Tile, source: (Int, Int) -> Tile?) {
            guard let i = land.index(land.middle(c) + SIMD2(Float(x),Float(y))), !land[i].isBuilt else { return }
            let stamped = t.stamped
            out.cells.append((i, stamped.colour))
            let key = Picture.plantKey(stamped, i)
            guard key != 0 else { return }
            plant(stamped, key, at: i, into: &out) { j in
                if land[j].isBuilt { return land[j] }
                return source(j % w - cx, j / w - cy)?.stamped ?? land[j]
            }
        }
        if s.power == "hand.stamp", let cut {
            for (key,t) in cut.sorted(by: { ($0.key.y,$0.key.x) < ($1.key.y,$1.key.x) }) {
                put(Int(key.x), Int(key.y), t) { cut[SIMD2(Int32($0), Int32($1))] }
            }
        } else if s.power == "land.stamp", let (width,depth,data) = stamp {
            data.withUnsafeBytes { raw in
                let tiles = raw.bindMemory(to: Tile.self)
                for (i,t) in tiles.enumerated() {
                    put(i % width - width/2, i / width - depth/2, t) { dx,dy in
                        let x = dx + width/2, y = dy + depth/2
                        guard x >= 0, x < width, y >= 0, y < depth else { return nil }
                        return tiles[y * width + x]
                    }
                }
            }
        } else { out.why = "Copy some land first"; return }
        if out.cells.isEmpty { out.why = "No free ground here" }
    }
    private func landing(_ s: Stroke) -> SIMD2<Float> {
        let l = simd_length(s.pull)
        guard l > 0.05 else { return s.at }
        let velocity = s.pull / l * min(16, l * 3)
        let low = land.origin + 0.7, high = land.origin + SIMD2(Float(land.width), Float(land.depth)) - 0.7
        var p = s.at, z = point(p).z, lift: Float = 3 + min(6,l)
        for _ in 0..<180 { lift -= 4.2 / 30; p = simd_clamp(p + velocity / 30, low, high); z += lift / 30; if z <= point(p).z { break } }
        return p
    }
}
