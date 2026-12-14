import CoreGraphics
import CoreLocation
import Foundation
import SwiftUI

// MARK: - Scenes

/// The animated sky backdrops of the Weather app, one per condition.
enum WeatherSkyScene: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Follows the current weather where you are.
    case automatic
    case clear, partlyCloudy, cloudy, windy, fog, haze, smoky
    case drizzle, rain, sunShowers, heavyRain, thunderstorms, strongStorms
    case flurries, snow, heavySnow, sleet, hail

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: "Automatic"
        case .clear: "Clear"
        case .partlyCloudy: "Partly Cloudy"
        case .cloudy: "Cloudy"
        case .windy: "Windy"
        case .fog: "Fog"
        case .haze: "Haze"
        case .smoky: "Smoky"
        case .drizzle: "Drizzle"
        case .rain: "Rain"
        case .sunShowers: "Sun Showers"
        case .heavyRain: "Heavy Rain"
        case .thunderstorms: "Thunderstorms"
        case .strongStorms: "Strong Storms"
        case .flurries: "Flurries"
        case .snow: "Snow"
        case .heavySnow: "Heavy Snow"
        case .sleet: "Sleet"
        case .hail: "Hail"
        }
    }

    fileprivate var hasPrecipitation: Bool {
        switch self {
        case .automatic, .clear, .partlyCloudy, .cloudy, .windy, .fog, .haze, .smoky: false
        default: true
        }
    }
}

// MARK: - View

/// Dynamic Apple Weather-style sky backdrop (no text or weather tiles).
struct WeatherSkyBackgroundView: View {
    var scene: WeatherSkyScene = .clear
    let isNight: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var atlas: CloudSpriteAtlas?
    @State private var atlasReady = Date.distantPast
    @State private var start = Date()

    /// The scene to draw: Automatic resolves to the current conditions, or Clear until they're known.
    private var shownScene: WeatherSkyScene {
        scene == .automatic ? (LiveWeather.shared.scene ?? .clear) : scene
    }

    /// Automatic follows the sun where you are; a chosen scene follows Dark Mode.
    private var shownNight: Bool {
        guard scene == .automatic, let isDay = LiveWeather.shared.isDay else { return isNight }
        return !isDay
    }

    var body: some View {
        let scene = shownScene
        let isNight = shownNight
        TimelineView(.animation(minimumInterval: scene.hasPrecipitation ? 1.0 / 60.0 : 1.0 / 30.0, paused: reduceMotion)) { context in
            let time = reduceMotion ? 30.0 : context.date.timeIntervalSince(start) + 30.0
            let fade = atlas == nil ? 0.0 : (reduceMotion ? 1.0 : min(1.0, max(0.0, context.date.timeIntervalSince(atlasReady) / 0.9)))
            let atlas = atlas
            let flashes = !reduceMotion
            Canvas(opaque: true, rendersAsynchronously: true) { ctx, size in
                WeatherSkyRenderer.draw(
                    in: &ctx, size: size, scene: scene, night: isNight,
                    time: time, atlas: atlas, cloudFade: fade, flashes: flashes
                )
            }
        }
        .ignoresSafeArea()
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            let began = Date()
            let loaded = await Task.detached(priority: .userInitiated) { CloudSpriteAtlas.shared }.value
            // Already built earlier: show clouds at once instead of fading them in.
            atlasReady = Date().timeIntervalSince(began) < 0.05 ? .distantPast : .now
            atlas = loaded
        }
        .task(id: self.scene == .automatic) {
            guard self.scene == .automatic else { return }
            while !Task.isCancelled {
                LiveWeather.shared.refresh()
                try? await Task.sleep(for: .seconds(10 * 60))
            }
        }
    }
}

// MARK: - Live weather

/// Looks up the current conditions for the Automatic scene: an approximate location from
/// Core Location, then the weather for it from Open-Meteo (no account or key needed).
@MainActor
@Observable
final class LiveWeather: NSObject {
    static let shared = LiveWeather()

    enum Status: Equatable { case idle, locating, loading, ready, denied, failed }

    private(set) var scene: WeatherSkyScene?
    private(set) var isDay: Bool?
    private(set) var status: Status = .idle
    private(set) var updated: Date?
    /// Last approximate location (two decimals), kept on this device only, for the sun and moon.
    private(set) var coordinate: (latitude: Double, longitude: Double)?

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var inFlight = false
    private static let refreshInterval: TimeInterval = 9 * 60

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        // Start from the last reading so the sky doesn't flash Clear on launch, unless it's old.
        let defaults = UserDefaults.standard
        if let lat = defaults.object(forKey: "liveWeatherLatitude") as? Double,
           let lon = defaults.object(forKey: "liveWeatherLongitude") as? Double {
            coordinate = (lat, lon)
        }
        if let saved = defaults.object(forKey: "liveWeatherUpdated") as? Date, Date().timeIntervalSince(saved) < 3 * 3600 {
            scene = defaults.string(forKey: "liveWeatherScene").flatMap(WeatherSkyScene.init(rawValue:))
            isDay = defaults.object(forKey: "liveWeatherIsDay") as? Bool
            updated = saved
        }
    }

    /// Fetches the weather again unless a recent reading exists or a lookup is running.
    func refresh(force: Bool = false) {
        guard !inFlight else { return }
        if !force, let updated, Date().timeIntervalSince(updated) < Self.refreshInterval { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            status = .locating
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            status = .denied
        default:
            inFlight = true
            status = .locating
            manager.requestLocation()
        }
    }

    fileprivate func authorizationChanged(_ authorization: CLAuthorizationStatus) {
        switch authorization {
        case .denied, .restricted:
            inFlight = false
            status = .denied
        case .notDetermined:
            break
        default:
            // Permission just arrived for a lookup that was waiting on it.
            if status == .locating || status == .denied, !inFlight {
                inFlight = true
                status = .locating
                manager.requestLocation()
            }
        }
    }

    fileprivate func locationFailed() {
        inFlight = false
        status = manager.authorizationStatus == .denied ? .denied : .failed
    }

    fileprivate func fetch(latitude: Double, longitude: Double) async {
        status = .loading
        let rounded = ((latitude * 100).rounded() / 100, (longitude * 100).rounded() / 100)
        coordinate = rounded
        UserDefaults.standard.set(rounded.0, forKey: "liveWeatherLatitude")
        UserDefaults.standard.set(rounded.1, forKey: "liveWeatherLongitude")
        defer { inFlight = false }
        // Two decimals is about 1 km: plenty for weather, and no more precise than needed.
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.2f", longitude)),
            URLQueryItem(name: "current", value: "weather_code,is_day,wind_speed_10m,visibility"),
        ]
        do {
            let (data, response) = try await URLSession.shared.data(from: components.url!)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let current = try JSONDecoder().decode(OpenMeteoReply.self, from: data).current
            let day = current.is_day == 1
            let resolved = Self.scene(code: current.weather_code, isDay: day,
                                      windKmh: current.wind_speed_10m, visibilityMeters: current.visibility)
            scene = resolved
            isDay = day
            updated = Date()
            status = .ready
            let defaults = UserDefaults.standard
            defaults.set(resolved.rawValue, forKey: "liveWeatherScene")
            defaults.set(day, forKey: "liveWeatherIsDay")
            defaults.set(updated, forKey: "liveWeatherUpdated")
        } catch {
            status = .failed
        }
    }

    /// Maps a WMO weather code (as Open-Meteo reports it) to the closest Weather app scene.
    nonisolated static func scene(code: Int, isDay: Bool, windKmh: Double?, visibilityMeters: Double?) -> WeatherSkyScene {
        let base: WeatherSkyScene = switch code {
        case 0, 1: .clear
        case 2: .partlyCloudy
        case 3: .cloudy
        case 45, 48: .fog
        case 51, 53, 55: .drizzle
        case 56, 57, 66, 67: .sleet
        case 61, 63, 81: .rain
        case 65, 82: .heavyRain
        case 71, 77, 85: .flurries
        case 73: .snow
        case 75, 86: .heavySnow
        case 80: isDay ? .sunShowers : .rain
        case 95: .thunderstorms
        case 96: .strongStorms
        case 99: .hail
        default: .cloudy
        }
        guard base == .clear || base == .partlyCloudy || base == .cloudy else { return base }
        if let visibilityMeters, visibilityMeters < 4000 { return .haze }
        if let windKmh, windKmh >= 40, base != .cloudy { return .windy }
        return base
    }
}

