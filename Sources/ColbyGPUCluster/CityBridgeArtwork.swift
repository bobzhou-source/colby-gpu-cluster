import SwiftUI

/// Projected receiver and occlusion paths for the graded crossing. The
/// retained vector renderer and the live voxel renderer share these shapes.
enum CityBridgeArtwork {
    private static let bridge = CityBridge.shared
    private static let deck = CityBridge.deck
    private static let width = CityBridge.parapetDepth

    static let top = closed(bridge.projectedSurface(in: deck.insetBy(dx: -width, dy: 0)))
    static let receiverID = "bridge.deck"
    /// Even when the sun projects the cast behind the deck, the vault
    /// occludes the sky. Step the penumbra out past the projecting ribs.
    static let vaultShade: [Path] = [1.55, 0.88, 0.32].map { inset in
        let reach = width + CityBridge.portalRelief + inset
        let footprint = deck.insetBy(dx: -reach, dy: 0)
        return closed(CitySceneStaticPaths.projectedCorners(footprint, z: CityWaterline.surfaceZ))
    }
    static let receiver = closed(bridge.projectedSurface(in: CityBridge.gradeBounds))
    static let walkways = [deck.minX, deck.maxX - CityBridge.walkwayWidth].map { x in
        closed(bridge.projectedSurface(in: CGRect(x: x, y: deck.minY, width: CityBridge.walkwayWidth, height: deck.height)))
    }

    static let nearFace = wall(atX: CityBridge.faceX, from: deck.minY, to: deck.maxY, top: { bridge.surfaceZ(alongY: $0) }) {
        bridge.soffitZ(alongY: $0) ?? (CityBridge.wetSpan.contains($0) ? CityWaterline.surfaceZ : 0)
    }

    static let archivolts = [CityBridge.arches.first, CityBridge.arches.second].map { span in
        func intrados(_ y: CGFloat) -> CGFloat { bridge.soffitZ(alongY: y) ?? CityWaterline.surfaceZ }
        return wall(atX: CityBridge.faceX + CityBridge.portalRelief, from: span.lowerBound, to: span.upperBound,
                    top: { min(bridge.surfaceZ(alongY: $0), intrados($0) + CityBridge.portalBand) }, bottom: intrados)
    }

    static let parapets = [deck.minX - width, deck.maxX + width].map { x in
        wall(atX: x, from: deck.minY, to: deck.maxY,
             top: { bridge.surfaceZ(alongY: $0) + CityBridge.parapetHeight * 0.8 }, bottom: bridge.surfaceZ(alongY:))
    }

    static let cutwater: Path = {
        let x = CityBridge.faceX, reach = CityBridge.cutwaterReach
        let pier = CityBridge.arches.pier, bottom = CityWaterline.surfaceZ
        let tip = CityBridge.crownY - reach / 4
        let peak = bottom + CityBridge.cutwaterRise
        return closed([IsoProjection.project(x, pier.lowerBound, bottom),
                       IsoProjection.project(x + reach, tip, bottom),
                       IsoProjection.project(x, pier.upperBound, bottom),
                       IsoProjection.project(x, pier.upperBound, peak),
                       IsoProjection.project(x + reach, tip, bottom + 0.17),
                       IsoProjection.project(x, pier.lowerBound, peak)])
    }()

    /// The ferry may remain visible through a vault, but never through the
    /// graded road, spandrels or cutwater standing between it and the view.
    static let hull = (parapets + archivolts).reduce(top.union(nearFace).union(cutwater)) { $0.union($1) }

    static let thresholds: (light: Path, dark: Path, riser: Path) = {
        var light = Path(), dark = Path(), riser = Path()
        for (index, ramp) in CityBridge.approachRamps.enumerated() {
            let blockCount = max(1, Int((ramp.width / 0.65).rounded()))
            let blockWidth = ramp.width / CGFloat(blockCount)
            for i in 0..<blockCount {
                let block = CGRect(x: ramp.minX + CGFloat(i) * blockWidth, y: ramp.minY,
                                   width: blockWidth, height: ramp.height)
                let paver = closed(bridge.projectedSurface(in: block))
                if (i + index).isMultiple(of: 2) { light.addPath(paver) }
                else { dark.addPath(paver) }
            }
            riser.addPath(wall(atX: ramp.maxX, from: ramp.minY, to: ramp.maxY,
                               top: bridge.surfaceZ(alongY:), bottom: { _ in 0 }))
        }
        return (light, dark, riser)
    }()

    private static func wall(atX x: CGFloat, from start: CGFloat, to end: CGFloat,
                             top: (CGFloat) -> CGFloat, bottom: (CGFloat) -> CGFloat) -> Path {
        var samples = CityBridge.profileStations(in: start...end)
        for y in [CityBridge.wetSpan.lowerBound, CityBridge.arches.first.lowerBound,
                  CityBridge.arches.first.upperBound, CityBridge.arches.second.lowerBound,
                  CityBridge.arches.second.upperBound, CityBridge.wetSpan.upperBound] where y > start && y < end {
            samples.append(y)
        }
        samples.sort()
        return closed(samples.map { IsoProjection.project(x, $0, top($0)) }
            + samples.reversed().map { IsoProjection.project(x, $0, bottom($0)) })
    }

    private static func closed(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }
}
