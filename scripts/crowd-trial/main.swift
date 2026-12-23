// The crowd trial: times the simulation and films it from above, one pixel per person.
//   crowd-trial bench [day|battle|fight|siege|bridge|giant|field|edits] [bodies] [threads]
//   crowd-trial look <scene> second | stuck <scene> seconds | map <scene> second | lanes second ... | hash steps
//   crowd-trial movie day|outbreak|bridge|giant|siege out.mp4 [seconds]
//   crowd-trial frames <scene> outdir second second ...
//   crowd-trial odds [zombies] [soldiers]: how both measured sides fare around four different doors
// Built by scripts/crowd-trial/build.sh.
import AVFoundation
import Foundation
import simd
import VoxelEngine
@testable import WorldSim

func loadNow() -> Double { var l = [Double](repeating: 0, count: 3); getloadavg(&l, 3); return l[0] }
/// Processor time of this thread: what a step costs when the machine is busy with other work.
func spent() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) * 1e-6 }
/// Instructions and cycles of the whole process, all and on the fast cores alone. Cycles at 3.2 GHz are the time on an idle M1.
func counters() -> SIMD4<Double> {
    var r = rusage_info_v6()
    _ = withUnsafeMutablePointer(to: &r) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) } }
    return SIMD4(Double(r.ri_instructions), Double(r.ri_cycles), Double(r.ri_pinstructions), Double(r.ri_pcycles))
}
func milliseconds(_ d: Duration) -> Double { Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) * 1e-15 }
extension Array where Element == Double {
    func at(_ q: Double) -> Double { isEmpty ? .nan : sorted()[Swift.min(count - 1, Int(q * Double(count)))] }
}

final class Scene {
    let box: BoxWorld, world: CrowdWorld, name: String
    var input = SimInput(truth: Truth()), cues: [(step: Int, cue: Cue)] = []
    private var n = 0
    static let sources: [SIMD3<Float>] = [[40, 23, 0], [158, 45, 0], [158, 230, 0], [40, 206, 0]]

