#include "Layout.h"
// The ground of a land somebody plays god in: what GroundSkin says, drawn in art pixels. A city without skins never comes here.
struct GroundFace { float3 rgb; uint material; float3 light; float glow; bool own; }; // light, glow: its own light and how much of it; own: covers the ink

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
static inline float gHash1(int2 a, uint s) { return gUnit(a, s); }
// A tuft standing at `foot`, seen from above and in front: blades run up the picture. 0 none, 1 blade, 2 its bright tip, -1 the shade at its foot.
static inline int gTuft(int2 a, int2 foot, int tall, uint h) { int2 d = a - foot; int up = -(d.x + d.y), side = d.x - d.y; if (up == -1 && abs(side) <= 1) return -1;
  for (int k = 0; k < 3; k++) { int lean = k - 1, high = tall - (k == 1 ? 0 : 1 + int((h >> (k * 3)) & 1)); int at = lean * (up > tall / 2 ? 3 : 1) + lean; if (up >= 0 && up <= high * 2 && abs(side - at) <= ((up & 1) ? 1 : 0)) return up >= high * 2 - 1 ? 2 : 1; } return 0; }

static GroundFace gPattern(uint kind, float2 t, float q, float3 base, float3 A, float3 B, float lush) {
  int2 a = int2(floor(t / q)); float2 u = (float2(a) + 0.5) * q; float dither = gUnit(a, 91) - 0.5; GroundFace o = {base, 0, 0, 0, true}; float3 lo = base * 0.84, hi = min(255.0, base * 1.09 + 5);
  float broad = gNoise(u / 46, 3) * 0.6 + gNoise(u / 17, 5) * 0.4, fine = gNoise(u / 7, 7); bool near = q < 7;
  switch (kind) {
  case 1: case 11: case 30: { // turf, night turf, clover
    float m = broad + dither * 0.1; o.rgb = m > 0.6 ? mix(base, A, 0.75) : m < 0.36 ? lo : base; if (fine + dither * 0.3 > 0.82) o.rgb = mix(o.rgb, A, 0.5); if (!near) { if (gUnit(a, 17) < lush * 0.1) o.rgb = mix(o.rgb, B, 0.5); break; }
    int2 g = a >> 2; for (int y = 0; y <= 1; y++) for (int x = 0; x <= 1; x++) { int2 k = g + int2(x, y); uint h = gHash(k, 11); if (float(h & 255) / 255 > 0.1 + 0.34 * lush * step(0.3, broad)) continue; int2 foot = k * 4 + int2((h >> 8) & 3, (h >> 10) & 3); int w = gTuft(a, foot, 2, h >> 12); if (w > 0) o.rgb = w == 2 ? min(255.0, A * 1.14 + 8) : A; else if (w < 0) o.rgb *= 0.86; }
    int2 f = a >> 3; uint h = gHash(f, 23); int2 d = a - (f * 8 + int2(1 + ((h >> 8) & 3), 1 + ((h >> 11) & 3)));
    if (float(h & 255) / 255 < lush * 0.42 && all(d >= 0) && all(d <= 2)) { bool core = all(d == 1), petal = (d.x == 1) != (d.y == 1); if (kind == 30) { if (petal || core) o.rgb = core ? A * 0.8 : min(255.0, mix(base, A, 1.4)); if (((h >> 16) & 7) == 0 && (petal || core)) o.rgb = B; }
      else if (kind == 11) { if (core) { o.rgb = B; o.light = B; o.glow = 0.9; } else if (petal) { o.light = B; o.glow = 0.3; } }
      else if (core) o.rgb = ((h >> 20) & 1) ? float3(255, 226, 122) : B * 0.8; else if (petal) o.rgb = ((h >> 21) & 3) == 0 ? mix(B, float3(255), 0.55) : B; }
    o.material = 7; break; }
  case 2: { GroundCell c = gCells(u / 13, 0.9, 31); float bump = gLit(c.d) * 1.3 + 0.55 - c.r * 0.6 + dither * 0.18; o.rgb = bump > 0.72 ? mix(A, float3(255), 0.08) : bump > 0.42 ? A : bump > 0.12 ? base : lo * 0.92; if (c.seam < 0.07) o.rgb = base * 0.68; // moss
    if (gUnit(a, 37) < 0.02 + 0.05 * lush && bump > 0.3) o.rgb = B; o.material = 7; break; }
  case 3: { float w = gNoise(u / 24, 41) + dither * 0.05; o.rgb = broad > 0.55 ? mix(base, A, 0.4) : base; if (fine > 0.7) o.rgb = lo; // marsh
    if (w > 0.6) { o.rgb = mix(B, B * 0.82, step(0.7, w)); if (gNoise(u / float2(9, 2.5), 43) > 0.78) o.rgb = min(255.0, B * 1.25 + 22); } else if (w > 0.56) o.rgb = base * 0.68; 
    if (near) { int2 g = a >> 3; for (int y = 0; y <= 1; y++) for (int x = 0; x <= 1; x++) { int2 k = g + int2(x, y); uint h = gHash(k, 47); if (float(h & 255) / 255 > 0.12 + 0.3 * lush) continue; int v = gTuft(a, k * 8 + int2((h >> 8) & 3, (h >> 10) & 3), 4, h >> 12); if (v > 0) o.rgb = v == 2 ? min(255.0, A * 1.25) : A; else if (v < 0) o.rgb *= 0.8; } }
    o.material = 7; break; }
  case 4: { float f = fract((u.x * 0.42 + u.y * 1.0 + 26 * gNoise(u / 40, 51)) / 13), hump = broad; o.rgb = hump > 0.62 ? mix(base, A, 0.45) : base; if (f < 0.16) o.rgb = A; else if (f > 0.74) o.rgb = mix(base, lo, 0.55); // dunes
    if (gUnit(a, 53) < 0.006 + 0.03 * lush) o.rgb = B; o.material = 0; break; }
  case 5: { GroundCell c = gCells(u / 19, 0.95, 61); float tone = gUnit(c.id, 63), heat = saturate(gNoise(u / 40, 65) * 2.3 - 0.75 + 0.5 * lush); o.rgb = tone > 0.66 ? hi : tone > 0.3 ? base : lo; if (gLit(c.d) > 0.28) o.rgb = mix(o.rgb, A, 0.4); // ember crust
    if (c.seam < 0.055 + 0.05 * heat) { o.rgb = mix(base * 0.55, B, heat); o.light = mix(B, float3(255, 222, 130), step(0.8, heat) * step(c.seam, 0.05)); o.glow = heat; } else if (c.seam < 0.16) { o.light = B; o.glow = heat * 0.28; o.rgb *= 0.86; }
    if (gUnit(a, 67) < 0.02) o.rgb = A; o.material = 1; break; }
  case 6: { float m = gNoise(u / 34, 71) * 0.65 + gNoise(u / 12, 73) * 0.35 + dither * 0.06; o.rgb = m > 0.57 ? min(255.0, base * 1.03 + 4) : m > 0.4 ? base : mix(base, A, 0.5); if (m > 0.4 && m < 0.425) o.rgb = mix(base, A, 0.75); if (gUnit(a, 75) < 0.012) o.rgb = 255; // snow
    if (near && gUnit(a >> 3, 77) < lush * 0.25) { int2 d = (a & 7) - 3; if (d.x == -d.y && abs(d.x) < 3) o.rgb = B; } o.material = 0; break; }
  case 7: { float2 s = float2(27, 18); float row = floor(u.y / s.y); float2 k = float2(u.x / s.x + 0.5 * fmod(abs(row), 2.0), u.y / s.y), f = (k - floor(k)) * s; int2 id = int2(floor(k)); float tone = gUnit(id, 81); // plates
    o.rgb = tone > 0.72 ? hi : tone > 0.4 ? base : tone > 0.12 ? mix(base, A, 0.35) : A; if (gNoise(u / 11, 83) * 0.7 + gNoise(u / 5, 85) * 0.3 > 0.66 - 0.16 * lush) o.rgb = mix(o.rgb, B, 0.75); if (gNoise(u * float2(0.02, 0.3), 87) > 0.8) o.rgb *= 0.94;
    if (f.x < q || f.y < q) o.rgb = base * 0.52; else if (f.x < 2 * q || f.y < 2 * q) o.rgb = min(255.0, o.rgb * 1.16 + 6); else { float2 e = min(f, s - f); if (near && all(e > 3) && all(e < 3 + q * 1.1)) o.rgb = base * 0.62; } o.material = 4; break; }
  case 8: { // Copperleaf: paired solder pads joined by a dogleg, kept inside each tile.
    float2 f = fract(u / 36) * 36;
    float4 dice = gFour(int2(floor(u / 36)), 91);
    if (dice.x < 0.5) f = f.yx;
    if (dice.y < 0.5) f.x = 36 - f.x;
    o.material = 3;
    o.rgb = mix(base, broad > 0.55 ? hi : lo, 0.42);
    if (q >= 5) break;
    float mid = dice.z < 0.5 ? 15 : 21;
    float d = min(length(f - 7), length(f - 29));
    float trace = min(max(abs(f.x - mid), abs(f.y - 18) - 11),
                      min(max(abs(f.y - 7), max(7 - f.x, f.x - mid)),
                          max(abs(f.y - 29), max(mid - f.x, f.x - 29))));
    float fade = 1 - smoothstep(1.5, 5.0, q);
    if (trace <= 0.9 || d < 3.35) o.rgb = mix(o.rgb, A, fade * (d < 3.35 ? 1 : 0.72));
    if (d < 1.55) { o.rgb = base * 0.65; if (dice.w < lush * 0.4) { o.rgb = B; o.light = B; o.glow = fade; } }
    break; }
  case 9: { GroundCell c = gCells(u / 24, 0.95, 101); float tone = gUnit(c.id, 103); float3 x = tone > 0.7 ? A : tone > 0.34 ? base : mix(base, B, 0.45); float slope = dot(c.d, normalize(gFour(c.id, 105).xy - 0.5)); o.rgb = x * (1 + 0.32 * slope); // facets
    if (c.seam < 0.06) o.rgb = min(255.0, x * 1.22 + 26); else if (c.seam < 0.11) o.rgb = x * 0.8; if (fract((u.x - u.y) / 60 + tone) < 0.05) o.rgb = min(255.0, o.rgb + 34); o.material = 3; break; }
  case 10: { float2 w = u + 16 * float2(gNoise(u / 36, 111), gNoise(u / 36, 113)); GroundCell c = gCells(w / 62, 0.6, 115); float turn = atan2(c.d.y, c.d.x) / (2 * M_PI_F), f = fract(turn * 2 + c.r * 3.2); o.rgb = f < 0.44 ? base : f < 0.5 ? mix(base, float3(255), 0.5) : f < 0.94 ? A : A * 0.9; // sweets
    if (near) { int2 k = a >> 2; uint h = gHash(k, 117); int2 d = (a & 3) - 1; bool bar = (h >> 9 & 1) ? (d.x == 0 && d.y >= 0) : (d.y == 0 && d.x >= 0); if (float(h & 255) / 255 < 0.1 + 0.3 * lush && bar && max(d.x, d.y) <= 1) { uint z = (h >> 11) % 4; o.rgb = z == 0 ? B : z == 1 ? float3(120, 214, 226) : z == 2 ? float3(255, 224, 118) : float3(255, 252, 246); } } o.material = 0; break; }
  case 12: { GroundCell c = gCells(u / 17, 0.85, 121), big = gCells(u / 41, 0.8, 123); float bump = gLit(c.d) * 0.9 + gLit(big.d) * 0.8 + dither * 0.12; o.rgb = bump > 0.3 ? float3(255) : bump > -0.02 ? base : bump > -0.36 ? mix(base, A, 0.55) : A; if (c.seam < 0.05 && bump < 0.2) o.rgb = mix(A, B, 0.35); o.material = 0; break; } // puff
  case 13: { float v = gNoise(u / 30, 131) * 7 + gNoise(u / 74, 133) * 9 + (u.x * 0.3 + u.y * 0.55) / 11, n = floor(v), f = v - n; int2 id = int2(int(n), 0); float tone = gUnit(id, 135); float3 x = tone > 0.72 ? B : tone > 0.36 ? A : base; // cables
    o.rgb = f < 0.14 ? base * 0.4 : f < 0.34 ? x * 0.74 : f < 0.62 ? x : f < 0.8 ? min(255.0, x * 1.2 + 10) : x * 0.86; if (f > 0.3 && f < 0.75 && fract((u.x - u.y) / 34 + tone * 5) < 0.09) o.rgb = min(255.0, x * 1.35 + 20); if (gNoise(u / 20, 137) > 0.7) o.rgb = mix(o.rgb, A * 0.6, 0.6); o.material = 6; break; }
  case 14: { GroundCell c = gCells(u / 52, 0.7, 141); float m = broad + dither * 0.1, r = c.r * 52; o.rgb = m > 0.58 ? mix(base, A, 0.6) : m < 0.38 ? lo : base; if (r < 13) o.rgb = mix(o.rgb, A, 0.35); // fairy rings
    if (abs(r - 15) < 2.6 && gUnit(c.id, 143) < 0.4 + 0.6 * lush) { float s = fract(atan2(c.d.y, c.d.x) * 7 / (2 * M_PI_F) + 0.5) - 0.5; if (abs(s) < 0.2) o.rgb = abs(r - 15) < 1.2 && abs(s) < 0.1 ? float3(255, 248, 236) : B; else o.rgb *= 0.86; }
    if (near && gUnit(a, 145) < 0.014) o.rgb = B; o.material = 7; break; }
  case 15: { GroundCell c = gCells(u / 21, 0.95, 151); float tone = gUnit(c.id, 153); o.rgb = tone > 0.7 ? hi : tone > 0.3 ? base : mix(base, A, 0.5); if (gLit(c.d) > 0.3 && c.seam > 0.08) o.rgb = min(255.0, o.rgb * 1.06 + 4); if (c.seam < 0.045) o.rgb = base * 0.5; else if (c.seam < 0.09) o.rgb = o.rgb * 0.84; // cracked earth
    if (near && gUnit(a >> 2, 155) < 0.1 * lush && all((a & 3) < 2)) o.rgb = B; o.material = 1; break; }
  case 16: { GroundCell c = gCells(u / 30, 0.45, 161); float tone = gUnit(c.id, 163); o.rgb = tone > 0.66 ? hi : tone > 0.25 ? base : A; float f = gNoise(u / 9, 165); if (f > 0.74) o.rgb *= 0.88; if (gLit(c.d) > 0.34) o.rgb = min(255.0, o.rgb * 1.08 + 5); // flagstones with something under them
    if (c.seam < 0.06) { float glim = saturate(gNoise(u / 44, 167) * 2.4 - 1.1 + 0.6 * lush); o.rgb = mix(base * 0.36, B * 0.6, glim); o.light = B; o.glow = glim * 0.8; }
    else if (tone > 0.93 - 0.05 * lush && near) { float r = length(c.d) * 30, w = atan2(c.d.y, c.d.x); if (abs(r - 6 - 2 * sin(w * 3)) < 1.3) { o.rgb = B; o.light = B; o.glow = 0.5; } } o.material = 1; break; }
  case 17: { GroundCell c = gCells(u / float2(11, 9), 0.55, 171); float tone = gUnit(c.id, 173), bump = gLit(c.d) + dither * 0.1; o.rgb = tone > 0.6 ? base : tone > 0.25 ? A : lo; if (c.seam < 0.1) o.rgb = B; else if (bump > 0.24) o.rgb = min(255.0, o.rgb * 1.13 + 8); else if (bump < -0.24) o.rgb *= 0.86; o.material = 1; break; } // cobbles
  case 18: { float f = fract((u.y + 1.6 * gNoise(u / 9, 181)) / 12); o.rgb = f < 0.2 ? base * 0.7 : f < 0.42 ? lo : f < 0.8 ? base : hi; if (gUnit(a, 183) < 0.05) o.rgb *= 0.88; // furrows
    if (near && lush > 0.05) { int2 k = int2(int(floor(u.x / 9)), int(floor(u.y / 12))); float2 d = u - (float2(k) + float2(0.5, 0.58)) * float2(9, 12); if (gUnit(k, 185) < lush && abs(d.x) + abs(d.y) < 3) o.rgb = d.y < 0 ? min(255.0, A * 1.15) : A; } o.material = 0; break; }
  case 19: { GroundCell c = gCells(u / 32, 0.95, 191), s = gCells(u / 11, 0.9, 193); float2 way = gFour(c.id, 195).xy - 0.5; float slope = gLit(way) * 1.1 + 0.4 * dot(c.d, normalize(way + 0.001)) + (gUnit(s.id, 197) - 0.5) * 0.3 + dither * 0.08; o.rgb = slope > 0.3 ? min(255.0, base * 1.16 + 8) : slope > 0.08 ? hi : slope > -0.16 ? base : slope > -0.38 ? lo : base * 0.74; // rock
    if (c.seam < 0.04) o.rgb = B; if (gNoise(u / 14, 199) > 0.82 - 0.16 * lush) o.rgb = mix(o.rgb, A, 0.55); o.material = 1; break; }
  case 20: { float m = gNoise(u / 26, 201) * 0.6 + gNoise(u / 11, 203) * 0.4 + dither * 0.04; o.rgb = m > 0.64 ? A : m > 0.46 ? base : m > 0.34 ? lo : base * 0.66; float up = gNoise((u + float2(1.5, 4)) / 26, 201) * 0.6 + gNoise((u + float2(1.5, 4)) / 11, 203) * 0.4; if (m - up > 0.055) o.rgb = min(255.0, A * 1.25 + 24); // ooze
    GroundCell c = gCells(u / 22, 0.9, 205); if (gUnit(c.id, 207) < 0.3 + 0.4 * lush) { float r = c.r * 22; if (r < 4.4) o.rgb = r < 2.6 ? mix(A, B, 0.6) : lo * 0.8; if (length(c.d * 22 + float2(1, 2.4)) < 1.3) o.rgb = 255; } o.light = B; o.glow = 0.14 + 0.2 * lush * step(0.6, m); o.material = 3; break; }
  case 21: { GroundCell c = gCells((u + 7 * float2(gNoise(u / 13, 211), gNoise(u / 13, 213))) / 25, 0.95, 215); float w = c.seam + dither * 0.02; float crust = 0.09 + 0.2 * lush; o.material = 1; // molten
    if (w > crust + 0.05) { o.rgb = gLit(c.d) > 0.16 ? min(255.0, base * 1.35) : base; o.light = B; o.glow = 0.05; } else { float3 x = w < crust * 0.3 ? float3(255, 244, 190) : w < crust * 0.72 ? A : w < crust ? B : B * 0.6; o.rgb = x; o.light = x; o.glow = w > crust ? 0.5 : 1; } break; }
  case 22: { GroundCell c = gCells(u / 15, 0.9, 221); float tone = gUnit(c.id, 223), bump = gLit(c.d) + dither * 0.1; o.rgb = tone > 0.55 ? base : lo; if (bump > 0.26) o.rgb = min(255.0, A * 1.05); if (c.seam < 0.09) o.rgb = base * 0.42; // wet reef
    if (tone < 0.13 + 0.12 * lush) { float r = c.r * 15; if (r < 4.2) { o.rgb = r < 1.8 ? B : A; if (r < 1.8) { o.light = B; o.glow = 0.75; } } } if (gUnit(a, 225) < 0.012) o.rgb = float3(214, 232, 228); o.material = 3; break; }
  case 24: { float row = floor(u.y / 8), f = u.y / 8 - row, along = u.x / 44 + gUnit(int2(int(row), 0), 241), e = fract(along) * 44; float tone = gUnit(int2(int(floor(along)), int(row)), 243); o.rgb = tone > 0.6 ? base : tone > 0.25 ? A : lo; if (f < 0.2 || e < q) o.rgb = base * 0.5; else if (f < 0.42) o.rgb = min(255.0, o.rgb * 1.12); if (gNoise(u * float2(0.06, 0.6), 245) > 0.72) o.rgb *= 0.9; if (near && abs(e - 4) < 1.2 && abs(f - 0.6) < 0.14) o.rgb = B; o.material = 2; break; } // planks
  case 25: { GroundCell c = gCells(u / 40, 0.95, 251); float m = gNoise(u / 28, 253); o.rgb = m > 0.6 ? min(255.0, base * 1.05 + 8) : m > 0.36 ? base : mix(base, B, 0.35); if (c.seam < 0.03) o.rgb = min(255.0, A * 1.02 + 6); else if (c.seam < 0.055) o.rgb = mix(base, B, 0.4); float f = fract((u.x - u.y) / 78 + 0.2 * m); if (f < 0.07 || (f > 0.11 && f < 0.13)) o.rgb = min(255.0, o.rgb * 1.08 + 18); o.material = 3; break; } // ice
  case 26: { float2 k = floor(u / 9), f = u - k * 9; bool odd = fmod(abs(k.x + k.y), 2.0) > 0.5; o.rgb = odd ? A : base; if (f.x < q || f.y < q) o.rgb = B; else if (f.x < 2 * q || f.y < 2 * q) o.rgb = min(255.0, o.rgb * 1.08 + 10); o.material = 3; break; } // tiles
  case 27: { float m = broad + dither * 0.1; o.rgb = m > 0.6 ? hi : m < 0.36 ? lo : base; if (near) { int2 g = a >> 2; for (int y = 0; y <= 1; y++) for (int x = 0; x <= 1; x++) { int2 k = g - int2(x, y); uint h = gHash(k, 271); if (float(h & 255) / 255 > 0.24 + 0.5 * lush) continue; int2 d = a - (k * 4 + int2((h >> 8) & 3, (h >> 10) & 3)); bool leaf = (h >> 12) & 1 ? all(d >= 0) && d.x < 2 && d.y < 3 && d.x + d.y < 4 : all(d >= 0) && d.x < 3 && d.y < 2 && d.x + d.y < 4; if (leaf) { float3 x = ((h >> 14) & 3) == 0 ? B : ((h >> 14) & 3) == 1 ? mix(A, B, 0.5) : A; o.rgb = d.x == 0 ? min(255.0, x * 1.1 + 6) : x; } } } // litter
    else if (fine > 0.55) o.rgb = mix(o.rgb, A, 0.5); o.material = 7; break; }
  case 28: { GroundCell c = gCells(u / 27, 0.75, 281); float m = gLit(c.d) + dither * 0.14; o.rgb = m > 0.26 ? A : m > -0.16 ? base : lo; if (c.seam < 0.05) o.rgb = base * 0.6; float2 d = float2(c.d.x - c.d.y, c.d.x + c.d.y) * 0.707 * 27; float open = gUnit(c.id, 283); // moss that looks back
    if (open < 0.22 + 0.5 * lush) { float lid = 4.2 - d.x * d.x * 0.075; if (abs(d.y) < lid) { o.rgb = float3(236, 226, 196); float r = length(d - float2((gUnit(c.id, 285) - 0.5) * 5, 0)); if (r < 3) { o.rgb = B; o.light = B; o.glow = 0.7; } if (r < 1.3) { o.rgb = 14; o.glow = 0; } } else if (abs(d.y) < lid + 1.6 && lid > -0.5) o.rgb = base * 0.45; } else if (open < 0.9 && abs(d.y - d.x * d.x * 0.05) < 0.9 && abs(d.x) < 5) o.rgb = base * 0.42; o.material = 6; break; }
  case 29: { int2 k = int2(floor(u / 6)); float4 r = gFour(k, 291); int2 big = int2(floor(u / 18)); float tear = gUnit(big, 293), wave = gNoise(u / 38, 295); o.rgb = r.x > 0.7 ? A : r.x > 0.3 ? base : lo * 0.8; if (tear < 0.2) o.rgb = base * 0.28; if (r.y < 0.1 + 0.2 * lush && wave > 0.36) { o.rgb = B; o.light = B; o.glow = 0.9; } else if (r.y > 0.95) { o.rgb = float3(80, 232, 226); o.light = o.rgb; o.glow = 0.7; } // rot
    if (fract(u.y / 18) < 0.12 && tear > 0.6) o.rgb = min(255.0, o.rgb * 1.5 + 14); o.material = 0; break; }
  case 31: { GroundCell c = gCells(u / 6, 0.9, 311); float tone = gUnit(c.id, 313); o.rgb = tone > 0.7 ? A : tone > 0.35 ? base : tone > 0.1 ? lo : B; if (c.seam < 0.12) o.rgb = base * 0.62; else if (gLit(c.d) > 0.26) o.rgb = min(255.0, o.rgb * 1.12 + 6); o.material = 1; break; } // gravel
  default: { float m = broad + dither * 0.16; o.rgb = m > 0.6 ? hi : m < 0.38 ? lo : base; if (fine > 0.76) o.rgb = mix(base, A, 0.6); if (gUnit(a, 231) < 0.02 + 0.05 * lush) o.rgb = B; o.material = 0; } } // soil
  return o; }

