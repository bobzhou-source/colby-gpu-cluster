import CoreGraphics
import Foundation
import Testing
@testable import ColbyGPUCluster

@Suite("Voxel titan geometry")
struct CityVoxelTitanGeometryTests {
    private func titan(wake: Double, time: Double = 0, winking: Bool = false,
                       reduceMotion: Bool = false, load: Double = 0) -> CityVoxelTitan {
        CityVoxelTitan(wake: wake, load: load, winking: winking,
                       date: Date(timeIntervalSinceReferenceDate: time), reduceMotion: reduceMotion)
    }

    @Test("The crouched guardian keeps a broad, grounded silhouette through waking and waving")
    func solidSilhouetteDuringWake() {
        let scale = Float(CityVoxelTitan.scale)
        let poses = [titan(wake: 0), titan(wake: 0.25), titan(wake: 0.5), titan(wake: 0.75),
                     titan(wake: 1), titan(wake: 1, time: 0.5), titan(wake: 1, time: 0.8)]
        for pose in poses {
            let box = pose.worldBox(at: .zero)
            #expect(box.minZ == 0)
            // Measure the shoulder span along the sculpt's own horizontal
            // axis; yaw foreshortens it in the world-aligned culling box.
            let front = pose.stack().worldBox(at: .zero, scale: CityVoxelTitan.scale)
            #expect(front.footprint.width > front.maxZ)
            #expect(box.footprint.width >= 24 && box.footprint.width <= 36)
            #expect(box.footprint.height >= 12 && box.footprint.height <= 28)

            // Test the sculpted head, trunk and appendages at two views, not
            // merely intersecting AABBs: a detached large limb must fail.
            for angle in [CityVoxelTitan.angle, (CityVoxelTitan.angle + 4) & 15] {
                let pixels = pose.stack().rasterize(angle: angle, stride: 3, modelScale: scale)
                #expect(dominantComponentFraction(pixels) > 0.94, "Detached silhouette in \(pose.key), turn \(angle)")
            }
        }
    }

    @Test("Waking raises head and shoulder sockets without lifting the feet off the terrace")
    func wakeLiftsSocketsOverStableGround() {
        let asleep = CityVoxelTitan.resting
        let awake = titan(wake: 1)
        let support = CityVoxelGolemTerrace.deckZ
        let anchor = IsoProjection.project(0, 0, support)
        let restBox = asleep.worldBox(at: .zero, surfaceZ: support)
        let wakeBox = awake.worldBox(at: .zero, surfaceZ: support)
        #expect(restBox.minZ == support)
        #expect(wakeBox.minZ == support)
        #expect(wakeBox.maxZ > restBox.maxZ + 3)
        #expect(awake.headSocket(at: anchor).y < asleep.headSocket(at: anchor).y - 10)

        let restPerches = CityVoxelTitan.shoulderPerches(at: anchor, wake: 0, winking: false)
        let wakePerches = CityVoxelTitan.shoulderPerches(at: anchor, wake: 1, winking: false)
        #expect(restPerches.count == 2)
        #expect(wakePerches.count == 2)
        for (rest, raised) in zip(restPerches, wakePerches) {
            #expect(abs(raised.x - rest.x) < 1e-6)
            #expect(raised.y < rest.y - 10)
        }
    }

    @Test("Eye lights stay on the carved face and a wink closes just one socket")
    func eyeLightsTrackTheFace() {
        let awake = titan(wake: 1, load: 1)
        let wink = titan(wake: 1, winking: true, load: 1)
        #expect(CityVoxelTitan.resting.lights.count == 1)
        let eyes = awake.lights.filter { $0.color == 0xFFAC42 }
        let openInWink = wink.lights.filter { $0.color == 0xFFAC42 }
        #expect(eyes.count == 2)
        #expect(openInWink.count == 1)
        #expect(eyes.contains { eye in openInWink.contains { $0.position == eye.position } })
        let unit = CityVoxelTitan.scale / CityVoxelStack.groundTexelsPerWorldUnit
        let pixels = awake.stack().rasterize(angle: CityVoxelTitan.angle, stride: 1)
        let origin = IsoProjection.project(0, 0, 0)
        for eye in eyes {
            let position = eye.position
            let point = IsoProjection.project(CGFloat(position.x) * unit, CGFloat(position.y) * unit,
                                              CGFloat(position.z) * unit)
            #expect(awake.projectedBounds(at: origin).contains(point))
            let pitch = unit * IsoProjection.s
            let x = Int((pixels.anchor.x + (point.x - origin.x) / pitch).rounded())
            let y = Int((pixels.anchor.y + (point.y - origin.y) / pitch).rounded())
            guard (0..<pixels.width).contains(x), (0..<pixels.height).contains(y) else {
                Issue.record("The eye light projects outside the sculpt")
                continue
            }
            let neighborhood = (max(0, y - 8)..<min(pixels.height, y + 9)).contains { row in
                (max(0, x - 8)..<min(pixels.width, x + 9)).contains { col in
                    let pixel = pixels.pixels[row * pixels.width + col]
                    return pixel.alpha > 0 && pixel.emission > 0 && [0xF5A036, 0xFFCA55].contains(pixel.color)
                }
            }
            #expect(neighborhood, "The emitted light fell off the sculpted eye")
        }
    }

