import VoxelEngine

/// The city's own bricks are the simulation's solids. VoxelEngine cannot name `Solids`, because WorldSim builds on it.
extension SolidWorld: Solids {}
