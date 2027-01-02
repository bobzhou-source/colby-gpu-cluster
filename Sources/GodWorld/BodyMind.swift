import simd
import VoxelEngine
import WorldSim

/// What everybody may want by themselves: the list, and what each is tied to in the code below.
enum BodyMind {
    /// How far somebody is with what it does.
    /// `left`: when it last got on with it. `isOut`: somebody else gave it orders in between.
    struct Act { var urge = "", began = 0.0, step: UInt64 = 0, stage = 0, goal = SIMD2<Float>.zero, tile = 0, who: BodyID?, since = 0.0, left = 0.0, isOut = false
        /// Somebody else's idea: `who` came over, and this one put its own things down for it.
        var isGuest = false }
    /// How long something half done is still worth going back to.
    static let patience = Realm.year / 2
    private struct Row { let urge: Urge, to, from: [String] }
    private static let rows: [Row] = { var all: [Row] = []; let person = Rule.If.me(.person), grown = Rule.If.not(.me(.child)), awake = Rule.If.not(.status("asleep"))
        func u(_ id: String, _ name: String, _ line: String, _ l: Urge.Layer, _ w: Float, _ rest: Float, common: Bool = false, _ ifs: [Rule.If], to: [String], from: [String] = []) { all.append(Row(urge: Urge("body." + id, name, line, l, weight: w, rest: rest, common: common, if: ifs), to: to, from: from)) }
        let family = ["urge.body.trail", "urge.body.comfort"], crowd = ["urge.body.chat", "urge.body.comfort"], quarrel = ["urge.body.hitback", "urge.body.flee"]
        u("landfall", "Getting out of the water", "This is deeper than it looked.", .now, 2, 3, common: true, [.ground(.water, above: 0.6), .not(.me(.swimming)), .not(.me(.flying))], to: ["urge.body.warm", "urge.body.wash"], from: ["make.finned"])
        u("flee", "Running away", "Remembers an appointment elsewhere.", .now, 1, 4, common: true, [person, .need(.safety, below: 0.35)], to: quarrel, from: ["trait.brave"])
        u("hitback", "Hitting back", "They started it.", .now, 1.4, 3, common: true, [person, grown, .need(.safety, below: 0.85)], to: ["trait.veteran", "trait.limping"] + quarrel)
        u("standback", "Giving them room", "Everybody knows what runs in that family.", .pressing, 1, 3, [person], to: ["status.brimming", "clan.fizzblood", "trait.shortcircuit"])
        u("lastwalk", "A last walk", "Has hugged everybody once. Asks them not to come along.", .wish, 30, 8, [person, grown, awake, .status("brimming")], to: ["status.brimming", "urge.body.standback", "urge.body.mourn"])
        u("provisions", "Fetching a meal", "Carries a share from the village stores to a hungry neighbour, or eats there.", .pressing, 1, 0, [person], to: ["event.ate", "event.gave"], from: ["need.food", "status.starving", "culture.handeddown", "culture.peaceable", "trait.strongminded"])
        u("forage", "Looking for food", "Berries do not run away.", .pressing, 1, 4, common: true, [.need(.food, below: 0.35)], to: ["food.berries"])
        u("nibble", "Grazing", "The hedge had it coming.", .pressing, 2, 4, [person, .need(.food, below: 0.4)], to: ["food.herbs", "food.honey"]); u("gnaw", "Gnawing", "Chewing it over, literally.", .pressing, 2, 4, [person, .need(.food, below: 0.4)], to: ["food.wood", "food.stone", "food.copper"])
        u("scavenge", "Eating what fell", "Waste not, want not, look not.", .pressing, 1.5, 6, [person, .need(.food, below: 0.4)], to: ["food.meat", "trait.cannibal"]); u("sip", "Sipping", "You will hardly notice. Hold still.", .pressing, 3, 10, [person, .need(.blood, below: 0.4)], to: ["food.blood", "urge.body.hitback"])
        u("desperate", "Desperate for food", "The neighbours are starting to look like supper.", .pressing, 0.3, 15, common: true, [person, grown, .need(.food, below: 0.06)], to: ["trait.cannibal", "food.meat"]); u("bask", "Basking", "Lunch falls from the sky.", .pressing, 2, 5, [.need(.food, below: 0.6), .not(.night)], to: ["urge.body.forage", "urge.body.stroll"]); u("plug", "Charging", "One bar left.", .pressing, 2, 6, [.need(.current, below: 0.4)], to: ["food.current", "urge.body.frolic"])
        u("sleep", "Going to bed", "Five more hours.", .wish, 3, 30, common: true, [.need(.sleep, below: 0.75), .night, awake], to: ["urge.body.dreamwalk", "urge.body.nap"]); u("doze", "Falling asleep", "Just resting the eyes.", .wish, 4, 20, common: true, [.need(.sleep, below: 0.2), awake], to: ["urge.body.dreamwalk", "urge.body.sleep"]); u("hibernate", "Sleeping through it", "Wake me when it is over.", .wish, 8, 25, [awake], to: ["urge.body.dreamwalk", "urge.body.nap"])
        u("fight", "Settling a grudge", "Has brought up the matter of the ladder.", .wish, 3, 25, [person, grown, .grudge], to: ["trait.oneeyed", "trait.limping"] + quarrel); u("court", "Courting", "Practised the sentence all morning.", .wish, 2, 20, [person, grown, .single], to: ["urge.body.mate", "urge.body.cry"], from: ["trait.homely"]); u("mate", "Time for two", "The lamp in the window is on.", .wish, 2, 12, [person, grown, .paired, .not(.need(.food, below: 0.35))], to: ["make.carries", "make.lays", "make.restless"] + family)
        u("solo", "Multiplying alone", "Has always been its own best company.", .wish, 1, 60, [person, grown, .not(.status("afterglow")), .not(.need(.food, below: 0.5))], to: ["trait.photocopy", "trait.changed", "trait.cometchild"]); u("mourn", "Mourning", "Stands there, and says what should have been said.", .wish, 3, 15, [.status("mourning")], to: crowd); u("warm", "Warming up", "Fingers first, then the rest.", .wish, 3, 10, common: true, [.need(.warmth, below: 0.35)], to: ["urge.body.nap", "urge.body.landfall"])
        u("drink", "Drinking", "Water. The original.", .daily, 0.5, 60, common: true, [awake], to: ["urge.body.leave", "trait.contagious"], from: ["trait.bellows"]); u("wash", "Washing", "Behind the ears as well.", .daily, 0.6, 60, common: true, [person], to: ["trait.contagious", "urge.body.court"]); u("chat", "Talking", "And then, listen, and then.", .daily, 2, 12, [person], to: ["trait.trusting", "trait.suspicious", "urge.body.court", "urge.body.fight"])
        u("farchat", "Talking from afar", "Nods at somebody who is not there.", .daily, 1, 40, [person], to: crowd); u("comfort", "Cheering somebody up", "Brings soup. Soup understands.", .daily, 1.2, 30, [person], to: ["urge.body.sulk", "urge.body.cry", "urge.body.sing"]); u("nurse", "Nursing a friend", "Hold still, this will not hurt me.", .daily, 2, 20, [grown], to: ["trait.limping", "urge.body.comfort"])
        u("tell", "Telling the young", "Uphill, both ways, and it was all cables.", .daily, 1.5, 60, common: true, [person, .me(.elder)], to: ["urge.body.play", "trait.wise"])
        let sour = ["urge.body.comfort", "urge.body.fight"], merry = ["urge.body.laugh", "urge.body.court"]
        u("sulk", "Sulking", "Is fine. Absolutely fine.", .daily, 1, 40, [person, .mood(below: -0.2)], to: sour); u("cry", "Crying", "It is the onions. There are no onions.", .wish, 1, 50, [person, .mood(below: -0.5)], to: sour); u("swear", "Swearing", "A word your grandmother knows and denies.", .daily, 0.8, 45, [person, .mood(below: -0.25)], to: sour)
        u("kick", "Kicking a vent", "The vent has done nothing. The vent never does anything. That is the problem.", .daily, 0.6, 60, [person, .mood(below: -0.35)], to: ["trait.limping"] + sour); u("tantrum", "Having a tantrum", "Everybody within reach is now involved.", .daily, 0.4, 80, [person, .mood(below: -0.5)], to: quarrel); u("throwhat", "Throwing a hat", "It was the hat or the mayor.", .daily, 0.5, 60, [person, .mood(below: -0.3)], to: merry); u("light", "Lighting something", "Only a small one. To see.", .daily, 0.5, 90, [person, .mood(below: -0.1)], to: ["trait.singed", "urge.body.flee"])
        u("sing", "Singing", "Knows one song, and most of its words.", .daily, 0.7, 50, [person, .not(.mood(below: 0.25))], to: merry); u("laugh", "Laughing", "You had to be there.", .daily, 0.7, 50, [person, .not(.mood(below: 0.3))], to: ["urge.body.sing", "urge.body.parade"]); u("parade", "Leading a parade", "No occasion. That is the occasion.", .daily, 0.6, 150, [person, .not(.mood(below: 0.5)), .not(.status("mourning"))], to: merry)
        u("dreamwalk", "Visiting a dream", "Wipes its feet first.", .daily, 1, 60, [.night], to: ["food.dreams", "urge.body.called"]); u("called", "Being called", "Yes. Yes, I hear you. Coming.", .daily, 1, 20, [], to: ["trait.eggstruck", "trait.harpstruck", "trait.mouldstruck", "trait.screenstruck"]); u("leave", "Behind a bush", "Looks at the sky, whistling.", .daily, 1, 25, [.status("justfed")], to: ["food.manure", "food.mushrooms", "food.moonstone"], from: ["trait.castironbelly"]); u("sow", "Pollinating", "From flower to flower, with yellow knees.", .daily, 1, 20, [], to: ["food.honey", "urge.body.nibble"])
        u("trail", "Following a parent", "Two steps for every one of theirs.", .idle, 3, 20, common: true, [.me(.child)], to: ["urge.body.play", "urge.body.comfort"]); u("play", "Playing", "The floor is solder.", .idle, 4, 8, common: true, [.me(.child)], to: ["urge.body.chat", "urge.body.laugh"]); u("snow", "Playing in the snow", "Mittens were mentioned. Mittens were not worn.", .idle, 6, 12, common: true, [.me(.child), person, .not(.need(.warmth, below: 0.5)), .not(.need(.food, below: 0.35)), .not(.need(.safety, below: 0.5)), .not(.mood(below: -0.3)), .snow], to: ["urge.body.laugh", "urge.body.warm", "status.laughing", "landmark.snowman"], from: ["field.frost", "urge.body.play"]); u("frolic", "Doing cartwheels", "Nobody asked. Everybody clapped.", .idle, 0.3, 30, common: true, [.not(.mood(below: 0.05))], to: merry); u("nap", "Napping", "Nose under tail, or hat over eyes.", .idle, 0.4, 60, common: true, [.need(.sleep, below: 0.55), awake], to: ["urge.body.sleep", "urge.body.dreamwalk"])
        u("stroll", "Strolling", "To the corner, and then the next corner.", .idle, 1, 15, common: true, [person], to: ["urge.body.look", "urge.body.chat"]); u("potter", "Pottering about", "Moves a pot. Moves it back.", .idle, 1, 10, [person], to: ["urge.body.chat", "urge.body.nap"]); u("look", "Going to look", "There was a noise. There is always a noise.", .idle, 1, 40, [.not(.need(.safety, below: 0.5))], to: ["urge.body.flee", "urge.body.chat"]); u("stand", "Thinking", "Or waiting for the thought to arrive.", .idle, 0.5, 10, common: true, [person], to: ["urge.body.chat", "urge.body.sulk"], from: ["make.reason"]); u("swim", "Swimming", "On its back, looking at the lamps.", .idle, 1, 40, [], to: ["urge.body.wash", "urge.body.drink"])
        return all }()
    static let urges = rows.map(\.urge)
    static let entries = rows.map { x in Entry(.urge, x.urge.id, x.urge.name, x.urge.line) { $0.group = "Urges"; $0.affects = x.to; $0.affectedBy = x.from } }

