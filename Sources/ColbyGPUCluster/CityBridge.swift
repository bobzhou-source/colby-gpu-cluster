import CoreGraphics

/// One crossing shared by paving, traffic, walking, shoreline props and art.
enum CityBridge {
    static let centerX: CGFloat = 78
    static let halfWidth = CityRoad.boulevardHalfWidth
    static let join = CGPoint(x: centerX, y: 90)
    static let deckZ: CGFloat = 0.05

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
