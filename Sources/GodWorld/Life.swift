import Foundation
import simd
import VoxelEngine
import WorldSim

public final class LifeDomain: Domain {
    public static let name = "life", powers: [Power] = []
    public static let species: [Species] = [
        Species("human", .civilian, [.fruit, .grain, .meat, .fish, .mushrooms]) { $0.isSapient = true; $0.isHerd = true; $0.rank = 4; $0.undead = "zombie"; $0.drops = [.bones: 1] },
        Species("wolf", .wolf, [.meat, .carrion]) { $0.isHerd = true; $0.rank = 5; $0.biomes = [.mosswood, .frostrack]; $0.uplifted = "wolffolk"; $0.drops = [.hide: 1, .bones: 1] }]
    public static let entries: [Entry] = [
        Entry(.species, "human", "Townsfolk", "Lives in the machines and complains about the fans.") { $0.tags = [.living, .person]; $0.regard = [.monster: -0.6, .undead: -0.6, .wolfish: -0.3] },
        Entry(.species, "wolf", "Wolf", "Knows every short cut behind the racks.") { $0.tags = [.living, .beast, .wolfish]; $0.add = [.damage: 8, .health: -20]; $0.times = [.pace: 1.3]; $0.regard = [.person: -0.2, .wolfish: 0.4]; $0.urges = ["life.hunt": 1]
            // Blood on the ground makes it hungry.
            $0.rules = [Rule(.always, if: [.ground(.blood, above: 0.1)], .need(.food, -0.05))] }]
    public static let urges: [Urge] = [
        Urge("life.wander", "Strolling", "Nothing in particular, over there.", .idle),
        Urge("life.hunt", "Hunting", "Something smaller smells good.", .daily, weight: 3, common: false, if: [.need(.food, below: 0.5)])]
    public init() {}
    public func step(_ r: Realm) {}
    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { switch urge {
        case "life.wander": if r.dice.roll() < 0.1 { return .done }; if r.souls[id]?.urge == urge, r.dice.roll() < 0.8 { return .going }
            guard let p = r.place(id), let q = r.people.footing(near: p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 8) else { return .failed }; r.people.order(id, .go(q, run: false)); return .going
        case "life.hunt": guard let p = r.place(id), let me = r.souls[id], let rank = Lore.species[me.species]?.rank else { return .failed }; var prey: BodyID?, best = Float.infinity
            r.people.near(p, r.stats(id)[.sight]) { b in if let s = r.souls[b.id], s.species != me.species, (Lore.species[s.species]?.rank ?? 99) < rank, r.isAlive(b.id) { let d = simd_distance(SIMD2(b.place.x, b.place.y), p); if d < best { best = d; prey = b.id } }; return true }
            guard let prey else { return .failed }; r.people.order(id, .attack(prey)); if best < 0.8 { r.harm(prey, r.stats(id)[.damage], .bite, by: id) }; if !r.isAlive(prey) { r.souls[id]?[.food] = 1; r.tell(Tiding(.ate, id, by: prey, at: p)); return .done }; return .going
        default: return .failed } }
}
