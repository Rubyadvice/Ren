import Foundation

/// Every knob the Metal sky engine reads, in physical-ish units.
///
/// The 18 scenes are presets of this one struct rather than 18 shaders: the engine eases its
/// live copy toward the preset of the scene being shown, so any scene can blend into any other
/// (clouds thicken, haze builds, rain fades out while snow fades in).
struct WeatherParams: Equatable, Sendable {
    // Clouds
    /// Fraction of the sky covered, 0…1.
    var coverage: Float = 0
    /// Cloud shape: 0 stratus sheet · 0.5 cumulus · 1 towering cumulonimbus.
    var cloudType: Float = 0.5
    /// Altitude of the cloud base, km.
    var cloudBase: Float = 1.5
    /// Depth of the cloud layer, km.
    var cloudThickness: Float = 1.5
    /// Multiplier on cloud extinction (optical density).
    var cloudDensity: Float = 1
    /// Stretches cloud noise along the wind: sheared, streaky clouds.
    var cloudStretch: Float = 0

    // Wind
    /// m/s. Also drives cloud advection (exaggerated so a home screen shows motion).
    var windSpeed: Float = 4
    /// Radians from screen-right; negative leans toward the viewer.
    var windDirection: Float = -0.3

    // Atmosphere (Mie aerosols and height fog)
    /// Aerosol amount: 1 is clean air, 6+ is hazy.
    var mieDensity: Float = 1
    /// Aerosol scale height, km.
    var mieHeight: Float = 1.2
    /// Extra aerosol absorption (grey soot), multiplies the Mie absorption.
    var mieAbsorption: Float = 0
    /// Henyey–Greenstein asymmetry of aerosols and fog: how strongly they glow around the sun.
    var mieAnisotropy: Float = 0.8
    /// Fog extinction at the ground, 1/km (visibility ≈ 3.9 / density km).
    var fogDensity: Float = 0
    /// Fog scale height, km.
    var fogHeight: Float = 0.2
    /// Wildfire smoke: absorbs blue far more than red, turning the sun amber.
    var smoke: Float = 0

    // Precipitation, each 0…1 of the tier's particle budget
    var rainRate: Float = 0
    /// Scales drop size, speed and streak length.
    var dropSize: Float = 1
    var snowRate: Float = 0
    var iceRate: Float = 0
    /// Ice pellet diameter, m (sleet ≈ 0.003, hail ≈ 0.01).
    var iceSize: Float = 0.004
    /// Wind-blown dust motes.
    var motesRate: Float = 0

    // Storms and light
    /// Average lightning strikes per minute.
    var lightningRate: Float = 0
    /// Chance a strike also shows a visible bolt below the cloud base.
    var boltChance: Float = 0
    /// Strength of crepuscular rays (cloud shadows in the aerosol).
    var godRays: Float = 0
    /// Opacity of the antisolar rainbow (only forms when the sun is below 42°).
    var rainbow: Float = 0

    // Lens effects (the engine multiplies these by the user's lens setting)
    var lensDroplets: Float = 0
    var frost: Float = 0

    /// Which way the viewer faces, radians clockwise from the sun's azimuth.
    /// Sun Showers turns away from the sun so the antisolar rainbow is in view.
    var viewAzimuthOffset: Float = 0.26

    nonisolated(unsafe) private static let easedFields: [WritableKeyPath<WeatherParams, Float>] = [
        \.coverage, \.cloudType, \.cloudBase, \.cloudThickness, \.cloudDensity, \.cloudStretch,
        \.windSpeed, \.windDirection, \.mieDensity, \.mieHeight, \.mieAbsorption, \.mieAnisotropy,
        \.fogDensity, \.fogHeight, \.smoke, \.rainRate, \.dropSize, \.snowRate, \.iceRate, \.iceSize,
        \.motesRate, \.lightningRate, \.boltChance, \.godRays, \.rainbow, \.lensDroplets, \.frost,
        \.viewAzimuthOffset,
    ]

    /// Critically damped step toward `target`: frame-rate independent, never overshoots.
    mutating func ease(toward target: WeatherParams, dt: Double, timeConstant: Double = 2.5) {
        let k = Float(1 - exp(-max(0, dt) / timeConstant))
        for field in Self.easedFields {
            self[keyPath: field] += (target[keyPath: field] - self[keyPath: field]) * k
        }
    }

