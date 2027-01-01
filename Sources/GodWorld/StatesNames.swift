import Foundation

// What peoples call things: the sounds of a tongue, recipes made of little wagons, mottos and banners. All of it invented here.

/// The sounds of a language. They shift as years go by, so that two villages apart end up with two tongues.
public struct Sounds: Codable, Equatable, Sendable { public var heads: [String], hearts: [String], tails: [String]
    static let sets: [Sounds] = [
        .init(heads: ["Sw", "L", "F", "H", "W", "B", "Tr", "C", "M", "P"], hearts: ["i", "a", "o", "e", "u"], tails: ["tch", "mp", "rn", "ll", "ck", "ft", "nd", "bb"]),
        .init(heads: ["Gr", "Kr", "Ur", "Th", "Br", "Z", "D", "Gh"], hearts: ["a", "o", "u"], tails: ["g", "k", "rk", "mm", "sh", "zg"]),
        .init(heads: ["El", "S", "V", "Il", "Ph", "L", "Ae", "N"], hearts: ["ia", "e", "ae", "i", "ue"], tails: ["l", "n", "s", "th", "riel", ""]),
        .init(heads: ["D", "B", "Kh", "T", "G", "St", "R", "Dw"], hearts: ["u", "o", "a", "i"], tails: ["rd", "ln", "mb", "rim", "gg", "st"]),
        .init(heads: ["M", "Hu", "W", "Mo", "Lo", "B", "Oo"], hearts: ["o", "oo", "u", "a"], tails: ["m", "ss", "mbl", "ln", "w", "ma"]),
        .init(heads: ["Gl", "Sh", "Y", "Ql", "Th", "S", "P", "Dr"], hearts: ["u", "ea", "o", "i"], tails: ["sh", "b", "lth", "p", "gl", "ss"]),
        .init(heads: ["T", "K", "Z", "Tk", "P", "V", "X"], hearts: ["i", "e", "a"], tails: ["ck", "t", "zz", "x", "ng", "k"]),
        .init(heads: ["Y", "Li", "M", "Sh", "R", "K", "Fe"], hearts: ["a", "u", "ei", "o"], tails: ["n", "ra", "mi", "sa", "", "ko"]),
        .init(heads: ["K", "Cr", "Q", "R", "Ch", "Sk", "J"], hearts: ["aa", "o", "a", "e"], tails: ["w", "rk", "k", "tt", "p", "rr"]),
        .init(heads: ["B", "P", "W", "Fl", "D", "Bi", "N"], hearts: ["o", "u", "i", "a"], tails: ["bble", "dge", "ff", "ggy", "mp", "ddle"]),
        .init(heads: ["Ar", "Ro", "Gr", "Wh", "H", "Fr", "Au"], hearts: ["oo", "ou", "a", "ow"], tails: ["l", "rf", "rr", "wl", "gh", "n"]),
        .init(heads: ["Sq", "Ch", "P", "Tw", "N", "Sk", "M"], hearts: ["ee", "i", "ea", "e"], tails: ["k", "p", "t", "bbit", "ny", "sk"]),
        .init(heads: ["Ss", "Z", "Sl", "Es", "Is", "Th", "X"], hearts: ["i", "a", "e", "y"], tails: ["ss", "s", "th", "zis", "sk", "l"]),
        .init(heads: ["Pr", "V", "Cl", "Qu", "Tr", "Sp", "Cr"], hearts: ["i", "ea", "ie", "o"], tails: ["sm", "nt", "lt", "x", "ne", "rl"]),
        .init(heads: ["Pl", "Bl", "D", "Gl", "J", "L", "Ch"], hearts: ["o", "u", "oo", "a"], tails: ["p", "mp", "sh", "ggle", "llop", "b"]),
        .init(heads: ["M", "Br", "H", "B", "Gn", "N", "W"], hearts: ["u", "oa", "ea", "oo"], tails: ["h", "ff", "rd", "mph", "ck", "ll"])]
    func word(_ dice: inout Dice, _ syllables: Int) -> String { var w = ""
        for k in 0..<max(1, syllables) { let h = dice.pick(heads) ?? "N"; w += (k == 0 ? h : h.lowercased()) + (dice.pick(hearts) ?? "a"); if k == syllables - 1 || dice.below(3) == 0 { w += dice.pick(tails) ?? "" } }; return w }
    /// One sound gives way to a neighbour, everywhere at once, as sounds do.
    mutating func drift(_ dice: inout Dice) { let shifts = [("p", "f"), ("t", "d"), ("k", "g"), ("b", "v"), ("s", "sh"), ("a", "e"), ("o", "u"), ("i", "ei"), ("g", "h"), ("m", "n"), ("th", "z"), ("u", "o")]
        let (a, b) = dice.pick(shifts)!; func turn(_ w: String) -> String { let l = w.lowercased(); guard !l.contains(b), l.count < 5 else { return w }; let t = l.replacingOccurrences(of: a, with: b); return w.first?.isUppercase ?? false ? t.prefix(1).uppercased() + t.dropFirst() : t }
        (heads, hearts, tails) = (heads.map(turn), hearts.map(turn), tails.map(turn)) } }