    init(_ name: String, bodies: Int? = nil, threads: Int = 1) {
        self.name = name; box = BoxWorld(open: ["siege", "fight", "squad"].contains(name))
        var streets: [SIMD3<Float>] = [[40, 23, 0], [40, 230, 0]]
        if name == "squad" { for k in 0..<5 { let y = 44.4 + Float(k) * 2.3; box.place(low: [61, y, -1], high: [61.35, y + 1.6, 0.4], material: .stone, instance: 9); box.place(low: [75, y + 0.6, -1], high: [75.35, y + 1.9, 0.4], material: .wood, instance: 10) } }
        if name == "siege" { Self.rampart(box); streets = [[40, 23, 0], [40, 80, 0]] }
        world = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: streets, seed: 41, capacity: max(24_000, (bodies ?? 0) * 11 / 10), threads: threads)
        switch name {
        case "day": people(bodies ?? 9000)
        case "outbreak": people(9000); let all = bodies ?? 10_000
            cues = [([40, 23, 0], 5, 1600), ([79, 23, 0], 2, 1560), ([40, 69, 0], 2, 1600), ([158, 230, 0], 1, 1800)].map { (at: SIMD3<Float>, share: Int, step: Int) in (step, .outbreak(at: at, count: all * share / 10)) }
        case "battle":
            let all = bodies ?? 20_000; people(all * 9 / 20)
            world.step(input)
            for at in Self.sources { cues.append((0, .outbreak(at: at, count: all / 8))) }
            for k in 0..<all / 20 { hold([80, k % 2 == 0 ? 93 : 157, 0]) }
        case "bridge":
            for p in [SIMD3<Float>(80, 160, 0), [40, 175, 0], [80, 200, 0], [119, 180, 0], [158, 172, 0], [119, 204, 0], [40, 206, 0], [158, 204, 0]] { world.addSpot(p) }
            for i in 0..<(bodies ?? 5000) {
                guard let id = world.spawn(.civilian, near: [80, 74, 0], spread: 60) else { continue }
                let r = Int(id.index); world.store.columns.goal[r] = UInt16(i % 8); world.store.columns.timer[r] = 0
            }
        case "street":      // Two streams of a thousand, back and forth through 86 units of street four wide.
            for x: Float in [37.5, 42] { box.place(low: [x, 4, -1], high: [x + 0.5, 90, 3], material: .stone, instance: 2000) }
            world.addSpot([40, 2, 0]); world.addSpot([40, 94, 0])
            for i in 0..<(bodies ?? 2000) {
                guard let id = world.spawn(.civilian, near: i % 2 == 0 ? [40, 2, 0] : [40, 94, 0], spread: 28) else { continue }
                world.store.columns.goal[Int(id.index)] = UInt16(1 - i % 2)
            }
        case "giant": people(bodies ?? 9000); cues = [(1500, .kaiju(target: 12))]
        case "siege":       // A thousand hold a wall with one breach against ten thousand, and a giant comes through.
            let all = bodies ?? 10_000
            for p in [SIMD3<Float>(60, 30, 0), [158, 86, 0], [40, 86, 0], [100, 92, 0], [72, 92, 0], [128, 92, 0]] { world.addSpot(p) }
            cues = [(0, .soldiers(at: [50, 61.9, 1.8], facing: [0, -1], count: 200)), (0, .soldiers(at: [150, 61.9, 1.8], facing: [0, -1], count: 200)),
                    (0, .soldiers(at: [100, 76, 0], facing: [0, -1], count: 360)), (0, .soldiers(at: [78, 72, 0], facing: [1, -0.6], count: 120)), (0, .soldiers(at: [122, 72, 0], facing: [-1, -0.6], count: 120))]
            for x: Float in [30, 65, 100, 135, 170] { cues.append((60, .outbreak(at: [x, 16, 0], count: all / 5))) }
            cues.append((1500, .kaiju(target: 0)))
        case "squad":       // Eight behind low walls against ten across fourteen units.
            for k in 0..<18 {
                let ours = k < 8, id = world.store.spawn(k % 9 == 4 ? .heavy : .rifle, at: ours ? [60 - Float(k % 2) * 0.6, 46.4 + Float(k) * 0.95] : [76.4 + Float(k % 2) * 0.6, 45 + Float(k - 8) * 1.05], height: 0)!, i = Int(id.index)
                world.store.columns.look[i] = UInt16(k * 911); world.store.columns.yaw[i] = ours ? 0 : 32768
                if !ours { world.life.greet(world.frame, i); world.life.minds[i].side = 2 }
            }
        case "fight":       // 100 armed and 200 infected, 500 bystanders, 200 rounds in the air and 300 pieces falling or fallen.
            world.addSpot([20, 50, 0]); world.addSpot([180, 50, 0]); world.addSpot([100, 20, 0])
            for k in 0..<(500) { _ = world.spawn(.civilian, near: [k % 2 == 0 ? 60 : 130, 60, 0], spread: 25) }
            cues = [(0, .soldiers(at: [90, 50, 0], facing: [1, 0], count: 100)), (0, .outbreak(at: [112, 50, 0], count: 200))]
        default: fatalError("unknown scene \(name)")
        }
    }

    private func people(_ count: Int) {
        input.truth.machines = box.plots.enumerated().map { k, p in
            Truth.Machine(id: UInt32(k), site: .busy, load: 0.5, residents: count / 40 + (k < count % 40 ? 1 : 0), atWork: 0, low: p.low, high: p.high) }
    }
    private func hold(_ at: SIMD3<Float>) {
        guard let id = world.spawn(.rifle, near: at, spread: 14) else { return }
        world.store.columns.flags[Int(id.index)].insert(.holding)
    }
    /// A wall 200 long and three thick, 1.8 high, with stairs behind it and one breach in the middle.
    private static func rampart(_ box: BoxWorld) {
        // A gatehouse stands over the breach.
        for x: Float in [93, 104] { box.place(low: [x, 60, 1.8], high: [x + 3, 63, 5], material: .stone, instance: 3003) }
        box.place(low: [96, 60, 3.6], high: [104, 63, 5], material: .stone, instance: 3003)
        box.place(low: [0, 60, -1], high: [96, 63, 1.8], material: .stone, instance: 3000); box.place(low: [104, 60, -1], high: [200, 63, 1.8], material: .stone, instance: 3001)
        for x: Float in [20, 45, 70, 126, 151, 176] { for i in 0..<9 { box.place(low: [x, 63 + Float(i) * 0.7, -1], high: [x + 4, 63.7 + Float(i) * 0.7, 1.8 - Float(i + 1) * 0.18], material: .stone, instance: 3002) } }
    }
    /// Keeps the load of the "fight" scene at its stated size.
    private func top() {
        let l = world.life, f = world.frame, c = world.store.columns
        if n < 40 { for k in 0..<8 { let x = 95 + Float((n * 8 + k) % 40) * 0.8, y = 38 + Float((n * 8 + k) / 40) * 3; l.shed(f, world, .max, [x, y, 6], [x + 0.5, y + 0.5, 6.5]) } }
        if n % 30 == 0 { let horde = world.infected; if horde < 200 { cues.append((n, .outbreak(at: [112, 50, 0], count: 200 - horde))) } }
        guard l.armedCount > 0 else { return }
        var k = 0
        while l.roundCount < 200 {
            let i = Int(l.armed[(n * 7 + k) % l.armedCount]), a = Keyed.unit(Keyed.mix(UInt64(n * 1000 + k))) * 2 * .pi; k += 1
            l.rounds[l.roundCount] = Round(x: c.place[i].x, y: c.place[i].y, z: c.height[i] + 0.7, vx: cos(a) * Arm.speed, vy: sin(a) * Arm.speed, vz: 0, owner: Int32(i), generation: c.generation[i], force: 1, life: 14, damage: 100, side: 0, fresh: 1)
            l.roundCount += 1
        }
    }
    func step() {
        input.cues = cues.filter { $0.step == n }.map(\.cue)
        if name == "fight" { top(); input.cues = cues.filter { $0.step == n }.map(\.cue) }
        // Townspeople between the gate and the line when the horde arrives.
        if name == "siege", n == 600 { for k in 0..<300 { _ = world.spawn(.civilian, near: [k % 3 == 0 ? 90 : (k % 3 == 1 ? 110 : 100), 69, 0], spread: 6) } }
        world.step(input); n += 1
        for case let .edit(id, e) in world.events { edits.append((id, e)) }
    }
    /// Damage reaches the bricks between steps, outside the time measured.
    private var edits: [(InstanceID, Edit)] = []
    func settle() { for (id, e) in edits { box.apply(e, to: id) }; edits.removeAll(keepingCapacity: true) }
}

