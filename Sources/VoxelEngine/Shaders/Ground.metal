#include "Layout.h"
// The ground of a land somebody plays god in: what GroundSkin says, drawn in art pixels. A city without skins never comes here.
struct GroundFace { float3 rgb; uint material; float3 light; float glow; bool own; float snow; }; // light, glow: its own light and how much of it; own: covers the ink

static inline uint gMix(uint h) { h ^= h >> 16; h *= 0x7FEB352Du; h ^= h >> 15; h *= 0x846CA68Bu; return h ^ (h >> 16); }
static inline uint gHash(int2 c, uint salt) { return gMix(uint(c.x) * 0x9E3779B1u ^ gMix(uint(c.y) * 0x85EBCA77u + salt)); }
static inline float gUnit(int2 c, uint salt) { return float(gHash(c, salt) >> 8) / 16777216; }
static inline float4 gFour(int2 c, uint salt) { uint h = gHash(c, salt); return float4(h & 255, (h >> 8) & 255, (h >> 16) & 255, h >> 24) / 256; }
static inline float3 gRGB(uint c) { return float3((c >> 16) & 255, (c >> 8) & 255, c & 255); }
static inline float gNoise(float2 p, uint salt) { int2 c = int2(floor(p)); float2 f = p - float2(c); f = f * f * (3 - 2 * f);
  return mix(mix(gUnit(c, salt), gUnit(c + int2(1, 0), salt), f.x), mix(gUnit(c + int2(0, 1), salt), gUnit(c + 1, salt), f.x), f.y); }
// The nearest of scattered points: what lies about it, how far off it is, how far the seam to the next one is.
struct GroundCell { float2 d; float r, seam; int2 id; };
static GroundCell gCells(float2 p, float loose, uint salt) { int2 c = int2(floor(p)); GroundCell o; o.r = 9; float2 best = 0; for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { int2 k = c + int2(x, y); float2 at = float2(k) + 0.5 + (gFour(k, salt).xy - 0.5) * loose, d = p - at; float r = dot(d, d); if (r < o.r) { o.r = r; o.d = d; o.id = k; best = at; } }
  o.seam = 9; for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { int2 k = c + int2(x, y); if (all(k == o.id)) continue; float2 at = float2(k) + 0.5 + (gFour(k, salt).xy - 0.5) * loose, way = at - best; o.seam = min(o.seam, dot((at + best) * 0.5 - p, way) / max(0.01, length(way))); }
  o.r = sqrt(o.r); return o; }

