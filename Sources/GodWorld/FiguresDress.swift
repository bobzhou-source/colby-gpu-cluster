import VoxelEngine
import WorldSim

/// What somebody is shows in what they wear: the banner's colour, the crown, the gear of their trade, the metal in their hand.
extension Figures {
    static let weapons: [String: FiguresPeoples.Weapon] = ["sword": .sword, "axe": .axe, "hammer": .hammer, "spear": .spear, "bow": .bow, "stick": .staff, "solderingiron": .sword, "soldermaul": .hammer, "frostmallet": .hammer, "umbrella": .staff, "lanternstaff": .staff, "mosscrook": .staff, "boilerstaff": .staff, "bonerattle": .staff, "loudhorn": .horn, "saucertorch": .horn]
    private static let trades: [String: FiguresPeoples.Tool] = ["builder": .hammer, "smith": .hammer, "cook": .hammer, "farmer": .hoe, "gatherer": .hoe, "herbalist": .hoe, "beekeeper": .hoe, "shepherd": .hoe, "miner": .pick, "digger": .pick, "mason": .pick, "roadmaker": .pick, "woodcutter": .axe, "fisher": .rod, "cleaner": .broom, "mucker": .broom, "firefighter": .broom]
    static let forged = Things.rank.mapValues { CrowdCostume.smith[$0] }
    static let steel = CrowdCostume.smith[0]

    static func plainWear(_ sex: Sex, _ grown: Bool, _ look: UInt16) -> FiguresPeoples.Wear {
        let own = Int(look & 0xFF) &* 7 >> 3 & 1
        guard grown else { return .init(dress: .child, style: own) }
        // Of the four ways a townsperson looks, two are for women and two for men.
        return .init(style: sex == .female ? own * 2 : sex == .male ? own * 2 + 1 : Int(look & 0xFF) & 3)
    }
    static func wear(_ s: Soul, _ look: UInt16, _ r: Realm, mask: HorrorDomain.Mask? = nil) -> FiguresPeoples.Wear {
        var plain = plainWear(s.sex, s.isGrown, look)
        guard s.isGrown else { return plain }
        let held = s.items[.weapon].flatMap { r.items[$0]?.kind } ?? mask?.weapon, arm = held.map { weapons[$0] ?? .sword } ?? (s.job == "hunter" ? .bow : .none)
        if s.office == "king" { return .init(dress: .crown, weapon: arm) }
        if s.items[.armour] != nil || s.items[.helmet] != nil || mask?.armour == true { return .init(dress: .armour, weapon: arm) }
        if !s.office.isEmpty { return .init(dress: .leader, style: plainWear(s.sex, false, look).style) }
        if arm != .none { return .init(weapon: arm) }
        plain.tool = trades[s.job]; return plain }

    /// Called whenever the numbers of somebody are worked out again. Figures nobody has worn before are made here.
    static func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm) { guard let s = r.souls[id], let b = r.people.being(id) else { return }
        fit(&t, s, b.kind)
        let mask = s.traits.contains("borrowedface") ? r.part(HorrorDomain.self).masks[id] : nil
        // Borrow the cut, never the mass, reach or inherited abilities.
        if mask?.guise == s.species, let size = mask?.stature { t.modelSize = stature(size, species: s.species) }
        let banner = [s[.kingdom], s[.village]].lazy.compactMap { $0 == 0 ? nil : r.groups[$0]?.banner }.first; if let banner, t.coat == 0 { t.coat = max(1, banner.colour) }
        if b.kind == .bat {
            let form: UInt16 = s.was == "vampire" ? 1 : 0
            let look = (b.look & ~UInt16(256)) | form << 8
            if look != b.look { r.people.turn(id, into: b.kind, look: look) }
        }
        guard FiguresPeoples.dresses(b.kind) else {
            t.travel = travel(b.kind, b.look)
            t.hops = hops(b.kind, young: !s.isGrown) && !s.isEgg
            sail(id, b, r); return }
        let w = wear(s, b.look, r, mask: mask), look = UInt16(w.byte) << 8 | b.look & 0xFF
        t.travel = travel(b.kind, look)
        func swatch(_ slot: Item.Slot) -> UInt32 { UInt32(s.items[slot].flatMap { r.items[$0] }.flatMap { Things.rank[$0.material] } ?? 0) }
        if t.metal == 0 { t.metal = CrowdCostume.smith[s.items[.weapon] == nil ? mask?.material.flatMap { Things.rank[$0] } ?? 0 : Int(swatch(.weapon))] }
        if w.dress == .armour { t.metal |= swatch(.armour) << 24 | swatch(.helmet) << 28 }
        if b.kind != .civilian, r.worn.insert(UInt32(b.kind.rawValue) << 8 | UInt32(w.byte)).inserted { r.news.scene += FiguresPeoples.define(b.kind, look: look) }
        if look != b.look { r.people.turn(id, into: b.kind, look: look) } }
    /// A boat is built the way of the people who sail it.
    private static func sail(_ id: BodyID, _ b: Being, _ r: Realm) { guard FiguresPeoples.boats.contains(where: { $0.kind == b.kind }), let s = r.souls[id], let g = r.groups[s[.kingdom]] ?? r.groups[s[.village]] else { return }
        let hull = FiguresPeoples.Hull.of(g.leader.flatMap { r.souls[$0] }.flatMap { SpeciesLook.kind($0.species) }), look = UInt16(hull.rawValue) << 8 | b.look & 0xFF; if look != b.look { r.people.turn(id, into: b.kind, look: look) } }
}
private enum SpeciesLook { static let byName = Dictionary(uniqueKeysWithValues: BodyKind.allCases.map { ("\($0)", $0) }); static func kind(_ s: String) -> BodyKind? { s == "human" ? .civilian : byName[s] } }