extension LiveWeather: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let authorization = manager.authorizationStatus
        Task { @MainActor in self.authorizationChanged(authorization) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        Task { @MainActor in await self.fetch(latitude: coordinate.latitude, longitude: coordinate.longitude) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Task { @MainActor in self.locationFailed() }
    }
}

private struct OpenMeteoReply: Decodable, Sendable {
    struct Current: Decodable, Sendable {
        let weather_code: Int
        let is_day: Int
        let wind_speed_10m: Double?
        let visibility: Double?
    }
    let current: Current
}

/// A line for Settings saying what Automatic is showing, or why it can't.
struct LiveWeatherStatusView: View {
    var body: some View {
        let live = LiveWeather.shared
        VStack(alignment: .leading, spacing: 3) {
            Text(message(live))
            Text("Uses your approximate location and weather from Open-Meteo.")
                .foregroundStyle(.tertiary)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .task { live.refresh() }
    }

    private func message(_ live: LiveWeather) -> String {
        let showing = (live.scene ?? .clear).label
        switch live.status {
        case .denied:
            #if os(macOS)
            return "Location access is off, so the sky shows \(showing). Allow Ren in System Settings › Privacy & Security › Location Services."
            #else
            return "Location access is off, so the sky shows \(showing). Allow Ren in Settings › Privacy & Security › Location Services."
            #endif
        case .locating, .loading:
            return "Checking the weather…"
        case .failed:
            return "Couldn’t get the weather. Showing \(showing)."
        case .idle, .ready:
            guard let scene = live.scene, let updated = live.updated else { return "Checking the weather…" }
            let time = live.isDay == false ? "night" : "day"
            return "Now: \(scene.label), \(time) · updated \(updated.formatted(date: .omitted, time: .shortened))"
        }
    }
}

// MARK: - Recipes

private struct SkyRGB: Sendable {
    var r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    static let white = SkyRGB(1, 1, 1)
    var color: Color { Color(red: r, green: g, blue: b) }
    func opacity(_ o: Double) -> Color { Color(red: r, green: g, blue: b).opacity(o) }
    func mix(_ o: SkyRGB, _ t: Double) -> SkyRGB { SkyRGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t) }
    static func * (a: SkyRGB, b: SkyRGB) -> SkyRGB { SkyRGB(a.r * b.r, a.g * b.g, a.b * b.b) }
    /// Generic night-time version of a daytime sky color.
    var night: SkyRGB { SkyRGB(r * 0.26 + 0.015, g * 0.27 + 0.025, b * 0.30 + 0.06) }
}

private enum CloudDeck { case none, cirrus, partly, windy, overcast, rainLayer, storm, fog, haze, snowLayer }
private enum SunStyle { case none, clear, behindClouds, diffuse }
private enum SpriteKind { case cumulus, stratus, cirrus, fog }

private struct Precip {
    enum Kind { case streaks, flakes }
    var kind: Kind
    /// Particles per iPhone-sized (400 × 860 pt) screen.
    var density: Double
    var speed: ClosedRange<Double>
    var length: ClosedRange<Double> = 0...0
    /// Stroke width for streaks, radius for flakes.
    var size: ClosedRange<Double>
    var slant: Double = 0
    var opacity: Double = 1
    var sway: Double = 0
    var seed: Int = 0
}

private struct SkyRecipe {
    var top: SkyRGB
    var bottom: SkyRGB
    var nightTop: SkyRGB? = nil
    var nightBottom: SkyRGB? = nil
    var deck: CloudDeck = .none
    var cloudTint: SkyRGB = .white
    var cloudOpacity = 1.0
    var cloudSpeed = 1.0
    var sun: SunStyle = .none
    var precipitation: [Precip] = []
    var shafts = false
    var lightning = false
    var stars = false
    var shootingStars = false
}

