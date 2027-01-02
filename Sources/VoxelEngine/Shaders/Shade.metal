#include "Layout.h"
// Lighting: one material response for every visible sample, ported from the app's CityPixelLighting. Colours are 0...255 in encoded sRGB.
struct SkyTable {                           // Lighting.swift fills this, in this order
  float4 ramps[126];                        // scale and lift for 9 materials at 7 brightness bands
  float4 sun, ink, edge, direct, snowStone, snowPlant;
  float4 leaf, bloom;                       // foliage tint; w = retained, dormancy
  float4 energy;                            // ambient, direct, lamps, wet
  float4 weather;                           // flash, snow, shroud, pool strength
  float4 mist, air;                         // haze; night, overcast
  float4 calendar;                          // winter, turning leaves, blossom, unused
};
struct GroundPaint { float4 map; };          // projected origin of the ink texture, texels per unit, 1 = present
struct Surface { float3 albedo; uint material; float3 n; float ao, rim, glow; bool lens; bool bare; }; // bare: lying snow is already in the colour

constant float3 RESPONSE[9] = { {1.00, 0.08, 0.065}, {0.93, 0.09, 0.085}, {0.96, 0.07, 0.060}, {1.10, 0.28, 0.035}, {1.18, 0.24, 0.040}, {0.99, 0.16, 0.065}, {1.05, 0.05, 0.090}, {1.05, 0.025, 0}, {0.93, 0.07, 0} }; // diffuse, glint, dither
constant uint STONE = 1, GLASS = 3, FOLIAGE = 6, MEADOW = 7;

static inline float ramp(float a, float b, float x) { float t = saturate((x - a) / (b - a)); return t * t * (3 - 2 * t); }
static inline int bayer16(int2 c) { return int((0x5D7F91B36E4CA280ul >> ulong(((c.y & 3) * 4 + (c.x & 3)) * 4)) & 15ul); }
static inline float3 rgbOf(uint c) { return float3((c >> 16) & 255, (c >> 8) & 255, c & 255); }
static inline float3 respond(constant SkyTable& sky, float3 base, uint kind, float rank, float direct) {
  uint band = uint(rank), i = kind * 7 + band; float3 c = base * sky.ramps[i * 2].xyz + sky.ramps[i * 2 + 1].xyz;
  if (RESPONSE[kind].z == 0 && band < 6) c = mix(c, base * sky.ramps[i * 2 + 2].xyz + sky.ramps[i * 2 + 3].xyz, rank - float(band));
  return c + c * sky.direct.xyz * direct; }

static inline float beamAt(device const Lamp& L, float3 d) { if (L.beam.w == 0) return 1;
  float ahead = -(L.beam.x * d.x + L.beam.y * d.y); if (ahead <= 0) return 0;
  float aside = abs(L.beam.x * d.y - L.beam.y * d.x), w = ahead * L.beam.z, e = saturate(1 - aside * aside / (w * w)); return e * e * saturate(ahead * 14 / L.point.w); }
static inline float3 lampLight(float3 p, float3 n, float3 pigment, device const Lamp* lamps, uint2 run, float strength) { if (strength <= 0) return 0; float total = 0; float3 colour = 0;
  for (uint i = run.x; i < run.y; i++) { device const Lamp& L = lamps[i]; float3 d = L.point.xyz - p; float far2 = dot(d, d), r = L.point.w; if (far2 >= r * r) continue;
    float facing = dot(n, d); if (facing <= 0) continue; float f = 1 - far2 / (r * r), a = f * f * min(1.0, facing / sqrt(far2)) * L.colour.w * strength * beamAt(L, d); total += a; colour += L.colour.xyz * a; }
  if (total < 1.0 / 32) return 0;
  return colour * (min(1.0, round(total * 16) / 16) / total) * (pigment * (0.41 / 255) + 0.51); }
// A lamp's pool on a flat receiver: the planar section of its sphere, screened on.
static inline float3 lampPool(float3 c, float3 p, device const Lamp* lamps, uint2 run, float gain) { if (gain <= 0) return c;
  for (uint i = run.x; i < run.y; i++) { device const Lamp& L = lamps[i]; float3 d = L.point.xyz - p; float r = L.point.w, dz = d.z / r, sec = 1 - dz * dz; if (sec <= 0) continue;
    float f = max(0.0, 1 - dot(d.xy, d.xy) / (r * r * sec)); f *= f * beamAt(L, d); if (f <= 0) continue;
    float power = L.colour.w * gain * sec * sec, over = power - 0.58, cover = over > 0 ? 0.58 + 0.30 * over / (0.30 + over) : power, toe = min(1.0, f * 8);
    c += (255 - c) * L.colour.xyz / 255 * (f * toe * (2 - toe) * cover); }
  return c; }

