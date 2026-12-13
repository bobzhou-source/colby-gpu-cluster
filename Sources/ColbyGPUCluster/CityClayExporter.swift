import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Exports flat-shaded, transparent-background `IsoProjection` clay PNGs
/// and `clay-manifest.json` for Nano Banana 3 / asset pipeline conditioning.
@MainActor
enum CityClayExporter {
    struct ClayManifest: Codable, Equatable, Sendable {
        struct ProjectionInfo: Codable, Equatable, Sendable {
            let s: Double
            let fy: Double
            let fz: Double
            let squash: Double
        }

        struct AssetEntry: Codable, Equatable, Sendable {
            let file: String
            let worldWidth: Double
            let worldDepth: Double
            let worldHeight: Double
            let pixelWidth: Int
            let pixelHeight: Int
            let anchorX: Double
            let anchorY: Double
        }

        let schemaVersion: Int
        let projection: ProjectionInfo
        let assets: [String: AssetEntry]
    }

    private struct BuildingTemplate {
        let id: String
        let w: CGFloat
        let d: CGFloat
        let h: CGFloat
        let tiers: [Tier]
        let hasCrown: Bool
        let hasAC: Bool
        let hasChimney: Bool

        var totalHeight: CGFloat {
            let roofTop = h + 0.5 + (hasCrown ? 0.9 : 0)
            let fixtureTop = hasAC ? 0.95 : (hasChimney ? 0.95 : 0)
            return roofTop + fixtureTop
        }
    }

    private static let buildingTemplates: [BuildingTemplate] = [
        BuildingTemplate(
            id: "building.metropolis",
            w: 7.5, d: 6.0, h: 15.0,
            tiers: [
                Tier(f0: 0, f1: 0.50, inset: 0),
                Tier(f0: 0.50, f1: 0.80, inset: 0.35),
                Tier(f0: 0.80, f1: 1.00, inset: 0.70),
            ],
            hasCrown: true, hasAC: true, hasChimney: false
        ),
        BuildingTemplate(
            id: "building.large",
            w: 6.0, d: 7.5, h: 10.5,
            tiers: [
                Tier(f0: 0, f1: 0.55, inset: 0),
                Tier(f0: 0.55, f1: 1.00, inset: 0.35),
            ],
            hasCrown: true, hasAC: true, hasChimney: false
        ),
        BuildingTemplate(
            id: "building.mid",
            w: 6.5, d: 6.5, h: 7.5,
            tiers: [
                Tier(f0: 0, f1: 0.56, inset: 0),
                Tier(f0: 0.56, f1: 1.00, inset: 0.30),
            ],
            hasCrown: false, hasAC: true, hasChimney: false
        ),
        BuildingTemplate(
            id: "building.town",
            w: 7.0, d: 5.0, h: 5.0,
            tiers: [Tier(f0: 0, f1: 1.0, inset: 0)],
            hasCrown: false, hasAC: false, hasChimney: true
        ),
        BuildingTemplate(
            id: "building.hamlet",
            w: 5.0, d: 4.0, h: 3.5,
            tiers: [Tier(f0: 0, f1: 1.0, inset: 0)],
            hasCrown: false, hasAC: false, hasChimney: true
        ),
    ]

    private static let clayTop = RGB(r: 232, g: 228, b: 222).color
    private static let clayRight = RGB(r: 192, g: 186, b: 178).color
    private static let clayLeft = RGB(r: 148, g: 142, b: 136).color
    private static let clayRoofTop = RGB(r: 210, g: 205, b: 198).color
    private static let clayRoofRight = RGB(r: 170, g: 164, b: 156).color
    private static let clayRoofLeft = RGB(r: 128, g: 122, b: 116).color
    private static let clayCrease = RGB(r: 72, g: 68, b: 64).color.opacity(0.45)

