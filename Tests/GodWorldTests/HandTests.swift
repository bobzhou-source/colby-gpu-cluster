import AppKit
import SwiftUI
@testable import GodPanel
import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

/// The actual flipped tracking view, with an offscreen window and a controllable isometric camera.
@MainActor private final class HandPicture {
    let people = Hamlet(), session: GodSession, pad = GodPad.Surface()
    let window: NSWindow
    var centre = SIMD2<Float>(31.25, 31.75), unit: CGFloat = 54
    var rows: [(Int, CrowdBody, SIMD3<Float>)] = []
    let size = CGSize(width: 480, height: 360)
    init() {
        _ = NSApplication.shared
        var plan = WorldPlan(); plan.shape = .blank; plan.seed = 220
        let desk = Desk(map: Land(origin: .zero, width: 64, depth: 64), plan: plan)
        session = GodSession(desk: desk, store: nil)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; pad.session = session; window.contentView = pad
        session.host.project = { [unowned self] in project($0) }
        session.host.spot = { [unowned self] p in
            let x = Float((p.x - 240) / unit), y = Float((p.y - 202) / unit * 5.5 / 3.4)
            return Spot(ground: centre + SIMD2(y + x, y - x) * 0.5)
        }
        session.host.crowd = { [unowned self] visit in for (i,b,p) in rows { visit(i,b,p) } }
        session.brush = Brush(radius: 0)
        step()
    }
    func project(_ p: SIMD3<Float>) -> CGPoint {
        let d = SIMD2(p.x,p.y) - centre
        return CGPoint(x: 240 + CGFloat(d.x-d.y)*unit, y: 202 + (CGFloat(d.x+d.y)*3.4/5.5 - CGFloat(p.z))*unit)
    }
    func step() { _ = session.usher.step(people, truth: Truth(), events: [], dt: 0); session.refresh() }
    func take(_ id: String) throws { session.drop(); session.take(try XCTUnwrap(session.power(named: id))) }
    func send(_ type: NSEvent.EventType, _ p: CGPoint, shift: Bool = false) {
        let event = NSEvent.mouseEvent(with: type, location: pad.convert(p, to: nil), modifierFlags: shift ? .shift : [], timestamp: 1, windowNumber: pad.window!.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: pad.mouseDown(with: event)
        case .leftMouseUp: pad.mouseUp(with: event)
        case .leftMouseDragged: pad.mouseDragged(with: event)
        default: pad.mouseMoved(with: event)
        }
    }
    func click(_ p: CGPoint) { send(.leftMouseDown,p); send(.leftMouseUp,p); step() }
    func picture(_ name: String, _ frame: AimFrame) throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] else { return }
        let host = session.host, size = size, unit = unit, x0 = Int(centre.x), y0 = Int(centre.y)
        let view = Canvas { c, size in
            c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.27, green: 0.42, blue: 0.29)))
            for y in (y0-15)...(y0+15) { for x in (x0-15)...(x0+15) {
                let q = SIMD3(Float(x), Float(y), 0)
                var path = Path(); path.addLines([q, q + [1,0,0], q + [1,1,0], q + [0,1,0]].compactMap(host.project)); path.closeSubpath()
                c.fill(path, with: .color(.white.opacity(Double(Dice.hash(UInt64(y*64+x),99) % 9)/100)))
            } }
            if let target = frame.target, let feet = frame.spot.feet, let p = host.project(feet) {
                let s = unit / 36
                let rect = CGRect(x: p.x + target.offset.x*s, y: p.y + target.offset.y*s, width: CGFloat(target.image.width)*s, height: CGFloat(target.image.height)*s)
                c.draw(Image(decorative: target.image, scale: 1).interpolation(.none), in: rect)
            }
            GodOverlay.drawAim(frame, &c, size, host)
        }.frame(width: size.width, height: size.height)
        let renderer = ImageRenderer(content: view); renderer.scale = 2
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(filePath: folder).appending(path: "aim-\(name).png"))
    }
}

