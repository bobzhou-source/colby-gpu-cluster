import Metal

/// The bay and the river. The mirror is found once per traced sample and lit with the world; ripples, foam and glints move over the finished picture.
final class WaterPass: EnginePass {
    private let mirror: MTLComputePipelineState, surface: MTLRenderPipelineState
    /// The GPU writes 1 here the first time it meets water, so a view of dry land never asks for frames.
    private let wet: MTLBuffer
    var isMoving: Bool { wet.contents().load(as: UInt32.self) != 0 }

    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws {
        mirror = try device.makeComputePipelineState(function: EffectPipes.function("fxMirror", library))
        surface = try EffectPipes.over(device, library, format, "fxScreenVertex", "fxWaterFragment")
        wet = try EffectPipes.buffer(device, 4) }

    func afterTrace(_ c: PassContext) {
        guard c.tracedCount > 0, let e = c.commands.makeComputeCommandEncoder() else { return }
        var frame = c.frame
        e.setComputePipelineState(mirror); c.use(e)
        e.setBytes(&frame, length: MemoryLayout<FrameConstants>.stride, index: 0)
        for (i, b) in [c.scene, c.rays, c.traced, wet].enumerated() { e.setBuffer(b, offset: 0, index: i + 1) }
        e.dispatchThreadgroups(MTLSize(width: c.tracedCount, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: Tile.side, height: Tile.side, depth: 1))
        e.endEncoding() }

    func overPicture(_ c: PassContext, _ encoder: MTLRenderCommandEncoder) {
        guard isMoving else { return }
        EffectPipes.bind(c, encoder); encoder.setRenderPipelineState(surface)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
}
