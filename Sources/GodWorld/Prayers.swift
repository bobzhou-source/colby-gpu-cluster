import Foundation
import simd
import VoxelEngine
import WorldSim

// What people ask of you when their own hands are not enough, and what becomes of them when you do, or do not.

/// Something somebody is asking of you right now.
public struct Prayer: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case fire, foes, hunger, illness, death, drought, war, child, grudge, small }
    public var id: Ref, kind: Kind, asker: BodyID, village: Ref, words: String, power: String?, place: SIMD2<Float>, since: Double
    /// Who has knelt for it besides the one who asks.
    public var with: [BodyID] = []
    public var others: Int { with.count }
    /// Whom it is about: the sick child, the dead one, the enemy, the other half of a couple.
    var about: BodyID?
    /// Your last deed there that helps with this, and since when it does.
    var helped: Int?, helpedAt: Double?
    /// The plate was put away. They go on praying.
    public var isIgnored = false
}

/// A prayer as the screen shows it.
public struct PrayerSight: Sendable, Equatable, Identifiable {
    public var id: Ref, words: String, name: String, line: String, power: String?, powerName: String?, subject: Subject, place: SIMD2<Float>
    /// The same as in `Happening`.
    public var portrait: UInt8?, look: UInt16?, coat: UInt32?, metal: UInt32?
    public var isGrave: Bool, isIgnored: Bool
    public init(id: Ref, words: String, name: String, line: String, power: String? = nil, powerName: String? = nil, subject: Subject, place: SIMD2<Float>, portrait: UInt8? = nil, look: UInt16? = nil, coat: UInt32? = nil, metal: UInt32? = nil, isGrave: Bool = false, isIgnored: Bool = false) {
        (self.id, self.words, self.name, self.line, self.power, self.powerName, self.subject, self.place) = (id, words, name, line, power, powerName, subject, place)
        (self.portrait, self.look, self.coat, self.metal, self.isGrave, self.isIgnored) = (portrait, look, coat, metal, isGrave, isIgnored)
    }
}

extension Prayer.Kind {
    /// A life hangs on it.
    var isGrave: Bool { switch self { case .fire, .foes, .hunger, .illness, .death: true; default: false } }
}

extension Realm {
    /// What is asked of you, the gravest first.
    public var prayers: [Prayer] { part(HandDomain.self).prayers }
}

extension Desk {
    /// The same as `view.prayers`.
    public var prayers: [PrayerSight] { mail.withLockUnchecked { $0.view.prayers } }
    /// Puts the plate away, also while the world stands still. The prayer itself goes on.
    public func ignorePrayer(_ id: Ref) { mail.withLockUnchecked { m in
        m.ignored.append(id)
        for i in m.view.prayers.indices where m.view.prayers[i].id == id { m.view.prayers[i].isIgnored = true }
    } }
}

extension HandDomain {
    func ignore(_ ids: [Ref]) { for i in prayers.indices where ids.contains(prayers[i].id) { prayers[i].isIgnored = true } }

    func sights(_ r: Realm) -> [PrayerSight] {
        prayers.compactMap { x in
            guard let s = r.souls[x.asker], let b = r.people.being(x.asker) else { return nil }
            let town = r.groups[x.village]?.name, crowd = x.others == 0 ? nil : "with \(Self.few(x.others)) \(x.others == 1 ? "other" : "others")"
            let wear = r.builds[x.asker]
            return PrayerSight(id: x.id, words: x.words, name: s.displayName, line: [town, crowd].compactMap { $0 }.joined(separator: ", ").capitalizedFirst,
                power: x.power, powerName: x.power.flatMap { p in Realm.powers.first { $0.id == p }?.name },
                subject: .being(x.asker), place: SIMD2(b.place.x, b.place.y), portrait: b.kind.rawValue, look: b.look,
                coat: wear.flatMap { $0.coat == 0 ? nil : $0.coat }, metal: wear.flatMap { $0.metal == 0 ? nil : $0.metal },
                isGrave: x.kind.isGrave, isIgnored: x.isIgnored)
        }
    }
}
