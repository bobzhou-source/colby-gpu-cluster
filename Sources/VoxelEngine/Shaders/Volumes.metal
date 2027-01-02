#include "Layout.h"
// Shared by Volumes, Water and Weather: the constants of one frame and the pixel lattice all three draw on.
#ifndef FX_COMMON
#define FX_COMMON
struct FxAir {                              // Volumes.swift fills this. Colours 0...1 encoded sRGB, wind in world units per second
  float4 sun, sunColour, ambient, mist;     // w: night, overcast, wet, snow
  float4 weather;                           // wind x, y, rain, snowfall
  float4 clock;                             // seconds, flash, ash, _. A clock that stands still gives the same picture again: that is how motion is reduced
  float4 view;                              // target width, height; art pixel in projected units; art pixel in target pixels
};
static inline uint fxMix(uint h) { h ^= h >> 16; h *= 0x7FEB352Du; h ^= h >> 15; h *= 0x846CA68Bu; return h ^ (h >> 16); }
static inline uint fxHash(int2 c, uint salt) { return fxMix(uint(c.x) * 0x9E3779B1u ^ fxMix(uint(c.y) * 0x85EBCA77u + salt)); }
static inline float4 fxUnit(uint h) { return float4(h & 255, (h >> 8) & 255, (h >> 16) & 255, h >> 24) / 256; }
static inline float fxBayer(int2 c) { return (float((0x5D7F91B36E4CA280ul >> ulong(((c.y & 3) * 4 + (c.x & 3)) * 4)) & 15ul) + 0.5) / 16; }
static inline float3 fxRGB(uint c) { return float3((c >> 16) & 255, (c >> 8) & 255, c & 255) / 255; }
// The art pixel under a target pixel, and back. At fit that is the target pixel itself; at street it is the models' own lattice.
static inline int2 fxCell(float2 at, constant Frame& F) { int2 P = int2(at) * F.origin.z + F.origin.xy;
  return F.cam.w > 0 ? int2(floor(((float2(P) + 0.5) * F.cam.z + F.cam.xy) / F.cam.w)) : P / F.origin.z; }
static inline float fxPitch(constant Frame& F) { return F.cam.w > 0 ? F.cam.w : F.cam.z * float(F.origin.z); }
static inline float2 fxPoint(float2 cell, constant Frame& F) { return F.cam.w > 0 ? cell * F.cam.w : cell * fxPitch(F) + F.cam.xy; } // projected units
static inline float2 fxCellAt(float2 projected, constant Frame& F) { return (F.cam.w > 0 ? projected : projected - F.cam.xy) / fxPitch(F); }
static inline float2 fxPixel(float2 projected, constant Frame& F) { return ((projected - F.cam.xy) / F.cam.z - float2(F.origin.xy)) / float(F.origin.z); }
static inline float4 fxClip(float2 pixel, constant FxAir& A) { return float4(pixel.x / A.view.x * 2 - 1, 1 - pixel.y / A.view.y * 2, 0, 1); }
static inline bool fxInside(float2 pixel, constant FxAir& A) { return all(pixel >= 0) && all(pixel < A.view.xy); }
// Every sample of a target pixel. Edges are softened by how many samples a thing covers, exactly like the models' own.
static inline float4 fxDepths(float2 at, constant Frame& F, device const Ray* kept, device const Ray* layer, device const ushort* tiles) {
  uint2 P = uint2(int2(at) * F.origin.z + F.origin.xy); if (F.origin.z == 1) return seenAt(P, F, kept, layer, tiles).s;
  return float4(seenAt(P, F, kept, layer, tiles).s, seenAt(P + uint2(1, 0), F, kept, layer, tiles).s, seenAt(P + uint2(0, 1), F, kept, layer, tiles).s, seenAt(P + 1, F, kept, layer, tiles).s); }
static inline float fxOpen(float4 depths, float s) { return dot(float4(depths <= s), 0.25); }
static inline float3 fxLight(constant FxAir& A, float3 n) { return A.ambient.xyz * (0.75 + 0.25 * n.z) + A.sunColour.xyz * max(0.0, dot(n, A.sun.xyz)); }
#endif

