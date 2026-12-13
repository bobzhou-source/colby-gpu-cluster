import CoreGraphics
import Foundation

/// Short-lived visual history only; cluster state, routes and triggers are
/// still owned by the simulation. Key by retained layout, not by pose or view
/// position, so panning cannot move a planted print or restart a stone rise.
@MainActor
final class CityCreaturePresentation {
    private static let layouts: NSCache<NSUUID, CityCreaturePresentation> = {
        let cache = NSCache<NSUUID, CityCreaturePresentation>()
        cache.countLimit = 8
        return cache
    }()

    static func forLayout(_ id: UUID) -> CityCreaturePresentation {
        let key = id as NSUUID
        if let history = layouts.object(forKey: key) { return history }
        let history = CityCreaturePresentation()
        layouts.setObject(history, forKey: key)
        return history
    }

    private var ward = Transition()
    private var bloom = Transition()
    private struct Transition {
        var wasActive: Bool?
        var startedAt: TimeInterval?

        mutating func progress(active: Bool, now: TimeInterval, still: Bool, duration: TimeInterval) -> Double {
            if active && wasActive == false { startedAt = now }
            if !active || still || (startedAt.map { now < $0 || now >= $0 + duration } ?? false) {
                startedAt = nil
            }
            wasActive = active
            guard active else { return 0 }
            // Initially-active scenes and static captures start fully dressed.
            return startedAt.map { (now - $0) / duration } ?? 1
        }
    }

    func golem(ward defending: Bool, healthy: Bool, now: TimeInterval, still: Bool) -> (rise: Double, bloom: Double) {
        let rise = ward.progress(active: defending, now: now, still: still, duration: 1.04)
        let flowers = bloom.progress(active: healthy, now: now, still: still, duration: 1.15)
        return (rise, flowers)
    }

    struct Print {
        let point: CGPoint
        let heading: CGFloat
        let at: TimeInterval
    }
    private struct Gait {
        let pose: CityWhimsy.KaijuPose
        let at: TimeInterval
    }
    private var gait: Gait?
    private(set) var prints: [Print] = []
    static let trailDuration: TimeInterval = 5

    func updateKaiju(pose: CityWhimsy.KaijuPose, now: TimeInterval, still: Bool) {
        if still || (gait.map { now < $0.at } ?? false) || (prints.last.map { now < $0.at } ?? false) {
            gait = nil
            prints.removeAll(keepingCapacity: true)
            if still { return }
        }
        while let oldest = prints.first, now - oldest.at >= Self.trailDuration { prints.removeFirst() }
        guard pose.stride > 0 else {
            gait = nil
            return
        }
        defer { gait = Gait(pose: pose, at: now) }
        // A full phase wraps at the near foot's landing; the other foot
        // lands at half phase. Don't invent prints across a skipped frame.
        guard let last = gait, now > last.at, now - last.at < 0.7,
              (last.pose.heading < 0) == (pose.heading < 0),
              hypot(pose.x - last.pose.x, pose.y - last.pose.y) < 2 else { return }
        let near = pose.step < last.pose.step
        let far = last.pose.step < 0.5 && pose.step >= 0.5
        guard near || far else { return }
        let advance = pose.step - last.pose.step + (near ? 1 : 0)
        let u = ((near ? 1 : 0.5) - last.pose.step) / advance
        let x = last.pose.x + u * (pose.x - last.pose.x)
        let y = last.pose.y + u * (pose.y - last.pose.y)
        let across = 15 * CityScale.kaijuScale / CityScale.groundTexelsPerWorldUnit * (near ? 1 : -1)
        let ahead = pose.stride
        let point = pose.heading < 0 ? CGPoint(x: x + across, y: y + ahead) : CGPoint(x: x + ahead, y: y + across)
        prints.append(Print(point: point, heading: pose.heading, at: last.at + Double(u) * (now - last.at)))
    }

    private var roarAt: TimeInterval?
    private var flushingTrees: [Tree] = []

    func roarTrees(pose: CityWhimsy.KaijuPose, start: TimeInterval, woods: [Tree]) -> [Tree] {
        if let roarAt, abs(roarAt - start) < 0.01 { return flushingTrees }
        roarAt = start
        flushingTrees.removeAll(keepingCapacity: true)
        // Pick the nearest three distinct crowns within earshot. Do this
        // once per roar, not for every wingbeat and not only when on camera.
        for _ in 0..<3 {
            var choice: Tree?
            var closest: CGFloat = 58 * 58
            for tree in woods {
                let dx = tree.x - pose.x, dy = tree.y - pose.y
                let distance = dx * dx + dy * dy
                if distance < closest, !flushingTrees.contains(where: { hypot($0.x - tree.x, $0.y - tree.y) < 4 }) {
                    closest = distance
                    choice = tree
                }
            }
            guard let choice else { break }
            flushingTrees.append(choice)
        }
        return flushingTrees
    }
}
