import Foundation

/// Generation token for detached world builds. A newer `begin()` makes every
/// earlier token stale so late results can be dropped on the main actor.
struct CityWorldBuildGate: Equatable, Sendable {
    private(set) var generation = 0

    mutating func begin() -> Int {
        generation += 1
        return generation
    }

    func accepts(_ token: Int) -> Bool {
        token == generation
    }
}

/// Full-world payload produced off the main actor: scape, static paths, and
/// the crowd whose nav graph is the expensive part of the first live frame.
struct CityWorldBuildResult: @unchecked Sendable {
    let generation: Int
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let geometrySignature: String
    let generatedAt: Date
    let agentSystem: CityAgentSystem
    let agentKey: Int
}

enum CityWorldBuild {
    static func build(
        snapshot: ClusterSnapshot,
        generation: Int,
        geometrySignature: String
    ) -> CityWorldBuildResult {
        let scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let agentKey = CityDirector.agentSystemKey(scape: scape, staticPaths: staticPaths)
        let agentSystem = CityDirector.makeAgentSystem(scape: scape, staticPaths: staticPaths)
        return CityWorldBuildResult(
            generation: generation,
            scape: scape,
            staticPaths: staticPaths,
            geometrySignature: geometrySignature,
            generatedAt: snapshot.generatedAt,
            agentSystem: agentSystem,
            agentKey: agentKey
        )
    }
}

extension CitySceneStaticPaths {
    /// Shared placeholder used before the first detached world build lands.
    /// Built once so `CitySceneView` does not construct static paths as a
    /// `@State` default on every view init.
    static let empty = CitySceneStaticPaths(scape: CityScape.build(snapshot: .empty))
}

extension CitySceneStaticPaths: @unchecked Sendable {}
