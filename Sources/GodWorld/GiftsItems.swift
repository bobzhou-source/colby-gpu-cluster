import Foundation
import simd
import VoxelEngine
import WorldSim

extension Item.Slot {
    var bit: UInt8 { switch self { case .weapon: 1; case .helmet: 2; case .armour: 4; case .boots: 8; case .ring: 16; case .amulet: 32 } }
    /// A copper helmet makes nobody hit harder: a material lends only what its place can use.
    func takes(_ s: Stat) -> Bool { switch s { case .damage, .accuracy, .push: self == .weapon; case .armour: self == .helmet || self == .armour || self == .boots; default: true } } }
extension Item {
    var rarity: Entry.Rarity {
        var grade = 0, magic = false
        for (key, value) in qualities {
            if Things.graded.contains(key) { grade = max(grade, value) }
            else if key != "touched" { magic = true }
        }
        switch grade { case 5...: return .legendary; case 4: return .epic; case 2...3: return .rare; default: return magic ? .epic : .common }
    }
    /// It outlives whoever holds it.
    var isLasting: Bool { isFavourite || isEverlasting || isTouched || rarity == .legendary }
    public static func colour(_ r: Entry.Rarity) -> UInt32 { switch r { case .common: 0xF4F1E6; case .rare: 0x5FC9D6; case .epic: 0xA35BC9; case .legendary: 0xF3CF55 } } }

/// How a weapon is used, for what numbers cannot say.
struct Handling { var spread: ClosedRange<Float> = 0.8...1.2, shot: Shot?, range: Float = 0, pellets = 1, way = "", isSpecial = false }

enum Things {
    private static func item(_ slot: Item.Slot, _ id: String, _ name: String, _ line: String, _ shape: (inout Entry) -> Void) -> Entry { Entry(.item, id, name, line) { $0.group = slot.rawValue; $0.affectedBy = ["urge.gifts.equip", "urge.gifts.repair"]; shape(&$0) } }
    static let handling: [String: Handling] = [
        "sword": Handling(spread: 0.85...1.15, way: "forge.sword"), "axe": Handling(spread: 0.65...1.4, way: "forge.axe"), "hammer": Handling(spread: 0.4...1.7, way: "forge.hammer"), "spear": Handling(spread: 0.8...1.2, shot: .spear, range: 4, way: "forge.spear"), "bow": Handling(spread: 0.7...1.2, shot: .arrow, range: 7, way: "forge.bow"),
        "stick": Handling(way: "forge.staves", isSpecial: true), "solderingiron": Handling(way: "forge.flame", isSpecial: true), "soldermaul": Handling(spread: 0.4...1.7, way: "forge.flame", isSpecial: true), "frostmallet": Handling(spread: 0.4...1.7, way: "forge.ice", isSpecial: true),
        "umbrella": Handling(way: "forge.staves", isSpecial: true), "lanternstaff": Handling(shot: .ice, range: 6, way: "forge.staves", isSpecial: true), "mosscrook": Handling(shot: .web, range: 6, pellets: 2, way: "forge.staves", isSpecial: true), "boilerstaff": Handling(shot: .fireball, range: 6, pellets: 3, way: "forge.staves", isSpecial: true), "bonerattle": Handling(shot: .bone, range: 6, way: "forge.staves", isSpecial: true),
        "loudhorn": Handling(spread: 0.5...1.1, shot: .cog, range: 5, pellets: 6, way: "forge.odd", isSpecial: true), "saucertorch": Handling(shot: .beam, range: 8, way: "forge.odd", isSpecial: true)]

