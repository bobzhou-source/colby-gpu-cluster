import simd
import VoxelEngine

/// What a kind of body is built for: how fast, how heavy, where it can go and what it fights with. Units and seconds, for a body of usual size.
struct Nature {
    enum Element: UInt8 { case land, air, water, both }
    var pace: Float = 0.8, run: Float = 2.2, radius: Float = 0.14, mass: Float = 1, tall: Float = 0.62
    var element = Element.land, hover: Float = 0
    /// Steps between two blows, arm's length, what the blow does, and what it throws or spits from how far.
    var beat: UInt8 = 27, reach: Float = 0.42, cause = Wound.claw, shot: Shot?, range: Float = 6
    /// Has blood to lose. Upright bodies tumble as dolls; the others are thrown in one piece.
    var bleeds = true, isUpright = true
    var isGiant: Bool { mass >= 20 }
    /// The same fixed-point scale the renderer gets.
    static func scale(_ size: Float) -> Float {
        return max(1, min(255, (size * 32).rounded())) / 32
    }
    func speed(_ kind: BodyKind, _ t: Tuning, run fast: Bool) -> Float {
        // A longer leg covers more ground, but swings more slowly. Cap the
        // cadence of very short legs, not the reach of their drawn steps.
        let cycle = (fast ? t.travel.y : t.travel.x) * Self.scale(t.size) / 36
        let usual = (fast ? run : pace) * 0.625 * max(0.6, t.size.squareRoot())
        let limit: Float = fast ? 4.5 : 2.5
        return (cycle > 0 ? min(usual, limit * min(cycle, 0.6 * cycle.squareRoot())) : usual) * t.pace
    }
    /// What it can step up onto at once.
    var climb: Float { max(0.65, tall * 0.55) }

    private static func beast(_ pace: Float, _ run: Float, _ mass: Float, tall: Float, radius: Float = 0.14, _ cause: Wound = .bite, _ element: Element = .land, hover: Float = 0, beat: UInt8 = 27) -> Nature {
        Nature(pace: pace, run: run, radius: radius, mass: mass, tall: tall, element: element, hover: hover, beat: beat, reach: 0.3 + radius, cause: cause, isUpright: false) }
    private static func folk(_ pace: Float = 0.8, _ run: Float = 2.2, _ mass: Float = 1, _ cause: Wound = .claw, shot: Shot? = nil, bleeds: Bool = true, hover: Float = 0, beat: UInt8 = 27) -> Nature {
        Nature(pace: pace, run: run, mass: mass, element: hover > 0 ? .air : .land, hover: hover, beat: beat, cause: cause, shot: shot, bleeds: bleeds) }
    private static func giant(_ pace: Float, _ run: Float, _ mass: Float, tall: Float, radius: Float, _ cause: Wound = .crush, _ element: Element = .land, hover: Float = 0, shot: Shot? = nil, bleeds: Bool = true, beat: UInt8 = 45) -> Nature {
        Nature(pace: pace, run: run, radius: radius, mass: mass, tall: tall, element: element, hover: hover, beat: beat, reach: radius + 0.5, cause: cause, shot: shot, range: 9, bleeds: bleeds, isUpright: false) }

