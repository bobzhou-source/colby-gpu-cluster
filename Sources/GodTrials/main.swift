import Foundation
import GodWorld
import simd
import WorldSim

// Worlds without a picture: GodTrials FOLDER YEARS SEED... plays each seed's trial, one after the other, and writes what happened to FOLDER/t<seed>.json.
final class Clock: @unchecked Sendable { var now = 100.0 }
let words = CommandLine.arguments
guard words.count > 3, let years = Double(words[2]), years > 0 else { print("GodTrials FOLDER YEARS SEED..."); exit(2) }
let folder = URL(fileURLWithPath: words[1], isDirectory: true); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
setvbuf(stdout, nil, _IOLBF, 0)
for seed in words[3...].compactMap({ UInt64($0) }) {
    let began = Date(), plan = Desk.trialPlan(seed), side = plan.side, low = SIMD2<Float>(repeating: -Float(side) / 2), cells = side * side * 4, clock = Clock()
    let desk = Desk(map: Land(origin: low, width: side, depth: side), plan: plan)
    let driver = SimDriver(.init(now: { clock.now }, calendar: { clock.now }, show: { _, _, _ in }), automatic: false)
    func beat() { driver.stepOnce(); clock.now += SimDriver.dt; _ = driver.drain() }
    driver.post([.terrain(origin: low, cell: 0.5, columns: side * 2, heights: .init(repeating: 0, count: cells), paint: .init(repeating: 7 << 24, count: cells), water: .init(repeating: -1e9, count: cells))])
    driver.join(desk); driver.settle(on: SimGround(low: low, high: -low, streets: [], seed: seed))
    desk.setHaste(0); driver.show(); beat(); desk.startAudit(); desk.startTrial(seed); desk.sampleAudit(); desk.setHaste(10); if ProcessInfo.processInfo.environment["TRIAL_TIMES"] != nil { desk.timeTrial() }
    print("\(seed) \(plan.shape) \(side)")
    // Ten steps a beat; the god and the observer come by four times a second, the census half-yearly.
    let half = Int((Realm.secondsPerYear / 2 / SimDriver.dt / 10).rounded()), all = Int((years * 2).rounded()) * half
    var world = Duration.zero, watch = Duration.zero; let time = ContinuousClock()
    for k in 1...all {
        world += time.measure { beat() }; if k % 9 == 0 { watch += time.measure { desk.stepTrial() } }
        if k % half == 0 { desk.sampleAudit() }
        if k % (half * 10) == 0 { print("\(seed) year \(k / half / 2) after \(Int(Date().timeIntervalSince(began))) s"); try desk.trialReport().write(to: folder.appending(path: "t\(seed).json")) }
    }
    try desk.trialReport().write(to: folder.appending(path: "t\(seed).json")); print(desk.trialTimes); print("\(seed) ended after \(Int(Date().timeIntervalSince(began))) s: world \(world), watching \(watch)")
}