struct FxPlume { float4 box; uint4 run; float4 body; float4 ramp[6]; }; // projected bounds | first puff, count, 1 = lit by the sky, 2 = a cone of light | strength, opacity steps, grit, where a cone is stopped | dark to bright
struct FxPuff { float4 at; float4 heat; };   // projected x, y, place on the view ray in texels, projected radius | density, brightness, lean x, y. A cone: lamp, radius | reach, radius there, world texels
struct FxPlumeV { float4 at [[position]]; uint plume [[flat]]; };

vertex FxPlumeV fxPlumeVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], constant FxAir& A [[buffer(5)]], device const FxPlume* plumes [[buffer(6)]]) {
  float4 b = plumes[i].box; float2 p = fxPixel(float2(v & 1 ? b.z : b.x, v & 2 ? b.w : b.y), F); p = v & 1 ? float2(ceil(p.x) + 1, p.y) : float2(floor(p.x) - 1, p.y);
  p.y = v & 2 ? ceil(p.y) + 1 : floor(p.y) - 1; return { fxClip(p, A), i }; }

// A lamp's cone: the lit air this pixel looks through, and the patch where the cone lands on what stands behind it. Light is added; it never covers.
static float4 fxCone(device const FxPlume& U, FxPuff f, float2 p, int2 cell, float4 depths) {
  float3 V = float3(1, 1, RISE), from = float3(groundOf(p), 0) - f.at.xyz, D = f.heat.xyz; float a = dot(V, V), b = dot(V, D), c = max(1.0, dot(D, D)), d = dot(V, from), e = dot(D, from), den = a * c - b * b;
  float limit = min(1.0, U.body.w + f.heat.w / sqrt(c)), light = 0, core = 0;
  float u = den > a * c * 1e-3 ? (a * e - b * d) / den : 0; // where the view ray passes closest to the axis
  if (u >= 0 && u <= limit) { float s = (b * u - d) / a, r = mix(f.at.w, f.heat.w, u); float3 off = from + V * s - D * u; float k = 1 - dot(off, off) / (r * r);
    if (k > 0) { float fade = (1 - u) * (1 - u); light = k * fade * (0.45 + 0.55 * k) * fxOpen(depths, s); core = k * fade; } }
  float3 seen = from + V * depths.x; float v = dot(seen, D) / c;
  if (v > 0.03 && v <= limit) { float r = mix(f.at.w, f.heat.w, v); float3 off = seen - D * v; float k = 1 - dot(off, off) / (r * r); if (k > 0) light += k * (2 - k) * (1 - v) * 0.9; }
  float dither = fxBayer(cell) - 0.5; light = floor(min(light, 1.3) * 10 + dither + 0.5) / 10; if (light <= 0) discard_fragment();
  float3 tint = mix(U.ramp[2].rgb, U.ramp[4].rgb, saturate(core)); return float4(tint * light, light * 0.25) * U.body.x; }

// A pair of smooth, signed fields. Sample in the moving fluid's coordinates, never in screen pixels.
// One channel bends the current; the other cuts through it. Only the final silhouette and tones are quantised.
static inline float2 fxEddy(float2 p, uint seed) {
  int2 k = int2(floor(p)); float2 f = fract(p); f = f * f * (3 - 2 * f);
  uint h = uint(k.x) * 0x9E3779B1u + uint(k.y) * 0x85EBCA77u + seed;
  float2 a = mix(fxUnit(fxMix(h)).xy, fxUnit(fxMix(h + 0x9E3779B1u)).xy, f.x);
  h += 0x85EBCA77u;
  return 2 * mix(a, mix(fxUnit(fxMix(h)).xy, fxUnit(fxMix(h + 0x9E3779B1u)).xy, f.x), f.y) - 1;
}
static inline float2 fxCurrent(float2 q, float t, uint seed) {
  float2 roll = fxEddy(q - float2(0, t), seed);
  return roll + 0.44 * fxEddy(q * 2.43 + roll.yx * 0.82 - float2(0.29, 2.91) * t, seed ^ 131u);
}

// Mirrors Plume.Style. The crown and the sun's view of it share the same ragged footprint.
enum FxStyle { fxClassic, fxFlow, fxSpark, fxTrail, fxWhirl, fxSpout, fxMolten,
               fxRainBank, fxThunder, fxSnowBank, fxSoot, fxSeedBank, fxStray, fxTemper, fxEmberBank, fxEtch, fxSolder };