// Up the picture is towards smaller x and y, light comes from the upper left: + here is the lit side.
static inline float gLit(float2 d) { return -(d.x * 0.25 + d.y * 0.97); }
// The large shapes stay put as the art pixel grows. Small marks come in little groups,
// never a new scattering at each zoom. Plants and ore have their own models above this.
static GroundFace gPattern(uint kind, float2 u, float q, float3 base, float3 A, float3 B, float lush, thread float& broad) {
  // u already comes from projectedOf, the same art pixel that hits a roof or a face.
  // A second square grid in world space would turn those pixels into diamonds.
  broad = gNoise(u / 155, 3) * 0.68 + gNoise(u / 52, 5) * 0.23 + gNoise(u / 7, 9) * 0.09;
  float3 lo = base * 0.96, hi = min(255.0, base * 1.035 + 1);
  GroundFace o = {broad < 0.36 ? lo : broad > 0.64 ? hi : base, 0, 0, 0, true, 0};
  bool near = q <= 4;
  switch (kind) {
  case 1: case 2: case 3: case 11: case 14: case 27: case 30: { // turf, moss, marsh, night, rings, fallen petals, clover
    o.material = 7;
    if (!near) break;
    float4 seed = gFour(int2(floor(u / 32)), 11);
    if (seed.x > 0.18 + lush * 0.52 || broad < 0.41) break;
    float2 d = fract(u / 32) * 32 - (9 + seed.yz * 14);
    float2 p = float2(d.x - d.y, d.x + d.y);
    if (kind == 1) {
      // A small family of blades with the occasional blossom or pebble.
      if (seed.w < 0.09 && length(d) < 2.4) { o.rgb = seed.w < 0.045 ? B : float3(177, 170, 139); break; }
      if (seed.w < 0.72 && p.x < -4) p = (p + float2(8, seed.z * 12 - 6)) * 1.3;
      else if (seed.w < 0.42 && p.x > 5) p = (p - float2(9, seed.y * 14 - 7)) * 1.45;
      p.y *= 0.8 + 0.55 * seed.y;
      if (abs(p.y) < 4 && (abs(abs(p.x) + p.y * 0.55 - 2) < 1.25 || (abs(p.x) < 1 && p.y < 0))) o.rgb = A;
      else if (abs(p.x) < 4 && abs(p.y - 4) < 1.4) o.rgb = base * 0.89;
    } else if (kind == 3) { // reed tips
      if ((abs(p.x) < 1.6 && abs(p.y) < 7) || (abs(p.x - 5) < 1.6 && abs(p.y - 2) < 4)) o.rgb = mix(base, A, 0.48);
    } else if (kind == 14 || kind == 30) {
      float r = length(d);
      if (kind == 14 ? abs(r - 8) < 1.8 : length(abs(d) - 2.6) < 2.2) o.rgb = mix(base, A, 0.48);
    } else if (kind == 27 || kind == 11) {
      if (length(d) < 2.6 || length(d - float2(6, -3)) < 2) {
        o.rgb = mix(base, A, 0.6);
        if (kind == 11) { o.light = B; o.glow = 0.42; }
      }
    } else if (length(d) < 4) o.rgb = mix(base, A, 0.77);
    break; }
  case 4: { // a long, shallow windward edge
    float drift = fract((u.y + 0.3 * u.x + 28 * gNoise(u / 83, 51)) / 72);
    if (drift < 0.12) o.rgb = mix(base, A, 0.35);
    break; }
  case 5: case 15: case 16: case 19: { // crust, cracks, flagstone, rock
    o.material = 1;
    if (!near || broad < 0.52) break;
    GroundCell c = gCells(u / 55, 0.78, 61);
    if (c.seam < 0.035) {
      o.rgb = base * 0.91;
      if ((kind == 5 || kind == 16) && broad > 0.69) { o.light = B; o.glow = 0.44; }
    } else if (kind == 19 && c.r < 0.12) o.rgb = mix(base, A, 0.4);
    break; }
  case 6: case 12: break; // snow and cloud banks
  case 7: case 17: case 24: case 26: { // plates, cobbles, planks, tiles
    float2 size = kind == 24 ? float2(52, 14) : kind == 17 ? float2(21, 15) : float2(36);
    float2 grid = u / size;
    if (kind == 17 || kind == 24) grid.x += 0.5 * floor(grid.y);
    float2 f = fract(grid) * size;
    if (near && min(f.x, f.y) < 2) o.rgb = base * 0.91;
    else if (kind == 7 && near && length(f - 6) < 2.5) o.rgb = mix(base, A, 0.4);
    break; }
  case 8: { // paired copper pads
    if (!near || broad < 0.54) break;
    float2 p = fract(u / 48) * 48 - 24;
    if (abs(p.x) < 1.5 && abs(p.y) < 10) o.rgb = mix(base, A, 0.46);
    if (length(float2(p.x, abs(p.y) - 10)) < 3.2) o.rgb = mix(base, B, 0.55);
    break; }
  case 9: case 25: { // glass and ice catch the light in facets
    if (near && broad > 0.56 && gCells(u / 66, 0.85, 101).seam < 0.035) o.rgb = mix(base, A, 0.55);
    break; }
  case 10: case 13: { // sugar swirls and bundled cables
    float w = (u.x + 0.45 * u.y) / 54 + gNoise(u / 78, 111);
    if (broad > 0.45 && fract(w) < 0.13) o.rgb = mix(base, A, 0.24);
    break; }
  case 18: { // cultivated rows, real wheat grows above
    float row = fract(u.y / 18);
    o.rgb = row < 0.22 ? base * 0.91 : row < 0.42 ? hi : base;
    if (near && lush > 0.05 && abs(row - 0.6) < 0.11 && fract(u.x / 12) < 0.32) o.rgb = mix(base, A, 0.72);
    break; }
  case 20: { float m = gNoise(u / 26, 201) * 0.6 + gNoise(u / 11, 203) * 0.4; o.rgb = m > 0.64 ? A : m > 0.46 ? base : m > 0.34 ? lo : base * 0.66; float up = gNoise((u + float2(1.5, 4)) / 26, 201) * 0.6 + gNoise((u + float2(1.5, 4)) / 11, 203) * 0.4; if (m - up > 0.055) o.rgb = min(255.0, A * 1.25 + 24); // ooze
    GroundCell c = gCells(u / 22, 0.9, 205); if (gUnit(c.id, 207) < 0.3 + 0.4 * lush) { float r = c.r * 22; if (r < 4.4) o.rgb = r < 2.6 ? mix(A, B, 0.6) : lo * 0.8; if (length(c.d * 22 + float2(1, 2.4)) < 1.3) o.rgb = 255; } o.light = B; o.glow = 0.14 + 0.2 * lush * step(0.6, m); o.material = 3; break; }
  case 21: { GroundCell c = gCells((u + 7 * float2(gNoise(u / 13, 211), gNoise(u / 13, 213))) / 25, 0.95, 215); float w = c.seam; float crust = 0.09 + 0.2 * lush; o.material = 1; // molten
    if (w > crust + 0.05) { o.rgb = gLit(c.d) > 0.16 ? min(255.0, base * 1.35) : base; o.light = B; o.glow = 0.05; } else { float3 x = w < crust * 0.3 ? float3(255, 244, 190) : w < crust * 0.72 ? A : w < crust ? B : B * 0.6; o.rgb = x; o.light = x; o.glow = w > crust ? 0.5 : 1; } break; }
  case 22: { // reef
    if (near && broad > 0.67 && gCells(u / 36, 0.76, 221).r < 0.12) { o.light = B; o.glow = 0.48; }
    break; }
  case 28: { GroundCell c = gCells(u / 27, 0.75, 281); float m = gLit(c.d); o.rgb = m > 0.26 ? A : m > -0.16 ? base : lo; if (c.seam < 0.05) o.rgb = base * 0.6; float2 d = float2(c.d.x - c.d.y, c.d.x + c.d.y) * 0.707 * 27; float open = gUnit(c.id, 283); // moss that looks back
    if (open < 0.22 + 0.5 * lush) { float lid = 4.2 - d.x * d.x * 0.075; if (abs(d.y) < lid) { o.rgb = float3(236, 226, 196); float r = length(d - float2((gUnit(c.id, 285) - 0.5) * 5, 0)); if (r < 3) { o.rgb = B; o.light = B; o.glow = 0.7; } if (r < 1.3) { o.rgb = 14; o.glow = 0; } } else if (abs(d.y) < lid + 1.6 && lid > -0.5) o.rgb = base * 0.45; } else if (open < 0.9 && abs(d.y - d.x * d.x * 0.05) < 0.9 && abs(d.x) < 5) o.rgb = base * 0.42; o.material = 6; break; }
  case 29: { int2 k = int2(floor(u / 6)); float4 r = gFour(k, 291); int2 big = int2(floor(u / 18)); float tear = gUnit(big, 293), wave = gNoise(u / 38, 295); o.rgb = r.x > 0.7 ? A : r.x > 0.3 ? base : lo * 0.8; if (tear < 0.2) o.rgb = base * 0.28; if (r.y < 0.1 + 0.2 * lush && wave > 0.36) { o.rgb = B; o.light = B; o.glow = 0.9; } else if (r.y > 0.95) { o.rgb = float3(80, 232, 226); o.light = o.rgb; o.glow = 0.7; } // rot
    if (fract(u.y / 18) < 0.12 && tear > 0.6) o.rgb = min(255.0, o.rgb * 1.5 + 14); o.material = 0; break; }
  case 23: { // small scuffs in trodden earth
    if (!near) break;
    float4 seed = gFour(int2(floor(u / 17)), 307);
    float2 d = fract(u / 17) * 17 - (4 + seed.yz * 9);
    if (seed.x < 0.54 && dot(d, d) < 3.5) o.rgb = mix(base, seed.w < 0.5 ? A : B, 0.58);
    break; }
  case 31: { // gravel between the tracks
    if (near && broad > 0.56 && gCells(u / 18, 0.85, 311).r < 0.18) o.rgb = mix(base, A, 0.34);
    break; }
  default: break; } // bare earth
  return o; }

