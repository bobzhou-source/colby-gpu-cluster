import Foundation
import simd

/// What an age does to the world. Its effect on the living is its `Entry` of kind `.age`, which everybody bears while it lasts.
public struct Climate: Sendable {
    /// Degrees added everywhere; how fast wild plants and fields grow where there is water and no snow, see `LandDomain.yield`; how fast fire runs.
    public var warmth: Float = 0, growth: Float = 1, crops: Float = 1, fire: Float = 1
    /// Clouds by weight, and calendar units between two of them over a middling world.
    public var clouds: [(String, Float)] = [], every: Float = 24
    /// How long it lasts by itself, in years.
    public var years = 20.0
    /// Colour of its light and of its line in the chronicle.
    public var tint: UInt32 = 0xF3CF55 }
public extension Age {
    var climate: Climate { Self.climates[self]! }
    private static let climates: [Age: Climate] = Dictionary(uniqueKeysWithValues: allCases.map { a in (a, { () -> Climate in switch a {
        case .morning: Climate(clouds: [("seedcloud", 3), ("raincloud", 17), ("snowcloud", 0.4)], every: 9.5, years: 24)
        case .longNoon: Climate(warmth: 26, growth: 0.9, crops: 0.9, fire: 1.6, clouds: [("raincloud", 1), ("embercloud", 0.4)], every: 60, years: 16, tint: 0xF2A03A)
        case .blackout: Climate(warmth: -6, growth: 0.5, crops: 0.4, clouds: [("raincloud", 7.2), ("sootcloud", 1), ("thundercloud", 1)], every: 15.6, years: 12, tint: 0x4A4F7A)
        case .greatRain: Climate(warmth: -4, growth: 2, crops: 1.4, fire: 0.3, clouds: [("raincloud", 12), ("thundercloud", 3)], every: 4, years: 16, tint: 0x5F9AC9)
        case .twinMoons: Climate(growth: 0.6, crops: 0.9, clouds: [("raincloud", 8), ("straycloud", 1)], every: 11, years: 16, tint: 0xC9C6F2)
        case .overclock: Climate(warmth: 18, growth: 0.8, fire: 1.5, clouds: [("tempercloud", 4), ("embercloud", 2), ("soldercloud", 0.6), ("thundercloud", 1)], every: 16, years: 14, tint: 0xD1493F)
        case .strayMagic: Climate(growth: 1.2, crops: 1.1, clouds: [("straycloud", 6), ("seedcloud", 2), ("raincloud", 11)], every: 7.3, years: 18, tint: 0xA35BC9)
        case .deepFreeze: Climate(warmth: -60, growth: 0.5, crops: 0.5, fire: 0.6, clouds: [("snowcloud", 6)], every: 14, years: 14, tint: 0xDCEFF5)
        case .smog: Climate(warmth: 6, growth: 0.6, crops: 0.6, clouds: [("sootcloud", 6), ("etchcloud", 1), ("raincloud", 4.8)], every: 8.1, years: 14, tint: 0x8A8F98)
        case .yellowSign: Climate(warmth: -38, growth: 0.2, crops: 0.2, clouds: [("snowcloud", 3), ("straycloud", 2), ("sootcloud", 1)], every: 20, years: 10, tint: 0xD9B437) } }()) }) }

/// The twelve months, ten seconds each at normal speed, named after chores. The year begins on a spring morning, so the first is May.
public enum Month { public static let names = ["Filter Change", "Long Cable", "Patchwork", "Backup", "Harvest", "Fan Song", "Last Lamp", "Standby", "Dusting", "Defrost", "First Bloom", "Humming"]
    /// The same months as everybody else calls them.
    public static let common = ["May", "June", "July", "August", "September", "October", "November", "December", "January", "February", "March", "April"] }
public extension Realm {
    /// 0...11.
    var month: Int { Int((years * 12).rounded(.down)) % 12 }
    var monthName: String { Month.names[month] } }

