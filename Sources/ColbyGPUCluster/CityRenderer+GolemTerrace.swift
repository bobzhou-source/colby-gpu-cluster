import SwiftUI

extension CityRenderer {
    func drawGolemTerrace(context: inout GraphicsContext, caster: CityRenderer, at anchor: CGPoint, visible: CGRect) {
        guard voxelFrame != nil,
              visible.intersects(CGRect(x: anchor.x - 160, y: anchor.y - 98, width: 320, height: 196)) else { return }
        let key = "golem.terrace"
        let scale = CityVoxelGolemTerrace.deckScale
        caster.drawVoxelShadow(context: &context, key: key, at: anchor, scale: scale, build: CityVoxelGolemTerrace.deck)
        drawVoxel(context: &context, key: key, at: anchor, scale: scale, nearbyLights: false,
                  build: CityVoxelGolemTerrace.deck)
    }

    func enqueueGolemTerrace(queue: inout CityLiveQueue, context: inout GraphicsContext, caster: CityRenderer,
                             frame f: CityFantasyFrame.Golem, visible: CGRect, date: Date,
                             pose: CityIsometricTitanGeometry, offset: CGSize, wake: Double, winking: Bool,
                             titanVisible: Bool, history: CityCreaturePresentation) {
        let defending = f.ward > 0
        let healthy = f.runes > 0 && !defending
        let now = date.timeIntervalSinceReferenceDate
        let time = reduceMotion ? 0 : now
        let transition = history.golem(ward: defending, healthy: healthy, now: now, still: reduceMotion)
        guard titanVisible, defending || healthy || f.birds > 0 else { return }
        // The director's rest center keeps the terrace founded while the
        // shoulder and head articulate. Only the birds follow the posed pivot.
        let x = f.center.x, y = f.center.y
        let groundZ = CityVoxelGolemTerrace.deckZ

        if defending {
            for (index, offset) in CityVoxelGolemTerrace.stones.enumerated() {
                let stage = CityVoxelGolemTerrace.stage(stone: index, rise: transition.rise)
                guard stage > 0 else { continue }
                let px = x + offset.x, py = y + offset.y
                let point = IsoProjection.project(px, py, groundZ)
                guard visible.insetBy(dx: -13, dy: -35).contains(point) else { continue }
                let angle = index == 0 || index == 3 ? 15 : index == 2 ? 1 : 0
                let scale = CityVoxelGolemTerrace.runestoneScale
                let height = CityScale.world(CityVoxelGolemTerrace.exposedHeight(stone: index, stage: stage)) * scale
                let key = "golem.stone.\(index).\(stage)"
                let build = { CityVoxelGolemTerrace.runestone(stone: index, stage: stage) }
                caster.drawVoxelShadow(context: &context, key: key, at: point, angle: angle, scale: scale, build: build)
                queue.add(box: .around(x: px, y: py, radius: 1.5, z0: groundZ, z1: groundZ + height),
                          screenBounds: nil, priority: IsoProjection.sortKey(x: px, y: py)) { [self] ctx in
                    drawVoxel(context: &ctx, key: key, at: point, angle: angle, surfaceZ: groundZ, scale: scale,
                              nearbyLights: false, build: build)
                }
            }
            if transition.rise > 0.12 {
                let phase = CGFloat(time.truncatingRemainder(dividingBy: 2 * .pi / 0.76)) * 0.76
                for index in 0..<7 {
                    let a = phase + CGFloat(index) * 2.39996
                    let radius = 8.8 + CGFloat(index % 3) * 2.1
                    let px = x + cos(a) * radius, py = y + sin(a) * radius * 0.78
                    let z = groundZ + CGFloat(transition.rise) * (2.0 + CGFloat(index % 4) + 0.7 * sin(a * 2))
                    let point = IsoProjection.project(px, py, z)
                    guard visible.insetBy(dx: -8, dy: -8).contains(point) else { continue }
                    let variant = index % 3
                    let angle = index * 5 & 15
                    let scale = CityVoxelGolemTerrace.shardScale
                    let key = "golem.shard.\(variant)"
                    let build = { CityVoxelGolemTerrace.shard(variant: variant) }
                    let elevation = Int(((z - groundZ) * CityScale.groundTexelsPerWorldUnit / scale / 8).rounded()) * 8
                    caster.drawVoxelShadow(context: &context, key: key, at: IsoProjection.project(px, py, groundZ),
                                           angle: angle, scale: scale, elevation: elevation, build: build)
                    queue.add(box: .around(x: px, y: py, radius: 0.6, z0: z, z1: z + 1),
                              screenBounds: nil, priority: IsoProjection.sortKey(x: px, y: py)) { [self] ctx in
                        drawVoxel(context: &ctx, key: key, at: point, angle: angle, surfaceZ: z, scale: scale,
                                  nearbyLights: false, build: build)
                    }
                }
            }
            return
        }

        if healthy {
            for (index, offset) in CityVoxelGolemTerrace.beds.enumerated() {
                let px = x + offset.x, py = y + offset.y
                let point = IsoProjection.project(px, py, groundZ)
                guard visible.insetBy(dx: -8, dy: -12).contains(point) else { continue }
                let variant = index % 3
                let stage = transition.bloom >= 1 ? 2 : min(2, max(0, Int(transition.bloom * 3 - Double(index % 4) * 0.21)))
                let angle = index * 3 & 15
                let key = "golem.wildflowers.\(variant).\(stage)"
                let scale = CityVoxelGolemTerrace.flowerScale
                let build = { CityVoxelGolemTerrace.flowers(variant: variant, stage: stage) }
                caster.drawVoxelShadow(context: &context, key: key, at: point, angle: angle, scale: scale, build: build)
                queue.add(box: .around(x: px, y: py, radius: 1.1, z0: groundZ, z1: groundZ + 1.6),
                          screenBounds: nil, priority: IsoProjection.sortKey(x: px, y: py)) { [self] ctx in
                    drawVoxel(context: &ctx, key: key, at: point, angle: angle, surfaceZ: groundZ, scale: scale, build: build)
                }
            }
        }
        let posedBounds = pose.worldFootprintBounds
        let perchPivot = IsoProjection.project(posedBounds.midX + offset.width, posedBounds.midY + offset.height)
        guard visible.insetBy(dx: -95, dy: -120).contains(perchPivot) else { return }
        let night = voxelFrame?.sample.night ?? 0
        let extent = pose.nearSortKey + offset.width + offset.height
        queue.enqueue(CitySceneEntity(id: "fantasy-golem-life", layer: .aerial,
                                      anchor: CityWorldAnchor(x: x, y: y, z: 0), sortKey: extent + 0.5)) { [self] ctx in
            if f.birds > 0 {
                let perches = CityVoxelTitan.shoulderPerches(at: perchPivot, wake: wake, winking: winking)
                for (index, perch) in perches.prefix(f.birds).enumerated() {
                    let peck = !reduceMotion && (Int(time * 1.3 + Double(index) * 1.7) % 5 == 0) ? 1 : 0
                    drawVoxel(context: &ctx, key: CityVoxelFantasy.birdKey(beat: peck), at: perch,
                              angle: index == 0 ? 3 : 13, scale: 2.1, nearbyLights: false) {
                        CityVoxelFantasy.bird(beat: peck)
                    }
                }
            }
            guard healthy, transition.bloom > 0 else { return }
            var pollen = Path(), fireflies = Path()
            let cycle = CGFloat((time * 0.24).truncatingRemainder(dividingBy: 1))
            for (index, bed) in CityVoxelGolemTerrace.beds.enumerated() {
                let u = (cycle + CGFloat(index) * 0.617).truncatingRemainder(dividingBy: 1)
                guard u > 0.10, u < 0.90 else { continue }
                let phase = u * 2 * .pi + CGFloat(index)
                let point = IsoProjection.project(x + bed.x + sin(phase) * 0.8, y + bed.y + u * 0.9,
                                                  groundZ + 1.1 + u * 2.5)
                if night > 0.45 && (index % 2 == 0 || sin(phase) > 0) {
                    CityFantasyFX.addTexel(&fireflies, point, 10)
                } else {
                    CityFantasyFX.addTexel(&pollen, point, u < 0.52 ? 6 : 4)
                }
            }
            CityFantasyFX.fill(&ctx, pollen, 0xFFDC9B, (0.68 - 0.24 * night) * transition.bloom)
            CityFantasyFX.fill(&ctx, fireflies, 0xD9F49C, (0.52 + 0.42 * night) * transition.bloom)
        }
    }
}