// A snow line, not a different set of tiles for each month. The same contour retreats
// in spring. The turf's broad patches, banks, shade and a broken north lip set its height.
static void gCalendar(thread GroundFace& o, float3 p, uint4 k, float broad, float hollow, bool sunny,
                      float3 year, uint2 run, device const Scene& S) {
  uint kind = k.x >> 24;
  // Cobbles, fields, door clearings, planks and tracks are trodden. Leave hot sand,
  // embers, cables, coolant, etchant, solder and actual ice to their own skins too.
  if ((k.z & 0xF000) || kind == 4 || kind == 5 || kind == 13 || kind == 15 || kind == 17 || kind == 18 ||
      kind == 20 || kind == 21 || kind == 23 || kind == 24 || kind == 25 || kind == 31 ||
      (kind == 3 && (k.y & 0xFFFFFF) == 0x2FD3DE) ||
      (kind == 19 && ((k.y & 0xFFFFFF) == 0x2E2530 || (k.y & 0xFFFFFF) == 0x8E5E40))) return;
  float2 u = p.xy;
  bool leaf = kind == 1 || kind == 2 || kind == 3 || kind == 14 || kind == 27 || kind == 30;
  if (leaf || kind == 10 || kind == 11) {
    float3 gold = kind == 10 ? float3(252, 133, 105) : kind == 11 ? float3(157, 78, 122) : float3(211, 146, 53);
    o.rgb = mix(o.rgb, gold, year.y * (broad < 0.48 ? 0.49 : 0.32));
    if (leaf) o.rgb = mix(o.rgb, float3(158, 219, 85), 0.24 * year.z);
    float shed = max(year.y, year.z);
    if (shed > 0) {
      float2 scatter = u / 13;
      float4 h = gFour(int2(floor(scatter)), 451);
      float2 d = abs(fract(scatter) - (0.19 + 0.62 * h.xy));
      if (h.z < shed * (broad < 0.49 ? 0.76 : 0.34) && d.x + d.y * 1.45 < 0.2)
        o.rgb = year.y > 0 ? (h.w < 0.5 ? float3(250, 178, 44) : float3(187, 65, 28))
                           : (h.w < 0.45 ? float3(255, 169, 200) : float3(255, 248, 218));
    }
  }
  if (year.x <= 0) return;
  float scallop = gNoise(u / 13, 457) - 0.5;
  float2 tile = fract((u - S.land.xy) * (0.5 * S.land.z) + scallop * float2(0.27, -0.22));
  float2 edge = abs(tile - 0.5);
  float bank = saturate((max(edge.x, edge.y) - 0.27) * 4.35);
  float shelter = 0.13 * bank + 0.11 * saturate(1 - tile.x - tile.y) + 0.48 * hollow + (sunny ? 0 : 0.105);
  float cold = kind == 6 || kind == 12 ? 0.17 : kind == 19 ? 0.10 : 0;
  float line = 0.62 + 0.91 * (broad - 0.5) + 0.50 * scallop + 0.13 * (gUnit(int2(floor(u / 3)), 459) - 0.5);
  float depth = year.x * 0.70 + shelter + cold - max(0.07, line);
  if (depth <= 0 || year.x < 0.08) return;
  // Already binned by the lamp pass. Warm light melts an irregular opening around a hearth.
  for (uint i = run.x; i < run.y; i++) {
    device const Lamp& lamp = S.lamps[i];
    if (lamp.colour.r <= 1.8 * lamp.colour.b || lamp.colour.w < 0.15) continue;
    float2 d = lamp.point.xy - u;
    float reach = min(lamp.point.w * 0.33, TEXELS * 1.36) * (1 + 0.28 * scallop);
    if (dot(d, d) < reach * reach) return;
  }
  o.snow = depth < 0.045 ? 0.54 : depth < 0.16 ? 0.81 : 0.94;
}

