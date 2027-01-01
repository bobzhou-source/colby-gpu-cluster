import Foundation
import simd
import WorldSim

// The customs of cultures, clans, faiths, languages and kingdoms. What a member feels or can is written as rules and numbers of the entry;
// what a whole people does differently is a `Way`, a number that politics, towns and books ask for.

/// A number of a group: the customs of the group multiply or add to it.
public enum Way: String, CaseIterable, Sendable { case housing, claims, towers, statues, roads, plan, scale, workAge
    /// Added to loyalty, to opinions of all, of other species, of the same species with other customs, and to loyalty under a foreign king, a queen, a king.
    case loyalty, opinion, strangers, kin, foreign, queen, king
    /// How readily members are won over, how well they win others; how a book of theirs reads.
    case hold, convert, pull, joy, lesson, sparesReaders, anyReader
    case tax, tribute, limit, warlust, armySize, smithing, blast, copying
    /// These start at nothing and add up; the others start at 1 and multiply.
    var isSum: Bool { switch self { case .housing, .claims, .hold, .convert, .pull, .joy, .lesson, .warlust, .armySize: false; default: true } }
    /// Where in politics it counts.
    var counts: [String] { switch self { case .loyalty, .foreign, .queen, .king: ["plot.rebellion"]; case .opinion, .strangers, .kin: ["plot.war", "plot.league", "plot.joinleague"]; case .hold, .convert: ["plot.schism", "plot.culturesplit", "plot.languagesplit"]; case .pull, .joy, .lesson, .sparesReaders, .anyReader, .copying: ["plot.book", "book.history", "book.fable"]; case .tax, .tribute: ["job.king", "job.leader"]; case .warlust: ["plot.war", "plot.rebellion"]; case .armySize: ["job.soldier", "job.captain"]; case .housing: ["building.house"]; case .towers: ["building.tower"]; case .statues: ["building.statue"]; case .roads: ["cover.road", "building.house"]; case .plan, .scale: ["building.house", "building.hall", "building.temple"]; case .claims: ["plot.war", "building.house"]; case .workAge: ["job.leader", "job.soldier"]; case .limit: ["job.chief", "job.heir"]; default: [] } } }
enum Customs {
    typealias Row = (entry: Entry, ways: [Way: Double])
    static func c(_ k: Entry.Kind, _ group: String, _ id: String, _ name: String, _ line: String, _ ways: [Way: Double] = [:], _ shape: (inout Entry) -> Void = { _ in }) -> Row {
        var e = Entry(k, id, name, line); e.group = group; shape(&e)
        // How it comes about, for all of them in `StatesFaith`: founders think it up, splits copy it, rulers read it in a book.
        let from: [String] = switch k { case .culture: ["plot.culture", "plot.culturesplit", "plot.book"]; case .religion: ["plot.religion", "plot.schism", "plot.book"]; case .language: ["plot.language", "plot.languagesplit", "plot.book"]; case .clan: ["plot.ascend", "plot.rebellion", "job.king"]; default: ["job.king", "plot.rebellion", "plot.usurp"] }
        // Consumers of inherited stats and customs that don't appear in declarative rules.
        switch e.key {
        case "clan.bigbones": e.affects += ["urge.body.forage", "status.starving"]
        case "clan.bloodpact": e.affects.append("job.chief")
        case "clan.stonefists", "clan.bonebreakers": e.affects += ["urge.states.fight", "job.woodcutter"]
        case "clan.starblood": e.affects += ["building.house", "building.hall"]; e.affectedBy += ["trait.shortcircuit", "trait.meltdown"]
        case "clan.fizzblood": e.affects += ["building.house", "building.hall"]
        case "clan.goodpress": e.affects.append("urge.states.preach")
        case "clan.longlived": e.affects += ["job.heir", "job.king"]; e.affectedBy.append("trait.longlived")
        case "language.longsentences": e.affects += ["job.heir", "job.king"]
        case "clan.nospark": e.affects += ["urge.gifts.cast", "status.spent"]; e.affectedBy.append("trait.spellbreaker")
        case "language.skyfall": e.affectedBy += ["power.meteor", "power.pebble"]
        case "language.ghostwords", "language.copywords": e.affectedBy.append("urge.states.read")
        case "kingdom.hightax", "kingdom.hightribute": e.affectedBy.append("trait.greedy")
        case "kingdom.lowtax", "kingdom.lowtribute": e.affectedBy.append("trait.generous")
        case "clan.secondwind": e.affects += ["urge.states.march", "urge.states.guard"]
        case "clan.sparkfathers", "clan.sparkmothers": e.affects.append("urge.gifts.cast")
        case "culture.eldersfirst": e.affects.append("urge.body.chat")
        case "culture.statues": e.affects.append("job.builder")
        case "language.brightwords", "language.dullwords", "religion.openeyes": e.affects += ["job.builder", "plot.book"]
        case "language.elegantwords": e.affects += ["urge.body.mate", "urge.states.preach"]
        case "language.strictspelling", "religion.loudfaith": e.affects += ["job.captain", "job.soldier"]
        case "religion.onetable": e.affects += ["plot.league", "urge.states.preach"]
        case "religion.orderly": e.affects += ["job.farmer", "job.carter"]
        default: break
        }
        e.affectedBy += from; var on = ways.keys.sorted { $0.rawValue < $1.rawValue }.flatMap(\.counts); if k == .culture, on.isEmpty { on = ["plot.culturesplit"] }; for x in on where !e.affects.contains(x) { e.affects.append(x) }; return (e, ways) }
    static let chosen = Set(["touched", "ascended"])
    static let plans = ["pebbles", "gardens", "giantsteps", "finemesh", "midmesh", "widemesh", "checkers", "diamond", "rows", "columns", "worldrings", "bricks", "rain", "diagonals", "cross", "honeycomb", "maze", "rings"]
    /// Laid over any kind of group.
    static func special(_ k: Entry.Kind) -> [Row] { let yellow = c(k, "Fate", "yellowmark", "Marked in Yellow", "Somebody at the far end of the table has written all their names down.") { $0.rarity = .legendary; $0.tags = [.cursed]; $0.add = [.will: -1]; $0.regard = [.spirit: 0.1]
            $0.rules = [Rule(.always, if: [.law("states.yellowmark"), .chance(0.006)], .mood(-1, "An invitation has come."), .health(-99_999, .curse)), Rule(.seen(.died), if: [.law("states.yellowmark")], .mood(-0.2, "The table is being laid."), .afflict("afraid", 10))] }
        if k == .kingdom { return [yellow] }
        return [yellow, c(k, "Fate", "touched", "Touched by You", "A small broken seal, and the feeling of having been rearranged.", [.hold: 0.6]) { $0.rarity = .legendary; $0.regard = [.magic: 0.15, .holy: 0.1]; $0.rules = [Rule(.to(.touched), .mood(0.2, "The big hand remembers us."), .need(.belief, 0.3)), Rule(.seen(.spell), .mood(0.05, "We have seen odder."))] }] }