/// Who is still on his feet, counted from the first shot on.
func odds(_ zombies: Int, _ soldiers: Int) {
    for door in [2, 6, 11, 17] {
        let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 8000)
        var t = Truth(); t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: 20, atWork: 5, low: p.low, high: p.high) }
        w.step(SimInput(truth: t)); let open = w.staff.indices.filter { w.staff[$0].door >= 0 }
        t.held = [.init(job: 1, machine: UInt32(open[door % open.count]), gigabytes: zombies, mine: false)]; t.waiting = [.init(job: 2, gigabytes: soldiers, mine: true)]
        var first = -1, line = "door \(door):", total: [Double] = [], n = 0; let clock = ContinuousClock()
        while n < 3000, first < 0 || n - first <= 1500 {
            let start = clock.now; w.step(SimInput(truth: t)); total.append(milliseconds(clock.now - start))      // Walls stay whole: boxes cut to pieces would only slow the box world.
            if first < 0, w.life.tally.shots > 0 { first = n }
            if first >= 0, (n - first) % 150 == 0 { let m = w.muster(); line += String(format: "  %ds %.0f/%.0f", (n - first) / 30, 100 * Double(m.zombies.shown - m.zombies.lying) / Double(zombies), 100 * Double(m.soldiers.shown - m.soldiers.lying) / Double(soldiers)) }
            n += 1
        }
        print(line, String(format: "%% standing (zombies/soldiers); median %.2f p95 %.2f worst %.2f ms, load %.0f", total.at(0.5), total.at(0.95), total.max()!, loadNow())); print("   \(w.life.tally)")
    }
}

// MARK: Bench