/// A name recipe is a train of wagons, run from the front. A wagon is a box of syllables, "Swi/La/Fen"; a sound of the tongue, "<head>", "<heart>", "<tail>", "<word>";
/// or a trick, "*mirror". Tricks work on what stands there already or on the wagon after them.
public enum Naming {
    public static let tricks: [(id: String, line: String)] = [("*again", "Says the last word once more."), ("*double", "Says the last piece twice."), ("*mirror", "Adds the last word backwards."), ("*maybe", "Uses the next wagon every other time."), ("*any", "One box of the train, whichever."), ("*all", "The first six boxes, one after the other."),
        ("*space", "A gap."), ("*dash", "A hyphen."), ("*seam", "A word ends here, and nobody sees it."), ("*shout", "ALL IN CAPITALS."), ("*clip", "Drops the last letter."), ("*number", "A digit."), ("*or", "Two trains: takes one or the other."),
        ("*soften", "Puts the next wagon between two hard sounds."), ("*bridge", "Puts the next wagon between two open sounds."), ("*drawl", "Streeetches an open sound."), ("*rattle", "Rrrepeats a hard sound."), ("*newheart", "Swaps an open sound for the next wagon."), ("*newbone", "Swaps a hard sound for the next wagon."),
        ("*afteropen", "Uses the next wagon only after an open sound."), ("*afterhard", "Uses the next wagon only after a hard sound."), ("*him", "Uses the next wagon only for men."), ("*her", "Uses the next wagon only for women.")]
    static let open: Set<Character> = ["a", "e", "i", "o", "u", "y"]
    /// Sound changes and recipe tricks can repeat the same letter on both sides of a seam.
    private static func spell(_ text: String) -> String {
        var result = "", previous: Character?, run = 0, length = 0
        for letter in text {
            let sound = letter.lowercased().first
            run = sound == previous ? run + 1 : 1
            previous = sound
            if run <= 2 || !letter.isLetter { result.append(letter); length += 1 }
            if length == 40 { break }
        }
        return result
    }
    static func make(_ recipe: [String], _ sounds: Sounds, sex: Sex = .none, _ dice: inout Dice) -> String {
        let trains = recipe.split(separator: "*or", omittingEmptySubsequences: true).map(Array.init); guard let train = dice.pick(trains) else { return spell(sounds.word(&dice, 2)) }
        let boxes = train.filter { !$0.hasPrefix("*") }; var out = "", last = "", next = "", isLoud = false, isMeant = false
        func piece(_ w: String, _ d: inout Dice) -> String { switch w { case "<head>": d.pick(sounds.heads) ?? ""; case "<heart>": d.pick(sounds.hearts) ?? ""; case "<tail>": d.pick(sounds.tails) ?? ""; case "<word>": sounds.word(&d, 1 + d.below(2)); default: d.pick(w.split(separator: "/", omittingEmptySubsequences: false).map(String.init)) ?? "" } }
        func isOpen(_ c: Character) -> Bool { c.lowercased().first.map { open.contains($0) } ?? false }; func isHard(_ c: Character) -> Bool { c.isLetter && !isOpen(c) }
        func word() -> String { String(out.reversed().prefix { !" -|".contains($0) }.reversed()) }
        func put(_ p: String, whole: Bool = false) {
            if whole && !word().isEmpty { out += " " }
            last = word().isEmpty ? p : p.lowercased(); out += last
        }
        func add(_ part: String, from box: String) {
            put(part, whole: box == "<word>" || (!box.hasPrefix("<") && part.count > 2 && part.first?.isUppercase == true))
        }
        func between(_ test: (Character) -> Bool, _ p: String) { let c = Array(out); guard let i = c.indices.dropFirst().first(where: { test(c[$0 - 1]) && test(c[$0]) }) else { return }; out = String(c[..<i]) + p.lowercased() + String(c[i...]) }
        func swap(_ test: (Character) -> Bool, _ p: String) { guard let i = out.indices.dropFirst().last(where: { test(out[$0]) }) else { return }; out.replaceSubrange(i...i, with: p.lowercased()) }
        func stretch(_ test: (Character) -> Bool) { guard let i = out.indices.dropFirst().first(where: { test(out[$0]) }) else { return }; out.insert(out[i], at: i) }
        for w in train { switch w {
            case "*again": isMeant = true; let x = word(); if !x.isEmpty { out += " " + x }
            case "*double": isMeant = true; put(last, whole: last == word() && last.count > 2)
            case "*mirror": isMeant = true; put(String(word().reversed()).lowercased(), whole: true)
            case "*any": let b = dice.pick(boxes) ?? "<word>"; add(piece(b, &dice), from: b)
            case "*all": for b in boxes.prefix(6) { add(piece(b, &dice), from: b) }
            case "*space": out += " "; case "*dash": out += "-"; case "*seam": out += "|"; case "*shout": isLoud = true; case "*clip": if out.count > 2 { out.removeLast() }; case "*number": out += String(1 + dice.below(9))
            case "*drawl": stretch(isOpen); case "*rattle": stretch(isHard)
            case "*maybe", "*soften", "*bridge", "*newheart", "*newbone", "*afteropen", "*afterhard", "*him", "*her": next = w; continue
            default:
                let p = piece(w, &dice), end = out.last
                func append() { add(p, from: w) }
                switch next { case "*maybe": if dice.below(2) == 0 { append() }; case "*soften": between(isHard, p); case "*bridge": between(isOpen, p); case "*newheart": swap(isOpen, p); case "*newbone": swap(isHard, p)
                    case "*afteropen": if let end, isOpen(end) { append() }; case "*afterhard": if let end, isHard(end) { append() }; case "*him": if sex == .male { append() }; case "*her": if sex == .female { append() }; default: append() } }
            next = "" }
        out.removeAll { $0 == "|" }; let s = spell(out.split(separator: " ").enumerated().map { $0 > 0 && ($1 == "of" || $1 == "the") ? String($1) : String($1).capitalizedFirst }.joined(separator: " "))
        // Two boxes may hold the same word. Nobody calls a place Rock Rock unless the recipe asks for it.
        var said: [Substring] = []; for w in s.split(separator: " ") where isMeant || w.lowercased() != said.last?.lowercased() { said.append(w) }
        let name = said.joined(separator: " "); return name.isEmpty ? spell(sounds.word(&dice, 2)) : isLoud ? name.uppercased() : name }

