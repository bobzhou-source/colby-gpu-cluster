import Foundation
import simd
import VoxelEngine
import WorldSim

// The god's hand in villages, and what windows and maps say about them.

extension TownsDomain {
    public func wield(_ s: Stroke, _ r: Realm) -> String? { let parts = s.power.split(separator: ".").map(String.init); guard parts.count > 1 else { return "Nothing happens" }; let here = r.land.index(s.at)
        /// The village meant: named, else whose land it is, else the nearest one.
        func village(_ far: Float = 40) -> Ref? { if case let .group(v)? = s.from, towns[v] != nil { return v }; if case let .group(v)? = s.hit, towns[v] != nil { return v }; if let here, towns[r.land.owner[here]] != nil { return r.land.owner[here] }; return order.min { simd_distance(r.groups[$0]!.middle, s.at) < simd_distance(r.groups[$1]!.middle, s.at) }.flatMap { simd_distance(r.groups[$0]!.middle, s.at) < far ? $0 : nil } }
        var met: [Ref] { if case let .structure(x)? = s.hit { return r.structures[x].map { isMine($0) || boats[x] != nil ? [x] : [] } ?? [] }; let reach = Float(s.brush.radius) + 0.8; return all.filter { x in r.structures[x].map { (isMine($0) || boats[x] != nil) && simd_distance($0.middle, s.at) < reach + ($0.high.x - $0.low.x) / 2 - 0.5 } ?? false } }
        switch parts[1] {
        case "found": var who = s.beings.filter(r.isAlive); if who.isEmpty, case let .being(id)? = s.from, r.isAlive(id) { who = [id] }; if who.isEmpty { who = near(s.at, 14, r).filter { r.souls[$0]?[.village] == 0 && r.souls[$0]!.isGrown && isThinker($0, r) } }
            guard let here, r.land[here].takesHouse else { return "No village stands here: too wet, too steep, or taken" }; guard r.land.owner[here] == 0 else { return "This land has a village" }; if who.isEmpty { return "Nobody near who could live here. Put some people down first" }; guard let v = settle(who[0], at: s.at, r) else { return "There is no room for a fire" }; for id in who.dropFirst() { r.join(id, .village, v) }; return nil
        case "raise": let kind: String; if parts.count > 2 { kind = parts[2] } else if case let .text(k)? = s.value { kind = k } else { return "Which building?" }; guard let b = Blueprint.all[kind], let here else { return "Nobody knows how to build that" }
            let v = village(12) ?? 0
            let site = s.site(in: r.land, here: here, size: b.size, shore: b.place == .shore) { c, _ in
                guard let made = raise(kind, c, v, done: 1, r) else { return false }
                if v != 0 { for i in covers(r.structures[made]!, r) where r.land.owner[i] == 0 { r.land.owner[i] = v } }
                return true
            }
            if site != nil { return nil }
            return b.place == .shore ? "A dock wants firm ground with water beside it" : "No room here: it needs \(b.size.x) by \(b.size.y) dry, free tiles"
        case "improve": guard let x = met.first else { return "There is no house here" }; if r.structures[x]!.health <= 0 { return revive(x, r, isFree: true) ? nil : "The ground is not firm enough" }; return enlarge(x, r, isFree: true) ? nil : "It cannot get any better than this"
        case "repair": guard !met.isEmpty else { return "Nothing here to mend" }; for x in met { r.heed(.structure(x)); if r.structures[x]!.health <= 0 { _ = revive(x, r, isFree: true) } else { r.structures[x]!.health = 1; r.structures[x]!.fire = 0; if r.structures[x]!.done < 1 { finish(x, nil, r) } } }; return nil
        case "raze": guard !met.isEmpty else { return "Nothing here to take down" }; for x in met { clear(x, r); all.removeAll { $0 == x } }; return nil
        case "burn": guard let x = met.first else { return "There is no house here" }; guard let building = r.structures[x] else { return "There is no house here" }; if protectedRoof(building, r) { return "Their faith shelters this roof" }; guard isBurnable(building) else { return "Stone does not burn, it only sulks" }; guard r.isLaw("towns.fires") else { return "House fires are turned off" }; guard building.health > 0 else { return "That is a ruin" }; ignite(x, nil, r); return nil
        case "wake": guard let x = met.first(where: { boats[$0] == nil }), let was = r.structures[x], was.health > 0 else { return "There is no house here to wake" }; guard Lore.species["walkingHouse"] != nil else { return "It only snores" }; guard let id = r.create("walkingHouse", at: was.middle) else { return "It has nowhere to put its feet" }; clear(x, r); all.removeAll { $0 == x }; if was.group != 0 { for o in near(was.middle, 9, r) where o != id { r.feel(o, for: id, -0.4); r.cheer(o, -0.2, "The house left. Without us.") } }; r.record("A house in \(r.groups[was.group]?.name ?? "the wild") stood up and walked away.", at: was.middle, in: .horrors, of: .being(id)); return nil
        case "claim": guard let v = village() else { return "There is no village near" }; var n = 0; for i in r.land.under(s.at, s.brush) where !r.land[i].soil.isSea && r.land.owner[i] != v { r.land.owner[i] = v; towns[v]!.zone.append(i); n += 1 }; return n > 0 ? nil : "It is theirs already, or water"
        case "cut": var n = 0; for i in r.land.under(s.at, s.brush) where r.land.owner[i] != 0 { r.land.owner[i] = 0; n += 1 }; return n > 0 ? nil : "Nobody owns this"
        case "stock": guard let v = village(), case let .cell(n, name)? = s.value, let g = Good(rawValue: name) else { return "Give what to whom?" }; r.heed(.group(v)); r.groups[v]!.goods[g] = max(0, n); return nil
        default: return "Nothing happens" } }

