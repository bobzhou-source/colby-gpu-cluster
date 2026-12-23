// The battle seen from the app's own angle: a small software picture with depth, for films and stills of the trial.
import AVFoundation
import Foundation
import simd
import VoxelEngine
@testable import WorldSim

/// Looks along the app's rays: x runs down-right, y down-left, z up. `zoom` 1 is the app's scale of 5.5 points a unit.
struct Shot { var at: SIMD3<Float>, zoom: Float }

final class Picture {
    static let w = 1600, h = 900
    var color: [SIMD3<Float>], depth: [Float], shot: Shot
    private var ground: [SIMD3<Float>] = [], groundDepth: [Float] = [], drawn: UInt64 = .max
    private struct Puff { var at: SIMD3<Float>, velocity: SIMD3<Float>, age = 0, life: Int, size: Float, color: SIMD3<Float> }
    private var puffs: [Puff] = [], flashes: [(at: SIMD3<Float>, age: Int)] = []

    init(_ shot: Shot) { self.shot = shot; color = Array(repeating: .zero, count: Self.w * Self.h); depth = Array(repeating: -.infinity, count: Self.w * Self.h) }

    @inline(__always) func project(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let q = p - shot.at
        return SIMD3((q.x - q.y) * 5.5 * shot.zoom + Float(Self.w) / 2, ((q.x + q.y) * 3.4 - q.z * 5.5) * shot.zoom + Float(Self.h) / 2, q.x + q.y + q.z * 1.236)
    }
    /// One flat face spanned by `u` and `v` from `o`.
    private func face(_ o: SIMD3<Float>, _ u: SIMD3<Float>, _ v: SIMD3<Float>, _ c: SIMD3<Float>, grain: Float = 0) {
        let a = project(o), b = project(o + u) - a, d = project(o + v) - a, det = b.x * d.y - b.y * d.x
        guard abs(det) > 1e-6 else { return }
        let xs = [a.x, a.x + b.x, a.x + d.x, a.x + b.x + d.x], ys = [a.y, a.y + b.y, a.y + d.y, a.y + b.y + d.y]
        let x0 = max(0, Int(xs.min()!.rounded(.down))), x1 = min(Self.w - 1, Int(xs.max()!)), y0 = max(0, Int(ys.min()!.rounded(.down))), y1 = min(Self.h - 1, Int(ys.max()!))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 { for x in x0...x1 {
            let px = Float(x) + 0.5 - a.x, py = Float(y) + 0.5 - a.y, s = (px * d.y - py * d.x) / det, t = (py * b.x - px * b.y) / det
            guard s >= 0, t >= 0, s <= 1, t <= 1 else { continue }
            let z = a.z + b.z * s + d.z * t, k = y * Self.w + x
            guard z > depth[k] else { continue }
            var tone = c
            if grain > 0 {      // Half-unit bricks, so distances can be read.
                let p = o + u * s + v * t, q = simd_int((p * 2 + 1e-3).rounded(.down))
                tone *= 1 - grain * Float(Keyed.mix(UInt64(bitPattern: Int64(q.x) &* 73_856_093 ^ Int64(q.y) &* 19_349_663 ^ Int64(q.z) &* 83_492_791)) & 255) / 255
            }
            depth[k] = z; color[k] = tone
        } }
    }
    func box(_ low: SIMD3<Float>, _ high: SIMD3<Float>, _ c: SIMD3<Float>, grain: Float = 0) {
        let d = high - low
        face([low.x, low.y, high.z], [d.x, 0, 0], [0, d.y, 0], c, grain: grain)
        face([high.x, low.y, low.z], [0, d.y, 0], [0, 0, d.z], c * 0.62, grain: grain)
        face([low.x, high.y, low.z], [d.x, 0, 0], [0, 0, d.z], c * 0.8, grain: grain)
    }
    private func limb(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r: Float, _ c: SIMD3<Float>) {
        let n = max(1, Int(simd_distance(a, b) / (r * 1.2)))
        for k in 0...n { let p = a + (b - a) * (Float(k) / Float(n)); box(p - r, p + r, c) }
    }
    /// Pixels from `r` before to `r` after, on the picture.
    private static func span(_ q: Float, _ r: Float, _ end: Int) -> Range<Int> { let a = min(end, max(0, Int(q - r))); return a..<max(a, min(end, Int(q + r) + 1)) }
    private func dim(_ p: SIMD3<Float>, _ r: Float) {      // A soft patch of shade under the feet.
        let q = project(p), rx = r * 7.7 * shot.zoom, ry = r * 4.8 * shot.zoom
        for y in Self.span(q.y, ry, Self.h) { for x in Self.span(q.x, rx, Self.w) {
            let e = SIMD2((Float(x) - q.x) / rx, (Float(y) - q.y) / max(ry, 0.5)); if simd_length_squared(e) < 1, abs(depth[y * Self.w + x] - q.z) < 1 { color[y * Self.w + x] *= 0.72 }
        } }
    }
    private func glow(_ p: SIMD3<Float>, _ r: Float, _ c: SIMD3<Float>, behind: Bool = false) {
        let q = project(p), n = r * 5.5 * shot.zoom
        for y in Self.span(q.y, n, Self.h) { for x in Self.span(q.x, n, Self.w) {
            let s = 1 - simd_length(SIMD2(Float(x) - q.x, Float(y) - q.y)) / n
            if s > 0, behind || depth[y * Self.w + x] < q.z + 0.6 { color[y * Self.w + x] += c * s * s }
        } }
    }
    private func streak(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
        let p = project(a), q = project(b), n = max(1, Int(simd_length(SIMD2(q.x - p.x, q.y - p.y))))
        let wide = shot.zoom > 4 ? 2 : 1
        for k in 0...n { let t = Float(k) / Float(n), s = p + (q - p) * t, x = Int(s.x), y = Int(s.y)
            for d in 0..<wide where x >= 0 && x < Self.w && y + d >= 0 && y + d < Self.h && depth[(y + d) * Self.w + x] < s.z + 0.15 { let i = (y + d) * Self.w + x; color[i] = color[i] * (1 - t * 0.9) + c * t } }
    }

