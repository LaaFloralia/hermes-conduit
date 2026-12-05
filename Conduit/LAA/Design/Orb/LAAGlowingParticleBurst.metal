// LAAGlowingParticleBurst.metal
// Hortensia — Thinking orb restoring the reference glowing particle-burst sphere:
// a crisp spherical outer contour formed purely of glittering radial particle-dots
// and micro-streaks, an open contrasty mid-zone pierced by fine radial rays and
// comet droplets, and an organically wobbling/boiling central core.
// Preserves Hortensia's Dark Mode (ice-halo / ice-silver / hot-white) and Light Mode
// (mist-aqua / cerulean / sapphire / jewel-teal) palettes over transparent MTKView.

#include <metal_stdlib>
using namespace metal;

struct LAABurstOrbUniforms {
    float2 resolution;    // Drawable pixel dimensions (width, height)
    float  time;          // Continuous accumulated animation phase (seconds)
    float  diameterPt;    // Logical SwiftUI layout diameter in points (18..160+)

    float  canvasScale;   // Overscan multiplier (2.2): r=1.0 is logical orb radius
    float  intensity;     // State brightness multiplier (0.55..1.15)
    float  burstRadius;   // Radial extent scale (0.76..1.10)
    float  turbulence;    // Internal boil/wobble strength (0.45..1.35)

    float  audioLevel;    // Smoothed 0..1 level for listening/speaking states
    float  isDark;        // 1.0 = Dark Mode, 0.0 = Light Mode
    float  stateMode;     // 0=idle, 1=thinking, 2=tool, 3=listening, 4=speaking
    float  reduceMotion;  // 1.0 = static accessible frame, 0.0 = animated
};

struct LAABurstOrbVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex LAABurstOrbVertexOut laaBurstOrbVertex(uint vertexID [[vertex_id]]) {
    constexpr float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    LAABurstOrbVertexOut out;
    float2 pos = positions[vertexID];
    out.position = float4(pos, 0.0, 1.0);
    out.uv = pos * 0.5 + 0.5;
    return out;
}

// MARK: - Smooth Quintic Gradient Noise (Zero Grid Artifacts)

static inline float hash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static inline float3 hash33(float3 p3) {
    p3 = fract(p3 * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yxx) * p3.zyx);
}

static inline float3 grad3(float3 i) {
    return normalize(hash33(i) * 2.0 - 1.0 + float3(1e-4));
}

static inline float gnoise3(float3 p) {
    float3 i = floor(p);
    float3 f = fract(p);
    float3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

    float n000 = dot(grad3(i + float3(0.0, 0.0, 0.0)), f - float3(0.0, 0.0, 0.0));
    float n100 = dot(grad3(i + float3(1.0, 0.0, 0.0)), f - float3(1.0, 0.0, 0.0));
    float n010 = dot(grad3(i + float3(0.0, 1.0, 0.0)), f - float3(0.0, 1.0, 0.0));
    float n110 = dot(grad3(i + float3(1.0, 1.0, 0.0)), f - float3(1.0, 1.0, 0.0));
    float n001 = dot(grad3(i + float3(0.0, 0.0, 1.0)), f - float3(0.0, 0.0, 1.0));
    float n101 = dot(grad3(i + float3(1.0, 0.0, 1.0)), f - float3(1.0, 0.0, 1.0));
    float n011 = dot(grad3(i + float3(0.0, 1.0, 1.0)), f - float3(0.0, 1.0, 1.0));
    float n111 = dot(grad3(i + float3(1.0, 1.0, 1.0)), f - float3(1.0, 1.0, 1.0));

    float nx00 = mix(n000, n100, u.x);
    float nx10 = mix(n010, n110, u.x);
    float nx01 = mix(n001, n101, u.x);
    float nx11 = mix(n011, n111, u.x);
    float nxy0 = mix(nx00, nx10, u.y);
    float nxy1 = mix(nx01, nx11, u.y);
    return mix(nxy0, nxy1, u.z) * 0.5 + 0.5;
}

static inline float fbm3(float3 p) {
    float v = 0.0;
    float a = 0.54;
    for (int i = 0; i < 3; ++i) {
        v += a * gnoise3(p);
        p = p * 2.04 + float3(11.3, 5.7, 17.9);
        a *= 0.48;
    }
    return v;
}

