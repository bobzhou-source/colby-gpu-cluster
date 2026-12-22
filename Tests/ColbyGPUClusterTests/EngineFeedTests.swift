import CoreGraphics
import Foundation
@testable import VoxelEngine
import WorldSim
import XCTest
@testable import ColbyGPUCluster

/// Plays SceneChange lists into plain values, the way an engine would, so two histories can be compared.
struct FeedReplay {
    struct Body: Equatable { var now: Instance, edits: [Edit] }
    var models: [ModelID: Int] = [:], bodies: [InstanceID: Body] = [:], lights: [Light] = [], sky: Sky?, plumes: [Plume] = [], land = 0
    var faults: [String] = []
    mutating func apply(_ changes: [SceneChange]) {
        for change in changes { switch change {
            case let .define(id, boxes):
                if boxes.isEmpty, bodies.values.contains(where: { $0.now.model == id }) { faults.append("freed a model in use: \(id)") }
                models[id] = boxes.isEmpty ? nil : boxes.count
            case let .put(id, body):
                if models[body.model] == nil { faults.append("no such model: \(body.model)") }
                bodies[id] = .init(now: body, edits: [])
            case let .move(id, to, yaw, _):
                if bodies[id] == nil { faults.append("moved a stranger") }
                bodies[id]?.now.position = to; bodies[id]?.now.yaw = yaw
            case let .remove(id): if bodies.removeValue(forKey: id) == nil { faults.append("removed a stranger") }
            case .edit(let id, .restore): if bodies[id] == nil { faults.append("edited a stranger") }; bodies[id]?.edits = []
            case let .edit(id, edit): if bodies[id] == nil { faults.append("edited a stranger") }; bodies[id]?.edits.append(edit)
            case let .lights(all): lights = all
            case let .sky(next): sky = next
            case let .plumes(all): plumes = all
            case let .terrain(_, _, columns, heights, paint, water): land = columns
                if heights.count != paint.count || heights.count != water.count || heights.count % columns != 0 { faults.append("ragged terrain") }
        } } }
    static func bytes(_ changes: [SceneChange]) -> Int {
        changes.reduce(0) { sum, change in sum + 8 + { switch change {
            case let .define(id, boxes): id.utf8.count + boxes.count * 48
            case let .put(_, body): 56 + body.model.utf8.count
            case .move: 28; case .remove: 8; case .edit: 36
            case let .lights(all): all.count * 32
            case .sky: 144
            case let .plumes(all): all.count * 64
            case let .terrain(_, _, _, heights, _, _): heights.count * 12 } }() } }
}

