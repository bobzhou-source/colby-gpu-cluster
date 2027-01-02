#include "Layout.h"
// Over the ground: what the clouds shade, whose land it is, and the small things that burn, bubble and glow on it. After Volumes.metal, whose fx helpers it uses.
struct FxShade { float4 box; uint4 run; float4 body; }; // projected bounds | first lump, count | towards the sun per height, the cloud's height in texels, how dark
struct FxVeil { float4 place; uint4 size; float4 brush; }; // origin, strength, projected units per point | columns, rows, brush, continuous | brush colour
struct FxEmber { float4 at; uint4 what; }; // middle in world texels, strength | what, colour, seed
struct FxFlat { float4 at [[position]]; uint one [[flat]]; };

vertex FxFlat fxShadeVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], constant FxAir& A [[buffer(5)]], device const FxShade* list [[buffer(6)]]) { float4 b = list[i].box; return { fxClip(fxPixel(float2(v & 1 ? b.z : b.x, v & 2 ? b.w : b.y), F), A), i }; }
fragment float4 fxShadeFragment(FxFlat in [[stage_in]], constant Frame& F [[buffer(0)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], device const FxShade* list [[buffer(6)]], device const float4* lumps [[buffer(7)]]) {
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); Ray r = seenAt(P, F, kept, layer, tiles); if (r.s < -1e8) discard_fragment(); device const FxShade& C = list[in.one];
  int2 cell = fxCell(in.at.xy, F); float3 p = float3(groundOf(fxPoint(float2(cell) + 0.5, F)), 0) + r.s * float3(1, 1, RISE); float2 q = p.xy + C.body.xy * (C.body.z - p.z); float in_ = -1;
  if (C.run.z > 0) {
    if (p.z >= C.body.z) discard_fragment();
    float4 bank = lumps[C.run.x]; float2 d = p.xy / TEXELS - bank.xy;
    float2 at = float2(d.x - d.y, -d.x - d.y) * bank.zw;
    if (any(abs(at) > 1.32)) discard_fragment();
    float nearest = 2;
    for (uint i = C.run.x + 1; i < C.run.x + C.run.y; ++i) {
      float2 v = at - lumps[i].xy;
      nearest = min(nearest, dot(v, v) * lumps[i].z);
    }
    float a = C.body.w * (1 - smoothstep(0.34, 1.62, nearest));
    return float4(float3(22, 26, 58) / 255 * a, a); }
  for (uint i = C.run.x; i < C.run.x + C.run.y; i++) in_ = max(in_, 1 - length(q - lumps[i].xy) / lumps[i].z); float k = in_ * 5 + (fxBayer(cell) - 0.5) * 0.7; if (k <= 0) discard_fragment();
  float a = C.body.w * (k > 0.7 ? 1 : 0.5); return float4(float3(22, 26, 58) / 255 * a, a); }

vertex FxFlat fxVeilVertex(uint v [[vertex_id]]) { return { float4(v == 1 ? 3 : -1, v == 2 ? 3 : -1, 0, 1), 0 }; }
fragment float4 fxVeilFragment(FxFlat in [[stage_in]], float4 ground [[color(0)]], constant Frame& F [[buffer(0)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], constant FxVeil& U [[buffer(6)]], device const uint* zones [[buffer(7)]]) {
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); Ray r = seenAt(P, F, kept, layer, tiles); if (r.s < -1e8) discard_fragment(); bool solid = isVoxel(r);
  float2 w = (groundOf(projectedOf(P, F)) + r.s) / TEXELS - U.place.xy - (solid ? 0 : ((r.info & 7) == 1 ? float2(0.02, 0) : (r.info & 7) == 2 ? float2(0, 0.02) : float2(0))); int2 n = int2(U.size.xy), c = int2(floor(w)); if (any(c < 0) || any(c >= n)) discard_fragment();
  uint z = zones[c.y * n.x + c.x], mask = U.size.w == 0 ? 0x1FFFFFFu : 1u << 24;
  // Both diagonals of a tile have this same screen-normal pitch (see groundOf).
  const float pitch = 0.1729; // length(float2(0.5 / 5.5, 0.5 / 3.4))
  float pixel = fxPitch(F) * pitch, line = max(pixel, 2 * U.place.w * pitch);
  float thick = max(0.075, pixel * 1.6), edge = 1e5, round_ = 1e5;
  float2 f = w - float2(c); float off[4] = {f.x, 1 - f.x, f.y, 1 - f.y};
  const int2 way[4] = {int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1)};
  bool owned = (z & (1u << 24)) != 0;
  for (int i = 0; i < 4; i++) {
    float reach = owned ? line : pixel;
    if ((z & (1u << 25)) != 0) reach = max(reach, thick);
    for (int j = 1; j <= max(n.x, n.y) && off[i] + (j - 1) < reach; j++) {
      float d = off[i] + (j - 1);
      int2 e = c + way[i] * j;
      uint o = all(e >= 0) && all(e < n) ? zones[e.y * n.x + e.x] : 0;
      if ((o ^ z) & mask) edge = min(edge, d);
      if ((o ^ z) & (1u << 25)) round_ = min(round_, d);
      if (edge < reach && U.size.z == 0) break;
    }
  }
  float a = 0; float3 col = fxRGB(z);
  if (!owned) {
    float grey = dot(ground.rgb, float3(0.2126, 0.7152, 0.0722));
    col = !solid && edge < pixel ? float3(0.12, 0.09, 0.07) : 0.88 * mix(ground.rgb, float3(grey), 0.60);
    a = 1;
  } else if (!solid) a = edge < line ? 1.0 : U.place.z;
  if (z & (1u << 25)) { float breath = 0.72 + 0.28 * sin(A.clock.x * 4), b = round_ < thick ? breath * (solid ? 0.5 : 1) : solid ? 0.04 : 0.13; float3 x = U.brush.rgb; col = (col * a * (1 - b) + x * b) / max(0.001, a * (1 - b) + b); a = a * (1 - b) + b; }
  if (a <= 0) discard_fragment(); return float4(col * a, a); }