extension SkyDomain {
    static let ageEntries: [Entry] = [
        Entry(.age, "morning", "Morning", "Mild air, long breakfasts, and hardly anybody storms anything.") { $0.tags = []; $0.add = [.loyalty: 15, .diplomacy: 2]; $0.times = [.fertility: 1.15]; $0.affects = ["biome.meadow", "biome.blossom", "weather.seedcloud", "weather.raincloud"]; $0.affectedBy = ["age.yellowSign"]
            $0.rules = [Rule(.to(.aged), .mood(0.3, "The light is so good today."), .cure("angry")), Rule(.to(.dawn), if: [.chance(0.3)], .mood(0.05, "Birds. Actual birds."))] },
        Entry(.age, "longNoon", "Long Noon", "The sun has found a comfortable spot and will not be moved.") { $0.times = [.puff: 0.85]; $0.affects = ["biome.fanDunes", "biome.drywire", "biome.brightgrove", "ground.fire", "weather.embercloud", "growth.tree"]
            // What the heat does depends on the ground; see `LandDomain.tread`.
            $0.rules = [Rule(.always, if: [.me(.wet), .chance(0.3)], .cure("wet")), Rule(.to(.aged), if: [.me(.person), .not(.me(.hot))], .mood(-0.1, "I have sweated through my HAT."))] },
        Entry(.age, "blackout", "Blackout", "Somebody tripped over the plug of the sky.") { $0.times = [.sight: 0.5, .accuracy: 0.7]; $0.add = [.stealth: 2, .loyalty: -5]; $0.affects = ["biome.nightGarden", "growth.wheat", "weather.sootcloud", "weather.thundercloud"]
            $0.rules = [Rule(.always, if: [.not(.me(.dark)), .not(.me(.undead)), .chance(0.05)], .need(.safety, -0.08)), Rule(.always, if: [.me(.undead), .chance(0.1)], .health(2, .curse)), Rule(.to(.aged), if: [.me(.person)], .mood(-0.2, "Who turned that off?"))] },
        Entry(.age, "greatRain", "Great Rain", "It says forty minutes. It has said so for years.") { $0.times = [.pace: 0.95]; $0.affects = ["biome.reedmarsh", "biome.cableJungle", "biome.toadstool", "biome.abyssShore", "weather.raincloud", "weather.thundercloud", "ground.fire"]
            $0.rules = [Rule(.always, if: [.not(.indoors), .chance(0.08)], .afflict("wet", 12)), Rule(.always, if: [.me(.person), .chance(0.004)], .mood(-0.08, "My other boots are wet too."))] },
        Entry(.age, "twinMoons", "Twin Moons", "The second one is on loan.") { $0.add = [.charm: 1, .spark: 5]; $0.times = [.sight: 1.1]; $0.affects = ["biome.glasswood", "growth.moonstone", "weather.straycloud"]
            $0.rules = [Rule(.to(.fullMoon), if: [.me(.wolfish)], .afflict("angry", 30)), Rule(.to(.dusk), if: [.me(.person), .chance(0.2)], .afflict("dreaming", 20), .need(.company, 0.1)), Rule(.always, if: [.me(.magic), .night], .health(1, .curse))] },
        Entry(.age, "overclock", "Overclock", "Everything runs a third faster and half as polite.") { $0.times = [.haste: 1.25, .hunger: 1.25, .damage: 1.1]; $0.add = [.loyalty: -25, .diplomacy: -3]; $0.affects = ["biome.emberfield", "weather.tempercloud", "weather.embercloud", "weather.soldercloud"]
            $0.rules = [Rule(.always, if: [.me(.person), .not(.trait("peaceful")), .chance(0.004)], .afflict("angry", 25), .mood(-0.05, "Everyone is walking so SLOWLY.")), Rule(.always, if: [.me(.mechanical)], .need(.current, 0.05))] },
        Entry(.age, "strayMagic", "Stray Magic", "It got out of the lamp and does not want to go back.") { $0.add = [.spark: 15, .wits: 1, .mutation: 0.05]; $0.affects = ["biome.lanternHollow", "biome.portfield", "biome.sweetworks", "weather.straycloud", "ground.magic"]
            $0.rules = [Rule(.always, if: [.chance(0.01)], .ground(.magic, 0.15, radius: 1)), Rule(.always, if: [.me(.mage), .chance(0.05)], .afflict("inspired", 20)), Rule(.to(.aged), .mood(0.15, "My hat just said hello."))] },
        Entry(.age, "deepFreeze", "Deep Freeze", "The sky has been left on the lowest setting.") { $0.times = [.pace: 0.9, .fertility: 0.7]; $0.affects = ["biome.frostrack", "weather.snowcloud", "ground.snow", "ground.ice", "growth.wheat"]
            // The ground does the freezing, so whoever finds a warm spot is warm.
            $0.rules = [Rule(.always, if: [.me(.cold), .chance(0.2)], .health(1, .frost)), Rule(.always, if: [.me(.person), .chance(0.003)], .mood(-0.1, "I can no longer feel my opinions."))] },
        Entry(.age, "smog", "Smog", "The fans gave up and now it all just hangs there.") { $0.times = [.sight: 0.75, .fertility: 0.85]; $0.add = [.loyalty: -8]; $0.affects = ["biome.rustland", "biome.oldServers", "weather.sootcloud", "weather.etchcloud"]
            $0.rules = [Rule(.always, if: [.me(.living), .not(.indoors), .chance(0.006)], .afflict("coughing", 20)), Rule(.always, if: [.me(.thief), .chance(0.02)], .mood(0.05, "Nobody can see anything. Lovely.")), Rule(.always, if: [.chance(0.004)], .ground(.taint, 0.08, radius: 1))] },
        Entry(.age, "yellowSign", "Yellow Sign", "Cold and dark, and a play is on that nobody has ordered.") { $0.times = [.sight: 0.7]; $0.add = [.will: -2, .loyalty: -15]; $0.tags = []; $0.affects = ["biome.carcosa", "weather.snowcloud", "trait.born.carcosa", "ground.snow", "age.morning"]
            // Morning always follows; see the clock.
            $0.rules = [Rule(.always, if: [.me(.person), .not(.trait("strongminded")), .not(.indoors), .chance(0.002)], .afflict("mad", 20)), Rule(.always, if: [.me(.child), .not(.indoors), .chance(0.004)], .gain("born.carcosa"), .mood(-0.2, "There is a lake. It knows my name.")), Rule(.always, if: [.not(.me(.cursed)), .chance(0.02)], .need(.belief, -0.05), .need(.warmth, -0.05))] }] }