    // MARK: The scene

    private func land(_ box: BoxWorld) {
        if drawn == box.revision, !ground.isEmpty { color = ground; depth = groundDepth; return }
        for k in 0..<color.count { color[k] = SIMD3(0.05, 0.06, 0.08); depth[k] = -.infinity }
        for y in stride(from: Float(0), to: 98, by: 14) { face([0, y, 0], [200, 0, 0], [0, 14, 0], SIMD3(0.36, 0.37, 0.35), grain: 0.10) }
        for b in box.boxes {
            let c: SIMD3<Float> = switch b.material { case .stone: [0.62, 0.6, 0.56]; case .wood: [0.55, 0.4, 0.26]; case .glass: [0.5, 0.68, 0.74]; case .foliage: [0.3, 0.5, 0.26]; default: [0.5, 0.5, 0.52] }
            self.box(b.low, b.high, c, grain: 0.16)
        }
        ground = color; groundDepth = depth; drawn = box.revision
    }

    func draw(_ world: CrowdWorld, _ solids: BoxWorld) {
        land(solids)
        let c = world.store.columns, life = world.life, rough = shot.zoom < 3.2
        let half = SIMD2(Float(Self.w), Float(Self.h)) / 2 + 60
        for i in 0..<world.store.rows where c.flags[i].contains(.alive) && Life.isPerson(c.kind[i]) {
            let p = SIMD3(c.place[i].x, c.place[i].y, c.height[i]), q = project(p)
            guard abs(q.x - Float(Self.w) / 2) < half.x, abs(q.y - Float(Self.h) / 2) < half.y else { continue }
            person(world, i, p, rough)
        }
        for k in 0..<life.limbCount {
            let i = Int(life.limbs[k].row), p = SIMD3(c.place[i].x, c.place[i].y, c.height[i] + 0.04), a = Float(c.yaw[i] &+ c.stride[i]) * (2 * .pi / 65536), way = SIMD3(cos(a), sin(a), 0)
            let green = c.health[i] >> 4 <= BodyKind.runner.rawValue && c.health[i] >> 4 >= BodyKind.zombie.rawValue, skin = green ? SIMD3<Float>(0.5, 0.68, 0.32) : SIMD3(0.8, 0.6, 0.45)
            switch Part(rawValue: c.health[i] & 7)! { case .head: box(p - 0.06, p + 0.06, skin); case .waist: limb(p, p + way * 0.24, 0.08, green ? [0.36, 0.5, 0.24] : [0.2, 0.36, 0.68]); default: limb(p, p + way * 0.18, 0.032, skin) }
            box(p - way * 0.03 - 0.035, p - way * 0.03 + 0.035, [0.6, 0.05, 0.05])
        }
        for k in 0..<life.chunkCount { let k = life.chunks[k]; dim([k.at.x, k.at.y, 0], simd_reduce_max(k.half)); box(k.at - k.half, k.at + k.half, SIMD3(0.7, 0.66, 0.6), grain: 0.2) }
        for g in life.giants { giant(g, c) }
        for k in 0..<life.roundCount { let r = life.rounds[k], v = simd_normalize(r.velocity); streak(r.at - v * (r.life > 12 ? 1.2 : 3.2), r.at, r.side == 2 ? SIMD3(1.3, 0.5, 0.4) : SIMD3(1.5, 1.25, 0.6)) }
        take(world.events, life)
        for f in flashes where f.age < 2 { glow(f.at, f.age == 0 ? 0.55 : 0.3, SIMD3(1.6, 1.2, 0.5)) }
        for k in flashes.indices { flashes[k].age += 1 }; flashes.removeAll { $0.age >= 2 }
        for p in puffs {
            let t = Float(p.age) / Float(p.life), r = p.size * (0.5 + t), q = project(p.at), n = r * 5.5 * shot.zoom, a = 0.75 * (1 - t)
            for y in Self.span(q.y, n, Self.h) { for x in Self.span(q.x, n, Self.w) where depth[y * Self.w + x] < q.z + 1 {
                let s = 1 - simd_length(SIMD2(Float(x) - q.x, Float(y) - q.y)) / max(n, 0.7); if s > 0 { let k = y * Self.w + x; color[k] += (p.color - color[k]) * min(1, s * 1.5) * a } } }
        }
        for k in puffs.indices { puffs[k].age += 1; puffs[k].at += puffs[k].velocity / 30; puffs[k].velocity.z -= 0.08 }; puffs.removeAll { $0.age >= $0.life }
    }

