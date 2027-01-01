import Foundation
import VoxelEngine
import WorldSim

// The words of ruin: powers, laws, and what everything does to whoever is near. Numbers of blasts stand in `Bomb`, of nests in `NestKind`, of the schedule in `Calamity`.

extension RuinDomain {
    public static let laws: [Law] = [
        Law("ruin.natural", "Disasters", "Natural disasters", "Quakes, storms, heat and falling rocks come by themselves.", true),
        Law("ruin.other", "Disasters", "Other disasters", "So do visitors, nests and strange ideas.", true),
        Law("ruin.rats", "Disasters", "Rat king", "Enough rats in one place elect somebody.", true),
        Law("ruin.mercy", "Ruin", "Unbreakable ground", "No blast, fire, nest or disaster changes the land. The people on it are another matter.", false),
        Law("ruin.creep", "Ruin", "Creep stays for good", "Ground that a nest took never heals by itself.", false)]

    private static func pic(_ s: String) -> [String] { s.split(separator: "/").map(String.init) }
    private static func p(_ id: String, _ group: String, _ name: String, _ hint: String, _ use: Power.Use, _ icon: String) -> Power { Power("ruin." + id, .ruin, group, name, hint, use, icon: pic(icon)) }
    public static let powers: [Power] = [
        p("popper", "Bombs", "Popper", "A small bang, for getting somebody's attention.", .brush, ".....y../....o.../...G..../..GGG.../.GwGGG../.GGGGG../..GGG.../........"),
        p("thumper", "Bombs", "Bomb", "Leaves a hole and a silence.", .brush, "..k..k../..kkkk../...kk.../..kkkk../.kkgkkk./.kkkkkk./..kkkk../...kk..."),
        p("hermit", "Bombs", "Hermit bomb", "Breaks into pieces that walk off, and some of the pieces are bombs.", .brush, "......../..r..r../...rr.../..rkkr../.rrkkrr./r.rkkr.r/..r..r../.r....r."),
        p("shower", "Bombs", "Solder shower", "Hurts nobody. Lights everything.", .brush, "......../.o.y..o./..o..y../y..o..o./.o.yy.../..oyyo../.oyyyyo./.rooooor"),
        p("eraser", "Bombs", "Eraser", "Leaves a clean square where a place used to be.", .click, "......../.mmmmm../.mmmmmm./.wwwwwm./.wwwwww./..wwwww./......../w.w.w.w."),
        p("button", "Bombs", "Big red button", "It says do not press. It has always said that.", .click, "......../..rrrr../.rrwrrr./.rrrrrr./.RRRRRR./gggggggg/yGyGyGyG/gggggggg"),
        p("bigbutton", "Bombs", "Bigger red button", "Somebody asked whether there was a bigger one.", .click, ".rrrrrr./rrwwrrrr/rwwrrrrr/rrrrrrrr/RRRRRRRR/.RRRRRR./yGyGyGyG/GyGyGyGy"),
        p("parcel", "Lying in wait", "Parcel bomb", "Goes off by fire, by blast, and by curiosity.", .brush, "......../.nnrnnn./.nnrnnn./.rrrrrr./.nnrnnn./.nnrnnn./.NNRNNN./........"),
        p("clock", "Lying in wait", "Clock bomb", "Half a minute, and it is never late.", .brush, "..GGGG../.GwwwwG./GwwkwwwG/GwwkwwwG/GwwkkkwG/GwwwwwwG/.GwwwwG./..GGGG.."),
        p("squeaker", "Lying in wait", "Mine", "One squeak. Then the other noise.", .brush, "......../...rr.../..GGGG../.GgggGG./GGGGGGGG/kGGGGGGk/.kkkkkk./........"),
        p("bath", "Lying in wait", "Bath bomb", "Harmless until somebody adds water.", .brush, "...c..../..ccc.../..ccc.../.cbbbc../cbwbbbc./cbbbbbc./.cbbbc../..ccc..."),
        p("wick", "Lying in wait", "Fuse", "Fire walks along it and does not look back.", .brush, "......yo/.....yo./...nn.../..n...../..nnn.../.....n../..nnn.../nn......"),
        p("rockets", "Lying in wait", "Festival rockets", "Go up in colours. Nobody has to be brave.", .brush, "...y..../..yry.../...y..m./.b....mw/bwb.r..m/.b.rrr../...www../....n..."),
        p("quake", "Weather and earth", "Earthquake", "The land turns over in its sleep.", .click, "eeeekeee/eeekkeee/eeekeeee/nnnkknnn/nnnnkknn/NNNNkNNN/NNNkkNNN/NNNkNNNN"),
        p("whirl", "Weather and earth", "Tornado", "Borrows things. Returns them elsewhere.", .click, "gggggggg/.gwwggg./..gggg../..wggg../...gg.../...gw.../....g.../....g..."),
        p("meteor", "Weather and earth", "Meteor", "A rock with good metal in it, delivered in a hurry.", .click, "y......./oy....../.oyo..../..oyo.../...ooRR./...oRNNR/....RNNR/.....RR."),
        p("heatwave", "Weather and earth", "Heatwave", "All fans at full speed, and it does not help.", .click, "...yy.../.y.yy.y./..yyyy../yyyooyyy/yyyooyyy/..yyyy../.y.yy.y./...yy..."),
        p("tangle", "Nests", "Tangle", "A knot of warm cable that wants company.", .click, ".rr..rr./r..rr..r/.rRrrR../..rRRr.r/.rrRRrr./r..rr..r/.rr..rr./r......r"),
        p("slumber", "Nests", "Slumber Moss", "A soft heap with opinions about bedtime.", .click, "......../..ll..../.leel.p./.eeeele./leewkeel/eeekkeee/EeeeeeeE/.EEEEEE."),
        p("gourd", "Nests", "Great Gourd", "Was a windmill, or would have been.", .click, "....e.../...ee.../.ooeeoo./ooRooRoo/oykooyko/ooRooRoo/oRkkkkRo/.oooooo."),
        p("foundry", "Nests", "Foundry That Won't Stop", "Offers everybody a job. Everybody.", .click, "g..g..../g..g..../g..g..../GGGGGGGG/GyGyGyGG/GGGGGGGG/GooGGooG/nnnnnnnn"),
        p("bitrot", "Nests", "Bitrot", "Eats the land square by square and leaves nothing, neatly.", .brush, "eeee.kee/eek..kke/ek.kk..e/k..k.kk./.kk...k./e.k.kk.k/ee..k..e/eeek.eee"),
        p("backup", "Nests", "Backup stone", "The land round it remembers how it was.", .click, "...ww.../..wccw../..wccw../..wwww../..wccw../..wwww../.gggggg./GGGGGGGG"),
        p("egg", "Cannot resist", "The Egg", "Always just about to hatch.", .click, "...yy.../..yyyy../.yywyyy./.ywyyyy./yyyyyyyy/yyyyyyoy/.yyyyoy./..yyyy.."),
        p("harp", "Cannot resist", "The Harp", "It knows your name.", .click, "yyyyyy../y.w.w.y./y.w.w.y./y.w.wy../y.w.y.../y.wy..../yyy...../yyyyy..."),
        p("mould", "Cannot resist", "The Mould", "Gives excellent advice.", .click, "......../..pp..../.pmpp.l./.pppplll/lp.pp.l./.llpppp./pplppmpp/PPPPPPPP"),
        p("screen", "Cannot resist", "The Screen", "One more minute.", .click, "GGGGGGGG/GccccccG/GcwcwccG/GccccccG/GcwwwccG/GccccccG/GGGGGGGG/..gggg.."),
        p("gust", "Toys", "Gust", "Hold to breathe in, let go to breathe out.", .hold, "..www.../.....w../wwwww.w./......w./wwwwwww./......../.wwwww../......w."),
        p("marble", "Toys", "Marble", "From some larger desk. Pull back and let go.", .sling, "..cccc../.cwbbbc./cwbbpbbc/cbbppbbc/cbpppbbc/cbbbbbbc/.cbbbbc./..cccc.."),
        p("glass", "Toys", "Magnifying glass", "Hold it still over something. The sun does the rest.", .hold, "..GGG.../.GcccG../GcwcccG./GccccyG./GcccyyG./.GcccG../..GGGnn./......nn"),
        Power("ruin.sleigh", .gifts, "Toys", "Delivery sleigh", "Drops coins, sweets and cloth. About one parcel in three explodes.", .click, icon: pic("......r./r....rr./rr..rrr./rrrrrrr./rwrwrwr./.rrrrr../y.y..y.y/.yyyyyy.")),
        p("wake", "Toys", "Wake it up", "Trees and houses that would rather walk.", .click, "...ee.../..eeee../.eekeke./.eeeeee./..eeee../...nn.../..nnnn../.n....n."),
        p("fate", "Disasters", "Whatever comes", "Lets the world choose.", .instant, "wwwwwwww/wkwwwwkw/wwwwwwww/wwwkkwww/wwwkkwww/wwwwwwww/wkwwwwkw/wwwwwwww"),
        p("bandits", "Disasters", "Ash bandits", "They came through the smog and would like your things.", .click, "..kkkk../.kkkkkk./.kwkkwk./.rrrrrr./.rrrrrr./..rrrr../...rr.../........"),
        p("dragon", "Disasters", "Dragon from afar", "It was asleep. It is not now.", .click, "e......./ee..rr../eeerrrr./.erryrrr/..rrrrr./.rrr.r../rr...o../r...oyo."),
        p("hexer", "Disasters", "Wild mage", "Left the academy by the window.", .click, "....p.../...pp.../..pppp../..pyyp../pppppppp/..kssk../..ssss../...ss..."),
        p("interns", "Disasters", "Interns", "They were in the mine all along.", .click, "..nnnn../.nssssn./.sksks../.ssssss./..bbbb../.bbwwbb./.bbbbbb./..b..b.."),
        p("frost", "Disasters", "Cold visitors", "They bring the weather with them.", .click, "...c..../.c.c.c../..ccc.../ccccccc./..ccc.../.c.c.c../...c..../........"),
        p("madthoughts", "Disasters", "Mad thoughts", "A few people in one village have the same idea at the same time.", .click, ".yyyyy../y.....y./y.yyy.y./y.y.y.y./y.y...y./y..yyyy./.y....../..yyyyyy"),
        p("necromancer", "Disasters", "Necromancer", "Comes with colleagues.", .click, "..wwww../.wwwwww./.wkwwkw./.wwwwww./..wkkw../..w.w.../.PPPPPP./PPPPPPPP"),
        p("snowmen", "Disasters", "Sudden snowmen", "Nobody built them.", .click, "...kk.../..kkkk../...ww.../..wkow../...ww.../..wkww../.wwkwww./..wwww.."),
        p("saucers", "Disasters", "Saucers", "A survey, they say.", .click, "......../...cc.../..cwcc../.gggggg./gygygygg/.GGGGGG./...ll.../..llll.."),
        p("embers", "Disasters", "Emberlings", "The heat has got legs.", .click, ".r....r./.rr..rr./..rrrr../.ryrryr./.rrrrrr./..ryyr../...rr.../..r..r.."),
        p("ratking", "Disasters", "Rat king", "Several rats, one crown.", .click, "y.y.y.../yyyyy.../.ggg..../gkgkg..m/ggggggm./.ggggg../.g.g.g../........")]

