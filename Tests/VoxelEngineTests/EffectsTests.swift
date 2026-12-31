import Metal
import simd
import XCTest
@testable import VoxelEngine

/// Water, plumes and weather over a small hand-made surface: flat land, a bay, and a wall that stands nearer to the viewer.
final class EffectsTests: XCTestCase {
    private static let side = 96, rise = Float(2 * 3.4 / 5.5)
    private nonisolated(unsafe) static var library: MTLLibrary?
    private var device: MTLDevice!, queue: MTLCommandQueue!, water: WaterPass!, volumes: VolumesPass!, weather: WeatherPass!

    override func setUpWithError() throws {
        guard let d = MTLCreateSystemDefaultDevice(), d.supportsFamily(.apple7) else { throw XCTSkip("needs an Apple GPU") }
        let shaders = try XCTUnwrap(EngineShaders.folder)
        let library = try Self.library ?? d.makeLibrary(source: ShaderSource.world(shaders), options: nil); Self.library = library
        device = d; queue = try XCTUnwrap(d.makeCommandQueue())
        water = try WaterPass(device: d, library: library, format: .bgra8Unorm); volumes = try VolumesPass(device: d, library: library, format: .bgra8Unorm); weather = try WeatherPass(device: d, library: library, format: .bgra8Unorm) }

