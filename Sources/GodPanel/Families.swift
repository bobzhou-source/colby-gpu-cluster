import GodWorld

extension PowerTab {
    var trayName: String { self == .chosen ? "Hand" : self == .world ? "City" : rawValue }
}

struct PowerFamily: Identifiable, Sendable {
    let id: String, tab: PowerTab, name, line: String, members: [String]
    var single: Bool { members.count == 1 }
    var isCreature: Bool { id.hasPrefix("hand.spawn.") }
}

enum Families {
    /// Controls reached from a page or the selected being instead of a tool tab.
    static let elsewhere: [String: String] = {
        var routes = ["sky.next": "Ages", "sky.hold": "Ages", "sky.shuffle": "Ages"]
        for age in Age.allCases { routes["sky.age." + age.rawValue] = "Ages" }
        for p in TalesDomain.powers { routes[p.id] = "Map" }
        routes["hand.favourite"] = "Selected"
        routes["hand.possess"] = "Selected"
        return routes
    }()

    /// The same tool under two names. The first name is gone from the shelves; a shortcut that still has it gets the second.
    static let twins = ["towns.claim": "states.paint", "towns.cut": "states.scissors"]
    static func single(_ powers: [Power]) -> [Power] { powers.filter { p in twins[p.id].map { twin in !powers.contains { $0.id == twin } } ?? true } }

    static func family(of power: String, in families: [PowerFamily]) -> PowerFamily? {
        families.first { $0.members.contains(power) }
    }

    static let cityCrew = ["hand.spawn.human": "Villager", "hand.spawn.worker": "Tech", "hand.spawn.rifle": "Soldier",
                           "hand.spawn.heavy": "Heavy", "hand.spawn.hazmat": "Hazmat", "hand.spawn.firefighter": "Firefighter", "hand.spawn.medic": "Medic"]
    static func short(_ power: Power) -> String {
        if let label = cityCrew[power.id] ?? labels[power.id] { return label }
        let name = power.name
        if power.group == "Peoples", name.hasSuffix("folk") { return String(name.dropLast(4)) }
        if name.count <= 12 { return name }
        let start = name.prefix(13)
        if let space = start.lastIndex(of: " ") { return String(start[..<space]) }
        return String(start.prefix(12))
    }