    // MARK: Cultures, 78
    static let cultures: [Row] = {
        func plan(_ n: Int, _ id: String, _ name: String, _ line: String, scale: Double = 1) -> Row { c(.culture, "Streets", id, name, line, [.plan: Double(n), .scale: scale]) { $0.against = plans.filter { $0 != id } } }
        func lay(_ n: Int, _ id: String, _ name: String, _ line: String) -> Row { c(.culture, "Order", id, name, line, [.plan: Double(n)]) { $0.against = ["scattered", "strictgrid", "wobblygrid", "moonsteps"].filter { $0 != id } } }
        func heir(_ id: String, _ name: String, _ line: String, _ shape: (inout Entry) -> Void) -> Row { c(.culture, "Crowns", id, name, line) { $0.against = ["talkers", "famous", "richest", "fighters"].filter { $0 != id }; $0.affects = ["job.king", "job.heir", "job.leader", "job.chief"]; shape(&$0) } }
        func forge(_ item: String, _ name: String, _ line: String, _ tag: Tag, odd: Bool = false) -> Row { c(.culture, odd ? "Odd workshops" : "Arms", "forge." + item, name, line) { $0.affects = ["item." + item, "job.soldier"]; $0.regard = [tag: 0.15]; if odd { $0.rarity = .epic }; $0.rules = [Rule(.by(.killed), if: [.me(tag)], .mood(0.1, "That is what it is for."), .renown(1))] } }
        return [
        c(.culture, "Homes", "packedhomes", "Homes in a Row", "Every wall has a neighbour's ear on the other side.", [.housing: 2]) { $0.against = ["stackedhomes", "oneporteach"]; $0.rules = [Rule(.always, if: [.night, .chance(0.05)], .near(.person, radius: 2, .need(.company, 0.1)), .need(.sleep, -0.01))] },
        c(.culture, "Homes", "stackedhomes", "Hot-Swap Homes", "Whoever gets up, somebody else lies down.", [.housing: 3]) { $0.rarity = .rare; $0.against = ["packedhomes", "oneporteach"]; $0.rules = [Rule(.always, if: [.status("sick"), .chance(0.04)], .near(.person, radius: 1.5, .afflict("sick", 40))), Rule(.to(.woke), .need(.company, 0.3))] },
        c(.culture, "Homes", "oneporteach", "One Port Each", "Good fences, better ditches.", [.housing: 0.34, .loyalty: -3]) { $0.against = ["packedhomes", "stackedhomes"]; $0.rules = [Rule(.to(.slept), .mood(0.1, "Nobody snored but me.")), Rule(.always, if: [.need(.company, below: 0.3), .chance(0.1)], .need(.company, 0.1))] },
        c(.culture, "Homes", "roads", "Cable Trays", "If two people walked there, it needs a surface.", [.roads: 1]) { $0.add = [.pace: 0.04]; $0.rules = [Rule(.seen(.built), .mood(0.06, "It is level. I checked."))] },
        lay(18, "scattered", "Wherever It Fits", "Houses land like dropped screws."), lay(1, "strictgrid", "Everything at Right Angles", "The surveyor is also the priest."), lay(17, "wobblygrid", "A Grid, More or Less", "The plan was drawn on a napkin."), lay(16, "moonsteps", "Stair Streets", "One up, one down, and mind your knees."),
        plan(5, "pebbles", "Little Heaps", "Three houses and a bench."), plan(5, "gardens", "Courtyards", "Doors face inward, gossip too.", scale: 2), plan(5, "giantsteps", "Big Heaps", "From above it looks like something walked here.", scale: 3),
        plan(7, "finemesh", "Fine Mesh", "Woven tight, like a good sock."), plan(7, "midmesh", "Middling Mesh", "Woven like a basket.", scale: 2), plan(7, "widemesh", "Wide Mesh", "Woven like a net for whales.", scale: 3),
        plan(4, "checkers", "Chequered Town", "Nobody builds on the dark squares. Nobody says why."), plan(9, "diamond", "Tilted Square", "The town that stands on its corner."), plan(3, "rows", "Racks", "Rows. Beautiful rows."), plan(14, "columns", "Upright Racks", "Rows, but proud."),
        plan(15, "worldrings", "Rings round the World", "They know where the middle is and will not be told otherwise."), plan(11, "bricks", "Brickwork", "Every other street starts late."), plan(13, "rain", "Falling Rows", "Laid out by somebody watching a window in the rain."), plan(8, "diagonals", "Slantwise", "All short cuts, no long ways."),
        plan(6, "cross", "Four Ways", "Two streets that met and stayed."), plan(10, "honeycomb", "Six Corners", "The bees sent a letter of approval."), plan(12, "maze", "Lost on Purpose", "The postman has been out since spring."), plan(2, "rings", "Round the Lamp", "Rings about the first fire they ever lit."),
        c(.culture, "Realm", "broadclaims", "Elbows Out", "A border is where you stopped being tired.", [.claims: 3, .opinion: -4]) { $0.rules = [Rule(.by(.captured), .mood(0.1, "More room for the good chair."))] },
        c(.culture, "Realm", "earlyboot", "Early Boot", "Old enough to hold the bucket.", [.workAge: 8]) { $0.against = ["youthfirst"]; $0.rules = [Rule(.to(.grew), .mood(-0.1, "I grew up holding a bucket.")), Rule(.always, if: [.me(.child), .chance(0.02)], .money(1))] },
        c(.culture, "Realm", "womenarms", "Daughters of the Watch", "The boys may hold the coats.") { $0.against = ["menarms"]; $0.affects = ["job.soldier", "job.captain"]; $0.rules = [Rule(.by(.warBegan), .mood(0.05, "They had better not touch the ladies."))] },
        c(.culture, "Realm", "menarms", "Sons of the Watch", "Somebody has to stay and run everything.") { $0.against = ["womenarms"]; $0.affects = ["job.soldier", "job.captain"]; $0.rules = [Rule(.by(.warBegan), .mood(0.05, "Finally, a quiet house."))] },
        c(.culture, "Realm", "statues", "Fond of Statues", "They have run out of heroes and started on cousins.", [.statues: 4]) { $0.rules = [Rule(.seen(.built), .renown(1), .mood(0.05, "Is that me? It could be me."))] },
        c(.culture, "Realm", "lookouts", "Fond of Towers", "Up there one can see who is coming to complain.", [.towers: 4, .opinion: -2]) { $0.add = [.sight: 2]; $0.rules = [Rule(.to(.dusk), .need(.safety, 0.2))] },
        heir("talkers", "The Best Talker", "The crown goes to whoever is still speaking.") { $0.rules = [Rule(.to(.warEnded), .afflict("festive", 40)), Rule(.by(.talked), .mood(0.03, "Well put, if I may say so."))] },
        heir("famous", "The Best Known", "They count who gets greeted most.") { $0.regard = [.famous: 0.3]; $0.rules = [Rule(.by(.discovered), .renown(5))] },
        heir("richest", "The Fullest Purse", "A crown is an expense. Can you afford it?") { $0.regard = [.wealthy: 0.3]; $0.rules = [Rule(.by(.gave), .mood(-0.05, "That was an investment."))] },
        heir("fighters", "The Hardest Hitter", "One question, asked with a stick.") { $0.add = [.warfare: 1]; $0.rules = [Rule(.by(.killed), .renown(2), .mood(0.05, "Did everybody see that?"))] },
        c(.culture, "Crowns", "sons", "Crowns for Sons", "It has always been so, since about Thursday.", [.queen: -22]) { $0.against = ["daughters"]; $0.affects = ["job.king", "job.heir"] },
        c(.culture, "Crowns", "daughters", "Crowns for Daughters", "He may be prince of something small.", [.king: -22]) { $0.against = ["sons"]; $0.affects = ["job.king", "job.heir"] },
        c(.culture, "Crowns", "youngest", "Last Come, First Crowned", "The baby gets it. The baby always gets it.") { $0.affects = ["job.king", "job.heir", "job.chief"]; $0.regard = [.child: 0.2] },
        c(.culture, "Crowns", "splitbrain", "Split Brain", "Every child gets a piece. Nobody gets the good piece.") { $0.rarity = .rare; $0.against = ["unbroken"]; $0.affects = ["job.king", "job.heir", "plot.rebellion"]; $0.rules = [Rule(.to(.rebelled), .mood(0.1, "Well, that is how we got ours.")), Rule(.by(.rebelled), .mood(0.1, "A piece of our own. Not the good piece."))] },
        c(.culture, "Crowns", "unbroken", "Always Somebody", "The chair is never cold.", [.loyalty: 5]) { $0.rarity = .rare; $0.against = ["splitbrain"]; $0.affects = ["job.king", "job.heir"]; $0.rules = [Rule(.seen(.crowned), .mood(0.15, "There. Continuity."))] },
        c(.culture, "Learning", "handeddown", "Handed Down", "Her hands knew it before she did.") { $0.affects = ["job.heir", "job.king"]; $0.rules = [Rule(.to(.grew), .tell(.learned))] },
        c(.culture, "Learning", "bookworms", "Bookworms", "They read the label, the box and the invoice.", [.lesson: 2, .sparesReaders: 1]) { $0.urges = ["states.read": 3]; $0.rules = [Rule(.to(.learned), .need(.company, 0.1))] },
        c(.culture, "Learning", "chalktalk", "Chalk Talk", "Every quarrel ends with a diagram.", [.convert: 1.2]) { $0.rules = [Rule(.to(.talked), if: [.chance(0.15)], .tell(.learned), .other(.tell(.learned)))] },
        c(.culture, "Learning", "quickstudy", "Quick Study", "Shown once, corrected the teacher.", [.lesson: 1.5]) { $0.add = [.wits: 3] },
        c(.culture, "Learning", "goodcry", "A Good Cry", "The sad books are always out.", [.joy: -1]) { $0.urges = ["states.read": 1.5]; $0.rules = [Rule(.seen(.died), .mood(0.12, "That was sad. That was lovely."))] },
        c(.culture, "Learning", "extralesson", "One More Lesson", "The bell rings. Nobody gets up.") { $0.rarity = .rare; $0.rules = [Rule(.to(.levelled), .mood(0.2, "And one for luck."), .afflict("inspired", 30))]; $0.add = [.wits: 1, .stewardship: 1] },
        c(.culture, "Arms", "armourers", "Good with Plates", "The dents are hammered out, then in again, artfully.", [.smithing: 3]) { $0.add = [.armour: 6]; $0.affects = ["item.armour", "item.helmet", "item.boots"]; $0.regard = [.metal: 0.1] },
        c(.culture, "Arms", "bladesmiths", "Good with Edges", "They can hear a blunt knife from two streets away.", [.smithing: 3]) { $0.times = [.damage: 1.12]; $0.affects = ["item.sword", "item.axe", "item.spear"]; $0.regard = [.sharp: 0.1] },
        forge("axe", "Axe People", "For trees, doors and arguments.", .sharp), forge("bow", "Bow People", "Why walk?", .wood), forge("hammer", "Hammer People", "Everything here is a nail.", .blunt), forge("spear", "Spear People", "The pointed end goes first, then the polite one.", .sharp), forge("sword", "Sword People", "There is a correct way to bow before it.", .sharp),
        forge("lanternstaff", "Lamp Menders", "The light finds what aches.", .bright, odd: true), forge("mosscrook", "Crook Carvers", "It sprouts if you leave it in a corner.", .plant, odd: true), forge("boilerstaff", "Boiler Tuners", "It hisses at guests.", .cruel, odd: true), forge("solderingiron", "Hot Tips", "Mends, or the opposite.", .hot, odd: true), forge("frostmallet", "Cold Hammers", "Kept in the pantry, for two reasons.", .cold, odd: true),
        forge("bonerattle", "Bone Shakers", "Grandfather still attends dinner.", .undead, odd: true), forge("umbrella", "Umbrella Makers", "It has never once rained on them.", .holy, odd: true), forge("loudhorn", "Horn Makers", "The deafness is considered a badge.", .loud, odd: true), forge("saucertorch", "Things That Fell from the Sky", "Nobody has found the off switch.", .machine, odd: true),
        c(.culture, "Manners", "eldersfirst", "Elders First", "The good chair is not for you. Not yet.", [.loyalty: 3]) { $0.against = ["youthfirst"]; $0.regard = [.elder: 0.3]; $0.rules = [Rule(.to(.talked), if: [.other(.elder), .chance(0.25)], .money(-1), .other(.money(1)), .feel(0.05)), Rule(.to(.talked), if: [.me(.elder)], .mood(0.08, "They still bring me things."))] },
        c(.culture, "Manners", "youthfirst", "Children First", "Homework is for grown-ups.", [.workAge: 18]) { $0.against = ["eldersfirst", "earlyboot"]; $0.regard = [.child: 0.3]; $0.rules = [Rule(.to(.talked), if: [.other(.child), .chance(0.25)], .money(-1), .other(.money(1)), .other(.mood(0.1, "I got a coin!")))] },
        c(.culture, "Manners", "gossips", "Did You Hear", "The fence is worn smooth from leaning.") { $0.rules = [Rule(.to(.talked), .mood(0.06, "You will never guess."), .need(.company, 0.1)), Rule(.seen(.betrayed), .tell(.discovered))] },
        c(.culture, "Manners", "loadtest", "Loves a Load Test", "They queue up for sieges.", [.warlust: 1.8]) { $0.rarity = .rare; $0.against = ["peaceable"]; $0.rules = [Rule(.by(.warBegan), .mood(0.4, "At last, something to do!"), .afflict("inspired", 40)), Rule(.to(.warEnded), .mood(-0.1, "Oh. Is it over?"))] },
        c(.culture, "Manners", "peptalks", "Pep Talks", "Twelve words and a slap on the back.") { $0.rules = [Rule(.to(.talked), if: [.chance(0.2)], .afflict("inspired", 25), .other(.afflict("inspired", 25)))] },
        c(.culture, "Outlook", "joinus", "Join Us, We Have Soup", "The offer is made at sword point, but the soup is real.") { $0.affects = ["job.soldier", "job.captain"]; $0.regard = [.outcast: 0.3]; $0.rules = [Rule(.by(.talked), if: [.other(.outcast)], .other(.mood(0.1, "They gave me soup."))) ] },
        c(.culture, "Outlook", "ownways", "Our Way of Folding", "Strangers are one thing. Cousins who fold it wrong are another.", [.kin: -18]) { $0.rules = [Rule(.to(.talked), if: [.not(.sameGroup(.culture))], .feel(-0.05)), Rule(.to(.talked), if: [.sameGroup(.culture)], .feel(0.05))] },
        c(.culture, "Outlook", "peaceable", "Put That Down", "They have lost every war by not turning up.", [.warlust: 0, .opinion: 6]) { $0.against = ["closedhouse", "loadtest"]; $0.regard = [.cruel: -0.3]; $0.rules = [Rule(.to(.warEnded), .afflict("festive", 60), .mood(0.3, "Everybody goes home."))] },
        c(.culture, "Outlook", "openhouse", "Open House", "The kettle is always on for whoever it is.", [.strangers: 16, .foreign: 14]) { $0.against = ["closedhouse"]; $0.rules = [Rule(.to(.talked), if: [.not(.sameGroup(.culture))], .feel(0.08), .mood(0.05, "They put WHAT in their tea!")), Rule(.to(.warEnded), .afflict("festive", 40))] },
        c(.culture, "Outlook", "closedhouse", "Shut the Door", "Not from here. Whatever it is.", [.strangers: -22, .foreign: -24, .hold: 0.6]) { $0.against = ["openhouse", "peaceable"]; $0.regard = [.outcast: -0.4]; $0.rules = [Rule(.by(.captured), .mood(0.2, "Serves them right for living there.")), Rule(.to(.talked), if: [.not(.sameGroup(.culture))], .feel(-0.08))] },
        c(.culture, "Oddities", "beastchat", "Speaks to Animals", "The goat has opinions, and it is asked for them.") { $0.regard = [.beast: 0.5]; $0.rules = [Rule(.always, if: [.chance(0.03)], .near(.beast, radius: 2.5, .feel(0.2)), .need(.company, 0.03))] },
        c(.culture, "Oddities", "keepers", "Nothing Is Thrown Away", "The minutes of every meeting, in order.", [.hold: 0.7]) { $0.affects = ["plot.culturesplit", "plot.languagesplit", "plot.schism"]; $0.rules = [Rule(.seen(.ruined), .mood(-0.15, "Was that written down?"))] },
        c(.culture, "Oddities", "deeproots", "Deep Roots", "You may try. Mother tried.", [.hold: 0]) { $0.rarity = .rare; $0.add = [.will: 2]; $0.rules = [Rule(.to(.converted), .mood(-0.3, "This is not me."))] }] + special(.culture) }()

