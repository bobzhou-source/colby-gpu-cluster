import Foundation

// What ground, covers, plants and vents do to the living, and what a country gives to those who begin there.
extension LandDomain {
    public static let entries: [Entry] = biomes + bornMarks + ways + covers + growths + elements + landmarks

    /// Rules of the country for whoever stands there, once a second each.
    private static func rules(_ b: Biome) -> [Rule] { let stranger: [Rule.If] = [.not(.trait(b.bornTrait))]; switch b {
        case .none: return []
        case .meadow: return [Rule(.always, if: [.trait(b.bornTrait)], .need(.safety, 0.02)), Rule(.always, if: [.chance(0.02)], .mood(0.03, "Grass between the toes.")), Rule(.always, if: [.need(.safety, below: 0.5)], .need(.safety, 0.02))]
        case .mosswood: return [Rule(.always, if: [.healthBelow(0.6), .me(.living)], .health(0.6, .hand)), Rule(.always, if: [.chance(0.01)], .need(.sleep, 0.06), .mood(0.03, "The moss moved over for me."))]
        case .blossom: return [Rule(.always, if: [.trait(b.bornTrait), .status("inlove")], .need(.company, 0.04)), Rule(.always, if: [.me(.person), .chance(0.006)], .afflict("inlove", 40), .mood(0.08, "There is a petal in my tea.")), Rule(.always, if: [.chance(0.05)], .need(.company, 0.03))]
        case .reedmarsh: return [Rule(.always, if: stranger + [.not(.me(.swimming))], .afflict("slowed", 2)), Rule(.always, if: stranger + [.me(.living), .chance(0.003)], .afflict("sick", 25), .mood(-0.05, "It kept my boot."))]
        case .cableJungle: return [Rule(.always, if: [.me(.mechanical)], .need(.current, 0.04)), Rule(.always, if: stranger + [.not(.me(.mechanical)), .me(.wet), .chance(0.03)], .health(-2, .shock), .afflict("stunned", 1))]
        case .coolantFen: return [Rule(.always, .cure("burning")), Rule(.always, if: [.me(.hot)], .health(-1, .frost)), Rule(.always, if: [.status("angry"), .chance(0.2)], .cure("angry"))]
        case .emberfield: return [Rule(.always, if: stranger + [.not(.me(.hot)), .not(.trait("fireproof"))], .health(-0.6, .burn)), Rule(.always, if: stranger + [.not(.me(.hot)), .not(.trait("fireproof")), .chance(0.06)], .afflict("burning", 4)), Rule(.always, .need(.warmth, 0.1)), Rule(.always, if: [.me(.hot), .chance(0.3)], .health(1, .burn))]
        case .fanDunes: return [Rule(.always, if: stranger + [.not(.me(.hot))], .afflict("slowed", 2)), Rule(.always, if: [.me(.mage), .chance(0.05)], .afflict("inspired", 12)), Rule(.always, if: stranger + [.me(.living), .chance(0.02)], .need(.sleep, -0.04))]
        case .toadstool: return [Rule(.always, if: stranger + [.chance(0.004), .me(.living), .not(.me(.plant))], .afflict("confused", 8), .mood(0.1, "The mushroom made a good point.")), Rule(.always, if: [.night, .chance(0.05)], .need(.safety, 0.05))]
        case .glasswood: return [Rule(.always, if: [.me(.magic)], .health(0.5, .hand)), Rule(.always, if: [.me(.wolfish), .chance(0.05)], .health(-3, .claw)), Rule(.always, if: [.chance(0.01)], .mood(0.04, "The trees are humming in thirds."))]
        case .frostrack: return [Rule(.always, if: stranger + [.not(.me(.cold)), .not(.me(.hot))], .need(.warmth, -0.03)), Rule(.always, if: stranger + [.need(.warmth, below: 0.15), .chance(0.1)], .afflict("frozen", 5)), Rule(.always, if: [.me(.mechanical)], .afflict("hasty", 2))]
        case .cloudbed: return [Rule(.always, if: [.me(.living), .chance(0.1)], .health(1, .hand), .need(.sleep, 0.03)), Rule(.always, if: [.me(.cursed), .chance(0.05)], .cure("cursed")), Rule(.always, if: [.me(.undead)], .health(-1.5, .burn))]
        case .clockOrchard: return [Rule(.always, if: [.chance(0.01), .me(.person)], .afflict("hasty", 10), .mood(-0.02, "Am I late? I feel late."))]
        case .lanternHollow: return [Rule(.always, if: [.chance(0.02)], .cure("cursed"), .afflict("blessed", 20)), Rule(.always, if: [.night], .need(.safety, 0.04)), Rule(.always, if: [.chance(0.01), .me(.living)], .ground(.magic, 0.2, radius: 1))]
        case .nightGarden: return [Rule(.always, if: stranger + [.not(.me(.undead)), .not(.me(.cursed)), .not(.me(.holy)), .chance(0.01)], .afflict("cursed", 60)), Rule(.always, if: [.me(.undead)], .health(1, .curse)), Rule(.always, if: stranger + [.me(.person)], .need(.safety, -0.04))]
        case .carcosa: return [Rule(.always, if: [.me(.person), .not(.trait("strongminded")), .chance(0.006)], .afflict("mad", 25)), Rule(.always, if: [.me(.person), .chance(0.01)], .afflict("dreaming", 15), .need(.belief, 0.1)), Rule(.always, if: [.me(.holy), .chance(0.05)], .health(-1, .curse))]
        case .abyssShore: return [Rule(.always, if: [.me(.swimming)], .health(0.5, .hand)), Rule(.always, if: [.me(.person), .chance(0.003)], .money(3), .mood(0.08, "The tide left me a present. It has buttons.")), Rule(.always, if: [.night, .me(.person), .not(.trait("strongminded")), .chance(0.002)], .afflict("lured", 12))]
        case .rustland: return [Rule(.always, if: stranger + [.me(.living), .chance(0.01)], .afflict("sick", 20), .ground(.taint, 0.04, radius: 0)), Rule(.always, if: [.me(.thief), .chance(0.01)], .money(2), .mood(0.04, "One person's junk is also my junk.")), Rule(.always, if: [.me(.metal), .chance(0.02)], .health(-1, .etch))]
        case .drywire: return [Rule(.always, if: [.me(.hot), .chance(0.2)], .ground(.fire, 0.4, radius: 0)), Rule(.always, if: [.me(.beast), .chance(0.1)], .afflict("hasty", 3)), Rule(.always, if: [.status("charged"), .chance(0.2)], .ground(.fire, 0.4, radius: 0))]
        case .copperleaf: return [Rule(.always, if: [.me(.person), .chance(0.01)], .mood(0.05, "Crunch. Crunch. Crunch.")), Rule(.always, if: [.status("angry"), .chance(0.1)], .cure("angry")), Rule(.always, if: [.me(.mechanical)], .need(.current, 0.02))]
        case .sweetworks: return [Rule(.always, if: [.me(.living), .chance(0.02)], .afflict("hasty", 8), .need(.food, 0.05)), Rule(.always, if: [.me(.insect), .chance(0.1)], .health(2, .hand)), Rule(.always, if: [.me(.child), .chance(0.02)], .mood(0.12, "The ground is LIQUORICE."))]
        case .clovehill: return [Rule(.always, if: [.trait("vampirism")], .health(-5, .burn), .need(.safety, -0.3)), Rule(.always, if: [.status("sick"), .chance(0.08)], .cure("sick")), Rule(.always, if: [.status("infected"), .chance(0.04)], .cure("infected"))]
        case .brightgrove: return [Rule(.always, if: [.me(.mechanical)], .need(.current, 0.05)), Rule(.always, if: [.status("asleep"), .chance(0.03)], .cure("asleep")), Rule(.always, if: [.me(.living), .chance(0.01)], .need(.sleep, 0.08), .mood(0.02, "I am so awake."))]
        case .oldServers: return [Rule(.always, if: [.me(.person), .chance(0.004)], .afflict("inspired", 20), .tell(.learned)), Rule(.always, if: [.me(.stone), .chance(0.2)], .health(2, .hand)), Rule(.always, if: [.me(.mechanical), .chance(0.02)], .need(.belief, 0.1))]
        case .portfield: return [Rule(.always, if: [.me(.mage), .chance(0.05)], .afflict("charged", 8)), Rule(.always, if: [.chance(0.01), .me(.person)], .afflict("confused", 5))]
        case .luckyfield: return [Rule(.always, if: [.me(.person), .chance(0.008)], .money(4), .mood(0.08, "A coin! Face up!")), Rule(.always, if: [.me(.cursed), .chance(0.04)], .cure("cursed")), Rule(.always, if: [.healthBelow(0.3), .chance(0.25)], .health(5, .hand))] } }
    private static let biomes: [Entry] = Biome.real.map { b in let x = b.info; return Entry(.biome, "\(b)", x.title, x.line) { e in e.tags = x.tags; e.rules = rules(b); e.group = "Countries"
        e.gives = [x.fruit: 1]; for (g, n) in x.timber { e.gives[g, default: 0] += n }; if let f = x.flowerGood { e.gives[f, default: 0] += 1 }
        e.affects = ["trait." + b.bornTrait, "culture." + b.customID]; e.affectedBy = ["cover.etchant", "cover.solder"] + (x.burns > 0 ? ["ground.fire"] : []) + (x.age.map { ["age." + $0.rawValue] } ?? []) } }