    private func take(_ events: [SimEvent], _ life: Life) {
        for e in events {
            switch e {
            case let .shot(a, _, _): flashes.append((a, 0))
            case let .edit(_, .sphere(p, _, _)): for k in 0..<5 { puffs.append(Puff(at: p, velocity: [Float(k % 3) - 1, Float(k % 2) * 1.4 - 0.7, 1.4], life: 16, size: 0.16, color: [0.72, 0.69, 0.62])) }
            case let .edit(_, .box(l, h, _)): for k in 0..<10 { let r = Keyed.mix(UInt64(k) ^ UInt64(l.x * 64)); puffs.append(Puff(at: l + (h - l) * SIMD3(Keyed.unit(r), Keyed.unit(r << 20), Keyed.unit(r << 40)), velocity: [0, 0, 0.8], life: 30, size: 0.8, color: [0.66, 0.63, 0.57])) }
            case let .wound(_, p, along, force, _): for k in 0..<3 { puffs.append(Puff(at: p, velocity: along * (0.8 + Float(k) * 0.7) + [0, 0, 0.5], life: 12, size: 0.05 + 0.03 * min(2, force), color: [0.7, 0.04, 0.04])) }
            case let .strike(p, f) where f > 0.35: for k in 0..<3 { puffs.append(Puff(at: p, velocity: [Float(k) - 1, 0.5, 0.6], life: 18, size: min(0.9, 0.25 * f), color: [0.6, 0.57, 0.5])) }
            case let .step(p, _): for k in 0..<12 { let a = Float(k) * .pi / 6; puffs.append(Puff(at: p, velocity: [cos(a) * 3, sin(a) * 3, 0.7], life: 22, size: 0.7, color: [0.55, 0.53, 0.47])) }
            default: break
            }
        }
    }