    static func of(_ k: BodyKind) -> Nature {
        switch k {
        // The live city's, once they are somebody's in the God Box.
        case .civilian, .worker, .hazmat, .firefighter, .medic: return folk(0.8, 2.2, 1, .crush)
        case .rifle: return folk(0.9, 2, 1.2, shot: .bullet)
        case .heavy: return folk(0.7, 1.3, 2, shot: .shell)
        case .zombie: return folk(0.75, 1.35, 1, .bite)
        case .runner: return folk(1.2, 2.5, 1, .bite)
        case .dog: return beast(1.2, 3, 0.4, tall: 0.35)
        case .golem: return giant(2, 2.6, 60, tall: 30.23, radius: 7.42, bleeds: false)
        case .kaiju: return giant(2.2, 3, 90, tall: 17.72, radius: 4.8, shot: .beam)
        case .saucer: return giant(1.6, 3.4, 40, tall: 4.6, radius: 3.75, .shock, .air, hover: 6, shot: .beam, bleeds: false)
        case .car, .truck, .helicopter, .limb, .debris, .round: return Nature(bleeds: false, isUpright: false)
        case .boat, .fishingBoat: return Nature(pace: 1.4, run: 2, radius: 0.5, mass: 14, tall: 0.6, element: .water, cause: .crush, bleeds: false, isUpright: false)
        case .tradeBoat, .ferryBoat: return Nature(pace: 1.2, run: 1.7, radius: 0.8, mass: 24, tall: 1, element: .water, cause: .crush, bleeds: false, isUpright: false)
        // Animals.
        case .cat: return beast(0.9, 2.9, 0.25, tall: 0.25, .claw, beat: 18)
        case .hen: return beast(0.6, 1.7, 0.15, tall: 0.24)
        case .rabbit: return beast(0.9, 3, 0.15, tall: 0.22)
        case .monkey: return beast(1, 2.6, 0.4, tall: 0.4)
        case .fox: return beast(1, 2.9, 0.35, tall: 0.3)
        case .sheep, .goat, .alpaca: return beast(0.6, 2, 0.9, tall: 0.45, radius: 0.18, .crush)
        case .cow: return beast(0.55, 1.8, 4, tall: 0.62, radius: 0.27, .crush)
        case .buffalo: return beast(0.6, 2.4, 5, tall: 0.7, radius: 0.3, .crush)
        case .rhino: return beast(0.6, 2.5, 9, tall: 0.75, radius: 0.34, .crush, beat: 36)
        case .armadillo: return beast(0.5, 1.3, 0.4, tall: 0.2, .claw)
        case .raccoon: return beast(0.8, 2, 0.35, tall: 0.26, .claw)
        case .wolf: return beast(1.1, 3, 0.8, tall: 0.4, radius: 0.17, beat: 24)
        case .hyena: return beast(1, 2.8, 0.8, tall: 0.42, radius: 0.17, beat: 24)
        case .bear: return beast(0.7, 2.4, 5, tall: 0.75, radius: 0.28, .claw, beat: 33)
        case .rat: return beast(0.8, 2.2, 0.08, tall: 0.12)
        case .capybara: return beast(0.5, 1.7, 0.8, tall: 0.35, radius: 0.17, .bite, .both)
        case .penguin: return beast(0.4, 1.1, 0.5, tall: 0.4, .bite, .both)
        case .ostrich: return beast(1.1, 3.6, 1.5, tall: 0.85, radius: 0.18, .crush)
        case .crab: return beast(0.5, 1.2, 0.2, tall: 0.15, .claw, .both)
        case .scorpion: return beast(0.7, 1.6, 0.3, tall: 0.2, .drained)
        case .turtle: return beast(0.25, 0.5, 0.7, tall: 0.22, radius: 0.17, .bite, .both, beat: 40)
        case .crocodile: return beast(0.5, 2, 3, tall: 0.25, radius: 0.24, .bite, .both, beat: 36)
        case .snake: return beast(0.6, 1.7, 0.2, tall: 0.1, .bite, .both)
        case .frog: return beast(0.6, 1.8, 0.1, tall: 0.15, .bite, .both)
        case .piranha: return beast(1, 2.6, 0.1, tall: 0.15, .bite, .water, beat: 15)
        case .koi: return beast(0.6, 1.8, 0.1, tall: 0.15, .bite, .water)
        case .seal: return beast(0.6, 1.7, 1.4, tall: 0.3, radius: 0.19, .bite, .both)
        case .bee: return beast(1.2, 2.4, 0.02, tall: 0.1, .drained, .air, hover: 0.6, beat: 20)
        case .butterfly: return beast(0.7, 1.4, 0.02, tall: 0.1, .claw, .air, hover: 0.7)
        case .fly: return beast(1.2, 2.6, 0.02, tall: 0.1, .bite, .air, hover: 0.6)
        case .crow: return beast(1.8, 3.2, 0.15, tall: 0.2, .claw, .air, hover: 1.6, beat: 24)
        case .bat: return beast(1.6, 3, 0.1, tall: 0.15, .bite, .air, hover: 1.3, beat: 22)
        case .beetle: return beast(0.4, 0.9, 0.1, tall: 0.12)
        case .grasshopper: return beast(0.8, 2.4, 0.05, tall: 0.12)
        case .boar: return beast(0.7, 2.6, 1.6, tall: 0.42, radius: 0.2, .crush)
        case .deer: return beast(0.8, 3.3, 1.3, tall: 0.65, radius: 0.18, .crush)
        // Peoples: the townsfolk's build with small differences.
        case .orc: return folk(0.85, 2.2, 1.5)
        case .elf: return folk(0.95, 2.6, 0.85, beat: 24)
        case .dwarf: return folk(0.65, 1.7, 1.4, beat: 30)
        case .brassfolk: return folk(0.75, 1.8, 1.8, .crush, bleeds: false)
        case .crystalfolk: return folk(0.7, 1.8, 1.8, bleeds: false)
        case .candyfolk, .garlicfolk, .lemonfolk, .etchfolk, .petalfolk, .mossfolk: return folk(0.8, 2.1, 0.9, bleeds: false)
        case .tidefolk, .piranhafolk, .sealfolk, .crocodilefolk, .crabfolk, .frogfolk, .turtlefolk, .penguinfolk, .capybarafolk:
            var n = folk(k == .turtlefolk ? 0.5 : 0.75, k == .turtlefolk ? 1.2 : 2, k == .crocodilefolk || k == .sealfolk ? 1.4 : 1, k == .crocodilefolk || k == .piranhafolk ? .bite : .claw); n.element = .both; return n
        case .bearfolk, .rhinofolk, .buffalofolk, .cowfolk: return folk(0.75, 2.1, 1.8, k == .bearfolk ? .claw : .crush, beat: 30)
        case .rabbitfolk, .foxfolk, .catfolk, .wolffolk, .corgifolk, .hyenafolk: return folk(0.95, 2.6, 0.9, beat: 25)
        case .lanternfolk, .ravenfolk, .henfolk: return folk(0.8, 2.2, 0.9)
        // Monsters, spirits, the gifted and the wicked.
        case .snapbud: return folk(0.5, 1.2, 0.8, .bite, shot: .nut, bleeds: false)
        case .prismblade: return folk(1.1, 2.8, 1.1, bleeds: false, beat: 18)
        case .snailvine: return beast(0.25, 0.5, 3, tall: 0.5, radius: 0.28, .drained)
        case .cloveling: return folk(0.9, 2.2, 0.4, .crush, bleeds: false)
        case .marshmaw: return beast(0.6, 1.8, 6, tall: 0.7, radius: 0.34, .bite, .both, beat: 40)
        case .etchblob: var n = beast(0.5, 1.3, 1.5, tall: 0.35, radius: 0.22, .etch, .both); n.shot = .acid; n.range = 4; n.bleeds = false; return n
        case .bandit: return folk(0.9, 2.4, 1.1)
        case .snowman: return folk(0.5, 1.2, 1.6, .frost, shot: .snowball, bleeds: false)
        case .hexer, .necromancer, .lich: return folk(0.75, 1.8, 1, .curse, shot: .orb, bleeds: k != .lich, beat: 40)
        case .witch: return folk(0.75, 1.8, 1, .curse, shot: .bottle, beat: 40)
        case .hag: return folk(0.6, 1.9, 1.1, .curse, beat: 32)
        case .plagueDoctor: return folk(0.7, 1.8, 1, .sickness, shot: .bottle, beat: 40)
        case .lamplighter: return folk(0.8, 2, 1, .burn, shot: .fireball, beat: 36)
        case .gardener: return folk(0.8, 2.2, 1, .crush)
        case .debugger: return folk(0.9, 2.1, 1, .shock, shot: .spark)
        case .frostling: return folk(0.8, 2, 0.9, .frost, shot: .ice, bleeds: false)
        case .emberling: return folk(0.9, 2.4, 0.8, .burn, shot: .fireball, bleeds: false, beat: 36)
        case .fireElemental: return folk(0.9, 2.2, 1.5, .burn, shot: .fireball, bleeds: false, beat: 36)
        case .edgeling: return folk(1.1, 2.8, 0.8, bleeds: false, beat: 18)
        case .alien: return folk(0.8, 2, 0.8, .shock, shot: .beam, beat: 36)
        case .skeleton: return folk(0.8, 2.1, 0.6, bleeds: false)
        case .fleshbeast: return beast(0.7, 1.9, 8, tall: 0.9, radius: 0.4, .bite, beat: 33)
        case .manyeyes: var n = folk(0.7, 1.6, 2, .curse, shot: .beam, hover: 0.7, beat: 40); n.isUpright = false; return n
        case .pumpkinling: return folk(0.8, 2.2, 0.7, .bite, bleeds: false)
        case .assembler: return folk(0.6, 1.5, 3, .crush, shot: .cog, bleeds: false, beat: 33)
        case .wyrm: return giant(2.2, 3.8, 45, tall: 14.5, radius: 3, .bite, .air, hover: 2.6, shot: .fireball)
        case .fairy: return folk(1, 2.4, 0.1, .hand, shot: .spark, hover: 0.8, beat: 33)
        case .unicorn: return beast(1.1, 3.8, 3, tall: 0.8, radius: 0.24, .claw)
        case .rudeSkull: return folk(1.2, 2.6, 0.4, .bite, bleeds: false, hover: 0.6)
        case .fireSkull: return folk(1.2, 2.6, 0.4, .burn, shot: .fireball, bleeds: false, hover: 0.6, beat: 36)
        case .ghost, .wraith: return folk(0.8, 2, 0.1, .drained, bleeds: false, hover: 0.2, beat: 33)
        case .banshee: return folk(0.9, 2.3, 0.2, .drained, bleeds: false, hover: 0.35, beat: 33)
        case .antBlue, .antGreen, .antBlack, .antRed: return beast(0.9, 1.9, 0.2, tall: 0.18, .bite, beat: 20)
        case .sandSpider: var n = beast(0.9, 2.4, 3, tall: 0.5, radius: 0.34, .bite); n.shot = .web; n.range = 5; return n
        case .worm: return giant(1.3, 2.4, 30, tall: 1.2, radius: 0.6, .bite)
        case .intern: return folk(0.8, 2.6, 1, .crush)
        case .handOfGod: return giant(1.4, 2.6, 50, tall: 2.4, radius: 0.9, bleeds: false)
        case .giantCrab: return giant(1, 2, 40, tall: 1.6, radius: 1.1, .claw, .both)
        case .giftbot: return folk(0.9, 2, 1.4, .shock, bleeds: false)
        case .vampire: return folk(1, 2.9, 1, .bite, beat: 22)
        case .hoppingVampire: return folk(0.8, 1.9, 1, .drained)
        case .werewolf: return folk(1.1, 3.1, 1.8, beat: 20)
        case .mummy: return folk(0.5, 1.1, 1.2, .crush, bleeds: false, beat: 36)
        case .gargoyle: return folk(1.2, 2.4, 2.5, .claw, bleeds: false, hover: 1.5)
        case .mothman: return folk(1.2, 2.8, 1.2, .claw, hover: 1.3)
        case .mimic: return beast(0.7, 2, 1.8, tall: 0.45, radius: 0.22, .bite)
        case .siren: var n = folk(0.6, 1.5, 1, .drained); n.element = .both; return n
        // The city's own.
        case .mossling, .paperling: return folk(0.7, 1.8, 0.4, .crush, bleeds: false)
        // Twelve storeys to the crest, allowing the coils to reach beyond the trunk.
        case .deepOne: return giant(0.7, 1.9, 90, tall: 19.33, radius: 12, .drowning, .both)
        case .yellowKing: return giant(0.7, 1.9, 40, tall: 8.33, radius: 0.94)
        case .tidespawn: return beast(0.7, 1.9, 1, tall: 0.5, .drowning, .both)
        case .courtier: return folk(0.7, 1.9, 1)
        case .spark: return folk(1.4, 3.2, 0.05, .shock, shot: .spark, bleeds: false, hover: 0.5, beat: 33)
        case .rustmite: return beast(0.8, 1.7, 0.2, tall: 0.18, .etch, beat: 20)
        case .coolantSlug: var n = beast(0.3, 0.6, 1.2, tall: 0.3, radius: 0.2, .frost); n.shot = .ice; n.range = 4; n.bleeds = false; return n
        case .fanbird, .gliderling: return beast(1.6, 3, 0.3, tall: 0.3, .claw, .air, hover: 1.4)
        case .cableSnake: return beast(0.7, 1.9, 0.5, tall: 0.14, .shock)
        case .clockGoose: return beast(0.6, 1.8, 0.5, tall: 0.4, .crush, .both)
        case .sweeper, .tumbler: return beast(0.8, 2.2, 0.8, tall: 0.35, radius: 0.18, .crush)
        case .drone: var n = beast(1.6, 3, 0.3, tall: 0.2, .shock, .air, hover: 1.6); n.shot = .spark; n.bleeds = false; return n
        case .inkbeast: var n = beast(0.9, 2.3, 3, tall: 0.6, radius: 0.28, .bite); n.shot = .acid; n.bleeds = false; return n
        case .walkingTree: return giant(0.7, 1.3, 40, tall: 2.6, radius: 0.5, bleeds: false)
        case .walkingHouse: return giant(0.9, 1.7, 70, tall: 2.6, radius: 1, bleeds: false)
        case .glitched: return folk(1, 2.4, 1, .shock)
        case .mycel: return folk(0.6, 1.4, 1, .sickness, bleeds: false)
        // What walks at night.
        case .wendigo: return folk(1.1, 3.1, 1.8, .bite, beat: 24)
        case .ghoul, .chupacabra: return folk(0.9, 2.5, 0.9, .bite, beat: 24)
        case .shapeshifter: return folk(0.9, 2.5)
        case .foxSpirit: return beast(1.2, 3.2, 0.5, tall: 0.4, .drained)
        case .headlessRider: return beast(1.2, 3.8, 4, tall: 1.1, radius: 0.26, .claw)
        case .fleshGolem: return giant(0.8, 1.6, 22, tall: 1.4, radius: 0.4)
        case .scarecrow: return folk(0.7, 2, 0.5, bleeds: false)
        case .yeti: return folk(0.8, 2.3, 5, .crush, shot: .snowball, beat: 33)
        case .kraken: return giant(1, 2.2, 90, tall: 8.6, radius: 2, .crush, .water)
        case .gorgon: return folk(0.7, 1.9, 1.1, .curse, shot: .orb, beat: 45)
        case .krampus: return folk(0.9, 2.4, 2.2, .crush)
        case .leech: return beast(0.4, 1, 0.1, tall: 0.1, .drained, .both)
        case .mosquito: return beast(1.2, 2.4, 0.02, tall: 0.1, .drained, .air, hover: 0.6, beat: 22)
        default: return folk() } }