    // MARK: Clans, 29
    static let clans: [Row] = [
        c(.clan, "Oath", "bloodpact", "Shared Memory", "Serve another crown and there is no chair for you.", [.loyalty: 4]) { $0.against = ["deathbound"]; $0.add = [.warfare: 1]; $0.rules = [Rule(.seen(.betrayed), .mood(-0.2, "We do not do that."))] },
        c(.clan, "Oath", "deathbound", "Bound to the Last", "The oath is short. So are oath breakers.", [.loyalty: 8]) { $0.rarity = .epic; $0.against = ["bloodpact"]; $0.add = [.warfare: 3]; $0.rules = [Rule(.by(.betrayed), .health(-400, .curse))] },
        c(.clan, "Oath", "greenblood", "Moss in the Veins", "Cut one and something flowers.") { $0.add = [.health: 15]; $0.tags = [.plant]; $0.rules = [Rule(.to(.died), .tell(.sprouted), .ground(.blood, -0.5, radius: 1), .ground(.water, 0.1, radius: 1))] },
        c(.clan, "Oath", "borngood", "Born with Good Posture", "They were promised something, and it shows.", [.loyalty: 3]) { $0.rarity = .rare; $0.add = [.stewardship: 4, .diplomacy: 2, .armour: 5]; $0.tags = [.holy] },
        c(.clan, "Oath", "sparkblood", "A Spark Each", "The lamps lean towards them.") { $0.rarity = .rare; $0.times = [.spark: 2.2]; $0.tags = [.magic] },
        c(.clan, "Oath", "sparkfathers", "Father's Spark", "He shows them the trick with the candle.") { $0.affects = ["trait.sparkgift"]; $0.regard = [.mage: 0.1]; $0.rules = [Rule(.by(.spell), .mood(0.05, "Just as he showed me."))] },
        c(.clan, "Oath", "sparkmothers", "Mother's Spark", "She never needed the candle.") { $0.affects = ["trait.sparkgift"]; $0.regard = [.mage: 0.1]; $0.rules = [Rule(.by(.spell), .mood(0.05, "Mother does it with one hand."))] },
        c(.clan, "Head", "fightsense", "Born in a Brawl", "The cradle had a dent in it.") { $0.add = [.warfare: 3, .critical: 0.08, .accuracy: 0.15]; $0.affects = ["move.dash", "move.backstep", "move.dodge", "move.block", "move.deflect"]; $0.rules = [Rule(.to(.battle), .afflict("inspired", 10))] },
        c(.clan, "Head", "ironwill", "Thick Skulls", "Voices have tried. The voices gave up.", [.hold: 0.5]) { $0.rarity = .rare; $0.add = [.wits: 2, .will: 6]; $0.rules = [Rule(.always, if: [.status("mad")], .cure("mad")), Rule(.always, if: [.status("confused")], .cure("confused")), Rule(.always, if: [.status("possessed")], .cure("possessed")), Rule(.always, if: [.status("lured")], .cure("lured")), Rule(.always, if: [.status("angry")], .cure("angry"))] },
        c(.clan, "Head", "goodpress", "A Good Newspaper", "Everything is going well, says the paper they own.", [.loyalty: 14]) { $0.add = [.charm: 1]; $0.rules = [Rule(.by(.talked), .other(.mood(0.03, "Apparently things are fine.")))] },
        c(.clan, "Head", "silverwords", "Silver Tongues", "You leave poorer, and thank them.", [.opinion: 14]) { $0.add = [.diplomacy: 2, .charm: 2]; $0.rules = [Rule(.by(.talked), if: [.chance(0.1)], .other(.money(-1)), .money(1))] },
        c(.clan, "Body", "longlived", "Slow Clocks", "Great-great-grandmother would like a word.") { $0.rarity = .legendary; $0.against = ["shortfuse"]; $0.times = [.lifespan: 12] },
        c(.clan, "Body", "bigbones", "Big Bones", "They build doors for guests separately.") { $0.rarity = .rare; $0.times = [.size: 1.4, .mass: 2, .hunger: 1.4]; $0.add = [.health: 25] },
        c(.clan, "Body", "seablood", "Salt in the Blood", "Their boots have never been dry and they are happy.") { $0.tags = [.swimming]; $0.add = [.puff: 25]; $0.rules = [Rule(.always, if: [.ground(.water, above: 0.2), .chance(0.1)], .mood(0.04, "Ah."), .need(.warmth, 0.05))] },
        c(.clan, "Body", "bonebreakers", "Bone Breakers", "The handshake alone.") { $0.add = [.damage: 2]; $0.rules = [Rule(.by(.hurt), if: [.chance(0.12)], .other(.afflict("slowed", 12)))] },
        c(.clan, "Body", "secondwind", "Second Wind", "And a third, if asked.") { $0.times = [.puff: 2.4]; $0.add = [.pace: 0.05] },
        c(.clan, "Body", "mendingflesh", "Darned Like Socks", "Cuts close overnight, a little crooked.") { $0.rarity = .rare; $0.times = [.healing: 2]; $0.rules = [Rule(.always, if: [.healthBelow(0.99), .not(.need(.food, below: 0.5)), .not(.status("infected"))], .health(1.5, .hand)), Rule(.always, if: [.status("bleeding"), .chance(0.2)], .cure("bleeding"))] },
        c(.clan, "Body", "weatherproof", "Weatherproof", "They were left outside once and it did not matter.") { $0.rarity = .rare; $0.add = [.health: 10, .armour: 4]; $0.rules = [Rule(.always, if: [.status("burning")], .cure("burning")), Rule(.always, if: [.status("frozen")], .cure("frozen")), Rule(.always, if: [.need(.warmth, below: 0.5)], .need(.warmth, 0.1))] },
        c(.clan, "Body", "stonefists", "Stone Fists", "They do not own a nutcracker.") { $0.times = [.damage: 1.5] },
        c(.clan, "Trouble", "starblood", "Do Not Spill", "The doctor works from another valley.", [.blast: 2]) { $0.rarity = .legendary; $0.tags = [.explosive]; $0.regard = [.hot: -0.1] },
        c(.clan, "Trouble", "fizzblood", "Fizzy Blood", "Shaken, they become a nuisance.", [.blast: 1]) { $0.rarity = .epic; $0.tags = [.explosive]; $0.regard = [.hot: -0.1] },
        c(.clan, "Trouble", "shortfuse", "Short Candles", "They speak quickly and marry young.") { $0.rarity = .legendary; $0.against = ["longlived"]; $0.times = [.lifespan: 0.35, .fertility: 1.5]; $0.tags = [.cursed] },
        c(.clan, "Trouble", "nospark", "Unplugged", "Magic goes round them, like water round a stone.") { $0.rarity = .legendary; $0.against = ["sparkblood"]; $0.times = [.spark: 0]; $0.regard = [.magic: -0.15]; $0.rules = [Rule(.seen(.spell), .mood(-0.05, "Show-offs."))] },
        c(.clan, "Size", "bestfive", "Five Chairs", "There were six. We do not speak of it.", [.limit: 5]) { $0.against = ["dozen", "legion"]; $0.add = [.diplomacy: 1, .warfare: 1, .stewardship: 1] },
        c(.clan, "Size", "dozen", "Twelve and No More", "The thirteenth is always somebody's cousin.", [.limit: 12]) { $0.against = ["bestfive", "legion"]; $0.add = [.stewardship: 1] },
        c(.clan, "Size", "legion", "Too Many Cousins", "Weddings are held in shifts.", [.limit: 1000]) { $0.against = ["bestfive", "dozen"]; $0.times = [.fertility: 1.2] }] + special(.clan) + [
        c(.clan, "Fate", "ascended", "Next Version", "They woke up improved, and mention it.") { $0.rarity = .legendary; $0.tags = [.magic, .bright]; $0.times = [.lifespan: 1.8, .spark: 1.6, .health: 1.25]; $0.add = [.wits: 4]; $0.rules = [Rule(.always, if: [.status("sick")], .cure("sick")), Rule(.seen(.born), .mood(0.05, "How quaint."))] }]

