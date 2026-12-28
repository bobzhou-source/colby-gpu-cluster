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

// A plume is a handful of round puffs. Their sum gives density, their blended normal gives light; both are cut into a few flat tones.
fragment float4 fxPlumeFragment(FxPlumeV in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]],
                                constant FxAir& A [[buffer(5)]], device const FxPlume* plumes [[buffer(6)]], device const FxPuff* puffs [[buffer(7)]]) {
  device const FxPlume& U = plumes[in.plume]; int2 cell = fxCell(in.at.xy, F); float2 p = fxPoint(float2(cell) + 0.5, F); float4 depths = fxDepths(in.at.xy, F, kept, layer, tiles);
  if (U.run.z == 2) return fxCone(U, puffs[U.run.x], p, cell, depths);
  float grit = fxUnit(fxHash(cell, 7)).x * U.body.z, density = 0, bright = 0, seen = 0, nearest = -1e9; float3 lean = 0;
  for (uint i = U.run.x; i < U.run.x + U.run.y; i++) { FxPuff f = puffs[i]; float2 d = (p - f.at.xy) / f.at.w; float rr = dot(d, d) + grit; if (rr >= 1) continue;
    float bulge = sqrt(1 - rr), s = f.at.z + bulge * f.at.w * 3.3, w = (1 - rr) * f.heat.x, open = fxOpen(depths, s); if (open == 0) continue; // 3.3 texels of ray per projected unit of radius
    density += w * open; seen = max(seen, open); bright = max(bright, f.heat.y * (1 - 0.62 * rr)); lean += w * open * float3(d + f.heat.zw, bulge); nearest = max(nearest, s); }
  if (density < 0.06) discard_fragment();
  float dither = (fxBayer(cell) - 0.5), tone; float3 light = 1;
  if (U.run.z) { float3 v = normalize(lean + float3(0, 0, 0.001)), n = normalize(float3(0.707 * v.x, -0.707 * v.x, 0) + v.y * float3(0.35, 0.35, -0.87) + v.z * float3(0.55, 0.55, 0.63));
    tone = 2.7 + 2.3 * dot(n, A.sun.xyz) * (1 - 0.6 * A.sunColour.w) + 0.9 * n.z - 1.2 * saturate(density - 1.2) + bright; light = min(1.15, fxLight(A, float3(0, 0, 1)));
    int2 b = int2(floor((p - F.bins.xy) * F.bins.z)); // lamps and fires under a plume warm it
    if (A.sun.w > 0.05 && all(b >= 0) && b.x < int(F.size.z) && b.y < int(F.size.w)) { uint k = b.y * F.size.z + b.x; float3 at = float3(groundOf(p), 0) + nearest * float3(1, 1, RISE);
      for (uint i = S.lampStart[k]; i < S.lampStart[k + 1]; i++) { device const Lamp& L = S.lamps[i]; if (L.beam.w > 0) continue; float3 d = L.point.xyz - at; float f = max(0.0, 1 - dot(d, d) / (L.point.w * L.point.w)); light += L.colour.xyz / 255 * (f * f * L.colour.w * 0.7); } } }
  else tone = bright;
  tone = clamp(floor(tone + dither * 0.9 + 0.5), 0.0, 5.0);
  float3 c = min(1.0, U.ramp[uint(tone)].rgb * light); float steps = U.body.y, a = steps <= 1 ? 1 : saturate(ceil(min(1.0, density) * steps + dither * 0.8) / steps);
  a *= U.body.x * seen; return float4(c * a, a); }
