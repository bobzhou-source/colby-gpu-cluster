import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

final class BuildingEffectsTests: XCTestCase {
    private func accretionHost(_ seed: Int) -> (Pavilion.Design, BuildingSpec, Pavilion.RoofLayout) {
        let node = ClusterNode(name: "accretion-\(seed)", gres: [], state: "allocated", status: .busy, stateLabel: "Allocated", jobs: [])
        let building = BuildingSpec(ox: 1, oy: 2, bw: 7, bd: 6, h: 8, crackSeed: false, facade: RGB(r: 198, g: 175, b: 147))
        let plot = CityPlot(node: node, gpuIndex: 0, gpuCount: 1, x: 9, y: 12, w: 12, d: 12, mode: .lit, buildings: [building], hasCrane: false)
        let design = Pavilion.Design(plot: plot, building: building, slot: 0)
        let layout = Pavilion.roofLayout(design: design, building: building, activity: .init(state: .allocated, heat: 4, owner: false),
                                         era: .thriving, telemetry: true)
        return (design, building, layout)
    }

    private func containsAccretion(_ a: Voxels.Block, in b: Voxels.Block, paint: Bool = true) -> Bool {
        a.x >= b.x && a.y >= b.y && a.z >= b.z &&
        a.x + a.w <= b.x + b.w && a.y + a.d <= b.y + b.d && a.z + a.h <= b.z + b.h &&
        (!paint || (a.color == b.color && a.material == b.material && a.glow == b.glow && a.group == b.group))
    }

    func testAccretionNestsAcrossTwoHundredSeededWordPairs() {
        for seed in 0..<200 {
            let (design, building, layout) = accretionHost(seed % 16)
            let sockets = AccretionSockets.make(design: design, building: building, base: layout)
            var random = SplitMix64(state: UInt64(seed))
            let metadata = ((random.next() % 3) << 52) | ((random.next() % 4) << 54)
            let aPips = random.next() % 9, bPips = aPips + random.next() % (9 - aPips)
            var a = metadata | (aPips << 48), b = metadata | (bPips << 48)
            for i in AccretionWord.order.indices {
                let g = random.next() % 16, up = g + random.next() % (16 - g)
                a |= g << (4 * i)
                b |= up << (4 * i)
            }
            let lo = AccretionWord(rawValue: a), hi = AccretionWord(rawValue: b)
            XCTAssertTrue(lo.isNested(in: hi))
            let salt = UInt64(design.seed) ^ UInt64(seed)
            var lower: VoxelKit = [], upper: VoxelKit = []
            Accretion.visit(sockets, word: lo, seed: salt) { lower.append($0) }
            Accretion.visit(sockets, word: hi, seed: salt) { upper.append($0) }
            guard lower.allSatisfy({ block in upper.contains { containsAccretion(block, in: $0) } }) else {
                return XCTFail("Existing geometry moved or changed paint at seed \(seed), words \(a) → \(b)")
            }
        }
    }

    func testAccretionReservesRoofPadsWithoutMovingBaseHardware() {
        let activity = Pavilion.Activity(state: .allocated, heat: 4, owner: false)
        var padCount = 0
        for seed in 0..<16 {
            let (design, building, base) = accretionHost(seed)
            let sockets = AccretionSockets.make(design: design, building: building, base: base)
            let word = AccretionWord(rawValue: 0xFFFF_FFFF_FFFF)
            _ = Pavilion.stack(design: design, building: building, activity: activity, height: design.height, complete: true,
                               era: .thriving, layout: base, layer: .fittings, accretion: word, accretionSockets: sockets)
            let replay = Pavilion.roofLayout(design: design, building: building, activity: activity, era: .thriving, telemetry: true)
            XCTAssertEqual(base.mounts.map(\.kind), replay.mounts.map(\.kind))
            XCTAssertEqual(base.mounts.map(\.point), replay.mounts.map(\.point))
            XCTAssertEqual(base.mounts.map(\.footprint), replay.mounts.map(\.footprint))
            var occupied = base.mounts.map(\.footprint)
            for socket in sockets.byAxis.joined() where socket.layer == .roof {
                padCount += 1
                let pad = CGRect(x: socket.point.x - 13, y: socket.point.y - 13, width: 26, height: 26)
                XCTAssertFalse(occupied.contains { $0.intersects(pad) })
                occupied.append(pad)
            }
        }
        XCTAssertGreaterThan(padCount, 16, "Exercise reserved as well as rejected roof sites")
    }

    func testAccretionFittingsDigestIsRepeatableAndShellIsUnaffected() {
        let (design, building, layout) = accretionHost(3)
        let word = AccretionWord(rawValue: 0x68_FFFF_FFFF_FFFF)
        func digest(_ word: AccretionWord) -> UInt64 {
            let sockets = AccretionSockets.make(design: design, building: building, base: layout)
            var result: UInt64 = 0
            Accretion.visit(sockets, word: word, seed: UInt64(design.seed)) { p in
                for part in [p.x, p.y, p.z, p.w, p.d, p.h, Int(p.color), Int(p.material.rawValue), Int(p.glow), Int(p.group)] {
                    result = SplitMix64.mix(result ^ UInt64(truncatingIfNeeded: part))
                }
            }
            return result
        }
        XCTAssertNotEqual(digest(word), digest(.zero))
        XCTAssertEqual(digest(word), digest(word))
        let activity = Pavilion.Activity(state: .allocated, heat: 4, owner: false)
        func shell(_ word: AccretionWord) -> CityVoxelBuffer {
            Pavilion.stack(design: design, building: building, activity: activity, height: design.height, complete: true,
                           era: .thriving, layout: layout, layer: .shell, accretion: word).rasterize(stride: 4)
        }
        let clean = shell(.zero), busy = shell(word)
        XCTAssertEqual(clean.width, busy.width)
        XCTAssertEqual(clean.height, busy.height)
        XCTAssertEqual(clean.pixels.map(\.color), busy.pixels.map(\.color))
        XCTAssertEqual(clean.pixels.map(\.z), busy.pixels.map(\.z))
    }