    /// Order is place in the strip. A family's id is that of its first listed power, even if a catalogue lacks that one.
    static func all(_ powers: [Power]) -> [PowerFamily] {
        let powers = single(powers)
        var remaining = Dictionary(uniqueKeysWithValues: powers.lazy.map { ($0.id, $0) })
        var result: [PowerFamily] = []
        func put(_ tab: PowerTab, _ ids: [String], _ name: String, _ line: String) {
            let members = ids.filter { remaining.removeValue(forKey: $0) != nil }
            guard !members.isEmpty else { return }
            result.append(PowerFamily(id: ids[0], tab: tab, name: name, line: line, members: members))
        }
        func one(_ tab: PowerTab, _ id: String) {
            guard let p = remaining.removeValue(forKey: id) else { return }
            result.append(PowerFamily(id: id, tab: tab, name: short(p), line: p.hint, members: [id]))
        }
        put(.land, ["land.soil", "land.sand", "land.shallows", "land.ocean", "land.deep", "land.hills", "land.mountain", "land.summit"], "Ground", "Paint a beach, a mountain or the bottom of the sea.")
        put(.land, ["land.raise", "land.lower", "land.level"], "Height", "Lift, dig or flatten the ground.")
        one(.land, "land.road")
        put(.land, ["land.wallStone", "land.wallPlank", "land.wallHedge", "land.wallBrass", "land.wallIce", "land.wallGlass", "land.wallLight", "land.wallGrumbling"], "Walls", "Draw a line the neighbours will have to go around.")
        put(.land, ["land.sponge", "gore.wash", "land.bucket", "land.sickle", "land.axe", "land.pick", "land.spade", "land.wreck"], "Clear land", "Choose what to take away. The rest stays put.")
        put(.land, ["hand.copy", "hand.stamp", "land.copy", "land.stamp"], "Copy land", "Copy and stamp a brush shape or a square. Each keeps its own copy.")
        one(.land, "ruin.backup")
        one(.land, "land.saltsand")
        put(.land, ["land.smear", "land.stir"], "Mix ground", "Move the ground around like wet paint.")
        put(.land, ["land.gliderUp", "land.gliderDown"], "Land lights", "Set lights loose to make hills or holes.")
        put(.land, ["heart", "star", "moon", "wave", "castle", "maze", "dog", "fish", "snail", "arm", "chip", "gear", "eye", "key"].map { "land.plot." + $0 }, "Draw shapes", "One click draws a whole picture on the land.")

        put(.nature, Biome.allCases.filter { $0 != .none }.map { "land.seed.\($0)" }, "Biomes", "Sow a whole landscape. The trees know which kind to be.")
        put(.nature, ["tree", "grass", "bush", "fruit", "flower", "mushroom", "wheat"].map { "land.plant." + $0 }, "Plants", "Plant a field or a forest.")
        put(.nature, ["land.compost", "land.treefeed"], "Fertilize", "A year's growth before lunch.")
        put(.nature, ["stone", "copper", "gold", "silicon", "cobalt", "moonstone", "bones"].map { "land.plant." + $0 }, "Deposits", "Scatter rocks, ore or old bones.")
        put(.nature, ["sky.rain", "sky.snow", "sky.raincloud", "sky.snowcloud", "sky.thundercloud", "sky.seedcloud", "sky.sootcloud", "sky.straycloud", "sky.tempercloud", "sky.embercloud", "sky.etchcloud", "sky.soldercloud"], "Weather", "Paint rain or snow, or click to send a cloud drifting.")
        put(.nature, ["sky.lightning", "sky.great"], "Lightning", "Strike once or bring a storm along.")
        one(.nature, "sky.clear")
        one(.nature, "land.fire")
        put(.nature, ["land.water", "land.coolant", "land.solder", "land.etchant"], "Pour liquid", "Pour from the brush. Mind which bottle.")
        put(.nature, ["land.heat", "land.cold"], "Temperature", "Warm or freeze the ground.")
        put(.nature, ["land.ventsteam", "land.ventsolder", "land.ventetch"], "Vents", "Open a vent on dry ground.")
        one(.nature, "life.coral")
        one(.nature, "horror.bloodmoon")

        // A creature's group comes from its species, not its original tab. Keep the book's order within a sort.
        let creatures = Dictionary(grouping: powers.lazy.filter { $0.id.hasPrefix("hand.spawn.") }, by: \.group)
        for group in chips {
            guard let kinds = creatures[group] else { continue }
            let name = group == "Water animals" ? "Water" : group == "Peoples" ? "People" : group
            put(.life, kinds.map(\.id), name, "Choose a kind, then click for one or drag for a trail.")
        }
        one(.life, "hand.made")
        one(.life, "hand.kept")
        one(.life, "hand.stork")
        one(.life, "life.stock")
        put(.life, ["beehive", "anthill", "cabinet", "freezer", "kiln", "sundial", "hummingLamp", "mutteringLamp"].map { "life.place." + $0 }, "Landmarks", "Put up a hive, a guarded tower or a lamp with opinions.")

        put(.chosen, ["hand.magnet", "hand.pack", "hand.unpack", "hand.flick"], "Pick up", "Drag to lift, pack or release a crowd. Pull back to sling one.")
        one(.chosen, "hand.clone")
        put(.chosen, ["hand.erase", "hand.kill"], "Remove", "Erase without a trace, or kill and leave the body.")
        put(.chosen, ["hand.send", "hand.gather"], "Call here", "Point to the meeting place for your selection or favourites.")
        one(.chosen, "hand.home")
        put(.chosen, ["hand.befriend", "hand.love", "hand.fight", "hand.follow", "hand.convert", "hand.own"], "Between two", "Pick one being, then the other. They take it from there.")
        put(.chosen, ["hand.traits", "hand.statuses", "hand.items", "gifts.teach", "hand.turn", "hand.groups"], "Edit crowd", "Fill a basket, then paint changes onto a crowd.")
        one(.chosen, "life.rise")
        put(.chosen, ["horror.bite", "horror.moonbite", "horror.hollow", "horror.cure"], "Bites", "Turn someone into a vampire or werewolf, give them endless hunger, or cure them.")
        one(.chosen, "horror.reveal")
        put(.chosen, ["hand.revive", "gore.raise", "gore.bury"], "The dead", "Bring them back or lay them to rest.")

        put(.peoples, ["hand.village", "hand.kingdom", "hand.family", "hand.army"], "Spawn group", "Choose who comes. They already know each other.")
        one(.peoples, "towns.found")
        one(.peoples, "hand.join")
        put(.peoples, ["house", "hall", "fire", "well", "store", "mill", "bakery", "apiary", "fold", "market", "mine", "smithy", "dock", "infirmary", "barracks", "tower", "dummy", "temple", "library", "statue", "graveyard"].map { "towns.raise." + $0 }, "Build", "Pick a building and a spot in the village.")
        put(.peoples, ["towns.improve", "towns.burn", "towns.wake", "ruin.wake", "towns.repair", "towns.raze"], "Buildings", "Click to change one building. Brush to repair or remove a whole street.")
        put(.peoples, ["states.paint", "states.scissors"], "Borders", "Change which land belongs to a village.")
        one(.peoples, "states.crown")
        put(.peoples, ["states.ally", "states.war"], "Two kingdoms", "Pick two kingdoms to make friends or enemies.")
        put(.peoples, ["states.peace", "states.discord", "states.spite"], "Foreign ties", "Change one kingdom's wars or alliances.")
        one(.peoples, "states.breakaway")
        put(.peoples, ["states.scheme", "states.hush"], "Plots", "Click to start a plot or brush to put a stop to several.")
        put(.peoples, ["all", "words", "kin", "crown", "ways", "faith"].map { "states.dust." + $0 }, "Forget", "Dust away a language, a loyalty or the whole lot.")

        put(.ruin, ["ruin.thumper", "ruin.popper", "ruin.hermit", "ruin.shower", "ruin.eraser", "ruin.button", "ruin.bigbutton"], "Bombs", "Drag a trail of small bombs or click once for the big ones.")
        put(.ruin, ["ruin.squeaker", "ruin.parcel", "ruin.clock", "ruin.bath", "ruin.wick", "ruin.rockets"], "Traps", "Lay a mine, a fuse or something that goes off at a party.")
        put(.ruin, ["ruin.quake", "ruin.meteor", "ruin.heatwave"], "Calamities", "Point to where the trouble starts.")
        put(.ruin, ["ruin.whirl", "ruin.gust"], "Wind", "Click for a tornado or hold and release for a gust.")
        put(.ruin, ["ruin.bandits", "ruin.dragon", "ruin.hexer", "ruin.interns", "ruin.frost", "ruin.necromancer", "ruin.snowmen", "ruin.saucers", "ruin.embers"], "Invasions", "Call in uninvited guests.")
        one(.ruin, "ruin.ratking")
        one(.ruin, "ruin.madthoughts")
        one(.ruin, "ruin.fate")
        put(.ruin, ["ruin.tangle", "ruin.slumber", "ruin.gourd", "ruin.foundry", "ruin.bitrot"], "Infestations", "Click to plant a nest or paint a patch of spreading rot.")
        put(.ruin, ["ruin.egg", "ruin.harp", "ruin.mould", "ruin.screen"], "Lures", "Place something nobody can walk past.")
        put(.ruin, ["gore.blood", "gore.limb"], "Gore", "Paint blood on the ground or click a being to take a limb.")
        one(.ruin, "ruin.marble")
        one(.ruin, "ruin.glass")

        put(.gifts, ["hand.heal", "gifts.cure", "gifts.rain", "gifts.light", "gifts.dispel", "gifts.vaccinate"], "Heal", "Put everything right or choose one remedy.")
        put(.gifts, ["gore.mend", "gore.brass"], "Limbs", "Grow back a limb or fit a brass one.")
        put(.gifts, ["bless", "shield", "coffee", "enlarge", "enchant", "sparks", "hide"].map { "gifts." + $0 }, "Blessings", "Give somebody an unfair advantage.")
        put(.gifts, ["gifts.nudge", "gifts.inspire", "gifts.feast", "gifts.love"], "Cheer up", "A better day, by brushfuls.")
        put(.gifts, ["gifts.feed", "gifts.coins"], "Supplies", "Fill their bellies or their pockets.")
        one(.gifts, "ruin.sleigh")
        put(.gifts, ["curse", "mad", "anger", "fear", "sleep", "silence", "slow", "stun", "confuse"].map { "gifts." + $0 }, "Hexes", "Weaken, frighten, stun or confuse everyone under the brush.")
        put(.gifts, ["gifts.ignite", "gifts.freeze", "gifts.charge", "gifts.poison"], "Afflict", "Set them alight, freeze, charge or poison them.")
        put(.gifts, ["fanfever", "smogcough", "sootfever", "glitch", "yawns", "echo", "rust"].map { "gifts.give-" + $0 }, "Illness", "Start an outbreak. Hand washing advised.")
        put(.gifts, ["gifts.arm", "gifts.mend", "gifts.disarm"], "Gear", "Arm, repair or disarm a crowd.")
        one(.gifts, "gifts.drop")
        one(.gifts, "gifts.legend")
        put(.gifts, ["gifts.drill", "gifts.forget"], "Skills", "Teach a combat move or wipe the spellbook clean.")
        one(.gifts, "gifts.cast")
        put(.gifts, ["gifts.coin", "gifts.callback"], "The coin", "Send half the living elsewhere, or call them back.")

        // These are city-wide decrees and visits to city buildings, not creature or terrain brushes.
        for id in ["heal", "rebuild", "soldiers", "peace"] { one(.world, "city." + id) }
        put(.world, ["city.rain", "city.snow", "city.sun", "city.storm"], "City weather", "Change the weather across the whole city.")
        put(.world, ["city.golem", "city.dragon", "city.cthulhu"], "City giants", "Call a giant to the city.")
        put(.world, ["city.godzilla", "city.saucer", "city.king"], "Visitors", "Send an unwelcome visitor to a building.")
        put(.world, ["city.meteor", "city.fire"], "Damage", "Choose how to damage a building.")
        one(.world, "city.crash")
        one(.world, "city.zombies")
        for p in powers where remaining[p.id] != nil && elsewhere[p.id] == nil { one(p.tab, p.id) }
        return result
    }

