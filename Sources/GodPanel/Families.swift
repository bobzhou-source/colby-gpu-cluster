import GodWorld

struct PowerFamily: Identifiable, Sendable {
    let id: String, tab: PowerTab, name, line: String, members: [String]
    var single: Bool { members.count == 1 }
}

enum Families {
    /// Destinations for powers that operate the map or clock rather than the hand.
    static let elsewhere: [String: String] = {
        var routes = ["sky.next": "Ages", "sky.hold": "Ages", "sky.shuffle": "Ages"]
        for age in Age.allCases { routes["sky.age." + age.rawValue] = "Ages" }
        for p in TalesDomain.powers { routes[p.id] = "Map" }
        return routes
    }()

    static func family(of power: String, in families: [PowerFamily]) -> PowerFamily? {
        families.first { $0.members.contains(power) }
    }

    static func short(_ power: Power) -> String {
        if let label = labels[power.id] { return label }
        let name = power.name
        if name.count <= 12 { return name }
        let start = name.prefix(13)
        if let space = start.lastIndex(of: " ") { return String(start[..<space]) }
        return String(start.prefix(12))
    }

    /// Order is place in the strip. A family's id is that of its first listed power, even if a catalogue lacks that one.
    static func all(_ powers: [Power]) -> [PowerFamily] {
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
        put(.land, ["land.sponge", "land.bucket", "land.sickle", "land.axe", "land.pick", "land.spade", "land.wreck"], "Clear land", "Choose what to take away. The rest stays put.")
        put(.land, ["hand.copy", "hand.stamp"], "Brush stamp", "Copy the brush shape, then stamp it somewhere else.")
        put(.land, ["land.copy", "land.stamp"], "Square stamp", "Copy a square, corners included, then stamp it elsewhere.")
        put(.land, ["land.smear", "land.stir"], "Mix ground", "Move the ground around like wet paint.")
        put(.land, ["land.gliderUp", "land.gliderDown"], "Land lights", "Set lights loose to make hills or holes.")
        put(.land, ["heart", "star", "moon", "wave", "castle", "maze", "dog", "fish", "snail", "arm", "chip", "gear", "eye", "key"].map { "land.plot." + $0 }, "Draw shapes", "One click draws a whole picture on the land.")

        put(.nature, Biome.allCases.filter { $0 != .none }.map { "land.seed.\($0)" }, "Biomes", "Sow a whole landscape. The trees know which kind to be.")
        put(.nature, ["tree", "grass", "bush", "fruit", "flower", "mushroom", "wheat"].map { "land.plant." + $0 }, "Plants", "Plant a field or a forest.")
        put(.nature, ["land.compost", "land.treefeed"], "Fertilize", "A year's growth before lunch.")
        put(.nature, ["stone", "copper", "gold", "silicon", "cobalt", "moonstone", "bones"].map { "land.plant." + $0 }, "Deposits", "Scatter rocks, ore or old bones.")
        put(.nature, ["sky.rain", "sky.snow"], "Showers", "Paint rain or snow that stays where you put it.")
        put(.nature, ["sky.raincloud", "sky.thundercloud", "sky.snowcloud", "sky.seedcloud", "sky.sootcloud", "sky.straycloud", "sky.tempercloud", "sky.embercloud", "sky.etchcloud", "sky.soldercloud"], "Clouds", "Send a cloud drifting across the world.")
        put(.nature, ["sky.lightning", "sky.great"], "Lightning", "Strike once or bring a storm along.")
        one(.nature, "sky.clear")
        one(.nature, "land.fire")
        put(.nature, ["land.water", "land.coolant", "land.solder", "land.etchant"], "Pour liquid", "Pour from the brush. Mind which bottle.")
        put(.nature, ["land.heat", "land.cold"], "Temperature", "Warm or freeze the ground.")
        put(.nature, ["land.ventsteam", "land.ventsolder", "land.ventetch"], "Vents", "Open a vent on dry ground.")
        one(.nature, "land.saltsand")
        one(.nature, "gore.wash")
        one(.nature, "life.coral")
        one(.nature, "horror.bloodmoon")

        one(.life, "hand.made")
        one(.life, "hand.kept")
        one(.life, "life.stock")
        put(.life, ["hand.magnet", "hand.pack", "hand.unpack"], "Pick up", "Lift a crowd, or pack it away for a better place.")
        one(.life, "hand.flick")
        put(.life, ["hand.kill", "hand.erase"], "Remove", "Switch them off, or rub them out without a trace.")
        one(.life, "hand.clone")
        one(.life, "hand.possess")
        one(.life, "hand.favourite")
        put(.life, ["hand.befriend", "hand.love", "hand.fight", "hand.follow", "hand.convert"], "Between two", "Pick one being, then the other. They take it from there.")
        put(.life, ["hand.send", "hand.gather"], "Call here", "Point to the meeting place for your selection or favourites.")
        put(.life, ["hand.revive", "gore.raise", "gore.bury"], "The dead", "Bring them back or lay them to rest.")
        put(.life, ["horror.bite", "horror.moonbite", "horror.hollow", "horror.cure"], "Night curses", "Give or cure a taste for midnight snacks.")
        one(.life, "horror.reveal")
        one(.life, "life.rise")
        put(.life, ["beehive", "anthill", "cabinet", "freezer", "kiln", "sundial", "hummingLamp", "mutteringLamp"].map { "life.place." + $0 }, "Landmarks", "Put up a hive, a guarded tower or a lamp with opinions.")
        let creatures = Dictionary(grouping: powers.filter { $0.id.hasPrefix("hand.spawn.") }, by: \.group)
        for g in chips + creatures.keys.filter({ !chips.contains($0) }).sorted() { for p in creatures[g] ?? [] { one(.life, p.id) } }

        put(.peoples, ["hand.village", "hand.kingdom", "hand.family", "hand.army"], "Spawn group", "Choose who comes. They already know each other.")
        one(.peoples, "towns.found")
        one(.peoples, "hand.join")
        one(.peoples, "hand.home")
        put(.peoples, ["house", "hall", "fire", "well", "store", "mill", "bakery", "apiary", "market", "mine", "smithy", "dock", "infirmary", "barracks", "tower", "dummy", "temple", "library", "statue", "graveyard"].map { "towns.raise." + $0 }, "Build", "Pick a building and a spot in the village.")
        put(.peoples, ["towns.improve", "towns.wake", "towns.burn"], "Change house", "Click a building to improve, wake or burn it.")
        put(.peoples, ["towns.repair", "towns.raze"], "House brush", "Sweep over buildings to repair or remove them.")
        put(.peoples, ["states.paint", "states.scissors", "towns.claim", "towns.cut"], "Borders", "Change which land belongs to a village.")
        one(.peoples, "states.crown")
        put(.peoples, ["states.ally", "states.war"], "Two kingdoms", "Pick two kingdoms to make friends or enemies.")
        put(.peoples, ["states.peace", "states.discord", "states.spite"], "Foreign ties", "Change one kingdom's wars or alliances.")
        one(.peoples, "states.breakaway")
        one(.peoples, "states.scheme")
        one(.peoples, "states.hush")
        put(.peoples, ["all", "words", "kin", "crown", "ways", "faith"].map { "states.dust." + $0 }, "Forget", "Dust away a language, a loyalty or the whole lot.")

        for id in ["thumper", "popper", "hermit", "shower", "eraser", "button", "bigbutton", "parcel", "clock", "squeaker", "bath", "wick", "rockets"] { one(.ruin, "ruin." + id) }
        put(.ruin, ["ruin.quake", "ruin.whirl", "ruin.meteor", "ruin.heatwave"], "Calamities", "Point to where the trouble starts.")
        put(.ruin, ["ruin.bandits", "ruin.dragon", "ruin.hexer", "ruin.interns", "ruin.frost", "ruin.necromancer", "ruin.snowmen", "ruin.saucers", "ruin.embers"], "Invasions", "Call in uninvited guests.")
        one(.ruin, "ruin.ratking")
        one(.ruin, "ruin.madthoughts")
        one(.ruin, "ruin.fate")
        put(.ruin, ["ruin.tangle", "ruin.slumber", "ruin.gourd", "ruin.foundry"], "Nests", "Plant a nest that wants the whole valley.")
        one(.ruin, "ruin.bitrot")
        one(.ruin, "ruin.backup")
        put(.ruin, ["ruin.egg", "ruin.harp", "ruin.mould", "ruin.screen"], "Lures", "Place something nobody can walk past.")
        for id in ["ruin.gust", "ruin.marble", "ruin.glass", "ruin.sleigh", "ruin.wake", "gore.blood", "gore.limb"] { one(.ruin, id) }

        put(.gifts, ["hand.heal", "gifts.cure", "gifts.rain", "gifts.light", "gifts.dispel", "gifts.vaccinate"], "Heal", "Put everything right or choose one remedy.")
        put(.gifts, ["gore.mend", "gore.brass"], "Limbs", "Grow back a limb or fit a brass one.")
        put(.gifts, ["hand.traits", "hand.statuses", "hand.items", "gifts.teach", "hand.turn", "hand.groups"], "Edit crowd", "Fill a basket, then paint changes onto a crowd.")
        put(.gifts, ["bless", "shield", "coffee", "enlarge", "enchant", "sparks", "hide"].map { "gifts." + $0 }, "Blessings", "Give somebody an unfair advantage.")
        put(.gifts, ["gifts.nudge", "gifts.inspire", "gifts.feast", "gifts.love"], "Cheer up", "A better day, by brushfuls.")
        put(.gifts, ["gifts.feed", "gifts.coins"], "Supplies", "Fill their bellies or their pockets.")
        put(.gifts, ["curse", "mad", "anger", "fear", "sleep", "silence", "slow", "stun", "confuse"].map { "gifts." + $0 }, "Curses", "Make life difficult for everyone under the brush.")
        put(.gifts, ["gifts.ignite", "gifts.freeze", "gifts.charge", "gifts.poison"], "Afflict", "Set them alight, freeze, charge or poison them.")
        put(.gifts, ["fanfever", "smogcough", "sootfever", "glitch", "yawns", "echo", "rust"].map { "gifts.give-" + $0 }, "Illness", "Start an outbreak. Hand washing advised.")
        put(.gifts, ["gifts.arm", "gifts.mend", "gifts.disarm"], "Gear", "Arm, repair or disarm a crowd.")
        one(.gifts, "gifts.drop")
        one(.gifts, "gifts.legend")
        one(.gifts, "gifts.drill")
        one(.gifts, "gifts.forget")
        one(.gifts, "gifts.cast")
        put(.gifts, ["gifts.coin", "gifts.callback"], "The coin", "Send half the living elsewhere, or call them back.")

        for id in ["heal", "rebuild", "soldiers", "peace", "golem", "dragon"] { one(.world, "city." + id) }
        put(.world, ["city.rain", "city.snow", "city.sun", "city.storm"], "City weather", "Change the weather across the whole city.")
        for p in powers where remaining[p.id] != nil && elsewhere[p.id] == nil { one(p.tab, p.id) }
        return result
    }