    // Written once, before anyone reads it.
    nonisolated(unsafe) static let all: UnsafeMutablePointer<Nature> = { let p = UnsafeMutablePointer<Nature>.allocate(capacity: 256); for k in 0..<256 { (p + k).initialize(to: BodyKind(rawValue: UInt8(k)).map(of) ?? Nature()) }; return p }()
}
extension BodyKind {
    /// Not a being: a part torn off, a crumb, or something in flight.
    var isThing: Bool { self == .limb || self == .debris || self == .round }
}

/// How each thing flies and what it does to whoever it meets.
struct Flight { var speed: Float, gravity: Float = 0, cause = Wound.bullet, blast: Float = 0, holds: UInt8 = 0, lift: Float = 0, glow: Float = 0
    static func of(_ s: Shot) -> Flight { switch s {
        case .arrow: Flight(speed: 9, gravity: 10)
        case .spear: Flight(speed: 7, gravity: 10)
        case .bomb: Flight(speed: 6, gravity: 10, cause: .blast, blast: 1.6)
        case .stone: Flight(speed: 6, gravity: 10, cause: .crush)
        case .bolt: Flight(speed: 18)
        case .bullet: Flight(speed: 26)
        case .shell: Flight(speed: 22, blast: 0.42)
        case .fireball: Flight(speed: 7, cause: .burn, blast: 0.7, glow: 1)
        case .ice: Flight(speed: 8, cause: .frost, holds: 15, glow: 0.3)
        case .orb: Flight(speed: 5, cause: .curse, glow: 0.7)
        case .spark: Flight(speed: 14, cause: .shock, holds: 6, glow: 1)
        case .acid: Flight(speed: 6, gravity: 10, cause: .etch, blast: 0.4)
        case .web: Flight(speed: 7, gravity: 10, cause: .hand, holds: 90)
        case .nut: Flight(speed: 7, gravity: 10)
        case .bubble: Flight(speed: 3, gravity: -0.2, cause: .drowning, holds: 40, lift: 2.4)
        case .cog: Flight(speed: 9, gravity: 10, cause: .claw)
        case .beam: Flight(speed: 24, cause: .shock, glow: 1)
        case .snowball: Flight(speed: 6, gravity: 10, cause: .frost)
        case .bone: Flight(speed: 6, gravity: 10, cause: .crush)
        case .bottle: Flight(speed: 5, gravity: 10, cause: .etch, blast: 0.6) } } }