    /// The mark of a country: what is a trap for strangers is home to these.
    private static let bornMarks: [Entry] = Biome.real.map { b in let x = b.info
        let (name, line, add, times, tags, home): (String, String, [Stat: Float], [Stat: Float], Tags, Rule.Then) = switch b {
        case .none: ("", "", [:], [:], [], .money(0))
        case .meadow: ("Meadow-born", "Whistles with a blade of grass, constantly.", [.health: 8], [.pace: 1.05], [], .mood(0.04, "It smells of home."))
        case .mosswood: ("Moss-born", "Slow to anger, slower to breakfast.", [.health: 15, .will: 1], [.healing: 1.2], [], .health(2, .hand))
        case .blossom: ("Blossom-born", "People keep handing them flowers.", [.charm: 3], [.fertility: 1.15], [], .need(.company, 0.1))
        case .reedmarsh: ("Marsh-born", "Knows where the boots go.", [.stealth: 2], [.healing: 1.3], [.wet], .need(.safety, 0.1))
        case .cableJungle: ("Vine-born", "Climbs first, asks later.", [.critical: 0.05], [.haste: 1.08], [], .afflict("hasty", 6))
        case .coolantFen: ("Fen-born", "Has never once been flustered.", [.will: 2], [.puff: 1.1], [.cold], .cure("burning"))
        case .emberfield: ("Ember-born", "Uses the stove as a pillow.", [.damage: 3], [:], [.hot], .health(2, .burn))
        case .fanDunes: ("Dune-born", "Reads the wind and corrects it.", [.sight: 2, .accuracy: 0.05], [.hunger: 0.9], [.dry], .need(.sleep, 0.05))
        case .toadstool: ("Cap-born", "Hears the mushrooms and is on first-name terms.", [.spark: 8], [.healing: 1.2], [], .afflict("inspired", 8))
        case .glasswood: ("Glass-born", "Perfect pitch, sharp elbows.", [.damage: 4, .criticalHit: 0.2], [.health: 0.95], [.sharp], .need(.belief, 0.05))
        case .frostrack: ("Frost-born", "Wears a scarf only for the look of it.", [.armour: 3], [:], [.cold], .need(.warmth, 0.1))
        case .cloudbed: ("Cloud-born", "Lands on their feet, softly, and bows.", [.wits: 2], [.mass: 0.8], [.holy], .health(2, .hand))
        case .clockOrchard: ("Clock-born", "Arrives before being invited.", [.wits: 1], [.lifespan: 1.3], [], .need(.sleep, 0.08))
        case .lanternHollow: ("Lantern-born", "Lamps lean toward them.", [.spark: 12], [.sight: 1.1], [.bright], .afflict("blessed", 8))
        case .nightGarden: ("Night-born", "Sleeps badly, wakes up well after midnight.", [.stealth: 3, .damage: 2], [.fertility: 0.9], [.dark], .health(2, .curse))
        case .carcosa: ("Lake-born", "Has seen the second act.", [.spark: 10, .will: 2, .charm: -2], [:], [.mad], .need(.belief, 0.1))
        case .abyssShore: ("Tide-born", "Smells of salt and good decisions about boats.", [.puff: 15], [:], [.swimming], .need(.food, 0.02))
        case .rustland: ("Rust-born", "Immune to most things, including advice.", [.health: 10, .charm: -2], [:], [.filthy], .cure("sick"))
        case .drywire: ("Wire-born", "Runs like something behind them is on fire. Often it is.", [:], [.pace: 1.12], [.dry], .afflict("hasty", 5))
        case .copperleaf: ("Copper-born", "Rakes leaves to relax.", [.diplomacy: 2, .stewardship: 1], [:], [], .cure("angry"))
        case .sweetworks: ("Sugar-born", "Cannot be reasoned with before noon.", [.health: 10], [.hunger: 1.15, .mass: 1.15], [.sweet], .need(.food, 0.04))
        case .clovehill: ("Clove-born", "Beloved at a distance.", [.health: 10, .charm: -1], [:], [.garlic], .cure("infected"))
        case .brightgrove: ("Bright-born", "Finishes your sentences, correctly.", [.wits: 3], [:], [.sour], .need(.current, 0.08))
        case .oldServers: ("Stone-born", "Takes the long view and stands in it.", [.armour: 5, .health: 15], [.pace: 0.94], [.stone], .health(2, .hand))
        case .portfield: ("Port-born", "Is usually behind you.", [.stealth: 2, .spark: 6], [.size: 0.92], [.magic], .afflict("charged", 5))
        case .luckyfield: ("Lucky-born", "Has never paid for a drink or stepped in anything.", [.critical: 0.08], [:], [.lucky], .money(1)) }
        return Entry(.trait, b.bornTrait, name, line) { e in e.group = "Birthplace"; e.tags = tags; e.add = add; e.times = times; e.inherited = 0.25; e.affectedBy = ["biome.\(b)"]
            e.rules = [Rule(.always, if: [.biome(b), .chance(0.05)], home), Rule(.always, if: [.not(.biome(b)), .me(.person), .chance(0.0004)], .mood(-0.06, "I miss the \(x.title.lowercased())."))]; e.affects = b == .none ? [] : ["biome.\(b)"].filter { _ in b.info.adaptation == b.bornTrait } } }