private extension WeatherSkyScene {
    func recipe(night: Bool) -> SkyRecipe {
        var r: SkyRecipe
        switch self {
        case .automatic, .clear:
            r = SkyRecipe(top: SkyRGB(0.17, 0.44, 0.78), bottom: SkyRGB(0.47, 0.69, 0.90),
                          nightTop: SkyRGB(0.02, 0.05, 0.13), nightBottom: SkyRGB(0.08, 0.14, 0.26),
                          deck: .cirrus, sun: .clear, stars: true, shootingStars: true)
        case .partlyCloudy:
            r = SkyRecipe(top: SkyRGB(0.20, 0.47, 0.80), bottom: SkyRGB(0.48, 0.70, 0.90),
                          nightTop: SkyRGB(0.04, 0.07, 0.15), nightBottom: SkyRGB(0.11, 0.16, 0.26),
                          deck: .partly, sun: .behindClouds, stars: true)
        case .windy:
            r = SkyRecipe(top: SkyRGB(0.24, 0.50, 0.80), bottom: SkyRGB(0.51, 0.71, 0.89),
                          nightTop: SkyRGB(0.03, 0.06, 0.14), nightBottom: SkyRGB(0.09, 0.14, 0.25),
                          deck: .windy, cloudSpeed: 6, sun: .clear, stars: true)
        case .cloudy:
            r = SkyRecipe(top: SkyRGB(0.53, 0.57, 0.63), bottom: SkyRGB(0.38, 0.43, 0.50),
                          deck: .overcast, cloudTint: SkyRGB(0.86, 0.88, 0.92))
        case .fog:
            r = SkyRecipe(top: SkyRGB(0.58, 0.61, 0.65), bottom: SkyRGB(0.42, 0.47, 0.53),
                          deck: .fog, cloudTint: SkyRGB(0.93, 0.95, 0.97), cloudSpeed: 0.5)
        case .haze:
            r = SkyRecipe(top: SkyRGB(0.80, 0.79, 0.81), bottom: SkyRGB(0.46, 0.41, 0.41),
                          nightTop: SkyRGB(0.17, 0.15, 0.16), nightBottom: SkyRGB(0.10, 0.09, 0.10),
                          deck: .haze, cloudTint: SkyRGB(1.0, 0.97, 0.94), cloudSpeed: 0.5, sun: .diffuse)
        case .smoky:
            r = SkyRecipe(top: SkyRGB(0.62, 0.63, 0.60), bottom: SkyRGB(0.36, 0.42, 0.45),
                          deck: .haze, cloudTint: SkyRGB(0.90, 0.89, 0.84), cloudSpeed: 0.5)
        case .drizzle:
            r = SkyRecipe(top: SkyRGB(0.53, 0.63, 0.75), bottom: SkyRGB(0.44, 0.54, 0.65),
                          deck: .rainLayer, cloudTint: SkyRGB(0.93, 0.95, 0.99),
                          precipitation: [Precip(kind: .streaks, density: 60, speed: 480...720, length: 8...17,
                                                 size: 0.7...1.4, opacity: 0.8)])
        case .rain:
            r = SkyRecipe(top: SkyRGB(0.50, 0.55, 0.62), bottom: SkyRGB(0.38, 0.46, 0.56),
                          deck: .rainLayer, cloudTint: SkyRGB(0.82, 0.86, 0.91),
                          precipitation: [Precip(kind: .streaks, density: 150, speed: 850...1300, length: 16...38,
                                                 size: 0.8...1.8, opacity: 0.85)])
        case .sunShowers:
            r = SkyRecipe(top: SkyRGB(0.48, 0.57, 0.68), bottom: SkyRGB(0.40, 0.49, 0.60),
                          deck: .rainLayer, cloudTint: SkyRGB(0.96, 0.98, 1.0),
                          precipitation: [Precip(kind: .streaks, density: 75, speed: 800...1200, length: 12...30,
                                                 size: 0.8...1.7, opacity: 0.85)],
                          shafts: true)
        case .heavyRain:
            r = SkyRecipe(top: SkyRGB(0.27, 0.34, 0.42), bottom: SkyRGB(0.18, 0.24, 0.31),
                          deck: .storm, cloudTint: SkyRGB(0.56, 0.61, 0.68),
                          precipitation: [Precip(kind: .streaks, density: 330, speed: 1200...1800, length: 26...60,
                                                 size: 0.9...2.0, slant: 0.04, opacity: 0.75)])
        case .thunderstorms:
            r = SkyRecipe(top: SkyRGB(0.32, 0.34, 0.38), bottom: SkyRGB(0.27, 0.32, 0.38),
                          deck: .storm, cloudTint: SkyRGB(0.60, 0.62, 0.66),
                          precipitation: [Precip(kind: .streaks, density: 200, speed: 1100...1600, length: 20...50,
                                                 size: 0.8...1.9, opacity: 0.6)],
                          lightning: true)
        case .strongStorms:
            r = SkyRecipe(top: SkyRGB(0.28, 0.33, 0.41), bottom: SkyRGB(0.20, 0.25, 0.32),
                          deck: .storm, cloudTint: SkyRGB(0.53, 0.58, 0.65), cloudSpeed: 3,
                          precipitation: [Precip(kind: .streaks, density: 260, speed: 1200...1800, length: 22...50,
                                                 size: 0.8...1.9, slant: 0.45, opacity: 0.7)],
                          lightning: true)
        case .flurries:
            r = SkyRecipe(top: SkyRGB(0.55, 0.66, 0.79), bottom: SkyRGB(0.45, 0.56, 0.67),
                          deck: .snowLayer, cloudTint: SkyRGB(0.96, 0.98, 1.0), cloudOpacity: 0.7,
                          precipitation: [Precip(kind: .flakes, density: 220, speed: 28...72,
                                                 size: 0.9...2.6, opacity: 0.85, sway: 18)])
        case .snow:
            r = SkyRecipe(top: SkyRGB(0.56, 0.60, 0.67), bottom: SkyRGB(0.44, 0.51, 0.59),
                          deck: .snowLayer, cloudTint: SkyRGB(0.88, 0.90, 0.94),
                          precipitation: [Precip(kind: .flakes, density: 440, speed: 40...100,
                                                 size: 1.0...3.4, opacity: 0.95, sway: 22)])
        case .heavySnow:
            r = SkyRecipe(top: SkyRGB(0.62, 0.65, 0.70), bottom: SkyRGB(0.50, 0.55, 0.62),
                          deck: .overcast, cloudTint: SkyRGB(0.90, 0.92, 0.95), cloudSpeed: 2.5,
                          precipitation: [Precip(kind: .flakes, density: 650, speed: 90...210,
                                                 size: 1.0...3.6, slant: 0.35, opacity: 0.95, sway: 14)])
        case .sleet:
            r = SkyRecipe(top: SkyRGB(0.50, 0.55, 0.62), bottom: SkyRGB(0.40, 0.47, 0.55),
                          deck: .rainLayer, cloudTint: SkyRGB(0.84, 0.87, 0.92),
                          precipitation: [
                              Precip(kind: .streaks, density: 90, speed: 900...1300, length: 14...30,
                                     size: 0.8...1.6, opacity: 0.7),
                              Precip(kind: .streaks, density: 80, speed: 420...640, length: 3...6,
                                     size: 1.8...2.8, opacity: 0.8, seed: 7),
                          ])
        case .hail:
            r = SkyRecipe(top: SkyRGB(0.42, 0.46, 0.52), bottom: SkyRGB(0.31, 0.37, 0.44),
                          deck: .storm, cloudTint: SkyRGB(0.70, 0.74, 0.80),
                          precipitation: [
                              Precip(kind: .streaks, density: 130, speed: 650...1000, length: 5...10,
                                     size: 2.2...3.6, opacity: 0.85, seed: 3),
                              Precip(kind: .streaks, density: 60, speed: 900...1300, length: 14...30,
                                     size: 0.8...1.5, opacity: 0.55),
                          ])
        }
        if night {
            r.top = r.nightTop ?? r.top.night
            r.bottom = r.nightBottom ?? r.bottom.night
            r.cloudTint = r.cloudTint * SkyRGB(0.26, 0.30, 0.40)
            r.sun = .none
            r.shafts = false
            if r.deck == .cirrus { r.cloudOpacity = 0.6 }
            for i in r.precipitation.indices { r.precipitation[i].opacity *= 0.65 }
        } else {
            r.stars = false
            r.shootingStars = false
        }
        return r
    }
}

