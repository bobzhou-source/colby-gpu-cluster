import CoreGraphics
import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class ClusterMoodTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)
    private static let identity = ClusterIdentity(
        clusterUsername: "avery",
        localUsername: "mood-fx-test"
    )
    private static let scape = CityScape.build(snapshot: CityRenderHarness.demoSnapshot())

    private func mood(pendingGPU: Int, pendingCPU: Int = 0, telemetry: GPUTelemetrySnapshot = .empty, now: Date = ClusterMoodTests.now) -> ClusterMood {
        ClusterMood.build(
            scape: Self.scape,
            identity: Self.identity,
            telemetry: telemetry,
            pendingGPU: pendingGPU,
            pendingCPU: pendingCPU,
            now: now
        )
    }

    private func plots(named name: String, in mood: ClusterMood) -> [NodeMood] {
        mood.nodesByPlotID.values.filter { $0.nodeName == name }
    }

    func testTierBoundaries() {
        XCTAssertEqual(ClusterMood.tier(load: 0.34, pendingGPU: 0), .calm)
        XCTAssertEqual(ClusterMood.tier(load: 0.35, pendingGPU: 0), .active)
        XCTAssertEqual(ClusterMood.tier(load: 0.75, pendingGPU: 0), .surge)
        XCTAssertEqual(ClusterMood.tier(load: 0.90, pendingGPU: 0), .storm)
        XCTAssertEqual(ClusterMood.tier(load: 0, pendingGPU: 3), .surge)
        XCTAssertEqual(ClusterMood.tier(load: 0, pendingGPU: 6), .storm)
        XCTAssertEqual(ClusterMood.tier(load: 0.2, pendingGPU: 5), .surge)
        XCTAssertEqual(ClusterMood.tier(load: 0.99, pendingGPU: 3), .storm)
        XCTAssertEqual(ClusterMood.tier(load: 0.34, pendingGPU: 2), .calm)
    }

    func testWindIsMonotonicInTierAndLoad() {
        let loads = [0.0, 0.2, 0.34, 0.5, 0.74, 0.75, 0.9, 1.0]
        for load in loads {
            var previous = -0.01
            for tier in WeatherTier.allCases {
                let gust = ClusterMood.wind(tier: tier, load: load)
                XCTAssertGreaterThan(gust, previous, "tier \(tier) load \(load)")
                XCTAssertGreaterThanOrEqual(gust, 0)
                XCTAssertLessThanOrEqual(gust, 1)
                previous = gust
            }
        }
        for tier in WeatherTier.allCases {
            XCTAssertLessThan(
                ClusterMood.wind(tier: tier, load: 0.1),
                ClusterMood.wind(tier: tier, load: 0.9)
            )
        }
    }

    func testPaceFollowsTier() {
        for tier in WeatherTier.allCases {
            let sample = ClusterMood(
                load: 0.2,
                pendingGPU: 0,
                pendingCPU: 0,
                tier: tier,
                wind: ClusterMood.wind(tier: tier, load: 0.2),
                nodesByPlotID: [:],
                cpuLoadByPlotID: [:],
                ownJobPlotIDs: [], activePlotIDs: [], drainedPlotIDs: []
            )
            switch tier {
            case .calm:
                XCTAssertEqual(sample.windSpeedMultiplier, 1)
                XCTAssertEqual(sample.walkBriskness, 0)
            case .active:
                XCTAssertEqual(sample.windSpeedMultiplier, 1.5)
                XCTAssertEqual(sample.walkBriskness, 0.35, accuracy: 1e-9)
            case .surge:
                XCTAssertEqual(sample.windSpeedMultiplier, 1.8)
                XCTAssertEqual(sample.walkBriskness, 0.6, accuracy: 1e-9)
            case .storm:
                XCTAssertEqual(sample.windSpeedMultiplier, 2.4)
                XCTAssertEqual(sample.walkBriskness, 1)
            }
        }
        XCTAssertEqual(ClusterMood.calm.windSpeedMultiplier, 1)
        XCTAssertEqual(ClusterMood.calm.walkBriskness, 0)
        XCTAssertEqual(ClusterMood.calm.load, 0)
        XCTAssertTrue(ClusterMood.calm.nodesByPlotID.isEmpty)
    }

    func testDemoScapeNodeMoods() {
        let built = mood(pendingGPU: 0, pendingCPU: 1)
        XCTAssertEqual(built.tier, ClusterMood.tier(load: built.load, pendingGPU: 0))
        XCTAssertEqual(built.wind, ClusterMood.wind(tier: built.tier, load: built.load), accuracy: 1e-9)
        XCTAssertEqual(built.pendingGPU, 0)
        XCTAssertEqual(built.pendingCPU, 1)
        XCTAssertEqual(built.nodesByPlotID.count, Self.scape.plots.count)
        XCTAssertTrue(built.cpuLoadByPlotID.isEmpty)

        let own = plots(named: "n1", in: built)
        XCTAssertFalse(own.isEmpty)
        XCTAssertTrue(own.allSatisfy {
            $0.hasOwnJob && $0.isHot && $0.hasDome && $0.gpuTier.rawValue == GPUTier.h200.rawValue && $0.runningJobs == 4 && $0.load == 1
        })
        XCTAssertTrue(plots(named: "n2", in: built).allSatisfy { $0.hasOwnJob && !$0.isHot && abs($0.load - 0.625) < 1e-9 })
        XCTAssertTrue(plots(named: "n3", in: built).allSatisfy {
            $0.isHot && $0.hasDome && $0.gpuTier.rawValue == GPUTier.rtxpro6000.rawValue && !$0.hasOwnJob
        })
        XCTAssertTrue(plots(named: "n5", in: built).allSatisfy {
            $0.isHot && !$0.hasDome && $0.gpuTier.rawValue == GPUTier.a100.rawValue
        })
        XCTAssertTrue(plots(named: "n8", in: built).allSatisfy { $0.isDrained && !$0.isHot && $0.runningJobs == 0 })
        XCTAssertTrue(plots(named: "n4", in: built).allSatisfy { !$0.isHot && !$0.hasDome && $0.utilization == nil && $0.runningJobs == 0 })

        let ownIDs = own.map(\.plotID)
        XCTAssertTrue(ownIDs.allSatisfy { built.ownJobPlotIDs.contains($0) && built.hotPlotIDs.contains($0) && built.domePlotIDs.contains($0) && built.isHotPlotIDs.contains($0) && built.activePlotIDs.contains($0) })
        XCTAssertEqual(built.ownJobPlotIDs, built.ownJobPlotIDs.sorted())
        XCTAssertEqual(built.activePlotIDs, built.activePlotIDs.sorted())
        XCTAssertEqual(built.drainedPlotIDs, built.drainedPlotIDs.sorted())
        XCTAssertEqual(built.hotPlotIDs, built.hotPlotIDs.sorted())
        XCTAssertEqual(built.domePlotIDs, built.domePlotIDs.sorted())
        XCTAssertEqual(built.isHotPlotIDs, Set(built.hotPlotIDs))
        XCTAssertTrue(Set(built.domePlotIDs).isSubset(of: built.hotPlotIDs))
        XCTAssertTrue(plots(named: "n8", in: built).map(\.plotID).allSatisfy { built.drainedPlotIDs.contains($0) })
        XCTAssertFalse(plots(named: "n4", in: built).map(\.plotID).contains { built.activePlotIDs.contains($0) })
        XCTAssertFalse(plots(named: "n8", in: built).map(\.plotID).contains { built.activePlotIDs.contains($0) })

        let surge = mood(pendingGPU: 3, pendingCPU: 0)
        let storm = mood(pendingGPU: 6, pendingCPU: 2)
        XCTAssertEqual(surge.tier, ClusterMood.tier(load: surge.load, pendingGPU: 3))
        XCTAssertEqual(storm.tier, .storm)
        XCTAssertGreaterThanOrEqual(surge.tier, .surge)
        XCTAssertGreaterThanOrEqual(storm.wind, surge.wind)
        XCTAssertGreaterThanOrEqual(surge.wind, built.wind)
        if surge.tier > built.tier {
            XCTAssertGreaterThan(surge.wind, built.wind)
        }
        if storm.tier > surge.tier {
            XCTAssertGreaterThan(storm.wind, surge.wind)
        }
        XCTAssertEqual(surge.windSpeedMultiplier, paceMultiplier(surge.tier))
        XCTAssertEqual(storm.walkBriskness, paceBriskness(storm.tier), accuracy: 1e-9)
    }

    @MainActor
    func testLoadMatchesClusterVitals() {
        let built = mood(pendingGPU: 4, pendingCPU: 0)
        let expected = ClusterVitals.build(scape: Self.scape, pendingCount: 4).allocationFraction
        XCTAssertEqual(built.load, expected, accuracy: 1e-9)
        XCTAssertEqual(built.pendingGPU, 4)
    }

    func testHotFromFreshUtilizationOnly() {
        let hot = mood(pendingGPU: 0, telemetry: telemetry(node: "n4", percent: 85, age: 10))
        XCTAssertTrue(plots(named: "n4", in: hot).allSatisfy {
            $0.isHot && $0.hasDome && abs(($0.utilization ?? -1) - 0.85) < 1e-9 && $0.load == 0
        })
        let warm = mood(pendingGPU: 0, telemetry: telemetry(node: "n4", percent: 84, age: 10))
        XCTAssertTrue(plots(named: "n4", in: warm).allSatisfy { !$0.isHot && !$0.hasDome })
        let stale = mood(pendingGPU: 0, telemetry: telemetry(node: "n4", percent: 99, age: 120))
        XCTAssertTrue(plots(named: "n4", in: stale).allSatisfy { $0.utilization == nil && !$0.isHot })
    }

    func testWeatherGeometryIsDeterministic() {
        let bounds = CGRect(x: 10, y: 20, width: 200, height: 120)
        let time: TimeInterval = 12.5
        for tier in WeatherTier.allCases {
            let shadows = CityWeatherFX.cloudShadows(time: time, tier: tier, wind: 0.4, worldBounds: bounds)
            XCTAssertFalse(shadows.isEmpty, "\(tier)")
            XCTAssertEqual(shadows, CityWeatherFX.cloudShadows(time: time, tier: tier, wind: 0.4, worldBounds: bounds))
        }
        let calm = CityWeatherFX.cloudShadows(time: time, tier: .calm, wind: 0.4, worldBounds: bounds)
        let storm = CityWeatherFX.cloudShadows(time: time, tier: .storm, wind: 0.4, worldBounds: bounds)
        XCTAssertGreaterThan(storm.map(\.darkness).reduce(0, +) / Double(storm.count), calm.map(\.darkness).reduce(0, +) / Double(calm.count))
        XCTAssertGreaterThan(storm.map(\.alpha).reduce(0, +) / Double(storm.count), calm.map(\.alpha).reduce(0, +) / Double(calm.count))
        let later = CityWeatherFX.cloudShadows(time: time + 30, tier: .active, wind: 0.5, worldBounds: bounds)
        let earlier = CityWeatherFX.cloudShadows(time: time, tier: .active, wind: 0.5, worldBounds: bounds)
        XCTAssertNotEqual(earlier.map(\.x), later.map(\.x))

        let size = CGSize(width: 80, height: 48)
        XCTAssertTrue(CityWeatherFX.rainStreaks(size: size, time: 4, intensity: 0, reduceMotion: false).isEmpty)
        let rain = CityWeatherFX.rainStreaks(size: size, time: 4, intensity: 0.8, reduceMotion: false)
        XCTAssertFalse(rain.isEmpty)
        XCTAssertEqual(rain, CityWeatherFX.rainStreaks(size: size, time: 4, intensity: 0.8, reduceMotion: false))
        XCTAssertEqual(
            CityWeatherFX.rainStreaks(size: size, time: 1, intensity: 0.8, reduceMotion: true),
            CityWeatherFX.rainStreaks(size: size, time: 40, intensity: 0.8, reduceMotion: true)
        )

        let anchors = [CGPoint(x: 12, y: 18), CGPoint(x: 40, y: 22)]
        XCTAssertTrue(CityWeatherFX.puddleRipples(time: 3, anchors: anchors, intensity: 0).isEmpty)
        let ripples = CityWeatherFX.puddleRipples(time: 3, anchors: anchors, intensity: 0.8)
        let ripplesAgain = CityWeatherFX.puddleRipples(time: 3, anchors: anchors, intensity: 0.8)
        XCTAssertFalse(ripples.isEmpty)
        XCTAssertEqual(ripples.count, ripplesAgain.count)
        for (lhs, rhs) in zip(ripples, ripplesAgain) {
            XCTAssertEqual(lhs.center, rhs.center)
            XCTAssertEqual(lhs.radius, rhs.radius, accuracy: 0.0001)
            XCTAssertEqual(lhs.alpha, rhs.alpha, accuracy: 1e-9)
        }

        let day = CityPalette.sample(t: 0.5)
        let night = CityPalette.sample(t: 0)
        let butterflies = CityWeatherFX.ambientParticles(time: 4, tier: .calm, wind: 0.1, sample: day, anchors: anchors)
        XCTAssertEqual(butterflies, CityWeatherFX.ambientParticles(time: 4, tier: .calm, wind: 0.1, sample: day, anchors: anchors))
        XCTAssertFalse(butterflies.isEmpty)
        XCTAssertTrue(butterflies.allSatisfy { $0.kind == .butterfly })
        let flies = CityWeatherFX.ambientParticles(time: 4, tier: .calm, wind: 0.1, sample: night, anchors: anchors)
        XCTAssertFalse(flies.isEmpty)
        XCTAssertTrue(flies.allSatisfy { $0.kind == .firefly })

        let slowEarly = leaves(wind: 0.45, time: 2, sample: day, anchors: anchors)
        let slowLate = leaves(wind: 0.45, time: 4, sample: day, anchors: anchors)
        let fastEarly = leaves(wind: 0.95, time: 2, sample: day, anchors: anchors)
        let fastLate = leaves(wind: 0.95, time: 4, sample: day, anchors: anchors)
        XCTAssertGreaterThan(fastEarly.count, slowEarly.count)
        XCTAssertEqual(slowEarly.count, slowLate.count)
        XCTAssertEqual(fastEarly.count, fastLate.count)
        XCTAssertGreaterThan(meanDrift(fastEarly, fastLate), meanDrift(slowEarly, slowLate))
    }

    func testLightningOnlyFlashesInStorm() {
        var time = 0.0
        while time < 90 {
            XCTAssertEqual(CityWeatherFX.lightningFlash(time: time, tier: .calm, reduceMotion: false), 0)
            XCTAssertEqual(CityWeatherFX.lightningFlash(time: time, tier: .active, reduceMotion: false), 0)
            XCTAssertEqual(CityWeatherFX.lightningFlash(time: time, tier: .surge, reduceMotion: false), 0)
            XCTAssertEqual(CityWeatherFX.lightningFlash(time: time, tier: .storm, reduceMotion: true), 0)
            time += 0.1
        }
        var peak = 0.0
        var cursor = 0.0
        while cursor < 400 && peak == 0 {
            peak = CityWeatherFX.lightningFlash(time: cursor, tier: .storm, reduceMotion: false)
            cursor += 0.05
        }
        XCTAssertGreaterThan(peak, 0)
        XCTAssertLessThanOrEqual(peak, 1)
    }

    @MainActor
    func testRainIntensityZeroDrawsNothing() throws {
        guard let blank = Self.raster(draw: { _, _ in }),
              let dry = Self.raster(draw: { context, size in
                  CityWeatherFX.drawRainScreen(context: &context, size: size, time: 9, intensity: 0, reduceMotion: false)
              }),
              let wet = Self.raster(draw: { context, size in
                  CityWeatherFX.drawRainScreen(context: &context, size: size, time: 9, intensity: 1, reduceMotion: false)
                  CityWeatherFX.drawLightningScreen(context: &context, size: size, flash: 0)
              }) else {
            throw XCTSkip("ImageRenderer produced no bitmap.")
        }
        XCTAssertEqual(blank, dry)
        XCTAssertNotEqual(blank, wet)
    }

    private func telemetry(node: String, percent: Double, age: TimeInterval) -> GPUTelemetrySnapshot {
        GPUTelemetrySnapshot(
            sampledAt: Self.now.addingTimeInterval(-age),
            nodes: [
                node: GPUNodeTelemetry(
                    name: node,
                    devices: [GPUDeviceTelemetry(index: 0, name: node, utilizationPercent: percent)]
                ),
            ]
        )
    }

    private func leaves(wind: Double, time: TimeInterval, sample: CityPalette.Sample, anchors: [CGPoint]) -> [AmbientParticle] {
        CityWeatherFX.ambientParticles(time: time, tier: .surge, wind: wind, sample: sample, anchors: anchors)
            .filter { $0.kind == .leaf }
    }

    private func meanDrift(_ early: [AmbientParticle], _ late: [AmbientParticle]) -> CGFloat {
        guard early.count == late.count, !early.isEmpty else { return 0 }
        let total = zip(early, late).reduce(CGFloat(0)) { partial, pair in
            partial + hypot(pair.1.x - pair.0.x, pair.1.y - pair.0.y)
        }
        return total / CGFloat(early.count)
    }

    private func paceMultiplier(_ tier: WeatherTier) -> Double {
        switch tier {
        case .calm: 1
        case .active: 1.5
        case .surge: 1.8
        case .storm: 2.4
        }
    }

    private func paceBriskness(_ tier: WeatherTier) -> Double {
        switch tier {
        case .calm: 0
        case .active: 0.35
        case .surge: 0.6
        case .storm: 1
        }
    }

    @MainActor
    private static func raster(draw: @escaping (inout GraphicsContext, CGSize) -> Void) -> Data? {
        let view = Canvas { context, size in
            draw(&context, size)
        }
        .frame(width: 32, height: 32)
        .background(Color.black)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: 32, height: 32)
        renderer.scale = 1
        guard let image = renderer.cgImage, let data = image.dataProvider?.data else { return nil }
        return data as Data
    }
}