    /// Creature chips, in order; a group nobody has listed comes after them.
    static let chips = ["Animals", "Water animals", "Small things", "Peoples", "Monsters", "Undead", "Giants", "Characters", "Machines", "Boats"]

    /// Plain words where a power's own name is a joke, a riddle or too long for a button.
    private static let labels: [String: String] = [
        "hand.made": "Custom spawn", "hand.kept": "Saved setup", "hand.magnet": "Magnet", "hand.pack": "Pack", "hand.unpack": "Unpack", "hand.clone": "Clone", "hand.flick": "Sling", "hand.kill": "Kill",
        "hand.erase": "Erase", "hand.heal": "Everything", "hand.revive": "Revive", "hand.favourite": "Favourite", "hand.traits": "Traits", "hand.statuses": "Statuses", "hand.items": "Gear", "hand.groups": "Membership",
        "hand.turn": "Change kind", "hand.befriend": "Friends", "hand.love": "Love", "hand.fight": "Fight", "hand.follow": "Follow", "hand.join": "Join village", "hand.send": "Selection", "hand.gather": "Favourites",
        "hand.copy": "Copy", "hand.stamp": "Stamp", "hand.spawn.headlessRider": "Headless", "hand.spawn.hoppingVampire": "Hop vampire", "hand.spawn.mosquito": "Mosquito", "hand.spawn.plagueDoctor": "Plague doc", "hand.spawn.heavy": "Heavy guard", "hand.spawn.hazmat": "Hazmat crew",
        "hand.spawn.armadillofolk": "Dillofolk", "hand.spawn.crocodilefolk": "Crocfolk", "hand.spawn.mycel": "Mushroom man", "hand.spawn.fireElemental": "Fire spirit", "hand.spawn.drone": "Drone", "hand.spawn.walkingHouse": "Living house", "hand.spawn.walkingTree": "Living tree", "hand.spawn.antBlue": "Blue ant",
        "hand.spawn.antGreen": "Green ant", "hand.spawn.antBlack": "Black ant", "hand.spawn.antRed": "Red ant", "hand.spawn.handOfGod": "God's finger", "hand.spawn.yellowKing": "Yellow King", "hand.spawn.deepOne": "Deep One",
        "land.lower": "Dig", "land.sponge": "Stains", "land.bucket": "Liquids", "land.sickle": "Plants", "land.axe": "Trees", "land.pick": "Rocks", "land.spade": "Biome", "land.wreck": "Structures",
        "land.copy": "Copy", "land.stamp": "Stamp", "land.gliderUp": "Make hills", "land.gliderDown": "Make holes", "land.wallStone": "Stone", "land.wallPlank": "Planks", "land.wallHedge": "Hedge", "land.wallBrass": "Brass",
        "land.wallIce": "Ice", "land.wallGlass": "Glass", "land.wallLight": "Light", "land.wallGrumbling": "Grumbling", "land.water": "Water", "land.solder": "Solder", "land.heat": "Warm", "land.cold": "Freeze",
        "land.ventsteam": "Steam", "land.ventsolder": "Solder", "land.ventetch": "Etchant", "land.deep": "Deep sea", "land.ocean": "Sea", "land.summit": "Snowy peak", "land.seed.toadstool": "Toadstools", "land.seed.lanternHollow": "Lanterns",
        "land.seed.clockOrchard": "Clock trees", "land.plant.stone": "Boulders", "land.plant.copper": "Copper", "land.plant.silicon": "Silicon", "land.plant.gold": "Gold", "land.plant.cobalt": "Cobalt", "land.plot.star": "Star", "land.plot.arm": "Arm",
        "land.plot.dog": "Dog", "land.plot.snail": "Snail", "land.plot.chip": "Chip", "land.plot.castle": "Castle", "land.plot.maze": "Maze", "land.plot.eye": "Eye", "land.plot.wave": "Waves", "land.plot.key": "Key",
        "land.plot.moon": "Moon",
        "sky.raincloud": "Rain", "sky.thundercloud": "Thunder", "sky.snowcloud": "Snow", "sky.seedcloud": "Seeds", "sky.sootcloud": "Soot", "sky.straycloud": "Magic", "sky.tempercloud": "Anger", "sky.embercloud": "Embers",
        "sky.etchcloud": "Etchant", "sky.soldercloud": "Solder", "sky.lightning": "Small", "sky.great": "Great",
        "states.crown": "Make king", "states.war": "Start war", "states.ally": "Ally", "states.peace": "End wars", "states.spite": "Attack all", "states.discord": "End alliance", "states.breakaway": "Break away", "states.scheme": "Start plot",
        "states.hush": "Stop plots", "states.paint": "Paint border", "states.scissors": "Cut border", "states.dust.all": "Everything", "states.dust.words": "Language", "states.dust.kin": "Family", "states.dust.crown": "Kingdom", "states.dust.ways": "Customs",
        "states.dust.faith": "Faith",
        "towns.found": "New village", "towns.claim": "To nearest", "towns.cut": "No owner", "towns.wake": "Bring alive", "towns.burn": "Set alight", "towns.raze": "Take down", "towns.raise.fire": "Campfire", "towns.raise.dummy": "Dummy",
        "life.stock": "Add wildlife", "life.rise": "Make smart", "life.place.cabinet": "Mind cabinet", "life.place.freezer": "Ice tower", "life.place.kiln": "Fire tower", "life.place.sundial": "Sleep tower", "life.place.hummingLamp": "Bug lamp", "life.place.mutteringLamp": "Daze lamp",
        "horror.bite": "Vampire", "horror.moonbite": "Werewolf", "horror.hollow": "Hunger", "horror.cure": "Cure", "horror.reveal": "Unmask",
        "gore.raise": "Raise dead", "gore.mend": "Regrow", "gore.limb": "Remove limb",
        "ruin.popper": "Small bomb", "ruin.eraser": "Erase bomb", "ruin.hermit": "Crab bomb", "ruin.shower": "Solder rain", "ruin.button": "Red button", "ruin.bigbutton": "Huge button", "ruin.clock": "Time bomb", "ruin.squeaker": "Land mine",
        "ruin.rockets": "Fireworks", "ruin.dragon": "Dragon", "ruin.hexer": "Wild mage", "ruin.frost": "Frostlings", "ruin.madthoughts": "Mad thoughts", "ruin.snowmen": "Snowmen", "ruin.foundry": "Foundry", "ruin.backup": "Memory stone",
        "ruin.fate": "Random ruin", "ruin.glass": "Magnifier", "ruin.sleigh": "Gift sleigh", "ruin.wake": "Animate",
        "gifts.coin": "Banish half", "gifts.callback": "Bring back", "gifts.cast": "Cast spell", "gifts.drop": "Drop items", "gifts.legend": "Rare item", "gifts.teach": "Teach magic", "gifts.drill": "Learn move", "gifts.forget": "Lose spells",
        "gifts.bless": "Blessing", "gifts.shield": "Shield", "gifts.coffee": "Speed", "gifts.enlarge": "Grow", "gifts.enchant": "Enchant", "gifts.sparks": "More magic", "gifts.hide": "Invisible", "gifts.nudge": "Work harder",
        "gifts.inspire": "Inspire", "gifts.feast": "Party", "gifts.love": "Love", "gifts.feed": "Feed", "gifts.coins": "Money", "gifts.curse": "Weaken", "gifts.mad": "Madness", "gifts.anger": "Anger",
        "gifts.fear": "Fear", "gifts.sleep": "Sleep", "gifts.silence": "Silence", "gifts.slow": "Slow", "gifts.stun": "Stun", "gifts.confuse": "Confuse", "gifts.ignite": "Ignite", "gifts.freeze": "Freeze",
        "gifts.charge": "Charge", "gifts.poison": "Poison", "gifts.cure": "Illness", "gifts.rain": "Healing rain", "gifts.light": "Purify", "gifts.dispel": "Remove magic", "gifts.vaccinate": "Vaccinate", "gifts.arm": "Arm",
        "gifts.mend": "Repair", "gifts.disarm": "Disarm", "gifts.give-rust": "Rust"
    ]
}