func f0(_ v: Double) -> String { String(format: "%.1f", v) }
func bench(_ name: String, bodies: Int?, threads: Int) {
    let scene = Scene(name, bodies: bodies, threads: threads), w = scene.world, clock = ContinuousClock()
    for _ in 0..<150 { scene.step(); scene.settle() }
    if name == "fight" { for _ in 0..<150 { scene.step(); scene.settle() } }
    if name == "siege" { for _ in 0..<1050 { scene.step(); scene.settle() } }
    if name == "battle" { var n = 0; while w.population < (bodies ?? 20_000) * 199 / 200, n < 3000 { scene.step(); scene.settle(); n += 1 } }      // Until all have come up.
    while w.pathsBuilding { scene.step(); scene.settle() }
    w.timed = true
    var total: [Double] = [], own: [Double] = [], work: [Double] = [], by: [[Double]] = Array(repeating: [], count: 9)
    let before = counters()
    for _ in 0..<600 {
        let done = counters().x, start = clock.now, cpu = spent()
        scene.step(); w.withCrowd { _ in }
        defer { scene.settle() }
        total.append(milliseconds(clock.now - start)); own.append(spent() - cpu); work.append((counters().x - done) / 1e6)
        let p = w.phases; for (k, v) in [p.paths, p.grid, p.density, p.moods, p.fight, p.touch, p.move, p.life, p.poses].enumerated() { by[k].append(v) }
        if total.last! > 12 { print("  slow step: \(f0(total.last!)) ms, own \(f0(own.last!))", p) }
    }
    let used = counters() - before, share = used.w / used.y
    print(String(format: "  %.1f M instructions a step, %.0f%% of cycles on fast cores; there %.2f ms a step at 3.2 GHz", used.x / 6e8, share * 100, used.w / used.z * used.x / 600 / 3.2e6))
    print(String(format: "  instructions in one step: median %.1f M, worst %.1f M", work.at(0.5), work.max()!))
    let slow = total.indices.max { total[$0] < total[$1] }!, hard = work.indices.max { work[$0] < work[$1] }!
    print(String(format: "  slowest step: %.2f ms for %.1f M instructions; heaviest step: %.1f M instructions in %.2f ms", total[slow], work[slow], work[hard], total[hard]))
    let f = { (v: Double) in String(format: "%.2f", v) }
    print("\(name) bodies \(w.population) threads \(threads): median \(f(total.at(0.5))) p95 \(f(total.at(0.95))) p99 \(f(total.at(0.99))) worst \(f(total.max()!)) ms, cpu median \(f(own.at(0.5))) p99 \(f(own.at(0.99))) worst \(f(own.max()!)) | "
          + zip(["paths", "grid", "density", "moods", "fight", "touch", "move", "life", "poses"], by).map { "\($0) \(f($1.at(0.5)))" }.joined(separator: " ")
          + " | \(w.bytes / 1024 / 1024) MB, \(Columns.rowBytes + 4) B a row + 16 for the GPU | load \(f(loadNow()))")
    if name == "fight" || name == "battle" || name == "siege" { print("  \(w.life.tally), rounds \(w.life.roundCount), pieces \(w.life.chunkCount), dolls \(w.life.dollCount), squads \(w.life.squadCount)") }
}

func benchField() {
    let scene = Scene("day"), w = scene.world
    while w.pathsBuilding || w.population < 9000 { scene.step() }
    let paths = Fields(surface: Surface(low: [0, 0, -4], high: [200, 250, 40]))
    paths.surface.rebuildAll(scene.box); paths.refresh(scene.box, work: .max)
    var whole: [Double] = [], slices: [Double] = [], count = 0
    for k in 0..<20 {
        let g = paths.goal([[Float(8 + 9 * k % 180), 23, 0]]); paths.prepare(g, .person); var sum = 0.0
        while !paths.isReady(g, .person) { let t = spent(); paths.refresh(scene.box, work: CrowdWorld.pathWork); let d = spent() - t; slices.append(d); sum += d; count += 1 }
        whole.append(sum); paths.release(g)
    }
    print(String(format: "field: whole city %.2f ms over %.1f steps, per step median %.2f worst %.2f ms | load %.1f", whole.at(0.5), Double(count) / 20, slices.at(0.5), slices.max()!, loadNow()))
}

/// What the eye would notice, in numbers: does the crowd line up with the lattice, shake, or march in step?
func look(_ name: String, seconds: Int) {
    let scene = Scene(name), w = scene.world, c = w.store.columns
    for _ in 0..<seconds * 30 { scene.step() }
    // Rows and columns: strength of the half-unit wave (and its half) in the places of bodies in a press. 0 none, 1 perfect.
    // By chance alone it is about 1/sqrt(n).
    var wave = SIMD4<Double>.zero, pressed = 0.0, spacing: [Double] = []
    for i in 0..<w.store.rows where c.flags[i].contains(.alive) {
        var near = Float.infinity, count = 0
        w.neighbours(of: i, within: 1) { d in near = min(near, d); count += 1 }
        guard count >= 5, w.footing.view.clearance(c.place[i], c.height[i]).d > 1 else { continue }     // Walls line people up honestly.
        pressed += 1; spacing.append(Double(near))
        let p = SIMD2<Double>(c.place[i]) * 2 * 2 * .pi
        wave += SIMD4(cos(p.x), sin(p.x), cos(p.y), sin(p.y))
    }
    wave /= max(1, pressed)
    // Shake: how often a body's step turns back on the one before, and the size of such steps.
    let n = w.store.rows; var was = Array(UnsafeBufferPointer(start: c.place, count: n)), step = Array(repeating: SIMD2<Float>.zero, count: n)
    var back = 0, moves = 0, size: [Double] = [], paces: [Double] = [], phase = SIMD2<Double>.zero, walkers = 0.0
    for k in 0..<60 { scene.step()
        for i in 0..<min(n, w.store.rows) where c.flags[i].contains(.alive) && !c.flags[i].contains(.airborne) {
            let d = c.place[i] - was[i]; was[i] = c.place[i]
            if k > 0, simd_length(d) > 0.004, simd_length(step[i]) > 0.004 { moves += 1; if simd_dot(d, step[i]) < 0 { back += 1; size.append(Double(simd_length(d))) } }
            step[i] = d
        } }
    for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] == .walking { let a = Double(c.stride[i]) / 65536 * 2 * .pi; phase += SIMD2(cos(a), sin(a)); walkers += 1; paces.append(Double(simd_length(c.velocity[i]))) }
    print(String(format: "%@ after %d s: %.0f in a press away from walls, lattice wave x %.3f y %.3f (chance %.3f), nearest neighbour p10 %.2f median %.2f | steps turning back %.2f%%, their size median %.3f | strides in step %.3f (chance %.3f), pace p10 %.2f median %.2f p90 %.2f",
        name, seconds, pressed, hypot(wave.x, wave.y), hypot(wave.z, wave.w), 1 / max(1, pressed).squareRoot(), spacing.at(0.1), spacing.at(0.5),
        100 * Double(back) / Double(max(1, moves)), size.at(0.5), simd_length(phase) / max(1, walkers), 1 / max(1, walkers).squareRoot(), paces.at(0.1), paces.at(0.5), paces.at(0.9)))
}

