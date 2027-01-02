import Foundation
import simd
import VoxelEngine
import WorldSim

// The farmer's year: sown in spring, one harvest in autumn, and what is on the shelves then has to last.
// Without the seasons (the law `sky.seasons`) a field is sown again as soon as it is cut, all year round.

extension Realm {
    /// What a village has put by: the meals somebody there can eat, and how many months they last everybody. Without end where nobody eats.
    public func stores(_ village: Ref) -> (food: Int, months: Float) { let d = part(TownsDomain.self), mouths = d.eaters(d.people(village, self), self)
        return (d.meals(village, mouths, self), d.lasts(village, mouths, self) * 12) }
}

extension TownsDomain {
    /// From seed to ripe where nothing hurries it or holds it back, in calendar units.
    static let ripens = 48.0
    /// What one such crop brings in from a tile.
    static let sheaf = 4
    /// How long seed thrown in the middle of spring stands until autumn. A tile that has all of it gives as much as a year of `ripens` would.
    static let summering = 24.0

    /// Whether seed thrown today still comes to something before the days get short.
    func sowsNow(_ r: Realm) -> Bool { guard sows(r) else { return false }; guard r.hasSeasons else { return true }
        return r.season == .spring || r.season == .summer && r.untilSeason(.autumn) >= Self.summering / 3 }
    /// Whether these people live from one harvest to the next.
    func hasHarvest(_ t: Town, _ eaters: [Diet: Int], _ r: Realm) -> Bool { r.hasSeasons && sows(r) && Self.share(.grain, eaters) > 0 && !(t.fields.isEmpty && t.tillable.isEmpty) }
    /// Years until the next harvest is on the shelves.
    func untilHarvest(_ t: Town, _ r: Realm) -> Float { if t.isReaping { return 0.05 }; return r.season == .autumn ? 1 : Float(r.untilSeason(.autumn) / Realm.year) + 0.1 }
    /// Whether the shelves are so empty that fetching food cannot wait: not enough for a year, or, where there is a harvest, not enough until then.
    func isShort(_ v: Ref, _ eaters: [Diet: Int], _ r: Realm) -> Bool { let years = lasts(v, eaters, r); guard let t = towns[v], hasHarvest(t, eaters, r) else { return years < 1 }; return years < min(1, untilHarvest(t, r)) }

    // MARK: The fields
    /// How much grain the wheat on a tile gives when it is cut.
    func sheaves(_ i: Int, _ r: Realm) -> Int { guard r.hasSeasons, let g = grown[i] else { return Self.sheaf }; return max(1, Int((Float(Self.sheaf) * g * Float(Realm.year / Self.ripens)).rounded())) }
    /// How much of its year a tile of wheat gets through in so many units.
    private func growth(_ i: Int, _ t: Town, _ units: Double, _ r: Realm) -> Float { (t.rich.contains(i) ? 2 : 1) * max(0, r.part(LandDomain.self).yield(i, r)) * Float(units / Self.summering) }
    /// Every six units. Without seasons: eight steps from seed to ripe in an ordinary year; twice as fast on muck, and slower, faster or not at all as the age and the ground will have it.
    /// With them all fields turn in autumn, and what a poor spring, dry ground or late seed took away is missing in the sheaves.
    func grow(_ t: Town, _ r: Realm) { let season = r.hasSeasons ? r.season : nil, left = season == nil ? 0 : r.untilSeason(.autumn); if season == .winter { return }
        for i in t.fields { let g = r.land[i]; guard g.cover == .field, g.growth == .wheat, g.stage < Tile.ripe, !g.isIced, g.fire == 0, g.heat > -50 else { continue }; let add: Float
            if season == nil { add = growth(i, t, 6, r) * Float(200 * Self.summering / Self.ripens) } else { let more = growth(i, t, 6, r); guard more > 0 else { continue }
                grown[i] = (grown[i] ?? Float(g.stage) / Float(Tile.ripe)) + more; add = season == .autumn ? 50 : Float(Tile.ripe - g.stage) * Float(6 / max(6, left)) }
            let step = UInt8(max(0, min(200, add.rounded(.up)))); if step > 0 { r.land.edit(i) { $0.stage += min(step, Tile.ripe - $0.stage) } } } }
    /// A sack sows four fields. Keep seed out of the kitchen and the market altogether.
    static let sowings = 4
    func reserveSeed(_ v: Ref, for fields: Int, _ r: Realm) {
        let short = fields - Int(r.groups[v]!.numbers["seed"] ?? 0)
        guard short > 0 else { return }
        let sacks = min((short + Self.sowings - 1) / Self.sowings, r.groups[v]!.goods[.grain] ?? 0)
        guard sacks > 0 else { return }
        r.groups[v]!.goods[.grain]! -= sacks
        r.groups[v]!.numbers["seed", default: 0] += Double(sacks * Self.sowings)
    }
    func sowingsLeft(_ t: Town, _ r: Realm) -> Int {
        guard sowsNow(r) else { return 0 }
        var bare = 0
        for i in t.fields where r.land[i].cover == .field && r.land[i].growth != .wheat && r.land[i].isFirm && !r.land[i].isIced && !r.land[i].isBuilt { bare += 1 }
        return bare + min(t.tillable.count, max(0, t.wantFields - t.fields.count))
    }
    /// Count the crop at the store, not when it is cut. A sick carrier, a miller's flour and a cartload from abroad are not a harvest.
    func deliver(_ n: Int, _ t: Town, _ r: Realm) {
        let got = t.got, v = t.id
        stock(v, .grain, n, r)
        t.sheaves += n
        if r.hasSeasons {
            t.got = got
            r.groups[v]!.numbers["harvest", default: 0] += Double(n)
            reserveSeed(v, for: max(t.wantFields, t.fields.count), r)
        }
    }