final class HandTests: XCTestCase {
    @MainActor func testPointerAndLandingShareTheDrawnCamera() throws {
        let h = HandPicture(), s = h.session, p = CGPoint(x: 247.75, y: 199.25)
        try h.take("hand.spawn.sheep"); h.send(.mouseMoved, p)
        let still = try XCTUnwrap(s.aimFrame()); try h.picture("sheep", still)
        var miss: Float = 0, old: Float = 0
        for k in 0..<3 {
            // The same mouse location, without a new event, through pan, follow and zoom.
            h.centre += SIMD2(Float(k)*2.25, -Float(k)*1.7); h.unit += CGFloat(k)*9
            let frame = try XCTUnwrap(s.aimFrame()), ghost = try XCTUnwrap(frame.footprint.ghosts.first)
            XCTAssertNil(ghost.failure); XCTAssertEqual(frame.at, p)
            let feet = h.project(ghost.place)
            XCTAssertEqual(feet.x, p.x, accuracy: 0.05); XCTAssertEqual(feet.y, p.y, accuracy: 0.05)
            old = max(old, simd_distance(floor(frame.spot.ground) + 0.5, frame.spot.ground))
            h.send(.leftMouseDown, p); h.centre.x += 0.75; h.send(.leftMouseUp, p); h.step()
            let landed = try XCTUnwrap(h.people.bodies.last?.b)
            miss = max(miss, simd_distance(landed.place, ghost.place))
            XCTAssertEqual(landed.look, ghost.look); XCTAssertEqual(landed.kind, ghost.kind)
        }
        XCTAssertLessThan(miss, 0.05); print("AIM max tile-centre offset \(old), preview/landing error \(miss)")
        s.amount = 17; s.brush.radius = 5; h.centre = [18,18]
        let many = try XCTUnwrap(s.aimFrame())
        XCTAssertEqual(many.footprint.number, 17); XCTAssertEqual(many.footprint.ghosts.count, 12)
        let n = h.people.rows; h.click(p)
        XCTAssertEqual(h.people.rows, n + 17)
        for (k,g) in many.footprint.ghosts.enumerated() {
            let b = try XCTUnwrap(h.people.being(n+k)); XCTAssertLessThan(simd_distance(g.place, b.place), 0.05); XCTAssertEqual(g.look,b.look)
        }
    }

