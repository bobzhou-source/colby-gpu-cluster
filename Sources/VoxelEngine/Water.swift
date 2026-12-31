import Foundation
import Metal

/// The bay and the river. The mirror is found once per traced sample and lit with the world; ripples, foam and glints move over the finished picture.
final class WaterPass: EnginePass {
    private let mirror: MTLComputePipelineState, surface: MTLRenderPipelineState
    private let sight: Sight
    private let device: MTLDevice
    private var turn = 0, last: FrameConstants?
    /// What each tile of the ray torus holds: 0 no water, 1 some or unknown, 2 only water. Belongs to one zoom.
    private var kinds: MTLBuffer?
    /// Moving water asks for frames; a view without any stops asking once the GPU has said so.
    var isMoving: Bool { sight.moving }

    /// What the GPU reported about the newest view. Completion handlers write it from their own thread.
    private final class Sight: @unchecked Sendable {
        private let lock = NSLock()
        private var newest = 0, answered = 0, wet = false
        let flags: [MTLBuffer]
        init(_ f: [MTLBuffer]) { flags = f }
        var moving: Bool { lock.withLock { wet || newest != answered } }
        func ask() -> Int { lock.withLock { newest += 1; return newest } }
        func answer(_ n: Int, _ turn: Int) { let water = flags[turn].contents().load(as: UInt32.self) != 0; lock.withLock { if n > answered { (answered, wet) = (n, water) } } }
    }

    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws {
        mirror = try device.makeComputePipelineState(function: EffectPipes.function("fxMirror", library))
        surface = try EffectPipes.over(device, library, format, "fxWaterVertex", "fxWaterFragment")
        self.device = device; sight = Sight(try (0..<3).map { _ in try EffectPipes.buffer(device, 4) }) }

    /// A new zoom starts with every tile unknown; the look for false sky fills them in.
    func tiles(_ f: FrameConstants) -> MTLBuffer? {
        if let kinds, let last, last.cam == f.cam, last.size == f.size { return kinds }
        let n = Int(f.size.x / 16) * Int(f.size.y / 16)
        kinds = [UInt32](repeating: 1, count: max(4, n)).withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        last = f; fresh = true
        return kinds }
    private var fresh = false

    func afterTrace(_ c: PassContext) {
        guard c.tracedCount > 0, let kinds = tiles(c.frame), let e = c.commands.compute("water mirror") else { return }
        var frame = c.frame
        e.setComputePipelineState(mirror); c.use(e)
        e.setBytes(&frame, length: MemoryLayout<FrameConstants>.stride, index: 0)
        for (i, b) in [(c.scene, c.sceneOffset), (c.rays, 0), (c.traced, c.tracedOffset), (kinds, 0)].enumerated() { e.setBuffer(b.0, offset: b.1, index: i + 1) }
        e.setThreadgroupMemoryLength(16, index: 0)
        e.dispatchThreadgroups(MTLSize(width: c.tracedCount, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: Tile.side, height: Tile.side, depth: 1))
        e.endEncoding() }

    func overPicture(_ c: PassContext, _ encoder: MTLRenderCommandEncoder) {
        // Only a changed view can gain or lose its water.
        let known = tiles(c.frame), changed = c.tracedCount > 0 || fresh || last?.origin != c.frame.origin
        guard changed || isMoving, let known else { return }
        last = c.frame; fresh = false; turn = (turn + 1) % sight.flags.count
        let flag = sight.flags[turn]; flag.contents().storeBytes(of: 0, as: UInt32.self)
        if changed { let n = sight.ask(); c.commands.addCompletedHandler { [sight, turn] _ in sight.answer(n, turn) } }
        EffectPipes.bind(c, encoder); encoder.setRenderPipelineState(surface); encoder.setFragmentBuffer(flag, offset: 0, index: 6); encoder.setVertexBuffer(known, offset: 0, index: 6)
        let low = SIMD2(c.frame.origin.x, c.frame.origin.y), high = low &+ SIMD2(Int32(c.viewport.x), Int32(c.viewport.y)) &* max(1, c.frame.origin.z) &- 1, span = (high &>> 4) &- (low &>> 4) &+ 1
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(span.x) * Int(span.y)) }
}