// What has been spilt, burnt or snowed upon it. Each grows from its middle outwards as it gets stronger, so an edge is never a square.
constant uint gSpilt[8] = {0x8E1419, 0x3E8A2A, 0x1C1826, 0x2456B8, 0xD9A032, 0xE6E4DE, 0xE0609A, 0x7A36B0};
static void gLayers(thread GroundFace& o, uint z, uint w, float2 u, float q, float top) {
  if (z == 0) {
    if (o.snow > 0) { o.rgb = mix(o.rgb, o.snow < 0.8 ? float3(187, 213, 239) : float3(236, 244, 255), o.snow); o.material = 0; }
    return;
  }
  int2 a = int2(floor(u / q)); float d = (gUnit(a, 331) - 0.5) * 0.14, n = gNoise(u / 15, 333) * 0.62 + gNoise(u / 6, 335) * 0.38 + d;
  auto over = [&](uint shift, float reach) { float k = float((z >> shift) & 15) / 15; return k <= 0 ? -1.0 : k * reach + 0.12 - n; }; float grey = dot(o.rgb, float3(0.3, 0.59, 0.11));
  float taint = over(16, 0.9); if (taint > 0) { o.rgb = mix(o.rgb, float3(92, 70, 112) * (0.5 + grey / 260), taint > 0.12 ? 0.72 : 0.42); if (gUnit(a >> 1, 337) < 0.05) { o.rgb = float3(196, 96, 214); o.light = o.rgb; o.glow = max(o.glow, 0.7); } o.glow *= 0.8; }
  float wet = over(24, 0.9); if (wet > 0) { o.rgb *= 0.78; if (gNoise(u / float2(13, 5), 339) > 0.74) o.rgb = min(255.0, o.rgb * 1.2 + float3(22, 34, 44)); }
  // Ash and frost can lie across a whole hillside. Depth sets the coverage;
  // a broad contour gives its edge, not a coin toss at each art pixel.
  float drift = (z & 0xFF0) ? gNoise(u / 61, 341) - 0.5 : 0;
  float ash = float((z >> 4) & 15) / 15;
  if (ash > 0) {
    float burnt = saturate(ash + 0.33 * drift * (4 * ash * (1 - ash)));
    o.rgb = mix(o.rgb, float3(59, 52, 54), burnt);
    o.glow *= 1 - 0.5 * burnt;
  }
  float frost = float((z >> 8) & 15) / 15 * top;
  if (frost > 0 || o.snow > 0) {
    float cold = max(o.snow, saturate(frost - 0.5 * drift * (4 * frost * (1 - frost))));
    float3 snow = drift < -0.15 ? float3(240, 246, 255) : drift > 0.19 ? float3(222, 233, 247) : float3(232, 241, 250);
    if (o.snow > 0 && cold == o.snow) snow = o.snow < 0.8 ? float3(187, 213, 239) : float3(236, 244, 255);
    o.rgb = mix(o.rgb, snow, cold); o.material = 0; o.glow *= 1 - 0.6 * cold;
  }
  float odd = over(20, 0.8); if (odd > 0) { float3 x = 128 + 110 * cos(6.283 * (float3(0, 0.33, 0.67) + n * 1.4 + (u.x - u.y) / 160)); o.rgb = mix(o.rgb, x, 0.34); o.light = mix(o.light, x, 0.6); o.glow = max(o.glow, 0.16); }
  // Fire on the ground: bright crawling front, cooler embers and char where it has eaten, never an even carpet.
  float hot = float((z >> 12) & 15) / 15; if (hot > 0) {
    float charred = float((z >> 4) & 15) / 15, ash = gNoise(u / 5, 351);
    float k = hot * 0.56 + 0.14 - (n - d) * 0.68 - ash * 0.32 - charred * 0.29;
    o.rgb = mix(o.rgb * 0.72, float3(47, 36, 40), saturate(charred + 0.26));
    if (k > 0) {
      float3 x = k > 0.3 ? float3(255, 196, 69) : k > 0.12 ? float3(246, 91, 25) : float3(171, 42, 30);
      o.rgb = x; o.light = x; o.glow = max(o.glow, 0.64);
    } else if (ash > 0.84 && charred > 0.2) {
      o.rgb = float3(213, 66, 27); o.light = o.rgb; o.glow = max(o.glow, 0.52); }
  }
  uint shine = z >> 28; if (shine) { o.light = o.glow > 0 ? o.light : o.rgb; o.glow = max(o.glow, float(shine) / 15 * 0.8); } }