    @MainActor func testPointerInPopoverAndWindowOnThePresentedRetinaFrame() throws {
        for pop in [false, true] {
            let h = HandPicture(), s = h.session, desk = s.desk, r = try XCTUnwrap(desk.realm)
            let popover = NSPopover()
            if pop {
                let anchor = NSView(frame: CGRect(origin: .zero, size: h.size))
                h.window.contentView = anchor; h.window.center(); h.window.orderFront(nil)
                let vc = NSViewController(); vc.view = h.pad
                popover.animates = false; popover.contentViewController = vc; popover.contentSize = h.size
                popover.show(relativeTo: CGRect(x: 240, y: 180, width: 1, height: 1), of: anchor, preferredEdge: .maxX)
                XCTAssertTrue(popover.isShown)
            } else {
                h.window.styleMask = [.titled, .resizable]; h.window.setContentSize(CGSize(width: 920, height: 650))
            }
            defer { popover.close(); h.window.orderOut(nil) }
            let size = h.pad.bounds.size, solids = SolidWorld(), side = 64
            var heights = [Float](repeating: 0, count: side*side), water = [Float](repeating: -9999, count: side*side)
            for i in heights.indices where i / side >= 32 {
                if i % side >= 32 { water[i] = 0.75; r.land.edit(i) { $0.water = 255; $0.soil = .ocean } }
                else { heights[i] = 1.25; r.land.edit(i) { $0.rise = 5 } }
            }
            solids.apply([.terrain(origin: .zero, cell: 1, columns: side, heights: heights,
                                   paint: .init(repeating: 7 << 24, count: side*side), water: water)])
            solids.tick()
            let world = CrowdWorld(solids: solids, low: .zero, high: [64,64], streets: [], seed: 220, capacity: 256)
            func step() { _ = s.usher.step(world, truth: Truth(), events: [], dt: 0); s.refresh() }
            var picture = GodPicture()
            s.host.spot = { picture.spot($0, query: solids, land: desk.aim.land) }
            s.host.project = { picture.project($0) }
            s.brush = Brush(radius: 6, shape: .spray); s.amount = 1
            let cases: [(String, SIMD3<Float>, CGPoint, CGFloat)] = [
                ("pan", [12.125,14.375,0], CGPoint(x: 2.25, y: 4.5), 4),
                ("zoom", [40.5,15.375,0], CGPoint(x: size.width-2.75, y: 5.25), 8),
                ("scroll", [22.25,19.125,0], CGPoint(x: size.width-7.5, y: size.height-5.5), 5.5),
                ("rise5", [14.25,43.625,1.25], CGPoint(x: 4.25, y: size.height-3.75), 6),
                ("water", [44.25,43.625,0.75], CGPoint(x: size.width/2, y: size.height/2), 7)]
            var worst: CGFloat = 0, old: Float = 0, miss: Float = 0
            for (j, item) in cases.enumerated() {
                let (name, expected, tip, scale) = item
                try h.take(name == "water" ? "hand.spawn.piranha" : "hand.spawn.sheep")
                let px = 250 + CGFloat(expected.x - expected.y) * 5.5
                let py = 30 + CGFloat(expected.x + expected.y) * 3.4 - CGFloat(expected.z) * 5.5
                let c = Camera(scale: scale, translation: CGSize(width: tip.x - px*scale, height: tip.y - py*scale), viewport: size, displayScale: 2)
                var destination = c
                destination.translation.width += 55
                if name == "zoom" { destination.scale *= 1.03 }
                var future = GodPicture(); future.presented(destination, at: 1)
                let t = Double(j * 10)
                picture.presented(destination, at: t)
                h.send(.mouseMoved, tip); step()
                // Three pictures pass without the cursor moving. A late completion must not rewind picking.
                for frame in 1...3 {
                    var intermediate = c; intermediate.translation.width += CGFloat(3-frame)*5
                    picture.presented(intermediate, at: t + Double(frame)); _ = s.aimFrame()
                }
                picture.presented(destination, at: t + 1)
                var zooms = 0
                h.pad.zoom = { factor, anchor in
                    zooms += 1
                    var lens = picture.camera!
                    lens.translation = CGSize(width: anchor.x - (anchor.x-lens.translation.width)*factor,
                                              height: anchor.y - (anchor.y-lens.translation.height)*factor)
                    lens.scale *= factor
                    picture.presented(lens, at: t + 4)
                }
                if name == "scroll" {
                    h.pad.wheel(at: tip, delta: CGSize(width: 0,height: 2), precise: false, shift: false, phase: [], momentum: [])
                    XCTAssertEqual(zooms, 1)
                } else if name == "zoom" {
                    h.pad.pinch(at: tip, magnification: 0.25, phase: .began)
                    h.pad.pinch(at: tip, magnification: 0, phase: .ended)
                    XCTAssertEqual(zooms, 1)
                }
                let frame = try XCTUnwrap(s.aimFrame()), ghost = try XCTUnwrap(frame.footprint.ghosts.first)
                let aim = SIMD2(expected.x, expected.y)
                let wrong = try XCTUnwrap(future.spot(tip, query: solids, land: desk.aim.land))
                old = max(old, simd_distance(aim, wrong.ground))
                XCTAssertLessThan(simd_distance(aim, frame.spot.ground), 0.01, name)
                XCTAssertLessThan(simd_distance(aim, SIMD2(ghost.place.x, ghost.place.y)), 0.01, name)
                let n = world.rows
                h.send(.leftMouseDown, tip); h.send(.leftMouseUp, tip); step()
                XCTAssertEqual(world.rows, n+1, name)
                let b = try XCTUnwrap(world.being(n))
                miss = max(miss, simd_distance(b.place, ghost.place))
                let feet = try XCTUnwrap(picture.project(b.place))
                let error = hypot(feet.x-tip.x, feet.y-tip.y) / (try XCTUnwrap(picture.camera).scale * 5.5)
                worst = max(worst, error); XCTAssertLessThan(error, 0.25, name)
                XCTAssertEqual(b.look, ghost.look, name)
            }
            XCTAssertLessThan(miss, 0.05)
            print("AIM \(pop ? "popover" : "window") 2x pan/zoom/scroll/edge/rise5/water destination miss \(old), max projected feet error \(worst), preview/landing error \(miss)")
        }
    }