    /// What a people makes of where it began.
    private static let ways: [Entry] = Biome.real.map { b in
        let (name, line, add, times, regard, rule): (String, String, [Stat: Float], [Stat: Float], [Tag: Float], Rule) = switch b {
        case .none: ("", "", [:], [:], [:], Rule(.always))
        case .meadow: ("Picnics", "Every treaty is signed on a blanket.", [.diplomacy: 1], [.fertility: 1.05], [.outcast: 0.1], Rule(.by(.ate), if: [.chance(0.2)], .need(.company, 0.1), .mood(0.04, "Someone brought pickles.")))
        case .mosswood: ("Asking the Trees", "No tree is felled without a short apology.", [.loyalty: 5], [.healing: 1.05], [.plant: 0.2], Rule(.seen(.burnt), .mood(-0.2, "They burnt the old one."), .afflict("angry", 10)))
        case .blossom: ("Flower Post", "Letters are pressed, scented and late.", [.charm: 2], [:], [.kind: 0.15], Rule(.to(.fellInLove), .mood(0.2, "The whole street knew before I did."), .renown(1)))
        case .reedmarsh: ("Stilt Manners", "Do not splash the neighbours.", [.stealth: 1], [:], [.wet: 0.15], Rule(.seen(.flooded), .mood(0.05, "Finally, a proper high street.")))
        case .cableJungle: ("Swinging Greetings", "Handshakes take place at some height.", [.reach: 0.1], [.haste: 1.04], [.beast: 0.1], Rule(.by(.hunted), .mood(0.1, "Did you see that swing?"), .renown(1)))
        case .coolantFen: ("Counting to Ten", "Arguments are adjourned until everyone has sat in the pool.", [.diplomacy: 2], [.damage: 0.95], [.mad: 0.05], Rule(.to(.hurt), if: [.chance(0.2)], .cure("angry"), .feel(0.02)))
        case .emberfield: ("Hot Tempers", "A meeting without shouting is a rehearsal.", [.warfare: 2, .diplomacy: -1], [.damage: 1.05], [.hot: 0.2, .cold: -0.15], Rule(.to(.warBegan), .mood(0.15, "About time."), .afflict("angry", 20)))
        case .fanDunes: ("Water Debts", "A cup is repaid with a well.", [.stewardship: 2], [.hunger: 0.96], [.thief: -0.2], Rule(.to(.gave), .feel(0.2), .mood(0.08, "I owe them a well.")))
        case .toadstool: ("Listening Circles", "The mushroom speaks last.", [.wits: 1], [:], [.mad: 0.2], Rule(.by(.talked), if: [.chance(0.05)], .afflict("inspired", 8)))
        case .glasswood: ("Exact Tuning", "Every tool rings a note, or goes back to the forge.", [.stewardship: 1, .criticalHit: 0.1], [:], [.loud: -0.15], Rule(.by(.built), .mood(0.1, "In tune, and it stands."), .renown(1)))
        case .frostrack: ("Long Table", "In winter nobody eats alone.", [.loyalty: 5], [:], [.elder: 0.2], Rule(.to(.starved), .near(.person, radius: 4, .feel(0.1)), .need(.food, 0.1)))
        case .cloudbed: ("Looking Up", "Ancestors are assumed to be watching and to have notes.", [.will: 1], [:], [.holy: 0.2, .cursed: -0.2], Rule(.to(.dawn), if: [.chance(0.2)], .need(.belief, 0.1)))
        case .clockOrchard: ("Punctuality", "Being on time is late.", [.stewardship: 1], [.haste: 1.05], [.elder: 0.15], Rule(.to(.dawn), if: [.chance(0.3)], .mood(0.03, "Dawn. On the dot, for once.")))
        case .lanternHollow: ("Lamps for Strangers", "A light is left on for whoever is still out.", [.diplomacy: 2], [:], [.outcast: 0.2, .dark: -0.05], Rule(.to(.dusk), if: [.chance(0.3)], .need(.safety, 0.1), .cure("afraid")))
        case .nightGarden: ("Second Funerals", "To be on the safe side.", [.warfare: 1, .stealth: 1], [:], [.undead: 0.2, .holy: -0.15], Rule(.seen(.buried), .need(.belief, 0.1), .mood(0.04, "A lovely one. Shovel stays here.")))
        case .carcosa: ("The Play", "Everybody has a part. Nobody has read the ending.", [.will: -1, .spark: 5], [:], [.mad: 0.25], Rule(.to(.rite), .afflict("dreaming", 20), .need(.belief, 0.2)))
        case .abyssShore: ("Tide Tables", "Bargains are made at low water and collected at high.", [.stewardship: 1], [.puff: 1.05], [.fish: 0.15, .swimming: 0.1], Rule(.to(.fullMoon), .money(1), .mood(0.04, "High water. Pay up.")))
        case .rustland: ("Waste Nothing", "Grandfather's hinge is in there somewhere.", [.stewardship: 3, .charm: -1], [:], [.filthy: 0.15, .wealthy: -0.15], Rule(.by(.discovered), .money(3), .mood(0.1, "Still works, mostly.")))
        case .drywire: ("Fire Drill", "Held weekly, unannounced, at a sprint.", [.warfare: 1], [.pace: 1.04], [.hot: -0.2], Rule(.seen(.burnt), .afflict("hasty", 10), .cure("afraid")))
        case .copperleaf: ("Open Doors", "Knocking is considered shy.", [.diplomacy: 2], [:], [.outcast: 0.15, .kind: 0.1], Rule(.seen(.joined), .mood(0.05, "New people! I shall bring soup.")))
        case .sweetworks: ("Dessert First", "The rest of dinner is optional.", [.charm: 1], [.hunger: 1.05], [.sweet: 0.25, .sour: -0.1], Rule(.to(.feasted), .afflict("festive", 30)))
        case .clovehill: ("Garlic Wreaths", "On doors, on cradles, on the mayor.", [.health: 4], [:], [.undead: -0.3, .garlic: 0.2], Rule(.seen(.bitten), .afflict("angry", 20), .tell(.discovered)))
        case .brightgrove: ("Quick Wits", "Lessons are held at a run.", [.wits: 1], [:], [.sour: 0.2], Rule(.to(.learned), .money(2), .mood(0.06, "Ha! Obvious!")))
        case .oldServers: ("Standing Records", "What matters is written on something heavy.", [.stewardship: 1, .loyalty: 3], [:], [.stone: 0.15, .elder: 0.1], Rule(.seen(.founded), .renown(1), .need(.belief, 0.05)))
        case .portfield: ("Back in a Minute", "Said by people who then are gone for a year.", [.spark: 5, .loyalty: -4], [:], [.magic: 0.15], Rule(.to(.left), .mood(0.1, "I will find my own way back.")))
        case .luckyfield: ("Tossing for It", "Elections, dinner, border disputes: heads or tails.", [.critical: 0.03], [:], [.lucky: 0.2], Rule(.to(.gave), if: [.chance(0.25)], .money(10), .mood(0.15, "Heads! It is always heads!"))) }
        return Entry(.culture, b.customID, name, line) { e in e.group = "Ways of the country"; e.tags = []; e.add = add; e.times = times; e.regard = regard; e.rules = [rule, Rule(.always, if: [.biome(b), .chance(0.02)], .need(.safety, 0.05))]; e.affectedBy = ["biome.\(b)"] } }