    /// What gets somebody down or up: how much, whether the cold-hearted shrug at it, and a few ways to put it.
    struct Why { let change: Float, isTender: Bool, lines: [String] }
    static let whys: [String: Why] = { var d: [String: Why] = [:]; func w(_ k: String, _ c: Float, tender: Bool = false, _ l: String...) { d[k] = Why(change: c, isTender: tender, lines: l) }
        w("lostlove", -0.6, tender: true, "The bed is too wide now.", "I still set two cups.", "I was going to say something nice tonight."); w("lostfriend", -0.4, tender: true, "Who will I complain to now?", "We had half a chess game left."); w("lostchild", -0.7, tender: true, "It is so quiet in the house.", "I keep the small shoes."); w("lostparent", -0.45, tender: true, "I never asked for the recipe.", "Now I am the one who knows the way."); w("rivaldied", 0.2, "Well. That settles the matter of the ladder.", "I shall wear yellow.")
        w("hurt", -0.04, "Ow.", "That was uncalled for."); w("robbed", -0.15, "My purse was here. My purse was right here.", "Somebody has my good spoon."); w("given", 0.2, "For me? It is not even my birthday.", "I shall put it on the shelf."); w("mended", 0.15, tender: true, "Good as new. Newer.", "Kind hands, cold fingers."); w("betrayed", -0.4, "We shook hands. With both hands.", "I should have read the back of the page."); w("crowned", 0.6, "It is heavier than it looks.", "Do I sit now?"); w("dethroned", -0.6, "It was drafty up there anyway.", "They kept the hat.")
        w("learned", 0.06, "So that is how it works.", "I knew that. I knew it just before you said it."); w("converted", 0.1, "It all makes sense now, roughly.", "New hymns. Same tune."); w("found", 0.15, "Look what was under this.", "Nobody tell anybody yet."); w("maimed", -0.4, "I had plans for that.", "I shall have to learn to wave with the other one."); w("possessed", -0.3, "Something is steering, and it is not me."); w("touched", -0.05, "Was that a hand? A large hand?", "Something ruffled my hair, from above.", "The sky has fingers."); w("captured", -0.3, "The new flag is worse than the old flag."); w("struck", -0.2, "My hair will never lie flat again.")
        w("joined", 0.12, "They gave me a badge.", "I have a place at the table."); w("left", -0.15, "I handed back the badge.", "The door was shorter on the way out."); w("battle", -0.05, "Everybody shouted, then nobody did.", "We won, or they did."); w("feast", 0.25, "I have eaten a whole table.", "Somebody danced on the bread."); w("fireworks", 0.1, "They went out the way they lived: loudly.", "Best funeral this year.")
        w("revenge", 0.3, "That was for the ladder.", "I thought it would feel bigger."); w("killedperson", -0.12, tender: true, "They looked surprised. So was I.", "I keep washing my hands."); w("killedbeast", 0.04, "It was it or me.", "Supper."); w("levelled", 0.1, "I can do that now without looking.", "I am getting good at this."); w("starving", -0.3, "I dreamt of toast.", "I ate the soup label."); w("cold", -0.08, "I cannot feel my opinions.", "My breath has corners."); w("dropped", -0.1, "I only sat down for a moment."); w("rested", 0.08, "Slept like a stopped fan.", "Morning already? Good."); w("slepthome", 0.12, "My own pillow. It knows me."); w("slepthard", -0.06, "There was a stone. There is always a stone.")
        w("ate", 0.03, "Not bad. Not good. Eaten.", "That will do until later."); w("favourite", 0.2, "My favourite! They remembered.", "I would marry this meal."); w("cannibal", -0.5, tender: true, "We do not speak of that winter.", "It tasted like nothing. It tasted like a neighbour."); w("birthday", 0.08, "One candle more. The cake is a fire hazard.", "Older. Not wiser. Older."); w("grownup", 0.15, "Nobody can send me to bed now. I am going to bed.", "I bought my own spoon."); w("birth", 0.5, "It has my nose. Poor thing.", "So small, and already shouting.", "Ten toes. I counted twice."); w("hatched", 0.4, "It knocked from the inside!", "The shell is going in the album."); w("changeling", -0.2, "The child has your eyes. All of them.")
        w("love", 0.6, "They laughed at the same wrong moment as I did.", "I have forgotten what I came here for."); w("rejected", -0.25, "They said maybe. They said it to the door.", "I had written a poem. It rhymed."); w("parted", -0.3, "We are better as people who nod.", "They kept the cat."); w("lovers", 0.2, "We talked until the lamp went out.", "They warmed my side of the bed."); w("chat", 0.05, "Good talk. No idea what about.", "They agree about the soup."); w("badchat", -0.07, "They talked about their knee for an hour.", "They were wrong at length."); w("gossip", 0.03, "You will never guess what I heard."); w("friend", 0.35, "We found out we hate the same bell.", "Somebody saves me a seat now."); w("lonely", -0.1, "I said good morning to the kettle.")
        w("toldtale", 0.12, "They listened to the end. To the end!", "I left out the part where I fell in."); w("heardtale", 0.08, "It was all cables back then. All of it.", "Tell the one with the goose again."); w("sawfire", -0.08, "I saw who lit that.", "That was no accident. I was standing right here.")
        w("soup", 0.3, "Somebody brought soup, and said nothing. Perfect.", "It was too salty and I cried a bit."); w("consoled", 0.12, "I could help. That helps."); w("sulked", 0.12, "Nobody asked what was wrong. That was wrong as well."); w("cried", 0.3, "Better out than in."); w("swore", 0.15, "I made up a new word. I am keeping it."); w("kicked", 0.12, "The vent won. My foot disagrees."); w("tantrum", 0.3, "I regret everything except the shouting."); w("hat", 0.2, "It was a good throw."); w("fire", 0.2, "It got bigger than I meant. They always do."); w("sang", 0.08, "They asked for a second verse. Or to stop."); w("heardsong", 0.05, "That tune will be in my head until Thursday."); w("laughed", 0.06, "My ribs hurt, in the good way."); w("paraded", 0.2, "We went twice round the well, with a drum."); w("sawtantrum", -0.05, "It threw a chair at the idea of chairs.")
        w("goodbye", -0.15, tender: true, "They said it like any other evening.", "They told me where the spare key is. Then they went."); w("spared", 0.25, "Not today, then. I shall want my key back.", "I had said such nice things. Now I have to live up to them.")
        w("washed", 0.06, "I am a different colour than I thought.", "Clean behind both ears."); w("drank", 0.02, "Cold and free."); w("swam", 0.06, "I floated. Nobody wanted anything."); w("warmed", 0.1, "I have toes again."); w("mourned", 0.2, tender: true, "I told them the news. They would have laughed."); w("played", 0.12, "I was the king and the dragon.", "We dug a hole. It is the best hole."); w("snowballs", 0.15, "I won. They will say they won.", "I have snow in both boots and I regret nothing."); w("snowhit", 0.04, "Right down the collar!", "Oh, now you have started something."); w("slid", 0.1, "All the way across, and only the last part sitting down.", "The ice said something. I said it back."); w("snowman", 0.12, "He has my hat. He looks better in it.", "He is the quietest of us."); w("strolled", 0.03, "Same street. New puddle."); w("looked", 0.06, "So that was the noise.", "It is a hole. It was worth the walk."); w("dreamgood", 0.12, "In the dream everybody could fly, and nobody boasted."); w("dreambad", -0.15, "In the dream all my teeth were keys."); w("dreamvisit", 0.05, "Somebody I do not know was in my dream, and wiped their feet."); w("wongrudge", 0.25, "They will not mention the ladder again."); w("lostgrudge", -0.15, "I slipped. Everybody saw me slip."); w("called", 0.05, "It knows my name."); w("sipped", -0.2, "I feel light, and my neck itches.")
        return d }()
}

extension BodyDomain {
    /// A feeling with its reason, for whoever has feelings.
    func muse(_ id: BodyID, _ why: String, _ r: Realm, much: Float = 1) { guard let w = BodyMind.whys[why], r.can(id, .feeling), r.isAlive(id) else { return }; if w.isTender, r.has(id, "coldhearted") { return }
        let x = w.change < 0 && r.isMade(id, "sunnyside") ? 0.05 : w.change * much; r.cheer(id, x, w.lines[Int(Dice.hash(UInt64(id.index), r.steps) % UInt64(w.lines.count))]) }
    func wake(_ id: BodyID, _ r: Realm) { let p = r.place(id); r.tell(Tiding(.woke, id, at: p)); r.tell(Tiding(.slept, id, at: p)); if more[id]?.isHidden == true { more[id]!.isHidden = false; r.people.hide(id, false); muse(id, "slepthome", r) } else { muse(id, r.dice.roll() < 0.5 ? "rested" : "slepthard", r) }; r.cheer(id, 0, r.souls[id]?.thoughts.last?.text ?? "Awake.")
        guard r.can(id, .feeling) else { return }; let m = r.souls[id]!.mood, x = r.dice.roll() + m * 0.4; if x > 0.8 { r.afflict(id, "gooddream", for: 40); muse(id, "dreamgood", r) } else if x < 0.12 { r.afflict(id, x < 0.03 ? "nightmare" : "baddream", for: 40); muse(id, "dreambad", r) } }