static inline bool gHas(int2 c, device const Scene& S) { return all(c >= 0) && all(c < int2(S.landSize.xy)); }
static inline float2 gAt(int2 c, device const Scene& S) { return S.ground[c.y * int(S.landSize.x) + c.x]; }
// The four cells of a tile share a blot. Test the same ragged contour at
// every age: outer pixels go first, the heart stays opaque until it sinks.
static inline float gBlot(float2 u, uint4 k, device const Scene& S) {
  float2 tile = (u - S.land.xy) * (0.5 * S.land.z);
  float4 seed = gFour(int2(floor(tile)), 345);
  float2 d = (fract(tile) - 0.5) * 36 - (seed.xy - 0.5) * 7;
  d.x += (seed.z - 0.5) * d.y;
  float tooth = (gNoise(u / 7, 343) - 0.5) * 9 + (gNoise(u / 2.6, 349) - 0.5) * 4;
  return 1.8 + float(k.z & 15) * (1.0 + seed.w * 0.26) - length(d) + tooth;
}
static void gStain(thread GroundFace& o, float2 u, uint4 k, device const Scene& S) {
  float inside = gBlot(u, k, S);
  if (inside < 0) return;
  o.snow = 0;
  uint hue = (k.w >> 26) & 7;
  float dry = float(k.w >> 29) / 7;
  float3 ink = hue == 0 ? mix(float3(194, 20, 31), float3(97, 53, 37), dry) : gRGB(gSpilt[hue]) * (1 - 0.4 * dry);
  float gleam = gNoise(u / float2(7, 3), 351);
  o.rgb = ink * (inside < 1.4 ? 0.77 : gleam < 0.4 ? 0.89 : 1.0);
  if (dry < 0.43 && gleam > 0.76) o.rgb = min(255.0, ink * 1.14 + 67);
  if (o.material == 7) o.material = 0;
}