    /// Moves named in `affects` come with the thing: a sword in the hand can turn an arrow.
    static let items: [Entry] = [
        item(.weapon, "sword", "Sword", "Pointy in the usual direction.") { $0.tags = [.sharp]; $0.add = [.damage: 8, .critical: 0.03]; $0.affects = ["move.deflect"]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.15)], .other(.afflict("bleeding", 8)))] },
        item(.weapon, "axe", "Axe", "Also works on trees, which is where it learned.") { $0.tags = [.sharp]; $0.add = [.damage: 10]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.25)], .other(.afflict("bleeding", 10))), Rule(.by(.hurt), if: [.other(.plant)], .other(.health(-8, .claw)))] },
        item(.weapon, "hammer", "Hammer", "Every problem is, in the end, a nail.") { $0.tags = [.blunt]; $0.add = [.damage: 13, .targets: 2, .push: 1.5]; $0.times = [.haste: 0.75]; $0.affects = ["move.leap"]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.12)], .other(.afflict("stunned", 2)))] },
        item(.weapon, "spear", "Spear", "Keeps conversations at a distance.") { $0.tags = [.sharp]; $0.add = [.damage: 7, .reach: 0.9]; $0.affects = ["move.backstep"]; $0.rules = [Rule(.by(.hurt), if: [.other(.beast)], .other(.afflict("afraid", 3)))] },
        item(.weapon, "bow", "Bow", "Says it from over there.") { $0.tags = [.wood]; $0.add = [.damage: 4, .accuracy: -0.1]; $0.affects = ["move.backstep"]; $0.rules = [Rule(.by(.hurt), if: [.other(.flying)], .other(.health(-6, .bullet))), Rule(.by(.hurt), if: [.chance(0.1)], .other(.afflict("slowed", 4)))] },
        item(.helmet, "helmet", "Helmet", "A small roof for the clever part.") { $0.add = [.armour: 5]; $0.rules = [Rule(.always, .cure("stunned")), Rule(.seen(.blast), .afflict("onguard", 10))] },
        item(.armour, "armour", "Armour", "Heavy, loud and worth it.") { $0.add = [.armour: 9]; $0.times = [.pace: 0.96, .mass: 1.3]; $0.affects = ["move.block"]; $0.rules = [Rule(.to(.struck), if: [.me(.metal)], .health(-6, .shock)), Rule(.to(.hurt), .cure("startled"))] },
        item(.boots, "boots", "Boots", "Have been places.") { $0.add = [.armour: 3]; $0.times = [.pace: 1.08]; $0.rules = [Rule(.always, if: [.ground(.frost, above: 0.2)], .need(.warmth, 0.03), .cure("slowed")), Rule(.always, if: [.ground(.taint, above: 0.3)], .cure("poisoned"))] },
        item(.ring, "ring", "Ring", "Fits exactly one finger and will not say whose.") { $0.tags = [.bright]; $0.add = [.critical: 0.04, .charm: 2]; $0.rules = [Rule(.to(.gave), .afflict("inlove", 20)), Rule(.seen(.stole), .afflict("onguard", 20))] },
        item(.amulet, "amulet", "Amulet", "Warm when it is right about something.") { $0.tags = [.lucky]; $0.add = [.spark: 8, .will: 2]; $0.rules = [Rule(.always, if: [.chance(0.1)], .cure("cursed")), Rule(.always, if: [.status("lured")], .cure("lured"))] },
        // What a village does not make unless somebody taught it: made by special smiths, carried by the gifted and the wicked.
        item(.weapon, "stick", "Good stick", "Found it. Keeping it.") { $0.tags = [.wood, .blunt]; $0.add = [.damage: 2, .spark: 6]; $0.affects = ["spell.grass", "move.block"]; $0.takes = [.wood: 1] },
        item(.weapon, "solderingiron", "Soldering iron", "The tip is the bright part. Hold the other.") { $0.tags = [.hot, .sharp]; $0.add = [.damage: 12, .targets: 2]; $0.takes = [.scales: 1]; $0.rules = [Rule(.by(.hurt), .other(.afflict("burning", 5))), Rule(.always, .cure("frozen"))] },
        item(.weapon, "soldermaul", "Solder maul", "Repairs things until they are flat.") { $0.tags = [.hot, .blunt]; $0.add = [.damage: 16, .targets: 3, .push: 2]; $0.times = [.haste: 0.7]; $0.takes = [.scales: 2]; $0.rules = [Rule(.by(.hurt), .other(.afflict("burning", 5)), .other(.ground(.fire, 0.3, radius: 0))), Rule(.always, .cure("frozen"))] },
        item(.weapon, "frostmallet", "Frost mallet", "Keeps drinks cold and enemies colder.") { $0.tags = [.cold, .blunt]; $0.add = [.damage: 11, .targets: 1, .push: 1]; $0.times = [.haste: 0.8]; $0.takes = [.cobalt: 1]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.35)], .other(.afflict("frozen", 4))), Rule(.by(.hurt), .other(.ground(.frost, 0.2, radius: 0)))] },
        item(.weapon, "umbrella", "Medic's umbrella", "For rain, and for telling people off.") { $0.tags = [.blunt]; $0.add = [.damage: 4, .spark: 15]; $0.takes = [.cloth: 1, .herbs: 1]; $0.affects = ["spell.cure", "spell.fire", "move.block"]; $0.rules = [Rule(.always, .cure("coughing"), .cure("wet"))] },
        item(.weapon, "lanternstaff", "Lantern staff", "The light inside has opinions about the dark.") { $0.tags = [.bright, .holy]; $0.add = [.damage: 5, .spark: 25]; $0.takes = [.glass: 1, .moonstone: 1]; $0.affects = ["spell.bloodrain", "spell.lightning", "spell.lamp"]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.3)], .other(.afflict("frozen", 3)))] },
        item(.weapon, "mosscrook", "Moss crook", "Still growing. Water it.") { $0.tags = [.wood, .plant]; $0.add = [.damage: 4, .spark: 20]; $0.takes = [.herbs: 2]; $0.affects = ["spell.seedlings", "spell.bloodrain", "spell.snare"]; $0.rules = [Rule(.by(.hurt), .other(.afflict("slowed", 5)))] },
        item(.weapon, "boilerstaff", "Boiler staff", "Under pressure at all times, like its owner.") { $0.tags = [.hot, .cruel]; $0.add = [.damage: 5, .spark: 20]; $0.takes = [.copper: 2, .scales: 1]; $0.affects = ["spell.fire", "spell.tornado"]; $0.rules = [Rule(.always, .cure("burning")), Rule(.by(.hurt), if: [.chance(0.5)], .other(.afflict("burning", 4)))] },
        item(.weapon, "bonerattle", "Bone rattle", "The band is getting back together.") { $0.tags = [.cursed]; $0.add = [.damage: 5, .spark: 25]; $0.takes = [.bones: 3]; $0.affects = ["spell.skeleton", "spell.curse"]; $0.rules = [Rule(.by(.killed), .afflict("sparkling", 15))] },
        item(.weapon, "loudhorn", "The Loud Horn", "Plays one note, forward.") { $0.tags = [.loud, .metal]; $0.add = [.damage: 2, .accuracy: -0.2, .push: 2]; $0.times = [.haste: 0.6]; $0.takes = [.brass: 3]; $0.rules = [Rule(.by(.hurt), .near(.person, radius: 3, .afflict("nudged", 5))), Rule(.by(.hurt), if: [.chance(0.2)], .other(.afflict("startled", 3)))] },
        item(.weapon, "saucertorch", "Saucer torch", "The manual is a single, worrying diagram.") { $0.tags = [.bright, .machine]; $0.add = [.damage: 12, .push: 1]; $0.takes = [.starmetal: 1, .glass: 1]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.4)], .other(.afflict("burning", 4))), Rule(.always, if: [.ground(.water, above: 0.3)], .health(-1, .shock))] }]

    private static func stuff(_ id: String, _ name: String, _ line: String, _ good: Good, _ likes: [String], _ shape: (inout Entry) -> Void) -> Entry { Entry(.material, id, name, line) { $0.takes = [good: 1]; $0.affects = likes.map { "quality." + $0 }; shape(&$0) } }
    /// From worst to best; what a material `affects` are the qualities it takes to.
    static let materials: [Entry] = [
        stuff("twig", "Wood", "It was a tree this morning.", .wood, ["light", "quick"]) { $0.tags = [.wood]; $0.add = [.damage: 1] },
        stuff("bone", "Bone", "Somebody was not using it any more.", .bones, ["heavy", "hearty"]) { $0.add = [.damage: 2, .spark: 2] },
        stuff("leather", "Leather", "Smells of saddle and regret.", .hide, ["light", "stout"]) { $0.add = [.armour: 2] },
        stuff("slag", "Slag", "What is left when the good part has been poured off.", .stone, ["heavy", "stout"]) { $0.tags = [.stone]; $0.add = [.damage: 3] },
        stuff("copper", "Copper", "Carries a charge and a grudge.", .copper, ["burning", "honest"]) { $0.tags = [.metal]; $0.add = [.damage: 4, .armour: 4, .spark: 2] },
        stuff("brass", "Brass", "Polish it and it plays along.", .brass, ["commanding", "sure"]) { $0.tags = [.metal]; $0.add = [.damage: 6, .armour: 6] },
        stuff("silicon", "Silicon", "Keeps an edge and a secret. Werewolves object to it.", .silicon, ["keen", "clever", "venomous"]) { $0.tags = [.silicon]; $0.add = [.damage: 7, .armour: 5, .critical: 0.04, .spark: 5] },
        stuff("cobalt", "Cobalt", "Blue, cold and better than you.", .cobalt, ["freezing", "stout", "keen"]) { $0.tags = [.metal]; $0.add = [.damage: 9, .armour: 9] },
        stuff("gold", "Gold", "Soft, heavy and adored.", .gold, ["honest", "commanding", "sticky"]) { $0.tags = [.metal, .wealthy]; $0.add = [.damage: 6, .armour: 6, .charm: 2, .spark: 10] },
        stuff("moonstone", "Moonstone", "Glows a little when nobody is looking.", .moonstone, ["clever", "quick", "dizzying", "sticky"]) { $0.tags = [.magic]; $0.add = [.damage: 12, .armour: 12, .spark: 15]; $0.rules = [Rule(.always, if: [.night, .chance(0.003)], .afflict("enchanted", 15)), Rule(.always, if: [.night, .chance(0.003)], .afflict("whispered", 10))] },
        stuff("starmetal", "Star metal", "Fell out of the sky and is still annoyed about it.", .starmetal, ["burning", "freezing", "hearty", "sure", "dizzying", "venomous"]) { $0.tags = [.metal, .magic]; $0.add = [.damage: 16, .armour: 16, .critical: 0.05, .spark: 10] }]
    static let rank: [String: Int] = Dictionary(uniqueKeysWithValues: materials.enumerated().map { ($1.id, $0 + 1) })
    private static let metals: Set<String> = ["copper", "brass", "silicon", "cobalt", "gold", "moonstone", "starmetal"]
    static func isMade(_ kind: Entry, of material: String) -> Bool { if metals.contains(material) { return true }; switch Item.Slot(rawValue: kind.group) { case .weapon: return material == "twig" || material == "slag" && kind.id != "bow"; case .helmet, .armour, .boots: return material == "leather"; case .ring, .amulet: return material == "bone"; case nil: return false } }

    private static func trait(_ id: String, _ name: String, _ line: String, _ shape: (inout Entry) -> Void) -> Entry { Entry(.quality, id, name, line, shape) }
    /// The first ten come in five grades.
    static let qualities: [Entry] = [
        trait("light", "Light", "You keep checking that it is still there.") { $0.times = [.pace: 1.03]; $0.affects = ["move.dodge", "move.leap"] },
        trait("sure", "Sure", "Goes where you meant it to.") { $0.add = [.critical: 0.03, .accuracy: 0.03]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.1)], .other(.cure("onguard"))), Rule(.by(.hurt), if: [.chance(0.06)], .other(.afflict("startled", 2)))] },
        trait("quick", "Quick", "Finished before you started.") { $0.times = [.haste: 1.06]; $0.affects = ["move.dash", "move.dodge"] },
        trait("hearty", "Hearty", "Like wearing a good breakfast.") { $0.add = [.health: 8]; $0.rules = [Rule(.to(.ate), .health(6, .hand)), Rule(.always, .cure("pale"))] },
        trait("clever", "Clever", "Has read more than its owner.") { $0.add = [.wits: 1.5, .spark: 4]; $0.rules = [Rule(.by(.learned), .afflict("inspired", 15)), Rule(.by(.spell), if: [.chance(0.1)], .afflict("sparkling", 10))] },
        trait("commanding", "Commanding", "People stand up straighter near it.") { $0.add = [.warfare: 1.5, .armySize: 2]; $0.urges = ["gifts.train": 1.4]; $0.rules = [Rule(.always, if: [.chance(0.01)], .near(.person, radius: 4, .afflict("nudged", 15))), Rule(.by(.killed), .near(.person, radius: 4, .cure("afraid")))] },
        trait("keen", "Keen", "Cuts the bread, the board and the table.") { $0.add = [.damage: 1.5]; $0.rules = [Rule(.by(.hurt), .other(.cure("invisible"))), Rule(.by(.hurt), if: [.chance(0.08)], .other(.afflict("bleeding", 6)))] },
        trait("honest", "Honest", "Nobody lies in front of it, or not well.") { $0.add = [.diplomacy: 1.5, .charm: 1]; $0.rules = [Rule(.to(.talked), if: [.chance(0.2)], .other(.cure("angry"))), Rule(.to(.talked), .other(.cure("sneaking"))), Rule(.to(.talked), .other(.feel(0.03)))] },
        trait("heavy", "Heavy", "Does most of the arguing itself.") { $0.add = [.damage: 2, .push: 0.2]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.05)], .other(.afflict("winded", 3))), Rule(.by(.hurt), if: [.chance(0.04)], .other(.afflict("stunned", 1.5)))] },
        trait("stout", "Stout", "Has been hit before and thought little of it.") { $0.add = [.armour: 2.5]; $0.rules = [Rule(.to(.hurt), if: [.chance(0.05)], .afflict("onguard", 5)), Rule(.to(.hurt), if: [.chance(0.05)], .other(.afflict("winded", 3)))] },
        trait("burning", "Burning", "Comes with its own gloves.") { $0.tags = [.hot]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.3)], .other(.afflict("burning", 5)))] },
        trait("freezing", "Freezing", "Never leave it on your tongue.") { $0.tags = [.cold]; $0.rules = [Rule(.by(.hurt), .cure("burning")), Rule(.by(.hurt), if: [.chance(0.2)], .other(.afflict("frozen", 3)))] },
        trait("sticky", "Sticky", "Nobody knows with what. Nobody asks.") { $0.rules = [Rule(.by(.hurt), if: [.chance(0.35)], .other(.cure("hasty"))), Rule(.by(.hurt), if: [.chance(0.35)], .other(.afflict("slowed", 5)))] },
        trait("dizzying", "Dizzying", "Hums in a key that does not exist.") { $0.rules = [Rule(.by(.hurt), if: [.chance(0.08)], .other(.afflict("confused", 2))), Rule(.by(.hurt), if: [.chance(0.15)], .other(.afflict("stunned", 2)))] },
        trait("venomous", "Venomous", "Do not lick. This keeps coming up.") { $0.tags = [.venomous]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.1)], .other(.afflict("swearing", 3))), Rule(.by(.hurt), if: [.chance(0.35)], .other(.afflict("poisoned", 8)))] },
        trait("everlasting", "Everlasting", "Will be here when the mountains have gone home.") { $0.rules = [Rule(.to(.dawn), .mood(0.02, "My grandchildren will drop this on their feet."))]; $0.affectedBy = ["material.starmetal", "material.moonstone"]; $0.affects = ["item.sword", "item.amulet"] },
        trait("clingy", "Clingy", "Cannot be put down. Has separation issues.") { $0.tags = [.cursed]; $0.add = [.charm: -2]; $0.affectedBy = ["spell.curse", "item.bonerattle"]; $0.rules = [Rule(.always, if: [.chance(0.004)], .afflict("afraid", 4)), Rule(.always, if: [.chance(0.004)], .mood(-0.05, "It hums when I sleep."), .afflict("nightmare", 40))] },
        trait("touched", "Touched by you", "Somebody very large held it for a moment.") { $0.tags = [.famous]; $0.rules = [Rule(.always, if: [.chance(0.005)], .afflict("enchanted", 20)), Rule(.always, if: [.chance(0.005)], .afflict("whispered", 20)), Rule(.always, .need(.belief, 0.01)), Rule(.to(.talked), .other(.need(.belief, 0.05)))]; $0.affectedBy = ["status.blessed", "status.whispered"] }]
    /// Everybody's things, in the order of the book.
    static let known = Lore.all(.item)
    static let graded: Set<String> = ["light", "sure", "quick", "hearty", "clever", "commanding", "keen", "honest", "heavy", "stout"], magic = ["burning", "freezing", "sticky", "dizzying", "venomous"]
    static func fits(_ q: String, _ s: Item.Slot) -> Bool { switch q { case "light", "sure": true; case "quick": s == .weapon || s == .ring || s == .amulet; case "hearty": s != .weapon; case "clever", "commanding", "keen": s == .ring || s == .amulet; case "honest", "heavy", "burning", "freezing", "sticky", "dizzying", "venomous": s == .weapon; case "stout": s == .helmet || s == .armour || s == .boots; default: true } }
    static let entries = items + materials + qualities

    /// Worth decides who keeps what: the metal first, the workmanship after.
    static func worth(_ i: Item) -> Int { let m = rank[i.material] ?? 1; var w = m * m * 3 + 5; if handling[i.kind]?.isSpecial == true { w += 120 }; for (q, n) in i.qualities { w += graded.contains(q) ? n * n * 6 : 60 }; return w }

    private static let first = ["Old", "Little", "Patient", "Second", "Honest", "Unpaid", "Midnight", "Gentle", "Overdue", "Quiet", "Stubborn", "Borrowed", "Final", "Sunday", "Loyal", "Crooked"]
    private static let last: [Item.Slot: [String]] = [.weapon: ["Argument", "Reminder", "Thunder", "Invoice", "Goodbye", "Splinter", "Answer", "Whisper", "Deadline", "Handshake", "Winter", "Opinion"], .helmet: ["Roof", "Kettle", "Forehead", "Dome", "Bucket", "Crownlet"], .armour: ["Barrel", "Wall", "Stove", "Turtle", "Cupboard", "Morning Coat"], .boots: ["Miles", "Puddles", "Doorsteps", "Echoes", "Long Way Home"], .ring: ["Promise", "Orbit", "Secret", "Small Moon", "Loop"], .amulet: ["Heartbeat", "Lamp", "Lullaby", "Pocket Sun", "Weather"]]
    static func name(_ i: Item, maker: String, _ d: inout Dice) -> String { let kind = Lore.find(.item, i.kind)?.name ?? i.kind, plain = "\(Lore.find(.material, i.material)?.name ?? i.material) \(kind.lowercased())"
        switch i.rarity { case .common: return plain; case .rare: return maker.isEmpty ? "Fine \(plain.lowercased())" : "\(maker)'s \(kind.lowercased())"
            case .epic: return "\(d.pick(first)!) \(d.pick(last[i.slot]!)!)"; case .legendary: let n = "The \(d.pick(first)!) \(d.pick(last[i.slot]!)!)"; return maker.isEmpty ? n : "\(n) of \(maker)" } }
}

