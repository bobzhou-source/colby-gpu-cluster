import VoxelEngine
import WorldSim

/// What somebody is shows in what they wear: the banner's colour, the crown, the gear of their trade, the metal in their hand.
extension Figures {
    private static let weapons: [String: FiguresPeoples.Weapon] = ["sword": .sword, "axe": .axe, "hammer": .hammer, "spear": .spear, "bow": .bow, "stick": .staff, "solderingiron": .sword, "soldermaul": .hammer, "frostmallet": .hammer, "umbrella": .staff, "lanternstaff": .staff, "mosscrook": .staff, "boilerstaff": .staff, "bonerattle": .staff, "loudhorn": .horn, "saucertorch": .horn]
    private static let trades: [String: FiguresPeoples.Tool] = ["builder": .hammer, "smith": .hammer, "cook": .hammer, "farmer": .hoe, "gatherer": .hoe, "herbalist": .hoe, "beekeeper": .hoe, "miner": .pick, "digger": .pick, "mason": .pick, "roadmaker": .pick, "woodcutter": .axe, "fisher": .rod, "cleaner": .broom, "mucker": .broom, "firefighter": .broom]
    private static let forged: [String: UInt32] = ["twig": 0xB8864A, "bone": 0xEBDFC0, "leather": 0x8A5636, "slag": 0x6E6A78, "copper": 0xD07A45, "brass": 0xD9A441, "silicon": 0x7A86A8, "cobalt": 0x3F6FD8, "gold": 0xF6C343, "moonstone": 0xBFD8FF, "starmetal": 0xC08AF7]
    private static let steel: UInt32 = 0xAEB8C4

    static func plainWear(_ sex: Sex, _ grown: Bool, _ look: UInt16) -> FiguresPeoples.Wear {
        let own = Int(look & 0xFF) &* 7 >> 3 & 1
        guard grown else { return .init(dress: .child, style: own) }
        // Of the four ways a townsperson looks, two are for women and two for men.
        return .init(style: sex == .female ? own * 2 : sex == .male ? own * 2 + 1 : Int(look & 0xFF) & 3)
    }
    static func wear(_ s: Soul, _ look: UInt16, _ r: Realm) -> FiguresPeoples.Wear {
        var plain = plainWear(s.sex, s.isGrown, look)
        guard s.isGrown else { return plain }
        let held = s.items[.weapon].flatMap { r.items[$0] }, arm = held.map { weapons[$0.kind] ?? .sword } ?? (s.job == "hunter" ? .bow : .none)
        if s.office == "king" { return .init(dress: .crown, weapon: arm) }
        if s.items[.armour] != nil || s.items[.helmet] != nil { return .init(dress: .armour, weapon: arm) }
        if !s.office.isEmpty { return .init(dress: .leader, style: plainWear(s.sex, false, look).style) }
        if arm != .none { return .init(weapon: arm) }
        plain.tool = trades[s.job]; return plain }

    /// Called whenever the numbers of somebody are worked out again. Figures nobody has worn before are made here.
    static func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm) { guard let s = r.souls[id], let b = r.people.being(id) else { return }
        fit(&t, s, b.kind)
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
        let w = wear(s, b.look, r), look = UInt16(w.byte) << 8 | b.look & 0xFF
        t.travel = travel(b.kind, look)
        let made = s.items[w.dress == .armour && w.weapon == .none ? (s.items[.armour] == nil ? .helmet : .armour) : .weapon].flatMap { r.items[$0]?.material }; if t.metal == 0 { t.metal = made.flatMap { forged[$0] } ?? steel }
        if b.kind != .civilian, r.worn.insert(UInt32(b.kind.rawValue) << 8 | UInt32(w.byte)).inserted { r.news.scene += FiguresPeoples.define(b.kind, look: look) }
        if look != b.look { r.people.turn(id, into: b.kind, look: look) } }
    /// A boat is built the way of the people who sail it.
    private static func sail(_ id: BodyID, _ b: Being, _ r: Realm) { guard FiguresPeoples.boats.contains(where: { $0.kind == b.kind }), let s = r.souls[id], let g = r.groups[s[.kingdom]] ?? r.groups[s[.village]] else { return }
        let hull = FiguresPeoples.Hull.of(g.leader.flatMap { r.souls[$0] }.flatMap { SpeciesLook.kind($0.species) }), look = UInt16(hull.rawValue) << 8 | b.look & 0xFF; if look != b.look { r.people.turn(id, into: b.kind, look: look) } }
}
private enum SpeciesLook { static let byName = Dictionary(uniqueKeysWithValues: BodyKind.allCases.map { ("\($0)", $0) }); static func kind(_ s: String) -> BodyKind? { s == "human" ? .civilian : byName[s] } }
