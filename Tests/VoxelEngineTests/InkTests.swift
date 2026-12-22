import CoreGraphics
import Metal
import XCTest
@testable import VoxelEngine

/// Ink stands in for Quartz, so Quartz is the reference: every scene here is drawn by both.
final class InkTests: XCTestCase {
    private typealias Clip = (path: CGPath, evenOdd: Bool, antialias: Bool, inverse: Bool)
    private let size = (w: 240, h: 180), scale: CGFloat = 2
    private var queue: MTLCommandQueue!, ink: InkRenderer!

    override func setUpWithError() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else { throw XCTSkip("needs an Apple GPU") }
        let shaders = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/VoxelEngine/Shaders/Ink.metal")
        queue = try XCTUnwrap(device.makeCommandQueue())
        ink = try InkRenderer(queue: queue, library: device.makeLibrary(source: String(contentsOf: shaders, encoding: .utf8), options: nil)) }

    private func bitmap(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)! }
    private func quartz(_ paint: (CGContext) -> Void) -> [UInt8] {
        let c = bitmap(size.w, size.h)
        c.interpolationQuality = .none; c.translateBy(x: 0, y: CGFloat(size.h)); c.scaleBy(x: scale, y: -scale)
        paint(c)
        return Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: size.w * size.h * 4)) }
    private func read(_ texture: MTLTexture) throws -> [UInt8] {
        let buffer = try XCTUnwrap(queue.device.makeBuffer(length: texture.width * texture.height * 4)), command = try XCTUnwrap(queue.makeCommandBuffer()), blit = try XCTUnwrap(command.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(), sourceSize: .init(width: texture.width, height: texture.height, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: texture.width * 4, destinationBytesPerImage: texture.width * texture.height * 4)
        blit.endEncoding(); command.commit(); command.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt8.self), count: buffer.length)) }
    private func drawn(_ paint: (InkCanvas) -> Void) throws -> [UInt8] {
        let layer = InkLayer()
        try ink.redraw(layer, width: size.w, height: size.h, scale: scale, paint)
        return try read(XCTUnwrap(layer.texture)) }
    /// Largest channel difference, and how many pixels are further off than rounding can explain.
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> (worst: Int, far: Int) { var worst = 0, far = 0
        for i in stride(from: 0, to: a.count, by: 4) { let d = (0..<4).map { abs(Int(a[i + $0]) - Int(b[i + $0])) }.max()!; worst = max(worst, d); if d > 8 { far += 1 } }
        return (worst, far) }
    private func speckled() -> CGImage { let c = bitmap(61, 47), p = c.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<47 { for x in 0..<61 where (x * 7 + y * 13) % 5 != 0 { let i = (y * 61 + x) * 4; p[i] = 90; p[i + 1] = UInt8(y * 5); p[i + 2] = UInt8(x * 4); p[i + 3] = 255 } }
        return c.makeImage()! }
    private func color(_ c: SIMD4<Double>) -> CGColor { CGColor(srgbRed: c.x, green: c.y, blue: c.z, alpha: c.w) }

    func testRoadPaintSkyAndClipsMatchQuartz() throws {
        let marks = CGMutablePath() // Fractional, hard-edged, partly overlapping: lane paint at an arbitrary zoom.
        for i in 0..<12 { marks.addRect(CGRect(x: 6.3 + Double(i) * 8.77, y: 20.4 + Double(i) * 3.1, width: 5.21, height: 2.63)) }
        let kerb = CGMutablePath(); kerb.addLines(between: [.init(x: 4, y: 60.5), .init(x: 70, y: 32.2), .init(x: 111, y: 55), .init(x: 44, y: 84.7)]); kerb.closeSubpath()
        let pond = CGPath(ellipseIn: CGRect(x: 30, y: 30, width: 60, height: 34), transform: nil)
        let sky = SIMD4<Double>(0.31, 0.52, 0.77, 1), paint = SIMD4<Double>(0.95, 0.93, 0.8, 0.7), dusk = SIMD4<Double>(0.8, 0.35, 0.2, 0.5)
        let a = quartz { c in
            c.setFillColor(color(sky)); c.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
            c.setShouldAntialias(true); c.setFillColor(color(dusk)); c.addPath(kerb); c.fillPath()
            c.saveGState(); InkClipStep(path: pond, t: .identity, evenOdd: false, antialias: false, inverse: true).install(c)
            c.setShouldAntialias(false); c.setFillColor(color(paint)); c.addPath(marks); c.fillPath(); c.restoreGState()
            c.saveGState(); c.setBlendMode(.screen); c.setAlpha(0.6); c.setShouldAntialias(true); c.setFillColor(color(dusk)); c.addPath(pond); c.fillPath(); c.restoreGState() }
        let b = try drawn { c in
            c.fill(CGPath(rect: CGRect(x: 0, y: 0, width: 120, height: 90), transform: nil), InkPen(), evenOdd: false, antialias: false, color: sky)
            c.fill(kerb, InkPen(), evenOdd: false, antialias: true, color: dusk)
            let land = InkClip(nil, InkClipStep(path: pond, t: .identity, evenOdd: false, antialias: false, inverse: true))
            c.fill(marks, InkPen(clip: land), evenOdd: false, antialias: false, color: paint)
            c.fill(pond, InkPen(opacity: 0.6, blend: .screen), evenOdd: false, antialias: true, color: dusk) }
        XCTAssertLessThanOrEqual(difference(a, b).worst, 2) }

    func testImagesShrinkAndGroupLikeQuartz() throws {
        let image = speckled(), box = CGRect(x: 20.3, y: 14.6, width: 17.9, height: 13.8), low = CGRect(x: 60, y: 50, width: 22, height: 17)
        func place(_ c: CGContext, _ r: CGRect, _ q: CGInterpolationQuality) { c.saveGState(); c.interpolationQuality = q; c.translateBy(x: r.minX, y: r.maxY); c.scaleBy(x: 1, y: -1)
            c.draw(image, in: CGRect(origin: .zero, size: r.size)); c.restoreGState() }
        let hole = CGPath(ellipseIn: CGRect(x: 66, y: 53, width: 9, height: 9), transform: nil)
        let a = quartz { c in place(c, box, .medium); place(c, box.offsetBy(dx: 30, dy: 3), .none)
            c.beginTransparencyLayer(auxiliaryInfo: nil); place(c, low, .low); c.setBlendMode(.destinationOut); c.addPath(hole); c.fillPath(); c.endTransparencyLayer() }
        let b = try drawn { c in c.image(image, in: box, InkPen(), quality: .medium); c.image(image, in: box.offsetBy(dx: 30, dy: 3), InkPen(), quality: .none)
            c.beginLayer(); c.image(image, in: low, InkPen(), quality: .low); c.fill(hole, InkPen(blend: .destinationOut), evenOdd: false, antialias: true, color: SIMD4(0, 0, 0, 1)); c.endLayer() }
        XCTAssertLessThan(difference(a, b).far, 6) }

    func testAnUnchangedLayerCostsNoDrawingAndLandsExactly() throws {
        let layer = InkLayer(), red = SIMD4<Double>(1, 0, 0, 1)
        try ink.redraw(layer, width: 40, height: 30, scale: 1) { $0.fill(CGPath(rect: CGRect(x: 3, y: 4, width: 20, height: 9), transform: nil), InkPen(), evenOdd: false, antialias: false, color: red) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 60, height: 50, mipmapped: false); d.usage = [.renderTarget, .shaderRead]
        let target = try XCTUnwrap(queue.device.makeTexture(descriptor: d))
        for _ in 0..<3 { let command = try XCTUnwrap(queue.makeCommandBuffer())
            ink.composite(layer, in: CGRect(x: 10, y: 12, width: 40, height: 30), into: target, command, clearing: MTLClearColor(red: 0, green: 0, blue: 1, alpha: 1))
            command.commit(); command.waitUntilCompleted() }
        XCTAssertEqual(layer.redraws, 1)
        let p = try read(target)
        for y in 0..<50 { for x in 0..<60 { let inside = (13..<33).contains(x) && (16..<25).contains(y), i = (y * 60 + x) * 4
            XCTAssertEqual([p[i], p[i + 1], p[i + 2]], inside ? [0, 0, 255] : [255, 0, 0], "\(x),\(y)") } } }

    func testSleepFreesEverythingAndDrawingStillWorks() throws {
        let image = speckled(), box = CGRect(x: 10, y: 10, width: 30, height: 22)
        let before = try drawn { $0.image(image, in: box, InkPen(), quality: .medium) }
        XCTAssertGreaterThan(ink.residentBytes, 0)
        ink.sleep()
        XCTAssertEqual(ink.residentBytes, 0)
        XCTAssertEqual(try drawn { $0.image(image, in: box, InkPen(), quality: .medium) }, before) }
}