extension GiftsDomain {
    /// Makes a thing. `tries`: coin tosses for its qualities, each success one grade more.
    @discardableResult public func forge(_ kind: String, of material: String, for holder: Item.Holder, by maker: BodyID? = nil, tries: Int = 0, qualities: [String: Int] = [:], _ r: Realm) -> Ref? {
        guard let e = Lore.find(.item, kind), let slot = Item.Slot(rawValue: e.group), let m = Lore.find(.material, material) else { return nil }
        if case let .being(id) = holder { guard r.isAlive(id), r.souls[id]?.items[slot].flatMap({ r.items[$0] })?.isClingy != true else { return nil } }
        var i = Item(id: r.ref(), kind: kind, slot: slot, name: "", material: material, holder: holder); i.qualities = qualities; i.made = r.years; let name = maker.flatMap { r.souls[$0]?.name } ?? ""; i.maker = name
        // A material pulls towards the qualities it is known for.
        let liked = m.affects.compactMap { $0.hasPrefix("quality.") ? String($0.dropFirst(8)) : nil }.filter { Things.fits($0, slot) }, open = Things.graded.sorted().filter { Things.fits($0, slot) }
        for _ in 0..<max(0, tries) where r.dice.roll() < 0.5 { guard let q = r.dice.roll() < 0.5 && !liked.isEmpty ? r.dice.pick(liked) : r.dice.roll() < 0.35 && !i.qualities.isEmpty ? i.qualities.keys.sorted().first : r.dice.pick(open) else { continue }; i.qualities[q] = Things.graded.contains(q) ? min(5, (i.qualities[q] ?? 0) + 1) : 1; r.note("quality." + q) }
        if i.rarity == .legendary { i.qualities["everlasting"] = 1 }
        i.isEverlasting = i.qualities["everlasting"] != nil; i.isClingy = i.qualities["clingy"] != nil; i.isTouched = i.qualities["touched"] != nil; i.worth = Things.worth(i); i.name = Things.name(i, maker: name, &r.dice)
        r.note(e.key); r.note(m.key); r.items[i.id] = i; if case let .being(id) = holder { r.give(i.id, to: id) } else { shelve(i.id, r) }
        if i.rarity == .legendary { r.record(name.isEmpty ? "\(i.name) is made." : "\(name) made \(i.name).", 0xF3CF55, at: maker.flatMap(r.place), in: .places, of: .item(i.id)); if let maker { r.souls[maker]?.renown += 40; r.cheer(maker, 0.4, "I will never make a better one."); r.tell(Tiding(.levelled, maker, at: r.place(maker))) } }
        return i.id }
    /// Onto a shelf of a village or the ground, out of whoever's hands it was in.
    func lay(_ item: Ref, _ to: Item.Holder, _ r: Realm) { guard var i = r.items[item] else { return }; r.heed(.item(item)); packs[item] = nil; if case let .being(o) = i.holder, r.souls[o]?.items[i.slot] == item { r.souls[o]!.items[i.slot] = nil; r.renew(o) }; i.holder = to; r.items[item] = i; shelve(item, r) }
    private func shelve(_ item: Ref, _ r: Realm) { switch r.items[item]?.holder { case let .ground(t)?: lying[t, default: []].append(item); case let .group(g)?: shelves[g, default: []].append(item); default: break } }
    /// Slung over the shoulder to be brought home, if there is room on the shelf; for his own people's things they make some.
    func mayTake(_ id: BodyID, _ i: Item, _ r: Realm) -> Bool { guard let s = r.souls[id], s.isGrown, case let v = s[.village], v != 0, let g = r.groups[v], g.ended == nil, s.statuses["fighting"] == nil, s.statuses["asleep"] == nil, Lore.urge[s.urge]?.layer != .now, !r.held.contains(id), !r.driven.contains(id), r.has(id, tag: .person) else { return false }
        return i.isLasting || (shelves[v] ?? []).filter { r.items[$0]?.slot == i.slot }.count < (dropped[i.id]?.village == v ? 6 : 4) }
    func pack(_ item: Ref, _ id: BodyID, _ r: Realm) { guard let i = r.items[item], case let .ground(t) = i.holder else { return }; r.heed(.item(item)); packs[item] = id; lying[t]?.removeAll { $0 == item }; r.itemsChanged = true; r.counts["picked up", default: 0] += 1
        let owner = dropped[item].flatMap { $0.village == r.souls[id]?[.village] ? $0.name : nil }; r.cheer(id, 0.03, owner.map { "This was \($0)'s. It is coming home with me." } ?? "Nobody seems to miss this.") }
    /// Whoever carries something lays it on the shelf once he is home, and beside himself if he never gets there.
    private func unpack(_ r: Realm) { for k in packs.keys.sorted() { let id = packs[k]!; guard let i = r.items[k], case .ground = i.holder else { packs[k] = nil; continue }
        guard r.isAlive(id), let p = r.place(id), let v = r.souls[id]?[.village], v != 0, r.groups[v]?.ended == nil else { if let t = r.place(id).flatMap(r.land.index) ?? r.souls[id]?.lastTile { lay(k, .ground(t), r) } else { packs[k] = nil; r.itemsChanged = true }; continue }
        guard r.owner(at: p) == v else { continue }; let was = dropped.removeValue(forKey: k); lay(k, .group(v), r); r.counts["brought home", default: 0] += 1
        guard let was, was.village == v, was.who != id else { continue }; let bearer = r.say(id)
        for o in r.members[v] ?? [] where o != id && r.isAlive(o) { guard let s = r.souls[o], let dead = was.who, s.lover == dead || s.friend == dead || s.mother == dead || s.father == dead else { continue }; r.cheer(o, 0.1, "\(bearer) brought home what \(was.name) was carrying."); r.feel(o, for: id, 0.2) }
        if i.rarity != .common { r.record("\(bearer) brought \(i.name) home to \(r.groups[v]!.name).\(was.name.isEmpty || i.name.contains(was.name) ? "" : " \(was.name) had carried it.")", 0xE8C15A, at: p, in: .places, of: .item(k), as: .own, also: v) } } }
    /// Once a second: where everything is, and what the weather is wearing away.
    func tidy(_ r: Realm, age: Bool = false) { if age, !packs.isEmpty { unpack(r) }; barracks.removeAll(keepingCapacity: true)
        for x in r.structures.values where x.group != 0 && x.kind == "barracks" && x.health > 0 && x.done >= 1 {
            if x.id < barracks[x.group] ?? .max { barracks[x.group] = x.id }
        }
        lying = [:]; shelves = [:]; var lost: [Ref] = [], loose: [Ref] = []
        for (k, i) in r.items { switch i.holder { case .ground: loose.append(k); case let .group(g): if r.groups[g]?.ended == nil, r.groups[g] != nil { shelves[g, default: []].append(k) } else { lost.append(k) }; case let .being(b): if r.souls[b]?.items[i.slot] != k { lost.append(k) } } }
        for g in shelves.keys { shelves[g]!.sort() }
        for k in lost.sorted() { guard let i = r.items[k] else { continue }; var at: Int?; switch i.holder { case let .being(b): at = r.place(b).flatMap(r.land.index) ?? r.souls[b]?.lastTile; case let .group(g): at = r.groups[g].flatMap { r.land.index($0.middle) }; case .ground: break }
            if i.isLasting, let at { r.items[k]!.holder = .ground(at); loose.append(k) } else { r.items[k] = nil } }
        let turn = Int(r.steps / 30)
        for k in loose.sorted() { guard packs[k] == nil, let i = r.items[k], case let .ground(t) = i.holder else { continue }
            if age, !i.isLasting { let damage = weathering(r.land[t])
                // What is broken already has nothing left to lose but its place in the grass.
                if i.wear == 0 ? r.dice.roll() < damage.loss : i.wear <= damage.loss {
                    r.items[k] = nil; r.counts[damage.cause, default: 0] += 1
                    if i.rarity.rawValue >= Entry.Rarity.epic.rawValue { r.record("\(i.name) \(damage.cause).", 0xB98254, at: r.land.middle(t), in: .places) }
                    continue
                }
                if i.wear > 0 { r.items[k]!.wear -= damage.loss }
            }
            lying[t, default: []].append(k)
            // Whoever walks right past it may take it along.
            if age, (Int(k) + turn) % 4 == 0 { var who: BodyID?; r.people.near(r.land.middle(t), 1.5) { if !$0.isDead, r.isAlive($0.id), mayTake($0.id, i, r) { who = $0.id }; return who == nil }; if let who { pack(k, who, r) } } }
        if !dropped.isEmpty { dropped = dropped.filter { if case .ground? = r.items[$0.key]?.holder { true } else { false } } } }

