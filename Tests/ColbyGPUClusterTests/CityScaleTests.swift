import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityScaleTests: XCTestCase {
    func testGPUPlotSlabAndBuildingFoundationShareSixTexels() {
        XCTAssertEqual(CityScale.plotSlabHeightTexels, 6)
        XCTAssertEqual(CityScale.plotSlabHeight, 6.0 / 36)
        XCTAssertEqual(CityWorldDirector.plotSlabHeight, CityScale.plotSlabHeight)
        XCTAssertEqual(CityVoxelBuildings.foundationZ, CityScale.plotSlabHeight)
        XCTAssertEqual(CivicArchetype.slabHeight, 0.7)
    }

    func testHumanScaleOrdering() {
        let sedan = CityScale.Vehicle.sedan
        let van = CityScale.Vehicle.van
        XCTAssertEqual(CityScale.corgiHeightTexels, 7)
        XCTAssertLessThanOrEqual(CityScale.corgiSittingHeight, CityScale.corgiHeight)
        XCTAssertLessThan(CityScale.humanHeight, sedan.length)
        XCTAssertLessThanOrEqual(CityScale.Prop.hydrant.height, 0.30)
        XCTAssertLessThanOrEqual(CityScale.Prop.hydrant.height, sedan.wheelDiameter * 1.2)
        XCTAssertLessThan(sedan.wheelDiameter * 1.2, sedan.height)
        XCTAssertLessThan(CityScale.Prop.mailbox.height, van.height)
        XCTAssertLessThan(CityScale.humanHeight, CityScale.Prop.serverRack.height)
        XCTAssertLessThan(CityScale.Prop.campTent.height, CityScale.humanHeight)
        XCTAssertGreaterThan(CityScale.Prop.campTent.length, CityScale.humanHeight)
        XCTAssertLessThan(CityScale.Prop.campfire.height, CityScale.humanHeight * 0.6)
        XCTAssertLessThan(CityScale.Prop.campMug.height, CityScale.Prop.campThermos.height)
        XCTAssertLessThan(CityScale.humanHeight, CityScale.minBuildingDoorHeight)
        XCTAssertGreaterThanOrEqual(CityScale.minBuildingDoorWidth, 0.45)
        XCTAssertLessThan(CityScale.Prop.streetLamp.height, CityScale.minPlotTreeHeight)
        XCTAssertLessThan(CityScale.Prop.bench.width, CityScale.sidewalkWidth)
    }

    func testVoxelModelsMatchTheirPlacementRuler() {
        func check(_ stack: CityVoxelStack, _ extent: CityScale.Extent, stampScale: CGFloat = 1,
                   file: StaticString = #filePath, line: UInt = #line) {
            let actual = stack.worldExtent
            XCTAssertEqual(actual.halfX * 2 * stampScale, extent.length, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(actual.halfY * 2 * stampScale, extent.width, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(actual.height * stampScale, extent.height, accuracy: 1e-6, file: file, line: line)
        }
        check(CityVoxelProps.bench(), CityScale.Prop.bench)
        for variant in 0..<4 { check(CityVoxelProps.planter(variant: variant), CityScale.Prop.planter) }
        check(CityVoxelProps.hydrant(), CityScale.Prop.hydrant)
        check(CityVoxelProps.mailbox(), CityScale.Prop.mailbox)
        check(CityVoxelProps.lantern(emission: 0), CityScale.Prop.streetLamp)
        check(CityVoxelProps.serverRack(), CityScale.Prop.serverRack)
        check(CityVoxelProps.loadingPallet(), CityScale.Prop.loadingPallet)
        check(CityVoxelProps.campThermos(), CityScale.Prop.campThermos, stampScale: CityScale.campgroundScale)
        check(CityVoxelProps.campBench(index: 0), CityScale.Prop.campLogBench, stampScale: CityScale.campgroundScale)
        check(CityVoxelProps.campBedroll(), CityScale.Prop.campBedroll, stampScale: CityScale.campgroundScale)
        check(CityVoxelProps.campfire(frame: 2), CityScale.Prop.campfire, stampScale: CityScale.campgroundScale)
        XCTAssertEqual(CityVoxelProps.campTent(index: 0).worldExtent.height * CityScale.campgroundScale,
                       CityScale.Prop.campTent.height, accuracy: 1e-6)
        XCTAssertEqual(CityVoxelProps.campBench(index: 1).worldExtent.height * CityScale.campgroundScale,
                       CityCampgroundLayout.benches[1].height, accuracy: 1e-6)
        for (hash, style) in [(0, CityScale.Vehicle.sedan), (5, .taxi), (7, .van), (9, .serviceTruck)] {
            let car = CityVehicleSystem.parked(plotID: "ruler", x: 0, y: 0, hash: hash)
            check(CityVoxelVehicles.appearance(for: car).build(), CityScale.Extent(style.lengthTexels, style.widthTexels, style.heightTexels))
            XCTAssertEqual(car.groundFootprint.width, style.length, accuracy: 1e-6)
            XCTAssertEqual(car.groundFootprint.height, style.width, accuracy: 1e-6)
        }
    }

    func testBedrollLayoutIsCenteredOnItsStampPivot() {
        let bedroll = CityCampgroundLayout.bedroll
        let (px, py) = CityVoxelProps.campBedrollPivot
        XCTAssertEqual(bedroll.center.x, CGFloat(px) / CityCampgroundLayout.texelsPerUnit, accuracy: 1e-6)
        XCTAssertEqual(bedroll.center.y, CGFloat(py) / CityCampgroundLayout.texelsPerUnit, accuracy: 1e-6)
        let model = CityVoxelProps.campBedroll().worldExtent
        XCTAssertEqual(bedroll.half.width, model.halfX * CityScale.campgroundScale, accuracy: 1e-6)
        XCTAssertEqual(bedroll.half.height, model.halfY * CityScale.campgroundScale, accuracy: 1e-6)
        XCTAssertEqual(bedroll.height, model.height * CityScale.campgroundScale, accuracy: 1e-6)
    }

    func testPicnicBasketStaysBelowASeatedPicnicker() {
        XCTAssertLessThan(CityScale.Prop.picnicBasket.height, CityScale.humanSittingHeight)
        XCTAssertLessThan(CityVoxelProps.picnicBasket().worldExtent.height, CityScale.humanSittingHeight)
        // The basket sits on the cloth, inside the blanket's footprint.
        XCTAssertLessThan(CityScale.Prop.picnicBasket.length, CityScale.Prop.picnicBlanket.length / 2)
    }

    func testLeisureAndPlazaVoxelModelsMatchTheirRuler() {
        func check(_ stack: CityVoxelStack, _ extent: CityScale.Extent, name: String,
                   file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertFalse(stack.isEmpty, "\(name) is empty", file: file, line: line)
            let actual = stack.worldExtent
            XCTAssertEqual(actual.halfX * 2, extent.length, accuracy: 1e-6, "\(name) length", file: file, line: line)
            XCTAssertEqual(actual.halfY * 2, extent.width, accuracy: 1e-6, "\(name) width", file: file, line: line)
            XCTAssertEqual(actual.height, extent.height, accuracy: 1e-6, "\(name) height", file: file, line: line)
        }
        check(CityVoxelProps.picnicBlanket(), CityScale.Prop.picnicBlanket, name: "picnic blanket")
        check(CityVoxelProps.picnicBasket(), CityScale.Prop.picnicBasket, name: "picnic basket")
        check(CityVoxelProps.gardenBed(), CityScale.Prop.gardenBed, name: "garden bed")
        check(CityVoxelProps.bistroTable(candle: 0), CityScale.Prop.bistroTable, name: "bistro table")
        let seatTop = CityVoxelProps.bistroChairSeat().worldExtent.height
        XCTAssertEqual(seatTop, CityScale.world(7), accuracy: 1e-6)
        XCTAssertTrue((10...11).contains(CityScale.texels(CityVoxelProps.bistroTable(candle: 0).worldExtent.height)))
        XCTAssertLessThan(seatTop, CityScale.Prop.bistroTable.height)
        for frame in 0..<CityVoxelProps.fountainFrames {
            check(CityVoxelProps.fountain(frame: frame, glow: 0), CityScale.Prop.fountain, name: "fountain \(frame)")
            check(CityVoxelProps.vendorCart(frame: frame, lantern: 0), CityScale.Prop.cart, name: "cart \(frame)")
        }
    }

    func testVoxelBridgeMatchesTheDeck() {
        let scale = CityBridge.modelScale
        let texel = 1 / CityBridge.modelTexelsPerWorldUnit
        let deck = CityBridge.deck
        let span = CityVoxelProps.bridgeSpan()
        XCTAssertFalse(span.isEmpty)
        let spanExtent = span.worldExtent
        // Deck length meets both asphalt approaches exactly; the near face
        // stands flush with the near parapet and the pier cutwater juts out.
        XCTAssertEqual(spanExtent.halfY * 2 * scale, deck.height, accuracy: texel)
        XCTAssertGreaterThanOrEqual(spanExtent.halfX * scale, deck.width / 2 + CityBridge.parapetDepth - texel)
        XCTAssertLessThanOrEqual(spanExtent.halfX * scale, deck.width / 2 + CityBridge.parapetDepth + 6 * texel)
        // The deck surface is the stamp's pivot; its receiver is the river.
        XCTAssertEqual(spanExtent.height, 0, accuracy: 1e-6)
        XCTAssertEqual(CityBridge.deckZ + span.worldBottom * scale, CityWaterline.surfaceZ, accuracy: texel / 2)
        XCTAssertEqual(CityBridge.approachRamps[0].maxY, deck.minY, accuracy: 1e-6)
        XCTAssertEqual(CityBridge.approachRamps[1].minY, deck.maxY, accuracy: 1e-6)
        for ramp in CityBridge.approachRamps {
            XCTAssertEqual(ramp.width, deck.width, accuracy: 1e-6)
            XCTAssertTrue(ramp.intersection(deck).isEmpty)
        }

        let parapet = CityVoxelProps.bridgeParapet()
        XCTAssertFalse(parapet.isEmpty)
        let parapetExtent = parapet.worldExtent
        XCTAssertEqual(parapetExtent.halfY * 2 * scale, deck.height, accuracy: texel)
        XCTAssertEqual(parapetExtent.height * scale, CityBridge.parapetHeight, accuracy: 1e-6)
        XCTAssertLessThan(parapetExtent.height * scale, CityScale.humanHeight)

        // Both arches and the pier spring inside the wet span, so no masonry
        // foot stands over a grass bank.
        let arches = CityBridge.arches
        for range in [arches.first, arches.pier, arches.second] {
            XCTAssertTrue(CityBridge.wetSpan.contains(range.lowerBound) && CityBridge.wetSpan.contains(range.upperBound))
        }
        XCTAssertEqual(CityBridge.lampSockets.count, 2)
    }

    func testDoorClearOpeningFitsAStandingActorAcrossDistricts() {
        let architecture = CityScape.build(snapshot: CityRenderHarness.civicSnapshot(date: Date(timeIntervalSince1970: 1_788_998_400)))
        var districts = Set<CityDistrict>()
        for plot in architecture.plots {
            for (index, building) in plot.buildings.enumerated() {
                let facade = CityVoxelBuildings.Design(plot: plot, building: building, slot: index)
                districts.insert(facade.district)
                XCTAssertGreaterThanOrEqual(facade.doorH, CityScale.minBuildingDoorHeightTexels, plot.id)
                XCTAssertGreaterThanOrEqual(facade.doorClearWidth, CityScale.minBuildingDoorWidthTexels, plot.id)
                XCTAssertGreaterThan(facade.doorH, CityScale.humanHeightTexels, plot.id)
                XCTAssertGreaterThan(facade.doorClearWidth, CityScale.humanShoulderTexels, plot.id)
            }
        }
        XCTAssertTrue(districts.contains(.hamlet))
        XCTAssertTrue(districts.contains(.civic))
    }

    func testTreeScaleIntervalsAndLandmarkTrunk() {
        let plotHeights = [0.22, 0.34, 0.46].map { size in
            let tree = Tree(x: 0, y: 0, size: size)
            return CityVoxelTree.model(for: tree, lollipop: true).height(tree)
        }
        XCTAssertEqual(plotHeights[0], CityScale.minPlotTreeHeight, accuracy: 1e-6)
        XCTAssertLessThan(plotHeights[0], plotHeights[1])
        XCTAssertLessThan(plotHeights[1], plotHeights[2])
        let tree = Tree(x: 5, y: 6, size: 22)
        let box = CityRenderer.treeDepthBox(tree, baseZ: 0).box
        XCTAssertEqual(box.maxZ, CityScale.giantTreeHeight, accuracy: 1e-6)
        XCTAssertEqual(box.maxX - tree.x, CityScale.giantTreeTrunkRadius, accuracy: 1e-6)
    }
}
