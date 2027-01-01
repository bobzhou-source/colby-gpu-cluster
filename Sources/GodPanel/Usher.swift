import Foundation
import GodWorld
import os
import simd
import WorldSim

/// Goes into the simulation with the desk. A click names a row of the picture or a spot on the ground; only between two steps can
/// anybody say which body that is, so the usher finds out and then hands the stroke on, in the order the clicks were made.
public final class Usher: Companion, @unchecked Sendable { // everything that changes is behind the lock
    /// A place in the crowd as the picture knows it: the low byte of the generation is all the renderer keeps.
    public struct Seat: Sendable, Equatable { public var row: Int, generation: UInt8; public init(row: Int, generation: UInt8) { (self.row, self.generation) = (row, generation) } }
    enum Part { case only, first, second }
    struct Touch { var stroke: Stroke, seat: Seat?, reach: Float, part: Part, singular: Bool }
    struct Look { var at: SIMD2<Float>, seat: Seat?, reach: Float, answer: @Sendable (Subject?) -> Void }
    struct Loop { var corners: [SIMD2<Float>], seats: [Seat]?, answer: @Sendable ([BodyID]) -> Void }
    private struct Box { var touches: [Touch] = [], looks: [Look] = [], loops: [Loop] = [], first: Subject?, watched: BodyID?, place: SIMD3<Float>?, dots: [SIMD2<Float>] = [], wantsDots = false
        var hover: (Stroke, Seat?)?
        var tracking: BodyID?, tracked: Being?
    }
    private let box = OSAllocatedUnfairLock(uncheckedState: Box())
    public let desk: Desk, land: Land
    public init(desk: Desk) { (self.desk, land) = (desk, desk.land) }

    /// `seat`: who the picture shows under the pointer; without one, whoever stands within `reach` of the spot.
    func hand(_ s: Stroke, seat: Seat? = nil, reach: Float = 0, part: Part = .only, singular: Bool = false) { box.withLockUnchecked { $0.touches.append(.init(stroke: s, seat: seat, reach: reach, part: part, singular: singular)) } }
    /// Who is there? The answer comes on the simulation's queue.
    func ask(at p: SIMD2<Float>, seat: Seat?, reach: Float, _ answer: @escaping @Sendable (Subject?) -> Void) { box.withLockUnchecked { $0.looks.append(.init(at: p, seat: seat, reach: reach, answer: answer)) } }
    /// Everybody inside a drawn line, the nearest to its first corner first.
    func gather(_ corners: [SIMD2<Float>], seats: [Seat]?, _ answer: @escaping @Sendable ([BodyID]) -> Void) { box.withLockUnchecked { $0.loops.append(.init(corners: corners, seats: seats, answer: answer)) } }
    /// Coalesce motion, never presses. Leaving the pad must cancel a still pending hover too.
    func hover(_ s: Stroke?, seat: Seat? = nil) {
        box.withLockUnchecked { $0.hover = s.map { ($0, seat) }; if s == nil { desk.hover(nil) } }
    }
    func forget() { box.withLockUnchecked { $0.first = nil } }
    /// Whose place to tell, thirty times a second.
    func watch(_ id: BodyID?) { box.withLockUnchecked { if $0.watched != id { ($0.watched, $0.place) = (id, nil) } } }
    /// Where the one that is watched is now. Nil once it is gone.
    public var place: SIMD3<Float>? { box.withLockUnchecked { $0.place } }
    /// Separate from camera following: a wheel can open on somebody else.
    func track(_ id: BodyID?) { box.withLockUnchecked { $0.tracking = id; $0.tracked = nil } }
    var tracked: Being? { box.withLockUnchecked { $0.tracked } }
    /// Everybody's place for the small map, renewed once a second while somebody asks.
    func dots(_ wanted: Bool) -> [SIMD2<Float>] { box.withLockUnchecked { $0.wantsDots = wanted; return $0.dots } }