/// The fullest 8 x 8 units and who is in them.
func fullest(_ name: String, seconds: Int) {
    let scene = Scene(name), w = scene.world, c = w.store.columns, f = w.footing.view
    for _ in 0..<seconds * 30 { scene.step() }
    struct Cell { var all = 0, resting = 0, walking = 0, still = 0, home = 0, ground = 0.0, goals: [Int: Int] = [:] }
    var cells: [SIMD2<Int32>: Cell] = [:]
    for n in 0..<f.base where f.z[n] > -.infinity { cells[simd_int(f.center(n) / 8), default: Cell()].ground += 0.25 }
    for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working {
        let k = simd_int(c.place[i] / 8); cells[k, default: Cell()].all += 1; cells[k]!.goals[Int(c.goal[i]), default: 0] += 1
        if c.flags[i].contains(.lingering) { cells[k]!.resting += 1 } else { cells[k]!.walking += 1; if simd_length(c.velocity[i]) < 0.15 { cells[k]!.still += 1 } }
        if c.seat[i] == Seat.homeward { cells[k]!.home += 1 }
    }
    var across = 0, walkers = 0
    for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working && !c.flags[i].contains(.lingering) && Int(c.goal[i]) < w.spotCount { walkers += 1; if (c.place[i].y < 125) != (w.spots[Int(c.goal[i])].at.y < 125) { across += 1 } }
    print("\(across) of \(walkers) walkers are bound for the other side of the bay")
    print("\(name) after \(seconds) s; places:", (0..<w.spotCount).filter { w.spots[$0].home < 0 }.map { "\($0):\(w.spots[$0].taken)/\(w.spots[$0].room) of \(Int(w.spots[$0].area))" }.joined(separator: " "))
    for (k, v) in cells.sorted(by: { ($0.value.all, $0.key.x, $0.key.y) > ($1.value.all, $1.key.x, $1.key.y) }).prefix(14) {
        print("  at \(k.x * 8),\(k.y * 8): \(v.all) on \(Int(v.ground)) units; resting \(v.resting), walking \(v.walking) (\(v.still) stuck, \(v.home) homeward); goals", v.goals.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(4).map { "\($0.key):\($0.value)" }.joined(separator: " "))
    }
}

/// People per square unit of walkable ground, by ten-unit tile; the two busiest streets of numbers say where it jams.
func map(_ name: String, seconds: Int) {
    let scene = Scene(name), w = scene.world, c = w.store.columns, f = w.footing.view
    for _ in 0..<seconds * 30 { scene.step() }
    var n = Array(repeating: Array(repeating: 0.0, count: 20), count: 25), area = n, slow = 0, walking = 0
    for k in 0..<f.base where f.z[k] > -.infinity { let p = f.center(k); area[Int(p.y / 10)][Int(p.x / 10)] += 0.25 }
    for i in 0..<w.store.rows where c.flags[i].contains(.alive) { n[Int(c.place[i].y / 10)][Int(c.place[i].x / 10)] += 1
        if !c.flags[i].contains(.lingering) { walking += 1; if simd_length(c.velocity[i]) < 0.15 { slow += 1 } } }
    print("\(name) \(seconds) s: \(walking) walking, \(slow) of them stuck")
    for y in 0..<25 { print((0..<20).map { area[y][$0] < 4 ? "  . " : String(format: "%4.1f", n[y][$0] / area[y][$0]) }.joined()) }
}