// Whose ground this art pixel shows. The seam between two kinds wanders, so fields of tiles look grown and not cut.
static int2 gOwner(int2 c, float2 u, device const Scene& S) { uint4 k = S.skin[c.y * int(S.landSize.x) + c.x]; if ((k.x >> 24) == 0 || (k.w >> 24 & 1)) return c; float2 here = gAt(c, S);
  float2 off = (float2(gNoise(u / 19, 401), gNoise(u / 19, 403)) - 0.5) * 20
             + (float2(gNoise(u / 5, 405), gNoise(u / 5, 407)) - 0.5) * 6;
  int2 o = int2(floor((u + off - S.land.xy) * S.land.z)); if (all(o == c) || !gHas(o, S)) return c;
  uint4 n = S.skin[o.y * int(S.landSize.x) + o.x]; float2 there = gAt(o, S); if ((n.x >> 24) == 0 || (n.w >> 24 & 1) || abs(there.x - here.x) > 12 || (there.y >= there.x) != (here.y >= here.x)) return c; return o; }
static inline float gGrain(constant Frame& F) { float x = F.cam.z * 36 / 5.5 * float(F.origin.z) * 0.8; return F.cam.w > 0 ? max(2.0, round(F.cam.w * 36 / 5.5)) : x <= 2 ? 2 : exp2(ceil(log2(x))); }

