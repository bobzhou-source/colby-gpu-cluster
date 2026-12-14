import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityReactivityHitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testPlotTooltipUsesTheHoveredSlotAndIncludesSchedulerContext() throws {
        let (scape, paths, director) = fixture()
        let frame = director.frame(scape: scape, staticPaths: paths, date: now, band: .city, reduceMotion: true)
        let first = try XCTUnwrap(CityWhyText.text(for: .plot("n1-gpu1"), frame: frame, scape: scape, band: .city))
        let second = try XCTUnwrap(CityWhyText.text(for: .plot("n1-gpu2"), frame: frame, scape: scape, band: .city))
        for part in ["train-cats", "alice", "42m left", "17% util", "52°C"] {
            XCTAssertTrue(first.contains(part), first)
        }
        XCTAssertTrue(second.contains("91% util"), second)
        XCTAssertTrue(second.contains("78°C"), second)
        XCTAssertFalse(second.contains("52°C"), second)
        XCTAssertTrue(first.contains("Estimated placement"), first)
        XCTAssertTrue(second.contains("Host only"), second)
        XCTAssertFalse(second.contains("train-cats"), second)
        XCTAssertFalse(second.contains("alice"), second)
        XCTAssertNil(CityWhyText.text(for: .plot("missing"), frame: frame, scape: scape, band: .city))
    }

    func testProvinceHoverUsesThePaintedPlotAndDrawsItsTooltip() throws {
        let (scape, paths, director) = fixture()
        let date = now
        let sample = CityPalette.sample(t: 0.5)
        let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .province,
                                   reduceMotion: true, sample: sample)
        let plot = try XCTUnwrap(scape.plots.first { $0.id == "n1-gpu1" })
        let viewport = CGSize(width: 240, height: 155)
        let focus = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, 1)
        let scale: CGFloat = 0.52
        let camera = CityCamera(scale: scale, translation: CGSize(width: 120 - scale * focus.x, height: 78 - scale * focus.y))
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true, renderStyle: .sprites)
        let hits = CitySceneHitSink()
        func render(hover: CGPoint?, avoiding hud: [CGRect] = []) throws -> Data {
            let picture = Canvas { context, size in
                renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: sample,
                                         palette: AppTheme.graphite.palette, camera: camera, band: .province,
                                         frame: frame, refreshState: .fresh, hoverPoint: hover, selectedPlotID: nil,
                                         bubble: nil, hitSink: hits, tooltipHUD: hud)
            }
            .frame(width: viewport.width, height: viewport.height)
            let image = try XCTUnwrap(ImageRenderer(content: picture).cgImage)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        let unhovered = try render(hover: nil)
        let scan = stride(from: -14, through: 14, by: 2)
        let pointer = try XCTUnwrap(scan.lazy.flatMap { dy in
            scan.lazy.map { dx in CGPoint(x: 120 + dx, y: 78 + dy) }
        }.first { hits.target(at: $0) == .plot(plot.id) })
        let tooltip = try XCTUnwrap(CityWhyText.text(for: .plot(plot.id), frame: frame, scape: scape, band: .province))
        XCTAssertTrue(tooltip.contains("1 running"), tooltip)
        let hovered = try render(hover: pointer)
        let overlaidControl = CGRect(x: pointer.x - 4, y: pointer.y - 4, width: 8, height: 8)
        let blocked = try render(hover: pointer, avoiding: [overlaidControl])
        func changedBytes(_ image: Data) -> Int {
            zip(unhovered, image).reduce(into: 0) { if $1.0 != $1.1 { $0 += 1 } }
        }
        let visibleDelta = changedBytes(hovered)
        XCTAssertGreaterThan(visibleDelta, 500, "The tooltip must paint an opaque plate, not a cursor-sized change")
        XCTAssertLessThan(changedBytes(blocked) * 5, visibleDelta,
                          "Hovering a HUD control must not paint the plot tooltip")
    }

    func testQueueAndStreetTargetsExplainTheirOwnActivity() throws {
        let (scape, paths, director) = fixture()
        let date = now.addingTimeInterval(4)
        // Test the open queue, not the fully booked fixture's evacuation.
        let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: true,
                                   moodOverride: director.mood.withWeatherTier(.calm), fantasyShowcase: .golemWard)
        func reason(_ target: CityHitTarget) throws -> String {
            try XCTUnwrap(CityWhyText.text(for: target, frame: frame, scape: scape, band: .city), "\(target)")
        }
        let queued = try XCTUnwrap(frame.agents.first { $0.pendingJobID == "q1" })
        XCTAssertEqual(queued.id, director.crewLedger.crews["q1"]?.members.first)
        let waiter = try reason(.agent(queued.id))
        XCTAssertTrue(waiter.contains("Resources"), waiter)
        let commute = try XCTUnwrap(frame.vehicles.commuteByPlotID["n1-gpu1"]?.first)
        let commuteText = try reason(.commuteCar(commute.id))
        for part in ["n1", "94883", "alice"] { XCTAssertTrue(commuteText.contains(part), commuteText) }
        let queueText = try reason(.queuedCar("commuter-q1"))
        XCTAssertTrue(queueText.contains("q1") && queueText.contains("Resources"), queueText)
        let campText = try reason(.campground(0))
        XCTAssertTrue(campText.contains("1 GPU + 1 CPU") && campText.contains("Resources"), campText)
        XCTAssertEqual(try reason(.worksGate), "1 CPU job queued · Priority")
        XCTAssertEqual(try reason(.duck(0)), "Duck · drifting downriver")
        XCTAssertEqual(try reason(.activity(.kite)), "Kite · catching the breeze")
        XCTAssertEqual(try reason(.activity(.ballGame)), "Ball game · playing catch")
        XCTAssertEqual(try reason(.activity(.gardening)), "Gardening · tending the sprouts")
    }

    func testLandmarkReasonsReflectClickReactionsAndLiveCoreLoad() throws {
        let (scape, paths, director) = fixture()
        director.triggerKaijuRoar(at: now)
        director.triggerUFOInvestigate(at: now)
        director.triggerBalloonBurner(at: now)
        let frame = director.frame(scape: scape, staticPaths: paths, date: now.addingTimeInterval(0.3), band: .province, reduceMotion: true)
        func reason(_ target: CityHitTarget) -> String? {
            CityWhyText.text(for: target, frame: frame, scape: scape, band: .province)
        }
        XCTAssertEqual(reason(.kaiju), "Saluting a visitor")
        // A fully booked cluster storms, so risen Cthulhu draws the golem's ward.
        XCTAssertEqual(reason(.titan), "Moss Golem · warding against risen Cthulhu, the storm")
        XCTAssertEqual(reason(.ufo), "Investigating a visitor signal")
        XCTAssertEqual(reason(.balloon), "Balloon · firing the burner")
        XCTAssertTrue(["Moored at the dock", "Crossing the river"].contains(try XCTUnwrap(reason(.ferry))))
    }

    func testTelemetryFurniturePeopleAndPickupCanBePickedFromThePaintedPass() throws {
        let running = ClusterJob(id: "42", user: "alice", name: "render sweep", state: "RUNNING", elapsedSeconds: 3_000,
                                 limitSeconds: 3_600, remainingSeconds: 600, nodeList: "n[1-2]", reason: "")
        func gpu(_ name: String, used: Bool) -> ClusterNode {
            .init(name: name, gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 1, used: used ? 1 : 0)],
                  state: used ? "ALLOCATED" : "IDLE", status: used ? .busy : .idle,
                  stateLabel: used ? "Allocated" : "Idle", jobs: used ? [running] : [])
        }
        let pending = [
            PendingJob(id: "43", user: "bob", name: "merge", reason: "Dependency", limitSeconds: nil,
                       dependency: "afterok:42"),
            PendingJob(id: "44", user: "carol", name: "workshop", reason: "Reservation", limitSeconds: nil,
                       reservation: "workshop"),
        ]
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [gpu("n1", used: true), gpu("n2", used: true), gpu("n3", used: false)],
                                       pending: pending, reservationNodes: ["workshop": ["n3"]])
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        let identity = ClusterIdentity(clusterUsername: "alice", localUsername: "local-test")
        let device = GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 4, memoryUsedMiB: 95,
                                        memoryTotalMiB: 100, powerDrawWatts: 210, temperatureCelsius: 54)
        for offset in [0.0, 15, 30] {
            let date = now.addingTimeInterval(offset)
            let telemetry = GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [device])])
            world.reconcile(scape: scape, date: date, reduceMotion: true, identity: identity,
                            observation: WorldObservation(snapshot: snapshot, telemetry: telemetry))
        }
        let date = now.addingTimeInterval(30)
        let band = ZoomBand.city
        let sample = CityPalette.sample(t: 0.5)
        let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: band, reduceMotion: true,
                                moodOverride: world.mood.withWeatherTier(.calm), sample: sample,
                                fantasyShowcase: .golemWard)
        let source = try XCTUnwrap(scape.plots.first { $0.node.name == "n1" })
        let reserved = try XCTUnwrap(scape.plots.first { $0.node.name == "n3" })
        let trucks = frame.vehicles.commuteByPlotID[source.id] ?? []
        let truck = try XCTUnwrap(trucks.first { $0.kind == .service(packing: true) })
        let worker = try XCTUnwrap(frame.agents.first { $0.plotID == source.id && $0.activity == .telemetry && $0.archetype == .worker })
        let courier = try XCTUnwrap(frame.agents.first { $0.plotID == source.id && $0.activity == .telemetry && $0.archetype == .courier })
        let front = try XCTUnwrap(paths.placement.telemetryFrontages[source.id])
        let reservation = try XCTUnwrap(paths.placement.telemetryFrontages[reserved.id])
        XCTAssertEqual(frame.directives.telemetry.queue["44"]?.targetPlotIDs, [reserved.id])
        let stage = reservation.stanchions ?? reservation.staging
        XCTAssertGreaterThan(hypot(worker.x - courier.x, worker.y - courier.y), 0.40)

        // Frame the roof as well as the sidewalk; a fixed offset above the
        // frontage can cut the tall H200 roof entirely out of the canvas.
        let destination = try XCTUnwrap(scape.plots.first { $0.node.name == "n2" })
        let sourceBounds = try XCTUnwrap(paths.renderBoundsByPlotID[source.id])
        let destinationBounds = try XCTUnwrap(paths.renderBoundsByPlotID[destination.id])
        let foot = IsoProjection.project(front.staging.x, front.staging.y, front.staging.z)
        let pickup = IsoProjection.project(truck.x, truck.y, truck.surfaceZ)
        let bounds = sourceBounds.union(destinationBounds)
            .union(CGRect(x: foot.x - 1, y: foot.y - 1, width: 2, height: 2))
            .union(CGRect(x: pickup.x - 1, y: pickup.y - 1, width: 2, height: 2))
            .insetBy(dx: -24, dy: -45)
        let scale: CGFloat = 1.5
        let size = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
        let focus = CGPoint(x: bounds.midX, y: bounds.midY)
        let camera = centeredCamera(at: focus, size: size, scale: scale)
        let hits = try renderHits(scape: scape, paths: paths, frame: frame, camera: camera,
                                  size: size, date: date, sample: sample, band: band)
        let expected: [(CityHitTarget, [String])] = [
            (.telemetryProp(.dispatchCrates, plotID: source.id), ["Dispatch crates", "n1", "10m"]),
            (.telemetryProp(.vramTank, plotID: source.id), ["VRAM tank", "95% VRAM", "OOM risk"]),
            (.telemetryProp(.releaseBeacon, plotID: source.id), ["Release beacon", "10m"]),
            (.telemetryProp(.ownPennant, plotID: source.id), ["Own job pennant", "n1"]),
            (.agent(worker.id), ["Stalled worker", "n1", "Sustained low GPU utilization"]),
            (.agent(courier.id), ["Dependency courier", "n1", "Job 43"]),
        ]
        for (target, parts) in expected {
            XCTAssertNoThrow(try assertPaintedHit(target, containing: parts, hits: hits, scape: scape, frame: frame,
                                                 size: size, band: band), "\(target)")
        }

        XCTAssertTrue(truck.parked, "This dispatch berth lies behind a pavilion")
        try assertPaintedHit(.commuteCar(truck.id), id: "locator-car-\(truck.id)",
                             containing: ["Dispatch pickup", "n1", "10m"], hits: hits,
                             scape: scape, frame: frame, size: size, band: band)
        let pickupBody = try XCTUnwrap(hits.entities.first { $0.id == "car-\(truck.id)" })
        XCTAssertEqual(hits.target(at: CGPoint(x: pickupBody.visualBounds.midX, y: pickupBody.visualBounds.midY)), .plot(source.id),
                       "The facade retains the click; the locator is separate from the hidden truck")

        let reservedFocus = IsoProjection.project(stage.x, stage.y, stage.z)
        let reservedSize = CGSize(width: 180, height: 140)
        let reservedCamera = centeredCamera(at: reservedFocus, size: reservedSize, scale: 1.5)
        let reservedHits = try renderHits(scape: scape, paths: paths, frame: frame, camera: reservedCamera,
                                          size: reservedSize, date: date, sample: sample, band: band)
        try assertPaintedHit(.telemetryProp(.reservationStanchions, plotID: reserved.id), id: "locator-telemetry-\(reserved.id)-reserved",
                             containing: ["Reservation stanchions", "n3", "Job 44"], hits: reservedHits,
                             scape: scape, frame: frame, size: reservedSize, band: band)
        let reservationBody = try XCTUnwrap(reservedHits.entities.first { $0.id == "telemetry-\(reserved.id)-reserved" })
        XCTAssertEqual(reservedHits.target(at: CGPoint(x: reservationBody.visualBounds.midX, y: reservationBody.visualBounds.midY)),
                       .titan, "The golem crosses the center of this berth; the locator must not steal its painted pixels")
        let viewport = CGRect(origin: .zero, size: size)
        let arc = try XCTUnwrap(hits.entities.first { $0.hitTarget == .telemetryLink("42") })
        let midpoint = try XCTUnwrap(hits.bubbleAnchor(for: .telemetryLink("42"), entityID: arc.id, viewport: viewport))
        XCTAssertEqual(hits.target(at: midpoint), .telemetryLink("42"))
        XCTAssertNotEqual(hits.target(at: CGPoint(x: midpoint.x, y: arc.visualBounds.minY + 1)), .telemetryLink("42"),
                          "Open air above the arc is not part of its hit target")
    }

    func testPierTicketBoothAndEveryExposedAbyssMonolithHaveDistinctHits() throws {
        let snapshot = CityRenderHarness.demoSnapshot(date: now)
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: now, reduceMotion: true)
        let sample = CityPalette.sample(t: 0.5)
        let frame = world.frame(scape: scape, staticPaths: paths, date: now, band: .city, reduceMotion: true,
                                sample: sample, fantasyShowcase: .cthulhu)
        let cthulhu = try XCTUnwrap(frame.fantasy.cthulhu)
        XCTAssertGreaterThanOrEqual(cthulhu.monoliths.count, 3)

        let size = CGSize(width: 520, height: 380)
        let port = CityVoxelWaterfront.pivot
        let portCamera = centeredCamera(at: IsoProjection.project(port.x, port.y), size: size, scale: 1.8)
        let portHits = try renderHits(scape: scape, paths: paths, frame: frame, camera: portCamera,
                                      size: size, date: now, sample: sample, band: .city)
        let status = switch frame.vehicles.ferry.portCall {
        case .docked: "boarding"
        case .crossing: "crossing"
        case .diverted: "diverted"
        }
        try assertPaintedHit(.ferryPier, id: "ferry-port", containing: ["Ferry pier", status], hits: portHits,
                             scape: scape, frame: frame, size: size, band: .city)
        try assertPaintedHit(.ferryTicketBooth, containing: ["Ferry ticket booth", status], hits: portHits,
                             scape: scape, frame: frame, size: size, band: .city)

        let rockBounds = cthulhu.monoliths.reduce(CGRect.null) { union, rock in
            let rect = rock.footprint
            return union.union(CityWorldBox(x: rect.minX, y: rect.minY, w: rect.width, d: rect.height,
                                           z0: CityWaterline.surfaceZ, z1: CityWaterline.surfaceZ + rock.height).projectedBounds)
        }.insetBy(dx: -16, dy: -16)
        let focus = CGPoint(x: rockBounds.midX, y: rockBounds.midY)
        let scale = min(1.5, size.width / rockBounds.width, size.height / rockBounds.height)
        let camera = centeredCamera(at: focus, size: size, scale: scale)
        let hits = try renderHits(scape: scape, paths: paths, frame: frame, camera: camera,
                                  size: size, date: now, sample: sample, band: .city)
        for index in cthulhu.monoliths.indices {
            XCTAssertNoThrow(try assertPaintedHit(.abyssMonolith, id: "abyss-monolith-\(index)",
                                                 containing: ["Abyss monolith", "Cthulhu risen"], hits: hits, scape: scape,
                                                 frame: frame, size: size, band: .city), "Monolith \(index)")
        }
    }

    func testCPUHitMovesFromFloatingDeckToCrashedSite() throws {
        let size = CGSize(width: 420, height: 320)
        let sample = CityPalette.sample(t: 0.5)
        let band = ZoomBand.city
        var activeBubble: CGPoint?
        var activeCamera: CityCamera?
        for crashed in [false, true] {
            let cpu = ClusterNode(name: "c1", gres: [], state: crashed ? "DOWN" : "MIXED",
                                  status: crashed ? .drain : .partial, stateLabel: crashed ? "Down" : "Mixed",
                                  jobs: [], cpu: .init(total: 64, allocated: crashed ? 0 : 32), kind: .cpu)
            let snapshot = ClusterSnapshot(generatedAt: now, nodes: [], pending: [], cpuNodes: [cpu])
            let scape = CityScape.build(snapshot: snapshot)
            let paths = CitySceneStaticPaths(scape: scape)
            let plot = try XCTUnwrap(scape.plots.first(where: \.isCivic))
            let world = CityWorldSimulation()
            world.reconcile(scape: scape, date: now, reduceMotion: true)
            let frame = world.frame(scape: scape, staticPaths: paths, date: now, band: band, reduceMotion: true,
                                    sample: sample, fantasyShowcase: .golemWard)
            let pose = try XCTUnwrap(frame.sitePoses[plot.id])
            XCTAssertEqual(pose.powered, !crashed)
            let footprint = pose.site.footprint
            let deck = IsoProjection.project(footprint.midX, footprint.midY, pose.deckZ)
            let camera = activeCamera ?? centeredCamera(at: deck, size: size, scale: 1.5)
            let hits = try renderHits(scape: scape, paths: paths, frame: frame, camera: camera,
                                      size: size, date: now, sample: sample, band: band)
            try assertPaintedHit(.civicIsland(plot.id), id: "island.\(plot.id)",
                                 containing: [crashed ? "Crashed CPU site" : "Floating CPU site", "/64 cores"],
                                 hits: hits, scape: scape, frame: frame, size: size, band: band)
            let bubble = try XCTUnwrap(hits.bubbleAnchor(for: .civicIsland(plot.id), entityID: "island.\(plot.id)",
                                                        viewport: CGRect(origin: .zero, size: size)))
            if let activeBubble {
                XCTAssertGreaterThan(bubble.y, activeBubble.y + 20, "The click bubble follows the dropped hull")
            } else {
                activeBubble = bubble
                activeCamera = camera
            }
        }
    }

    private func centeredCamera(at focus: CGPoint, size: CGSize, scale: CGFloat) -> CityCamera {
        CityCamera(scale: scale, translation: CGSize(width: size.width / 2 - scale * focus.x,
                                                      height: size.height / 2 - scale * focus.y))
    }

    private func renderHits(scape: CityScape, paths: CitySceneStaticPaths, frame: CityFrameState,
                            camera: CityCamera, size: CGSize, date: Date, sample: CityPalette.Sample,
                            band: ZoomBand) throws -> CitySceneHitSink {
        let hits = CitySceneHitSink()
        let stages = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, CityDensity.stageCount) })
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true, densityStages: stages)
        let picture = Canvas { context, canvasSize in
            renderer.drawLiveOverlay(context: &context, size: canvasSize, date: date, sample: sample,
                                     palette: AppTheme.graphite.palette, camera: camera, band: band, frame: frame,
                                     refreshState: .fresh, hoverPoint: nil, selectedPlotID: nil, bubble: nil, hitSink: hits)
        }.frame(width: size.width, height: size.height)
        _ = try XCTUnwrap(ImageRenderer(content: picture).cgImage)
        return hits
    }

    @discardableResult
    private func assertPaintedHit(_ target: CityHitTarget, id: String? = nil, containing parts: [String],
                                  hits: CitySceneHitSink, scape: CityScape, frame: CityFrameState, size: CGSize,
                                  band: ZoomBand, file: StaticString = #filePath, line: UInt = #line) throws -> CGPoint {
        let viewport = CGRect(origin: .zero, size: size)
        // Probe the art itself, not a minimum-hit-radius halo, through the
        // final ordered sink; a foreground item can make a recorded box unpickable.
        var winningPoint: CGPoint?
        let candidates = hits.entities.filter { $0.hitTarget == target && (id == nil || $0.id == id) }
        var blockers = Set<String>()
        search: for entity in candidates {
            let bounds = entity.visualBounds.intersection(viewport)
            guard !bounds.isEmpty else { continue }
            for y in [0.5, 0.3, 0.7, 0.15, 0.85] {
                for x in [0.5, 0.3, 0.7, 0.15, 0.85] {
                    let point = CGPoint(x: bounds.minX + bounds.width * x, y: bounds.minY + bounds.height * y)
                    if let hit = hits.entity(at: point) {
                        if hit.hitTarget == target, id == nil || hit.id == id {
                            winningPoint = point
                            break search
                        }
                        blockers.insert("\(hit.id) \(String(describing: hit.hitTarget))")
                    }
                }
            }
        }
        let point = try XCTUnwrap(winningPoint,
                                  "No exposed painted hit for \(target) \(id ?? ""); bounds \(candidates.map(\.visualBounds)); blockers \(blockers.sorted())",
                                  file: file, line: line)
        let hit = try XCTUnwrap(hits.target(at: point), file: file, line: line)
        let text = try XCTUnwrap(CityWhyText.text(for: hit, frame: frame, scape: scape, band: band), file: file, line: line)
        for part in parts { XCTAssertTrue(text.contains(part), text, file: file, line: line) }
        return point
    }

    private func fixture() -> (CityScape, CitySceneStaticPaths, CityWorldSimulation) {
        let running = ClusterJob(id: "94883", user: "alice", name: "train-cats", state: "RUNNING", elapsedSeconds: 1_080,
                                 limitSeconds: 3_600, remainingSeconds: 2_520, nodeList: "n1", reason: "")
        let gpu = ClusterNode(name: "n1", gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 2, used: 2)],
                              state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [running])
        let cpu = ClusterNode(name: "c1", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                              cpu: .init(total: 64, allocated: 32), kind: .cpu)
        let gpuPending = PendingJob(id: "q1", user: "carol", name: "embed", reason: "Resources", limitSeconds: 3_600)
        let cpuPending = PendingJob(id: "q2", user: "dave", name: "preprocess", reason: "Priority", limitSeconds: 3_600)
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [gpu], pending: [gpuPending], cpuNodes: [cpu], cpuPending: [cpuPending])
        let devices = [
            GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 17, memoryUsedMiB: 10, memoryTotalMiB: 141,
                               powerDrawWatts: 57, temperatureCelsius: 52),
            GPUDeviceTelemetry(index: 1, name: "H200", utilizationPercent: 91, memoryUsedMiB: 11, memoryTotalMiB: 141,
                               powerDrawWatts: 300, temperatureCelsius: 78),
        ]
        let telemetry = GPUTelemetrySnapshot(sampledAt: now, nodes: ["n1": .init(name: "n1", devices: devices)])
        let scape = CityScape.build(snapshot: snapshot)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: now, reduceMotion: true,
                           identity: ClusterIdentity(clusterUsername: "alice", localUsername: "local-test"),
                           observation: WorldObservation(snapshot: snapshot, telemetry: telemetry))
        return (scape, CitySceneStaticPaths(scape: scape), director)
    }
}