/// The longest anyone on an errand stays put: time spent within half a unit of one spot.
func stuck(_ name: String, seconds: Int) {
    let scene = Scene(name), w = scene.world, c = w.store.columns
    var mark = Array(repeating: SIMD2<Float>.zero, count: w.store.capacity), since = Array(repeating: 0, count: w.store.capacity), worst = 0, inside = 0
    let limit = 30 * 30; var over = Set<Int>(), passes = 0, side = Array(repeating: 0, count: w.store.capacity)
    for t in 1...seconds * 30 { scene.step()
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) {
            let p = c.place[i]
            if c.flags[i].contains(.lingering) || simd_distance(p, mark[i]) > 0.5 { mark[i] = p; since[i] = t }
            worst = max(worst, t - since[i]); if t - since[i] > limit, over.insert(i).inserted, over.count < 6 { print("  held at", p, "goal", c.goal[i], "clear", w.footing.view.clearance(p, c.height[i]), "press", w.crowding(p), "t", t / 30) }
            let s = p.y < 8 ? 1 : (p.y > 88 ? 2 : 0); if s != 0 { if side[i] != 0, side[i] != s { passes += 1 }; side[i] = s }
        }
        if t % 3600 == 0 { inside = (0..<w.store.rows).filter { c.place[$0].y > 8 && c.place[$0].y < 88 && abs(c.place[$0].x - 40) < 2 }.count
            print("\(name) \(t / 30) s: longest hold-up so far \(worst / 30) s, \(over.count) people held more than 30 s, \(inside) in the street, \(passes) passages") }
    }
}

/// The two-stream street cut across: people going up and down by half-unit column, density and mean speed along the street.
func lanes(seconds: [Int]) {
    let scene = Scene("street"), w = scene.world, c = w.store.columns; var t = 0
    for s in seconds { while t < s * 30 { scene.step(); t += 1 }
        print("street at \(s) s; columns x 38...42; number going to high y : low y, mean speed along own way")
        for y in stride(from: 0, to: 96, by: 8) {
            print(String(format: "y %3d ", y) + (0..<8).map { k in
                var up = 0, down = 0, v: Float = 0
                for i in 0..<w.store.rows where c.place[i].y >= Float(y) && c.place[i].y < Float(y + 8) && Int((c.place[i].x - 38) * 2) == k && c.place[i].x >= 38 && !c.flags[i].contains(.lingering) {
                    let u: Float = c.goal[i] == 1 ? 1 : -1; if u > 0 { up += 1 } else { down += 1 }; v += c.velocity[i].y * u }
                return up + down == 0 ? "      .      " : String(format: "%3d:%-3d %5.2f", up, down, v / Float(up + down)) }.joined(separator: " |"))
        } }
}

// MARK: Pictures