// Lay the nearer curl over the farther one; comparing distances to their centres would leave straight seams.
// The little cap and the narrow crescent underneath are both round, even where several curls overlap.
static inline void fxCurl(thread float2& hit, float2 p, float2 centre, float radius, float tint, float ripple) {
  float2 v = p - centre;
  if (dot(v, v) >= radius * radius * (1 + ripple)) return;
  float2 d = v / radius, cap = d - float2(-0.48, 0.78), mid = d - float2(-0.1, 0.16);
  float shade = dot(cap, cap) < 0.39 + ripple ? 1 : dot(mid, mid) > 0.98 + ripple ? -1 : 0;
  hit = float2(1, tint + shade);
}

// One continuous span per column, like the city's overlapping stepped cloud stamp.
// Return distance inside the silhouette and a palette tone. The sun sees the same
// shoulders from above; only the picture has a belly, a shaded shelf and a lit rim.
static inline float2 fxBank(float2 q, float clock, uint seed, uint style, bool shadow) {
  float t = clock * (style == fxStray ? 0.24 : 0.14);
  float crown = style == fxThunder ? 1.18 : style == fxTemper ? 0.48 : style == fxSoot ? 0.53 :
                style == fxEmberBank ? 0.97 : style == fxRainBank ? 0.67 : style == fxSolder ? 0.61 : 0.82;
  float width = style == fxStray ? 0.7 : style == fxSeedBank ? 0.82 : style == fxSoot ? 1.08 : 0.96;
  float x = q.x / width, y = shadow ? q.y : q.y / crown;
  if (abs(x) >= 1.1 || (!shadow && (y < -0.28 || y > 1.04))) return float2(-1, 0);
  float2 roll = fxEddy(float2(x * 6.3, t), seed ^ 19u);
  float span = sqrt(max(0.0, 1 - x*x / 1.21));
  float top = 0.05 + span * 0.26;
  for (int i = -2; i <= 2; i++) {
    float side = abs(float(i)), column = float(i) * 0.38;
    if (abs(x - column) > 0.51) continue;
    float2 swell = fxEddy(float2(float(i) * 3.7, t), seed);
    float size = 0.43 - side * 0.084 + 0.035 * swell.y;
    float dx = (x - column - 0.04 * swell.x) / size;
    float height = 0.81 - 0.20 * side + 0.105 * swell.y;
    top = max(top, 0.05 + height * sqrt(max(0.0, 1 - dx*dx)));
  }
  top += span * roll.y * (style == fxSnowBank ? 0.031 : 0.054);
  if (shadow) return float2(0.48 * span + 0.55 * top - abs(y), 0);
  float bottom = 0.05 - span * (0.23 + 0.046 * roll.x);
  float rim = top - y, base = y - bottom;
  float shade = base < 0.075 ? 1 : base < 0.18 + 0.045 * roll.y ? 2 :
                rim < 0.066 ? 5 : rim < 0.17 + 0.06 * roll.x ? 4 : 3;
  if (style == fxEmberBank || style == fxSolder) shade = min(5.0, shade + (x*x + y*y < 0.39 + 0.19 * roll.x ? 2 : 0));
  return float2(min(min(rim, base), 1.1 - abs(x)), shade);
}

// Each birth keeps its own winding path until it disperses. Three shrinking curls separate at the tip.
static inline float2 fxSmoke(float2 q, float t, uint seed, float lean, float aspect, float start) {
  float2 roll = fxCurrent(q * float2(2.8, 4.6), t, seed);
  float2 hit = float2(-1, 0);
  float cycle = t + fxUnit(seed).x;
  for (int i = 4; i >= 0; i--) {
    float life = (fract(cycle) + float(i)) * 0.2;
    float4 h = fxUnit(fxHash(int2(int(floor(cycle)) - i, 0), seed));
    float size = mix(start * 0.69, 0.59, life) * (0.77 + 0.43 * h.w);
    size *= 0.04 + 0.96 * min(smoothstep(0.0, 0.18, life), 1 - smoothstep(0.63, 1.0, life));
    float2 at = float2((h.x - 0.5) * (0.23 + life * 0.58) + lean * life * life, life);
    float2 d = (q - at) / float2(1, aspect) - roll * size * 0.13;
    float spread = 0.74 + 2.8 * smoothstep(0.60, 1.0, life);
    if (abs(d.y) > (1.0 + spread) * size) continue;
    float tone = 1 + floor(life * 3.9);
    float2 arm = float2(h.z - 0.5, 0.65 + h.y * 0.22) * size * spread;
    float ripple = roll.y * 0.1;
    fxCurl(hit, d, arm, size * (0.48 + 0.22 * h.x), tone + 0.5, ripple);
    fxCurl(hit, d, float2(-arm.y, arm.x), size * 0.52, tone, ripple);
    fxCurl(hit, d, float2(arm.y, -arm.x), size * (0.38 + 0.29 * h.y), tone, ripple);
    fxCurl(hit, d, float2(0), size * 0.84, tone, ripple);
  }
  return hit;
}