// MARK: - Renderer

private struct CloudPlacement {
    var kind: SpriteKind
    var variant: Int
    /// Left edge, as a fraction of the repeating span.
    var x: Double
    /// Vertical center, as a fraction of the height.
    var y: Double
    /// Width in sky units.
    var width: Double
    var opacity: Double
    var speed: Double
    var flip: Bool
}

private enum WeatherSkyRenderer {
    static func draw(
        in ctx: inout GraphicsContext, size: CGSize, scene: WeatherSkyScene, night: Bool,
        time t: Double, atlas: CloudSpriteAtlas?, cloudFade: Double, flashes: Bool
    ) {
        let w = size.width, h = size.height
        guard w > 1, h > 1 else { return }
        let recipe = scene.recipe(night: night)
        let unit = min(max(h * 0.62, 300), 720)
        let area = max(0.25, (w * h) / (400 * 860))

        // Sky gradient.
        ctx.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: recipe.top.color, location: 0),
                    .init(color: recipe.top.mix(recipe.bottom, 0.55).color, location: 0.45),
                    .init(color: recipe.bottom.color, location: 1),
                ]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: h)
            )
        )

        if recipe.stars { drawStars(&ctx, w: w, h: h, t: t, area: area) }
        if recipe.shootingStars && flashes { drawShootingStar(&ctx, w: w, h: h, t: t, unit: unit) }

        let sun = CGPoint(x: w * 0.47, y: h * 0.0)
        switch recipe.sun {
        case .clear: drawSun(&ctx, at: sun, unit: unit, h: h, halo: true, t: t)
        case .behindClouds: drawSun(&ctx, at: sun, unit: unit, h: h, halo: false, t: t)
        case .diffuse: drawDiffuseSun(&ctx, at: CGPoint(x: w * 0.47, y: h * 0.02), unit: unit, size: size)
        case .none: break
        }

        if let atlas, cloudFade > 0, recipe.deck != .none {
            drawClouds(&ctx, recipe: recipe, atlas: atlas, w: w, h: h, unit: unit, t: t, fade: cloudFade)
        }

        // Lens flare discs read in front of the clouds.
        if recipe.sun == .clear || recipe.sun == .behindClouds {
            drawBokeh(&ctx, sun: sun, w: w, h: h, unit: unit, t: t)
        }

        if recipe.shafts { drawShafts(&ctx, w: w, h: h, t: t) }

        for precip in recipe.precipitation {
            switch precip.kind {
            case .streaks: drawStreaks(&ctx, precip, w: w, h: h, t: t, area: area)
            case .flakes: drawFlakes(&ctx, precip, w: w, h: h, t: t, area: area)
            }
        }

        if recipe.lightning && flashes {
            drawLightning(&ctx, w: w, h: h, t: t, unit: unit, night: night)
        }
    }

    // MARK: Sun

    private static func drawSun(_ ctx: inout GraphicsContext, at sun: CGPoint, unit: Double, h: Double, halo: Bool, t: Double) {
        let full = Path(CGRect(x: sun.x - unit * 1.3, y: sun.y - unit * 1.3, width: unit * 2.6, height: unit * 2.6))
        ctx.fill(full, with: .radialGradient(
            Gradient(stops: [
                .init(color: SkyRGB(1, 1, 0.97).opacity(0.9), location: 0),
                .init(color: SkyRGB(1, 0.99, 0.95).opacity(0.6), location: 0.05),
                .init(color: SkyRGB(0.90, 0.95, 1).opacity(0.30), location: 0.16),
                .init(color: SkyRGB(0.78, 0.88, 0.98).opacity(0.11), location: 0.42),
                .init(color: SkyRGB(0.78, 0.88, 0.98).opacity(0), location: 1),
            ]),
            center: sun, startRadius: 0, endRadius: unit * 1.15
        ))
        if halo {
            // Faint 22° ice-crystal halo with its spectral edge.
            let radius = unit * 0.36
            ctx.fill(full, with: .radialGradient(
                Gradient(stops: [
                    .init(color: .white.opacity(0), location: 0),
                    .init(color: .white.opacity(0), location: 0.76),
                    .init(color: SkyRGB(0.74, 0.62, 1.0).opacity(0.08), location: 0.83),
                    .init(color: SkyRGB(0.55, 0.78, 1.0).opacity(0.13), location: 0.87),
                    .init(color: SkyRGB(0.62, 1.0, 0.80).opacity(0.11), location: 0.905),
                    .init(color: SkyRGB(1.0, 0.95, 0.62).opacity(0.13), location: 0.935),
                    .init(color: SkyRGB(1.0, 0.66, 0.55).opacity(0.09), location: 0.965),
                    .init(color: SkyRGB(1.0, 0.66, 0.55).opacity(0), location: 1),
                ]),
                center: sun, startRadius: 0, endRadius: radius
            ))
        }
        let core = unit * 0.09
        ctx.fill(
            Path(ellipseIn: CGRect(x: sun.x - core, y: sun.y - core, width: core * 2, height: core * 2)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .white, location: 0),
                    .init(color: .white.opacity(0.85), location: 0.35),
                    .init(color: .white.opacity(0), location: 1),
                ]),
                center: sun, startRadius: 0, endRadius: core
            )
        )
    }

    private static func drawBokeh(_ ctx: inout GraphicsContext, sun: CGPoint, w: Double, h: Double, unit: Double, t: Double) {
        let discs: [(dx: Double, y: Double, r: Double, o: Double)] = [
            (-0.035, 0.36, 0.034, 0.10), (-0.045, 0.43, 0.030, 0.08), (-0.06, 0.51, 0.026, 0.07),
        ]
        for (i, d) in discs.enumerated() {
            let shimmer = 0.85 + 0.15 * sin(t * 0.35 + Double(i) * 1.9)
            let c = CGPoint(x: sun.x + d.dx * unit, y: h * d.y)
            let r = unit * d.r
            ctx.fill(
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: .white.opacity(d.o * 0.55 * shimmer), location: 0),
                        .init(color: .white.opacity(d.o * 0.8 * shimmer), location: 0.82),
                        .init(color: .white.opacity(0), location: 1),
                    ]),
                    center: c, startRadius: 0, endRadius: r
                )
            )
        }
    }

    private static func drawDiffuseSun(_ ctx: inout GraphicsContext, at sun: CGPoint, unit: Double, size: CGSize) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
            Gradient(stops: [
                .init(color: SkyRGB(1, 0.97, 0.90).opacity(0.95), location: 0),
                .init(color: SkyRGB(1, 0.93, 0.82).opacity(0.62), location: 0.08),
                .init(color: SkyRGB(0.98, 0.90, 0.82).opacity(0.26), location: 0.30),
                .init(color: SkyRGB(0.98, 0.90, 0.82).opacity(0), location: 1),
            ]),
            center: sun, startRadius: 0, endRadius: unit * 1.0
        ))
    }

    // MARK: Night

    private static func drawStars(_ ctx: inout GraphicsContext, w: Double, h: Double, t: Double, area: Double) {
        let count = Int(120 * area)
        for i in 0..<count {
            let x = skyHash(i, 11) * w
            let y = pow(skyHash(i, 12), 1.25) * h * 0.85
            let base = 0.45 + 0.55 * skyHash(i, 13)
            let twinkle = 0.62 + 0.38 * sin(t * (0.7 + skyHash(i, 14) * 1.8) + skyHash(i, 15) * 6.283)
            let s = skyHash(i, 16)
            let r = s < 0.06 ? 1.6 : (s < 0.3 ? 1.1 : 0.8)
            let o = min(1, base * twinkle * (1 - y / h * 0.7))
            ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                     with: .color(.white.opacity(o)))
        }
    }

    private static func drawShootingStar(_ ctx: inout GraphicsContext, w: Double, h: Double, t: Double, unit: Double) {
        let period = 13.0
        let k = Int(floor(t / period))
        guard skyHash(k, 71) < 0.55 else { return }
        let local = t - Double(k) * period - skyHash(k, 72) * (period - 1.2)
        let duration = 0.9
        guard local >= 0, local <= duration else { return }
        let p = local / duration
        let start = CGPoint(x: w * (0.3 + 0.6 * skyHash(k, 73)), y: h * (0.05 + 0.25 * skyHash(k, 74)))
        let dir = CGPoint(x: -unit * 0.55, y: unit * 0.28)
        let head = CGPoint(x: start.x + dir.x * p, y: start.y + dir.y * p)
        let tail = CGPoint(x: head.x - dir.x * 0.28, y: head.y - dir.y * 0.28)
        var path = Path()
        path.move(to: tail)
        path.addLine(to: head)
        let o = sin(.pi * p)
        ctx.stroke(path, with: .linearGradient(
            Gradient(colors: [.white.opacity(0), .white.opacity(0.85 * o)]), startPoint: tail, endPoint: head
        ), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
    }

    // MARK: Clouds

    private static func placements(for deck: CloudDeck) -> [CloudPlacement] {
        var rng = SkyRandom(seed: 0x5EED + UInt64(String(describing: deck).hashValueStable))
        var result: [CloudPlacement] = []
        func add(_ kind: SpriteKind, x: Double? = nil, y: Double, width: Double, opacity: Double, speed: Double = 1) {
            let variants = CloudSpriteAtlas.variantCount(kind)
            result.append(CloudPlacement(
                kind: kind, variant: Int(rng.next() * Double(variants)) % variants,
                x: x ?? rng.next(), y: y, width: width * (0.9 + rng.next() * 0.2),
                opacity: opacity, speed: speed * (0.85 + rng.next() * 0.3), flip: rng.next() < 0.5
            ))
        }
        switch deck {
        case .none:
            break
        case .cirrus:
            add(.cirrus, y: 0.12, width: 2.0, opacity: 0.30, speed: 0.6)
            add(.cirrus, y: 0.30, width: 2.2, opacity: 0.22, speed: 0.7)
            add(.cirrus, y: 0.48, width: 1.8, opacity: 0.14, speed: 0.55)
        case .windy:
            add(.cirrus, y: 0.07, width: 2.0, opacity: 0.45, speed: 0.8)
            add(.cirrus, y: 0.17, width: 2.2, opacity: 0.40, speed: 1.0)
            add(.cirrus, y: 0.30, width: 1.8, opacity: 0.30, speed: 1.2)
            add(.cumulus, x: 0.15, y: 0.26, width: 0.75, opacity: 0.85, speed: 1.4)
            add(.cumulus, x: 0.62, y: 0.38, width: 0.6, opacity: 0.75, speed: 1.6)
        case .partly:
            add(.cirrus, y: 0.10, width: 1.8, opacity: 0.30, speed: 0.5)
            add(.cirrus, y: 0.42, width: 2.0, opacity: 0.20, speed: 0.6)
            add(.cumulus, x: 0.00, y: 0.20, width: 1.35, opacity: 1, speed: 0.9)
            add(.cumulus, x: 0.52, y: 0.13, width: 1.25, opacity: 1, speed: 1.0)
            add(.cumulus, x: 0.30, y: 0.30, width: 1.05, opacity: 0.97, speed: 1.1)
            add(.cumulus, x: 0.78, y: 0.31, width: 0.95, opacity: 0.95, speed: 1.15)
        case .overcast:
            add(.stratus, y: 0.02, width: 2.2, opacity: 0.9, speed: 0.6)
            add(.stratus, y: 0.12, width: 2.0, opacity: 0.85, speed: 0.7)
            add(.cumulus, x: 0.1, y: 0.10, width: 1.35, opacity: 0.7, speed: 0.8)
            add(.cumulus, x: 0.6, y: 0.18, width: 1.3, opacity: 0.65, speed: 0.85)
            add(.stratus, y: 0.24, width: 2.1, opacity: 0.7, speed: 0.75)
            add(.stratus, y: 0.36, width: 2.2, opacity: 0.5, speed: 0.8)
            add(.fog, y: 0.50, width: 2.4, opacity: 0.3, speed: 0.6)
        case .rainLayer, .snowLayer:
            add(.stratus, y: 0.00, width: 2.2, opacity: 0.9, speed: 0.6)
            add(.cumulus, x: 0.05, y: 0.04, width: 1.4, opacity: 0.6, speed: 0.7)
            add(.cumulus, x: 0.55, y: 0.09, width: 1.3, opacity: 0.55, speed: 0.75)
            add(.stratus, y: 0.10, width: 2.0, opacity: 0.8, speed: 0.7)
            add(.stratus, y: 0.20, width: 2.2, opacity: 0.6, speed: 0.8)
            add(.stratus, y: 0.31, width: 2.0, opacity: 0.4, speed: 0.75)
        case .storm:
            add(.stratus, y: 0.00, width: 2.3, opacity: 0.95, speed: 0.6)
            add(.cumulus, x: 0.05, y: 0.05, width: 1.6, opacity: 0.8, speed: 0.8)
            add(.stratus, y: 0.12, width: 2.1, opacity: 0.9, speed: 0.7)
            add(.cumulus, x: 0.55, y: 0.17, width: 1.5, opacity: 0.7, speed: 0.95)
            add(.stratus, y: 0.24, width: 2.2, opacity: 0.75, speed: 0.8)
            add(.fog, y: 0.36, width: 2.4, opacity: 0.55, speed: 0.9)
            add(.fog, y: 0.50, width: 2.4, opacity: 0.3, speed: 0.7)
        case .fog:
            add(.stratus, y: 0.02, width: 2.2, opacity: 0.6, speed: 0.5)
            for (i, y) in [0.08, 0.22, 0.36, 0.50, 0.64, 0.78, 0.92].enumerated() {
                add(.fog, y: y, width: 2.4, opacity: 0.6 - Double(i) * 0.035, speed: 0.4 + Double(i % 3) * 0.15)
            }
        case .haze:
            add(.stratus, y: 0.05, width: 2.2, opacity: 0.35, speed: 0.4)
            for y in [0.22, 0.42, 0.62, 0.82] {
                add(.fog, y: y, width: 2.4, opacity: 0.28, speed: 0.4)
            }
        }
        return result
    }

    private static func drawClouds(
        _ ctx: inout GraphicsContext, recipe: SkyRecipe, atlas: CloudSpriteAtlas,
        w: Double, h: Double, unit: Double, t: Double, fade: Double
    ) {
        let items = placements(for: recipe.deck)
        let span = max(w * 1.15, unit * 1.5)
        let tint = recipe.cloudTint
        ctx.drawLayer { layer in
            if tint.r < 0.999 || tint.g < 0.999 || tint.b < 0.999 {
                layer.addFilter(.colorMultiply(tint.color))
            }
            layer.opacity = fade * recipe.cloudOpacity
            for (i, p) in items.enumerated() {
                let image = atlas.image(p.kind, p.variant)
                let resolved = layer.resolve(Image(decorative: image, scale: 1).interpolation(.high))
                let cw = p.width * unit
                let ch = cw * Double(image.height) / Double(image.width)
                let drift = t * unit * 0.011 * p.speed * recipe.cloudSpeed
                let x0 = positiveMod(p.x * span + drift, span)
                let cy = p.y * h + sin(t * 0.06 + Double(i) * 1.3) * unit * 0.006
                var x = x0 - span * ceil((x0 + cw) / span)
                while x < w {
                    if x + cw > 0 {
                        let rect = CGRect(x: x, y: cy - ch / 2, width: cw, height: ch)
                        var c = layer
                        c.opacity = p.opacity
                        if p.flip {
                            c.translateBy(x: rect.midX, y: 0)
                            c.scaleBy(x: -1, y: 1)
                            c.translateBy(x: -rect.midX, y: 0)
                        }
                        c.draw(resolved, in: rect)
                    }
                    x += span
                }
            }
        }
    }

    // MARK: Light

    private static func drawShafts(_ ctx: inout GraphicsContext, w: Double, h: Double, t: Double) {
        let origin = CGPoint(x: w * 0.5, y: -h * 0.08)
        let length = h * 1.1
        for j in 0..<7 {
            let angle = (-0.5 + (Double(j) + 0.2 + skyHash(j, 61) * 0.6) / 7) * 0.95
            let spread = 0.025 + 0.035 * skyHash(j, 62)
            var path = Path()
            path.move(to: origin)
            path.addLine(to: CGPoint(x: origin.x + sin(angle - spread) * length, y: origin.y + cos(angle - spread) * length))
            path.addLine(to: CGPoint(x: origin.x + sin(angle + spread) * length, y: origin.y + cos(angle + spread) * length))
            path.closeSubpath()
            let o = max(0, 0.075 + 0.045 * sin(t * 0.22 + Double(j) * 1.7))
            ctx.fill(path, with: .linearGradient(
                Gradient(stops: [
                    .init(color: .white.opacity(o), location: 0.1),
                    .init(color: .white.opacity(o * 0.55), location: 0.5),
                    .init(color: .white.opacity(0), location: 0.9),
                ]),
                startPoint: origin, endPoint: CGPoint(x: origin.x, y: origin.y + length)
            ))
        }
    }

    private static func drawLightning(_ ctx: inout GraphicsContext, w: Double, h: Double, t: Double, unit: Double, night: Bool) {
        let period = 5.5
        let k = Int(floor(t / period))
        guard skyHash(k, 92) < 0.8 else { return }
        let local = t - Double(k) * period - (0.3 + skyHash(k, 91) * 3.5)
        guard local >= 0 else { return }
        func pulse(_ a: Double, _ d: Double) -> Double { local < a ? 0 : exp(-(local - a) / d) }
        var intensity = pulse(0, 0.07) + 0.75 * pulse(0.16, 0.10)
        if skyHash(k, 93) > 0.5 { intensity += 0.5 * pulse(0.38, 0.22) }
        guard intensity > 0.005 else { return }
        let center = CGPoint(x: w * (0.15 + 0.7 * skyHash(k, 94)), y: h * (0.08 + 0.2 * skyHash(k, 95)))
        let strength = night ? 1.0 : 0.75
        var c = ctx
        c.blendMode = .plusLighter
        c.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .color(.white.opacity(0.07 * intensity * strength)))
        c.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .radialGradient(
            Gradient(stops: [
                .init(color: SkyRGB(0.92, 0.94, 1).opacity(min(1, 0.55 * intensity * strength)), location: 0),
                .init(color: SkyRGB(0.85, 0.89, 1).opacity(min(1, 0.22 * intensity * strength)), location: 0.4),
                .init(color: .white.opacity(0), location: 1),
            ]),
            center: center, startRadius: 0, endRadius: unit * 0.95
        ))
    }

    // MARK: Precipitation

    private static func drawStreaks(_ ctx: inout GraphicsContext, _ p: Precip, w: Double, h: Double, t: Double, area: Double) {
        let count = Int(p.density * area)
        var tails = [Path(), Path(), Path()]
        var heads = [Path(), Path(), Path()]
        let pad = p.length.upperBound * abs(p.slant) + abs(p.slant) * h + 30
        for i in 0..<count {
            let s = i * 7 + p.seed * 7919
            let z = skyHash(s, 1)
            let bucket = z < 0.5 ? 0 : (z < 0.85 ? 1 : 2)
            let speed = lerp(p.speed, z * 0.7 + skyHash(s, 2) * 0.3)
            let len = lerp(p.length, z * 0.6 + skyHash(s, 5) * 0.4)
            let travel = h + len + 20
            let y = positiveMod(skyHash(s, 3) * travel + t * speed, travel) - len - 10
            let x = positiveMod(skyHash(s, 4) * (w + pad) + p.slant * y, w + pad) - pad / 2
            let top = CGPoint(x: x - p.slant * len, y: y)
            let bottom = CGPoint(x: x, y: y + len)
            let mid = CGPoint(x: top.x + (bottom.x - top.x) * 0.55, y: top.y + (bottom.y - top.y) * 0.55)
            tails[bucket].move(to: top)
            tails[bucket].addLine(to: mid)
            heads[bucket].move(to: mid)
            heads[bucket].addLine(to: bottom)
        }
        let widths = [0.15, 0.55, 1.0].map { lerp(p.size, $0) }
        let tailOpacity = [0.10, 0.16, 0.24]
        let headOpacity = [0.22, 0.34, 0.50]
        for b in 0..<3 {
            let style = StrokeStyle(lineWidth: widths[b], lineCap: .round)
            ctx.stroke(tails[b], with: .color(.white.opacity(tailOpacity[b] * p.opacity)), style: style)
            ctx.stroke(heads[b], with: .color(.white.opacity(headOpacity[b] * p.opacity)), style: style)
        }
    }

    private static func drawFlakes(_ ctx: inout GraphicsContext, _ p: Precip, w: Double, h: Double, t: Double, area: Double) {
        let count = Int(p.density * area)
        var far = Path(), mid = Path(), nearGlow = Path(), nearCore = Path()
        let pad = 40 + abs(p.slant) * h
        for i in 0..<count {
            let s = i * 7 + p.seed * 7919
            let z = skyHash(s, 1)
            let r = lerp(p.size, pow(z, 1.6))
            let speed = lerp(p.speed, z * 0.75 + skyHash(s, 2) * 0.25)
            let travel = h + 2 * r + 20
            let y = positiveMod(skyHash(s, 3) * travel + t * speed, travel) - r - 10
            let sway = sin(t * (0.5 + skyHash(s, 5) * 0.9) + skyHash(s, 6) * 6.283) * p.sway * (0.4 + z)
            let x = positiveMod(skyHash(s, 4) * (w + pad) + p.slant * y + sway, w + pad) - pad / 2
            if z < 0.55 {
                far.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            } else if z < 0.9 {
                mid.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            } else {
                let g = r * 1.6
                nearGlow.addEllipse(in: CGRect(x: x - g, y: y - g, width: g * 2, height: g * 2))
                nearCore.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
        }
        ctx.fill(far, with: .color(.white.opacity(0.45 * p.opacity)))
        ctx.fill(mid, with: .color(.white.opacity(0.72 * p.opacity)))
        ctx.fill(nearGlow, with: .color(.white.opacity(0.2 * p.opacity)))
        ctx.fill(nearCore, with: .color(.white.opacity(0.5 * p.opacity)))
    }
}