    /// What a second outside takes from a thing. In the grass it lasts for six years.
    private func weathering(_ tile: Tile) -> (loss: Float, cause: String) {
        if tile.cover == .etchant { return (0.25, "dissolved in etchant") }
        if tile.cover == .solder { return (0.2, "melted in solder") }
        if tile.fire >= 40 { return (Float(tile.fire) / 1024, "burned away") }
        if tile.water >= 8, !tile.isIce { return (0.008, "crumbled under water") }
        return (1 / 360, "weathered away") }

    /// What somebody would give for having it in his hand now: a broken one is worth little.
    func value(_ item: Ref?, _ r: Realm) -> Float { item.flatMap { r.items[$0] }.map { Float($0.worth) * (0.15 + 0.85 * $0.wear) } ?? 0 }
    /// Nil means the being can't wear gear. The directory needs all blocked
    /// slots; individual equipment decisions only need to inspect one slot.
    static func clingingSlots(_ id: BodyID, _ s: Soul, _ r: Realm, only slot: Item.Slot? = nil) -> UInt8? {
        guard s.isGrown, r.has(id, tag: .person) else { return nil }
        func clings(_ k: Ref) -> Bool { r.items[k]?.isClingy == true }
        if let slot { return s.items[slot].map(clings) == true ? slot.bit : 0 }
        var blocked: UInt8 = 0
        for (slot, item) in s.items where clings(item) { blocked |= slot.bit }
        return blocked
    }
    func canHold(_ id: BodyID, _ i: Item, _ r: Realm) -> Bool {
        guard let s = r.souls[id] else { return false }
        return Self.clingingSlots(id, s, r, only: i.slot) == 0
    }

