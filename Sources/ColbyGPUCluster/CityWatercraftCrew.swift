import CoreGraphics
import Foundation

/// Aboard citizens use the population's real frames. These stations are
/// fixed to the moving hull, not destinations on the pedestrian graph.
struct CityWatercraftCrew {
    struct Station {
        let id: String
        let x: Int
        let y: Int
        let z: Int
        let sternFacing: Bool

        func anchor(center: CGPoint, angle: Int) -> CityWorldAnchor {
            let delta = CityVoxelWatercraft.worldOffset(CGFloat(x), CGFloat(y), angle: angle)
            return .init(x: center.x + delta.dx, y: center.y + delta.dy,
                         z: CityWaterline.surfaceZ + CGFloat(z) / CityVoxelWatercraft.texelsPerWorldUnit)
        }
    }

    static let port = Station(id: "ferry-passenger-port", x: -24, y: -4,
                              z: CityVoxelWatercraft.ferryDeckTexels, sternFacing: false)
    static let starboard = Station(id: "ferry-passenger-starboard", x: -21, y: 4,
                                   z: CityVoxelWatercraft.ferryDeckTexels, sternFacing: true)
    static let rowing = Station(id: "lagoon-rower", x: 0, y: 0,
                                z: CityVoxelWatercraft.rowerFloorTexels, sternFacing: true)

    private(set) var portPassenger: CityAgentFrame?
    private(set) var starboardPassenger: CityAgentFrame?
    private(set) var rower: CityAgentFrame?

    init(agents: [CityAgentFrame] = []) {
        for agent in agents where agent.activity == .watercraft {
            switch agent.id {
            case Self.port.id: portPassenger = agent
            case Self.starboard.id: starboardPassenger = agent
            case Self.rowing.id: rower = agent
            default: break
            }
        }
    }

    struct RowboatPose: Equatable {
        let position: CGPoint
        let angle: Int
        let frame: Int
    }

    private static let rowboatLapSeconds: TimeInterval = 48

    /// The dinghy rows in the lagoon; weather can keep the craft and its
    /// rower ashore. Steering and the hand/oar stroke share one frame clock.
    static func rowboatPose(time: TimeInterval, policy: CityWorldPolicy,
                            riverAvoidance: CityRiverAvoidance? = nil) -> RowboatPose? {
        guard policy.rowboatActive else { return nil }
        let theta = 2 * Double.pi * time / rowboatLapSeconds
        let r = CityRenderer.rowboatLoopRadius
        let anchor = CityRenderer.rowboatWorldAnchor
        func oval(_ theta: Double) -> CGPoint {
            CGPoint(x: anchor.x + r * CGFloat(cos(theta)), y: anchor.y + 0.8 * r * CGFloat(sin(theta)))
        }
        let position: CGPoint
        let heading: CGFloat
        if let avoidance = riverAvoidance {
            position = avoidance.position(oval(theta), bankClearance: 3)
            let ahead = avoidance.position(oval(theta + 0.025), bankClearance: 3)
            let behind = avoidance.position(oval(theta - 0.025), bankClearance: 3)
            heading = atan2(ahead.y - behind.y, ahead.x - behind.x)
        } else {
            position = oval(theta)
            heading = atan2(0.8 * CGFloat(cos(theta)), -CGFloat(sin(theta)))
        }
        let stroke = Int((time * 2.5).rounded(.down))
        let count = CityVoxelWatercraft.rowerFrameCount
        return RowboatPose(position: position, angle: CityVoxelStack.angleStep(heading: heading),
                           frame: ((stroke % count) + count) % count)
    }
}

extension CityVoxelActors {
    func addAboard(_ station: CityWatercraftCrew.Station, to hull: inout CityVoxelStack) {
        let modelScale = Float(CityVoxelWatercraft.scale)
        hull.add(build(), at: SIMD3(Float(station.x), Float(station.y), Float(station.z)) * modelScale,
                 reversed: station.sternFacing)
    }
}

extension CityAgentSystem {
    static func watercraftCitizens(ferry: CityVehicle, rowboat: CityWatercraftCrew.RowboatPose?,
                                   directives: CityWorldDirectives) -> [CityActivityCitizen] {
        let fantasy = directives.fantasy
        return watercraftCitizens(ferry: ferry, rowboat: rowboat, hazards: directives.hazards,
                                  evacuating: fantasy.doomsday || fantasy.cthulhu?.stage == .risen)
    }

    static func watercraftCitizens(ferry: CityVehicle, rowboat: CityWatercraftCrew.RowboatPose?,
                                   hazards: CityPedestrianHazards, evacuating: Bool) -> [CityActivityCitizen] {
        func citizen(_ station: CityWatercraftCrew.Station, slot: Int, center: CGPoint, vesselAngle: Int,
                     ordinaryPose: AgentState, activity: String, diverted: Bool = false) -> CityActivityCitizen {
            let foot = station.anchor(center: center, angle: vesselAngle)
            let startled = evacuating || diverted || hazards.threat(at: CGPoint(x: foot.x, y: foot.y)) != nil
            let angle = (vesselAngle + (station.sternFacing ? 8 : 0)) & 15
            let theta = CityVoxelStack.heading(angleStep: angle)
            return .init(id: station.id, role: .visitor, slot: slot,
                         pose: .init(kind: .watercraft, foot: foot, state: startled ? .cower : ordinaryPose,
                                     heading: .from(dx: cos(theta), dy: sin(theta)), angle: angle,
                                     emote: startled ? "emote.alarm" : nil,
                                     reason: startled ? "Taking cover aboard the boat" : activity, afloat: true))
        }
        let angle = CityVoxelWatercraft.ferryAngle(ferry)
        var result = [citizen(CityWatercraftCrew.port, slot: 0, center: ferry.worldPosition, vesselAngle: angle,
                              ordinaryPose: .wait, activity: "Riding the river ferry", diverted: ferry.portCall == .diverted),
                      citizen(CityWatercraftCrew.starboard, slot: 1, center: ferry.worldPosition, vesselAngle: angle,
                              ordinaryPose: .wait, activity: "Riding the river ferry", diverted: ferry.portCall == .diverted)]
        if let rowboat {
            result.append(citizen(CityWatercraftCrew.rowing, slot: 2, center: rowboat.position, vesselAngle: rowboat.angle,
                                  ordinaryPose: .sit, activity: "Rowing around the lagoon"))
        }
        return result
    }
}