    @Test("Landmark and terrace stay inside the authored terrain clearing")
    func figureEnvelope() {
        let ground = CGRect(x: 0, y: 0, width: 180, height: 180)
        let unshifted = CityVoxelTitan.center(in: ground)
        let civic = CityPlot(
            node: ClusterNode(name: "ood-test", gpuType: "H200", profile: "h200", vramGB: 141,
                              gpuCount: 1, state: "idle", status: .idle, stateLabel: "idle", jobs: []),
            gpuIndex: 0, gpuCount: 1, x: unshifted.x, y: unshifted.y - 16,
            w: 12, d: 6, mode: .lit, buildings: [], hasCrane: false
        )
        let center = CityVoxelTitan.center(in: ground, civicPlots: [civic])
        let terrace = CityVoxelGolemTerrace.deckFootprint(center: center)
        #expect(ground.contains(terrace))
        #expect(center.y > unshifted.y)
        #expect(terrace.minY >= civic.y + civic.d + 9.9)
        for pose in [CityVoxelTitan.resting, titan(wake: 1), titan(wake: 1, time: 0.8)] {
            let box = pose.worldBox(at: center, surfaceZ: CityVoxelGolemTerrace.deckZ)
            #expect(ground.contains(box.footprint))
            let anchor = IsoProjection.project(center.x, center.y, box.minZ)
            let projected = pose.projectedBounds(at: anchor)
            let pixel = CityVoxelTitan.scale * IsoProjection.s / CityVoxelStack.groundTexelsPerWorldUnit
            #expect(box.projectedBounds.insetBy(dx: -pixel, dy: -pixel).contains(projected))
        }
    }

    @Test("World offsets carry the sculpt and projection together")
    func worldOffset() {
        let pose = titan(wake: 0.5)
        let first = pose.worldBox(at: .zero)
        let offset = CGPoint(x: 10, y: 20)
        let raised = pose.worldBox(at: offset, surfaceZ: 2)
        #expect(abs(raised.minX - first.minX - 10) < 1e-6)
        #expect(abs(raised.maxX - first.maxX - 10) < 1e-6)
        #expect(abs(raised.minY - first.minY - 20) < 1e-6)
        #expect(abs(raised.maxY - first.maxY - 20) < 1e-6)
        #expect(abs(raised.minZ - first.minZ - 2) < 1e-6)
        #expect(abs(raised.maxZ - first.maxZ - 2) < 1e-6)

        let shift = IsoProjection.project(offset.x, offset.y, 2)
        let a = pose.projectedBounds(at: .zero)
        let b = pose.projectedBounds(at: shift)
        #expect(abs(b.minX - a.minX - shift.x) < 1e-6)
        #expect(abs(b.minY - a.minY - shift.y) < 1e-6)
        #expect(b.size == a.size)
    }

    @Test("Identical poses and reduced motion keep deterministic geometry")
    func deterministicPoses() {
        let a = titan(wake: 1, time: 0.5, reduceMotion: true)
        let b = titan(wake: 1, time: 0.8, reduceMotion: true, load: 1)
        let waving = titan(wake: 1, time: 0.8)
        #expect(a.worldBox(at: .zero) == b.worldBox(at: .zero))
        #expect(a.projectedBounds(at: .zero) == b.projectedBounds(at: .zero))

        func sameSculpt(_ a: CityVoxelBuffer, _ b: CityVoxelBuffer) -> Bool {
            a.anchor == b.anchor && a.width == b.width && a.height == b.height
                && zip(a.pixels, b.pixels).allSatisfy { left, right in
                    left.alpha == right.alpha && left.z == right.z && left.color == right.color
                }
        }
        let first = a.stack().rasterize(angle: CityVoxelTitan.angle, stride: 3)
        let second = b.stack().rasterize(angle: CityVoxelTitan.angle, stride: 3)
        let animated = waving.stack().rasterize(angle: CityVoxelTitan.angle, stride: 3)
        #expect(sameSculpt(first, second))
        #expect(!sameSculpt(first, animated))
    }

    @Test("Pupils turn toward their target without leaving the socket")
    func directionalGaze() {
        let eyes = CGPoint(x: 8, y: 16)
        let left = CGPoint(x: -100, y: 600)
        let right = CGPoint(x: 500, y: -500)
        func gaze(_ target: CGPoint, wake: Double = 1, reduceMotion: Bool = false) -> CGPoint {
            CityTitanGaze.pupilOffset(from: eyes, toward: target, wake: wake, reduceMotion: reduceMotion)
        }
        #expect(gaze(left) == CGPoint(x: -1.1, y: 0.45))
        #expect(gaze(right) == CGPoint(x: 1.1, y: -0.45))
        #expect(gaze(right, wake: 0.25) == CGPoint(x: 0.55, y: -0.225))
        #expect(gaze(left, reduceMotion: true) == .zero)
        #expect(gaze(left, wake: 0) == .zero)
    }

    private func dominantComponentFraction(_ image: CityVoxelBuffer) -> Double {
        var remaining = image.pixels.map { $0.alpha > 0 }
        var pending: [Int] = []
        var largest = 0
        var painted = 0
        for start in remaining.indices where remaining[start] {
            pending.append(start)
            remaining[start] = false
            var visited = 0
            while let i = pending.popLast() {
                visited += 1
                func add(_ next: Int) {
                    if remaining[next] {
                        remaining[next] = false
                        pending.append(next)
                    }
                }
                if i % image.width > 0 { add(i - 1) }
                if i % image.width < image.width - 1 { add(i + 1) }
                if i >= image.width { add(i - image.width) }
                if i + image.width < remaining.count { add(i + image.width) }
            }
            largest = max(largest, visited)
            painted += visited
        }
        return Double(largest) / Double(max(1, painted))
    }
}