vertex FxFlat fxEmberVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], constant FxAir& A [[buffer(5)]], device const FxEmber* list [[buffer(6)]]) {
  FxEmber e = list[i]; float2 p = projectWorld(e.at.xyz); float high = e.what.x == 1 ? 5 + 6 * e.at.w : 9; float2 q = p + float2(v & 1 ? 6.2 : -6.2, v & 2 ? 4.2 : -3.4 - high); return { fxClip(fxPixel(q, F), A), i }; }
// Each thing stands or floats at its own place in the tile; the pixel's height above that place is its height in the world.
fragment float4 fxEmberFragment(FxFlat in [[stage_in]], constant Frame& F [[buffer(0)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], device const FxEmber* list [[buffer(6)]]) {
  device const FxEmber& E = list[in.one]; float grain = E.what.x == 1 ? fxPitch(F) : max(fxPitch(F), 5.5 / 36 * 2); float2 p = (floor(fxPoint(float2(fxCell(in.at.xy, F)) + 0.5, F) / grain) + 0.5) * grain; uint kind = E.what.x, seed = E.what.z; float force = E.at.w, clock = A.clock.x, behind = seenAt(uint2(int2(in.at.xy) * F.origin.z + F.origin.xy), F, kept, layer, tiles).s; float3 tint = fxRGB(E.what.y); float4 out = 0; float best = -1e9;
  int count = kind == 1 ? 1 + int(force * 2) : kind == 2 ? 3 + int(force * 3) : kind == 3 ? 3 : kind == 9 ? 1 : 1 + int(force * 3);
  for (int i = 0; i < count; i++) { float4 h = fxUnit(fxHash(int2(int(seed >> 8), i), 501)), g = fxUnit(fxHash(int2(int(seed >> 8), i), 503)); float3 at = E.at.xyz + float3((h.xy - 0.5) * 32, 0); float2 d = (p - projectWorld(at)) * float2(1, -1); float up = d.y; // projected units
    if (kind == 1) {
      float tall = (1.1 + 4.3 * force) * (0.45 + h.w * 0.82), u = up / tall;
      float s = (at.z + max(0.0, up) / 5.5 * 36) / RISE + 4, x = d.x / (0.55 + 0.92 * force);
      if (abs(x) > 1.65 || u < -0.19 || u > 1.35 || s < behind || s < best) continue;
      float2 flame = fxLick(x, u, clock * (0.7 + h.x), seed + uint(i), clamp((A.weather.x - A.weather.y) * 0.45, -0.66, 0.66), false);
      if (flame.x <= 0) continue;
      float3 c = flame.y > 4 ? float3(1, 0.97, 0.72) : flame.y > 2.8 ? float3(1, 0.78, 0.24) :
        flame.y > 1.5 ? float3(1, 0.39, 0.09) : u < 0.15 ? float3(0.37, 0.48, 0.97) : float3(0.84, 0.16, 0.1);
      out = float4(c, 1); best = s; continue; }
    if (kind == 2) {
      float life = fract(clock * 0.45 + h.z), tw = sin(life * 3.14159), rise = life * 4.5 * (0.5 + g.x);
      if ((at.z + rise * 6.5) / RISE + 6 < behind) continue;
      // Magic on a God Box tile. A point, with a single art cell on each side at its brightest.
      float2 centre = floor(fxCellAt(projectWorld(at) - float2(0, rise), F));
      float2 r = abs(float2(fxCell(in.at.xy, F)) - centre);
      if (r.x + r.y > (tw > 0.7 && fxPitch(F) < 0.35 ? 1 : 0)) continue;
      float3 hue = 0.62 + 0.38 * cos(6.283 * (float3(0, 0.33, 0.67) + h.w));
      out = float4(r.x + r.y == 0 ? mix(hue, float3(1), tw * 0.8) : hue, tw * 0.95);
      continue;
    }
    if (kind == 3) { float t = clock * (0.35 + 0.3 * g.x) + h.z, life = fract(t); float4 k = fxUnit(fxHash(int2(int(floor(t)), int(seed >> 8) + i), 507)); at = E.at.xyz + float3((k.xy - 0.5) * 32, 0); d = (p - projectWorld(at)) * float2(1, -1); float size = min(1.0, life * 2.4) * (0.55 + 0.7 * k.z);
      if (life < 0.62) { float r = length(d * float2(1, 1.25) - float2(0, size * 0.4)); if (at.z / RISE + 5 > behind && r < size) out = float4(d.y > size * 0.55 && d.x < 0 ? float3(1, 0.98, 0.8) : r > size * 0.72 ? tint * 0.8 : float3(1, 0.8, 0.36), 1); }
      else { float fly = (life - 0.62) / 0.38; for (int j = 0; j < 3; j++) { float2 b = float2((float(j) - 1) * 1.7 * fly, 3.6 * fly * (1.3 - fly) * (j == 1 ? 1.4 : 1)); if (all(abs(d - b) < grain * 0.7) && (at.z + b.y * 6.5) / RISE + 6 > behind) out = float4(1, 0.72, 0.3, 1 - fly * 0.6); } } continue; }
    if (kind == 5) { float t = clock * (0.3 + 0.25 * g.x) + h.z, life = fract(t); float4 k = fxUnit(fxHash(int2(int(floor(t)), int(seed >> 8) + i), 509)); at = E.at.xyz + float3((k.xy - 0.5) * 30, 0); d = (p - projectWorld(at)) * float2(1, -1); float size = min(1.0, life * 1.6) * (0.5 + 0.7 * k.z), r = length(d * float2(1, 1.2) - float2(0, size * 0.5)); if (at.z / RISE + 5 < behind) continue;
      if (life < 0.8 ? r < size : abs(r - size * 1.3) < grain * 0.5) out = float4(life < 0.8 && d.x < -size * 0.2 && d.y > size * 0.6 ? float3(1) : min(1.0, tint * (r > size * 0.7 ? 0.8 : 1.15)), life < 0.8 ? 0.85 : 0.6); continue; }
    if (kind == 9) { float beat = floor(clock * 3 + h.z * 40); float4 k = fxUnit(fxHash(int2(int(beat), int(seed >> 8)), 511)); if (k.w > 0.1 * (0.5 + force)) continue; at = E.at.xyz + float3((k.xy - 0.5) * 30, 0); d = (p - projectWorld(at)) * float2(1, -1); float f = fract(clock * 3 + h.z * 40), r = length(d - float2(0, 0.6)); if (at.z / RISE + 6 > behind && f < 0.4 && (min(abs(d.x), abs(d.y - 0.6)) < grain * 0.5 ? r < 1.6 : r < 0.5)) out = float4(mix(tint, 1, 0.6), 0.95); continue; }
    // Loose specks: sparks rise fast, spores slowly, fireflies wander and blink, bits of rot jump.
    float pace = kind == 4 ? 0.5 : kind == 7 ? 0.12 : kind == 8 ? 0.4 : 0.16, t = clock * pace * (0.7 + 0.6 * g.x) + h.z, life = fract(t); float2 b = kind == 4 ? float2(sin(life * 7 + h.w * 6) * 0.9, life * 7) : kind == 7 ? float2(sin(clock * 0.6 + h.w * 6.3) * 1.4, life * 6) : kind == 8 ? float2(floor(life * 4) - 1.5, floor(life * 6)) : float2(sin(clock * 0.7 + h.w * 6.3) * 2.4, 2 + 1.4 * sin(clock * 0.53 + g.y * 6.3));
    float bright = kind == 6 ? smoothstep(0.1, 0.5, sin(clock * (1 + g.z) + h.z * 6.3)) * (0.35 + 0.65 * A.sun.w) : kind == 7 ? sin(life * 3.14159) * 0.8 : 1 - life; float size = kind == 8 ? grain * 1.1 : grain * 0.62; float2 r = abs(d - b); if ((at.z + b.y * 6.5) / RISE + 6 < behind || bright <= 0.02) continue;
    if (max(r.x, r.y) < size) out = float4(kind == 6 ? mix(tint, 1, 0.5) : tint, 0.95 * bright); else if (kind == 6 && r.x + r.y < size * 3 && out.a < 0.2) out = float4(tint, 0.3 * bright); }
  if (out.a <= 0.01) discard_fragment(); return float4(out.rgb * out.a, out.a); }