    @MainActor func testPowerPanAndPinchKeepTheirContactUntilLift() throws {
        let h = HandPicture(), s = h.session, p = CGPoint(x: 240,y: 202), q = CGPoint(x: 362,y: 207)
        var pan = CGSize.zero, zooms = 0
        s.host.pan = { pan.width += $0.width; pan.height += $0.height }
        h.pad.zoom = { _, _ in zooms += 1 }
        func wheel(_ phase: NSEvent.Phase, momentum: NSEvent.Phase = []) {
            h.pad.wheel(at: q, delta: CGSize(width: 15,height: -12), precise: true, shift: false, phase: phase, momentum: momentum)
        }
        try h.take("land.water")
        s.brush = Brush(radius: 0)
        let before = s.desk.aim.land.tiles
        h.pad.pinch(at: p, magnification: 0.1, phase: .began)
        wheel(.began); h.send(.leftMouseDown, q); h.send(.leftMouseUp, q); wheel(.ended)
        h.pad.pinch(at: p, magnification: 0, phase: .ended); h.step()
        XCTAssertEqual(zooms, 1); XCTAssertEqual(pan, .zero)
        XCTAssertEqual(s.desk.aim.land.tiles, before)
        h.send(.leftMouseDown, q); h.send(.leftMouseDragged, CGPoint(x: q.x + 64, y: q.y))
        wheel(.began); h.pad.pinch(at: q, magnification: 0.25, phase: .began)
        wheel(.ended); h.pad.pinch(at: q, magnification: 0, phase: .ended)
        h.send(.leftMouseUp, q); h.step()
        XCTAssertEqual(zooms, 1); XCTAssertEqual(pan, .zero)
        XCTAssertNotEqual(s.desk.aim.land.tiles, before)
        wheel(.began); wheel(.changed); wheel(.ended)
        XCTAssertEqual(pan, CGSize(width: 30, height: -24))
        let after = pan
        try h.take("hand.spawn.sheep")
        s.brush = Brush(radius: 0)
        h.send(.leftMouseDown, p); wheel([], momentum: .changed); h.send(.leftMouseUp, p); h.step()
        XCTAssertEqual(pan, after); XCTAssertEqual(s.pointerAt, p)
        let animal = try XCTUnwrap(h.people.bodies.last?.b)
        XCTAssertLessThan(simd_distance(SIMD2(animal.place.x,animal.place.y), h.centre), 0.05)
        s.host.spot = { _ in nil }
        h.send(.leftMouseDown, p); h.send(.leftMouseDragged, q); h.send(.leftMouseDragged, p); h.send(.leftMouseUp, p)
        XCTAssertEqual(pan, after)
        h.pad.wheel(at: q, delta: CGSize(width: 0,height: 1), precise: false, shift: true, phase: [], momentum: [])
        XCTAssertNotEqual(pan, after); XCTAssertEqual(zooms, 1)
    }

    private func drawn(_ prefix: String, _ r: Realm) -> [Instance] {
        Picture().draw(r)
        return r.news.scene.compactMap { change in
            if case let .put(_, x) = change, x.model.hasPrefix(prefix) { return x }
            return nil
        }
    }
    func testBuildingGhostMatchesLevelledAndUnlevelledSlopes() throws {
        for id in ["towns.raise.house", "life.place.anthill"] {
            let t = Trial(), r = t.r, p = SIMD2<Float>(20.5,20.5)
            for y in 18...23 { for x in 18...23 where x != 20 { r.land.edit(y * 64 + x) { $0.rise = 3 } } }
            let stroke = Stroke(id, at: p)
            let ghost = try XCTUnwrap(AimWorld(r, names: nil).preview(stroke, style: .ghost).ghosts.first)
            XCTAssertNil(ghost.failure)
            _ = r.wield(stroke)
            let built = try XCTUnwrap(drawn("god.house.", r).first)
            XCTAssertEqual(ghost.place, built.position, id)
            if id == "life.place.anthill" { XCTAssertEqual(built.position.z, 0.75) }
        }
    }
    func testThinnedGrassAndFlowersPromiseOnlyDrawnPlants() throws {
        for g in [Growth.grass, .flower] {
            let t = Trial(), r = t.r
            let stroke = Stroke("land.plant.\(g)", at: [32,32], brush: Brush(radius: 8))
            let shown = AimWorld(r, names: nil).preview(stroke, style: .ghost)
            _ = r.wield(stroke)
            let plants = drawn("god.plant.", r)
            XCTAssertFalse(plants.isEmpty); XCTAssertFalse(shown.cells.isEmpty)
            XCTAssertEqual(shown.number, plants.count)
            XCTAssertEqual(shown.ghosts.count, min(12, plants.count))
            for ghost in shown.ghosts { XCTAssertTrue(plants.contains { $0.position == ghost.place }) }
        }
    }
    func testStampedTreeUsesResultingNeighbourHeightsAndStrain() throws {
        for tool in ["land", "hand"] {
            let t = Trial(), r = t.r
            for y in 9...11 { for x in 9...11 { r.land.edit(y * 64 + x) { $0.rise = 4 } } }
            r.land.plant(10 * 64 + 10, .tree, stage: 210, strain: .meadow)
            _ = r.wield(Stroke(tool + ".copy", at: [10.5,10.5], brush: Brush(radius: 1, shape: .square)))
            let stroke = Stroke(tool + ".stamp", at: [30.5,30.5])
            let ghost = try XCTUnwrap(AimWorld(r, names: nil).preview(stroke, style: .ghost).ghosts.first)
            _ = r.wield(stroke)
            let actual = try XCTUnwrap(drawn("god.plant.tree.", r).first { $0.position.x > 20 })
            XCTAssertEqual(ghost.place, actual.position)
            XCTAssertEqual(ghost.place.z, 1); XCTAssertEqual(ghost.plant?.biome, .meadow)
        }
    }

