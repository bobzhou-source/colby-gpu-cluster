import VoxelEngine
import WorldSim

extension Figures {
    public static let townCuts = FiguresPeoples.Wear.all.count
    // The city supplies the body. Gear needs the same measurements on and off it.
    static let townFit = FiguresPeoples.Folk(.civilian, [], []) { $0.styles = FiguresPeoples.Wear.styles }

    /// Keep the city's model IDs, close-up recipes, joints and foot tracking. Only
    /// a change to the actual geometry gets a new model, shared by everyone wearing it.
    public static func extending(_ models: [SceneChange], _ costumes: [CrowdCostume],
        ready: (ModelID) -> (body: [Box], left: SIMD3<Float>, right: SIMD3<Float>)) -> (models: [SceneChange], costumes: [CrowdCostume]) {
        typealias P = FiguresPeoples
        let town = BodyKind.civilian.rawValue, dog = BodyKind.dog.rawValue
        let sources = costumes.filter { $0.kind == town }
        var out = costumes.filter { $0.kind != town }, made = models
        var boxes: [ModelID: [Box]] = [:]
        for case let .define(id, b) in models { boxes[id] = b }
        let person = townFit
        var grips: [ModelID: (body: [Box], left: SIMD3<Float>, right: SIMD3<Float>)] = [:]
        for act in P.Act.allCases {
            for posture in act.postures {
                let base: Posture = switch posture {
                case .sleeping: .standing
                case .carrying, .scrambling: .walking
                case .feeding: .staggered
                default: posture
                }
                let source = sources.first { $0.posture == base.rawValue }!
                var c = source; c.posture = posture.rawValue; c.frames = []; c.shines = true
                for side in 0..<(posture == .dead ? 2 : 1) {
                    for wear in P.Wear.all {
                        let cut = wear.style + side * (source.frames.count / 2)
                        let original = source.frames[cut]
                        let weapon: P.Weapon = act.shows ? wear.weapon : .none
                        let tool = act == .work ? wear.tool : nil
                        let sleeping = act == .sleep, carrying = act == .carry, child = wear.dress == .child
                        if !carrying && !sleeping && weapon == .none && tool == nil && (wear.dress == .plain || act.lies && !child) {
                            c.frames.append(original); continue
                        }
                        let dress = P.Wear(dress: wear.dress, style: wear.style, weapon: weapon, tool: tool)
                        let frames = original.enumerated().map { beat, id -> ModelID in
                            let key = "town.\(act).\(dress.byte).\(id)"
                            let j = source.joints[id] ?? SIMD3<Float>(-1, 7, 0)
                            if boxes[key] == nil {
                                var s = P.Clay()
                                if j.x < 0 { s.boxes = boxes[id]! }
                                else {
                                    if grips[id] == nil { grips[id] = ready(id) }
                                    let pose = grips[id]!
                                    s.boxes = pose.body
                                    let frame = act == .run || act == .walk || carrying ? beat / 2 : min(beat, act.frames - 1)
                                    var r = P.Rig(person, dress, act, frame)
                                    r.belt = j.x; r.trunk = j.y - j.x; r.lean = j.z
                                    s.belt = j.x; s.trunk = r.trunk
                                    if let tool { P.hold(&s, tool: tool, pose.right, frame) }
                                    if weapon != .none { P.hold(&s, weapon, pose.right, pose.left, r) }
                                    if carrying { P.load(&s, x: 2, z: j.x + 2, r) }
                                    s.lean = j.z
                                    P.rank(&s, r)
                                    s.lean = 0; s.at = [j.z, 0, j.y]
                                    P.headwear(&s, dress, person.cap); s.at = .zero
                                    if sleeping {
                                        s.lay(neck: j.y, onFront: false, back: 4)
                                        P.bedding(&s, r)
                                    }
                                }
                                if child { P.shorten(&s.boxes, joints: j, lying: sleeping || j.x < 0) }
                                boxes[key] = s.boxes; made.append(.define(key, s.boxes))
                            }
                            let joints: SIMD3<Float> = sleeping ? [-1, 7, 0] : child && j.x >= 0 ? [P.short(j.x), P.short(j.y), j.z] : j
                            c.joints[key] = joints
                            if c.close[key] == nil { c.close[key] = .init(coarse: boxes[key]!, lies: joints.x < 0) }
                            return key
                        }
                        c.frames.append(frames)
                    }
                }
                out.append(c)
            }
        }
        // A dog without a dead pose otherwise borrows its sitting animation.
        let dogWalk = costumes.first { $0.kind == dog && $0.posture == Posture.walking.rawValue }!
        for posture in [Posture.sleeping, .dead, .down, .pinned] {
            var c = dogWalk; c.posture = posture.rawValue; c.fallen = posture == .dead
            c.frames = dogWalk.frames.map { run in
                let id = run[0], key = "town.dog.\(posture == .sleeping ? "rest" : "fallen").\(id)"
                if boxes[key] == nil {
                    var s = FiguresAnimals.Clay(); s.boxes = boxes[id]!
                    if posture == .sleeping {
                        for i in s.boxes.indices { s.boxes[i].low.z = max(0, s.boxes[i].low.z - 2); s.boxes[i].high.z = max(1, s.boxes[i].high.z - 2) }
                    } else { s.lay() }
                    boxes[key] = s.boxes; made.append(.define(key, s.boxes))
                }
                c.joints[key] = [0, 255, 0]; return [key]
            }
            out.append(c)
        }
        return (made, out)
    }
}

extension FiguresPeoples {
    /// Shorter shins and trunk, the same face and the same horizontal foot travel.
    static func short(_ z: Float) -> Float { z - min(5, (z * 0.3).rounded()) }
    static func shorten(_ boxes: inout [Box], joints: SIMD3<Float>, lying: Bool) {
        for i in boxes.indices {
            if lying {
                let neck = joints.x < 0 ? joints.y : 7
                func x(_ x: Float) -> Float { x >= neck ? x : neck - short(neck - x) }
                boxes[i].low.x = x(boxes[i].low.x); boxes[i].high.x = max(boxes[i].low.x + 1, x(boxes[i].high.x))
            } else {
                boxes[i].low.z = short(boxes[i].low.z); boxes[i].high.z = max(boxes[i].low.z + 1, short(boxes[i].high.z))
            }
        }
    }
}
