import Metal
import simd

/// Rain, snow, ash, lightning and mist, straight from `Sky`. Nothing is simulated: every drop is a function of the clock and its place.
final class WeatherPass: EnginePass {
    private let fall, leaves, splash, bolt, haze: MTLRenderPipelineState
    private var moving = false
    var isMoving: Bool { moving }

    /// One lattice of drops. Mirrors FxRain in Weather.metal.
    struct Drops {
        var grid: SIMD4<Float>, count: SIMD4<UInt32>
        enum Kind: UInt32 { case rain, snow, ash, leaf }
        /// Enough cells to cover the view and everything that falls into it from below its lower edge.
        init(_ kind: Kind, frame: FrameConstants, viewport: SIMD2<Int>) {
            let side = Float(max(1, frame.origin.z)), pixel = frame.cam.z * side
            let spacing = kind == .leaf ? max(8, 12 * pixel) : max(kind == .rain ? 16 : 12, 11 / pixel) * pixel
            let high: Float = kind == .rain ? 13 : kind == .snow ? 8 : 5, low = SIMD2(frame.cam.x, frame.cam.y) + SIMD2(Float(frame.origin.x), Float(frame.origin.y)) * frame.cam.z, span = SIMD2(Float(viewport.x), Float(viewport.y)) * pixel
            let lean = high * 2.5, a = ((low - SIMD2(lean, 0)) / spacing).rounded(.down), b = ((low + span + SIMD2(lean, high * 5.5 + lean)) / spacing).rounded(.up)
            grid = SIMD4(a.x, a.y, spacing, high); count = SIMD4(UInt32(b.x - a.x), UInt32(b.y - a.y), kind.rawValue, 41 + 7919 * kind.rawValue) }
        var total: Int { Int(count.x) * Int(count.y) }
    }

    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws {
        fall = try EffectPipes.over(device, library, format, "fxFallVertex", "fxMarkFragment")
        leaves = try EffectPipes.over(device, library, format, "fxLeafVertex", "fxMarkFragment")
        splash = try EffectPipes.over(device, library, format, "fxSplashVertex", "fxMarkFragment")
        bolt = try EffectPipes.over(device, library, format, "fxBoltVertex", "fxMarkFragment")
        haze = try EffectPipes.over(device, library, format, "fxHazeVertex", "fxHazeFragment") }

    /// Mist on the water, the veil of a storm, and the wash of a lightning flash, each 0...1.
    static func haze(_ s: Sky) -> SIMD4<Float> {
        let storm = min(1, max(s.rain, 2.5 * (s.snowfall - 0.6))), still = max(0, 1 - simd_length(s.wind) / 3)
        return SIMD4(min(1, 0.35 * storm + 0.35 * s.overcast * still), 0.07 * min(1, max(0, (s.overcast - 0.3) / 0.6)) + 0.12 * max(0, s.snowfall - 0.6), 0.16 * min(1, s.flash), 0) }

    func overPicture(_ c: PassContext, _ encoder: MTLRenderCommandEncoder) {
        let s = c.sky; var amount = Self.haze(s)
        moving = s.rain > 0 || s.snowfall > 0 || s.ash > 0 || s.flash > 0 || amount.x > 0 || s.calendarTint.y > 0
        guard moving || amount.y > 0 else { return }
        EffectPipes.bind(c, encoder)
        if amount != .zero { encoder.setFragmentBytes(&amount, length: 16, index: 6); encoder.setRenderPipelineState(haze); encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
        for (kind, level) in [(Drops.Kind.rain, s.rain), (.snow, s.snowfall), (.ash, s.ash)] where level > 0 {
            var d = Drops(kind, frame: c.frame, viewport: c.viewport); encoder.setVertexBytes(&d, length: MemoryLayout<Drops>.stride, index: 6)
            encoder.setRenderPipelineState(fall); encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.total)
            if kind == .rain { encoder.setRenderPipelineState(splash); encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.total * 2) } }
        if s.calendarTint.y > 0 {
            var d = Drops(.leaf, frame: c.frame, viewport: c.viewport)
            d.grid.w = s.calendarTint.y
            encoder.setVertexBytes(&d, length: MemoryLayout<Drops>.stride, index: 6)
            encoder.setRenderPipelineState(leaves)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.total)
        }
        if s.flash > 0.02 {
            encoder.setRenderPipelineState(bolt)
            func draw(_ target: SIMD4<Float>) {
                var point = target
                encoder.setVertexBytes(&point, length: 16, index: 6)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 26)
            }
            if s.bolts.isEmpty { draw(.zero) } else { for point in s.bolts { draw(point) } }
        }
    }
}