struct Canvas {
    static let k = 4, w = 200 * k, h = 250 * k      // Four pixels a unit: a person is one pixel.
    var px: [UInt32]
    static func rgb(_ r: Int, _ g: Int, _ b: Int) -> UInt32 { UInt32(255) << 24 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b) }

    static func city(_ box: BoxWorld) -> Canvas {
        var c = Canvas(px: Array(repeating: 0, count: w * h))
        c.paint(box, 0..<w, 0..<h)
        return c
    }
    /// Ground and walls of one part, as they are now.
    mutating func paint(_ box: BoxWorld, _ xs: Range<Int>, _ ys: Range<Int>) {
        let w = Self.w, k = Self.k, rgb = Self.rgb
        for y in ys { for x in xs {
            let p = SIMD2((Float(x) + 0.5) / Float(k), (Float(y) + 0.5) / Float(k)), z = box.support([p.x, p.y, 30]).z
            var v: UInt32
            if box.water(at: p) != nil, z < -0.2 { v = rgb(24, 46, 66) }
            else if z < 0 { v = rgb(58, 60, 58) }
            else if z < 0.6 { v = rgb(42, 44, 52) }
            else { let s = min(30, Int(z * 2)); v = rgb(70 + s, 74 + s, 88 + s) }
            // A dark south-east edge gives the roofs height.
            if z > 0.6, box.support([p.x + 0.4, p.y + 0.4, 30]).z < z - 0.5 { v = rgb(52, 55, 68) }
            px[y * w + x] = v
        } }
    }

    mutating func draw(_ world: CrowdWorld) {
        world.withCrowd { bodies in
            for b in bodies where b.generation != 0 {
                let z = Float(b.z) / 64, x = Int(Float(b.x) / 64 * Float(Self.k)), y = Int(Float(b.y) / 64 * Float(Self.k))
                if b.kind == .debris { let r = max(1, Int(b.look) * Self.k / 128); for dy in -r..<r { for dx in -r..<r { put(x + dx, y + dy, Self.rgb(150, 140, 126)) } }; continue }
                if b.kind == .kaiju {
                    for dy in -6...6 { for dx in -6...6 where dx * dx + dy * dy <= 38 { put(x + dx, y + dy, dx * dx + dy * dy < 16 ? Self.rgb(255, 150, 70) : Self.rgb(190, 84, 40)) } }
                    continue
                }
                let lit = Int(b.look & 31)
                var c: UInt32
                switch b.kind {
                case .zombie: c = Self.rgb(96 + lit, 190 + lit, 70)
                case .runner: c = Self.rgb(190, 255, 60)
                case .rifle, .heavy: c = Self.rgb(110, 170, 255)
                default: c = [Self.rgb(236, 214, 178), Self.rgb(226, 170, 120), Self.rgb(206, 200, 214), Self.rgb(238, 232, 220)][Int(b.look >> 5 & 3)]
                    if b.posture == .running { c = Self.rgb(255, 120 + lit, 96) }
                }
                if b.posture == .down { c = Self.rgb(150, 60, 70) }
                if b.posture == .dead { c = b.kind == .zombie || b.kind == .runner ? Self.rgb(58, 84, 48) : Self.rgb(120, 40, 48) }
                if z > 1, b.posture == .down { put(x, y, Self.rgb(14, 14, 18)); put(x, y - Int(z * 3), Self.rgb(255, 240, 160)) } else { put(x, y, c) }
            }
        }
    }
    /// Tracers of the rounds fired in this step.
    mutating func trace(_ events: [SimEvent]) {
        for case let .shot(a, b, hit) in events {
            let d = b - a, n = max(1, Int(simd_length(d) * Float(Self.k)))
            for t in 0...n { let p = a + d * (Float(t) / Float(n)); put(Int(p.x * Float(Self.k)), Int(p.y * Float(Self.k)), hit && t == n ? Self.rgb(255, 255, 255) : Self.rgb(255, 214, 110)) }
        }
    }
    @inline(__always) private mutating func put(_ x: Int, _ y: Int, _ c: UInt32) { if x >= 0, y >= 0, x < Self.w, y < Self.h { px[y * Self.w + x] = c } }

    func image() -> CGImage {
        px.withUnsafeBytes { raw in
            CGImage(width: Self.w, height: Self.h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                    provider: CGDataProvider(data: Data(raw) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
    }
}

func save(_ image: CGImage, _ path: String) {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, image, nil); CGImageDestinationFinalize(d)
}

func movie(_ name: String, _ path: String, seconds: Int) throws {
    let scene = Scene(name), url = URL(fileURLWithPath: path), scale = 2
    var city = Canvas.city(scene.box), seen = scene.box.revision
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4), size = (Canvas.w * scale, Canvas.h * scale)
    let track = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.0, AVVideoHeightKey: size.1,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 40_000_000]])
    let feed = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: size.0, kCVPixelBufferHeightKey as String: size.1])
    writer.add(track); writer.startWriting(); writer.startSession(atSourceTime: .zero)
    for _ in 0..<(name == "day" ? 2400 : name == "outbreak" ? 2250 : name == "giant" ? 1560 : name == "bridge" ? 4500 : 30) { scene.step(); scene.settle() }
    for f in 0..<seconds * 30 {
        try autoreleasepool {
            scene.step(); scene.settle()
            for r in scene.box.revision == seen ? [] : scene.box.dirty(since: seen) {
                let k = Float(Canvas.k), x = Int(max(0, r.low.x * k - 4))..<Int(min(Float(Canvas.w), r.high.x * k + 4)), y = Int(max(0, r.low.y * k - 4))..<Int(min(Float(Canvas.h), r.high.y * k + 4))
                city.paint(scene.box, x, y)
            }
            seen = scene.box.revision
            var c = city; c.trace(scene.world.events); c.draw(scene.world)
            while !track.isReadyForMoreMediaData { usleep(1000) }
            var out: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, feed.pixelBufferPool!, &out)
            let b = out!; CVPixelBufferLockBaseAddress(b, [])
            let base = CVPixelBufferGetBaseAddress(b)!, stride = CVPixelBufferGetBytesPerRow(b)
            c.px.withUnsafeBufferPointer { px in
                for y in 0..<Canvas.h {
                    let row = (base + y * scale * stride).assumingMemoryBound(to: UInt32.self)
                    for x in 0..<Canvas.w { let v = px[y * Canvas.w + x]; for s in 0..<scale { row[x * scale + s] = v } }
                    for s in 1..<scale { memcpy(base + (y * scale + s) * stride, row, size.0 * 4) }
                }
            }
            CVPixelBufferUnlockBaseAddress(b, [])
            guard feed.append(b, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30)) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
    }
    track.markAsFinished()
    let done = DispatchSemaphore(value: 0); writer.finishWriting { done.signal() }; done.wait()
    print("\(path) \(seconds) s, \(scene.world.population) bodies, \(scene.world.infected) infected at the end, status \(writer.status.rawValue)")
}