    private func person(_ world: CrowdWorld, _ i: Int, _ p: SIMD3<Float>, _ rough: Bool) {
        let c = world.store.columns, m = world.life.minds[i], kind = c.kind[i], posture = c.posture[i], lit = Float(c.look[i] & 31) / 160
        let horde = kind == .zombie || kind == .runner, armed = Life.isArmed(kind)
        var coat: SIMD3<Float>, legs: SIMD3<Float>, skin = SIMD3<Float>(0.86, 0.66, 0.5)
        if horde { coat = SIMD3(0.36, 0.5, 0.24) + lit; legs = [0.25, 0.3, 0.2]; skin = [0.56, 0.78, 0.36] }
        else if armed { coat = m.side == 2 ? SIMD3(0.62, 0.22, 0.18) : SIMD3(0.2, 0.36, 0.68); legs = coat * 0.6; if kind == .heavy { coat *= 0.75 } }
        else { coat = [SIMD3(0.96, 0.9, 0.8), SIMD3(0.95, 0.62, 0.2), SIMD3(0.9, 0.42, 0.5)][Int(c.look[i] >> 5) % 3]; legs = [0.3, 0.3, 0.38] }
        if posture == .dead { coat *= 0.6; skin *= 0.7 }
        let red = Float(m.marks >> 8 & 15) / 15 * 0.55, gone = { (p: Part) in m.has(p.mark) || (p.rawValue < 3 && m.has(Part.waist.mark)) }
        coat += (SIMD3(0.55, 0.05, 0.05) - coat) * max(red, Float(m.eaten) / 7)
        let f = world.frame.facing(i), a = SIMD3(f.x, f.y, 0), s = SIMD3(f.y, -f.x, 0), up = SIMD3<Float>(0, 0, 1)
        dim([p.x, p.y, world.solids.support([p.x, p.y, p.z + 0.3]).z], 0.17)
        if m.doll != Store.none {
            let j = { world.life.joints[Int(m.doll) * Doll.points + $0] }
            if !gone(.waist) { limb(j(1), j(3), 0.075, coat) }; if !gone(.rightLeg) { limb(j(3), j(6), 0.045, legs) }; if !gone(.leftLeg) { limb(j(3), j(7), 0.045, legs) }
            if !gone(.rightArm) { limb(j(1), j(4), 0.035, skin) }; if !gone(.leftArm) { limb(j(1), j(5), 0.035, skin) }; if !gone(.head) { box(j(0) - 0.07, j(0) + 0.07, skin) }; return
        }
        if posture == .dead || posture == .down || posture == .crawling || posture == .pinned {
            let q = p + up * 0.07, wave = posture == .crawling || posture == .pinned ? sin(Float(c.stride[i]) * (2 * .pi / 65536)) * 0.09 : 0
            if !gone(.leftLeg) { limb(q - a * 0.28 - s * 0.06 + s * wave, q - a * 0.02, 0.045, legs) }; if !gone(.rightLeg) { limb(q - a * 0.28 + s * 0.06 + s * wave, q - a * 0.02, 0.045, legs) }
            if !gone(.waist) { limb(q - a * 0.02, q + a * 0.2, 0.075, coat) }; if !gone(.head) { box(q + a * 0.3 - 0.07, q + a * 0.3 + 0.07, skin) }
            if posture != .dead { if !gone(.leftArm) { limb(q + a * 0.18 - s * 0.09, q + a * (0.34 + wave) - s * 0.12, 0.03, skin) }; if !gone(.rightArm) { limb(q + a * 0.18 + s * 0.09, q + a * (0.34 - wave) + s * 0.12, 0.03, skin) } }
            return
        }
        let low: Float = m.stoop != 0 || posture == .seated || posture == .feeding ? 0.58 : (posture == .rising ? 0.75 : 1), swing = sin(Float(c.stride[i]) * (2 * .pi / 65536)) * min(0.12, simd_length(c.velocity[i]) * 0.1)
        let hip = p + up * (0.27 * low), neck = p + up * (0.47 * low) + a * (horde || posture == .running ? 0.05 : 0), head = neck + up * 0.085
        if rough { box(p - SIMD3(0.06, 0.06, 0), SIMD3(p.x + 0.06, p.y + 0.06, hip.z), legs); box(hip - SIMD3(0.09, 0.09, 0), SIMD3(hip.x + 0.09, hip.y + 0.09, neck.z), coat); box(head - 0.065, head + 0.065, skin)
            if armed { limb(neck - up * 0.05 + a * 0.05, neck - up * 0.05 + a * 0.3, 0.025, [0.1, 0.1, 0.12]) } else if posture == .striking { limb(neck - up * 0.03, neck + a * 0.24, 0.03, skin) }
            return }
        limb(hip + s * 0.05, p + s * 0.06 + a * swing + up * 0.04, 0.042, legs); limb(hip - s * 0.05, p - s * 0.06 - a * swing + up * 0.04, 0.042, legs)
        limb(hip, neck, 0.08, coat); box(head - 0.066, head + 0.066, skin)
        if armed {
            box(head + up * 0.045 - SIMD3(0.075, 0.075, 0), head + up * 0.045 + SIMD3(0.075, 0.075, 0.045), coat * 0.7)
            let reload = m.act == .reload, grip = neck - up * (reload ? 0.12 : 0.02) + a * 0.12, tip = grip + a * 0.24 + up * (reload ? 0.14 : 0) - (posture == .aiming || reload ? .zero : up * 0.12)
            limb(neck + s * 0.09 - up * 0.03, grip, 0.03, coat); limb(neck - s * 0.09 - up * 0.03, grip + a * 0.1, 0.03, coat); limb(grip - a * 0.08, tip, 0.02, [0.09, 0.09, 0.11])
        } else if posture == .running, !horde {     // Arms up: whoever has no weapon and runs is not part of the fight.
            for k: Float in [-1, 1] { limb(neck + s * 0.1 * k - up * 0.03, neck + s * 0.15 * k + a * swing * k + up * 0.2, 0.032, skin) }
        } else {
            let out: Float = posture == .striking ? 0.24 : (horde ? 0.16 : 0.02), fall: Float = posture == .striking ? 0.02 : (horde ? 0.1 : 0.2)
            if !gone(.rightArm) { limb(neck + s * 0.1 - up * 0.03, neck + s * 0.1 + a * (out + swing) - up * fall, 0.03, skin) }
            if !gone(.leftArm) { limb(neck - s * 0.1 - up * 0.03, neck - s * 0.1 + a * (out - swing) - up * fall, 0.03, skin) }
        }
    }

