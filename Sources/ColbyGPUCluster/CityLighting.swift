import CoreGraphics
import Foundation
import simd

/// Deterministic, allocation-free lighting parameters shared by the retained
/// world and live overlay. It changes light response without changing the
/// authored CalmCityStyle material palette.
enum CityLighting {
    /// Offsets are world XY displacement per ten world units of elevation.
    static let maximumShadowLength = 16.0

    /// Projected margin that holds the longest cast shadow of a caster
    /// `height` world units tall, whatever the sun's azimuth.
    static func castShadowMargin(height: CGFloat) -> CGSize {
        let reach = CGFloat(maximumShadowLength) * max(0, height) / 10 * CGFloat(2).squareRoot()
        return CGSize(width: reach * IsoProjection.s, height: reach * IsoProjection.fy)
    }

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
        /// Elevation of the light source above the horizon, 0...1.
        let altitude: Double
        /// Screen-horizontal component of the light: +1 lights from screen
        /// right (the +X face), negative values light from screen left.
        let screenSide: Double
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

    /// The visible light source: its altitude (0 at the horizon, 1 overhead)
    /// and its horizontal azimuth in world XY radians (0 = +X, π/2 = +Y).
    struct Celestial: Equatable, Sendable {
        let altitude: Double
        let azimuth: Double

        /// sin(45° − azimuth): the light's screen-horizontal share. The
        /// screen's vertical axis is the world x = y diagonal.
        var screenSide: Double { sin(.pi / 4 - azimuth) }
    }

    /// Azimuth along one horizon-to-horizon track (0 at rise, 1 at set). It
    /// swings from the +X side across to the +Y side, but crosses the
    /// screen-vertical x = y diagonal only late and low, where the long cast
    /// still clears the roofline; at every higher sun the shadow falls beside
    /// its silhouette instead of hiding behind it.
    static func azimuth(trackProgress p: Double) -> Double {
        let degrees = p <= diagonalCrossing
            ? riseAzimuth + (45 - riseAzimuth) * p / diagonalCrossing
            : 45 + (setAzimuth - 45) * (p - diagonalCrossing) / (1 - diagonalCrossing)
        return degrees * .pi / 180
    }

    private static let riseAzimuth = -45.0
    private static let setAzimuth = 70.0
    private static let diagonalCrossing = 0.92

    /// The sun rides t 0.25 → 0.75; the moon rides t 0.75 → 0.25 and retraces
    /// the sun's azimuths backwards, so both handoffs are continuous.
    static func celestial(palette: CityPalette.Sample) -> Celestial {
        let t = palette.t
        if t > 0.25 && t < 0.75 {
            let p = max(0, min(1, (t - 0.25) / 0.5))
            return Celestial(altitude: sin(.pi * p), azimuth: azimuth(trackProgress: p))
        }
        let q = max(0, min(1, (t >= 0.75 ? t - 0.75 : t + 0.25) / 0.5))
        return Celestial(altitude: sin(.pi * q), azimuth: azimuth(trackProgress: 1 - q))
    }

    /// Normalized screen-space position for the visible celestial body,
    /// placed on the side the light actually comes from.
    static func celestialPosition(palette: CityPalette.Sample) -> CGPoint {
        let body = celestial(palette: palette)
        return CGPoint(x: 0.48 + 0.30 * body.screenSide, y: 0.62 - 0.56 * body.altitude)
    }

    /// Storm attenuation of the light; every shading path reads it from here.
    static let stormAmbient = 0.76
    static let stormDirectional = 0.68
    static let stormFaceDiffuse = 0.59
    static let stormShadow = 0.4

    static func sample(palette: CityPalette.Sample, storm: Bool = false) -> Sample {
        let daylight = max(0, min(1, palette.dayAmount))
        let rawAmbient = 0.32 + daylight * 0.22
        let local = 0.12 + palette.night * 0.88
        let body = celestial(palette: palette)
        let altitude = body.altitude
        let reach = 0.9 * (1 - 0.74 * altitude)
        let cosA = cos(body.azimuth), sinA = sin(body.azimuth)
        // +X and +Y are the near faces. Both shading paths use the same
        // world vector; the cast ray travels opposite its horizontal part.
        let orbit = simd_normalize(SIMD3(Float(cosA * reach), Float(sinA * reach), Float(0.14 + altitude)))
        let length = maximumShadowLength - 7 * altitude
        let shadowX = -cosA * length, shadowY = -sinA * length

        // The two tracks meet at each horizon. Cross-fade through twilight
        // instead of switching off the directional source at the handoff.
        let t = min(1, daylight / 0.32)
        let sun = t * t * (3 - 2 * t)
        let rawDirectional = daylight + (1 - sun) * (0.09 + 0.41 * altitude)
        let opacity = (0.38 * pow(daylight, 0.7) * sun + (0.14 + 0.08 * altitude) * (1 - sun))
            * (storm ? stormShadow : 1)
        let contact = storm ? 0.18 : 0.18 + 0.05 * daylight
        // Faces are lit in proportion to how squarely the light meets them.
        let rawTop = min(1.25, rawAmbient + rawDirectional * (0.58 + 0.30 * altitude))
        let rawSouthwest = min(1.15, rawAmbient + rawDirectional * (0.16 + 0.24 * max(0, sinA)))
        let rawSoutheast = min(1.15, rawAmbient + rawDirectional * (0.16 + 0.24 * max(0, cosA)))
        let ambient = storm ? rawAmbient * stormAmbient : rawAmbient
        let directional = storm ? rawDirectional * stormDirectional : rawDirectional
        let diffuse = storm ? stormFaceDiffuse : 1
        func face(_ raw: Double) -> Double { ambient + (raw - rawAmbient) * diffuse }

        return Sample(
            ambientIntensity: ambient,
            directionalIntensity: directional,
            localLightIntensity: local,
            topIntensity: face(rawTop),
            southwestIntensity: face(rawSouthwest),
            southeastIntensity: face(rawSoutheast),
            shadowOffset: CGSize(width: shadowX, height: shadowY),
            shadowLength: length,
            shadowOpacity: opacity,
            contactOpacity: contact,
            orbit: orbit,
            altitude: altitude,
            screenSide: body.screenSide
        )
    }
}