static GroundFace groundFace(float3 p, uint face, uint paint, constant Frame& F, device const Scene& S, float3 year, bool sunny, uint2 run) {
  float2 at = p.xy - (face == 1 ? float2(1, 0) : face == 2 ? float2(0, 1) : float2(0)); int2 size = int2(S.landSize.xy), c = clamp(int2(floor((at - S.land.xy) * S.land.z)), 0, size - 1); uint4 k = S.skin[c.y * size.x + c.x]; GroundFace o = {gRGB(paint), paint >> 24, 0, 0, false, 0}; float q = gGrain(F);
  if (face) { if ((k.x >> 24) == 0) return o; // a cliff: a lip of what grows on top, then earth and stone in bands
    float top = gAt(c, S).x, down = top - p.z, along = face == 1 ? p.y : p.x; float2 u = float2(along, p.z); float3 rock = gRGB(k.w & 0xFFFFFF); if ((k.w & 0xFFFFFF) == 0) rock = float3(134, 104, 82); float3 sod = gRGB(S.paint[c.y * size.x + c.x] & 0xFFFFFF);
    float lip = 3.4 + 4.2 * gNoise(float2(u.x / 5, float(c.x + c.y)), 411), band = floor((u.y + 5 * gNoise(u / 24, 413)) / 9), tone = gUnit(int2(int(band), 0), 415); GroundCell s = gCells(float2(u.x / 15, u.y / 9), 0.8, 417);
    o.own = true; o.material = 1; o.rgb = rock * (0.86 + 0.22 * tone) * (gUnit(s.id, 419) > 0.62 ? 1.07 : 0.98); if (s.seam < 0.07) o.rgb *= 0.74; if (fract((u.y + 5 * gNoise(u / 24, 413)) / 9) < 0.16) o.rgb *= 0.86; if (gUnit(s.id, 421) < 0.07 && s.r < 0.3) o.rgb = min(255.0, rock * 1.3 + 14);
    o.rgb *= 1 - 0.3 * saturate(down / 160); if (down < lip) o.rgb = down < 1.6 ? min(255.0, sod * 1.08) : sod * 0.84; else if (down < lip + 2.4) o.rgb *= 0.66;
    uint kind = k.x >> 24; if ((kind == 21 || kind == 5) && gNoise(float2(u.x / 5, u.y / 26), 423) > 0.7) { o.rgb = gRGB(k.y & 0xFFFFFF); o.light = o.rgb; o.glow = 0.9; }
    o.rgb *= face == 1 ? 0.92 : 0.74; uint4 lay = k; lay.z &= 0x000F0FFF; if (lay.z) gLayers(o, lay.z, k.w, u * float2(1, 1.7), q, down < 7 ? 1 : 0); return o; }
  float2 u = p.xy; int2 w = gOwner(c, u, S); uint4 n = S.skin[w.y * size.x + w.x]; uint kind = n.x >> 24;
  float snowShade = 0;
  if (kind) { uint body = S.paint[w.y * size.x + w.x] & 0x1FFFFFFF; float broad; o = gPattern(kind, p.xy, q, gRGB(body), gRGB(n.x), gRGB(n.y), float(n.y >> 24) / 255, broad); float2 me = gAt(c, S);
    if (me.y >= me.x) { o.glow = 0; return o; }
    // The grass grows back into the corners of a clearing. Use the actual
    // neighbour's pigment; a path or a stone floor keeps its laid edge.
    if (kind == 23) {
      float2 f = (u - S.land.xy) * S.land.z - float2(w);
      // Each tile has two height cells along each axis. Look out from its centre.
      int2 step = (w & 1) * 2 - 1;
      float2 reach = 0; float3 grass = 0;
      for (int i = 0; i < 2; i++) {
        int2 e = w + (i ? int2(0, step.y) : int2(step.x, 0));
        if (!gHas(e, S)) continue;
        int j = e.y * size.x + e.x;
        if ((S.skin[j].x >> 24) != 1) continue;
        reach[i] = step[i] > 0 ? f[i] : 1 - f[i];
        grass = gRGB(S.paint[j]);
      }
      if (any(reach > 0)) {
        // The door faces +x. Footfall wears a longer tongue out towards it.
        float2 fromCentre = reach * float2(step);
        float worn = length(reach * float2(1.08, 1.18)) - 0.22 * fromCentre.x
                   + (gNoise(u / 15, 309) - 0.5) * 0.65 + (gNoise(u / 3, 313) - 0.5) * 0.29;
        if (worn > 0.68) o.rgb = grass;
        else if (worn > 0.53 && gNoise(u / 2.5, 317) > 0.68) o.rgb = grass * 0.94;
      }
    }
    // Every step in the land has a dark foot and a bright rim.
    float2 r = p.xy - (S.land.xy + float2(c) / S.land.z); float cell = 1 / S.land.z; const int2 way[4] = {int2(-1, 0), int2(0, -1), int2(1, 0), int2(0, 1)}; float off[4] = {r.x, r.y, cell - r.x, cell - r.y}; float dark = 0;
    for (int i = 0; i < 4; i++) { int2 e = c + way[i]; if (!gHas(e, S)) { if (off[i] < 2.4 && i > 1) o.rgb = min(255.0, o.rgb * 1.1 + 8); continue; } float2 h = gAt(e, S); float rise = max(h.x, h.y) - me.x; if (rise > 4) { float deep = min(9.0, 2 + rise * 0.22) * (i < 2 ? 1.0 : 0.55); if (off[i] < deep) dark = max(dark, off[i] < deep * 0.45 ? 0.36 : 0.2); }
      else if (i > 1 && me.x - max(h.x, h.y) > 4 && off[i] < 2.4) o.rgb = min(255.0, o.rgb * 1.12 + 9); else if (h.y >= h.x && off[i] < 3 + 3 * gNoise(u / 7, 431)) o.rgb = mix(o.rgb, float3(120, 98, 80), 0.36); }
    if (any(year > 0) && !(k.z & 0xF000)) gCalendar(o, p, n, broad, dark, sunny, year, run, S);
    if (o.snow > 0) snowShade = dark;
    else o.rgb *= 1 - dark;
  }
  gLayers(o, (kind ? n.z : k.z) & ~15u, k.w, p.xy, q, 1);
  if (snowShade > 0) { o.rgb *= 1 - snowShade; o.snow *= 1 - snowShade; }
  if (k.z & 15) gStain(o, p.xy, k, S);
  return o; }
