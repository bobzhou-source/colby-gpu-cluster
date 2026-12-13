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
    // MARK: Fantasy gates (Wave 8). A calm, clear day keeps every one of
    // these off except the golem's quiet runes, birds and the fairy ring's
    // daytime mushrooms.
    /// Clear twilight or night: the UFO may land a scout party.
    let alienVisitsAllowed: Bool
    /// Clear starry night: shooting stars and the occasional meteor.
    let shootingStars: Bool
    let meteorsAllowed: Bool
    /// Deep night only (around midnight). Never in daytime.
    let zombieHour: Bool
    let dawnPoof: Double?
    /// 0...1 glide envelope over golden hour, dusk and dawn.
    let dragonGlide: Double
    /// 0...1 firefly/bioluminescent glow on the woodland fairy ring.
    let fairyGlow: Double
    let golemRunes: Bool
    let golemBirds: Bool
    /// Storm ward; the director also raises it during a shambler surge.
    let golemStormWard: Bool
    /// High GPU load (surge and above): the kaiju may fire skyward.
    let kaijuSkyBeam: Bool

    init(night: Double, weatherTier: WeatherTier, storm: Bool, wind: Double, dayFraction: Double? = nil) {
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
        let severeWeather = storm || weatherTier == .storm
        scaffoldWorkersActive = !severeWeather
        scaffoldWorkLampsOn = n >= 0.25 || severeWeather

        let clear = !wet && weatherTier <= .active
        alienVisitsAllowed = clear && n >= 0.55
        shootingStars = clear && n >= 0.75
        meteorsAllowed = clear && n >= 0.85
        if let t = dayFraction.map({ $0 - $0.rounded(.down) }) {
            // Deep night only; the window runs to first light (t 0.21) so the
            // director's dawn poof always plays instead of a hard cut.
            zombieHour = (n >= 0.9 && t >= 0.92) || (t < 0.21 && n >= 0.6)
            dawnPoof = zombieHour && (0.18..<0.21).contains(t) ? Self.smoothstep(0.18, 0.21, t) : nil
            let dusk = Self.smoothstep(0.70, 0.74, t) * (1 - Self.smoothstep(0.84, 0.87, t))
            let dawn = Self.smoothstep(0.21, 0.24, t) * (1 - Self.smoothstep(0.30, 0.33, t))
            dragonGlide = (wet || wind > Self.highWind) ? 0 : max(dusk, dawn)
        } else {
            zombieHour = n >= 0.97
            dawnPoof = nil
            dragonGlide = 0
        }
        fairyGlow = Self.smoothstep(0.4, 0.75, n) * (wet ? 0.45 : 1)
        golemRunes = clear
        golemBirds = clear && n < 0.6
        golemStormWard = storm || weatherTier == .storm
        kaijuSkyBeam = weatherTier >= .surge
    }

    init(sample: CityPalette.Sample, weatherTier: WeatherTier, storm: Bool, wind: Double) {
        self.init(night: sample.night, weatherTier: weatherTier, storm: storm, wind: wind, dayFraction: sample.t)
    }

    func permitsScaffoldWork(brownout: Bool) -> Bool {
        scaffoldWorkersActive && !brownout
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}
