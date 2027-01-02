import Foundation
import simd
import VoxelEngine
import WorldSim

// What a village can have: its buildings, trades, boats and urges.

/// How a kind of building is made and where it likes to stand. `Entry` says what it does.
struct Blueprint: Sendable { enum Place: Sendable { case middle, home, near, edge, shore, rock, quiet }
    struct Tier: Sendable { let cost: [Good: Int], work: Float, beds: Int; init(_ cost: [Good: Int], _ work: Float, beds: Int = 0) { (self.cost, self.work, self.beds) = (cost, work, beds) } }
    let size: SIMD2<Int>, place: Place, tiers: [Tier]
    /// Built from this many people on, one more for every so many, and only after these.
    let from, per: Int, after: [String]
    /// Of stone from this tier on: it does not burn.
    let stoneFrom: Int
    init(_ w: Int, _ d: Int, _ place: Place, from: Int = 0, per: Int = 10_000, after: [String] = ["fire"], stoneFrom: Int = 9, _ tiers: Tier...) { (self.size, self.place, self.from, self.per, self.after, self.stoneFrom, self.tiers) = (SIMD2(w, d), place, from, per, after, stoneFrom, tiers) }
    static let all: [String: Blueprint] = [
        "fire": .init(1, 1, .middle, after: [], stoneFrom: 0, .init([:], 3)),
        "house": .init(2, 2, .home, stoneFrom: 3, .init([.wood: 3], 8, beds: 3), .init([.wood: 6], 12, beds: 4), .init([.wood: 4, .stone: 4], 14, beds: 5), .init([.stone: 10, .wood: 3], 18, beds: 6), .init([.stone: 12, .brass: 2], 22, beds: 8), .init([.stone: 14, .glass: 3, .brass: 2], 26, beds: 10)),
        "hall": .init(3, 3, .middle, from: 6, stoneFrom: 1, .init([.wood: 12], 24, beds: 4), .init([.stone: 16, .wood: 6], 34, beds: 6), .init([.stone: 26, .brass: 4, .glass: 2], 44, beds: 8)),
        "store": .init(2, 2, .near, from: 8, per: 28, .init([.wood: 6], 10)),
        "mill": .init(2, 2, .near, from: 9, stoneFrom: 1, .init([.wood: 10], 16), .init([.stone: 12, .wood: 4], 24)),
        "well": .init(1, 1, .near, from: 10, per: 45, stoneFrom: 0, .init([.stone: 5], 10)),
        "dock": .init(2, 2, .shore, from: 9, per: 30, .init([.wood: 10], 16), .init([.wood: 14, .stone: 4], 22)),
        "mine": .init(2, 2, .rock, from: 11, .init([.wood: 8], 18)),
        "smithy": .init(2, 2, .near, from: 14, per: 60, .init([.stone: 8, .wood: 4], 18)),
        "bakery": .init(2, 2, .near, from: 13, per: 45, .init([.wood: 6, .stone: 4], 14)),
        "apiary": .init(1, 1, .edge, from: 12, per: 40, .init([.wood: 3], 6)),
        "graveyard": .init(3, 2, .quiet, from: 14, stoneFrom: 0, .init([.stone: 4], 10)),
        "fold": .init(3, 2, .edge, from: 8, per: 30, .init([.wood: 4], 8)),
        "barracks": .init(3, 2, .edge, from: 16, after: ["hall"], .init([.wood: 10, .stone: 6], 22)),
        "dummy": .init(1, 1, .edge, from: 16, per: 30, after: ["barracks"], .init([.wood: 2], 4)),
        "tower": .init(1, 1, .edge, from: 18, per: 40, after: ["hall"], stoneFrom: 0, .init([.stone: 8, .wood: 3], 18)),
        "market": .init(3, 2, .near, from: 18, per: 60, after: ["store"], .init([.wood: 10], 16)),
        "infirmary": .init(2, 2, .near, from: 20, per: 80, after: ["hall"], .init([.wood: 8, .stone: 4], 18)),
        "statue": .init(1, 1, .middle, from: 20, after: ["hall"], stoneFrom: 0, .init([.stone: 10], 14)),
        "temple": .init(3, 3, .near, from: 24, after: ["statue"], stoneFrom: 0, .init([.stone: 20, .wood: 4], 34)),
        "library": .init(2, 2, .near, from: 24, after: ["hall"], .init([.wood: 8, .stone: 8], 24))]
    static let boats: [String: [Good: Int]] = ["fishingBoat": [.wood: 6], "tradeBoat": [.wood: 10, .cloth: 1], "ferryBoat": [.wood: 12]] }