    private static let covers: [Entry] = [
        Entry(.cover, "solder", "Solder", "The city's own blood, at the temperature it prefers.") { $0.tags = [.hot, .metal, .bright]; $0.affectedBy = ["weather.raincloud", "weather.snowcloud", "ground.deepwater", "landmark.ventsolder", "weather.soldercloud"]; $0.affects = ["cover.slag", "ground.fire"]
            $0.rules = [Rule(.always, if: [.not(.trait("fireproof")), .not(.me(.hot))], .health(-45, .burn), .afflict("burning", 8)), Rule(.always, if: [.trait("fireproof")], .afflict("slowed", 2))] },
        Entry(.cover, "slag", "Slag", "Solder that has calmed down and regrets nothing.") { $0.tags = [.metal, .stone]; $0.affectedBy = ["cover.solder", "weather.raincloud"]; $0.affects = ["growth.copper", "cover.solder"]; $0.rules = [Rule(.always, if: [.me(.living), .chance(0.05)], .afflict("slowed", 2))] },
        Entry(.cover, "etchant", "Etchant", "Dissolves boards, boots and arguments.") { $0.tags = [.wet, .sharp]; $0.affectedBy = ["weather.raincloud", "weather.etchcloud", "landmark.ventetch"]; $0.affects = ["cover.etched", "biome.rustland", "cover.wallBrass"]
            $0.rules = [Rule(.always, if: [.not(.me(.glass))], .health(-14, .etch)), Rule(.always, if: [.me(.metal)], .health(-10, .etch)), Rule(.always, if: [.me(.living), .chance(0.2)], .afflict("bleeding", 8))] },
        Entry(.cover, "etched", "Etched ground", "Bare as a new board. A second bath would finish it.") { $0.tags = [.dry]; $0.affectedBy = ["cover.etchant", "weather.raincloud"]; $0.affects = ["biome.rustland"]; $0.rules = [Rule(.always, if: [.me(.living), .chance(0.01)], .need(.safety, -0.05), .ground(.taint, 0.02, radius: 0))] },
        Entry(.cover, "saltsand", "Salt sand", "Nothing grows in it and no nest crosses it.") { $0.tags = [.dry]; $0.affectedBy = ["weather.raincloud", "landmark.ventsteam"]; $0.affects = ["growth.grass", "growth.wheat", "growth.flower"]; $0.rules = [Rule(.always, if: [.me(.spirit)], .health(-2, .curse), .afflict("slowed", 2)), Rule(.always, if: [.not(.me(.dry))], .afflict("slowed", 2))] },
        Entry(.cover, "road", "Road", "Half again as fast, if nobody stops to chat.") { $0.tags = [.stone]; $0.affectedBy = ["cover.etchant", "cover.solder"]; $0.rules = [Rule(.always, .afflict("hasty", 1.5)), Rule(.always, if: [.me(.person), .chance(0.01)], .need(.company, 0.05))] },
        Entry(.cover, "field", "Field", "Straight rows, by somebody who meant it.") { $0.tags = [.plant, .dry]; $0.gives = [.grain: 3]; $0.affects = ["growth.wheat"]; $0.affectedBy = ["ground.fire", "weather.raincloud", "age.deepFreeze"]; $0.rules = [Rule(.always, if: [.me(.beast), .need(.food, below: 0.4), .chance(0.1)], .need(.food, 0.1), .tell(.stole))] },
        Entry(.cover, "gliderUp", "Rising ground", "Small lights that climb over each other and leave the floor higher.") { $0.tags = [.magic, .bright]; $0.affects = ["ground.mountain", "ground.deepwater"]; $0.affectedBy = ["cover.gliderDown", "cover.solder"]; $0.rules = [Rule(.always, if: [.chance(0.3)], .afflict("confused", 3)), Rule(.always, .ground(.magic, 0.05, radius: 0))] },
        Entry(.cover, "gliderDown", "Sinking ground", "The same lights, homesick for the cellar.") { $0.tags = [.magic, .dark]; $0.affects = ["ground.water", "ground.deepwater"]; $0.affectedBy = ["cover.gliderUp", "cover.solder"]; $0.rules = [Rule(.always, if: [.chance(0.3)], .afflict("stunned", 1)), Rule(.always, .ground(.magic, 0.05, radius: 0))] },
        wall(.wallStone, "Stone wall", "Its opinion is final.", [.stone], ["event.blast"], [Rule(.always, .health(-1, .crush))]),
        wall(.wallPlank, "Plank wall", "Put up in an hour, burnt down in a minute.", [.wood, .dry], ["ground.fire"], [Rule(.always, .health(-1, .crush))]),
        wall(.wallHedge, "Living hedge", "Grows when it rains and would like to be trimmed by someone nice.", [.plant, .living], ["ground.fire", "weather.raincloud", "landmark.ventsteam"], [Rule(.always, .health(-1, .claw)), Rule(.always, if: [.me(.plant)], .health(3, .hand))]),
        wall(.wallBrass, "Brass wall", "Spiked, polished, and live in a thunderstorm.", [.metal, .sharp], ["cover.etchant", "weather.lightning"], [Rule(.always, .health(-5, .claw), .afflict("bleeding", 5)), Rule(.always, if: [.me(.mechanical)], .need(.current, 0.05))]),
        wall(.wallIce, "Ice wall", "Holds until somebody says something warm.", [.cold, .wet], ["ground.scorching", "ground.fire", "age.longNoon", "ground.bitter"], [Rule(.always, .need(.warmth, -0.1), .health(-1, .frost))]),
        wall(.wallGlass, "Glass wall", "Sings when touched and screams when hit. Etchant slides off.", [.glass, .sharp], ["event.blast"], [Rule(.always, .health(-3, .claw)), Rule(.always, if: [.chance(0.3)], .near(.beast, radius: 5, .afflict("afraid", 4)))]),
        wall(.wallLight, "Wall of light", "Very tall. Moths have written poems.", [.bright, .holy], [], [Rule(.always, if: [.me(.undead)], .health(-20, .burn)), Rule(.always, if: [.me(.dark)], .health(-8, .burn)), Rule(.always, .near(.insect, radius: 6, .afflict("lured", 5)))]),
        wall(.wallGrumbling, "Grumbling wall", "Alive, resentful, and leaning toward you.", [.living, .stone, .cruel], ["age.overclock"], [Rule(.always, .health(-8, .bite)), Rule(.always, .near(.person, radius: 3, .mood(-0.03, "That wall said something about my hat.")), .near(.person, radius: 3, .need(.safety, -0.03)))])]
    private static func wall(_ c: Cover, _ name: String, _ line: String, _ tags: Tags, _ by: [String], _ rules: [Rule]) -> Entry { Entry(.cover, "\(c)", name, line) { $0.tags = tags; $0.group = "Walls"; $0.rules = rules + [Rule(.always, if: [.chance(0.2)], .afflict("stunned", 1))]; $0.affectedBy = by.filter { !$0.hasPrefix("event.") } + ["cover.solder"]; $0.affects = ["cover.solder", "ground.water"] } }