    private func giant(_ g: Giant, _ c: Columns) {
        let i = Int(g.id.index), p = SIMD3(c.place[i].x, c.place[i].y, c.height[i]), a = SIMD3(g.heading.x, g.heading.y, 0), s = SIMD3(g.heading.y, -g.heading.x, 0)
        let hide = SIMD3<Float>(0.72, 0.36, 0.2), dark = hide * 0.7, hip = p + [0, 0, 4], neck = p + a * 0.8 + [0, 0, 8]
        dim(p, 2.4)
        for k in 0..<2 { let f = g[k]; limb(hip + s * (k == 0 ? -0.9 : 0.9), f + [0, 0, 0.7], 0.6, dark); box(f + a * 0.3 - [0.75, 0.75, 0], f + a * 0.3 + [0.75, 0.75, 0.6], dark) }
        limb(hip, neck, 1.25, hide); limb(neck + [0, 0, 1], neck + a * 1.4 + [0, 0, 1.2], 0.7, hide); limb(hip - a * 1.2, hip - a * 4 - [0, 0, 2.6], 0.5, dark)
        let sweep = g.mood == .sweep ? sin(Float(36 - g.clock) / 36 * .pi) : 0
        for k: Float in [-1, 1] { limb(neck + s * 1.5 * k - [0, 0, 0.6], neck + s * (1.9 - 1.2 * sweep) * k + a * (1 + 3 * sweep) - [0, 0, 2.4 + 2.5 * sweep], 0.4, hide) }
        for k: Float in [-0.3, 0.3] { box(neck + a * 2 + s * k + [0, 0, 1.6] - 0.12, neck + a * 2 + s * k + [0, 0, 1.6] + 0.12, [1.6, 1.3, 0.3]) }
    }

    func pixels(_ put: (Int, UInt32) -> Void) {
        for k in 0..<color.count { let v = simd_clamp(color[k], .zero, .one) * 255; put(k, 255 << 24 | UInt32(v.x) << 16 | UInt32(v.y) << 8 | UInt32(v.z)) }
    }
    func image() -> CGImage {
        var px = [UInt32](repeating: 0, count: Self.w * Self.h); pixels { px[$0] = $1 }
        return CGImage(width: Self.w, height: Self.h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: CGDataProvider(data: px.withUnsafeBytes { Data($0) } as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

final class Recorder {
    private let writer: AVAssetWriter, track: AVAssetWriterInput, feed: AVAssetWriterInputPixelBufferAdaptor; private var n = 0
    init(_ path: String) throws {
        let url = URL(fileURLWithPath: path); try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        track = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Picture.w, AVVideoHeightKey: Picture.h, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 24_000_000]])
        feed = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Picture.w, kCVPixelBufferHeightKey as String: Picture.h])
        writer.add(track); writer.startWriting(); writer.startSession(atSourceTime: .zero)
    }
    func add(_ p: Picture) throws {
        while !track.isReadyForMoreMediaData { usleep(1000) }
        var out: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, feed.pixelBufferPool!, &out)
        let b = out!; CVPixelBufferLockBaseAddress(b, [])
        let base = CVPixelBufferGetBaseAddress(b)!, line = CVPixelBufferGetBytesPerRow(b)
        p.pixels { k, v in (base + k / Picture.w * line).assumingMemoryBound(to: UInt32.self)[k % Picture.w] = v }
        CVPixelBufferUnlockBaseAddress(b, [])
        guard feed.append(b, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30)) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        n += 1
    }
    func finish() -> Double { track.markAsFinished(); let done = DispatchSemaphore(value: 0); writer.finishWriting { done.signal() }; done.wait(); return Double(n) / 30 }
}