    /// The village bell calls the hands directly. A farmer's ordinary wish to work cannot interrupt even a courtship.
    func turn(_ t: Town, _ r: Realm) {
        guard r.hasSeasons else { t.season = nil; t.isReaping = false; return }
        let now = r.season, was = t.season, v = t.id
        t.season = now
        if now == .spring, was != .spring {
            t.sheaves = 0
            r.groups[v]!.numbers["harvest"] = nil
            r.groups[v]!.numbers["lost wheat"] = nil
        }
        if now == .winter || now == .autumn && t.fields.contains(where: { r.land[$0].growth == .wheat && r.snowy($0) }) {
            spoil(t, r)
        }
        var ripe = false
        let sowing = sowsNow(r)
        for i in t.fields where r.land[i].cover == .field {
            if r.land[i].growth == .wheat {
                guard now != .spring, r.land[i].isRipe else { continue }
                ripe = true
            } else if !sowing { continue }
            // A hand called away must not keep a field to itself until next spring.
            if let id = taken[i], let s = r.souls[id],
               s.urge != "towns.fieldwork" && s.urge != "towns.farmer" && !(s.urge == "towns.needed" && s.job == "farmer") { taken[i] = nil }
        }
        if ripe, !t.isReaping { ripe = Self.share(.grain, eaters(people(v, r), r)) > 0 }
        let carrying = !ripe && now != .spring && !loads.isEmpty && r.members[v]?.contains(where: { loads[$0]?.isHarvest == true }) == true
        let reaping = ripe || carrying, changed = reaping != t.isReaping
        if t.isReaping && !reaping && now != .spring { t.isCounted = false }
        t.isReaping = reaping
        if changed || was != now { hire(t, r) }
        guard reaping || sowing && (r.groups[v]!.numbers["seed"] ?? 0) > 0 && sowingsLeft(t, r) > 0 else { return }
        for id in r.members[v] ?? [] {
            guard let s = r.souls[id], s.urge != "towns.fieldwork", r.isAlive(id),
                  ripe || loads[id]?.isHarvest == true || !reaping && s.job == "farmer",
                  canWorkFields(id, s, r), !s.hushed.contains("towns.fieldwork"), !s.hushed.contains("towns.farmer") else { continue }
            let asleep = r.has(status: "asleep", id)
            if !asleep, let layer = Lore.urge[s.urge]?.layer, layer == .now || layer == .pressing { continue }
            if asleep {
                // Ripe wheat can be lost overnight. Seed in the store can wait until morning.
                guard reaping else { continue }
                r.cure(id, "asleep")
            }
            leave(id, r)
            r.souls[id]!.urge = "towns.fieldwork"
            r.souls[id]!.task = reaping ? s.isGrown ? "Reaping" : "Carrying sheaves" : "Sowing"
            r.note("urge.towns.fieldwork")
        }
    }
    func canWorkFields(_ id: BodyID, _ s: Soul, _ r: Realm) -> Bool {
        guard !s.isConfined, !s.isEgg, s.isGrown || r.years - s.born >= BodyDomain.grownAt(Double(r.stats(id)[.lifespan])) / 2,
              s.job != "soldier", s.job != "firefighter", s.office != "captain", s.urge != "towns.board", s.urge != "towns.settle",
              s.urge != "body.nurse", s.urge != "gifts.nurse", s.urge != "towns.healer", s.urge != "body.flee", s.urge != "gifts.flee",
              !r.driven.contains(id), !r.held.contains(id), !awaitingPassage(id), isThinker(id, r),
              !r.has(status: "sentry", id), !r.has(status: "burning", id), !r.has(status: "stunned", id), !r.has(status: "frozen", id),
              !r.part(GiftsDomain.self).needsCare(id, r), (r.people.being(id)?.health ?? 0) >= 0.4,
              !r.isMade(id, "rooted"), s[.food] > 0.1, s[.sleep] > 0.1 else { return false }
        return true
    }
    /// Winter takes what is still outside. A local snowfall can take part of it earlier.
    private func spoil(_ t: Town, _ r: Realm) {
        let v = t.id
        var lost = 0
        for i in t.fields where r.land[i].cover == .field && r.land[i].growth == .wheat && (r.season == .winter || r.snowy(i)) {
            lost += 1
            r.land.edit(i) { $0.growth = .none; $0.stage = 0 }
            grown[i] = nil; t.rich.remove(i); taken[i] = nil
            r.note("fields.lost")
        }
        guard lost > 0 else { return }
        let first = r.groups[v]!.numbers["lost wheat"] == nil
        r.groups[v]!.numbers["lost wheat", default: 0] += Double(lost)
        guard first else { return }
        for id in people(v, r) where r.souls[id]!.isGrown { r.cheer(id, -0.06, "We left wheat in the snow.") }
        r.record("The snow came before all the wheat was in at \(r.groups[v]!.name). What stood in the fields rotted.", 0xD1493F, at: r.groups[v]!.middle, in: .places, of: .group(v), as: .own)
    }
    /// What the wheat outside will feed, in people for a year, if the summer goes on as it is.
    func standing(_ t: Town, _ eaters: [Diet: Int], _ r: Realm) -> Float { guard hasHarvest(t, eaters, r) else { return 0 }; let left = r.season == .winter ? 0 : r.untilSeason(.autumn); var n: Float = 0
        for i in t.fields where r.land[i].growth == .wheat { if r.land[i].stage >= Tile.ripe { n += Float(sheaves(i, r)) } else if r.season != .winter { n += Float(Self.sheaf) * Float(Realm.year / Self.ripens) * ((grown[i] ?? 0) + growth(i, t, left, r)) } }
        return Self.feeds(.grain, Int(n)) * Self.share(.grain, eaters) }
    /// How many hands the next harvest takes, so that nobody marches them off to war in August.
    func reapers(_ v: Ref, _ eaters: [Diet: Int], _ r: Realm) -> Int { guard let t = towns[v], hasHarvest(t, eaters, r) else { return 0 }; return (t.fields.count + 3) / 4 }

