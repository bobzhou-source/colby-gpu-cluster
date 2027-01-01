import VoxelEngine
import WorldSim

extension Figures {
    /// Stats remain unconstrained for inheritance and combat. Only the body on the map
    /// gets a cut. Changing species always starts from that form's own model.
    public static func stature(_ size: Float, species: String) -> Float {
        guard !GiantPose.usesRig(species), let k = Lore.species[species]?.kind else { return 1 }
        switch k {
        case .bat, .frog, .hen, .crow, .butterfly, .bee, .fly, .mosquito, .hazmat, .rifle, .heavy, .medic, .firefighter, .worker, .dog, .alien: return 1
        default: return FigureSize.nearest(size)
        }
    }
    static func fit(_ t: inout Tuning, _ s: Soul, _ k: BodyKind) {
        let child = !s.isGrown && FiguresPeoples.dresses(k)
        let size = stature(child ? t.size / 0.55 : t.size, species: s.species)
        t.size = child ? size * 0.75 : size
        t.modelSize = size
    }
}