    /// Names of what a disaster is and does: spoken when it comes.
    private static func disaster(_ id: String, _ name: String, _ line: String, tags: Tags = [], by: [String] = [], to: [String] = [], _ rules: Rule...) -> Entry { Entry(.disaster, id, name, line) { e in e.tags = tags; e.rules = rules; e.affectedBy = (Calamity.all.first { $0.id == id }?.ages.keys.map { "age.\($0.rawValue)" }.sorted() ?? []) + by; e.affects = to } }
    private static func bomb(_ id: String, _ name: String, _ line: String, tags: Tags = [.explosive, .loud], by: [String] = [], to: [String] = [], ground: [(Field, Float)], _ victim: Rule.Then...) -> Entry { Entry(.power, id, name, line) { e in e.tags = tags; e.affectedBy = ["cover.wallStone", "cover.wallLight"] + by; e.affects = ["cover.parcel"] + to
        var r = Rule(.by(.blast)); r.thens = ground.map { .ground($0.0, $0.1, radius: 0) }; e.rules = [r]; if !victim.isEmpty { var v = Rule(.to(.blast)); v.thens = victim; e.rules.append(v) } } }
    private static func bring(_ s: String, _ n: Int) -> Rule { var r = Rule(.by(.disaster)); r.thens = .init(repeating: .spawn(s), count: n); return r }