// How far a bolt lifts one sample, apart from the strength. An upward face is about 0.30.
static inline float flashFactor(float3 n, float rim) { float f = max(0.0, dot(n, normalize(float3(0.38, -0.47, 0.80)))); return 0.045 + 0.32 * f + rim * (0.30 + 0.41 * f); }
// cell: art-pixel coordinate for the ordered grain. averaged: a coarse level, where each texel must clip its glow before it is averaged.
static float3 shade(Surface m, constant SkyTable& sky, float snow, float scale, int2 cell, float3 p, device const Lamp* lamps, uint2 run, float sunlit, bool averaged) {
  float3 k = RESPONSE[m.material], base = m.albedo; float up = ramp(0.35, 0.75, m.n.z), cover = m.material == FOLIAGE ? 0.42 : 1, direct0 = sky.energy.y * sunlit, wet = sky.energy.w;
  float ao = m.ao / 255, rim = m.rim / (255 * max(1.0, scale)), local = snow / 15, pulse = m.glow * (m.lens ? 1 : 0.28 + 0.72 * sky.energy.z);
  if (m.material == MEADOW || m.material == FOLIAGE) { float value = (base.x + 2 * base.y + base.z) * 0.25, needle = ramp(-22, 6, base.z - base.x) * sky.bloom.w * 0.86;
    base = (base * sky.leaf.w + sky.leaf.xyz * value + sky.bloom.xyz) * (1 - needle) + base * needle;
    float rest = local < 1 && !m.bare ? max(0.0, (sky.weather.y - local) / (1 - local)) : 0; base = mix(base, sky.snowPlant.xyz, rest * up * cover); }
  float angle = max(0.0, dot(m.n, sky.sun.xyz)), direct = angle * direct0 * k.x, tone = sky.energy.x * (0.15 + 0.85 * ((1 + m.n.z) * 0.5)) + direct - 0.28 * ao;
  float grain = (float(((cell.y & 1) * 3) ^ ((cell.x & 1) * 2)) - 1.5) * k.z * (0.7 + 0.3 * ao), rank = clamp(tone * 6 + (k.z == 0 ? 0 : 0.5 + grain), 0.0, 6.0);
  float3 c;
  if (snow > 0 && float(bayer16(cell)) < snow * (16.0 / 15) * up * cover) { uint i = m.material * 7 + uint(rank);
    c = (m.material == MEADOW || m.material == FOLIAGE ? sky.snowPlant : sky.snowStone).xyz * sky.ramps[i * 2].xyz + sky.ramps[i * 2 + 1].xyz; }
  else { c = respond(sky, base, m.material, rank, direct);
    if (rim > 0) { c = mix(c, sky.ink.xyz, rim * (0.64 - 0.23 * angle)); c += max(0.0, sky.edge.xyz - c) * (rim * angle * direct0 * k.y); }
    if (wet > 0) c += max(0.0, float3(139, 204, 246) - c) * (wet * max(0.0, m.n.z) * (1 - ao) * k.y * (0.32 + 1.85 * rim)); }
  c += lampLight(p, m.n, base, lamps, run, sky.energy.z);
  // The product passes weather.x as 0 and lifts the shown picture instead. A non-zero value bakes the bolt here, which is how the difference is measured.
  if (sky.weather.x > 0) c += max(0.0, float3(220, 241, 255) - c) * (sky.weather.x * flashFactor(m.n, rim));
  if (pulse > 0) { float3 glow = base * 1.04 + float3(51, 46, 37); if (averaged) glow = min(glow, 255.0); c += max(0.0, glow - c) * pulse; }
  return clamp(c, 0.0, 255.0); }
static inline float3 haze(float3 c, float height, int2 cell, constant SkyTable& sky) { if (sky.weather.z == 0) return c;
  int r = bayer16(cell); float d = saturate((7.2 - height / TEXELS) / 5.4); return mix(c, sky.mist.xyz, floor(d * 8 + float(r) / 16) / 8 * (0.87 + float(r & 3) * 0.025)); }

