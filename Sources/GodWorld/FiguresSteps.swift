import simd
import VoxelEngine
import WorldSim

/// The sculptors mark the boxes of each limb, not a stride length. This lets us
/// find the sole without mistaking a staff, tail, hem or shadow for a foot.
struct FootPose {
    var boxes: [Box], legs: [Range<Int>]
    func sole(_ leg: Int) -> SIMD2<Float> {
        let limb = boxes[legs[leg]], floor = limb.lazy.map(\.low.z).min()!
        // Back edge of the lowest layer; a foot can include several toes.
        return [limb.lazy.filter { $0.low.z == floor }.map(\.low.x).min()!, floor]
    }
}

/// The four drawings supply the reach, the order of the feet, and the movement
/// above the hip. One half-round takes a shoe from touchdown to toe-off.
struct FootCycle {
    let keys: [FootPose], reach: Int, running: Bool
    /// A dragon in flight keeps its legs tucked up in every drawing.
    let grounded: Bool
    private let ahead: [Bool]
    var count: Int { reach == 0 ? keys.count : 4 * reach }
    init(_ poses: [FootPose], running: Bool) {
        keys = poses; self.running = running
        grounded = poses.contains { p in p.legs.indices.contains { p.sole($0).y == 0 } }
        guard poses.count == 4, grounded else { reach = 0; ahead = []; return }
        var spans = [Float](), leads = [Bool]()
        for i in poses[0].legs.indices {
            let x = poses.map { $0.sole(i).x }
            spans.append(x.max()! - x.min()!)
            leads.append(x[0] > x[2])
        }
        // Rounding a calf's four legs to whole voxels can give unequal spans.
        // All support the same body, so give them the same median excursion.
        reach = Int((spans.sorted()[spans.count / 2] / 2).rounded())
        ahead = leads
    }
    func beat(_ frame: Int) -> Int { reach == 0 ? frame : ((frame + reach / 2) / reach) & 3 }
    func pose(_ frame: Int) -> FootPose {
        let key = keys[beat(frame)]
        guard reach > 0 else { return key }
        var out = key
        for (i, range) in key.legs.enumerated() {
            let t = (frame + (ahead[i] ? 0 : 2 * reach)) % count
            let swing = max(0, t - 2 * reach), u = Float(swing) / Float(2 * reach)
            let lift = swing == 0 ? 0 : max(1, (4 * u * (1 - u) * min(Float(reach), running ? 4 : 2)).rounded())
            let x = Float(reach - t + swing * 2)
            let sole = key.sole(i), middle = ((keys[0].sole(i).x + keys[2].sole(i).x) / 2).rounded()
            let shift = SIMD3(middle + x - sole.x, 0, lift - sole.y)
            let height = max(1, key.boxes[range].lazy.map(\.high.z).max()! - sole.y)
            for j in range {
                // Keep the hip attached. Every box touching the sole moves as one.
                let weight = 1 - (key.boxes[j].low.z - sole.y) / height
                let delta = (shift * weight).rounded(.toNearestOrAwayFromZero)
                out.boxes[j].low += delta; out.boxes[j].high += delta
            }
        }
        return out
    }
    /// Measure again after posing: this is the distance passed to the simulator.
    func measured() -> Float {
        guard reach > 0 else { return 0 }
        let contact = pose(0).sole(0), release = pose(count / 2).sole(0)
        return 2 * abs(contact.x - release.x)
    }
}

extension Figures {
    static func hops(_ kind: BodyKind, young: Bool) -> Bool {
        switch kind {
        case .frog: !young // A tadpole swims.
        case .rabbit, .grasshopper, .marshmaw, .mimic, .hoppingVampire: true
        default: false
        }
    }
    static func leap(_ boxes: inout [Box], _ beat: Int) {
        let floor = boxes.lazy.map(\.low.z).min()!, dz = beat == 0 ? -floor : max(0, 1 - floor)
        if dz != 0 { for i in boxes.indices { boxes[i].low.z += dz; boxes[i].high.z += dz } }
    }
    /// Distance per complete cycle in the model's texels, before body scaling.
    static func travel(_ kind: BodyKind, _ look: UInt16) -> SIMD2<Float> {
        if kind == .kaiju || kind == .golem { return SIMD2(repeating: GiantPose.stride * 36) }
        let build = Int(look >> 8)
        if let lengths = FiguresPeoples.steps[kind] {
            return lengths[FiguresPeoples.Wear.all[build % FiguresPeoples.Wear.all.count].dress == .child ? 1 : 0]
        }
        if let lengths = FiguresAnimals.steps[kind] ?? FiguresMonsters.steps[kind] { return lengths[build % lengths.count] }
        return cityTravel(kind, build)
    }
}