    func testAccretionWallFittingsAreProudAndApproachRemainsFlat() {
        let word = AccretionWord(rawValue: 0x68_FFFF_FFFF_FFFF)
        var walls = 0, flat = 0
        for seed in 0..<16 {
            let (design, building, layout) = accretionHost(seed)
            let sockets = AccretionSockets.make(design: design, building: building, base: layout)
            for axis in AccretionWord.order {
                for socket in sockets.byAxis[axis.rawValue] where socket.layer == .facade || socket.layer == .parapet || socket.flat {
                    let side = socket.face == 1
                    Accretion.kit(axis, socket, stage: 14, word: word, seed: UInt64(design.seed)) { b in
                        if socket.flat {
                            flat += 1
                            XCTAssertEqual(b.z, socket.point.z)
                            XCTAssertEqual(b.h, 1)
                        } else {
                            walls += 1
                            XCTAssertGreaterThanOrEqual(side ? b.x - socket.point.x : b.y - socket.point.y, 2)
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(walls, 0)
        XCTAssertGreaterThan(flat, 0)
    }

    func testAccretionPacksTelemetryAndSelectsOneNextAxisWithoutCappingSpill() {
        var axes = DurationBank.zero
        axes[.burn].seed(LadderKit(.burn).tau * expm1(1.625))
        axes[.eval].seed(LadderKit(.eval).tau * expm1(0.875))
        let word = AccretionWord(axes: axes, pips: 8, verdict: 2, mixVault: 0.75)
        let (next, fade) = word.next(axes: axes)
        XCTAssertEqual(word.rawValue, 0xA8_1000_0000_0030)
        XCTAssertEqual(next.rawValue, word.rawValue + (1 << 44))
        XCTAssertEqual(fade, 0.75, accuracy: 1e-12)
        XCTAssertTrue(word.isNested(in: next))
        let ladder = LadderKit(.burn)
        axes[.burn].seed(ladder.tau * expm1(8.1))
        let packed = AccretionWord(axes: axes), before = ladder.radius(axes[.burn])
        axes[.burn].seed(ladder.tau * expm1(20.1))
        XCTAssertEqual(packed.bucket(.burn), 15)
        XCTAssertEqual(AccretionWord(axes: axes), packed)
        XCTAssertGreaterThan(ladder.radius(axes[.burn]), before)
        XCTAssertEqual(packed.next(axes: axes).0.bucket(.burn), 15)
    }

    func testBurnExhaustAndRoofFluesOutgrowPackedWord() {
        let word = AccretionWord(rawValue: 15 << 4)
        var inspected = 0
        for seed in 0..<16 {
            let (design, building, layout) = accretionHost(seed)
            let sockets = AccretionSockets.make(design: design, building: building, base: layout)
            func outlets(_ depth: Double) -> [Texel] {
                var result: [Texel] = []
                Accretion.visitBurnStacks(sockets, word: word, burnOverflow: BurnoutFittings.overflow(depth: depth)) { result.append($0) }
                return result
            }
            let earlier = outlets(8.1), later = outlets(20.1)
            for mouth in earlier {
                XCTAssertTrue(later.contains { $0.x == mouth.x && $0.y == mouth.y && $0.z > mouth.z })
                inspected += 1
            }
        }
        XCTAssertGreaterThan(inspected, 0)
        let strengths = [48.0, 168, 720].map { BurnoutFittings.exhaust(depth: log1p($0)) }
        XCTAssertLessThan(strengths[0], strengths[1])
        XCTAssertLessThan(strengths[1], strengths[2])
    }

    func testBurnoutFittingsGrowFromBeaconThroughClosedPerimeterAndNet() {
        let (design, building, _) = accretionHost(3)
        let roof = design.top(building: building)
        func blocks(_ bucket: Int) -> VoxelKit {
            var result: VoxelKit = []
            BurnoutFittings.visit(design, building: building, bucket: bucket) { result.append($0) }
            return result
        }
        XCTAssertTrue(blocks(0).isEmpty)
        let beacon = blocks(1)
        XCTAssertEqual(beacon.filter { $0.glow > 0 }.map(\.color), [0xFFB020])
        XCTAssertEqual(blocks(7).filter { $0.glow > 0 }.map(\.color), [0xFF3B30])
        let ring = blocks(6), sooty = blocks(8)
        for b in beacon { XCTAssertTrue(ring.contains { containsAccretion(b, in: $0, paint: false) }) }
        for b in ring { XCTAssertTrue(sooty.contains { containsAccretion(b, in: $0, paint: false) }) }
        let fence = ring.filter { $0.color == 0xF2F2EE || $0.color == 0xF2C94C || ($0.color == 0x5A6068 && $0.h == 32) }
        func covers(_ x: Int, _ y: Int) -> Bool { fence.contains { x >= $0.x && x < $0.x + $0.w && y >= $0.y && y < $0.y + $0.d } }
        for x in (roof.x + 4)...(roof.maxX - 4) { XCTAssertTrue(covers(x, roof.y + 4)) }
        for y in (roof.y + 4)...(roof.maxY - 4) { XCTAssertTrue(covers(roof.x + 4, y)) }
        XCTAssertTrue(ring.contains { $0.color == 0x3F4A52 && $0.x + $0.w > roof.maxX })
        XCTAssertFalse(ring.contains { $0.material == .stone })
        XCTAssertTrue(sooty.contains { $0.material == .stone })
    }

    @MainActor func testCollapsedPavilionMasonryLeavesWalkInEntranceAndInterior() throws {
        let city = CityDioramaFixture.scape
        let plot = try XCTUnwrap(city.plots.first { !$0.isCivic && ($0.buildings.first?.bw ?? 0) > 2 })
        let pavilion = try XCTUnwrap(plot.buildings.first), bounds = pavilion.footprint(at: plot.footprint.origin)
        let shell = CityVoxelBuildings.plan(for: plot, building: pavilion, slot: 0, stage: 0, condition: .init(collapsed: [0]), era: .idle, host: false)
        guard case let .shell(.collapsed, top) = shell.form else { return XCTFail("Zero integrity must leave an open shell") }
        XCTAssertEqual(shell.solids.count, 5)
        let left = shell.solids[3], right = shell.solids[4], doorway = (left.maxX + right.minX) / 2
        XCTAssertEqual(right.minX - left.maxX, 1.2, accuracy: 0.001)
        for y in [bounds.maxY + 0.3, bounds.maxY - 0.18, bounds.midY] {
            let x = y == bounds.midY ? bounds.midX : doorway
            XCTAssertFalse(shell.solids.contains { $0.footprint.insetBy(dx: -0.3, dy: -0.3).contains(CGPoint(x: x, y: y)) })
        }
        for wall in shell.solids {
            let drawn = CityVoxelRuins.wall(wall, cold: false).worldBox(at: .init(x: wall.minX, y: wall.minY), z: wall.minZ)
            XCTAssertEqual(drawn.maxX, wall.maxX, accuracy: 0.015)
            XCTAssertEqual(drawn.maxY, wall.maxY, accuracy: 0.015)
            XCTAssertEqual(drawn.maxZ, wall.minZ + CityScale.world(top), accuracy: 0.015)
        }
        let crater = CityVoxelBuildings.plan(for: plot, building: pavilion, slot: 0, stage: 0,
            condition: .init(court: bounds), era: .idle, host: false)
        XCTAssertEqual(crater.form, .rubble)
        XCTAssertTrue(crater.solids.isEmpty)
    }

    @MainActor func testCivicMassesUseLiveDeckAndCutHeight() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby, date: epoch))
        let plot = try XCTUnwrap(city.plots.first { $0.isCivic && $0.civicArchetype == .workshop })
        let deck = LandingSite(plot: plot).pose(powered: true)
        let intact = CityVoxelCivic.plan(for: plot, condition: .init(deckZ: deck.deckZ))
        XCTAssertEqual(intact.solids.count, plot.civicArchetype.halls.count + 1)
        let raised = CityVoxelCivic.plan(for: plot, condition: .init(deckZ: deck.deckZ + 3))
        for (a, b) in zip(raised.solids, intact.solids) {
            XCTAssertEqual(a.footprint, b.footprint)
            XCTAssertEqual(a.minZ - b.minZ, 3, accuracy: 0.001)
            XCTAssertEqual(a.maxZ - b.maxZ, 3, accuracy: 0.001)
        }
        let foundations = CityVoxelCivic.plan(for: plot, condition: .init(progress: 2, deckZ: deck.deckZ))
        XCTAssertEqual(foundations.solids.count, intact.solids.count)
        XCTAssertLessThan(foundations.physicalBounds.maxZ, intact.physicalBounds.maxZ)
        XCTAssertEqual(foundations.physicalBounds.maxZ - deck.deckZ, plot.civicArchetype.maxHeight / 4, accuracy: 0.02)
        let crashed = LandingSite(plot: plot).pose(powered: false)
        let ruin = CityVoxelCivic.plan(for: plot, condition: .init(deckZ: crashed.deckZ, crashed: true))
        XCTAssertEqual(ruin.solids.count, intact.solids.count * 5)
        XCTAssertTrue(ruin.solids.allSatisfy { $0.minZ == crashed.deckZ })
        XCTAssertFalse(ruin.solids.contains { $0.footprint.contains(ruin.masses[0].footprint.cityCenter) })
    }

    private static let bastionCPU = CPUHardware(vendor: "AuthenticAMD", model: "AMD EPYC 9554", classLabel: "EPYC",
                                                microarchitecture: "Zen 4", physicalCores: 64, isa: [])
    private static let pierCPU = CPUHardware(vendor: "GenuineIntel", model: "Intel Xeon Gold 6526Y", classLabel: "Xeon",
                                             microarchitecture: "Emerald Rapids", physicalCores: 24, isa: [])
    private static let mesaCPU = CPUHardware(vendor: "GenuineIntel", model: "Intel Xeon E5-2680 v4", classLabel: "Xeon",
                                             microarchitecture: "Broadwell", physicalCores: 28, isa: [])

    /// One floating CPU site. 64 scheduler cores keep the archetype at `.workshop`
    /// whatever the probed hardware says, so only the landform changes.
    private func civicNode(_ hardware: CPUHardware?, memoryMB: Int = 131_072) -> ClusterNode {
        var node = ClusterNode(name: "c1", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                               cpu: .init(total: 64, allocated: 32), memoryMB: .init(total: memoryMB, allocated: 0), kind: .cpu)
        node.cpuHardware = hardware
        return node
    }

    @MainActor private func civicFrame(_ node: ClusterNode, world: CityWorldSimulation, at date: Date) throws
        -> (scape: CityScape, paths: CitySceneStaticPaths, plot: CityPlot, frame: CityFrameState) {
        let scape = CityScape.build(snapshot: ClusterSnapshot(generatedAt: date, nodes: [], pending: [], cpuNodes: [node]))
        let paths = CitySceneStaticPaths(scape: scape)
        let plot = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: true)
        return (scape, paths, plot, frame)
    }

    private func assertCivicPlan(_ plan: BuildingPlan, matches plot: CityPlot, _ message: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let landform: CivicLandform.Identity = plot.civicLandform.identity
        let expected = BuildingPlan.CivicTopology(archetype: plot.civicArchetype, landform: landform)
        let parts: [BuildingPlan.CivicPart] = plot.civicArchetype.halls.indices.map { .hall($0) }
            + [.silo] + landform.groups.map { .landmark($0) }
        XCTAssertTrue(plan.matches(civicPlot: plot), message, file: file, line: line)
        XCTAssertEqual(plan.civicTopology, expected, message, file: file, line: line)
        XCTAssertEqual(plan.masses.count, plot.civicArchetype.halls.count + 1 + landform.groups.count, message, file: file, line: line)
        XCTAssertEqual(plan.masses.map(\.civicPart), parts.map(Optional.some), message, file: file, line: line)
    }

    private func hasCivicPaint(_ image: CGImage, pixels: Data) -> Bool {
        // CityInk.image produces little-endian premultiplied-first (BGRA).
        for row in 0..<image.height {
            let start = row * image.bytesPerRow
            if stride(from: start + 3, to: start + image.width * 4, by: 4).contains(where: { pixels[$0] != 0 }) {
                return true
            }
        }
        return false
    }

    @MainActor private func drawCivicMasses(_ renderer: CityRenderer, _ plot: CityPlot, shadow: Bool, look: BuildingPlan.Look,
                                            _ masses: [(offset: Int, element: BuildingPlan.Mass)]) throws -> CGImage {
        let size = CGSize(width: 440, height: 400), sample = CityPalette.sample(t: 0.5)
        let center = IsoProjection.project(plot.w / 2, plot.d / 2)
        return try XCTUnwrap(CityInk.image(size: size, scale: 1) { context in
            // The island pass draws civic masses in plot-local projected space.
            var local = context
            local.translateBy(x: size.width / 2 - center.x, y: size.height / 2 - center.y)
            for (index, mass) in masses {
                renderer.drawVoxelCivicMass(&local, plot, sample, shadow: shadow, index: index, mass: mass, look: look)
            }
        })
    }

    @MainActor func testCivicPlanRebuildsWhenLandformGroupsShrink() throws {
        let world = CityWorldSimulation()
        var node = civicNode(Self.bastionCPU, memoryMB: 360_000)
        let bastion = try civicFrame(node, world: world, at: epoch)
        XCTAssertEqual(bastion.plot.civicLandform.kind, .bastion)
        XCTAssertEqual(bastion.plot.civicLandform.groups.map(\.role), [.landmark, .reservoir, .units])
        let id = BuildingID(plotID: bastion.plot.id, slot: 0)
        assertCivicPlan(try XCTUnwrap(bastion.frame.buildingPlans[id]), matches: bastion.plot, "AMD bastion plan")

        // The probe drops out: same node, same cores, same archetype, no landmark groups.
        node.cpuHardware = nil
        let survey = try civicFrame(node, world: world, at: epoch + 1)
        XCTAssertEqual(survey.plot.id, bastion.plot.id)
        XCTAssertEqual(survey.plot.civicArchetype, bastion.plot.civicArchetype)
        XCTAssertEqual(survey.plot.civicLandform.kind, .survey)
        XCTAssertTrue(survey.plot.civicLandform.groups.isEmpty)
        let surveyed = try XCTUnwrap(survey.frame.buildingPlans[id])
        assertCivicPlan(surveyed, matches: survey.plot, "Lost probe must replace the bastion plan in the same frame")
        XCTAssertFalse(surveyed.matches(civicPlot: bastion.plot))

        // Emerald Rapids under 32 physical cores is a pier; no RAM means no reservoir.
        let pierWorld = CityWorldSimulation()
        var pierNode = civicNode(Self.pierCPU)
        let pier = try civicFrame(pierNode, world: pierWorld, at: epoch)
        XCTAssertEqual(pier.plot.civicLandform.kind, .pier)
        XCTAssertEqual(pier.plot.civicLandform.groups.map(\.role), [.landmark, .reservoir])
        let pierID = BuildingID(plotID: pier.plot.id, slot: 0)
        assertCivicPlan(try XCTUnwrap(pier.frame.buildingPlans[pierID]), matches: pier.plot, "Intel pier plan")

        pierNode.memoryMB = .init(total: 0, allocated: 0)
        let drained = try civicFrame(pierNode, world: pierWorld, at: epoch + 1)
        XCTAssertEqual(drained.plot.id, pier.plot.id)
        XCTAssertEqual(drained.plot.civicArchetype, pier.plot.civicArchetype)
        XCTAssertEqual(drained.plot.civicLandform.kind, .pier)
        XCTAssertFalse(drained.plot.civicLandform.groups.contains { $0.role == .reservoir })
        let reservoirless = try XCTUnwrap(drained.frame.buildingPlans[pierID])
        assertCivicPlan(reservoirless, matches: drained.plot, "Lost RAM banks must drop the reservoir mass in the same frame")
        XCTAssertFalse(reservoirless.matches(civicPlot: pier.plot))
    }

    @MainActor func testCivicRendererHandlesStalePlanWithFewerLandformGroupsWithoutTrapping() throws {
        // The world built the plan from the bastion snapshot...
        var node = civicNode(Self.bastionCPU, memoryMB: 360_000)
        let bastion = try civicFrame(node, world: CityWorldSimulation(), at: epoch)
        let id = BuildingID(plotID: bastion.plot.id, slot: 0)
        let stale = try XCTUnwrap(bastion.frame.buildingPlans[id])
        let halls = bastion.plot.civicArchetype.halls.count
        XCTAssertEqual(stale.masses.count, halls + 1 + 3)
        // ...while the published scape already carries the unprobed node under the same plot ID.
        node.cpuHardware = nil
        let survey = try civicFrame(node, world: CityWorldSimulation(), at: epoch)
        let plot = survey.plot
        XCTAssertEqual(plot.id, bastion.plot.id)
        XCTAssertEqual(plot.civicLandform.kind, .survey)
        XCTAssertTrue(plot.civicLandform.groups.isEmpty)
        XCTAssertTrue(stale.matches(civicPlot: bastion.plot))
        XCTAssertFalse(stale.matches(civicPlot: plot))

        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0.5), frame: survey.frame, time: 0, flash: 0, cameraScale: 1, interacting: false)
        var renderer = CityRenderer(scape: survey.scape, staticPaths: survey.paths, reduceMotion: true).configured(survey.frame, field)
        let installed = try XCTUnwrap(renderer.civicPlan(for: plot))
        assertCivicPlan(installed, matches: plot, "Consistent installed plan")
        renderer.buildingPlans[id] = stale

