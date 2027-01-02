#include "Layout.h"
// Water. What stands still (depth tones, shallows, the mirror) is lit once with the world; what moves is laid over the picture each frame.
static inline int2 fxLand(float2 texels, device const Scene& S) { return int2(floor((texels - S.land.xy) * S.land.z)); }
static inline float2 fxGround(int2 c, device const Scene& S) { return any(c < 0) || any(c >= int2(S.landSize.xy)) ? float2(0, -1e9) : S.ground[c.y * int(S.landSize.x) + c.x]; }
// In the bay a sunken rock brightens the water like a bank does. The river is shallow all over, so there only the banks count.
static inline bool fxDeep(float2 texels, device const Scene& S) { float2 g = fxGround(fxLand(texels, S), S); return g.y > -1e8 && (g.y > -8 * TEXELS || g.x < g.y - 1.3 * TEXELS); }
// Distance to the nearest shoal or bank in world units, up to 7: a few rings of looks at the map, in no fixed direction.
static float fxShore(float2 texels, device const Scene& S) { const float reach[6] = {0.4, 1.2, 2.2, 3.4, 5, 7};
  int2 c = fxLand(texels, S); uint first = any(c < 0) || any(c >= int2(S.landSize.xy)) ? 0 : S.paint[c.y * int(S.landSize.x) + c.x] >> 29; if (first == 7) return 9; // the map knows how far the nearest is, see paintAndShoals
  bool near = false; for (uint i = 0; i < 8 && !near; i++) { float a = float(i) * M_PI_F / 4; near = !fxDeep(texels + (i & 1 ? 3.6 : 6.5) * TEXELS * float2(cos(a), sin(a)), S); } if (!near) return 9; // open water is settled in eight looks
  for (uint k = first; k < 6; k++) for (uint i = 0; i < 8; i++) { float a = (float(i) + 0.5 * float(k & 1)) * M_PI_F / 4; if (!fxDeep(texels + reach[k] * TEXELS * float2(cos(a), sin(a)), S)) return reach[k]; }
  return 9; }
static inline float fxStep(float a, float b, float x) { float t = saturate((x - a) / (b - a)); return t * t * (3 - 2 * t); }

// Rows of ripple shift what the water mirrors sideways, so an edge never reflects as a straight line.
static inline float fxSway(float row) { return 0.16 * sin(row * 0.9 + 1.3 * sin(row * 0.37)) + 0.10 * sin(row * 0.31); }
// A reflection weakens with the height of what it shows, and is lost in the ripples above this. The city stands higher over the bay than that.
constant float MIRRORED = 11 * TEXELS;
// Finds what each water sample mirrors, and notes per tile whether it holds water: 0 none, 1 some, 2 nothing else.
kernel void fxMirror(constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device Ray* rays [[buffer(2)]], device const uint2* traced [[buffer(3)]], device uint* kinds [[buffer(4)]], threadgroup atomic_uint& count [[threadgroup(0)]],
                     uint3 g [[threadgroup_position_in_grid]], uint3 l [[thread_position_in_threadgroup]], uint n [[thread_index_in_threadgroup]]) {
  uint2 T = traced[g.x], P = T * 16 + l.xy; uint k = rayAt(P, F); Ray h = rays[k];
  if (n == 0) atomic_store_explicit(&count, 0, memory_order_relaxed); threadgroup_barrier(mem_flags::mem_threadgroup);
  if (h.info & WATER) atomic_fetch_add_explicit(&count, 1, memory_order_relaxed); threadgroup_barrier(mem_flags::mem_threadgroup);
  if (n == 0) { uint c = atomic_load_explicit(&count, memory_order_relaxed); uint2 t = T % (F.size.xy >> 4); kinds[t.y * uint(F.origin.w) + t.x] = c == 0 ? 0 : c == 256 ? 2 : 1; }
  if (h.b != 0 || !(h.info & WATER)) return;
  float2 pp = projectedOf(P, F); float3 p = float3(groundOf(pp), 0) + h.s * float3(1, 1, RISE);
  float shift = fxSway(floor(pp.y / max(0.9, F.cam.z * float(F.origin.z)))) * TEXELS; float3 from = p + float3(shift, -shift, 0.5); Found f = alongMirror(from, MIRRORED / RISE, F, S); Ray m = rockAlongMirror(from, f.t, S);
  if (m.b == 0) { if (m.info || !f.brick) return; m = describe(f, S); } 
  uint near = uint(round(15 * saturate(1 + m.s * RISE / MIRRORED))); if (near == 0) return; // kept where a voxel has its hollows, which nobody sees in water
  rays[k] = { (m.a & 0x0FFFFFFF) | near << 28, m.b, h.s, (m.info & 0x3FFFFFFF) | WATER | (h.info & LIT) }; }