static inline float2 fxDust(float2 q, float t, uint seed) {
  float2 hit = float2(-1,0);
  // Squash the rolls against the ground; they spread sideways before they can rise.
  q.y = (q.y + 0.036) * 1.72;
  if (abs(q.y) > 0.46 || abs(q.x) > 1.35) return hit;
  float cycle = t + fxUnit(seed).w;
  for (int i = -3; i <= 3; i++) {
    float birth = cycle + 0.57 * float(i), life = fract(birth);
    float4 h = fxUnit(fxHash(int2(i, int(floor(birth))), seed));
    float2 at = float2(float(i) * (0.19 + life * 0.123) + (h.x - 0.5) * 0.15, h.y * 0.16 + life * 0.14 - 0.12);
    float size = (0.075 + 0.112 * h.z) * min(smoothstep(0.0, 0.25, life), 1 - smoothstep(0.57, 1.0, life));
    if (abs(q.x - at.x) > 1.6 * size) continue;
    fxCurl(hit, q, at - float2(0.87, 0.32) * size, size * 0.61, 3, 0);
    fxCurl(hit, q, at, size, 2 + step(0.5,h.w), 0);
    hit.y = max(2.0, hit.y);
  }
  return hit;
}

// Density and heat in the flame's own rising frame. Both the tile pass and the tall fires use this field.
static inline float2 fxLick(float x, float y, float t, uint seed, float lean, bool trail) {
  float2 curl = fxCurrent(float2(x * 2.5, y * (trail ? 6.4 : 3.9)), t * 3.1, seed);
  float u = x - y * (lean * y + curl.x * (trail ? 0.24 : 0.56));
  float tongues = fxEddy(float2(u * 5.2, y * (trail ? 8.6 : 3.1) - t * 2.7), seed + 7u).x;
  float d = 0.91 - abs(u) - y * 1.02 + 0.33 * curl.y + 0.31 * tongues;
  d = min(d, (y + (trail ? 0.01 : 0.14) - 0.085 * u*u + 0.06 * curl.x) * 4);
  float heat = d * 4.5 + 1.5 - 2.15 * y + 0.65 * curl.x;
  return float2(d, heat);
}