    func testSpawnHoverNeverPointsToAWanderingMember() throws {
        let t = Trial(), r = t.r, hand = r.part(HandDomain.self)
        let a = try XCTUnwrap(hand.bring("sheep", at: [12,12], nil, r))
        let make = try XCTUnwrap(r.souls[a]?[.make])
        let stroke = Stroke("hand.spawn.sheep", at: [13,12])
        r.groups[make]?.middle = [45,45]
        XCTAssertNil(hand.foretell(stroke, r))
        XCTAssertTrue(hand.marks(r).isEmpty)
        r.groups[make]?.middle = [14,12]
        XCTAssertEqual(hand.foretell(stroke, r), "Joins \(try XCTUnwrap(r.groups[make]).name).")
        XCTAssertTrue(hand.marks(r).isEmpty)
    }

    @MainActor func testPointerStocksTheHerdItShows() throws {
        let h = HandPicture(), s = h.session, r = try XCTUnwrap(s.desk.realm), p = CGPoint(x: 240, y: 202)
        let tile = try XCTUnwrap(r.land.index(h.centre))
        r.land.edit(tile) { $0.biome = .meadow }
        try h.take("life.stock"); h.send(.mouseMoved, p); h.step()
        var prior: [SIMD3<Float>] = []
        for _ in 0..<2 {
            let shown = try XCTUnwrap(s.aimFrame()).footprint.ghosts
            XCTAssertTrue([2, 5].contains(shown.count))
            XCTAssertNotEqual(shown.map(\.place), prior)
            prior = shown.map(\.place)
            let n = h.people.rows
            h.click(p)
            XCTAssertEqual(h.people.rows, n + shown.count)
            for (i, ghost) in shown.enumerated() {
                let b = try XCTUnwrap(h.people.being(n + i))
                XCTAssertEqual(b.kind, ghost.kind); XCTAssertEqual(b.look, ghost.look)
                XCTAssertLessThan(simd_distance(ghost.place, b.place), 0.05)
            }
        }
    }