// Tones from the app's canyon palette: abyss, deep, mid, jade, shelf, shallows; and what cold and snow make of them.
constant uint fxTones[6] = {0x20697F, 0x257589, 0x297F90, 0x2D8A97, 0x45A9A8, 0x8AD0C4}, fxCold[6] = {0x2D4860, 0x32506A, 0x36566F, 0x3B5F78, 0x5F86A0, 0xB9CBD8};
// Keep the water arithmetic independent of the inlined land pass. Otherwise a
// change to valley ground can shift the live city's reflections by a texel.
__attribute__((noinline)) float3 waterColour(Ray r, float3 bed, float3 mirrored, float3 light, uint2 P, constant Frame& F, device const Scene& S, float4 air, float winter) {
  float2 pp = projectedOf(P, F), at = groundOf(pp) + r.s, w = at / TEXELS;
  float bar = 0.77 * sin(w.x * 0.153 + 1.6 * sin(w.y * 0.084)) + 0.6 * sin(w.y * 0.2 - w.x * 0.059), shore = fxShore(at, S), depth = shore + bar; uint tone;
  if (depth < 1.7) tone = 5; else if (depth < 3.7) tone = 4; else if (depth < 7.6) tone = 3;
  else { float2 q = w * 0.0506; float basin = sin(q.x + 1.7 * sin(q.y * 0.9)) + 0.8 * sin(q.y * 1.7 - q.x * 0.6) + 0.35 * sin((w.x + w.y) * 0.22); tone = basin > 0.75 ? 0 : basin > -0.25 ? 1 : 2; }
  bool river = r.s * RISE > -8 * TEXELS; if (river) tone = shore < 1 ? 5 : shore < 2 ? 4 : shore < 3.4 ? 2 : 1;
  const float freeze[6] = {0.82, 0.82, 0.82, 0.82, 0.85, 0.92}, sink[6] = {0, 0, 0.3, 0.62, 0.62, 0.5};
  float3 c = mix(fxRGB(fxTones[tone]), fxRGB(fxCold[tone]), freeze[tone] * air.y), deep = mix(fxRGB(fxTones[1]), fxRGB(fxCold[1]), 0.82 * air.y);
  c = mix(c, deep, sink[tone] * air.x);
  c = mix(c, float3(dot(c, float3(0.3, 0.55, 0.15))) * float3(0.86, 1, 1.08), 0.12 * air.w); // cloud takes the turquoise out
  // Light on a surface is scale * paint + lift, and the lift (moonlight, rain haze) is most of what one sees at night. White and the bed are two points on that line.
  int2 land = clamp(fxLand(at, S), int2(0), int2(S.landSize.xy) - 1); float3 paint = min(fxRGB(S.paint[land.y * int(S.landSize.x) + land.x]), 0.9), lit = bed / 255, scale = max(0.0, (light - lit) / (1 - paint));
  scale = mix(scale, lit / max(0.05, paint), smoothstep(0.9, 0.99, light)); // bright days clip white; there is no lift then, so the bed alone tells
  GroundWater own = {0, 0, false}; if (S.landSize.z) own = groundWater(float3(at, r.s * RISE), shore, F, S);
  if (own.own) c = mix(own.c * light, lit, own.bed);
  else { c = clamp(lit + (c - paint) * scale, 0.0, 1.0); if (tone == 5) c = mix(c, lit, 0.18); }
  float3 m = mirrored / 255; bool found = r.b != 0;
  // Half a mirror at the waterline, less with height and towards the shallows, so nothing ends in an edge. Ripples break it into dashes, more of them the higher it reaches.
  float pitch = max(0.9, fxPitch(F)), row = floor(pp.y / pitch), near = float(r.a >> 28) / 15, still = near * smoothstep(0.0, 4.0, shore + 0.6 * bar);
  float4 dash = fxUnit(fxHash(int2(int(floor(pp.x / (5 * pitch) + 7 * fxUnit(fxHash(int2(0, int(row)), 5)).x)), int(row)), 23));
  float gloss = found ? 0.2 * still * (1 - 0.35 * air.z) * (dash.x < 0.8 * (1 - still) + 0.1 ? 0.2 : 1) : 0.03;
  float shade = max(c.r, max(c.g, c.b)) - max(m.r, max(m.g, m.b)); if (found && shade > 0) gloss *= 1 - 0.5 * min(1.0, shade * 2.5); // a dark cliff only dims the water, it does not stripe it
  float over = max(0.0, max(m.r, max(m.g, m.b)) - max(c.r, max(c.g, c.b))); gloss = min(0.4, gloss * (1 + (found ? air.x * over * 2.5 : 0))); // after dark a lit window is brighter than the water around it
  float3 tint = mix(c / max(0.02, max(c.r, max(c.g, c.b))), 1, 0.35 + 0.4 * saturate(over * 2));
  c = mix(c, m * tint, gloss);
  // Rime on the first broken band of shore, not a sheet across traversable water.
  if (own.own && winter > 0 && shore <= 1.2) {
    uint4 k = S.skin[land.y * int(S.landSize.x) + land.x];
    uint pale = k.x & 0xFFFFFF;
    if (!(k.z & 0xF00F) && pale != 0x9CFBF0 && pale != 0xC99B80 && (k.x >> 24) != 21) {
      float edge = winter - (shore < 1 ? 0.2 : 0.78) - 0.49 * gNoise(at / 15, 473) - 0.14 * gUnit(int2(floor(at / 3)), 479);
      if (edge > 0) c = mix(c, max(light, float3(0.57, 0.67, 0.81)) * float3(0.83, 0.94, 1), edge < 0.08 ? 0.49 : 0.88);
    }
  }
  return c * 255; }

