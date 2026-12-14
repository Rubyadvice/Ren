import Foundation
import simd

/// Low-precision sun and moon positions (Astronomical Almanac / Meeus short series):
/// accurate to a fraction of a degree, which is far finer than a sky backdrop can show.
enum SkyCelestial {
    struct Horizontal: Sendable {
        /// Radians above the horizon.
        var elevation: Double
        /// Radians clockwise from north.
        var azimuth: Double
    }

    struct Moon: Sendable {
        var position: Horizontal
        /// Lit fraction of the disc, 0…1.
        var illumination: Double
        var waxing: Bool
    }

    /// Where the sun, moon and stars are, and what to call the light.
    struct Snapshot: Sendable {
        var sun: Horizontal
        var moon: Moon
        /// Local sidereal time, radians: rotates the star field.
        var siderealAngle: Double
        var latitude: Double
        var morning: Bool

        var phase: String {
            let e = sun.elevation * 180 / .pi
            switch e {
            case ..<(-18): return "Night"
            case ..<(-6): return "Twilight"
            case ..<0: return morning ? "Dawn" : "Dusk"
            case ..<8: return "Golden Hour"
            default: return "Day"
            }
        }
    }

    static func snapshot(at date: Date, latitude: Double, longitude: Double) -> Snapshot {
        let d = date.timeIntervalSince1970 / 86400 + 2_440_587.5 - 2_451_545.0
        let rad = Double.pi / 180
        let lat = latitude * rad
        let obliquity = (23.439 - 0.000_000_4 * d) * rad
        let lst = normalize((280.460_618_37 + 360.985_647_366_29 * d + longitude) * rad)

        // Sun
        let g = normalize((357.529 + 0.985_600_28 * d) * rad)
        let q = (280.459 + 0.985_647_36 * d) * rad
        let sunLon = normalize(q + (1.915 * sin(g) + 0.020 * sin(2 * g)) * rad)
        let sunRA = atan2(cos(obliquity) * sin(sunLon), cos(sunLon))
        let sunDec = asin(sin(obliquity) * sin(sunLon))
        let sun = horizontal(ra: sunRA, dec: sunDec, lst: lst, lat: lat)

        // Moon (main periodic terms)
        let L = (218.316 + 13.176_396 * d) * rad
        let M = (134.963 + 13.064_993 * d) * rad
        let F = (93.272 + 13.229_350 * d) * rad
        let D = (297.850 + 12.190_749 * d) * rad
        let moonLon = normalize(L + (6.289 * sin(M) + 1.274 * sin(2 * D - M) + 0.658 * sin(2 * D)) * rad)
        let moonLat = 5.128 * sin(F) * rad
        let moonRA = atan2(sin(moonLon) * cos(obliquity) - tan(moonLat) * sin(obliquity), cos(moonLon))
        let moonDec = asin(sin(moonLat) * cos(obliquity) + cos(moonLat) * sin(obliquity) * sin(moonLon))
        let elongation = acos(max(-1, min(1, cos(moonLat) * cos(moonLon - sunLon))))
        let moon = Moon(
            position: horizontal(ra: moonRA, dec: moonDec, lst: lst, lat: lat),
            illumination: (1 - cos(elongation)) / 2,
            waxing: normalize(moonLon - sunLon) < .pi
        )
        // The sun is east (azimuth < 180°) in the morning.
        return Snapshot(sun: sun, moon: moon, siderealAngle: lst, latitude: lat, morning: sun.azimuth < .pi)
    }

    private static func horizontal(ra: Double, dec: Double, lst: Double, lat: Double) -> Horizontal {
        let ha = lst - ra
        let elevation = asin(sin(lat) * sin(dec) + cos(lat) * cos(dec) * cos(ha))
        let azimuth = atan2(-sin(ha), tan(dec) * cos(lat) - sin(lat) * cos(ha))
        return Horizontal(elevation: elevation, azimuth: normalize(azimuth))
    }

    private static func normalize(_ a: Double) -> Double {
        let r = a.truncatingRemainder(dividingBy: 2 * .pi)
        return r < 0 ? r + 2 * .pi : r
    }

    /// A direction in the engine's frame: x right, y up, z toward where the viewer faces.
    static func engineDirection(_ p: Horizontal, viewAzimuth: Double) -> SIMD3<Float> {
        let rel = p.azimuth - viewAzimuth
        return SIMD3(Float(sin(rel) * cos(p.elevation)), Float(sin(p.elevation)), Float(cos(rel) * cos(p.elevation)))
    }

    /// Rotation from the engine frame to the celestial (star) frame, so stars wheel about the pole.
    static func starRotation(viewAzimuth: Double, latitude: Double, siderealAngle: Double) -> simd_float3x3 {
        // Engine → east/north/up.
        let c = cos(viewAzimuth), s = sin(viewAzimuth)
        let toENU = simd_double3x3(rows: [
            SIMD3(c, 0, s),
            SIMD3(-s, 0, c),
            SIMD3(0, 1, 0),
        ])
        // East/north/up → equatorial (x: meridian on the equator, y: east, z: pole).
        let sl = sin(latitude), cl = cos(latitude)
        let toEquatorial = simd_double3x3(rows: [
            SIMD3(0, -sl, cl),
            SIMD3(1, 0, 0),
            SIMD3(0, cl, sl),
        ])
        // Turn with sidereal time.
        let cs = cos(siderealAngle), ss = sin(siderealAngle)
        let spin = simd_double3x3(rows: [
            SIMD3(cs, -ss, 0),
            SIMD3(ss, cs, 0),
            SIMD3(0, 0, 1),
        ])
        let m = spin * toEquatorial * toENU
        return simd_float3x3(
            SIMD3(Float(m.columns.0.x), Float(m.columns.0.y), Float(m.columns.0.z)),
            SIMD3(Float(m.columns.1.x), Float(m.columns.1.y), Float(m.columns.1.z)),
            SIMD3(Float(m.columns.2.x), Float(m.columns.2.y), Float(m.columns.2.z))
        )
    }
}
