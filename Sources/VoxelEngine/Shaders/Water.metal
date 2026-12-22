#include "Layout.h"
// Water. What stands still (depth tones, shallows, the mirror) is lit once with the world; what moves is laid over the picture each frame.
static inline int2 fxLand(float2 texels, device const Scene& S) { return int2(floor((texels - S.land.xy) * S.land.z)); }
static inline float2 fxGround(int2 c, device const Scene& S) { return any(c < 0) || any(c >= int2(S.landSize.xy)) ? float2(0, -1e9) : S.ground[c.y * int(S.landSize.x) + c.x]; }
// In the bay a sunken rock brightens the water like a bank does. The river is shallow all over, so there only the banks count.
static inline bool fxDeep(float2 texels, device const Scene& S) { float2 g = fxGround(fxLand(texels, S), S); return g.y > -1e8 && (g.y > -8 * TEXELS || g.x < g.y - 1.3 * TEXELS); }
// Distance to the nearest shoal or bank in world units, up to 7: a few rings of looks at the map, in no fixed direction.
static float fxShore(float2 texels, device const Scene& S) { const float reach[6] = {0.4, 1.2, 2.2, 3.4, 5, 7};
  bool near = false; for (uint i = 0; i < 8 && !near; i++) { float a = float(i) * M_PI_F / 4; near = !fxDeep(texels + (i & 1 ? 3.6 : 6.5) * TEXELS * float2(cos(a), sin(a)), S); } if (!near) return 9; // open water is settled in eight looks
  for (uint k = 0; k < 6; k++) for (uint i = 0; i < 8; i++) { float a = (float(i) + 0.5 * float(k & 1)) * M_PI_F / 4; if (!fxDeep(texels + reach[k] * TEXELS * float2(cos(a), sin(a)), S)) return reach[k]; }
  return 9; }
static inline float fxStep(float a, float b, float x) { float t = saturate((x - a) / (b - a)); return t * t * (3 - 2 * t); }

// Rows of ripple shift what the water mirrors sideways, so an edge never reflects as a straight line.
static inline float fxSway(float row) { return 0.09 * sin(row * 0.9 + 1.3 * sin(row * 0.37)) + 0.05 * sin(row * 0.31); }
// Finds what each water sample mirrors, and notes per tile whether it holds water: 0 none, 1 some, 2 nothing else.
kernel void fxMirror(constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device Ray* rays [[buffer(2)]], device const uint2* traced [[buffer(3)]], device uint* kinds [[buffer(4)]], threadgroup atomic_uint& count [[threadgroup(0)]],
                     uint3 g [[threadgroup_position_in_grid]], uint3 l [[thread_position_in_threadgroup]], uint n [[thread_index_in_threadgroup]]) {
  uint2 T = traced[g.x], P = T * 16 + l.xy; uint k = rayAt(P, F); Ray h = rays[k];
  if (n == 0) atomic_store_explicit(&count, 0, memory_order_relaxed); threadgroup_barrier(mem_flags::mem_threadgroup);
  if (h.info & WATER) atomic_fetch_add_explicit(&count, 1, memory_order_relaxed); threadgroup_barrier(mem_flags::mem_threadgroup);
  if (n == 0) { uint c = atomic_load_explicit(&count, memory_order_relaxed); uint2 t = T % (F.size.xy >> 4); kinds[t.y * uint(F.origin.w) + t.x] = c == 0 ? 0 : c == 256 ? 2 : 1; }
  if (h.b != 0 || !(h.info & WATER)) return;
  float2 pp = projectedOf(P, F); float3 p = float3(groundOf(pp), 0) + h.s * float3(1, 1, RISE);
  float shift = fxSway(floor(pp.y / max(0.9, F.cam.z * float(F.origin.z)))) * TEXELS; Found f = alongMirror(p + float3(shift, -shift, 0.5), F, S); if (!f.brick) return;
  Ray m = describe(f, S); rays[k] = { m.a, m.b, h.s, (m.info & 0x3FFFFFFF) | WATER | (h.info & LIT) }; }

