import Foundation
import simd

/// The finer figures of the poses on screen when the view is close. They are made off the drawing thread, kept in the brick store's own room,
/// and the ones unseen longest are given up, so memory does not grow with the number of costumes.
final class CloseFigures: @unchecked Sendable { // `lock` guards what the maker shares
    /// From here on a texel covers more than one device pixel, so half of one can be seen: zoom 4.5 on a Retina screen.
    static let texelPixels: Float = 1.37, most = 96
    static func shows(_ v: View) -> Bool { Float(5.5 / 36) / (v.sample * Float(v.side)) >= texelPixels }
    static func name(_ id: ModelID) -> ModelID { id + "+close" }

    private struct Kept { var number: Int, seen: Int }
    private struct Work: @unchecked Sendable { let list: [(id: ModelID, recipe: FineFigure.Recipe)], store: BrickStore }
    private let lock = NSLock(), queue = DispatchQueue(label: "voxel.close", qos: .userInitiated)
    private var kept: [ModelID: Kept] = [:], making: Set<ModelID> = [], round = 0, last: [Int] = []
    private(set) var isInUse = false
    var count: Int { lock.withLock { kept.count } }
    /// Bricks to keep at full detail.
    var wanted: [(number: Int, level: Int)] { last.map { ($0, 0) } }

    /// Records of the finer figures in the order asked, 0 where one is still being made.
    func serve(_ asked: [(id: ModelID, recipe: FineFigure.Recipe)], _ store: BrickStore, frame: Int) -> (records: [Int], missing: Bool) {
        isInUse = true; last = []; var records: [Int] = [], fresh: [(id: ModelID, recipe: FineFigure.Recipe)] = [], left: [Int] = [], missing = false; records.reserveCapacity(asked.count)
        let now = lock.withLock { () -> Int in
            for a in asked { if let k = kept[a.id] { kept[a.id]!.seen = frame; last.append(k.number); records.append(k.number); continue }
                records.append(0); if making.count + kept.count < Self.most, making.insert(a.id).inserted { fresh.append(a) } }
            missing = !making.isEmpty
            // Room for those still to come: whoever has been out of sight for two seconds may go.
            if kept.count + making.count > Self.most * 3 / 4 { for (id, k) in kept where k.seen < frame - 120 { left.append(k.number); kept[id] = nil } }
            return round }
        if !fresh.isEmpty { let work = Work(list: fresh, store: store); queue.async { [self] in for (id, recipe) in work.list { guard lock.withLock({ round == now }) else { return }
            let n = work.store.define(Self.name(id), recipe.boxes())
            let late = lock.withLock { () -> Bool in guard round == now else { return true }; making.remove(id); if let n { kept[id] = Kept(number: n, seen: frame) }; return false }
            if late, let n { work.store.release(n) } } } }
        left.forEach(store.release)
        for i in records.indices where records[i] != 0 { let n = records[i], r = store.resolve(n, 0); if r.level == 0 { records[i] = r.record } else { records[i] = 0; missing = missing || !store.hasGivenUp(n, 0) } }
        return (records, missing) }
    /// The view has moved away. What is made stays until the store needs its room.
    func rest() { isInUse = false; last = [] }
    func empty() { lock.withLock { kept = [:]; making = []; round += 1 }; rest() }
}