    // MARK: Making and mending
    /// The piece he needs most, from the best his village can pay for. Nil: nothing worth making, or nothing to make it from.
    @discardableResult public func craft(by id: BodyID, village: Ref, _ r: Realm) -> Ref? { guard let s = r.souls[id], let v = r.groups[village] else { return nil }
        let custom = smithing(village, r), tries = 1 + Int(r.stats(id)[.wits] / 5) + (s.job == "smith" ? 3 : 0) + custom.extra + (r.has(status: "inspired", id) ? 2 : 0)
        let slots = Item.Slot.allCases.sorted { (value(s.items[$0], r), Item.Slot.allCases.firstIndex(of: $0)!) < (value(s.items[$1], r), Item.Slot.allCases.firstIndex(of: $1)!) }
        for slot in slots { if s.items[slot].flatMap({ r.items[$0] })?.isClingy == true { continue }
            let all = Things.known.filter { $0.group == slot.rawValue }, plain = all.filter { e in !(Things.handling[e.id]?.isSpecial ?? !Things.items.contains(where: { i in i.id == e.id })) }
            var wanted = plain.filter { custom.ways.contains(Things.handling[$0.id]?.way ?? "") }; if wanted.isEmpty { wanted = plain }
            // Half the time a village with a secret tries the secret.
            let secret = all.filter { e in !plain.contains { $0.id == e.id } && (custom.ways.contains("forge." + e.id) || custom.ways.contains(Things.handling[e.id]?.way ?? "forge.odd") || r.has(id, tag: .mage) && Things.handling[e.id]?.way == "forge.staves") }; if !secret.isEmpty, r.dice.roll() < 0.5 { wanted = secret }
            guard let kind = r.dice.pick(wanted) else { continue }
            for m in Things.materials.reversed() where Things.isMade(kind, of: m.id) { var cost = kind.takes; for (g, n) in m.takes { cost[g, default: 0] += slot == .armour ? n * 3 : slot == .ring || slot == .amulet ? n : n * 2 }
                if slot == .ring || slot == .amulet { cost[.glass, default: 0] += 1 }; guard cost.allSatisfy({ v.goods[$0.key] ?? 0 >= $0.value }) else { continue }
                let r0 = Things.rank[m.id]!, plainWorth = Float(r0 * r0 * 3 + 5 + (Things.handling[kind.id]?.isSpecial == true ? 120 : 0)); let isForStore = plainWorth <= value(s.items[slot], r) * 1.1
                if isForStore, (shelves[village] ?? []).filter({ r.items[$0]?.slot == slot }).count >= 4 { break }
                if isForStore, plainWorth < 30 { break }
                for (g, n) in cost { r.groups[village]!.goods[g]! -= n }
                let made = forge(kind.id, of: m.id, for: .group(village), by: id, tries: tries, r)
                if let made, r.has(status: "blessed", id) || r.has(status: "whispered", id), r.dice.roll() < 0.2 { var item = r.items[made]!; item.qualities["touched"] = 1; item.isTouched = true; item.worth = Things.worth(item); r.items[made] = item }
                if let made, !isForStore || value(made, r) > value(s.items[slot], r) { swap(id, made, r) }
                r.counts["made", default: 0] += 1; r.cheer(id, 0.08, "It fits. I made it and it fits."); return made } }
        return nil }
    /// Takes it up and puts the old one where the new one came from.
    func swap(_ id: BodyID, _ item: Ref, _ r: Realm) { guard let i = r.items[item], canHold(id, i, r) else { return }; if let old = r.souls[id]?.items[i.slot], old != item { let v = r.souls[id]![.village]; if v != 0, r.groups[v]?.ended == nil { lay(old, .group(v), r) } else if let t = r.place(id).flatMap(r.land.index) { lay(old, .ground(t), r) } }
        switch i.holder { case let .ground(t): lying[t]?.removeAll { $0 == item }; case let .group(g): shelves[g]?.removeAll { $0 == item }; case .being: break }; packs[item] = nil; r.give(item, to: id) }
    /// Back to new, for one piece of what it is made of.
    @discardableResult public func repair(by id: BodyID, village: Ref, _ r: Realm) -> Bool { guard let s = r.souls[id] else { return false }
        for slot in Item.Slot.allCases { guard let k = s.items[slot], let i = r.items[k], i.wear < 0.5, let good = Lore.find(.material, i.material)?.takes.keys.first, r.groups[village]?.goods[good] ?? 0 >= 1 else { continue }
            r.groups[village]!.goods[good]! -= 1; r.items[k]!.wear = 1; r.renew(id); r.counts["mended", default: 0] += 1; r.cheer(id, 0.05, "Good as new. Better: it has a story."); return true }
        return false }
    func smithing(_ village: Ref, _ r: Realm) -> (ways: Set<String>, extra: Int) { r.parts.reduce(into: (ways: Set<String>(), extra: 0)) { let x = $1.smithing(in: village, r); $0.ways.formUnion(x.ways); $0.extra += x.extra } }