// One field per quad instead of summing kernels. run.z = Kind + 3, run.w = seed;
// body = strength, speed, burst age, style. at/heat = projected endpoints, depth and radius.
static float4 fxField(device const FxPlume& U, FxPuff f, float2 p, int2 cell, float4 depths, constant FxAir& A) {
  uint seed = fxMix(U.run.w), kind = U.run.z - 3, style = uint(U.body.w);
  float4 h = fxUnit(seed); float t = A.clock.x * U.body.y * (0.83 + 0.34 * h.x), age = U.body.z;
  float2 delta = p - f.at.xy, axis = f.heat.xy - f.at.xy;
  float r = f.at.w, end = max(0.08, f.heat.w), len = max(0.1, length(axis));
  float2 dir = axis / len;
  float y = dot(delta, dir) / len, x = dot(delta, float2(-dir.y, dir.x));
  float wind = clamp((A.weather.x - A.weather.y) * 0.48, -0.72, 0.72);
  float tone = 0, a = 1, front = r, u = saturate(y);
  float3 light = min(1.03, fxLight(A, float3(0, 0, 1)));
  if (kind == 7) {
    // Quantize to whole art cells even at street zoom. Zoom thins the ink,
    // not the lobes: reducing their radii independently tore the bank apart.
    float grain = A.view.z * max(1.0, round(r / (28 * A.view.z)));
    float2 q = floor(delta / grain + 0.5) * (grain / r) * float2(1, -1);
    float2 bank = fxBank(q, A.clock.x, seed, style, false);
    float edge = mix(0.16, 0.045, U.body.x);
    if (bank.x <= edge * fxBayer(cell)) discard_fragment();
    tone = bank.y;
    if (style == fxEmberBank || style == fxSolder || style == fxStray) light = mix(light, float3(1), saturate(tone * 0.23));
    float pixel = A.view.z / A.view.w;
    a = mix(0.32, 0.72, smoothstep(0.07, 0.45, pixel)) * sqrt(U.body.x);
    front = r * 0.6; u = 0;
  } else if (kind == 4) {
    if (y < -0.24 || y > 1.42) discard_fragment();
    light = 1;
    if (style == fxSpark) {
      float2 q = float2(x / r * 1.75, y * 4 - t * 3);
      float4 bit = fxUnit(fxHash(int2(floor(q)), seed));
      float2 d = abs(fract(q) - (0.25 + 0.5 * bit.xy));
      if (y < 0 || y > 1 || abs(x / r - wind*y) > 1.05 || bit.z < y * 0.62 || any(d > float2(0.24, 0.33))) discard_fragment();
      tone = 1.2 + bit.w * 4 - y; front = r * 1.45;
    } else {
      float2 lick = fxLick(x/r, y, t, seed, style == fxTrail ? 0 : wind, style == fxTrail);
      if (lick.x < 0) {
        float2 q = float2(x/r * 4 - wind*y, y * (style == fxTrail ? 18 : 9) - t * 5);
        float4 coal = fxUnit(fxHash(int2(floor(q)), seed));
        if (y < 0.18 || coal.z < 0.963 || abs(x/r) > 1.12 || any(abs(fract(q) - (0.2 + 0.6 * coal.xy)) > float2(0.15, 0.19))) discard_fragment();
        tone = 4 - 2 * y; a = saturate(2.84 - 2 * y);
      } else { tone = lick.y; front *= 0.5 + saturate(lick.x); }
    }
    if (style == fxTrail) front *= smoothstep(0.08, 0.23, y);
    if (age >= 0) a *= 1 - age*age;
  } else if (kind == 3 && style >= fxWhirl && style <= fxMolten) {
    if (y < -0.19 || y > 1.16) discard_fragment();
    float v = x / end, spin = t * (1.4 + h.z);
    float sway = fxEddy(float2(y * 2.1, t * 0.34), seed).x;
    float waist = v - 0.26 * sway * (0.28 + u) - (h.y - 0.5) * u * 0.41;
    float flare = 0.05 + 0.58 * h.w;
    float radius = mix(r / end, 0.71 + 0.26 * h.x, u * (flare + (1 - flare) * u));
    float az = waist / radius, band = y * (5.3 + h.w * 2.3) - 0.31 * az + 0.145 * az * az - spin * 0.38;
    float2 roll = fxCurrent(float2(az * 1.8 + spin, band * 1.8), t * 0.29, seed);
    float turn = fract(band + roll.x * 0.16), lip = 0.13 * (1 - abs(2 * turn - 1));
    float wall = min(0.9 + lip + 0.16 * roll.y - abs(az), (1.06 - y - 0.09 * az * az + 0.065 * roll.x) * 7);
    float2 skirt = fxDust(float2(v, y * len / end), t * 0.72, seed + 53u);
    if (skirt.x > 0 && (wall < 0 || y < 0.04)) {
      tone = skirt.y; front = end * 0.7;
    } else if (wall > 0 && y >= 0) {
      tone = 2.6 - az * 1.6 + roll.y + (turn < 0.16 ? -1.65 : turn > 0.78 ? 1.45 : 0);
      if (wall < 0.13 && az > 0) tone = 0; front = radius * end;
    } else {
      float2 q = float2(v * 9 + spin, y * 15 - t * 2.2); float4 grit = fxUnit(fxHash(int2(floor(q)), seed));
      if (abs(v) > 1.17 || y < -0.08 || y > 0.84 || grit.w < 0.8 + y * 0.18 || any(abs(fract(q) - (0.25 + 0.5 * grit.xy)) > 0.16)) discard_fragment();
      tone = style == fxWhirl ? grit.z * 2 : 5;
    }
    if (style == fxMolten) light = 1;
  } else if (kind == 0 || kind == 1) {
    if (y < -0.04 || y > 1.18) discard_fragment();
    float2 face = fxSmoke(float2(x/end, y), t * 2.85, seed, wind, min(0.53, end / len), r / end);
    if (face.x <= 0) discard_fragment();
    tone = face.y + (kind == 1 ? 1 : 0); front = mix(r, end, u);
    if (age >= 0) a *= 1 - age;
  } else if (kind == 3) {
    float life = max(0.0, age), radius = mix(r, max(r, end), age < 0 ? 1.0 : sqrt(life));
    float2 q = (delta - axis * (age < 0 ? 0.16 : life * 0.42)) * float2(1,-1) / radius;
    float2 face = fxDust(q, t * 1.33 + life, seed);
    if (face.x <= 0) discard_fragment();
    tone = face.y; front = radius; a = 1 - life*life;
  } else if (kind == 5 && age >= 0) {
    float life = max(0.0, age), radius = mix(r, max(r, end), age < 0 ? 1.0 : sqrt(life));
    float2 q = (delta - axis * (age < 0 ? 0.36 : life)) / radius;
    q.y *= 1.05;
    float2 eddy = fxCurrent(q * 2.6, t * 1.45, seed);
    float d = 0.89 - length(q + 0.28 * eddy) + eddy.y * 0.32 - life * 0.33;
    tone = 2.3 - 1.6*q.y + 1.7*eddy.x; a = (d < 0.12 ? 0.36 : d < 0.34 ? 0.76 : 1) * (1 - life*life);
    if (d < 0) {
      // Sparks carried out ahead of the swelling front.
      float2 grid = q * 4 - eddy * 0.33;
      float4 fleck = fxUnit(fxHash(int2(floor(grid)), seed));
      if (d < -0.48 || fleck.z < 0.62 || any(abs(fract(grid) - (0.25 + 0.5 * fleck.xy)) > 0.16)) discard_fragment();
      tone = 5; a = 1 - life*life;
    }
    light = 1; tone += 0.3;
    front = radius;
  } else if (kind == 2) {
    // A jet opens into a crown. Water swept over its lip hangs for an instant, then falls away.
    if (y < -0.06 || y > 1.27) discard_fragment();
    float width = mix(r, end, u*u*u);
    float2 bend = fxCurrent(float2(x / width * 2.4, y * 5.5), t * 5.4, seed);
    float v = abs(x / width - bend.x * u * 0.4);
    float d = 0.82 - v + bend.y * 0.63 - smoothstep(0.65, 1.19, y) * 0.8;
    if (d <= 0) {
      float span = abs(x / end), fall = 0.44 - y + 0.48 * (1 - span*span);
      float2 q = float2(x / end * 6.2, y * 10 + t * 4.8);
      float4 bead = fxUnit(fxHash(int2(floor(q)), seed));
      if (abs(fall) > 0.26 || span > 1.22 || bead.z < 0.43 || any(abs(fract(q) - (0.2 + 0.6 * bead.xy)) > float2(0.13, 0.21))) discard_fragment();
      tone = 3 + 2 * bead.w; a = 0.93;
    } else { tone = 1.2 + d * 4.1 + bend.x * 1.8; a = d < 0.16 ? 0.42 : 0.93; }
    if (age >= 0) a *= 1 - age;
    light = mix(light, float3(1), 0.38); front = width;
  } else {
    if (y < -0.12 || y > 1.35) discard_fragment();
    float width = mix(r, end, u), v = x / width;
    float2 bend = fxCurrent(float2(v * 1.55, y * 2.9), t * 3.9, seed);
    float arc = abs(v - 0.67 * sin(y * 5 + t * 4 + 0.42 * bend.x));
    float d = 0.91 - abs(v) + bend.y * 0.49 - max(0.0, y - 0.72) * 1.8;
    if (d < 0 && (arc > 0.18 || y > 1.1)) discard_fragment();
    tone = arc < 0.2 ? 5 : 1.6 + 1.1 * d + bend.x;
    a = arc < 0.2 ? 1 : d < 0.23 ? 0.46 : 0.8;
    light = 1; front = width;
  }
  float open = fxOpen(depths, mix(f.at.z, f.heat.z, u) + front * 3.3);
  if (kind == 7) {
    open *= a;
    if (open <= 0) discard_fragment();
  } else {
    // The last few cells go out in steps; do not mix the ground colour into a living puff.
    if (open <= 0 || a * U.body.x < 0.08) discard_fragment();
    if (a * U.body.x < 0.28 && fxBayer(int2(floor(p / A.view.z))) > a * U.body.x * 3.57) discard_fragment();
  }
  float3 tint = U.ramp[uint(clamp(floor(tone + 0.5), 0.0, 5.0))].rgb;
  if (kind == 7 && style != fxThunder) {
    // Even the coloured banks catch white light at the top; keep the cast of the weather below.
    float cap = style == fxEmberBank || style == fxSolder ? 0.22 : 0.46;
    tint = mix(tint, float3(0.95,0.98,1), cap * (tone < 3 ? 0.48 : tone == 3 ? 0.69 : 1.0));
  }
  return float4(tint * light * open, open);
}