struct FxWaterV { float4 at [[position]]; uint calm [[flat]], moving [[flat]]; }; // calm: nothing solid near enough to foam. moving: something that moves stands above on screen
static inline int fxFoam(float pitch, float breath) { return max(1, int(round((0.26 + 0.09 * breath) * 11 / pitch))); }
// One quad per tile of samples; dry tiles vanish here, so land costs nothing.
vertex FxWaterV fxWaterVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], device const uint* kinds [[buffer(6)]]) {
  int side = F.origin.z; int2 low = F.origin.xy >> 4, high = (F.origin.xy + int2(A.view.xy) * side - 1) >> 4; int wide = high.x - low.x + 1; int2 T = low + int2(int(i) % wide, int(i) / wide); uint2 all = F.size.xy >> 4, t = uint2(T) % all;
  if (kinds[t.y * uint(F.origin.w) + t.x] == 0) return { float4(-2, -2, 0, 1), 0, 0 };
  int near = int(ceil(float(fxFoam(fxPitch(F), 1) + 1) * fxPitch(F) / F.cam.z / 16)); uint calm = near <= 3;
  for (int y = -near; y <= near && calm; y++) for (int x = -near; x <= near; x++) { uint2 q = uint2(T + int2(x, y) + int2(all)) % all; uint k = q.y * uint(F.origin.w) + q.x; if (kinds[k] != 2 || tiles[k] != 0) { calm = 0; break; } }
  uint moving = 0; for (int y = 0; y < 8 && !moving; y++) for (int x = -1; x <= 1; x++) { uint2 q = uint2(T + int2(x, -y) + int2(all)) % all; if (tiles[q.y * uint(F.origin.w) + q.x]) { moving = 1; break; } }
  return { fxClip(float2((T + int2(v & 1, v >> 1)) * 16 - F.origin.xy) / float(side), A), calm, moving }; }
static inline Ray fxRay(float2 cell, constant Frame& F, device const Ray* kept, device const Ray* layer, device const ushort* tiles) { // the ray through the middle of an art pixel; clamped to the view's own torus
  return seenAt(uint2(max(0.0, floor((fxPoint(cell + 0.5, F) - F.cam.xy) / F.cam.z))), F, kept, layer, tiles); }

