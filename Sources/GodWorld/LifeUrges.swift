import simd
import VoxelEngine
import WorldSim

extension LifeDomain {
    public static let laws: [Law] = [
        Law("life.arrivals", "Wild things", "Wild things wander in", "Kinds with no pair left get newcomers from beyond the edge", true),
        Law("life.births", "Wild things", "Wild things multiply", "Off: no litters, no clutches, no buds", true),
        Law("life.peace", "Wild things", "Beasts keep the peace", "They hunt to eat, and leave people alone", false),
        Law("life.herds", "Wild things", "Herds", "Off: every sheep for itself", true),
        Law("life.uplift", "Strange things", "The cabinet hums", "Humming cabinets change whoever stands close", true),
        Law("life.giants", "Strange things", "Giants come by themselves", "Heat, moss, deep water and yellow rooms each call somebody", true),
        Law("life.plague", "Wild things", "Rats bring fevers", "Where many rats gather, one of them is unwell", false)]
    private static func own(_ id: String, _ name: String, _ why: String, _ layer: Urge.Layer, _ weight: Float = 1, rest: Float = 5, _ ifs: Rule.If...) -> Urge { Urge("life." + id, name, why, layer, weight: weight, rest: rest, common: false, if: ifs) }
    public static let urges: [Urge] = [
        own("wander", "Strolling", "Nothing in particular, over there.", .idle, 1, rest: 3),
        own("follow", "Keeping up", "Everybody I know is over there.", .idle, 4, rest: 3),
        own("home", "Heading home", "This is not my kind of ground.", .idle, 2, rest: 25, .not(.kept)),
        own("flee", "Running", "Teeth. Those were teeth.", .now, 3, rest: 0, .need(.safety, below: 0.45)),
        own("shun", "Getting off this", "The floor disagrees with me.", .now, 8, rest: 6, .need(.safety, below: 0.25)),
        own("rest", "Licking its wounds", "Nobody look at this leg.", .wish, 4, rest: 10, .healthBelow(0.7), .not(.need(.safety, below: 0.6)), .not(.need(.food, below: 0.45))),
        own("warm", "Looking for somewhere warmer", "I have lost touch with my ears.", .pressing, 2, rest: 5, .need(.warmth, below: 0.45)),
        own("shelter", "Getting out of the rain", "I go out when I get wet. Out out.", .pressing, 6, rest: 0, .rain, .not(.need(.food, below: 0.25))),
        own("burrow", "Hiding", "Not in at the moment.", .now, 4, rest: 8, .need(.safety, below: 0.45)),
        own("gasp", "Flapping", "Where did the water go?", .now, 9, rest: 0, .need(.safety, below: 0.3)),
        own("defend", "Hitting back", "It started it.", .now, 2, rest: 1, .status("angry")),
        own("mad", "Raging", "All of you.", .now, 5, rest: 0, .status("mad")),
        Urge("life.lured", "Following the hum", "It knows my name.", .pressing, weight: 8, rest: 1, if: [.status("lured")]),
        own("hunt", "Hunting", "Something smaller smells good.", .daily, 3, rest: 6, .need(.food, below: 0.5)),
        own("graze", "Grazing", "One more mouthful.", .daily, 3, rest: 2, .need(.food, below: 0.8)),
        own("fish", "Fishing", "Very still. Very, very still.", .daily, 1.5, rest: 6, .need(.food, below: 0.6)),
        own("scavenge", "Scavenging", "Nobody was using it.", .daily, 3, rest: 5, .need(.food, below: 0.7)),
        own("sip", "Visiting flowers", "This one, then that one, then home.", .daily, 2, rest: 1),
        own("charge", "Charging", "Just a sip of the mains.", .pressing, 3, rest: 5, .need(.current, below: 0.7)),
        own("dream", "Sipping dreams", "They were not using that one.", .daily, 3, rest: 8, .need(.food, below: 0.8)),
        own("honey", "Raiding a hive", "Worth the stings.", .daily, 2, rest: 40, .need(.food, below: 0.7)),
        own("steal", "Borrowing", "It was just lying there, in your pocket.", .wish, 1, rest: 45, .chance(0.1)),
        own("feud", "Picking a fight", "That one. Again.", .wish, 1, rest: 9, .chance(0.3)),
        own("raid", "Raiding", "They have something of mine. Or will have had.", .wish, 1, rest: 25, .chance(0.15)),
        own("kindle", "Looking for something dry", "That wood has never been properly warm.", .daily, 2, rest: 20, .need(.food, below: 0.7)),
        own("guard", "Keeping watch", "Nothing gets past this door.", .pressing, 1, rest: 3),
        own("mate", "Courting", "You have lovely ears.", .wish, 1.5, rest: 20, .not(.need(.food, below: 0.55)), .chance(0.4)),
        own("visit", "Visiting", "To see whether you are still nice.", .idle, 1, rest: 30),
        own("dig", "Digging", "It is down here somewhere.", .idle, 0.7, rest: 20),
        own("sow", "Dropping seeds", "This wants a plant.", .idle, 0.7, rest: 25),
        own("heal", "Mending somebody", "Hold still.", .wish, 2, rest: 3, .chance(0.6)),
        own("clean", "Cleaning up", "Who left this here?", .daily, 1, rest: 4),
        own("douse", "Putting it out", "That should not glow.", .pressing, 1, rest: 3),
        own("gnaw", "Gnawing", "Structural, but tasty.", .wish, 1, rest: 15, .chance(0.3)),
        own("nest", "Guarding the nest", "Mother is a building, and she is watching.", .pressing, 1, rest: 6),
        own("assemble", "Building itself", "One of me is not redundant enough.", .wish, 1, rest: 30, .not(.need(.food, below: 0.85))),
        own("ambush", "Lying in wait", "I am a log.", .idle, 1.5, rest: 12),
        own("roost", "Roosting", "Wake me when it is dark.", .pressing, 1, rest: 1, .not(.night), .not(.need(.food, below: 0.3))),
        own("dayrest", "Waiting for dark", "Closed until sundown.", .pressing, 1, rest: 1, .not(.night)),
        own("wintersleep", "Sleeping through it", "Tell me when it is spring.", .pressing, 2, rest: 1, .age(.deepFreeze), .not(.need(.food, below: 0.25))),
        own("summersleep", "Sleeping it off", "Too bright. Later.", .pressing, 2, rest: 5, .age(.longNoon), .not(.night)),
        own("insult", "Being rude", "I have prepared remarks.", .wish, 1, rest: 6),
        own("haunt", "Going to work", "I still have the keys.", .idle, 3, rest: 15),
        own("wail", "Wailing", "Somebody here is nearly due.", .wish, 1, rest: 12),
        own("tend", "Looking after the wounded", "It sang about them. It has been wrong before.", .pressing, 4, rest: 5),
        own("brew", "Trying a potion", "For science. My science.", .wish, 1, rest: 18, .chance(0.3)),
        own("lure", "Singing", "Come closer. Closer.", .wish, 1, rest: 10, .chance(0.4)),
        own("deliver", "Delivering", "Sign here.", .wish, 1, rest: 25, .chance(0.3)),
        own("root", "Putting down roots", "Yes. Here.", .wish, 1, rest: 60, .chance(0.05), .not(.ground(.char, above: 0.1))),
        own("pattern", "Drawing itself", "Two, three, survive.", .wish, 1, rest: Float(Realm.month), .not(.night), .not(.need(.sleep, below: 0.4)), .not(.need(.current, below: 0.4))),
        own("stride", "Going about its size", "Mind your heads.", .idle, 5, rest: 0),
        own("heel", "Staying close", "Wherever you go, I was going there.", .pressing, 2, rest: 3, .kept),
        own("flock", "Going with the herd", "Where the others are, and the one with the stick.", .pressing, 2, rest: 3, .kept),
        own("bark", "Barking", "Somebody. Somebody! SOMEBODY!", .now, 6, rest: 30, .kept, .status("onguard")),
        own("roundup", "Rounding them up", "Thirteen, fourteen. One of you is missing.", .wish, 2, rest: 6, .kept, .not(.night), .not(.need(.food, below: 0.3))),
        own("rustle", "Leading one away", "It followed me. I only held the rope.", .wish, 1, rest: 60, .chance(0.1))]

    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { guard let p = r.place(id), let s = r.souls[id], let c = Creature.of[s.species] else { return .failed }
        let v = Life(id: id, p: p, s: s, c: c, urge: urge)
        switch urge { case "life.heel": return heel(v, r); case "life.flock": return flock(v, r); case "life.bark": return bark(v, r); case "life.roundup": return roundUp(v, r); case "life.rustle": return rustle(v, r)
        case "life.wander": return wander(v, r); case "life.follow": return follow(v, r); case "life.home": return homeward(v, r)
        case "life.flee": return flee(v, r); case "life.shun": return shun(v, r); case "life.rest": return den(v, r, for: 12, isHidden: false); case "life.warm": return warm(v, r); case "life.shelter": return shelter(v, r); case "life.burrow": return burrow(v, r); case "life.gasp": return gasp(v, r); case "life.defend": return defend(v, r)
        case "life.mad": guard r.has(status: "mad", id) else { return finish(id) }; return quarrel(v, r, sight: 8) { _, _ in 1 }
        case "life.lured": return lured(v, r)
        case "life.hunt": return hunt(v, r); case "life.graze": return graze(v, r); case "life.fish": return fish(v, r); case "life.scavenge": return scavenge(v, r); case "life.sip": return sip(v, r); case "life.charge": return charge(v, r); case "life.dream": return dream(v, r); case "life.honey": return honey(v, r)
        case "life.steal": return steal(v, r); case "life.feud": return feud(v, r, 9); case "life.raid": return raid(v, r); case "life.kindle": return kindle(v, r)
        case "life.guard": return quarrel(v, r, sight: 13) { [self] x, _ in r.has(x, tag: .monster) ? -liking(id, x, r) - 0.4 : 0 }
        case "life.mate": return mate(v, r); case "life.visit": return visit(v, r); case "life.dig": return dig(v, r); case "life.sow": return sow(v, r); case "life.heal": return heal(v, r)
        case "life.clean": return tend(v, r, 8, { max($0[.blood], $0[.taint], $0[.char]) }) { $0.blood = 0; $0.taint = 0; $0.char = 0 }
        case "life.douse": return tend(v, r, 9, { $0[.fire] }) { $0.fire = 0; if $0.water < 40 { $0.water = 40 } }
        case "life.gnaw": return gnaw(v, r); case "life.nest": return nest(v, r); case "life.assemble": return assemble(v, r); case "life.ambush": return ambush(v, r)
        case "life.wintersleep": return den(v, r, for: 20, isHidden: true); case "life.roost", "life.summersleep": return rest(v, r, isDeep: true); case "life.dayrest": return rest(v, r, isDeep: false)
        case "life.insult": return pester(v, r); case "life.haunt": return haunt(v, r); case "life.wail": return wail(v, r); case "life.tend": return bandage(v, r); case "life.brew": return brew(v, r); case "life.lure": return lure(v, r)
        case "life.deliver": return deliver(v, r); case "life.root": return root(v, r); case "life.pattern": return pattern(v, r); case "life.stride": return c.e.urges[urge] == 1 ? .going : .done
        default: return .failed } }
    /// Somebody following an urge.
    struct Life { let id: BodyID, p: SIMD2<Float>, s: Soul, c: Creature, urge: UrgeID }
}
