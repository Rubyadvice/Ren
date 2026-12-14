// Metal source for the sky engine, compiled at launch with `MTLDevice.makeLibrary(source:)`
// so the plain `swiftc` build needs no Metal toolchain.
//
// Pipeline per frame:
//   1. transmittanceLUT  256×64   Bruneton/Hillaire transmittance to the top of the atmosphere
//   2. multiScatterLUT    32×32   Hillaire 2020 multiple-scattering term (Ψ)
//   3. skyViewLUT        192×108  in-scattered radiance for every view direction (sun + moon)
//   4. cloudFragment     ¼–½ res  volumetric cloud raymarch + crepuscular rays, temporally accumulated
//   5. compositeFragment full res sky, sun, moon, stars, rainbow, clouds, aerial perspective, flashes
//   6. precipVertex/Fragment       instanced, stateless GPU particles (rain, snow, ice, dust)
//   7. boltVertex/Fragment         branching lightning bolts
//   8. postFragment               lens droplets, frost, exposure, Purkinje shift, ACES, sRGB, dither
// Baked once: bakeBaseNoise (128³ Perlin–Worley), bakeDetailNoise (32³ Worley), bakeWeatherMap (256²).
// Units: kilometres and "sun units" of irradiance; the post pass applies auto exposure.

enum SkyShaderSource {
    static let code = #"""
#include <metal_stdlib>
using namespace metal;

struct SkyUniforms {
    float4 viewport;     // drawable w, h, cloud buffer w, h
    float4 time;         // seconds, frame, dt, exposure
    float4 camera;       // tan(half fov x), tan(half fov y), pitch, camera height km
    float4 sunDir;       // xyz, sun irradiance
    float4 moonDir;      // xyz, moon irradiance
    float4 night;        // moon lit fraction, waxing ±1, star visibility, scotopic amount
    float4 atmo;         // mie density, mie scale height km, mie absorption, mie g
    float4 fog;          // fog extinction 1/km, fog height km, smoke, unused
    float4 clouds0;      // coverage, type, base km, thickness km
    float4 clouds1;      // density, stretch, advection offset km, unused
    float4 clouds2;      // evolution, wind dir x, wind dir z, overcast shade
    float4 wind;         // wind x m/s, wind z m/s, speed, unused
    float4 precip0;      // rain, snow, ice, motes
    float4 precipLight;  // ambient light on particles (rgb), flash
    float4 lightning0;   // strike position xyz (planet centred km), intensity
    float4 lightning1;   // strike ndc x, y, unused, unused
    float4 effects;      // god rays, rainbow, lens droplets, frost
    float4 tier;         // cloud steps, light steps, god-ray steps, temporal blend
    float4 star0;        // engine → celestial rotation rows
    float4 star1;
    float4 star2;
    float4 windDisp;     // accumulated wind displacement x, z (m), unused, unused
    float4 mainLight;    // dir of the light that lights clouds (sun or moon), irradiance
    float4 cloudJitter;  // sub-pixel jitter x, y (cloud px), resolved cloud buffer w, h
};

struct PrecipLayer {
    float4 a;            // kind (0 rain, 1 snow, 2 ice, 3 motes), count, size m, terminal velocity m/s
    float4 b;            // shutter s, brightness, flutter m, max depth m
    float4 c;            // alpha, seed, near-bokeh, unused
    float4 d;            // fall distance m (CPU-integrated, wrapped at kWrap), unused ×3
};

// Particle motion is integrated on the CPU and wrapped at this period (m). Each particle adds its
// own phase before wrapping, so the wrap never moves every particle in the same frame, and the
// values stay small enough for float precision.
constant float kWrap = 2048.0;

struct BoltSegment {
    float4 a;            // ndc x0, y0, x1, y1
    float4 b;            // width px, intensity, unused, unused
};

constant float PI = 3.14159265;
constant float Rg = 6360.0;
constant float Rt = 6460.0;
constant float3 kRayleigh = float3(5.802e-3, 13.558e-3, 33.1e-3);
constant float kRayleighH = 8.0;
constant float kMieScat = 3.996e-3;
constant float kMieAbs = 0.444e-3;
constant float3 kOzone = float3(0.650e-3, 1.881e-3, 0.085e-3);
constant float3 kGroundAlbedo = float3(0.3);
constant float3 kSmoke = float3(0.55, 1.0, 1.8);
constant float3 kLuma = float3(0.2126, 0.7152, 0.0722);

// ───────────────────────── helpers

float remap(float v, float l0, float h0, float l1, float h1) {
    return l1 + (v - l0) * (h1 - l1) / (h0 - l0);
}

float hash11(float p) {
    p = fract(p * 0.1031);
    p *= p + 33.33;
    p *= p + p;
    return fract(p);
}

float3 hash33(float3 p) {
    p = fract(p * float3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.xxy + p.yxx) * p.zyx);
}

float3 hash32(float2 p) {
    float3 q = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yxz + 33.33);
    return fract((q.xxy + q.yzz) * q.zyx);
}

// Interleaved gradient noise: a cheap blue-noise-like dither that changes every frame.
float ign(float2 px, float frame) {
    px += 5.588238 * fmod(frame, 64.0);
    return fract(52.9829189 * fract(0.06711056 * px.x + 0.00583715 * px.y));
}

float hgPhase(float c, float g) {
    float g2 = g * g;
    return (1.0 - g2) / (4.0 * PI * pow(max(1.0 + g2 - 2.0 * g * c, 1e-4), 1.5));
}

float rayleighPhase(float c) {
    return 3.0 / (16.0 * PI) * (1.0 + c * c);
}

// Nearest positive hit of a ray with a planet-centred sphere, or -1.
float raySphere(float3 o, float3 d, float R) {
    float b = dot(o, d);
    float c = dot(o, o) - R * R;
    float disc = b * b - c;
    if (disc < 0.0) return -1.0;
    float s = sqrt(disc);
    float t0 = -b - s;
    float t1 = -b + s;
    if (t0 > 0.0) return t0;
    if (t1 > 0.0) return t1;
    return -1.0;
}

float3 viewDir(float2 uv, constant SkyUniforms& u) {
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    float3 c = normalize(float3(ndc.x * u.camera.x, ndc.y * u.camera.y, 1.0));
    float cp = cos(u.camera.z), sp = sin(u.camera.z);
    return float3(c.x, c.y * cp + c.z * sp, -c.y * sp + c.z * cp);
}

// ───────────────────────── participating media

struct Medium {
    float3 scatR;
    float scatM;
    float3 ext;
};

Medium medium(float h, constant SkyUniforms& u) {
    h = max(h, 0.0);
    float rd = exp(-h / kRayleighH);
    float md = exp(-h / max(u.atmo.y, 0.1)) * u.atmo.x;
    float fd = u.fog.x * exp(-h / max(u.fog.y, 0.01));
    float oz = max(0.0, 1.0 - abs(h - 25.0) / 15.0);
    Medium m;
    m.scatR = kRayleigh * rd;
    m.scatM = kMieScat * md + fd;
    // Soot is grey; smoke absorbs blue much more than red, which turns the sun amber.
    float3 absorb = float3(kMieAbs * md * (1.0 + u.atmo.z * 4.0)) + kMieScat * md * u.fog.z * kSmoke * 2.0;
    m.ext = m.scatR + m.scatM + absorb + kOzone * oz;
    return m;
}