@MainActor final class EngineFeedTests: XCTestCase {
    private struct City { let scape: CityScape, paths: CitySceneStaticPaths, sim = CityWorldSimulation(), start: Date, t: Double, density: CGFloat
        init(_ snapshot: ClusterSnapshot, t: Double = 0.5, density: CGFloat = 8) { start = snapshot.generatedAt; self.t = t; self.density = density
            scape = CityScape.build(snapshot: snapshot); paths = CitySceneStaticPaths(scape: scape)
            sim.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation()) }
        @MainActor func input(_ seconds: Double, still: Bool = false, show: CityFantasyShowcase? = nil) -> CityEngineFeed.Input {
            let date = start + seconds, sample = CityPalette.frame(date: date, demo: false, dayFraction: t).sample
            let frame = sim.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: still, sample: sample, fantasyShowcase: show, demo: true)
            return .init(scape: scape, paths: paths, frame: frame, sample: sample, stages: sim.stages, date: date, reduceMotion: still, density: density) } }

    private func run(_ name: String, _ snapshot: ClusterSnapshot, t: Double = 0.5, seconds: Double = 60, density: CGFloat = 8, show: CityFantasyShowcase? = nil) {
        let city = City(snapshot, t: t, density: density), feed = CityEngineFeed(), steps = Int(seconds * 12), clock = ContinuousClock()
        var replay = FeedReplay(), times: [Double] = [], sizes: [Int] = [], counts: [Int] = [], first = 0.0, firstBytes = 0, last: CityEngineFeed.Input?, tally: [String: Int] = [:], puts: [String: Int] = [:]
        for i in 0...steps { let input = city.input(Double(i) / 12, show: show); last = input
            var changes: [SceneChange] = []
            let took = clock.measure { changes = feed.update(input) }, ms = Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1000, bytes = FeedReplay.bytes(changes)
            replay.apply(changes)
            if i == 0 { (first, firstBytes) = (ms, bytes) } else { times.append(ms); sizes.append(bytes); counts.append(changes.count)
                for c in changes { let k = switch c { case .define: "define"; case .put: "put"; case .move: "move"; case .remove: "remove"; case .edit: "edit"; case .lights: "lights"; case .sky: "sky"; case .plumes: "plumes"; case .terrain: "terrain" }; tally[k, default: 0] += 1
                    if case let .put(id, _) = c, let kind = feed.kind(of: id) { puts["\(kind)", default: 0] += 1 } } } }
        let again = feed.update(last!)
        XCTAssertTrue(again.isEmpty, "\(name): the same input twice gave \(again.count) changes")
        var fresh = FeedReplay(); let whole = CityEngineFeed(), all = whole.update(last!); fresh.apply(all)
        let heavy = all.compactMap { if case let .define(id, boxes) = $0 { (id, boxes.count) } else { nil } }.sorted { $0.1 > $1.1 }.prefix(4).map { "\($0.0.prefix(70)) \($0.1)" }.joined(separator: "; ")
        XCTAssertEqual(replay.faults, [], name); XCTAssertEqual(fresh.faults, [], name)
        XCTAssertEqual(feed.collisions, [], name); XCTAssertEqual(whole.collisions, [], name)
        XCTAssertEqual(Set(replay.bodies.keys).symmetricDifference(fresh.bodies.keys).count, 0, "\(name): instances differ")
        let odd = fresh.bodies.filter { replay.bodies[$0.key] != $0.value }
        XCTAssertTrue(odd.isEmpty, "\(name): \(odd.count) differ, e.g. \(odd.prefix(3).map { (whole.kind(of: $0.key), $0.value.now, replay.bodies[$0.key]?.now) })")
        XCTAssertTrue(fresh.bodies.values.allSatisfy { replay.models[$0.now.model] == fresh.models[$0.now.model] })
        XCTAssertEqual(replay.lights, fresh.lights, name); XCTAssertEqual(replay.sky, fresh.sky, name); XCTAssertEqual(replay.plumes, fresh.plumes, name)
        func pick(_ v: [Double], _ q: Double) -> Double { v.sorted()[min(v.count - 1, Int(Double(v.count) * q))] }
        let kinds = CityEngineFeed.Kind.allCases.map { "\($0) \(feed.count($0))" }.filter { !$0.hasSuffix(" 0") }.joined(separator: ", ")
        print("""
        FEED \(name): \(replay.bodies.count) instances, \(replay.models.count) models live, \(feed.modelsBuilt) built, \(replay.lights.count) lights, \(replay.plumes.count) plumes, \(replay.bodies.values.reduce(0) { $0 + $1.edits.count }) edits
          kinds: \(kinds)
          first scene \(String(format: "%.0f ms, %.1f MB", first, Double(firstBytes) / 1e6)); steps \(times.count)
          ms per step: median \(String(format: "%.3f p95 %.3f worst %.3f", pick(times, 0.5), pick(times, 0.95), times.max()!))
          changes per step: median \(pick(counts.map(Double.init), 0.5)) p95 \(pick(counts.map(Double.init), 0.95)); bytes: median \(pick(sizes.map(Double.init), 0.5)) p95 \(pick(sizes.map(Double.init), 0.95)) worst \(sizes.max()!)
          by change: \(tally.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
          parts (ms per run x runs): \(feed.spent.sorted { $0.value.seconds > $1.value.seconds }.map { "\($0.key) \(String(format: "%.3f", $0.value.seconds * 1000 / Double($0.value.runs)))x\($0.value.runs)" }.joined(separator: ", "))
          largest models: \(heavy)
          puts by kind: \(puts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        """) }

    func testColbyMinute() { run("colby day", CityScenario.fixture(.colby, date: SmallCity.now)) }
    /// The fitted popover on a Retina screen: about 0.5 points per projected unit.
    func testFittedViewMinute() { run("colby fit", CityScenario.fixture(.colby, date: SmallCity.now), density: 0.5); run("demo fit", CityScenario.fixture(.demo, date: SmallCity.now), density: 0.5) }
    func testColbyNight() { run("colby night", CityScenario.fixture(.colby, date: SmallCity.now), t: 0.95) }
    func testDemoMinute() { run("demo", CityScenario.fixture(.demo, date: SmallCity.now)) }
    func testLiveMinute() throws { let url = URL(fileURLWithPath: "/tmp/cgc-live-snap.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("no live snapshot on this Mac") }
        run("live", try CityScenario.readSnapshot(url)) }
    func testMythicMinutes() { for show in CityFantasyShowcase.allCases { run("show \(show.rawValue)", CityScenario.fixture(.colby, date: SmallCity.now), t: 0.8, seconds: 20, show: show) } }

    /// A held frame costs nothing, whatever the clock of the machine says.
    func testStillCityIsSilent() { let city = City(CityScenario.fixture(.demo, date: SmallCity.now)), feed = CityEngineFeed(), input = city.input(5, still: true)
        XCTAssertFalse(feed.update(input).isEmpty)
        for _ in 0..<3 { XCTAssertEqual(feed.update(input).count, 0) } }

    func testTruthKeepsEverySiteStateApart() {
        func node(_ state: String, _ status: NodeStatus, used: Int?, memory: SchedulerAllocation?) -> ClusterNode {
            .init(name: "n", gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 2, used: used)], state: state, status: status, stateLabel: state.capitalized, jobs: [], memoryMB: memory) }
        func site(_ n: ClusterNode, _ modes: [SiteState.Mode]) -> Truth.Site { CityEngineFeed.site(n, modes) }
        let up = node("MIXED", .partial, used: 1, memory: nil)
        XCTAssertEqual(site(up, [.lit, .lit]), .busy); XCTAssertEqual(site(up, [.lit, .vacant]), .partial)
        XCTAssertEqual(site(up, [.vacant, .vacant]), .free); XCTAssertEqual(site(up, [.unknown, .unknown]), .unknown)
        XCTAssertEqual(site(node("DRAINED", .drain, used: 0, memory: nil), [.closed, .closed]), .closed)
        XCTAssertEqual(site(node("DOWN", .drain, used: 0, memory: nil), [.closed, .closed]), .down) }
    func testResidentsAreMeasuredGigabytes() { let snapshot = CityScenario.fixture(.colby, date: SmallCity.now), machines = CityEngineFeed.truth(CityScape.build(snapshot: snapshot))
        let nodes = snapshot.nodes + snapshot.cpuNodes, expected = nodes.reduce(0) { $0 + Int((Double($1.memoryMB?.total ?? 0) / 1024).rounded()) }
        XCTAssertEqual(machines.reduce(0) { $0 + $1.residents }, expected); XCTAssertEqual(Set(machines.map(\.id)).count, machines.count)
        XCTAssertTrue(machines.allSatisfy { $0.atWork <= $0.residents })
        print("TRUTH", machines.count, "machines", expected, "residents", machines.reduce(0) { $0 + $1.atWork }, "at work", Dictionary(grouping: machines, by: \.site).mapValues(\.count)) }

    /// Every model the scenes above name, for scripts/bake_engine.sh. Set CGC_MODEL_LIST to a path to write it.
    /// One name must always mean the same boxes, or a baked file would show the wrong model.
    func testModelNamesMeanOneThing() throws {
        var list: [ModelID: [Box]] = [:], torn: Set<ModelID> = []
        func collect(_ snapshot: ClusterSnapshot, _ t: Double, _ show: CityFantasyShowcase? = nil, seconds: Int = 2) { let city = City(snapshot, t: t), feed = CityEngineFeed()
            for i in 0...(seconds * 12) { for c in feed.update(city.input(Double(i) / 12, show: show)) { if case let .define(id, boxes) = c, !boxes.isEmpty, !feed.isPose(id) {
                XCTAssertTrue(boxes.allSatisfy { $0.emissionGroup <= 255 }, id)
                if let old = list[id], old != boxes { torn.insert(id) }
                list[id] = boxes } } } }
        for t in [0.5, 0.3, 0.8, 0.95] { collect(CityScenario.fixture(.colby, date: SmallCity.now), t, seconds: 10); collect(CityScenario.fixture(.demo, date: SmallCity.now), t); collect(CityScenario.fixture(.civic, date: SmallCity.now), t) }
        for show in CityFantasyShowcase.allCases { collect(CityScenario.fixture(.colby, date: SmallCity.now), 0.8, show, seconds: 8) }
        let live = URL(fileURLWithPath: "/tmp/cgc-live-snap.json"); if let snapshot = try? CityScenario.readSnapshot(live) { for t in [0.5, 0.95] { collect(snapshot, t, seconds: 10) } }
        XCTAssertEqual(torn.sorted().prefix(12).map { $0 }, [], "\(torn.count) names mean different boxes in different cities")
        let sizes = list.sorted { $0.value.count > $1.value.count }
        print("MODELS \(list.count) names, \(list.values.reduce(0) { $0 + $1.count }) boxes; largest \(sizes.prefix(5).map { "\($0.key) \($0.value.count)" })")
        if let path = ProcessInfo.processInfo.environment["CGC_MODEL_LIST"] { try BoxList.write(list.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }, to: URL(fileURLWithPath: path)) } }
}
