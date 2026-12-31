import VoxelEngine
import WorldSim

/// How everyone of the realm looks: models to define and costumes for the crowd. The city takes them in when a God Box opens, never before.
public enum Figures {
    public static let models: [SceneChange] = FiguresAnimals.models + FiguresPeoples.models + FiguresMonsters.models
    public static let costumes: [CrowdCostume] = FiguresAnimals.costumes + FiguresPeoples.costumes + FiguresMonsters.costumes
}