// MARK: - Radial Comet / Droplet Streamers (Core -> Outer Particle Contour)
// Streams bright luminous teardrop droplets and slender radial streaks outward
// from the wobbling core across the open mid-zone up to the spherical contour.
static float2 radialDropletStratum(
    float angle,
    float r,
    float sectorCount,
    float radialSlots,
    float time,
    float seed,
    float baseWidth,
    float radialHalfLen,
    float sparsityPower,
    float driftSpeed,
    float innerStart,
    float outerStop,
    float boilMod
) {
    constexpr float TAU = 6.28318530718;
    float u = fract(angle / TAU + seed * 0.1731) * sectorCount;
    float iu = floor(u);
    float fu = fract(u);

    float coreSum = 0.0;
    float haloSum = 0.0;

    for (int du = -1; du <= 1; ++du) {
        float sec = fmod(iu + float(du) + sectorCount, sectorCount);
        float s0 = hash21(float2(sec + seed * 31.7, seed * 13.3 + 1.1));
        float s1 = hash21(float2(sec + seed * 47.1, seed * 29.9 + 2.7));

        float wobbleAng = sin(time * (1.7 + s0 * 2.1) + s1 * TAU) * 0.08;
        float dSec = float(du) + 0.5 + (s0 - 0.5) * 0.78 + wobbleAng - fu;
        float dArc = dSec * (max(r, 0.14) * (TAU / sectorCount));

        if (abs(dArc) > baseWidth * 4.8) {
            continue;
        }

        float slotSpeed = driftSpeed * (0.72 + 0.58 * s0);
        float rCoord = r * radialSlots - time * slotSpeed + s1 * 9.0 + boilMod * 0.45;
        float iv = floor(rCoord);
        float fv = fract(rCoord);

        for (int dv = -1; dv <= 1; ++dv) {
            float slot = iv + float(dv);
            float3 h = hash33(float3(sec + seed * 19.1, slot + seed * 11.7, seed * 5.3));

            float prominence = pow(h.z, sparsityPower);
            if (prominence < 0.06) {
                continue;
            }

            float lifeFreq = 2.5 + h.y * 4.5;
            float lifeWave = 0.5 + 0.5 * sin(time * lifeFreq + h.x * TAU);
            float life = smoothstep(0.08, 0.92, lifeWave);
            if (life <= 0.004) {
                continue;
            }

            float slotJitter = 0.16 + h.x * 0.68;
            float dSlot = float(dv) + slotJitter - fv;
            float dRad = dSlot / radialSlots;
            float sparkR = r + dRad;

            float inMask = smoothstep(innerStart, innerStart + 0.12, sparkR);
            float outMask = 1.0 - smoothstep(outerStop - 0.06, outerStop + 0.015, sparkR);
            float env = inMask * outMask;
            if (env <= 0.002) {
                continue;
            }

            float lenScale = radialHalfLen * (0.65 + 0.85 * h.y) * (0.76 + 0.42 * clamp(sparkR, 0.0, 1.0));
            float rNorm = dRad / max(lenScale, 0.012);
            float asymR = rNorm > 0.0 ? (rNorm * 0.60) : (rNorm * 1.42);

            float headW = baseWidth * (0.68 + 0.74 * h.z);
            float taper = mix(1.0, 0.34, clamp(max(0.0, asymR) * 0.74, 0.0, 1.0));
            float w = max(0.003, headW * taper);
            float aNorm = dArc / w;

            float dBody2 = aNorm * aNorm + asymR * asymR;
            float body = exp(-dBody2 * 4.0);

            float dHead2 = (dArc / (headW * 1.02)) * (dArc / (headW * 1.02))
                         + (dRad / (headW * 1.65)) * (dRad / (headW * 1.65));
            float head = exp(-dHead2 * 2.8) * 0.90;

            float dBloom2 = (dArc / (headW * 3.1)) * (dArc / (headW * 3.1))
                          + (asymR * 0.52) * (asymR * 0.52);
            float bloom = exp(-dBloom2 * 1.7) * 0.38;

            float energy = prominence * life * env;
            coreSum += (body + head) * energy;
            haloSum += bloom * energy;
        }
    }

    return float2(coreSum, haloSum);
}