    private static func want(_ id: String, by: [String], to: [String]) -> Entry { let u = urges.first { $0.id == id }!; return Entry(.urge, id, u.name, u.line) { $0.group = "Urges"; $0.affectedBy = by; $0.affects = to } }
    public static let entries: [Entry] = [
        // What falls.
        bomb("popper", "Popper", "A small bang, for getting somebody's attention.", ground: [(.char, 0.3), (.heat, 0.1)], .afflict("stunned", 1.5)),
        bomb("thumper", "Bomb", "Leaves a hole and a silence.", ground: [(.char, 0.6), (.heat, 0.3)], .afflict("stunned", 3), .need(.safety, -0.5)),
        bomb("hermit", "Hermit bomb", "Its pieces have plans of their own.", to: ["species.crab"], ground: [(.char, 0.4), (.heat, 0.2)], .afflict("confused", 5)),
        bomb("shell", "Piece of a hermit bomb", "Walks sideways, then does not.", ground: [(.char, 0.3), (.heat, 0.1)], .afflict("afraid", 4)),
        bomb("shower", "Solder shower", "Hurts nobody. Lights everything.", tags: [.hot, .bright], to: ["cover.tangle", "landmark.slumber"], ground: [(.heat, 0.6), (.char, 0.2)], .afflict("afraid", 6)),
        bomb("eraser", "Eraser", "What was here? Nobody is sure.", tags: [.explosive], to: ["cover.bitrot", "landmark.backup"], ground: [(.blood, -1), (.taint, -1), (.char, -1)]),
        bomb("button", "Big red button", "Odd flowers grow there afterwards.", to: ["cover.etched"], ground: [(.char, 1), (.heat, 0.8), (.taint, 0.5)], .afflict("sick", 40), .need(.safety, -1), .mood(-0.6, "The sky was the wrong colour.")),
        bomb("bigbutton", "Bigger red button", "Somebody asked whether there was a bigger one.", to: ["cover.etched"], ground: [(.char, 1), (.heat, 1), (.taint, 0.7)], .afflict("sick", 80), .need(.safety, -1), .mood(-1, "There was a village there.")),
        bomb("marble", "Marble", "From some larger desk.", tags: [.glass, .loud], ground: [(.char, 0.1)], .afflict("stunned", 2)),
        bomb("meteor", "Meteor", "Good metal, delivered in a hurry.", tags: [.hot, .stone, .loud], to: ["landmark.meteorstone"], ground: [(.char, 0.8), (.heat, 0.8), (.magic, 0.2)], .need(.safety, -0.6), .mood(-0.2, "A piece of the sky came down.")),
        bomb("pebble", "Small meteor", "Small for a meteor.", tags: [.hot, .stone, .loud], to: ["landmark.meteorstone"], ground: [(.char, 0.6), (.heat, 0.6), (.magic, 0.1)], .need(.safety, -0.4)),
        // What travels or blows.
        Entry(.power, "gust", "Gust", "Somebody larger breathed out.") { $0.tags = [.loud]; $0.rules = [Rule(.to(.touched), .afflict("stunned", 1), .mood(0.05, "I flew. Briefly."))]; $0.affectedBy = ["trait.giantblood", "trait.tiny"]; $0.affects = ["disaster.whirl", "status.burning"] },
        Entry(.power, "glass", "Magnifying glass", "The sun's spot on a small world.") { $0.tags = [.hot, .bright, .glass]; $0.rules = [Rule(.by(.touched), .ground(.heat, 0.14, radius: 1), .ground(.frost, -0.3, radius: 1), .ground(.water, -0.12, radius: 1)), Rule(.to(.touched), if: [.not(.trait("fireproof"))], .health(-9, .burn), .afflict("burning", 4))]; $0.affectedBy = ["cover.wallLight", "trait.fireproof"]; $0.affects = ["cover.bitrot", "cover.parcel", "disaster.whirl"] },
        Entry(.power, "sleigh", "Delivery sleigh", "Presents for everybody. One in three ticks.") { $0.tags = [.sweet]; $0.gives = [.sweets: 3, .cloth: 1]; $0.affects = ["power.popper", "species.giftbot"]; $0.affectedBy = ["power.thumper", "power.gust"] },
        // What lies in wait. Whoever stands on it and is what it waits for sets it off.
        Entry(.cover, "parcel", "Parcel bomb", "Somebody forgot to write down for whom.") { $0.tags = [.explosive, .dry]; $0.rules = [Rule(.always, if: [.me(.hot)], .tell(.blast)), Rule(.always, if: [.me(.thief), .chance(0.15)], .mood(0.2, "Finders, keepers."), .tell(.blast)), Rule(.by(.blast), .ground(.char, 0.5, radius: 0), .ground(.heat, 0.3, radius: 0)), Rule(.to(.blast), .afflict("stunned", 2))]; $0.affectedBy = ["power.glass"] },
        Entry(.cover, "clock", "Clock bomb", "Very punctual.") { $0.tags = [.explosive, .loud]; $0.rules = [Rule(.always, if: [.me(.hot)], .tell(.blast)), Rule(.always, if: [.stat(.wits, above: 7)], .afflict("afraid", 5), .need(.safety, -0.5)), Rule(.by(.blast), .ground(.char, 0.5, radius: 0), .ground(.heat, 0.3, radius: 0)), Rule(.to(.blast), .afflict("stunned", 2))]; $0.affectedBy = ["power.glass"] },
        Entry(.cover, "squeaker", "Mine", "One squeak. Then the other noise.") { $0.tags = [.explosive, .hidden]; $0.rules = [Rule(.always, if: [.not(.me(.flying)), .not(.me(.tiny)), .chance(0.9)], .tell(.blast)), Rule(.by(.blast), .ground(.char, 0.3, radius: 0)), Rule(.to(.blast), .afflict("bleeding", 10))]; $0.affectedBy = ["power.glass"] },
        Entry(.cover, "bath", "Bath bomb", "Harmless until somebody adds water.") { $0.tags = [.explosive, .wet]; $0.rules = [Rule(.always, if: [.me(.wet)], .tell(.blast)), Rule(.by(.blast), .ground(.water, 0.45, radius: 0), .ground(.fire, -1, radius: 0), .ground(.heat, -0.2, radius: 0), .ground(.blood, -0.6, radius: 0)), Rule(.to(.blast), .cure("burning"), .afflict("wet", 20))]; $0.affectedBy = ["power.glass"] },
        Entry(.cover, "wick", "Fuse", "Fire walks along it and does not look back.") { $0.tags = [.dry]; $0.rules = [Rule(.always, if: [.me(.hot)], .ground(.fire, 0.4, radius: 0))]; $0.affectedBy = ["power.glass", "power.thumper"]; $0.affects = ["cover.parcel", "cover.rockets"] },
        Entry(.cover, "rockets", "Festival rockets", "Go up in colours. Nobody has to be brave.") { $0.tags = [.dry, .bright, .loud]; $0.rules = [Rule(.always, if: [.me(.hot)], .ground(.fire, 0.4, radius: 0)), Rule(.to(.feasted), if: [.not(.me(.beast))], .mood(0.12, "Ooooh."), .afflict("festive", 15), .need(.company, 0.1)), Rule(.to(.feasted), if: [.me(.beast)], .afflict("afraid", 4))]; $0.affectedBy = ["cover.wick", "power.glass"] },
        // What creeps.
        Entry(.cover, "tangle", "Warm cable", "It hums and is glad you came.") { $0.tags = [.hot, .dry]; $0.rules = [Rule(.always, if: [.not(.me(.monster)), .not(.me(.flying))], .afflict("slowed", 2)), Rule(.always, if: [.me(.person), .not(.trait("strongminded")), .chance(0.05)], .afflict("plugged", 40), .mood(-0.2, "Something is growing out of my neck. It has three pins.")), Rule(.always, if: [.me(.beast), .chance(0.01)], .afflict("infected", 60))]; $0.affectedBy = ["landmark.tangle", "power.shower", "cover.saltsand"] },
        Entry(.cover, "slumber", "Moss of slumber", "So soft. Only for a moment.") { $0.tags = [.plant, .magic]; $0.rules = [Rule(.always, if: [.not(.me(.monster)), .not(.me(.flying))], .afflict("slowed", 2), .need(.sleep, 0.05)), Rule(.always, if: [.not(.me(.monster)), .not(.trait("strongminded")), .chance(0.06)], .afflict("asleep", 8)), Rule(.always, if: [.status("asleep"), .chance(0.08)], .afflict("mad", 30), .mood(0.1, "I am a light breeze from the west."))]; $0.affectedBy = ["landmark.slumber", "power.shower", "cover.saltsand"]; $0.affects = ["cover.bitrot"] },
        Entry(.cover, "vines", "Gourd vines", "Curl round the ankle and ask how you are.") { $0.tags = [.plant, .sharp]; $0.rules = [Rule(.always, if: [.not(.me(.plant)), .not(.me(.monster)), .not(.me(.flying))], .afflict("slowed", 3)), Rule(.always, if: [.not(.me(.plant)), .not(.me(.monster)), .not(.me(.flying)), .chance(0.15)], .health(-3, .claw), .afflict("bleeding", 6)), Rule(.always, if: [.me(.plant)], .need(.food, 0.05), .mood(0.02, "It bowed to me."))]; $0.affectedBy = ["landmark.gourd", "power.shower", "cover.saltsand"] },
        Entry(.cover, "tracks", "Foundry tracks", "Neat corners. Nobody laid them.") { $0.tags = [.metal]; $0.rules = [Rule(.always, .need(.current, 0.1)), Rule(.always, if: [.me(.person), .not(.trait("strongminded")), .not(.status("hired")), .chance(0.04)], .afflict("hired", 30)), Rule(.always, if: [.me(.mechanical), .not(.status("hired")), .chance(0.08)], .afflict("hired", 30), .mood(0.1, "It pays well."))]; $0.affectedBy = ["landmark.foundry", "cover.bath", "cover.saltsand"] },
        Entry(.cover, "bitrot", "Bitrot", "There was something here a moment ago.") { $0.tags = [.dark]; $0.rules = [Rule(.always, if: [.not(.me(.flying))], .health(-14, .etch), .afflict("slowed", 2), .need(.safety, -0.3))]; $0.affectedBy = ["cover.saltsand", "landmark.backup", "power.glass", "cover.slumber"]; $0.affects = ["landmark.foundry", "landmark.tangle", "landmark.slumber", "landmark.gourd"] },
        Entry(.landmark, "tangle", "The Tangle", "A knot of warm cable that wants company.") { $0.tags = [.hot, .living]; $0.affects = ["cover.tangle", "species.fleshbeast", "status.plugged"]; $0.affectedBy = ["disaster.tangle", "power.thumper", "power.shower"]; $0.gives = [.copper: 12, .meat: 6] },
        Entry(.landmark, "slumber", "Slumber Moss", "A soft heap with opinions about bedtime.") { $0.tags = [.plant, .magic]; $0.affects = ["cover.slumber", "species.manyeyes"]; $0.affectedBy = ["disaster.slumber", "power.thumper", "power.shower"]; $0.gives = [.herbs: 12, .dreams: 6] },
        Entry(.landmark, "gourd", "The Great Gourd", "A windmill that dreamt too hard at harvest.") { $0.tags = [.plant, .sweet]; $0.affects = ["cover.vines", "species.pumpkinling"]; $0.affectedBy = ["disaster.gourd", "power.thumper", "power.shower"]; $0.gives = [.fruit: 20, .sweets: 8] },
        Entry(.landmark, "foundry", "The Foundry That Won't Stop", "Nobody ordered this. It delivers.") { $0.tags = [.hot, .metal, .machine, .loud]; $0.affects = ["cover.tracks", "species.assembler", "status.hired"]; $0.affectedBy = ["cover.bath", "power.thumper", "status.hired"]; $0.gives = [.brass: 12, .cobalt: 4] },
        Entry(.landmark, "backup", "Backup stone", "The land round it remembers how it was.") { $0.tags = [.stone, .magic, .holy]; $0.affects = ["cover.bitrot", "cover.tangle", "cover.slumber", "cover.vines", "cover.tracks", "cover.etched"]; $0.affectedBy = ["power.eraser", "power.thumper"] },
        Entry(.landmark, "meteorstone", "Fallen star", "Still warm. Smiths are running.") { $0.tags = [.hot, .stone, .metal]; $0.gives = [.starmetal: 4]; $0.affectedBy = ["power.meteor", "power.pebble"]; $0.affects = ["urge.ruin.gather"] },
        Entry(.landmark, "egg", "The Egg", "Always just about to hatch.") { $0.tags = [.bright]; $0.rules = [Rule(.always, .mood(0.05, "Any moment now."), .need(.belief, 0.03), .need(.food, -0.01))]; $0.affects = ["trait.eggstruck"]; $0.affectedBy = ["trait.strongminded", "power.thumper"] },
        Entry(.landmark, "harp", "The Harp", "It knows your name.") { $0.tags = [.loud, .magic]; $0.rules = [Rule(.always, .mood(0.04, "It played the song about me."), .need(.sleep, 0.03), .need(.company, 0.03)), Rule(.always, if: [.chance(0.05)], .tell(.talked))]; $0.affects = ["trait.harpstruck"]; $0.affectedBy = ["trait.strongminded", "power.thumper"] },
        Entry(.landmark, "mould", "The Mould", "Gives excellent advice.") { $0.tags = [.rotten, .filthy]; $0.rules = [Rule(.always, if: [.chance(0.1)], .tell(.learned), .mood(0.05, "It said: stay damp. So true.")), Rule(.always, .ground(.taint, 0.01, radius: 1))]; $0.affects = ["trait.mouldstruck"]; $0.affectedBy = ["trait.strongminded", "power.thumper"] },
        Entry(.landmark, "screen", "The Screen", "One more minute.") { $0.tags = [.bright, .machine]; $0.rules = [Rule(.always, .mood(0.03, "One more minute."), .need(.sleep, -0.02), .need(.company, -0.02), .need(.current, 0.05))]; $0.affects = ["trait.screenstruck"]; $0.affectedBy = ["trait.strongminded", "power.thumper"] },
        Entry(.status, "plugged", "Growing a plug", "Walks home to a place it has never been.") { $0.tags = [.infected]; $0.times = [.pace: 0.8]; $0.urges = ["ruin.homing": 20]; $0.rules = [Rule(.to(.healed), .cure("plugged"), .mood(0.3, "Unplugged. Oh, that is better.")), Rule(.always, if: [.status("blessed")], .cure("plugged"))]; $0.ending = [.turn("fleshbeast", forSeconds: 0)]; $0.affectedBy = ["cover.tangle"] },
        Entry(.status, "hired", "Hired by the foundry", "Has a badge. The badge says NEW.") { $0.tags = [.mechanical]; $0.urges = ["ruin.shift": 20]; $0.rules = [Rule(.always, .need(.food, -0.01), .need(.sleep, -0.01))]; $0.ending = [.money(12), .mood(0.1, "Paid to the penny. By whom?")]; $0.affectedBy = ["cover.tracks"]; $0.affects = ["landmark.foundry"] },
        // What people do about it.
        want("ruin.smash", by: ["landmark.tangle", "landmark.slumber", "landmark.gourd", "landmark.foundry", "trait.strongminded"], to: ["landmark.tangle", "landmark.slumber", "landmark.gourd", "landmark.foundry"]),
        want("ruin.homing", by: ["status.plugged", "landmark.tangle"], to: ["species.fleshbeast", "status.plugged"]), want("ruin.shift", by: ["status.hired", "landmark.foundry"], to: ["landmark.foundry", "status.hired"]), want("ruin.gather", by: ["landmark.meteorstone", "power.meteor"], to: ["landmark.meteorstone", "material.starmetal"]),
        // What the years bring.
        disaster("quake", "An earthquake", "The land turned over in its sleep.", tags: [.loud], by: ["age.morning", "age.greatRain"], to: ["cover.road", "cover.parcel"], Rule(.to(.disaster), .afflict("confused", 6), .need(.safety, -0.4))),
        disaster("heatwave", "A heatwave", "All the fans are at full speed. It does not help.", tags: [.hot, .dry], Rule(.by(.disaster), .ground(.heat, 0.3, radius: 5)), Rule(.to(.disaster), if: [.not(.me(.hot))], .mood(-0.2, "Even the shade is hot."))),
        disaster("meteor", "A meteor", "A rock with good metal in it, delivered in a hurry.", tags: [.hot, .stone], by: ["age.morning", "age.twinMoons"], to: ["power.pebble", "power.meteor"], Rule(.to(.disaster), .afflict("afraid", 6))),
        disaster("whirl", "A tornado", "It borrows things.", tags: [.loud, .flying], by: ["power.gust"], to: ["cover.solder", "growth.tree"], Rule(.to(.disaster), .afflict("afraid", 8), .need(.safety, -0.6))),
        disaster("bandits", "Ash bandits", "They came through the smog and would like your things.", bring("bandit", 5), Rule(.to(.disaster), .need(.safety, -0.4))),
        disaster("slumber", "Slumber Moss", "Several people have gone for a lie-down.", tags: [.magic], to: ["landmark.slumber"], bring("manyeyes", 3), Rule(.to(.disaster), .afflict("asleep", 6))),
        disaster("dragon", "A dragon from afar", "It was asleep. It is not now.", tags: [.hot, .flying], bring("wyrm", 1), Rule(.to(.disaster), .afflict("afraid", 12), .need(.safety, -1))),
        disaster("hexer", "A wild mage", "Left the academy by the window.", tags: [.magic], bring("hexer", 1), Rule(.by(.disaster), .ground(.magic, 0.5, radius: 3))),
        disaster("gourd", "A windmill has made a decision", "It is a gourd now.", tags: [.plant], to: ["landmark.gourd"], bring("pumpkinling", 2), Rule(.to(.disaster), .mood(-0.2, "That was our mill."))),
        disaster("interns", "Interns", "They were in the mine all along.", bring("intern", 5), Rule(.to(.disaster), .mood(-0.1, "He asked where the coffee is."))),
        disaster("frost", "Cold visitors", "They bring the weather with them.", tags: [.cold], by: ["biome.frostrack"], bring("frostling", 4), Rule(.by(.disaster), .ground(.frost, 0.6, radius: 5), .ground(.heat, -0.4, radius: 5)), Rule(.to(.disaster), .need(.warmth, -0.5))),
        disaster("madthoughts", "Mad thoughts", "A few people in one village had the same idea at the same time.", tags: [.mad], to: ["status.mad"], Rule(.to(.disaster), if: [.chance(0.3)], .mood(0.2, "It all makes sense now."), .need(.belief, -0.3))),
        disaster("necromancer", "A necromancer", "Comes with colleagues.", tags: [.undead], bring("necromancer", 1), bring("skeleton", 4), Rule(.by(.disaster), .ground(.taint, 0.4, radius: 3))),
        disaster("snowmen", "Sudden snowmen", "Nobody built them.", tags: [.cold], by: ["biome.frostrack"], bring("snowman", 6), Rule(.by(.disaster), .ground(.frost, 0.4, radius: 4))),
        disaster("saucers", "Saucers", "A survey, they say.", tags: [.flying, .bright], bring("saucer", 2), Rule(.to(.disaster), .afflict("afraid", 6))),
        disaster("embers", "Emberlings", "The heat has got legs.", tags: [.hot], bring("emberling", 4), Rule(.by(.disaster), .ground(.heat, 0.5, radius: 4), .ground(.char, 0.3, radius: 4))),
        disaster("tangle", "The Tangle", "Something under the floor wants company.", tags: [.hot], to: ["landmark.tangle"], bring("fleshbeast", 3), Rule(.to(.disaster), .afflict("afraid", 6))),
        disaster("reader", "A page better left unread", "The reader has been underlined.", tags: [.cursed], by: ["status.cursed", "trait.unlucky"], to: ["power.pebble"], Rule(.to(.disaster), .mood(-0.3, "It was in the book. All of it."))),
        disaster("ratking", "The rats have a king", "He has several heads, and they agree.", tags: [.royal, .filthy], by: ["species.rat", "trait.giantblood"], Rule(.to(.disaster), if: [.not(.other(.living))], .need(.safety, -0.2)), Rule(.to(.disaster), if: [.me(.person)], .afflict("sick", 60), .need(.safety, -0.4)), Rule(.to(.disaster), if: [.not(.me(.person))], .feel(0.6))),
        disaster("cinders", "Burnt ground got up", "It has been lying there long enough.", tags: [.hot], by: ["age.longNoon"], to: ["species.fireElemental"], Rule(.by(.disaster), if: [.ground(.char, above: 0.05)], .spawn("fireElemental"), .ground(.heat, 0.4, radius: 1))),
        disaster("innerfire", "An inner fire", "Anger, at this temperature, sets.", tags: [.hot], by: ["age.overclock", "status.angry"], Rule(.by(.disaster), if: [.chance(0.25)], .turn("emberling", forSeconds: 0), .ground(.char, 0.3, radius: 1))),
        disaster("coldchild", "Snow play", "Home by thaw, says the frost, and means it.", tags: [.cold], by: ["age.deepFreeze"], Rule(.to(.frozen), .turn("frostling", forSeconds: 90), .mood(0.3, "I made friends with the snow.")))]

    public static let urges: [Urge] = [
        Urge("ruin.smash", "Tearing down a nest", "That thing has to go.", .pressing, weight: 2, rest: 6, if: [.me(.person), .need(.safety, below: 0.75), .not(.healthBelow(0.4)), .not(.status("plugged")), .not(.status("hired"))]),
        Urge("ruin.homing", "Sleepwalking", "Home. It is this way. It is warm.", .pressing, weight: 5, rest: 2, common: false),
        Urge("ruin.shift", "On shift", "The rail says forty more.", .pressing, weight: 5, rest: 2, common: false),
        Urge("ruin.gather", "Fetching star metal", "Before the neighbours do.", .daily, weight: 2, rest: 25, if: [.me(.person), .not(.me(.child))])]
}