    // MARK: Finding things
    func head(_ id: BodyID, _ p: SIMD2<Float>, run: Bool = false, _ r: Realm) { if let at = r.people.footing(near: p) { r.people.order(id, .go(at, run: run)) } }
    func isAt(_ id: BodyID, _ p: SIMD2<Float>, _ d: Float = 1.3, _ r: Realm) -> Bool { r.place(id).map { simd_distance($0, p) < d } ?? false }
    /// The nearest tile that will do, looking outward in rings.
    func spot(_ p: SIMD2<Float>, _ radius: Int, _ r: Realm, _ fits: (Tile, Int) -> Bool) -> Int? { guard let c = r.land.index(p) else { return nil }; let x = c % r.land.width, y = c / r.land.width
        for d in 0...radius { for dy in -d...d { let yy = y + dy; guard yy >= 0, yy < r.land.depth else { continue }; for dx in stride(from: -d, through: d, by: abs(dy) == d || d == 0 ? 1 : 2 * d) { let xx = x + dx; guard xx >= 0, xx < r.land.width else { continue }; let i = yy * r.land.width + xx; if r.land[i].fire == 0, fits(r.land[i], i) { return i } } } }; return nil }
    /// Where somebody in deep water gets out: the first bank reached by swimming that is low enough to climb. Without one, somewhere to stand.
    private func bank(_ p: SIMD2<Float>, _ id: BodyID, _ r: Realm) -> Int? { guard let c = r.land.index(p) else { return nil }
        // A level is 0.25 units high and 85 parts of water deep.
        let climb = Int(0.65 * max(0.5, r.stats(id)[.size]) * 340); var seen: Set<Int> = [c], line = [c], k = 0, shallow: Int?
        while k < line.count, k < 700 { let i = line[k], t = r.land[i]; k += 1
            if t.water < 100, !t.soil.isSea { return i }; if shallow == nil, t.water <= 150 { shallow = i }
            r.land.around(i) { j in let n = r.land[j]; if !n.isBarred, n.fire == 0, n.floor < t.surface + climb, seen.insert(j).inserted { line.append(j) } } }
        return shallow }
    /// Somebody near, the best by a score; nil scores do not count.
    func who(_ id: BodyID, _ radius: Float, _ r: Realm, _ score: (BodyID, Soul) -> Float?) -> BodyID? { guard let p = r.place(id) else { return nil }; return withUnsafeTemporaryAllocation(of: BodyID.self, capacity: 40) { seen in
        var best: (BodyID, Float)?, n = 0
        r.people.near(p, radius) { if $0.id != id, !$0.isDead { seen.initializeElement(at: n, to: $0.id); n += 1 }; return n < 40 }
        for i in 0..<n { let o = seen[i]; if let s = r.souls[o], !s.isEgg, let x = score(o, s), x > best?.1 ?? -.infinity { best = (o, x) } }; return best?.0 } }
    private func isBusy(_ id: BodyID, _ r: Realm) -> Bool {
        guard let s = r.souls[id] else { return true }; return isBusy(id, s, r)
    }
    func isBusy(_ id: BodyID, _ s: Soul, _ r: Realm) -> Bool {
        r.held.contains(id) || r.driven.contains(id) || (s.statuses["asleep"] ?? 0) > r.time || (s.statuses["stunned"] ?? 0) > r.time || (s.statuses["brimming"] ?? 0) > r.time ||
        (!s.urge.isEmpty && (Lore.urge[s.urge]?.layer.rawValue ?? 0) >= Urge.Layer.pressing.rawValue) ||
        acts[id].map { $0.isGuest && $0.urge == s.urge } == true
    }
    /// Whoever is visited puts work down until the visit is over; an order to stand still alone lasts only until the next step of the work.
    /// Not for somebody with something more important to do, nor behind a door, where nobody runs off.
    private func invite(_ o: BodyID, to u: UrgeID, by id: BodyID, _ r: Realm) {
        guard let x = r.souls[o], let q = r.place(o), x.urge != u, !isBusy(o, x, r), r.people.being(o)?.isIndoors != true, let urge = Lore.urge[u],
              (Lore.urge[x.urge]?.layer.rawValue ?? 0) <= urge.layer.rawValue else { return }
        setAside(acts[o], for: u, o, r)
        acts[o] = BodyMind.Act(urge: u, began: r.time, step: r.steps, goal: q, who: id, left: r.time, isGuest: true)
        r.souls[o]!.urge = u; r.souls[o]!.task = Self.hosted[u] ?? urge.name; r.people.order(o, .stay)
    }
    private static let hosted: [UrgeID: String] = ["body.chat": "Listening", "body.tell": "Listening", "body.comfort": "Being looked after", "body.nurse": "Being looked after"]
    private func isKind(_ a: BodyID, _ s: Soul, _ r: Realm) -> Bool { s.isGrown && s.species == r.souls[a]?.species && r.isAlive(a) }