    // MARK: Wear, deeds, last wills
    /// Hard things grind down soft ones, on both sides of a blow.
    func wearDown(_ t: Tiding, _ r: Realm) { guard let hit = t.who, let by = t.other, let c = t.cause, [.claw, .bite, .bullet, .crush].contains(c) else { return }
        let blade = r.souls[by]?.items[.weapon], worn = [Item.Slot.armour, .helmet, .boots].compactMap { r.souls[hit]?.items[$0] }, coat = r.dice.pick(worn)
        let hard = { (k: Ref?) -> Float in Float(k.flatMap { r.items[$0] }.flatMap { Things.rank[$0.material] } ?? 1) }
        if let blade { use(blade, 0.008 * (1 + hard(coat) / hard(blade)), by, r) }; if let coat { use(coat, 0.008 * (1 + hard(blade) / hard(coat)), hit, r) } }
    func use(_ item: Ref, _ share: Float, _ id: BodyID, _ r: Realm) { guard let i = r.items[item], !i.isEverlasting, i.wear > 0 else { return }; r.items[item]!.wear = max(0, i.wear - share); guard r.items[item]!.wear == 0 else { return }
        r.renew(id); r.counts["broken", default: 0] += 1; r.cheer(id, -0.15, "It broke. It was fine a second ago."); if i.rarity != .common { r.record("\(i.name) breaks in the hands of \(r.say(id)).", 0x8A8F98, at: r.place(id), of: .item(item), as: i.rarity.rawValue >= Entry.Rarity.epic.rawValue ? .world : .own) } }
    /// A weapon grows with its deeds: after ten kills it has a name, and later it is a legend.
    func renown(_ t: Tiding, _ r: Realm) { guard let by = t.other, let w = r.souls[by]?.items[.weapon], var i = r.items[w] else { return }; i.kills += 1; let grade = i.kills == 10 || i.kills == 25 || i.kills == 50 || i.kills == 100
        if grade { let q = i.qualities.keys.filter(Things.graded.contains).sorted().max { i.qualities[$0]! < i.qualities[$1]! } ?? "heavy"; i.qualities[q] = min(5, (i.qualities[q] ?? 1) + 1); let was = i.rarity == .common && !i.isTouched ? "the " + i.name.lowercased() : i.name, old = i.name; if i.rarity == .legendary { i.qualities["everlasting"] = 1; i.isEverlasting = true }; i.worth = Things.worth(i); if i.rarity != .common, !i.isTouched { i.name = Things.name(i, maker: r.souls[by]?.name ?? "", &r.dice) }
            if i.name != old { r.record("After \(i.kills) kills \(was) is called \(i.name).", 0xF3CF55, at: t.at, of: .item(w), as: i.rarity.rawValue >= Entry.Rarity.epic.rawValue ? .world : .own) } }
        r.items[w] = i; if grade { r.renew(by) } }
    /// The killer takes what is better than his own. The rest lies where he fell, at home too, until somebody picks it up.
    func inherit(_ t: Tiding, _ r: Realm) { guard let id = t.who, let s = r.souls[id], !s.items.isEmpty else { return }; let killer = t.other.flatMap { r.isAlive($0) ? $0 : nil }, tile = t.at.flatMap(r.land.index) ?? s.lastTile
        for slot in Item.Slot.allCases { guard let k = s.items[slot], let i = r.items[k] else { continue }
            if let killer, canHold(killer, i, r), value(k, r) > value(r.souls[killer]?.items[slot], r) * 1.1 { swap(killer, k, r); r.items[k]!.isClingy = i.isClingy; if i.rarity.rawValue >= Entry.Rarity.epic.rawValue { r.record("\(r.say(killer)) took \(i.name) from \(s.called), who no longer needs it.", 0xE88A3A, at: t.at, of: .item(k)) } }
            else if let tile { lay(k, .ground(tile), r); dropped[k] = Dropped(who: id, name: s.displayName, village: s[.village]) } else { r.souls[id]!.items[slot] = nil; r.items[k] = nil } } }
    /// Whoever comes into the world with a tool in hand, as its kind does: the weapon named by its species.
    func arm(_ id: BodyID, _ r: Realm) { guard r.isAlive(id), let s = r.souls[id], s.isGrown, let e = Lore.find(.species, s.species) else { return }; for k in e.affects where k.hasPrefix("item.") { let kind = String(k.dropFirst(5)); guard let slot = Lore.find(.item, kind).flatMap({ Item.Slot(rawValue: $0.group) }), r.souls[id]!.items[slot] == nil else { continue }
        if let i = forge(kind, of: r.dice.roll() < 0.3 ? "brass" : "copper", for: .being(id), tries: 1, r) { r.items[i]!.made = r.years - 10 } } }

