import Foundation
import simd
import WorldSim

extension GoreDomain {
    /// The quantity lives on the tile. Only its age (one beat every 30 ticks),
    /// pigment and whether snow has settled on it need keeping alongside.
    struct Stain: Codable {
        var juice: Juice = .red, age = 0, covered = false
        var drying: Int { min(7, age / Int(Realm.day / 12)) }
    }
    struct Sole: Codable { var tile: Int, juice: Juice, left: Int }

    private func register(_ i: Int, _ stain: Stain) {
        if stains.updateValue(stain, forKey: i) == nil { weather[i % 30].append(i) }
    }
    func indexTraces(_ r: Realm, kept: Kept? = nil) {
        stains.removeAll(); soles.removeAll(); weather = .init(repeating: [], count: 30)
        r.land.deposits.removeAll(keepingCapacity: true)
        // Old worlds saved a full-strength scent but only the visible fraction on
        // the land. Don't put back what rain or a scavenger already removed.
        let law = kept?.shown.flatMap(Gore.init(rawValue:)) ?? r.gore
        for i in r.land.tiles.indices {
            let t = r.land[i]; var amount = t.blood
            if let scent = kept?.scent, i < scent.count {
                switch law {
                case .off: amount = scent[i]
                case .some: amount = amount == scent[i] / 2 ? scent[i] : UInt8(clamping: Int(amount) * 2)
                case .full: break
                }
                if amount != t.blood { r.land.edit(i) { $0.blood = amount } }
            }
            guard amount > 0 || t.growth == .bones else { continue }
            var stain = kept?.stains?[i] ?? Stain(covered: t.snowDepth > 0)
            if let old = kept?.juice, i < old.count { stain.juice = Juice(rawValue: old[i]) ?? .red }
            register(i, stain)
        }
    }
    func remember(_ i: Int, _ r: Realm) {
        guard r.land.before != nil, r.land[i].blood > 0 else { return }
        let was = stains[i] ?? Stain()
        r.onUndo { [unowned self] r in register(i, was); r.land.redraw(i) }
    }
    func spill(_ r: Realm, at p: SIMD2<Float>, _ much: Float, _ j: Juice) {
        guard j != .none, much > 0, let i = r.land.index(p) else { return }
        pour(r, i, much, j)
        if much > 0.5 { r.editNeighbours(i) { pour(r, $0, (much - 0.5) * 0.8, j) } }
    }
    func addBlood(_ r: Realm, _ i: Int, _ amount: Float) {
        if amount > 0 { pour(r, i, amount, .red) }
        else { remember(i, r); r.land.edit(i) { $0.blood = UInt8(max(0, Float($0.blood) + amount * 255)) } }
    }
    func pour(_ r: Realm, _ i: Int, _ much: Float, _ j: Juice) {
        let drops = Int(much * 255)
        if drops > 0 { deposit(i, drops, Stain(juice: j), r) }
    }
    private func deposit(_ i: Int, _ drops: Int, _ incoming: Stain, _ r: Realm) {
        let t = r.land[i]
        guard t.fire == 0, t.cover != .solder else { return }
        remember(i, r)
        var stain = stains[i] ?? Stain()
        if t.blood < 40 || drops > Int(t.blood) { stain.juice = incoming.juice }
        if t.blood == 0 || drops >= 12 { stain.age = incoming.age; stain.covered = t.snowDepth > 0 }
        register(i, stain)
        let now = UInt8(clamping: Int(t.blood) + drops)
        if now == t.blood { r.land.redraw(i) } else { r.land.edit(i) { $0.blood = now } }
    }