// Tones from the app's canyon palette: abyss, deep, mid, jade, shelf, shallows; and what cold and snow make of them.
constant uint fxTones[6] = {0x20697F, 0x257589, 0x297F90, 0x2D8A97, 0x45A9A8, 0x8AD0C4}, fxCold[6] = {0x2D4860, 0x32506A, 0x36566F, 0x3B5F78, 0x5F86A0, 0xB9CBD8};
float3 waterColour(Ray r, float3 bed, float3 mirrored, float3 light, uint2 P, constant Frame& F, device const Scene& S, float4 air) {
  int2 cell = cellOf(P, F) / (F.cam.w > 0 ? 1 : F.origin.z); float2 pp = projectedOf(P, F), at = groundOf(pp) + r.s, w = at / TEXELS; float dither = fxBayer(cell) - 0.5;
  float bar = 0.77 * sin(w.x * 0.153 + 1.6 * sin(w.y * 0.084)) + 0.6 * sin(w.y * 0.2 - w.x * 0.059), shore = fxShore(at, S), depth = shore + bar + dither * 0.3; uint tone;
  if (depth < 1.36) tone = 5; else if (depth < 3.7) tone = 4; else if (depth < 7.6) tone = 3;
  else { float2 q = w * 0.0506; float basin = sin(q.x + 1.7 * sin(q.y * 0.9)) + 0.8 * sin(q.y * 1.7 - q.x * 0.6) + 0.35 * sin((w.x + w.y) * 0.22) + dither * 0.1; tone = basin > 0.75 ? 0 : basin > -0.25 ? 1 : 2; }
  bool river = r.s * RISE > -8 * TEXELS; if (river) tone = shore < 1 ? 5 : shore < 2 ? 4 : shore < 3.4 ? 2 : 1;
  const float freeze[6] = {0.82, 0.82, 0.82, 0.82, 0.85, 0.92}, sink[6] = {0, 0, 0.3, 0.62, 0.62, 0.5};
  float3 c = mix(fxRGB(fxTones[tone]), fxRGB(fxCold[tone]), freeze[tone] * air.y), deep = mix(fxRGB(fxTones[1]), fxRGB(fxCold[1]), 0.82 * air.y);
  if (tone == 5) c = mix(c, bed / 255, 0.18); c = mix(c, deep, sink[tone] * air.x);
  c = mix(c, float3(dot(c, float3(0.3, 0.55, 0.15))) * float3(0.86, 1, 1.08), 0.12 * air.w); // cloud takes the turquoise out
  c *= light; float3 m = mirrored / 255; bool found = r.b != 0;
  float gloss = found ? 0.36 * (tone == 5 ? 0.35 : tone == 4 ? 0.6 : 1) * (1 - 0.35 * air.z) : 0.03, row = floor(pp.y / max(0.9, fxPitch(F)));
  if (found && fmod(abs(row), 4.0) < 1) gloss *= 0.65; // ripple rows break the mirror
  float shade = max(c.r, max(c.g, c.b)) - max(m.r, max(m.g, m.b)); if (found && shade > 0) gloss *= 1 - 0.5 * min(1.0, shade * 2.5); // a dark cliff only dims the water, it does not stripe it
  float over = max(0.0, max(m.r, max(m.g, m.b)) - max(c.r, max(c.g, c.b))); gloss = min(0.75, gloss + (found ? air.x * over * 0.8 : 0)); // after dark a lit window is brighter than the water around it
  float3 tint = mix(c / max(0.02, max(c.r, max(c.g, c.b))), 1, 0.35 + 0.4 * saturate(over * 2)); return mix(c, m * tint, gloss) * 255; }