    private enum Ground { case land, bay, walled }
    /// Every sample sees flat ground at height 0; `.bay` floods it, `.walled` puts something solid far in front of the left half.
    /// `boat` stands a red wall in the water, 16 samples square, as a mover in the side layer.
    /// `lattice` is the art pixel in target pixels, 0 for smooth.
    /// Projected units per target pixel: open water needs a wide view to hold a group of ripples.
    private func pixel(_ ground: Ground) -> Float { ground == .bay ? 3 : 0.5 }
    private func draw(_ ground: Ground = .land, sky: Sky = Sky(), plumes: [Plume] = [], time: Double = 100, lattice: Float = 0, boat: Bool = false) throws -> [UInt32] {
        let n = Self.side, pixel = pixel(ground), cells = 64, cell: Float = 360
        var frame = FrameConstants(); frame.cam = SIMD4(250 - Float(n) * pixel / 2, 100, pixel, lattice * pixel); frame.origin = SIMD4(0, 0, 1, Int32(n / 16)); frame.size = SIMD4(UInt32(n), UInt32(n), 1, 1); frame.bins = SIMD4(0, 0, 1e-5, 0)
        var rays = [Ray](repeating: Ray(a: 0, b: 0, s: 0, info: 0x8000_0000 | (ground == .bay ? 0x4000_0000 : 0)), count: n * n)
        if ground == .walled { for i in rays.indices where i % n < n / 2 { rays[i] = Ray(a: 0x808080, b: 0xFFFF, s: 4000, info: 0x8000_0001) } }
        let surface = [SIMD2<Float>](repeating: SIMD2(ground == .bay ? -54 : 0, ground == .bay ? 0 : -1e9), count: cells * cells)
        func buffer<T>(_ a: [T]) throws -> MTLBuffer { try a.withUnsafeBytes { try XCTUnwrap(device.makeBuffer(bytes: $0.baseAddress!, length: max(64, $0.count))) } }
        let land = try buffer(surface), none = try buffer([UInt32](repeating: 0, count: 64)), z = none.gpuAddress
        var table = SceneTable(slots: z, models: z, grid: z, bricks: z, attrs: z, indices: z, viewStart: z, viewList: z, viewNear: z, sunStart: z, sunList: z, mirrorStart: z, mirrorList: z, lampStart: z, lamps: z, lit: z, ground: land.gpuAddress, paint: z, skin: z)
        table.land = SIMD4(-200 * 36, -200 * 36, 1 / cell, 0); table.landSize = SIMD4(UInt32(cells), UInt32(cells), 0, 0)
        let scene = try buffer([table]), kept = try buffer(rays), (layer, table2) = try mover(boat, over: rays, pixel: pixel), tiles = try buffer(table2), side = try buffer(layer), all = (0..<n * n / 256).map { SIMD2(UInt32($0 % (n / 16)), UInt32($0 / (n / 16))) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: n, height: n, mipmapped: false); d.usage = .renderTarget; d.storageMode = .shared
        let target = try XCTUnwrap(device.makeTexture(descriptor: d)), commands = try XCTUnwrap(queue.makeCommandBuffer())
        let context = PassContext(commands: commands, frame: frame, scene: scene, sceneOffset: 0, resources: [land, none], rays: kept, layer: side, tiles: tiles, tilesOffset: 0, sky: sky, time: time, viewport: SIMD2(n, n), traced: try buffer(all), tracedOffset: 0, tracedCount: all.count)
        volumes.plumes = plumes; let passes: [EnginePass] = [water, volumes, weather]; for p in passes { p.afterTrace(context) }
        let r = MTLRenderPassDescriptor(); r.colorAttachments[0].texture = target; r.colorAttachments[0].loadAction = .clear; r.colorAttachments[0].clearColor = MTLClearColor(red: 0.2, green: 0.4, blue: 0.4, alpha: 1); r.colorAttachments[0].storeAction = .store
        let e = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: r)); for p in passes { p.overPicture(context, e) }; e.endEncoding(); commands.commit(); commands.waitUntilCompleted(); XCTAssertNil(commands.error)
        var out = [UInt32](repeating: 0, count: n * n); out.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: n * 4, from: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0) }; return out }

    /// One tile of the side layer: a wall whose foot is the tile's lower edge, facing the viewer, so depth grows with height.
    private func mover(_ on: Bool, over rays: [Ray], pixel: Float) -> ([Ray], [UInt16]) { let n = Self.side; var table = [UInt16](repeating: 0, count: n * n / 256); guard on else { return ([Ray](repeating: Ray(), count: 256), table) }
        table[2 * n / 16 + 3] = 1
        return ((0..<256).map { Ray(a: 0xFF0000, b: 0xFFFF, s: Float(16 - $0 / 16) * pixel / 6.8 * 36, info: 0x8000_0001) }, table) }

    private var storm: Sky { var s = Sky(); s.rain = 1; s.overcast = 1; s.wind = SIMD2(2, 1); return s }
    /// World point on the ground under the middle of the view.
    private func centre(_ dx: Float = 0) -> SIMD3<Float> { let b = (100 + Float(Self.side) * 0.25 - 30) / 3.4; return SIMD3((b + dx) / 2, (b - dx) / 2, 0) }
    private func smoke(_ dx: Float = 0) -> Plume { Plume(id: 3, kind: .smoke, base: centre(dx), reach: SIMD3(0, 0, 2), radius: SIMD2(0.5, 0.9), strength: 1, rate: 0.3) }
    private func changed(_ a: [UInt32], _ b: [UInt32]) -> [Int] { a.indices.filter { a[$0] != b[$0] } }

    func testNothingToDrawLeavesThePictureAlone() throws {
        let picture = try draw(); XCTAssertEqual(Set(picture).count, 1); XCTAssertFalse(water.isMoving || volumes.isMoving || weather.isMoving, "a quiet scene must not ask for frames") }

    func testAStandingClockGivesTheSamePictureAndARunningOneDoesNot() throws {
        for (name, sky, ground, plumes) in [("rain", storm, Ground.land, []), ("smoke", Sky(), .land, [smoke()]), ("water", Sky(), .bay, [])] as [(String, Sky, Ground, [Plume])] {
            let a = try draw(ground, sky: sky, plumes: plumes, time: 100), again = try draw(ground, sky: sky, plumes: plumes, time: 100), later = try draw(ground, sky: sky, plumes: plumes, time: 102)
            XCTAssertEqual(a, again, name); XCTAssertNotEqual(a, later, "\(name) should move") } }

    func testWaterAsksForFramesOnlyWhileItIsInView() throws {
        _ = try draw(.bay); XCTAssertTrue(water.isMoving); _ = try draw(.land); XCTAssertFalse(water.isMoving, "the view moved to dry land") }

    func testASolidInFrontHidesAPlume() throws {
        // The wall fills the left half: smoke there vanishes, smoke on the right stays as it was in the open.
        let left = smoke(-2.4), right = smoke(2.4), bare = try draw(.walled)
        XCTAssertFalse(changed(try draw(.land), try draw(.land, plumes: [left])).isEmpty, "visible in the open")
        XCTAssertEqual(try draw(.walled, plumes: [left]), bare)
        XCTAssertEqual(changed(bare, try draw(.walled, plumes: [right])), changed(try draw(.land), try draw(.land, plumes: [right]))) }

    func testALampsConeIsSmoothFadesAndIsHiddenByAWall() throws {
        // Across the view, clear of the ground: brightest near the lamp, no beads along it, nothing left at the end.
        func lamp(_ stop: Float = 1) -> Plume { let a = centre(-5) + SIMD3(0.8, 0.8, 1), b = centre(5) + SIMD3(0.8, 0.8, 1); return Plume(id: 3, kind: .light, base: a, reach: b - a, radius: SIMD2(0.1, 0.8), strength: 1, rate: 0, color: 0xFFFFFF, stop: stop) }
        let n = Self.side, bare = try draw(), lit = try draw(plumes: [lamp()]), hit = changed(bare, lit); XCTAssertGreaterThan(hit.count, 200)
        func peak(_ picture: [UInt32], _ x: Int) -> Int { (0..<n).map { Int(picture[$0 * n + x] >> 16 & 255) }.max()! }
        let along = stride(from: 8, to: n - 8, by: 8).map { x in (0..<8).map { peak(lit, x + $0) }.max()! }
        for (a, b) in zip(along, along.dropFirst()) { XCTAssertLessThanOrEqual(b, a + 6, "a bead: \(along)") }; XCTAssertGreaterThan(along.first!, along.last! + 60)
        XCTAssertTrue(changed(bare, try draw(plumes: [lamp(0.3)])).allSatisfy { $0 % n < n * 2 / 3 }, "light behind the wall that stopped it")
        XCTAssertTrue(changed(try draw(.walled), try draw(.walled, plumes: [lamp()])).allSatisfy { $0 % n >= n / 2 }, "a wall in front hides it") }

    func testAMoverIsMirroredInTheWaterBelowIt() throws {
        // The kept mirror was made before anything moved, so a boat's reflection has to follow the boat every frame.
        func red(_ p: UInt32) -> Int { Int(p >> 16 & 255) }
        let n = Self.side, calm = try draw(.bay), boat = try draw(.bay, boat: true); var below = 0, beside = 0
        for y in 49..<60 { for x in 51..<61 where red(boat[y * n + x]) > red(calm[y * n + x]) + 30 { below += 1 }; for x in 0..<30 where boat[y * n + x] != calm[y * n + x] { beside += 1 } }
        XCTAssertGreaterThan(below, 90, "of 110 pixels under the boat"); XCTAssertEqual(beside, 0) }

    func testRainStaysInFrontOfNothingNearer() throws {
        let hit = changed(try draw(.walled), try draw(.walled, sky: { var s = Sky(); s.rain = 1; return s }()))
        XCTAssertTrue(hit.contains { $0 % Self.side >= Self.side / 2 }, "rain falls beside the wall") }

    func testEffectsKeepToTheArtPixels() throws {
        // Three target pixels to an art pixel: every block must be one colour, or effects would look finer than the models.
        let cell = 3, n = Self.side
        for (name, sky, ground, plumes) in [("rain", storm, Ground.bay, []), ("smoke", Sky(), .land, [smoke()]), ("water", Sky(), .bay, [])] as [(String, Sky, Ground, [Plume])] {
            // The lattice starts at projected zero, so find where it falls in the view. Ripples come and go: look at a few moments.
            let one = pixel(ground), x0 = 250 - Float(n) * one / 2, w = one * Float(cell); var colours = Set<UInt32>(), split = 0
            func block(_ x: Int, _ y: Int) -> SIMD2<Int> { SIMD2(Int(((x0 + (Float(x) + 0.5) * one) / w).rounded(.down)), Int(((100 + (Float(y) + 0.5) * one) / w).rounded(.down))) }
            for time in stride(from: 100.0, to: 130, by: 3) { let picture = try draw(ground, sky: sky, plumes: plumes, time: time, lattice: Float(cell)); colours.formUnion(picture)
                var seen: [SIMD2<Int>: UInt32] = [:]; for y in 0..<n { for x in 0..<n { let b = block(x, y); if let c = seen[b] { split += c == picture[y * n + x] ? 0 : 1 } else { seen[b] = picture[y * n + x] } } } }
            XCTAssertGreaterThan(colours.count, 1, "\(name) drew nothing"); XCTAssertEqual(split, 0, name) } }

    func testPlumesAreCulledAndOrderedFarToNear() {
        let near = Plume(id: 1, kind: .steam, base: SIMD3(12, 12, 0), reach: SIMD3(0, 0, 3), radius: SIMD2(0.3, 0.8), strength: 1, rate: 0.2), far = Plume(id: 2, kind: .fire, base: SIMD3(8, 8, 0), reach: SIMD3(0, 0, 3), radius: SIMD2(0.5, 0.5), strength: 1, rate: 1), away = Plume(id: 3, kind: .dust, base: SIMD3(400, 0, 0), reach: SIMD3(1, 1, 1), radius: SIMD2(0.3, 0.8), strength: 1, rate: 0.2)
        let (quads, puffs) = VolumesPass.build([near, away, far], time: 5, wind: .zero, low: SIMD2(200, 40), high: SIMD2(300, 140))
        XCTAssertEqual(quads.count, 2); XCTAssertEqual(quads.reduce(0) { $0 + Int($1.run.y) }, puffs.count)
        let place = quads.map { q in puffs[Int(q.run.x)..<Int(q.run.x + q.run.y)].map(\.at.z).min()! }; XCTAssertLessThan(quads[0].box.y, quads[1].box.y); XCTAssertEqual(place.count, 2)
        for q in quads { for p in puffs[Int(q.run.x)..<Int(q.run.x + q.run.y)] { XCTAssertTrue(p.at.x - p.at.w >= q.box.x && p.at.x + p.at.w <= q.box.z && p.at.y - p.at.w >= q.box.y && p.at.y + p.at.w <= q.box.w, "a puff outside its quad would be cut off") } } }

    func testABurstEndsClean() {
        // One-shot dust and spray must have faded out by age 1, or they would pop when the app removes them.
        for kind in [Plume.Kind.dust, .glow, .spray] { let p = Plume(id: 9, kind: kind, base: SIMD3(10, 10, 0), reach: SIMD3(1.5, 1.5, 2), radius: SIMD2(0.2, 0.5), strength: 1, rate: 0, age: 1)
            let (_, puffs) = VolumesPass.build([p], time: 5, wind: .zero, low: SIMD2(0, 0), high: SIMD2(500, 500)); XCTAssertTrue(puffs.isEmpty, "\(kind) leaves \(puffs.count) puffs") } }
}