    // MARK: The shelves
    /// Once a month: is there enough until the next harvest? If not, grown people wait longer for supper, and the last meals are the children's.
    func save(_ t: Town, _ folk: [BodyID], _ eaters: [Diet: Int], _ r: Realm) { guard r.hasSeasons else { t.isSaving = false; return }; let years = lasts(t.id, eaters, r)
        t.isSaving = years < (hasHarvest(t, eaters, r) ? untilHarvest(t, r) : r.season == .autumn || r.season == .winter ? 0.5 : 0.1)
        t.kids = t.isSaving ? folk.reduce(0) { r.souls[$1].map { !$0.isGrown && !$0.isEgg && $0.needs[Need.food.rawValue] < 0.7 } == true ? $0 + 1 : $0 } : 0 }
    /// Whether it is this one's turn at the store.
    func maySup(_ id: BodyID, _ s: Soul, _ t: Town, _ r: Realm) -> Bool { guard t.isSaving, s.isGrown else { return true }; let food = s.needs[Need.food.rawValue]; return food < 0.15 || food < 0.35 && self.food(t.id, r) > t.kids }
    /// The harvest is in and has been counted once: everybody knows now what kind of winter it will be.
    func judge(_ t: Town, _ folk: [BodyID], _ years: Float, _ r: Realm) { guard !t.isCounted, !t.isReaping else { return }; t.isCounted = true; let v = t.id
        // A late field may ripen after the count. That is one harvest, not two.
        guard r.years - (r.groups[v]!.numbers["counted"] ?? -9) > 0.5 else { return }; r.groups[v]!.numbers["counted"] = r.years
        guard let sacks = r.groups[v]!.numbers["harvest"], sacks > 0, years.isFinite, folk.count > 4 else { return }
        // Nobody lives on bread alone: what the woods, the water and the herd bring in over a year counts too.
        let reach = years + besides(v, eaters(folk, r), r)
        if reach >= 1 { r.groups[v]!.numbers["good harvest"] = 1; for id in folk where r.souls[id]!.isGrown { r.cheer(id, 0.05, "The harvest is in. My back remembers every sack.") }; return }
        // A month short is made up by eating a little less.
        guard reach < 0.9 else { return }; for id in folk where r.souls[id]!.isGrown { r.cheer(id, -0.06, "I counted what we have and I counted the months.") }
        // The first bad one after a good one is news. The next bad one is what everybody expected.
        guard r.groups[v]!.numbers.removeValue(forKey: "good harvest") != nil else { return }
        r.record("The harvest of \(r.groups[v]!.name) is in, and it is too small. With everything else they bring home it lasts \({ $0 == 1 ? "one month" : "\($0) months" }(max(1, Int(reach * 12)))), and the next one is a year away.", 0xD1493F, at: r.groups[v]!.middle, in: .places, of: .group(v), as: .own) }
    /// What a year brings in besides grain, as a share of what everybody here eats in a year: 1 is a village that needs no field.
    func besides(_ v: Ref, _ eaters: [Diet: Int], _ r: Realm) -> Float { let mouths = eaters.values.reduce(0, +); guard mouths > 0, let g = r.groups[v], let sum = g.numbers["besides"], let months = g.numbers["besides.months"], months > 0 else { return 0 }
        // The books forget a twelfth each month. A village that has kept them for three months only has not had a whole year yet.
        return Float(sum / (1 - pow(11.0 / 12, months))) / Float(mouths) }

