import Foundation
import Metal

/// The bay and the river. The mirror is found once per traced sample and lit with the world; ripples, foam and glints move over the finished picture.
final class WaterPass: EnginePass {
    private let mirror: MTLComputePipelineState, surface: MTLRenderPipelineState
    private let sight = Sight()
    private var flags: [MTLBuffer] = [], turn = 0, last: FrameConstants?
    /// Moving water asks for frames; a view without any stops asking once the GPU has said so.
    var isMoving: Bool { sight.moving }

    /// What the GPU reported about the newest view. Completion handlers write it from their own thread.
    private final class Sight: @unchecked Sendable {
        private let lock = NSLock()
        private var newest = 0, answered = 0, wet = false
        var moving: Bool { lock.withLock { wet || newest != answered } }
        func ask() -> Int { lock.withLock { newest += 1; return newest } }
        func answer(_ n: Int, _ water: Bool) { lock.withLock { if n > answered { (answered, wet) = (n, water) } } }
    }

    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws {
        mirror = try device.makeComputePipelineState(function: EffectPipes.function("fxMirror", library))
        surface = try EffectPipes.over(device, library, format, "fxScreenVertex", "fxWaterFragment")
        for _ in 0..<3 { flags.append(try EffectPipes.buffer(device, 4)) } }

    func afterTrace(_ c: PassContext) {
        guard c.tracedCount > 0, let e = c.commands.makeComputeCommandEncoder() else { return }
        var frame = c.frame
        e.setComputePipelineState(mirror); c.use(e)
        e.setBytes(&frame, length: MemoryLayout<FrameConstants>.stride, index: 0)
        for (i, b) in [(c.scene, c.sceneOffset), (c.rays, 0), (c.traced, c.tracedOffset)].enumerated() { e.setBuffer(b.0, offset: b.1, index: i + 1) }
        e.dispatchThreadgroups(MTLSize(width: c.tracedCount, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: Tile.side, height: Tile.side, depth: 1))
        e.endEncoding() }

    func overPicture(_ c: PassContext, _ encoder: MTLRenderCommandEncoder) {
        // Only a changed view can gain or lose its water.
        let changed = c.tracedCount > 0 || last.map { $0.origin != c.frame.origin || $0.cam != c.frame.cam || $0.size != c.frame.size } ?? true
        guard changed || isMoving else { return }
        last = c.frame; turn = (turn + 1) % flags.count
        let flag = flags[turn]; flag.contents().storeBytes(of: 0, as: UInt32.self)
        if changed { let n = sight.ask(); c.commands.addCompletedHandler { [sight] _ in sight.answer(n, flag.contents().load(as: UInt32.self) != 0) } }
        EffectPipes.bind(c, encoder); encoder.setRenderPipelineState(surface); encoder.setFragmentBuffer(flag, offset: 0, index: 6)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
}