// What moves on the water: foam against solids, and ripples.
fragment float4 fxWaterFragment(FxWaterV in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], device atomic_uint& seen [[buffer(6)]]) {
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); Ray r = seenAt(P, F, kept, layer, tiles); if (!(r.info & WATER)) { discard_fragment(); return 0; } float open = 1;
  if (all((uint2(in.at.xy) & 3) == 0)) atomic_store_explicit(&seen, 1, memory_order_relaxed); // the CPU learns that there is water in view
  if (F.origin.z == 2 && !in.calm) open = (1 + float(bool(seenAt(P + uint2(1, 0), F, kept, layer, tiles).info & WATER)) + float(bool(seenAt(P + uint2(0, 1), F, kept, layer, tiles).info & WATER)) + float(bool(seenAt(P + 1, F, kept, layer, tiles).info & WATER))) / 4;
  if (open < 0.5) { discard_fragment(); return 0; }
  int2 cell = fxCell(in.at.xy, F); float pitch = fxPitch(F), t = A.clock.x; float2 p = fxPoint(float2(cell) + 0.5, F), at = groundOf(p) + r.s, w = at / TEXELS; float3 light = min(1.1, fxLight(A, float3(0, 0, 1)));
  float4 ink = 0; // premultiplied

  // Running water: between the river's level and the bay's, foam is carried towards the lower side. Two passes half a beat apart, so the pattern never tears.
  float stands = r.s * RISE; if (stands < -0.7 * TEXELS && stands > -17.3 * TEXELS) { float2 down = 0; for (uint i = 0; i < 16; i++) { float a = float(i) * M_PI_F / 8; float2 d = float2(cos(a), sin(a)); float2 g = fxGround(fxLand(at + d * (i & 1 ? 9.0 : 3.5) * TEXELS, S), S); if (g.y > -1e8 && g.y >= g.x) down += d * clamp(stands - g.y, -3 * TEXELS, 3 * TEXELS); }
    float steep = length(down) / TEXELS; if (steep > 0.3) { float turn = round(atan2(down.y, down.x) * 8 / M_PI_F) * M_PI_F / 8; float2 f = float2(cos(turn), sin(turn)); float fast = saturate(steep / 9), a = 0;
      for (int k = 0; k < 2; k++) { float beat = t * (0.55 + 0.5 * fast) + 0.5 * float(k), u = fract(beat); float2 q = w - f * (u - 0.5) * (2.2 + 3.2 * fast), s = float2(dot(q, f) / (1.1 + 1.3 * fast), dot(q, float2(-f.y, f.x)) / 0.34);
        float4 r4 = fxUnit(fxHash(int2(floor(float2(s.x + 0.5 * fmod(abs(floor(s.y)), 2.0), s.y))), 211 + uint(int(floor(beat)) & 0xFFFF) * 2 + uint(k))); if (r4.x < 0.07 + 0.13 * fast) a = max(a, (1 - abs(2 * u - 1)) * (0.4 + 0.5 * fast) * (0.6 + 0.4 * r4.y)); }
      a = floor(a * 12 + 0.5) / 12; if (a > 0) ink = float4(fxRGB(0xEEF9F6) * light * a, a); } }

  // Foam: where anything solid stands in the water, or the bank meets it. The line breathes; it does not blink.
  float lap = sin(w.x * 0.41 + w.y * 0.31) + 0.6 * sin(w.x * 0.27 - w.y * 0.43 + t * 0.21), level = r.s * RISE; int reach = fxFoam(pitch, sin(t * 0.7 + lap * 2)); int touch = 0;
  if (!in.calm && lap > (reach > 1 ? -0.5 : 0.3)) { const int2 way[5] = {int2(0, -1), int2(-1, 0), int2(1, 0), int2(-1, -1), int2(1, -1)};
    for (int i = 0; i < 5 && touch < 2; i++) for (int n = 1; n >= 0; n--) { int far = n ? reach : max(1, reach / 2); if (n == 0 && far == reach) { touch = max(touch, touch ? 2 : 0); break; }
      int2 c = cell + way[i] * int2(far, max(1, far * 6 / 10)); Ray q = fxRay(float2(c), F, kept, layer, tiles); if (q.info & WATER || q.s < -1e8) { if (n) break; continue; }
      float z = q.s * RISE; if (n && !(fxRay(float2(cell - way[i] * (far + 3)), F, kept, layer, tiles).info & WATER)) break; // a puddle between two stones does not foam
      if (z > level - 12 && z < level + (float(far) * pitch / 5.5) * TEXELS + 9) touch = n ? 1 : 2; } }
  if (touch) { float a = (touch == 2 && pitch < 2 ? 0.62 : reach > 1 ? 0.24 : 0.12) * (lap > 0.7 ? 1 : 0.7) * (1 - 0.35 * A.sun.w); ink = float4(fxRGB(touch == 2 ? 0xE4F4EC : 0xBFE6DC) * light * a, a) + ink * (1 - a); }

  // The kept mirror knows only what stands still. A mover is mirrored here: the reflected ray climbs straight up the screen, so walk up until it meets one.
  if (in.moving) { float step_ = max(1.0, ceil(1.6 / (pitch * 1.0))), sway = round(fxSway(floor(p.y / max(0.9, pitch))) * 11 / pitch);
    for (int i = 1; i <= 28; i++) { float up = float(i) * step_, s = r.s + up * pitch / 13.6 * TEXELS; float2 q = fxPoint(float2(cell) + 0.5 + float2(sway, -up), F); uint2 Q = uint2(max(0.0, floor((q - F.cam.xy) / F.cam.z))); if (up * pitch / F.cam.z > 112 || Q.y < 16) break;
      uint2 tq = (Q >> 4) % (F.size.xy >> 4); if (!tiles[tq.y * uint(F.origin.w) + tq.x]) continue; Ray m = seenAt(Q, F, kept, layer, tiles); if (!isVoxel(m) || abs(m.s - s) > (step_ * pitch / 13.6 + 0.35) * TEXELS) continue;
      Ray k = kept[rayAt(Q, F)]; if (k.info == m.info && k.a == m.a) continue; // it stands still, and is mirrored already
      float a = 0.34; ink = float4(min(1.0, fxRGB(m.a) * light) * a, a) + ink * (1 - a); break; } }

  // A ripple is a family of three level lines that widens as it settles, never one stray dash. Families travel in wind lanes; most of the water stays glassy.
  float breeze = saturate(length(A.weather.xy) * 0.25 + A.weather.z * 0.35), unit = pitch * max(1.0, round(0.5 / pitch)), tall = 14 * unit, wide = 34 * unit, rowAt = floor(p.y / tall), shove = fxUnit(fxHash(int2(0, int(rowAt)), 3)).x * wide; int2 c = int2(floor((p.x + shove) / wide), rowAt);
  float4 h = fxUnit(fxHash(c, 11)); float beat = t / (3.6 + 3.3 * h.x) + h.y * 16, life = fract(beat) / 0.62; h = fxUnit(fxHash(c, 101 + uint(int(floor(beat)) & 0xFFFF)));
  float2 mid = float2((float(c.x) + 0.36 + 0.28 * h.x) * wide - shove, (float(c.y) + 0.55 + 0.35 * h.y) * tall), g = (groundOf(mid) + r.s) / TEXELS;
  float lane = sin(g.x * 0.052 + 1.4 * sin(g.y * 0.031) - t * 0.05) + 0.8 * sin(g.y * 0.083 - g.x * 0.027);
  int row = int(floor(mid.y / unit) - floor(p.y / unit)), line = row / 3;
  if (life < 1 && lane > 0.35 - 0.6 * breeze && row >= 0 && row <= 6 && row % 3 == 0) { const float share[3] = {1.3, 0.8, 0.45}; float swell = sin(M_PI_F * life), run = unit * (3 + 3 * h.w) * (0.65 + 0.35 * life);
    float x = p.x - mid.x - (fxUnit(fxHash(c, 31 + uint(line))).x - 0.5) * 7 * unit; bool bright = line == 1 && swell > 0.86 && abs(x) < run * 0.3;
    if (abs(x) < run * share[line]) { float a = (bright ? 0.42 * (1 - 0.6 * A.sunColour.w) : 0.21) * (1 - 0.35 * A.sun.w) * smoothstep(0.0, 0.45, swell); float3 tone = fxRGB(0xE9FFF6) * mix(light, 1, 0.3 * A.sun.w);
      int2 b = int2(floor((p - F.bins.xy) * F.bins.z)); float3 here = float3(at, level); // a lamp or a running machine glitters on the crests near it
      if (A.sun.w > 0.05 && all(b >= 0) && b.x < int(F.size.z) && b.y < int(F.size.w)) { uint k = b.y * F.size.z + b.x; for (uint i = S.lampStart[k]; i < S.lampStart[k + 1]; i++) { device const Lamp& L = S.lamps[i]; float3 d = L.point.xyz - here; float f = max(0.0, 1 - dot(d, d) / (L.point.w * L.point.w)); f *= f * L.colour.w; tone += L.colour.xyz / 255 * f; a = min(0.8, a + 0.5 * f); } }
      a = floor(a * 24 + 0.5) / 24; ink = float4(min(1.0, tone) * a, a) + ink * (1 - a); } }
  if (ink.a <= 0) discard_fragment(); return ink * open; }
