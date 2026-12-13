import CoreGraphics
import SwiftUI

struct CityWorldPoint3D: Equatable, Sendable {
    let x: CGFloat
    let y: CGFloat
    let z: CGFloat

    var projected: CGPoint {
        IsoProjection.project(x, y, z)
    }
}

struct CityWorldSegment3D: Equatable, Sendable {
    let start: CityWorldPoint3D
    let end: CityWorldPoint3D
}

enum CityFacetLight: Equatable, Sendable {
    case top
    case left
    case right
}

struct CityProjectedFacet: Equatable, Sendable {
    let worldPoints: [CityWorldPoint3D]
    let panel: Int
    let light: CityFacetLight

    var projectedPoints: [CGPoint] {
        worldPoints.map(\.projected)
    }

    var path: Path {
        var path = Path()
        path.addLines(projectedPoints)
        path.closeSubpath()
        return path
    }

    var depth: CGFloat {
        worldPoints.reduce(0) { $0 + $1.x + $1.y } / CGFloat(max(worldPoints.count, 1))
    }
}

// MARK: - Isometric projection


enum IsoProjection {
    static let s: CGFloat = 5.5
    static let fy: CGFloat = 3.4
    static let fz: CGFloat = 5.5
    static let ox: CGFloat = 250
    static let oy: CGFloat = 30

    static func project(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> CGPoint {
        CGPoint(x: (x - y) * s + ox, y: (x + y) * fy - z * fz + oy)
    }

    /// Inverse at z = 0 (hit-testing).
    static func unproject(_ p: CGPoint) -> (x: CGFloat, y: CGFloat) {
        let a = (p.x - ox) / s
        let b = (p.y - oy) / fy
        return ((a + b) / 2, (b - a) / 2)
    }

    /// Painter order: larger key draws later (nearer camera).
    static func sortKey(x: CGFloat, y: CGFloat) -> CGFloat { x + y }
}

// MARK: - Extruded footprints


enum CityExtrudedSideShade: Equatable, Sendable {
    case right
    case left
}

struct CityProjectedSideFace: Equatable, Sendable {
    let edgeIndex: Int
    let shade: CityExtrudedSideShade
    let points: [CGPoint]
}

struct CityExtrudedFootprint: Equatable, Sendable {
    let projectedTop: [CGPoint]
    let visibleSides: [CityProjectedSideFace]

    init(vertices: [CGPoint], lowerZ: CGFloat, upperZ: CGFloat) {
        precondition(vertices.count >= 3)
        precondition(upperZ >= lowerZ)

        projectedTop = vertices.map { vertex in
            IsoProjection.project(vertex.x, vertex.y, upperZ)
        }

        var sides: [CityProjectedSideFace] = []
        sides.reserveCapacity(vertices.count / 2 + 1)
        for edgeIndex in vertices.indices {
            let start = vertices[edgeIndex]
            let end = vertices[(edgeIndex + 1) % vertices.count]
            let dx = end.x - start.x
            let dy = end.y - start.y

            // The fixed city camera sees outward faces whose normal points
            // toward positive world x/y. Edge-on faces have no raster area.
            guard dy - dx > 0 else { continue }
            let shade: CityExtrudedSideShade = dy >= -dx ? .right : .left
            sides.append(CityProjectedSideFace(
                edgeIndex: edgeIndex,
                shade: shade,
                points: [
                    IsoProjection.project(start.x, start.y, upperZ),
                    IsoProjection.project(start.x, start.y, lowerZ),
                    IsoProjection.project(end.x, end.y, lowerZ),
                    IsoProjection.project(end.x, end.y, upperZ),
                ]
            ))
        }
        visibleSides = sides
    }
}

// MARK: - Terrain facets


/// A restrained world-space terrain outcrop built from three broad isometric planes.
struct CityIsometricMoundGeometry: Equatable, Sendable {
    let baseX: CGFloat
    let baseY: CGFloat
    let height: CGFloat
    let radius: CGFloat

    let facets: [CityProjectedFacet]
    let contactShadowPath: Path
    let projectedBounds: CGRect