    static func preset(for scene: WeatherSkyScene) -> WeatherParams {
        var p = WeatherParams()
        switch scene {
        case .automatic, .clear:
            // Pure Rayleigh sky; a few thin high wisps keep it from looking synthetic.
            p.coverage = 0.05; p.cloudType = 0.4; p.cloudBase = 6.5; p.cloudThickness = 0.5
            p.cloudDensity = 0.5; p.cloudStretch = 3; p.windSpeed = 3
        case .partlyCloudy:
            p.coverage = 0.36; p.cloudType = 0.52; p.cloudBase = 1.3; p.cloudThickness = 1.7
            p.cloudDensity = 1.0; p.windSpeed = 5; p.mieDensity = 1.3; p.godRays = 0.35
        case .cloudy:
            p.coverage = 0.9; p.cloudType = 0.2; p.cloudBase = 1.0; p.cloudThickness = 1.1
            p.cloudDensity = 1.1; p.windSpeed = 5; p.mieDensity = 2; p.fogDensity = 0.05; p.fogHeight = 0.5
        case .windy:
            p.coverage = 0.32; p.cloudType = 0.32; p.cloudBase = 3.0; p.cloudThickness = 0.9
            p.cloudDensity = 0.75; p.cloudStretch = 5; p.windSpeed = 17; p.windDirection = -0.15
            p.mieDensity = 1.6; p.motesRate = 0.7
        case .fog:
            p.coverage = 0.75; p.cloudType = 0.1; p.cloudBase = 1.2; p.cloudThickness = 0.8
            p.cloudDensity = 0.9; p.windSpeed = 1.5; p.mieDensity = 3; p.mieAnisotropy = 0.75
            p.fogDensity = 4; p.fogHeight = 0.12
        case .haze:
            p.coverage = 0; p.cloudType = 0.45; p.cloudBase = 4; p.cloudThickness = 0.5
            p.cloudDensity = 0.5; p.windSpeed = 2.5; p.mieDensity = 7; p.mieHeight = 2.0
            p.mieAbsorption = 0.2; p.mieAnisotropy = 0.78; p.fogDensity = 0.15; p.fogHeight = 0.6
        case .smoky:
            p.coverage = 0; p.cloudType = 0.4; p.cloudBase = 4; p.cloudThickness = 0.5
            p.cloudDensity = 0.5; p.windSpeed = 3; p.mieDensity = 16; p.mieHeight = 2.2
            p.mieAbsorption = 0.3; p.mieAnisotropy = 0.7; p.smoke = 1.7; p.fogDensity = 0.5; p.fogHeight = 1.0
            p.motesRate = 0.25
        case .drizzle:
            p.coverage = 0.95; p.cloudType = 0.15; p.cloudBase = 0.7; p.cloudThickness = 0.9
            p.cloudDensity = 1.1; p.windSpeed = 3; p.mieDensity = 2.5; p.fogDensity = 0.25; p.fogHeight = 0.3
            p.rainRate = 0.28; p.dropSize = 0.45; p.lensDroplets = 0.2
        case .rain:
            p.coverage = 0.97; p.cloudType = 0.3; p.cloudBase = 0.8; p.cloudThickness = 1.6
            p.cloudDensity = 1.4; p.windSpeed = 6; p.mieDensity = 2.5; p.fogDensity = 0.3; p.fogHeight = 0.3
            p.rainRate = 0.6; p.dropSize = 1; p.lensDroplets = 0.4
        case .sunShowers:
            p.coverage = 0.4; p.cloudType = 0.62; p.cloudBase = 1.2; p.cloudThickness = 2.4
            p.cloudDensity = 1.3; p.windSpeed = 4; p.mieDensity = 2.4; p.rainRate = 0.6; p.dropSize = 0.9
            p.godRays = 1; p.rainbow = 1; p.viewAzimuthOffset = 2.8; p.lensDroplets = 0.15
        case .heavyRain:
            p.coverage = 1; p.cloudType = 0.4; p.cloudBase = 0.6; p.cloudThickness = 2.5
            p.cloudDensity = 2; p.windSpeed = 9; p.mieDensity = 3; p.fogDensity = 0.8; p.fogHeight = 0.25
            p.rainRate = 1; p.dropSize = 1.3; p.lensDroplets = 0.85
        case .thunderstorms:
            p.coverage = 0.82; p.cloudType = 0.9; p.cloudBase = 0.9; p.cloudThickness = 7
            p.cloudDensity = 2.2; p.windSpeed = 11; p.mieDensity = 2.5; p.fogDensity = 0.4; p.fogHeight = 0.3
            p.rainRate = 0.85; p.dropSize = 1.2; p.lightningRate = 6; p.boltChance = 0.45; p.lensDroplets = 0.5
        case .strongStorms:
            p.coverage = 1; p.cloudType = 1; p.cloudBase = 0.7; p.cloudThickness = 8
            p.cloudDensity = 2.8; p.cloudStretch = 1.5; p.windSpeed = 22; p.windDirection = -0.1
            p.mieDensity = 3; p.fogDensity = 0.6; p.fogHeight = 0.3; p.rainRate = 1; p.dropSize = 1.3
            p.lightningRate = 16; p.boltChance = 0.6; p.lensDroplets = 0.75
        case .flurries:
            p.coverage = 0.75; p.cloudType = 0.25; p.cloudBase = 1.2; p.cloudThickness = 1
            p.cloudDensity = 0.9; p.windSpeed = 3; p.mieDensity = 1.5; p.snowRate = 0.2
        case .snow:
            p.coverage = 0.95; p.cloudType = 0.2; p.cloudBase = 0.9; p.cloudThickness = 1.4
            p.cloudDensity = 1.2; p.windSpeed = 4; p.mieDensity = 2; p.fogDensity = 0.6; p.fogHeight = 0.4
            p.snowRate = 0.65; p.frost = 0.3
        case .heavySnow:
            p.coverage = 1; p.cloudType = 0.2; p.cloudBase = 0.6; p.cloudThickness = 2
            p.cloudDensity = 1.8; p.windSpeed = 12; p.mieDensity = 3; p.fogDensity = 2.2; p.fogHeight = 0.6
            p.snowRate = 1.6; p.frost = 0.7
        case .sleet:
            p.coverage = 0.97; p.cloudType = 0.3; p.cloudBase = 0.7; p.cloudThickness = 1.6
            p.cloudDensity = 1.4; p.windSpeed = 12; p.mieDensity = 2.5; p.fogDensity = 0.4; p.fogHeight = 0.3
            p.rainRate = 0.45; p.dropSize = 0.7; p.iceRate = 0.5; p.iceSize = 0.003
            p.lensDroplets = 0.5; p.frost = 0.25
        case .hail:
            p.coverage = 1; p.cloudType = 0.85; p.cloudBase = 0.9; p.cloudThickness = 6
            p.cloudDensity = 2.4; p.windSpeed = 8; p.mieDensity = 2.5; p.fogDensity = 0.3; p.fogHeight = 0.3
            p.rainRate = 0.25; p.iceRate = 0.8; p.iceSize = 0.009; p.lightningRate = 3; p.boltChance = 0.3
            p.lensDroplets = 0.3
        }
        return p
    }
}

