import CoreGraphics
import Foundation

/// A temporary bend in authored river routes. Flow station never changes:
/// traffic keeps its timetable, wakes follow the bent line, and the watercraft
/// sweep back to their usual lanes when the lagoon quiets down.
struct CityRiverAvoidance: Sendable, Equatable {
    let site: CGPoint
    let strength: CGFloat
    let elapsed: TimeInterval?
    var monolithFootprints: [CGRect] = []

    /// Ducks can turn back, unlike the ferry. Compress their drifting
    /// route into the upstream reach, away from the entire lagoon. A
    /// newly opened view of an ongoing event starts with the flock safe.
    func duckStation(_ station: CGFloat) -> CGFloat {
        let upstream = max(0, (site.y - 28 - 23) / 112)
        let retreat = elapsed != nil ? 1 : strength
        return station * (1 - retreat * (1 - upstream))
    }

    func position(_ point: CGPoint, bankClearance: CGFloat) -> CGPoint {
        let station = (point.y - 28) / 112
        guard (0...1).contains(station), abs(point.y - site.y) < 17 else { return point }
        let lateral = point.x - CityScape.riverCenter(station).x
        return position(station: station, lateral: lateral, bankClearance: bankClearance)
    }

    func position(station: CGFloat, lateral: CGFloat, bankClearance: CGFloat) -> CGPoint {
        let center = CityScape.riverCenter(station)
        let point = CGPoint(x: center.x + lateral, y: center.y)
        guard strength > 0, (0...1).contains(station), abs(point.y - site.y) < 17 else { return point }
        let distance = hypot(point.x - site.x, point.y - site.y)
        let falloff = min(1, max(0, (17 - distance) / 10))
        guard falloff > 0 else { return point }

        let threatStation = (site.y - 28) / 112
        let threatLateral = site.x - CityScape.riverCenter(threatStation).x
        // Steer in river space. Ease through zero if a baseline route
        // changes shoulders; the yaw sample must never jump between lanes.
        let steer = max(-1, min(1, (lateral - threatLateral) / 2))
        let westbound = steer <= 0
        let half = CityScape.riverHalfWidth(station)
        let lens = CityScape.riverIslandHalfLens(station)
        let island = CityScape.riverIslandLateral
        var shift = 4.8 * abs(steer) * strength * falloff * falloff * (3 - 2 * falloff)
        let limit: CGFloat
        if westbound {
            limit = lens > 0 && lateral > island + lens
                ? island + lens + bankClearance : -half + bankClearance
        } else {
            limit = lens > 0 && lateral < island - lens
                ? island - lens - bankClearance : half + CityScape.riverLagoonBulge(station) - bankClearance
        }
        // An already closer route (e.g. at the tip of the island lens)
        // stays on its own shoulder; the clamp never pushes it the wrong way.
        for footprint in monolithFootprints {
            let padded = footprint.insetBy(dx: -bankClearance, dy: -bankClearance)
            let yGap = max(0, padded.minY - point.y, point.y - padded.maxY)
            guard yGap < 1.5 else { continue }
            let weight = 1 - yGap / 1.5
            let room: CGFloat
            if westbound {
                guard point.x >= padded.minX else { continue }
                room = max(0, point.x - padded.maxX)
            } else {
                guard point.x <= padded.maxX else { continue }
                room = max(0, padded.minX - point.x)
            }
            shift = min(shift, shift + (room - shift) * weight)
        }
        let offset = westbound ? -min(shift, max(0, lateral - limit)) : min(shift, max(0, limit - lateral))
        return CGPoint(x: point.x + offset, y: point.y)
    }

    struct Transition {
        private var site: CGPoint?
        private var start: Date = .distantPast
        private var from: CGFloat = 0
        private var to: CGFloat = 0
        private var monolithFootprints: [CGRect] = []
        private static let duration = 1.4

        mutating func sample(_ event: CityFantasyFrame.Cthulhu?, at date: Date,
                             reduceMotion: Bool) -> CityRiverAvoidance? {
            let target: CGFloat = event.map { $0.stage == .risen ? 1 : 0.5 } ?? 0
            if let event, event.site != site || to == 0 {
                monolithFootprints = event.monoliths.map(\.footprint)
            }
            if let event, event.site != site {
                site = event.site
                start = date
                from = 0
                to = target
            } else if to != target || date < start {
                from = strength(at: date)
                to = target
                start = date
            }
            let value = reduceMotion ? to : strength(at: date)
            guard let site, to > 0 || value > 0 else { return nil }
            return CityRiverAvoidance(site: site, strength: value,
                                      elapsed: to > 0 ? (reduceMotion ? 0 : date.timeIntervalSince(start)) : nil,
                                      monolithFootprints: monolithFootprints)
        }

        private func strength(at date: Date) -> CGFloat {
            let t = CGFloat(min(1, max(0, date.timeIntervalSince(start) / Self.duration)))
            return from + (to - from) * t * t * (3 - 2 * t)
        }
    }
}

/// Only a saucer low enough and actively shining onto the town is noticed.
struct CityUFOGroundNotice: Sendable, Equatable {
    let center: CGPoint
    let radius: CGFloat

    init?(ufo: CityWhimsy.UFOEvent) {
        guard ufo.altitude <= 18, ufo.beam >= 0.18 else { return nil }
        center = ufo.worldCenter
        radius = 8 + 4 * ufo.beam
    }

    func contains(_ point: CGPoint) -> Bool {
        let dx = point.x - center.x, dy = point.y - center.y
        return dx * dx + dy * dy <= radius * radius
    }
}