    // MARK: Languages, 26. A rule on `.to(.learned)` is also what happens to whoever reads a book written in it, speaker or not.
    static let languages: [Row] = {
        func reads(_ id: String, _ name: String, _ line: String, rare: Entry.Rarity = .rare, _ chance: Float, if ifs: [Rule.If] = [], tags: Tags = [], _ thens: Rule.Then...) -> Row { c(.language, "Side effects", id, name, line) { $0.rarity = rare; $0.tags = tags; $0.affects = ["plot.book", "book.fable", "book.history"]; var r = Rule(.to(.learned), if: ifs + [.chance(chance)], .mood(0, "")); r.thens = thens; $0.rules = [r] } }
        return [
        c(.language, "Learning", "brightwords", "Words That Fit", "Half of cleverness is having a word for it.") { $0.rarity = .rare; $0.against = ["dullwords"]; $0.times = [.wits: 1.6] },
        c(.language, "Learning", "dullwords", "One Word for Everything", "Pass the thing. No, the other thing.") { $0.against = ["brightwords"]; $0.times = [.wits: 0.6]; $0.rules = [Rule(.to(.talked), if: [.chance(0.1)], .mood(0.05, "Thing!"))] },
        c(.language, "Learning", "neatgrammar", "Tidy Grammar", "Every sentence has been swept.", [.lesson: 2]) { $0.against = ["scribble"] },
        c(.language, "Learning", "scribble", "Doctor's Hand", "It says either 'river' or 'help'.", [.lesson: 0.1]) { $0.against = ["neatgrammar"]; $0.rules = [Rule(.to(.learned), .mood(-0.05, "What does this SAY."))] },
        c(.language, "Learning", "strictspelling", "Spelling Inspectors", "They march in alphabetical order.") { $0.add = [.warfare: 2, .accuracy: 0.05] },
        c(.language, "Wonder", "oldrunes", "Old Marks", "Read aloud, the page reads you back.") { $0.rarity = .epic; $0.affects = ["book.fable", "plot.book"]; $0.rules = [Rule(.to(.learned), if: [.chance(0.3)], .afflict("charged", 30), .ground(.magic, 0.2, radius: 1))] },
        c(.language, "Wonder", "elegantwords", "Pretty Turns of Phrase", "The cradles are never empty for long.") { $0.times = [.fertility: 1.35]; $0.add = [.charm: 1] },
        reads("hymnletters", "Letters That Hum", "They print it by candle, and the candle stays lit.", 0.3, tags: [.holy], .afflict("blessed", 60), .need(.belief, 0.3)),
        c(.language, "Wonder", "openwords", "Anybody's Language", "Nobody taught you. You simply know.", [.anyReader: 1, .convert: 1.3]) { $0.rarity = .rare },
        reads("bigwords", "Very Big Words", "The reader stands up straighter, then taller.", 0.35, .afflict("inspired", 60), .mood(0.1, "I am a colossus.")),
        c(.language, "Beauty", "finehand", "Fine Handwriting", "People frame the shopping lists.", [.joy: 2]) { $0.rules = [Rule(.to(.learned), .mood(0.08, "Look at that capital G."))] },
        c(.language, "Beauty", "singsong", "Sing-Song", "Even the insults rhyme.", [.convert: 1.5]) { $0.tags = [.loud]; $0.rules = [Rule(.to(.talked), if: [.chance(0.2)], .afflict("festive", 10)), Rule(.always, if: [.chance(0.01)], .near(.person, radius: 3, .mood(0.05, "Somebody is singing.")))] },
        c(.language, "Beauty", "pageturners", "Page Turners", "You will finish it, and then you will move there.", [.pull: 2]),
        reads("chillwords", "Chilly Letters", "Store books in winter, readers in blankets.", 0.2, .afflict("frozen", 6), .need(.warmth, -0.3)), reads("hotwords", "Words That Smoke", "Turn the pages with tongs.", 0.12, .afflict("burning", 4), .ground(.heat, 0.2, radius: 0)), reads("ragewords", "All in Capitals", "EVEN THE COOKBOOK.", 0.25, .afflict("angry", 25)),
        reads("muddle", "Every Word Means Two Things", "Readers come home and greet the coat stand.", 0.2, .afflict("confused", 15), .afflict("stunned", 3)), reads("cursedletters", "Letters That Look Back", "The librarian wears gloves and does not say why.", 0.15, if: [.not(.me(.cruel))], tags: [.cursed], .afflict("cursed", 60)),
        reads("skyfall", "Heavy Sentences", "The full stop arrives from above.", rare: .legendary, 0.05, if: [.not(.me(.lucky))], .tell(.blast)), reads("lastword", "The Last Word", "Nobody has ever finished the final chapter twice.", rare: .legendary, 0.03, if: [.not(.me(.cruel)), .not(.status("blessed"))], .health(-500, .curse)),
        reads("ghostwords", "Written by Nobody", "The author has been dead for years and keeps sending chapters.", rare: .legendary, 0.1, .spawn("ghost"), .afflict("afraid", 10)), reads("madwords", "Sentences That Continue", "and then and then and then and", rare: .legendary, 0.08, if: [.not(.me(.cruel)), .not(.status("blessed"))], .afflict("mad", 40)),
        c(.language, "Oddities", "longsentences", "Sentences without End", "Nobody dies in the middle of one, and none has finished.") { $0.rarity = .legendary; $0.times = [.lifespan: 5] },
        c(.language, "Oddities", "copywords", "Copy, Copy", "The reader is out. The reader is also in.", [.copying: 0.06]) { $0.rarity = .legendary; $0.rules = [Rule(.seen(.born), .mood(0.05, "I have seen that face."))] }] + special(.language) }()