/// film <scene> out.mp4 from:to:x:y:zoom ...      still <scene> outdir second:x:y:zoom ...
func film(_ name: String, _ path: String, _ cuts: [String]) throws {
    let scene = Scene(name), tape = try Recorder(path); var t = 0
    for cut in cuts {
        let v = cut.split(separator: ":").map { Float($0)! }, p = Picture(Shot(at: [v[2], v[3], 0], zoom: v[4]))
        while t < Int(v[0] * 30) { scene.step(); scene.settle(); t += 1 }
        while t < Int(v[1] * 30) { scene.step(); scene.settle(); t += 1; autoreleasepool { p.draw(scene.world, scene.box) }; try tape.add(p) }
        print("film: \(t / 30) s, \(scene.world.life.tally), giants", scene.world.life.giants.map { ($0[0], $0[1]) })
    }
    print("film: \(path), \(tape.finish()) s")
}
func still(_ name: String, _ folder: String, _ cuts: [String]) {
    let scene = Scene(name); var t = 0
    for cut in cuts {
        let v = cut.split(separator: ":").map { Float($0)! }, p = Picture(Shot(at: [v[1], v[2], 0], zoom: v[3]))
        while t < Int(v[0] * 30) { scene.step(); scene.settle(); t += 1; if t > Int(v[0] * 30) - 4 { p.draw(scene.world, scene.box) } }
        p.draw(scene.world, scene.box); save(p.image(), "\(folder)/\(name)-\(Int(v[0]))-\(Int(v[3])).png")
        let c = scene.world.store.columns, folk = (0..<scene.world.store.rows).filter { c.flags[$0].contains(.alive) && c.kind[$0] == .civilian }
        var how: [String: Int] = [:], fears: [Double] = []; for i in folk { how["\(c.posture[i])", default: 0] += 1; fears.append(Double(c.fear[i])) }
        print("civilians: \(folk.count) \(how.sorted { $0.key < $1.key }), fear median \(fears.at(0.5)), beyond the wall \(folk.filter { c.place[$0].y < 60 }.count), y median \(folk.map { Double(c.place[$0].y) }.at(0.5)), goals \((0..<scene.world.spotCount).map { k in folk.filter { Int(c.goal[$0]) == k }.count }), spot fear \((0..<scene.world.spotCount).map { scene.world.spots[$0].fear })")
        print("still: \(v[0]) s, \(scene.world.life.tally), chunks \(scene.world.life.chunkCount), giants", scene.world.life.giants.map { $0[0] })
    }
}

/// Steps right after damage to the bricks, one edit at a time and two dozen at once, in the full battle.
func benchEdits() {
    let scene = Scene("battle"), w = scene.world, clock = ContinuousClock()
    var n = 0; while w.population < 19_900, n < 3000 { scene.step(); scene.settle(); n += 1 }
    while w.pathsBuilding { scene.step(); scene.settle() }
    for many in [0, 1, 24] {
        var first: [Double] = [], worst: [Double] = [], paths: [Double] = []; w.timed = true
        for round in 0..<20 {
            for k in 0..<many {
                let r = Keyed.mix(UInt64(round * 100 + k)), plot = scene.box.plots[Int(r % 40)], along = Keyed.unit(r >> 8), edge = plot.low.y + 0.3
                scene.box.apply(.sphere(center: [plot.low.x + along * (plot.high.x - plot.low.x), edge, 0.8], radius: 1, char: false), to: r % 40)
            }
            var most = 0.0
            for s in 0..<12 { let a = clock.now; scene.step(); let ms = milliseconds(clock.now - a); if s == 0 { first.append(ms) }; most = max(most, ms); paths.append(w.phases.paths) }
            worst.append(most)
        }
        print(String(format: "edits: %d at once: first step after median %.2f worst %.2f ms, slowest of the next 12 median %.2f worst %.2f ms, path phase worst %.2f ms | load %.1f", many, first.at(0.5), first.max()!, worst.at(0.5), worst.max()!, paths.max()!, loadNow()))
    }
}
