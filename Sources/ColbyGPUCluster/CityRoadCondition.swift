import CoreGraphics
import Foundation
import SwiftUI

/// Closed pavement and walkways share the identical footprint; mouths at
/// live arterials are outside it, leaving the through street and its verge open.
struct CityRoadClosures: Sendable {
    let id = UUID()
    let footprints: [CGRect]

    static let empty = CityRoadClosures(footprints: [])
    var isEmpty: Bool { footprints.isEmpty }

    func blocks(_ a: CGPoint, _ b: CGPoint) -> Bool {
        footprints.contains { citySegmentIntersects(a, b, $0) }
    }

    func permits(_ route: CityWorldDirector.RouteMetrics) -> Bool {
        isEmpty || !route.segments.contains { leg in
            blocks(CGPoint(x: leg.startX, y: leg.startY), CGPoint(x: leg.endX, y: leg.endY))
        }
    }
}

struct CityRoadLampKey: Hashable, Sendable {
    let x: CGFloat
    let y: CGFloat

    init(_ point: CGPoint) { x = point.x; y = point.y }
}

/// Geometry-only index. A boulevard can pass several independent lifecycle
/// states: each span sees only the sites fronting that part of the street.
struct CityRoadFrontages: Sendable {
    private struct Frontage {
        let start: CGFloat
        let end: CGFloat
        let plotID: String
    }

    struct Span: Sendable {
        let road: Int
        let segment: CityRoadNetwork.Segment
        let plots: [String]
        let protected: Bool
    }

    private struct LampFrontage: Sendable {
        let span: Int
        let site: String?
    }

    let spans: [Span]
    private let lampFrontages: [CityRoadLampKey: LampFrontage]