    /// People, their sounds, and what their places are called after.
    static let peoples: [String: (sounds: Int, places: String, ends: String)] = { let rows = """
        human 0 Lamp/Kettle/Button/Thimble/Pepper/Tin/Saffron/Umbrella wick/bury/gate/row/stead/market
        orc 1 Rust/Drum/Tusk/Gravel/Smoke/Boar hold/maw/pit/camp/yard
        elf 2 Silver/Leaf/Dew/Harp/Star/Willow glade/mere/song/bough/light
        dwarf 3 Anvil/Ore/Deep/Copper/Beard/Granite hall/delve/forge/vault/gate
        mossfolk 4 Moss/Fern/Slow/Damp/Hedge/Acorn hollow/nap/grove/bank/patience
        tidefolk 5 Tide/Pearl/Brine/Shell/Fog/Eel quay/reef/bargain/haven/sound
        brassfolk 6 Cog/Spring/Valve/Tick/Rivet/Dial works/shaft/minute/yard/coil
        lanternfolk 7 Dusk/Glow/Wax/Dream/Moth/Ember lantern/pillow/bridge/night/lane
        ravenfolk 8 Ink/Quill/Shiny/Ledger/Black/Spoon roost/shelf/nook/hoard/spire
        corgifolk 9 Good/Biscuit/Loyal/Trot/Ball/Porch bury/doorstep/commons/town/wag
        catfolk 11 Sun/Sill/Cream/Velvet/Nap/String ledge/perch/patch/hill/cushion
        henfolk 14 Peck/Corn/Feather/Egg/Straw/Dawn coop/run/yard/nest/gate
        rabbitfolk 11 Clover/Carrot/Quick/Burrow/Thistle/Down warren/dell/field/hop/bank
        monkeyfolk 14 Banana/Swing/Vine/Cheek/Drum/Mango canopy/branch/ruckus/top/bridge
        foxfolk 0 Russet/Sly/Bramble/Copper/Hush/Ember den/dell/path/cross/gate
        sheepfolk 15 Wool/Cloud/Meadow/Soft/Bell/Nod fold/down/lea/green/fluff
        cowfolk 15 Butter/Milk/Daisy/Bell/Pasture/Slow meadow/ford/barn/churn/field
        armadillofolk 3 Dust/Plate/Curl/Dry/Shield/Pebble shell/mesa/burrow/gulch/roll
        unicornfolk 2 Rainbow/Horn/Glimmer/Sugar/Prism/Mane spire/glen/falls/gleam/court
        wolffolk 10 Howl/Pine/Moon/Frost/Grey/Pack ridge/den/watch/fell/howe
        bearfolk 10 Honey/Winter/Berry/Paw/Cave/Big den/hug/lodge/wood/snore
        rhinofolk 1 Horn/Dust/Charge/Thick/Stamp/Mud plain/wallow/wall/ford/stop
        buffalofolk 1 Thunder/Grass/Hoof/Herd/Wide/Drum plain/crossing/lea/run/stead
        hyenafolk 10 Giggle/Bone/Dusk/Scrap/Yap/Dust den/heap/kop/laugh/camp
        ratfolk 11 Cheese/Drain/Crumb/Tunnel/Whisker/Pipe hole/works/under/market/maze
        alpacafolk 14 Fringe/Hum/Poncho/High/Puff/Spit terrace/ledge/pass/shear/top
        capybarafolk 4 Calm/Orange/Bath/Reed/Warm/Mild spa/pool/bank/soak/float
        goatfolk 8 Crag/Tin/Bleat/Steep/Butt/Thistle cliff/ledge/peak/tor/climb
        penguinfolk 9 Ice/Waddle/Herring/Slide/Tuxedo/Snow floe/shelf/huddle/bay/slip
        crabfolk 6 Pinch/Sideways/Shell/Salt/Claw/Rock pool/beach/shuffle/cove/bank
        scorpionfolk 12 Sting/Ember/Sand/Amber/Still/Dry dune/nest/well/tail/shade
        turtlefolk 4 Old/Shell/Slow/Lily/Mud/Hundred pond/rest/bank/year/shore
        crocodilefolk 12 Teeth/Log/Mud/Smile/Delta/Still bank/wallow/grin/river/bask
        snakefolk 12 Hiss/Coil/Jade/Scale/Warm/Reed coil/stone/nest/basin/temple
        frogfolk 5 Croak/Lily/Puddle/Fly/Rain/Bog pond/pad/plop/marsh/chorus
        piranhafolk 6 Snap/Red/School/Bite/Swift/Tooth shoal/run/feast/bend/narrows
        sealfolk 9 Ball/Bark/Blubber/Clap/Rock/Kelp rock/bay/slap/ice/cove
        beetlefolk 6 Shine/Dung/Horn/Bark/Lacquer/Roll log/ball/wing/case/heap
        candyfolk 14 Sugar/Toffee/Mint/Sherbet/Jelly/Fudge drop/lane/swirl/parlour/top
        garlicfolk 15 Clove/Bulb/Pungent/Papery/Broth/Hearty bed/kitchen/string/patch/pot
        lemonfolk 13 Zest/Sour/Peel/Bright/Pip/Squeeze grove/slice/stand/press/tree
        etchfolk 5 Fizz/Green/Vat/Drip/Bubble/Pickle vat/sump/basin/drain/works
        petalfolk 7 Bloom/Petal/Pollen/Rose/Bee/Stem bower/garden/bed/hedge/vase
        crystalfolk 13 Facet/Clear/Chime/Quartz/Ring/Shard spire/lattice/geode/point/hall
        """; var d: [String: (Int, String, String)] = [:]; for l in rows.split(separator: "\n") { let f = l.split(separator: " ").map(String.init); d[f[0]] = (Int(f[1])!, f[2], f[3]) }; return d }()
    static func people(_ species: String) -> (sounds: Int, places: String, ends: String) { peoples[species] ?? (Int(Dice.hash(species.utf8.reduce(7) { $0 &* 31 &+ UInt64($1) }, 1) % 16), "Far/Odd/Lost/New/Deep/High", "stead/place/nest/end/hollow") }
    /// The first recipes of a culture whose founder is of this kind.
    static func recipes(for species: String, _ dice: inout Dice) -> [Int: [String]] { let p = people(species); var d: [Int: [String]] = [:]
        let first: [[String]] = [["<head>", "<heart>", "<tail>", "*her", "a/ie/a/ine", "*him", "/o/us/"], ["<word>", "*maybe", "<heart>"], ["<head>", "<heart>", "*maybe", "<tail>", "*maybe", "*double"], ["<word>", "*clip", "*afterhard", "<heart>"], ["<head>", "<heart>", "*double", "<tail>"], ["<head>", "<heart>", "<tail>", "*maybe", "*dash", "<heart>", "*rattle"]]
        d[GroupKind.make.rawValue] = dice.pick(first)!
        let village = [p.places, "*space", p.ends], foreign = ["<word>", "*space", p.ends]
        d[GroupKind.village.rawValue] = dice.pick([village, village + ["*or"] + foreign, foreign, village + ["*or", "Little/Upper/Lower/Old", "*space"] + village])!
        d[GroupKind.kingdom.rawValue] = dice.pick([["<word>", "*space", "mark/reach/moor/holm/vale/fell"], ["<head>", "<heart>", "<head>", "ia/or/en/ary/une"], ["<word>", "*space", "isles/court/watch/heights"], [p.places, "*space", "mark/realm/reach/crown/land"]])!
        d[GroupKind.clan.rawValue] = dice.pick([["<word>", "*dash", "<word>"], [p.places], ["<word>", "<tail>"], ["<head>", "<heart>", "*drawl", "<tail>"]])!
        d[GroupKind.family.rawValue] = dice.pick([[p.places, "man/son/worth/er/foot/kin"], ["<word>", "*maybe", "ley/son/er/by"], village, ["<word>", "feather/bottom/pocket/whistle"]])!
        d[GroupKind.culture.rawValue] = ["<word>", "ish/an/ic/ese/ar"]; d[GroupKind.language.rawValue] = ["<head>", "<heart>", "<head>", "ish/ic/eth/al/ou"]
        d[GroupKind.religion.rawValue] = dice.pick([["Order of the/Friends of the/Children of the/Those of the", "*space", "Quiet/Uninterrupted/Second/Humming/Warm/Seventh/Patient/Unblinking", "*space", "Lamp/Bell/Spoon/Current/Fan/Door/Kettle/Moon/Prompt"], ["The", "*space", "Way/Hum/Waiting/Long Yes/Small Light", "*space", "of", "*space", "<word>"], ["<word>", "ism/dom/ry"]])!
        d[GroupKind.army.rawValue] = ["The", "*space", p.places, "*space", "Watch/Boots/Ladle Guard/Elbows/Regulars/Umbrellas/Shin Kickers/Lanterns"]
        return d }
}
enum Wording {
    static func years(_ x: Double) -> String { x < 1 ? "less than a year" : x < 2 ? "1 year" : "\(Int(x)) years" }
    static func signed(_ x: Float) -> String { x >= 0 ? "+\(Int(x.rounded()))" : "\(Int(x.rounded()))" }
    static func list(_ a: [String]) -> String { a.count < 2 ? a.first ?? "nobody" : a.dropLast().joined(separator: ", ") + " and " + a.last! }
    static func war(_ kind: String, _ a: String, _ b: String, _ d: inout Dice) -> String { let what = d.pick(["Borrowed Ladder", "Wrong Bridge", "Three Hats", "Lost Letter", "Loud Neighbour", "Cold Soup", "Left Fan", "Unpaid Toll", "Missing Goose", "Second Tuesday", "Crooked Fence", "Last Biscuit"])!
        return switch kind { case "rebellion": d.pick(["The \(b) Slammed Door", "The Leaving of \(b)", "The \(b) Quarrel"])!; case "spite": d.pick(["\(a) against Everybody", "The Everyone War"])!; case "whisper": d.pick(["The War of the Little Voice", "The War Nobody Recalls Starting"])!
            case "faith": d.pick(["The War of the Two Hymns", "The \(b) Correction", "The War of the Right Bell"])!; case "revenge": d.pick(["The Answer to \(b)", "The \(a) Grudge"])!; case "hunger": d.pick(["The Soup War", "The War for \(b)'s Pantry"])!; default: d.pick(["The War of the \(what)", "The \(what) Affair", "The \(b) Campaign", "The War of the \(what)"])! } }
    static func league(_ d: inout Dice) -> String { "The " + d.pick(["Kettle", "Umbrella", "Open Gate", "Friday", "Long Handshake", "Braided Rope", "Quiet Bridge", "Common Pantry", "Round Bench", "Lit Window"])! + " " + d.pick(["Pact", "League", "Accord", "Table", "Promise", "Union"])! }
    static func motto(_ k: GroupKind, _ d: inout Dice) -> String { let good = ["Bread", "Patience", "A warm lamp", "Good manners", "One more try", "Solid doors", "Soup", "A full shelf", "Friendship", "Steady hands", "Sharp elbows", "Clean copper"], bad = ["glory", "haste", "gold", "thunder", "sorrow", "arguments", "winter", "dust", "the neighbours", "silence"]
        func a() -> String { d.pick(good)! }; func b() -> String { d.pick(bad)! }
        switch k { case .clan: return d.pick(["We remember who ate it", "\(a()) runs in the blood", "Never without a spoon", "First in, last to apologise", "Our chairs, our rules", "Taller than we look", "Grandmother was right"])!
            case .alliance: return d.pick(["Together, mostly", "Your fire is our fire", "\(a()) for everybody", "Nobody eats alone", "We brought a cake", "Several flags, one kettle"])!
            case .kingdom: return d.pick(["\(a()) before \(b())", "\(a()), then \(b())", "Still here", "Mind the step", "What is ours is tidy", "\(a()) and no \(b())", "We were asleep, not gone", "Ask us tomorrow", "Up, and staying up"])!
            default: return d.pick(["\(a()) before \(b())", "Come in, wipe your feet", "It was like this when we got here"])! } }
}
/// Banners: pattern, badge and two colours. Pictures are 8 by 8; a pattern says for each place whether the second colour shows.
public enum Heraldry {
    public static let patterns: [(name: String, rows: [UInt8])] = [("Plain", .init(repeating: 0, count: 8)), ("Halves", .init(repeating: 0x0F, count: 8)), ("Horizon", [0, 0, 0, 0, 255, 255, 255, 255]), ("Quarters", [0xF0, 0xF0, 0xF0, 0xF0, 0x0F, 0x0F, 0x0F, 0x0F]), ("Pillar", .init(repeating: 0x3C, count: 8)), ("Belt", [0, 0, 0, 255, 255, 0, 0, 0]), ("Cable", [0x03, 0x07, 0x0E, 0x1C, 0x38, 0x70, 0xE0, 0xC0]), ("Crossing", [0x18, 0x18, 0x18, 0xFF, 0xFF, 0x18, 0x18, 0x18]),
        ("Two cables", [0xC3, 0xE7, 0x7E, 0x3C, 0x3C, 0x7E, 0xE7, 0xC3]), ("Tiles", [0xCC, 0xCC, 0x33, 0x33, 0xCC, 0xCC, 0x33, 0x33]), ("Fan slats", [255, 0, 255, 0, 255, 0, 255, 0]), ("Pins", .init(repeating: 0xAA, count: 8)), ("Frame", [255, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 255]), ("Diamond", [0x18, 0x3C, 0x7E, 0xFF, 0xFF, 0x7E, 0x3C, 0x18]), ("Mountains", [0, 0, 0, 0x22, 0x77, 0xFF, 0xFF, 0xFF]), ("Steps", [0x01, 0x03, 0x07, 0x0F, 0x1F, 0x3F, 0x7F, 0xFF]), ("Rain", [0x44, 0x11, 0x44, 0x11, 0x44, 0x11, 0x44, 0x11]), ("Porthole", [0, 0x3C, 0x7E, 0x7E, 0x7E, 0x7E, 0x3C, 0])]
    public static let badges: [(name: String, rows: UInt64)] = [("Crown", 0x0099_BDFF_FF7E_7E00), ("Cog", 0x5AFF_66C3_C366_FF5A), ("Bulb", 0x3C7E_7E7E_3C00_3C18), ("Fan", 0x6070_3B1F_F8DC_0E06), ("Key", 0x3C24_3C18_181C_181E), ("Moon", 0x1C38_7070_7078_3E1C), ("Waves", 0x0066_9900_6699_0000), ("Tree", 0x183C_7EFF_7EFF_1818), ("Hammer", 0x7E7E_7E18_1818_1818), ("Eye", 0x003C_4299_9942_3C00), ("Bell", 0x183C_3C7E_7EFF_0018), ("Star", 0x1818_FF7E_3C7E_6642),
        ("Fish", 0x0039_7FFF_7F39_0000), ("Cup", 0x007E_7B7B_7E3C_3C7E), ("Plug", 0x2424_7E7E_7E3C_1818), ("Heart", 0x0066_FFFF_7E3C_1800), ("Sword", 0x0307_0E5C_3830_5880), ("Tower", 0xA5FF_7E66_7E7E_6666), ("Bee", 0x2418_DBFF_DB3C_2418), ("Snowflake", 0x185A_3CE7_E73C_5A18), ("Flame", 0x1018_3C3C_7E6E_663C), ("Book", 0x0066_FFDB_DBDB_FF66), ("Paw", 0x2466_6600_3C7E_7E3C), ("Hand", 0x5454_5557_7F7E_3C3C), ("Umbrella", 0x183C_7EFF_1010_1408), ("Drop", 0x1018_3C7E_7E7E_3C00)]
    /// 8 by 8 colours, row by row from the top. The badge is light on dark cloth and dark on light.
    public static func picture(_ b: Banner) -> [UInt32] { let p = patterns[abs(b.pattern % patterns.count)].rows, g = badges[abs(b.badge % badges.count)].rows
        return (0..<64).map { i in let bit = UInt64(1) << UInt64(63 - i); if g & bit != 0 { return light(b.colour) > 0.55 ? 0x1B1F2A : 0xF9F4DF }; return p[i / 8] & (0x80 >> UInt8(i % 8)) != 0 ? b.second : b.colour } }
    static func light(_ c: UInt32) -> Float { (Float(c >> 16 & 255) * 0.3 + Float(c >> 8 & 255) * 0.59 + Float(c & 255) * 0.11) / 255 }
    static func colour(hue: Float, _ s: Float, _ v: Float) -> UInt32 { func f(_ n: Float) -> UInt32 { let k = (n + hue * 6).truncatingRemainder(dividingBy: 6); return UInt32((v - v * s * max(0, min(1, min(k, 4 - k)))) * 255) }; return f(5) << 16 | f(3) << 8 | f(1) }
    static func apart(_ a: UInt32, _ b: UInt32) -> Float { let r = Float(a >> 16 & 255) - Float(b >> 16 & 255), g = Float(a >> 8 & 255) - Float(b >> 8 & 255), l = Float(a & 255) - Float(b & 255); return (2 * r * r + 4 * g * g + 3 * l * l).squareRoot() / 765 }
    /// Nobody could tell them apart on the map.
    public static func areTooAlike(_ a: Banner, _ b: Banner) -> Bool { apart(a.colour, b.colour) < 0.09 }
    /// As far as it can be from the colours already flying.
    static func new(beside others: [UInt32], _ d: inout Dice) -> Banner { var b = Banner(), best: Float = -1
        for _ in 0..<14 { let c = colour(hue: d.roll(), 0.55 + d.roll() * 0.35, 0.6 + d.roll() * 0.35), far = others.map { apart($0, c) }.min() ?? 1; if far > best { best = far; b.colour = c } }
        b.pattern = d.below(patterns.count); b.badge = d.below(badges.count); b.second = light(b.colour) > 0.5 ? colour(hue: d.roll(), 0.6, 0.35) : [0xF4F1E6, 0xF3CF55, 0xE8C79A, 0x9FD8CB][d.below(4)]; return b }
}