    @MainActor func testPointerHitsTheHeadNotTheTileBehindIt() async throws {
        let h = HandPicture(), s = h.session, r = try XCTUnwrap(s.desk.realm)
        // Use a jointed figure in the realm wardrobe; the app supplies the human.
        let a = try XCTUnwrap(r.create("elf", at: h.centre) { $0.name = "Ada" })
        let b = try XCTUnwrap(h.people.being(a))
        let row = CrowdBody(kind: b.kind.rawValue, look: b.look, generation: UInt8(truncatingIfNeeded: a.generation))
        let pose = try XCTUnwrap(Silhouette.pose(row))
        let head = try XCTUnwrap(pose.boxes.max { $0.high.z < $1.high.z })
        let tip = h.project(b.place + (head.low + head.high) / 72)
        let spot = try XCTUnwrap(s.host.spot(tip)), tile = spot.ground
        var cut = row; cut.flags = 32
        XCTAssertNotNil(Silhouette.pick(spot) { $0(Int(a.index), row, b.place) })
        XCTAssertNil(Silhouette.pick(spot) { $0(Int(a.index), cut, b.place) })
        XCTAssertFalse(try XCTUnwrap(Silhouette.pose(cut)).boxes.isEmpty, "the legs remain")
        let other = try XCTUnwrap(r.create("elf", at: tile) { $0.name = "Bo" })
        h.rows = [(Int(other.index), row, SIMD3(tile,0)), (Int(a.index), row, b.place)]
        for _ in 0..<8 { h.step() }
        h.send(.mouseMoved, tip)
        let frame = try XCTUnwrap(s.aimFrame())
        XCTAssertEqual(frame.spot.seat?.row, Int(a.index)); XCTAssertEqual(frame.label, "Ada"); XCTAssertNotNil(frame.target)
        h.click(tip)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertEqual(s.subject, .being(a))
        s.close()
        h.send(.leftMouseDown, CGPoint(x: tip.x-3, y: tip.y-3), shift: true)
        h.send(.leftMouseDragged, CGPoint(x: tip.x+3, y: tip.y-3), shift: true)
        h.send(.leftMouseDragged, CGPoint(x: tip.x+3, y: tip.y+3), shift: true)
        h.send(.leftMouseUp, CGPoint(x: tip.x-3, y: tip.y+3), shift: true)
        h.step(); XCTAssertTrue(s.desk.view.chosen.isEmpty, "Only brushed the head")
        let feet = h.project(b.place)
        h.send(.leftMouseDown, CGPoint(x: feet.x-40, y: tip.y-8), shift: true)
        h.send(.leftMouseDragged, CGPoint(x: feet.x+40, y: tip.y-8), shift: true)
        h.send(.leftMouseDragged, CGPoint(x: feet.x+40, y: feet.y+12), shift: true)
        h.send(.leftMouseUp, CGPoint(x: feet.x-40, y: feet.y+12), shift: true)
        h.step(); XCTAssertEqual(s.desk.view.chosen, [a])
        s.desk.choose([]); s.refresh()
        try h.take("hand.kill"); h.send(.mouseMoved, tip)
        try h.picture("target", try XCTUnwrap(s.aimFrame()))
        try h.take("hand.spawn.sheep")
        let n = h.people.rows
        for (type, flags) in [(NSEvent.EventType.leftMouseDown, NSEvent.ModifierFlags.control), (.leftMouseUp, [])] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: h.pad.convert(tip, to: nil),
                                                        modifierFlags: flags, timestamp: 2, windowNumber: h.window.windowNumber,
                                                        context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { h.pad.mouseDown(with: event) } else { h.pad.mouseUp(with: event) }
        }
        h.step()
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertEqual(s.wheel?.subject, .being(a), "Control-click asks what to do with somebody")
        XCTAssertEqual(s.power?.id, "hand.spawn.sheep"); XCTAssertEqual(h.people.rows, n)
        s.wheel = nil; s.close(); try h.take("hand.kill")
        h.send(.mouseMoved, CGPoint(x: 10,y: 20))
        let empty = try XCTUnwrap(s.aimFrame()); XCTAssertNil(empty.target); XCTAssertEqual(empty.label, "Point at somebody")
        h.click(tip); XCTAssertFalse(r.isAlive(a)); XCTAssertTrue(r.isAlive(other))
    }

    @MainActor func testPointerShowsGliderAndMarbleBounces() throws {
        let h = HandPicture(), s = h.session, p = CGPoint(x: 240, y: 202)
        try h.take("land.gliderUp"); h.send(.mouseMoved, p)
        let frame = try XCTUnwrap(s.aimFrame())
        XCTAssertFalse(frame.small)
        let cells = frame.footprint.cells.map(\.0).sorted()
        XCTAssertEqual(cells.count, 5)
        h.click(p)
        let land = try XCTUnwrap(s.desk.realm).land
        XCTAssertEqual(land.tiles.indices.filter { land[$0].cover == .gliderUp }, cells)
        try h.take("ruin.marble")
        h.send(.leftMouseDown, p); h.send(.leftMouseDragged, CGPoint(x: 132,y: 202))
        let impacts = try XCTUnwrap(s.aimFrame()).footprint.impacts
        XCTAssertEqual(impacts.map(\.1), [1.5, 1.5, 1.5, 4])
        XCTAssertTrue(zip(impacts, impacts.dropFirst()).allSatisfy { $0.0.x < $1.0.x })
    }

    @MainActor func testPointerBrushGhostImpactAndCost() throws {
        let h = HandPicture(), s = h.session, p = CGPoint(x: 240, y: 202)
        try h.take("towns.raise.house"); h.send(.mouseMoved,p)
        let house = try XCTUnwrap(s.aimFrame()), g = try XCTUnwrap(house.footprint.ghosts.first)
        XCTAssertNil(g.failure); try h.picture("house", house); h.click(p)
        let building = try XCTUnwrap(s.desk.realm?.structures.values.first { $0.kind == "house" })
        XCTAssertEqual(building.middle, SIMD2(g.place.x,g.place.y))
        h.centre = [17.25,17.5]; try h.take("land.water")
        let small = try XCTUnwrap(s.aimFrame()); XCTAssertTrue(small.small); XCTAssertEqual(small.footprint.cells.count, 1)
        try h.picture("brush1", small)
        s.brush.radius = 4; h.unit = 23
        let wide = try XCTUnwrap(s.aimFrame()); XCTAssertFalse(wide.small)
        XCTAssertEqual(wide.footprint.cells.map(\.0), wide.world.land.under(wide.spot.ground, s.brush))
        try h.picture("brush9", wide)
        s.brush.shape = .spray
        let spray = try XCTUnwrap(s.aimFrame()); h.click(p)
        let changed = try XCTUnwrap(s.desk.realm).land.tiles.indices.filter { s.desk.realm!.land[$0].water != spray.world.land[$0].water }
        XCTAssertEqual(changed, spray.footprint.cells.map(\.0))
        s.brush = Brush(radius: 0); try h.take("ruin.thumper")
        let bomb = try XCTUnwrap(s.aimFrame()); XCTAssertEqual(bomb.footprint.impacts.first?.1, Bomb.all["thumper"]?.radius)
        try h.picture("bomb", bomb)
        try h.take("towns.raise.dock"); h.unit = 44
        let blocked = try XCTUnwrap(s.aimFrame()); XCTAssertNotNil(blocked.footprint.why); XCTAssertNotNil(blocked.footprint.ghosts.first?.failure)
        try h.picture("impossible", blocked)
        try h.take("hand.spawn.sheep")
        var rendered = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for i in 0..<300 {
            h.send(.mouseMoved, CGPoint(x: 180 + i % 120, y: 200 + i % 8))
            if let model = s.aimFrame()?.footprint.ghosts.first, Silhouette.sprite(model) != nil { rendered += 1 }
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 300e6
        XCTAssertEqual(rendered,300); XCTAssertLessThan(ms,2); print("AIM mouse event + preview + sprite ms/frame \(ms)")
    }

    func testEveryPowerHasAnAim() throws {
        let list = Dictionary(grouping: Realm.powers, by: \.aim)
        let report = AimStyle.allCases.map { style in "\(style.rawValue): " + (list[style] ?? []).map(\.id).sorted().joined(separator: ", ") }.joined(separator: "\n")
        for p in Realm.powers {
            if p.id.hasPrefix("hand.spawn.") || p.id.hasPrefix("towns.raise.") { XCTAssertEqual(p.aim,.ghost,p.id) }
            if p.use == .pair { XCTAssertEqual(p.aim,.pair,p.id) }
            if p.use == .instant || p.use == .toggle { XCTAssertEqual(p.aim,.none,p.id) }
            else { XCTAssertNotEqual(p.aim,.none,p.id) }
        }
        print(report)
        if let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] { try report.write(to: URL(filePath: folder).appending(path: "aim-powers.txt"), atomically: true, encoding: .utf8) }
    }
    /// As one stroke, whatever it does.
    func stroke(_ t: Trial, _ s: Stroke = Stroke("land.none"), _ f: () -> Void) { t.r.beforehand(s); f(); t.r.afterwards(s) }

    func testTheErasedComeBackAsThemselves() throws { let t = Trial(), a = t.r.create("human", at: [9, 9]) { $0.name = "Ada"; $0.traits = ["greedy"] }!, b = t.r.create("human", at: [12, 9]) { $0.name = "Bo"; $0.isFavourite = true }!, v = t.r.found(.village, "Rackham", by: a)
        for x in [a, b] { t.r.join(x, .village, v) }; t.r.souls[b]!.lover = a; t.r.souls[a]!.lover = b; t.r.feel(b, for: a, 0.9); let n = t.r.ref(); t.r.items[n] = Item(id: n, kind: "sword", slot: .weapon, name: "Tin Opener", material: "copper", holder: .ground(0)); t.r.give(n, to: a)
        stroke(t) { t.r.groups[v]!.name = "Rackham"; t.r.erase(a) }; XCTAssertNil(t.r.souls[a]); XCTAssertNil(t.r.items[n]); XCTAssertEqual(t.r.undo(), "Taken back.")
        let c = try XCTUnwrap(t.r.souls.first { $0.value.name == "Ada" }?.key); XCTAssertEqual(t.r.place(c), [9, 9]); XCTAssertTrue(t.r.has(c, "greedy")); XCTAssertEqual(t.r.souls[b]!.lover, c, "Bo still loves the one who came back"); XCTAssertEqual(t.r.souls[b]!.feelings, [c: 0.9]); XCTAssertEqual(Set(t.r.members[v]!), [b, c]); XCTAssertEqual(t.r.items[n]?.holder, .being(c)); XCTAssertEqual(t.r.souls[c]!.items[.weapon], n) }
    func testTheKilledRiseWithTheHealthTheyHad() { let t = Trial(), a = t.r.create("human", at: [9, 9])!; t.r.harm(a, 40, .claw); let was = t.r.people.being(a)!.health; stroke(t) { t.r.harm(a, 500, .hand) }; XCTAssertFalse(t.r.isAlive(a)); _ = t.r.undo(); XCTAssertTrue(t.r.isAlive(a)); XCTAssertEqual(t.r.people.being(a)!.health, was, accuracy: 0.01) }
    func testAnEditDoesNotRaiseWhoeverDiedSince() { let t = Trial(), a = t.r.create("human", at: [9, 9])!; stroke(t) { t.r.gain(a, "greedy") }; t.r.harm(a, 500, .claw); _ = t.r.undo(); XCTAssertFalse(t.r.isAlive(a)) }
    func testAnEndedVillageHasItsPeopleAndLeaderAgain() { let t = Trial(), a = t.r.create("human", at: [9, 9])!, b = t.r.create("human", at: [10, 9])!, v = t.r.found(.village, "Rackham", by: a); for x in [a, b] { t.r.join(x, .village, v) }; t.r.land.owner[70] = v
        stroke(t) { t.r.end(v); t.r.land.owner[70] = 0 }; XCTAssertEqual(t.r.souls[a]![.village], 0); _ = t.r.undo(); XCTAssertEqual(Set(t.r.members[v]!), [a, b]); XCTAssertNil(t.r.groups[v]!.ended); XCTAssertEqual(t.r.groups[v]!.leader, a); XCTAssertEqual(t.r.land.owner[70], v) }
    func testADragIsTakenBackAtOnceAndNeverMoreThanIt() { let t = Trial(); stroke(t) { t.r.land.edit(5) { $0.water = 9 } }; stroke(t) {}; var s = Stroke("land.none"); s.isFirst = false; for i in [70, 71] { stroke(t, s) { t.r.land.edit(i) { $0.water = 9 } } }
        _ = t.r.undo(); XCTAssertEqual(t.r.land[70].water, 0); XCTAssertEqual(t.r.land[71].water, 0); XCTAssertEqual(t.r.land[5].water, 9, "the deed before stays"); _ = t.r.undo(); XCTAssertEqual(t.r.land[5].water, 0) }
    func testWhatOneTouchOfADragMadeAndTheNextChangedIsGone() { let t = Trial(); var g: Ref = 0; stroke(t) { g = t.r.found(.village, "Mistake") }; var s = Stroke("land.none"); s.isFirst = false; stroke(t, s) { t.r.heed(.group(g)); t.r.groups[g]!.name = "Bigger mistake" }; _ = t.r.undo(); XCTAssertNil(t.r.groups[g]) }
    func testNaturalBirthsAreNotTakenBack() { let t = Trial(), a = t.r.create("human", at: [9, 9])!; stroke(t) { t.r.land.edit(5) { $0.water = 9 } }; _ = t.r.undo(); XCTAssertNotNil(t.r.souls[a]) }
    func testWarsAndLawsAreTakenBack() { let t = Trial(), a = t.r.found(.kingdom, "A"), b = t.r.found(.kingdom, "B"); stroke(t) { t.r.setWar(a, b, true); t.r.setAge(.smog) }; _ = t.r.undo(); XCTAssertFalse(t.r.isAtWar(a, b)); XCTAssertEqual(t.r.age, .morning); XCTAssertTrue(t.hamlet.wars.isEmpty) }
}