static inline float3 normalOf(Ray h, device const Slot& I) { uint n = h.b & 0xFFFF; float2 r = I.rot.xy; float3 v;
  if (n == FACE_NORMAL) { uint f = h.info & 7; if (f == 3) return float3(0, 0, 1); float2 l = float2(r.x + r.y, r.x - r.y); v = f == 1 ? float3(sign(l.x), 0, 0) : float3(0, sign(l.y), 0); }
  else { float2 e = float2(n & 255, n >> 8) / 254 * 2 - 1; v = float3(e, 1 - abs(e.x) - abs(e.y)); if (v.z < 0) v.xy = (1 - abs(v.yx)) * select(float2(-1), float2(1), v.xy >= 0); v = normalize(v); }
  return float3(r.x * v.x - r.y * v.y, r.y * v.x + r.x * v.y, v.z); }
static inline Surface surfaceOf(Ray h, device const Scene& S, constant SkyTable& sky) { device const Slot& I = S.slots[slotOf(h)]; Surface m;
  m.albedo = rgbOf(h.a); m.material = min((h.a >> 24) & 15, 8u); m.ao = float(h.a >> 28) * 17; m.rim = 0; m.n = normalOf(h, I); float e = float((h.b >> 16) & 255) / 255; uint g = h.b >> 24; m.glow = e; m.lens = m.material == GLASS && e == 1;
  if (g) { bool on = (g >> 5) < I.wear.z && ((S.lit[I.wear.y + (g >> 5)] >> (g & 31)) & 1); float dark = round(4 * sky.air.x) / 4; m.lens = true; m.glow = on ? e * max(0.25, dark) : 0; // rooms brighten in four steps toward night
    if (on && m.material == GLASS && (I.wear.w >> 24)) m.albedo = mix(m.albedo, rgbOf(I.wear.w), max(0.5, dark)); }
  return m; }
// One clock and palette per crown, independent of slot reuse and voxel LOD.
static inline float4 crownSeed(device const Slot& I) { return gFour(int2(floor(I.pivot.xy / TEXELS)), 463); }
static inline float turned(float4 seed, float autumn) { return smoothstep(0.0, 0.16, autumn - seed.x * 0.84); }
static inline float3 leafGold(float4 seed) {
  return seed.y < 0.33 ? float3(247, 179, 42) : seed.y < 0.69 ? float3(229, 111, 35) : float3(191, 63, 36);
}
// Change pigment before illumination so folds, ink, lamps and the different faces of
// a roof survive. Return the amount of blue moonlight the fresh snow reflects.
static float dress(thread Surface& m, float3 p, device const Slot& I, uint flags, float3 year) {
  if (m.glow > 0 || m.lens) return 0;
  float height = saturate((p.z - I.low.z) / max(1.0, I.high.z - I.low.z));
  if ((flags & 32) && (m.material == FOLIAGE || (m.material == 0 && height > 0.36))) {
    float4 h = crownSeed(I);
    float value = dot(m.albedo, float3(0.25, 0.58, 0.17));
    float3 gold = min(255.0, leafGold(h) * clamp(0.32 + value / 196, 0.48, 1.28));
    m.albedo = mix(m.albedo, gold, 0.91 * turned(h, year.y));
    m.albedo = mix(m.albedo, value * float3(0.87, 0.84, 0.65), 0.62 * year.x);
    if (year.z > 0) {
      float4 petal = gFour(int2(floor((p.xy + p.z * float2(0.41, -0.37)) / 3)), 467);
      if (petal.x < 0.15 * year.z) m.albedo = petal.y < 0.6 ? float3(253, 160, 184) : float3(255, 241, 215);
    }
  }
  if (!(flags & 16) || year.x <= 0 || m.n.z < 0.38 || height < 0.23) return 0;
  float2 u = p.xy + p.z * float2(0.32, 0.53);
  float line = 0.24 + gNoise(u / 9, 469) * 0.61 + gUnit(int2(floor(u / 3)), 471) * 0.19;
  float depth = 0.67 * year.x + 0.42 * (height - 0.5) + 0.32 * (m.n.z - 0.87) - line;
  if (depth <= 0) return 0;
  float snow = depth < 0.06 ? 0.65 : 0.94;
  m.albedo = mix(m.albedo, depth < 0.12 ? float3(196, 219, 244) : float3(241, 247, 255), snow);
  return snow * (1 - m.ao / 400) * (1 - m.rim / 320);
}
static inline float3 moonSnow(float3 c, float snow, float night, bool sunny) {
  float3 pale = sunny ? float3(177, 205, 243) : float3(132, 161, 206);
  return c + max(0.0, pale - c) * (snow * night * 0.86);
}