    // MARK: Faiths, 40
    static let terra: [String: Biome] = ["rustfaith": .rustland, "deepfaith": .abyssShore, "emberfaith": .emberfield, "sandfaith": .fanDunes, "nightfaith": .nightGarden]
    static let rites: [String: String] = ["rite.slow": "slow", "rite.harvest": "harvest", "rite.meteor": "meteor", "rite.embers": "embers", "rite.thunder": "thunder", "rite.quake": "quake", "rite.storm": "storm", "rite.demons": "demons", "rite.brew": "brew", "rite.bones": "bones", "rite.edges": "edges", "rite.shield": "shield", "rite.ascend": "ascend", "rite.lies": "lies", "rite.mad": "mad"]
    static let religions: [Row] = {
        func spell(_ id: String, _ name: String, _ line: String, _ group: String, _ tag: Tag) -> Row { c(.religion, group, "spell." + id, name, line) { $0.affects = ["spell." + id, "urge.gifts.cast"]; $0.regard = [tag: 0.1]; $0.rules = [Rule(.by(.spell), .need(.belief, 0.15), .mood(0.04, "It was listening."))] } }
        func rite(_ id: String, _ name: String, _ line: String, _ group: String, _ tag: Tag) -> Row { c(.religion, group, id, name, line) { $0.rarity = .rare; $0.affects = ["plot." + rites[id]!, "urge.states.preach"]; $0.regard = [tag: 0.08]; $0.rules = [Rule(.seen(.rite), .need(.belief, 0.4), .mood(0.1, "It worked. It actually worked."))] } }
        func wild(_ id: String, _ name: String, _ line: String) -> Row { let b = terra[id]!; return c(.religion, "Ground", id, name, line) { $0.rarity = .legendary; $0.against = terra.keys.filter { $0 != id }.sorted(); $0.affects = ["biome.\(b)", "urge.states.preach"]; $0.rules = [Rule(.always, if: [.biome(b), .chance(0.05)], .need(.belief, 0.1), .mood(0.03, "Home, as promised."))] } }
        func gift(_ id: String, _ name: String, _ line: String, _ s: Stat, _ rules: [Rule]) -> Row { c(.religion, "Harmony", id, name, line) { $0.add = [s: 4]; $0.rules = rules } }
        return [
        gift("orderly", "The Orderly Drawer", "Heaven is alphabetical.", .stewardship, [Rule(.seen(.built), .need(.belief, 0.1))]), gift("openeyes", "The Open Eye", "Doubt is allowed on weekdays.", .wits, [Rule(.to(.learned), .need(.belief, 0.15))]), gift("onetable", "The One Table", "Sit down. All of you.", .diplomacy, [Rule(.to(.warEnded), .need(.belief, 0.3), .mood(0.15, "The table is whole."))]), gift("loudfaith", "The Louder Hymn", "If they cannot hear it, march closer.", .warfare, [Rule(.by(.captured), .need(.belief, 0.5)), Rule(.by(.killed), if: [.not(.sameGroup(.religion))], .need(.belief, 0.1))]),
        spell("curse", "Teaches the Evil Eye", "It is mostly squinting.", "Growing", .cursed), spell("grass", "Teaches the Green Thumb", "Point it at the floor.", "Growing", .plant), spell("seedlings", "Teaches the Sudden Hedge", "Good against guests.", "Growing", .plant),
        rite("rite.slow", "Rite of the Clinging Vine", "Their boots will be late.", "Growing", .plant), rite("rite.harvest", "Rite of the Overgrown Cable", "Tonight the crop picks you.", "Growing", .plant),
        spell("fire", "Teaches the Warm Hand", "Bring gloves.", "Ruin", .hot), spell("lightning", "Teaches the Bright Finger", "Pointing is rude, and now dangerous.", "Ruin", .bright), spell("tornado", "Teaches the Turning Wind", "Hold on to your hat, then to your house.", "Ruin", .loud),
        rite("rite.meteor", "Rite of the Falling Capacitor", "They look up. That is the last good part.", "Ruin", .bright), rite("rite.embers", "Rite of the Red Sky", "Clouds, but the wrong sort.", "Ruin", .hot), rite("rite.thunder", "Rite of the Long Rumble", "One big one, then its children.", "Ruin", .loud), rite("rite.quake", "Rite of the Loose Rack", "It was only standing out of habit.", "Ruin", .stone), rite("rite.storm", "Rite of the Gathering Dark", "Ten clouds, all annoyed.", "Ruin", .dark), rite("rite.demons", "Rite of the Open Furnace", "They come when called. They do not always ask by whom.", "Ruin", .monster),
        spell("bloodrain", "Teaches the Red Rain", "Awful to look at, lovely for the back.", "Mending", .bloody), spell("cure", "Teaches the Kind Hand", "It asks where it hurts and means it.", "Mending", .kind),
        spell("skeleton", "Teaches the Second Shift", "Nobody works harder than the retired.", "The dead", .undead), rite("rite.brew", "Rite of the Endless Pot", "Nobody sleeps, nobody minds.", "The dead", .sour), rite("rite.bones", "Rite of the Night Watch", "The old guard reports for duty.", "The dead", .undead),
        c(.religion, "Shelter", "ashblessed", "Blessed by Ash", "Their roofs do not catch. They have asked them not to.") { $0.regard = [.hot: 0.1]; $0.affects = ["building.house", "building.temple"]; $0.rules = [Rule(.always, if: [.status("burning"), .chance(0.3)], .cure("burning")), Rule(.seen(.burnt), .need(.belief, 0.3))] },
        spell("shield", "Teaches the Round Shelter", "A bubble is only a wall that likes you.", "Shelter", .holy), rite("rite.edges", "Rite of the Tidy Angels", "Exactly as many corners as needed.", "Shelter", .holy), rite("rite.shield", "Rite of the Held Breath", "The whole watch, wrapped like glass.", "Shelter", .holy),
        c(.religion, "The Gap", "bloodbond", "Family Only", "The words check your surname.") { $0.affects = ["job.chief", "job.priest"]; $0.regard = [.royal: 0.15]; $0.rules = [Rule(.by(.spell), .renown(1))] },
        spell("silence", "Teaches the Finger to the Lips", "It works on wizards, dogs and committees.", "The Gap", .hidden), spell("teleport", "Teaches the Side Door", "You were here. Now you are there, minus a sock.", "The Gap", .magic),
        rite("rite.ascend", "Rite of the Next Version", "Bring the whole family. Bring no metal.", "The Gap", .magic), rite("rite.lies", "Rite of the Friendly Letter", "By morning they have always hated their king.", "The Gap", .hidden), rite("rite.mad", "Rite of the Second Voice", "It only repeats what they were thinking.", "The Gap", .mad),
        wild("rustfaith", "Everything Rusts", "And that is good."), wild("deepfaith", "It Is Calmer Below", "The shore is only a suggestion."), wild("emberfaith", "The Warm Floor", "Shoes are for the doubtful."), wild("sandfaith", "The Dry Wind", "It polishes."), wild("nightfaith", "The Garden after Dark", "The flowers open for you. Be polite.")] + special(.religion) }()