// MARK: - Spherical Outer Particle Contour (Reference Limb Sparkle Shell)
// Builds the unmistakable circular silhouette purely from glittering radial
// micro-streaks and bright clumped particle pearls terminating cleanly at r ~ 1.0
// (with subtle organic revolving clump waves and zero solid line stroke).
static float2 sphericalParticleContour(
    float angle,
    float2 dir,
    float r,
    float time,
    float turb,
    float lod,
    float widthLOD
) {
    constexpr float TAU = 6.28318530718;

    // Early reject far from the outer particle contour band (r = 0.70..1.12)
    if (r < 0.70 || r > 1.12) {
        return float2(0.0);
    }

    // Organic swirling density modulation around the circumference:
    // bright glittering particle arcs + delicate breathing gaps (never a flat ring!)
    float clumpA = fbm3(float3(dir * 3.2, time * 0.95));
    float clumpB = gnoise3(float3(dir * 6.8, -time * 1.45));
    float clumpMod = 0.44 + 0.98 * smoothstep(0.22, 0.80, clumpA * 0.65 + clumpB * 0.35);

    // Subtle organic contour radius breathe (~2.0% of radius)
    float rimRadius = 0.955 + (clumpA - 0.5) * 0.038 * turb;

    float coreSum = 0.0;
    float haloSum = 0.0;

    // Layer 1: Dense feathered inward-pointing radial micro-streaks along the spherical limb
    {
        float N = mix(40.0, 152.0, lod);
        float u = fract(angle / TAU + 0.137) * N;
        float iu = floor(u);
        float fu = fract(u);

        for (int du = -1; du <= 1; ++du) {
            float sec = fmod(iu + float(du) + N, N);
            float h0 = hash21(float2(sec * 1.3 + 5.1, 17.3));
            float h1 = hash21(float2(sec * 2.7 + 9.4, 31.7));
            float h2 = hash21(float2(sec * 4.1 + 2.3, 53.9));

            float angJitter = (h0 - 0.5) * 0.78 + sin(time * (1.8 + h1 * 2.4) + h2 * TAU) * 0.11 * turb;
            float dSec = float(du) + 0.5 + angJitter - fu;
            float dArc = dSec * (r * (TAU / N));

            float w = (0.0068 + 0.0062 * h2) * widthLOD;
            if (abs(dArc) > w * 4.5) continue;

            // Organic radial tip scatter so the outer silhouette reads as luminous
            // stardust forming a sphere — never a scissor-cut disc edge!
            float tipR = rimRadius + (h1 - 0.5) * 0.078;
            float needleLen = (0.068 + 0.115 * h0) * mix(1.20, 1.0, lod);
            float dRad = r - tipR;
            // Feathered luminous outer tip, gracefully tapered inward tail (dRad < 0)
            float radialNorm = dRad > 0.0 ? (dRad / max(0.014, w * 2.7)) : (dRad / max(needleLen, 0.024));
            float aNorm = dArc / max(0.0025, w * mix(1.0, 0.44, clamp(-dRad / max(needleLen, 0.024), 0.0, 1.0)));

            float twinkle = 0.40 + 0.60 * (0.5 + 0.5 * sin(time * (3.0 + h0 * 4.6) + h1 * TAU));
            float prominence = mix(0.32, 1.38, pow(h2, 1.15));

            float body = exp(-(aNorm * aNorm + radialNorm * radialNorm) * 3.1);
            float halo = exp(-((dArc / (w * 3.0)) * (dArc / (w * 3.0)) + (radialNorm * 0.56) * (radialNorm * 0.56)) * 1.45) * 0.42;

            float e = prominence * twinkle * clumpMod;
            coreSum += body * e;
            haloSum += halo * e;
        }
    }

    // Layer 2: Sparkling luminous particle pearls clustered organically around the spherical limb
    for (int shell = 0; shell < 2; ++shell) {
        float fShell = float(shell);
        float N = (shell == 0) ? mix(32.0, 102.0, lod) : mix(22.0, 66.0, lod);
        float spin = (shell == 0 ? 0.042 : -0.028) * time;
        float u = fract(angle / TAU + spin + fShell * 0.371) * N;
        float iu = floor(u);
        float fu = fract(u);

        for (int du = -1; du <= 1; ++du) {
            float sec = fmod(iu + float(du) + N, N);
            float3 h = hash33(float3(sec + fShell * 41.3, fShell * 19.7 + 3.1, 7.7));

            float dSec = float(du) + 0.5 + (h.x - 0.5) * 0.80 - fu;
            float dArc = dSec * (r * (TAU / N));

            float dotR = ((shell == 0) ? 0.0112 : 0.0170) * (0.68 + 0.68 * h.z) * widthLOD;
            if (abs(dArc) > dotR * 4.2) continue;

            // Organic depth spread around the spherical contour (0.83..1.01)
            float rMin = (shell == 0) ? 0.875 : 0.820;
            float rMax = (shell == 0) ? 1.005 : 0.985;
            float breathe = sin(time * (2.2 + h.y * 3.4) + h.x * TAU) * 0.026 * turb;
            float pearlR = mix(rMin, rMax, h.y) + breathe;
            float dRad = r - pearlR;
            if (abs(dRad) > dotR * 4.8) continue;

            float twinkle = 0.36 + 0.64 * smoothstep(0.06, 0.94, 0.5 + 0.5 * sin(time * (2.6 + h.z * 5.0) + h.y * TAU));
            float prominence = (shell == 0) ? mix(0.45, 1.40, pow(h.z, 1.05)) : mix(0.28, 1.85, pow(h.z, 1.70));

            // Slightly radially elongated luminous pearl with soft per-pearl bloom
            float d2 = (dArc / dotR) * (dArc / dotR) + (dRad / (dotR * 1.45)) * (dRad / (dotR * 1.45));
            float bead = exp(-d2 * 2.6);
            float beadHalo = exp(-d2 * 0.65) * 0.46;

            float e = prominence * twinkle * mix(0.66, 1.32, clumpMod * 0.65);
            coreSum += bead * e;
            haloSum += beadHalo * e;
        }
    }

    return float2(coreSum, haloSum);
}