// A sample near one tile, given from that tile's own corner in the torus. Dividing by the size of the torus for every look costs more than the look.
static inline Ray seenNear(uint2 corner, int2 d, constant Frame& F, device const Ray* kept, device const Ray* layer, device const ushort* tiles) { int2 n = int2(F.size.xy), r = int2(corner) + d; r = select(r, r + n, r < 0); r = select(r, r - n, r >= n); uint2 q = uint2(r), t = q >> 4;
  uint k = tiles[t.y * uint(F.origin.w) + t.x]; return k ? layer[(k - 1) * 256 + (q.y & 15) * 16 + (q.x & 15)] : kept[q.y * F.size.x + q.x]; }
static inline uint2 nextCell(uint2 P, int2 d, constant Frame& F) { if (F.cam.w <= 0) return uint2(int2(P) + d); int2 c = cellOf(P, F); uint2 q = P; for (int i = 0; i < 8; i++) { q = uint2(int2(q) + d); if (any(cellOf(q, F) != c)) break; } return q; }

// Keep the receiver's colour. Less red sky reaches a sheltered surface than blue, especially by moonlight.
static inline float3 inShade(float3 c, float amount, constant Frame& F, constant SkyTable& sky) {
  if (F.sunRay.w <= 1) return mix(c, F.ink.xyz, amount);
  return c * (1 - amount * float3(1, 0.89, 0.59 - 0.29 * sky.air.x)); }

// A low, non-solid model (grass, sheaf, flowers) shares one patch across its stems.
static inline bool clump(device const Slot& item, float3 size, float z) {
  return ((item.wear.x >> 8) & 3) == 2 && size.z < max(size.x, size.y) && abs(item.low.z - z) < 3; }

// A seam only beside low voxels. Ignore roofs and branches crossing the view ray.
static inline float footing(float3 p, float2 base, int2 b, uint2 T, uint2 corner, constant Frame& F, device const Scene& S, device const Ray* rays, device const Ray* layer, device const ushort* table) {
  float pitch = max(F.cam.z, F.cam.w), reach = max(1.0, round(0.28 / pitch)) * pitch;
  float shade = 0;
  if (all(b >= 0) && all(b < int2(F.size.zw))) {
    uint bin = b.y * F.size.z + b.x;
    for (uint i = S.viewStart[bin]; i < S.viewStart[bin + 1]; i++) {
      device const Slot& item = S.slots[S.viewList[i]];
      float3 size = item.high.xyz - item.low.xyz;
      if (!clump(item, size, p.z)) continue;
      float2 d = abs(2 * p.xy - item.low.xy - item.high.xy) / (size.xy + 3);
      float r = dot(d, d); shade = max(shade, r < 0.7 ? 0.26 : r < 1.2 ? 0.13 : 0); } }
  for (int i = 0; i < 4; i++) {
    float2 d = float2(i == 0 ? -1 : i == 1 ? 1 : 0, i == 2 ? -1 : i == 3 ? 1 : 0);
    int2 at = int2(floor((base + d * reach - F.cam.xy) / F.cam.z));
    Ray e = seenNear(corner, at - int2(T), F, rays, layer, table);
    if (!isVoxel(e)) continue;
    float z = e.s * RISE - p.z;
    if (z < -1 || z >= 9) continue;
    device const Slot& item = S.slots[slotOf(e)];
    float3 size = item.high.xyz - item.low.xyz;
    if (clump(item, size, p.z)) continue;
    float weight = (0.32 - 0.022 * abs(z)) * mix(0.65, 1.0, ramp(1, 8, size.z));
    shade = max(shade, weight); }
  return shade; }