    // MARK: Kingdoms, 5
    static let kingdoms: [Row] = [
        c(.kingdom, "Tribute", "hightribute", "The King Counts Twice", "Once in the morning, once with your hand still on it.", [.tribute: 0.3, .loyalty: -7]) { $0.against = ["lowtribute"]; $0.rules = [Rule(.to(.year), if: [.me(.royal)], .money(3))] }, c(.kingdom, "Tribute", "lowtribute", "The King Rounds Down", "Loved in the provinces, thin at supper.", [.tribute: -0.3, .loyalty: 7]) { $0.against = ["hightribute"]; $0.rules = [Rule(.to(.year), .mood(0.05, "The king let us keep some."))] },
        c(.kingdom, "Tax", "hightax", "Heavy Metering", "Even the kettle has a dial.", [.tax: 0.3]) { $0.against = ["lowtax"]; $0.rules = [Rule(.to(.year), .mood(-0.25, "They taxed the kettle."))]; $0.affects = ["plot.rebellion"] }, c(.kingdom, "Tax", "lowtax", "Light Metering", "The collector waves from the road.", [.tax: -0.3]) { $0.against = ["hightax"]; $0.rules = [Rule(.to(.year), .mood(0.15, "The collector only waved."))]; $0.affects = ["plot.rebellion"] }] + special(.kingdom)