struct FxWaterV { float4 at [[position]]; uint calm [[flat]]; }; // calm: nothing solid near enough to foam
static inline int fxFoam(float pitch, float breath) { return max(1, int(round((0.26 + 0.09 * breath) * 11 / pitch))); }
// One quad per tile of samples; dry tiles vanish here, so land costs nothing.
vertex FxWaterV fxWaterVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], device const uint* kinds [[buffer(6)]]) {
  int side = F.origin.z; int2 low = F.origin.xy >> 4, high = (F.origin.xy + int2(A.view.xy) * side - 1) >> 4; int wide = high.x - low.x + 1; int2 T = low + int2(int(i) % wide, int(i) / wide); uint2 all = F.size.xy >> 4, t = uint2(T) % all;
  if (kinds[t.y * uint(F.origin.w) + t.x] == 0) return { float4(-2, -2, 0, 1), 0 };
  uint calm = float(fxFoam(fxPitch(F), 1) + 1) * fxPitch(F) / F.cam.z < 16; for (int y = -1; y <= 1 && calm; y++) for (int x = -1; x <= 1; x++) { uint2 q = uint2(T + int2(x, y) + int2(all)) % all; uint k = q.y * uint(F.origin.w) + q.x; if (kinds[k] != 2 || tiles[k] != 0) calm = 0; }
  return { fxClip(float2((T + int2(v & 1, v >> 1)) * 16 - F.origin.xy) / float(side), A), calm }; }
static inline Ray fxRay(float2 cell, constant Frame& F, device const Ray* kept, device const Ray* layer, device const ushort* tiles) { // the ray through the middle of an art pixel; clamped to the view's own torus
  return seenAt(uint2(max(0.0, floor((fxPoint(cell + 0.5, F) - F.cam.xy) / F.cam.z))), F, kept, layer, tiles); }

