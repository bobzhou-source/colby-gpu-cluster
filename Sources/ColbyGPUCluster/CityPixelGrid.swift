import SwiftUI

/// Projected voxels and effects share a lattice. Screen overlays can choose
/// their own point pitch without changing the projected world's grid.
struct CityPixelGrid {
    static let texel = IsoProjection.s / CityScale.groundTexelsPerWorldUnit
    static let native = Self(pitch: texel)
    static let detail = Self(pitch: 4 * texel)
    static let effect = Self(pitch: 8 * texel)
    static let screen = Self(pitch: 1)

    let pitch: CGFloat

    func snap(_ value: CGFloat) -> CGFloat { (value / pitch).rounded() * pitch }

    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: snap(x), y: snap(y), width: width, height: height)
    }

    func addCell(_ path: inout Path, at point: CGPoint, cells: Int = 1) {
        let side = CGFloat(cells) * pitch
        path.addRect(rect(point.x - side / 2, point.y - side / 2, side, side))
    }

    /// Integer, major-axis traversal. Coalesce adjacent cells on a straight
    /// row/column into a single rectangle, including long beams and cables.
    @discardableResult
    func addLine(_ path: inout Path, from a: CGPoint, to b: CGPoint, cells: Int = 1,
                 dash: Int = 0, gap: Int = 0, phase: Int = 0) -> Int {
        let half = CGFloat(cells) * 0.5
        let ax = Int((a.x / pitch - half).rounded()), ay = Int((a.y / pitch - half).rounded())
        let bx = Int((b.x / pitch - half).rounded()), by = Int((b.y / pitch - half).rounded())
        let steep = abs(by - ay) > abs(bx - ax)
        let start = steep ? ay : ax, end = steep ? by : bx
        let other = steep ? ax : ay, finish = steep ? bx : by
        let length = abs(end - start), rise = finish - other
        let step = start <= end ? 1 : -1
        let period = dash + gap
        var first = 0, last = -1, lane = other
        func emit(_ path: inout Path) {
            guard last >= first else { return }
            let begin = min(start + first * step, start + last * step)
            let span = CGFloat(last - first + cells) * pitch, width = CGFloat(cells) * pitch
            path.addRect(CGRect(x: CGFloat(steep ? lane : begin) * pitch,
                                y: CGFloat(steep ? begin : lane) * pitch,
                                width: steep ? width : span, height: steep ? span : width))
        }
        for i in 0...length {
            let current = length == 0 ? other : other + (rise * i + (rise < 0 ? -length / 2 : length / 2)) / length
            if dash > 0 && (i + phase) % period >= dash {
                emit(&path)
                last = -1
            } else if last < 0 || current != lane {
                emit(&path)
                first = i; last = i; lane = current
            } else {
                last = i
            }
        }
        emit(&path)
        return length
    }

    func addPolyline(_ path: inout Path, _ points: [CGPoint], closed: Bool = false,
                     cells: Int = 1, dash: Int = 0, gap: Int = 0) {
        guard points.count > 1 else { return }
        var phase = 0
        let segments = points.count - (closed ? 0 : 1)
        for i in 0..<segments {
            let a = points[i], b = points[(i + 1) % points.count]
            let length = addLine(&path, from: a, to: b, cells: cells, dash: dash, gap: gap, phase: phase)
            phase += length
        }
    }

    /// Short curves need only a handful of chords; each chord stays connected
    /// even when its length is much larger than the pitch.
    func addQuadratic(_ path: inout Path, from a: CGPoint, control c: CGPoint, to b: CGPoint,
                      cells: Int = 1, chords: Int = 3) {
        var previous = a
        for i in 1...chords {
            let t = CGFloat(i) / CGFloat(chords), u = 1 - t
            let next = CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x,
                               y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
            addLine(&path, from: previous, to: next, cells: cells)
            previous = next
        }
    }

    /// Rasterize just the run boundaries, not every cell of a filled wedge.
    /// The convex input is in perimeter order; equal neighboring rows merge.
    func addWedge(_ path: inout Path, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
        let low = Int(floor(min(a.y, b.y, c.y, d.y) / pitch))
        let high = Int(ceil(max(a.y, b.y, c.y, d.y) / pitch))
        var start = low, left: CGFloat = 0, right: CGFloat = 0
        func emit(_ path: inout Path, ending: Int) {
            if right > left && ending > start {
                path.addRect(CGRect(x: left, y: CGFloat(start) * pitch,
                                    width: right - left, height: CGFloat(ending - start) * pitch))
            }
        }
        for row in low..<high {
            let y = (CGFloat(row) + 0.5) * pitch
            var lo = CGFloat.infinity, hi = -CGFloat.infinity
            func cross(_ p: CGPoint, _ q: CGPoint) {
                if (p.y > y) != (q.y > y) {
                    let x = p.x + (y - p.y) * (q.x - p.x) / (q.y - p.y)
                    lo = min(lo, x); hi = max(hi, x)
                }
            }
            cross(a, b); cross(b, c); cross(c, d); cross(d, a)
            let l = hi > lo ? snap(lo) : 0, r = hi > lo ? snap(hi) : 0
            if l != left || r != right {
                emit(&path, ending: row)
                start = row; left = l; right = r
            }
        }
        emit(&path, ending: high)
    }

    /// Odd-even scan conversion for non-convex marks. Only one crossing
    /// buffer is reused for the entire shape; never sample its interior.
    func addPolygon(_ path: inout Path, _ points: [CGPoint]) {
        guard points.count >= 3 else { return }
        var low = points[0].y, high = low
        for point in points.dropFirst() { low = min(low, point.y); high = max(high, point.y) }
        var crossings: [CGFloat] = []
        crossings.reserveCapacity(points.count)
        for row in Int(floor(low / pitch))..<Int(ceil(high / pitch)) {
            let top = CGFloat(row) * pitch, y = top + pitch / 2
            crossings.removeAll(keepingCapacity: true)
            var previous = points[points.count - 1]
            for point in points {
                if (previous.y > y) != (point.y > y) {
                    let t = (y - previous.y) / (point.y - previous.y)
                    crossings.append(previous.x + (point.x - previous.x) * t)
                }
                previous = point
            }
            crossings.sort()
            for i in stride(from: 0, to: crossings.count - crossings.count % 2, by: 2) {
                let left = snap(crossings[i]), right = snap(crossings[i + 1])
                if right > left { path.addRect(CGRect(x: left, y: top, width: right - left, height: pitch)) }
            }
        }
    }

    private static let circle = (0...16).map { index in
        let angle = CGFloat(index % 16) * .pi / 8
        return CGPoint(x: cos(angle), y: sin(angle))
    }

    /// Short, broken wave crests rather than a smooth selection oval.
    func addRing(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, phase: Int = 0) {
        func point(_ i: Int) -> CGPoint {
            let unit = Self.circle[i]
            return CGPoint(x: center.x + rx * unit.x, y: center.y + ry * unit.y)
        }
        for segment in 0..<16 where ((segment + phase) & 3) != 3 {
            addLine(&path, from: point(segment), to: point(segment + 1))
        }
    }

    /// Baked by row, with sparse alternating edge cells instead of a blur.
    /// Work is proportional to diameter, regardless of the disc's area.
    func addDisc(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, fringe: Bool = false) {
        let x = snap(center.x), y = snap(center.y)
        let vertical = max(pitch * 0.5, ry)
        let rows = Int((vertical / pitch).rounded(.up))
        for row in -rows..<rows {
            let t = (CGFloat(row) + 0.5) * pitch / vertical
            guard abs(t) <= 1 else { continue }
            let half = max(pitch * 0.5, snap(rx * sqrt(1 - t * t)))
            let left = snap(x - half), right = max(left + pitch, snap(x + half))
            let py = y + CGFloat(row) * pitch
            path.addRect(CGRect(x: left, y: py, width: right - left, height: pitch))
            if fringe {
                let edge = row.isMultiple(of: 2) ? left - pitch : right
                path.addRect(CGRect(x: edge, y: py, width: pitch, height: pitch))
            }
        }
    }

    static func wash(_ context: inout GraphicsContext, at point: CGPoint, rx: CGFloat, ry: CGFloat, color: Color) {
        guard rx > 0, ry > 0 else { return }
        // Use coarser detail for broad casts to cap rows; both pitches are
        // multiples of the same ground texel lattice.
        let grid = rx > 55 || ry > 29 ? Self(pitch: 16 * texel) : rx > 8 ? effect : detail
        var edge = Path(), falloff = Path(), core = Path()
        grid.addDisc(&edge, at: point, rx: rx, ry: ry, fringe: true)
        grid.addDisc(&falloff, at: point, rx: rx * 0.73, ry: ry * 0.71)
        grid.addDisc(&core, at: point, rx: rx * 0.45, ry: ry * 0.45)
        context.fill(edge, with: .color(color.opacity(0.18)))
        context.fill(falloff, with: .color(color.opacity(0.31)))
        context.fill(core, with: .color(color.opacity(0.43)))
    }

    /// A taper painted in nonoverlapping rows. Bands use disjoint paths so
    /// translucent light does not accumulate where neighboring cells touch.
    func fillShaft(_ context: inout GraphicsContext, from start: CGPoint, to end: CGPoint,
                   near: CGVector, far: CGVector, color: Color, bands: [Double]) {
        func corner(_ t: CGFloat, _ sign: CGFloat) -> CGPoint {
            let x = start.x + (end.x - start.x) * t, y = start.y + (end.y - start.y) * t
            return CGPoint(x: x + (near.dx + (far.dx - near.dx) * t) * sign,
                           y: y + (near.dy + (far.dy - near.dy) * t) * sign)
        }
        for (i, alpha) in bands.enumerated() where alpha > 0 {
            let lo = CGFloat(i) / CGFloat(bands.count), hi = CGFloat(i + 1) / CGFloat(bands.count)
            var band = Path()
            addWedge(&band, corner(lo, -1), corner(lo, 1), corner(hi, 1), corner(hi, -1))
            context.fill(band, with: .color(color.opacity(alpha)))
        }
    }
}
