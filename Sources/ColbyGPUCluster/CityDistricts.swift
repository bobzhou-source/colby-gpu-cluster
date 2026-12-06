import CoreGraphics

public enum CityDistrict: String, CaseIterable, Sendable {
    case metropolis
    case large
    case mid
    case town
    case hamlet
    case civic
}

struct DistrictStyle: Sendable {
    let accent: RGB
    let facadeFamilies: [RGB]
    let treeTarget: ClosedRange<Int>
    let shopChance: Double
    let rowGap: CGFloat
    var hasCrane = false

    enum Civic {
        static let limestone = RGB(r: 226, g: 212, b: 186)
        static let clayBrick = RGB(r: 180, g: 110, b: 88)
        static let duskStone = RGB(r: 152, g: 154, b: 170)
        static let roofSlate = RGB(r: 70, g: 84, b: 108)
        static let roofTile = RGB(r: 168, g: 90, b: 70)
        static let roofZinc = RGB(r: 146, g: 156, b: 160)
        static let trimPaper = RGB(r: 244, g: 236, b: 219)
        static let glassDay = RGB(r: 176, g: 200, b: 206)
        static let glassNight = RGB(r: 44, g: 52, b: 82)
        static let plazaTop = RGB(r: 226, g: 216, b: 194)
    }

    /// Each district is a building material, not a hue: indigo-washed
    /// concrete for the metropolis, fired brick for large, ochre plaster for
    /// mid, celadon render for town, weathered timber for the hamlet, and
    /// limestone-and-brick civic works. Roofs are shared tile everywhere.
    static func style(for district: CityDistrict) -> DistrictStyle {
        switch district {
        case .metropolis:
            DistrictStyle(
                accent: RGB(r: 96, g: 122, b: 158),
                facadeFamilies: [
                    RGB(r: 176, g: 190, b: 206),
                    RGB(r: 194, g: 204, b: 212),
                    RGB(r: 158, g: 176, b: 198),
                ],
                treeTarget: 2...4,
                shopChance: 0.85,
                rowGap: 14,
                hasCrane: true
            )
        case .large:
            DistrictStyle(
                accent: RGB(r: 196, g: 106, b: 78),
                facadeFamilies: [
                    RGB(r: 196, g: 106, b: 78),
                    RGB(r: 208, g: 128, b: 94),
                    RGB(r: 178, g: 96, b: 78),
                ],
                treeTarget: 3...5,
                shopChance: 0.7,
                rowGap: 12
            )
        case .mid:
            DistrictStyle(
                accent: RGB(r: 214, g: 172, b: 104),
                facadeFamilies: [
                    RGB(r: 214, g: 172, b: 104),
                    RGB(r: 224, g: 188, b: 126),
                    RGB(r: 200, g: 158, b: 104),
                ],
                treeTarget: 3...6,
                shopChance: 0.5,
                rowGap: 12
            )
        case .town:
            DistrictStyle(
                accent: RGB(r: 150, g: 174, b: 152),
                facadeFamilies: [
                    RGB(r: 150, g: 174, b: 152),
                    RGB(r: 170, g: 188, b: 164),
                    RGB(r: 138, g: 164, b: 150),
                ],
                treeTarget: 4...7,
                shopChance: 0.4,
                rowGap: 10
            )
        case .hamlet:
            DistrictStyle(
                accent: RGB(r: 170, g: 150, b: 140),
                facadeFamilies: [
                    RGB(r: 170, g: 150, b: 138),
                    RGB(r: 186, g: 168, b: 150),
                    RGB(r: 152, g: 142, b: 150),
                ],
                treeTarget: 4...8,
                shopChance: 0.3,
                rowGap: 10
            )
        case .civic:
            DistrictStyle(
                accent: RGB(r: 180, g: 110, b: 88),
                facadeFamilies: [Civic.limestone, Civic.clayBrick, Civic.duskStone],
                treeTarget: 2...2,
                shopChance: 0,
                rowGap: 10
            )
        }
    }
}