// Ripples come in slow groups with still water between them. Each is one short level dash that opens, drifts and closes over some seconds.
fragment float4 fxWaterFragment(FxWaterV in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], device atomic_uint& seen [[buffer(6)]]) {
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); Ray r = seenAt(P, F, kept, layer, tiles); if (!(r.info & WATER)) { discard_fragment(); return 0; } float open = 1;
  if (all((uint2(in.at.xy) & 3) == 0)) atomic_store_explicit(&seen, 1, memory_order_relaxed); // the CPU learns that there is water in view
  if (F.origin.z == 2) open = (1 + float(bool(seenAt(P + uint2(1, 0), F, kept, layer, tiles).info & WATER)) + float(bool(seenAt(P + uint2(0, 1), F, kept, layer, tiles).info & WATER)) + float(bool(seenAt(P + 1, F, kept, layer, tiles).info & WATER))) / 4;
  if (open < 0.5) { discard_fragment(); return 0; }
  int2 cell = fxCell(in.at.xy, F); float pitch = fxPitch(F), t = A.clock.x; float2 p = fxPoint(float2(cell) + 0.5, F), at = groundOf(p) + r.s, w = at / TEXELS; float3 light = min(1.1, fxLight(A, float3(0, 0, 1)));
  float4 ink = 0; // premultiplied

  // Foam: where anything solid stands in the water, or the bank meets it. The line breathes; it does not blink.
  float lap = sin(w.x * 0.41 + w.y * 0.31) + 0.6 * sin(w.x * 0.27 - w.y * 0.43 + t * 0.21), level = r.s * RISE; int reach = fxFoam(pitch, sin(t * 0.7 + lap * 2)); int touch = 0;
  if (!in.calm && lap > (reach > 1 ? -0.5 : 0.45)) { const int2 way[5] = {int2(0, -1), int2(-1, 0), int2(1, 0), int2(-1, -1), int2(1, -1)};
    for (int i = 0; i < 5 && touch < 2; i++) for (int n = 1; n >= 0; n--) { int far = n ? reach : max(1, reach / 2); if (n == 0 && far == reach) { touch = max(touch, touch ? 2 : 0); break; }
      int2 c = cell + way[i] * int2(far, max(1, far * 6 / 10)); Ray q = fxRay(float2(c), F, kept, layer, tiles); if (q.info & WATER || q.s < -1e8) { if (n) break; continue; }
      float z = q.s * RISE; if (n && !(fxRay(float2(cell - way[i] * (far + 3)), F, kept, layer, tiles).info & WATER)) break; // a puddle between two stones does not foam
      if (z > level - 12 && z < level + (float(far) * pitch / 5.5) * TEXELS + 9) touch = n ? 1 : 2; } }
  if (touch) { float a = (touch == 2 ? 0.62 : reach > 1 ? 0.24 : 0.36) * (lap > 0.7 ? 1 : 0.7) * (1 - 0.35 * A.sun.w); ink = float4(fxRGB(touch == 2 ? 0xE4F4EC : 0xBFE6DC) * light * a, a); }

  float breeze = saturate(length(A.weather.xy) * 0.25 + A.weather.z * 0.35), tall = max(5 * pitch, 4.4), wide = max(20 * pitch, 40.0); float rowAt = floor(p.y / tall); float shove = fxUnit(fxHash(int2(0, int(rowAt)), 3)).x * wide; int2 c = int2(floor((p.x + shove) / wide), rowAt);
  float4 h = fxUnit(fxHash(c, 11)); float beat = t * (0.16 + 0.10 * h.x) + h.y * 16, u = fract(beat); h = fxUnit(fxHash(c, 101 + uint(int(floor(beat)) & 0xFFFF)));
  float2 mid = float2((float(c.x) + 0.25 + 0.5 * h.x) * wide - shove, (float(c.y) + 0.15 + 0.7 * h.y) * tall), g = (groundOf(mid) + r.s) / TEXELS;
  float group = sin(g.x * 0.13 + t * 0.09 + 1.3 * sin(g.y * 0.08 - t * 0.05)) + 0.6 * sin(g.y * 0.21 - g.x * 0.07 + t * 0.06);
  if (group > 1.0 - 0.7 * breeze && h.z < 0.42 + 0.3 * breeze) { float flare = sin(M_PI_F * u), half_ = (0.20 + 0.18 * h.w) * wide * flare, x = p.x - mid.x - (u - 0.5) * 5, thick = max(pitch, 0.42); float2 row = float2(p.y, mid.y) / thick; int dy = int(floor(row.x) - floor(row.y));
    if (dy == 0 && abs(x) < half_) { bool glint = A.sun.z > 0.1 && h.w > 0.72 && abs(x) < max(pitch, half_ * 0.3) && u > 0.3 && u < 0.7; float a = (glint ? 0.8 * (1 - A.sunColour.w) + 0.15 : 0.5) * (1 - 0.2 * A.sun.w) * smoothstep(0.0, 0.35, flare); float3 tone = fxRGB(glint ? 0xFFFBE6 : 0x9FD9D4) * light;
      int2 b = int2(floor((p - F.bins.xy) * F.bins.z)); float3 here = float3(at, level); // a lamp or a running machine glitters on the crests near it
      if (A.sun.w > 0.05 && all(b >= 0) && b.x < int(F.size.z) && b.y < int(F.size.w)) { uint k = b.y * F.size.z + b.x; for (uint i = S.lampStart[k]; i < S.lampStart[k + 1]; i++) { device const Lamp& L = S.lamps[i]; float3 d = L.point.xyz - here; float f = max(0.0, 1 - dot(d, d) / (L.point.w * L.point.w)); f *= f * L.colour.w; tone += L.colour.xyz / 255 * f; a = min(0.9, a + 0.6 * f); } }
      a = floor(a * 8 + 0.5) / 8; ink = float4(min(1.0, tone) * a, a) + ink * (1 - a); }
    else if (dy == 1 && pitch < 1 && abs(x + thick) < half_ * 0.8) { float a = 0.16; ink = float4(fxRGB(0x1B4A60) * light * a, a) + ink * (1 - a); } } // the trough under the crest, once there are pixels for it
  if (ink.a <= 0) discard_fragment(); return ink * open; }