    private static let growths: [Entry] = [
        growth(.grass, "Grass", "Lunch, for most.", [.plant, .dry], ["age.longNoon"], [Rule(.always, if: [.law("land.trip"), .not(.trait(Biome.meadow.bornTrait)), .chance(0.004), .me(.person)], .afflict("stunned", 1.5), .mood(-0.03, "That root moved."))]),
        growth(.bush, "Bush", "Something in there is breathing.", [.plant, .dry], ["age.longNoon"], [Rule(.always, .afflict("slowed", 1.5)), Rule(.always, if: [.law("land.startle"), .chance(0.02)], .afflict("afraid", 3), .mood(-0.03, "It was only a bush. It was ONLY a bush."))]),
        growth(.fruit, "Fruit bush", "Ripe again in a year and a half, unless it holds a grudge.", [.plant, .sweet], ["weather.seedcloud"], [Rule(.always, if: [.need(.food, below: 0.35), .me(.living), .chance(0.2)], .need(.food, 0.08), .mood(0.03, "One for the basket, six for me."))]),
        growth(.flower, "Flower", "Opens for bees and for compliments.", [.plant, .sweet], ["weather.seedcloud"], [Rule(.always, if: [.law("land.nap"), .me(.living), .chance(0.03)], .afflict("asleep", 6)), Rule(.always, if: [.me(.person), .chance(0.02)], .mood(0.03, "Oh. Pretty."))]),
        growth(.mushroom, "Mushroom", "Came up overnight and has not explained itself.", [.wet, .sweet], ["weather.raincloud"], [Rule(.always, if: [.law("land.puffballs"), .chance(0.04)], .ground(.taint, 0.2, radius: 1), .tell(.blast)), Rule(.always, if: [.need(.food, below: 0.3), .me(.living), .chance(0.1)], .need(.food, 0.1), .afflict("confused", 5))]),
        growth(.tree, "Tree", "Stands there, being wood.", [.plant, .wood], ["weather.raincloud", "age.longNoon", "age.deepFreeze"], [Rule(.always, if: [.law("land.thicket"), .not(.me(.plant))], .afflict("slowed", 1.5)), Rule(.always, if: [.chance(0.01), .me(.person)], .need(.safety, 0.05)), Rule(.always, if: [.age(.longNoon)], .need(.sleep, 0.02))]),
        growth(.wheat, "Wheat", "Four kinds of weather between it and bread.", [.plant, .dry], ["weather.raincloud", "cover.field", "age.blackout"], [Rule(.always, if: [.me(.beast), .need(.food, below: 0.4)], .need(.food, 0.05)), Rule(.always, if: [.me(.person), .chance(0.005)], .mood(0.04, "It is coming along."))]),
        growth(.stone, "Boulder", "Older than the building permit.", [.stone], ["biome.oldServers"], [Rule(.always, .afflict("slowed", 1.5)), Rule(.always, if: [.me(.stone), .chance(0.1)], .health(1, .hand))]),
        growth(.copper, "Copper vein", "Conducts, and knows it.", [.metal], ["cover.slag", "biome.copperleaf"], [Rule(.always, if: [.me(.mechanical)], .need(.current, 0.04)), Rule(.always, if: [.status("charged"), .chance(0.2)], .near(.metal, radius: 3, .afflict("charged", 5)))]),
        growth(.silicon, "Silicon vein", "Grey, clever, and unkind to werewolves.", [.silicon, .sharp], ["biome.fanDunes"], [Rule(.always, if: [.me(.wolfish)], .health(-4, .claw)), Rule(.always, if: [.trait("lycanthropy"), .chance(0.1)], .mood(-0.05, "My teeth itch here."))]),
        growth(.gold, "Gold vein", "People become quite unlike themselves near it.", [.metal, .bright], ["biome.luckyfield"], [Rule(.always, if: [.trait("greedy"), .chance(0.1)], .mood(0.05, "Mine."), .money(1)), Rule(.always, if: [.me(.person), .chance(0.01)], .near(.person, radius: 3, .feel(-0.05)))]),
        growth(.cobalt, "Cobalt vein", "Blue, stubborn, slightly bad for you.", [.metal], ["biome.frostrack"], [Rule(.always, if: [.me(.living), .chance(0.004)], .afflict("sick", 15)), Rule(.always, if: [.me(.mechanical), .chance(0.1)], .health(1, .hand))]),
        growth(.moonstone, "Moonstone", "Comes up under a full moon and hums the tide.", [.magic, .bright], ["biome.glasswood", "age.twinMoons"], [Rule(.always, if: [.me(.mage), .chance(0.1)], .afflict("inspired", 8)), Rule(.always, if: [.night, .me(.wolfish), .chance(0.05)], .afflict("angry", 6)), Rule(.always, if: [.chance(0.05)], .ground(.magic, 0.1, radius: 1))]),
        growth(.coral, "Coral", "A city for fish, on its way to becoming an island.", [.stone, .wet], ["ground.water", "ground.tainted", "cover.etchant"], [Rule(.always, if: [.me(.beast), .me(.wet)], .need(.safety, 0.08)), Rule(.always, if: [.me(.person)], .afflict("slowed", 1.5))]),
        growth(.bones, "Bones", "Somebody's, once.", [.dry, .rotten], ["biome.nightGarden"], [Rule(.always, if: [.me(.person), .not(.me(.undead)), .chance(0.02)], .need(.safety, -0.05), .mood(-0.03, "I hope that was a cow.")), Rule(.always, if: [.me(.beast), .need(.food, below: 0.3), .chance(0.05)], .need(.food, 0.05))])]
    private static func growth(_ g: Growth, _ name: String, _ line: String, _ tags: Tags, _ by: [String], _ rules: [Rule]) -> Entry { Entry(.growth, "\(g)", name, line) { e in e.tags = tags; e.rules = rules; e.affectedBy = by + (g.burns > 0 ? ["ground.fire", "cover.etchant"] : []); var t = Tile(); t.biome = .meadow; t.growth = g; t.stage = 200; e.gives = t.gives; if g == .wheat { e.affects = ["cover.field"] } } }