/// How much GPU time the sky may use.
enum SkyQualityTier: String, CaseIterable, Codable, Sendable, Identifiable {
    case low, medium, high
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    static var automatic: SkyQualityTier {
        #if os(macOS)
        .high
        #else
        .medium
        #endif
    }

    /// Cloud buffer size as a fraction of the view's size in points.
    var cloudScale: Double { switch self { case .low: 0.25; case .medium: 0.4; case .high: 0.5 } }
    /// Size the jittered cloud frames are accumulated into (fraction of the view in points):
    /// double the raymarch's resolution on High and Medium, at little cost.
    var cloudResolveScale: Double { switch self { case .low: 0.5; case .medium: 0.75; case .high: 1 } }
    var cloudSteps: Int { switch self { case .low: 28; case .medium: 44; case .high: 64 } }
    var lightSteps: Int { switch self { case .low: 4; case .medium: 5; case .high: 6 } }
    var godRaySteps: Int { switch self { case .low: 6; case .medium: 10; case .high: 14 } }
    var particleScale: Double { switch self { case .low: 0.35; case .medium: 0.7; case .high: 1 } }
    /// Pixel density cap for the full-resolution passes.
    var maxPixelScale: Double {
        #if os(macOS)
        switch self { case .low: 1; case .medium: 1.5; case .high: 2 }
        #else
        switch self { case .low: 1; case .medium: 1.5; case .high: 1.5 }
        #endif
    }
}