// MARK: - Lumpy Boiling Core + Roiling Plasma Sub-Blobs + Core Starburst Filaments
static float boilingCoreField(float2 q, float2 dir, float ang, float r, float t, float turb, float boil, float lod) {
    constexpr float TAU = 6.28318530718;

    // 1. Organically warped churning core silhouette (r ~ 0.0..0.35)
    float angNoiseA = fbm3(float3(dir * 2.8, t * 2.05)) - 0.5;
    float angNoiseB = gnoise3(float3(dir * 6.8, t * 3.20)) - 0.5;
    float rCore = max(0.0, r
        - angNoiseA * (0.15 * turb)
        - angNoiseB * (0.08 * turb)
        - (boil - 0.5) * (0.14 * turb));

    // Core proportion matched to reference video (~35% radius) so BOTH the boiling
    // core and the open mid-zone + outer particle contour read cleanly at 24pt & 120pt.
    float coreScale = mix(0.98, 0.92, lod);
    float rc = rCore / coreScale;

    float coreGranule = fbm3(float3(q * 10.5, t * 3.2)) * 0.60
                      + gnoise3(float3(q * 18.0, -t * 4.0)) * 0.40;
    float granuleMask = mix(1.0, smoothstep(0.24, 0.78, coreGranule), smoothstep(0.05, 0.30, rc));

    float nucleus = exp(-rc * rc * 19.5) * (2.05 + 0.92 * coreGranule);
    float mantle  = exp(-rc * rc * 10.2) * (0.48 + 0.92 * boil) * (0.44 + 0.82 * granuleMask);

    // 2. Five churning boiling plasma sub-blobs roiling around the core perimeter ("グラグラ")
    float subBlobs = 0.0;
    for (int i = 0; i < 5; ++i) {
        float fi = float(i);
        float aBlob = fi * 1.256637 + sin(t * (1.85 + fi * 0.44) + fi * 2.3) * 0.68 * turb;
        float rBlob = (0.105 + 0.105 * (0.5 + 0.5 * sin(t * (2.8 + fi * 0.56) + fi * 1.7))) * coreScale;
        float2 blobPos = float2(cos(aBlob), sin(aBlob)) * rBlob;
        float d2 = dot(q - blobPos, q - blobPos);
        float blobR = (0.068 + 0.028 * sin(t * (3.3 + fi * 0.6) + fi)) * coreScale;
        subBlobs += exp(-d2 / max(0.0022, blobR * blobR)) * (0.46 + 0.38 * coreGranule);
    }

    // 3. Crisp radial starburst plasma filaments erupting out of the core into r = 0.12..0.58
    float spikes = 0.0;
    for (int layer = 0; layer < 2; ++layer) {
        float N = (layer == 0) ? mix(20.0, 48.0, lod) : mix(34.0, 92.0, lod);
        float u = fract(ang / TAU + float(layer) * 0.293) * N;
        float iu = floor(u);
        float fu = fract(u);

        for (int du = -1; du <= 1; ++du) {
            float sec = fmod(iu + float(du) + N, N);
            float h0 = hash21(float2(sec, float(layer) * 19.3 + 4.1));
            float h1 = hash21(float2(sec * 1.9 + 7.2, float(layer) * 37.1 + 5.7));

            float center = 0.5 + (h0 - 0.5) * 0.72;
            float dTheta = abs(float(du) + center - fu);
            float w = mix(0.24, 0.14, lod) * (0.58 + 0.70 * h1);
            float cross = smoothstep(w, 0.0, dTheta);
            if (cross <= 0.001) continue;

            float surge = 0.5 + 0.5 * sin(t * (3.1 + h0 * 4.5) + h1 * TAU);
            float spikeLen = mix(0.22, 0.56, h1 * (0.48 + 0.52 * surge)) * (0.88 + 0.22 * turb) * coreScale;
            float rr = r / max(spikeLen, 0.12);
            float spikeBreak = 0.42 + 0.58 * gnoise3(float3(dir * (5.5 + h0 * 3.0), r * 8.5 - t * 3.4));
            float radialFall = smoothstep(1.0, 0.10, rr) * smoothstep(0.03, 0.12, r);
            float weight = mix(0.22, 1.38, pow(h0, 2.1)) * (0.44 + 0.56 * surge) * spikeBreak;
            spikes += cross * radialFall * weight;
        }
    }

    return (nucleus + mantle + subBlobs + spikes * 0.80) * (0.94 + 0.12 * sin(t * 3.2 + boil * 2.5));
}