float3 transmittanceAt(texture2d<float> lut, sampler s, float r, float cosZ) {
    float H = sqrt(Rt * Rt - Rg * Rg);
    float rho = sqrt(max(r * r - Rg * Rg, 0.0));
    float disc = r * r * (cosZ * cosZ - 1.0) + Rt * Rt;
    float d = max(0.0, -r * cosZ + sqrt(max(disc, 0.0)));
    float dMin = Rt - r;
    float dMax = rho + H;
    float2 uv = float2((d - dMin) / max(dMax - dMin, 1e-4), rho / H);
    return lut.sample(s, uv).rgb;
}

float3 multiScatterAt(texture2d<float> lut, sampler s, float r, float cosSun) {
    return lut.sample(s, float2(cosSun * 0.5 + 0.5, saturate((r - Rg) / (Rt - Rg)))).rgb;
}

float earthShadow(float3 p, float3 d) {
    return raySphere(p, d, Rg) > 0.0 ? 0.0 : 1.0;
}

// ───────────────────────── 1. transmittance LUT

kernel void transmittanceLUT(texture2d<float, access::write> out [[texture(0)]],
                             constant SkyUniforms& u [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float2 uv = (float2(gid) + 0.5) / float2(out.get_width(), out.get_height());
    float H = sqrt(Rt * Rt - Rg * Rg);
    float rho = H * uv.y;
    float r = sqrt(rho * rho + Rg * Rg);
    float dMin = Rt - r;
    float dMax = rho + H;
    float d = dMin + uv.x * (dMax - dMin);
    float cosZ = d == 0.0 ? 1.0 : clamp((H * H - rho * rho - d * d) / (2.0 * r * d), -1.0, 1.0);
    float3 o = float3(0.0, r, 0.0);
    float3 dir = float3(sqrt(max(0.0, 1.0 - cosZ * cosZ)), cosZ, 0.0);
    float tMax = raySphere(o, dir, Rt);
    float3 od = 0.0;
    const int N = 48;
    float tPrev = 0.0;
    for (int i = 0; i < N; i++) {
        // Quadratic spacing keeps thin ground fog from being stepped over.
        float tNext = tMax * pow(float(i + 1) / N, 2.0);
        float t = 0.5 * (tPrev + tNext);
        od += medium(length(o + dir * t) - Rg, u).ext * (tNext - tPrev);
        tPrev = tNext;
    }
    out.write(float4(exp(-od), 1.0), gid);
}

// ───────────────────────── 2. multiple scattering LUT (Hillaire 2020, §5.5)

kernel void multiScatterLUT(texture2d<float, access::write> out [[texture(0)]],
                            texture2d<float> transLUT [[texture(1)]],
                            constant SkyUniforms& u [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(gid) + 0.5) / float2(out.get_width(), out.get_height());
    float cosS = uv.x * 2.0 - 1.0;
    float r = mix(Rg + 0.01, Rt - 0.01, uv.y);
    float3 pos = float3(0.0, r, 0.0);
    float3 sunD = float3(sqrt(max(0.0, 1.0 - cosS * cosS)), cosS, 0.0);
    float3 L2 = 0.0;
    float3 fms = 0.0;
    const int DIRS = 64;
    const int STEPS = 20;
    for (int i = 0; i < DIRS; i++) {
        float z = 1.0 - 2.0 * (float(i) + 0.5) / DIRS;
        float rr = sqrt(max(0.0, 1.0 - z * z));
        float phi = float(i) * 2.39996323;
        float3 dir = float3(rr * cos(phi), z, rr * sin(phi));
        float tG = raySphere(pos, dir, Rg);
        float tT = raySphere(pos, dir, Rt);
        float tMax = tG > 0.0 ? tG : tT;
        float3 T = 1.0, Lacc = 0.0, F = 0.0;
        float dt = tMax / STEPS;
        for (int k = 0; k < STEPS; k++) {
            float3 p = pos + dir * ((float(k) + 0.5) * dt);
            float h = length(p) - Rg;
            Medium m = medium(h, u);
            float3 sampleT = exp(-m.ext * dt);
            float3 up = normalize(p);
            float3 sunT = transmittanceAt(transLUT, s, length(p), dot(up, sunD)) * earthShadow(p, sunD);
            float3 scat = m.scatR + m.scatM;
            float3 S = scat * sunT / (4.0 * PI);
            Lacc += T * (S - S * sampleT) / m.ext;
            F += T * (scat - scat * sampleT) / m.ext;
            T *= sampleT;
        }
        if (tG > 0.0) {
            float3 gp = pos + dir * tG;
            float3 gn = normalize(gp);
            float c = saturate(dot(gn, sunD));
            Lacc += T * transmittanceAt(transLUT, s, Rg, dot(gn, sunD)) * c * kGroundAlbedo / PI;
        }
        L2 += Lacc;
        fms += F;
    }
    L2 /= DIRS;
    fms /= DIRS;
    out.write(float4(L2 / max(1.0 - fms, 1e-3), 1.0), gid);
}

// ───────────────────────── 3. sky-view LUT

float3 sampleSkyLUT(texture2d<float> lut, float3 dir) {
    constexpr sampler s(filter::linear, s_address::repeat, t_address::clamp_to_edge);
    float az = atan2(dir.x, dir.z);
    float el = asin(clamp(dir.y, -1.0, 1.0));
    float l = sign(el) * sqrt(abs(el) / (PI * 0.5));
    return lut.sample(s, float2(az / (2.0 * PI) + 0.5, 1.0 - (l + 1.0) * 0.5)).rgb;
}

kernel void skyViewLUT(texture2d<float, access::write> out [[texture(0)]],
                       texture2d<float> transLUT [[texture(1)]],
                       texture2d<float> msLUT [[texture(2)]],
                       constant SkyUniforms& u [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(gid) + 0.5) / float2(out.get_width(), out.get_height());
    float az = (uv.x - 0.5) * 2.0 * PI;
    float l = (1.0 - uv.y) * 2.0 - 1.0;
    float el = sign(l) * l * l * PI * 0.5;
    float3 dir = float3(sin(az) * cos(el), sin(el), cos(az) * cos(el));
    float3 ro = float3(0.0, Rg + u.camera.w, 0.0);
    float tG = raySphere(ro, dir, Rg);
    float tT = raySphere(ro, dir, Rt);
    bool ground = tG > 0.0;
    float tMax = ground ? tG : tT;

    float3 sd = u.sunDir.xyz, md = u.moonDir.xyz;
    float g = u.atmo.w;
    float cS = dot(dir, sd), cM = dot(dir, md);
    float phRS = rayleighPhase(cS), phMS = hgPhase(cS, g);
    float phRM = rayleighPhase(cM), phMM = hgPhase(cM, g);
    float cloudTop = u.clouds0.z + u.clouds0.w;
    float shade = u.clouds2.w;

    const int N = 40;
    float3 L = 0.0, T = 1.0;
    float tPrev = 0.0;
    for (int i = 0; i < N; i++) {
        float tNext = tMax * pow(float(i + 1) / N, 2.0);
        float dt = tNext - tPrev;
        float t = tPrev + dt * 0.5;
        tPrev = tNext;
        float3 p = ro + dir * t;
        float r = length(p);
        float3 up = p / r;
        float h = r - Rg;
        Medium m = medium(h, u);
        float3 sampleT = exp(-m.ext * dt);
        float3 scat = m.scatR + m.scatM;
        // Below an overcast deck, direct light is mostly blocked and returns as diffuse skylight.
        float cloudShade = h < cloudTop ? shade : 1.0;
        float3 S = 0.0;
        {
            float cz = dot(up, sd);
            float3 tr = transmittanceAt(transLUT, s, r, cz) * earthShadow(p, sd);
            float3 direct = tr * (m.scatR * phRS + m.scatM * phMS) + multiScatterAt(msLUT, s, r, cz) * scat;
            float3 fill = tr * saturate(cz) * (1.0 - cloudShade) * 0.25 / PI * scat;
            S += u.sunDir.w * (direct * cloudShade + fill);
        }
        {
            float cz = dot(up, md);
            float3 tr = transmittanceAt(transLUT, s, r, cz) * earthShadow(p, md);
            float3 direct = tr * (m.scatR * phRM + m.scatM * phMM) + multiScatterAt(msLUT, s, r, cz) * scat;
            float3 fill = tr * saturate(cz) * (1.0 - cloudShade) * 0.25 / PI * scat;
            S += u.moonDir.w * (direct * cloudShade + fill);
        }
        L += T * (S - S * sampleT) / m.ext;
        T *= sampleT;
    }
    if (ground) {
        float3 gn = normalize(ro + dir * tG);
        float cs = dot(gn, sd), cm = dot(gn, md);
        float3 E = u.sunDir.w * transmittanceAt(transLUT, s, Rg, cs) * saturate(cs)
                 + u.moonDir.w * transmittanceAt(transLUT, s, Rg, cm) * saturate(cm);
        E *= shade + (1.0 - shade) * 0.25;
        L += T * kGroundAlbedo / PI * E;
    }
    out.write(float4(L, 1.0), gid);
}

// ───────────────────────── noise bake (once)

float gradNoise(float3 p, float period) {
    float3 i = floor(p);
    float3 f = fract(p);
    float3 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float n[8];
    for (int k = 0; k < 8; k++) {
        float3 c = float3(k & 1, (k >> 1) & 1, (k >> 2) & 1);
        float3 cell = fmod(i + c + period, period);
        float3 gv = normalize(hash33(cell * 1.731 + 0.17) * 2.0 - 1.0 + 1e-4);
        n[k] = dot(gv, f - c);
    }
    float x00 = mix(n[0], n[1], w.x), x10 = mix(n[2], n[3], w.x);
    float x01 = mix(n[4], n[5], w.x), x11 = mix(n[6], n[7], w.x);
    return mix(mix(x00, x10, w.y), mix(x01, x11, w.y), w.z);
}

float worley(float3 p, float period) {
    float3 i = floor(p);
    float3 f = fract(p);
    float md = 1.0;
    for (int z = -1; z <= 1; z++)
    for (int y = -1; y <= 1; y++)
    for (int x = -1; x <= 1; x++) {
        float3 c = float3(x, y, z);
        float3 cell = fmod(i + c + period, period);
        float3 d = c + hash33(cell * 3.19 + 1.7) - f;
        md = min(md, dot(d, d));
    }
    return 1.0 - sqrt(md);
}

float worleyFbm(float3 p, float f) {
    return worley(p * f, f) * 0.625 + worley(p * f * 2.0, f * 2.0) * 0.25 + worley(p * f * 4.0, f * 4.0) * 0.125;
}

float perlinFbm(float3 p, float f, int octaves) {
    float sum = 0.0, amp = 1.0, norm = 0.0;
    for (int o = 0; o < octaves; o++) {
        sum += amp * gradNoise(p * f, f);
        norm += amp;
        amp *= 0.5;
        f *= 2.0;
    }
    return saturate(sum / norm * 0.9 + 0.5);
}

kernel void bakeBaseNoise(texture3d<float, access::write> out [[texture(0)]],
                          uint3 gid [[thread_position_in_grid]]) {
    float size = float(out.get_width());
    if (any(float3(gid) >= size)) return;
    float3 p = (float3(gid) + 0.5) / size;
    float perlin = perlinFbm(p, 4.0, 4);
    float w4 = worleyFbm(p, 4.0);
    float w8 = worleyFbm(p, 8.0);
    float w16 = worleyFbm(p, 16.0);
    // Perlin–Worley: billowy Perlin, carved by inverted Worley cells (Nubis / Schneider 2015).
    float perlinWorley = remap(perlin, 0.0, 1.0, w4, 1.0);
    out.write(float4(saturate(perlinWorley), w4, w8, w16), gid);
}

kernel void bakeDetailNoise(texture3d<float, access::write> out [[texture(0)]],
                            uint3 gid [[thread_position_in_grid]]) {
    float size = float(out.get_width());
    if (any(float3(gid) >= size)) return;
    float3 p = (float3(gid) + 0.5) / size;
    out.write(float4(worleyFbm(p, 2.0), worleyFbm(p, 4.0), worleyFbm(p, 8.0), 1.0), gid);
}

kernel void bakeWeatherMap(texture2d<float, access::write> out [[texture(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    float size = float(out.get_width());
    if (any(float2(gid) >= size)) return;
    float3 p = float3((float2(gid) + 0.5) / size, 0.5);
    float cover = perlinFbm(p, 4.0, 5);
    float clumps = worley(p * 6.0, 6.0);
    out.write(float4(cover, clumps, 0.0, 1.0), gid);
}

// ───────────────────────── 4. volumetric clouds

struct FSIn {
    float4 position [[position]];
    float2 uv;
};

vertex FSIn fullscreenVertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    FSIn o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

float heightGradient(float h, float type) {
    float st = smoothstep(0.0, 0.12, h) * (1.0 - smoothstep(0.25, 0.5, h));
    float cu = smoothstep(0.0, 0.12, h) * (1.0 - smoothstep(0.45, 0.9, h));
    float cb = smoothstep(0.0, 0.06, h) * (1.0 - smoothstep(0.75, 1.0, h));
    return type < 0.5 ? mix(st, cu, type * 2.0) : mix(cu, cb, type * 2.0 - 1.0);
}

float cloudDensity(float3 p, float hN, constant SkyUniforms& u,
                   texture3d<float> baseT, texture3d<float> detailT, texture2d<float> weatherT,
                   sampler s, bool full) {
    if (hN < 0.0 || hN > 1.0) return 0.0;
    float2 wd = u.clouds2.yz;
    float2 xz = p.xz;
    // Advect along the wind, and stretch along it for sheared, streaky clouds.
    float along = dot(xz, wd) - u.clouds1.z;
    float across = dot(xz, float2(-wd.y, wd.x));
    float2 q = float2(along / (1.0 + u.clouds1.y), across);
    float4 wm = weatherT.sample(s, q / 12.0 + 0.37);
    float cov = u.clouds0.x;
    float local = saturate(cov + (wm.r - 0.5) * 1.1 * (1.0 - cov * cov) + (wm.g - 0.5) * cov * (1.0 - cov));
    if (local <= 0.001) return 0.0;
    float evo = u.clouds2.x;
    float3 bp = float3(q.x, hN * u.clouds0.w, q.y) / 3.2 + float3(0.0, evo * 0.004, evo * 0.006);
    float4 n = baseT.sample(s, bp);
    float wfbm = n.g * 0.625 + n.b * 0.25 + n.a * 0.125;
    float base = remap(n.r, wfbm - 1.0, 1.0, 0.0, 1.0);
    base *= heightGradient(hN, u.clouds0.y);
    base = remap(base, 1.0 - local, 1.0, 0.0, 1.0) * local;
    if (base <= 0.0) return 0.0;
    if (!full) return base;
    float3 dp = bp * 6.0 + float3(evo * 0.02, -evo * 0.015, 0.0);
    float3 dn = detailT.sample(s, dp).rgb;
    float dfbm = dn.r * 0.625 + dn.g * 0.25 + dn.b * 0.125;
    // Wispy at the base, billowy at the top.
    float erosion = mix(dfbm, 1.0 - dfbm, saturate(hN * 6.0));
    return max(0.0, remap(base, erosion * 0.42, 1.0, 0.0, 1.0));
}

float meanOf(float3 v) { return (v.x + v.y + v.z) / 3.0; }

struct CloudOut {
    float4 light [[color(0)]];  // in-scattered light, transmittance
    float4 aux [[color(1)]];    // crepuscular rays (signed rgb), air transmittance to the clouds
};

fragment CloudOut cloudFragment(FSIn in [[stage_in]],
                                constant SkyUniforms& u [[buffer(0)]],
                                texture3d<float> baseT [[texture(0)]],
                                texture3d<float> detailT [[texture(1)]],
                                texture2d<float> weatherT [[texture(2)]],
                                texture2d<float> transLUT [[texture(3)]],
                                texture2d<float> skyLUT [[texture(4)]]) {
    constexpr sampler rep(filter::linear, address::repeat);
    constexpr sampler cs(filter::linear, address::clamp_to_edge);
    // Each frame samples a slightly different point inside its pixel (Halton jitter); the
    // resolve pass gathers those into a buffer with more detail than any single frame.
    float2 uv = (in.position.xy + u.cloudJitter.xy) / u.viewport.zw;
    float3 dir = viewDir(uv, u);
    float3 ro = float3(0.0, Rg + u.camera.w, 0.0);
    float jitter = ign(in.position.xy, u.time.y);
    float4 light = float4(0.0, 0.0, 0.0, 1.0);
    float4 aux = float4(0.0, 0.0, 0.0, 1.0);

    float3 L = u.mainLight.xyz;
    float base = u.clouds0.z, thick = u.clouds0.w;
    float rBot = Rg + base, rTop = rBot + thick;
    float tGround = raySphere(ro, dir, Rg);
    bool hitsGround = tGround > 0.0;
    float tStart = raySphere(ro, dir, rBot);
    float tEnd = raySphere(ro, dir, rTop);
    float sigmaScale = 32.0 * u.clouds1.x;
    float cosT = dot(dir, L);

    // Light reaching the layer, reddened by the atmosphere; clouds stay lit a little after sunset.
    float3 lightAtClouds = u.mainLight.w * transmittanceAt(transLUT, cs, rBot + thick * 0.5, L.y)
                         * smoothstep(-0.07, 0.01, L.y);
    float3 skyTop = sampleSkyLUT(skyLUT, float3(0.0, 1.0, 0.0));
    float3 skyHorizon = sampleSkyLUT(skyLUT, normalize(float3(L.x, 0.15, L.z) + float3(0.0, 0.001, 0.0)));
    float3 ambTop = mix(skyTop, skyHorizon, 0.35);
    float3 ambBottom = kGroundAlbedo / PI * u.mainLight.w
                     * transmittanceAt(transLUT, cs, Rg, L.y) * saturate(L.y) * u.clouds2.w + ambTop * 0.1;
    float3 flashPos = u.lightning0.xyz;
    float flash = u.lightning0.w;

    if (!hitsGround && tEnd > 0.0 && tStart < 120.0 && u.clouds0.x > 0.005) {
        float t0 = max(tStart, 0.0);
        float t1 = min(tEnd, t0 + 25.0 + thick * 4.0);
        int N = int(u.tier.x);
        float dt = (t1 - t0) / float(N);
        float t = t0 + dt * jitter;
        float T = 1.0;
        float3 col = 0.0;
        float sumW = 0.0, sumD = 0.0;
        int lightSteps = int(u.tier.y);
        float lightStep = max(0.05, thick * 0.06);
        for (int i = 0; i < 128 && i < N * 2 && t < t1; i++) {
            float3 p = ro + dir * t;
            float hN = (length(p) - rBot) / thick;
            float coarse = cloudDensity(p, hN, u, baseT, detailT, weatherT, rep, false);
            if (coarse <= 0.0) {
                t += dt * 1.6;  // skip empty sky in bigger strides
                continue;
            }
            float dens = cloudDensity(p, hN, u, baseT, detailT, weatherT, rep, true);
            if (dens > 0.002) {
                float sigma = dens * sigmaScale;
                // Optical depth toward the light.
                float od = 0.0;
                float3 lp = p;
                for (int j = 0; j < lightSteps; j++) {
                    float st = lightStep * (1.0 + float(j) * 1.4);
                    lp += L * st;
                    float lh = (length(lp) - rBot) / thick;
                    od += cloudDensity(lp, lh, u, baseT, detailT, weatherT, rep, j < 2) * sigmaScale * st;
                }
                // Multiple-scattering octaves (Wrenninge 2013) with a dual-lobe HG phase:
                // the forward lobe gives silver linings, later octaves keep deep cloud from going muddy.
                float3 S = 0.0;
                float a = 1.0, b = 1.0, c = 1.0;
                for (int o = 0; o < 3; o++) {
                    float ph = mix(hgPhase(cosT, 0.8 * c), hgPhase(cosT, -0.25 * c), 0.3);
                    S += a * exp(-b * od) * ph;
                    a *= 0.65; b *= 0.3; c *= 0.5;
                }
                float powder = 1.0 - 0.55 * exp(-dens * 5.0);
                float3 amb = mix(ambBottom + ambTop * 0.35, ambTop, saturate(hN * 1.2)) * (0.7 + 0.3 * hN);
                float3 flashLight = 0.0;
                if (flash > 0.0) {
                    float dl = length(p - flashPos);
                    flashLight = float3(0.86, 0.88, 1.0) * flash * exp(-dl / 1.4) / (1.0 + dl * dl * 0.6);
                }
                float3 inS = (lightAtClouds * S * powder + amb + flashLight) * sigma;
                float Ts = exp(-sigma * dt);
                col += T * (inS - inS * Ts) / sigma;
                sumW += T * (1.0 - Ts);
                sumD += t * T * (1.0 - Ts);
                T *= Ts;
                if (T < 0.01) break;
            }
            t += dt;
        }
        float dist = sumW > 0.0 ? sumD / sumW : t0;
        // Distant clouds melt into the horizon haze.
        float fade = exp(-max(dist - 35.0, 0.0) / 45.0);
        T = mix(1.0, T, fade);
        col *= fade;
        light = float4(col, T);
        // Air between the viewer and the clouds.
        float od = 0.0;
        for (int k = 0; k < 6; k++) {
            float tk = dist * (float(k) + 0.5) / 6.0;
            od += meanOf(medium(length(ro + dir * tk) - Rg, u).ext) * dist / 6.0;
        }
        aux.a = exp(-od);
    }

    // Crepuscular rays: march the lower air and test each sample for cloud shadow.
    if (u.effects.x > 0.01 && L.y > 0.02 && u.clouds0.x > 0.02) {
        float tG = 14.0;
        if (hitsGround) tG = min(tG, tGround);
        else if (tStart > 0.0) tG = min(tG, tStart);
        int G = int(u.tier.z);
        float dg = tG / float(G);
        float tt = dg * jitter;
        float3 acc = 0.0;
        float Tv = 1.0;
        float3 sunLow = u.mainLight.w * transmittanceAt(transLUT, cs, Rg + 0.3, L.y);
        // A gentler phase than the haze itself, so shafts read as beams rather than a sun-sized bloom.
        float ph = hgPhase(cosT, min(u.atmo.w, 0.55));
        for (int k = 0; k < 24 && k < G; k++) {
            float3 p = ro + dir * tt;
            float h = length(p) - Rg;
            Medium m = medium(h, u);
            float sb = raySphere(p, L, rBot + thick * 0.3);
            float dC = sb > 0.0 ? cloudDensity(p + L * sb, 0.3, u, baseT, detailT, weatherT, rep, false) : 0.0;
            float shadow = exp(-dC * sigmaScale * thick * 0.35);
            // Additive only: lit air between cloud shadows glows. (Subtracting shadowed light
            // removed more than the sky held, leaving a dark, purple-fringed smudge.)
            acc += Tv * (m.scatM + kMieScat * 2.0) * ph * sunLow * shadow * dg;
            Tv *= exp(-meanOf(m.ext) * dg);
            tt += dg;
        }
        aux.rgb = acc * u.effects.x * 0.3;
    }

    CloudOut out;
    out.light = light;
    out.aux = aux;
    return out;
}

// Catmull-Rom (bicubic) sampling from five bilinear taps (Jimenez 2016; the four corner taps
// carry almost no weight and are dropped): sharper than bilinear when the cloud buffer is
// stretched to the screen, with no ringing to speak of.
float4 sampleCatmullRom(texture2d<float> t, sampler s, float2 uv) {
    float2 size = float2(t.get_width(), t.get_height());
    float2 pos = uv * size;
    float2 c1 = floor(pos - 0.5) + 0.5;
    float2 f = pos - c1;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    float2 w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2;
    float2 o12 = w2 / w12;
    float2 t0 = (c1 - 1.0) / size, t3 = (c1 + 2.0) / size, t12 = (c1 + o12) / size;
    float wc = w12.x * w12.y;
    float wt = w12.x * w0.y, wb = w12.x * w3.y, wl = w0.x * w12.y, wr = w3.x * w12.y;
    float4 r = t.sample(s, float2(t12.x, t0.y)) * wt
             + t.sample(s, float2(t0.x, t12.y)) * wl
             + t.sample(s, t12) * wc
             + t.sample(s, float2(t3.x, t12.y)) * wr
             + t.sample(s, float2(t12.x, t3.y)) * wb;
    return r / (wc + wt + wb + wl + wr);
}

// ───────────────────────── 4b. temporal super-resolution resolve
//
// Runs at the resolved size (finer than the raymarch). Each output pixel takes this frame's
// sample only in proportion to how close the jittered sample landed to it, so over a few
// frames every output pixel collects its own detail. History is clamped to the colour range
// of the current neighbourhood, so moving clouds don't trail.

fragment CloudOut cloudResolveFragment(FSIn in [[stage_in]],
                                       constant SkyUniforms& u [[buffer(0)]],
                                       texture2d<float> curLight [[texture(0)]],
                                       texture2d<float> curAux [[texture(1)]],
                                       texture2d<float> histLight [[texture(2)]],
                                       texture2d<float> histAux [[texture(3)]]) {
    constexpr sampler cs(filter::linear, address::clamp_to_edge);
    float2 uv = in.position.xy / u.cloudJitter.zw;
    float2 lowSize = u.viewport.zw;
    // Position in the raymarch grid, relative to this frame's jittered sample centres.
    float2 g = uv * lowSize - u.cloudJitter.xy;
    int2 k = clamp(int2(floor(g)), int2(0), int2(lowSize) - 1);
    float2 d = g - (float2(k) + 0.5);
    float w = exp(-dot(d, d) / (2.0 * 0.38 * 0.38));

    float4 cL = curLight.read(uint2(k));
    float4 cA = curAux.read(uint2(k));
    float4 mnL = cL, mxL = cL, mnA = cA, mxA = cA;
    for (int y = -1; y <= 1; y++)
    for (int x = -1; x <= 1; x++) {
        if (x == 0 && y == 0) continue;
        uint2 q = uint2(clamp(k + int2(x, y), int2(0), int2(lowSize) - 1));
        float4 l = curLight.read(q), a = curAux.read(q);
        mnL = min(mnL, l); mxL = max(mxL, l);
        mnA = min(mnA, a); mxA = max(mxA, a);
    }

    CloudOut out;
    float alpha = u.tier.w;
    if (alpha >= 0.999) {
        // No usable history: plain filtered upsample.
        float2 suv = (uv * lowSize - u.cloudJitter.xy) / lowSize;
        out.light = curLight.sample(cs, suv);
        out.aux = curAux.sample(cs, suv);
        return out;
    }
    float4 hL = clamp(histLight.sample(cs, uv), mnL, mxL);
    float4 hA = clamp(histAux.sample(cs, uv), mnA, mxA);
    float b = saturate(alpha * w * 1.6);
    out.light = mix(hL, cL, b);
    out.aux = mix(hA, cA, b);
    return out;
}

// ───────────────────────── 5. composite

float3 rainbowSpectrum(float x) {
    // x: 0 violet (inside of the bow) → 1 red (outside).
    float3 c = float3(smoothstep(0.45, 0.95, x) * (1.0 - smoothstep(0.95, 1.1, x)),
                      smoothstep(0.2, 0.55, x) * (1.0 - smoothstep(0.6, 0.85, x)),
                      smoothstep(-0.1, 0.15, x) * (1.0 - smoothstep(0.3, 0.55, x)));
    c.r += 0.35 * smoothstep(-0.1, 0.1, x) * (1.0 - smoothstep(0.1, 0.25, x));
    return c;
}

float starField(float3 d, float pixelAngle, float time) {
    float3 a = abs(d);
    float3 f;
    float face;
    if (a.x >= a.y && a.x >= a.z) { f = d / a.x; face = d.x > 0 ? 0.0 : 1.0; f = float3(f.y, f.z, 0); }
    else if (a.y >= a.z) { f = d / a.y; face = d.y > 0 ? 2.0 : 3.0; f = float3(f.x, f.z, 0); }
    else { f = d / a.z; face = d.z > 0 ? 4.0 : 5.0; f = float3(f.x, f.y, 0); }
    const float cells = 150.0;
    float2 g = (f.xy * 0.5 + 0.5) * cells;
    float2 cell = floor(g);
    float3 h = hash32(cell + face * 211.0);
    if (h.z > 0.42) return 0.0;
    float2 starPos = cell + 0.2 + h.xy * 0.6;
    float distCells = length(g - starPos);
    float cellAngle = 2.0 / cells;
    float dAng = distCells * cellAngle;
    float mag = pow(hash11(h.x * 91.7 + h.y), 7.0);
    float bright = 0.15 + 3.5 * mag;
    float twinkle = 0.78 + 0.22 * sin(time * (2.0 + h.y * 4.0) + h.x * 40.0);
    return bright * twinkle * exp(-pow(dAng / (pixelAngle * 0.9), 2.0));
}

fragment float4 compositeFragment(FSIn in [[stage_in]],
                                  constant SkyUniforms& u [[buffer(0)]],
                                  texture2d<float> skyLUT [[texture(0)]],
                                  texture2d<float> transLUT [[texture(1)]],
                                  texture2d<float> cloudLight [[texture(2)]],
                                  texture2d<float> cloudAux [[texture(3)]]) {
    constexpr sampler cs(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float3 dir = viewDir(uv, u);
    float3 ro = float3(0.0, Rg + u.camera.w, 0.0);
    bool ground = raySphere(ro, dir, Rg) > 0.0;
    float3 sky = sampleSkyLUT(skyLUT, dir);
    float3 Tview = ground ? float3(0.0) : transmittanceAt(transLUT, cs, Rg + u.camera.w, dir.y);
    float exposure = max(u.time.w, 1e-6);
    float pixelAngle = 2.0 * u.camera.y / u.viewport.y;

    // Bicubic only where there is cloud; open sky keeps the single bilinear tap.
    float4 cl = cloudLight.sample(cs, uv);
    if (cl.a < 0.999) {
        cl = sampleCatmullRom(cloudLight, cs, uv);
        cl.a = saturate(cl.a);
        cl.rgb = max(cl.rgb, 0.0);
    }
    float4 ax = cloudAux.sample(cs, uv);
    float Tc = cl.a;
    float Tair = ax.a;

    // Bodies behind the clouds.
    float3 bodies = 0.0;
    float3 glare = 0.0;
    if (!ground) {
        float3 sd = u.sunDir.xyz;
        float angS = acos(clamp(dot(dir, sd), -1.0, 1.0));
        float sunR = 0.0047 * 1.6;
        if (angS < sunR * 1.2) {
            float rr = saturate(angS / sunR);
            float limb = 1.0 - 0.6 * (1.0 - sqrt(max(0.0, 1.0 - rr * rr)));
            // Smoke reddens the disc far more than the sky around it (the column it shines
            // through is the densest); exaggerate the transmittance hue with smoke amount.
            float3 discT = pow(max(Tview, 1e-4), 1.0 + 6.0 * u.fog.z);
            float lum = u.sunDir.w / (PI * sunR * sunR) * 0.02 * limb * dot(Tview, kLuma) * smoothstep(1.0, 0.92, rr);
            // Cap the disc just above display white so its colour survives tone mapping:
            // smoke and low sun show an orange disc instead of a clipped white dot.
            float cap = mix(3.0, 2.4, saturate(u.fog.z)) / exposure;
            bodies += discT / max(dot(discT, kLuma), 1e-6) * min(lum, cap);
        }
        glare += u.sunDir.w * Tview * (0.12 * exp(-angS * 55.0) + 0.018 * exp(-angS * 9.0));

        float3 m = u.moonDir.xyz;
        float moonR = 0.0045 * 2.2;
        float angM = acos(clamp(dot(dir, m), -1.0, 1.0));
        if (angM < moonR * 1.1) {
            float3 right = normalize(cross(float3(0.0, 1.0, 0.0), m) + float3(1e-4, 0.0, 0.0));
            float3 upv = cross(m, right);
            float dx = dot(dir - m, right) / moonR;
            float dy = dot(dir - m, upv) / moonR;
            float rr = dx * dx + dy * dy;
            if (rr < 1.0) {
                float z = sqrt(1.0 - rr);
                float3 n = right * dx + upv * dy - m * z;
                float lit = saturate(dot(n, sd) * 1.2 + 0.03);
                float maria = 0.72 + 0.28 * smoothstep(0.35, 0.7, perlinFbm(float3(dx, dy, 0.3) * 0.5 + 0.5, 3.0, 3));
                float3 moonL = 20.0 * 0.12 / PI * lit * maria * float3(1.0, 0.97, 0.92);
                bodies += moonL * Tview * smoothstep(1.0, 0.9, rr) * 0.08;
            }
        }
        glare += u.moonDir.w * 50.0 * Tview * (0.05 * exp(-angM * 40.0) + 0.006 * exp(-angM * 8.0)) * u.night.z;

        // Stars, in display units so they read the same at any exposure.
        if (u.night.z > 0.001) {
            float3 sdir = float3(dot(u.star0.xyz, dir), dot(u.star1.xyz, dir), dot(u.star2.xyz, dir));
            float st = starField(normalize(sdir), pixelAngle, u.time.x);
            float horizonFade = smoothstep(0.0, 0.25, dir.y);
            // Thick haze, smoke and fog glow at night and drown all but the brightest stars.
            float haze = saturate((u.atmo.x + u.fog.x * 4.0 - 2.0) / 10.0);
            bodies += st * u.night.z * Tview.g * horizonFade * (1.0 - 0.92 * haze) * 0.55 / exposure * float3(0.95, 0.97, 1.0);
        }
    }

    float3 col = (sky + bodies) * Tc + (1.0 - Tc) * sky * (1.0 - Tair) + cl.rgb * Tair;
    col += glare * (Tc + 0.25 * u.clouds2.w * (1.0 - Tc));
    // Light shafts: in-scattered sunlight from lit air between cloud shadows.
    col += ax.rgb;

    // Rainbow: 42° about the antisolar point, secondary at ~51°, darker Alexander's band between.
    if (u.effects.y > 0.01 && !ground) {
        float th = acos(clamp(dot(dir, -u.sunDir.xyz), -1.0, 1.0)) * 180.0 / PI;
        float sunVis = smoothstep(0.0, 0.06, u.sunDir.y) * meanOf(transmittanceAt(transLUT, cs, Rg, u.sunDir.y));
        float strength = u.effects.y * sunVis * smoothstep(0.0, 0.08, dir.y) * mix(0.55, 1.0, Tc);
        float3 bow = rainbowSpectrum((th - 40.4) / 2.2) * 0.9;
        bow += rainbowSpectrum(1.0 - (th - 50.2) / 3.2) * 0.3;
        float band = smoothstep(42.5, 43.5, th) * (1.0 - smoothstep(49.5, 50.5, th));
        col *= 1.0 - band * 0.12 * strength;
        col += bow * strength * u.sunDir.w * 0.012;
    }

    // Lightning lights the whole sky briefly, brightest around the strike.
    if (u.lightning0.w > 0.0) {
        float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        float aspect = u.viewport.x / u.viewport.y;
        float d = length((ndc - u.lightning1.xy) * float2(aspect, 1.0));
        col += float3(0.82, 0.85, 1.0) * u.lightning0.w * (0.05 * exp(-d * 2.2) + 0.012);
    }
    return float4(max(col, 0.0), 1.0);
}

// ───────────────────────── 6. precipitation (stateless instanced particles)

struct PVOut {
    float4 position [[position]];
    float2 local;
    float alpha;
    float kind;
    float soft;
};

float3 toCamera(float3 w, constant SkyUniforms& u) {
    float cp = cos(u.camera.z), sp = sin(u.camera.z);
    return float3(w.x, w.y * cp - w.z * sp, w.y * sp + w.z * cp);
}

vertex PVOut precipVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                          constant SkyUniforms& u [[buffer(0)]],
                          constant PrecipLayer& layer [[buffer(1)]]) {
    PVOut o;
    float kind = layer.a.x;
    float fi = float(iid);
    float seed = layer.c.y;
    float3 h = float3(hash11(fi * 1.173 + seed), hash11(fi * 2.317 + seed * 1.7), hash11(fi * 3.731 + seed * 2.3));
    float h4 = hash11(fi * 5.197 + seed * 3.1);
    float h5 = hash11(fi * 7.411 + seed * 4.3);

    // Spawn inside the view frustum; density thins with distance.
    float near = kind == 2.0 ? 1.5 : 0.35;
    float far = layer.b.w;
    float z = mix(near, far, pow(h.z, 0.6));
    float tanX = u.camera.x * 1.15, tanY = u.camera.y * 1.15;
    float3 basePos = float3((h.x * 2.0 - 1.0) * z * tanX, (h.y * 2.0 - 1.0) * z * tanY, z);

    // Motion: wind (integrated on the CPU so gusts never jump) plus terminal velocity.
    float speedVar = 0.75 + 0.5 * h4;
    float terminal = layer.a.w * speedVar;
    float3 windVel = float3(u.wind.x, 0.0, u.wind.y);
    float3 vel = windVel * (kind == 3.0 ? 1.0 : 0.85) + float3(0.0, -terminal, 0.0);
    float3 ph = float3(hash11(fi * 9.71 + seed * 5.3), hash11(fi * 11.3 + seed * 6.1), hash11(fi * 13.7 + seed * 7.9));
    float2 wind = fmod(u.windDisp.xy + ph.xy * kWrap, kWrap);
    float fall = fmod(layer.d.x + ph.z * kWrap, kWrap);
    float3 disp = float3(wind.x, 0.0, wind.y) * speedVar + float3(0.0, -fall * speedVar, 0.0);
    if (kind == 1.0 || kind == 3.0) {
        // Snow and dust flutter on slow curls.
        float t = u.time.x;
        float fl = layer.b.z;
        disp += float3(sin(t * (0.7 + h5) + fi) * fl + sin(t * 1.9 + fi * 0.37) * fl * 0.4,
                       cos(t * (0.5 + h4 * 0.8) + fi * 1.3) * fl * 0.5,
                       sin(t * 0.9 + fi * 2.1) * fl * 0.6);
    }
    float3 pc = basePos + toCamera(disp, u);
    float3 vc = toCamera(vel, u);
    pc.z = z;
    float halfW = z * tanX, halfH = z * tanY;
    pc.x = fmod(fmod(pc.x + halfW, 2.0 * halfW) + 2.0 * halfW, 2.0 * halfW) - halfW;
    pc.y = fmod(fmod(pc.y + halfH, 2.0 * halfH) + 2.0 * halfH, 2.0 * halfH) - halfH;

    float2 res = u.viewport.xy;
    float focal = res.y * 0.5 / u.camera.y;
    float size = layer.a.z * (0.7 + 0.6 * h5);
    float widthPx = size / z * focal;
    float alpha = layer.c.x * smoothstep(near, near + 0.6, z) * (1.0 - smoothstep(far * 0.7, far, z));
    // Thin the rain out with fog: distant drops vanish into it.
    alpha *= exp(-z * 0.001 * (u.fog.x + u.atmo.x * 0.004) * 6.0);

    float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
    o.kind = kind;
    o.soft = 0.0;
    float2 px;
    if (kind == 1.0) {
        // Snowflake billboard; flakes close to the lens turn into soft bokeh discs.
        float bokeh = layer.c.z * (1.0 - smoothstep(0.35, 1.4, z));
        float r = max(widthPx * 0.5 * (1.0 + bokeh * 5.0), 0.8);
        if (widthPx < 1.0) alpha *= max(widthPx, 0.25);
        alpha *= 1.0 - bokeh * 0.7;
        o.soft = bokeh;
        float2 c = float2(pc.x / (pc.z * u.camera.x), pc.y / (pc.z * u.camera.y)) * res * 0.5;
        px = c + corner * (r + 1.0);
        o.local = corner * (r + 1.0) / r;
    } else {
        // Motion-blurred streak from the shutter time.
        float3 tail = pc - vc * layer.b.x;
        float2 hp = float2(pc.x / (pc.z * u.camera.x), pc.y / (pc.z * u.camera.y)) * res * 0.5;
        float2 tp = float2(tail.x / (tail.z * u.camera.x), tail.y / (tail.z * u.camera.y)) * res * 0.5;
        float2 axis = hp - tp;
        float len = length(axis);
        float2 dirv = len > 1e-3 ? axis / len : float2(0.0, -1.0);
        float2 perp = float2(-dirv.y, dirv.x);
        float w = widthPx;
        if (w < 1.0) { alpha *= max(w, 0.2); w = 1.0; }
        float2 along = corner.y > 0.0 ? tp - dirv * w * 0.5 : hp + dirv * w * 0.5;
        px = along + perp * corner.x * w * 0.5 * 1.5;
        o.local = float2(corner.x * 1.5, corner.y > 0.0 ? 1.0 : 0.0);
    }
    o.alpha = alpha;
    o.position = z < near ? float4(2.0, 2.0, 0.0, 1.0) : float4(px / (res * 0.5), 0.0, 1.0);
    return o;
}

fragment float4 precipFragment(PVOut in [[stage_in]], constant SkyUniforms& u [[buffer(0)]]) {
    float3 L = u.precipLight.rgb + u.precipLight.w * float3(0.85, 0.88, 1.0);
    float a;
    float3 c;
    if (in.kind == 1.0) {
        float r = length(in.local);
        float edge = mix(0.55, 0.05, in.soft);
        a = 1.0 - smoothstep(edge, 1.0, r);
        c = L * 2.3;
    } else if (in.kind == 2.0) {
        float x = in.local.x / 1.5;
        float cap = 1.0 - smoothstep(0.6, 1.0, abs(x));
        float spec = pow(saturate(1.0 - abs(x + 0.35) * 2.5), 6.0);
        a = cap;
        c = L * (1.1 + spec * 2.5);
    } else {
        float x = in.local.x / 1.5;
        float across = 1.0 - smoothstep(0.15, 1.0, abs(x));
        float along = mix(1.0, 0.35, in.local.y);
        a = across * along;
        c = L * (in.kind == 3.0 ? 1.1 : 1.6);
    }
    a *= in.alpha;
    return float4(c * a, a);
}

// ───────────────────────── 7. lightning bolts

struct BoltOut {
    float4 position [[position]];
    float across;
    float intensity;
};

vertex BoltOut boltVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                          constant SkyUniforms& u [[buffer(0)]],
                          constant BoltSegment* segs [[buffer(1)]]) {
    BoltSegment s = segs[iid];
    float2 res = u.viewport.xy * 0.5;
    float2 a = s.a.xy * res, b = s.a.zw * res;
    float2 d = normalize(b - a + float2(0.0, 1e-4));
    float2 n = float2(-d.y, d.x);
    float w = s.b.x * 6.0;
    float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
    float2 p = (corner.y > 0.0 ? b + d * w * 0.3 : a - d * w * 0.3) + n * corner.x * w;
    BoltOut o;
    o.position = float4(p / res, 0.0, 1.0);
    o.across = corner.x * 6.0;
    o.intensity = s.b.y;
    return o;
}

fragment float4 boltFragment(BoltOut in [[stage_in]], constant SkyUniforms& u [[buffer(0)]]) {
    float x = abs(in.across);
    float core = exp(-x * x * 3.0);
    float glow = exp(-x * 0.9) * 0.25;
    float3 c = float3(0.88, 0.9, 1.0) * (core * 6.0 + glow) * in.intensity * u.precipLight.w;
    return float4(c, 0.0);
}

// ───────────────────────── 8. post

float3 aces(float3 x) {
    return saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
}

float3 toSRGB(float3 c) {
    c = saturate(c);
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}

float valueNoise2(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 w = f * f * (3.0 - 2.0 * f);
    float a = hash32(i).x, b = hash32(i + float2(1, 0)).x, c = hash32(i + float2(0, 1)).x, d = hash32(i + float2(1, 1)).x;
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fragment float4 postFragment(FSIn in [[stage_in]],
                             constant SkyUniforms& u [[buffer(0)]],
                             texture2d<float> hdr [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float aspect = u.viewport.x / u.viewport.y;
    float2 e2 = (uv - 0.5) * float2(min(aspect, 1.6), 1.0) * 2.0;
    float edge = length(e2) / length(float2(min(aspect, 1.6), 1.0));
    float2 suv = uv;
    float3 highlight = 0.0;

    // Raindrops on the lens, gathering toward the edges; each refracts an inverted view.
    float drops = u.effects.z;
    if (drops > 0.01) {
        for (int layer = 0; layer < 2; layer++) {
            float scale = layer == 0 ? 6.0 : 11.0;
            float2 gp = uv * float2(aspect, 1.0) * scale;
            float2 cell = floor(gp);
            float2 f = fract(gp);
            float3 rnd = hash32(cell + float(layer) * 37.0);
            float life = fract(u.time.x * (0.03 + rnd.z * 0.05) + rnd.x * 7.0);
            float present = step(rnd.y, drops * smoothstep(0.25, 0.95, edge) * 0.9) * smoothstep(0.0, 0.08, life) * (1.0 - smoothstep(0.85, 1.0, life));
            if (present > 0.0) {
                float2 center = 0.3 + rnd.xy * 0.4;
                center.y += life * 0.25 * rnd.z;  // slow slide downward
                float radius = (0.14 + rnd.z * 0.18) * (layer == 0 ? 1.0 : 0.8);
                float2 d = f - center;
                d.y *= 1.12;
                float dist = length(d) / radius;
                if (dist < 1.0) {
                    float2 nrm = d / radius;
                    float zz = sqrt(1.0 - dist * dist);
                    suv -= nrm * (0.035 / scale * 6.0) * zz * present;
                    highlight += float3(1.0) * smoothstep(0.75, 1.0, dist) * 0.06 * present;
                    highlight += float3(1.0) * pow(saturate(1.0 - length(nrm + float2(0.35, 0.35)) * 2.2), 4.0) * 0.25 * present;
                }
            }
        }
    }

    float3 col = hdr.sample(s, suv).rgb;
    float3 ref = hdr.sample(s, float2(0.5, 0.3)).rgb;
    col += highlight * dot(ref, kLuma) * 1.5;

    // Frost creeping in from the edges.
    float frost = u.effects.w;
    if (frost > 0.01) {
        float n = valueNoise2(uv * float2(aspect, 1.0) * 18.0) * 0.6 + valueNoise2(uv * float2(aspect, 1.0) * 55.0) * 0.4;
        float m = smoothstep(0.62, 1.0, edge + (n - 0.5) * 0.35) * frost;
        float o = 0.006;
        float3 blur = (hdr.sample(s, uv + float2(o, o)).rgb + hdr.sample(s, uv + float2(-o, o)).rgb
                     + hdr.sample(s, uv + float2(o, -o)).rgb + hdr.sample(s, uv + float2(-o, -o)).rgb) * 0.25;
        float3 frostColor = blur * 1.15 + dot(ref, kLuma) * float3(0.85, 0.92, 1.05) * 0.35;
        col = mix(col, frostColor, m * 0.75);
    }

    col *= u.time.w;
    // Purkinje shift: night vision loses colour and leans blue.
    float lum = dot(col, kLuma);
    col = mix(col, lum * float3(0.66, 0.84, 1.22), u.night.w * 0.82);
    col = toSRGB(aces(col));
    col += (ign(in.position.xy, u.time.y) - 0.5) / 255.0;
    return float4(col, 1.0);
}

// ───────────────────────── readback for exposure and UI contrast

kernel void readbackKernel(texture2d<float> hdr [[texture(0)]],
                           texture2d<float> skyLUT [[texture(1)]],
                           device float4* out [[buffer(0)]],
                           constant SkyUniforms& u [[buffer(1)]],
                           uint tid [[thread_position_in_grid]]) {
    if (tid != 0) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 sum = 0.0, dsum = 0.0;
    float logSum = 0.0;
    const int G = 12;
    for (int y = 0; y < G; y++)
    for (int x = 0; x < G; x++) {
        float2 uv = (float2(x, y) + 0.5) / G;
        float3 c = max(hdr.sample(s, uv).rgb, 0.0);
        float l = dot(c, kLuma);
        logSum += log(max(l, 1e-7));
        sum += c;
        float3 e = c * u.time.w;
        e = mix(e, dot(e, kLuma) * float3(0.66, 0.84, 1.22), u.night.w * 0.82);
        dsum += toSRGB(aces(e));
    }
    float n = float(G * G);
    out[0] = float4(sum / n, exp(logSum / n));
    out[1] = float4(dsum / n, dot(dsum / n, kLuma));
    float skyLog = 0.0;
    for (int y = 0; y < 4; y++)
    for (int x = 0; x < 8; x++) {
        float2 uv = (float2(x, y) + 0.5) / float2(8.0, 4.0);
        float3 d = viewDir(uv, u);
        skyLog += log(max(dot(sampleSkyLUT(skyLUT, d), kLuma), 1e-7));
    }
    out[2] = float4(0.0, 0.0, 0.0, exp(skyLog / 32.0));
}
"""#
}
