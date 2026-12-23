import XCTest
import simd
@testable import ColbyGPUCluster

@MainActor final class ZDiagTests: XCTestCase {
    func testVehicleHeadings() throws {
        let snapshot = try CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json"))
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape), old = CityWorldSimulation(), start = snapshot.generatedAt
        old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
        let sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
        func all(_ f: CityVehicleFrame) -> [CityVehicle] { var out: [CityVehicle] = []; for (_, a) in f.commuteByPlotID { out += a }; out += f.ambient; out += f.queue; return out }
        var last: [String: (CGPoint, CGVector)] = [:], bad = 0, seen = Set<String>()
        for n in 220..<300 {
            let t = Double(n) / 30
            let frame = old.frame(scape: scape, staticPaths: paths, date: start + t, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true)
            let cars = all(frame.vehicles)
            for c in cars {
                let p = CGPoint(x: c.x, y: c.y), h = c.voxelHeading.direction
                if let (q, _) = last[c.id] {
                    let d = CGPoint(x: p.x - q.x, y: p.y - q.y), len = hypot(d.x, d.y)
                    if len > 0.02 {
                        let ang = abs(atan2(d.x * h.dy - d.y * h.dx, d.x * h.dx + d.y * h.dy) * 180 / .pi)
                        if ang > 22.5, seen.insert(c.id).inserted && bad < 40 {
                            bad += 1
                            print("DIAG t=\(t) \(c.id) kind=\(c.kind) pos=(\(p.x),\(p.y)) move=(\(d.x/len),\(d.y/len)) head=(\(h.dx),\(h.dy)) angle=\(ang) pose=\(c.pose.angle) style=\(c.roadStyle) parked=\(c.parked) resp=\(c.response as Any)")
                        }
                    }
                }
                last[c.id] = (p, h)
            }
        }
        print("DIAG done, bad=\(bad), cars=\(last.count)")
    }
}