    init(x: CGFloat, y: CGFloat, height: CGFloat, radius: CGFloat) {
        self.baseX = x
        self.baseY = y
        self.height = height
        self.radius = radius

        let left = CityWorldPoint3D(x: x - radius * 0.9, y: y + radius * 0.2, z: 0)
        let back = CityWorldPoint3D(x: x - radius * 0.5, y: y - radius * 0.65, z: 0)
        let right = CityWorldPoint3D(x: x + radius * 0.55, y: y - radius * 0.85, z: 0)
        let front = CityWorldPoint3D(x: x + radius * 0.7, y: y + radius * 0.7, z: 0)
        let ridgeLeft = CityWorldPoint3D(
            x: x - radius * 0.15,
            y: y - radius * 0.2,
            z: height
        )
        let ridgeRight = CityWorldPoint3D(
            x: x + radius * 0.25,
            y: y - radius * 0.3,
            z: height * 0.88
        )

        self.facets = [
            CityProjectedFacet(
                worldPoints: [back, right, ridgeRight, ridgeLeft],
                panel: 0,
                light: .top
            ),
            CityProjectedFacet(
                worldPoints: [left, back, ridgeLeft, front],
                panel: 1,
                light: .left
            ),
            CityProjectedFacet(
                worldPoints: [front, ridgeLeft, ridgeRight, right],
                panel: 2,
                light: .right
            ),
        ].sorted { $0.depth < $1.depth }

        let base = [left, back, right, front]
        var shadow = Path()
        shadow.move(to: left.projected)
        for point in base.dropFirst() {
            shadow.addLine(to: point.projected)
        }
        shadow.closeSubpath()
        self.contactShadowPath = shadow

        let projected = (base + [ridgeLeft, ridgeRight]).map(\.projected)
        let minX = projected.map(\.x).min() ?? 0
        let maxX = projected.map(\.x).max() ?? 0
        let minY = projected.map(\.y).min() ?? 0
        let maxY = projected.map(\.y).max() ?? 0
        self.projectedBounds = CGRect(
            x: minX - 0.5,
            y: minY - 0.5,
            width: maxX - minX + 1,
            height: maxY - minY + 1
        )
    }
}

// MARK: - Construction tape


enum CityTapeStripe: Hashable {
    case yellow
    case ink
}

struct CityTapeSegment: Equatable {
    let start: CGPoint
    let end: CGPoint
    let startZ: CGFloat
    let endZ: CGFloat
    let stripe: CityTapeStripe
}

struct CityTapePost: Equatable {
    let point: CGPoint
    let baseZ: CGFloat
    let topZ: CGFloat
}

struct CityConstructionTapeGeometry {
    let tapeZ: CGFloat = 1.55
    let posts: [CityTapePost]
    let tapeSegments: [CityTapeSegment]

    init(x: CGFloat, y: CGFloat, width: CGFloat, depth: CGFloat, piecesPerEdge: Int = 6) {
        let pad: CGFloat = 1.2
        let corners = [
            CGPoint(x: x - pad, y: y - pad),
            CGPoint(x: x + width + pad, y: y - pad),
            CGPoint(x: x + width + pad, y: y + depth + pad),
            CGPoint(x: x - pad, y: y + depth + pad),
        ]
        posts = corners.map { CityTapePost(point: $0, baseZ: 0.05, topZ: 1.73) }
        var segments: [CityTapeSegment] = []
        for edgeIndex in corners.indices {
            let start = corners[edgeIndex]
            let end = corners[(edgeIndex + 1) % corners.count]
            // Caution tape sags between posts: split each edge into striped
            // pieces whose joints dip, so the strand reads as hung rope.
            let pieces = max(2, piecesPerEdge)
            let sag: CGFloat = 0.65
            func strandZ(_ t: CGFloat) -> CGFloat {
                // Parabolic sag: maximum at edge middle (t=0.5), zero at posts (t=0, t=1)
                let sagFactor = 4 * t * (1 - t)  // 0 at t=0,1; 1 at t=0.5
                return 1.55 - sag * sagFactor
            }
            for piece in 0..<pieces {
                let t0 = CGFloat(piece) / CGFloat(pieces)
                let t1 = CGFloat(piece + 1) / CGFloat(pieces)
                let a = CGPoint(x: start.x + (end.x - start.x) * t0, y: start.y + (end.y - start.y) * t0)
                let b = CGPoint(x: start.x + (end.x - start.x) * t1, y: start.y + (end.y - start.y) * t1)
                segments.append(CityTapeSegment(
                    start: a,
                    end: b,
                    startZ: strandZ(t0),
                    endZ: strandZ(t1),
                    stripe: (edgeIndex + piece).isMultiple(of: 2) ? .yellow : .ink
                ))
            }
        }
        tapeSegments = segments
    }
}
