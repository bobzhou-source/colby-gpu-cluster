import CoreGraphics
import Foundation
import simd

/// Deterministic, allocation-free lighting parameters shared by the retained
/// world and live overlay. It changes light response without changing the
/// authored CalmCityStyle material palette.
enum CityLighting {
    /// Offsets are world XY displacement per ten world units of elevation.
    static let maximumShadowLength = 16.0

    struct GeometryKey: Hashable, Sendable {
        let shadowXQuarterUnits: Int
        let shadowYQuarterUnits: Int
        let castAlpha: Int
        let contactAlpha: Int
    }

    struct Sample: Equatable, Sendable {
        let ambientIntensity: Double
        let directionalIntensity: Double
        let localLightIntensity: Double
        let topIntensity: Double
        let southwestIntensity: Double
        let southeastIntensity: Double
        let shadowOffset: CGSize
        let shadowLength: Double
        var shadowOpacity: Double
        let contactOpacity: Double
        let orbit: SIMD3<Float>
        var geometryKey: GeometryKey {
            GeometryKey(shadowXQuarterUnits: Int((shadowOffset.width * 4).rounded()),
                        shadowYQuarterUnits: Int((shadowOffset.height * 4).rounded()),
                        castAlpha: Int((shadowOpacity * 255).rounded()),
                        contactAlpha: Int((contactOpacity * 255).rounded()))
        }

        func displacement(height: CGFloat) -> CGSize {
            CGSize(width: shadowOffset.width * height / 10, height: shadowOffset.height * height / 10)
        }
    }

    static func streetLampPoolOpacity(
        for sample: Sample,
        detailScale: Double = 1,
        flicker: Double = 1
    ) -> Double {
        let visibility = 0.55 + 0.45 * max(0, min(1, detailScale))
        return (0.03 + 0.55 * sample.localLightIntensity) * visibility * max(0, min(1, flicker))
    }

    static func streetLampHeadOpacity(for sample: Sample, detailScale: Double) -> Double {
        let detail = 0.55 + 0.45 * max(0, min(1, detailScale))
        return (0.03 + 0.47 * sample.localLightIntensity) * detail
    }

    static func windowPoolOpacity(
        for sample: Sample,
        utilization: Double,
        detailScale: Double
    ) -> Double {
        let active = max(0, min(1, utilization))
        let detail = max(0, min(1, detailScale))
        let nightBias = 0.25 + 0.75 * sample.localLightIntensity
        return 0.34 * sample.localLightIntensity * nightBias * active * detail
    }

    /// Normalized screen-space position for the visible celestial body. The
    /// sun travels upper-right to lower-left; the moon traverses the same
    /// isometric orbit in the opposite direction.
    static func celestialPosition(palette: CityPalette.Sample) -> CGPoint {
        let isDay = palette.t > 0.25 && palette.t < 0.75
        let progress: Double
        if isDay {
            progress = max(0, min(1, (palette.t - 0.25) / 0.5))
        } else if palette.t >= 0.75 {
            progress = max(0, min(1, (palette.t - 0.75) / 0.5))
        } else {
            progress = max(0, min(1, (palette.t + 0.25) / 0.5))
        }
        return CGPoint(
            x: isDay ? 0.78 - 0.60 * progress : 0.18 + 0.60 * progress,
            y: 0.62 - 0.56 * sin(.pi * progress)
        )
    }

    static func sample(palette: CityPalette.Sample, storm: Bool = false) -> Sample {
        let daylight = max(0, min(1, palette.dayAmount))
        let ambient = 0.32 + daylight * 0.22
        let local = 0.12 + palette.night * 0.88
        let body = celestialPosition(palette: palette)
        let altitude = min(1, max(0, (0.62 - body.y) / 0.56))
        let side = min(1, max(-1, (body.x - 0.48) / 0.30))
        let horizontal = 1 - 0.74 * altitude
        // +X and +Y are the near faces. Both shading paths use the same
        // world vector; the cast ray travels opposite its horizontal part.
        let x = (0.30 + 0.74 * side) * horizontal
        let y = (0.30 - 0.74 * side) * horizontal
        let orbit = simd_normalize(SIMD3(Float(x), Float(y), Float(0.14 + altitude)))
        let length = maximumShadowLength - 7 * altitude
        let unit = -length / hypot(x, y)
        let shadowX = x * unit, shadowY = y * unit

        // The two tracks meet at each horizon. Cross-fade through twilight
        // instead of switching off the directional source at the handoff.
        let t = min(1, daylight / 0.32)
        let sun = t * t * (3 - 2 * t)
        let directional = daylight + (1 - sun) * (0.09 + 0.41 * altitude)
        let opacity = (0.38 * pow(daylight, 0.7) * sun + (0.14 + 0.08 * altitude) * (1 - sun))
            * (storm ? 0.4 : 1)
        let contact = storm ? 0.18 : 0.18 + 0.05 * daylight
        let top = min(1.25, ambient + directional * (0.58 + 0.30 * altitude))
        let southwest = min(1.15, ambient + directional * (0.16 + 0.24 * max(0, -side)))
        let southeast = min(1.15, ambient + directional * (0.16 + 0.24 * max(0, side)))

        return Sample(
            ambientIntensity: ambient,
            directionalIntensity: directional,
            localLightIntensity: local,
            topIntensity: top,
            southwestIntensity: southwest,
            southeastIntensity: southeast,
            shadowOffset: CGSize(width: shadowX, height: shadowY),
            shadowLength: length,
            shadowOpacity: opacity,
            contactOpacity: contact,
            orbit: orbit
        )
    }
}