// MARK: - Helpers

@inline(__always)
private func skyHash(_ i: Int, _ salt: Int) -> Double {
    var z = UInt64(bitPattern: Int64(i)) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(bitPattern: Int64(salt)) &* 0xD1B5_4A32_D192_ED03
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    z ^= z >> 31
    return Double(z >> 11) / Double(1 << 53)
}

@inline(__always)
private func positiveMod(_ a: Double, _ m: Double) -> Double {
    let r = a.truncatingRemainder(dividingBy: m)
    return r < 0 ? r + m : r
}

@inline(__always)
private func lerp(_ range: ClosedRange<Double>, _ t: Double) -> Double {
    range.lowerBound + (range.upperBound - range.lowerBound) * t
}

private struct SkyRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}

private extension String {
    /// A hash that stays the same between launches (unlike `hashValue`).
    var hashValueStable: UInt64 {
        utf8.reduce(1_469_598_103_934_665_603) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}

// MARK: - Cloud sprites

/// Soft volumetric cloud images, rendered once from fractal noise and drawn as drifting sprites.
final class CloudSpriteAtlas: @unchecked Sendable {
    static let shared = CloudSpriteAtlas()

    private let cumulus: [CGImage]
    private let stratus: [CGImage]
    private let cirrus: [CGImage]
    private let fog: [CGImage]