    /// Elements and bare soils, given to whoever stands in them.
    private static let elements: [Entry] = [
        Entry(.ground, "fire", "Burning ground", "Somebody should do something. Preferably with a bucket.") { $0.tags = [.hot, .bright]; $0.affectedBy = ["weather.raincloud", "weather.embercloud", "weather.lightning", "ground.water", "cover.solder", "biome.drywire", "age.longNoon"]; $0.affects = ["growth.tree", "growth.wheat", "cover.wallPlank", "ground.ash"]
            $0.rules = [Rule(.always, if: [.not(.trait("fireproof")), .not(.me(.hot))], .health(-8, .burn), .afflict("burning", 6)), Rule(.always, if: [.me(.person)], .need(.safety, -0.2)), Rule(.always, if: [.me(.hot)], .health(2, .burn))] },
        Entry(.ground, "water", "Shallow water", "Up to the knees, and into the boots.") { $0.tags = [.wet]; $0.affectedBy = ["weather.raincloud", "landmark.ventsteam", "cover.gliderDown", "ground.bitter"]; $0.affects = ["ground.fire", "cover.solder"]
            $0.rules = [Rule(.always, .cure("burning"), .afflict("wet", 10)), Rule(.always, if: [.not(.me(.swimming)), .not(.trait("swimmer"))], .afflict("slowed", 1.5)), Rule(.always, if: [.me(.hot), .not(.me(.wet))], .health(-4, .drowning))] },
        Entry(.ground, "deepwater", "Deep water", "It goes down further than the map admits.") { $0.tags = [.wet, .dark]; $0.affectedBy = ["cover.gliderUp", "cover.solder", "ground.bitter"]; $0.affects = ["ground.fire", "cover.slag"]
            $0.rules = [Rule(.always, .cure("burning"), .afflict("wet", 15)), Rule(.always, if: [.not(.me(.swimming)), .not(.trait("swimmer")), .me(.living)], .afflict("drowning", 2)), Rule(.always, if: [.me(.mechanical), .not(.me(.swimming))], .health(-5, .shock))] },
        Entry(.ground, "ice", "Ice", "Bears weight, not dignity.") { $0.tags = [.cold]; $0.affectedBy = ["age.deepFreeze", "weather.snowcloud", "ground.scorching"]; $0.affects = ["ground.water", "ground.deepwater"]
            $0.rules = [Rule(.always, if: [.not(.me(.cold)), .chance(0.06)], .afflict("stunned", 1.5), .mood(-0.02, "I meant to do that.")), Rule(.always, if: [.not(.me(.cold))], .need(.warmth, -0.01))] },
        Entry(.ground, "snow", "Snow", "Keeps every footprint, including the odd ones.") { $0.tags = [.cold, .wet]; $0.affectedBy = ["weather.snowcloud", "age.deepFreeze", "ground.scorching", "ground.fire"]; $0.affects = ["growth.wheat", "growth.tree"]
            $0.rules = [Rule(.always, if: [.not(.me(.cold)), .not(.trait("frostproof"))], .need(.warmth, -0.012)), Rule(.always, if: [.me(.child), .chance(0.02)], .mood(0.1, "SNOW!")), Rule(.always, if: [.me(.cold)], .health(0.5, .frost))] },
        Entry(.ground, "scorching", "Scorching ground", "One could fry an egg, and somebody is trying.") { $0.tags = [.hot]; $0.affectedBy = ["cover.solder", "ground.fire", "weather.lightning", "age.longNoon"]; $0.affects = ["ground.ice", "ground.snow", "cover.wallIce", "landmark.ventsolder"]
            $0.rules = [Rule(.always, .need(.warmth, 0.1), .cure("frozen")), Rule(.always, if: [.not(.me(.hot)), .not(.trait("fireproof")), .not(.trait("born.emberfield")), .chance(0.08)], .health(-3, .burn)), Rule(.always, if: [.me(.cold)], .health(-3, .burn))] },
        Entry(.ground, "bitter", "Bitter cold", "Words freeze and have to be thawed to be understood.") { $0.tags = [.cold]; $0.affectedBy = ["age.deepFreeze", "weather.snowcloud", "biome.frostrack", "ground.fire"]; $0.affects = ["ground.ice", "cover.solder", "landmark.ventsteam"]
            $0.rules = [Rule(.always, if: [.not(.me(.cold)), .not(.trait("frostproof")), .not(.trait("born.frostrack"))], .need(.warmth, -0.02)), Rule(.always, if: [.need(.warmth, below: 0.05), .not(.me(.cold)), .chance(0.08)], .health(-4, .frost), .afflict("frozen", 4))] },
        Entry(.ground, "ash", "Ash", "What the fire had to say.") { $0.tags = [.dry, .filthy]; $0.affectedBy = ["ground.fire", "weather.raincloud"]; $0.affects = ["growth.grass", "biome.emberfield"]; $0.rules = [Rule(.always, if: [.me(.living), .chance(0.01)], .afflict("coughing", 8)), Rule(.always, if: [.me(.person), .chance(0.01)], .mood(-0.04, "There was a wood here."))] },
        Entry(.ground, "tainted", "Tainted ground", "It has a smell and the smell has a plan.") { $0.tags = [.filthy, .venomous]; $0.affectedBy = ["weather.sootcloud", "weather.raincloud", "age.smog", "cover.etchant"]; $0.affects = ["biome.nightGarden", "biome.rustland"]; $0.rules = [Rule(.always, if: [.me(.living), .not(.me(.filthy)), .chance(0.02)], .afflict("sick", 20)), Rule(.always, if: [.me(.filthy), .chance(0.1)], .health(1, .hand))] },
        Entry(.ground, "magic", "Stray magic", "It lay down here and has not got up yet.") { $0.tags = [.magic]; $0.affectedBy = ["weather.straycloud", "age.strayMagic", "biome.lanternHollow", "cover.gliderUp"]; $0.affects = ["biome.cloudbed", "biome.portfield", "biome.lanternHollow", "biome.carcosa"]
            $0.rules = [Rule(.always, if: [.me(.mage)], .afflict("inspired", 3), .ground(.magic, -0.02, radius: 0)), Rule(.always, if: [.me(.person), .chance(0.004)], .afflict("glitching", 5)), Rule(.always, if: [.chance(0.003)], .afflict("shielded", 15))] },
        Entry(.ground, "sand", "Sand", "Gets into the sandwiches, hence the name.") { $0.tags = [.dry]; $0.affectedBy = ["ground.water", "ground.scorching"]; $0.affects = ["growth.tree", "biome.fanDunes"]; $0.rules = [Rule(.always, if: [.not(.me(.dry)), .not(.trait("born.fanDunes")), .not(.trait("born.abyssShore"))], .afflict("slowed", 1.5)), Rule(.always, if: [.me(.child), .chance(0.01)], .mood(0.08, "I built a tower with a moat."))] },
        Entry(.ground, "mountain", "Mountain", "Steep, loose, and not sorry.") { $0.tags = [.stone]; $0.affectedBy = ["cover.gliderUp", "ground.scorching"]; $0.affects = ["ground.snow", "cover.solder"]; $0.rules = [Rule(.always, if: [.not(.me(.stone)), .not(.me(.giant))], .afflict("slowed", 1.5), .health(-0.6, .crush)), Rule(.always, if: [.not(.me(.stone)), .not(.me(.giant)), .chance(0.03)], .afflict("stunned", 1.5))] },
        Entry(.ground, "summit", "Summit", "A fine view of everything one has left behind.") { $0.tags = [.stone, .cold]; $0.affectedBy = ["weather.snowcloud", "ground.scorching"]; $0.affects = ["ground.snow", "ground.bitter"]; $0.rules = [Rule(.always, if: [.not(.me(.stone)), .not(.me(.giant))], .health(-1.5, .frost), .need(.warmth, -0.04)), Rule(.always, if: [.me(.person), .chance(0.02)], .need(.belief, 0.2), .renown(1))] }]

