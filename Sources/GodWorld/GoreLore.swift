import VoxelEngine
import WorldSim

extension GoreDomain {
    public static let entries: [Entry] = [
        Entry(.status, "bleeding", "Bleeding", "Leaves a line that anybody could follow, and somebody will.") { $0.tags = [.bloody]; $0.times = [.pace: 0.9, .damage: 0.9]; $0.affects = ["status.pale", "status.scenting"]
            $0.rules = [Rule(.always, if: [.ground(.frost, above: 0.4)], .cure("bleeding"), .mood(0.02, "The cold stopped it.")), Rule(.always, if: [.me(.hot)], .cure("bleeding")), Rule(.to(.healed), .cure("bleeding")), Rule(.always, if: [.ground(.water, above: 0.3)], .ground(.blood, 0.05, radius: 1))]
            $0.ending = [.mood(0.02, "It stopped by itself.")] },
        Entry(.status, "pale", "Pale", "The colour of paper, and about as strong.") { $0.times = [.damage: 0.7, .pace: 0.8, .fertility: 0.6]; $0.add = [.will: -2]; $0.affectedBy = ["status.bleeding"]
            $0.rules = [Rule(.to(.ate), if: [.chance(0.4)], .cure("pale")), Rule(.to(.healed), .cure("pale")), Rule(.always, if: [.chance(0.02)], .afflict("asleep", 6))]; $0.ending = [.mood(0.05, "Some colour came back."), .need(.sleep, -0.2)] },
        Entry(.status, "bloodied", "Blood on it", "Not its own, it says.") { $0.tags = [.bloody]; $0.add = [.charm: -3]
            $0.rules = [Rule(.always, if: [.ground(.water, above: 0.2)], .cure("bloodied")), Rule(.always, if: [.chance(0.3)], .ground(.blood, 0.03, radius: 0)), Rule(.always, if: [.age(.greatRain)], .cure("bloodied")), Rule(.by(.talked), if: [.chance(0.2)], .other(.feel(-0.1)))] },
        Entry(.status, "gravebound", "With a spade", "Somebody has to do it, and it knew them.") { $0.urges = ["gore.bury": 1]; $0.regard = [.undead: -0.3]; $0.affectedBy = ["status.bleeding", "landmark.grave"]; $0.affects = ["landmark.grave", "species.ghoul"]; $0.rules = [Rule(.by(.buried), .feel(0.05), .cure("gravebound"))] },
        Entry(.status, "scenting", "Nose down", "Something red went this way.") { $0.urges = ["gore.follow": 1]; $0.times = [.pace: 1.15, .sight: 1.3]; $0.affectedBy = ["status.bleeding", "landmark.grave"]; $0.rules = [Rule(.always, if: [.ground(.water, above: 0.5)], .cure("scenting")), Rule(.to(.ate), .mood(0.1, "Free food."))] },
        Entry(.trait, "onearm", "One arm", "Claps very quietly.") { $0.group = "Wounds"; $0.times = [.damage: 0.7, .accuracy: 0.8, .haste: 0.8]; $0.affects = ["trait.brassarm"]; $0.affectedBy = ["trait.brassarm", "trait.regenerates"]; $0.rules = [Rule(.by(.killed), .mood(0.2, "With one hand."), .renown(3)), Rule(.to(.maimed), .afflict("pale", 40))] },
        Entry(.trait, "oneleg", "One leg", "Always arrives, eventually.") { $0.group = "Wounds"; $0.times = [.pace: 0.55]; $0.add = [.stealth: -2]; $0.affects = ["trait.brassleg"]; $0.affectedBy = ["trait.brassleg", "trait.regenerates"]; $0.rules = [Rule(.seen(.battle), .mood(-0.1, "Again without me.")), Rule(.to(.maimed), .afflict("pale", 40))] },
        Entry(.trait, "brassarm", "Brass arm", "Opens any jar. Closes some for ever.") { $0.group = "Wounds"; $0.rarity = .rare; $0.tags = [.metal]; $0.times = [.damage: 1.2]; $0.affects = ["trait.onearm"]; $0.affectedBy = ["trait.onearm"]; $0.rules = [Rule(.to(.struck), .health(-10, .shock), .afflict("charged", 20)), Rule(.always, if: [.ground(.water, above: 0.5), .chance(0.02)], .mood(-0.05, "It squeaks again."))] },
        Entry(.trait, "brassleg", "Brass leg", "You hear it coming: step, clink.") { $0.group = "Wounds"; $0.rarity = .rare; $0.tags = [.metal]; $0.times = [.pace: 0.95]; $0.add = [.armour: 4, .stealth: -3]; $0.affects = ["trait.oneleg"]; $0.affectedBy = ["trait.oneleg"]; $0.rules = [Rule(.to(.struck), .health(-10, .shock), .afflict("charged", 20)), Rule(.always, if: [.ground(.water, above: 0.5), .chance(0.02)], .mood(-0.05, "It squeaks again."))] },
        Entry(.landmark, "grave", "Grave", "Quiet neighbours, as a rule.") { $0.tags = [.stone]; $0.affects = ["species.ghoul", "status.gravebound", "species.lich"]; $0.affectedBy = ["species.ghoul", "status.gravebound"] }]
    public static let urges: [Urge] = [
        Urge("gore.bury", "Burying", "Nobody should lie about like that.", .wish, weight: 6, rest: 5, common: false),
        Urge("gore.follow", "Following a smell", "Red, fresh, that way.", .pressing, weight: 5, rest: 8, common: false)]
}