    public func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { switch s {
        case let .structure(x): guard let y = r.structures[x], let e = Lore.find(.building, y.kind) else { return [] }; var out: [Page.Line] = []
            if y.health <= 0 { out.append(.init("A ruin", "for \(Int(r.years - (y.numbers["fell"] ?? r.years))) years")) } else if y.done < 1 { out.append(.init(y.numbers["open"] == 1 ? "Being enlarged" : "Being built", "\(Int(y.done * 100)) %", bar: y.done)) }; if y.fire > 0 { out.append(.init("On fire", "", bar: y.fire, colour: 0xE8632B)) }
            if let b = Blueprint.all[y.kind] { if b.tiers.count > 1 { out.append(.init("Size", "\(y.tier + 1) of \(b.tiers.count)")) }; if b.tiers[y.tier].beds > 0 { out.append(.init("Beds", "\(y.residents.filter { r.souls[$0]?.isGrown == true }.count) adults, \(beds(x, r)) beds")) }; if y.tier + 1 < b.tiers.count { out.append(.init("Next size costs", cost(b.tiers[y.tier + 1].cost))) }; out.append(.init("Burns", isBurnable(y) && !protectedRoof(y, r) ? "Yes" : "No")) }
            if let n = y.numbers["ground"] { out.append(.init("Ground so far", "\(Int(n)) sacks of grain")) }
            if let b = boats[x] { out.append(.init("Now", ["Moored", "Under way", b.kind == "fishingBoat" ? "Nets are out" : "Unloading", "On the way home"][b.phase.rawValue])); if !b.cargo.isEmpty { out.append(.init("Aboard", cost(b.cargo))) }; if !b.riders.isEmpty { out.append(.init("Passengers", "\(b.riders.count)")) } }
            for id in occupants[x]?.sorted() ?? [] { out.append(.init("Inside", r.souls[id]?.name ?? "", link: .being(id))) }; return [.init(e.name, out)]
        case let .group(v): guard let t = towns[v], let g = r.groups[v] else { return [] }; let folk = people(v, r), adults = folk.filter { r.souls[$0]?.isGrown == true }.count; var out: [Page.Line] = [.init("Beds", "\(t.beds) for \(adults) adults", bar: Float(min(adults, t.beds)) / Float(max(1, adults))), .init("Food", "\(food(v, r)) meals\(supply(v, folk, r))", bar: min(1, Float(food(v, r)) / Float(max(1, folk.count * 4))), colour: g.numbers["famine"] == nil ? nil : 0xD1493F), .init("Land", "\(t.zone.count) tiles"), .init("Fields", "\(t.fields.count), \(t.fields.filter { r.land[$0].stage >= 200 }.count) ripe")]
            out.insert(.init("Missing", lack(t, r) ?? "Nothing but more of everything"), at: 0)
            if let n = g.numbers["harvest"] { out.append(.init("This harvest", "\(Int(n)) sacks\(t.isReaping ? " so far" : "")")) }; if t.isSaving, g.numbers["famine"] == nil { out.append(.init("Saving", "Children eat first")) }
            if let n = g.numbers["seed"], n > 0, r.hasSeasons { out.append(.init("Seed", "Enough for \(Int(n)) fields")) }
            if let n = g.numbers["lost wheat"], n > 0 { out.append(.init("Lost to snow", "\(Int(n)) fields")) }
            let flock = r.herd(of: v); if !flock.isEmpty { var kinds: [String: Int] = [:]; for id in flock { kinds[r.souls[id]!.species, default: 0] += 1 }; out.append(.init("Herd", kinds.keys.sorted().map { "\(Lore.find(.species, $0)?.name ?? $0) \(kinds[$0]!)" }.joined(separator: ", "))) }
            if g.numbers["famine"] != nil { out.append(.init("Famine", "Everybody is thinking about bread", colour: 0xD1493F)) }; if t.isAlarmed { out.append(.init("Fire", "All hands to the buckets", colour: 0xE8632B)) }; if let n = g.numbers["trades"] { out.append(.init("Trades", "\(Int(n))")) }; for s in t.builds { if let x = r.structures[s], x.health > 0, x.done < 1 { out.append(.init("Building", Lore.find(.building, x.kind)?.name ?? x.kind, bar: x.done, link: .structure(s))) } }
            var jobs: [String: Int] = [:]; for id in folk { if let j = r.souls[id]?.job, !j.isEmpty { jobs[j, default: 0] += 1 } }; let trades = jobs.keys.sorted().map { Page.Line(Lore.find(.job, $0)?.name ?? $0, "\(jobs[$0]!)") }
            let graph = [("People", "people", 0x4F8FE8), ("Food", "food", 0xE8B84F), ("Houses", "houses", 0xB5654A), ("Money", "money", 0x6FBF73)].compactMap { a in g.years["towns." + a.1].map { (name: a.0, colour: UInt32(a.2), points: $0) } }
            return [.init("Town", out), .init("Who does what", tab: "Work", trades)] + (graph.isEmpty ? [] : [.init("Over the years", tab: "Work", blocks: [.graph(graph)])])
        default: return [] } }
    private func supply(_ v: Ref, _ folk: [BodyID], _ r: Realm) -> String { let years = lasts(v, eaters(folk, r), r); guard years.isFinite else { return "" }; let n = Int(years * 12); return years >= 2 ? ", enough for \(Int(years)) years" : ", enough for \(n) month\(n == 1 ? "" : "s")" }
    private func cost(_ c: [Good: Int]) -> String { Good.allCases.compactMap { g in c[g].map { "\($0) \(g.rawValue)" } }.joined(separator: ", ") }