    // MARK: Doing it
    func act(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { guard let p = r.place(id), let s = r.souls[id] else { return .failed }
        let other = acts[id]; var a = BodyMind.Act()
        if let b = other, b.urge == urge, r.steps - b.step <= 15, !b.isOut || b.isGuest || Self.fleeting.contains(urge) { a = b; if b.isGuest, b.isOut { r.people.order(id, .stay) } }
        else if let b = other, b.urge == urge, let c = resumed(b, id, r) { a = c }
        else if let b = paused[id], b.urge == urge, let c = resumed(b, id, r) { a = c; paused[id] = nil; setAside(other, for: urge, id, r) }
        else {
            a = BodyMind.Act(urge: urge, began: r.time, goal: p)
            // What cannot even begin leaves everything as it was.
            guard start(urge, id, s, p, &a, r) else { if other?.urge == urge { acts[id] = nil }; return .failed }
            a.step = r.steps; a.left = r.time
            let x = go(urge, id, s, p, &a, r)
            if x == .going { setAside(other, for: urge, id, r); acts[id] = a } else if other?.urge == urge { acts[id] = nil }
            return x
        }
        a.step = r.steps; a.left = r.time; a.isOut = false
        let x = r.time - a.began > 40 ? Pursuit.failed : go(urge, id, s, p, &a, r); acts[id] = x == .going ? a : nil; return x }
    /// Of no use a moment later, or done anew each time.
    private static let fleeting: Set<UrgeID> = ["body.landfall", "body.flee", "body.standback", "body.hitback", "body.tantrum", "body.fight", "body.scavenge", "body.desperate", "body.sip", "body.trail", "body.snow", "body.bask", "body.provisions"]
    func setAside(_ a: BodyMind.Act?, for urge: UrgeID, _ id: BodyID, _ r: Realm) { if let a, a.urge != urge, !a.isGuest, !Self.fleeting.contains(a.urge), r.time - a.left < BodyMind.patience { paused[id] = a } }
    /// The same again from where it stopped, with the way there ordered anew. Nil: too long ago, or the other one is gone.
    private func resumed(_ old: BodyMind.Act, _ id: BodyID, _ r: Realm) -> BodyMind.Act? { let gap = r.time - old.left
        guard gap < BodyMind.patience, !old.isGuest, !Self.fleeting.contains(old.urge) else { return nil }
        var a = old; a.began += gap; if a.since != 0 { a.since += gap }
        if let o = a.who { guard r.isAlive(o), let q = r.place(o) else { return nil }; if a.since == 0 { a.goal = q } }
        if a.since != 0 || isAt(id, a.goal, 0.6, r) { r.people.order(id, .stay) } else { head(id, a.goal, r) }
        return a }
    /// Where somebody would rather not go: it nearly ended there, for them or for somebody who told them. Nobody can keep off their own street.
    private func dreaded(_ s: Soul, _ p: SIMD2<Float>, _ r: Realm) -> (at: SIMD2<Float>, isOwn: Bool)? {
        guard let m = s.memories.last(where: { $0.at != nil && r.years - $0.year < 5 && $0.what?.hasSuffix(Self.closeTail) == true }), let q = m.at, simd_distance(p, q) > 5 else { return nil }
        if let h = r.structures[s.home], simd_distance(h.middle, q) < 5 { return nil }
        if let i = r.land.index(q), r.land.owner[i] != 0, r.land.owner[i] == s[.village] { return nil }
        return (q, m.what == Self.close) }

    /// Picks a goal and sets out; false: nothing to be done about it here.
    private func start(_ u: UrgeID, _ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ a: inout BodyMind.Act, _ r: Realm) -> Bool { let sight = Int(min(14, r.stats(id)[.sight])), diet = r.diet(id)
        // Need goes anywhere. Whoever is only out for a walk picks another way.
        let dread = (Lore.urge[u]?.layer.rawValue ?? 9) <= Urge.Layer.daily.rawValue ? dreaded(s, p, r) : nil; var isShy = false
        func avoids(_ q: SIMD2<Float>) -> Bool { guard let dread, simd_distance(q, dread.at) < 5 else { return false }; isShy = true; return true }
        func shudder() { if isShy, let dread { r.cheer(id, 0, dread.isOwn ? "Not that way. I nearly died there." : "Not that way. I have heard about that place.") } }
        func tile(_ radius: Int, run: Bool = false, _ f: (Tile, Int) -> Bool) -> Bool { guard let i = spot(p, radius, r, { f($0, $1) && !avoids(r.land.middle($1)) }) else { return false }; a.tile = i; a.goal = r.land.middle(i); head(id, a.goal, run: run, r); shudder(); return true }
        func to(_ o: BodyID?, run: Bool = false) -> Bool { guard let o, let q = r.place(o) else { return false }; a.who = o; a.goal = q; head(id, q, run: run, r); return true }
        func wander(_ d: Float, about c: SIMD2<Float>) -> Bool { for _ in 0..<4 { let q = c + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 2 * d; if let i = r.land.index(q), r.land[i].fire == 0, !avoids(q), r.people.footing(near: q) != nil { a.goal = q; head(id, q, r); shudder(); return true } }; return false }
        func meal(_ d: Diet) -> Bool {
            let mine = s[.village], avoid = s[.food] < 0.1 ? nil : more[id]?.avoiding
            return tile(sight, run: s[.food] < 0.2) { t, i in
                guard r.land.owner[i] == 0 || r.land.owner[i] == mine || s[.food] < 0.15, !t.isBarred, let food = BodyFoods.bite(t, d) else { return false }
                return food != avoid && (food != "fish" || r.part(TownsDomain.self).hasFish(at: r.land.middle(i)))
            }
        }
        // A local custom can change where supper comes from, not a delivery
        // already promised to somebody else. A refusal leaves the usual meal open.
        func tableMeal() -> Bool {
            guard s.isGrown, s[.village] != 0, r.part(StatesDomain.self).keepsTable(s[.village], r),
                  more[id]?.feeding == nil, more[id]?.ration == nil, !s.hushed.contains("body.scavenge"),
                  r.canAct(id), let b = r.part(GoreDomain.self).nearest(p, within: Float(sight), {
                      $0.meat > 0 && $0.species == s.species && $0.body.map { r.souls[$0]?.isGrown == true && !r.isAlive($0) } == true
                  })?.body else { return false }
            let states = r.part(StatesDomain.self)
            guard states.acceptsTable(id, b, r) else { states.refuseTable(id, b, r); return false }
            a.who = b; r.souls[id]?.task = "Eating at the village table"; r.people.order(id, .feed(b)); return true
        }
        // Whoever is going under has one thing to do.
        if s.statuses["drowning"] != nil, u != "body.landfall", Lore.urge[u]?.layer == .now { return false }
        switch u {
        case "body.landfall": guard let i = bank(p, id, r) else { return false }; a.tile = i; a.goal = r.land.middle(i); head(id, a.goal, run: true, r); return true
        case "body.flee": guard let m = more[id], let foe = m.foe, r.isAlive(foe), let q = r.place(foe), simd_distance(p, q) < 10, !dares(id, foe, r) else { return false }; a.who = foe; r.people.order(id, .flee(SIMD3(q.x, q.y, 0))); return true
        case "body.hitback": guard let m = more[id], let foe = m.foe, r.isAlive(foe), let q = r.place(foe), case let d = simd_distance(p, q), d < 7 && dares(id, foe, r) || d < Self.cry && together(id, foe, r) else { return false }; return to(foe, run: true)
        case "body.provisions": _ = tableMeal(); return true
        case "body.forage": guard r.has(id, tag: .person) || diet != Lore.species[s.species]?.diet else { return false }; return tableMeal() || meal(diet)
        case "body.nibble": return meal(diet.intersection([.grass, .leaves, .flowers, .nectar, .fruit, .algae])); case "body.gnaw": return meal(diet.intersection([.wood, .minerals, .earth, .solder])); case "body.plug": return meal([.current])
        case "body.bask": guard diet.contains(.sunlight) || s.traits.contains("sunfed"), r.age != .blackout else { return false }; r.people.order(id, .stay); return true
        case "body.scavenge", "body.desperate":
            let desperate = u == "body.desperate", states = r.part(StatesDomain.self)
            guard desperate || diet.meets([.meat, .carrion, .ownKind]) else { return false }
            let eatsKin = desperate || diet.contains(.ownKind) || s.traits.contains("cannibal")
            if let meal = r.part(GoreDomain.self).nearest(p, within: Float(sight) + 4, { x in
                guard x.meat > 0, let body = x.body, let soul = r.souls[body], !r.isAlive(body), !soul.isEgg else { return false }
                return x.species != s.species || soul.isGrown && (eatsKin || states.keepsTable(s[.village], r))
            }), let b = meal.body {
                if meal.species == s.species, !states.acceptsTable(id, b, r) { states.refuseTable(id, b, r); return false }
                a.who = b; r.people.order(id, .feed(b)); return true
            }
            // The table is never a licence to hunt.
            guard eatsKin, s[.food] < 0.03 || s.traits.contains("cannibal"),
                  let v = who(id, Float(sight), r, { o, x in x.species == s.species && x.lover != id && x.friend != id && x.isGrown ? -(r.people.being(o)?.health ?? 1) : nil }),
                  states.acceptsTable(id, v, r) else { return false }
            a.who = v; a.stage = 1; r.people.order(id, .attack(v)); return true
        case "body.sip": guard diet.contains(.blood), !s.traits.contains("vampirism"), let v = who(id, Float(sight), r, { o, x in r.has(o, tag: .living) && x.lover != id ? (r.has(status: "asleep", o) ? 5 : 0) + (r.has(o, tag: .beast) ? 3 : 0) - r.regard(id, o) : nil }) else { return false }; return to(v)
        case "body.sleep", "body.doze", "body.hibernate", "body.nap": if u == "body.hibernate" { guard BodyMakes.slumbers.contains(where: { $0.value.contains(r.age) && r.isMade(id, $0.key) }) else { return false } }; guard r.has(id, tag: .living) || !r.has(id, tag: .machine) else { return false }
            if u != "body.nap", let h = r.structures[s.home], h.health > 0, h.fire == 0, simd_distance(h.middle, p) < 40 { a.goal = h.middle; a.stage = 1; head(id, h.middle, r) } else { r.people.order(id, .sleep) }; return true
        case "body.fight": guard s.mood < 0.5 || s.traits.contains("bloodthirsty") else { return false }; let f = who(id, Float(sight) * 1.5, r) { o, x in let v = min(s.feelings[o] ?? 0, r.regard(id, o)); return v < -0.6 && x.isGrown && !r.has(status: "asleep", o) && takesOn(id, o, r) ? -v : nil }; guard let f, s.traits.contains("bloodthirsty") || s.statuses["angry"] != nil || r.dice.roll() < 0.35 - s.mood * 0.3 else { return false }; return to(f, run: true)
        case "body.court": return court(id, s, p, sight, &a, r)
        case "body.mate": guard let l = s.lover, r.isAlive(l), let x = r.souls[l], !isBusy(l, r) else { return false }; if (s.feelings[l] ?? 0) < -0.2 { part(id, l, r); return false }
            let m = bearer(id, s, l, x, r); guard let m, mayBear(m, r), !r.has(status: "afterglow", m == id ? l : id) else { return false }; return to(l)
        case "body.solo": guard mayBear(id, r) else { return false }; let make = r.groups[s[.make]]?.traits ?? []
            if make.contains("comet") { if s.children == 0, !s.traits.contains("cometparent"), r.dice.roll() < 0.05 { a.stage = 1; r.people.order(id, .stay); return true } }
            if let m = ["marksouls", "changelings"].first(where: make.contains) { let isCradle = m == "changelings"; if let v = who(id, Float(sight), r, { o, x in x.species != s.species && r.has(o, tag: .person) && x.isGrown != isCradle && more[o]?.due == nil && r.stats(o)[.will] < 20 ? r.dice.roll() : nil }) { a.stage = isCradle ? 3 : 2; return to(v) } }
            guard ["spores", "budding", "division", "alone", "rooting"].contains(where: make.contains), r.dice.roll() < 0.4 else { return false }; r.people.order(id, .stay); return true
        case "body.mourn": if let g = more[id]?.grave, simd_distance(g, p) < 40 { a.goal = g; head(id, g, r) } else { r.people.order(id, .stay) }; return true
        case "body.snow": return startSnow(id, s, p, &a, r)
        // In at their own door, or to the village fire. Only those who have neither look for a warm spot outside.
        case "body.warm": if startThaw(id, s, p, &a, r) { return true }; return tile(sight) { t, i in guard !t.isBarred, t.fire < 20 else { return false }; if t.heat > 10 { return true }; var isWarm = false; r.land.around(i) { if r.land[$0].fire > 60 || r.land[$0].cover == .solder { isWarm = true } }; return isWarm }
        case "body.drink", "body.wash": if u == "body.wash" { guard more[id]?.dirt ?? 0 > 0.3 || s.traits.contains("tidy") else { return false } } else if r.diet(id).isEmpty { return false }; let gifts = r.part(GiftsDomain.self), isDrink = u == "body.drink", wades = Creature.of[s.species]?.wades ?? .infinity
            // Nobody made of fire, paper or current goes to the water for a drink.
            return tile(sight) { t, i in (t.water > 40 || t.soil == .shallows) && t[.water] <= wades && t.taint < 60 && !t.isBarred && !(isDrink && gifts.isBad(i, for: s[.village], r)) }
        case "body.swim": return tile(sight) { t, _ in t.water > 100 || t.soil == .shallows }
        case "body.chat": guard s[.company] < 0.9 || r.dice.roll() < 0.3 else { return false }
            // Somebody who owes another their life looks them up now and then.
            if r.dice.roll() < 0.2, let o = s.memories.last(where: { m in m.what?.hasPrefix("Was saved by") == true || m.what?.hasPrefix("Was fed by") == true })?.other, r.isAlive(o), r.far(id, o) < 30, !isBusy(o, r), r.can(o, .speech) { return to(o) }
            let gifts = r.part(GiftsDomain.self)
            return to(who(id, 8, r) { o, x in guard !isBusy(o, x, r), r.has(o, tag: .person), r.can(o, .speech), !gifts.shuns(id, o, r) else { return nil }
            let regard = r.regard(id, o); guard regard > -0.4 else { return nil }; return regard + r.dice.roll() + (s.friend == o || s.lover == o ? 0.5 : 0) })
        case "body.tell": guard r.can(id, .speech) else { return false }; return to(who(id, 10, r) { o, x in guard !x.isGrown, r.has(o, tag: .person), !isBusy(o, x, r) else { return nil }; let kin: Float = Self.isKin(id, o, r) ? 1 : 0; return r.regard(id, o) + kin + r.dice.roll() })
        case "body.farchat": guard let group = r.members[s[.make]], group.count > 1 else { return false }; let start = r.dice.below(group.count)
            for j in group.indices { let o = group[(start + j) % group.count]; if o != id, r.isAlive(o), !isBusy(o, r) { a.who = o; r.people.order(id, .stay); return true } }; return false
        case "body.comfort": guard needsComfort, s.mood > -0.2 else { return false }; return to(who(id, 14, r) { o, x in guard x.mood < -0.25 || (x.statuses["mourning"] ?? 0) > r.time, !isBusy(o, x, r), r.has(o, tag: .person) else { return nil }; let v = r.regard(id, o) + (s.lover == o || s.friend == o || Self.isKin(id, o, r) ? 1 : 0); return v > 0.15 ? v - x.mood : nil })
        // Somebody who goes off at the end cannot wait.
        case "body.nurse": return to(who(id, 10, r) { o, x in guard let h = r.people.being(o)?.health, h < 0.7, r.regard(id, o) > 0 || x[.make] == s[.make] else { return nil }; return (x.statuses["brimming"] ?? 0) > r.time ? 2 - h : 1 - h })
        case "body.lastwalk": guard let to = clearing(id, s, p, r) else { return false }; a.goal = to; r.people.order(id, .stay); return true
        // Only ever begun by `stepBack`.
        case "body.standback": return false
        case "body.dreamwalk": guard r.dice.roll() < 0.5, let o = who(id, 24, r, { o, x in r.has(status: "asleep", o) && !x.isEgg && r.has(o, tag: .person) ? r.dice.roll() : nil }) else { return false }; a.who = o; r.people.order(id, .stay); return true
        case "body.called": guard let h = r.structures.values.filter({ x in Lore.find(.landmark, x.kind)?.affects.contains { $0.hasPrefix("trait.") && s.traits.contains(String($0.dropFirst(6))) } ?? false }).min(by: { (simd_distance($0.middle, p), $0.id) < (simd_distance($1.middle, p), $1.id) }) else { return false }; a.goal = h.middle; head(id, a.goal, r); return true
        case "body.sow": return tile(sight) { t, i in t.growth == .flower && i != r.land.index(p) }
        case "body.look": guard let x = sights.last(where: { r.time - $0.time < 60 && simd_distance($0.at, p) < 30 && simd_distance($0.at, p) > 3 }), !avoids(x.at), r.isMade(id, "curious") || r.part(RuinDomain.self).danger(near: x.at, r) == nil else { return false }; let d = simd_normalize(p - x.at); a.goal = x.at + d * 2.5; head(id, a.goal, r); return true
        case "body.trail": guard let m = [s.mother, s.father].compactMap({ $0 }).first(where: { r.isAlive($0) && mayTrail(s, $0, r) }), let q = r.place(m), simd_distance(p, q) < 30 else { return false }; a.who = m; r.people.order(id, .follow(m)); return true
        case "body.play": a.who = who(id, 8, r) { o, x in !x.isGrown && !isBusy(o, r) ? r.dice.roll() : nil }; if let o = a.who { return to(o, run: true) }; return wander(2.5, about: yard(s, p, r))
        case "body.kick": if let h = r.structures.values.lazy.filter({ simd_distance_squared($0.middle, p) < 64 && $0.health > 0.2 }).min(by: { $0.id < $1.id }) { a.goal = h.middle; a.tile = Int(h.id); a.stage = 1; r.people.order(id, .strike(SIMD3(h.middle.x, h.middle.y, 0))); return true }; return wander(2, about: p)
        case "body.tantrum": a.who = who(id, 5, r) { o, x in x.isGrown ? -r.regard(id, o) : nil }; return to(a.who, run: true) || wander(2, about: p)
        case "body.light": return tile(6) { t, i in !t.isBuilt && [.grass, .bush, .tree, .wheat, .flower].contains(t.growth) && t.fire == 0 && t.water < 10 && (r.land.owner[i] == 0 || r.land.owner[i] != s[.village] || s.traits.contains("matchhappy")) }
        case "body.stroll": guard s.mood > -0.45 else { return false }; return wander(s.traits.contains("wanderer") && s.isGrown ? 24 : 9, about: yard(s, p, r)); case "body.potter": return wander(3, about: r.structures[s.home]?.middle ?? r.groups[s[.village]].map { simd_distance($0.middle, p) < 20 ? $0.middle : p } ?? p); case "body.frolic", "body.parade": return wander(5, about: p)
        default: r.people.order(id, .stay); return true } }

    private struct Show { let status: StatusID, seconds: Double, mine: String, theirs: String? }
    private static let shows: [UrgeID: Show] = ["body.sulk": Show(status: "grumbling", seconds: 8, mine: "sulked", theirs: nil), "body.cry": Show(status: "crying", seconds: 7, mine: "cried", theirs: nil), "body.swear": Show(status: "swearing", seconds: 4, mine: "swore", theirs: nil), "body.sing": Show(status: "singing", seconds: 9, mine: "sang", theirs: "heardsong"), "body.laugh": Show(status: "laughing", seconds: 4, mine: "laughed", theirs: "laughed")]

    private func go(_ u: UrgeID, _ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ a: inout BodyMind.Act, _ r: Realm) -> Pursuit { let now = r.time
        /// Time spent at the goal; the clock starts on arrival.
        func stay(_ seconds: Double) -> Bool { if a.since == 0 { a.since = now; r.people.order(id, .stay) }; return now - a.since >= seconds }
        func partner(_ d: Float) -> (BodyID, Soul)? { guard let o = a.who, r.isAlive(o), let x = r.souls[o], let q = r.place(o) else { return nil }; if simd_distance(p, q) > d { a.since = 0; if simd_distance(q, a.goal) > 1 || r.steps % 60 < 10 { a.goal = q; head(id, q, r) } }; return (o, x) }
        func isNear(_ o: BodyID, _ d: Float) -> Bool { r.place(o).map { simd_distance($0, p) <= d } ?? false }
        if a.isGuest { guard let o = a.who, let host = acts[o], host.urge == u, host.who == id, now - host.left < 2, r.isAlive(o), isNear(o, 2.5), now - a.began < 12 else { return .done }; return .going }
        if let show = Self.shows[u] { if a.stage == 0 { a.stage = 1; r.afflict(id, show.status, for: show.seconds) }; guard stay(show.seconds) else { return .going }; muse(id, show.mine, r); if let t = show.theirs { r.people.near(p, 4) { if $0.id != id { muse($0.id, t, r) }; return true } }; return .done }
        if s.statuses["drowning"] != nil, u != "body.landfall", Lore.urge[u]?.layer == .now { return .done }
        switch u {
        case "body.landfall": return isAt(id, a.goal, 0.7, r) ? .done : .going
        case "body.flee": guard let f = a.who, r.isAlive(f), let q = r.place(f) else { r.souls[id]![.safety] += 0.3; return .done }
            // Behind a door he waits until it has gone. Outside he runs for one, and without one simply away.
            let towns = r.part(TownsDomain.self), isIn = towns.inside[id]?.urge == u, refuge = isIn ? nil : shelter(id, s, p, from: q, r)
            if simd_distance(p, q) > 11 || now - a.began > (isIn ? 30 : refuge == nil ? 7 : 12) { r.souls[id]![.safety] += 0.4; return .done }
            if isIn { r.people.order(id, .stay); return .going }
            guard let goal = refuge, goal.house != nil || simd_distance(goal.at, p) > 1.5 else { r.people.order(id, .flee(SIMD3(q.x, q.y, 0))); return .going }
            if let h = goal.house, simd_distance(goal.at, p) < 1.6 { towns.enter(id, h, u, r) } else { head(id, goal.at, run: true, r) }
            return .going
        case "body.hitback", "body.fight", "body.tantrum": guard let f = a.who else { if stay(3) { muse(id, "tantrum", r); return .done }; return .going }
            guard r.isAlive(f), let x = r.souls[f], isNear(f, 16) else { if u == "body.fight" { muse(id, "wongrudge", r) }; return .done }
            // Neighbours stop before it is murder, unless one is cruel or the hatred is complete.
            let isMercy = (u != "body.hitback" || x.species == s.species) && r.part(GiftsDomain.self).isMild(id, f, r), health = r.people.being(f)?.health ?? 0, mine = r.people.being(id)?.health ?? 0
            if u == "body.tantrum", a.stage >= 2 { muse(id, "tantrum", r); r.people.near(p, 5) { if $0.id != id { muse($0.id, "sawtantrum", r) }; return true }; return .done }
            if isMercy, health < 0.45 { r.people.order(id, .stay); r.souls[id]!.feelings[f] = -0.3; r.souls[id]!.bruises?[f] = nil; muse(id, "wongrudge", r); muse(f, "lostgrudge", r); r.feel(f, for: id, -0.2); return .done }; if mine < (r.has(id, "brave") ? 0.12 : 0.28) { r.souls[id]![.safety] = 0.1; return .done }
            if a.since != 0, now - a.since < Realm.duration(1) / Double(max(0.3, r.stats(id)[.haste])) { return .going }
            if isNear(f, 0.8 + 0.5 * r.stats(id)[.reach]) { r.people.order(id, .stay); a.since = now; a.stage += 1; blow(id, f, r); if u == "body.fight", a.stage == 1 { r.record("\(name(id, s)) and \(name(f, x)) started a fight over an old grudge.", 0xE88A3A, at: p, in: s.isFavourite || x.isFavourite ? .favourites : .places, of: .being(id), as: x.isFavourite ? .world : .own) } } else if let q = r.place(f) { head(id, q, run: true, r) }; return .going
        case "body.provisions" where a.who == nil: return fetch(id, s, p, &a, r)
        case "body.forage" where a.who == nil, "body.nibble", "body.gnaw", "body.plug": guard isAt(id, a.goal, 1.6, r) else { return .going }; guard stay(1.5) else { return .going }; let d = u == "body.plug" ? Diet.current : r.diet(id); guard let f = BodyFoods.bite(r.land[a.tile], d), f != "fish" || r.part(TownsDomain.self).fish(at: a.goal, 0.05) else { return .failed }; if f == "grain" { r.part(TownsDomain.self).glean(a.tile, by: id, r) }; r.land.edit(a.tile) { BodyFoods.bitten(&$0, d, as: f) }; feast(id, f, Good(rawValue: f) ?? .fruit, r); return .done
        case "body.bask": guard r.people.being(id)?.isIndoors == false else { return .failed }; r.souls[id]![.food] += 0.02; return r.souls[id]![.food] > 0.95 ? .done : now - a.began > 30 ? .done : .going
        case "body.scavenge", "body.desperate", "body.forage", "body.provisions":
            guard let b = a.who, let x = r.souls[b], let q = r.place(b) else { return .failed }
            let states = r.part(StatesDomain.self), gore = r.part(GoreDomain.self)
            if r.isAlive(b) {
                guard a.stage == 1, states.acceptsTable(id, b, r) else { r.people.order(id, nil); return .failed }
                if simd_distance(p, q) < 1.3 { if now - a.since >= Realm.duration(1) / Double(max(0.3, r.stats(id)[.haste])) { a.since = now; blow(id, b, r) } } else { r.people.order(id, .attack(b)) }
                return .going
            }
            if a.stage == 1 { a.stage = 2; a.since = 0; r.people.order(id, .feed(b)) }
            guard simd_distance(p, q) < 1.5 else { return .going }; if a.since == 0 { a.since = now }; guard now - a.since > 3 else { return .going }
            let same = x.species == s.species, hunted = a.stage == 2 && r.lastBlow[b]?.by == id
            if u == "body.provisions" || u == "body.forage" {
                guard same, states.keepsTable(s[.village], r) else { return .failed }
            }
            if same, !states.acceptsTable(id, b, r) { return .failed }
            let meat = same ? gore.remains.first(where: { $0.body == b })?.meat ?? 0 : 1
            guard gore.eatBody(b, 1, r) else { return .failed }
            if let i = r.land.index(q) { gore.addBlood(r, i, 0.4); r.land.edit(i) { if $0.growth == .none, !$0.isBuilt { $0.growth = .bones; $0.stage = 60 } } }
            if same {
                let famine = s[.food] < 0.1 || r.groups[s[.village]]?.numbers["famine"] != nil
                r.souls[id]![.food] += 0.7 * meat; r.afflict(id, "justfed", for: 25)
                if hunted { r.gain(id, "cannibal") }
                r.tell(Tiding(.ate, id, by: b, at: q, amount: meat, word: famine ? "famine" : "kin"))
                if !states.keepsTable(s[.village], r), !r.diet(id).contains(.ownKind) { muse(id, "cannibal", r) }
                r.civicMemory(id, famine ? "I ate one of our dead to survive." : "I chose to eat one of our dead.", about: nil, mood: famine ? -0.12 : 0)
                r.record("Hungry, \(name(id, s)) ate the remains of \(name(b, x)).", 0x8A2A2C, at: q, in: .horrors, of: .being(id), as: .first("ate.kin"))
            } else { feast(id, "meat", .meat, r) }
            return .done
        case "body.sip": guard let (v, _) = partner(1.4) else { return .failed }; guard isNear(v, 1.4) else { return .going }; if a.since == 0 { a.since = now; r.people.order(id, .drink(v)) }; guard now - a.since > 2 else { return .going }; r.harm(v, r.stats(v)[.health] * 0.12, .drained, by: id); r.souls[id]![.blood] += 0.6; if r.isAlive(v) { muse(v, "sipped", r) }; r.tell(Tiding(.drained, v, by: id, at: p)); feast(id, "blood", .blood, r); return .done
        case "body.sleep", "body.doze", "body.hibernate", "body.nap": if a.stage == 1, !isAt(id, a.goal, 2.5, r) { return now - a.began > 30 ? { r.people.order(id, .sleep); a.stage = 0; return .going }() : .going }
            // Whoever has no bed to walk to lies down where it is, and that takes a moment before the eyes close.
            guard a.stage == 1 || now - a.began >= 1.5 else { return .going }
            if a.stage == 1 { more[id, default: More()].isHidden = true; r.people.hide(id, true) }; let long = r.isMade(id, "deepsleepers") || r.isMade(id, "onelongsleep") ? 1.7 : r.isMade(id, "naps") ? 0.6 : 1; r.people.order(id, .sleep); r.afflict(id, "asleep", for: u == "body.nap" ? 9 : u == "body.hibernate" ? 28 : (8 + Double(1 - s[.sleep]) * 28) * long); return .done
        case "body.court":
            if a.who == nil {
                guard simd_distance(p, a.goal) < 1.7 else { return .going }
                if a.since == 0 { r.afflict(id, "festive", for: 6); r.afflict(id, "singing", for: 6); r.cheer(id, 0, "Anybody for a dance by the fire?") }
                guard stay(4) else { return .going }
                return court(id, s, p, 5, &a, r) && a.who != nil ? .going : .done
            }
            guard let (o, x) = partner(1.7), available(id, s, r), available(o, x, r), s.species == x.species else { return .failed }
            guard isNear(o, 1.7) else { return .going }; if a.stage <= 0 { a.stage = a.stage == -1 ? 2 : 1; a.since = 0; r.afflict(id, "singing", for: 3) }; invite(o, to: u, by: id, r); guard stay(4) else { return .going }
            let lonely = a.stage == 2 ? min(0.3, Float((now - (more[o]?.singleSince ?? now)) / Realm.year) * 0.1) : 0
            let c = charm(o, id, r) + r.dice.roll() * 0.5 + lonely; r.souls[id]![.company] = 1; if c > 0.3 { pair(id, o, r); shareHome(id, o, r); return .done }; r.feel(o, for: id, 0.1); muse(id, "rejected", r); r.feel(id, for: o, -0.06); return .done
        case "body.mate": guard let (o, x) = partner(1.7), s.lover == o, x.lover == id, s.species == x.species else { return .failed }; guard isNear(o, 1.7) || (s.home != 0 && s.home == x.home && r.people.being(id)?.isIndoors == true && r.people.being(o)?.isIndoors == true) else { return .going }; invite(o, to: u, by: id, r); guard stay(4) else { return .going }; r.feel(id, for: o, 0.05); r.feel(o, for: id, 0.05); muse(id, "lovers", r); muse(o, "lovers", r); guard let m = bearer(id, s, o, x, r) else { return .failed }; bear(m, m == id ? o : id, r); return .done
        case "body.solo": if a.stage >= 2 { guard let (o, _) = partner(1.7) else { return .failed }; guard isNear(o, 1.7) else { return .going }; guard stay(2) else { return .going }; more[o, default: More()].due = now + 4 * Realm.month; more[o]!.kind = a.stage == 2 ? .marked : .swapped; more[o]!.sire = id; r.souls[id]!.children += 1; r.afflict(id, "afterglow", for: 120); return .done }
            guard stay(3) else { return .going }; if a.stage == 1 { var twins: [BodyID] = []; for x in [Sex.female, .male] { if let c = child(id, nil, r, sex: x) { r.gain(c, "cometchild"); twins.append(c) } }; guard !twins.isEmpty else { return .failed }; r.gain(id, "cometparent"); r.tell(Tiding(.mated, id, at: p)); r.record("A comet passes, and \(name(id, s)) has twins.", 0xF3CF55, at: p, in: .beliefs, of: .being(id)); muse(id, "birth", r); return .done }; bear(id, nil, r); return .done
        case "body.mourn": guard isAt(id, a.goal, 1.8, r) else { return now - a.began > 25 ? .failed : .going }; if a.stage == 0 { a.stage = 1; r.afflict(id, "crying", for: 5) }; guard stay(7) else { return .going }; muse(id, "mourned", r)
            // Once may not be enough. The place stays the same until it is.
            if r.dice.roll() < 0.5 { r.cure(id, "mourning"); more[id]?.grave = nil; more[id]?.graveOf = nil }; return .done
        case "body.snow": return goSnow(id, s, p, &a, r)
        case "body.warm": if a.stage >= 30 { return thaw(id, s, p, &a, u, r) }; guard isAt(id, a.goal, 1.6, r) else { return .going }; guard stay(4) else { return .going }; r.souls[id]![.warmth] += 0.5; muse(id, "warmed", r); return .done
        case "body.drink", "body.wash", "body.swim": guard isAt(id, a.goal, 1.5, r) else { return .going }; guard stay(u == "body.swim" ? 8 : 2) else { return .going }; let t = r.land[a.tile]
            if u == "body.drink" { r.souls[id]!.puff = min(1, s.puff + 0.4); r.souls[id]!.spark = min(1, s.spark + 0.2); if t.taint > 25, r.dice.roll() < 0.3, let ill = Illnesses.byStatus["sick"] { let gifts = r.part(GiftsDomain.self); if gifts.infect(id, ill, r) { gifts.blame(id, a.tile, r) } }; muse(id, "drank", r) } else { more[id, default: More()].dirt = 0; muse(id, u == "body.wash" ? "washed" : "swam", r) }; return .done
        case "body.chat": guard let (o, x) = partner(1.8) else { return .failed }; guard isNear(o, 1.8) else { return .going }; invite(o, to: u, by: id, r); guard stay(2.5) else { return .going }; talk(id, s, o, x, r); return .done
        case "body.tell": guard let (o, x) = partner(1.8) else { return .failed }; guard isNear(o, 1.8) else { return .going }; if a.stage == 0 { a.stage = 1; r.afflict(id, "talking", for: 4) }; invite(o, to: u, by: id, r); guard stay(4) else { return .going }
            muse(id, "toldtale", r); muse(o, "heardtale", r); r.feel(id, for: o, 0.1); r.feel(o, for: id, 0.1); for y in [id, o] { r.souls[y]![.company] += 0.5 }
            // What the old one is best at, and a little of the trade.
            if let i = (0..<4).max(by: { s.skills[$0] < s.skills[$1] }), s.skills[i] > x.skills[i] { teach(o, Self.skills[i], r) }; if let trade = calling(id) { practise(o, trade, 0.1, r) }
            r.retell(id, o); confide(id, o, r); r.tell(Tiding(.talked, o, by: id, at: p)); return .done
        case "body.farchat": guard let o = a.who, r.isAlive(o), let x = r.souls[o] else { return .failed }; guard stay(2.5) else { return .going }; talk(id, s, o, x, r); return .done
        case "body.comfort": guard let (o, _) = partner(1.7) else { return .failed }; guard isNear(o, 1.7) else { return .going }; invite(o, to: u, by: id, r); guard stay(3) else { return .going }; if let v = r.groups[s[.village]], let n = v.goods[.stew], n > 0 { r.groups[v.id]!.goods[.stew] = n - 1; r.eat(o, .stew, self) }
            muse(o, "soup", r); muse(id, "consoled", r); r.feel(o, for: id, 0.2); r.feel(id, for: o, 0.08); r.souls[o]![.company] += 0.4; for x in ["crying", "grumbling"] { r.cure(o, x) }; befriendIfClose(id, o, r); return .done
        case "body.standback": guard let o = a.who, r.has(status: "brimming", o), isNear(o, (r.souls[o].map { fuse($0, r) } ?? 0) + Self.margin) else { r.people.order(id, .stay); return .done }; return isAt(id, a.goal, 0.8, r) || now - a.began > 8 ? .done : .going
        case "body.lastwalk":
            guard r.has(status: "brimming", id) else {
                if a.stage != 3 { guard let home = s.home != 0 && r.structures[s.home] != nil ? r.part(TownsDomain.self).door(s.home, r) : r.groups[s[.village]]?.middle else { muse(id, "spared", r); return .done }
                    a.stage = 3; a.began = now; a.since = 0; a.goal = home; muse(id, "spared", r); head(id, home, r) }
                return isAt(id, a.goal, 3, r) ? .done : .going }
            // It came back on the way home.
            if a.stage == 3 { guard let to = clearing(id, s, p, r) else { return .failed }; a.stage = 0; a.since = 0; a.began = now; a.goal = to }
            if a.stage == 0 {
                if more[id]?.hasParted != true { guard stay(1.5) else { return .going }; more[id]?.hasParted = true; farewell(id, s, at: p, r) }
                a.stage = 1; a.since = 0; a.began = now; head(id, a.goal, r); return .going }
            // Out there it waits for as long as it takes.
            if isAt(id, a.goal, 1.5, r) { if a.stage == 1 { a.stage = 2; a.since = now; r.people.order(id, .stay) }; a.began = now }
            else if a.stage == 2 { a.stage = 1; a.since = 0; a.began = now; head(id, a.goal, r) }
            return .going
        case "body.nurse": guard let (o, _) = partner(1.7) else { return .failed }; guard isNear(o, 1.7) else { return .going }; invite(o, to: u, by: id, r); guard stay(3) else { return .going }; r.mend(o, 14 * max(0.5, r.stats(id)[.healing]), by: id); return .done
        case "body.dreamwalk": guard let o = a.who, r.has(status: "asleep", o), let x = r.souls[o] else { return .failed }; if a.stage == 0 { a.stage = 1; r.afflict(id, "dreaming", for: 5); r.afflict(o, "dreaming", for: 5) }; guard stay(4) else { return .going }; muse(o, "dreamvisit", r); r.feel(o, for: id, s.mood >= 0 ? 0.15 : -0.1); r.feel(id, for: o, 0.05); r.cheer(o, s.mood * 0.1, s.mood >= 0 ? "Woke up smiling, no idea why." : "Woke up tired of somebody.")
            if s[.religion] != 0, x[.religion] != s[.religion], r.stats(o)[.will] < 12, r.dice.roll() < 0.2 { r.join(o, .religion, s[.religion]); r.tell(Tiding(.converted, o, by: id, at: r.place(o))) }; if r.diet(id).contains(.dreams) { r.souls[o]![.sleep] -= 0.15; feast(id, "dreams", .dreams, r) }; return .done
        case "body.called": if !isAt(id, a.goal, 3.5, r) { return .going }; guard stay(12) else { return .going }; muse(id, "called", r); return .done
        case "body.leave": guard stay(1.5) else { return .going }; let make = r.groups[s[.make]]?.traits ?? []; if let i = r.land.index(p), !r.land[i].isBuilt, !r.land[i].soil.isSea { if let g = BodyMakes.leavings.keys.sorted().first(where: make.contains).flatMap({ BodyMakes.leavings[$0] }) { if r.land[i].growth == .none || r.land[i].growth == .grass, r.dice.roll() < 0.25 { r.land.edit(i) { $0.growth = g; $0.stage = 40; $0.isTouched = true } } }
                // The next plant is glad of it.
                else if ![.none, .stone, .copper, .silicon, .gold, .cobalt, .moonstone, .bones].contains(r.land[i].growth) { r.land.edit(i) { $0.stage = $0.stage < 250 ? $0.stage + 4 : $0.stage } } }; if r.groups[s[.village]] != nil { r.groups[s[.village]]!.goods[.manure, default: 0] += 1 }; return .done
        case "body.sow": guard isAt(id, a.goal, 1.4, r) else { return .going }; guard stay(1) else { return .going }; var free: [Int] = []; r.land.around(a.tile) { let t = r.land[$0]; if t.growth == .none || t.growth == .grass, !t.isBuilt, !t.soil.isSea, t.biome != .none { free.append($0) } }; if let i = r.dice.pick(free) { let of = r.land[a.tile].strain; r.land.edit(i) { $0.growth = .flower; $0.stage = 1; $0.strain = of }; r.tell(Tiding(.sprouted, id, by: id, at: r.land.middle(i))) }; if r.diet(id).contains(.nectar) { r.souls[id]![.food] += 0.15 }; return .done
        case "body.look": guard isAt(id, a.goal, 2, r) else { return .going }; guard stay(3) else { return .going }; muse(id, "looked", r); return .done
        case "body.trail": guard let m = a.who, r.isAlive(m), mayTrail(s, m, r) else { return .done }; if now - a.began > 9 { r.souls[id]![.company] += 0.4; r.souls[id]![.safety] += 0.2; return .done }; return .going
        case "body.play": guard isAt(id, a.goal, 1.5, r) || now - a.began > 6 else { return .going }; if a.stage < 3 { a.stage += 1; a.goal = p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 5; head(id, a.goal, run: true, r); a.began = now; return .going }; muse(id, "played", r); r.souls[id]![.company] += a.who == nil ? 0.1 : 0.4; if let o = a.who, r.isAlive(o) { muse(o, "played", r); r.feel(id, for: o, 0.1); r.feel(o, for: id, 0.1); befriendIfClose(id, o, r) }; return .done
        case "body.kick": guard isAt(id, a.goal, a.stage == 1 ? 4 : 1.4, r) else { return .going }; guard stay(1.5) else { return .going }; if a.stage == 1 { r.batter(Ref(a.tile), 0.01, by: id) }; if r.dice.roll() < 0.15 { r.harm(id, 3, .crush) }; muse(id, "kicked", r); return .done
        case "body.throwhat": if a.stage == 0 { a.stage = 1; if let q = r.people.footing(near: p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 6) { r.afflict(id, "tantrum", for: 2); r.people.near(SIMD2(q.x, q.y), 1.5) { if $0.id != id { r.feel($0.id, for: id, -0.05) }; return true } } }; guard stay(2) else { return .going }; muse(id, "hat", r); return .done
        case "body.light": guard isAt(id, a.goal, 1.5, r) else { return .going }; guard stay(1) else { return .going }; r.land.edit(a.tile) { $0[.fire] = 0.6; $0.isTouched = true }; r.tell(Tiding(.burnt, nil, by: id, at: a.goal)); muse(id, "fire", r)
            // Whoever stood by knows who it was, and minds it most on their own ground.
            let ground = r.land.owner[a.tile]; var seen = 0
            r.people.near(p, 7) { if $0.id != id, !$0.isDead, let x = r.souls[$0.id], r.has($0.id, tag: .person), (x.statuses["asleep"] ?? 0) <= now { seen += 1; r.feel($0.id, for: id, ground != 0 && x[.village] == ground ? -0.4 : -0.25); muse($0.id, "sawfire", r) }; return true }
            if seen > 0, let v = r.groups[ground], v.kind == .village { r.record("\(r.say(id)) set something alight in \(v.name), and was seen doing it.", 0xE88A3A, at: a.goal, of: .being(id)) }
            return .done
        case "body.parade":
            // Invite bystanders at the start and at each turn, not every second
            // while marching past the same people or stuck behind a wall.
            let corner = simd_distance_squared(p, a.goal) < 1.44
            if a.stage == 0 || corner && now - a.began <= 12 {
                if a.stage == 0 { a.stage = 1; r.afflict(id, "singing", for: 14); r.afflict(id, "festive", for: 14) }
                r.people.near(p, 4) { b in
                    if b.id != id, !b.isDead, let x = r.souls[b.id], x.mood > 0, x.urge != "body.parade", !isBusy(b.id, x, r), r.has(b.id, tag: .person) { r.people.order(b.id, .follow(id)) }
                    return true
                }
            }
            guard now - a.began > 12 else { if corner { a.goal = p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 8; head(id, a.goal, r) }; return .going }; var n = 0; r.people.near(p, 5) { if r.has($0.id, tag: .person) { n += 1; muse($0.id, "paraded", r); r.souls[$0.id]?[.company] += 0.3 }; return n < 20 }; return .done
        case "body.stroll", "body.potter", "body.frolic": if isAt(id, a.goal, 0.9, r) || now - a.began > (u == "body.stroll" ? 20 : 8) { if u == "body.stroll" { muse(id, "strolled", r) } else if u == "body.frolic" { muse(id, "laughed", r) }; return .done }; return .going
        case "body.stand": guard stay(3) else { return .going }; if s[.company] < 0.1 { muse(id, "lonely", r) }; return .done
        default: return .failed } }

    // MARK: Between two
    private func name(_ id: BodyID, _ s: Soul) -> String { s.called }
    /// Whether somebody stands their ground against this one.
    func dares(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[id], s.isGrown, let me = r.people.being(id), let it = r.people.being(foe), !r.part(GiftsDomain.self).isTooHot(foe, for: id, r) else { return false }; if s.traits.contains("peaceful") || s.traits.contains("dove") { return false }; if s.traits.contains("coward") { return me.health > 0.95 && it.health < 0.2 }; if s.traits.contains("brave") { return me.health > 0.15 }
        let a = r.stats(id), b = r.stats(foe), mine = me.health * a[.health] * max(1, a[.damage]), its = it.health * b[.health] * max(1, b[.damage]); return me.health > 0.3 && (mine * (1 + a[.warfare] / 20) > its * 0.6 || together(id, foe, r)) }
    /// A telling blow. The scuffle itself is the attack order's; this adds skill, luck and light fingers.
    private func blow(_ id: BodyID, _ foe: BodyID, _ r: Realm) { let a = r.stats(id), b = r.stats(foe); guard r.dice.roll() < 0.85 * a[.accuracy] else { return }; let isCritical = r.dice.roll() < a[.critical]
        r.harm(foe, a[.damage] * 0.35 * (isCritical ? a[.criticalHit] : 1), .crush, by: id); if r.isAlive(foe) { r.souls[foe]![.safety] = min(r.souls[foe]![.safety], 0.6); more[foe, default: More()].foe = id; more[foe]!.foeUntil = r.time + 12 }; if a[.push] > 0.2, b[.mass] < 3, let p = r.place(id), let q = r.place(foe), p != q { let d = simd_normalize(q - p) * a[.push] * 2; r.people.launch(foe, SIMD3(d.x, d.y, 0.5)) }
        if r.isMade(id, "snatchers"), r.dice.roll() < 0.15, let i = r.souls[foe]?.items[.weapon], r.souls[id]?.items[.weapon] == nil, r.items[i]?.isClingy != true { r.give(i, to: id); r.renew(foe); r.tell(Tiding(.stole, foe, by: id, at: r.place(foe), subject: .item(i))) }; teach(id, .warfare, r) }
    // Retain the preference when a save is remapped to different body IDs.
    func preference(_ id: BodyID) -> UInt8 { more[id]?.preference ?? UInt8(Dice.hash(UInt64(id.index), 77) % 48) }
    private func likesOwn(_ id: BodyID) -> Bool { preference(id) % 12 == 0 }
    private func available(_ id: BodyID, _ s: Soul, _ r: Realm) -> Bool {
        s.lover == nil && s.isGrown && !s.isEgg && s.turnsBack == nil && s.statuses["mourning"] == nil &&
        preference(id) != 47 && !s.hushed.contains("body.court") && r.can(id, .feeling)
    }
    /// Work used to leave a person with no opportunity even to visit the fire.
    /// After work, take the evening off for company. Emergencies take priority.
    // A shared stock can predate a storehouse or survive its destruction. In
    // that case the village centre is the distribution point, not a free meal.
    func provisions(_ id: BodyID, _ s: Soul, _ m: inout More, _ r: Realm) {
        guard !r.driven.contains(id), s.statuses["burning"] == nil, s.statuses["stunned"] == nil,
              !s.hushed.contains("body.provisions"), r.laws["hand.run.towns"] != false else { return }
        let v = s[.village], towns = r.part(TownsDomain.self)
        if let helper = m.waitingFor {
            if more[helper]?.feeding == id, r.isAlive(helper), r.souls[helper]?.urge == "body.provisions" { return }
            m.waitingFor = nil
        }
        if s.urge == "body.provisions" || s.urge == "body.desperate" || s.urge == "body.scavenge" { return }
        if m.feeding == nil, m.ration == nil {
            guard let g = r.groups[v], g.ended == nil, towns.meal(for: id, s, v, r) != nil else {
                if s[.food] < 0.2, !s.hushed.contains("body.forage"), (s.rests["body.forage"] ?? 0) <= r.time,
                   s.urge != "body.forage", canRise(s) {
                    if s.statuses["asleep"] != nil { r.cure(id, "asleep"); towns.leave(id, r) }
                    r.souls[id]?.urge = "body.forage"; r.souls[id]?.task = "Looking for food"
                }
                return
            }
            let frail = !s.isGrown || s.statuses["sick"] != nil || s.statuses["poisoned"] != nil ||
                (r.people.being(id)?.health ?? 1) < 0.45 || r.years - s.born > Double(r.stats(id)[.lifespan]) * 0.8
            // Whoever lies there and cannot get up for it is fed like the sick.
            let lies = s[.food] < 0.15 && (s.statuses["asleep"] != nil || s.statuses["frozen"] != nil) && !canRise(s)
            if frail && s[.food] < 0.25 || lies {
                let helper = who(id, 14, r) { o, x in
                    guard x[.village] == v, x.isGrown, x[.food] >= 0.4, self.more[o]?.feeding == nil,
                          !x.hushed.contains("body.provisions"), !self.isBusy(o, x, r), r.has(o, tag: .person) else { return nil }
                    let kin = s.lover == o || Self.isKin(id, o, r)
                    guard kin || !x.traits.contains("greedy") else { return nil }
                    return (kin ? 10 : 0) + (x.traits.contains("kindhearted") ? 4 : 0) + (x.feelings[id] ?? 0)
                }
                if let helper {
                    more[helper, default: More()].feeding = id
                    towns.leave(helper, r); r.souls[helper]?.urge = "body.provisions"; r.souls[helper]?.task = "Taking soup to a neighbour"
                    m.waitingFor = helper
                    return
                }
            }
        }
        else if let other = m.feeding, more[other]?.waitingFor != id || !r.isAlive(other) { m.feeding = nil; return }
        guard s.urge != "towns.eat", canRise(s) else { return }
        if s.statuses["asleep"] != nil { r.cure(id, "asleep") }
        towns.leave(id, r)
        r.souls[id]?.urge = "body.provisions"; r.souls[id]?.task = "Fetching a meal"
    }
    /// An empty stomach wakes a sleeper who has had some rest. Lying asleep is an urge of the most pressing kind, but nothing that food has to wait for.
    private func canRise(_ s: Soul) -> Bool { s.statuses["asleep"] != nil ? s[.food] < 0.15 && s[.sleep] > 0.1 && s.statuses["frozen"] == nil : Lore.urge[s.urge]?.layer != .now }
    private func fetch(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ a: inout BodyMind.Act, _ r: Realm) -> Pursuit {
        let towns = r.part(TownsDomain.self), v = s[.village]
        let target = more[id]?.feeding ?? id
        guard r.laws["hand.run.towns"] != false, r.isLaw("body.hunger") else { return .failed }
        guard let x = r.souls[target], r.isAlive(target), x[.food] < 0.5, x[.village] == v, let q = r.place(target) else { more[id]?.feeding = nil; return .failed }
        if more[id]?.ration == nil {
            guard let village = r.groups[v], village.ended == nil else { more[id]?.feeding = nil; return .failed }
            if a.stage == 0 {
                let stores = (towns.towns[v]?.builds ?? []).filter { ref in
                    guard let h = r.structures[ref], h.fire == 0, towns.works(ref, r) else { return false }
                    return h.kind == "store" || h.kind == "hall" || h.kind == "fire" || h.kind == "market" || h.kind == "bakery"
                }
                a.goal = towns.nearest(stores, p, r).map { towns.door($0, r) } ?? village.middle; a.stage = 1
            }
            guard towns.walk(id, a.goal, within: 1.2, run: x[.food] < 0.2, r) else { return .going }
            guard let g = towns.meal(for: target, x, v, r), r.take(g, 1, from: v) else { more[id]?.feeding = nil; return .failed }; more[id, default: More()].ration = g
        }
        guard target == id || towns.walk(id, q, within: 1.6, run: true, r) else { return .going }
        guard let food = more[id]?.ration else { return .failed }
        more[id]?.ration = nil; more[id]?.feeding = nil
        if target != id {
            more[target]?.waitingFor = nil; r.tell(Tiding(.gave, target, by: id, at: q, word: food.rawValue))
            r.cheer(target, 0.1, "Someone brought me supper.")
            if x[.food] < 0.15, r.can(target, .memory) { r.feel(target, for: id, 0.2); r.remember(target, "Was fed by \(r.say(id)) in the hungry year", about: id, at: q, weight: 0.85) }
        }
        if x.statuses["poisoned"] != nil, r.take(.herbs, 1, from: v) { r.cure(target, "poisoned"); r.cheer(target, 0.05, "The bitter leaves helped.") }
        eat(target, food, r); return .done
    }
    func socialCall(_ id: BodyID, _ s: Soul, _ m: More, _ r: Realm) {
        let angry = s.statuses["angry"] != nil && s.feelings.values.contains { $0 < -0.6 }
        let season = Realm.year / 4, phase = r.time + Double(id.index % 15)
        guard angry || Int(phase / season) != Int((phase - beat) / season),
              !r.driven.contains(id), !isBusy(id, s, r), s.urge != "body.court", s.urge != "body.mate", s.urge != "body.fight",
              s[.food] > 0.35, s[.sleep] > 0.25, s[.safety] > 0.5, s[.warmth] > 0.25 else { return }
        let urge: String
        if angry { urge = "body.fight" }
        else if let o = s.lover {
            guard let x = r.souls[o], let mother = bearer(id, s, o, x, r), mother == id, mayBear(id, r), !isBusy(o, x, r) else { return }
            urge = "body.mate"
        } else {
            guard let since = m.singleSince, r.time - since >= season, available(id, s, r) else { return }
            urge = "body.court"
        }
        guard (s.rests[urge] ?? 0) <= r.time, !s.hushed.contains(urge), (r.build(id)?.urges[urge] ?? 0) > 0 else { return }
        // Only what really begins takes the place of what it was doing.
        let x = act(urge, id, r)
        guard r.souls[id] != nil else { return }
        guard x == .going else { r.souls[id]!.rests[urge] = r.time + Double(Lore.urge[urge]?.rest ?? 20); acts[id]?.isOut = true; return }
        r.note("urge." + urge)
        if !s.urge.isEmpty { r.souls[id]!.nearly = Array(([s.urge] + s.nearly.filter { $0 != s.urge && $0 != urge }).prefix(3)) }
        r.souls[id]!.urge = urge; r.souls[id]!.task = Lore.urge[urge]?.name ?? urge
    }
    /// A friend or parent can introduce somebody outside the immediate crowd.
    /// If the village has no match, walk to the next village rather than pairing at a distance.
    private func court(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ sight: Int, _ a: inout BodyMind.Act, _ r: Realm) -> Bool {
        guard available(id, s, r) else { return false }
        func suitable(_ o: BodyID, _ x: Soul) -> Bool {
            o != id && x.species == s.species && available(o, x, r) && r.isAlive(o) && !isBusy(o, x, r) &&
            !Self.isKin(id, o, r) && suits(id, s, o, x, r) && (s.feelings[o] ?? 0) > -0.4 && (x.feelings[id] ?? 0) > -0.4 && !r.isAtWar(s[.kingdom], x[.kingdom])
        }
        var choices = 0
        let near = who(id, Float(sight) + 4, r) { o, x in
            guard suitable(o, x) else { return nil }; choices += 1
            return charm(id, o, r) + (s.friend == o ? 0.2 : 0)
        }
        func visit(_ o: BodyID) -> Bool {
            guard let q = r.place(o), simd_distance_squared(p, q) < 60 * 60 else { return false }
            a.who = o; a.goal = q; a.stage = choices <= 1 ? -1 : 0
            head(id, q, run: simd_distance_squared(p, q) > 144, r); return true
        }
        if let near { return visit(near) }
        for kin in [s.friend, s.mother, s.father] {
            guard let kin, r.isAlive(kin), let k = r.souls[kin] else { continue }
            for o in k.feelings.keys.sorted() where (k.feelings[o] ?? 0) > 0 {
                if let x = r.souls[o], suitable(o, x), visit(o) { r.cheer(id, 0, "\(r.say(kin)) knows somebody I ought to meet."); return true }
            }
        }
        let v = s[.village], towns = r.part(TownsDomain.self)
        if let folk = r.members[v], !folk.isEmpty {
            let first = (Int(id.index) + Int(r.time / Realm.month)) % folk.count
            for j in 0..<min(12, folk.count) {
                let o = folk[(first + j) % folk.count]
                if let x = r.souls[o], suitable(o, x), visit(o) { return true }
            }
        }
        if let traveller = who(id, 50, r, { o, x in
            guard x[.village] != 0, x[.village] != v, suitable(o, x) else { return nil }
            return charm(id, o, r) - r.far(id, o) / 50
        }), visit(traveller) { r.cheer(id, 0, "I hear they dance in the next village."); return true }
        guard let town = towns.towns[v], !town.isAlarmed, let fire = towns.find("fire", town, near: p, r), r.structures[fire]?.fire == 0 else { return false }
        a.goal = towns.door(fire, r); head(id, a.goal, r); return true
    }
    private func shareHome(_ id: BodyID, _ o: BodyID, _ r: Realm) {
        guard let s = r.souls[id], let x = r.souls[o], s[.village] != x[.village], !r.isAtWar(s[.kingdom], x[.kingdom]) else { return }
        // Where a bed is free, if anywhere. A camp without beds has none to refuse: the two lie down by the same fire.
        for needsBed in [true, false] { for (visitor, host) in [(id, o), (o, id)] {
            guard let a = r.souls[visitor], let b = r.souls[host], a.office.isEmpty, a[.army] == 0,
                  let village = r.groups[b[.village]], village.ended == nil, needsBed ? (village.numbers["room"] ?? 0) > 0 : village.numbers["famine"] == nil else { continue }
            r.part(TownsDomain.self).leave(visitor, r)
            if a.home != 0 { r.structures[a.home]?.residents.removeAll { $0 == visitor }; r.souls[visitor]?.home = 0 }
            r.souls[visitor]?.job = ""; r.join(visitor, .village, village.id)
            r.record("\(r.say(visitor)) moved to \(village.name) to live with \(r.say(host)).", at: r.place(visitor), of: .being(visitor), as: .own, also: village.id); return
        } }
    }
    /// Whether the two would look at each other at all.
    func suits(_ a: BodyID, _ s: Soul, _ b: BodyID, _ x: Soul, _ r: Realm) -> Bool { if s.sex == .none || x.sex == .none || r.isMade(a, "anytwo") { return true }; return s.sex == x.sex ? likesOwn(a) && likesOwn(b) : !likesOwn(a) && !likesOwn(b) }
    /// What a thinks of b as a match.
    private func charm(_ a: BodyID, _ b: BodyID, _ r: Realm) -> Float { guard let s = r.souls[a], let x = r.souls[b] else { return -1 }; let coats = r.groups[s[.make]]?.traits.contains { $0.hasPrefix("coat") && r.groups[x[.make]]?.traits.contains($0) == true } == true
        return 0.2 + r.regard(a, b) + r.stats(b)[.charm] * 0.03 + likeness(s, x) + (coats ? 0.1 : 0) - Float(abs(s.born - x.born)) * 0.012 - (more[b]?.dirt ?? 0) * 0.2 }
    private func likeness(_ s: Soul, _ x: Soul) -> Float { var n = 0; for t in s.traits { if x.traits.contains(t) { n += 5 } else if let e = Lore.find(.trait, t), !x.traits.isDisjoint(with: e.against) { n -= 7 } }; if s.favouriteFood != nil, s.favouriteFood == x.favouriteFood { n += 5 }; return Float(max(-30, min(30, n))) / 100 }
    /// Which of two would carry the child, if they can have one.
    private func bearer(_ a: BodyID, _ s: Soul, _ b: BodyID, _ x: Soul, _ r: Realm) -> BodyID? { let make = r.groups[s[.make]]?.traits ?? []; if make.contains("anytwo") { return s.children <= x.children ? a : b }; guard make.contains("pairs"), s.sex != x.sex else { return nil }; return s.sex == .female ? a : b }
    func pair(_ a: BodyID, _ b: BodyID, _ r: Realm) { for (x, y) in [(a, b), (b, a)] { if let old = r.souls[x]?.lover, old != y { part(x, old, r) }; let f = max(0.8, r.souls[x]?.feelings[y] ?? 0); r.souls[x]?.lover = y; r.souls[x]?.feelings[y] = f; r.afflict(x, "inlove", for: 60); muse(x, "love", r)
            more[x, default: More()].wed = r.years; if r.has(x, tag: .person), r.can(x, .memory) { r.remember(x, "Married \(r.say(y))", about: y, at: r.place(x), weight: 0.85) } }; r.tell(Tiding(.fellInLove, a, by: b, at: r.place(a))) }
    func part(_ a: BodyID, _ b: BodyID, _ r: Realm) { for (x, y) in [(a, b), (b, a)] where r.souls[x]?.lover == y { more[x]?.wed = nil; r.souls[x]!.lover = nil; r.cure(x, "inlove"); muse(x, "parted", r) } }
    func befriendIfClose(_ a: BodyID, _ b: BodyID, _ r: Realm) { guard let s = r.souls[a], let x = r.souls[b], s.friend == nil, x.friend == nil, s.lover != b, (s.feelings[b] ?? 0) > 0.55, (x.feelings[a] ?? 0) > 0.55, !Self.isKin(a, b, r) else { return }; friends(a, b, r) }
    func friends(_ a: BodyID, _ b: BodyID, _ r: Realm) { for (x, y) in [(a, b), (b, a)] { if let old = r.souls[x]?.friend, old != y, r.souls[old]?.friend == x { r.souls[old]!.friend = nil }; let f = max(0.7, r.souls[x]?.feelings[y] ?? 0); r.souls[x]?.friend = y; r.souls[x]?.feelings[y] = f; muse(x, "friend", r) }; r.tell(Tiding(.befriended, a, by: b, at: r.place(a))) }

    /// A chat: it goes well or it does not, passes on what one thinks of others, and now and then something is learned.
    private func talk(_ a: BodyID, _ s: Soul, _ b: BodyID, _ x: Soul, _ r: Realm) { let luck = likeness(s, x) + (r.stats(a)[.charm] + r.stats(b)[.diplomacy]) * 0.012 + (s.mood + x.mood) * 0.08 + (s[.culture] != 0 && s[.culture] == x[.culture] ? 0.06 : 0) + r.regard(b, a) * 0.1 + r.dice.roll() * 0.5 - 0.17
        let isGood = luck > 0, d: Float = isGood ? 0.05 + luck * 0.15 : -0.05 + luck * 0.2; r.feel(a, for: b, d); r.feel(b, for: a, d); for y in [a, b] { r.souls[y]![.company] += 0.5; muse(y, isGood ? "chat" : "badchat", r); r.afflict(y, "talking", for: 2) }
        // Gossip: the strongest opinion about somebody else finds a second home.
        if isGood, r.can(a, .memory), let g = s.feelings.filter({ $0.key != b && abs($0.value) > 0.4 && r.souls[$0.key] != nil }).max(by: { (abs($0.value), $1.key) < (abs($1.value), $0.key) }), r.dice.roll() < 0.4 { r.feel(b, for: g.key, g.value * 0.2); muse(b, "gossip", r) }
        if r.dice.roll() < 0.2, let i = (0..<4).max(by: { s.skills[$0] - x.skills[$0] < s.skills[$1] - x.skills[$1] }), s.skills[i] > x.skills[i] { teach(b, Self.skills[i], r) } else if r.dice.roll() < 0.08 { teach(a, .diplomacy, r) }
        for (x, y) in [(a, b), (b, a)] { r.retell(x, y); confide(x, y, r) }
        r.tell(Tiding(.talked, b, by: a, at: r.place(a))); befriendIfClose(a, b, r) }
    /// Now and then somebody tells what weighs most on them. The listener keeps it, and half takes sides. Nobody passes it on as if it were their own.
    private func confide(_ a: BodyID, _ b: BodyID, _ r: Realm) {
        guard r.can(a, .memory), r.can(a, .speech), r.can(b, .memory), r.dice.roll() < 0.35,
              let m = r.souls[a]?.memories.filter({ $0.what != nil && !$0.isYours && $0.weight >= 0.6 && $0.other != b }).max(by: { $0.weight < $1.weight }), let what = m.what else { return }
        let text = "\(r.say(a).capitalizedFirst) \(what.prefix(1).lowercased())\(what.dropFirst())"
        guard r.souls[b]?.memories.contains(where: { $0.what == text }) == false else { return }
        r.remember(b, text, about: m.other ?? a, at: m.at, weight: Double(min(0.5, m.weight * 0.5)))
        guard let o = m.other, r.isAlive(o) else { return }
        if what.hasPrefix("Was saved by") || what.hasPrefix("Was fed by") { r.feel(b, for: o, 0.1) } else if what == Self.close { r.feel(b, for: o, -0.1) }
    }
}
private extension Realm { func eat(_ id: BodyID, _ g: Good, _ d: BodyDomain) { d.eat(id, g, self) } }
extension BodyID { static func < (a: BodyID, b: BodyID) -> Bool { (a.index, a.generation) < (b.index, b.generation) } }
