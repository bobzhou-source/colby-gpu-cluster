import CoreGraphics
import SwiftUI

/// Shading subset used by the retained ground plate. Static factories match
/// `GraphicsContext.Shading` so existing `.color` / gradient call sites keep
/// compiling after the context type change.
struct CityShading {
    enum Kind {
        case color(Color)
        case linearGradient(Gradient, start: CGPoint, end: CGPoint)
        case radialGradient(Gradient, center: CGPoint, startRadius: CGFloat, endRadius: CGFloat)
    }

    let kind: Kind

    static func color(_ color: Color) -> CityShading {
        CityShading(kind: .color(color))
    }

    static func linearGradient(_ gradient: Gradient, startPoint: CGPoint, endPoint: CGPoint) -> CityShading {
        CityShading(kind: .linearGradient(gradient, start: startPoint, end: endPoint))
    }

    static func radialGradient(
        _ gradient: Gradient,
        center: CGPoint,
        startRadius: CGFloat,
        endRadius: CGFloat
    ) -> CityShading {
        CityShading(kind: .radialGradient(gradient, center: center, startRadius: startRadius, endRadius: endRadius))
    }
}

/// Drawing target for z == 0 ground work. The live SwiftUI path wraps a
/// `GraphicsContext`; the background plate path targets a `CGContext`.
struct CityDrawingContext {
    private final class GraphicsBox {
        var context: GraphicsContext
        var stack: [GraphicsContext] = []

        init(_ context: GraphicsContext) {
            self.context = context
        }
    }

    private var graphics: GraphicsBox?
    private var cg: CGContext?
    var opacity: Double = 1
    var blendMode: GraphicsContext.BlendMode = .normal
    /// Point-space scale used for pixel-art interpolation decisions.
    /// The CG plate rasterizes at `cameraScale * displayScale`, so the raw
    /// CTM scale is in device pixels; the original Canvas path decided
    /// nearest-vs-medium from the camera's point scale.
    var logicalScreenScale: CGFloat?

    init(graphicsContext: GraphicsContext) {
        graphics = GraphicsBox(graphicsContext)
        opacity = graphicsContext.opacity
        blendMode = graphicsContext.blendMode
    }

    init(cgContext: CGContext, logicalScreenScale: CGFloat? = nil) {
        cg = cgContext
        self.logicalScreenScale = logicalScreenScale
    }

    /// True for the off-main plate target, whose CTM is in device pixels.
    var isBitmapBacked: Bool { cg != nil }

    /// Current clip bounds in user space; nothing outside it can land.
    var clipBoundingBox: CGRect {
        if let graphics { return graphics.context.clipBoundingRect }
        return cg?.boundingBoxOfClipPath ?? .null
    }

    var transform: CGAffineTransform {
        get {
            if let graphics { return graphics.context.transform }
            return cg?.ctm ?? .identity
        }
        set {
            if let graphics {
                graphics.context.transform = newValue
            } else if let cg {
                cg.concatenate(newValue.concatenating(cg.ctm.inverted()))
            }
        }
    }

    /// Writes mutations back into the SwiftUI context this wrapper was built from.
    func apply(to context: inout GraphicsContext) {
        guard let graphics else { return }
        context = graphics.context
        context.opacity = opacity
        context.blendMode = blendMode
    }

    mutating func saveGState() {
        if let graphics {
            var snapshot = graphics.context
            snapshot.opacity = opacity
            snapshot.blendMode = blendMode
            graphics.stack.append(snapshot)
        }
        cg?.saveGState()
    }

    mutating func restoreGState() {
        if let graphics, let snapshot = graphics.stack.popLast() {
            graphics.context = snapshot
            opacity = snapshot.opacity
            blendMode = snapshot.blendMode
        }
        cg?.restoreGState()
    }

    mutating func concatenate(_ transform: CGAffineTransform) {
        if let graphics {
            graphics.context.concatenate(transform)
        }
        cg?.concatenate(transform)
    }

    mutating func clip(to path: Path) {
        if let graphics {
            graphics.context.clip(to: path)
            return
        }
        guard let cg else { return }
        cg.addPath(path.cgPath)
        cg.clip()
    }