// One 16x16 tile of samples: light each, then average. Averaging comes last, in encoded space, so towers do not sparkle.
kernel void lightTiles(constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* rays [[buffer(2)]], device const uint2* tiles [[buffer(3)]], device const Ray* layer [[buffer(5)]], device const ushort* table [[buffer(6)]],
                       constant SkyTable& sky [[buffer(7)]], constant GroundPaint& G [[buffer(8)]], constant uint& thin [[buffer(9)]], texture2d<float, access::write> picture [[texture(0)]], texture2d<float> ink [[texture(1)]], texture2d<float, access::write> bolt [[texture(2)]],
                       uint3 g [[threadgroup_position_in_grid]], uint3 l [[thread_position_in_threadgroup]]) {
  constexpr sampler soft(filter::linear, address::clamp_to_zero, coord::pixel), crisp(filter::nearest, address::clamp_to_zero, coord::pixel);
  uint side = uint(F.origin.z); if (l.x * side >= 16 || l.y * side >= 16) return;
  uint2 T = tiles[g.x] * 16, corner = T % F.size.xy, P = T + l.xy * side;
  // Ink is painted at the pitch of the display: every ray of a pixel takes the one texel under its middle. Only while a zoom stretches or squeezes it is it blended.
  float2 middle = (float2(P) + 0.5 * float(side)) * F.cam.z + F.cam.xy; float pitch = G.map.z * F.cam.z * float(side); bool fits = pitch > 0.99 && pitch < 1.5;
  float4 sum = 0; float ksum = 0, ssum = 0; float shadowed = F.ink.w; bool onBuildings = F.look.x > 0;
  for (uint j = 0; j < side; j++) for (uint i = 0; i < side; i++) { if (thin && i != j) continue; // the two rays on the diagonal
    uint2 q = P + uint2(i, j); Ray h = seenNear(corner, int2(q - T), F, rays, layer, table); if (h.b == 0 && h.s < -1e8) continue;
    float2 pp = projectedOf(q, F); int2 cell = cellOf(q, F); float3 p = float3(groundOf(pp), 0) + h.s * float3(1, 1, RISE), c; bool sunny = h.info & LIT;
    int2 b = int2(floor((pp - F.bins.xy) * F.bins.z)); uint2 run = 0; if (all(b >= 0) && b.x < int(F.size.z) && b.y < int(F.size.w)) { uint k = b.y * F.size.z + b.x; run = uint2(S.lampStart[k], S.lampStart[k + 1]); }
    if (!isVoxel(h)) { int2 t = clamp(int2((p.xy - S.land.xy) * S.land.z), 0, int2(S.landSize.xy) - 1); uint face = h.info & 7;
      uint paint = face ? h.a : S.paint[t.y * int(S.landSize.x) + t.x] & 0x1FFFFFFF; // the top bits are fxShore's
      // A cliff is lit as if it faced up, and it takes no snow and no ground ink. The colour is already the rock band.
      Surface m = {rgbOf(paint), min(paint >> 24, 8u), float3(0, 0, 1), 0, 0, 0, false, face != 0 || G.map.w > 0};
      float3 own = 0; float kept = 0;
      GroundFace skin = {0, 0, 0, 0, false, 0}; if (S.landSize.z) {
        if (sunny && F.sunRay.w > 0) sunny = face == 1 ? F.sunRay.x > 0 : face == 2 ? F.sunRay.y > 0 : ((h.info & WATER) && F.sunRay.w == 1) || !groundShades(p, F, S);
        skin = groundFace(p, face, paint, F, S, sky.calendar.xyz, sunny, run);
        // A valley paints its own seasons and frost. A close-up blade must not inherit the city's meadow snow.
        if (skin.own) { m.albedo = skin.rgb; m.material = skin.material == MEADOW ? 0 : skin.material; } }
      if (G.map.w > 0 && face == 0 && !(h.info & WATER) && !skin.own) { float4 over = fits ? ink.sample(crisp, (middle - G.map.xy) * G.map.z) : ink.sample(soft, (pp - G.map.xy) * G.map.z); own = over.rgb * 255 / max(over.a, 0.01);
        m.albedo = m.albedo * (1 - over.a) + over.rgb * 255; if (over.a > 0.5) m.material = STONE;
        // Pale paint, the lip along the cliffs and the road marks, keeps some of its own colour after dark, so the coast stays legible. Snow is paint too, but much bluer; the cream flowers of the meadow are yellower and paler than any of it.
        float pale = dot(own, float3(0.3, 0.59, 0.11)); kept = 0.32 * sky.air.x * over.a * ramp(194, 206, pale) * (1 - ramp(14, 28, own.z - own.x)) * (1 - ramp(214, 222, pale) * ramp(26, 36, own.x - own.z));
        if (all(abs(own - float3(149, 157, 160)) < 11)) kept = 0.6 * sky.air.x * over.a; } // the airfield's concrete stands in its own floodlight
      if (S.landSize.z && !skin.own && face == 0) { GroundFace over = {m.albedo, m.material, 0, 0, false, 0}; uint2 n = S.landSize.xy; uint2 z = S.skin[uint(t.y) * n.x + uint(t.x)].zw; if (z.x) { gLayers(over, z.x, z.y, p.xy, gGrain(F), 1); m.albedo = over.rgb; m.material = over.material; skin.light = over.light; skin.glow = over.glow; kept = 0; } }
      bool deep = p.z < -16 * TEXELS; c = mix(shade(m, sky, 0, 1, cell, p, S.lamps, 0, 1, false), own, kept); c = lampPool(c, p, S.lamps, run, sky.weather.w); if (!sunny) c = inShade(c, shadowed * (deep && (h.info & WATER) ? 0.5 : 1), F, sky);
      if (skin.glow > 0) c = max(c, mix(c, skin.light, skin.glow));
      if (skin.snow > 0) c = moonSnow(c, skin.snow, sky.air.x, sunny);
      ssum += (sunny || (h.info & WATER)) ? 0 : shadowed;
      if (face == 0 && !(h.info & WATER) && p.z < -8 * TEXELS) c += max(0.0, float3(126, 158, 208) - c) * (0.26 * sky.air.x);
      if (h.info & WATER) { float3 back = sky.mist.xyz; if (h.b) { Ray r = h; r.info &= ~WATER; Surface seen = {rgbOf(r.a), min((r.a >> 24) & 15, 8u), float3(0, 0, 1), 0, 0, 0, false, true}; if (slotOf(r)) { seen = surfaceOf(r, S, sky); seen.ao = 0; } // slot 0 is the canyon wall
        if (slotOf(r) && (r.info & 7) == 3) seen.n = 0; // a mirrored ray climbs, so it meets undersides, never tops: no sun, half the sky
        back = shade(seen, sky, 0, 1, cell, p, S.lamps, 0, 1, true); }
        Surface white = {float3(255), 0, float3(0, 0, 1), 0, 0, 0, false}; float3 light = lampPool(shade(white, sky, 0, 1, cell, p, S.lamps, 0, 1, false), p, S.lamps, run, sky.weather.w); if (!sunny) light = inShade(light, shadowed * (deep ? 0.5 : 1), F, sky);
        c = waterColour(h, c, back, light / 255, q, F, S, float4(sky.air.x, sky.weather.y, sky.energy.w, sky.air.y), sky.calendar.x); }
      // Past two texels per pixel the seam is smaller than a pixel; the cast carries the footing.
      if (F.sunRay.w > 1 && face == 0 && F.cam.z * float(side) <= 11 / TEXELS) {
        float contact = footing(p, pp, b, T, corner, F, S, rays, layer, table);
        c = inShade(c, contact * (sunny ? 1 : 0.62), F, sky); }
      ksum += flashFactor(float3(0, 0, 1), 0); }
    else { uint id = slotOf(h); device const Slot& I = S.slots[id]; Surface m = surfaceOf(h, S, sky); uint flags = I.wear.x >> 8; float scale = max(1.0, I.pivot.w);
      // The outline and the folds of a model, read from the neighbouring art pixels.
      Ray e[4] = { seenNear(corner, int2(nextCell(q, int2(-1, 0), F) - T), F, rays, layer, table), seenNear(corner, int2(nextCell(q, int2(1, 0), F) - T), F, rays, layer, table), seenNear(corner, int2(nextCell(q, int2(0, -1), F) - T), F, rays, layer, table), seenNear(corner, int2(nextCell(q, int2(0, 1), F) - T), F, rays, layer, table) };
      bool same[4]; int outside = 0; for (int d = 0; d < 4; d++) { same[d] = isVoxel(e[d]) && slotOf(e[d]) == id; outside += !same[d] && e[d].s < h.s; }
      if (outside && (flags & 4)) m.rim = (188 + outside * 16) * F.look.y;
      float fold = 0; if (same[0] && same[1]) fold = max(fold, e[0].s + e[1].s - 2 * h.s); if (same[2] && same[3]) fold = max(fold, e[2].s + e[3].s - 2 * h.s); fold *= RISE / F.look.z;
      if (fold > 0.6) m.ao = max(m.ao, (fold > 5 ? 88 : fold > 2.5 ? 65 : fold > 1.2 ? 42 : 24) / scale);
      float snow = (flags & 48) && any(sky.calendar.xyz > 0) ? dress(m, p, I, flags, sky.calendar.xyz) : 0;
      c = shade(m, sky, float(I.wear.x & 15), scale, cell, p, S.lamps, run, onBuildings && !sunny ? 0 : 1, S.models[uint(I.high.w)].origin.w > 1);
      if (snow > 0) c = moonSnow(c, snow, sky.air.x, sunny);
      if ((flags & 8) && m.n.z > 0.9) { c = lampPool(c, p, S.lamps, run, sky.weather.w); if (!sunny && !onBuildings) { c = inShade(c, shadowed, F, sky); ssum += shadowed; }
        if (F.sunRay.w > 1) { for (int k = 0; k < 4; k++) if (!same[k] && isVoxel(e[k]) && abs(e[k].s - h.s) < 7) { c = inShade(c, sunny ? 0.28 : 0.16, F, sky); break; } } }
      // After dark the bay keeps its shapes. Foam at the water's level stays pale, as white water does; and moonlight runs along the upper edge of what stands there, so dark wrecks part from dark water. It is cold, and lit rooms and plants are left alone.
      if (sky.air.x > 0 && m.glow == 0) { int2 t = clamp(int2((p.xy - S.land.xy) * S.land.z), 0, int2(S.landSize.xy) - 1); float2 land = S.ground[t.y * int(S.landSize.x) + t.x];
        if (m.material == 0 && land.y >= land.x && land.y < 0 && abs(p.z - land.y) < 2.5 * TEXELS && dot(m.albedo, float3(0.3, 0.59, 0.11)) > 210) c = mix(c, m.albedo, 0.42 * sky.air.x);
        else if (land.x < -8 * TEXELS) { // the moon also lies on every deck, floor and ruin top down here, or the lower half of the picture sinks into one dark tone
          bool edge = m.material != FOLIAGE && m.material != MEADOW && !same[2] && e[2].s < h.s;
          c += max(0.0, float3(126, 158, 208) - c) * ((edge ? 0.64 : 0.26 * ramp(0.4, 0.9, m.n.z)) * sky.air.x); } }
      ksum += flashFactor(m.n, m.rim / (255 * max(1.0, scale))); }
    sum += float4(haze(c, p.z, cell, sky), 255); }
  uint2 at = corner / side + l.xy; float n = float(thin ? side : side * side); picture.write(sum / (255 * n), at); bolt.write(float4(ksum / n, ssum / n, 0, 0), at); }