// Hills throw their shade on the land beside them. A few steps towards the sun find anything that matters.
static inline bool groundShades(float3 p, constant Frame& F, device const Scene& S) { if (F.sunRay.w == 0) return false; const float up[5] = {6, 14, 26, 42, 64}; for (int i = 0; i < 5; i++) { int2 c = int2(floor((p.xy + F.sunRay.xy * up[i] - S.land.xy) * S.land.z)); if (!gHas(c, S)) return false; if (gAt(c, S).x > p.z + up[i]) return true; } return false; }

// Water with a skin: how deep it is tells its tone, the shore a pale hem. Colours 0...1.
struct GroundWater { float3 c; float bed; bool own; };
static GroundWater groundWater(float3 p, float shore, constant Frame& F, device const Scene& S) { int2 size = int2(S.landSize.xy), c = clamp(int2(floor((p.xy - S.land.xy) * S.land.z)), 0, size - 1); uint4 k = S.skin[c.y * size.x + c.x]; GroundWater o = {0, 0, false}; if ((k.x >> 24) == 0) return o; o.own = true;
  float2 u = p.xy, sway = (float2(gNoise(u / 21, 441), gNoise(u / 21, 443)) - 0.5) * 26; float deep = 0; const float2 way[5] = {float2(0), float2(15, 9), float2(-9, 15), float2(-15, -9), float2(9, -15)};
  for (int i = 0; i < 5; i++) { int2 e = clamp(int2(floor((u + sway + way[i] - S.land.xy) * S.land.z)), 0, size - 1); float2 h = gAt(e, S); deep += h.y >= h.x ? (h.y - h.x) / TEXELS : 0; } deep /= 5;
  float wave = gNoise(u / float2(108, 64), 445) - 0.5, f = saturate((deep - 0.08) / 0.66 + wave * 0.1);
  f = round(f * 8) / 8;
  float3 pale = gRGB(k.x) / 255, dark = gRGB(k.y) / 255; o.c = mix(pale, dark, f); if (shore < 0.5) o.c = mix(o.c, float3(1), 0.3); else if (shore < 1.3 && wave > -0.1) o.c = mix(o.c, float3(1), 0.09); o.bed = 0.5 * (1 - smoothstep(0.02, 0.4, deep));
  if (k.z & 15) {
    float cloud = gBlot(u, k, S) + 0.35 * sway.x;
    if (cloud > 0) o.c = mix(o.c, gRGB(gSpilt[(k.w >> 26) & 7]) / 255, cloud > 4 ? 0.7 : 0.4);
  }
  return o; }