    static let all: [Row] = cultures + clans + languages + religions + kingdoms
    static let ways: [String: [Way: Double]] = Dictionary(uniqueKeysWithValues: all.map { ($0.entry.key, $0.ways) })
    static func way(_ w: Way, _ kind: GroupKind, _ traits: Set<String>) -> Double { guard let k = kind.traits else { return w.isSum ? 0 : 1 }; var x = w.isSum ? 0.0 : 1.0; for t in traits.sorted() { if let v = ways[k.rawValue + "." + t]?[w] { x = w.isSum ? x + v : x * v } }; return x }
    /// One to three of its own for a new group, more under the law of loose ideas. None of the legendary: those come from what happens to a group.
    static func random(_ k: GroupKind, _ n: Int, _ d: inout Dice) -> [String] { guard let kind = k.traits else { return [] }; let all = Self.all.filter { $0.entry.kind == kind && $0.entry.rarity != .legendary }.map(\.entry); var out: [Entry] = []
        for _ in 0..<n * 3 where out.count < n { if let e = d.pick(all), !out.contains(where: { $0.id == e.id || $0.against.contains(e.id) || e.against.contains($0.id) }), e.rarity == .common || d.below(1 + e.rarity.rawValue) == 0 { out.append(e) } }; return out.map(\.id) }
}
/// An entry by its full name, "plot.war".
func lore(_ key: String) -> Entry? { Lore.byKey[key] }