        let fresh = try XCTUnwrap(renderer.civicPlan(for: plot))
        assertCivicPlan(fresh, matches: plot, "Renderer must not pair a three-group plan with a zero-group plot")
        XCTAssertEqual(fresh.masses.count, halls + 1)

        let hall = try XCTUnwrap(fresh.masses.first)
        let orphan = BuildingPlan.Mass(form: .intact(40), footprint: hall.footprint, solids: hall.solids, civicPart: nil)
        for shadow in [true, false] {
            for plan in [fresh, stale] {
                let image = try drawCivicMasses(renderer, plot, shadow: shadow, look: plan.look, Array(plan.masses.enumerated()))
                if !shadow {
                    let pixels = try XCTUnwrap(image.dataProvider?.data) as Data
                    XCTAssertTrue(hasCivicPaint(image, pixels: pixels), "The halls and silo must still paint")
                }
            }
            let image = try drawCivicMasses(renderer, plot, shadow: shadow, look: fresh.look, [(halls + 5, orphan)])
            let pixels = try XCTUnwrap(image.dataProvider?.data) as Data
            XCTAssertFalse(hasCivicPaint(image, pixels: pixels), "An untagged, out-of-range mass must not paint")
        }

        // Missing is not stale: a live frame with no plan still suppresses the building.
        renderer.buildingPlans[id] = nil
        XCTAssertNil(renderer.civicPlan(for: plot))
    }

    @MainActor func testCivicLandmarkClampsExcessiveHeatWithoutOverflow() throws {
        let mesa = try civicFrame(civicNode(Self.mesaCPU), world: CityWorldSimulation(), at: epoch)
        let plot = mesa.plot
        XCTAssertEqual(plot.civicLandform.kind, .mesa)
        let group = try XCTUnwrap(plot.civicLandform.groups.first { $0.role == .landmark })
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0.5), frame: mesa.frame, time: 0, flash: 0, cameraScale: 1, interacting: false)
        var renderer = CityRenderer(scape: mesa.scape, staticPaths: mesa.paths, reduceMotion: true).configured(mesa.frame, field)
        let pose = try XCTUnwrap(mesa.frame.sitePoses[plot.id]), plan = try XCTUnwrap(renderer.civicPlan(for: plot))
        let landmark = try XCTUnwrap(plan.masses.enumerated().first { $0.element.civicPart == .landmark(group) })

        func paint(theta: CGFloat) throws -> Data {
            renderer.sitePoses[plot.id] = SitePose(site: pose.site, deckZ: pose.deckZ, h: pose.h, theta: theta, wreck: pose.wreck, tilt: pose.tilt)
            let image = try drawCivicMasses(renderer, plot, shadow: false, look: plan.look, [landmark])
            let pixels = try XCTUnwrap(image.dataProvider?.data) as Data
            XCTAssertTrue(hasCivicPaint(image, pixels: pixels), "The mesa landmark must paint at heat \(theta)")
            return pixels
        }

        // Before clamping, 2.5 rounds to heat bucket 8, whose glass emission overflows a byte.
        let excessive = try paint(theta: 2.5)
        XCTAssertTrue(excessive == (try paint(theta: 1)), "Excess heat must saturate at the hottest normal landmark appearance")
    }

    func testLowLiftIslandCrystalsDoNotExtendBelowBedrock() {
        let thickness = CityVoxelProps.settledIslandDepth + 0.04
        let rock = CityVoxelProps.islandRockHeight(thickness)
        let node = ClusterNode(name: "unprobed", gres: [], state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [], kind: .cpu)
        let form = CivicLandform(node, 22, 18)
        for waterfall in [false, true] {
            let model = CityVoxelProps.floatingIsland(width: 264, depth: 216, variant: 3, waterfall: waterfall,
                                                      era: .campus, crystalCount: 7, rockHeight: rock,
                                                      landform: form, fill: 0, heat: 0, water: -9)
            let box = model.worldBox(at: .zero, scale: CityScale.islandScale)
            XCTAssertGreaterThanOrEqual(box.minZ, -thickness)
        }
    }

    @MainActor func testCivicCraterRazesCourtAndFireUsesDeckHeight() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby, date: epoch))
        let plot = try XCTUnwrap(city.plots.first { $0.isCivic && $0.civicArchetype == .courtyard })
        let deck = LandingSite(plot: plot).pose(powered: true), center = plot.footprint.cityCenter
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: deck])
        let radius = min(plot.w, plot.d) * 0.48
        func inside(_ tree: Tree) -> Bool { CGPoint(x: tree.x, y: tree.y).cityDistance(center) <= radius }
        XCTAssertTrue(plot.trees.contains(where: inside))
        state.impact(center, plot: plot.id, handoff: false, radius: radius)
        state.stepField()
        let world = state.snapshot(), court = CityRenderer.civicCourt(plot: plot, snapshot: world)
        XCTAssertFalse(court.trees.contains(where: inside))
        XCTAssertTrue(try XCTUnwrap(court.fountain).key.hasPrefix("civic.fountain.broken"))
        let fire = try XCTUnwrap(world.fires.first { $0.plotID == plot.id })
        XCTAssertEqual(fire.z, deck.deckZ)
        XCTAssertEqual(world.anchor(fire.cell).z, deck.deckZ)
    }

    @MainActor func testWaterBomberCrossesCanyonAndSavesFuelOnAnIsland() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby, date: epoch))
        let plot = try XCTUnwrap(city.plots.first(where: \.isCivic)), deck = LandingSite(plot: plot).pose(powered: true)
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: deck])
        let cell = try XCTUnwrap(state.field.islandCells.first { state.field.plot[$0] == state.field.ordinal[plot.id] && state.field.fuel[$0] > 0 })
        state.ignite(cell)
        state.advance(to: epoch)
        let pad = try XCTUnwrap(state.field.routes).pads[0]
        var airborne = false, launch: Int32?, hit = false, returning = false
        for tick in 1...160 {
            state.advance(to: epoch + Double(tick) * WorldClock.dt)
            let crew = try XCTUnwrap(state.crews.first { $0.id == "fireHeli" })
            XCTAssertNotNil(crew.air)
            XCTAssertFalse(state.crews.contains { $0.role == .fire && $0.air == nil && $0.plot == plot.id })
            if crew.phase == .rolling && crew.height(1) > 0 && crew.position(1).cityDistance(pad) > 3.1 { airborne = true }
            let src = -Int16(crew.slot + 1)
            for parcel in state.parcels where parcel.kind == .water && parcel.src == src && parcel.t0 == Int32(state.clock.step) {
                let aim = try XCTUnwrap(parcel.aim), destination = state.anchors[crew.target]?.cityFoot ?? state.field.center(crew.target)
                XCTAssertLessThanOrEqual(crew.position(1).cityDistance(destination), 0.30)
                XCTAssertLessThanOrEqual(CGPoint(city: parcel.position(Double(parcel.land))).cityDistance(CGPoint(city: aim)), 1)
                XCTAssertEqual(state.field.plot[Int(parcel.cell)], state.field.ordinal[plot.id])
                XCTAssertEqual(crew.height(1), deck.deckZ + 12, accuracy: 0.001)
            }
            if launch == nil, let first = state.parcels.first(where: { $0.kind == .water && $0.src == src }) {
                launch = first.t0; XCTAssertEqual(first.land - first.t0, 4)
                XCTAssertGreaterThan(crew.height(0), deck.deckZ + plot.civicArchetype.maxHeight)
                XCTAssertEqual(state.field.water[cell], 0)
            }
            if let launch, state.landed.contains(where: { $0.kind == .water && $0.src == src && $0.cell == Int32(cell) }),
               state.field.water[cell] > 0, state.field.fire[cell] == 0, state.field.fuel[cell] > 0 {
                XCTAssertGreaterThanOrEqual(tick - Int(launch), 4)
                hit = true
            }
            if crew.phase == .returning { returning = true }
            if returning && crew.phase == .idle {
                XCTAssertEqual(crew.position(1).cityDistance(pad), 0, accuracy: 0.001)
                XCTAssertEqual(crew.height(1), 0, accuracy: 0.001)
                XCTAssertTrue(airborne && hit)
                return
            }
        }
        XCTFail("Water bomber did not recover to its helipad")
    }

    @MainActor func testIslandSquadDescendsDecontaminatesAndExtractsDeterministically() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby, date: epoch))
        let plot = try XCTUnwrap(city.plots.first(where: \.isCivic)), deck = LandingSite(plot: plot).pose(powered: true)
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)), seed: 127)
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: deck])
        let first = try XCTUnwrap(state.field.islandCells.first {
            state.field.plot[$0] == state.field.ordinal[plot.id] && state.field.flags[$0] & WorldField.walkable != 0
        })
        state.field.infection[first] = 255
        state.advance(to: epoch)
        let ordinal = try XCTUnwrap(state.field.ordinal[plot.id])
        var replay = state, descending = false, deployed = false, ascending = false, reduced = false, swept = false
        var fired = false, previous = 0, squadIDs: [UInt32] = []
        for tick in 1...320 {
            let date = epoch + Double(tick) * WorldClock.dt
            state.advance(to: date)
            if tick.isMultiple(of: 8) {
                replay.advance(to: date)
                XCTAssertEqual(replay.field.infection, state.field.infection)
                XCTAssertEqual(replay.crews.map { $0.position(1) }, state.crews.map { $0.position(1) })
                XCTAssertEqual(replay.crews.map { $0.height(1) }, state.crews.map { $0.height(1) })
                XCTAssertEqual(replay.motion.bodies.map(\.id), state.motion.bodies.map(\.id))
                XCTAssertEqual(replay.motion.bodies.map(\.p), state.motion.bodies.map(\.p))
                XCTAssertEqual(replay.motion.bodies.map(\.hp), state.motion.bodies.map(\.hp))
            }
            let snap = state.snapshot(), crew = try XCTUnwrap(snap.crews.first { $0.id == "milHeli" })
            let air = try XCTUnwrap(crew.air)
            let figures = CityAgentSystem.figures(world: snap, alpha: 0.5).filter { $0.plotID == plot.id && $0.duty == .military }
            let squad = snap.motion.bodies.filter { $0.slot == crew.slot }.sorted { $0.member < $1.member }
            let infected = snap.field.islandCells.count { snap.field.plot[$0] == ordinal && snap.field.infection[$0] > 0 }
            if crew.phase == .working, !squad.isEmpty {
                if !deployed {
                    XCTAssertEqual(squad.map(\.kind), [.rifle, .rifle, .rifle, .heavy, .hazmat])
                    XCTAssertEqual(squad.map(\.id), squadIDs, "The soldiers who rappelled must be the ones on deck")
                    XCTAssertTrue(squad.allSatisfy { !$0.winching })
                    XCTAssertEqual(figures.count, squad.count)
                    XCTAssertGreaterThan(crew.height(0), deck.deckZ + plot.civicArchetype.maxHeight)
                }
                deployed = true
                fired = fired || snap.motion.events.contains { e in
                    (e.kind == .rifle || e.kind == .blast) && squad.contains { $0.id == e.body }
                }
                reduced = reduced || infected > 0 && infected < previous
            } else if let a = figures.first, a.z > deck.deckZ && a.z < crew.height(1) {
                if air.extracting {
                    XCTAssertEqual(squad.map(\.id), squadIDs)
                    XCTAssertEqual(Set(figures.map(\.id)), Set(squadIDs.map { "combat-\($0)" }))
                    ascending = true
                } else {
                    XCTAssertEqual(crew.phase, .onScene)
                    XCTAssertEqual(squad.count, 5)
                    XCTAssertTrue(squad.allSatisfy(\.winching))
                    XCTAssertEqual(Set(figures.map(\.id)), Set(squad.map { "combat-\($0.id)" }))
                    if !descending { squadIDs = squad.map(\.id) }
                    XCTAssertEqual(squad.map(\.id), squadIDs)
                    descending = true
                }
            }
            if snap.phase(plot.id) == .sweeping {
                XCTAssertEqual(snap.motion.alive(ordinal), 0)
                swept = true
            }
            previous = infected
            if ascending && crew.phase == .idle {
                XCTAssertTrue(descending && deployed && reduced && fired && swept)
                XCTAssertEqual(infected, 0)
                XCTAssertTrue(figures.isEmpty)
                let pad = try XCTUnwrap(state.field.routes).pads[1]
                XCTAssertEqual(crew.position(1).cityDistance(pad), 0, accuracy: 0.001)
                XCTAssertEqual(crew.height(1), 0, accuracy: 0.001)
                return
            }
        }
        XCTFail("Island squad failed to complete the full sortie")
    }

    @MainActor func testMovingDeckCarriesRestingAndWalkingContactsBetweenTicks() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby, date: epoch))
        let plot = try XCTUnwrap(city.plots.first(where: \.isCivic))
        let site = LandingSite(plot: plot), high = site.pose(powered: true)
        let low = SitePose(site: site, deckZ: site.restingDeckZ, h: 0, theta: 0, wreck: 0, tilt: .zero)
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: high])
        state.advance(to: epoch)
        let o = try XCTUnwrap(state.field.ordinal[plot.id]), r = plot.footprint
        let foot = SIMD3(Float(r.midX), Float(r.maxY - 2), Float(high.deckZ))
        state.motion.spawn(.zombie, o, foot)
        state.motion.bodies[0].surface = .dead
        state.motion.bodies[0].hp = 0
        state.motion.spawn(.fireman, o, foot + SIMD3(2, 0, 0))
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: low])
        var previous = high.deckZ
        for tick in 1...12 {
            state.advance(to: epoch + (Double(tick) + 0.5) * WorldClock.dt)
            let snap = state.snapshot(), pose = try XCTUnwrap(snap.livePoses([plot.id: low], sites: [:])[plot.id])
            XCTAssertEqual(pose.burn, 0)
            XCTAssertEqual(pose.drown, 0)
            let current = state.field.plotZ[Int(o)]
            XCTAssertEqual(pose.deckZ, (previous + current) * 0.5, accuracy: 1e-5)
            let riders = CityAgentSystem.figures(world: snap, alpha: snap.alpha).filter { $0.plotID == plot.id }
            XCTAssertTrue(riders.contains { $0.remains != nil })
            XCTAssertTrue(riders.contains { $0.duty == .fire })
            for rider in riders {
                let expected = pose.deckZ + CGFloat(pose.tilt.x) * (rider.x - r.midX) + CGFloat(pose.tilt.y) * (rider.y - r.midY)
                XCTAssertEqual(rider.z, expected, accuracy: 1e-5)
            }
            previous = current
        }
        XCTAssertLessThan(previous, high.deckZ - 0.1)
    }

    @MainActor func testIslandEdgeFallRendersBallisticArcAndSplashesInCanyon() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby, date: epoch))
        let plot = try XCTUnwrap(city.plots.first(where: \.isCivic)), deck = LandingSite(plot: plot).pose(powered: true)
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: deck])
        let ord = try XCTUnwrap(state.field.ordinal[plot.id]), r = plot.footprint, water = Float(CanyonTerrain.waterZ)
        // The near rim opens onto a narrow channel, not twelve units of unobstructed ocean.
        let p = SIMD3(Float(r.midX), Float(r.maxY - 0.15), Float(deck.deckZ))
        XCTAssertEqual(state.motion.support(p, state.field).surface, .ground)
        XCTAssertEqual(state.motion.support(p + SIMD3(0, 0.16, 0), state.field).surface, .air)
        state.motion.spawn(.zombie, ord, p)
        let id = state.motion.bodies[0].id
        let responderPoint = p + SIMD3(3.5, 0, 0)
        state.motion.spawn(.fireman, ord, responderPoint)
        let responder = state.motion.bodies[1].id
        // Drive both bodies outward. The stronger crew shock stays aloft for more than one tick.
        state.motion.impulses.append(.init(o: p - SIMD3(0, 2.45, 0), dir: nil, radius: 3.5, force: 9, damage: 2))
        state.motion.impulses.append(.init(o: responderPoint - SIMD3(0, 0.55, 0), dir: nil, radius: 3.5, force: 12, damage: 2))
        state.advance(to: epoch)
        state.advance(to: epoch + WorldClock.dt)
        let body = try XCTUnwrap(state.motion.bodies.first)
        XCTAssertEqual(body.surface, .air)
        let crew = try XCTUnwrap(state.motion.bodies.first { $0.id == responder })
        XCTAssertEqual(crew.surface, .air)
        let landing = crew.arc(crew.launchV.z / 14)
        XCTAssertLessThanOrEqual(CGFloat(landing.y), r.maxY - 0.29)
        let actor = try XCTUnwrap(CityAgentSystem.figures(world: state.snapshot(), alpha: 0.5).first)
        let t = Float(WorldClock.dt) / 2
        XCTAssertEqual(Float(actor.z), body.launch.z + body.launchV.z * t - 14 * t * t, accuracy: 0.05)
        var splash: Locomotion.Event?
        for tick in 2...12 {
            state.advance(to: epoch + Double(tick) * WorldClock.dt)
            let crew = try XCTUnwrap(state.motion.bodies.first { $0.id == responder })
            XCTAssertNotEqual(crew.surface, .water)
            XCTAssertEqual(crew.hp, 1)
            if let event = state.motion.events.first(where: { $0.body == id && $0.kind == .splash }) { splash = event; break }
        }
        XCTAssertEqual(try XCTUnwrap(splash).to.z, water, accuracy: 0.01)
        XCTAssertEqual(state.motion.alive(ord), 0)
    }

    @MainActor func testStandDownEvacuatesTheRunnerSettlesTheDeadAndSinksDrownedBodies() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby, date: epoch))
        let plot = try XCTUnwrap(city.plots.first(where: \.isCivic)), r = plot.footprint
        var field = WorldField(scape: city, paths: .init(scape: city))
        let ord = try XCTUnwrap(field.ordinal[plot.id]), deck = Float(field.plotZ[Int(ord)])
        let p = SIMD3(Float(r.midX), Float(r.maxY - 1.65), deck)
        var combat = Locomotion()
        combat.spawn(.runner, ord, p)
        combat.spawn(.zombie, ord, p)
        combat.spawn(.zombie, ord, p)
        // A prone body has already settled. Launch a casualty that will touch
        // down on tick six (2 × 20 / 28 seconds) while the runner evacuates.
        combat.bodies[1].hp = 0; combat.bodies[1].v.z = 20
        combat.bodies[2].surface = .water; combat.bodies[2].p.z = Float(CanyonTerrain.waterZ)
        combat.standDown(ord)
        XCTAssertEqual(combat.bodies.map(\.id), [0, 1, 2])
        var crews: [Crew] = []
        for step in 1...8 {
            combat.orders(&field, crews: &crews, zones: [:], step: step, seed: 0)
            combat.step(&field, step: step)
            if step < 4 { XCTAssertTrue(combat.bodies.contains { $0.id == 2 && $0.surface == .water }) }
            if step < 6 {
                XCTAssertTrue(combat.bodies.contains { $0.id == 1 && $0.surface == .air && $0.p.z > deck })
                XCTAssertNil(combat.retirements[1])
            }
        }
        XCTAssertEqual(combat.bodies.map(\.id), [1], "Only the settled body stays in the unified table")
        XCTAssertEqual(combat.bodies.first?.surface, .dead)
        XCTAssertEqual(try XCTUnwrap(combat.bodies.first).p.z, deck, accuracy: 0.001)
        let exit = try XCTUnwrap(combat.retirements[0])
        XCTAssertEqual(exit.kind, .evacuate)
        XCTAssertGreaterThan(exit.from.y, p.y + 0.4)
        XCTAssertEqual(combat.remains.map(\.id), [1])
        XCTAssertEqual(combat.retirements[1]?.kind, .settle)
        XCTAssertEqual(combat.retirements[1]?.step, 6)
        XCTAssertEqual(combat.retirements[2]?.kind, .decay)
        XCTAssertEqual(combat.retirements[2]?.step, 4)
        let cell = try XCTUnwrap(field.index(CGPoint(city: p)))
        XCTAssertEqual(field.moss[cell], 0)
        XCTAssertEqual(field.blight[cell], 0)
    }

    func testStrikeDamagePersistsAcrossCycles() throws {
        let node = ClusterNode(name: "tower", gres: [], state: "allocated", status: .busy, stateLabel: "Allocated", jobs: [])
        let building = BuildingSpec(ox: 1, oy: 2, bw: 4, bd: 4, h: 8, crackSeed: false, facade: RGB(r: 198, g: 175, b: 147),
                                    tiers: [.init(f0: 0, f1: 1, inset: 0)])
        let plot = CityPlot(node: node, gpuIndex: 0, gpuCount: 1, x: 9, y: 12, w: 12, d: 9, mode: .lit, buildings: [building], hasCrane: false)
        let design = Pavilion.Design(plot: plot, building: building, slot: 0), id = BuildingID(plotID: plot.id, slot: 0)
        let origin = Pavilion.origin(plot: plot, building: building), hit = CGPoint(x: origin.x + 4, y: origin.y + 2)
        let pose = KaijuPose(x: hit.x + 12, y: hit.y, heading: -1, bob: 0, target: hit, strike: id, targetZ: 6.5)
        var activity = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: false)
        let plan = Pavilion.plan(for: plot, building: building, slot: 0, stage: 0, condition: .init(), era: .idle, host: false)
        var tower: CityRenderer.VoxelPavilion { .init(design: design, activity: activity, height: design.height, complete: true, plan: plan) }
        func render() -> CityVoxelBuffer { tower.stack(building: building).rasterize(stride: 2) }
        func depth(_ image: CityVoxelBuffer) -> Float {
            let point = IsoProjection.project(4, 2, pose.targetZ), scale = CityScale.groundTexelsPerWorldUnit / (2 * IsoProjection.s)
            let x = Int(image.anchor.x + (point.x - IsoProjection.ox) * scale)
            let y = Int(image.anchor.y + (point.y - IsoProjection.oy) * scale)
            return image.pixels[y * image.width + x].z * 2 }
        let healthy = render(), intact = tower.silhouetteKey(plotID: plot.id)
        let other = BuildingID(plotID: plot.id, slot: 1)
        var state = WorldState(field: .init(w: 20, h: 20))
        state.plots[plot.id] = .init(buildings: [.init(id: id), .init(id: other)])
        let start = Date(timeIntervalSinceReferenceDate: 0)
        state.advance(to: start)
        func beam(_ state: inout WorldState, _ date: Date) -> WorldInputs {
            state.latch(pose: pose, plots: [plot], showcase: nil, crater: nil)
            return .init()
        }
        state.advance(to: start + 3, inputs: beam)
        let first = state.snapshot()
        activity.breaches = try XCTUnwrap(first.building(other)).breaches
        XCTAssertEqual(tower.silhouetteKey(plotID: plot.id), intact)
        activity.breaches = try XCTUnwrap(first.building(id)).breaches
        XCTAssertEqual(activity.breaches.count, 1)
        let blasted = render(), silhouette = tower.silhouetteKey(plotID: plot.id)
        XCTAssertNotEqual(silhouette, intact)
        XCTAssertFalse(tower.separateFittings)
        XCTAssertLessThan(depth(blasted), depth(healthy) - 12, "The ray through the targeted facade must reach the recessed interior")
        XCTAssertTrue(blasted.pixels.contains { $0.z > 70 && $0.color == CityVoxelRuins.char && $0.material == .slate })
        XCTAssertTrue(blasted.pixels.contains { $0.z > 70 && $0.color == CityVoxelRuins.emberCore && $0.emission > 180 })
        state.advance(to: start + 12, inputs: beam)
        let damaged = try XCTUnwrap(state.snapshot().building(id))
        XCTAssertEqual(damaged.breaches.count, 2)
        XCTAssertEqual(damaged.integrity, 0.4, accuracy: 0.001)
        state.advance(to: start + 312)
        let cooled = try XCTUnwrap(state.snapshot().building(id))
        XCTAssertEqual(state.log.events.filter { $0 == .thermalStrike(id, hit) }.count, 2)
        XCTAssertEqual(cooled.integrity, damaged.integrity)
        XCTAssertEqual(cooled.breaches.map(\.texel), damaged.breaches.map(\.texel))
        XCTAssertTrue(cooled.breaches.allSatisfy { $0.burn == 0 })
        XCTAssertEqual(first.building(id)?.breaches.first?.burn, 255)
        activity.breaches = cooled.breaches
        XCTAssertFalse(tower.separateFittings)
        XCTAssertLessThan(depth(render()), depth(healthy) - 12)
    }

    private let epoch = Date(timeIntervalSinceReferenceDate: 0)
    @MainActor func testMossFireLoopAndAllocatedDecay() throws {
        let city = CityScape.build(snapshot: CityScenario.healthySnapshot(CityScenario.fixture(.demo, date: epoch)))
        let plot = try XCTUnwrap(city.plots.first { !$0.isCivic }), id = plot.id
        var w = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        let ordinal = try XCTUnwrap(w.field.ordinal[id]), r = plot.footprint, cycle = Double(city.plots.count) * WorldClock.dt
        let edge = w.field.cells(in: r).filter { w.field.plot[$0] == ordinal && !r.cityInset(w.field.cell).contains(w.field.center($0)) && w.field.flags[$0] & WorldField.building == 0 }
        let dry = try XCTUnwrap(edge.first), charred = try XCTUnwrap(edge.dropFirst().first)
        w.reconcile(city.plots, [id: .init(occupancy: .free, verifiedIdle: 14*86400)], .empty, .init())
        w.field.fuel[dry] = 0; w.field.scorch[charred] = 255
        w.advance(to: epoch); w.advance(to: epoch + cycle * 8)
        XCTAssertGreaterThanOrEqual(w.field.moss[dry], 128)
        XCTAssertEqual(w.field.moss[charred], 0)
        XCTAssertGreaterThanOrEqual(w.field.fuel[dry], w.field.moss[dry] / 2)
        let initial = w.field.moss[dry]
        w.ignite(dry); w.advance(to: epoch + cycle * 8 + WorldClock.dt)
        XCTAssertLessThan(w.field.moss[dry], initial)
        XCTAssertGreaterThan(w.field.scorch[dry], 0)
        w.reconcile(city.plots, [id: .init(occupancy: .allocated, verifiedIdle: 14*86400)], .empty, .init())
        w.advance(to: epoch + cycle * 26)
        XCTAssertTrue(edge.allSatisfy { w.field.moss[$0] == 0 })
    }

    private func strip() -> WorldState {
        var state = WorldState(field: .init(w: 20, h: 1), seed: 32)
        for i in 0..<10 { state.field.fuel[i] = 255 }
        state.ignite(0)
        state.advance(to: epoch)
        return state
    }

    func testFireBurnsOutByFuelNotTime() {
        var state = strip()
        state.advance(to: epoch + 600)
        let ignitions = state.log.events.compactMap { if case .ignite(let cell) = $0 { return Int(cell) }; return nil }
        XCTAssertEqual(ignitions.first, 0)
        XCTAssertEqual(ignitions.count, state.log.events.filter { if case .extinguished = $0 { true } else { false } }.count)
        XCTAssertTrue(state.field.fuel[0..<10].allSatisfy { $0 == 0 })
        XCTAssertTrue(state.field.fire.allSatisfy { $0 == 0 })
        XCTAssertTrue(state.field.scorch[0..<10].allSatisfy { $0 > 0 })
        XCTAssertTrue(state.field.scorch[10...].allSatisfy { $0 == 0 })
    }

    @MainActor func testHoseBeatsBurnout() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.demo, date: epoch))
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        let i = try XCTUnwrap(state.field.index(state.field.depot.cityCenter))
        state.field.fuel[i] = 255
        state.ignite(i)
        state.advance(to: epoch)
        var inFlight = false, arrived = false
        for step in 1...48 where state.field.fire[i] != 0 {
            state.advance(to: epoch + Double(step) * WorldClock.dt)
            inFlight = inFlight || state.parcels.contains { $0.kind == .water && $0.src >= 0 }
            arrived = arrived || state.landed.contains { $0.kind == .water && $0.src >= 0 && $0.cell == Int32(i) }
        }
        XCTAssertTrue(inFlight && arrived)
        XCTAssertEqual(state.field.fire[i], 0)
        XCTAssertGreaterThan(state.field.fuel[i], 0)
        XCTAssertGreaterThan(state.field.water[i], 0)
    }

    func testParcelLedgerOrdersImpactsAndOnlyScansTheDuePrefix() {
        var state = WorldState(field: .init(w: 32, h: 12))
        state.combatTiming = .init()
        state.advance(to: epoch)
        let limits: [(WorldState.Parcel.Kind, Int)] = [(.ember, 24), (.debris, 32), (.water, 200)]
        for (kind, limit) in limits {
            for i in 0...limit {
                state.launchParcel(from: .init(3, 6, Float(2 + (i * 19) % 38)), to: .init(4, 6, 0), kind: kind, mass: 1, src: Int16(i))
            }
            let accepted = state.parcels.filter { $0.kind == kind }
            XCTAssertEqual(accepted.count, limit)
            XCTAssertFalse(accepted.contains { $0.src == Int16(limit) })
            if kind == .ember || kind == .debris {
                XCTAssertEqual(accepted.reduce(0) { $0 + Int($1.mass) }, limit + 1, "Coincident flights must retain all emitted mass")
            }
        }
        XCTAssertEqual(state.parcels.count, 256)
        XCTAssertEqual(state.parcelsAnalytic, 1, "Kind budgets are not global-cap losses")
        var full = state
        full.stepField(inputs: .init(parcels: Array(state.parcels.prefix(3))))
        XCTAssertEqual(full.parcelsAnalytic, 4)
        XCTAssertEqual(state.parcels.map(\.land), state.parcels.map(\.land).sorted())
        var total = 0
        for tick in 1...12 {
            let due = state.parcels.filter { $0.land <= Int32(tick) }
            state.advance(to: epoch + Double(tick) * WorldClock.dt)
            XCTAssertEqual(state.landed.filter { $0.land == Int32(tick) }, due)
            XCTAssertLessThanOrEqual(state.combatTiming!.scanned, due.count + 1)
            total += due.count
        }
        XCTAssertEqual(total, 256)
    }

    func testEmbersIgniteOnlyAtDownwindLandingsFromHotCells() throws {
        var state = WorldState(field: .init(w: 64, h: 64))
        // Each source faces a fuel-free gap, then a strip of dry tinder.
        let sources = stride(from: 0, to: state.field.fire.count, by: 8)
        for i in sources {
            for j in [i, i + 2, i + 3, i + 4] { state.field.fuel[j] = 255 }
            state.ignite(i, strength: i.isMultiple(of: 16) ? 187 : 255)
        }
        state.advance(to: epoch)
        state.advance(to: epoch + WorldClock.dt) { _, _ in .init(wind: .init(1, 0)) }
        let sparks = state.parcels.filter { $0.kind == .ember }
        XCTAssertLessThanOrEqual(sparks.count, 24)
        for p in sparks {
            let source = try XCTUnwrap(state.field.index(CGPoint(city: p.o))), aim = try XCTUnwrap(p.aim)
            XCTAssertGreaterThan(state.field.fire[source], 200)
            XCTAssertTrue((3...8).contains(aim.x - p.o.x))
            XCTAssertEqual(aim.y, p.o.y)
        }
        let wet = Int(try XCTUnwrap(sparks.first).cell), last = Int(try XCTUnwrap(sparks.last).land)
        state.field.waterLevel[wet] = 51
        var burning = Set(sources)
        let initial = burning.count
        for tick in 1...last {
            state.advance(to: epoch + Double(tick) * WorldClock.dt) { _, _ in .init(wind: .zero) }
            for p in sparks where p.land == Int32(tick) && Int(p.cell) != wet { burning.insert(Int(p.cell)) }
            XCTAssertEqual(Set(state.field.fire.indices.filter { state.field.fire[$0] > 0 }), burning)
        }
        XCTAssertGreaterThan(burning.count, initial)
        XCTAssertGreaterThanOrEqual(state.field.scorch[wet], 48)
    }

    @MainActor func testDebrisLocalityFromImpactThroughLastLanding() throws {
        let city = CityDioramaFixture.scape
        let plot = try XCTUnwrap(city.plots.first { !$0.isCivic && !$0.buildings.isEmpty }), center = plot.footprint.cityCenter
        let sibling = try XCTUnwrap(city.plots.filter { !$0.isCivic && $0.id != plot.id }.min {
            $0.footprint.cityCenter.cityDistance(center) < $1.footprint.cityCenter.cityDistance(center)
        })
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        state.reconcile(city.plots, [:], .empty, .init())
        state.schedule(plot.id, .init(job: "impact", grand: true, handoff: true, siblings: [sibling.id]))
        state.advance(to: epoch)
        let hit = WorldState.fallSteps, cell = try XCTUnwrap(state.field.index(center))
        state.advance(to: epoch + Double(hit) * WorldClock.dt)
        let debris = state.parcels.filter { $0.kind == .debris }
        XCTAssertEqual(debris.count, 9)
        let aims = try debris.map { CGPoint(city: try XCTUnwrap($0.aim)) }
        XCTAssertTrue(aims.contains { $0.cityDistance(sibling.footprint.cityCenter) < 0.01 })
        var allowed = Set([cell])
        state.field.neighbors(cell) { allowed.insert($0) }
        for tick in hit...Int(try XCTUnwrap(debris.last).land) {
            state.advance(to: epoch + Double(tick) * WorldClock.dt)
            for p in debris where p.land == Int32(tick) {
                let i = Int(p.cell)
                allowed.insert(i)
                XCTAssertGreaterThanOrEqual(state.field.rubble[i], p.mass)
                XCTAssertGreaterThan(state.field.scorch[i], 0)
            }
            XCTAssertEqual(Set(state.field.rubble.indices.filter { state.field.rubble[$0] > 0 }), allowed)
            XCTAssertTrue(state.field.scorch.indices.allSatisfy { allowed.contains($0) || state.field.scorch[$0] == 0 })
        }
    }

    func testBallisticWaterStopsAtFirstWallAndRetainsItsSplashForTwoTicks() throws {
        var state = WorldState(field: .init(w: 16, h: 10))
        state.motion.boxes = [.init(x: 8, y: 6, w: 2, d: 4, z1: 6)]
        state.motion.boxRange = [0..<1]
        let aim = SIMD3<Float>(19, 8.5, 0), target = try XCTUnwrap(state.field.index(.init(x: 19, y: 8.5)))
        state.advance(to: epoch)
        state.advance(to: epoch + WorldClock.dt) { world, _ in
            world.launchParcel(from: .init(3, 8.5, 0.8), to: aim, kind: .water, mass: 96, src: 0)
            return .init()
        }
        let parcel = try XCTUnwrap(state.snapshot().parcels.first)
        XCTAssertEqual(parcel.position(Double(parcel.land)).x, 8, accuracy: 0.002)
        XCTAssertTrue(state.field.water.allSatisfy { $0 == 0 })
        let land = Int(parcel.land)
        for tick in 2...(land + 2) {
            state.advance(to: epoch + Double(tick) * WorldClock.dt)
            if tick < land {
                XCTAssertTrue(state.landed.isEmpty)
                XCTAssertTrue(state.field.water.allSatisfy { $0 == 0 })
            } else if tick < land + 2 {
                XCTAssertEqual(state.landed, [parcel])
                XCTAssertGreaterThan(state.field.water[Int(parcel.cell)], 0)
            } else {
                XCTAssertTrue(state.landed.isEmpty)
            }
            XCTAssertEqual(state.field.water[target], 0)
        }
        var allowed = Set([Int(parcel.cell)])
        state.field.neighbors(Int(parcel.cell)) { allowed.insert($0) }
        XCTAssertTrue(state.field.water.indices.allSatisfy { allowed.contains($0) || state.field.water[$0] == 0 })
    }

    @MainActor func testDeconSplashDoesNotCrossTheContainmentPerimeter() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.demo, date: epoch))
        let plot = try XCTUnwrap(city.plots.first { !$0.isCivic })
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        let area = try XCTUnwrap(state.field.perimeters[plot.id]), zone = try XCTUnwrap(state.field.ordinal[plot.id])
        var edge: (Int, Int)?
        for i in state.field.cells(in: area) where (state.field.plot[i] == zone || state.field.plot[i] == 0) && area.contains(state.field.center(i)) {
            state.field.neighbors(i) { j in if !area.contains(state.field.center(j)) { edge = (i, j) } }
            if edge != nil { break }
        }
        let (hit, outside) = try XCTUnwrap(edge), p = state.field.center(hit)
        for i in [hit, outside] { state.field.infection[i] = 255; state.field.blight[i] = 255 }
        state.field.infectionChanged = false
        state.advance(to: epoch)
        state.advance(to: epoch + WorldClock.dt) { _, _ in
            .init(parcels: [.init(o: .init(Float(p.x), Float(p.y), 0), v: .zero, t0: 0, land: 1, cell: Int32(hit), mass: 120, kind: .decon, src: 0, zone: zone)])
        }
        XCTAssertEqual(state.field.infection[hit], 135)
        XCTAssertEqual(state.field.blight[hit], 135)
        XCTAssertEqual(state.field.infection[outside], 255)
        XCTAssertEqual(state.field.blight[outside], 255)
    }

    func testRainSuppressesSpread() {
        func reached(_ wet: Bool) -> Int {
            var state = strip()
            state.sky.atmosphere.precip = wet ? 1 : 0
            state.advance(to: epoch + 60)
            return state.field.scorch.filter { $0 > 0 }.count
        }
        XCTAssertLessThan(reached(true), reached(false))
    }

    private func digest(_ state: WorldState) -> Int {
        var hash = Hasher()
        let f = state.field
        for channel in [f.heat, f.fire, f.fuel, f.water, f.scorch, f.rubble, f.infection, f.blight, f.moss, f.power, f.waterLevel, f.sealed] {
            hash.combine(channel)
        }
        hash.combine(f.active)
        hash.combine(f.activeBits)
        return hash.finalize()
    }

    func testFixedStepDeterminism() {
        var jump = strip()
        jump.advance(to: epoch + 10)
        XCTAssertEqual(jump.clock.step, 40)
        XCTAssertLessThan(jump.field.fuel[0], 100)
        for fps in [60, 24] {
            var state = strip()
            for frame in 1...(10 * fps) { state.advance(to: epoch + Double(frame) / Double(fps)) }
            XCTAssertEqual(state.clock.simTime, 10)
            XCTAssertEqual(digest(state), digest(jump))
        }
    }

    func testPausedClockFreezesState() {
        var state = strip()
        state.advance(to: epoch + 2)
        let before = digest(state)
        state.advance(to: epoch + 602, paused: true)
        XCTAssertEqual(state.clock.simTime, 2)
        XCTAssertEqual(digest(state), before)
        state.advance(to: epoch + 602.25)
        XCTAssertEqual(state.clock.simTime, 2.25)
        XCTAssertNotEqual(digest(state), before)
    }

    func testExhaustFollowsSustainedThermalBands() throws {
        XCTAssertNil(CityWeatherFX.Exhaust(thermal: 0.399))
        let cool = try XCTUnwrap(CityWeatherFX.Exhaust(thermal: 0.40))
        let warm = try XCTUnwrap(CityWeatherFX.Exhaust(thermal: 0.45))
        let ember = try XCTUnwrap(CityWeatherFX.Exhaust(thermal: 0.75))
        XCTAssertEqual(cool.heat, .cool)
        XCTAssertEqual(CityWeatherFX.Exhaust(thermal: 0.449)?.heat, .cool)
        XCTAssertEqual(warm.heat, .warm)
        XCTAssertEqual(CityWeatherFX.Exhaust(thermal: 0.749)?.heat, .warm)
        XCTAssertEqual(ember.heat, .ember)
        XCTAssertGreaterThan(ember.rise, warm.rise)
        XCTAssertGreaterThan(ember.strength, warm.strength)
    }
}
