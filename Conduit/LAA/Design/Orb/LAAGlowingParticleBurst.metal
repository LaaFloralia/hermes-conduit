// LAAGlowingParticleBurst.metal
// Hortensia — Faithful borderless, internally boiling glowing particle burst orb.
// Renders into a transparent MTKView (clearColor 0,0,0,0) with premultiplied alpha
// (one, oneMinusSourceAlpha) over an oversized 2.2x canvas so sparks and wide
// atmospheric bloom dissolve smoothly to alpha = 0.0 well inside quad bounds.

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

// MARK: - Juicy Plump Radial Teardrop / Glowing Droplet Stratum
// Generates luminous, plump teardrop/diamond sparks strictly aligned along radial rays
// with bright droplet heads, slender tapered tails, per-spark bloom halos, and
// individualized outer reach so sparks dissolve organically with zero circular border.
static float2 radialDropletStratum(
    float angle,
    float r,
    float sectorCount,
    float radialSlots,
    float time,
    float seed,
    float baseWidth,        // plump half-width of spark head (0.012..0.036)
    float radialHalfLen,    // radial half-length of spark streak
    float sparsityPower,    // prominence skew (select blazing focal droplets)
    float driftSpeed,       // internal boiling / breathing radial surge
    float innerStart,
    float minReach,
    float maxReach,
    float boilMod
) {
    constexpr float TAU = 6.28318530718;
    float u = fract(angle / TAU + seed * 0.1731) * sectorCount;
    float iu = floor(u);
    float fu = fract(u);

    float coreSum = 0.0;
    float haloSum = 0.0;

    // 3-neighbor angular loop wraps seamlessly across 0 / 2pi
    for (int du = -1; du <= 1; ++du) {
        float sec = fmod(iu + float(du) + sectorCount, sectorCount);
        float s0 = hash21(float2(sec + seed * 31.7, seed * 13.3 + 1.1));
        float s1 = hash21(float2(sec + seed * 47.1, seed * 29.9 + 2.7));

        // Subtle angular wobble & individualized reach per spoke -> zero hard boundary
        float wobbleAng = sin(time * (1.6 + s0 * 2.1) + s1 * TAU) * 0.09;
        float dSec = float(du) + 0.5 + (s0 - 0.5) * 0.76 + wobbleAng - fu;
        float dArc = dSec * (max(r, 0.16) * (TAU / sectorCount));

        // Early reject outside per-spark bloom reach
        if (abs(dArc) > baseWidth * 5.2) {
            continue;
        }

        // Individualized per-spoke dissolution reach (organic feathery silhouette)
        float reachWobble = 1.0 + 0.06 * sin(time * (1.8 + s1 * 1.9) + s0 * TAU);
        float spokeReach = mix(minReach, maxReach, s1) * reachWobble;

        float slotSpeed = driftSpeed * (0.68 + 0.64 * s0);
        float rCoord = r * radialSlots - time * slotSpeed + s1 * 9.0 + boilMod * 0.52;
        float iv = floor(rCoord);
        float fv = fract(rCoord);

        for (int dv = -1; dv <= 1; ++dv) {
            float slot = iv + float(dv);
            float3 h = hash33(float3(sec + seed * 19.1, slot + seed * 11.7, seed * 5.3));

            float prominence = pow(h.z, sparsityPower);
            if (prominence < 0.05) {
                continue;
            }

            // Organic boiling flash/surge (tau_half ~ 0.09-0.14s)
            float lifeFreq = 2.4 + h.y * 4.4;
            float lifeWave = 0.5 + 0.5 * sin(time * lifeFreq + h.x * TAU);
            float life = smoothstep(0.08, 0.92, lifeWave);
            if (life <= 0.004) {
                continue;
            }

            float slotJitter = 0.16 + h.x * 0.68;
            float dSlot = float(dv) + slotJitter - fv;
            float dRad = dSlot / radialSlots;
            float sparkR = r + dRad;

            // Pure monotonic fade per spoke with randomized reach -> ZERO circular shoulder!
            float inMask = smoothstep(innerStart, innerStart + 0.14, sparkR);
            float outMask = 1.0 - smoothstep(spokeReach * 0.56, spokeReach * 1.10, sparkR);
            float env = inMask * outMask;
            if (env <= 0.002) {
                continue;
            }

            // Plump teardrop/diamond geometry:
            // Bright luminous droplet head (dRad ≈ 0) + slender radial comet tail inward (dRad > 0)
            float lenScale = radialHalfLen * (0.68 + 0.82 * h.y) * (0.78 + 0.45 * clamp(sparkR, 0.0, 1.0));
            float rNorm = dRad / max(lenScale, 0.015);
            // Fuller glowing head toward outer tip, tapered comet tail inward toward core
            float asymR = rNorm > 0.0 ? (rNorm * 0.58) : (rNorm * 1.38);

            // Width is fullest at the droplet head and tapers smoothly down the tail
            float headW = baseWidth * (0.68 + 0.76 * h.z);
            float taper = mix(1.0, 0.36, clamp(max(0.0, asymR) * 0.72, 0.0, 1.0));
            float w = max(0.0035, headW * taper);
            float aNorm = dArc / w;

            // 1) Luminous tapered teardrop body
            float dBody2 = aNorm * aNorm + asymR * asymR;
            float body = exp(-dBody2 * 3.8);

            // 2) Concentrated plump droplet head glow (gives juicy 3D spark mass!)
            float dHead2 = (dArc / (headW * 1.05)) * (dArc / (headW * 1.05))
                         + (dRad / (headW * 1.75)) * (dRad / (headW * 1.75));
            float head = exp(-dHead2 * 2.6) * 0.92;

            // 3) Per-spark luminous bloom halo (the unmistakable icy-white "juice"!)
            float dBloom2 = (dArc / (headW * 3.4)) * (dArc / (headW * 3.4))
                          + (asymR * 0.52) * (asymR * 0.52);
            float bloom = exp(-dBloom2 * 1.55) * 0.44;

            float energy = prominence * life * env;
            coreSum += (body + head) * energy;
            haloSum += bloom * energy;
        }
    }

    return float2(coreSum, haloSum);
}