    private static let landmarks: [Entry] = [
        Entry(.landmark, "ventsteam", "Steam vent", "Waters the garden, does the laundry, makes a rainbow. No bill has ever come.") { $0.tags = [.wet, .hot]; $0.affectedBy = ["weather.lightning", "ground.bitter", "ground.scorching"]; $0.affects = ["growth.wheat", "ground.water", "cover.wallHedge", "ground.fire"] },
        Entry(.landmark, "ventetch", "Etchant vent", "Burps politely and dissolves the street.") { $0.tags = [.wet, .filthy]; $0.affectedBy = ["weather.lightning", "ground.bitter", "ground.scorching"]; $0.affects = ["cover.etchant", "biome.rustland"] },
        Entry(.landmark, "ventsolder", "Solder vent", "Asleep, says the sign. The sign is warm.") { $0.tags = [.hot, .metal]; $0.affectedBy = ["weather.lightning", "ground.bitter", "ground.scorching"]; $0.affects = ["cover.solder", "cover.slag", "ground.fire", "ground.scorching"] }]

    public static let laws: [Law] = [
        Law("land.grass", "Countries", "Green takes bare ground", "Meadows and all the rest creep onto empty soil.", true),
        Law("land.over", "Countries", "Countries push each other", "The stronger one moves the hedge at night. Each age has favourites.", true),
        Law("land.home", "Countries", "Houses bring their country", "Around the houses of a village its people's country slowly spreads.", true),
        Law("land.seeds", "Nature", "Seeds on the wind", "Something comes up where nobody planted it.", true),
        Law("land.dense", "Nature", "Thick growth", "Half as much again fits everywhere.", false),
        Law("land.roots", "Nature", "Roots without borders", "Any plant lives in any country.", false),
        Law("land.ores", "Nature", "Veins surface", "Now and then the ground offers a stone, a vein or a gem.", true),
        Law("land.erosion", "Nature", "The sea nibbles", "Shores turn to sand; sand left alone turns green.", true),
        Law("land.trees", "Trees", "Trees grow", "Seedlings become trees and trees have seedlings.", true),
        Law("land.treesfast", "Trees", "Trees in a hurry", "Three times as fast. Mind your head.", false),
        Law("land.thicket", "Trees", "Trees are in the way", "Walking through a wood takes longer.", true),
        Law("land.barkbite", "Trees", "Trees bite back", "One that is felled may take it personally.", false),
        Law("land.plants", "Plants", "Plants grow", "Grass, flowers, bushes and fruit.", true),
        Law("land.plantsfast", "Plants", "Plants in a hurry", "Three times as fast.", false),
        Law("land.startle", "Plants", "Bushes say boo", "Whoever passes one may jump.", false),
        Law("land.trip", "Plants", "Grass trips people", "On purpose.", false),
        Law("land.nap", "Plants", "Flowers make sleepy", "Just five minutes, right here.", false),
        Law("land.fungi", "Mushrooms", "Mushrooms grow", "They like rain and gossip.", true),
        Law("land.fungifast", "Mushrooms", "Mushrooms in a hurry", "Three times as fast.", false),
        Law("land.puffballs", "Mushrooms", "Mushrooms go off", "Step lightly.", false),
        Law("land.moltenforever", "Weather", "Solder never sets", "Only rain and frost can stop it.", false),
        Law("land.frozenforever", "Weather", "Ice never melts", "Except under fire.", false)]
}