extension Good { /// What one is worth at the market.
    var price: Int { switch self { case .grain, .berries, .wood, .stone, .bones, .manure: 1; case .fruit, .mushrooms, .herbs, .fish, .garlic, .hide, .blood, .milk, .eggs, .wool: 2; case .meat, .bread, .honey, .copper, .cloth, .current: 3; case .stew, .sweets, .tea, .coffee, .silicon, .brass, .glass: 4; case .dreams, .scales, .cobalt: 7; case .gold: 10; case .moonstone, .starmetal: 16 } }
    /// Who can live on it.
}

extension TownsDomain {
    public static let laws: [Law] = [
        Law("towns.found", "Villages", "New villages", "Whoever has no home looks for a good spot and lights a fire", true), Law("towns.settlers", "Villages", "Settlers", "Full villages send people out to begin another", true),
        Law("towns.grow", "Villages", "Spreading land", "Villagers walk to the edge and claim a little more", true), Law("towns.migrants", "Villages", "Strangers at the fire", "Once a year newcomers ask whether there is soup", true),
        Law("towns.fires", "Villages", "Houses burn", "Fire takes wooden houses, and the ones beside them", true), Law("towns.trade", "Villages", "Trade", "Boats and carters carry what one has and the other lacks", true),
        Law("towns.homeground", "Villages", "Home ground", "Halls of some peoples slowly plant the land they come from", false), Law("towns.free", "Hatch", "Free materials", "Nobody asks who pays for the bricks", false), Law("towns.instant", "Hatch", "Instant building", "One tap of the hammer is enough", false)]

    public static let urges: [Urge] = [
        Urge("towns.found", "Looking for a home", "Somewhere with a view and few alarms.", .wish, rest: 12, if: [.me(.person), .not(.me(.child)), .not(.belongs(.village)), .law("towns.found")]),
        Urge("towns.eat", "Eating at the store", "It smells of supper.", .pressing, weight: 6, rest: 8, if: [.belongs(.village), .need(.food, below: 0.5)]),
        Urge("towns.mend", "Seeing the healer", "It is only a scratch. A long one.", .pressing, weight: 2, rest: 40, if: [.belongs(.village), .healthBelow(0.5)]),
        Urge("towns.board", "Going aboard", "One foot on the plank already.", .pressing, common: false), Urge("towns.settle", "Moving out", "Everything they own is on one cart.", .pressing, common: false),
        Urge("towns.quench", "Fighting the fire", "Buckets, quickly.", .pressing, weight: 9, rest: 1, common: false),
        Urge("towns.shelter", "Coming in from the storm", "The washing can look after itself.", .pressing, weight: 6, rest: 10, common: false, if: [.belongs(.village), .not(.indoors)]),
        // Work is part of the day. Only a store that will not last the year or a missing roof puts a trade before everything else people like to do.
        Urge("towns.needed", "Needed at work", "Somebody has to, and today it cannot wait.", .wish, weight: 3, rest: 3, common: false, if: [.belongs(.village)]),
        Urge("towns.fieldwork", "In the fields", "A short season and a long year to feed.", .pressing, rest: 0, common: false),
        Urge("towns.feast", "Feasting at the fire", "Long tables, short speeches.", .wish, common: false),
        Urge("towns.sleep", "Sleeping at home", "Lights out, mostly.", .wish, weight: 5, rest: 15, if: [.belongs(.village), .night, .need(.sleep, below: 0.75), .not(.trait("nightowl"))]),
        Urge("towns.nap", "Sleeping by day", "Shutters closed, sign on the door.", .wish, weight: 5, rest: 15, if: [.belongs(.village), .not(.night), .trait("nightowl"), .need(.sleep, below: 0.75)]),
        Urge("towns.warm", "Warming up", "Fingers first.", .wish, weight: 3, rest: 10, if: [.belongs(.village), .need(.warmth, below: 0.35)]),
        Urge("towns.pray", "At the temple", "Asking politely.", .daily, weight: 2, rest: 60, if: [.belongs(.village), .need(.belief, below: 0.4)]),
        Urge("towns.claim", "Pacing out land", "Up to that tree. And the tree.", .daily, weight: 0.4, rest: 40, if: [.belongs(.village), .not(.me(.child)), .law("towns.grow")]),
        Urge("towns.sit", "By the fire", "The same story, with a bigger fish.", .idle, weight: 2, rest: 25, if: [.belongs(.village)]), Urge("towns.stroll", "Strolling in town", "Hands behind the back.", .idle, weight: 1.5, rest: 10, if: [.belongs(.village)]),
        Urge("towns.drink", "At the well", "News travels by bucket.", .idle, rest: 40, if: [.belongs(.village)]), Urge("towns.shop", "At the market", "Just looking.", .idle, rest: 45, if: [.belongs(.village)]),
        Urge("towns.study", "In the library", "Shh.", .idle, weight: 0.8, rest: 60, if: [.belongs(.village), .not(.stat(.wits, above: 30))]), Urge("towns.train", "Hitting the dummy", "It never learns either.", .idle, weight: 0.4, rest: 30, if: [.belongs(.village), .not(.me(.child))])]
        + jobs.compactMap { j in j.id == "firefighter" ? nil : Urge("towns.\(j.id)", j.task, j.line, .daily, weight: 5, rest: 1.5, common: false, if: [.belongs(.village)]) }

