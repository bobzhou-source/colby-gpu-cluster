import AppKit
import SwiftUI

extension CityRenderer {
    /// Sidewalk and podium furniture resolved by `CityPlacementResolver`:
    /// benches and planters along the streets, corner planters on each GPU
    /// podium, hydrants at intersection corners, mailboxes at plot corners.
    /// Draws at the prop's own surface height and stamp angle, exactly the
    /// oriented footprint occupancy and the depth scene hold, from the
    /// depth-sorted pass so props in front of a podium paint over it.
    func drawStreetProp(
        context: inout GraphicsContext,
        prop: CityPlacementPlan.Prop,
        sample: CityPalette.Sample
    ) {
        if renderStyle == .voxel {
            let anchor = IsoProjection.project(prop.x, prop.y, prop.z)
            switch prop.kind {
            case .bench:
                drawVoxel(context: &context, key: "prop.bench", at: anchor, angle: prop.angleStep, surfaceZ: prop.z) { CityVoxelProps.bench() }
            case let .planter(seed):
                let variant = Self.planterVariant(seed: seed)
                let wilted = ruinClearsLeisure(at: CGPoint(x: prop.x, y: prop.y))
                drawVoxel(context: &context, key: "prop.planter.\(variant).\(wilted)", at: anchor,
                          angle: prop.angleStep, surfaceZ: prop.z) {
                    CityVoxelProps.planter(variant: variant, wilted: wilted)
                }
            case .hydrant:
                drawVoxel(context: &context, key: "prop.hydrant", at: anchor, angle: prop.angleStep, surfaceZ: prop.z) { CityVoxelProps.hydrant() }
            case .mailbox:
                drawVoxel(context: &context, key: "prop.mailbox", at: anchor, angle: prop.angleStep, surfaceZ: prop.z) { CityVoxelProps.mailbox() }
            }
            return
        }
        if let shadowLighting {
            Self.boxShadow(in: &context, footprint: prop.rotatedFootprintRect, height: prop.kind.extent.height,
                           z: prop.z, lighting: shadowLighting)
            return
        }
        var lifted = context
        lifted.translateBy(x: 0, y: IsoProjection.project(0, 0, prop.z).y - IsoProjection.project(0, 0, 0).y)
        switch prop.kind {
        case .bench:
            drawStreetPropBench(context: &lifted, prop: prop, sample: sample)
        case let .planter(seed):
            drawStreetPropPlanter(context: &lifted, x: prop.x, y: prop.y, seed: seed, sample: sample,
                                  wilted: ruinClearsLeisure(at: CGPoint(x: prop.x, y: prop.y)))
        case .hydrant:
            drawStreetPropHydrant(context: &lifted, x: prop.x, y: prop.y, sample: sample)
        case .mailbox:
            drawStreetPropMailbox(context: &lifted, x: prop.x, y: prop.y, sample: sample)
        }
    }

    nonisolated static func planterVariant(seed: Int) -> Int { (seed >> 8) & 3 }

    enum TrafficSignalPart {
        /// Mast, arm and head in one: the ground shadow pass.
        case whole
        case mast
        case arm(CityTrafficControl.Aspect)
    }

    /// Signal mast on its sidewalk corner, the arm reaching over the lane
    /// and the head lit in the approach's current aspect. Stamps are cached
    /// by arm length and aspect; the stamp angle orients the arm.
    func drawTrafficSignal(
        context: inout GraphicsContext,
        post: CityPlacementPlan.TrafficSignalPost,
        part: TrafficSignalPart,
        sample: CityPalette.Sample
    ) {
        let ground = IsoProjection.project(post.position.x, post.position.y, 0)
        let arm = post.armTexels
        if renderStyle == .voxel {
            switch part {
            case .whole:
                drawVoxel(context: &context, key: "prop.signal.\(arm).\(post.leftMounted)", at: ground, angle: post.angleStep) {
                    CityVoxelProps.signalSilhouette(armTexels: arm).reflectingY(post.leftMounted)
                }
            case .mast:
                drawVoxel(context: &context, key: "prop.signal.mast", at: ground, angle: post.angleStep) {
                    CityVoxelProps.signalMast()
                }
            case let .arm(aspect):
                let middle = post.world(CGFloat(arm) / 2, 0)
                drawVoxel(context: &context, key: "prop.signal.arm.\(arm).\(aspect).\(post.leftMounted)", at: ground, angle: post.angleStep,
                          lightCenter: IsoProjection.project(middle.x, middle.y, 0)) {
                    CityVoxelProps.signalArm(armTexels: arm, aspect: aspect).reflectingY(post.leftMounted)
                }
            }
            return
        }
        let mastTop = CityScale.world(CityVoxelProps.signalMastTopTexels)
        if let shadowLighting {
            Self.boxShadow(in: &context, footprint: post.footprint, height: mastTop, lighting: shadowLighting)
            return
        }
        let steel = RGB(r: 52, g: 54, b: 61)
        let top = nightified(Self.mixed(steel, CalmCityStyle.paper, 0.25), sample: sample, attenuation: 0.8)
        let se = nightified(steel, sample: sample, attenuation: 0.8)
        let sw = nightified(Self.mixed(steel, CalmCityStyle.ink, 0.3), sample: sample, attenuation: 0.8)
        let pole = CityScale.world(4)
        switch part {
        case .whole, .mast:
            box(context: &context, x: post.position.x - pole / 2, y: post.position.y - pole / 2, w: pole, d: pole,
                h: mastTop, top: top, se: se, sw: sw)
            if case .mast = part { return }
            fallthrough
        case .arm:
            let armZ = CityScale.world(CityVoxelProps.signalArmZTexels)
            let a = post.world(2, -1), b = post.world(CGFloat(arm), 1)
            box(context: &context, x: min(a.x, b.x), y: min(a.y, b.y), w: abs(a.x - b.x), d: abs(a.y - b.y),
                h: armZ + CityScale.world(2), z0: armZ, top: top, se: se, sw: sw)
            let housing = CityScale.world(CityVoxelProps.signalHousingWidthTexels)
            let c = post.world(CGFloat(arm) - CGFloat(CityVoxelProps.signalHousingWidthTexels), -4)
            let e = post.world(CGFloat(arm), 1)
            let bottom = CityScale.world(CityVoxelProps.signalHousingBottomTexels)
            let dark = nightified(RGB(r: 42, g: 44, b: 49), sample: sample, attenuation: 0.6)
            box(context: &context, x: min(c.x, e.x), y: min(c.y, e.y), w: max(abs(c.x - e.x), housing / 2),
                d: max(abs(c.y - e.y), housing / 2), h: armZ, z0: bottom, top: dark, se: dark, sw: dark)
            guard case let .arm(aspect) = part else { return }
            let head = post.headPoint
            let lens = IsoProjection.project(head.x, head.y, CGFloat(CityVoxelProps.signalLightHeight))
            let token = CityVoxelProps.signalColor(aspect)
            let color = Color(red: Double(token >> 16 & 0xFF) / 255, green: Double(token >> 8 & 0xFF) / 255,
                              blue: Double(token & 0xFF) / 255)
            context.fill(Path(ellipseIn: CGRect(x: lens.x - 0.6, y: lens.y - 0.6, width: 1.2, height: 1.2)), with: .color(color))
        }
    }

