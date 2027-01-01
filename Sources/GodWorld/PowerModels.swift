import VoxelEngine

/// Use the same construction and growth recipes as the scene, at full growth.
/// The panel caches the projected image, not a parallel library of models.
public enum PowerModels {
    public static func boxes(for id: String, art: (any PlaceArt)?) -> [Box]? {
        if id.hasPrefix("land.plant.") || id == "life.coral" {
            let name = id == "life.coral" ? "coral" : String(id.dropFirst("land.plant.".count))
            guard let growth = Growth.allCases.first(where: { String(describing: $0) == name }) else { return nil }
            return Plants.model(growth, .meadow, Int(growth.rawValue) % 3, 2, art: art).boxes
        }
        let kind: String
        if id.hasPrefix("towns.raise.") { kind = String(id.dropFirst("towns.raise.".count)) }
        else if id.hasPrefix("life.place.") { kind = String(id.dropFirst("life.place.".count)) }
        else if id.hasPrefix("ruin.") {
            kind = String(id.dropFirst("ruin.".count))
            guard Lore.find(.landmark, kind) != nil else { return nil }
        } else { return nil }
        let size = Blueprint.all[kind]?.size ?? SIMD2<Int>(1, 1)
        let look = Houses.Look(kind: kind, w: size.x, d: size.y, extra: kind == "anthill" ? 8 : 0)
        return Houses.model(look, art: art, lit: true).boxes
    }
}
