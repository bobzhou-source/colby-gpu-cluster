import CoreGraphics

/// One crossing shared by paving, traffic, walking, shoreline props and art.
enum CityBridge {
    static let centerX: CGFloat = 78
    static let halfWidth = CityRoad.boulevardHalfWidth
    static let join = CGPoint(x: centerX, y: 90)
    static let deckZ: CGFloat = 1 / modelTexelsPerWorldUnit
    static let rampLength: CGFloat = 0.8

    /// The eased constriction is flat across the abutments and the first
    /// paved city corner, and rejoins the unmodified channel at each end.
    static func narrows(atRiverY y: CGFloat) -> CGFloat {
        func ease(_ t: CGFloat) -> CGFloat {
            let u = min(1, max(0, t))
            return u * u * (3 - 2 * u)
        }
        return ease((y - 46) / 17) * ease((108 - y) / 20)
    }

    static let deck: CGRect = {
        let left = centerX - halfWidth, right = centerX + halfWidth
        let stations = CityScape.riverStations
        func crossingY(x: CGFloat, offset: KeyPath<CityScape.RiverStation, CGFloat>) -> CGFloat {
            for (upstream, downstream) in zip(stations, stations.dropFirst()) {
                let a = upstream.x + upstream[keyPath: offset]
                let b = downstream.x + downstream[keyPath: offset]
                if a >= x, x >= b, a != b {
                    return upstream.y + (downstream.y - upstream.y) * (a - x) / (a - b)
                }
            }
            preconditionFailure("River banks must span the bridge")
        }
        // The banks cross at 45°, so 1.5 along the deck is at least one
        // world unit of dry ground perpendicular to either bank.
        let abutment: CGFloat = 1.5
        let north = crossingY(x: right, offset: \.west) - abutment
        let south = crossingY(x: left, offset: \.east) + abutment
        return CGRect(x: left, y: north, width: halfWidth * 2, height: south - north)
    }()

    static let natureClearance = deck.insetBy(dx: -1.5, dy: -1.5)

    /// Granite wedges join both road grades without narrowing the bridge.
    static let approachRamps = [
        CGRect(x: deck.minX, y: deck.minY - rampLength, width: deck.width, height: rampLength),
        CGRect(x: deck.minX, y: deck.maxY, width: deck.width, height: rampLength),
    ]

    // MARK: Voxel masonry

    /// Voxel bridge models are built at twice the ground scale: one model
    /// texel is 1/18 world unit.
    static let modelScale: CGFloat = 2
    static var modelTexelsPerWorldUnit: CGFloat { CityScale.groundTexelsPerWorldUnit / modelScale }
    /// Parapets stand outside the paved deck so no traffic lane loses width.
    static let parapetDepth: CGFloat = 0.5
    static var parapetHeight: CGFloat { CGFloat(CityVoxelProps.parapetTopTexels) / modelTexelsPerWorldUnit }
    /// The camera-facing (+x) spandrel face, flush with the near parapet.
    static var faceX: CGFloat { deck.maxX + parapetDepth }
    /// Distance from the deck surface to the river where the arches spring.
    static let waterDrop: CGFloat = deckZ - CityWaterline.surfaceZ
    /// Lamps stand on the pilasters over the central pier.
    static let lampLightColor: UInt32 = 0xFFAD51
    static let lampLightRadius: CGFloat = 6.6
    static let lampLightPower: CGFloat = 1.72

    /// y range along the near face whose waterline is drawn over the channel.
    /// A point at the waterline projects onto the ground point shifted
    /// by `k` along both axes, so the face is only visible where that
    /// shifted point lies inside the river.
    static let wetSpan: ClosedRange<CGFloat> = {
        let k = -CityWaterline.surfaceZ * IsoProjection.fz / (2 * IsoProjection.fy)
        let polygon = CityScape.riverPolygon()
        let x = faceX + k
        var low: CGFloat?, high: CGFloat = deck.minY
        var y = deck.minY
        while y <= deck.maxY {
            if contains(polygon, x: x, y: y + k) {
                if low == nil { low = y }
                high = y
            }
            y += 0.05
        }
        let start = low ?? deck.midY
        return start...max(start, high)
    }()

    /// Two equal arches either side of one central pier, both springing
    /// inside the wet span so no masonry foot is cut off over the bank.
    struct Arches: Equatable, Sendable {
        let first: ClosedRange<CGFloat>
        let pier: ClosedRange<CGFloat>
        let second: ClosedRange<CGFloat>
    }

    static let arches: Arches = {
        let abutment: CGFloat = 0.6
        let pier: CGFloat = 0.9
        let start = wetSpan.lowerBound + abutment, end = wetSpan.upperBound - abutment
        let span = max(0.5, (end - start - pier) / 2)
        let mid = (start + end) / 2
        return Arches(first: (mid - pier / 2 - span)...(mid - pier / 2),
                      pier: (mid - pier / 2)...(mid + pier / 2),
                      second: (mid + pier / 2)...(mid + pier / 2 + span))
    }()

    /// World positions of the twin lamp sockets (lantern light height above
    /// the pier pilasters, far and near parapet).
    static var lampSockets: [SIMD3<Float>] {
        let y = Float(arches.pier.lowerBound + arches.pier.upperBound) / 2
        let z = Float(deckZ + parapetHeight) + CityVoxelProps.lanternLightHeight
        return [SIMD3(Float(deck.minX - parapetDepth / 2), y, z),
                SIMD3(Float(deck.maxX + parapetDepth / 2), y, z)]
    }

    private static func contains(_ polygon: [(CGFloat, CGFloat)], x: CGFloat, y: CGFloat) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let (xi, yi) = polygon[i], (xj, yj) = polygon[j]
            if (yi > y) != (yj > y), x < (xj - xi) * (y - yi) / (yj - yi) + xi { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Country approach with a tangent-aligned straight lead-in. The road
    /// and deck have the same width and meet at their cut ends.
    static let approach: [(CGFloat, CGFloat)] = {
        let curve = (0...16).map { step -> (CGFloat, CGFloat) in
            let t = CGFloat(step) / 16, u = 1 - t
            return (14 * u * u * (u + 3 * t) + centerX * t * t * (3 * u + t),
                    20 * u * u * u + 132 * u * u * t + 72 * u * t * t + 50 * t * t * t)
        }
        return curve + [(centerX, deck.minY)]
    }()

    static var stub: [(CGFloat, CGFloat)] { [(centerX, deck.maxY), (join.x, join.y)] }
    static var crossing: [(CGFloat, CGFloat)] { approach + stub }
}