    mutating func fill(_ path: Path, with shading: CityShading) {
        if let graphics {
            graphics.context.opacity = opacity
            graphics.context.blendMode = blendMode
            graphics.context.fill(path, with: shading.graphicsShading)
            return
        }
        guard let cg else { return }
        cg.saveGState()
        applyCGState(cg)
        switch shading.kind {
        case .color(let color):
            cg.setFillColor(Self.cgColor(color, opacity: opacity))
            cg.addPath(path.cgPath)
            cg.fillPath()
        case .linearGradient(let gradient, let start, let end):
            cg.addPath(path.cgPath)
            cg.clip()
            if let cgGradient = Self.cgGradient(gradient, opacity: opacity) {
                cg.drawLinearGradient(
                    cgGradient,
                    start: start,
                    end: end,
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
        case .radialGradient(let gradient, let center, let startRadius, let endRadius):
            cg.addPath(path.cgPath)
            cg.clip()
            if let cgGradient = Self.cgGradient(gradient, opacity: opacity) {
                cg.drawRadialGradient(
                    cgGradient,
                    startCenter: center,
                    startRadius: startRadius,
                    endCenter: center,
                    endRadius: endRadius,
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
        }
        cg.restoreGState()
    }

    mutating func stroke(_ path: Path, with shading: CityShading, lineWidth: CGFloat) {
        stroke(path, with: shading, style: StrokeStyle(lineWidth: lineWidth))
    }

    mutating func stroke(_ path: Path, with shading: CityShading, style: StrokeStyle) {
        if let graphics {
            graphics.context.opacity = opacity
            graphics.context.blendMode = blendMode
            graphics.context.stroke(path, with: shading.graphicsShading, style: style)
            return
        }
        guard let cg else { return }
        cg.saveGState()
        applyCGState(cg)
        cg.setLineWidth(style.lineWidth)
        cg.setLineCap(Self.cgLineCap(style.lineCap))
        cg.setLineJoin(Self.cgLineJoin(style.lineJoin))
        cg.setMiterLimit(style.miterLimit)
        if style.dash.isEmpty {
            cg.setLineDash(phase: 0, lengths: [])
        } else {
            cg.setLineDash(phase: style.dashPhase, lengths: style.dash)
        }
        switch shading.kind {
        case .color(let color):
            cg.setStrokeColor(Self.cgColor(color, opacity: opacity))
            cg.addPath(path.cgPath)
            cg.strokePath()
        case .linearGradient, .radialGradient:
            cg.addPath(path.cgPath)
            cg.replacePathWithStrokedPath()
            cg.clip()
            fill(path, with: shading)
        }
        cg.restoreGState()
    }

    mutating func draw(
        _ image: CGImage,
        in rect: CGRect,
        interpolation: CGInterpolationQuality = .none,
        flipX: Bool = false,
        flipAroundX: CGFloat? = nil
    ) {
        if let graphics {
            graphics.context.opacity = opacity
            graphics.context.blendMode = blendMode
            var drawContext = graphics.context
            if flipX {
                let axis = flipAroundX ?? rect.midX
                drawContext.concatenate(
                    CGAffineTransform(translationX: axis, y: 0)
                        .scaledBy(x: -1, y: 1)
                        .translatedBy(x: -axis, y: 0)
                )
            }
            let swiftInterpolation: Image.Interpolation = interpolation == .none ? .none : .medium
            let resolved = drawContext.resolve(Image(decorative: image, scale: 1).interpolation(swiftInterpolation))
            drawContext.draw(resolved, in: rect)
            graphics.context.opacity = opacity
            graphics.context.blendMode = blendMode
            return
        }
        guard let cg else { return }
        cg.saveGState()
        applyCGState(cg)
        cg.setAlpha(CGFloat(opacity))
        cg.interpolationQuality = interpolation
        cg.setShouldAntialias(interpolation != .none)
        if flipX {
            let axis = flipAroundX ?? rect.midX
            cg.translateBy(x: axis, y: 0)
            cg.scaleBy(x: -1, y: 1)
            cg.translateBy(x: -axis, y: 0)
        }
        // The plate context is y-down. CGImage draws y-up, so flip inside the dest rect.
        cg.translateBy(x: rect.minX, y: rect.maxY)
        cg.scaleBy(x: 1, y: -1)
        cg.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        cg.restoreGState()
    }

    private func applyCGState(_ cg: CGContext) {
        cg.setAlpha(1)
        cg.setBlendMode(Self.cgBlendMode(blendMode))
    }

    static func cgColor(_ color: Color, opacity: Double) -> CGColor {
        let resolved = color.resolve(in: EnvironmentValues())
        let alpha = CGFloat(resolved.opacity) * CGFloat(opacity)
        return CGColor(
            srgbRed: CGFloat(resolved.red),
            green: CGFloat(resolved.green),
            blue: CGFloat(resolved.blue),
            alpha: alpha
        )
    }

    private static func cgGradient(_ gradient: Gradient, opacity: Double) -> CGGradient? {
        let stops = gradient.stops
        guard !stops.isEmpty else { return nil }
        var colors: [CGColor] = []
        var locations: [CGFloat] = []
        for stop in stops {
            colors.append(cgColor(stop.color, opacity: opacity))
            locations.append(stop.location)
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)
    }

    private static func cgLineCap(_ cap: CGLineCap) -> CGLineCap { cap }

    private static func cgLineJoin(_ join: CGLineJoin) -> CGLineJoin { join }

    private static func cgBlendMode(_ mode: GraphicsContext.BlendMode) -> CGBlendMode {
        switch mode {
        case .plusLighter: return .plusLighter
        case .multiply: return .multiply
        case .screen: return .screen
        case .overlay: return .overlay
        default: return .normal
        }
    }
}

private extension CityShading {
    var graphicsShading: GraphicsContext.Shading {
        switch kind {
        case .color(let color):
            return .color(color)
        case .linearGradient(let gradient, let start, let end):
            return .linearGradient(gradient, startPoint: start, endPoint: end)
        case .radialGradient(let gradient, let center, let startRadius, let endRadius):
            return .radialGradient(gradient, center: center, startRadius: startRadius, endRadius: endRadius)
        }
    }
}