struct Screen { float4 at [[position]]; };
vertex Screen pictureCorner(uint v [[vertex_id]]) { return { float4(v == 1 ? 3 : -1, v == 2 ? 3 : -1, 0, 1) }; }
fragment float4 pictureOver(Screen in [[stage_in]], constant Frame& F [[buffer(0)]], constant float& sharp [[buffer(1)]], texture2d<float> picture [[texture(0)]], texture2d<float> bolt [[texture(1)]]) {
  uint2 n = uint2(picture.get_width(), picture.get_height()), p = uint2(int2(in.at.xy) + F.origin.xy / F.origin.z) % n; float4 pix = picture.read(p); float2 bs = bolt.read(p).rg; float lift = F.bins.w * bs.r;
  // Averaging four rays softens windows and trim. Give that contrast back, never beyond the brightest and darkest neighbour. Grows in after a zoom.
  if (sharp > 0 && pix.a >= 1) { float4 low = pix, high = pix, sum = 0; bool whole = true;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { if (!x && !y) continue; float4 e = picture.read(uint2(int2(p + n) + int2(x, y)) % n); whole = whole && e.a >= 1; low = min(low, e); high = max(high, e); sum += e; }
    if (whole) pix = clamp(pix + (pix - sum / 8) * sharp, low, high); }
  // A bolt baked into the shade lands before the shadow mix. After the mix the same lift is too bright by lift * shadow * (flash - ink).
  if (lift > 0) { float3 c = pix.rgb * 255, flash = float3(220, 241, 255); c += max(float3(0), flash - c) * lift; c -= lift * bs.g * (flash - F.ink.xyz); pix.rgb = max(c, 0) / 255; }
  return pix; }
