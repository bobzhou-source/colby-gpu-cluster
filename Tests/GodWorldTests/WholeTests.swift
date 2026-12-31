import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class WholeTests: XCTestCase {
    // The clock only changes between synchronous driver beats. Drain the scene like the renderer would.
    final class Clock: @unchecked Sendable { var now = 100.0 }
    final class Valley {
        let clock = Clock(), driver: SimDriver, desk: Desk
        init(opening data: Data? = nil, plan: WorldPlan = WorldPlan()) throws {
            let side = plan.side, low = SIMD2<Float>(repeating: -Float(side) / 2)
            if let data { desk = try Desk(opening: data) }
            else { desk = Desk(map: Land(origin: low, width: side, depth: side), plan: plan) }
            let clock = self.clock, cells = side * side * 4
            driver = SimDriver(.init(now: { clock.now }, calendar: { clock.now }, show: { _, _, _ in }), automatic: false)
            driver.post([.terrain(origin: low, cell: 0.5, columns: side * 2, heights: .init(repeating: 0, count: cells), paint: .init(repeating: 7 << 24, count: cells), water: .init(repeating: -1e9, count: cells))], whole: true)
            driver.join(desk); driver.settle(on: SimGround(low: low, high: -low, streets: [], seed: plan.seed))
            desk.setHaste(0); driver.show(); beat(); desk.setHaste(1)
        }
        func beat() { driver.stepOnce(); clock.now += SimDriver.dt; _ = driver.drain() }
    }

    private var faults = Set<String>()
    private func check(_ ok: Bool, _ detail: @autoclosure () -> String) {
        guard !ok else { return }; let message = detail()
        if faults.insert(message).inserted { print("WHOLE fault \(message)"); XCTFail(message) }
    }
    private func seed(_ r: Realm) {
        let l = r.land
        let dry = l.tiles.indices.filter { !l[$0].soil.isSea && !l[$0].isBarred && l[$0].water < 10 && abs(Int(l[$0].rise)) <= 2 }
        for (i, species) in ["human", "mossfolk", "human", "sheep", "deer", "vampire", "werewolf", "wendigo"].enumerated() {
            let angle = Float(i) * 2.4, aim = SIMD2(cos(angle), sin(angle)) * (i < 3 ? 21 : 40)
            guard let tile = dry.min(by: { simd_distance_squared(l.middle($0), aim) < simd_distance_squared(l.middle($1), aim) }) else { check(false, "No settlement ground"); return }
            let center = l.middle(tile), count = i < 3 ? 24 : i < 5 ? 5 : 1
            for j in 0..<count {
                let p = center + SIMD2(Float(j % 5) - 2, Float(j / 5) - 2) * 0.8
                let id = r.create(species, at: p) { if i < 3 { $0.born = -22; $0.sex = j.isMultiple(of: 2) ? .female : .male } }
                check(id != nil, "Could not spawn \(species) at \(p)")
            }
        }
    }

    private func links(_ r: Realm, _ when: String) {
        func group(_ g: Ref) -> Bool { g == 0 || r.groups[g] != nil }
        func exists(_ x: Subject) -> Bool {
            switch x {
            case .world: true
            case .being(let id): r.souls[id] != nil
            case .group(let g): r.groups[g] != nil
            case .structure(let s): r.structures[s] != nil
            case .item(let i): r.items[i] != nil
            case .tile(let i): r.land.tiles.indices.contains(i)
            case .cloud(let c): r.clouds[c] != nil
            }
        }
        var joined = Set<BodyID>(), actual = 0, expected = 0
        for (g, members) in r.members {
            guard let kind = r.groups[g]?.kind else { check(false, "\(when): missing group \(g) in membership list"); continue }
            joined.removeAll(keepingCapacity: true); actual += members.count
            for id in members { check(joined.insert(id).inserted && r.souls[id]?[kind] == g, "\(when): invalid member \(id) of \(g)") }
        }
        for (g, x) in r.groups {
            check(x.id == g && group(x.parent) && group(x.make?.line ?? 0), "\(when): group \(g) parent or lineage missing")
            if x.seat != 0 { check(x.kind == .book ? r.structures[x.seat] != nil : group(x.seat), "\(when): \(x.kind) \(g) seat \(x.seat) missing") }
            for id in [x.leader, x.heir].compactMap({ $0 }) { check(r.souls[id] != nil, "\(when): \(x.kind) \(g) names missing leader/heir \(id)") }
            if let target = x.target { check(exists(target), "\(when): \(x.kind) \(g) targets missing \(target)") }
            check(x.sides.joined().allSatisfy(group) && x.regard.keys.allSatisfy(group), "\(when): group \(g) has missing counterpart")
        }
        for (id, s) in r.souls {
            guard let b = r.people.being(id) else { check(false, "\(when): missing body \(id)"); continue }
            check(b.velocity.x.isFinite && b.velocity.y.isFinite && b.velocity.z.isFinite, "\(when): nonfinite velocity \(id)")
            for k in GroupKind.allCases where s[k] != 0 { expected += 1; check(r.groups[s[k]]?.kind == k, "\(when): \(id) missing \(k) \(s[k])") }
            if let stats = r.builds[id]?.stats.all { check((0..<SIMD32<Float>.scalarCount).allSatisfy { stats[$0].isFinite }, "\(when): nonfinite stats for \(id)") }
            for n in [s.home, s.maker] where n != 0 { check(r.structures[n] != nil, "\(when): \(id) missing home/maker \(n)") }
            for (slot, i) in s.items { check(r.items[i]?.slot == slot && r.items[i]?.holder == .being(id), "\(when): \(id) invalid \(slot) \(i)") }
        }
        // The reverse edges above are unique and valid, so equality also proves none were omitted.
        check(expected == actual, "\(when): \(expected) memberships but \(actual) reverse links")
        for (i, x) in r.items {
            let valid: Bool = switch x.holder {
            case .being(let id): r.souls[id]?.items[x.slot] == i
            case .ground(let t): r.land.tiles.indices.contains(t)
            case .group(let g): r.groups[g] != nil
            }
            check(i == x.id && valid, "\(when): item \(i) invalid holder \(x.holder)")
        }
        for (n, x) in r.structures { check(x.id == n && group(x.group) && x.residents.allSatisfy { r.souls[$0] != nil }, "\(when): \(x.kind) \(n) missing group or resident") }
        for w in r.wars { check(r.groups[w.x]?.kind == .kingdom && r.groups[w.y]?.kind == .kingdom, "\(when): missing side in war \(w)") }
        for g in Set(r.land.owner) where g != 0 { check(r.groups[g]?.kind == .village, "\(when): missing land owner \(g)") }
    }

    private func compare(_ a: Realm, _ b: Realm, reopened: Bool) {
        let why = reopened ? "reopen" : "same seed"
        func now(_ id: BodyID) -> BodyID? { reopened ? b.reborn[id] : id }
        check(a.plan == b.plan && a.time == b.time && a.dice.state == b.dice.state && a.age == b.age && a.laws == b.laws && a.counts == b.counts, "\(why): world clock, random sequence, laws or totals changed")
        if a.land.tiles != b.land.tiles || a.land.owner != b.land.owner {
            var differences = 0
            for i in 0..<min(a.land.tiles.count, b.land.tiles.count) where a.land[i] != b.land[i] || a.land.owner[i] != b.land.owner[i] {
                print("WHOLE \(why) tile \(i): owner \(a.land.owner[i]) -> \(b.land.owner[i]); \(a.land[i]) -> \(b.land[i])")
                differences += 1; if differences == 5 { break }
            }
            check(false, "\(why): terrain or borders changed (\(a.land.tiles.count) -> \(b.land.tiles.count) tiles)")
        }
        check(a.history.map(\.text) == b.history.map(\.text) && a.history.map(\.year) == b.history.map(\.year), "\(why): chronicle changed")
        check(a.souls.count == b.souls.count && a.groups.count == b.groups.count && a.structures.count == b.structures.count && a.items.count == b.items.count && a.clouds.count == b.clouds.count && a.wars == b.wars, "\(why): population, groups, structures, items, clouds or wars changed")
        for (id, s) in a.souls {
            guard let n = now(id), let t = b.souls[n], let x = a.people.being(id), let y = b.people.being(n) else { check(false, "\(why): lost \(id)"); continue }
            check(s.name == t.name && s.species == t.species && s.traits == t.traits && s.groups == t.groups && s.items == t.items && s.needs == t.needs && s.statuses == t.statuses && s.lover.flatMap(now) == t.lover, "\(why): changed soul \(id)")
            check(x.kind == y.kind && x.look == y.look && x.place == y.place && x.health == y.health, "\(why): body \(id) moved or changed: \(x.place) -> \(y.place), health \(x.health) -> \(y.health)")
        }
        for (g, x) in a.groups { let y = b.groups[g]; check(x.name == y?.name && x.leader.flatMap(now) == y?.leader && x.goods == y?.goods && x.numbers == y?.numbers && x.traits == y?.traits && x.parent == y?.parent, "\(why): changed group \(g)") }
        for (n, x) in a.structures { let y = b.structures[n]; check(x.kind == y?.kind && x.low == y?.low && x.high == y?.high && x.health == y?.health && x.goods == y?.goods && x.residents.compactMap(now) == y?.residents, "\(why): changed structure \(n)") }
        for (i, var x) in a.items { if case .being(let id) = x.holder, let n = now(id) { x.holder = .being(n) }; check(x == b.items[i], "\(why): changed item \(i)") }
        for (c, x) in a.clouds { let y = b.clouds[c]; check(x.kind == y?.kind && x.at == y?.at && x.left == y?.left && x.drift == y?.drift && x.size == y?.size, "\(why): changed cloud \(c)") }
    }

    private func basket(_ power: String) -> Value {
        var fields: [String: Value] = [:]
        for section in Realm.setUp(power, nil)?.sections ?? [] {
            for block in section.blocks {
                guard case let .lines(lines) = block else { continue }
                for line in lines {
                    guard let key = line.power, let control = line.control else { continue }
                    switch control {
                    case let .choice(options, now, many):
                        if many {
                            if key == "give" || key == "traits", let id = options.first?.id { fields[key] = .list([id]) }
                        } else if let id = now.first { fields[key] = .text(id) }
                    case let .number(n, _): fields[key] = .number(n)
                    case let .toggle(b): fields[key] = .switched(b)
                    case let .text(s): fields[key] = .text(s)
                    case let .colour(c): fields[key] = .colour(c)
                    case .button: break
                    }
                }
            }
        }
        return .fields(fields)
    }

    private func powers(_ r: Realm) {
        var seen = Set<String>()
        for power in Realm.powers {
            check(seen.insert(power.id).inserted, "Duplicate power \(power.id)")
            let people = r.souls.keys.lazy.filter { r.isAlive($0) && r.souls[$0]?.species == "human" }
            guard let id = people.min(), let p = r.place(id) else { check(false, "No target for \(power.id)"); continue }
            let from = power.use == .pair ? people.filter { r.souls[$0]?[.kingdom] != r.souls[id]?[.kingdom] }.min() ?? people.max() : nil
            var stroke = Stroke(power.id, at: p, from: from.map(Subject.being), hit: .being(id))
            stroke.held = 1; stroke.pull = [3, 2]; stroke.isLast = true
            if power.use == .basket { stroke.value = basket(power.id) }
            let land = r.land.tiles, owners = r.land.owner, laws = r.laws, age = r.age, count = r.souls.count
            let groups = Set(r.groups.keys), things = Set(r.structures.keys), items = Set(r.items.keys), clouds = Set(r.clouds.keys)
            let s = r.souls[id], body = r.people.being(id)
            _ = r.wield(stroke)
            check(r.undone.count == 1, "\(power.id): missing undo record")
            _ = r.undo()
            check(r.undone.isEmpty && land == r.land.tiles && owners == r.land.owner && laws == r.laws && age == r.age, "\(power.id): undo left terrain, borders, age or law changes")
            check(count == r.souls.count && groups == Set(r.groups.keys) && things == Set(r.structures.keys) && items == Set(r.items.keys) && clouds == Set(r.clouds.keys), "\(power.id): undo changed world inventory")
            let restored = r.souls[id] != nil ? id : r.souls.keys.first { r.souls[$0]?.name == s?.name && r.place($0) == p }
            let back = restored.flatMap { r.souls[$0] }
            check(back?.species == s?.species && back?.traits == s?.traits && back?.items == s?.items && back?.groups == s?.groups && back?.statuses == s?.statuses && restored.flatMap { r.people.being($0) }?.health == body?.health, "\(power.id): undo did not restore target")
        }
        print("WHOLE powers \(seen.count)")
    }

    func testVillageCost() throws {
        var plan = WorldPlan(); plan.shape = .blank; plan.side = 200
        let valley = try Valley(plan: plan); defer { withExtendedLifetime(valley) {} }
        let r = try XCTUnwrap(valley.desk.realm), towns = r.part(TownsDomain.self)
        for n in 0..<100 {
            let p = SIMD2(Float(n % 10 * 20 - 90), Float(n / 10 * 20 - 90))
            let v = try XCTUnwrap(towns.settle(nil, at: p, r))
            r.groups[v]!.goods = [.wood: 60, .stone: 60, .grain: 120]
            for j in 0..<50 {
                let id = try XCTUnwrap(r.create("human", at: p + SIMD2(Float(j % 5 - 2), Float(j / 5 - 5))))
                r.join(id, .village, v)
            }
        }
        XCTAssertEqual(r.souls.count, 5000); XCTAssertEqual(towns.order.count, 100)
        for _ in 0..<90 { valley.beat() }
        var times: [String: UInt64] = [:], population = 0
        r.measure = { times[$0, default: 0] += $1 }
        let start = DispatchTime.now().uptimeNanoseconds, before = r.frames
        for _ in 0..<150 { population += r.souls.count - r.dead.count; valley.beat() }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        r.measure = nil
        XCTAssertEqual(r.frames - before, 150)
        print("WHOLE COST average living \(Double(population) / 150), villages \(towns.order.count)")
        let parts = times.values.reduce(0, +)
        times["driver+crowd+desk"] = elapsed - min(parts, elapsed); times["total"] = elapsed
        for k in times.keys.sorted() { print("WHOLE COST \(k) \(Double(times[k]!) / 150e6) ms/step") }
        // Separate pass: per-call instrumentation would inflate the step measurements.
        var detail: [String: (calls: Int, ns: UInt64)] = [:]
        r.profileMind = { key, ns in detail[key, default: (0, 0)].calls += 1; detail[key]!.ns += ns }
        for _ in 0..<60 { valley.beat() }
        r.profileMind = nil
        for (key, value) in detail.sorted(by: { $0.value.ns > $1.value.ns }).prefix(30) {
            print("WHOLE MIND \(key) \(value.calls) calls \(Double(value.ns) / 60e6) ms/step inclusive")
        }
    }

    func testAWholeWorld() throws {
        continueAfterFailure = true
        let start = ContinuousClock.now, deadline = start + .seconds(480)
        let valley = try Valley(); defer { withExtendedLifetime(valley) {} }
        let r = try XCTUnwrap(valley.desk.realm, "The headless driver never reached the Desk")
        check(Lore.byKey.count == Lore.entries.count, "Duplicate lore keys")
        let loners = Lore.loners(); print("WHOLE loners \(loners.count)"); for l in loners { print("WHOLE loner \(l)") }
        var ns: [String: UInt64] = [:], elapsed: UInt64 = 0, powerHits = Set<String>()
        r.measure = { ns[$0, default: 0] += $1 }
        defer {
            let divisor = Double(max(1, r.frames)) * 1e6, domain = ns.values.reduce(0, +)
            ns["driver+crowd+desk"] = elapsed - min(elapsed, domain); ns["total"] = elapsed
            for k in ns.keys.sorted() { print("WHOLE ms/step \(k) \(Double(ns[k] ?? 0) / divisor)") }
            let zero = Lore.entries.map(\.key).filter { r.tally[$0, default: 0] == 0 && !powerHits.contains($0) }.sorted()
            print("WHOLE zero entries \(zero.count)")
            for i in stride(from: 0, to: zero.count, by: 24) { print("WHOLE zero " + zero[i..<min(i + 24, zero.count)].joined(separator: " ")) }
            print("WHOLE steps \(r.frames) elapsed \(start.duration(to: .now)) faults \(faults.count)")
        }
        seed(r)
        let year = Int(Realm.secondsPerYear * 30), stretch = 300
        func advance(_ n: Int) {
            let t = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<n { valley.beat() }
            elapsed += DispatchTime.now().uptimeNanoseconds - t
        }
        advance(stretch)
        do {
            let twin = try Valley(); defer { withExtendedLifetime(twin) {} }
            let other = try XCTUnwrap(twin.desk.realm); seed(other)
            for _ in 0..<stretch { twin.beat() }
            compare(r, other, reopened: false)
            // Exercise destructive powers on the twin: delayed fallout must not bias the survival run.
            powers(other)
            powerHits = Set(other.tally.keys)
        }
        while r.frames < UInt64(40 * year) {
            guard ContinuousClock.now < deadline else { check(false, "Eight-minute limit reached in year \(r.years)"); return }
            let before = r.frames; advance(30)
            guard r.frames == before + 30 else { check(false, "Driver lost steps after \(before)"); return }
            let live = r.souls.count - r.dead.count
            check(live > 0 && r.souls.count <= SimDriver.capacity, "Population outside 1...\(SimDriver.capacity): \(live) alive, \(r.souls.count) bodies")
            guard Int(r.frames) % (5 * year) == 0 else { continue }
            let y = Int(r.frames) / year; var population: [String: Int] = [:]
            for (id, s) in r.souls where r.isAlive(id) { population[s.species, default: 0] += 1 }
            print("WHOLE year \(y) alive \(live) " + population.keys.sorted().map { "\($0)=\(population[$0]!)" }.joined(separator: " "))
            links(r, "year \(y)")
            do {
                let data = try r.saved(), (saved, _) = try Realm.read(data)
                // JSON rejects nonfinite floats, including those deep inside needs, genes, memories and graphs.
                _ = try JSONEncoder().encode(saved)
                if y == 40 {
                    let opened = try Valley(opening: data); defer { withExtendedLifetime(opened) {} }
                    check(opened.desk.view.failure == nil, opened.desk.view.failure ?? "Could not reopen")
                    let copy = try XCTUnwrap(opened.desk.realm); compare(r, copy, reopened: true); links(copy, "reopen")
                }
            } catch { check(false, "Year \(y) save, finite numbers or reopen: \(error)") }
        }
        check(abs(r.years - 40) < 1e-7, "Expected 40 years, got \(r.years)")
        for kind in [GroupKind.village, .kingdom] { check(r.groups.values.contains { $0.kind == kind }, "No \(kind) arose in 40 years") }
        check(ContinuousClock.now < deadline, "Whole world exceeded eight minutes")
    }
}