    // MARK: Winter
    /// Whether winter is cold here, in the middle of the village.
    func isWintry(_ t: Town, _ r: Realm) -> Bool { guard r.hasSeasons, let i = r.groups[t.id].flatMap({ r.land.index($0.middle) }) else { return false }; return r.land[i].chill(r.age.climate.warmth, 1) > 6 }
    private func logs(_ n: Int) -> Int { 1 + n / 15 }
    private func blankets(_ n: Int) -> Int { 1 + n / 10 }
    /// How much wood a village likes to have: enough to build with, and before a cold winter enough to burn.
    func woodWanted(_ t: Town, _ n: Int, _ r: Realm) -> Int { 40 + (isWintry(t, r) && (r.season == .summer || r.season == .autumn) ? 3 * logs(n) : 0) }
    /// Wool nobody needs on the beds this winter.
    func spareWool(_ t: Town, _ r: Realm) -> Int { (r.groups[t.id]?.goods[.wool] ?? 0) - (isWintry(t, r) ? 3 * blankets(people(t.id, r).count) : 0) }
    /// A winter month indoors: wood goes into the stove as long as a roof's worth is left beside it, and wool onto the beds.
    func keepWarm(_ t: Town, _ folk: [BodyID], _ r: Realm) { guard r.hasSeasons, r.season == .winter, isWintry(t, r), !folk.isEmpty else { return }; let v = t.id; var heat: Float = 0
        if r.groups[v]!.goods[.wood, default: 0] >= 12 + logs(folk.count) { r.groups[v]!.goods[.wood]! -= logs(folk.count); heat += 0.25 }
        if r.groups[v]!.goods[.wool, default: 0] >= blankets(folk.count) { r.groups[v]!.goods[.wool]! -= blankets(folk.count); heat += 0.25 }
        for id in folk where works(r.souls[id]!.home, r) { if heat == 0 { if r.dice.roll() < 0.1 { r.cheer(id, -0.04, "No log to spare. We sat closer.") }; continue }
            let warm = r.souls[id]!.needs[Need.warmth.rawValue]; if warm < 1 { r.souls[id]!.needs[Need.warmth.rawValue] = min(1, warm + heat) } } }
}