    /// Creature grids in strip order. Future unlisted kinds still get a button.
    static let chips = ["Animals", "Water animals", "Small things", "Peoples", "Monsters", "Undead", "Giants", "Characters", "Machines", "Boats"]

    /// Plain words where a power's own name is a joke, a riddle or too long for a button.
    private static let labels: [String: String] = [
        "city.heal": "Rescue",
        "hand.made": "Custom spawn", "hand.kept": "Saved setup", "hand.magnet": "Magnet", "hand.pack": "Pack", "hand.unpack": "Unpack", "hand.clone": "Clone", "hand.flick": "Sling", "hand.kill": "Kill",
        "hand.erase": "Erase", "hand.heal": "Heal all", "hand.revive": "Revive", "hand.favourite": "Favourite", "hand.traits": "Traits", "hand.statuses": "Statuses", "hand.items": "Gear", "hand.groups": "Membership",
        "hand.turn": "Change kind", "hand.befriend": "Friends", "hand.love": "Love", "hand.fight": "Fight", "hand.follow": "Follow", "hand.join": "Join village", "hand.own": "Give animal", "hand.send": "Selection", "hand.gather": "Favourites",
        "hand.copy": "Copy brush", "hand.stamp": "Stamp brush", "hand.spawn.headlessRider": "Night rider", "hand.spawn.hoppingVampire": "Hop vampire", "hand.spawn.mosquito": "Mosquito", "hand.spawn.plagueDoctor": "Plague doc",
        "hand.spawn.orc": "Orc", "hand.spawn.elf": "Elf", "hand.spawn.dwarf": "Dwarf",
        "hand.spawn.mycel": "Mushroom man", "hand.spawn.fireElemental": "Fire spirit", "hand.spawn.drone": "Drone", "hand.spawn.walkingHouse": "Living house", "hand.spawn.walkingTree": "Living tree", "hand.spawn.antBlue": "Blue ant",
        "hand.spawn.antGreen": "Green ant", "hand.spawn.antBlack": "Black ant", "hand.spawn.antRed": "Red ant", "hand.spawn.handOfGod": "God's finger", "hand.spawn.yellowKing": "Yellow King", "hand.spawn.deepOne": "Deep One",
        "land.lower": "Dig", "land.sponge": "Stains", "land.bucket": "Liquids", "land.sickle": "Plants", "land.axe": "Trees", "land.pick": "Rocks", "land.spade": "Biome", "land.wreck": "Structures",
        "land.copy": "Copy square", "land.stamp": "Stamp square", "land.gliderUp": "Make hills", "land.gliderDown": "Make holes", "land.wallStone": "Stone", "land.wallPlank": "Planks", "land.wallHedge": "Hedge", "land.wallBrass": "Brass",
        "land.wallIce": "Ice", "land.wallGlass": "Glass", "land.wallLight": "Light", "land.wallGrumbling": "Grumbling", "land.water": "Water", "land.solder": "Solder", "land.heat": "Warm", "land.cold": "Freeze",
        "land.ventsteam": "Steam", "land.ventsolder": "Solder", "land.ventetch": "Etchant", "land.deep": "Deep sea", "land.ocean": "Sea", "land.summit": "Snowy peak", "land.seed.toadstool": "Toadstools", "land.seed.lanternHollow": "Lanterns",
        "land.seed.clockOrchard": "Clock trees", "land.plant.stone": "Boulders", "land.plant.copper": "Copper", "land.plant.silicon": "Silicon", "land.plant.gold": "Gold", "land.plant.cobalt": "Cobalt", "land.plot.star": "Star", "land.plot.arm": "Arm",
        "land.plot.dog": "Dog", "land.plot.snail": "Snail", "land.plot.chip": "Chip", "land.plot.castle": "Castle", "land.plot.maze": "Maze", "land.plot.eye": "Eye", "land.plot.wave": "Waves", "land.plot.key": "Key",
        "land.plot.moon": "Moon",
        "sky.rain": "Paint rain", "sky.snow": "Paint snow", "sky.seedcloud": "Seed cloud", "sky.sootcloud": "Soot cloud", "sky.straycloud": "Magic cloud", "sky.tempercloud": "Anger cloud", "sky.embercloud": "Ember cloud",
        "sky.etchcloud": "Acid cloud", "sky.lightning": "Small bolt", "sky.great": "Storm bolt",
        "states.crown": "Make king", "states.war": "Start war", "states.ally": "Ally", "states.peace": "End wars", "states.spite": "Attack all", "states.discord": "End alliance", "states.breakaway": "Break away", "states.scheme": "Start plot",
        "states.hush": "Stop plots", "states.paint": "Paint border", "states.scissors": "Cut border", "states.dust.all": "Forget all", "states.dust.words": "Language", "states.dust.kin": "Family", "states.dust.crown": "Kingdom", "states.dust.ways": "Customs",
        "states.dust.faith": "Faith",
        "towns.found": "New village", "towns.wake": "Bring alive", "towns.burn": "Set alight", "towns.raze": "Take down", "towns.raise.fire": "Campfire", "towns.raise.dummy": "Dummy",
        "life.stock": "Add wildlife", "life.rise": "Make smart", "life.place.cabinet": "Mind cabinet", "life.place.freezer": "Ice tower", "life.place.kiln": "Fire tower", "life.place.sundial": "Sleep tower", "life.place.hummingLamp": "Bug lamp", "life.place.mutteringLamp": "Daze lamp",
        "horror.bite": "Vampire", "horror.moonbite": "Werewolf", "horror.hollow": "Hunger", "horror.cure": "Cure", "horror.reveal": "Unmask",
        "gore.raise": "Raise undead", "gore.mend": "Regrow", "gore.limb": "Remove limb", "gore.wash": "Blood scent",
        "ruin.popper": "Small bomb", "ruin.eraser": "Erase bomb", "ruin.hermit": "Crab bomb", "ruin.shower": "Solder rain", "ruin.button": "Red button", "ruin.bigbutton": "Huge button", "ruin.clock": "Time bomb", "ruin.squeaker": "Land mine",
        "ruin.rockets": "Fireworks", "ruin.dragon": "Dragon", "ruin.hexer": "Wild mage", "ruin.frost": "Frostlings", "ruin.madthoughts": "Mad thoughts", "ruin.snowmen": "Snowmen", "ruin.foundry": "Foundry", "ruin.backup": "Memory stone",
        "ruin.fate": "Random ruin", "ruin.glass": "Magnifier", "ruin.sleigh": "Gift sleigh", "ruin.wake": "Wake trees",
        "gifts.coin": "Banish half", "gifts.callback": "Bring back", "gifts.cast": "Cast spell", "gifts.drop": "Drop items", "gifts.legend": "Rare item", "gifts.teach": "Teach magic", "gifts.drill": "Learn move", "gifts.forget": "Lose spells",
        "gifts.bless": "Blessing", "gifts.shield": "Shield", "gifts.coffee": "Speed", "gifts.enlarge": "Grow", "gifts.enchant": "Enchant", "gifts.sparks": "More magic", "gifts.hide": "Invisible", "gifts.nudge": "Work harder",
        "gifts.inspire": "Inspire", "gifts.feast": "Party", "gifts.love": "Love", "gifts.feed": "Feed", "gifts.coins": "Money", "gifts.curse": "Weaken", "gifts.mad": "Madness", "gifts.anger": "Anger",
        "gifts.fear": "Fear", "gifts.sleep": "Sleep", "gifts.silence": "Silence", "gifts.slow": "Slow", "gifts.stun": "Stun", "gifts.confuse": "Confuse", "gifts.ignite": "Ignite", "gifts.freeze": "Freeze",
        "gifts.charge": "Charge", "gifts.poison": "Poison", "gifts.cure": "Illness", "gifts.rain": "Healing rain", "gifts.light": "Purify", "gifts.dispel": "Remove magic", "gifts.vaccinate": "Vaccinate", "gifts.arm": "Arm",
        "gifts.mend": "Repair", "gifts.disarm": "Disarm", "gifts.give-rust": "Rust"
    ]
}