// MARK: - Light-Mode-Only Dense Central Core Particles
// Enriches the center of the Light Mode orb with crisp, densely clustered blue
// micro-particles (dual counter-drifting Cartesian grids to avoid polar pinch
// at r = 0, plus a tight inner radial micro-droplet shower inside r <= 0.48).
// Never executed in Dark Mode (u.isDark == 1.0 stays 100% unchanged).
static float2 lightModeCoreParticleCluster(
    float2 q,
    float angle,
    float r,
    float time,
    float turb,
    float lod,
    float widthLOD,
    float boilRadial
) {
    constexpr float TAU = 6.28318530718;

    if (r > 0.54) {
        return float2(0.0);
    }

    float centerEnv = exp(-r * r * 6.8) * (1.0 - smoothstep(0.36, 0.52, r));
    float coreSum = 0.0;
    float haloSum = 0.0;

    // 1. Dual counter-drifting Cartesian micro-particle grids across the core (r < 0.44)
    for (int layer = 0; layer < 2; ++layer) {
        float fLayer = float(layer);
        float spin = (layer == 0 ? 0.24 : -0.19) * time;
        float cs = cos(spin);
        float sn = sin(spin);
        float2 qr = float2(q.x * cs - q.y * sn, q.x * sn + q.y * cs);

        float scale = (layer == 0) ? mix(10.5, 19.5, lod) : mix(15.5, 29.0, lod);
        float2 p = qr * scale + float2(fLayer * 13.7, fLayer * 29.3);
        float2 cell = floor(p);
        float2 f = fract(p);

        for (int dy = -1; dy <= 1; ++dy) {
            for (int dx = -1; dx <= 1; ++dx) {
                float2 nb = float2(float(dx), float(dy));
                float2 id = cell + nb;
                float3 h = hash33(float3(id + float2(fLayer * 53.1, 17.9), 9.3 + fLayer * 11.7));

                float2 wobble = float2(
                    sin(time * (2.3 + h.x * 3.1) + h.y * TAU),
                    cos(time * (2.1 + h.y * 3.4) + h.z * TAU)
                ) * (0.14 * turb);
                float2 offset = nb + float2(0.16 + 0.68 * h.x, 0.16 + 0.68 * h.y) + wobble - f;
                float d2 = dot(offset, offset);

                float dotR = ((layer == 0) ? 0.21 : 0.17) * (0.68 + 0.64 * h.z) * mix(1.22, 0.94, lod);
                float invR2 = 1.0 / max(0.008, dotR * dotR);
                if (d2 > dotR * dotR * 9.0) continue;

                float twinkle = 0.42 + 0.58 * smoothstep(0.08, 0.92, 0.5 + 0.5 * sin(time * (3.1 + h.z * 4.8) + h.x * TAU));
                float prominence = (layer == 0)
                    ? mix(0.50, 1.55, pow(h.z, 1.15))
                    : mix(0.38, 1.35, pow(h.z, 1.25));

                float bead = exp(-d2 * invR2 * 2.5);
                float aura = exp(-d2 * invR2 * 0.58) * 0.42;

                float e = prominence * twinkle * centerEnv;
                coreSum += bead * e;
                haloSum += aura * e;
            }
        }
    }

    // 2. Dense inner radial blue micro-droplets erupting out of the core (r = 0.04..0.46)
    float2 sCoreBurst = radialDropletStratum(
        angle + 0.377, r,
        mix(36.0, 104.0, lod),
        mix(5.4, 9.2, lod),
        time * 1.48, 7.0,
        0.0108 * widthLOD,
        0.036 * mix(1.16, 1.0, lod),
        1.42,
        0.96,
        0.04, 0.46,
        boilRadial * 0.92
    );
    float innerMask = exp(-r * r * 4.2) * (1.0 - smoothstep(0.34, 0.48, r));
    coreSum += sCoreBurst.x * 1.18 * innerMask;
    haloSum += sCoreBurst.y * 0.68 * innerMask;

    return float2(coreSum, haloSum);
}

