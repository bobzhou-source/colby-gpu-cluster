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
        static let limestone = RGB(r: 236, g: 214, b: 184)
        static let clayBrick = RGB(r: 198, g: 124, b: 104)
        static let duskStone = RGB(r: 170, g: 160, b: 196)
        static let roofSlate = RGB(r: 98, g: 88, b: 124)
        static let roofTile = RGB(r: 184, g: 96, b: 78)
        static let roofZinc = RGB(r: 150, g: 158, b: 170)
        static let trimPaper = RGB(r: 255, g: 244, b: 222)
        static let glassDay = RGB(r: 196, g: 226, b: 236)
        static let glassNight = RGB(r: 52, g: 48, b: 78)
        static let plazaTop = RGB(r: 232, g: 218, b: 194)
    }

    /// Each district owns one candy hue family so neighborhoods read as
    /// distinct, saturated color blocks: turquoise metropolis, coral large,
    /// mint mid, sunny town, berry hamlet, and brick-and-slate civic.
    static func style(for district: CityDistrict) -> DistrictStyle {
        switch district {
        case .metropolis:
            DistrictStyle(
                accent: RGB(r: 120, g: 190, b: 255),
                facadeFamilies: [
                    RGB(r: 77, g: 182, b: 226),
                    RGB(r: 108, g: 146, b: 235),
                    RGB(r: 94, g: 208, b: 192),
                ],
                treeTarget: 2...4,
                shopChance: 0.85,
                rowGap: 14,
                hasCrane: true
            )
        case .large:
            DistrictStyle(
                accent: RGB(r: 255, g: 170, b: 90),
                facadeFamilies: [
                    RGB(r: 255, g: 138, b: 101),
                    RGB(r: 255, g: 177, b: 109),
                    RGB(r: 240, g: 112, b: 132),
                ],
                treeTarget: 3...5,
                shopChance: 0.7,
                rowGap: 12
            )
        case .mid:
            DistrictStyle(
                accent: RGB(r: 130, g: 220, b: 150),
                facadeFamilies: [
                    RGB(r: 112, g: 206, b: 140),
                    RGB(r: 156, g: 220, b: 118),
                    RGB(r: 84, g: 190, b: 168),
                ],
                treeTarget: 3...6,
                shopChance: 0.5,
                rowGap: 12
            )
        case .town:
            DistrictStyle(
                accent: RGB(r: 255, g: 214, b: 110),
                facadeFamilies: [
                    RGB(r: 255, g: 205, b: 92),
                    RGB(r: 250, g: 177, b: 96),
                    RGB(r: 255, g: 224, b: 130),
                ],
                treeTarget: 4...7,
                shopChance: 0.4,
                rowGap: 10
            )
        case .hamlet:
            DistrictStyle(
                accent: RGB(r: 236, g: 148, b: 210),
                facadeFamilies: [
                    RGB(r: 240, g: 144, b: 196),
                    RGB(r: 196, g: 152, b: 240),
                    RGB(r: 255, g: 170, b: 180),
                ],
                treeTarget: 4...8,
                shopChance: 0.3,
                rowGap: 10
            )
        case .civic:
            DistrictStyle(
                accent: RGB(r: 196, g: 112, b: 92),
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