    init(scape: CityScape) {
        let roads = scape.roadNetwork.segments
        var spans: [Span] = []
        var alongRoad = [[Int]](repeating: [], count: roads.count)
        for (index, road) in roads.enumerated() where road.layer != .country && (road.isHorizontal || road.isVertical) {
            let horizontal = road.isHorizontal
            let fixed = horizontal ? road.a.y : road.a.x
            let start = horizontal ? road.a.x : road.a.y
            let end = horizontal ? road.b.x : road.b.y
            func point(_ station: CGFloat) -> CGPoint {
                horizontal ? CGPoint(x: station, y: fixed) : CGPoint(x: fixed, y: station)
            }

            var frontages: [Frontage] = []
            var boundaries = [start, end]
            for plot in scape.plots where plot.isCivic == (road.layer == .civic) {
                let near = horizontal ? plot.y : plot.x
                let far = near + (horizontal ? plot.d : plot.w)
                let gap = max(near - fixed, fixed - far)
                guard gap >= road.half - 0.01, gap <= (plot.isCivic ? 6.05 : 4.05) else { continue }
                let edge = horizontal ? plot.x : plot.y
                // Follow the frontage across a small gap between lots, but
                // do not import a different block across an open junction.
                let lo = max(start, edge - 1.25)
                let hi = min(end, edge + (horizontal ? plot.w : plot.d) + 1.25)
                guard hi - lo > 0.001 else { continue }
                frontages.append(Frontage(start: lo, end: hi, plotID: plot.id))
                boundaries.append(contentsOf: [lo, hi])
            }

            var junctionMouths: [ClosedRange<CGFloat>] = []
            if !road.isArterial {
                for arterial in roads where arterial.isArterial
                    && (horizontal ? arterial.isVertical : arterial.isHorizontal) {
                    let station = horizontal ? arterial.a.x : arterial.a.y
                    let across = horizontal ? arterial.a.y...arterial.b.y : arterial.a.x...arterial.b.x
                    guard across.contains(fixed) else { continue }
                    let clearance = arterial.half + CityRoadNetwork.sidewalkWidth(forHalf: arterial.half) + 0.28
                    let lo = max(start, station - clearance), hi = min(end, station + clearance)
                    guard hi > lo else { continue }
                    junctionMouths.append(lo...hi)
                    boundaries.append(contentsOf: [lo, hi])
                }
            }

            let cuts = Set(boundaries).sorted()
            for (lo, hi) in zip(cuts, cuts.dropFirst()) where hi - lo > 0.001 {
                let mid = (lo + hi) / 2
                let plots = frontages.filter { $0.start < mid && mid < $0.end }.map(\.plotID)
                let protected = road.isArterial || junctionMouths.contains { $0.contains(mid) }
                alongRoad[index].append(spans.count)
                spans.append(Span(road: index,
                                  segment: .init(a: point(lo), b: point(hi), half: road.half, marking: road.marking,
                                                 layer: road.layer, hasSidewalks: road.hasSidewalks),
                                  plots: plots, protected: protected))
            }
        }
        self.spans = spans

        let lotRects = Dictionary(uniqueKeysWithValues: scape.plots.map {
            ($0.id, CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d))
        })
        var lampFrontages: [CityRoadLampKey: LampFrontage] = [:]
        for (x, y) in scape.lamps {
            let point = CGPoint(x: x, y: y)
            var nearest: (distance: CGFloat, index: Int)?
            for (r, road) in roads.enumerated() where !alongRoad[r].isEmpty {
                let distance = cityPointSegmentDistance(point, road.a, road.b)
                let shoulder = road.half + CityRoadNetwork.sidewalkWidth(forHalf: road.half)
                guard distance <= shoulder + 0.03, distance >= road.half - 0.03,
                      distance < (nearest?.distance ?? .infinity) else { continue }
                let along = road.isHorizontal ? x : y
                guard let index = alongRoad[r].first(where: {
                    let piece = spans[$0].segment
                    return (road.isHorizontal ? piece.a.x...piece.b.x : piece.a.y...piece.b.y).contains(along)
                }) else { continue }
                nearest = (distance, index)
            }
            if let nearest {
                func distance(to id: String) -> CGFloat {
                    let lot = lotRects[id]!
                    return hypot(max(0, lot.minX - x, x - lot.maxX), max(0, lot.minY - y, y - lot.maxY))
                }
                let site = spans[nearest.index].plots.min { (distance(to: $0), $0) < (distance(to: $1), $1) }
                lampFrontages[CityRoadLampKey(point)] = LampFrontage(span: nearest.index, site: site)
            }
        }
        self.lampFrontages = lampFrontages
    }

    static func stage(_ site: SiteLifecycle) -> AbandonmentStage {
        let health: AbandonmentStage = switch site.health {
        case nil: .maintained
        case .quarantined: .weathered
        case .abandoned: .overgrown
        case .collapsed: .derelict
        }
        return max(health, site.abandonment)
    }

    func stages(_ sites: [String: AbandonmentStage]) -> [AbandonmentStage] {
        spans.map { span in
            guard !span.plots.isEmpty else { return .maintained }
            var best: AbandonmentStage = .reclaimed, worst: AbandonmentStage = .maintained
            for id in span.plots {
                let stage = sites[id] ?? .maintained
                best = min(best, stage)
                worst = max(worst, stage)
            }
            if span.protected || best == .maintained { return min(.overgrown, worst) }
            if best == .reclaimed { return .reclaimed }
            return min(.derelict, worst)
        }
    }

    func lampStages(_ sites: [String: AbandonmentStage], roads: [AbandonmentStage]) -> [CityRoadLampKey: AbandonmentStage] {
        lampFrontages.compactMapValues { lamp in
            let road = roads[lamp.span]
            if road == .reclaimed { return .reclaimed }
            // A through road may stay paved while the utility supply to a
            // nearby post fails. Keep the dead street furniture visible
            // rather than putting lamps inside the narrow GPU plot gaps.
            let frontage = min(.derelict, lamp.site.flatMap { sites[$0] } ?? .maintained)
            let condition = max(road, frontage)
            return condition == .maintained ? nil : condition
        }
    }

    func closures(stages: [AbandonmentStage]) -> CityRoadClosures {
        var footprints: [CGRect] = []
        for (span, stage) in zip(spans, stages) where stage == .reclaimed {
            let s = span.segment
            let width = s.half + CityRoadNetwork.sidewalkWidth(forHalf: s.half)
            if s.isHorizontal {
                footprints.append(CGRect(x: s.a.x, y: s.a.y - width, width: s.b.x - s.a.x, height: width * 2))
            } else {
                footprints.append(CGRect(x: s.a.x - width, y: s.a.y, width: width * 2, height: s.b.y - s.a.y))
            }
        }
        return CityRoadClosures(footprints: footprints)
    }
}

/// Immutable, revision-keyed rendering payload. Neither the Canvas nor the
/// plate's raster bands need to resolve lifecycle frontages themselves.
struct CityRoadCondition: @unchecked Sendable {
    let id = UUID()
    let paint: [CitySceneStaticPaths.RoadPaintBatch]
    let lamps: [CityRoadLampKey: AbandonmentStage]
    let asphalt: Path
    let puddles: [CityRoadNetwork.Puddle]
    let puddleInk: [CityWeatherFX.PuddleInk]
    let puddleIndex: CitySceneStaticPaths.ProjectedCullIndex
    let closures: CityRoadClosures

    func lampStage(at point: CGPoint) -> AbandonmentStage? { lamps[CityRoadLampKey(point)] }
}