    fileprivate static func variantCount(_ kind: SpriteKind) -> Int {
        switch kind {
        case .cumulus: 3
        case .stratus: 3
        case .cirrus: 2
        case .fog: 2
        }
    }

    fileprivate func image(_ kind: SpriteKind, _ variant: Int) -> CGImage {
        let list: [CGImage]
        switch kind {
        case .cumulus: list = cumulus
        case .stratus: list = stratus
        case .cirrus: list = cirrus
        case .fog: list = fog
        }
        return list[variant % list.count]
    }

    private init() {
        cumulus = (0..<3).map { Self.makeCumulus(seed: UInt32(101 + $0 * 17)) }
        stratus = (0..<3).map { Self.makeStratus(seed: UInt32(301 + $0 * 23)) }
        cirrus = (0..<2).map { Self.makeCirrus(seed: UInt32(501 + $0 * 29)) }
        fog = (0..<2).map { Self.makeFog(seed: UInt32(701 + $0 * 31)) }
    }

    private static func makeCumulus(seed: UInt32) -> CGImage {
        let width = 448, height = 292
        let aspect = Float(width) / Float(height)
        var rng = SkyRandom(seed: UInt64(seed) * 7_919)
        // Billows: bigger and higher towards the middle, sitting on a broad flat base.
        var blobs: [(x: Float, y: Float, rx: Float, ry: Float, w: Float)] = [(0.5, 0.66, 0.36, 0.13 * aspect, 1.0)]
        let count = 7 + Int(rng.next() * 3)
        for _ in 0..<count {
            let x = Float(0.2 + rng.next() * 0.6)
            let centrality = 1 - abs(x - 0.5) * 2
            let rx = Float(0.09 + rng.next() * 0.07) * (0.75 + centrality * 0.5)
            let y = 0.62 - centrality * Float(0.12 + rng.next() * 0.14)
            blobs.append((x, y, rx, rx * aspect * Float(0.85 + rng.next() * 0.25), Float(0.8 + rng.next() * 0.3)))
        }
        func density(_ u: Float, _ v: Float) -> (Float, Float) {
            var m: Float = 0
            for b in blobs {
                let dx = (u - b.x) / b.rx, dy = (v - b.y) / b.ry
                m += b.w * expf(-(dx * dx + dy * dy) * 1.6)
            }
            m = min(m, 1.5)
            let n = fbm(u * aspect * 4.2, v * 4.2, seed: seed)
            var d = m + (n - 0.5) * 0.9 - 0.42
            d *= smooth(0.86, 0.68, v) * smooth(0, 0.08, u) * smooth(1, 0.92, u) * smooth(0, 0.05, v)
            return (d, n)
        }
        return makeImage(width: width, height: height) { u, v in
            let (d, _) = density(u, v)
            guard d > 0 else { return (0, 1) }
            // Wide, wispy fringe instead of a hard outline.
            let alpha = smooth(0, 0.5, d)
            let interior = smooth(0.05, 0.9, d)
            let (above, _) = density(u, v - 0.07)
            let topLight = max(-0.25, min(0.25, (d - above) * 1.4))
            let broad = fbm(u * aspect * 1.6, v * 1.6, seed: seed &+ 41, octaves: 3)
            // Sunlit tops, soft blue-grey bellies.
            var shade = 1.0 - 0.34 * smooth(0.30, 0.92, v) * sqrtf(interior)
            shade += (broad - 0.5) * 0.10 + topLight * 0.22 + (1 - interior) * 0.05
            return (alpha, max(0.55, min(1, shade)))
        }
    }

