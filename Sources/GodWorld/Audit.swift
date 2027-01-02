import Foundation
import WorldSim

/// What really happened in a long run, for judging the mechanics: populations, goods, groups, and how often each event, rule and urge came true. Only the capture harness turns it on.
struct Audit {
    var events: [String: Int] = [:], samples: [[String: Any]] = []
    mutating func hear(_ t: Tiding, _ r: Realm) {
        let who = t.who.flatMap { r.souls[$0]?.species } ?? ""
        func add(_ key: String) { events[key, default: 0] += 1 }
        if t.event == .born, t.word == "placed" { return add("placed.\(who)") }
        add(t.event.rawValue)
        switch t.event {
        case .born, .hatched, .grew, .starved: add("\(t.event).\(who)")
        case .died: let cause = t.cause.map { "\($0)" } ?? "age"; add("died.\(who).\(cause)")
            // Of people also: how old, and on their own land or out of it.
            if let id = t.who, let s = r.souls[id], r.has(id, tag: .person) { let isHome = s[.village] != 0 && (t.at ?? r.place(id)).flatMap { r.land.index($0) }.map { r.land.owner[$0] == s[.village] } ?? false
                add("fate.\(who).\(s.isGrown ? "grown" : "child").\(isHome ? "home" : "away").\(cause)") }
        case .killed: add("killed.\(who) by \(t.other.flatMap { r.souls[$0]?.species } ?? "?")")
            // And by whom, in what state, and doing what. A killer already dead is somebody's blood or a curse going off.
            if let id = t.who, let o = t.other, let s = r.souls[id], let x = r.souls[o], r.has(id, tag: .person) {
                let by = r.has(o, tag: .monster) ? "monster" : !r.has(o, tag: .person) ? "beast" : s[.village] != 0 && s[.village] == x[.village] ? "neighbour" : "stranger"
                let state = !r.isAlive(o) ? "dead" : ["mad", "raging", "tantrum", "angry"].first { r.has(status: $0, o) } ?? (r.isAtWar(s[.kingdom], x[.kingdom]) ? "war" : r.has(o, tag: .cruel) ? "cruel" : "calm")
                add("killer.\(who).\(s.isGrown ? "grown" : "child").\(by).\(state).\(x.urge)") }
        case .blast: add("blast.\(t.word.isEmpty ? "plain" : t.word).\(t.other.map { r.isAlive($0) ? "alive" : "dead" } ?? "nobody")")
        case .founded, .ended, .spell, .disaster, .built, .made, .ruined, .plotted, .aged, .harvested, .gave: if !t.word.isEmpty { add("\(t.event).\(t.word)") }
        case .turned: add("turned.\(t.word) to \(who)")
        default: break
        }
    }
}

extension Desk {
    /// Only while the driver is stepped by hand: the world belongs to its queue otherwise.
    public func startAudit() { realm?.audit = Audit() }
    public func sampleAudit() { realm?.sampleAudit() }
    public func auditReport() throws -> Data {
        guard let r = realm, let a = r.audit else { return Data() }
        func told(_ h: Happening) -> String { "\(String(format: "%.1f", h.year)) [\(h.section)] \(h.text)" }
        return try JSONSerialization.data(withJSONObject: ["samples": a.samples, "events": a.events, "rules": r.tally, "counts": r.counts,
            "story": r.history.filter(\.isNews).map(told), "asides": r.history.filter { !$0.isNews }.map(told)], options: [.prettyPrinted, .sortedKeys])
    }
}

extension Realm {
    func sampleAudit() {
        guard audit != nil else { return }
        func count<S: Sequence>(_ keys: S) -> [String: Int] where S.Element == String { keys.reduce(into: [:]) { $0[$1, default: 0] += 1 } }
        let alive = souls.filter { !dead.contains($0.key) && !$0.value.isEgg }, folk = alive.filter { thinker?($0.key) ?? false }
        func mean(_ x: [Float]) -> Double { x.isEmpty ? 0 : Double(x.reduce(0, +)) / Double(x.count) }
        func needs(_ who: [BodyID: Soul]) -> [String: Double] { Dictionary(uniqueKeysWithValues: Need.allCases.map { n in ("\(n)", mean(who.values.map { $0[n] })) }) }
        let live = groups.values.filter { $0.ended == nil }
        audit!.samples.append([
            "year": years, "age": age.rawValue, "species": count(alive.values.map(\.species)), "folk": folk.count, "folkGrown": folk.values.filter(\.isGrown).count,
            "folkNeeds": needs(folk), "beastNeeds": needs(alive.filter { folk[$0.key] == nil }), "mood": mean(folk.values.map(\.mood)), "level": mean(folk.values.map { Float($0.level) }),
            "jobs": count(folk.values.map { $0.job.isEmpty ? "none" : $0.job }), "doing": count(folk.values.map { $0.urge.isEmpty ? "idle" : $0.urge }),
            "statuses": count(alive.values.flatMap { $0.statuses.keys }), "homeless": folk.values.filter { $0.home == 0 }.count, "lovers": folk.values.filter { $0.lover != nil }.count,
            "groups": count(live.map { "\($0.kind)" }), "wars": wars.count,
            "villages": live.filter { $0.kind == .village }.sorted { $0.id < $1.id }.map { v in
                ["name": v.name, "people": members[v.id]?.count ?? 0, "founded": v.founded, "species": count((members[v.id] ?? []).compactMap { souls[$0]?.species }),
                 "goods": Dictionary(uniqueKeysWithValues: v.goods.map { ($0.key.rawValue, $0.value) }), "numbers": v.numbers] as [String: Any] },
            "kingdoms": live.filter { $0.kind == .kingdom }.sorted { $0.id < $1.id }.map { ["name": $0.name, "people": members[$0.id]?.count ?? 0, "numbers": $0.numbers] as [String: Any] },
            "buildings": count(structures.values.filter { $0.health > 0 }.map(\.kind)), "items": items.count, "itemsHeld": souls.values.reduce(0) { $0 + $1.items.count },
            "biomes": count(land.tiles.lazy.filter { !$0.soil.isSea }.map { "\($0.biome)" }), "growth": count(land.tiles.lazy.map { "\($0.growth)" }), "fires": land.tiles.reduce(0) { $0 + ($1.fire > 0 ? 1 : 0) },
            "clouds": count(clouds.values.map(\.kind)),
        ])
    }
}