    /// STOP post on the curb beside the bar, face toward the oncoming driver.
    func drawStopSign(
        context: inout GraphicsContext,
        post: CityPlacementPlan.StopSignPost,
        sample: CityPalette.Sample
    ) {
        let ground = IsoProjection.project(post.position.x, post.position.y, 0)
        if renderStyle == .voxel {
            drawVoxel(context: &context, key: "prop.stop", at: ground, angle: post.angleStep) { CityVoxelProps.stopSign() }
            return
        }
        let height = CityScale.world(CityVoxelProps.stopSignTopTexels)
        if let shadowLighting {
            Self.boxShadow(in: &context, footprint: post.footprint, height: height, lighting: shadowLighting)
            return
        }
        let steel = nightified(RGB(r: 158, g: 164, b: 170), sample: sample, attenuation: 0.8)
        let pole = CityScale.world(2)
        box(context: &context, x: post.position.x - pole / 2, y: post.position.y - pole / 2, w: pole, d: pole,
            h: height - CityScale.world(4), top: steel, se: steel, sw: steel)
        let face = CityScale.world(CityVoxelProps.stopFaceTexels)
        let center = IsoProjection.project(post.position.x + post.facing.dx * CityScale.world(4),
                                           post.position.y + post.facing.dy * CityScale.world(4), height - face / 2)
        let radius = face / 2 * IsoProjection.s
        let crimson = nightified(RGB(r: 196, g: 30, b: 42), sample: sample, attenuation: 0.7)
        context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                     with: .color(crimson))
    }

    /// Wood-slat bench facing the road: a seat box on two stubby legs with a
    /// back slat standing on the side the stamp angle turns local +Y onto.
    private func drawStreetPropBench(
        context: inout GraphicsContext,
        prop: CityPlacementPlan.Prop,
        sample: CityPalette.Sample
    ) {
        let x = prop.x, y = prop.y
        let alongX = prop.angleStep % 8 == 0
        let rear = prop.rearNormal
        let rearX = alongX ? 0 : (rear.dx < 0 ? -1 : 1) as CGFloat
        let rearY = alongX ? (rear.dy < 0 ? -1 : 1) as CGFloat : 0
        let wood = Self.mixed(CalmCityStyle.marigold, CalmCityStyle.soilTop, 0.45)
        let leg = nightified(Self.mixed(wood, CalmCityStyle.ink, 0.3), sample: sample, attenuation: 0.8)
        let top = nightified(wood, sample: sample, attenuation: 0.8)
        let se = nightified(Self.mixed(wood, CalmCityStyle.ink, 0.22), sample: sample, attenuation: 0.8)
        let sw = nightified(Self.mixed(wood, CalmCityStyle.ink, 0.34), sample: sample, attenuation: 0.8)
        let model = CityScale.Prop.bench
        let halfLength = model.length / 2, halfDepth = model.width / 2
        let legSize = CityScale.world(2), seatBase = CityScale.benchSeatHeight - CityScale.world(2)
        for end in [-1 as CGFloat, 1] {
            let legX = alongX ? x + end * (halfLength - 0.06 - legSize) : x - legSize / 2
            let legY = alongX ? y - legSize / 2 : y + end * (halfLength - 0.06 - legSize)
            box(context: &context, x: legX, y: legY, w: legSize, d: legSize, h: seatBase, top: leg, se: leg, sw: leg)
        }
        box(
            context: &context,
            x: alongX ? x - halfLength : x - halfDepth,
            y: alongX ? y - halfDepth : y - halfLength,
            w: alongX ? halfLength * 2 : halfDepth * 2,
            d: alongX ? halfDepth * 2 : halfLength * 2,
            h: CityScale.benchSeatHeight, z0: seatBase, top: top, se: se, sw: sw
        )
        let backCenterX = x + rearX * (halfDepth - 0.05), backCenterY = y + rearY * (halfDepth - 0.05)
        box(
            context: &context,
            x: alongX ? backCenterX - halfLength : backCenterX - 0.05,
            y: alongX ? backCenterY - 0.05 : backCenterY - halfLength,
            w: alongX ? halfLength * 2 : 0.1,
            d: alongX ? 0.1 : halfLength * 2,
            h: model.height, z0: CityScale.benchSeatHeight, top: top, se: se, sw: sw
        )
    }

    /// Paper-tone planter tub with tiny leaf tufts and a single blossom dot;
    /// tuft offsets derive from the placement hash so each pot differs.
    private func drawStreetPropPlanter(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat,
        seed: Int,
        sample: CityPalette.Sample,
        wilted: Bool
    ) {
        let tub = Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.3)
        let top = nightified(tub, sample: sample, attenuation: 0.8)
        let se = nightified(Self.mixed(tub, CalmCityStyle.ink, 0.22), sample: sample, attenuation: 0.8)
        let sw = nightified(Self.mixed(tub, CalmCityStyle.ink, 0.34), sample: sample, attenuation: 0.8)
        let model = CityScale.Prop.planter
        box(context: &context, x: x - model.length / 2, y: y - model.width / 2,
            w: model.length, d: model.width, h: model.height * 0.65, top: top, se: se, sw: sw)
        let leaf = nightified(wilted ? RGB(r: 139, g: 111, b: 65) : CalmCityStyle.leaf, sample: sample, attenuation: 0.8)
        let leafDeep = nightified(wilted ? RGB(r: 103, g: 90, b: 59) : CalmCityStyle.leafDeep,
                                  sample: sample, attenuation: 0.8)
        for tuft in 0..<3 {
            let dx = (CGFloat((seed >> (tuft * 5)) % 13) / 13 - 0.5) * 0.24
            let dy = (CGFloat((seed >> (tuft * 5 + 7)) % 11) / 11 - 0.5) * 0.24
            let z = model.height * ((wilted ? 0.63 : 0.72) + CGFloat((seed >> (tuft * 3 + 12)) % 5) * 0.05)
            let point = IsoProjection.project(x + dx, y + dy, z)
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - 0.8, y: point.y - 0.45, width: 1.6, height: 0.9)),
                with: .color(tuft % 2 == 0 ? leaf : leafDeep)
            )
        }
        guard !wilted else { return }
        let bloom = IsoProjection.project(x, y, model.height)
        context.fill(
            Path(ellipseIn: CGRect(x: bloom.x - 0.5, y: bloom.y - 0.5, width: 1, height: 1)),
            with: .color(nightified(CalmCityStyle.blossom, sample: sample, attenuation: 0.8))
        )
    }

    /// Coral hydrant: a small voxel body with a dome cap and two side nubs.
    private func drawStreetPropHydrant(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat,
        sample: CityPalette.Sample
    ) {
        let coral = Self.mixed(CalmCityStyle.coral, CalmCityStyle.ink, 0.1)
        let top = nightified(Self.mixed(CalmCityStyle.coral, CalmCityStyle.paper, 0.2), sample: sample, attenuation: 0.8)
        let body = nightified(coral, sample: sample, attenuation: 0.8)
        let se = nightified(Self.mixed(coral, CalmCityStyle.ink, 0.25), sample: sample, attenuation: 0.8)
        let sw = nightified(Self.mixed(coral, CalmCityStyle.ink, 0.38), sample: sample, attenuation: 0.8)
        let model = CityScale.Prop.hydrant
        let shaft = CityScale.world(6), cap = CityScale.world(4), nub = CityScale.world(2)
        let neck = model.height - CityScale.world(2)
        box(context: &context, x: x - shaft / 2, y: y - shaft / 2, w: shaft, d: shaft, h: neck, top: body, se: se, sw: sw)
        box(context: &context, x: x - cap / 2, y: y - cap / 2, w: cap, d: cap, h: model.height, z0: neck, top: top, se: se, sw: sw)
        box(context: &context, x: x + model.length / 2 - nub, y: y - nub / 2, w: nub, d: nub,
            h: neck * 0.65, z0: neck * 0.4, top: top, se: se, sw: sw)
        box(context: &context, x: x - nub / 2, y: y + model.width / 2 - nub, w: nub, d: nub,
            h: neck * 0.65, z0: neck * 0.4, top: top, se: se, sw: sw)
    }

    /// Water-blue mailbox on a dark ink-blue post with a tiny paper flag.
    private func drawStreetPropMailbox(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat,
        sample: CityPalette.Sample
    ) {
        let post = nightified(Self.mixed(CalmCityStyle.ink, CalmCityStyle.water, 0.2), sample: sample, attenuation: 0.8)
        let top = nightified(CalmCityStyle.water, sample: sample, attenuation: 0.8)
        let se = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.22), sample: sample, attenuation: 0.8)
        let sw = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.34), sample: sample, attenuation: 0.8)
        let flag = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.8)
        let model = CityScale.Prop.mailbox
        let postWidth = CityScale.world(3), postTop = model.height * 0.56, boxTop = model.height * 0.83
        box(context: &context, x: x - postWidth / 2, y: y - postWidth / 2, w: postWidth, d: postWidth,
            h: postTop, top: post, se: post, sw: post)
        box(context: &context, x: x - model.length / 2, y: y - model.width / 2, w: model.length, d: model.width,
            h: boxTop, z0: postTop, top: top, se: se, sw: sw)
        let flagWidth = CityScale.world(1)
        box(context: &context, x: x + model.length / 2 - flagWidth, y: y - flagWidth / 2, w: flagWidth, d: flagWidth,
            h: model.height, z0: boxTop, top: flag, se: flag, sw: flag)
    }

    private static let campTentVoxelKeys = (0..<3).map { "camp-tent-\($0)" }
    private static let occupiedCampTentVoxelKeys = (0..<3).map { "camp-tent-\($0).occupied" }
    private static let campBenchVoxelKeys = (0..<2).map { "camp-bench-\($0)" }

    func drawCampgroundClearings(context: inout GraphicsContext, plan: CityRenderPlan,
                                 chasm: CGRect?, sample: CityPalette.Sample, tentCount: Int) {
        let cull = plan.visibleRect.insetBy(dx: -44, dy: -24)
        let sunnyGrass = Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.14)
        var grass = CityPalette.nightify(sunnyGrass, night: sample.night)
        if storm {
            // Pre-washed: the plate under the clearing already carries the storm wash.
            grass = Self.mixed(grass, Self.stormWashInk, Self.stormWashOpacity(night: sample.night))
        }
        let color = grass.color.opacity(0.74)
        for camp in staticPaths.campgrounds {
            if chasm?.insetBy(dx: -6, dy: -6).contains(camp.center) == true { continue }
            let point = IsoProjection.project(camp.center.x, camp.center.y)
            guard cull.contains(point) else { continue }
            context.fill(Path(ellipseIn: CGRect(x: point.x - 40, y: point.y - 20, width: 80, height: 40)),
                         with: .color(color))
            // Flat groundsheets receive tent and camper shadows too.
            if voxelFrame == nil {
                let cloth = nightified(Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.5), sample: sample)
                for tent in CityCampgroundLayout.tents.prefix(tentCount) {
                    let site = camp.world(tent.center)
                    let sheet = IsoProjection.project(site.x, site.y, 0.02)
                    context.fill(Path(ellipseIn: CGRect(x: sheet.x - 10.5, y: sheet.y - 5.6, width: 21, height: 11.2)),
                                 with: .color(cloth.opacity(0.5)))
                }
            }
        }
    }

    /// One clearing paints as separately depth-sorted parts (hearth, each
    /// tent, each log), each with a tight world box, so a camper seated
    /// behind a tent sorts behind that tent rather than behind the camp.
    func enqueueCampgrounds(queue: inout CityLiveQueue, plan: CityRenderPlan, chasm: CGRect?, frame: CityFrameState,
                            sample: CityPalette.Sample, band: ZoomBand, date: Date) {
        let tentCount = frame.campground.tentCount
        let campersSheltering = !frame.policy.campersOutside
        let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        let caster = shadowPainter(lighting)
        for (index, camp) in staticPaths.campgrounds.enumerated() {
            if chasm?.insetBy(dx: -6, dy: -6).contains(camp.center) == true { continue }
            let center = camp.center
            let extent = CityWorldBox.around(x: center.x, y: center.y, radius: tentCount == 0 ? 1.8 : 3.4,
                                             z0: 0, z1: tentCount == 0 ? 0.8 : 1.4)
            guard plan.visibleRect.intersects(extent.projectedBounds.insetBy(dx: -10, dy: -10)) else { continue }
            let state = frame.campgroundState(index: index, center: center, seed: camp.seed,
                                              date: date, reduceMotion: reduceMotion)
            let angle = camp.headingStep
            let heading = camp.quantizedHeading
            let voxel = voxelFrame != nil

            func part(_ id: String, _ rect: CGRect, height: CGFloat,
                      draw: @escaping @MainActor (CityRenderer, inout GraphicsContext) -> Void) {
                // Both styles share the campsite layout. Cast the rotated
                // ridge and ropes, not the axis-aligned hit rectangle.
                queue.shadows.add { ctx in draw(caster, &ctx) }
                let box = CityWorldBox(minX: rect.minX, maxX: rect.maxX, minY: rect.minY, maxY: rect.maxY,
                                       minZ: 0, maxZ: height)
                let bounds = box.projectedBounds
                queue.enqueue(CitySceneEntity(
                    id: id, layer: .world, anchor: CityWorldAnchor(x: rect.midX, y: rect.midY, z: 0),
                    sortKey: box.centroidKey, box: box, screenBounds: bounds,
                    projectedVisualBounds: bounds.insetBy(dx: -2, dy: -2), hitTarget: .campground(index)
                )) { ctx in draw(self, &ctx) }
            }
            func pivot(_ texel: (Int, Int)) -> CGPoint {
                let p = camp.world(CGPoint(x: CGFloat(texel.0) / CityCampgroundLayout.texelsPerUnit,
                                           y: CGFloat(texel.1) / CityCampgroundLayout.texelsPerUnit))
                return IsoProjection.project(p.x, p.y)
            }

            let hearth = CityCampgroundLayout.hearth
            let hearthRect = camp.worldRect(hearth)
            part("campground-\(index)-fire", hearthRect, height: hearth.height) { painter, context in
                if painter.shadowLighting == nil && state.fireIntensity > 0 {
                    drawCampgroundFlame(context: &context, center: center, angle: angle, state: state,
                                        sample: sample, date: date, seed: camp.seed, wind: frame.mood.wind)
                } else if voxel || painter.shadowLighting != nil {
                    painter.drawVoxel(context: &context, key: "camp-hearth", at: IsoProjection.project(center.x, center.y),
                                      angle: angle, scale: CityScale.campgroundScale) {
                        CityVoxelProps.campHearth()
                    }
                } else {
                    drawCampgroundHearth(context: &context, center: center, seed: camp.seed, sample: sample)
                }
            }

            guard state.tentCount > 0 else {
                let bedroll = CityCampgroundLayout.bedroll
                part("campground-\(index)-bedroll", camp.worldRect(bedroll), height: bedroll.height) { painter, context in
                    if voxel || painter.shadowLighting != nil {
                        painter.drawVoxel(context: &context, key: "camp-bedroll", at: pivot(CityVoxelProps.campBedrollPivot),
                                          angle: angle, scale: CityScale.campgroundScale) {
                            CityVoxelProps.campBedroll()
                        }
                    } else {
                        drawCampgroundBedroll(context: &context, campground: camp, sample: sample)
                    }
                }
                continue
            }
            for tentIndex in 0..<min(state.tentCount, CityCampgroundLayout.tents.count) {
                let tent = CityCampgroundLayout.tents[tentIndex]
                let rect = camp.worldRect(tent).union(camp.worldRect(tent.backpack))
                let site = camp.world(tent.center)
                part("campground-\(index)-tent-\(tentIndex)", rect, height: tent.height) { painter, context in
                    if voxel || painter.shadowLighting != nil {
                        let occupied = campersSheltering && painter.shadowLighting == nil
                        let keys = occupied ? Self.occupiedCampTentVoxelKeys : Self.campTentVoxelKeys
                        painter.drawVoxel(context: &context, key: keys[tentIndex],
                                          at: IsoProjection.project(site.x, site.y), angle: angle, scale: CityScale.campgroundScale) {
                            CityVoxelProps.campTent(index: tentIndex, occupied: occupied)
                        }
                    } else {
                        drawCampgroundRidgeTent(context: &context, center: site, heading: heading,
                                                accent: campgroundTentAccent(seed: camp.seed, index: tentIndex),
                                                sample: sample, band: band, occupied: campersSheltering)
                        if band != .province {
                            drawCampgroundBackpack(context: &context, center: camp.world(tent.backpack.center),
                                                   angle: heading, sample: sample)
                        }
                    }
                }
            }
            for (benchIndex, bench) in CityCampgroundLayout.benches.enumerated() {
                part("campground-\(index)-bench-\(benchIndex)", camp.worldRect(bench),
                     height: bench.height) { painter, context in
                    if voxel || painter.shadowLighting != nil {
                        painter.drawVoxel(context: &context, key: Self.campBenchVoxelKeys[benchIndex],
                                          at: pivot(CityVoxelProps.campBenchPivots[benchIndex]), angle: angle,
                                          scale: CityScale.campgroundScale) {
                            CityVoxelProps.campBench(index: benchIndex)
                        }
                    } else {
                        drawCampgroundLog(context: &context, campground: camp, part: bench, sample: sample)
                    }
                }
            }
            if voxel {
                let thermos = CityCampgroundLayout.thermos
                part("campground-\(index)-thermos", camp.worldRect(thermos), height: thermos.height) { painter, context in
                    painter.drawVoxel(context: &context, key: "camp-thermos", at: pivot(CityVoxelProps.campThermosPivot),
                                      angle: angle, scale: CityScale.campgroundScale) {
                        CityVoxelProps.campThermos()
                    }
                }
            }
        }
    }

    private func drawCampgroundBedroll(context: inout GraphicsContext, campground: CitySceneStaticPaths.Campground,
                                       sample: CityPalette.Sample) {
        let bedroll = CityCampgroundLayout.bedroll
        let heading = campground.quantizedHeading
        let tarp = campground.world(bedroll.center)
        let texel = CityScale.world(1)
        drawCampgroundRotatedBox(context: &context, cx: tarp.x, cy: tarp.y, z0: 0,
                                 w: bedroll.half.width * 2, d: (bedroll.half.height - texel) * 2,
                                 h: bedroll.height - texel, angle: heading,
                                 top: nightColor(148, 185, 160, sample: sample),
                                 se: nightColor(105, 145, 126, sample: sample),
                                 sw: nightColor(80, 115, 101, sample: sample))
        drawCampgroundRotatedBox(context: &context, cx: tarp.x, cy: tarp.y, z0: texel,
                                 w: 2 * texel, d: bedroll.half.height * 2, h: bedroll.height - texel, angle: heading,
                                 top: nightColor(86, 109, 99, sample: sample),
                                 se: nightColor(68, 94, 80, sample: sample),
                                 sw: nightColor(65, 87, 77, sample: sample))
    }

    private func drawCampgroundLog(context: inout GraphicsContext, campground: CitySceneStaticPaths.Campground,
                                   part: CityCampgroundLayout.Part, sample: CityPalette.Sample) {
        let mid = campground.world(part.center)
        drawCampgroundRotatedBox(
            context: &context, cx: mid.x, cy: mid.y, z0: 0.02,
            w: part.half.width * 2, d: part.half.height * 2, h: CityScale.campLogBenchSeatHeight - 0.02,
            angle: campground.quantizedHeading,
            top: nightColor(168, 128, 80, sample: sample, attenuation: 0.9),
            se: nightColor(150, 112, 70, sample: sample),
            sw: nightColor(132, 96, 58, sample: sample)
        )
    }

    /// Per-tent canvas accent, shared across zoom bands so a tent keeps its
    /// color while the camera dives from province to street.
    private func campgroundTentAccent(seed: Int, index: Int) -> RGB {
        let accents = [CalmCityStyle.coral, CalmCityStyle.water, CalmCityStyle.marigold]
        return accents[(seed % 3 + index) % accents.count]
    }

    /// One crafted ridge tent: two-tone fabric panels over a wooden ridge
    /// pole with uprights, an ink door triangle on the near panel, guy ropes
    /// with stake dots (street zoom), and a soft groundsheet underneath.
    private func drawCampgroundRidgeTent(
        context: inout GraphicsContext,
        center: CGPoint,
        heading: CGFloat,
        accent: RGB,
        sample: CityPalette.Sample,
        band: ZoomBand,
        occupied: Bool
    ) {
        let tent = CityScale.Prop.campTent
        let halfLength = tent.length / 2
        let halfDepth = tent.width / 2
        let ridgeHeight = tent.height
        let eaveZ: CGFloat = 0.03
        let cosine = cos(heading)
        let sine = sin(heading)
        func point(_ lx: CGFloat, _ ly: CGFloat, _ z: CGFloat) -> CGPoint {
            IsoProjection.project(
                center.x + lx * cosine - ly * sine,
                center.y + lx * sine + ly * cosine,
                z
            )
        }

        let ridgeA = point(-halfLength, 0, ridgeHeight)
        let ridgeB = point(halfLength, 0, ridgeHeight)
        let eaveNW = point(-halfLength, -halfDepth, eaveZ)
        let eaveNE = point(halfLength, -halfDepth, eaveZ)
        let eaveSW = point(-halfLength, halfDepth, eaveZ)
        let eaveSE = point(halfLength, halfDepth, eaveZ)

        let southNear = (eaveSW.y + eaveSE.y) / 2 > (eaveNW.y + eaveNE.y) / 2
        let westNear = (eaveNW.y + eaveSW.y) / 2 > (eaveNE.y + eaveSE.y) / 2
        let nearPanelColor = nightified(Self.mixed(CalmCityStyle.paper, accent, 0.55), sample: sample, attenuation: 0.85)
        let farPanelColor = nightified(Self.mixed(CalmCityStyle.paper, accent, 0.72), sample: sample, attenuation: 0.95)
        let nearGableColor = nightified(Self.mixed(CalmCityStyle.paper, accent, 0.62), sample: sample, attenuation: 0.9)
        let farGableColor = nightified(Self.mixed(CalmCityStyle.paper, accent, 0.72), sample: sample, attenuation: 1)
        let wood = nightColor(150, 112, 70, sample: sample)

        // Far upright first so the canvas overlaps its foot.
        let farUprightX = westNear ? halfLength + 0.05 : -halfLength - 0.05
        stroke(
            context: &context,
            [point(farUprightX, 0, 0.02), point(farUprightX, 0, ridgeHeight + 0.05)],
            color: wood,
            width: 0.55
        )

        fill(context: &context, westNear ? [eaveSE, eaveNE, ridgeB] : [eaveNW, eaveSW, ridgeA], color: farGableColor)
        fill(context: &context, southNear ? [eaveNW, eaveNE, ridgeB, ridgeA] : [eaveSW, eaveSE, ridgeB, ridgeA], color: farPanelColor)
        fill(context: &context, southNear ? [eaveSW, eaveSE, ridgeB, ridgeA] : [eaveNW, eaveNE, ridgeB, ridgeA], color: nearPanelColor)
        fill(context: &context, westNear ? [eaveNW, eaveSW, ridgeA] : [eaveSE, eaveNE, ridgeB], color: nearGableColor)

        // Ink door triangle sitting on the near panel's slope.
        let side: CGFloat = southNear ? 1 : -1
        func panelPoint(_ lx: CGFloat, _ fraction: CGFloat) -> CGPoint {
            point(
                lx,
                side * halfDepth * (1 - fraction),
                eaveZ + fraction * (ridgeHeight - eaveZ)
            )
        }
        fill(
            context: &context,
            [panelPoint(-0.225, 0.02), panelPoint(0.225, 0.02), panelPoint(0, 0.68)],
            color: occupied ? Color(red: 1, green: 0.70, blue: 0.37)
                : nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.8).opacity(0.55)
        )

        // Street zoom adds guy ropes from each ridge end to a stake set
        // just beyond the near corner, within the tent's keepout.
        if band == .street {
            let ropeColor = nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.75).opacity(0.5)
            for end in [-halfLength, halfLength] {
                let corner = CGPoint(x: end, y: side * halfDepth)
                let reach = CityCampgroundLayout.guyRopePadding / hypot(corner.x, corner.y)
                let stake = CGPoint(
                    x: corner.x * (1 + reach),
                    y: corner.y * (1 + reach)
                )
                let stakePoint = point(stake.x, stake.y, 0.02)
                stroke(
                    context: &context,
                    [point(end, 0, ridgeHeight), stakePoint],
                    color: ropeColor,
                    width: 0.4
                )
                context.fill(
                    Path(ellipseIn: CGRect(x: stakePoint.x - 0.22, y: stakePoint.y - 0.12, width: 0.44, height: 0.24)),
                    with: .color(nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.75).opacity(0.65))
                )
            }
        }

        // Near upright and the ridge pole with its 0.25 overhang per end.
        let nearUprightX = westNear ? -halfLength - 0.05 : halfLength + 0.05
        stroke(
            context: &context,
            [point(nearUprightX, 0, 0.02), point(nearUprightX, 0, ridgeHeight + 0.05)],
            color: wood,
            width: 0.55
        )
        stroke(
            context: &context,
            [point(-halfLength - 0.25, 0, ridgeHeight + 0.04), point(halfLength + 0.25, 0, ridgeHeight + 0.04)],
            color: wood,
            width: 0.6
        )
    }

    /// Six stones and two crossed logs; the ring remains visible when the fire is out.
    private func drawCampgroundHearth(
        context: inout GraphicsContext,
        center: CGPoint,
        seed: Int,
        sample: CityPalette.Sample
    ) {
        // Ring of six small stone boxes.
        let stoneTop = nightColor(158, 156, 168, sample: sample, attenuation: 0.9)
        let stoneSE = nightColor(150, 148, 160, sample: sample)
        let stoneSW = nightColor(128, 126, 140, sample: sample)
        let ringOffset = CGFloat(seed % 60) * .pi / 180
        let stoneWidth = CityScale.world(3)
        let hearth = CityCampgroundLayout.hearth
        let radius = min(hearth.half.width, hearth.half.height) - stoneWidth / 2
        for index in 0..<6 {
            let angle = ringOffset + CGFloat(index) * .pi / 3
            let sx = center.x + cos(angle) * radius
            let sy = center.y + sin(angle) * radius
            box(
                context: &context,
                x: sx - stoneWidth / 2,
                y: sy - stoneWidth / 2,
                w: stoneWidth,
                d: stoneWidth,
                h: CityScale.world(3),
                z0: 0,
                top: stoneTop,
                se: stoneSE,
                sw: stoneSW
            )
        }

        // Two crossed logs, rotated 60 degrees apart.
        let logTop = nightColor(136, 100, 62, sample: sample, attenuation: 0.9)
        let logSE = nightColor(118, 84, 50, sample: sample)
        let logSW = nightColor(104, 72, 42, sample: sample)
        let logAngle = CGFloat((seed >> 5) % 60) * .pi / 180
        for index in 0..<2 {
            drawCampgroundRotatedBox(
                context: &context,
                cx: center.x,
                cy: center.y,
                z0: CityScale.world(index * 2),
                w: CityScale.world(10),
                d: CityScale.world(2),
                h: CityScale.world(2),
                angle: logAngle + CGFloat(index) * .pi / 3,
                top: logTop,
                se: logSE,
                sw: logSW
            )
        }

    }

    private func drawCampgroundFlame(context: inout GraphicsContext, center: CGPoint, angle: Int,
                                    state: CityCampgroundState, sample: CityPalette.Sample,
                                    date: Date, seed: Int, wind: Double) {
        let origin = IsoProjection.project(center.x, center.y)
        let scale = CityScale.campgroundScale
        let seconds = date.timeIntervalSinceReferenceDate + Double(seed % 251) / 29
        let frames = Double(CityVoxelProps.campfireFlameFrameCount)
        let frame = reduceMotion ? 0 : Int(CityWorldDirector.positiveRemainder(seconds * 9, frames))
        let coals = state.fireIntensity < CityVoxelProps.campfireCoalsThreshold
        let key = coals ? "campfire-coals" : "campfire-\(frame)"
        let build = { coals ? CityVoxelProps.campfireCoals() : CityVoxelProps.campfire(frame: frame) }
        if voxelFrame != nil {
            drawVoxel(context: &context, key: key, at: origin, angle: angle, scale: scale, build: build)
        } else {
            let gold = Color(red: 1, green: 0.69, blue: 0.25)
            fillSoftRadialEllipse(context: &context, center: origin, radiusX: 18, radiusY: 8.5,
                                  color: gold.opacity(0.26 * (state.light.map { Double($0.intensity) / 1.65 } ?? 0)))
            let stamp = CityVoxelCache.shared.sprite(key: key, angle: angle, sample: sample,
                                                    lights: [], storm: storm, flash: false, modelScale: Float(scale)) {
                build().rasterize(angle: angle, modelScale: Float(scale))
            }
            stamp.draw(in: context, at: origin, scale: scale, frame: nil)
        }
        guard !coals else { return }
        CityWeatherFX.drawCampfireSparks(context: &context, at: IsoProjection.project(center.x, center.y, CityScale.Prop.campfire.height),
                                        time: seconds, intensity: state.fireIntensity, wind: wind,
                                        stoke: state.stokeProgress, reduceMotion: reduceMotion)
    }

    /// A little coral backpack resting beside one tent, darker flap on top.
    private func drawCampgroundBackpack(
        context: inout GraphicsContext,
        center: CGPoint,
        angle: CGFloat,
        sample: CityPalette.Sample
    ) {
        let pack = CityScale.Prop.campBackpack
        drawCampgroundRotatedBox(
            context: &context, cx: center.x, cy: center.y, z0: 0,
            w: pack.length, d: pack.width, h: pack.height, angle: angle,
            top: nightified(Self.mixed(CalmCityStyle.coral, CalmCityStyle.ink, 0.3), sample: sample, attenuation: 0.9),
            se: nightified(CalmCityStyle.coral, sample: sample, attenuation: 0.85),
            sw: nightified(CalmCityStyle.coral, sample: sample)
        )
    }

    /// A small axis-free box: top plus the two camera-facing sides, used for
    /// benches and fire logs that sit rotated on the clearing floor.
    private func drawCampgroundRotatedBox(
        context: inout GraphicsContext,
        cx: CGFloat,
        cy: CGFloat,
        z0: CGFloat,
        w: CGFloat,
        d: CGFloat,
        h: CGFloat,
        angle: CGFloat,
        top: Color,
        se: Color,
        sw: Color
    ) {
        let cosine = cos(angle)
        let sine = sin(angle)
        let hw = w / 2
        let hd = d / 2
        let corners: [(x: CGFloat, y: CGFloat)] = [(hw, hd), (-hw, hd), (-hw, -hd), (hw, -hd)]
        func world(_ local: (x: CGFloat, y: CGFloat)) -> CGPoint {
            CGPoint(
                x: cx + local.x * cosine - local.y * sine,
                y: cy + local.x * sine + local.y * cosine
            )
        }
        let topFace = corners.map { IsoProjection.project(world($0).x, world($0).y, z0 + h) }
        let bottomFace = corners.map { IsoProjection.project(world($0).x, world($0).y, z0) }
        // Edges 0-1, 1-2, 2-3, 3-0 carry outward normals for the local
        // +y, -x, -y, +x faces; a face is visible when its world normal
        // points toward the camera at (+x, +y).
        let faces: [(from: Int, to: Int, normalX: CGFloat, normalY: CGFloat, isSE: Bool)] = [
            (0, 1, -sine, cosine, false),
            (1, 2, -cosine, -sine, true),
            (2, 3, sine, -cosine, false),
            (3, 0, cosine, sine, true),
        ]
        for face in faces where face.normalX + face.normalY > 0 {
            fill(
                context: &context,
                [bottomFace[face.from], bottomFace[face.to], topFace[face.to], topFace[face.from]],
                color: face.isSE ? se : sw
            )
        }
        fill(context: &context, topFace, color: top)
    }

    func drawStreetLampPools(
        context: inout GraphicsContext,
        visibleRect: CGRect,
        lighting: CityLighting.Sample,
        multiplier: Double,
        stride: Int = 1,
        chasm: CGRect?
    ) {
        let usesPixelPools = spriteAtlas.hasSprite(key: "prop.lantern")
        let poolColor = Color(red: 1, green: 0.80, blue: 0.47)
        // Light adds onto the ground, matching the voxel path's pools.
        var context = context
        context.blendMode = .screen
        for (index, lamp) in scape.lamps.enumerated() where index % stride == 0 {
            if isCivicRoadPoint(lamp, chasm: chasm) || power.lampOut(CGPoint(x: lamp.0, y: lamp.1)) { continue }
            let ground = IsoProjection.project(lamp.0, lamp.1, 0)
            guard visibleRect.insetBy(dx: -8, dy: -8).contains(ground) else { continue }
            let poolOpacity = CityLighting.streetLampPoolOpacity(
                for: lighting,
                detailScale: multiplier
            )
            if usesPixelPools {
                let outerRX = 5.5 * multiplier
                let outerRY = 3.0 * multiplier
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: ground.x - outerRX,
                        y: ground.y - outerRY,
                        width: outerRX * 2,
                        height: outerRY * 2
                    )),
                    with: .color(poolColor.opacity(poolOpacity * 0.45))
                )
                let innerRX = 2.8 * multiplier
                let innerRY = 1.5 * multiplier
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: ground.x - innerRX,
                        y: ground.y - innerRY,
                        width: innerRX * 2,
                        height: innerRY * 2
                    )),
                    with: .color(poolColor.opacity(poolOpacity * 0.85))
                )
            } else {
                fillSoftRadialEllipse(
                    context: &context,
                    center: ground,
                    radiusX: 8 * multiplier,
                    radiusY: 4 * multiplier,
                    color: poolColor.opacity(poolOpacity)
                )
            }
        }
    }

    func drawStreetLampFixture(
        context: inout GraphicsContext,
        point: CGPoint,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        multiplier: Double
    ) {
        let ground = IsoProjection.project(point.x, point.y, 0)
        let lamp = CityScale.Prop.streetLamp
        let glowZ = CGFloat(CityVoxelProps.lanternLightHeight)
        let off = power.lampOut(point)
        if off && renderStyle == .voxel && power.lampFallen(point) {
            drawVoxel(context: &context, key: "prop.lantern.broken", at: ground) { CityVoxelProps.brokenLantern() }
            if shadowLighting == nil && !reduceMotion {
                let tick = Int(ruinTime * 12) &+ Int(point.x * 13 + point.y * 7)
                if tick & 15 < 5 {
                    var sparks = Path()
                    for i in 0..<6 {
                        let t = CGFloat((tick + i * 3) & 7) / 8
                        let x = point.x + 0.88 + t * CGFloat(i - 3) * 0.13
                        let z = 0.15 + t * (1 - t) * CGFloat(i + 2) * 0.39
                        CityFantasyFX.addTexel(&sparks, IsoProjection.project(x, point.y + t * 0.15, z), 2)
                    }
                    CityFantasyFX.fill(&context, sparks, 0xFFE889, 0.98)
                }
            }
            return
        }
        if shadowLighting == nil && !off {
            let headGlow = IsoProjection.project(point.x, point.y, glowZ)
            let haloRadius = 3.2 * multiplier
            context.fill(
                Path(
                    ellipseIn: CGRect(
                        x: headGlow.x - haloRadius,
                        y: headGlow.y - haloRadius,
                        width: haloRadius * 2,
                        height: haloRadius * 2
                    )
                ),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1, green: 0.74, blue: 0.30).opacity(
                            CityLighting.streetLampHeadOpacity(for: lighting, detailScale: multiplier)
                        ),
                        .clear,
                    ]),
                    center: headGlow,
                    startRadius: 0,
                    endRadius: haloRadius
                )
            )
        } else if shadowLighting != nil && renderStyle != .voxel {
            Self.roundShadow(in: &context, at: ground, radius: lamp.width / 2, height: lamp.height, lighting: lighting)
            return
        }
        if renderStyle == .voxel {
            let intensity = off ? 0 : (voxelFrame?.localIntensity ?? lighting.localLightIntensity)
            let emissionStep = min(8, Int((intensity * 8).rounded()))
            drawVoxel(context: &context, key: "prop.lantern.\(emissionStep)", at: ground) {
                CityVoxelProps.lantern(emission: UInt8(emissionStep * 30))
            }
            return
        }
        if let lanternKey = spriteAtlas.firstAvailableKey(["prop.lantern"]),
           spriteAtlas.drawStaticSprite(
               key: lanternKey,
               context: &context,
               at: ground,
               sample: sample,
               litFraction: off ? 0 : lighting.localLightIntensity
           ) {
            return
        }
        let glassHalfHeight = CityScale.world(6)
        let top = IsoProjection.project(point.x, point.y, glowZ - glassHalfHeight)
        stroke(
            context: &context,
            [ground, top],
            color: Color(red: 0.10, green: 0.09, blue: 0.13).opacity(0.95),
            width: 1.05 * multiplier
        )
        let head = lamp.width
        outlinedVoxelBox(
            context: &context,
            x: point.x - head / 2,
            y: point.y - head / 2,
            w: head,
            d: head,
            h: glowZ + glassHalfHeight,
            z0: glowZ - glassHalfHeight,
            top: Color(red: 1, green: 0.80, blue: 0.38)
                .opacity(0.70 + 0.30 * lighting.localLightIntensity),
            se: Color(red: 0.98, green: 0.60, blue: 0.20)
                .opacity(0.70 + 0.30 * lighting.localLightIntensity),
            sw: Color(red: 0.80, green: 0.44, blue: 0.12)
                .opacity(0.70 + 0.30 * lighting.localLightIntensity),
            outlineWidth: 0.8 * multiplier,
            ink: outlineInk(sample)
        )
        // Dark lantern cap: a small hat above the emissive head so the lamp
        // reads as one object even when the pole thins out at distance.
        let cap = lamp.width * 0.75
        outlinedVoxelBox(
            context: &context,
            x: point.x - cap / 2,
            y: point.y - cap / 2,
            w: cap,
            d: cap,
            h: lamp.height,
            z0: glowZ + glassHalfHeight,
            top: Color(red: 0.22, green: 0.20, blue: 0.26).opacity(0.95),
            se: Color(red: 0.15, green: 0.13, blue: 0.18).opacity(0.95),
            sw: Color(red: 0.12, green: 0.10, blue: 0.15).opacity(0.95),
            outlineWidth: 0.5 * multiplier,
            ink: outlineInk(sample)
        )
    }

    // MARK: - Trees

    /// Toy woodland trees with deterministic species variety keyed off the
    /// stable position hash: spruces, poplars, and birches join the original
    /// candy lollipop (which keeps its blooming pink quarter) so plots and
    /// forest belts read as mixed woodland. All species share the sun-tracking
    /// contact shadow, keep canopies anchored to their trunk tips, and
    /// night-attenuate with the renderer's attenuation.
    static func treeSpecies(for tree: Tree, lollipop: Bool = false) -> (speciesKey: Int, blooming: Bool, staticKeys: [String], animatedKey: String?) {
        let speciesKey = tree.speciesKey(lollipop: lollipop)
        let blooming = tree.isBlooming(speciesKey: speciesKey)
        if tree.isGiant {
            return (19, false, ["tree.giant"], nil)
        }
        switch speciesKey {
        case 0...4:
            return (speciesKey, blooming, ["tree.pine"], "tree.pine.anim")
        case 5...7:
            return (speciesKey, blooming, ["tree.poplar"], nil)
        case 8...10:
            return (speciesKey, blooming, ["tree.birch"], nil)
        default:
            if blooming {
                return (speciesKey, true, ["tree.blossom"], "tree.blossom.anim")
            }
            return (speciesKey, false, ["tree.lollipop", "tree.oak", "tree.canopy"], nil)
        }
    }

    func treeSpriteScale(_ key: String, anchor: CGPoint, height: CGFloat) -> CGFloat {
        guard let rect = spriteAtlas.projectedSpriteBounds(key: key, at: anchor) else { return 1 }
        return height * IsoProjection.fz / max(1, anchor.y - rect.minY)
    }

    func drawTreeShadow(context: inout GraphicsContext, tree: Tree, lighting: CityLighting.Sample,
                        lollipop: Bool = false, z: CGFloat = 0) {
        if voxelFrame != nil {
            drawVoxelTreeShadow(context: &context, tree: tree, lollipop: lollipop, z: z)
        } else {
            var shape = RoundedShadows()
            shape.addTree(tree, z: z, lighting: lighting)
            shape.draw(in: &context, lighting: lighting)
        }
    }

    /// Wind clock for animated tree sheets; nil renders the settled frame.
    struct TreeWind {
        let date: Date
        let speed: Double
        var gust: Double = 0
    }

    /// Every species draws at every band. At city and street zoom, pine and
    /// blossom trees play their wind-sway sheet (driven by `wind`, scaled
    /// by cluster load); everywhere else they use the static sprite or the
    /// procedural voxel tree, so no zoom level can drop a tree.
    func drawTree(
        context: inout GraphicsContext,
        tree: Tree,
        sample: CityPalette.Sample,
        nightAttenuation: Double = 0.6,
        lollipop: Bool = false,
        band: ZoomBand = .province,
        wind: TreeWind? = nil,
        surfaceZ: CGFloat = 0
    ) {
        if voxelFrame != nil {
            drawVoxelTree(context: &context, tree: tree, lollipop: lollipop, surfaceZ: surfaceZ, wind: wind)
            return
        }
        var context = context
        if surfaceZ != 0 { context.translateBy(x: 0, y: -surfaceZ * IsoProjection.fz) }
        let species = Self.treeSpecies(for: tree, lollipop: lollipop)
        let model = CityVoxelTree.model(for: tree, lollipop: lollipop)
        let height = model.height(tree)
        let ground = IsoProjection.project(tree.x, tree.y)
        let crownWidth = model.canopyRadius(tree) * IsoProjection.s
        if band != .province, let animKey = species.animatedKey, spriteAtlas.hasSprite(key: animKey) {
            let phase = Double(abs(stableByteHash("\(tree.x)-\(tree.y)-wind")) % 41) * 0.17
            if spriteAtlas.drawAnySprite(
                key: animKey,
                context: &context,
                at: IsoProjection.project(tree.x, tree.y, 0),
                time: wind?.date.timeIntervalSinceReferenceDate ?? 0,
                phaseOffset: phase,
                speedMultiplier: wind?.speed ?? 1,
                reduceMotion: reduceMotion || wind == nil,
                sample: sample,
                litFraction: 0.0,
                scaleMultiplier: treeSpriteScale(animKey, anchor: ground, height: height)
            ) {
                return
            }
        }
        let trunk = model.trunkRadius(tree) * 2
        let trunkHeight = height * 0.4
        let sunSkew = (0.5 - sample.sunProgress) * 2 * sample.dayAmount
        let speciesKey = species.speciesKey
        let candidateTreeKeys = species.staticKeys
        if let treeKey = spriteAtlas.firstAvailableKey(candidateTreeKeys),
           spriteAtlas.drawStaticSprite(
               key: treeKey,
               context: &context,
               at: IsoProjection.project(tree.x, tree.y, 0),
               sample: sample,
               litFraction: 0.0,
               scaleMultiplier: treeSpriteScale(treeKey, anchor: ground, height: height)
           ) {
            return
        }
        switch speciesKey {
        case 0...4:
            // Pine/spruce: three stacked triangles of decreasing width on a
            // short dark trunk, bottom tier darkest, with a faint paper
            // snow-dust facet on the top tier's sun-side slope by day.
            let pineTrunk = trunk
            let pineTrunkHeight = height * 0.28
            outlinedVoxelBox(
                context: &context, x: tree.x - pineTrunk / 2, y: tree.y - pineTrunk / 2, w: pineTrunk, d: pineTrunk, h: pineTrunkHeight,
                top: nightColor(126, 92, 66, sample: sample, attenuation: nightAttenuation),
                se: nightColor(101, 72, 50, sample: sample, attenuation: nightAttenuation),
                sw: nightColor(84, 60, 42, sample: sample, attenuation: nightAttenuation),
                outlineWidth: 0.55,
                ink: outlineInk(sample)
            )
            let trunkTip = IsoProjection.project(tree.x, tree.y, pineTrunkHeight)
            let tierHeight = (height - pineTrunkHeight) * IsoProjection.fz / 2.5
            let tierStep = tierHeight * 0.75
            let tierWidths: [CGFloat] = [1, 0.77, 0.55]
            let tierTones = [0.5, 0.3, 0.15]
            for tier in 0..<3 {
                let baseY = trunkTip.y - CGFloat(tier) * tierStep
                let halfW = crownWidth * tierWidths[tier]
                var triangle = Path()
                triangle.move(to: CGPoint(x: trunkTip.x, y: baseY - tierHeight))
                triangle.addLine(to: CGPoint(x: trunkTip.x - halfW, y: baseY))
                triangle.addLine(to: CGPoint(x: trunkTip.x + halfW, y: baseY))
                triangle.closeSubpath()
                context.fill(
                    triangle,
                    with: .color(nightified(Self.mixed(CalmCityStyle.spruce, CalmCityStyle.leafDeep, tierTones[tier]), sample: sample, attenuation: nightAttenuation))
                )
            }
            if sample.dayAmount > 0.01 {
                let topBaseY = trunkTip.y - 2 * tierStep
                let topApexY = topBaseY - tierHeight
                let topHalfW = crownWidth * tierWidths[2]
                let sunDirX = -(1 - 0.7 * sunSkew)
                var facet = Path()
                facet.move(to: CGPoint(x: trunkTip.x, y: topApexY))
                facet.addLine(to: CGPoint(x: trunkTip.x + sunDirX * topHalfW * 0.55, y: topApexY + tierHeight * 0.45))
                facet.addLine(to: CGPoint(x: trunkTip.x + sunDirX * topHalfW * 0.14, y: topApexY + tierHeight * 0.34))
                facet.closeSubpath()
                context.fill(
                    facet,
                    with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: nightAttenuation).opacity(0.18 * sample.dayAmount))
                )
            }
        case 5...7:
            // Poplar/cypress: a tall narrow column on a slim trunk, with a
            // paler stripe ellipse offset toward the sun.
            let poplarTrunk = trunk
            let poplarTrunkHeight = height * 0.27
            outlinedVoxelBox(
                context: &context, x: tree.x - poplarTrunk / 2, y: tree.y - poplarTrunk / 2, w: poplarTrunk, d: poplarTrunk, h: poplarTrunkHeight,
                top: nightColor(126, 92, 66, sample: sample, attenuation: nightAttenuation),
                se: nightColor(101, 72, 50, sample: sample, attenuation: nightAttenuation),
                sw: nightColor(84, 60, 42, sample: sample, attenuation: nightAttenuation),
                outlineWidth: 0.55,
                ink: outlineInk(sample)
            )
            let trunkTip = IsoProjection.project(tree.x, tree.y, poplarTrunkHeight)
            let halfW = crownWidth
            let halfH = (height - poplarTrunkHeight + 0.18) * IsoProjection.fz / 2
            // The column bottom sits well under the trunk tip so the ellipse
            // visibly overlaps its stick and never floats.
            let columnBottom = IsoProjection.project(tree.x, tree.y, poplarTrunkHeight - 0.18)
            let center = CGPoint(x: trunkTip.x, y: columnBottom.y - halfH)
            let column = CGRect(x: center.x - halfW, y: center.y - halfH, width: halfW * 2, height: halfH * 2)
            context.fill(
                Path(ellipseIn: column),
                with: .color(nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.spruce, 0.4), sample: sample, attenuation: nightAttenuation))
            )
            let sunDirX = -(1 - 0.7 * sunSkew)
            let sunDirY = -(1 + 0.7 * sunSkew)
            let stripe = CGRect(
                x: center.x - halfW * 0.22 + sunDirX * halfW * 0.3,
                y: center.y - halfH * 0.9 + sunDirY * halfH * 0.1,
                width: halfW * 0.44,
                height: halfH * 1.8
            )
            context.fill(
                Path(ellipseIn: stripe),
                with: .color(nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.paper, 0.15), sample: sample, attenuation: nightAttenuation))
            )
        case 8...10:
            // Birch: smaller, paler round canopy on a paper-white trunk
            // carrying three tiny ink tick marks, alternating sides.
            outlinedVoxelBox(
                context: &context, x: tree.x - trunk / 2, y: tree.y - trunk / 2, w: trunk, d: trunk, h: trunkHeight,
                top: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.05), sample: sample, attenuation: nightAttenuation),
                se: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.14), sample: sample, attenuation: nightAttenuation),
                sw: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.22), sample: sample, attenuation: nightAttenuation),
                outlineWidth: 0.55,
                ink: outlineInk(sample)
            )
            let tickInk = nightified(CalmCityStyle.ink, sample: sample, attenuation: nightAttenuation).opacity(0.55)
            // Heights sit on the visible part of every trunk size: the
            // canopy seat swallows the upper trunk, so the three dashes
            // live on the lower half where they stay readable.
            let tickFractions: [CGFloat] = [0.22, 0.36, 0.5]
            for (index, fraction) in tickFractions.enumerated() {
                let edge = IsoProjection.project(tree.x + trunk / 2, tree.y + trunk / 2, trunkHeight * fraction)
                let side: CGFloat = index.isMultiple(of: 2) ? -1 : 1
                context.fill(
                    Path(ellipseIn: CGRect(x: edge.x + side * 0.2 - 0.29, y: edge.y - 0.09, width: 0.58, height: 0.18)),
                    with: .color(tickInk)
                )
            }
            let trunkTip = IsoProjection.project(tree.x, tree.y, trunkHeight)
            let radius = crownWidth
            // Seat matches the lollipop's 30%-radius overlap, but never less
            // than the trunk top diamond's drop plus margin, so even the
            // smallest pale canopy visibly swallows its stick (no floating).
            let seat = max(radius * 0.3, 2 * trunk * IsoProjection.fy + 0.35)
            let radiusY = ((height - trunkHeight) * IsoProjection.fz + seat) / 2
            let center = CGPoint(x: trunkTip.x, y: ground.y - height * IsoProjection.fz + radiusY)
            let bright = nightified(Self.mixed(CalmCityStyle.leaf, CalmCityStyle.paper, 0.35), sample: sample, attenuation: nightAttenuation)
            let deep = nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.paper, 0.35), sample: sample, attenuation: nightAttenuation)
            let canopyRect = CGRect(x: center.x - radius, y: center.y - radiusY, width: radius * 2, height: radiusY * 2)
            context.fill(
                Path(ellipseIn: canopyRect.offsetBy(dx: radius * 0.16, dy: radius * 0.18)),
                with: .color(deep)
            )
            context.fill(Path(ellipseIn: canopyRect), with: .color(bright))
            let dimple = CGRect(x: center.x - radius * 0.42, y: center.y - radius * 0.52, width: radius * 0.5, height: radius * 0.4)
            context.fill(Path(ellipseIn: dimple), with: .color(.white.opacity(0.16)))
        default:
            // Candy lollipop: a round canopy on a stubby trunk, with a
            // deterministic quarter blooming pink so plots read as playful
            // gardens.
            outlinedVoxelBox(
                context: &context, x: tree.x - trunk / 2, y: tree.y - trunk / 2, w: trunk, d: trunk, h: trunkHeight,
                top: nightColor(126, 92, 66, sample: sample), se: nightColor(101, 72, 50, sample: sample), sw: nightColor(84, 60, 42, sample: sample),
                outlineWidth: 0.55,
                ink: outlineInk(sample)
            )
            let blooming = species.blooming
            let brightToken = blooming ? CalmCityStyle.blossom : CalmCityStyle.leaf
            let deepToken = blooming ? Self.mixed(CalmCityStyle.blossom, CalmCityStyle.ink, 0.22) : CalmCityStyle.leafDeep
            let radius = crownWidth
            let radiusY = (height - trunkHeight) * IsoProjection.fz / 1.7
            // Anchor the canopy to the trunk tip: the ball's bottom overlaps
            // the trunk by ~30% of its radius, so the lollipop never floats
            // free of its stick regardless of size/plumpness combination.
            let trunkTip = IsoProjection.project(tree.x, tree.y, trunkHeight)
            let center = CGPoint(x: trunkTip.x, y: trunkTip.y - radiusY * 0.7)
            let bright = nightified(brightToken, sample: sample, attenuation: nightAttenuation)
            let deep = nightified(deepToken, sample: sample, attenuation: nightAttenuation)
            let canopyRect = CGRect(x: center.x - radius, y: center.y - radiusY, width: radius * 2, height: radiusY * 2)
            context.fill(
                Path(ellipseIn: canopyRect.offsetBy(dx: radius * 0.16, dy: radius * 0.18)),
                with: .color(deep)
            )
            context.fill(Path(ellipseIn: canopyRect), with: .color(bright))
            let dimple = CGRect(x: center.x - radius * 0.42, y: center.y - radius * 0.52, width: radius * 0.5, height: radius * 0.4)
            context.fill(Path(ellipseIn: dimple), with: .color(.white.opacity(0.16)))
        }
    }

    // MARK: - Traffic

    static func drawsFarTraffic(in _: ZoomBand) -> Bool { true }

    nonisolated static func parkedCarID(_ car: CityPlacementPlan.ParkedCar) -> String {
        car.id
    }

    func vehicleDepthBox(_ car: CityVehicle) -> CityWorldBox {
        if renderStyle != .voxel, case .ambient = car.kind { return Self.farTrafficDescriptor(for: car).box }
        return CityVoxelVehicles.depthBox(for: car)
    }

    func vehicleVisualBounds(_ car: CityVehicle) -> CGRect {
        if renderStyle == .voxel { return CityVoxelVehicles.projectedBounds(for: car) }
        if case .ambient = car.kind { return Self.farTrafficDescriptor(for: car).depthBounds }
        let center = car.voxelCenter
        let footprint = CityVoxelVehicles.projectedBounds(for: car)
        let anchor = IsoProjection.project(center.x, center.y, car.surfaceZ)
        return carSpriteKey(car.roadStyle).flatMap { spriteAtlas.projectedSpriteBounds(key: $0, at: anchor) }
            .map { footprint.union($0) } ?? footprint
    }

    func drawVehicle(
        context: inout GraphicsContext, car: CityVehicle, sample: CityPalette.Sample,
        headlightsOn: Bool = false, hazardOn: Bool = false
    ) {
        if renderStyle == .voxel {
            let center = car.voxelCenter
            let appearance = CityVoxelVehicles.appearance(for: car, headlightsOn: headlightsOn && shadowLighting == nil,
                                                          hazardOn: hazardOn && shadowLighting == nil,
                                                          braking: car.braking && shadowLighting == nil)
            drawVoxel(context: &context, key: appearance.cacheKey, at: IsoProjection.project(center.x, center.y, car.surfaceZ),
                      angle: car.voxelHeading.angle, surfaceZ: car.surfaceZ) {
                appearance.build()
            }
            return
        }

        var context = context
        if car.surfaceZ != 0 { context.translateBy(x: 0, y: -car.surfaceZ * IsoProjection.fz) }
        if let shadowLighting {
            if case .ambient = car.kind {
                Self.roundShadow(in: &context, at: IsoProjection.project(car.x, car.y), radius: 0.18,
                                 height: 0.3, lighting: shadowLighting)
            } else {
                Self.boxShadow(in: &context, footprint: car.groundFootprint,
                               height: car.roadStyle.height, lighting: shadowLighting)
            }
            return
        }
        let center = car.voxelCenter
        let world = (center.x, center.y)
        switch car.kind {
        case .curb:
            let token = Self.carBodyTokens[(car.roadStyleHash / 10) % Self.carBodyTokens.count]
            drawCar(context: &context, at: world, heading: car.voxelHeading.direction, colorToken: token, sample: sample,
                    kind: car.roadStyle, lampsOn: false, bodyToken: token, desaturate: 0.25)
        case let .commute(color), let .queued(color):
            drawCar(context: &context, at: world, heading: car.voxelHeading.direction,
                    colorToken: CityParkingGeometry.commuterPaint(color, seed: car.roadStyleHash), sample: sample,
                    kind: car.roadStyle, lampsOn: headlightsOn && car.canRunLights, braking: car.braking && car.canRunLights)
        case let .service(packing):
            let paint = packing ? RGB(r: 200, g: 170, b: 99) : RGB(r: 130, g: 155, b: 107)
            drawCar(context: &context, at: world, heading: car.voxelHeading.direction, colorToken: paint, sample: sample,
                    kind: .serviceTruck, lampsOn: headlightsOn && car.canRunLights, braking: car.braking && car.canRunLights)
        case .ambient, .ferry:
            break // The atlas paths for distant traffic and the ferry are separate.
        }
    }

    func drawFarTrafficSprite(
        context: inout GraphicsContext,
        car: CityVehicle,
        sample: CityPalette.Sample,
        headlightsOn: Bool,
        radius: CGFloat,
        band: ZoomBand
    ) {
        guard case let .ambient(_, forward, brightness) = car.kind else { return }
        if renderStyle == .voxel {
            drawVehicle(context: &context, car: car, sample: sample, headlightsOn: headlightsOn)
            return
        }
        let point = IsoProjection.project(car.x, car.y, car.surfaceZ + 0.15)
        let rect = CGRect(
            x: point.x - radius * 0.75,
            y: point.y - radius * 0.75,
            width: radius * 1.5,
            height: radius * 1.5
        )
        guard headlightsOn else {
            context.fill(Path(rect), with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.35 * brightness)))
            return
        }
        let darkness = max(0.25, sample.night)
        let color = forward
            ? Color(red: 1, green: 0.957, blue: 0.82)
            : Color(red: 1, green: 0.36, blue: 0.29)
        context.fill(
            Path(rect),
            with: .color(
                color.opacity((0.20 + 0.25 * darkness) * brightness)
            )
        )
        if band != .province {
            if spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0 {
                let haloRect = rect.insetBy(dx: -1.2, dy: -1.2)
                context.fill(Path(haloRect), with: .color(color.opacity(0.20 * darkness)))
            } else {
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: 2.2))
                    layer.fill(
                        Path(rect),
                        with: .color(color.opacity(0.35 * darkness))
                    )
                }
            }
        }
    }

    func drawHeadlightCone(
        context: inout GraphicsContext, at world: (CGFloat, CGFloat), heading: CGVector,
        cone: CityRenderPolicies.HeadlightCone, surfaceZ: CGFloat
    ) {
        let z = surfaceZ + 0.08
        let forward = (heading.dx * cone.length, heading.dy * cone.length)
        let lateral = (-heading.dy * cone.length * 0.36, heading.dx * cone.length * 0.36)
        let coneColor = Color(red: 1, green: 0.86, blue: 0.48)
        if spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0 {
            let bands: [(f0: CGFloat, f1: CGFloat, w0: CGFloat, w1: CGFloat, alphaScale: Double)] = [
                (0.05, 0.38, 0.16, 0.42, 1.0),
                (0.38, 0.72, 0.46, 0.74, 0.68),
                (0.72, 1.00, 0.78, 1.00, 0.38),
            ]
            for band in bands {
                let pts = [
                    IsoProjection.project(world.0 + forward.0 * band.f0 + lateral.0 * band.w0, world.1 + forward.1 * band.f0 + lateral.1 * band.w0, z),
                    IsoProjection.project(world.0 + forward.0 * band.f1 + lateral.0 * band.w1, world.1 + forward.1 * band.f1 + lateral.1 * band.w1, z),
                    IsoProjection.project(world.0 + forward.0 * band.f1 - lateral.0 * band.w1, world.1 + forward.1 * band.f1 - lateral.1 * band.w1, z),
                    IsoProjection.project(world.0 + forward.0 * band.f0 - lateral.0 * band.w0, world.1 + forward.1 * band.f0 - lateral.1 * band.w0, z),
                ]
                fill(context: &context, pts, color: coneColor.opacity(cone.alpha * band.alphaScale))
            }
            return
        }
        let points = [
            IsoProjection.project(world.0, world.1, z),
            IsoProjection.project(world.0 + forward.0 + lateral.0, world.1 + forward.1 + lateral.1, z),
            IsoProjection.project(world.0 + forward.0 - lateral.0, world.1 + forward.1 - lateral.1, z),
        ]
        fill(context: &context, points, color: coneColor.opacity(cone.alpha))
    }


    private func carSpriteKey(_ kind: CityScale.Vehicle) -> String? {
        spriteAtlas.firstAvailableKey(["vehicle.\(kind.rawValue)"])
    }

    /// Legacy atlas or flat car, with muted paint for the curb-parked fleet.
    private func drawCar(
        context: inout GraphicsContext,
        at world: (CGFloat, CGFloat),
        heading: CGVector,
        colorToken: RGB,
        sample: CityPalette.Sample,
        kind: CityScale.Vehicle,
        lampsOn: Bool,
        braking: Bool = false,
        bodyToken: RGB? = nil,
        desaturate: Double = 0
    ) {
        let center = CGPoint(x: world.0, y: world.1)
        let alongX = abs(heading.dx) >= abs(heading.dy)
        let forward: CGFloat = (alongX ? heading.dx : heading.dy) < 0 ? -1 : 1
        let axis = CGVector(dx: alongX ? forward : 0, dy: alongX ? 0 : forward)
        let wheelRadius = kind.wheelDiameter / 2
        let lowerZ = wheelRadius * 0.6
        let shoulderZ = kind.height * 0.57
        let roofZ = kind == .taxi ? CityScale.Vehicle.sedan.height : kind.height
        let bodyRGB = bodyToken.map { desaturate > 0 ? Self.mixed($0, CalmCityStyle.paper, desaturate) : $0 }
        let bodyTokenResolved: RGB
        switch kind {
        case .sedan, .van, .serviceTruck:
            bodyTokenResolved = bodyRGB ?? colorToken
        case .taxi:
            bodyTokenResolved = Self.mixed(Self.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, 0.05), CalmCityStyle.paper, desaturate)
        }
        // Bodies join the nocturne; only lamps and headlight cones stay emissive.
        let bodyColor = nightified(bodyTokenResolved, sample: sample, attenuation: 0.85).opacity(0.98)
        let glassToken = kind == .taxi ? Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.3) : CalmCityStyle.water
        let glass = nightified(glassToken, sample: sample, attenuation: 0.7)
        let ink = nightified(CalmCityStyle.ink, sample: sample).opacity(0.92)

        if let carKey = carSpriteKey(kind),
           spriteAtlas.drawAnySprite(
               key: carKey,
               context: &context,
               at: IsoProjection.project(world.0, world.1, 0),
               headingRadians: CitySpriteAtlas.headingRadians(dx: heading.dx, dy: heading.dy),
               flipX: !alongX,
               sample: sample,
               litFraction: lampsOn ? (sample.night > 0.2 ? 1.0 : 0.25) : 0,
               opacity: desaturate > 0 ? 0.90 : 1.0,
               accentColor: bodyColor
           ) {
            return
        }

        for wheel in CityActorFootprints.carVisibleWheelCenters(center: center, alongX: alongX, style: kind) {
            let point = IsoProjection.project(wheel.x, wheel.y, wheelRadius)
            let width = kind.wheelDiameter * IsoProjection.s
            let height = kind.wheelDiameter * IsoProjection.fz
            let tire = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
            context.fill(Path(ellipseIn: tire), with: .color(ink))
            context.fill(
                Path(ellipseIn: tire.insetBy(dx: width * 0.31, dy: height * 0.31)),
                with: .color(Color(red: 0.58, green: 0.63, blue: 0.68).opacity(0.95))
            )
        }

        func faceForward(_ vertices: [CGPoint]) -> [CGPoint] {
            guard forward < 0 else { return vertices }
            // The footprints are authored nose-first along a positive axis.
            return vertices.map { CGPoint(x: 2 * center.x - $0.x, y: 2 * center.y - $0.y) }
        }
        let body = faceForward(CityActorFootprints.carBody(center: center, alongX: alongX, style: kind))
        drawExtrudedFootprint(
            context: &context,
            vertices: body,
            lowerZ: lowerZ,
            upperZ: shoulderZ,
            top: bodyColor,
            right: bodyColor.opacity(0.78),
            left: bodyColor.opacity(0.62),
            rimWidth: 0.50
        )

        switch kind {
        case .sedan, .taxi:
            let cabin = faceForward(CityActorFootprints.carCabin(center: center, alongX: alongX, style: kind))
            drawExtrudedFootprint(
                context: &context,
                vertices: cabin,
                lowerZ: shoulderZ,
                upperZ: roofZ,
                top: bodyColor,
                right: glass.opacity(0.92),
                left: glass.opacity(0.78),
                rimWidth: 0.45
            )

            let cabinSolid = CityExtrudedFootprint(vertices: cabin, lowerZ: shoulderZ, upperZ: roofZ)
            for side in cabinSolid.visibleSides {
                guard side.points.count == 4 else { continue }
                let dividerTop = CGPoint(
                    x: (side.points[0].x + side.points[3].x) * 0.5,
                    y: (side.points[0].y + side.points[3].y) * 0.5
                )
                let dividerBottom = CGPoint(
                    x: (side.points[1].x + side.points[2].x) * 0.5,
                    y: (side.points[1].y + side.points[2].y) * 0.5
                )
                stroke(context: &context, [dividerTop, dividerBottom], color: ink.opacity(0.72), width: 0.65)
            }

            if kind == .taxi {
                // Tiny paper roof sign with an ink dot, centered on the cabin top.
                let signLength = kind.length * 0.13
                let signWidth = kind.width * 0.18
                box(
                    context: &context,
                    x: world.0 - (alongX ? signLength : signWidth) / 2,
                    y: world.1 - (alongX ? signWidth : signLength) / 2,
                    w: alongX ? signLength : signWidth,
                    d: alongX ? signWidth : signLength,
                    h: kind.height,
                    z0: roofZ,
                    top: nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.75),
                    se: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.10), sample: sample, attenuation: 0.75),
                    sw: nightified(Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, 0.18), sample: sample, attenuation: 0.75)
                )
            }
        case .van, .serviceTruck:
            // Boxy cargo over the rear 60% of the body footprint.
            let cargo = CityActorFootprints.orientedRectangle(
                center: CGPoint(x: center.x - axis.dx * kind.length * 0.2, y: center.y - axis.dy * kind.length * 0.2),
                heading: axis,
                length: kind.length * 0.6,
                width: kind.width * 0.96
            )
            let cargoColor = nightified(bodyRGB.map { Self.mixed(CalmCityStyle.paper, $0, 0.55) } ?? CalmCityStyle.paper, sample: sample, attenuation: 0.85)
            let cab = CityActorFootprints.orientedRectangle(
                center: CGPoint(x: center.x + axis.dx * kind.length * 0.27, y: center.y + axis.dy * kind.length * 0.27),
                heading: axis,
                length: kind.length * 0.32,
                width: kind.width * 0.68
            )
            func drawSection(_ vertices: [CGPoint], color: Color, context: inout GraphicsContext) {
                drawExtrudedFootprint(
                    context: &context, vertices: vertices, lowerZ: shoulderZ, upperZ: roofZ,
                    top: color, right: color.opacity(0.78), left: color.opacity(0.62), rimWidth: 0.45
                )
            }
            if forward > 0 {
                drawSection(cargo, color: cargoColor, context: &context)
                drawSection(cab, color: bodyColor, context: &context)
                let face = CGPoint(x: center.x + axis.dx * kind.length * 0.43, y: center.y + axis.dy * kind.length * 0.43)
                let side = CGVector(dx: -axis.dy * kind.width * 0.28, dy: axis.dx * kind.width * 0.28)
                fill(
                    context: &context,
                    [
                        IsoProjection.project(face.x + side.dx, face.y + side.dy, roofZ * 0.72),
                        IsoProjection.project(face.x - side.dx, face.y - side.dy, roofZ * 0.72),
                        IsoProjection.project(face.x - side.dx, face.y - side.dy, roofZ * 0.94),
                        IsoProjection.project(face.x + side.dx, face.y + side.dy, roofZ * 0.94),
                    ],
                    color: glass.opacity(0.85)
                )
            } else {
                drawSection(cab, color: bodyColor, context: &context)
                drawSection(cargo, color: cargoColor, context: &context)
            }
        }

        // Only the positive-axis end faces the camera. Its lights are
        // headlights when forward points toward us, taillights otherwise.
        let end = (world.0 + abs(axis.dx) * kind.length / 2, world.1 + abs(axis.dy) * kind.length / 2)
        let lateral = (-axis.dy * kind.width * 0.28, axis.dx * kind.width * 0.28)
        let lampToken = forward > 0 ? RGB(r: 255, g: 224, b: 140) : RGB(r: 255, g: 77, b: 51)
        // Brake lights burn crimson by day as well as night.
        let braked = braking && forward < 0
        let lampColor = braked ? RGB(r: 255, g: 26, b: 20).color
            : lampsOn ? lampToken.color : nightified(lampToken, sample: sample).opacity(0.64)
        for multiplier: CGFloat in [-1, 1] {
            drawCarLamp(
                context: &context,
                at: (end.0 + lateral.0 * multiplier, end.1 + lateral.1 * multiplier),
                sideFace: alongX, height: shoulderZ * 0.7, color: lampColor
            )
        }
    }

    /// The `carColor(for:)` palette restated as 0...255 RGB tokens so van
    /// two-tone and curb desaturation mixes stay in token space.
    static let carBodyTokens: [RGB] = [
        RGB(r: 63.75, g: 224.4, b: 234.6),
        RGB(r: 255, g: 79.05, b: 160.65),
        RGB(r: 255, g: 209.1, b: 63.75),
        RGB(r: 234.6, g: 239.7, b: 249.9),
        RGB(r: 76.5, g: 132.6, b: 242.25),
    ]

    private func drawCarLamp(context: inout GraphicsContext, at world: (CGFloat, CGFloat), sideFace: Bool,
                             height: CGFloat, color: Color) {
        let point = IsoProjection.project(world.0, world.1, height)
        var lamp = Path()
        Self.addFacadeCell(&lamp, center: point, halfW: 0.14, halfH: 0.14, sideFace: sideFace)
        context.fill(lamp, with: .color(color))
    }
}
