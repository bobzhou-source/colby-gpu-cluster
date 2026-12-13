import Foundation

/// One pure, deterministic per-frame answer to "what is the world doing right now?"
/// Renderers and simulations read this instead of scattering weather/night checks.
struct CityWorldPolicy: Equatable, Sendable {
    /// `WeatherTier` has no dedicated rain case; `.surge` and above render rain.
    static let rainTier: WeatherTier = .surge
    static let highWind = 0.85

    let night: Double
    let wet: Bool
    let lawnLeisureOpacity: Double
    let cafePatronOpacity: Double
    let campfireIntensity: Double
    let campersOutside: Bool
    let balloonsFlying: Bool
    let birdsActive: Bool
    let rowboatActive: Bool
    let vehicleHeadlightsOn: Bool
    let pedestrianUmbrellas: Bool
    let pedestrianHurryFactor: Double
    let scaffoldWorkersActive: Bool
    let scaffoldWorkLampsOn: Bool

    init(night: Double, weatherTier: WeatherTier, storm: Bool, wind: Double) {
        let n = min(max(night, 0), 1)
        let wet = storm || weatherTier >= Self.rainTier
        self.night = n
        self.wet = wet

        let fade = Self.smoothstep(0.52, 0.72, n)
        lawnLeisureOpacity = wet ? 0 : 1 - fade

        if wet {
            cafePatronOpacity = 0
        } else if n > 0.85 {
            cafePatronOpacity = 0.25
        } else {
            cafePatronOpacity = 1 - 0.75 * Self.smoothstep(0.75, 0.85, n)
        }

        if wet {
            campfireIntensity = 0.22
        } else {
            campfireIntensity = 0.55 + 0.45 * Self.smoothstep(0.2, 0.5, n)
        }
        campersOutside = !wet
        balloonsFlying = !wet && wind <= Self.highWind
        birdsActive = !wet && n < 0.45
        rowboatActive = !wet
        vehicleHeadlightsOn = n >= 0.25 || wet
        pedestrianUmbrellas = wet
        pedestrianHurryFactor = storm ? 1.6 : (wet ? 1.35 : 1.0)
        scaffoldWorkersActive = true
        scaffoldWorkLampsOn = n >= 0.25 || storm
    }

    init(sample: CityPalette.Sample, weatherTier: WeatherTier, storm: Bool, wind: Double) {
        self.init(night: sample.night, weatherTier: weatherTier, storm: storm, wind: wind)
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}