    static func exportAll(to directoryURL: URL) throws -> ClayManifest {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let emptyScape = CityScape.build(snapshot: .empty)
        let staticPaths = CitySceneStaticPaths(scape: emptyScape)
        let renderer = CityRenderer(scape: emptyScape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
        let sample = CityPalette.sample(t: 0.5)
        let lighting = CityLighting.sample(palette: sample)
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)

        var manifestAssets: [String: ClayManifest.AssetEntry] = [:]

        for template in buildingTemplates {
            let asset = try renderBuilding(template, renderer: renderer, to: directoryURL)
            manifestAssets[template.id] = asset
        }

        for archetype in [CivicArchetype.assembly, .workshop, .courtyard] {
            let asset = try renderCivic(archetype, renderer: renderer, to: directoryURL)
            manifestAssets["building.civic.\(archetype.rawValue)"] = asset
        }

        manifestAssets["building.civic.silo"] = try renderCivicSilo(
            CivicArchetype.assembly.silo,
            renderer: renderer,
            to: directoryURL
        )

        manifestAssets["landmark.titan"] = try renderTitan(renderer: renderer, to: directoryURL)
        manifestAssets["landmark.kaiju"] = try renderKaiju(renderer: renderer, sample: sample, to: directoryURL)
        manifestAssets["landmark.ufo"] = try renderUFO(renderer: renderer, date: date, sample: sample, to: directoryURL)
        manifestAssets["landmark.balloon"] = try renderBalloon(
            renderer: renderer,
            date: date,
            sample: sample,
            lighting: lighting,
            to: directoryURL
        )

        let manifest = ClayManifest(
            schemaVersion: 1,
            projection: ClayManifest.ProjectionInfo(
                s: Double(IsoProjection.s),
                fy: Double(IsoProjection.fy),
                fz: Double(IsoProjection.fz),
                squash: Double(IsoProjection.fy / IsoProjection.s)
            ),
            assets: manifestAssets
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(manifest)
        try jsonData.write(to: directoryURL.appendingPathComponent("clay-manifest.json"), options: .atomic)
        return manifest
    }

    // MARK: - Asset Renderers

    private static func renderBuilding(
        _ template: BuildingTemplate,
        renderer: CityRenderer,
        to directoryURL: URL
    ) throws -> ClayManifest.AssetEntry {
        let overhang: CGFloat = 0.22
        let topInset = template.tiers.last?.inset ?? 0
        let roofX = topInset - overhang
        let roofY = topInset - overhang
        let roofW = max(0.5, template.w - topInset * 2) + overhang * 2
        let roofD = max(0.5, template.d - topInset * 2) + overhang * 2
        let crownH: CGFloat = template.hasCrown ? 0.9 : 0

        let bounds = projectedBoxBounds(
            minX: min(0, roofX),
            minY: min(0, roofY),
            maxX: max(template.w, roofX + roofW),
            maxY: max(template.d, roofY + roofD),
            minZ: 0,
            maxZ: template.totalHeight
        ).insetBy(dx: -2, dy: -2)

        let anchor = IsoProjection.project(template.w / 2, template.d / 2, 0)
        return try renderAsset(
            id: template.id,
            projectedBounds: bounds,
            anchorPoint: anchor,
            worldSize: (template.w, template.d, template.totalHeight),
            to: directoryURL
        ) { ctx in
            for tier in template.tiers {
                let z0 = template.h * tier.f0
                let z1 = template.h * tier.f1
                let tw = max(0.5, template.w - tier.inset * 2)
                let td = max(0.5, template.d - tier.inset * 2)
                renderer.outlinedVoxelBox(
                    context: &ctx,
                    x: tier.inset,
                    y: tier.inset,
                    w: tw,
                    d: td,
                    h: z1,
                    z0: z0,
                    top: clayTop,
                    se: clayRight,
                    sw: clayLeft,
                    outlineWidth: 0.8,
                    ink: CityRenderer.dayOutlineInk
                )
            }
            renderer.outlinedVoxelBox(
                context: &ctx,
                x: roofX,
                y: roofY,
                w: roofW,
                d: roofD,
                h: template.h + 0.5,
                z0: template.h,
                top: clayRoofTop,
                se: clayRoofRight,
                sw: clayRoofLeft,
                outlineWidth: 0.8,
                ink: CityRenderer.dayOutlineInk
            )
            let lidZ = template.h + 0.5
            if template.hasCrown {
                let cw = max(0.5, template.w - topInset * 2)
                let cd = max(0.5, template.d - topInset * 2)
                renderer.outlinedVoxelBox(
                    context: &ctx,
                    x: topInset + cw * 0.14,
                    y: topInset + cd * 0.14,
                    w: cw * 0.72,
                    d: cd * 0.72,
                    h: lidZ + crownH,
                    z0: lidZ,
                    top: clayRoofTop,
                    se: clayRoofRight,
                    sw: clayRoofLeft,
                    outlineWidth: 0.8,
                    ink: CityRenderer.dayOutlineInk
                )
            }
            if template.hasAC {
                let roofZ = lidZ + crownH
                let ux = template.w * 0.34
                let uy = template.d * 0.34
                renderer.outlinedVoxelBox(
                    context: &ctx,
                    x: ux,
                    y: uy,
                    w: 0.85,
                    d: 0.85,
                    h: roofZ + 0.55,
                    z0: roofZ,
                    top: clayTop,
                    se: clayRight,
                    sw: clayLeft,
                    outlineWidth: 0.55,
                    ink: CityRenderer.dayOutlineInk
                )
                renderer.outlinedVoxelBox(
                    context: &ctx,
                    x: ux + 1.05,
                    y: uy + 0.15,
                    w: 0.4,
                    d: 0.4,
                    h: roofZ + 0.95,
                    z0: roofZ,
                    top: clayTop,
                    se: clayRight,
                    sw: clayLeft,
                    outlineWidth: 0.55,
                    ink: CityRenderer.dayOutlineInk
                )
            }
            if template.hasChimney {
                renderer.outlinedVoxelBox(
                    context: &ctx,
                    x: template.w * 0.28 - 0.35,
                    y: template.d * 0.30 - 0.35,
                    w: 0.7,
                    d: 0.7,
                    h: lidZ + 0.95,
                    z0: lidZ - 0.1,
                    top: clayRoofTop,
                    se: clayRoofRight,
                    sw: clayRoofLeft,
                    outlineWidth: 0.75,
                    ink: CityRenderer.dayOutlineInk
                )
            }
        }
    }

    private static func renderCivic(
        _ archetype: CivicArchetype,
        renderer: CityRenderer,
        to directoryURL: URL
    ) throws -> ClayManifest.AssetEntry {
        let halls = archetype.halls
        let minX = halls.map(\.x).min() ?? 0
        let maxX = halls.map { $0.x + $0.w }.max() ?? 22
        let minY = halls.map(\.y).min() ?? 0
        let maxY = halls.map { $0.y + $0.d }.max() ?? 16
        let maxH = archetype.maxHeight
        let bounds = projectedBoxBounds(
            minX: minX,
            minY: minY,
            maxX: maxX,
            maxY: maxY,
            minZ: 0,
            maxZ: maxH
        ).insetBy(dx: -2.5, dy: -2.5)
        let anchor = IsoProjection.project((minX + maxX) / 2, (minY + maxY) / 2, 0)

        return try renderAsset(
            id: "building.civic.\(archetype.rawValue)",
            projectedBounds: bounds,
            anchorPoint: anchor,
            worldSize: (maxX - minX, maxY - minY, maxH),
            to: directoryURL
        ) { ctx in
            @MainActor func drawHall(_ mass: CivicMass, flatLid: Bool) {
                renderer.outlinedVoxelBox(
                    context: &ctx,
                    x: mass.x,
                    y: mass.y,
                    w: mass.w,
                    d: mass.d,
                    h: mass.h,
                    z0: 0,
                    top: clayTop,
                    se: clayRight,
                    sw: clayLeft,
                    outlineWidth: 0.8,
                    ink: CityRenderer.dayOutlineInk
                )
                if flatLid {
                    renderer.outlinedVoxelBox(
                        context: &ctx,
                        x: mass.x,
                        y: mass.y,
                        w: mass.w,
                        d: mass.d,
                        h: mass.roofH,
                        z0: mass.h,
                        top: clayRoofTop,
                        se: clayRoofRight,
                        sw: clayRoofLeft,
                        outlineWidth: 0.8,
                        ink: CityRenderer.dayOutlineInk
                    )
                }
            }
            @MainActor func drawChimney(_ mass: CivicMass, from roof: CGFloat) {
                renderer.outlinedVoxelBox(
                    context: &ctx,
                    x: mass.x,
                    y: mass.y,
                    w: mass.w,
                    d: mass.d,
                    h: mass.h - 0.2,
                    z0: roof,
                    top: clayRoofTop,
                    se: clayRoofRight,
                    sw: clayRoofLeft,
                    outlineWidth: 0.75,
                    ink: CityRenderer.dayOutlineInk
                )
                renderer.outlinedVoxelBox(
                    context: &ctx,
                    x: mass.x - 0.1,
                    y: mass.y - 0.1,
                    w: mass.w + 0.2,
                    d: mass.d + 0.2,
                    h: mass.h,
                    z0: mass.h - 0.2,
                    top: clayTop,
                    se: clayRight,
                    sw: clayLeft,
                    outlineWidth: 0.65,
                    ink: CityRenderer.dayOutlineInk
                )
            }

            switch archetype {
            case .assembly:
                let hall = halls[0], annex = halls[1]
                drawHall(hall, flatLid: false)
                let pitch = hall.w / CGFloat(archetype.paneCount)
                let high = hall.roofH
                let front = hall.y + hall.d
                for i in 0..<archetype.paneCount {
                    let start = hall.x + CGFloat(i) * pitch
                    let end = start + pitch
                    let low = IsoProjection.project(start, front, hall.h)
                    let peak = IsoProjection.project(end, front, high)
                    let sill = IsoProjection.project(end, front, hall.h)
                    let ridge = IsoProjection.project(end, hall.y, high)
                    renderer.outlinedFacet(context: &ctx, [IsoProjection.project(start, hall.y, hall.h), ridge, peak, low], color: clayRoofTop, ink: CityRenderer.dayOutlineInk)
                    renderer.outlinedFacet(context: &ctx, [ridge, IsoProjection.project(end, hall.y, hall.h), sill, peak], color: clayRoofRight, ink: CityRenderer.dayOutlineInk)
                    renderer.outlinedFacet(context: &ctx, [low, sill, peak], color: clayRoofLeft, ink: CityRenderer.dayOutlineInk)
                }
                if let stack = archetype.chimney {
                    let run = (stack.x + stack.w / 2 - hall.x).truncatingRemainder(dividingBy: pitch) / pitch
                    drawChimney(stack, from: hall.h + run * (hall.roofH - hall.h))
                }
                drawHall(annex, flatLid: true)
                for vent in CityRenderer.annexVents {
                    renderer.outlinedVoxelBox(
                        context: &ctx,
                        x: vent.x - 0.35,
                        y: vent.y - 0.35,
                        w: 0.7,
                        d: 0.7,
                        h: annex.roofH + 0.5,
                        z0: annex.roofH,
                        top: clayRoofTop,
                        se: clayRoofRight,
                        sw: clayRoofLeft,
                        outlineWidth: 0.65,
                        ink: CityRenderer.dayOutlineInk
                    )
                }

            case .workshop:
                for i in [0, 2, 1] {
                    let shed = halls[i]
                    drawHall(shed, flatLid: i == 2)
                    if i != 2 {
                        @MainActor func p(_ across: CGFloat, _ along: CGFloat, _ h: CGFloat) -> CGPoint {
                            IsoProjection.project(shed.x + across, shed.y + along, h)
                        }
                        let ridge0 = p(shed.w / 2, 0, shed.roofH)
                        let ridge1 = p(shed.w / 2, shed.d, shed.roofH)
                        let nearL = p(0, shed.d, shed.h)
                        let nearR = p(shed.w, shed.d, shed.h)
                        renderer.outlinedFacet(context: &ctx, [p(0, 0, shed.h), ridge0, ridge1, nearL], color: clayRoofTop, ink: CityRenderer.dayOutlineInk)
                        renderer.outlinedFacet(context: &ctx, [nearL, nearR, ridge1], color: clayLeft, ink: CityRenderer.dayOutlineInk)
                        renderer.outlinedFacet(context: &ctx, [ridge0, p(shed.w, 0, shed.h), nearR, ridge1], color: clayRoofRight, ink: CityRenderer.dayOutlineInk)
                        if i == 1, let stack = archetype.chimney {
                            let fromRidge = abs(stack.x + stack.w / 2 - (shed.x + shed.w / 2)) / (shed.w / 2)
                            drawChimney(stack, from: shed.roofH - fromRidge * (shed.roofH - shed.h))
                        }
                    }
                }

            case .courtyard:
                let back = halls[0], left = halls[1], right = halls[2]
                drawHall(back, flatLid: true)
                renderer.outlinedVoxelBox(
                    context: &ctx,
                    x: 7, y: 3.4, w: 8, d: 1.8, h: 2.9, z0: 2.2,
                    top: clayRoofTop, se: clayRoofRight, sw: clayRoofLeft, outlineWidth: 0.8,
                    ink: CityRenderer.dayOutlineInk
                )
                drawHall(left, flatLid: true)
                drawHall(right, flatLid: true)
            }
        }
    }

    private static func renderCivicSilo(
        _ silo: CivicMass,
        renderer: CityRenderer,
        to directoryURL: URL
    ) throws -> ClayManifest.AssetEntry {
        let bounds = projectedBoxBounds(
            minX: silo.x,
            minY: silo.y,
            maxX: silo.x + silo.w,
            maxY: silo.y + silo.d,
            minZ: 0,
            maxZ: silo.roofH
        ).insetBy(dx: -2, dy: -2)
        let anchor = IsoProjection.project(silo.x + silo.w / 2, silo.y + silo.d / 2, 0)
        return try renderAsset(
            id: "building.civic.silo",
            projectedBounds: bounds,
            anchorPoint: anchor,
            worldSize: (silo.w, silo.d, silo.roofH),
            to: directoryURL
        ) { ctx in
            renderer.outlinedVoxelBox(
                context: &ctx,
                x: silo.x,
                y: silo.y,
                w: silo.w,
                d: silo.d,
                h: silo.h,
                z0: 0,
                top: clayTop,
                se: clayRight,
                sw: clayLeft,
                outlineWidth: 0.8,
                ink: CityRenderer.dayOutlineInk
            )
            let a = IsoProjection.project(silo.x, silo.y, silo.h)
            let b = IsoProjection.project(silo.x + silo.w, silo.y, silo.h)
            let c = IsoProjection.project(silo.x + silo.w, silo.y + silo.d, silo.h)
            let e = IsoProjection.project(silo.x, silo.y + silo.d, silo.h)
            let peak = IsoProjection.project(silo.x + silo.w / 2, silo.y + silo.d / 2, silo.roofH)
            renderer.outlinedFacet(context: &ctx, [a, b, peak], color: clayRoofTop, ink: CityRenderer.dayOutlineInk)
            renderer.outlinedFacet(context: &ctx, [e, a, peak], color: clayRoofTop, ink: CityRenderer.dayOutlineInk)
            renderer.outlinedFacet(context: &ctx, [b, c, peak], color: clayRoofRight, ink: CityRenderer.dayOutlineInk)
            renderer.outlinedFacet(context: &ctx, [c, e, peak], color: clayRoofLeft, ink: CityRenderer.dayOutlineInk)
        }
    }

    private static func renderTitan(
        renderer _: CityRenderer,
        to directoryURL: URL
    ) throws -> ClayManifest.AssetEntry {
        let titan = CityIsometricTitanGeometry(x: 0, y: 0, wake: 0, breath: 0)
        let bodySolids = (titan.groundedSolids + [titan.shoulderUp, titan.shoulderCoreUp, titan.upperArmUp, titan.elbowCoreUp])
            .sorted { $0.sortKey < $1.sortKey }
        let headAssembly = [titan.neck, titan.head, titan.brow, titan.mouth, titan.eyeSlit, titan.nose]
        let allRendered = bodySolids + headAssembly
        let worldBounds = titan.worldFootprintBounds
        let maxZ = allRendered.map { $0.baseZ + $0.height + $0.domePeak }.max() ?? 10
        let bounds = titan.projectedBounds.insetBy(dx: -3, dy: -3)
        let anchor = IsoProjection.project(worldBounds.midX, worldBounds.midY, 0)

        return try renderAsset(
            id: "landmark.titan",
            projectedBounds: bounds,
            anchorPoint: anchor,
            worldSize: (worldBounds.width, worldBounds.height, maxZ),
            to: directoryURL
        ) { ctx in
            for solid in allRendered {
                for facet in solid.facets {
                    let fillColor: Color
                    switch facet.light {
                    case .top: fillColor = clayTop
                    case .right: fillColor = clayRight
                    case .left: fillColor = clayLeft
                    }
                    ctx.fill(facet.path, with: .color(fillColor))
                    if facet.light == .top && facet.panel == 0 {
                        ctx.stroke(facet.path, with: .color(clayCrease), lineWidth: 0.4)
                    }
                }
            }
        }
    }

    private static func renderKaiju(
        renderer: CityRenderer,
        sample: CityPalette.Sample,
        to directoryURL: URL
    ) throws -> ClayManifest.AssetEntry {
        let pose = CityWorldDirector.KaijuPose(
            x: 0, y: 0, heading: 1, bob: 0, step: 0.31,
            stride: 0.2, sway: 0, tailPhase: 1.1, roar: 0.4, liveliness: 1
        )
        let rig = CityActorFootprints.kaiju(
            center: .zero, heading: 1, bob: pose.bob, step: pose.step,
            tailPhase: pose.tailPhase, jawDrop: pose.jawDrop, headRear: pose.headRear,
            liveliness: pose.liveliness, stride: pose.stride, sway: pose.sway
        )
        let allSolids = rig.feet + rig.legs + rig.joints + rig.arms + rig.tail
            + [rig.torso, rig.belly, rig.chest, rig.neck, rig.head, rig.brow, rig.snout, rig.jaw]
        var bounds = CGRect.null
        var maxZ: CGFloat = 0
        for solid in allSolids {
            maxZ = max(maxZ, solid.upperZ + 3.2)
            for v in solid.allVertices {
                bounds = bounds.union(CGRect(origin: IsoProjection.project(v.x, v.y, solid.lowerZ), size: .zero))
                bounds = bounds.union(CGRect(origin: IsoProjection.project(v.x, v.y, solid.upperZ + 3.2), size: .zero))
            }
        }
        bounds = bounds.insetBy(dx: -10, dy: -6)
        let footprint = CityCreatureGeometry.kaijuFootprint(for: pose)
        let anchor = IsoProjection.project(0, 0, 0)

        return try renderAsset(
            id: "landmark.kaiju",
            projectedBounds: bounds,
            anchorPoint: anchor,
            worldSize: (footprint.width, footprint.height, maxZ),
            to: directoryURL
        ) { ctx in
            renderer.drawKaiju(context: &ctx, pose: pose, sample: sample, detail: .full, clay: true)
        }
    }

    private static func renderUFO(
        renderer: CityRenderer,
        date: Date,
        sample: CityPalette.Sample,
        to directoryURL: URL
    ) throws -> ClayManifest.AssetEntry {
        let event = CityWorldDirector.UFOEvent(x: 0, y: 0, altitude: 0, beam: 0)
        let footprint = CityCreatureGeometry.ufoFootprint(for: event)
        let bounds = projectedBoxBounds(
            minX: footprint.minX,
            minY: footprint.minY,
            maxX: footprint.maxX,
            maxY: footprint.maxY,
            minZ: -1.6,
            maxZ: CityCreatureGeometry.UFO.domeHeight
        ).insetBy(dx: -3, dy: -3)
        let anchor = IsoProjection.project(0, 0, 0)

        return try renderAsset(
            id: "landmark.ufo",
            projectedBounds: bounds,
            anchorPoint: anchor,
            worldSize: (footprint.width, footprint.height, CityCreatureGeometry.UFO.domeHeight + 1.6),
            to: directoryURL
        ) { ctx in
            renderer.drawUFOHull(context: &ctx, event: event, date: date, sample: sample, detail: .full, clay: true)
        }
    }

    private static func renderBalloon(
        renderer: CityRenderer,
        date: Date,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        to directoryURL: URL
    ) throws -> ClayManifest.AssetEntry {
        let radius: CGFloat = 5.0
        let centerZ = radius * 1.45
        let geometry = CityIsometricBalloonGeometry(x: 0, y: 0, z: centerZ, radius: radius)
        let envelopeTopZ = centerZ + radius * 1.15
        let diameter = radius * 1.4
        let bounds = geometry.projectedBounds.insetBy(dx: -3, dy: -3)
        let anchor = IsoProjection.project(0, 0, 0)

        return try renderAsset(
            id: "landmark.balloon",
            projectedBounds: bounds,
            anchorPoint: anchor,
            worldSize: (diameter, diameter, envelopeTopZ),
            to: directoryURL
        ) { ctx in
            renderer.drawHotAirBalloon(
                context: &ctx,
                visibleRect: .infinite,
                date: date,
                sample: sample,
                lighting: lighting,
                band: .street,
                celebration: 0,
                clayGeometry: geometry
            )
        }
    }

    // MARK: - Core Framing & PNG Output

    private static func renderAsset(
        id: String,
        projectedBounds bounds: CGRect,
        anchorPoint: CGPoint,
        worldSize: (width: CGFloat, depth: CGFloat, height: CGFloat),
        to directoryURL: URL,
        draw: @MainActor @escaping (inout GraphicsContext) -> Void
    ) throws -> ClayManifest.AssetEntry {
        let canvasPoints: CGFloat = 128
        let renderScale: CGFloat = 4
        let margin: CGFloat = 8
        let usable = canvasPoints - margin * 2
        let fitScale = min(
            usable / max(1, bounds.width),
            usable / max(1, bounds.height)
        )
        let tx = canvasPoints * 0.5 - bounds.midX * fitScale
        let ty = canvasPoints * 0.5 - bounds.midY * fitScale

        let content = Canvas { context, _ in
            var ctx = context
            ctx.concatenate(
                CGAffineTransform(translationX: tx, y: ty)
                    .scaledBy(x: fitScale, y: fitScale)
            )
            draw(&ctx)
        }
        .frame(width: canvasPoints, height: canvasPoints)

        let imageRenderer = ImageRenderer(content: content)
        imageRenderer.scale = renderScale
        guard let cgImage = imageRenderer.cgImage else {
            throw NSError(
                domain: "CityClayExporter",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to render clay image for \(id)"]
            )
        }

        let filename = "\(id).png"
        let fileURL = directoryURL.appendingPathComponent(filename)
        try writePNG(cgImage, to: fileURL)

        let anchorInCanvas = CGPoint(
            x: anchorPoint.x * fitScale + tx,
            y: anchorPoint.y * fitScale + ty
        )
        let normAnchorX = min(1, max(0, Double(anchorInCanvas.x / canvasPoints)))
        let normAnchorY = min(1, max(0, Double(anchorInCanvas.y / canvasPoints)))

        return ClayManifest.AssetEntry(
            file: filename,
            worldWidth: Double(worldSize.width),
            worldDepth: Double(worldSize.depth),
            worldHeight: Double(worldSize.height),
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            anchorX: normAnchorX,
            anchorY: normAnchorY
        )
    }

    private static func projectedBoxBounds(
        minX: CGFloat, minY: CGFloat, maxX: CGFloat, maxY: CGFloat, minZ: CGFloat, maxZ: CGFloat
    ) -> CGRect {
        var rect = CGRect.null
        for x in [minX, maxX] {
            for y in [minY, maxY] {
                for z in [minZ, maxZ] {
                    let pt = IsoProjection.project(x, y, z)
                    rect = rect.union(CGRect(origin: pt, size: .zero))
                }
            }
        }
        return rect
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(
                domain: "CityClayExporter",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Could not create PNG destination at \(url.path)"]
            )
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(
                domain: "CityClayExporter",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Could not finalize PNG at \(url.path)"]
            )
        }
    }
}