// Original city renderer: sum of round puffs with blended normals.
fragment float4 fxPlumeFragment(FxPlumeV in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]],
                                constant FxAir& A [[buffer(5)]], device const FxPlume* plumes [[buffer(6)]], device const FxPuff* puffs [[buffer(7)]]) {
  device const FxPlume& U = plumes[in.plume]; int2 cell = fxCell(in.at.xy, F); float2 p = fxPoint(float2(cell) + 0.5, F); float4 depths = fxDepths(in.at.xy, F, kept, layer, tiles);
  if (U.run.z == 2) return fxCone(U, puffs[U.run.x], p, cell, depths);
  if (U.run.z >= 3) return fxField(U, puffs[U.run.x], p, cell, depths, A);
  float grit = fxUnit(fxHash(cell, 7)).x * U.body.z, density = 0, bright = 0, seen = 0, nearest = -1e9; float3 lean = 0;
  for (uint i = U.run.x; i < U.run.x + U.run.y; i++) { FxPuff f = puffs[i]; float2 d = (p - f.at.xy) / f.at.w; float rr = dot(d, d) + grit; if (rr >= 1) continue;
    float bulge = sqrt(1 - rr), s = f.at.z + bulge * f.at.w * 3.3, w = (1 - rr) * f.heat.x, open = fxOpen(depths, s); if (open == 0) continue; // 3.3 texels of ray per projected unit of radius
    density += w * open; seen = max(seen, open); bright = max(bright, f.heat.y * (1 - 0.62 * rr)); lean += w * open * float3(d + f.heat.zw, bulge); nearest = max(nearest, s); }
  if (density < 0.06) discard_fragment();
  float dither = (fxBayer(cell) - 0.5), tone; float3 light = 1;
  if (U.run.z) { float3 v = normalize(lean + float3(0, 0, 0.001)), n = normalize(float3(0.707 * v.x, -0.707 * v.x, 0) + v.y * float3(0.35, 0.35, -0.87) + v.z * float3(0.55, 0.55, 0.63));
    tone = 2.7 + 2.3 * dot(n, A.sun.xyz) * (1 - 0.6 * A.sunColour.w) + 0.9 * n.z - 1.2 * saturate(density - 1.2) + bright; light = min(1.15, fxLight(A, float3(0, 0, 1)));
    int2 b = int2(floor((p - F.bins.xy) * F.bins.z));
    if (A.sun.w > 0.05 && all(b >= 0) && b.x < int(F.size.z) && b.y < int(F.size.w)) { uint k = b.y * F.size.z + b.x; float3 at = float3(groundOf(p), 0) + nearest * float3(1, 1, RISE);
      for (uint i = S.lampStart[k]; i < S.lampStart[k + 1]; i++) { device const Lamp& L = S.lamps[i]; if (L.beam.w > 0) continue; float3 d = L.point.xyz - at; float f = max(0.0, 1 - dot(d, d) / (L.point.w * L.point.w)); light += L.colour.xyz / 255 * (f * f * L.colour.w * 0.7); } } }
  else tone = bright;
  tone = clamp(floor(tone + dither * 0.9 + 0.5), 0.0, 5.0);
  float3 c = min(1.0, U.ramp[uint(tone)].rgb * light); float steps = U.body.y, a = steps <= 1 ? 1 : saturate(ceil(min(1.0, density) * steps + dither * 0.8) / steps);
  a *= U.body.x * seen; return float4(c * a, a); }
