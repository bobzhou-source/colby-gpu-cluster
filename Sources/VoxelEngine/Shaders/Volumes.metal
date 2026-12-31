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
static inline float2 fxBank(float2 q, float clock, uint seed, uint style, bool shadow) {
  float t = clock * (style == fxStray ? 0.22 : 0.095);
  float crown = style == fxThunder ? 1.25 : style == fxTemper ? 0.48 : style == fxSoot ? 0.55 :
                style == fxEmberBank ? 1.1 : style == fxRainBank ? 0.69 : style == fxSolder ? 0.63 : 0.85;
  float width = style == fxStray ? 0.68 : style == fxSeedBank ? 0.82 : style == fxSoot ? 1.07 : 0.95;
  float rough = style == fxSnowBank ? 0.52 : style == fxEtch || style == fxSoot ? 1.25 : 0.9;
  float x = q.x / width, y = q.y;
  if (style == fxStray && !shadow) x -= 0.19 * sin(y * 6 + t * 2);
  float2 cap = fxEddy(float2(x * 3.4 - t * 0.24, t * 1.7), seed);
  float2 fold = fxCurrent(float2(x * 4.4, y * 5.2), t, seed ^ 19u);
  float extent = 1 - x*x + rough * (0.24 * cap.x + 0.13 * fold.x);
  if (shadow) return float2(extent - y*y, 0);
  float peak = crown * (0.84 + rough * (0.31 * cap.y + 0.17 * fold.y));
  float bottom = -0.18 + 0.072 * x*x + 0.044 * fold.y;
  if (style == fxEtch || style == fxSolder) bottom -= 0.22 * smoothstep(0.45, 0.92, cap.x);
  float lid = min(1.46, peak) * sqrt(saturate(extent)) + 0.06 * fold.x;
  float d = min(min((y - bottom) * 3, (lid - y) * 1.8), min(extent, 1.38 - x*x));
  // Slivers pulled off the lee edges, kept above the dark waterline.
  if (d <= 0 && y > bottom && abs(x) < 1.28) d = max(d, min(0.18, fold.y * 0.23 + 0.44 * d - 0.145));
  float light = 1.6 + 3.6 * (y / crown) - 0.65 * x + 1.45 * fold.y + 0.55 * cap.x;
  if (y < 0.04 + 0.055 * fold.x) light = 0.6 + fold.y;
  if (style == fxEmberBank || style == fxSolder) light = 5.6 - 4 * length(float2(x, y / crown - 0.25)) + 1.55 * fold.y;
  return float2(d, light);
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
static float4 fxField(device const FxPlume& U, FxPuff f, float2 p, float4 depths, constant FxAir& A) {
  uint seed = fxMix(U.run.w), kind = U.run.z - 3, style = uint(U.body.w);
  float4 h = fxUnit(seed); float t = A.clock.x * U.body.y * (0.83 + 0.34 * h.x), age = U.body.z;
  float2 delta = p - f.at.xy, axis = f.heat.xy - f.at.xy;
  float r = f.at.w, end = max(0.08, f.heat.w), len = max(0.1, length(axis));
  float2 dir = axis / len;
  float y = dot(delta, dir) / len, x = dot(delta, float2(-dir.y, dir.x));
  float wind = clamp((A.weather.x - A.weather.y) * 0.48, -0.72, 0.72);
  float tone = 0, a = 1, front = r, u = saturate(y);
  float3 light = mix(float3(1), float3(0.48, 0.57, 0.79), A.sun.w);
  if (kind == 7) {
    float2 bank = fxBank(delta * float2(1, -1) / r, A.clock.x, seed, style, false);
    if (bank.x <= 0) discard_fragment();
    a = bank.x < 0.08 ? 0.48 : bank.x < 0.18 ? 0.78 : 0.95; tone = bank.y;
    if (style == fxEmberBank || style == fxSolder || style == fxStray) light = mix(light, float3(1), saturate(tone * 0.23));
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
        if (y < 0.18 || coal.z < 0.84 || abs(x/r) > 1.18 || any(abs(fract(q) - (0.2 + 0.6 * coal.xy)) > float2(0.105, 0.19))) discard_fragment();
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
    float2 sand = fxCurrent(float2(v * 4 + spin, y * 10), t, seed + 53u);
    float skirt = 0.88 - length(float2(v, (y - 0.025) * 6.4)) + sand.x * 0.32;
    if (skirt > 0 && (wall < 0 || y < 0.04)) {
      tone = 2.5 + sand.y * 2 + y * 5; a = skirt < 0.15 ? 0.42 : 0.81; front = end * 0.7;
    } else if (wall > 0 && y >= 0) {
      tone = 2.6 - az * 1.6 + roll.y + (turn < 0.16 ? -1.65 : turn > 0.78 ? 1.45 : 0);
      a = wall < 0.12 ? 0.57 : 0.95; front = radius * end;
    } else {
      float2 q = float2(v * 9 + spin, y * 15 - t * 2.2); float4 grit = fxUnit(fxHash(int2(floor(q)), seed));
      if (abs(v) > 1.17 || y < -0.08 || y > 0.84 || grit.w < 0.8 + y * 0.18 || any(abs(fract(q) - (0.25 + 0.5 * grit.xy)) > 0.16)) discard_fragment();
      tone = style == fxWhirl ? grit.z * 2 : 5;
    }
    if (style == fxMolten) light = 1;
  } else if (kind == 0 || kind == 1) {
    if (y < -0.04 || y > 1.18) discard_fragment();
    float width = mix(r, end, u); float2 curl = fxCurrent(float2(x / end * 2.6, y * 4.3), t * 2.9, seed);
    float v = (x - end * u * (wind * u + curl.x * 0.64)) / width;
    float d = 0.89 - abs(v) + curl.y * 0.57 - u*u * 0.91;
    if (d < 0) discard_fragment();
    tone = (kind == 0 ? 0.6 : 3.3) + u * 2.2 + curl.x * 1.25 - v;
    a = (d < 0.14 ? 0.33 : d < 0.43 ? 0.65 : 0.95) * saturate(1.27 - y) * saturate(0.3 + y*7);
    if (kind == 1) { light = mix(light, float3(1), 0.61); a = min(1.0, a * 1.68); }
    if (age >= 0) a *= 1 - age;
    front = width;
  } else if (kind == 3 || (kind == 5 && age >= 0)) {
    float life = max(0.0, age), radius = mix(r, max(r, end), age < 0 ? 1.0 : sqrt(life));
    float2 q = (delta - axis * (age < 0 ? 0.36 : life)) / radius;
    q.y *= kind == 3 ? 1.45 : 1.05;
    float2 eddy = fxCurrent(q * 2.6, t * 1.45, seed);
    float d = 0.89 - length(q + 0.28 * eddy) + eddy.y * 0.32 - life * 0.33;
    tone = 2.3 - 1.6*q.y + 1.7*eddy.x; a = (d < 0.12 ? 0.36 : d < 0.34 ? 0.76 : 1) * (1 - life*life);
    if (d < 0) {
      // Sparks or clods carried out ahead of the swelling front.
      float2 grid = q * 4 - eddy * 0.33;
      float4 fleck = fxUnit(fxHash(int2(floor(grid)), seed));
      if (d < -0.48 || fleck.z < 0.62 || any(abs(fract(grid) - (0.25 + 0.5 * fleck.xy)) > 0.16)) discard_fragment();
      tone = kind == 5 ? 5 : fleck.w * 2; a = 1 - life*life;
    }
    if (kind == 5) { light = 1; tone += 0.3; }
    else light = mix(light, float3(1), 0.25);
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
  a *= (kind == 5 ? min(1.0, U.body.x * 1.65) : U.body.x) * open;
  if (a <= 0) discard_fragment();
  float3 tint = U.ramp[uint(clamp(floor(tone + 0.5), 0.0, 5.0))].rgb;
  return float4(tint * light * a, a);
}

// Original city renderer: sum of round puffs with blended normals.
fragment float4 fxPlumeFragment(FxPlumeV in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]],
                                constant FxAir& A [[buffer(5)]], device const FxPlume* plumes [[buffer(6)]], device const FxPuff* puffs [[buffer(7)]]) {
  device const FxPlume& U = plumes[in.plume]; int2 cell = fxCell(in.at.xy, F); float2 p = fxPoint(float2(cell) + 0.5, F); float4 depths = fxDepths(in.at.xy, F, kept, layer, tiles);
  if (U.run.z == 2) return fxCone(U, puffs[U.run.x], p, cell, depths);
  if (U.run.z >= 3) {
    float block = max(1.0, round((11.0 / 36.0) / fxPitch(F)));
    float2 site = (floor((float2(cell) + 0.5) / block) + 0.5) * block;
    return fxField(U, puffs[U.run.x], fxPoint(site, F), depths, A); }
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
