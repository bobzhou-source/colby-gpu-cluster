import SwiftUI

/// Atlas-plate design tokens. The city is drawn like a woodblock print on
/// washi: a short list of mineral pigments (indigo, vermilion, ochre, pine)
/// over warm paper, keyed by a blue-black sumi ink. Hue is rationed — walls
/// and land stay earthen so that status color and lamplight carry meaning.
enum CalmCityStyle {
    /// Zenith wash of the daytime bokashi; it fades to bare paper by mid-frame.
    static let skyTop = RGB(r: 147, g: 184, b: 204)
    /// The sheet itself. Daytime sky dissolves into it.
    static let skyHorizon = RGB(r: 244, g: 236, b: 219)
    /// Straw-green field: low chroma so buildings own the color budget.
    static let ground = RGB(r: 180, g: 187, b: 149)
    /// Prussian water, the one deep blue on the daytime plate.
    static let water = RGB(r: 70, g: 121, b: 152)
    /// Sumi with a breath of indigo: outlines, shade, cast shadow.
    static let ink = RGB(r: 40, g: 44, b: 62)
    /// Packed-earth lanes, a half-step darker than paper.
    static let road = RGB(r: 211, g: 200, b: 177)
    static let paper = RGB(r: 244, g: 236, b: 219)
    /// The plate's cut edge: pale board over a darker core.
    static let soilTop = RGB(r: 201, g: 185, b: 154)
    static let soilDeep = RGB(r: 164, g: 146, b: 118)
    /// Vermilion: allocated.
    static let coral = RGB(r: 208, g: 86, b: 62)
    /// Ochre gold: partly used, and the color of lamplight.
    static let marigold = RGB(r: 228, g: 170, b: 70)
    /// Pine: free.
    static let spruce = RGB(r: 84, g: 140, b: 116)
    /// Wisteria grey: drained.
    static let lavender = RGB(r: 150, g: 144, b: 176)
    static let nightHorizon = RGB(r: 62, g: 78, b: 118)
    /// Aizome night: deep indigo that still reads as blue, never black.
    static let midnightSky = RGB(r: 19, g: 25, b: 52)
    static let midnightHorizon = RGB(r: 40, g: 54, b: 92)
    /// High sun; a low sun reddens toward `coral`.
    static let sun = RGB(r: 240, g: 196, b: 104)
    static let moon = RGB(r: 240, g: 234, b: 210)
    static let leaf = RGB(r: 116, g: 152, b: 98)
    static let leafDeep = RGB(r: 70, g: 112, b: 92)
    static let blossom = RGB(r: 226, g: 156, b: 152)
    /// Kawara roof tile. Every tower wears it, so the skyline reads as one
    /// town and wall color alone tells the districts apart.
    static let tile = RGB(r: 70, g: 84, b: 108)
    /// Dawn and dusk washes.
    static let dawnTop = RGB(r: 112, g: 132, b: 168)
    static let dawnHorizon = RGB(r: 238, g: 178, b: 140)
    static let goldenTop = RGB(r: 132, g: 150, b: 176)
    static let goldenHorizon = RGB(r: 238, g: 192, b: 134)
    static let duskTop = RGB(r: 70, g: 80, b: 124)
    static let duskHorizon = RGB(r: 214, g: 128, b: 102)

    static func status(_ mode: CityMode) -> RGB {
        switch mode {
        case .lit:
            coral
        case .half:
            marigold
        case .vacant:
            spruce
        case .closed:
            lavender
        case .unknown:
            RGB(r: 138, g: 136, b: 128)
        }
    }

    /// Print-like value structure: roofs sit near their pigment, the shaded
    /// wall drops a clear step, the lit wall half a step. Kept gentler than a
    /// 3D render so faces read as flat inked planes.
    static func faceShading(factors: (top: Double, left: Double, right: Double)) -> (top: Double, left: Double, right: Double) {
        (
            top: min(1.12, factors.top * 1.02),
            left: factors.left * 0.92,
            right: factors.right * 0.98
        )
    }

    enum BuildingState: String {
        case allocated, free, drained, unknown
    }

    /// Scheduler uncertainty and maintenance override inferred per-plot use.
    static func buildingState(for plot: CityPlot) -> BuildingState {
        if plot.node.status == .drain { return .drained }
        if plot.node.status == .unknown { return .unknown }
        switch plot.mode {
        case .closed: return .drained
        case .unknown: return .unknown
        case .vacant: return .free
        case .lit, .half: return .allocated
        }
    }

    /// Facade-dominant mix: a paper wash sits every wall on the same sheet
    /// while the district pigment stays in charge.
    static func pavilionBase(facade: RGB) -> RGB {
        RGB(
            r: paper.r * 0.3 + facade.r * 0.7,
            g: paper.g * 0.3 + facade.g * 0.7,
            b: paper.b * 0.3 + facade.b * 0.7
        )
    }

    /// Roof pigment for a wall color: mostly tile, with enough wall left in
    /// it that neighbouring districts' roofs are siblings, not clones.
    static func roofBase(wall: RGB) -> RGB {
        RGB(
            r: tile.r * 0.78 + wall.r * 0.22,
            g: tile.g * 0.78 + wall.g * 0.22,
            b: tile.b * 0.78 + wall.b * 0.22
        )
    }
}