    /// A shower lifts pigment. Some goes down the nearest slope, the rest
    /// disappears with the rain. Never colour a neighbour without paying for it.
    func wash(_ i: Int, _ drops: Int, _ r: Realm) {
        let t = r.land[i], lost = min(Int(t.blood), drops)
        guard lost > 0 else { return }
        remember(i, r)
        r.land.edit(i) { $0.blood -= UInt8(lost) }
        guard lost > 1 else { return }
        var low = i
        r.land.around(i) { k in
            let u = r.land[k]
            if !u.isBuilt, !u.cover.isWall, !u.isIce, u.floor < r.land[low].floor || u.hasPool && u.floor == r.land[low].floor && !r.land[low].hasPool { low = k }
        }
        if low != i { deposit(low, lost / 2, stains[i] ?? Stain(), r) }
    }
    func soak(_ r: Realm) {
        if !r.land.deposits.isEmpty {
            for i in r.land.deposits where stains[i] == nil { register(i, Stain(covered: r.land[i].snowDepth > 0)) }
            r.land.deposits.removeAll(keepingCapacity: true)
        }
        let slot = Int(r.steps % 30)
        for k in weather[slot].indices.reversed() {
            let i = weather[slot][k], t = r.land[i]
            if t.growth == .bones, Int(r.steps % 300) == i % 300, r.dice.roll() < 0.05 {
                let v = r.land.owner[i]
                if v != 0, r.groups[v] != nil { r.groups[v]!.goods[.bones, default: 0] += 1 }
                r.land.edit(i) { $0.growth = v == 0 && t.biome != .none ? .flower : .none; $0.stage = 0 }
            }
            if t.blood > 0 { sink(i, t, r) }
            if r.land[i].blood == 0, r.land[i].growth != .bones {
                stains[i] = nil
                let last = weather[slot].removeLast()
                if k < weather[slot].count { weather[slot][k] = last }
            }
        }
    }
    private func sink(_ i: Int, _ t: Tile, _ r: Realm) {
        var stain = stains[i]!
        if t.fire > 0 || t.cover == .solder || stain.juice == .oil && t.heat > 40 {
            r.land.edit(i) { $0.blood = 0; if stain.juice == .oil && t.heat > 40 { $0.fire = 90 } }
            return
        }
        if t.snowDepth > 0 { stains[i]?.covered = true; return }
        if stain.covered {
            stain.covered = false; stain.age = Int(Realm.day); stains[i] = stain
            r.land.edit(i) { $0.blood /= 5 }; return
        }
        let before = stain.drying
        stain.age += 1; stains[i] = stain
        if t.hasPool && !t.isIce {
            wash(i, 10 + Int(t.blood) / 3, r)
            if t.blood > 80 { r.land.edit(i) { $0.taint = UInt8(clamping: Int($0.taint) + 3) } }
            return
        }
        if r.truth.rain > 0.3 || r.age == .greatRain { wash(i, 14, r); return }
        if stain.age == 4, t.blood > 40, !r.souls.isEmpty { call(r, to: r.land.middle(i)) }
        let soft = !t.isBuilt && !t.cover.isSealed && !t.isIce && (t.soil.isFertile || t.soil == .sand)
        // A wound of 75 measures lasts about a day, a brushful nearly two.
        // A pool gives up more at first, then leaves the same thin dry edge.
        if !soft, stain.age % (t.isIce ? 5 : 3) != 0 {
            if before != stain.drying { r.land.redraw(i) }; return
        }
        let loss: UInt8 = t.blood > 48 ? 2 : 1
        r.land.edit(i) { u in
            u.blood -= loss
            if soft, t.soil.isFertile, t.cover == .none, t.blood > 128, u.blood <= 128 {
                switch stain.juice {
                case .red, .sap, .slime:
                    if u.growth == .none { u.plant(stain.juice == .sap ? .flower : .grass, stage: 160) }
                    else if u.growth.isPlant { u.stage = max(u.stage, 180) }
                case .black: u.taint = UInt8(clamping: Int(u.taint) + 30)
                default: break
                }
            }
        }
    }

    /// Two prints from what actually stuck to a foot. Standing in the same
    /// place cannot keep replenishing a pool.
    func track(_ id: BodyID, _ i: Int, _ s: Soul, _ r: Realm) {
        let t = r.land[i]
        if s.statuses["bloodied"] != nil {
            if var foot = soles[id], foot.tile != i {
                let drops = min(8, foot.left)
                if !t.hasPool, t.blood == 0 { deposit(i, drops, Stain(juice: foot.juice), r) }
                foot.tile = i; foot.left -= drops; soles[id] = foot.left > 0 ? foot : nil
            }
        } else {
            if !soles.isEmpty { soles[id] = nil }
            if t.blood > 90, t.snowDepth == 0, !t.hasPool, let stain = stains[i], stain.drying < 3 {
                r.land.edit(i) { $0.blood -= 12 }
                soles[id] = Sole(tile: i, juice: stain.juice, left: 12); r.afflict(id, "bloodied", for: 12)
            }
        }
        if s[.village] != 0, s.isGrown, s.urge.isEmpty || s.urge == "life.wander", s[.food] > 0.45,
           s[.sleep] > 0.35, !r.isNight, !r.held.contains(id), !r.driven.contains(id), !r.has(status: "bleeding", id),
           r.people.being(id)?.isIndoors == false {
            tidy(i, s[.village], r)
        }
    }
    /// A spare moment on the doorstep, by the well or around the fire. Nobody
    /// abandons a job, walks through a wall or cleans a distant part of town.
    private func tidy(_ i: Int, _ village: Ref, _ r: Realm) {
        var dirt: Int?
        func notice(_ k: Int) {
            let u = r.land[k]
            if dirt == nil, u.blood > 0 || u.taint > 0 || u.char > 0, u.fire == 0, u.snowDepth == 0, !u.hasPool,
               r.land.owner[k] == village { dirt = k }
        }
        notice(i); if dirt == nil { r.land.around(i, notice) }
        guard let k = dirt, let p = r.groups[village]?.middle else { return }
        let towns = r.part(TownsDomain.self), at = r.land.middle(k)
        guard let town = towns.towns[village], !town.isAlarmed, !town.hasFoes else { return }
        guard simd_distance_squared(p, at) <= 9 || town.builds.contains(where: { b in
            guard let x = r.structures[b], x.health > 0, x.done >= 1, simd_distance_squared(x.middle, at) <= 36 else { return false }
            return simd_distance_squared(x.kind == "well" || x.kind == "fire" ? x.middle : towns.door(b, r), at) <= 4
        }) else { return }
        r.land.edit(k) { $0.blood -= min($0.blood, 64); $0.taint -= min($0.taint, 16); $0.char -= min($0.char, 8) }
    }
}