    public var haste: Double { desk.haste }
    private var beats = 0
    /// Finds out who was meant and hands every stroke on.
    func sort(_ people: any Populace) {
        var (touches, looks, loops, first) = box.withLockUnchecked { b in
            defer { (b.touches, b.looks, b.loops) = ([], [], []) }
            if var (s, seat) = b.hover {
                if s.hit == nil { s.hit = meet(people, s.at, seat, 0).map(Subject.being) }
                desk.hover(s); b.hover = nil
            }
            return (b.touches, b.looks, b.loops, b.first)
        }
        let before = first
        for k in touches.indices { var s = touches[k].stroke; let t = touches[k]
            if s.hit == nil, t.seat != nil || t.reach > 0 { s.hit = meet(people, s.at, t.seat, t.reach).map(Subject.being) }
            switch t.part {
            case .only: desk.wield(s, singular: t.singular)
            case .first: first = s.hit ?? land.index(s.at).map(Subject.tile)
            case .second: s.from = first; first = nil; desk.wield(s) } }
        for l in looks { l.answer(meet(people, l.at, l.seat, l.reach).map(Subject.being)) }
        for l in loops {
            if let seats = l.seats { l.answer(seats.compactMap { meet(people, .zero, $0, 0) }) }
            else { l.answer(Self.inside(l.corners, people)) }
        }
        box.withLockUnchecked { b in if first != before { b.first = first } }
        (touches, looks, loops) = ([], [], []) }
    public func step(_ people: any Populace, truth: Truth, events: [SimEvent], dt: Double) -> CompanionNews { sort(people); beats += 1
        let (watched, wantsDots, tracking) = box.withLockUnchecked { ($0.watched, $0.wantsDots, $0.tracking) }
        let news = desk.step(people, truth: truth, events: events, dt: dt), place = watched.flatMap { people.being($0) }?.place
        let dots = wantsDots && beats % 30 == 1 ? (0..<people.rows).compactMap { r in people.being(r).flatMap { $0.isDead || $0.isIndoors ? nil : SIMD2($0.place.x, $0.place.y) } } : nil
        let tracked = tracking.flatMap { people.being($0) }
        box.withLockUnchecked { b in
            if b.tracking == tracking { b.tracked = tracked }
            if b.watched == watched { b.place = place }; if let dots { b.dots = dots }
        }
        return news }
    private func meet(_ people: any Populace, _ p: SIMD2<Float>, _ seat: Seat?, _ reach: Float) -> BodyID? {
        if let seat {
            guard seat.row >= 0, seat.row < people.rows,
                  let id = people.being(seat.row)?.id ?? (people as? CrowdWorld)?.loosePart(seat.row)?.id,
                  UInt8(truncatingIfNeeded: id.generation) == seat.generation else { return nil }
            return id
        }
        var best: (d: Float, id: BodyID)?
        if reach > 0 { people.near(p, reach) { b in let d = simd_distance(SIMD2(b.place.x, b.place.y), p); if best == nil || d < best!.d { best = (d, b.id) }; return true } }
        return best?.id }
    private static func inside(_ c: [SIMD2<Float>], _ people: any Populace) -> [BodyID] {
        guard c.count > 2 else { return [] }
        let low = c.reduce(c[0], simd_min), high = c.reduce(c[0], simd_max), middle = (low + high) / 2; var found: [(Float, BodyID)] = []
        people.near(middle, simd_distance(low, high) / 2 + 1) { b in let p = SIMD2(b.place.x, b.place.y)
            if !b.isDead, holds(c, p) { found.append((simd_distance(p, c[0]), b.id)) }; return true }
        return found.sorted { $0.0 < $1.0 }.map(\.1) }
    /// Is the point inside the line, closed from its last corner to its first?
    static func holds(_ c: [SIMD2<Float>], _ p: SIMD2<Float>) -> Bool { var isIn = false, j = c.count - 1
        for i in c.indices { let a = c[i], b = c[j]; if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { isIn.toggle() }; j = i }
        return isIn }
}

/// The way of the pointer over the ground: one stop in every tile it crosses, however fast the hand was.
public struct Painter: Sendable { private var last: SIMD2<Float>?, skipped = 0
    /// Tiles between two stops: a wide brush need not come down in every one.
    var stride = 1
    /// A longer leap is not the hand but the ground: the pointer slid from a roof to the street behind it.
    static let leap: Float = 40
    public init(stride: Int = 1) { self.stride = max(1, stride) }
    public mutating func press(_ p: SIMD2<Float>) -> [SIMD2<Float>] { (last, skipped) = (p, 0); return [p] }
    /// The tiles entered since the last call; empty while the pointer stays in one.
    public mutating func drag(to p: SIMD2<Float>, origin: SIMD2<Float> = .zero) -> [SIMD2<Float>] {
        guard let a = last else { return press(p) }
        let from = floor(a - origin), to = floor(p - origin); if from == to { last = p; return [] }
        last = p; guard simd_distance(a, p) < Self.leap else { return [p] }
        let d = p - a, step = SIMD2<Float>(d.x < 0 ? -1 : 1, d.y < 0 ? -1 : 1); var tile = from, out: [SIMD2<Float>] = [], n = 0
        // Along the line, whichever edge of the tile comes first is crossed first.
        func reach(_ k: Int) -> Float { d[k] == 0 ? .infinity : ((d[k] > 0 ? tile[k] + 1 : tile[k]) + origin[k] - a[k]) / d[k] }
        while tile != to, n < 200 { let k = tile.x == to.x ? 1 : tile.y == to.y ? 0 : reach(0) <= reach(1) ? 0 : 1; tile[k] += step[k]; n += 1; skipped += 1
            if skipped >= stride { skipped = 0; out.append(tile == to ? p : tile + origin + 0.5) } }
        return out }
}
