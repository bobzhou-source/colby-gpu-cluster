import CoreGraphics

/// Temporary crowd rules layered over the checked, unchanged walk graph.
/// An edge may leave a hazard, but cannot take a walker farther into one.
struct CityPedestrianHazards: Equatable {
    enum Threat: Equatable {
        case lagoon, king, blight

        var reason: String {
            switch self {
            case .lagoon: return "Hurrying inland from the lagoon"
            case .king: return "Keeping clear of the Yellow King"
            case .blight: return "Avoiding the blighted sidewalk"
            }
        }
    }

    struct King: Equatable {
        let center: CGPoint
        let radius: CGFloat
    }

    var river: CGPoint?
    var king: King?
    var blight: [CGRect] = []

    var isEmpty: Bool { river == nil && king == nil && blight.isEmpty }

    func threat(at point: CGPoint) -> Threat? {
        if atWaterfront(point) { return .lagoon }
        if let king, squaredDistance(point, king.center) < king.radius * king.radius { return .king }
        if blight.contains(where: { $0.contains(point) }) { return .blight }
        return nil
    }

    func affects(_ point: CGPoint, threat: Threat) -> Bool {
        switch threat {
        case .lagoon: return atWaterfront(point)
        case .king: return king.map { squaredDistance(point, $0.center) < $0.radius * $0.radius } ?? false
        case .blight: return blight.contains { $0.contains(point) }
        }
    }

    func canTraverse(from a: CGPoint, to b: CGPoint) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        guard length > 0.000_000_001 else { return true }
        if let king {
            let x = a.x - king.center.x, y = a.y - king.center.y
            let dot = x * dx + y * dy
            let radius = king.radius * king.radius
            if x * x + y * y < radius {
                // Inside at onset: only the outward half-plane is legal.
                if dot < -0.000_001 { return false }
            } else {
                let t = min(1, max(0, -dot / length))
                if (x + t * dx) * (x + t * dx) + (y + t * dy) * (y + t * dy) < radius { return false }
            }
        }
        for rect in blight {
            if rect.contains(a) {
                // Move toward a nearest exit, not through the affected plot.
                let west = a.x - rect.minX, east = rect.maxX - a.x
                let north = a.y - rect.minY, south = rect.maxY - a.y
                let nearest = min(west, east, north, south) + 0.001
                if !(west <= nearest && dx < 0 || east <= nearest && dx > 0 ||
                     north <= nearest && dy < 0 || south <= nearest && dy > 0) { return false }
            } else if Self.intersects(rect, from: a, dx: dx, dy: dy) {
                return false
            }
        }
        if river != nil {
            if atWaterfront(a) {
                guard let bank = shoreDepth(a), let next = shoreDepth(b),
                      bank.side == next.side, next.depth >= bank.depth - 0.001 else { return false }
            } else if atWaterfront(b) || atWaterfront(CGPoint(x: a.x + dx / 2, y: a.y + dy / 2)) {
                return false
            }
        }
        return true
    }

    /// Refuge nodes (never crosswalks/bridges) are ranked by proximity and
    /// must be on the same dry bank, farther inland after a lagoon alarm.
    func isRefuge(_ point: CGPoint, from origin: CGPoint) -> Bool {
        guard threat(at: point) == nil else { return false }
        if atWaterfront(origin) {
            guard let start = shoreDepth(origin), let end = shoreDepth(point) else { return false }
            return start.side == end.side && end.depth >= start.depth + 1
        }
        return true
    }

    private func atWaterfront(_ point: CGPoint) -> Bool {
        guard let river, abs(point.x - river.x) < 24, abs(point.y - river.y) < 16,
              let bank = shoreDepth(point) else { return false }
        return (-0.15...5.5).contains(bank.depth)
    }

    private func shoreDepth(_ point: CGPoint) -> (side: CGFloat, depth: CGFloat)? {
        let s = (point.y - 28) / 112
        guard (0...1).contains(s) else { return nil }
        let lateral = point.x - CityScape.riverCenter(s).x
        let half = CityScape.riverHalfWidth(s)
        return lateral < 0 ? (-1, -lateral - half) : (1, lateral - half - CityScape.riverLagoonBulge(s))
    }

    private func squaredDistance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let x = a.x - b.x, y = a.y - b.y
        return x * x + y * y
    }

    private static func intersects(_ rect: CGRect, from a: CGPoint, dx: CGFloat, dy: CGFloat) -> Bool {
        var enter: CGFloat = 0, leave: CGFloat = 1
        func clip(_ start: CGFloat, _ delta: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Bool {
            if delta == 0 { return low < start && start < high }
            let u = (low - start) / delta, v = (high - start) / delta
            enter = max(enter, min(u, v))
            leave = min(leave, max(u, v))
            return enter < leave
        }
        return clip(a.x, dx, rect.minX, rect.maxX) && clip(a.y, dy, rect.minY, rect.maxY)
    }
}