/// One civic solid in lot-local units above the plinth.
struct CivicMass: Sendable {
    let x: CGFloat
    let y: CGFloat
    let w: CGFloat
    let d: CGFloat
    let h: CGFloat
    let roofH: CGFloat
    let facade: RGB

    var footprint: CGRect { CGRect(x: x, y: y, width: w, height: d) }
}

enum CivicArchetype: String, Sendable {
    case assembly, workshop, courtyard

    static let slabHeight: CGFloat = 0.7

    init(cores: Int?) {
        switch cores ?? 0 {
        case 96...: self = .assembly
        case 48...95: self = .workshop
        default: self = .courtyard
        }
    }

    var halls: [CivicMass] { geometry.halls }
    var silo: CivicMass { geometry.silo }
    var chimney: CivicMass? { geometry.chimney }
    var paneCount: Int { geometry.paneCount }
    var maxHeight: CGFloat { geometry.maxHeight }

    private typealias Geometry = (halls: [CivicMass], silo: CivicMass, chimney: CivicMass?, paneCount: Int, maxHeight: CGFloat)

    private var geometry: Geometry {
        switch self {
        case .assembly: Self.assemblyGeometry
        case .workshop: Self.workshopGeometry
        case .courtyard: Self.courtyardGeometry
        }
    }

    private static let assemblyGeometry: Geometry = (
        halls: [
            CivicMass(x: 3, y: 4, w: 16, d: 8, h: 2.4, roofH: 3.6, facade: DistrictStyle.Civic.clayBrick),
            CivicMass(x: 3, y: 12, w: 6, d: 3, h: 1.8, roofH: 2, facade: DistrictStyle.Civic.limestone),
        ],
        silo: CivicMass(x: 19.2, y: 12.6, w: 2, d: 2, h: 3, roofH: 3.5, facade: DistrictStyle.Civic.limestone),
        chimney: CivicMass(x: 17.2, y: 4.6, w: 0.8, d: 0.8, h: 4.2, roofH: 4.2, facade: DistrictStyle.Civic.clayBrick),
        paneCount: 4,
        maxHeight: 4.2
    )

    private static let workshopGeometry: Geometry = (
        halls: [
            CivicMass(x: 2.5, y: 3, w: 7.5, d: 9.5, h: 2.2, roofH: 3.4, facade: DistrictStyle.Civic.limestone),
            CivicMass(x: 12, y: 3, w: 7.5, d: 9.5, h: 2.2, roofH: 3.4, facade: DistrictStyle.Civic.duskStone),
            CivicMass(x: 10, y: 6, w: 2, d: 4, h: 1.6, roofH: 1.8, facade: DistrictStyle.Civic.clayBrick),
        ],
        silo: CivicMass(x: 19.6, y: 13.4, w: 1.8, d: 1.8, h: 2.6, roofH: 3.1, facade: DistrictStyle.Civic.limestone),
        chimney: CivicMass(x: 17.5, y: 4.8, w: 0.7, d: 0.7, h: 3.9, roofH: 3.9, facade: DistrictStyle.Civic.clayBrick),
        paneCount: 6,
        maxHeight: 3.9
    )

    private static let courtyardGeometry: Geometry = (
        halls: [
            CivicMass(x: 3, y: 3, w: 16, d: 2.6, h: 2, roofH: 2.2, facade: DistrictStyle.Civic.limestone),
            CivicMass(x: 3, y: 3, w: 2.6, d: 9, h: 2, roofH: 2.2, facade: DistrictStyle.Civic.limestone),
            CivicMass(x: 16.4, y: 3, w: 2.6, d: 9, h: 2, roofH: 2.2, facade: DistrictStyle.Civic.limestone),
        ],
        silo: CivicMass(x: 19.8, y: 13.6, w: 1.6, d: 1.6, h: 2.2, roofH: 2.7, facade: DistrictStyle.Civic.limestone),
        chimney: nil,
        paneCount: 3,
        maxHeight: 2.9
    )
}