    /// A trade: what it is called while at work, and its entry.
    struct Job: Sendable { let id, name, task, line: String, takes, gives: [Good: Int], tie: [String], rules: [Rule], add: [Stat: Float] }
    static let jobs: [Job] = [
        Job(id: "builder", name: "Builder", task: "Building", line: "Measures once, hammers four times.", takes: [.wood: 1, .stone: 1], gives: [:], tie: ["building.house", "building.hall"], rules: [Rule(.seen(.burnt), .mood(-0.15, "I had only just finished that.")), Rule(.seen(.built), .mood(0.12, "Straight. Nearly."))], add: [:]),
        Job(id: "farmer", name: "Farmer", task: "Farming", line: "Talks to the wheat and gets answers.", takes: [.manure: 1], gives: [.grain: 4], tie: ["building.mill"], rules: [Rule(.seen(.burnt), .mood(-0.2, "The whole harvest smells of toast."))], add: [:]),
        Job(id: "woodcutter", name: "Woodcutter", task: "Cutting wood", line: "Apologises to each tree.", takes: [:], gives: [.wood: 4], tie: ["building.store", "building.house"], rules: [Rule(.always, if: [.ground(.fire, above: 0.1)], .mood(-0.1, "Those were good trees."))], add: [.damage: 1]),
        Job(id: "miner", name: "Miner", task: "Down the mine", line: "Comes up in spring, blinking.", takes: [:], gives: [.stone: 6, .copper: 1, .silicon: 1, .cobalt: 1, .gold: 1, .moonstone: 1], tie: ["building.mine", "building.smithy"], rules: [Rule(.to(.discovered), .mood(0.3, "It glittered at me."), .money(8), .renown(3))], add: [.armour: 2]),
        Job(id: "digger", name: "Digger", task: "Breaking stone", line: "Every boulder is a door that has not been opened.", takes: [:], gives: [.stone: 3, .copper: 2, .silicon: 2, .gold: 1, .cobalt: 1, .moonstone: 1], tie: ["building.store", "building.smithy"], rules: [], add: [.damage: 1]),
        Job(id: "fisher", name: "Fisher", task: "Fishing", line: "Has seen the big one. Twice.", takes: [:], gives: [.fish: 2], tie: ["building.dock", "building.store"], rules: [Rule(.always, if: [.ground(.water, above: 0.3), .chance(0.02)], .afflict("wet", 10))], add: [:]),
        Job(id: "hunter", name: "Hunter", task: "Hunting for the village", line: "Leaves quietly, returns with supper.", takes: [:], gives: [.meat: 3, .hide: 1, .bones: 1], tie: ["species.wolf", "building.store"], rules: [Rule(.by(.killed), if: [.other(.beast)], .renown(1), .mood(0.05, "Supper."))], add: [.damage: 3, .stealth: 2]),
        Job(id: "gatherer", name: "Gatherer", task: "Picking fruit", line: "One for the basket, one for now.", takes: [:], gives: [.fruit: 2, .berries: 2, .mushrooms: 2], tie: ["building.store", "building.bakery"], rules: [], add: [:]),
        Job(id: "herbalist", name: "Herbalist", task: "Picking herbs", line: "Knows eleven kinds of green.", takes: [:], gives: [.herbs: 2, .garlic: 1], tie: ["building.infirmary", "building.bakery"], rules: [Rule(.always, if: [.ground(.taint, above: 0.2)], .ground(.taint, -0.05, radius: 1))], add: [.wits: 1]),
        Job(id: "beekeeper", name: "Beekeeper", task: "Asking the bees", line: "Moves slowly and hums the right note.", takes: [:], gives: [.honey: 3], tie: ["building.apiary", "building.bakery"], rules: [Rule(.always, if: [.chance(0.01)], .mood(0.05, "They remembered me."))], add: [:]),
        Job(id: "shepherd", name: "Shepherd", task: "Minding the herd", line: "Knows each one by name. They know about the bread.", takes: [.wool: 2], gives: [.milk: 2, .eggs: 1, .wool: 2, .cloth: 1], tie: ["building.fold", "species.sheep", "species.cow"], rules: [Rule(.always, if: [.chance(0.01)], .mood(0.05, "All there. I counted them, and stayed awake."))], add: [.sight: 1]),
        Job(id: "cook", name: "Cook", task: "Cooking", line: "Tastes everything, admits nothing.", takes: [.grain: 2, .meat: 1, .mushrooms: 1, .honey: 1, .herbs: 1, .milk: 1, .eggs: 1], gives: [.bread: 3, .stew: 3, .sweets: 2, .tea: 2], tie: ["building.bakery"], rules: [Rule(.always, if: [.chance(0.01)], .mood(0.05, "They licked the pot."))], add: [:]),
        Job(id: "smith", name: "Smith", task: "At the anvil", line: "Sings in time with the hammer.", takes: [.copper: 2, .silicon: 2, .hide: 1, .stone: 1], gives: [.brass: 1, .glass: 1, .cloth: 1], tie: ["building.smithy"], rules: [Rule(.always, if: [.chance(0.1)], .ground(.heat, 0.02, radius: 0))], add: [.damage: 2]),
        Job(id: "roadmaker", name: "Road maker", task: "Laying road", line: "Believes every quarrel is a missing path.", takes: [:], gives: [:], tie: ["building.house", "building.fire", "building.market"], rules: [Rule(.seen(.built), .mood(0.05, "It will need a path."))], add: [:]),
        Job(id: "cleaner", name: "Cleaner", task: "Clearing up", line: "Finds a spoon in every ruin.", takes: [:], gives: [.wood: 1, .stone: 2], tie: ["building.house", "building.store"], rules: [Rule(.seen(.ruined), .mood(-0.05, "And who sweeps that?"))], add: [:]),
        Job(id: "mucker", name: "Muck carter", task: "Carting muck", line: "Nobody stands near, everybody eats well.", takes: [:], gives: [.manure: 3], tie: ["building.house", "building.mill"], rules: [Rule(.always, if: [.ground(.taint, above: 0.1)], .ground(.taint, -0.1, radius: 1))], add: [:]),
        Job(id: "carter", name: "Carter", task: "Trading by cart", line: "Has a cousin in every village.", takes: [:], gives: [:], tie: ["building.market", "building.store", "building.tradeBoat"], rules: [Rule(.to(.stole), .mood(-0.2, "The cart was full an hour ago."))], add: [.charm: 2, .pace: 0.1]),
        Job(id: "healer", name: "Healer", task: "Nursing", line: "Cold hands, warm soup.", takes: [.herbs: 1], gives: [:], tie: ["building.infirmary"], rules: [Rule(.seen(.died), .mood(-0.15, "One more day would have done it.")), Rule(.seen(.healed), .mood(0.1, "Good as new. Sign here."))], add: [.wits: 2]),
        Job(id: "firefighter", name: "Firefighter", task: "Fighting the fire", line: "Whoever stood nearest to the bucket.", takes: [:], gives: [:], tie: ["status.burning", "building.well", "building.house"], rules: [Rule(.seen(.burnt), .renown(1))], add: [.armour: 3])]

