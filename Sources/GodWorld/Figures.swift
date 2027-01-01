import VoxelEngine
import WorldSim

/// How everyone of the realm looks: models to define and costumes for the crowd. The city takes them in when a God Box opens, never before.
public enum Figures {
    public static let models: [SceneChange] = FiguresAnimals.models + FiguresPeoples.models + FiguresMonsters.models + ChangeArt.models + ChangeBody.models
    public static let costumes: [CrowdCostume] = FiguresAnimals.costumes + FiguresPeoples.costumes + FiguresMonsters.costumes + [ChangeArt.costume, ChangeBody.costume]
    public static func boats(_ art: any PlaceArt) -> [SceneChange] { FiguresPeoples.boats.flatMap { $0.models(art) } }

    public enum Stage: Int, Sendable { case grown, young, egg }
    /// Kinds that are drawn at every stage, by how many builds each stage has: the grown builds stand first in a costume, then as many young, then as many eggs.
    static let stages: [BodyKind: Int] = FiguresAnimals.stages
    /// Whether it has a figure of its own while it is small, so that nobody shrinks the grown one.
    public static func hasYoung(_ k: BodyKind) -> Bool { stages[k] != nil }
    /// The look of one body at another stage of its life. Its coat and its build stay its own.
    public static func look(_ look: UInt16, _ k: BodyKind, _ s: Stage = .grown) -> UInt16 { guard let n = stages[k] else { return look }; return look & 255 | UInt16((Int(look >> 8) % (3 * n)) % n + s.rawValue * n) << 8 }
}