// What has been spilt, burnt or snowed upon it. Each grows from its middle outwards as it gets stronger, so an edge is never a square.
constant uint gSpilt[8] = {0x8E1419, 0x3E8A2A, 0x1C1826, 0x2456B8, 0xD9A032, 0xE6E4DE, 0xE0609A, 0x7A36B0};
static void gLayers(thread GroundFace& o, uint z, uint w, float2 t, float q, float top) { if (z == 0) return; int2 a = int2(floor(t / q)); float2 u = (float2(a) + 0.5) * q; float d = (gUnit(a, 331) - 0.5) * 0.14, n = gNoise(u / 15, 333) * 0.62 + gNoise(u / 6, 335) * 0.38 + d;
  auto over = [&](uint shift, float reach) { float k = float((z >> shift) & 15) / 15; return k <= 0 ? -1.0 : k * reach + 0.12 - n; }; float grey = dot(o.rgb, float3(0.3, 0.59, 0.11));
  float taint = over(16, 0.9); if (taint > 0) { o.rgb = mix(o.rgb, float3(92, 70, 112) * (0.5 + grey / 260), taint > 0.12 ? 0.72 : 0.42); if (gUnit(a >> 1, 337) < 0.05) { o.rgb = float3(196, 96, 214); o.light = o.rgb; o.glow = max(o.glow, 0.7); } o.glow *= 0.8; }
  float wet = over(24, 0.9); if (wet > 0) { o.rgb *= 0.78; if (gNoise(u / float2(13, 5), 339) > 0.74) o.rgb = min(255.0, o.rgb * 1.2 + float3(22, 34, 44)); }
  float burnt = over(4, 1.0); if (burnt > 0) { o.rgb = mix(o.rgb * 0.5, float3(42, 36, 38), burnt > 0.2 ? 0.82 : 0.4); if (gUnit(a, 341) < 0.05) o.rgb = float3(112, 104, 102); if (o.material == 7) o.material = 0; o.glow *= 0.5; }
  float red = over(0, 0.82); if (red > 0) { bool pool = red > 0.16; float3 x = gRGB(gSpilt[(w >> 26) & 7]); o.rgb = mix(o.rgb, pool ? x * 0.88 : x * 1.1, pool ? 0.92 : 0.74); if (pool && gNoise(u / float2(8, 4), 343) > 0.76) o.rgb = min(255.0, x * 1.3 + 48); if (o.material == 7) o.material = 0; }
  else if (((z >> 0) & 15) > 1 && gUnit(a >> 1, 345) < 0.03) o.rgb = gRGB(gSpilt[(w >> 26) & 7]);
  float cold = over(8, 1.06) * top; if (cold > 0) { float m = gNoise(u / 20, 347) + d; o.rgb = cold < 0.07 ? float3(196, 214, 232) : m > 0.56 ? float3(246, 250, 255) : m > 0.36 ? float3(232, 241, 250) : float3(211, 225, 241); o.material = 0; o.glow *= 0.4; if (gUnit(a, 349) < 0.012) o.rgb = 255; }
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
// Whose ground this art pixel shows. The seam between two kinds wanders, so fields of tiles look grown and not cut.
static int2 gOwner(int2 c, float2 u, device const Scene& S) { uint4 k = S.skin[c.y * int(S.landSize.x) + c.x]; if ((k.x >> 24) == 0 || (k.w >> 24 & 1)) return c; float2 here = gAt(c, S);
  float2 off = (float2(gNoise(u / 13, 401), gNoise(u / 13, 403)) - 0.5) * 30 + (gFour(int2(floor(u)), 405).xy - 0.5) * 5; int2 o = int2(floor((u + off - S.land.xy) * S.land.z)); if (all(o == c) || !gHas(o, S)) return c;
  uint4 n = S.skin[o.y * int(S.landSize.x) + o.x]; float2 there = gAt(o, S); if ((n.x >> 24) == 0 || (n.w >> 24 & 1) || abs(there.x - here.x) > 12 || (there.y >= there.x) != (here.y >= here.x)) return c; return o; }
static inline float gGrain(constant Frame& F) { float x = F.cam.z * 36 / 5.5 * float(F.origin.z) * 0.8; return F.cam.w > 0 ? max(2.0, round(F.cam.w * 36 / 5.5)) : x <= 2 ? 2 : exp2(ceil(log2(x))); }

static GroundFace groundFace(float3 p, uint face, uint paint, constant Frame& F, device const Scene& S) {
  float2 at = p.xy - (face == 1 ? float2(1, 0) : face == 2 ? float2(0, 1) : float2(0)); int2 size = int2(S.landSize.xy), c = clamp(int2(floor((at - S.land.xy) * S.land.z)), 0, size - 1); uint4 k = S.skin[c.y * size.x + c.x]; GroundFace o = {gRGB(paint), paint >> 24, 0, 0, false}; float q = gGrain(F);
  if (face) { if ((k.x >> 24) == 0) return o; // a cliff: a lip of what grows on top, then earth and stone in bands
    float top = gAt(c, S).x, down = top - p.z, along = face == 1 ? p.y : p.x; int2 a = int2(floor(float2(along, p.z) / q)); float2 u = (float2(a) + 0.5) * q; float3 rock = gRGB(k.w & 0xFFFFFF); if ((k.w & 0xFFFFFF) == 0) rock = float3(134, 104, 82); float3 sod = gRGB(S.paint[c.y * size.x + c.x] & 0xFFFFFF);
    float lip = 3.4 + 4.2 * gNoise(float2(u.x / 5, float(c.x + c.y)), 411), band = floor((u.y + 5 * gNoise(u / 24, 413)) / 9), tone = gUnit(int2(int(band), 0), 415); GroundCell s = gCells(float2(u.x / 15, u.y / 9), 0.8, 417);
    o.own = true; o.material = 1; o.rgb = rock * (0.86 + 0.22 * tone) * (gUnit(s.id, 419) > 0.62 ? 1.07 : 0.98); if (s.seam < 0.07) o.rgb *= 0.74; if (fract((u.y + 5 * gNoise(u / 24, 413)) / 9) < 0.16) o.rgb *= 0.86; if (gUnit(s.id, 421) < 0.07 && s.r < 0.3) o.rgb = min(255.0, rock * 1.3 + 14);
    o.rgb *= 1 - 0.3 * saturate(down / 160); if (down < lip) o.rgb = down < 1.6 ? min(255.0, sod * 1.08) : sod * 0.84; else if (down < lip + 2.4) o.rgb *= 0.66;
    uint kind = k.x >> 24; if ((kind == 21 || kind == 5) && gNoise(float2(u.x / 5, u.y / 26), 423) > 0.7) { o.rgb = gRGB(k.y & 0xFFFFFF); o.light = o.rgb; o.glow = 0.9; }
    o.rgb *= face == 1 ? 0.92 : 0.74; uint4 lay = k; lay.z &= 0x000F0FFF; if (lay.z) gLayers(o, lay.z, k.w, u * float2(1, 1.7), q, down < 7 ? 1 : 0); return o; }
  int2 a = int2(floor(p.xy / q)); float2 u = (float2(a) + 0.5) * q; int2 w = gOwner(c, u, S); uint4 n = S.skin[w.y * size.x + w.x]; uint kind = n.x >> 24;
  if (kind) { uint body = S.paint[w.y * size.x + w.x] & 0x1FFFFFFF; o = gPattern(kind, p.xy, q, gRGB(body), gRGB(n.x), gRGB(n.y), float(n.y >> 24) / 255); float2 me = gAt(c, S);
    if (me.y >= me.x) { o.glow = 0; return o; }
    // At map scale the footprint covers several art pixels. Keep the relief,
    // but let the local ground colour take over from the individual flecks.
    if (q >= 8 && !(n.w >> 24 & 1)) {
      float3 ground = gRGB(body);
      float2 at = (p.xy - S.land.xy) * S.land.z;
      int2 side = c + int2(sign(fract(at) - 0.5)) * 2;
      int2 adjacent[2] = {int2(side.x, c.y), int2(c.x, side.y)};
      for (int i = 0; i < 2; i++) {
        int2 e = adjacent[i];
        if (!gHas(e, S)) continue;
        int j = e.y * size.x + e.x;
        uint4 skin = S.skin[j];
        if (!(skin.x >> 24) || (skin.w >> 24 & 1)) continue;
        float2 level = gAt(e, S);
        if (level.y < level.x && abs(level.x - me.x) <= 12) ground = mix(ground, gRGB(S.paint[j]), 0.23);
      }
      o.rgb = mix(o.rgb, ground, smoothstep(5.0, 24.0, q) * 0.86);
    }
    // Every step in the land has a dark foot and a bright rim.
    float2 r = p.xy - (S.land.xy + float2(c) / S.land.z); float cell = 1 / S.land.z; const int2 way[4] = {int2(-1, 0), int2(0, -1), int2(1, 0), int2(0, 1)}; float off[4] = {r.x, r.y, cell - r.x, cell - r.y}; float dark = 0;
    for (int i = 0; i < 4; i++) { int2 e = c + way[i]; if (!gHas(e, S)) { if (off[i] < 2.4 && i > 1) o.rgb = min(255.0, o.rgb * 1.1 + 8); continue; } float2 h = gAt(e, S); float rise = max(h.x, h.y) - me.x; if (rise > 4) { float deep = min(9.0, 2 + rise * 0.22) * (i < 2 ? 1.0 : 0.55); if (off[i] < deep) dark = max(dark, off[i] < deep * 0.45 ? 0.36 : 0.2); }
      else if (i > 1 && me.x - max(h.x, h.y) > 4 && off[i] < 2.4) o.rgb = min(255.0, o.rgb * 1.12 + 9); else if (h.y >= h.x && off[i] < 3 + 3 * gNoise(u / 7, 431)) o.rgb = mix(o.rgb, float3(120, 98, 80), 0.36); }
    o.rgb *= 1 - dark; }
  uint z = n.z; if (z == 0 && (kind == 0)) z = k.z; gLayers(o, z, k.w, p.xy, q, 1); return o; }
// Hills throw their shade on the land beside them. A few steps towards the sun find anything that matters.
static inline bool groundShades(float3 p, constant Frame& F, device const Scene& S) { if (F.sunRay.w == 0) return false; const float up[5] = {6, 14, 26, 42, 64}; for (int i = 0; i < 5; i++) { int2 c = int2(floor((p.xy + F.sunRay.xy * up[i] - S.land.xy) * S.land.z)); if (!gHas(c, S)) return false; if (gAt(c, S).x > p.z + up[i]) return true; } return false; }

// Water with a skin: how deep it is tells its tone, the shore a pale hem. Colours 0...1.
struct GroundWater { float3 c; float bed; bool own; };
static GroundWater groundWater(float3 p, float shore, constant Frame& F, device const Scene& S) { int2 size = int2(S.landSize.xy), c = clamp(int2(floor((p.xy - S.land.xy) * S.land.z)), 0, size - 1); uint4 k = S.skin[c.y * size.x + c.x]; GroundWater o = {0, 0, false}; if ((k.x >> 24) == 0) return o; o.own = true;
  float q = gGrain(F); int2 a = int2(floor(p.xy / q)); float2 u = (float2(a) + 0.5) * q, sway = (float2(gNoise(u / 21, 441), gNoise(u / 21, 443)) - 0.5) * 26; float deep = 0; const float2 way[5] = {float2(0), float2(15, 9), float2(-9, 15), float2(-15, -9), float2(9, -15)};
  for (int i = 0; i < 5; i++) { int2 e = clamp(int2(floor((u + sway + way[i] - S.land.xy) * S.land.z)), 0, size - 1); float2 h = gAt(e, S); deep += h.y >= h.x ? (h.y - h.x) / TEXELS : 0; } deep /= 5;
  float wave = gNoise(u / float2(60, 30), 445) - 0.5, f = saturate((deep - 0.08) / 0.66 + wave * 0.22), dither = (float(gHash(a, 447) & 255) / 255 - 0.5) * 0.1; f = clamp(floor((f + dither) * 6 + 0.5) / 6, 0.0, 1.0);
  float3 pale = gRGB(k.x) / 255, dark = gRGB(k.y) / 255; o.c = mix(pale, dark, f); if (shore < 0.5) o.c = mix(o.c, float3(1), 0.3); else if (shore < 1.3 && wave > -0.1) o.c = mix(o.c, float3(1), 0.09); o.bed = 0.5 * (1 - smoothstep(0.02, 0.4, deep)); return o; }