    public static let entries: [Entry] = jobs.map { j in Entry(.job, j.id, j.name, j.line) { $0.takes = j.takes; $0.gives = j.gives; $0.affects = j.tie; $0.affectedBy = j.tie; $0.rules = j.rules; $0.add = j.add; $0.urges = j.id == "firefighter" ? ["towns.quench": 1] : j.id == "smith" ? ["towns.smith": 1, "gifts.craft": 5] : ["towns.\(j.id)": 1, "towns.needed": 1] } } + buildings

    private static func house(_ id: String, _ name: String, _ line: String, _ tags: Tags = [], gives: [Good: Int] = [:], uses: [Good: Int] = [:], tie: [String] = [], _ rules: [Rule] = []) -> Entry { Entry(.building, id, name, line) { e in e.tags = tags; e.gives = gives; e.takes = uses; if let b = Blueprint.all[id] { for (g, n) in b.tiers[0].cost { e.takes[g, default: 0] += n } }; if let b = Blueprint.boats[id] { for (g, n) in b { e.takes[g, default: 0] += n } }
        e.affectedBy = ["job.builder"] + tie; e.affects = ["job.builder"] + tie; e.rules = rules } }
    /// The rules of a building work on whoever is inside or beside it, once every three seconds.
    static let buildings: [Entry] = [
        house("fire", "Village fire", "Where it all began, and where the good chairs are.", [.hot, .bright], tie: ["job.gatherer"], [Rule(.always, .need(.warmth, 0.12), .need(.company, 0.06)), Rule(.always, if: [.night], .need(.safety, 0.08))]),
        house("house", "House", "Grows from a tent to something with a balcony.", [.dry], tie: ["job.cleaner", "status.burning"], [Rule(.always, if: [.indoors], .need(.warmth, 0.15), .need(.safety, 0.1)), Rule(.always, if: [.indoors], .health(1.5, .hand))]),
        house("hall", "Town hall", "The clock is right twice a day and proud of it.", [.famous], tie: ["job.roadmaker"], [Rule(.always, if: [.me(.royal)], .mood(0.02, "My chair."))]),
        house("store", "Store", "Shelves, labels, and one cat.", [.dry], tie: ["job.carter", "job.cook"]),
        house("mill", "Mill", "Grain goes in, gossip comes out. Flour too.", [.wood, .dry], tie: ["job.farmer", "job.cook"]),
        house("well", "Well", "Say thank you. It counts.", [.wet], tie: ["job.firefighter"], [Rule(.always, if: [.ground(.taint, above: 0.25), .chance(0.15)], .afflict("sick", 40)), Rule(.always, .cure("burning"))]),
        house("dock", "Dock", "Smells of rope and other people's plans.", [.wood, .wet], tie: ["job.fisher", "building.fishingBoat", "building.tradeBoat", "building.ferryBoat"]),
        house("mine", "Mine", "It was already there. They only made it deeper.", [.dark, .stone], tie: ["job.miner"], [Rule(.always, if: [.indoors, .chance(0.004)], .health(-25, .crush), .mood(-0.2, "The roof said something."))]),
        house("smithy", "Smithy", "The loudest house in the street, and the warmest.", [.hot, .loud, .metal], tie: ["job.smith"], [Rule(.always, .need(.warmth, 0.06), .ground(.heat, 0.03, radius: 1))]),
        house("bakery", "Kitchen", "The queue starts before the bread does.", [.hot], tie: ["job.cook"], [Rule(.always, if: [.need(.food, below: 0.4)], .mood(-0.02, "It smells of bread and I have none."))]),
        house("apiary", "Bee boxes", "Forty thousand tenants, one landlady.", [.insect, .sweet], tie: ["job.beekeeper"], [Rule(.always, if: [.me(.beast), .chance(0.05)], .health(-3, .bite), .mood(-0.1, "Bees."))]),
        house("fold", "Fold", "A fence with opinions on both sides of it.", [.wood], tie: ["job.shepherd", "species.sheep"]),
        house("graveyard", "Graveyard", "Quiet neighbours, on the whole.", [.dark, .stone], tie: ["job.cleaner"], [Rule(.always, if: [.night, .not(.me(.undead)), .chance(0.1)], .mood(-0.04, "Somebody moved, over there.")), Rule(.always, if: [.me(.undead)], .need(.safety, 0.1))]),
        house("barracks", "Barracks", "Beds made so tight that a coin bounces.", [.loud], tie: ["building.dummy", "building.tower"]),
        house("dummy", "Practice dummy", "Stuffed with old maps. Never complains.", [.wood, .dry], tie: ["building.barracks"]),
        house("tower", "Watch tower", "Sees everything that comes, and says so.", [.stone], tie: ["species.wolf", "building.barracks"], [Rule(.always, .need(.safety, 0.12))]),
        house("market", "Market", "Swaps what we have too much of for what they have too much of.", [.loud, .wealthy], tie: ["job.carter", "building.tradeBoat"], [Rule(.always, if: [.chance(0.15)], .need(.company, 0.1), .mood(0.02, "A bargain. Probably."))]),
        house("infirmary", "Infirmary", "Six beds, one good blanket.", [.holy], tie: ["job.healer", "job.herbalist"], [Rule(.always, .health(5, .hand)), Rule(.always, if: [.chance(0.12)], .cure("sick"), .cure("coughing"), .cure("feverish"), .cure("rusting"), .cure("bleeding"), .cure("poisoned")), Rule(.always, if: [.me(.infected), .chance(0.05)], .cure("infected"))]),
        house("statue", "Statue", "Of somebody who would have hated the nose.", [.stone, .famous], tie: ["building.temple"], [Rule(.always, if: [.chance(0.05)], .mood(0.04, "We are somebody, here."))]),
        house("temple", "Temple", "The roof leaks where the faithful sit.", [.holy, .stone], tie: ["building.statue"], [Rule(.always, .need(.belief, 0.15)), Rule(.always, if: [.me(.cursed), .chance(0.06)], .cure("cursed")), Rule(.always, if: [.me(.undead)], .health(-4, .curse))]),
        house("library", "Library", "One book is always out. It has been out for years.", [.dry], tie: ["job.healer"], [Rule(.always, if: [.chance(0.08)], .tell(.learned))]),
        house("fishingBoat", "Fishing boat", "Brings back ten fish and one boot.", [.wood, .wet], gives: [.fish: 10], tie: ["job.fisher", "building.dock"]),
        house("tradeBoat", "Trading boat", "Sails low there, high back.", [.wood, .wealthy], tie: ["job.carter", "building.dock", "building.market"]),
        house("ferryBoat", "Ferry", "Waits for everybody, once.", [.wood, .wet], tie: ["building.dock", "building.barracks"])]

    public static let powers: [Power] = [
        Power("towns.found", .peoples, "Villages", "Found a village", "Lights a fire here; the chosen, or the nearest without a home, move in", .click), Power("towns.claim", .peoples, "Villages", "Give land", "Paints land to the nearest village", .brush), Power("towns.cut", .peoples, "Villages", "Take land away", "Nobody's land again", .brush),
        Power("towns.improve", .peoples, "Buildings", "Improve", "The next size up, at once", .click), Power("towns.repair", .peoples, "Buildings", "Repair", "Mends houses under the brush and raises ruins again", .brush), Power("towns.raze", .peoples, "Buildings", "Take down", "Neatly, and without a ruin", .brush), Power("towns.burn", .peoples, "Buildings", "Set alight", "Neighbours come with buckets, if there are neighbours", .click), Power("towns.wake", .peoples, "Buildings", "Wake a house", "It stands up and leaves, with whatever is in the cupboards", .click)]
        + Blueprint.all.keys.sorted().map { k in let e = buildings.first { $0.id == k }!; return Power("towns.raise.\(k)", .peoples, "Buildings", e.name, e.line, .click) }
}