fragment float4 laaBurstOrbFragment(
    LAABurstOrbVertexOut in [[stage_in]],
    constant LAABurstOrbUniforms& u [[buffer(0)]]
) {
    float2 uv = in.uv * 2.0 - 1.0;
    float aspect = u.resolution.x / max(u.resolution.y, 1.0);
    uv.x *= aspect;
    float2 p = uv * u.canvasScale;

    float rRaw = length(p);

    // Guaranteed smooth zero-alpha perimeter well inside the oversized 2.2x canvas.
    float maxEdge = max(1.4, u.canvasScale - 0.14);
    float edgeWindow = 1.0 - smoothstep(maxEdge * 0.68, maxEdge, rRaw);
    edgeWindow = edgeWindow * edgeWindow;
    if (edgeWindow <= 0.0001) {
        return float4(0.0);
    }

    float t = u.time;
    float turb = u.turbulence;
    float lod = clamp((u.diameterPt - 18.0) / 72.0, 0.0, 1.0);

    float radiusScale = max(0.45, u.burstRadius + u.audioLevel * 0.10);

    // Outer sphere coordinates: anchored cleanly so the spherical particle contour
    // holds a clear circular form while subtly breathing.
    float2 qSphere = p / radiusScale;
    float rSphere = length(qSphere);
    float2 dirSphere = qSphere / max(rSphere, 1e-4);
    float angSphere = atan2(dirSphere.y, dirSphere.x);

    // Organic internal centroid wobble ("真ん中にコアがあり、そこからグラグラするかんじ")
    float2 coreDrift = float2(
        sin(t * 2.27) * 0.026 + sin(t * 3.91 + 1.40) * 0.015 + cos(t * 5.43 + 0.3) * 0.007,
        cos(t * 1.93 + 0.60) * 0.026 + cos(t * 3.47 + 2.10) * 0.015 + sin(t * 4.97) * 0.007
    ) * turb;

    float2 qBase = (p - coreDrift) / radiusScale;
    float rBase = length(qBase);

    // -------------------------------------------------------------------------
    // 1. 3D Spherical Boiling Domain Warp (Strongest in Core, Calms Toward Rim)
    // -------------------------------------------------------------------------
    float zSphere = sqrt(max(0.0, 1.08 - min(1.08, rBase * rBase * 0.92)));
    float3 sp = float3(qBase, zSphere);

    float2 warpXY = float2(
        fbm3(sp * 2.40 + float3(0.0, 0.0, -t * 1.75)) - 0.5,
        fbm3(sp * 2.40 + float3(5.7, 2.3, -t * 1.75)) - 0.5
    );
    // Strong roiling wobble inside core & inner mid-zone; smooths near r = 1.0 contour
    float wobbleDecay = exp(-rBase * 1.25) * (1.0 - smoothstep(0.76, 1.02, rSphere));
    float2 q = qBase + warpXY * (0.125 * turb * wobbleDecay);

    float r = length(q);
    float2 dir = q / max(r, 1e-4);
    float ang = atan2(dir.y, dir.x);

    float boilA = fbm3(float3(q * 3.1, zSphere * 2.4 - t * 2.15));
    float boilB = gnoise3(float3(q * 5.8, zSphere * 3.6 + t * 2.75));
    float boil  = boilA * 0.64 + boilB * 0.36;

    // Organic spherical boundary envelope: softly contains interior particles within
    // the spherical stardust rim without creating a scissor-cut hard edge.
    float contourNoise = fbm3(float3(dirSphere * 3.6, t * 1.05));
    float contourJitter = (contourNoise - 0.5) * 0.052 * turb;
    float sphereClip = 1.0 - smoothstep(0.915 + contourJitter, 1.045 + contourJitter, rSphere);

    // -------------------------------------------------------------------------
    // 2. Wobbling Boiling Incandescent Central Core (r ~ 0..0.40)
    // -------------------------------------------------------------------------
    float coreEnergy = boilingCoreField(q, dir, ang, r, t, turb, boil, lod) * sphereClip;

    // -------------------------------------------------------------------------
    // 3. Open Mid-Zone Radial Rays & Plump Comet Droplets (r ~ 0.28..0.98)
    // -------------------------------------------------------------------------
    float widthLOD = mix(1.56, 1.0, lod) * mix(1.18, 1.0, u.isDark);
    float boilRadial = (boil - 0.5) * 1.08 * turb;
    float speedLOD = mix(0.78, 1.0, lod);

    // Hero blazing comet droplets streaming across the open mid-zone toward the rim
    float2 sHero = radialDropletStratum(
        ang, r,
        mix(18.0, 38.0, lod),
        mix(2.9, 4.1, lod),
        t * speedLOD, 1.0,
        0.023 * widthLOD,
        0.074 * mix(1.14, 1.0, lod),
        1.92,
        0.58,
        0.22, 0.97,
        boilRadial
    );

    // Fine crystalline radial ray streaks connecting core to outer particle contour
    float2 sRays = radialDropletStratum(
        ang + 0.113, r,
        mix(30.0, 96.0, lod),
        mix(3.8, 6.2, lod),
        t * 1.18 * speedLOD, 2.0,
        0.0092 * widthLOD,
        0.088 * mix(1.12, 1.0, lod),
        1.65,
        0.86,
        0.18, 0.99,
        -boilRadial * 0.75
    );

    // Inner spark shower erupting off the boiling core (r = 0.12..0.68)
    float2 sInner = radialDropletStratum(
        ang + 0.211, r,
        mix(30.0, 80.0, lod),
        mix(5.2, 8.6, lod),
        t * 1.38 * speedLOD, 4.0,
        0.0115 * widthLOD,
        0.042 * mix(1.14, 1.0, lod),
        1.30,
        0.94,
        0.10, 0.68,
        boilRadial * 1.08
    );

    // -------------------------------------------------------------------------
    // 4. Spherical Outer Particle Contour (Crisp Glittering Particle Rim at r ~ 0.84..1.00)
    // -------------------------------------------------------------------------
    float2 sContour = sphericalParticleContour(angSphere, dirSphere, rSphere, t * speedLOD, turb, lod, widthLOD);

    float contourWeight = mix(1.48, 1.28, lod);
    float sparkCore = (sHero.x * 1.95 + sRays.x * 1.24 + sInner.x * 1.05) * sphereClip
                    + sContour.x * contourWeight;
    float sparkHalo = (sHero.y * 1.22 + sRays.y * 0.68 + sInner.y * 0.58) * sphereClip
                    + sContour.y * (contourWeight * 0.96);

    // -------------------------------------------------------------------------
    // 5. Tight Core Glow + Whisper-Soft Clump-Modulated Atmospheric Bloom
    //    (Zero continuous ring stroke — rim reads purely as glittering particles!)
    // -------------------------------------------------------------------------
    float haloLOD = mix(0.74, 1.0, lod);
    float coreBloom = exp(-r * 3.85) * 0.34 * (0.86 + 0.24 * boilA);
    float rimClump = 0.55 + 0.75 * smoothstep(0.25, 0.80, contourNoise);
    float rimDist = (rSphere - 0.94) / 0.16;
    float rimSheen = exp(-rimDist * rimDist) * 0.085 * rimClump * smoothstep(0.62, 0.92, rSphere);
    float outerFade = exp(-max(0.0, rSphere - 0.94) * 7.2) * 0.08 * rimClump * smoothstep(0.84, 1.02, rSphere);
    float ambientBloom = (coreBloom + (rimSheen + outerFade) * haloLOD) * edgeWindow;

    float audioBoost = 1.0 + u.audioLevel * 0.18;

    // -------------------------------------------------------------------------
    // 6. Dark Mode (100% Unchanged) & Light Mode (Denser Blue Core Particles)
    // -------------------------------------------------------------------------
    float4 darkOut = float4(0.0);
    if (u.isDark > 0.001) {
        float rawLight = (coreEnergy * 0.94 + sparkCore * 1.56 + sparkHalo * 0.72 + ambientBloom)
                       * u.intensity * audioBoost * edgeWindow;

        // Preserved Dark Mode palette verbatim:
        float3 iceHalo   = float3(0.50, 0.73, 1.00);
        float3 iceSilver = float3(0.82, 0.92, 1.00);
        float3 hotWhite  = float3(1.00, 1.00, 1.00);

        float hotMask = smoothstep(0.64, 1.65, coreEnergy * 0.95 + sparkCore * 1.44);
        float midMask = smoothstep(0.08, 0.70, coreEnergy * 0.88 + sparkCore + sparkHalo * 0.82);

        float3 col = mix(iceHalo, iceSilver, midMask);
        col = mix(col, hotWhite, hotMask);

        float lum = clamp(rawLight / (1.0 + 0.34 * rawLight), 0.0, 1.0);

        float3 premulRGB = col * lum;
        float alpha = clamp(max(premulRGB.r, max(premulRGB.g, premulRGB.b)), 0.0, 1.0);
        alpha *= smoothstep(0.001, 0.007, alpha) * edgeWindow;
        premulRGB = min(premulRGB * edgeWindow, float3(alpha));
        darkOut = float4(premulRGB, alpha);
    }

    float4 lightOut = float4(0.0);
    if (u.isDark < 0.999) {
        // Light Mode ONLY: richer azure/cobalt/sapphire blue palette over warm ivory paper (#F6F2E9)
        // plus denser crisp blue micro-particles right inside the central core.
        float3 mistBlue     = float3(0.22, 0.54, 0.93); // Airy luminous azure mist
        float3 sparkAzure   = float3(0.05, 0.36, 0.84); // Crisp vibrant azure teardrops & contour
        float3 sparkSapph   = float3(0.04, 0.20, 0.62); // Deep sapphire spark ridges (never muddy/black)
        float3 jewelCore    = float3(0.05, 0.34, 0.82); // Rich royal-cerulean heart
        float3 coreBeadBlue = float3(0.02, 0.24, 0.72); // Dense crisp cobalt-blue central particles
        float3 coreSparkHi  = float3(0.28, 0.66, 0.99); // Bright luminous azure glints inside the core

        float2 lightCoreParticles = lightModeCoreParticleCluster(
            q, ang, r, t * speedLOD, turb, lod, widthLOD, boilRadial
        ) * sphereClip;

        float lightSparkCore = sparkCore + lightCoreParticles.x * 1.15;
        float lightSparkHalo = sparkHalo + lightCoreParticles.y * 0.72;

        float paperMist = (exp(-r * 4.4) * 0.18 + rimSheen * 0.48 + outerFade * 0.35) * haloLOD * edgeWindow;
        float coreVis   = coreEnergy * (0.72 + 0.26 * smoothstep(0.08, 0.38, r));
        float sparkBody = (lightSparkCore * 1.66 + lightSparkHalo * 0.50) * u.intensity * audioBoost;
        float totalVis  = (coreVis * 0.90 + sparkBody + paperMist) * edgeWindow;

        float alpha = clamp(totalVis / (1.0 + 0.35 * totalVis), 0.0, 0.96);

        float sparkMask = smoothstep(0.06, 0.52, lightSparkCore + lightSparkHalo * 0.62);
        float ridgeMask = smoothstep(0.28, 1.08, lightSparkCore * 1.28);
        float3 col = mix(mistBlue, sparkAzure, sparkMask);
        col = mix(col, sparkSapph, ridgeMask * 0.80);

        float heartZone = smoothstep(0.32, 1.50, coreEnergy) * exp(-r * r * 8.2);
        float veinGlow  = smoothstep(0.46, 0.86, boil) * exp(-r * r * 12.0);
        float beadMask  = smoothstep(0.16, 1.05, lightCoreParticles.x);
        float beadGlint = smoothstep(0.68, 1.55, lightCoreParticles.x);

        col = mix(col, jewelCore, clamp(heartZone * 0.84, 0.0, 0.86));
        col = mix(col, coreBeadBlue, clamp(beadMask * 0.72, 0.0, 0.76));
        col = mix(col, coreSparkHi, clamp((veinGlow * heartZone * 0.62) + (beadGlint * 0.58), 0.0, 0.72));

        alpha = clamp(alpha * (1.0 + (1.0 - lod) * 0.16), 0.0, 0.96);
        alpha *= smoothstep(0.002, 0.011, alpha) * edgeWindow;
        lightOut = float4(col * alpha, alpha);
    }

    return mix(lightOut, darkOut, clamp(u.isDark, 0.0, 1.0));
}