// Ask for the fast cores, as the app's simulation thread will.
pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
let a = CommandLine.arguments
switch a.count > 1 ? a[1] : "" {
case "film": try film(a[2], a[3], Array(a[4...]))
case "still": still(a[2], a[3], Array(a[4...]))
case "opening":
    for _ in 0..<3 { let box = BoxWorld(), clock = ContinuousClock(), start = clock.now
        let w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, threads: 1), built = milliseconds(clock.now - start)
        print(String(format: "opening %.0f ms: ground %.0f, surface %.0f, portals %.0f", built, w.opening.ground, w.opening.surface, w.opening.portals)) }
case "bench": a.count > 2 && a[2] == "edits" ? benchEdits() : a.count > 2 && a[2] == "field" ? benchField() : bench(a.count > 2 ? a[2] : "battle", bodies: a.count > 3 ? Int(a[3]) : nil, threads: a.count > 4 ? Int(a[4])! : 1)
case "odds": odds(a.count > 2 ? Int(a[2])! : 584, a.count > 3 ? Int(a[3])! : 240)
case "look": look(a[2], seconds: Int(a[3])!)
case "hash":        // The full load on 1, 2 and 4 threads: every step's hash must agree.
    let runs = [1, 1, 2, 4].map { t in let s = Scene("battle", threads: t); return (0..<Int(a[2])!).map { _ in s.step(); return s.world.stateHash } }
    for (r, t) in zip(runs, [1, 1, 2, 4]) { print("\(t) threads: first difference", zip(r, runs[0]).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? "none", "last hash", r.last!) }
case "air":         // How many people a giant has off the ground at once.
    let scene = Scene(a[2]), c = scene.world.store.columns; var most = 0, sum = 0, n = 0
    for t in 0..<Int(a[3])! * 30 { scene.step(); scene.settle(); guard !scene.world.life.giants.isEmpty else { continue }
        let up = (0..<scene.world.store.rows).reduce(0) { $0 + (c.flags[$1].contains(.alive) && c.kind[$1].rawValue < 10 && (c.flags[$1].contains(.airborne) || scene.world.life.minds[$1].doll != Store.none) ? 1 : 0) }
        most = max(most, up); sum += up; n += 1; if t % 150 == 0 { print("air: \(t / 30) s, \(up) up, most so far \(most)") } }
    print("air: most \(most) at once, mean \(sum / max(1, n)), \(scene.world.life.tally)")
case "fullest": fullest(a[2], seconds: Int(a[3])!)
case "stuck": stuck(a[2], seconds: Int(a[3])!)
case "lanes": lanes(seconds: a[2...].compactMap(Int.init))
case "map": map(a[2], seconds: Int(a[3])!)
case "movie": try movie(a[2], a[3], seconds: a.count > 4 ? Int(a[4])! : 25)
case "frames":
    let scene = Scene(a[2]); var n = 0
    for s in a[4...].compactMap(Int.init) { while n < s * 30 { scene.step(); scene.settle(); n += 1 }
        var c = Canvas.city(scene.box); c.trace(scene.world.events); c.draw(scene.world); save(c.image(), "\(a[3])/\(a[2])-\(s).png")
        var k: [BodyKind: Int] = [:], run = 0, down = 0; scene.world.withCrowd { for b in $0 where b.generation != 0 { k[b.kind, default: 0] += 1; run += b.posture == .running ? 1 : 0; down += b.posture == .down ? 1 : 0 } }
        print(s, "s", k, "running", run, "down", down, scene.world.life.tally) }
default: print("usage: crowd-trial bench|look|movie|frames ...")
}