    private static func makeStratus(seed: UInt32) -> CGImage {
        let width = 448, height = 186
        let aspect = Float(width) / Float(height)
        return makeImage(width: width, height: height) { u, v in
            let n = fbm(u * aspect * 1.8, v * 4.2, seed: seed)
            let band = expf(-powf((v - 0.5) / 0.24, 2)) * edge(u, 0.18)
            let d = band * (0.55 + (n - 0.5) * 1.5) - 0.2
            let alpha = smooth(0, 0.5, d) * 0.95
            let shade = 0.94 - 0.24 * v + (n - 0.5) * 0.25
            return (alpha, max(0.5, min(1, shade)))
        }
    }

    private static func makeCirrus(seed: UInt32) -> CGImage {
        let width = 448, height = 150
        let aspect = Float(width) / Float(height)
        return makeImage(width: width, height: height) { u, v in
            let warp = fbm(u * 2.5, v * 2.5, seed: seed &+ 7)
            let n = fbm(u * aspect * 1.2 + warp * 1.3, v * 7 + warp * 2.2, seed: seed)
            let band = expf(-powf((v - 0.5) / 0.3, 2)) * edge(u, 0.2)
            return (smooth(0.52, 0.9, n) * band * 0.9, 1)
        }
    }

    private static func makeFog(seed: UInt32) -> CGImage {
        let width = 320, height = 160
        let aspect = Float(width) / Float(height)
        return makeImage(width: width, height: height) { u, v in
            let n = fbm(u * aspect * 1.5, v * 2.8, seed: seed, octaves: 4)
            let band = expf(-powf((v - 0.5) / 0.3, 2)) * edge(u, 0.25)
            return (band * smooth(0.2, 0.8, n) * 0.9, 0.97)
        }
    }