    public func foretell(_ s: Stroke, _ r: Realm) -> String? { guard s.power.hasPrefix("towns.raise."), let b = Blueprint.all[String(s.power.dropFirst(12))] else { return nil }; return "\(b.size.x) by \(b.size.y) tiles" }
    public func zones(_ l: Layer, _ r: Realm) -> [UInt32]? { guard l == .villages else { return nil }; var colour: [Ref: UInt32] = [:]; for v in order { if let c = r.groups[v]?.banner.colour { colour[v] = c == 0 ? 0x010101 : c } }; return r.land.owner.map { $0 == 0 ? 0 : colour[$0] ?? 0 } }
    public func list(_ l: Layer, _ r: Realm) -> [Page.Line] { guard l == .villages else { return [] }; return order.map { v in Page.Line(r.groups[v]!.name, "\(people(v, r).count) people, \(food(v, r)) meals", link: .group(v)) } }
    public func marks(_ r: Realm) -> [Mark] { boats.keys.sorted().compactMap { b in guard let x = r.structures[b], let y = boats[b], y.phase != .moored else { return nil }; let load = y.riders.isEmpty ? y.cargo.first.map { "\($0.value) \($0.key.rawValue)" } ?? "" : "\(y.riders.count) aboard"; return load.isEmpty ? nil : Mark(.boat, at: SIMD3(x.middle, 1.2), text: load) } }
}
