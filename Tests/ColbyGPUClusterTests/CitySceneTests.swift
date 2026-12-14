import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Observation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CitySceneTests: XCTestCase {
    func testProjectionRoundTripsWorldCoordinatesAndPainterOrderGrowsWithDepth() {
        let xs: [CGFloat] = [-20, 0, 14.5, 50, 96]
        let ys: [CGFloat] = [-10, 0, 20, 44, 90]

        for x in xs {
            for y in ys {
                let roundTripped = IsoProjection.unproject(IsoProjection.project(x, y))
                XCTAssertEqual(roundTripped.x, x, accuracy: 1e-9, "x=\(x), y=\(y)")
                XCTAssertEqual(roundTripped.y, y, accuracy: 1e-9, "x=\(x), y=\(y)")
                XCTAssertGreaterThan(
                    IsoProjection.sortKey(x: x, y: y + 1),
                    IsoProjection.sortKey(x: x, y: y),
                    "Increasing depth must paint nearer objects later."
                )
            }
        }
    }

    func testCityScapePreservesTierAndNameOrderWithoutPlotOrBlockOverlap() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:1
        rtx-01|idle|gpu:RTX:1
        a100-01|idle|gpu:A100:1
        l40s-01|idle|gpu:L40S:1
        l4-beta|idle|gpu:L4:1
        l4-alpha|idle|gpu:L4:1
        mig-beta|idle|gpu:1g.20gb:1
        mig-alpha|idle|gpu:1g.20gb:1
        """))

        XCTAssertEqual(scape.blocks.map { $0.node.name }, ["h200-01", "rtx-01", "a100-01", "l40s-01", "l4-alpha", "l4-beta", "mig-alpha", "mig-beta"])
        XCTAssertEqual(scape.plots.count, 8)
        XCTAssertTrue(scape.localStreets.isEmpty, "single-plot blocks need no interior streets")
        assertNoOverlap(scape)
    }

    func testCityScapeExpandsElevenPlotsAndGroupsThemByNode() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        n10|idle|gpu:A100:2
        n14|idle|gpu:A100:1
        n15|idle|gpu:H200:4
        n16|idle|gpu:RTX:4
        """))

        XCTAssertEqual(scape.plots.count, 11)
        XCTAssertEqual(
            Dictionary(grouping: scape.plots, by: { $0.gres?.profile }).mapValues(\.count),
            ["h200": 4, "rtxpro6000": 4, "a100": 3]
        )
        let productionViewport = CGSize(width: 460, height: 600)
        let sceneBounds = scape.plots
            .map { $0.screenBounds() }
            .reduce(CGRect.null) { $0.union($1) }
        let camera = CityCamera.fitting(worldScreenBounds: sceneBounds, in: productionViewport, margin: 24)
        let renderedSceneRectangle = CGRect(origin: .zero, size: productionViewport).insetBy(dx: 24, dy: 24)
        for plot in scape.plots {
            XCTAssertTrue(
                renderedSceneRectangle.contains(plot.screenBounds(camera: camera)),
                "\(plot.id) must remain inside the production panel viewport after fitting."
            )
        }
        XCTAssertEqual(scape.blocks.map(\.id), ["n15", "n16", "n10", "n14"])
        XCTAssertEqual(scape.plots.map(\.id), [
            "n15-gpu1", "n15-gpu2", "n15-gpu3", "n15-gpu4",
            "n16-gpu1", "n16-gpu2", "n16-gpu3", "n16-gpu4",
            "n10-gpu1", "n10-gpu2", "n14",
        ])
        for block in scape.blocks {
            let plots = scape.plots.filter { $0.node.id == block.node.id }
            XCTAssertEqual(plots.map(\.id), block.plotIDs)
            XCTAssertEqual(plots.count, block.node.totalGPUCount)
            let blockRect = CGRect(x: block.bounds.x, y: block.bounds.y, width: block.bounds.w, height: block.bounds.d)
            XCTAssertTrue(plots.allSatisfy {
                blockRect.contains(CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d))
            })
        }
        assertNoOverlap(scape)
    }

    func testCityScapeExpandsEveryGRESResourceWithStableResourceIDs() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        n10|mix|gpu:A100:1,gpu:1g.20gb:4|gpu:A100:1(IDX:0),gpu:1g.20gb:0(IDX:N/A)
        """))

        XCTAssertEqual(scape.plots.map(\.id), [
            "n10-gpu1",
            "n10-1g.20gb-gpu1", "n10-1g.20gb-gpu2", "n10-1g.20gb-gpu3", "n10-1g.20gb-gpu4",
        ])
        XCTAssertEqual(scape.plots.map { $0.gres?.profile }, ["a100", "mig", "mig", "mig", "mig"])
        XCTAssertEqual(scape.plots.map(\.mode), [.lit, .vacant, .vacant, .vacant, .vacant])
    }


    func testActivityRefreshSkipsZeroCountGRESWithoutDroppingBlocks() throws {
        let initial = try snapshot(sinfo: """
        n10|idle|gpu:A100:1,gpu:1g.20gb:0|gpu:A100:0
        n11|idle|gpu:B200:0|gpu:B200:0
        """)
        let refreshed = try snapshot(sinfo: """
        n10|alloc|gpu:A100:1,gpu:1g.20gb:0|gpu:A100:1
        n11|drain|gpu:B200:0|gpu:B200:0
        """)
        XCTAssertEqual(CityScape.geometrySignature(of: initial), CityScape.geometrySignature(of: refreshed))
        let original = CityScape.build(snapshot: initial)
        let updated = original.updatingActivity(from: refreshed)
        XCTAssertEqual(updated.plots.map(\.id), original.plots.map(\.id))
        XCTAssertEqual(updated.plots.map(\.mode), [.lit])
        let emptyBlock = try XCTUnwrap(updated.blocks.first { $0.node.name == "n11" })
        XCTAssertTrue(emptyBlock.plotIDs.isEmpty)
        XCTAssertEqual(emptyBlock.node.status, .drain)
    }

    func testCityScapeMapsResourceUsageAndDrainedNodesToTheirSceneModes() throws {
        let snapshot = try snapshot(sinfo: """
        idle-01|idle|gpu:H200:1
        partial-01|mix|gpu:A100:1
        drained-01|drain*|gpu:L4:1
        """)
        let plotsByID = Dictionary(uniqueKeysWithValues: CityScape.build(snapshot: snapshot).plots.map { ($0.id, $0) })

        XCTAssertEqual(plotsByID["idle-01"]?.mode, .vacant)
        XCTAssertEqual(plotsByID["partial-01"]?.mode, .lit)
        XCTAssertEqual(plotsByID["drained-01"]?.mode, .closed)
    }

    func testCityScapeKeepsUnknownResourceLotsNeutralAcrossActivityRefresh() throws {
        let nodes = #"{"name":"n10","state":"mixed","gpus":[{"type":"A100","total":3,"used":2},{"type":"1g.20gb","total":4,"used":null}]}"#
        let payload = #"{"schema":"colby-gpu-status/1","nodes":[\#(nodes)],"jobs":[{"id":42,"state":"RUNNING","nodes":["n10"],"elapsed_s":10,"time_limit_s":60}]}"#
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let scape = CityScape.build(snapshot: snapshot)
        XCTAssertEqual(scape.plots.map(\.mode), [.lit, .lit, .vacant, .unknown, .unknown, .unknown, .unknown])
        XCTAssertEqual(CalmCityStyle.buildingState(for: try XCTUnwrap(scape.plots.last)), .unknown)
        XCTAssertEqual(ClusterVitals.build(scape: scape, pendingCount: 0).allocationFraction, 2.0 / 3)

        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: snapshot.generatedAt, reduceMotion: true)
        XCTAssertEqual(scape.plots.flatMap { director.vehicles.commuters(in: $0.id) }.map(\.jobID), ["42"])
        XCTAssertEqual(director.titanWakeTarget, 7.0 / 27, accuracy: 0.0001)

        let complete = payload.replacingOccurrences(of: #""used":null"#, with: #""used":0"#)
        let recovered = try StatusFeedMapper.snapshot(from: Data(complete.utf8))
        let updated = scape.updatingActivity(from: recovered)
        XCTAssertEqual(updated.plots.map(\.id), scape.plots.map(\.id))
        XCTAssertEqual(updated.plots.map(\.mode), [.lit, .lit, .vacant, .vacant, .vacant, .vacant, .vacant])

        let incomplete = #"{"schema":"colby-gpu-status/1","nodes":[\#(nodes)],"incomplete":["capacity.nodes"],"jobs":[]}"#
        let unreliable = try StatusFeedMapper.snapshot(from: Data(incomplete.utf8))
        director.reconcile(
            scape: scape.updatingActivity(from: unreliable),
            date: snapshot.generatedAt.addingTimeInterval(1),
            reduceMotion: false
        )
        XCTAssertTrue(scape.plots.allSatisfy { director.vehicles.commuters(in: $0.id).isEmpty })
        XCTAssertTrue(director.celebrationsByPlot.isEmpty, "Unreported allocation must not masquerade as a release")
    }

    func testCityScapeGeometrySignatureIgnoresActivityUsageJobsAndClosedness() throws {
        let idle = try snapshot(sinfo: """
        h200-01|idle|gpu:H200:2|gpu:H200:0(IDX:N/A)
        a100-01|idle|gpu:A100:1|gpu:A100:0(IDX:N/A)
        """)
        let active = try snapshot(
            sinfo: """
            a100-01|drain*|gpu:A100:1|gpu:A100:0(IDX:N/A)
            h200-01|mix|gpu:H200:2|gpu:H200:1(IDX:0)
            """,
            squeue: """
            101|alice|train-a|RUNNING|00:10:00|01:00:00|1|h200-01|h200-01
            102|bob|train-b|RUNNING|00:20:00|02:00:00|1|h200-01|h200-01
            """
        )

        XCTAssertEqual(CityScape.geometrySignature(of: idle), CityScape.geometrySignature(of: active))
    }

    func testCityScapeGeometrySignatureChangesWhenNodesAreAddedOrRemoved() throws {
        let base = try snapshot(sinfo: """
        h200-01|idle|gpu:H200:2
        a100-01|idle|gpu:A100:1
        """)
        let added = try snapshot(sinfo: """
        h200-01|idle|gpu:H200:2
        a100-01|idle|gpu:A100:1
        l4-01|idle|gpu:L4:1
        """)
        let removed = try snapshot(sinfo: """
        h200-01|idle|gpu:H200:2
        """)

        XCTAssertNotEqual(CityScape.geometrySignature(of: base), CityScape.geometrySignature(of: added))
        XCTAssertNotEqual(CityScape.geometrySignature(of: base), CityScape.geometrySignature(of: removed))
    }

    func testCityScapeUpdatePolicyUsesActivityOnlyForSameGeometrySignature() throws {
        let idle = try snapshot(sinfo: """
        h200-01|idle|gpu:H200:2|gpu:H200:0(IDX:N/A)
        a100-01|idle|gpu:A100:1|gpu:A100:0(IDX:N/A)
        """)
        var active = try snapshot(
            sinfo: """
            h200-01|mix|gpu:H200:2|gpu:H200:1(IDX:0)
            a100-01|alloc|gpu:A100:1|gpu:A100:1(IDX:0)
            """,
            squeue: "201|alice|train-a|RUNNING|00:10:00|01:00:00|1|h200-01|h200-01"
        )
        active.generatedAt = idle.generatedAt.addingTimeInterval(30)

        XCTAssertEqual(
            CityScapeUpdatePolicy.plan(
                current: CityScapeContent(idle),
                next: CityScapeContent(active)
            ),
            .activityOnly
        )
    }

    func testUpdatePolicyPreservesExactCivicAllocationsQueuesAndTopologyWithoutANewTimestamp() throws {
        var node = ClusterNode(name: "works-01", gres: [], state: "mix", status: .partial,
                               stateLabel: "Mixed", jobs: [])
        node.kind = .cpu
        node.cpu = SchedulerAllocation(total: 100, allocated: 51)
        node.memoryMB = SchedulerAllocation(total: 100, allocated: 43)
        var snapshot = ClusterSnapshot(generatedAt: .distantPast, nodes: [], pending: [], cpuNodes: [node])
        let initial = CityScapeContent(snapshot)

        snapshot.cpuNodes[0].cpu = SchedulerAllocation(total: 100, allocated: 52)
        snapshot.cpuNodes[0].memoryMB = SchedulerAllocation(total: 100, allocated: 44)
        XCTAssertEqual(CityScapeUpdatePolicy.plan(current: initial, next: CityScapeContent(snapshot)), .activityOnly)
        let original = CityScape.build(snapshot: ClusterSnapshot(generatedAt: .distantPast, nodes: [], pending: [], cpuNodes: [node]))
        let refreshed = try XCTUnwrap(original.updatingActivity(from: snapshot).plots.first)
        XCTAssertEqual(refreshed.cpuBucket, original.plots.first?.cpuBucket)
        XCTAssertEqual(refreshed.node.cpu?.allocated, 52)
        XCTAssertEqual(refreshed.node.memoryMB?.allocated, 44)

        snapshot.cpuNodes[0].memoryMB = SchedulerAllocation(total: 100, allocated: 96)
        let heavier = CityScapeContent(snapshot)
        XCTAssertEqual(CityScapeUpdatePolicy.plan(current: initial, next: heavier), .activityOnly)

        snapshot.cpuPending.append(PendingJob(id: "42", user: "alice", name: "queue", reason: "Priority", limitSeconds: nil))
        let queued = CityScapeContent(snapshot)
        XCTAssertEqual(CityScapeUpdatePolicy.plan(current: heavier, next: queued), .activityOnly)

        snapshot.cpuNodes[0].cpu = SchedulerAllocation(total: 160, allocated: 52)
        XCTAssertEqual(CityScapeUpdatePolicy.plan(current: queued, next: CityScapeContent(snapshot)), .fullBuild)
    }

    func testCityScapeActivityUpdateFromSnapshotPreservesStaticGeometryAndRefreshesModesAndJobs() throws {
        let idleSnapshot = try snapshot(sinfo: """
        h200-01|idle|gpu:H200:2|gpu:H200:0(IDX:N/A)
        a100-01|idle|gpu:A100:1|gpu:A100:0(IDX:N/A)
        """)
        let idleScape = CityScape.build(snapshot: idleSnapshot)
        let activeSnapshot = try snapshot(
            sinfo: """
            h200-01|mix|gpu:H200:2|gpu:H200:1(IDX:0)
            a100-01|alloc|gpu:A100:1|gpu:A100:1(IDX:0)
            """,
            squeue: """
            201|alice|train-a|RUNNING|00:10:00|01:00:00|1|h200-01|h200-01
            202|bob|train-b|RUNNING|00:20:00|02:00:00|1|a100-01|a100-01
            """
        )

        let updated = idleScape.updatingActivity(from: activeSnapshot)

        assertStaticGeometryEqual(updated, idleScape)
        XCTAssertEqual(updated.runningJobs.map(\.id), ["201", "202"])
        let updatedPlots = Dictionary(uniqueKeysWithValues: updated.plots.map { ($0.id, $0) })
        XCTAssertEqual(updatedPlots["h200-01-gpu1"]?.mode, .lit)
        XCTAssertEqual(updatedPlots["h200-01-gpu2"]?.mode, .vacant)
        XCTAssertEqual(updatedPlots["a100-01"]?.mode, .lit)
        XCTAssertEqual(updatedPlots["h200-01-gpu1"]?.node, activeSnapshot.nodes.first { $0.name == "h200-01" })
        XCTAssertEqual(updatedPlots["a100-01"]?.node, activeSnapshot.nodes.first { $0.name == "a100-01" })
    }

    func testStaticPathInputsRemainModeIndependent() throws {
        let idleScape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:2|gpu:H200:0(IDX:N/A)
        l4-01|idle|gpu:L4:1|gpu:L4:0(IDX:N/A)
        """))
        let closedAndBusyScape = CityScape.build(snapshot: try snapshot(
            sinfo: """
            h200-01|mix|gpu:H200:2|gpu:H200:1(IDX:0)
            l4-01|drain*|gpu:L4:1|gpu:L4:0(IDX:N/A)
            """,
            squeue: "301|alice|train|RUNNING|00:10:00|01:00:00|1|h200-01|h200-01"
        ))

        XCTAssertNotEqual(idleScape.plots.map(\.mode), closedAndBusyScape.plots.map(\.mode))
        assertStaticGeometryEqual(idleScape, closedAndBusyScape)
        XCTAssertEqual(
            CitySceneStaticPaths(scape: idleScape).geometrySignature,
            CitySceneStaticPaths(scape: closedAndBusyScape).geometrySignature
        )
    }

    func testDirectorAnimatesNewJobThenParksItAtItsStreetLevelSpot() throws {
        let idleScape = CityScape.build(snapshot: try snapshot(sinfo: "h200-01|idle|gpu:H200:1"))
        let runningScape = CityScape.build(snapshot: try snapshot(
            sinfo: "h200-01|alloc|gpu:H200:1",
            squeue: "100|alice|train|RUNNING|01:00:00|02:00:00|1|h200-01|h200-01"
        ))
        let director = CityWorldSimulation()
        let initialDate = Date(timeIntervalSince1970: 1_000)
        let arrivalDate = initialDate.addingTimeInterval(10)

        director.reconcile(scape: idleScape, date: initialDate, reduceMotion: false)
        director.reconcile(scape: runningScape, date: arrivalDate, reduceMotion: false)

        let arrivingCar = try XCTUnwrap(director.vehicles.commuters(in: "h200-01").only)
        XCTAssertEqual(arrivingCar.jobID, "100")
        XCTAssertEqual(arrivingCar.plotID, "h200-01")
        guard case let .arriving(start) = arrivingCar.phase else {
            return XCTFail("A newly observed job must commute in.")
        }
        XCTAssertEqual(start, arrivalDate)

        let paths = CitySceneStaticPaths(scape: runningScape)
        let spot = try XCTUnwrap(paths.placement.commuteSpots["h200-01"]?.first)
        func car(at date: Date) throws -> CityVehicle {
            let frame = director.frame(scape: runningScape, staticPaths: paths, date: date, band: .city, reduceMotion: false)
            return try XCTUnwrap(frame.vehicles.commuteByPlotID["h200-01"]?.only)
        }
        let midpoint = try car(at: arrivalDate.addingTimeInterval(1))
        XCTAssertEqual(midpoint.id, arrivingCar.id)
        XCTAssertFalse(midpoint.parked)
        XCTAssertNotEqual(midpoint.worldPosition, spot.center)

        // Lights, STOP signs and the car ahead can hold the trip past its free
        // duration; it still parks within a generous budget.
        var elapsed = 1.0
        while try car(at: arrivalDate.addingTimeInterval(elapsed)).parked == false, elapsed < 60 { elapsed += 0.1 }
        let parked = try car(at: arrivalDate.addingTimeInterval(elapsed))
        XCTAssertEqual(parked.id, arrivingCar.id)
        XCTAssertTrue(parked.parked)
        XCTAssertEqual(parked.worldPosition, spot.center)
        XCTAssertEqual(parked.voxelHeading.direction, spot.heading)
        XCTAssertEqual(parked.surfaceZ, 0)
    }

    func testDirectorSpacesSameDirectionCarsAlongSharedRoute() throws {
        let idleScape = CityScape.build(snapshot: try snapshot(
            sinfo: "h200-01|idle|gpu:H200:2"
        ))
        let runningScape = CityScape.build(snapshot: try snapshot(
            sinfo: "h200-01|alloc|gpu:H200:2",
            squeue: """
            100|alice|train-a|RUNNING|00:10:00|02:00:00|1|h200-01|h200-01
            101|bob|train-b|RUNNING|00:10:00|02:00:00|1|h200-01|h200-01
            """
        ))
        let director = CityWorldSimulation()
        let initialDate = Date(timeIntervalSince1970: 1_000)
        let arrivalDate = initialDate.addingTimeInterval(10)

        director.reconcile(scape: idleScape, date: initialDate, reduceMotion: false)
        director.reconcile(scape: runningScape, date: arrivalDate, reduceMotion: false)

        let paths = CitySceneStaticPaths(scape: runningScape)
        // An occupied bridge can delay the second car at the entry. Sample
        // the actual convoy, not an assumed dispatch time.
        var sharedLane = false
        for tick in 0...150 {
            let frame = director.frame(scape: runningScape, staticPaths: paths,
                                       date: arrivalDate.addingTimeInterval(Double(tick) * 0.1),
                                       band: .city, reduceMotion: false)
            let cars = frame.vehicles.commuteByPlotID.values.flatMap { $0 }
            guard let first = cars.first(where: { frame.vehicles.assets[$0.id]?.jobID == "100" }),
                  let second = cars.first(where: { frame.vehicles.assets[$0.id]?.jobID == "101" }),
                  !first.parked, !second.parked else { continue }
            sharedLane = true
            XCTAssertFalse(first.groundFootprint.intersects(second.groundFootprint), "simultaneous arrivals cannot stack")
        }
        XCTAssertTrue(sharedLane, "Both jobs must travel together, not serialize behind the entire trip")
    }

    func testDirectorDefersArrivalsAtSharedOriginButDeparturesStartAtSeparateSpots() throws {
        let idleScape = CityScape.build(snapshot: try snapshot(
            sinfo: "h200-01|idle|gpu:H200:2"
        ))
        let runningScape = CityScape.build(snapshot: try snapshot(
            sinfo: "h200-01|alloc|gpu:H200:2",
            squeue: """
            100|alice|train-a|RUNNING|00:10:00|02:00:00|1|h200-01|h200-01
            101|bob|train-b|RUNNING|00:10:00|02:00:00|1|h200-01|h200-01
            """
        ))
        let initialDate = Date(timeIntervalSince1970: 1_000)
        let transitionDate = initialDate.addingTimeInterval(10)

        let paths = CitySceneStaticPaths(scape: idleScape)
        func cars(_ director: CityWorldSimulation, scape: CityScape, date: Date) -> [CityVehicle] {
            director.frame(scape: scape, staticPaths: paths, date: date, band: .city,
                           reduceMotion: false).vehicles.commuteByPlotID.values.flatMap { $0 }
        }

        let arrivingDirector = CityWorldSimulation()
        arrivingDirector.reconcile(scape: idleScape, date: initialDate, reduceMotion: false)
        arrivingDirector.reconcile(scape: runningScape, date: transitionDate, reduceMotion: false)
        XCTAssertEqual(cars(arrivingDirector, scape: runningScape, date: transitionDate).count, 1)

        let leavingDirector = CityWorldSimulation()
        leavingDirector.reconcile(scape: runningScape, date: initialDate, reduceMotion: false)
        let parked = cars(leavingDirector, scape: runningScape, date: initialDate)
        XCTAssertEqual(parked.count, 2)
        leavingDirector.reconcile(scape: idleScape, date: transitionDate, reduceMotion: false)
        let departures = cars(leavingDirector, scape: idleScape, date: transitionDate)
        XCTAssertEqual(Set(departures.map(\.id)), Set(parked.map(\.id)))
        for car in departures {
            XCTAssertEqual(car.worldPosition, parked.first { $0.id == car.id }?.worldPosition)
            XCTAssertFalse(car.parked)
        }
    }

    func testDirectorLeavesCarsOrRemovesThemForReducedMotionAndParksInitialJobs() throws {
        let runningScape = CityScape.build(snapshot: try snapshot(
            sinfo: "h200-01|alloc|gpu:H200:1",
            squeue: "100|alice|train|RUNNING|01:00:00|02:00:00|1|h200-01|h200-01"
        ))
        let idleScape = CityScape.build(snapshot: try snapshot(sinfo: "h200-01|idle|gpu:H200:1"))
        let initialDate = Date(timeIntervalSince1970: 1_000)
        let departureDate = initialDate.addingTimeInterval(10)

        let director = CityWorldSimulation()
        director.reconcile(scape: runningScape, date: initialDate, reduceMotion: false)
        let initiallyParked = try XCTUnwrap(director.vehicles.commuters(in: "h200-01").only)
        XCTAssertEqual(initiallyParked.phase, .parked, "Initial jobs must not create an arrival storm.")

        director.reconcile(scape: idleScape, date: departureDate, reduceMotion: false)
        let leavingCar = try XCTUnwrap(director.vehicles.commuters(in: "h200-01").only)
        guard case let .leaving(start) = leavingCar.phase else {
            return XCTFail("A disappeared job must commute out.")
        }
        XCTAssertEqual(start, departureDate)

        let reducedMotionDirector = CityWorldSimulation()
        reducedMotionDirector.reconcile(scape: runningScape, date: initialDate, reduceMotion: false)
        reducedMotionDirector.reconcile(scape: idleScape, date: departureDate, reduceMotion: true)
        XCTAssertTrue(reducedMotionDirector.vehicles.commuters(in: "h200-01").isEmpty, "Reduced motion must remove departing cars immediately.")
    }

    func testCompletedDepartureReleasesTheCarAndItsReservation() throws {
        let runningScape = CityScape.build(snapshot: try snapshot(
            sinfo: "h200-01|alloc|gpu:H200:1",
            squeue: "100|alice|train|RUNNING|01:00:00|02:00:00|1|h200-01|h200-01"
        ))
        let idleScape = CityScape.build(snapshot: try snapshot(sinfo: "h200-01|idle|gpu:H200:1"))
        let initialDate = Date(timeIntervalSince1970: 1_000)
        let departureDate = initialDate.addingTimeInterval(10)
        let director = CityWorldSimulation()

        director.reconcile(scape: runningScape, date: initialDate, reduceMotion: false)
        director.reconcile(scape: idleScape, date: departureDate, reduceMotion: false)
        let paths = CitySceneStaticPaths(scape: idleScape)
        // Drive the departure through traffic until it has left town.
        var date = departureDate
        var frame = director.frame(scape: idleScape, staticPaths: paths, date: date, band: .street, reduceMotion: false)
        while frame.vehicles.commuteByPlotID["h200-01"] != nil, date < departureDate.addingTimeInterval(60) {
            date += 0.1
            frame = director.frame(scape: idleScape, staticPaths: paths, date: date, band: .street, reduceMotion: false)
        }
        XCTAssertNil(frame.vehicles.commuteByPlotID["h200-01"])
        XCTAssertNil(frame.vehicles.assets["h200-01|100"])
        XCTAssertTrue(director.vehicles.commuters(in: "h200-01").isEmpty)
    }

    func testCommutersSurviveProvinceZoomAndKeepStableConvoyOrder() throws {
        let scape = CityScape.build(snapshot: try snapshot(
            sinfo: "h200-01|alloc|gpu:H200:3",
            squeue: """
            102|alice|train-c|RUNNING|01:00:00|02:00:00|1|h200-01|h200-01
            100|alice|train-a|RUNNING|01:00:00|02:00:00|1|h200-01|h200-01
            101|alice|train-b|RUNNING|01:00:00|02:00:00|1|h200-01|h200-01
            """
        ))
        let paths = CitySceneStaticPaths(scape: scape)
        let director = CityWorldSimulation()
        let idle = CityScape.build(snapshot: try snapshot(sinfo: "h200-01|idle|gpu:H200:3"))
        let date = Date(timeIntervalSince1970: 1_000)
        director.reconcile(scape: idle, date: date, reduceMotion: false)
        let arrivingAt = date.addingTimeInterval(10)
        director.reconcile(scape: scape, date: arrivingAt, reduceMotion: false)

        // The convoy enters one car at a time behind the lead; drive the
        // traffic until all three are on the road together.
        var sampleDate = arrivingAt
        var street = director.frame(scape: scape, staticPaths: paths, date: sampleDate, band: .street, reduceMotion: false)
        while street.vehicles.commuteByPlotID.values.joined().count != 3, sampleDate < arrivingAt.addingTimeInterval(30) {
            sampleDate += 0.1
            street = director.frame(scape: scape, staticPaths: paths, date: sampleDate, band: .street, reduceMotion: false)
        }
        let province = director.frame(scape: scape, staticPaths: paths, date: sampleDate, band: .province, reduceMotion: false)
        let returned = director.frame(scape: scape, staticPaths: paths, date: sampleDate, band: .street, reduceMotion: false)
        let cars = scape.plots.flatMap { street.vehicles.commuteByPlotID[$0.id] ?? [] }
        XCTAssertEqual(cars.compactMap { street.vehicles.assets[$0.id]?.jobID }, ["100", "101", "102"])
        XCTAssertEqual(province.vehicles.commuteByPlotID, street.vehicles.commuteByPlotID)
        XCTAssertEqual(province.vehicles.assets, street.vehicles.assets)
        XCTAssertEqual(returned.vehicles.commuteByPlotID, street.vehicles.commuteByPlotID)
    }

    func testActivityRefreshesWhenJobCrossesVisualBoundaryInsideProgressBucket() {
        func content(elapsed: Int = 1_000, remaining: Int = 1_800, siblings: String = "n1") -> CityScapeContent {
            let job = ClusterJob(id: "42", user: "alice", name: "train", state: "RUNNING",
                                 elapsedSeconds: elapsed, limitSeconds: elapsed + remaining,
                                 remainingSeconds: remaining, nodeList: siblings, reason: "")
            let node = ClusterNode(name: "n1", gres: [], state: "ALLOCATED", status: .busy,
                                   stateLabel: "Allocated", jobs: [job])
            return CityScapeContent(ClusterSnapshot(generatedAt: .distantPast, nodes: [node], pending: []))
        }
        let initial = content()
        XCTAssertEqual(CityScapeUpdatePolicy.plan(current: initial, next: content(remaining: 1_799)), .activityOnly)
        XCTAssertEqual(CityScapeUpdatePolicy.plan(current: initial, next: content(siblings: "n1,n2")), .activityOnly)
        XCTAssertEqual(CityScapeUpdatePolicy.plan(current: content(elapsed: 599, remaining: 10_000),
                                                  next: content(elapsed: 600, remaining: 9_999)), .activityOnly)
    }

    func testInBucketProgressRefreshesExactJobTimesWithoutInvalidatingVisualSimulationState() throws {
        let hardware = "h200-01|alloc|gpu:H200:1|gpu:H200:1(IDX:0)"
        let first = try snapshot(sinfo: hardware, squeue: "100|alice|train|RUNNING|00:21:00|01:00:00|1|h200-01|h200-01")
        var poll = try snapshot(sinfo: hardware, squeue: "100|alice|train|RUNNING|00:22:00|01:00:00|1|h200-01|h200-01")
        poll.generatedAt = first.generatedAt.addingTimeInterval(30)
        let current = CityScapeContent(first)
        let next = CityScapeContent(poll)
        XCTAssertEqual(CityScapeUpdatePolicy.plan(current: current, next: next), .activityOnly)
        var timestampOnly = first
        timestampOnly.generatedAt = poll.generatedAt
        XCTAssertEqual(CityScapeUpdatePolicy.plan(current: current, next: CityScapeContent(timestampOnly)), .unchanged)

        let scape = CityScape.build(snapshot: first)
        let updated = scape.updatingActivity(from: poll)
        XCTAssertEqual(updated.plots.first?.node.jobs.first?.elapsedSeconds, 22 * 60)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: first.generatedAt, reduceMotion: false, observation: WorldObservation(snapshot: first))
        withObservationTracking {
            _ = director.vitals
            _ = director.mood
            _ = director.titanWakeTarget
            _ = director.cpuPending
            _ = director.settledStages
            _ = director.densityTransitions
            _ = director.arrivalsByPlot
            _ = director.statusRingsByPlot
            _ = director.celebrationsByPlot
            _ = director.plotPulseByPlot
            _ = director.leafBursts
            _ = director.carHonks
            _ = director.kaijuRoarUntil
            _ = director.titanWinkUntil
        } onChange: {
            XCTFail("A poll with identical city content notified observers")
        }
        director.reconcile(scape: updated, date: poll.generatedAt,
                           reduceMotion: false, observation: WorldObservation(snapshot: poll))
    }

    func testEntryPathsStartAtTheBridgeJoinAndEndAtPlotSidewalks() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:4
        a100-01|idle|gpu:A100:1
        """))
        let streets = scape.roadNetwork.segments.filter(\.hasSidewalks)
        for plot in scape.plots {
            let path = try XCTUnwrap(scape.entryPath(for: plot.id)).map { CGPoint(x: $0.0, y: $0.1) }
            let end = try XCTUnwrap(path.last)
            XCTAssertEqual(path.first, CityBridge.join)
            let slab = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            XCTAssertTrue(slab.insetBy(dx: -1.1, dy: -1.1).contains(end), "\(plot.id) entry is not next to its slab")
            XCTAssertTrue(streets.contains { street in
                let distance: CGFloat
                if street.isHorizontal, (street.a.x...street.b.x).contains(end.x) {
                    distance = abs(end.y - street.a.y)
                } else if street.isVertical, (street.a.y...street.b.y).contains(end.y) {
                    distance = abs(end.x - street.a.x)
                } else {
                    return false
                }
                return distance >= street.half - 0.001
                    && distance <= street.half + CityRoadNetwork.sidewalkWidth(forHalf: street.half) + 0.001
            }, "\(plot.id) entry does not meet a sidewalk")
            for (a, b) in zip(path, path.dropFirst()) {
                XCTAssertFalse(citySegmentIntersects(a, b, slab.insetBy(dx: 0.001, dy: 0.001)), "\(plot.id) entry cuts onto the slab")
            }
        }
    }

    func testPedestrianPathHeadingUsesCurrentSegmentAndReversesOnReturnTravel() {
        let entryPath: [(CGFloat, CGFloat)] = [(0, 0), (10, 0), (10, 10)]
        let routeMetrics = CityWorldDirector.RouteMetrics(entryPath)

        let outboundBeforeTurn = CityRenderer.pedestrianHeading(
            routeMetrics: routeMetrics,
            progress: 0.25,
            isReturning: false
        )
        let outboundAfterTurn = CityRenderer.pedestrianHeading(
            routeMetrics: routeMetrics,
            progress: 0.75,
            isReturning: false
        )
        let returningAfterTurn = CityRenderer.pedestrianHeading(
            routeMetrics: routeMetrics,
            progress: 0.75,
            isReturning: true
        )

        let east = IsoProjection.project(10, 0)
        let origin = IsoProjection.project(0, 0)
        let north = IsoProjection.project(10, 10)

        XCTAssertEqual(outboundBeforeTurn.width, east.x - origin.x, accuracy: 1e-9)
        XCTAssertEqual(outboundBeforeTurn.height, east.y - origin.y, accuracy: 1e-9)
        XCTAssertEqual(outboundAfterTurn.width, north.x - east.x, accuracy: 1e-9)
        XCTAssertEqual(outboundAfterTurn.height, north.y - east.y, accuracy: 1e-9)
        XCTAssertEqual(returningAfterTurn.width, east.x - north.x, accuracy: 1e-9)
        XCTAssertEqual(returningAfterTurn.height, east.y - north.y, accuracy: 1e-9)
    }

    @MainActor
    func testSceneHUDUsesActiveSSHHostAndHidesCommandForLocalFiles() async {
        let store = ClusterStore(fetchSnapshot: { _ in .empty })
        await store.refresh(host: "  research cluster; echo unsafe  ")

        let plot = CityPlot(
            node: ClusterNode(
                name: "a100-01",
                gpuType: "A100",
                profile: "a100",
                vramGB: 80,
                gpuCount: 1,
                state: "idle",
                status: .idle,
                stateLabel: "Idle",
                jobs: []
            ),
            gpuIndex: 1,
            gpuCount: 1,
            x: 0,
            y: 0,
            w: 8,
            d: 6,
            mode: .lit,
            buildings: [],
            hasCrane: false
        )
        let scene = CitySceneView(store: store, palette: AppTheme.graphite.palette)
        XCTAssertTrue(scene.hud(for: plot).showsSSHCommand)

        XCTAssertEqual(
            scene.hud(for: plot).model.command,
            "ssh 'research cluster; echo unsafe' 'sinfo -p gpu -N -h'"
        )
        await store.refresh(source: .localSnapshotFile(path: "/offline-fixture/status.json"))
        XCTAssertFalse(scene.hud(for: plot).showsSSHCommand)
    }

    private func distance(from point: (CGFloat, CGFloat), to street: [(CGFloat, CGFloat)]) -> CGFloat {
        zip(street, street.dropFirst()).map { start, end in
            let dx = end.0 - start.0, dy = end.1 - start.1
            let lengthSquared = dx * dx + dy * dy
            guard lengthSquared > 0 else { return hypot(point.0 - start.0, point.1 - start.1) }
            let t = min(1, max(0, ((point.0 - start.0) * dx + (point.1 - start.1) * dy) / lengthSquared))
            return hypot(point.0 - (start.0 + dx * t), point.1 - (start.1 + dy * t))
        }.min() ?? .greatestFiniteMagnitude
    }
    private func assertNoOverlap(_ scape: CityScape) {
        for (index, plot) in scape.plots.enumerated() {
            let plotRect = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            for other in scape.plots.dropFirst(index + 1) {
                let otherRect = CGRect(x: other.x, y: other.y, width: other.w, height: other.d)
                XCTAssertFalse(plotRect.intersects(otherRect), "\(plot.id) overlaps \(other.id)")
            }
        }
        for (index, block) in scape.blocks.enumerated() {
            let blockRect = CGRect(x: block.bounds.x, y: block.bounds.y, width: block.bounds.w, height: block.bounds.d)
            for other in scape.blocks.dropFirst(index + 1) {
                let otherRect = CGRect(x: other.bounds.x, y: other.bounds.y, width: other.bounds.w, height: other.bounds.d)
                XCTAssertFalse(blockRect.intersects(otherRect), "\(block.id) overlaps \(other.id)")
            }
        }
    }
    private func assertStaticGeometryEqual(_ lhs: CityScape, _ rhs: CityScape, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lhs.plots.map(\.id), rhs.plots.map(\.id), file: file, line: line)
        XCTAssertEqual(lhs.sortedPlots.map(\.id), rhs.sortedPlots.map(\.id), file: file, line: line)
        for (left, right) in zip(lhs.plots, rhs.plots) {
            XCTAssertEqual(left.gpuIndex, right.gpuIndex, file: file, line: line)
            XCTAssertEqual(left.gpuCount, right.gpuCount, file: file, line: line)
            XCTAssertEqual(left.gres?.profile, right.gres?.profile, file: file, line: line)
            XCTAssertEqual(left.gres?.count, right.gres?.count, file: file, line: line)
            XCTAssertEqual(left.x, right.x, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(left.y, right.y, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(left.w, right.w, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(left.d, right.d, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(left.buildings, right.buildings, file: file, line: line)
            XCTAssertEqual(left.hasCrane, right.hasCrane, file: file, line: line)
            XCTAssertEqual(left.trees, right.trees, file: file, line: line)
            XCTAssertEqual(left.shops, right.shops, file: file, line: line)
            XCTAssertEqual(pointSignature(lhs.entryPath(for: left.id)), pointSignature(rhs.entryPath(for: right.id)), file: file, line: line)
        }
        XCTAssertEqual(lhs.blocks.map(\.id), rhs.blocks.map(\.id), file: file, line: line)
        for (left, right) in zip(lhs.blocks, rhs.blocks) {
            XCTAssertEqual(left.district, right.district, file: file, line: line)
            XCTAssertEqual(left.plotIDs, right.plotIDs, file: file, line: line)
            XCTAssertEqual(left.bounds.x, right.bounds.x, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(left.bounds.y, right.bounds.y, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(left.bounds.w, right.bounds.w, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(left.bounds.d, right.bounds.d, accuracy: 1e-9, file: file, line: line)
        }
        XCTAssertEqual(nestedPointSignature(lhs.localStreets), nestedPointSignature(rhs.localStreets), file: file, line: line)
        XCTAssertEqual(pointSignature(lhs.lamps), pointSignature(rhs.lamps), file: file, line: line)
        XCTAssertEqual(pointSignature(lhs.avenue), pointSignature(rhs.avenue), file: file, line: line)
        XCTAssertEqual(lhs.ambientTraffic.routes, rhs.ambientTraffic.routes, file: file, line: line)
        XCTAssertEqual(lhs.bridgeDeck, rhs.bridgeDeck, file: file, line: line)
        XCTAssertEqual(lhs.parkingLots, rhs.parkingLots, file: file, line: line)
        XCTAssertEqual(lhs.parkingBays, rhs.parkingBays, file: file, line: line)
        XCTAssertEqual(pointSignature(lhs.river), pointSignature(rhs.river), file: file, line: line)
        XCTAssertEqual(lhs.plazas, rhs.plazas, file: file, line: line)
    }

    private func pointSignature(_ points: [(CGFloat, CGFloat)]?) -> [String] {
        pointSignature(points ?? [])
    }

    private func pointSignature(_ points: [(CGFloat, CGFloat)]) -> [String] {
        points.map { "\($0.0),\($0.1)" }
    }

    private func nestedPointSignature(_ points: [[(CGFloat, CGFloat)]]) -> [[String]] {
        points.map(pointSignature)
    }

    func testCityScapeExposesPavedInternalLocalStreets() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:4
        l4-01|idle|gpu:L4:2
        """))
        let paths = CitySceneStaticPaths(scape: scape)
        let city = try XCTUnwrap(paths.roadPaint[.city])
        let blockStreets = zip(scape.localStreets, scape.localStreetRoles).compactMap { street, role in role == .block ? street : nil }
        XCTAssertFalse(blockStreets.isEmpty)
        for street in blockStreets {
            let a = try XCTUnwrap(street.first)
            let b = try XCTUnwrap(street.dropFirst().first)
            XCTAssertTrue(city.asphalt.contains(IsoProjection.project((a.0 + b.0) / 2, (a.1 + b.1) / 2)))
        }
    }
    func testStaticSceneRoadPaintCoversTheConnectedNetwork() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:2
        a100-01|idle|gpu:A100:1
        """))
        let paths = CitySceneStaticPaths(scape: scape)
        let city = try XCTUnwrap(paths.roadPaint[.city])

        XCTAssertFalse(scape.arterials.isEmpty)
        XCTAssertFalse(scape.roadNetwork.crosswalks.isEmpty)
        for layer in [city.sidewalk, city.curb, city.asphalt, city.goldDashes, city.goldSolid, city.zebra] {
            XCTAssertFalse(layer.isEmpty)
        }
        // Every boulevard's asphalt lies inside the painted city asphalt.
        for road in scape.arterials where road.kind == .boulevard {
            let start = road.points[0]
            let end = road.points[road.points.count - 1]
            let centre = IsoProjection.project((start.0 + end.0) / 2, (start.1 + end.1) / 2)
            XCTAssertTrue(city.asphalt.contains(centre), "boulevard \(road.points) unpainted")
        }
        let country = try XCTUnwrap(paths.roadPaint[.country])
        XCTAssertFalse(country.asphalt.isEmpty)
        XCTAssertTrue(country.sidewalk.isEmpty)
    }


    func testStaticScenePathsBuildDeterministicallyForAtlasGeometry() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:2
        a100-01|idle|gpu:A100:1
        """))

        let first = CitySceneStaticPaths(scape: scape)
        let second = CitySceneStaticPaths(scape: scape)

        XCTAssertEqual(first.geometrySignature, second.geometrySignature)
        XCTAssertEqual(first.placement, second.placement)
        XCTAssertEqual(first.roadPaint[.city]?.asphalt.boundingRect, second.roadPaint[.city]?.asphalt.boundingRect)
        XCTAssertEqual(first.roadPaint[.city]?.goldDashes.boundingRect, second.roadPaint[.city]?.goldDashes.boundingRect)
    }

    func testPropsAndCarsNeverLandOnActivities() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: Date(timeIntervalSinceReferenceDate: 700_000_000)))
        let paths = CitySceneStaticPaths(scape: scape)
        let activities = paths.placement.activities
        XCTAssertFalse(activities.isEmpty)
        let registered = paths.occupancy.footprints.filter { $0.tag == .activity }.map(\.rect)
        for (plotID, scene) in activities {
            XCTAssertTrue(registered.contains(scene.footprint), "\(plotID) activity not registered in occupancy")
            let ground = scene.footprint
            for prop in paths.placement.props {
                XCTAssertFalse(ground.contains(CGPoint(x: prop.x, y: prop.y)), "prop on \(plotID) activity")
            }
            for spot in paths.placement.fleetSpots.values {
                XCTAssertFalse(ground.intersects(spot.footprint), "service truck on \(plotID) activity")
            }
            for spot in paths.placement.commuteSpots.values.flatMap({ $0 }) {
                XCTAssertFalse(
                    ground.intersects(spot.footprint),
                    "commute car on \(plotID) activity"
                )
            }
        }
    }

    func testStaticGroundCoversEveryEnlargedPlot() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:4
        rtx-01|idle|gpu:RTX:4
        a100-01|idle|gpu:A100:4
        l40s-01|idle|gpu:L40S:4
        l4-01|idle|gpu:L4:4
        mig-01|idle|gpu:1g.20gb:4
        """))
        let paths = CitySceneStaticPaths(scape: scape)

        for plot in scape.plots {
            let lot = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            XCTAssertTrue(paths.groundWorldBounds.contains(lot), "\(plot.id) extends beyond ground")
        }
    }

    func testNeonPhaseOffsetUsesStableUTF8Hash() {
        XCTAssertEqual(neonPhaseOffset(for: "h200-01"), 3)
        XCTAssertEqual(neonPhaseOffset(for: "h200-02"), 4)
    }
    func testRenderBoundsIncludeConstructionEnvelopeWhenOnlyOvershootRoofIsVisible() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: "h200-01|idle|gpu:H200:1"))
        let plot = try XCTUnwrap(scape.plots.only)
        let renderer = CityRenderer(
            scape: scape,
            staticPaths: CitySceneStaticPaths(scape: scape),
            reduceMotion: false
        )
        let rawHeight = max(CGFloat(10), try XCTUnwrap(plot.buildings.map(\.h).max()))
        let rawBounds = projectedBounds(for: plot, height: rawHeight)
        let envelopeHeight = max(CGFloat(10), rawHeight * constructionGrowScaleMaximum)
        let constructionEnvelopeBounds = projectedBounds(for: plot, height: envelopeHeight)
        let overshootOnlyViewport = CGRect(
            x: constructionEnvelopeBounds.minX,
            y: constructionEnvelopeBounds.minY,
            width: constructionEnvelopeBounds.width,
            height: (rawBounds.minY - constructionEnvelopeBounds.minY) / 2
        )

        XCTAssertGreaterThan(rawHeight, 10, "Fixture must be a high-rise.")
        XCTAssertFalse(rawBounds.intersects(overshootOnlyViewport), "The recorded roof is outside the viewport.")
        XCTAssertTrue(constructionEnvelopeBounds.intersects(overshootOnlyViewport))
        XCTAssertTrue(
            renderer.renderBounds(for: plot).intersects(overshootOnlyViewport),
            "The construction-envelope roof must keep the plot renderable."
        )
    }

    func testGrowScaleUsesBackOutConstructionCurveAndRespectsReducedMotion() {
        XCTAssertEqual(growScale(sinceStart: 0, delay: 0, reduceMotion: false), 0, accuracy: 1e-9)
        XCTAssertGreaterThan(growScale(sinceStart: 0.21, delay: 0, reduceMotion: false), 1.08)
        XCTAssertLessThan(growScale(sinceStart: 0.21, delay: 0, reduceMotion: false), 1.10)
        XCTAssertEqual(growScale(sinceStart: 0.42, delay: 0, reduceMotion: false), 1, accuracy: 1e-9)
        XCTAssertEqual(growScale(sinceStart: 0, delay: 0.3, reduceMotion: true), 1, accuracy: 1e-9)
    }

    func testQuantizedLocalDayFractionUsesStaticCadence() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = calendar.date(from: DateComponents(year: 2024, month: 1, day: 1))!
        let date = midnight.addingTimeInterval(43_201.19)

        XCTAssertEqual(
            quantizedLocalDayFraction(date: date, cadence: 0.35, calendar: calendar),
            43_200.85 / 86_400,
            accuracy: 1e-9
        )
    }

    func testPaletteDayFractionDemoWrapsEveryNinetySeconds() {
        let date = Date(timeIntervalSinceReferenceDate: 225)

        XCTAssertEqual(paletteDayFraction(date: date, demo: true), 0.5, accuracy: 1e-9)
    }

    func testPaletteDayFractionUsesInjectedCalendarForLocalTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 5 * 3_600)!
        let midnight = calendar.date(from: DateComponents(year: 2024, month: 1, day: 1))!
        let date = midnight.addingTimeInterval(21_600)

        XCTAssertEqual(
            paletteDayFraction(date: date, demo: false, calendar: calendar),
            0.25,
            accuracy: 1e-9
        )
    }

    func testPresentationCanSpeedUpWithoutSpeedingUpSimulationAndEmptyWorldPauses() {
        XCTAssertEqual(CitySceneRenderPolicy.liveCadence(reduceMotion: false), 1 / 12, accuracy: 1e-12)
        XCTAssertEqual(CitySceneRenderPolicy.liveCadence(reduceMotion: true), 1, accuracy: 1e-12)
        XCTAssertEqual(CitySceneRenderPolicy.sceneCadence(reduceMotion: false, interacting: true), 1 / 60, accuracy: 1e-12)
        XCTAssertEqual(CitySceneRenderPolicy.sceneCadence(reduceMotion: true, interacting: true), 1 / 60, accuracy: 1e-12)
        XCTAssertEqual(CitySceneRenderPolicy.sceneCadence(reduceMotion: false, interacting: false), 1 / 12, accuracy: 1e-12)
        XCTAssertEqual(CitySceneRenderPolicy.scrollZoomHold, 0.25, accuracy: 1e-12)
        XCTAssertEqual(CityRenderUpdatePolicy(isWindowVisible: true, hasData: false), .frozenCanvases)
        XCTAssertEqual(CityRenderUpdatePolicy(isWindowVisible: false, hasData: true), .frozenCanvases)
        XCTAssertEqual(CityRenderUpdatePolicy(isWindowVisible: true, hasData: true), .liveTimelines)
    }

    func testCivicCullingIncludesBedrockAndLiftedRoof() throws {
        let node = ClusterNode(name: "works-01", gres: [], state: "IDLE", status: .idle,
                               stateLabel: "Idle", jobs: [], cpu: .init(total: 64, allocated: 0), kind: .cpu)
        let snapshot = ClusterSnapshot(generatedAt: .distantPast, nodes: [], pending: [], cpuNodes: [node])
        let scape = CityScape.build(snapshot: snapshot)
        let plot = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        let paths = CitySceneStaticPaths(scape: scape)
        let bounds = try XCTUnwrap(paths.renderBoundsByPlotID[plot.id])
        let swept = LandingSite(plot: plot).sweptBounds
        let low = IsoProjection.project(swept.maxX, swept.maxY, swept.minZ)
        let high = IsoProjection.project(swept.minX, swept.minY, swept.maxZ)
        XCTAssertLessThan(swept.minZ, 0)
        XCTAssertGreaterThan(bounds.maxY, plot.screenBounds().maxY)
        XCTAssertGreaterThanOrEqual(bounds.maxY + 0.000_001, low.y)
        XCTAssertLessThanOrEqual(bounds.minY - 0.000_001, high.y)
        XCTAssertTrue(try XCTUnwrap(paths.lightBoundsByPlotID[plot.id]).contains(low))
    }

    func testPublishedWorldKeepsItsOwnObservationAndEventsAcrossTicks() throws {
        let first = try snapshot(sinfo: "h200-01|idle|gpu:H200:1|gpu:H200:0(IDX:N/A)")
        let running = try snapshot(sinfo: "h200-01|alloc|gpu:H200:1|gpu:H200:1(IDX:0)",
                                   squeue: "42|alice|train|RUNNING|00:01:00|01:00:00|1|h200-01|h200-01")
        let scape = CityScape.build(snapshot: first)
        let paths = CitySceneStaticPaths(scape: scape)
        let director = CityWorldSimulation()
        let now = first.generatedAt
        director.reconcile(scape: scape, date: now, reduceMotion: true, observation: .init(snapshot: first))
        let published = CityScenePublication(director: director, scape: scape, paths: paths, date: now,
                                             band: .city, reduceMotion: true, demo: false)
        let next = scape.updatingActivity(from: running)
        director.reconcile(scape: next, date: now + 30, reduceMotion: true, observation: .init(snapshot: running))
        let changed = CityScenePublication(director: director, scape: next, paths: paths, date: now + 30,
                                           band: .city, reduceMotion: true, demo: false)
        XCTAssertEqual(published.frame.vitals.runningJobs, 0)
        XCTAssertEqual(changed.frame.vitals.runningJobs, 1)
        XCTAssertGreaterThan(changed.frame.eventSerial, published.frame.eventSerial)
        XCTAssertEqual(published.frame.cloudTravel, 0)
    }

    func testWorldBuildGateDropsStaleGenerations() {
        var gate = CityWorldBuildGate()
        let first = gate.begin()
        let second = gate.begin()
        XCTAssertFalse(gate.accepts(first))
        XCTAssertTrue(gate.accepts(second))
        XCTAssertEqual(gate.generation, second)
    }

    func testAgentSystemCacheHitsAfterInstall() throws {
        let snapshot = try snapshot(sinfo: """
        h200-01|idle|gpu:H200:1|gpu:H200:0(IDX:N/A)
        """)
        let scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let built = CityWorldSimulation.makeAgentSystem(scape: scape, staticPaths: staticPaths)
        let director = CityWorldSimulation()
        director.installAgentSystem(built, for: staticPaths)
        let cached = director.agentSystem(scape: scape, staticPaths: staticPaths)
        XCTAssertTrue(cached === built)
    }

    func testDetachedWorldBuildInstallsItsAgentSystem() throws {
        let snapshot = try snapshot(sinfo: """
        a100-01|idle|gpu:A100:1|gpu:A100:0(IDX:N/A)
        """)
        let signature = CityScape.geometrySignature(of: snapshot)
        let result = CityWorldBuild.build(snapshot: snapshot, generation: 3, geometrySignature: signature)
        XCTAssertEqual(result.generation, 3)
        XCTAssertEqual(result.geometrySignature, signature)
        let director = CityWorldSimulation()
        director.installAgentSystem(result.agentSystem, for: result.staticPaths)
        XCTAssertTrue(director.agentSystem(scape: result.scape, staticPaths: result.staticPaths) === result.agentSystem)
    }

    func testScrollZoomYieldsToOccludingHUDViewsAndOtherWindows() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: .borderless, backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = root
        let card = NSView(frame: NSRect(x: 120, y: 20, width: 60, height: 80))
        let occluder = CitySceneScrollOccluderView(frame: card.bounds)
        card.addSubview(occluder)
        root.addSubview(card)
        let other = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: .borderless, backing: .buffered, defer: true
        )
        other.isReleasedWhenClosed = false
        let sceneBounds = CGRect(x: 0, y: 0, width: 200, height: 200)

        func zooms(at point: NSPoint, eventWindow: NSWindow? = nil) -> Bool {
            CitySceneScrollZoom.shouldZoom(
                eventWindow: eventWindow ?? window,
                sceneWindow: window,
                locationInScene: point,
                sceneBounds: sceneBounds,
                locationInWindow: point,
                contentView: root
            )
        }

        XCTAssertTrue(zooms(at: NSPoint(x: 20, y: 20)), "Open diorama ground zooms")
        XCTAssertFalse(zooms(at: NSPoint(x: 140, y: 40)), "Scrolls over the HUD card stay with the card")
        XCTAssertFalse(zooms(at: NSPoint(x: 20, y: 20), eventWindow: other), "Other windows never zoom the scene")
        XCTAssertFalse(zooms(at: NSPoint(x: 260, y: 20)), "Outside the scene bounds passes through")
        card.isHidden = true
        XCTAssertTrue(zooms(at: NSPoint(x: 140, y: 40)), "A hidden HUD no longer occludes")
    }

    func testRendererDetailPolicyKeepsFarTrafficAtEveryZoomBandAndScalesProvinceLife() {
        XCTAssertTrue(CityRenderer.drawsFarTraffic(in: .province))
        XCTAssertTrue(CityRenderer.drawsFarTraffic(in: .city))
        XCTAssertTrue(CityRenderer.drawsFarTraffic(in: .street))
    }



    func testFacadeCellsAreShearedIntoIsometricFacePlanes() {
        let shear = 1.0 * IsoProjection.fy / IsoProjection.s
        var front = Path()
        CityRenderer.addFacadeCell(&front, center: CGPoint(x: 10, y: 10), halfW: 1, halfH: 1, sideFace: false)
        XCTAssertEqual(front.boundingRect.width, 2, accuracy: 0.001)
        XCTAssertEqual(front.boundingRect.height, 2 + 2 * shear, accuracy: 0.001, "front-face cell must shear with the +x facade slope, not stay an axis-aligned square")
        var side = Path()
        CityRenderer.addFacadeCell(&side, center: CGPoint(x: 10, y: 10), halfW: 1, halfH: 1, sideFace: true)
        XCTAssertEqual(side.boundingRect.height, 2 + 2 * shear, accuracy: 0.001)
        // Opposite shear directions: the shared left corner sits high on the front face, low on the side face.
        XCTAssertEqual((side.currentPoint?.y ?? 0) - (front.currentPoint?.y ?? 0), 2 * shear, accuracy: 0.001)
    }

    func testRendererLabelPlacementRejectsOverlapAndPartialEdgeClipping() {
        let screen = CGRect(x: 5, y: 5, width: 160, height: 90)
        let candidates = [
            CGRect(x: 10, y: 10, width: 70, height: 30),
            CGRect(x: 45, y: 25, width: 60, height: 30),
            CGRect(x: 110, y: 10, width: 50, height: 20),
            CGRect(x: 4, y: 60, width: 40, height: 17),
            CGRect(x: 120, y: 60, width: 46, height: 17),
            CGRect(x: 70, y: 79, width: 40, height: 17),
            CGRect(x: 90, y: 4, width: 12, height: 17),
        ]
        var reserved: [CGRect] = []
        let visible = candidates.filter { CityRenderer.reserveLabel($0, inside: screen, reserved: &reserved) }
        XCTAssertEqual(visible, [candidates[0], candidates[2]])
    }

    func testShadowCasterCapacityStaysContinuousAcrossZoom() {

        for band in [ZoomBand.province, .city, .street] {
            XCTAssertEqual(
                CityRenderPolicies.shadowCasterCount(buildingCount: 3, band: band),
                3,
                "Every zoom must retain the separated per-building shadows used by the close view."
            )
        }
    }

    func testLampGroundPoolsAndFixturesStraddlePlotGeometry() {
        XCTAssertEqual(
            CityRenderPolicies.streetFixtureCompositeOrder,
            [.groundLightPools, .depthSortedGeometry],
            "Ground illumination belongs below plot slabs; lamp fixtures and plots share world-depth ordering."
        )
    }

    func testForestTreesShareWorldDepthOrderingWithPlotSlabs() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:1
        """))
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic })
        let behind = Tree(x: plot.x - 1, y: plot.y - 1, size: 1)
        let inFront = Tree(x: plot.x + plot.w + 1, y: plot.y + plot.d + 1, size: 1)

        let kinds = CityRenderer.worldDepthPaintOrder(
            CityRenderer.worldDepthEntries(plots: [plot], forest: [behind, inFront], lamps: [])
        ).map(\.kind)
        XCTAssertEqual(kinds.first, .forestTree, "A tree behind the plot paints before its slab and towers.")
        XCTAssertEqual(kinds.last, .forestTree, "A foreground tree must paint after a farther plot slab and its towers.")
        XCTAssertTrue(kinds.contains(.plotSlab))
    }

    /// Every pair whose screen bounds overlap and whose world boxes are
    /// separated on an axis must paint back-to-front.
    private func assertPaintOrderRespectsSeparatingAxes(
        _ entries: [CityRenderer.WorldDepthEntry],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var scene = CityDepthScene<Int>(reservingCapacity: entries.count)
        for (index, entry) in entries.enumerated() {
            scene.add(box: entry.box, screenBounds: entry.screenBounds, priority: entry.priority, payload: index)
        }
        let order = scene.paintOrder()
        var position = [Int](repeating: 0, count: order.count)
        for (rank, index) in order.enumerated() { position[index] = rank }
        for a in entries.indices {
            for b in entries.indices where a < b {
                let boundsA = entries[a].screenBounds ?? entries[a].box.projectedBounds
                let boundsB = entries[b].screenBounds ?? entries[b].box.projectedBounds
                guard boundsA.intersects(boundsB),
                      let aBehind = CityWorldBox.isBehind(entries[a].box, entries[b].box) else { continue }
                XCTAssertEqual(
                    position[a] < position[b], aBehind,
                    "\(entries[a].item.kind) vs \(entries[b].item.kind) painted against their separating axis",
                    file: file, line: line
                )
            }
        }
    }

    func testSleepingTitanMassesInterleaveWithForestDepth() {
        let titan = CityIsometricTitanGeometry(x: 10, y: 10)
        let solids = titan.groundedSolids + titan.dynamicSolids
        // A ring of trees all around the body: each must land in front of
        // or behind the masses it overlaps on screen by world geometry.
        var forest: [Tree] = []
        let footprint = titan.worldFootprintBounds.insetBy(dx: -2, dy: -2)
        for step in stride(from: footprint.minX, through: footprint.maxX, by: 2) {
            forest.append(Tree(x: step, y: footprint.minY, size: 1))
            forest.append(Tree(x: step, y: footprint.maxY, size: 1))
        }
        for step in stride(from: footprint.minY, through: footprint.maxY, by: 2) {
            forest.append(Tree(x: footprint.minX, y: step, size: 1))
            forest.append(Tree(x: footprint.maxX, y: step, size: 1))
        }
        let entries = CityRenderer.worldDepthEntries(
            plots: [],
            forest: forest,
            lamps: [],
            titan: titan,
            titanSolids: solids
        )
        let items = CityRenderer.worldDepthPaintOrder(entries)
        XCTAssertEqual(items.filter { $0.kind == .titan }.count, solids.count, "Every titan mass is its own depth item.")
        XCTAssertEqual(items.filter { $0.kind == .forestTree }.count, forest.count)
        let titanIndices = items.indices.filter { items[$0].kind == .titan }
        let treeIndices = items.indices.filter { items[$0].kind == .forestTree }
        XCTAssertTrue(
            treeIndices.contains { $0 > titanIndices.first! && $0 < titanIndices.last! },
            "World geometry interleaves with the titan's masses instead of one aggregate draw."
        )
        assertPaintOrderRespectsSeparatingAxes(entries)
    }

    func testCityWorldDepthOrderRespectsSeparatingAxes() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:1
        h200-02|mixed|gpu:H200:8
        n10|drain|gpu:A100:4
        n12|idle|
        """))
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let entries = CityRenderer.worldDepthEntries(
            plots: scape.plots,
            forest: Array(staticPaths.forest.prefix(160)),
            lamps: scape.lamps.map { CGPoint(x: $0.0, y: $0.1) }
        )
        XCTAssertGreaterThan(entries.count, 20)
        assertPaintOrderRespectsSeparatingAxes(entries)
    }

    func testDirectorEventsRingDrainsAndRecoveriesAndFlareJobStarts() throws {
        let idle = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:8|gpu:H200:0(IDX:N/A)
        a100-01|idle|gpu:A100:4|gpu:A100:0(IDX:N/A)
        """))
        let busy = CityScape.build(snapshot: try snapshot(
            sinfo: """
            h200-01|mixed|gpu:H200:8|gpu:H200:1(IDX:0)
            a100-01|drain|gpu:A100:4|gpu:A100:0(IDX:N/A)
            """,
            squeue: """
            301|alice|train-a|RUNNING|00:10:00|01:00:00|1|h200-01|h200-01
            """
        ))
        let h200 = try XCTUnwrap(busy.allocations.primaryPlotID(for: "301"))
        XCTAssertEqual(busy.plots.first { $0.id == h200 }?.node.name, "h200-01")
        let a100 = try XCTUnwrap(busy.plots.first { $0.node.name == "a100-01" }).id
        let director = CityWorldSimulation()
        let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
        director.reconcile(scape: idle, date: t0, reduceMotion: false)
        XCTAssertTrue(director.statusRingsByPlot.isEmpty, "The first observation is a baseline, not an event.")
        XCTAssertTrue(director.arrivalsByPlot.isEmpty)

        let t1 = t0.addingTimeInterval(5)
        director.reconcile(scape: busy, date: t1, reduceMotion: false)
        XCTAssertEqual(director.statusRingsByPlot[a100], CityWorldSimulation.StatusRing(start: t1, drained: true))
        XCTAssertEqual(director.arrivalsByPlot, [h200: t1])
        XCTAssertNil(director.arrivalsByPlot[a100])

        let t2 = t1.addingTimeInterval(CityWorldSimulation.statusRingDuration + 1)
        director.reconcile(scape: idle, date: t2, reduceMotion: false)
        XCTAssertEqual(director.statusRingsByPlot[a100], CityWorldSimulation.StatusRing(start: t2, drained: false), "Recovery rings emerald.")
        XCTAssertNil(director.arrivalsByPlot[h200], "Expired job-start flares are dropped.")
        XCTAssertNil(director.celebrationsByPlot[h200], "Disappearance without terminal evidence is not a successful completion.")

        XCTAssertEqual(CityWorldSimulation.eventProgress(since: t2, duration: 2, at: t2.addingTimeInterval(1)), 0.5)
        XCTAssertNil(CityWorldSimulation.eventProgress(since: t2, duration: 2, at: t2.addingTimeInterval(2)))
        XCTAssertNil(CityWorldSimulation.eventProgress(since: t2, duration: 2, at: t2.addingTimeInterval(-1)))
    }


    func testPavilionWindowsFollowTheOccupiedRoomNotJobPressure() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: "h200-01|idle|gpu:H200:1"))
        let plot = try XCTUnwrap(scape.plots.first)
        let plan = try XCTUnwrap(BuildingPlan.plans(for: plot, stage: CityDensity.stageCount, ruin: nil)
            .first { $0.roomCapacity > 0 })
        let worker = try XCTUnwrap(plan.operationalRooms.last)
        let occupied = RoomEmissionMask(plan: plan, occupied: [worker.id], powered: true, light: .night)
        let vacant = RoomEmissionMask(plan: plan, occupied: [], powered: true, light: .night)
        XCTAssertEqual(occupied.roomCount, 1)
        XCTAssertEqual(vacant.roomCount, 0)
        let beacon = RoomEmissionMask(plan: plan, occupied: [worker.id], powered: true, light: .night,
                                      material: .init(owner: true))
        XCTAssertEqual(occupied.glazingOnly, beacon.glazingOnly)
        XCTAssertNotEqual(occupied.hardwareOnly, beacon.hardwareOnly)
        XCTAssertEqual(vacant.glazingOnly, .empty)
        for pane in plan.apertures {
            XCTAssertEqual(occupied.contains(pane.room.index + 1), pane.room == worker.id)
            XCTAssertFalse(vacant.contains(pane.room.index + 1))
        }
    }

    func testSceneBuildPrecomputesRenderAndRouteCaches() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: "h200-01|idle|gpu:H200:1"))
        let staticPaths = CitySceneStaticPaths(scape: scape)

        XCTAssertEqual(staticPaths.renderBoundsByPlotID.count, scape.plots.count)
        // The bridge run plus at least one closed block loop, every one drivable.
        XCTAssertGreaterThan(scape.ambientTraffic.routes.count, 1)
        XCTAssertTrue(scape.ambientTraffic.routes.allSatisfy { $0.length > 0 })
        XCTAssertEqual(scape.entryRouteMetricsByPlotID.count, scape.plots.count)
        for plot in scape.plots {
            let metrics = try XCTUnwrap(scape.entryRouteMetrics(for: plot.id))
            let sampledStart = metrics.inbound.sample(progress: 0)
            let sampledEnd = metrics.outbound.sample(progress: 1)
            let entry = CityRoadNetwork.commuteLaneEntry
            XCTAssertEqual(sampledStart.x, entry.x, accuracy: 1e-9)
            XCTAssertEqual(sampledStart.y, entry.y, accuracy: 1e-9)
            XCTAssertGreaterThan(sampledEnd.x, CityBridge.centerX, "Departures return on the opposite lane")
            XCTAssertEqual(sampledEnd.y, entry.y, accuracy: 1e-9)
        }
    }
    func testBubbleTimingIsVisibleForFourSecondsAndFadesDuringFinalHalfSecond() {
        let shown = Date(timeIntervalSinceReferenceDate: 1_000)

        XCTAssertEqual(CityBubbleTiming.opacity(shownAt: shown, now: shown.addingTimeInterval(3.49)), 1, accuracy: 1e-9)
        XCTAssertEqual(CityBubbleTiming.opacity(shownAt: shown, now: shown.addingTimeInterval(3.75)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(CityBubbleTiming.opacity(shownAt: shown, now: shown.addingTimeInterval(4)), 0, accuracy: 1e-9)
    }

    func testTooltipFlipsBelowTopEdgeAndClampsToRightMargin() throws {
        let plate = try XCTUnwrap(CityTooltipLayout.plate(
            anchoredAt: CGPoint(x: 195, y: 2),
            canvasSize: CGSize(width: 200, height: 100)
        ) { _ in CGSize(width: 180, height: 22) })

        XCTAssertEqual(plate.maxX, 196, accuracy: 1e-9)
        XCTAssertEqual(plate.minY, 10, accuracy: 1e-9)
        XCTAssertTrue(CGRect(x: 4, y: 4, width: 192, height: 92).contains(plate))
    }

    func testTooltipReflowsAroundInspectorAndZoomControlsWithoutGettingClipped() throws {
        let size = CGSize(width: 448, height: 245)
        let hud = [CGRect(x: 164, y: 12, width: 272, height: 221),
                   CGRect(x: 10, y: 162, width: 24, height: 73)]
        let plate = try XCTUnwrap(CityTooltipLayout.plate(anchoredAt: CGPoint(x: 148, y: 120),
                                                         canvasSize: size, avoiding: hud) { width in
            width >= 220 ? CGSize(width: 220, height: 22) : CGSize(width: width, height: 42)
        })
        XCTAssertEqual(plate.height, 42)
        XCTAssertLessThanOrEqual(plate.maxX, 160)
        XCTAssertFalse(hud.contains { $0.intersects(plate) })
        XCTAssertNil(CityTooltipLayout.plate(anchoredAt: .zero, canvasSize: size,
                                            avoiding: [CGRect(origin: .zero, size: size)]) { _ in
            CGSize(width: 75, height: 22)
        })
    }

    func testWaterShimmerRequiresAtLeastTwoRiverPoints() {
        XCTAssertFalse(CityRenderPolicies.canDrawWaterShimmer([(0, 0)]))
        XCTAssertTrue(CityRenderPolicies.canDrawWaterShimmer([(0, 0), (1, 1)]))
        XCTAssertTrue(CityRenderPolicies.canDrawWaterShimmer([(0, 0), (1, 1), (2, 0)]))
    }

    func testSearchlightRequiresItsRooftopApexInsideVisibleWorldRect() {
        let visibleWorldRect = CGRect(x: 0, y: 0, width: 100, height: 80)
        let offscreenApex = CGPoint(x: -1, y: 40)
        let intrudingBeamBounds = CGRect(x: -1, y: 22, width: 34, height: 36)

        XCTAssertTrue(intrudingBeamBounds.intersects(visibleWorldRect), "Fixture requires a beam triangle that enters the viewport.")
        XCTAssertFalse(
            CityRenderPolicies.shouldDrawSearchlight(apex: offscreenApex, in: visibleWorldRect),
            "A beam whose off-screen rooftop apex is clipped must not paint its orphaned triangle."
        )
        for band in [ZoomBand.province, .city, .street] {
            XCTAssertTrue(
                CityRenderPolicies.shouldDrawSearchlight(apex: CGPoint(x: 0, y: 40), in: visibleWorldRect),
                "An on-screen rooftop apex must keep the H200 searchlight visible at \(band) zoom."
            )
        }
    }

    func testSearchlightGeometryKeepsOriginalConeAtLowScale() {
        let angle = Angle.radians(-0.85)
        let radians = angle.radians
        let dx = CGFloat(cos(radians))
        let dy = CGFloat(sin(radians))
        let apex = IsoProjection.project(0, 0, 0)
        let expectedTip = IsoProjection.project(dx * 26, dy * 26, 6)
        let expectedLeft = IsoProjection.project(dx * 26 - dy * 1.5, dy * 26 + dx * 1.5, 6)
        let expectedRight = IsoProjection.project(dx * 26 + dy * 1.5, dy * 26 - dx * 1.5, 6)

        let geometry = CityRenderPolicies.searchlightGeometry(apex: apex, angle: angle, cameraScale: 0.2)

        XCTAssertEqual(geometry.tip.x, expectedTip.x, accuracy: 1e-9)
        XCTAssertEqual(geometry.tip.y, expectedTip.y, accuracy: 1e-9)
        XCTAssertEqual(geometry.left.x, expectedLeft.x, accuracy: 1e-9)
        XCTAssertEqual(geometry.left.y, expectedLeft.y, accuracy: 1e-9)
        XCTAssertEqual(geometry.right.x, expectedRight.x, accuracy: 1e-9)
        XCTAssertEqual(geometry.right.y, expectedRight.y, accuracy: 1e-9)
    }

    func testSearchlightLocksOntoTheProjectedFocalPointWithoutOvershooting() {
        let apex = CGPoint(x: 100, y: 200)
        let nearby = CGPoint(x: 103, y: 204)
        let angle = Angle.radians(-0.85)
        let lock = CityRenderPolicies.searchlightGeometry(apex: apex, angle: angle, cameraScale: 3, target: nearby)
        XCTAssertEqual(lock.tip.x, nearby.x, accuracy: 1e-9)
        XCTAssertEqual(lock.tip.y, nearby.y, accuracy: 1e-9)

        let distant = CGPoint(x: 400, y: 600)
        let capped = CityRenderPolicies.searchlightGeometry(apex: apex, angle: angle, cameraScale: 8, target: distant)
        let expected = CityRenderPolicies.searchlightMaximumScreenLength / 8
        XCTAssertEqual(capped.tip.x, apex.x + expected * 0.6, accuracy: 1e-9)
        XCTAssertEqual(capped.tip.y, apex.y + expected * 0.8, accuracy: 1e-9)
    }

    func testWildlifeFleesTheNearestInRangePanicSource() {
        let point = CGPoint(x: 20, y: 30)
        let nearby = CGPoint(x: 20, y: 20)
        let far = CGPoint(x: 68, y: 30)
        let panic = CityRenderer.wildlifePanic(at: point, sources: [far, nearby], radius: 40)
        XCTAssertEqual(panic?.heading ?? 0, .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(panic?.strength ?? 0, 0.75, accuracy: 1e-9)
        XCTAssertNil(CityRenderer.wildlifePanic(at: point, sources: [far], radius: 40))
        XCTAssertEqual(CityRenderer.panicWave(elapsed: 4, duration: 4), 0)
    }

    func testSearchlightGeometryCapsScreenFootprintAndStaysVisibleAtEveryZoomBand() {
        let apex = CGPoint(x: 50, y: 40)
        let angle = Angle.radians(-0.85)
        let baseline = CityRenderPolicies.searchlightGeometry(apex: apex, angle: angle, cameraScale: 0.2)
        let baselineDirection = CGVector(dx: baseline.tip.x - apex.x, dy: baseline.tip.y - apex.y)

        for (scale, band) in [(CGFloat(1), ZoomBand.province), (3, .city), (8, .street)] {
            let geometry = CityRenderPolicies.searchlightGeometry(apex: apex, angle: angle, cameraScale: scale)
            let direction = CGVector(dx: geometry.tip.x - apex.x, dy: geometry.tip.y - apex.y)
            let crossProduct = baselineDirection.dx * direction.dy - baselineDirection.dy * direction.dx

            XCTAssertTrue(
                CityRenderPolicies.shouldDrawSearchlight(apex: apex, in: CGRect(x: 0, y: 0, width: 100, height: 80)),
                "The H200 searchlight must remain enabled at \(band) zoom."
            )
            XCTAssertGreaterThan(geometry.screenLength, 0, "The beam must retain nonzero length at \(band) zoom.")
            XCTAssertGreaterThan(geometry.screenHalfWidth, 0, "The beam must retain nonzero width at \(band) zoom.")
            XCTAssertLessThanOrEqual(geometry.screenLength, 80.000_001, "The beam must stay within its screen-length cap at \(band) zoom.")
            XCTAssertLessThanOrEqual(geometry.screenHalfWidth, 5.500_001, "The beam must stay within its screen half-width cap at \(band) zoom.")
            XCTAssertEqual(crossProduct, 0, accuracy: 1e-7, "Capping must preserve the searchlight sweep direction at \(band) zoom.")
        }
    }

    func testHeadlightConesAreStreetOnlyAndSubordinate() throws {
        XCTAssertNil(
            CityRenderPolicies.headlightCone(band: .province),
            "Province cars are pixel-scale; a cone per car outshines the searchlight and tells false stories."
        )
        XCTAssertNil(
            CityRenderPolicies.headlightCone(band: .city),
            "City-band headlight cones must not compete with the flagship searchlight."
        )
        let street = try XCTUnwrap(CityRenderPolicies.headlightCone(band: .street))
        XCTAssertLessThanOrEqual(street.length, 1.4, "Street cones stay half their former reach.")
        XCTAssertLessThanOrEqual(street.alpha, 0.10, "Headlights rank below windows in the light hierarchy.")
    }


    func testHardwareSignStatesTheFactOnceAndSkipsGPUOneOfOne() {
        XCTAssertEqual(
            CityRenderer.hardwareSignText(gpuIndex: 1, gpuCount: 1, gpuType: "H200", vramGB: 80),
            "H200 · POP 80 GB"
        )
        XCTAssertEqual(
            CityRenderer.hardwareSignText(gpuIndex: 2, gpuCount: 4, gpuType: "MIG", vramGB: 20),
            "GPU 2/4 · MIG · POP 20 GB"
        )
    }

    func testNegativeHorizontalHeadingMirrorsVoxelCitizen() {
        XCTAssertTrue(CityRenderPolicies.shouldMirrorBlob(heading: CGSize(width: -0.1, height: 3)))
        XCTAssertFalse(CityRenderPolicies.shouldMirrorBlob(heading: CGSize(width: 0, height: 3)))
    }


    func testTooltipStyleUsesPaperTextOnDarkPlate() {
        XCTAssertEqual(CityTooltipStyle.foreground, .paper)
    }


    private func projectedBounds(for plot: CityPlot, height: CGFloat) -> CGRect {
        let corners = [
            IsoProjection.project(plot.x, plot.y),
            IsoProjection.project(plot.x + plot.w, plot.y),
            IsoProjection.project(plot.x, plot.y + plot.d),
            IsoProjection.project(plot.x + plot.w, plot.y + plot.d),
            IsoProjection.project(plot.x, plot.y, height),
            IsoProjection.project(plot.x + plot.w, plot.y, height),
            IsoProjection.project(plot.x, plot.y + plot.d, height),
            IsoProjection.project(plot.x + plot.w, plot.y + plot.d, height),
        ]
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        return CGRect(
            x: xs.min() ?? 0,
            y: ys.min() ?? 0,
            width: (xs.max() ?? 0) - (xs.min() ?? 0),
            height: (ys.max() ?? 0) - (ys.min() ?? 0)
        )
    }

    private func snapshot(sinfo: String, squeue: String = "") throws -> ClusterSnapshot {
        try SlurmParser.parseSnapshot(
            """
            ===SINFO===
            \(sinfo)
            ===SQUEUE===
            \(squeue)
            ===RC=== 0 0
            """,
            now: Date(timeIntervalSince1970: 1_000)
        )
    }

    func testSheetFrameIndexClampsNonFiniteAndExtremeInputs() {
        let cases: [(Double, Double?, Double, Double)] = [
            (1.5, .infinity, 1.0, 0.0),
            (1.5, -.infinity, 1.0, 0.0),
            (1.5, .nan, 1.0, 0.0),
            (1.5, 8.0, .infinity, 0.0),
            (1.5, 8.0, -.infinity, 0.0),
            (1.5, 8.0, .nan, 0.0),
            (.infinity, 8.0, 1.0, 0.0),
            (-.infinity, 8.0, 1.0, 0.0),
            (.nan, 8.0, 1.0, 0.0),
            (1e300, 8.0, 1.0, 0.0),
            (1.5, 8.0, 1.0, .infinity),
            (1.5, 8.0, 1.0, .nan),
            (-12.3, 8.0, -3.0, -7.5),
        ]
        for (time, fpsOverride, speed, phase) in cases {
            let idx = CitySpriteAtlas.sheetFrameIndex(
                time: time,
                defaultFPS: 8.0,
                fpsOverride: fpsOverride,
                speedMultiplier: speed,
                phaseOffset: phase,
                totalFrames: 4,
                reduceMotion: false
            )
            XCTAssertTrue((0..<4).contains(idx), "Expected valid frame index, got \(idx)")
        }
        XCTAssertEqual(
            CitySpriteAtlas.sheetFrameIndex(
                time: 42.0,
                defaultFPS: 8.0,
                fpsOverride: .infinity,
                speedMultiplier: .infinity,
                phaseOffset: 2.0,
                totalFrames: 4,
                reduceMotion: true
            ),
            0
        )
    }

}

private extension Array {
    var only: Element? {
        count == 1 ? first : nil
    }
}
