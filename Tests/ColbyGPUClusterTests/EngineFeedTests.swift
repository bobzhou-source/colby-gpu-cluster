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
    private struct City { let scape: CityScape, paths: CitySceneStaticPaths, sim = CityWorldSimulation(), start: Date, t: Double, density: CGFloat, window: CGRect?
        init(_ snapshot: ClusterSnapshot, t: Double = 0.5, density: CGFloat = 8, block: Bool = false) { start = snapshot.generatedAt; self.t = t; self.density = density
            scape = CityScape.build(snapshot: snapshot); paths = CitySceneStaticPaths(scape: scape)
            // One popover at street zoom, over the busiest part of town.
            let middle = scape.plots.first { $0.mode == .lit }?.footprint.cityCenter.cityProjection ?? .zero; window = block ? CGRect(x: middle.x - 88, y: middle.y - 85, width: 177, height: 170) : nil
            sim.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation()) }
        @MainActor func input(_ seconds: Double, still: Bool = false, show: CityFantasyShowcase? = nil) -> CityEngineFeed.Input {
            let date = start + seconds, sample = CityPalette.frame(date: date, demo: false, dayFraction: t).sample
            let frame = sim.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: still, sample: sample, fantasyShowcase: show, demo: true)
            return .init(scape: scape, paths: paths, frame: frame, sample: sample, stages: sim.stages, date: date, reduceMotion: still, density: density, window: window) } }

    private func run(_ name: String, _ snapshot: ClusterSnapshot, t: Double = 0.5, seconds: Double = 60, density: CGFloat = 8, block: Bool = false, show: CityFantasyShowcase? = nil) {
        let city = City(snapshot, t: t, density: density, block: block), feed = CityEngineFeed(), steps = Int(seconds * 12), clock = ContinuousClock()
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

    /// Not committed: what Feed sends for the live city, for Core's own tool.
    func testRecordForCore() throws { let snapshot = try CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json"))
        for (name, t) in [("live-day", 0.5), ("live-night", 0.95)] { let city = City(snapshot, t: t, density: 0.5), feed = CityEngineFeed(); var out = Recording()
            for i in 0...240 { out.write(Double(i) / 12, feed.update(city.input(Double(i) / 12))) }; try out.data.write(to: URL(fileURLWithPath: "/tmp/cgc-gpu-proto/engine/\(name).feed")); print("RECORDED", name, out.data.count) } }
    func testColbyMinute() { run("colby day", CityScenario.fixture(.colby, date: SmallCity.now)) }
    /// The fitted popover on a Retina screen: about 0.5 points per projected unit.
    func testFittedViewMinute() { run("colby fit", CityScenario.fixture(.colby, date: SmallCity.now), density: 0.5); run("demo fit", CityScenario.fixture(.demo, date: SmallCity.now), density: 0.5) }
    /// Street zoom looks at one block: gear elsewhere must rest.
    func testStreetViewMinute() { run("colby street", CityScenario.fixture(.colby, date: SmallCity.now), density: 5.2, block: true) }
    /// Fewer boxes, same picture. Only islands are big enough to be joined, and they always stand at heading 0;
    /// between headings a joined edge may round a few pixels differently.
    func testJoinedBoxesLookTheSame() throws { let url = URL(fileURLWithPath: "/tmp/cgc-live-snap.json"), snapshot = (try? CityScenario.readSnapshot(url)) ?? CityScenario.fixture(.colby, date: SmallCity.now)
        let city = City(snapshot), input = city.input(0), r = CityRenderer(scape: input.scape, staticPaths: input.paths, reduceMotion: false).configured(input.frame, .init(sample: input.sample, frame: input.frame, time: 0, flash: 0, cameraScale: 4, interacting: false, preparing: true))
        for p in input.scape.plots where p.isCivic { let whole = r.engineIsland(p, r.sitePose(for: p), waterfall: false).model.build(), less = whole.joined()
            if whole.boxCount > 20_000 { print("JOINED \(p.id): \(whole.boxCount) -> \(less.boxCount) boxes") }
            for angle in [0] { let a = whole.rasterize(angle: angle), b = less.rasterize(angle: angle)
                XCTAssertEqual(a.pixels.count, b.pixels.count); let odd = zip(a.pixels, b.pixels).reduce(0) { $0 + ($1.0.matchesStyle($1.1) && abs($1.0.z - $1.1.z) < 0.001 ? 0 : 1) }
                XCTAssertEqual(odd, 0, "\(p.id) heading \(angle)") } } }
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
    /// Who is a zombie, who stands at the gate, and what is simply not known.
    func testPulseCountsOnlyWhatItMeasured() throws { let json = """
        {"pulse":{"generated_at":"2026-12-22T06:32:57+00:00","nodes":{
          "n1":{"light":{"sampled_at":"2026-12-22T06:32:54+00:00","interval_s":30,"memory":{"total_bytes":1099511627776,"used_bytes":214748364800}}},
          "n2":{"light":{"sampled_at":"2026-12-22T06:02:54+00:00","interval_s":30,"memory":{"total_bytes":1099511627776,"used_bytes":214748364800}}},"n3":{}},
         "jobs":[{"job_id":"1","user":"bob","verdict":"idle","held":{"nodes":["n1"],"memory_mib":20480}},{"job_id":"2","user":"eve","verdict":"idle","held":{"nodes":["n1","n2"],"memory_mib":8192}},
                 {"job_id":"3","user":"eve","verdict":"resting","held":{"nodes":["n1"],"memory_mib":99999}},{"job_id":"4","user":"eve","verdict":"unknown","held":{"nodes":["n1"],"memory_mib":99999}}],
         "scheduler":{"observed_at":"2026-12-22T06:32:49+00:00","pending":{"by_reason":{"Resources":{"jobs":12,"memory_mib":393216,"memory_unknown_jobs":1},"Priority":{"jobs":4,"memory_mib":98304,"memory_unknown_jobs":0},"JobArrayTaskLimit":{"jobs":302,"memory_mib":2473984}},
           "jobs":[{"user":"bob","reason":"Priority","memory_mib":32768},{"user":"bob","reason":"BeginTime","memory_mib":32768}]},
          "ended":{"jobs":[{"job_id":"9","user":"bob","state":"OUT_OF_MEMORY","ended_at":"2026-12-22T06:32:20+00:00","nodes":["n1"]},{"job_id":"8","user":"eve","state":"FAILED","ended_at":"2026-12-22T06:20:20+00:00","nodes":["n1"]},{"job_id":"7","user":"eve","state":"COMPLETED","ended_at":"2026-12-22T06:32:20+00:00","nodes":["n1"]}]}}}}
        """
        let raw = try NodePulse.read(Data(json.utf8)), me = ClusterIdentity(clusterUsername: "bob", localUsername: ""), now = NodePulse.time("2026-12-22T06:33:00Z")!, p = CityPulse(raw, now: now, identity: me)
        XCTAssertEqual(p.atWork, ["n1": 200], "an old or missing reading is no reading")
        XCTAssertEqual(p.zombies, ["n1": .init(mine: 20, others: 4), "n2": .init(mine: 0, others: 4)])
        XCTAssertEqual(p.soldiers, .init(mine: 32, others: 448)); XCTAssertEqual(p.unmeasured, 1)
        XCTAssertEqual(p.crashes.map(\.job), ["9"]); XCTAssertEqual(p.crashes.first?.end, .outOfMemory); XCTAssertEqual(p.crashes.first?.mine, true)
        let late = CityPulse(raw, now: now + 3600, identity: me)
        XCTAssertNil(late.soldiers); XCTAssertTrue(late.zombies.isEmpty && late.atWork.isEmpty && late.crashes.isEmpty)
        let scape = CityScape.build(snapshot: CityScenario.fixture(.colby, date: SmallCity.now)), machines = CityEngineFeed.truth(scape, pulse: late)
        XCTAssertTrue(machines.allSatisfy { $0.atWork == 0 && [.unknown, .down, .closed].contains($0.site) }) }
    func testResidentsAreMeasuredGigabytes() { let snapshot = CityScenario.fixture(.colby, date: SmallCity.now), machines = CityEngineFeed.truth(CityScape.build(snapshot: snapshot))
        let nodes = snapshot.nodes + snapshot.cpuNodes, expected = nodes.reduce(0) { $0 + Int((Double($1.memoryMB?.total ?? 0) / 1024).rounded()) }
        XCTAssertEqual(machines.reduce(0) { $0 + $1.residents }, expected); XCTAssertEqual(Set(machines.map(\.id)).count, machines.count)
        XCTAssertTrue(machines.allSatisfy { $0.atWork <= $0.residents })
        print("TRUTH", machines.count, "machines", expected, "residents", machines.reduce(0) { $0 + $1.atWork }, "at work", Dictionary(grouping: machines, by: \.site).mapValues(\.count)) }

    /// Every model the scenes above name, for scripts/bake_engine.sh. Set CGC_MODEL_LIST to a path to write it.
    /// One name must always mean the same boxes, or a baked file would show the wrong model.
    func testModelNamesMeanOneThing() throws {
        var list: [ModelID: [Box]] = [:], here: [ModelID: [Box]] = [:], torn: Set<ModelID> = [], standing: Set<ModelID> = []
        func close() { for (id, boxes) in here { if let old = list[id], old != boxes { list["\(id)#\(list.count)"] = boxes } else { list[id] = boxes } }; here = [:] }
        func collect(_ snapshot: ClusterSnapshot, _ t: Double, _ show: CityFantasyShowcase? = nil, seconds: Int = 2) { let city = City(snapshot, t: t), feed = CityEngineFeed()
            for i in 0...(seconds * 12) { for c in feed.update(city.input(Double(i) / 12, show: show)) { if case let .define(id, boxes) = c, !boxes.isEmpty, !feed.isPose(id) {
                XCTAssertTrue(boxes.allSatisfy { $0.emissionGroup <= 255 }, id)
                if let old = here[id], old != boxes { torn.insert(id) }
                here[id] = boxes } } } }
        // Two cities may use one name for different ground; inside one city that would be a bug. The bake finds models by content, so it takes both.
        for t in [0.5, 0.3, 0.8, 0.95] { collect(CityScenario.fixture(.colby, date: SmallCity.now), t, seconds: 10) }
        for show in CityFantasyShowcase.allCases { collect(CityScenario.fixture(.colby, date: SmallCity.now), 0.8, show, seconds: 8) }
        close()
        for name in [CityScenario.Fixture.demo, .civic] { for t in [0.5, 0.3, 0.8, 0.95] { collect(CityScenario.fixture(name, date: SmallCity.now), t) }; close() }
        let live = URL(fileURLWithPath: "/tmp/cgc-live-snap.json"); if let snapshot = try? CityScenario.readSnapshot(live) { for t in [0.5, 0.3, 0.8, 0.95] { collect(snapshot, t, seconds: 10) }; standing = Set(here.keys); close() }
        XCTAssertEqual(torn.sorted().prefix(12).map { $0 }, [], "\(torn.count) names mean different boxes in one city")
        let sizes = list.sorted { $0.value.count > $1.value.count }
        print("MODELS \(list.count) names, \(list.values.reduce(0) { $0 + $1.count }) boxes; largest \(sizes.prefix(5).map { "\($0.key) \($0.value.count)" })")
        // Buildings and ground belong to one city. Only the real cluster's are worth shipping; any other is baked when it is met.
        let own = ["pavilion", "terrain", "shell", "ruin", "island", "plot", "civic", "hospital"]
        if standing.isEmpty { print("MODELS no live snapshot, so the list has no city of its own") }
        list = list.filter { m in standing.contains(m.key) || !own.contains { m.key.hasPrefix($0) } }
        print("MODELS \(list.count) names to ship")
        if let path = ProcessInfo.processInfo.environment["CGC_MODEL_LIST"] { try BoxList.write(list.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }, to: URL(fileURLWithPath: path)) } }

    /// Set CGC_SCENE_DUMP to a directory to write real scenes other slices can load without the app: scene.json, models.boxes, terrain.bin.
    func testSceneDump() throws { guard let root = ProcessInfo.processInfo.environment["CGC_SCENE_DUMP"] else { throw XCTSkip("CGC_SCENE_DUMP is not set") }
        let live = try? CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json")), colby = CityScenario.fixture(.colby, date: SmallCity.now)
        for (name, snapshot, t, show) in [("live-day", live ?? colby, 0.5, nil), ("colby-day", colby, 0.5, nil), ("colby-night", colby, 0.95, nil), ("colby-kaiju", colby, 0.8, CityFantasyShowcase.kaijuBeam)] {
            let city = City(snapshot, t: t), dir = URL(fileURLWithPath: root).appendingPathComponent(name); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var input = city.input(0, show: show); for i in 1...(12 * 12) { input = city.input(Double(i) / 12, show: show) }
            var boxes: [(name: String, boxes: [Box])] = [], instances: [[String: Any]] = [], edits: [[String: Any]] = [], out: [String: Any] = [:]
            func v(_ p: SIMD3<Float>) -> [Double] { [Double(p.x), Double(p.y), Double(p.z)] }; func v(_ p: SIMD2<Float>) -> [Double] { [Double(p.x), Double(p.y)] }
            for c in CityEngineFeed().update(input) { switch c {
                case let .define(id, b): boxes.append((id, b))
                case let .put(id, b): instances.append(["id": String(id), "model": b.model, "position": v(b.position), "yaw": Int(b.yaw), "scale": Double(b.scale), "tilt": v(b.tilt), "opacity": Double(b.opacity), "snow": Int(b.snow),
                    "castsShadow": b.castsShadow, "solid": b.solid, "outline": b.outline, "flat": b.flat, "tag": Int(b.tag)])
                case let .edit(id, .sphere(c, r, char)): edits.append(["id": String(id), "center": v(c), "radius": Double(r), "char": char])
                case let .edit(id, .box(lo, hi, char)): edits.append(["id": String(id), "low": v(lo), "high": v(hi), "char": char])
                case .edit, .move, .remove: XCTFail("a fresh scene only puts")
                case let .lights(all): out["lights"] = all.map { ["position": v($0.position), "color": Int($0.color), "radius": Double($0.radius), "intensity": Double($0.intensity), "beam": $0.beam.map(Int.init) ?? -1] as [String: Any] }
                case let .plumes(all): out["plumes"] = all.map { ["id": String($0.id), "kind": Int($0.kind.rawValue), "base": v($0.base), "reach": v($0.reach), "radius": v($0.radius), "strength": Double($0.strength), "rate": Double($0.rate), "color": Int($0.color), "age": Double($0.age)] as [String: Any] }
                case let .sky(s): out["sky"] = ["sun": v(s.sun), "shadow": v(s.shadow), "shadowOpacity": Double(s.shadowOpacity), "ambient": Double(s.ambient), "direct": Double(s.direct), "local": Double(s.local), "horizon": v(s.horizon), "tint": Double(s.tint), "mist": v(s.mist),
                    "night": Double(s.night), "overcast": Double(s.overcast), "wet": Double(s.wet), "snow": Double(s.snow), "chill": Double(s.chill), "dread": Double(s.dread), "flash": Double(s.flash), "season": v(s.season), "pools": Double(s.pools), "shroud": s.shroud,
                    "wind": v(s.wind), "rain": Double(s.rain), "snowfall": Double(s.snowfall), "ash": Double(s.ash)] as [String: Any]
                case let .terrain(origin, cell, columns, heights, paint, water): out["terrain"] = ["origin": v(origin), "cell": Double(cell), "columns": columns, "count": heights.count] as [String: Any]
                    var d = Data(); heights.withUnsafeBytes { d.append(contentsOf: $0) }; paint.withUnsafeBytes { d.append(contentsOf: $0) }; water.withUnsafeBytes { d.append(contentsOf: $0) }; try d.write(to: dir.appendingPathComponent("terrain.bin")) } }
            (out["instances"], out["edits"]) = (instances, edits)
            try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]).write(to: dir.appendingPathComponent("scene.json")); try BoxList.write(boxes, to: dir.appendingPathComponent("models.boxes"))
            print("SCENE \(name): \(instances.count) instances, \(boxes.count) models, \((out["plumes"] as? [Any])?.count ?? 0) plumes, \(edits.count) edits") } }
}
