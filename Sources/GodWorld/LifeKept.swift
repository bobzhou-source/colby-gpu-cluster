import Foundation
import simd
import VoxelEngine
import WorldSim

/// Animals that belong to somebody: `Soul.owner` is a person's own, `Soul.keeper` a village's herd. People of any shape are never owned.
extension Realm {
    public func isKept(_ id: BodyID) -> Bool { guard let s = souls[id] else { return false }; return s.owner != nil || s.keeper != nil || part(LifeDomain.self).waits[id] != nil }
    /// Whose own animals these are, and which ones go with a village's herd; those alive, in a fixed order.
    public func animals(of id: BodyID) -> [BodyID] { part(LifeDomain.self).pets[id]?.filter { isAlive($0) && souls[$0]?.owner == id } ?? [] }
    public func herd(of village: Ref) -> [BodyID] { part(LifeDomain.self).flocks[village]?.filter { isAlive($0) && souls[$0]?.keeper == village } ?? [] }
    /// The village an animal comes home to: its herd's, or its person's.
    public func village(ofKept id: BodyID) -> Ref { guard let s = souls[id] else { return 0 }; return s.keeper ?? s.owner.flatMap { souls[$0]?[.village] } ?? 0 }
}
extension Species {
    /// Lives in a herd on what grows, walks on dry land and is no larger than a cow: an animal people can keep for what it gives.
    public var isLivestock: Bool { !isSapient && isHerd && habitat == .land && rank <= 4 && !diet.isEmpty && diet.isDisjoint(with: [.meat, .carrion, .ownKind, .fish, .blood]) && Lore.byKind[.species]?[id]?.tags.contains(.beast) == true }
    /// Comes to see people of its own accord.
    public var isCompanion: Bool { !isSapient && Lore.byKind[.species]?[id]?.urges["life.visit"] ?? 0 > 0 }
}
extension LifeDomain {
    /// The herd that goes with a village: those alive, in a fixed order.
    func herd(of v: Ref, _ r: Realm) -> [BodyID] { r.herd(of: v) }
    /// Whether these people could take this one home: wild, hale enough to walk, the kind that lives in herds on grass, and nobody they are related to or friends with.
    func canKeep(_ id: BodyID, for v: Ref, _ r: Realm) -> Bool { guard let s = r.souls[id], r.isAlive(id), !r.isKept(id), !s.isEgg, isBeast(s), s[.village] == 0, s.turnsBack == nil, !r.held.contains(id), !buried.contains(id), Lore.species[s.species]?.isLivestock == true, grudges[id] == nil, r.groups[v].map({ $0.kind == .village && $0.ended == nil }) == true else { return false }
        guard let of = (r.groups[v]?.leader ?? r.members[v]?.first).flatMap({ r.souls[$0]?.species }), let folk = Creature.of[of] else { return true }; return Lore.species[s.species]?.uplifted != of && !folk.friends.contains(s.species) }
    /// Into a village's herd. `who` brings it: it walks behind that one until they are home.
    func keep(_ id: BodyID, by v: Ref, _ who: BodyID?, _ r: Realm) { guard r.isAlive(id), let s = r.souls[id], isBeast(s), r.groups[v]?.kind == .village, r.groups[v]?.ended == nil else { return }; take(id, owner: nil, keeper: v, r); if let who { led[id] = Led(who: who) } }
    /// Nobody's any more: it goes wild again.
    func release(_ id: BodyID, _ r: Realm) { guard r.isKept(id) else { return }; take(id, owner: nil, keeper: nil, r) }
    /// Writes down whose it is from now on. The company it kept before is not its company any more.
    func take(_ id: BodyID, owner: BodyID?, keeper: Ref?, _ r: Realm) { guard let s = r.souls[id] else { return }; r.heed(.being(id))
        if let o = s.owner { pets[o]?.removeAll { $0 == id } }; if let v = s.keeper { flocks[v]?.removeAll { $0 == id } }
        r.souls[id]!.owner = owner; r.souls[id]!.keeper = keeper; led[id] = nil; waits[id] = nil; aims[id] = nil
        if let owner { pets[owner, default: []].append(id); pets[owner]!.sort() }; if let keeper { flocks[keeper, default: []].append(id); flocks[keeper]!.sort() }
        if s[.family] != 0 { r.join(id, .family, 0) } }
}
