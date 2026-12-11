import CoreGraphics
import SwiftUI
import Testing
@testable import ColbyGPUCluster

@Suite("CityLiveQueue")
@MainActor
struct CityLiveQueueTests {
    @Test("Items sort by layer, world depth, then stable enqueue order")
    func stableDepthOrdering() {
        var queue = CityLiveQueue()
        let entries: [(String, CityLiveLayer, CGFloat)] = [
            ("ui", .overlayUI, 0),
            ("world-far", .world, 8),
            ("aerial", .aerial, -20),
            ("world-near-first", .world, 2),
            ("world-near-second", .world, 2),
        ]

        for (id, layer, sortKey) in entries {
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: id,
                    layer: layer,
                    anchor: CityWorldAnchor(x: sortKey, y: 0, z: 0),
                    sortKey: sortKey,
                    box: .around(x: sortKey / 2, y: sortKey / 2, radius: 0.2, z0: 0, z1: 1),
                    screenBounds: CGRect(x: 0, y: 0, width: 10, height: 10)
                ),
                draw: { _ in }
            )
        }

        #expect(queue.sortedItems().map(\.descriptor.id) == [
            "world-near-first",
            "world-near-second",
            "world-far",
            "aerial",
            "ui",
        ])
    }

    @Test("Descriptors retain world anchors, boxes and screen bounds")
    func descriptorContract() {
        let box = CityWorldBox.around(x: 4, y: 7, radius: 3, z0: 0, z1: 10)
        let descriptor = CityLiveItemDescriptor(
            id: "kaiju",
            layer: .world,
            anchor: CityWorldAnchor(x: 4, y: 7, z: 2),
            sortKey: 11,
            box: box,
            screenBounds: CGRect(x: 1, y: 2, width: 3, height: 4)
        )

        #expect(descriptor.anchor == CityWorldAnchor(x: 4, y: 7, z: 2))
        #expect(descriptor.box == box)
        #expect(descriptor.screenBounds == CGRect(x: 1, y: 2, width: 3, height: 4))
    }

    @Test("A walker in front of a tower paints after it; one behind paints before")
    func liveItemsInterleaveWithStaticWorld() {
        var queue = CityLiveQueue()
        let tower = CityWorldBox(x: 10, y: 10, w: 4, d: 4, z0: 0.7, z1: 12)
        queue.add(box: tower, screenBounds: nil, priority: 28) { _ in }
        for (id, x) in [("front", CGFloat(15)), ("back", CGFloat(9))] {
            queue.enqueue(
                CityLiveItemDescriptor(
                    id: id,
                    layer: .world,
                    anchor: CityWorldAnchor(x: x, y: 12, z: 0),
                    sortKey: IsoProjection.sortKey(x: x, y: 12)
                ),
                draw: { _ in }
            )
        }
        let ids = queue.sortedItems().map { $0.descriptor.id.isEmpty ? "tower" : $0.descriptor.id }
        #expect(ids == ["back", "tower", "front"])
    }
    @Test("Far traffic descriptors use offset world anchors and terrain occlusion")
    func farTrafficDescriptor() {
        let car = CityWhimsy.FarCar(
            x: 10,
            y: 20,
            dirX: 0,
            dirY: 1,
            forward: true,
            brightness: 0.8
        )
        let descriptor = CityRenderer.farTrafficDescriptor(for: car, index: 2)

        #expect(descriptor.id == "far-traffic-2")
        #expect(descriptor.layer == .world)
        #expect(descriptor.box == .around(x: 9.55, y: 20, radius: 0.3, z0: 0.15, z1: 0.6))
        #expect(descriptor.anchor == CityWorldAnchor(x: 9.55, y: 20, z: 0.15))
        #expect(descriptor.sortKey == IsoProjection.sortKey(x: 9.55, y: 20))
    }

}