// MARK: - Lumpy Boiling Core + Jagged Plasma Sub-Blobs + Core Starburst Spikes
static float boilingCoreField(float2 q, float2 dir, float ang, float r, float t, float turb, float boil, float lod) {
    constexpr float TAU = 6.28318530718;

    // 1. Irregular organically-warped core silhouette (reaches r ~ 0.30-0.42)
    float angNoiseA = fbm3(float3(dir * 2.6, t * 1.85)) - 0.5;
    float angNoiseB = gnoise3(float3(dir * 6.4, t * 2.90)) - 0.5;
    float rCore = max(0.0, r
        - angNoiseA * (0.17 * turb)
        - angNoiseB * (0.09 * turb)
        - (boil - 0.5) * (0.15 * turb));

    // Slightly larger proportional core at compact 20-32pt so it anchors strongly
    float coreScale = mix(1.08, 0.90, lod);
    float rc = rCore / coreScale;

    // Granular, filamentous boiling core (breaks up the uniform smooth ball into
    // ragged incandescent plasma clusters & jagged micro-tongues like the reference!)
    float coreGranule = fbm3(float3(q * 9.5, t * 3.1)) * 0.60
                      + gnoise3(float3(q * 17.0, -t * 3.8)) * 0.40;
    float granuleMask = mix(1.0, smoothstep(0.24, 0.78, coreGranule), smoothstep(0.06, 0.34, rc));

    float nucleus = exp(-rc * rc * 18.0) * (1.76 + 0.92 * coreGranule);
    float mantle  = exp(-rc * rc * 9.2) * (0.42 + 0.90 * boil) * (0.42 + 0.84 * granuleMask);

    // 2. Five churning boiling plasma sub-blobs erupting around the core perimeter
    //    (visibly makes the core lumpy & roiling from inside — "内部からグラグラ"!)
    float subBlobs = 0.0;
    for (int i = 0; i < 5; ++i) {
        float fi = float(i);
        float aBlob = fi * 1.256637 + sin(t * (1.7 + fi * 0.41) + fi * 2.3) * 0.62 * turb;
        float rBlob = (0.12 + 0.11 * (0.5 + 0.5 * sin(t * (2.6 + fi * 0.53) + fi * 1.7))) * coreScale;
        float2 blobPos = float2(cos(aBlob), sin(aBlob)) * rBlob;
        float d2 = dot(q - blobPos, q - blobPos);
        float blobR = (0.072 + 0.030 * sin(t * (3.1 + fi * 0.6) + fi)) * coreScale;
        subBlobs += exp(-d2 / max(0.0025, blobR * blobR)) * (0.42 + 0.36 * coreGranule);
    }

    // 3. Dense radial plasma spikes exploding directly out of the core into r = 0.12..0.64
    float spikes = 0.0;
    for (int layer = 0; layer < 2; ++layer) {
        float N = (layer == 0) ? mix(22.0, 52.0, lod) : mix(36.0, 96.0, lod);
        float u = fract(ang / TAU + float(layer) * 0.293) * N;
        float iu = floor(u);
        float fu = fract(u);

        for (int du = -1; du <= 1; ++du) {
            float sec = fmod(iu + float(du) + N, N);
            float h0 = hash21(float2(sec, float(layer) * 19.3 + 4.1));
            float h1 = hash21(float2(sec * 1.9 + 7.2, float(layer) * 37.1 + 5.7));

            float center = 0.5 + (h0 - 0.5) * 0.70;
            float dTheta = abs(float(du) + center - fu);
            float w = mix(0.28, 0.16, lod) * (0.60 + 0.72 * h1);
            float cross = smoothstep(w, 0.0, dTheta);
            if (cross <= 0.001) continue;

            float surge = 0.5 + 0.5 * sin(t * (2.9 + h0 * 4.4) + h1 * TAU);
            float spikeLen = mix(0.26, 0.64, h1 * (0.50 + 0.50 * surge)) * (0.88 + 0.24 * turb) * coreScale;
            float rr = r / max(spikeLen, 0.14);
            // Granular break-up along each core spike -> sparkly living texture, never flat cone
            float spikeBreak = 0.45 + 0.55 * gnoise3(float3(dir * (5.5 + h0 * 3.0), r * 8.0 - t * 3.2));
            float radialFall = smoothstep(1.0, 0.12, rr) * smoothstep(0.03, 0.14, r);
            float weight = mix(0.24, 1.40, pow(h0, 2.0)) * (0.46 + 0.54 * surge) * spikeBreak;
            spikes += cross * radialFall * weight;
        }
    }

    return (nucleus + mantle + subBlobs + spikes * 0.85) * (0.94 + 0.12 * sin(t * 3.1 + boil * 2.5));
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

    // Organic internal centroid wobble (~2.4% of logical radius, measured from ref video)
    float2 coreDrift = float2(
        sin(t * 2.13) * 0.019 + sin(t * 3.71 + 1.40) * 0.012 + cos(t * 5.19 + 0.3) * 0.005,
        cos(t * 1.87 + 0.60) * 0.019 + cos(t * 3.29 + 2.10) * 0.012 + sin(t * 4.83) * 0.005
    ) * turb;

    float radiusScale = max(0.45, u.burstRadius + u.audioLevel * 0.10);
    float2 qBase = (p - coreDrift) / radiusScale;
    float rBase = length(qBase);

    // -------------------------------------------------------------------------
    // 1. 3D Spherical Boiling Domain Warp ("内部からグラグラするかんじ")
    // -------------------------------------------------------------------------
    float zSphere = sqrt(max(0.0, 1.18 - min(1.18, rBase * rBase * 0.85)));
    float3 sp = float3(qBase, zSphere);

    float2 warpXY = float2(
        fbm3(sp * 2.30 + float3(0.0, 0.0, -t * 1.55)) - 0.5,
        fbm3(sp * 2.30 + float3(5.7, 2.3, -t * 1.55)) - 0.5
    );
    float wobbleDecay = exp(-rBase * 0.72);
    float2 q = qBase + warpXY * (0.105 * turb * wobbleDecay);

    float r = length(q);
    float2 dir = q / max(r, 1e-4);
    float ang = atan2(dir.y, dir.x);

    // Smooth 3D volumetric boiling field marching through spherical Z depth
    float boilA = fbm3(float3(q * 3.0, zSphere * 2.3 - t * 2.00));
    float boilB = gnoise3(float3(q * 5.6, zSphere * 3.5 + t * 2.60));
    float boil  = boilA * 0.64 + boilB * 0.36;

    // -------------------------------------------------------------------------
    // 2. Lumpy Boiling Incandescent Core
    // -------------------------------------------------------------------------
    float coreEnergy = boilingCoreField(q, dir, ang, r, t, turb, boil, lod);

    // -------------------------------------------------------------------------
    // 3. Multi-Population Plump Glowing Radial Particle Burst
    // -------------------------------------------------------------------------
    // Thicken sparks gracefully at compact 20-32pt and slightly in Light Mode for paper clarity.
    float widthLOD = mix(1.62, 1.0, lod) * mix(1.18, 1.0, u.isDark);
    float boilRadial = (boil - 0.5) * 1.10 * turb;
    float speedLOD = mix(0.75, 1.0, lod);

    // Population 1: Plump Blazing Hero Diamond/Teardrop Sparks (the juicy focal gems!)
    float2 sHero = radialDropletStratum(
        ang, r,
        mix(16.0, 34.0, lod),    // sectors
        mix(3.0, 4.2, lod),      // radial strata
        t * speedLOD, 1.0,
        0.022 * widthLOD,        // PLUMP glowing teardrop width
        0.070 * mix(1.16, 1.0, lod),
        1.90,                    // stronger sparkle variance across teardrops
        0.46,
        0.20, 0.84, 1.12,        // extends generously out to r ~ 0.84..1.12, zero hard rim!
        boilRadial
    );

    // Population 2: Rich Mid-Field Glowing Energy Droplets (fills the 3D volume!)
    float2 sMid = radialDropletStratum(
        ang + 0.097, r,
        mix(30.0, 84.0, lod),
        mix(4.4, 7.0, lod),
        t * 1.12 * speedLOD, 2.0,
        0.0135 * widthLOD,
        0.046 * mix(1.14, 1.0, lod),
        1.48,
        0.74,
        0.16, 0.78, 1.14,
        -boilRadial * 0.82
    );

    // Population 3: Dense Outer Sparkle Field & Razor-Fine Crystalline Wisps
    float2 sOuter = radialDropletStratum(
        ang - 0.143, r,
        mix(46.0, 144.0, lod),
        mix(5.6, 9.6, lod),
        t * 1.24 * speedLOD, 3.0,
        0.0078 * widthLOD,
        0.050 * mix(1.12, 1.0, lod),
        1.35,
        -0.30,                   // subtle counter-boil gives 3D depth parallax
        0.24, 0.78, 1.20,        // wide randomized reach -> completely borderless dense sparkles!
        boilRadial * 0.92
    );

    // Population 4: Dense Inner Supernova Spark Shower hugging the boiling core
    float2 sInner = radialDropletStratum(
        ang + 0.211, r,
        mix(34.0, 82.0, lod),
        mix(5.8, 9.4, lod),
        t * 1.38 * speedLOD, 4.0,
        0.0105 * widthLOD,
        0.036 * mix(1.14, 1.0, lod),
        1.25,
        0.88,
        0.10, 0.56, 0.86,
        boilRadial * 1.05
    );

    float sparkCore = sHero.x * 1.95 + sMid.x * 1.32 + sOuter.x * 0.95 + sInner.x * 0.98;
    float sparkHalo = sHero.y * 1.35 + sMid.y * 0.85 + sOuter.y * 0.62 + sInner.y * 0.58;

    // -------------------------------------------------------------------------
    // 4. Pure Monotonic Exponential Atmospheric Halo (Zero Plateau / Zero Shoulder!)
    // -------------------------------------------------------------------------
    float midGlow   = exp(-r * 2.85) * 0.28 * (0.86 + 0.26 * boilA);
    float outerGlow = exp(-r * 1.78) * 0.26 + exp(-r * r * 0.82) * 0.06;
    float haloLOD   = mix(0.74, 1.0, lod);
    float ambientBloom = (midGlow + outerGlow) * haloLOD * edgeWindow;

    float audioBoost = 1.0 + u.audioLevel * 0.18;

    // -------------------------------------------------------------------------
    // 5. Dark Mode & Light Mode Premultiplied RGBA Output
    // -------------------------------------------------------------------------
    float4 darkOut;
    {
        float rawLight = (coreEnergy * 0.92 + sparkCore * 1.54 + sparkHalo * 0.76 + ambientBloom)
                       * u.intensity * audioBoost * edgeWindow;

        // Spectral color ramp matched to measured reference B/R ratios:
        // luminous cool-blue halo (1.42), crisp ice-silver sparks (1.26), hot incandescent white core (1.00)
        float3 iceHalo   = float3(0.50, 0.73, 1.00);
        float3 iceSilver = float3(0.82, 0.92, 1.00);
        float3 hotWhite  = float3(1.00, 1.00, 1.00);

        float hotMask = smoothstep(0.68, 1.72, coreEnergy * 0.92 + sparkCore * 1.42);
        float midMask = smoothstep(0.08, 0.72, coreEnergy * 0.86 + sparkCore + sparkHalo * 0.85);

        float3 col = mix(iceHalo, iceSilver, midMask);
        col = mix(col, hotWhite, hotMask);

        // Radiant filmic rolloff: preserves granular boiling core texture while sparks pop pure white
        float lum = clamp(rawLight / (1.0 + 0.34 * rawLight), 0.0, 1.0);

        float3 premulRGB = col * lum;
        float alpha = clamp(max(premulRGB.r, max(premulRGB.g, premulRGB.b)), 0.0, 1.0);
        alpha *= smoothstep(0.001, 0.007, alpha) * edgeWindow;
        premulRGB = min(premulRGB * edgeWindow, float3(alpha));
        darkOut = float4(premulRGB, alpha);
    }

    float4 lightOut;
    {
        // Light Mode over warm ivory paper (#F6F1EA): ZERO dark disc, ZERO black splat,
        // ZERO invisible white hole! Luminous jewel-cerulean & electric-teal boiling core
        // with high-contrast sapphire radial teardrop sparks fading smoothly to alpha = 0.
        float3 mistAqua     = float3(0.26, 0.68, 0.84); // Airy luminous glacier mist
        float3 sparkCerul   = float3(0.04, 0.46, 0.68); // Crisp vibrant cerulean teardrops
        float3 sparkDeep    = float3(0.04, 0.26, 0.46); // Crisp sapphire spark ridges (never black)
        float3 jewelCore    = float3(0.06, 0.56, 0.76); // Contrast-carrying luminous electric-teal heart
        float3 coreFilam    = float3(0.32, 0.82, 0.95); // Bright boiling aqua filaments threaded inside heart

        float paperMist = (exp(-r * 2.95) * 0.22 + exp(-r * 1.85) * 0.10) * haloLOD * edgeWindow;
        float coreVis   = coreEnergy * (0.72 + 0.28 * smoothstep(0.10, 0.42, r));
        float sparkBody = (sparkCore * 1.56 + sparkHalo * 0.52) * u.intensity * audioBoost;
        float totalVis  = (coreVis * 0.92 + sparkBody + paperMist) * edgeWindow;

        float alpha = clamp(totalVis / (1.0 + 0.36 * totalVis), 0.0, 0.96);

        float sparkMask = smoothstep(0.06, 0.55, sparkCore + sparkHalo * 0.68);
        float ridgeMask = smoothstep(0.32, 1.15, sparkCore * 1.25);
        float3 col = mix(mistAqua, sparkCerul, sparkMask);
        col = mix(col, sparkDeep, ridgeMask * 0.78);

        // Luminous jewel-teal heart with churning bright aqua plasma veins:
        // strong ~5:1 contrast on #F6F1EA ivory AND unmistakably glowing living energy!
        float heartZone = smoothstep(0.35, 1.55, coreEnergy) * exp(-r * r * 7.5);
        float veinGlow  = smoothstep(0.50, 0.88, boil) * exp(-r * r * 11.0);
        col = mix(col, jewelCore, clamp(heartZone * 0.86, 0.0, 0.88));
        col = mix(col, coreFilam, clamp(veinGlow * heartZone * 0.78, 0.0, 0.72));

        alpha = clamp(alpha * (1.0 + (1.0 - lod) * 0.14), 0.0, 0.96);
        alpha *= smoothstep(0.002, 0.011, alpha) * edgeWindow;
        lightOut = float4(col * alpha, alpha);
    }

    return mix(lightOut, darkOut, clamp(u.isDark, 0.0, 1.0));
}
