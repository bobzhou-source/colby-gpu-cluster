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
        String((labels[power.id] ?? power.name).prefix(12))
    }

    /// The first ID is the permanent address of a button, even in a partial catalogue.
    static func all(_ powers: [Power]) -> [PowerFamily] {
        var remaining = Dictionary(uniqueKeysWithValues: powers.map { ($0.id, $0) })
        var result: [PowerFamily] = []
        func put(_ tab: PowerTab, _ ids: [String], _ name: String? = nil, _ line: String? = nil) {
            let members = ids.compactMap { remaining.removeValue(forKey: $0) }
            guard let first = members.first else { return }
            result.append(PowerFamily(id: ids[0], tab: tab, name: name ?? short(first), line: line ?? first.hint, members: members.map(\.id)))
        }
        func one(_ tab: PowerTab, _ id: String) { put(tab, [id]) }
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
        put(.nature, ["sky.rain", "sky.snow"], "Rain or snow", "Paint a shower that stays where you put it.")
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
        one(.life, "hand.magnet")
        one(.life, "hand.flick")
        put(.life, ["hand.pack", "hand.unpack"], "Carry", "Pack a crowd, then let them out in a better place.")
        one(.life, "hand.clone")
        one(.life, "hand.erase")
        one(.life, "hand.possess")
        one(.life, "hand.favourite")
        put(.life, ["hand.send", "hand.gather"], "Call here", "Point to the meeting place for your selection or favourites.")
        one(.life, "hand.home")
        put(.life, ["hand.befriend", "hand.love", "hand.fight", "hand.follow", "hand.join", "hand.convert"], "Between two", "Pick one being, then the other. They take it from there.")
        put(.life, ["horror.bite", "horror.moonbite", "horror.hollow", "horror.cure"], "Night curses", "Give or cure a taste for midnight snacks.")
        one(.life, "horror.reveal")
        put(.life, ["hand.revive", "gore.raise", "gore.bury"], "The dead", "Bring them back or lay them to rest.")
        one(.life, "life.rise")
        put(.life, ["life.place.beehive", "life.place.anthill"], "Insect homes", "Millions of tiny feet, no stairs.")
        put(.life, ["life.place.freezer", "life.place.kiln", "life.place.sundial"], "Towers", "Build a magic tower, guards included.")
        put(.life, ["life.place.hummingLamp", "life.place.mutteringLamp"], "Lamps", "Light a lamp that meddles with passers-by.")
        one(.life, "life.place.cabinet")
        for p in powers where p.id.hasPrefix("hand.spawn.") { one(.life, p.id) }

        put(.peoples, ["hand.village", "hand.kingdom", "hand.family", "hand.army"], "Spawn group", "Choose who comes. They already know each other.")
        one(.peoples, "towns.found")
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

        put(.ruin, ["ruin.thumper" ] )
        for id in ["popper", "hermit", "shower", "eraser", "button", "bigbutton", "parcel", "clock", "squeaker", "bath", "wick", "rockets"] { one(.ruin, "ruin." + id) }
        put(.ruin, ["ruin.quake", "ruin.whirl", "ruin.meteor", "ruin.heatwave"], "Calamities", "Point to where the trouble starts.")
        put(.ruin, ["ruin.bandits", "ruin.dragon", "ruin.hexer", "ruin.interns", "ruin.frost", "ruin.necromancer", "ruin.snowmen", "ruin.saucers", "ruin.embers", "ruin.ratking"], "Invasions", "Call in uninvited guests.")
        one(.ruin, "ruin.madthoughts")
        one(.ruin, "ruin.fate")
        put(.ruin, ["ruin.tangle", "ruin.slumber", "ruin.gourd", "ruin.foundry"], "Nests", "Plant a nest that wants the whole valley.")
        one(.ruin, "ruin.bitrot")
        one(.ruin, "ruin.backup")
        put(.ruin, ["ruin.egg", "ruin.harp", "ruin.mould", "ruin.screen"], "Lures", "Place something nobody can walk past.")

        put(.gifts, ["hand.heal", "gifts.cure", "gifts.rain", "gifts.light", "gifts.dispel", "gifts.vaccinate"], "Heal", "Put everything right or choose one remedy.")
        put(.gifts, ["gore.mend", "gore.brass"], "Limbs", "Grow back a limb or fit a brass one.")
        put(.gifts, ["hand.traits", "hand.statuses", "hand.items", "hand.groups"], "Edit crowd", "Fill a basket, then paint changes onto a crowd.")
        one(.gifts, "hand.turn")
        put(.gifts, ["bless", "shield", "coffee", "enlarge", "enchant", "sparks", "hide"].map { "gifts." + $0 }, "Blessings", "Give somebody an unfair advantage.")
        put(.gifts, ["gifts.nudge", "gifts.inspire", "gifts.feast", "gifts.love"], "Cheer up", "A better day, by brushfuls.")
        put(.gifts, ["gifts.feed", "gifts.coins"], "Supplies", "Fill their bellies or their pockets.")
        put(.gifts, ["curse", "mad", "anger", "fear", "sleep", "silence", "slow", "stun", "confuse"].map { "gifts." + $0 }, "Curses", "Make life difficult for everyone under the brush.")
        put(.gifts, ["gifts.ignite", "gifts.freeze", "gifts.charge", "gifts.poison"], "Afflict", "Set them alight, freeze, charge or poison them.")
        put(.gifts, ["fanfever", "smogcough", "sootfever", "glitch", "yawns", "echo", "rust"].map { "gifts.give-" + $0 }, "Illness", "Start an outbreak. Hand washing advised.")
        put(.gifts, ["gifts.arm", "gifts.mend", "gifts.disarm"], "Gear", "Arm, repair or disarm a crowd.")
        one(.gifts, "gifts.drop")
        one(.gifts, "gifts.legend")
        put(.gifts, ["gifts.teach", "gifts.drill", "gifts.forget"], "Training", "Choose lessons first, or brush on a move or erase spells.")
        one(.gifts, "gifts.cast")
        one(.gifts, "gifts.coin")
        one(.gifts, "gifts.callback")

        put(.world, ["city.rain", "city.snow", "city.sun", "city.storm"], "City weather", "Change the weather across the whole city.")
        for p in powers where remaining[p.id] != nil && elsewhere[p.id] == nil { one(p.tab, p.id) }
        return result
    }

    private static let labels = [
        "hand.made": "Custom spawn", "hand.kept": "Saved spawn", "hand.pack": "Pack", "hand.unpack": "Unpack", "hand.clone": "Clone", "hand.flick": "Sling", "hand.kill": "Kill", "hand.heal": "Everything", "hand.revive": "Revive", "hand.favourite": "Favourite", "hand.traits": "Traits", "hand.statuses": "Statuses", "hand.items": "Gear", "hand.groups": "Membership", "hand.turn": "Change kind",
        "hand.befriend": "Friends", "hand.love": "Love", "hand.fight": "Fight", "hand.follow": "Follow", "hand.join": "Join village", "hand.send": "Selection", "hand.gather": "Favourites",
        "states.crown": "Make king", "states.war": "Start war", "states.ally": "Ally", "states.peace": "End wars", "states.spite": "Attack all", "states.discord": "Leave allies", "states.breakaway": "Break away", "states.scheme": "Start plot", "states.hush": "Stop plots", "towns.found": "Found town",
        "horror.bite": "Vampire", "horror.moonbite": "Werewolf", "horror.hollow": "Hunger", "horror.cure": "Cure", "horror.reveal": "Reveal", "gore.raise": "Raise dead", "gore.mend": "Regrow", "gore.limb": "Remove limb",
        "gifts.coin": "Banish half", "gifts.callback": "Bring back", "gifts.cast": "Cast spell", "gifts.drop": "Drop items", "gifts.legend": "Rare item", "gifts.teach": "Teach", "gifts.drill": "Learn move", "gifts.forget": "Lose spells"
    ]
}