    /// Renders a white, shaded sprite; the shader returns (alpha, brightness).
    private static func makeImage(width: Int, height: Int, _ shader: (Float, Float) -> (Float, Float)) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let v = (Float(y) + 0.5) / Float(height)
            for x in 0..<width {
                let u = (Float(x) + 0.5) / Float(width)
                let (a, s) = shader(u, v)
                let alpha = max(0, min(1, a))
                guard alpha > 0.002 else { continue }
                // Shadows lean slightly blue, like the Weather app's clouds.
                let r = (s * 0.965 + 0.02) * alpha
                let g = (s * 0.975 + 0.018) * alpha
                let b = min(1, s * 0.99 + 0.03) * alpha
                let i = (y * width + x) * 4
                pixels[i] = UInt8(r * 255)
                pixels[i + 1] = UInt8(g * 255)
                pixels[i + 2] = UInt8(b * 255)
                pixels[i + 3] = UInt8(alpha * 255)
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )!
    }
}

// MARK: - Noise

@inline(__always)
private func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = max(0, min(1, (x - e0) / (e1 - e0)))
    return t * t * (3 - 2 * t)
}

@inline(__always)
private func edge(_ u: Float, _ f: Float) -> Float {
    smooth(0, f, u) * smooth(0, f, 1 - u)
}

@inline(__always)
private func lattice(_ x: Int32, _ y: Int32, _ seed: UInt32) -> Float {
    var h = UInt32(bitPattern: x) &* 374_761_393 &+ UInt32(bitPattern: y) &* 668_265_263 &+ seed &* 2_246_822_519
    h = (h ^ (h >> 13)) &* 1_274_126_177
    h ^= h >> 16
    return Float(h & 0xFFFFFF) / Float(0xFFFFFF)
}

private func valueNoise(_ x: Float, _ y: Float, _ seed: UInt32) -> Float {
    let fx = floorf(x), fy = floorf(y)
    let xi = Int32(fx), yi = Int32(fy)
    let tx = x - fx, ty = y - fy
    let sx = tx * tx * (3 - 2 * tx), sy = ty * ty * (3 - 2 * ty)
    let a = lattice(xi, yi, seed), b = lattice(xi + 1, yi, seed)
    let c = lattice(xi, yi + 1, seed), d = lattice(xi + 1, yi + 1, seed)
    return (a + (b - a) * sx) + ((c + (d - c) * sx) - (a + (b - a) * sx)) * sy
}

/// Fractal noise stretched to roughly fill 0…1.
private func fbm(_ x: Float, _ y: Float, seed: UInt32, octaves: Int = 5) -> Float {
    var sum: Float = 0, amp: Float = 0.5, freq: Float = 1, norm: Float = 0
    for o in 0..<octaves {
        sum += amp * valueNoise(x * freq + Float(o) * 17.3, y * freq - Float(o) * 9.1, seed &+ UInt32(o) &* 1013)
        norm += amp
        amp *= 0.5
        freq *= 2.03
    }
    return max(0, min(1, (sum / norm - 0.5) * 2.1 + 0.5))
}