    // MARK: Pages
    func itemPage(_ k: Ref, _ r: Realm) -> [Page.Section] { guard let i = r.items[k] else { return [] }; let kind = Lore.find(.item, i.kind), stuff = Lore.find(.material, i.material); var at: Page.Line
        switch i.holder { case let .being(b): at = .init("Carried by", r.souls[b]?.displayName ?? "somebody", link: .being(b)); case let .group(g): at = .init("Stored in", r.groups[g]?.name ?? "a village", link: .group(g)); case let .ground(t): if let by = packs[k] { at = .init("On its way home with", r.say(by), link: .being(by)) } else { at = .init("Lies on the ground", link: .tile(t)) } }
        if case let .ground(t) = i.holder, packs[k] == nil, !i.isLasting { at = .init("Wearing away outside", link: .tile(t)) }
        let grades = ["common", "rare", "epic", "legendary"], kinds = Lore.all(.item).filter { $0.group == i.slot.rawValue }.map { (id: $0.id, name: $0.name) }
        let cells = Lore.all(.quality).filter { Things.fits($0.id, i.slot) }.map { q in Page.Cell(q.id, q.name + (i.qualities[q.id].map { Things.graded.contains(q.id) ? " \($0)" : "" } ?? ""), q.line, colour: i.qualities[q.id] == nil ? 0x4F5561 : Things.graded.contains(q.id) ? 0x5FC9D6 : 0xA35BC9, glow: i.qualities[q.id] == nil ? 0 : 1) }
        var numbers: [Page.Line] = []; for s in Stat.allCases { let n = (kind?.add[s] ?? 0) + (i.slot.takes(s) ? stuff?.add[s] ?? 0 : 0) + i.qualities.reduce(0) { $0 + (Lore.find(.quality, $1.key)?.add[s] ?? 0) * Float($1.value) }; if n != 0 { numbers.append(.init("\(s)".capitalized, (n > 0 ? "+" : "") + String(format: abs(n) < 1 ? "%.2f" : "%.0f", n))) } }
        let breakCase: [Page.Line] = i.kind == "soulcase" && i.wear > 0 ? [.init("Break the soul case", power: "gifts.edit.break", control: .button)] : []
        let told = r.history.filter { $0.subject == .item(k) }.suffix(20).map { Page.Line($0.text, Words.date($0.year), colour: $0.colour) }
        return [Page.Section("About", tab: "Thing", [.init("Name", i.name, colour: Item.colour(i.rarity), power: "gifts.edit.name", control: .text(i.name)), .init("Kind", kind?.name ?? i.kind, power: "gifts.edit.kind", control: .choice(kinds, now: [i.kind], many: false)), .init("Material", stuff?.name ?? i.material, power: "gifts.edit.material", control: .choice(Things.materials.map { (id: $0.id, name: $0.name) }, now: [i.material], many: false)),
                .init("Rarity", grades[i.rarity.rawValue], colour: Item.colour(i.rarity)), .init("Condition", i.wear == 0 ? "broken" : "", bar: i.wear), .init("Worth", "\(i.worth)"), .init("Kills", "\(i.kills)"), at] + breakCase),
            Page.Section("What it does", tab: "Thing", numbers), Page.Section("Qualities", tab: "Workbench", blocks: [.board(cells, across: 6, power: "gifts.edit.quality"), .lines([.init("Mend it", power: "gifts.edit.mend", control: .button), .init("Try again, a little", power: "gifts.edit.small", control: .button), .init("Try again, thoroughly", power: "gifts.edit.large", control: .button), .init("Turn into something similar", power: "gifts.edit.similar", control: .button), .init("Never wears out", power: "gifts.edit.everlasting", control: .toggle(i.isEverlasting)), .init("Cannot be put down", power: "gifts.edit.clingy", control: .toggle(i.isClingy)), .init("Favourite", power: "gifts.edit.favourite", control: .toggle(i.isFavourite))])]),
            Page.Section("Its story", tab: "Story", [.init("Made", (i.maker.isEmpty ? "by nobody knows whom" : "by " + i.maker) + ", year \(Int(i.made))")] + i.past.enumerated().map { n, who in .init(n == 0 ? "First carried by" : "Then", who.isEmpty ? "somebody without a name" : who) } + told)] }
    func gearPage(_ id: BodyID, _ r: Realm) -> [Page.Section] { guard let s = r.souls[id] else { return [] }; var gear: [Page.Line] = []
        for slot in Item.Slot.allCases { if let k = s.items[slot], let i = r.items[k] { gear.append(.init(slot.rawValue.capitalized, i.name + (i.wear == 0 ? " (broken)" : ""), bar: i.wear, colour: Item.colour(i.rarity), link: .item(k))) } }
        let arts = r.build(id)?.arts ?? []; var out: [Page.Section] = gear.isEmpty ? [] : [Page.Section("Gear", tab: "Gear", gear)]
        if !arts.isEmpty { out.append(Page.Section("Spells and moves", tab: "Gear", arts.compactMap { a in Lore.find(.spell, a).map { e in Page.Line(e.name, "\(Spells.all[a].map { Int($0.cost) } ?? 0) sparks") } ?? Lore.find(.move, a).map { Page.Line($0.name, $0.line) } } + [.init("Puff", bar: s.puff), .init("Spark", bar: s.spark)])) }
        return out }
    func itemList(_ r: Realm) -> [Page.Line] { r.items.values.filter { $0.rarity.rawValue > 0 || $0.isFavourite || $0.isTouched }.sorted { ($0.isFavourite ? 1 : 0, $0.worth, $1.id) > ($1.isFavourite ? 1 : 0, $1.worth, $0.id) }.prefix(200).map { i in
        let who: String = switch i.holder { case let .being(b): r.souls[b]?.displayName ?? ""; case let .group(g): r.groups[g]?.name ?? ""; case .ground: "nobody" }; return Page.Line(i.name, who, bar: i.wear, colour: Item.colour(i.rarity), link: .item(i.id)) } }
    /// The workbench. `hit` is the item.
    func editItem(_ s: Stroke, _ what: String, _ r: Realm) -> String? { guard case let .item(k)? = s.hit, var i = r.items[k] else { return "Choose a thing first." }; r.heed(.item(k)); if case let .being(o) = i.holder { r.heed(.being(o)) }
        func again(_ tries: Int) { let old = i.qualities.filter { !Things.graded.contains($0.key) }; i.qualities = old; let open = Things.graded.sorted().filter { Things.fits($0, i.slot) }; for _ in 0..<tries { if let q = r.dice.pick(open), r.dice.roll() < 0.6 { i.qualities[q] = min(5, (i.qualities[q] ?? 0) + 1) } } }
        switch what { case "name": guard let t = s.value?.text, !t.isEmpty else { return nil }; i.name = String(t.prefix(40)); case "kind": guard let t = s.value?.text ?? s.value?.list?.first, Lore.find(.item, t)?.group == i.slot.rawValue else { return nil }; i.kind = t; i.name = Things.name(i, maker: i.maker, &r.dice)
            case "material": guard let t = s.value?.text ?? s.value?.list?.first, Things.rank[t] != nil else { return nil }; i.material = t; if i.rarity == .common { i.name = Things.name(i, maker: "", &r.dice) }
            case "quality": guard case let .cell(_, q)? = s.value, Lore.find(.quality, q) != nil, Things.fits(q, i.slot) else { return nil }; let now = i.qualities[q] ?? 0; if now >= (Things.graded.contains(q) ? 5 : 1) { i.qualities[q] = nil } else { i.qualities[q] = now + 1 }; i.isEverlasting = i.qualities["everlasting"] != nil; i.isClingy = i.qualities["clingy"] != nil
            case "break": guard i.kind == "soulcase" else { return nil }; if case let .being(id) = i.holder { r.souls[id]?.items[i.slot] = nil; r.renew(id) }; r.items[k] = nil; return "The ticking stops."
            case "give", "remove":
                if case .being = i.holder, i.isClingy { return "It cannot be put down." }
                if what == "give", case let .being(id)? = s.from {
                    guard r.isAlive(id), canHold(id, i, r) else { return "They cannot wear that." }
                    if i.holder == .being(id) { return "They have it already." }
                    // The swap puts down their old gear before give records the wearer.
                    r.heed(.being(id)); swap(id, k, r)
                } else {
                    if what == "give", case let .tile(t)? = s.from, r.land.tiles.indices.contains(t) {
                        lay(k, .ground(t), r)
                    } else if what == "remove" {
                        if case let .being(id) = i.holder, r.souls[id]?.items[i.slot] == k {
                            r.souls[id]?.items[i.slot] = nil; r.renew(id)
                        }
                        r.items[k] = nil
                    } else { return "Choose somebody or a place." }
                    switch i.holder {
                    case let .ground(t): lying[t]?.removeAll { $0 == k }
                        if r.items[k]?.holder == .ground(t) { shelve(k, r) }
                    case let .group(g): shelves[g]?.removeAll { $0 == k }
                    case .being: break
                    }
                }
                r.items[k]?.isTouched = true
                r.tell(Tiding(.touched, word: "item", subject: .item(k)))
                return nil
            case "mend": i.wear = 1; case "small": again(2); i.name = Things.name(i, maker: i.maker, &r.dice); case "large": again(12); i.name = Things.name(i, maker: i.maker, &r.dice)
            case "similar": let all = Lore.all(.item).filter { $0.group == i.slot.rawValue && $0.id != i.kind && Things.isMade($0, of: i.material) }; if let e = r.dice.pick(all) { i.kind = e.id } else { let m = Things.materials.filter { Things.isMade(Lore.find(.item, i.kind)!, of: $0.id) && $0.id != i.material }; i.material = r.dice.pick(m)?.id ?? i.material }; i.name = Things.name(i, maker: i.maker, &r.dice)
            case "everlasting": i.isEverlasting = s.value?.isOn ?? !i.isEverlasting; i.qualities["everlasting"] = i.isEverlasting ? 1 : nil; case "clingy": i.isClingy = s.value?.isOn ?? !i.isClingy; i.qualities["clingy"] = i.isClingy ? 1 : nil
            case "favourite": i.isFavourite = s.value?.isOn ?? !i.isFavourite; r.items[k] = i; return i.isFavourite ? "You keep an eye on it." : "One of many again."; default: return nil }
        i.isTouched = true; i.qualities["touched"] = 1; i.worth = Things.worth(i); r.items[k] = i; if case let .being(id) = i.holder { r.renew(id) }; r.tell(Tiding(.touched, word: "item", subject: .item(k))); return "\(i.name), as you wish." }
}
