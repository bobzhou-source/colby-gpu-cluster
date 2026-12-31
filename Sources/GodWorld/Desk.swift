import Foundation
import os
import simd
import VoxelEngine
import WorldSim

/// How the god moves whoever it has become: once per change of the keys, `deeds` once each.
public struct Drive: Sendable { public enum Deed: String, Sendable, CaseIterable { case strike, shoot, jump, dash, back, talk, take, shout, spell, leave }
    public var walk = SIMD2<Float>.zero, aim = SIMD2<Float>.zero, deeds: [Deed] = []; public init() {} }

/// What the app sends in and reads out. Any thread. This is all the app knows of the god's world. One desk per world.
public final class Desk: Companion, @unchecked Sendable { // `realm` belongs to the simulation's queue, the rest is behind the lock
    /// What the windows show. Renewed four times a second.
    public struct View: Sendable { public var year = 0.0, hour = 8.0, isFullMoon = false, isBloodMoon = false, age = Age.morning, ages = AgeClock(), plan = WorldPlan(), laws: [String: Bool] = [:], history: [Happening] = [], said: String?, foretold: String?, page: Page?, list: [Page.Line] = [], marks: [Mark] = []
        public var chosen: [BodyID] = [], driven: [BodyID] = [], canUndo = false
        /// Colour per tile of the chosen layer, with the map's place, or empty. `statistics`: a sample every ten seconds.
        public var zones: [UInt32] = [], origin = SIMD2<Float>.zero, width = 0
        public var counts: [String: Int] = [:], statistics: [String: [Int]] = [:], failure: String? }
    struct Mail { var strokes: [Stroke] = [], laws: [(String, Bool)] = [], age: Age?, ages: AgeClock?, wantsSave = false, saved: Data?, haste = 1.0, look: Subject?, hover: Stroke?, layer = Layer.none, chosen: [BodyID] = [], drive: Drive?, undos = 0, view = View() }
    private let mail = OSAllocatedUnfairLock(uncheckedState: Mail()); private var realm: Realm?, start: Realm.Saved?; private let map: Land, plan: WorldPlan
    public init(map: Land, plan: WorldPlan) { (self.map, self.plan) = (map, plan) }
    /// A world that was kept, on its own land. The app shows `land` before the first step.
    public init(opening d: Data) throws { let (s, l) = try Realm.read(d); (map, plan, start) = (l, s.plan, s) }
    public var land: Land { map }
    public var haste: Double { mail.withLockUnchecked { $0.haste } }
    public func setHaste(_ x: Double) { mail.withLockUnchecked { $0.haste = min(10, max(0, x)) } }
    public func wield(_ s: Stroke) { mail.withLockUnchecked { m in var s = s; if s.chosen.isEmpty { s.chosen = m.chosen }; m.strokes.append(s) } }
    public func undo() { mail.withLockUnchecked { $0.undos += 1 } }
    public func setLaw(_ id: String, _ on: Bool) { mail.withLockUnchecked { $0.laws.append((id, on)) } }
    public func setAge(_ a: Age) { mail.withLockUnchecked { $0.age = a } }
    public func setAges(_ c: AgeClock) { mail.withLockUnchecked { $0.ages = c } }
    public func look(at s: Subject?) { mail.withLockUnchecked { $0.look = s; if s == nil { $0.view.page = nil } } }
    /// What a click here would do; read `View.foretold`.
    public func hover(_ s: Stroke?) { mail.withLockUnchecked { $0.hover = s; if s == nil { $0.view.foretold = nil } } }
    /// The god's loop: later strokes work on all of them. Empty lets go.
    public func choose(_ ids: [BodyID]) { mail.withLockUnchecked { $0.chosen = ids; $0.view.chosen = ids } }
    public func drive(_ d: Drive) { mail.withLockUnchecked { m in var d = d; d.deeds = (m.drive?.deeds ?? []) + d.deeds; m.drive = d } }
    public func show(_ l: Layer) { mail.withLockUnchecked { $0.layer = l } }
    public var view: View { mail.withLockUnchecked { $0.view } }
    /// Ask, then poll `takeSaved` until it is there.
    public func requestSave() { mail.withLockUnchecked { $0.wantsSave = true } }
    public func takeSaved() -> Data? { mail.withLockUnchecked { m in defer { m.saved = nil }; return m.saved } }

    public func step(_ people: any Populace, truth: Truth, events: [SimEvent], dt: Double) -> CompanionNews {
        let m = mail.withLockUnchecked { m in defer { (m.strokes, m.laws, m.age, m.ages, m.wantsSave, m.undos, m.drive) = ([], [], nil, nil, false, 0, nil) }; return m }
        let isNew = realm == nil, r = realm ?? Realm(land: map, people: people, plan: plan); realm = r; r.people = people; r.truth = truth; r.events = events; r.news = CompanionNews(); r.watched = m.look; r.loop = m.chosen
        var said: String?, failure: String?, saved: Data?
        if isNew { if let s = start { start = nil; do { try r.open(s, map) } catch { failure = "This world could not be opened: \(error.localizedDescription)" } } else { r.begin() } }
        for (id, on) in m.laws { r.setLaw(id, on) }; if let c = m.ages { r.ages = c }; if let a = m.age { r.setAge(a) }
        for s in m.strokes { said = r.wield(s) ?? said }; for _ in 0..<m.undos { said = r.undo() }
        if let d = m.drive { r.drive = d }
        if dt > 0 { r.step(dt) }; r.drive.deeds = []
        do { if m.wantsSave { saved = try r.saved() } } catch { failure = "This world could not be saved: \(error.localizedDescription)" }
        if r.steps % 8 == 0 || dt == 0 { let all = r.parts.map { $0.plumes(r) }; r.news.plumes = all.flatMap(\.plumes); r.news.lights = all.flatMap(\.lights)
            let page = m.look.map(r.page), list = r.parts.flatMap { $0.list(m.layer, r) }, zones = r.parts.lazy.compactMap { $0.zones(m.layer, r) }.first ?? [], marks = r.parts.flatMap { $0.marks(r) }, foretold = m.hover.flatMap { h in r.parts.lazy.compactMap { $0.foretell(h, r) }.first }
            var counts = r.counts; counts["souls"] = r.souls.count; for s in r.souls.values { counts[s.species, default: 0] += 1 }
            mail.withLockUnchecked { b in b.view.year = r.years; b.view.hour = r.hour; b.view.isFullMoon = r.isFullMoon; b.view.isBloodMoon = r.isBloodMoon; b.view.age = r.age; b.view.ages = r.ages; b.view.plan = r.plan; b.view.laws = r.laws; b.view.history = r.history; b.view.driven = r.driven; b.view.canUndo = !r.undone.isEmpty
                if b.look == m.look { b.view.page = page }; if b.hover != nil { b.view.foretold = foretold }; b.chosen.removeAll { r.souls[$0] == nil }; b.view.chosen = b.chosen; b.view.list = list; b.view.zones = zones; b.view.marks = marks
                b.view.origin = r.land.origin; b.view.width = r.land.width; b.view.counts = counts; if r.steps % 296 == 0 { for (k, n) in counts { b.view.statistics[k, default: []].append(n) } } } }
        if said != nil || failure != nil || saved != nil { mail.withLockUnchecked { b in b.view.said = said ?? b.view.said; b.view.failure = failure ?? b.view.failure; b.saved = saved ?? b.saved } }
        return r.news }
}
