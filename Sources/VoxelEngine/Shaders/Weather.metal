#include "Layout.h"
// Weather. Every drop belongs to one art pixel of ground that the view can see: it falls onto exactly that spot, and splashes there.
struct FxMark { float4 at [[position]]; float2 from [[flat]], to [[flat]]; float2 size [[flat]]; float s [[flat]]; float4 ink [[flat]]; uint kind [[flat]]; }; // art pixels; size: thickness, ring height; kind 0 line, 1 ring, 2 block
struct FxRain { float4 grid; uint4 count; };  // projected origin of the lattice, spacing, fall height in world units | columns, rows, kind (0 rain, 1 snow, 2 ash), seed

static inline FxMark fxNothing() { FxMark m; m.at = float4(-2, -2, 0, 1); m.from = m.to = m.size = 0; m.s = 0; m.ink = 0; m.kind = 0; return m; }
static inline bool fxFacesUp(Ray r) { if (!isVoxel(r)) return r.s > -1e8; uint n = r.b & 0xFFFF; if (n == FACE_NORMAL) return (r.info & 7) == 3; float2 e = float2(n & 255, n >> 8) / 254 * 2 - 1; return 1 - abs(e.x) - abs(e.y) > 0.42; }
static inline FxMark fxBounds(uint v, FxMark m, float2 low, float2 high, constant Frame& F, constant FxAir& A) {
  float2 c = float2(v & 1 ? high.x : low.x, v & 2 ? high.y : low.y); m.at = fxClip(fxPixel(fxPoint(c, F), F), A); return m; }

struct FxFall { bool alive; float2 foot; float3 ground; float s, age, high; Ray hit; float4 h; bool lands; }; // foot: projected; age: seconds since it landed, negative while it falls; high: world units still to fall
static FxFall fxFall(uint i, float speed, float rest, constant Frame& F, constant FxAir& A, constant FxRain& R, device const Ray* kept, device const Ray* layer, device const ushort* tiles) {
  FxFall f; f.alive = false; int2 c = int2(i % R.count.x, i / R.count.x) + int2(R.grid.xy); float4 h = fxUnit(fxHash(c, R.count.w)); float span = R.grid.w / speed + rest, beat = A.clock.x / span + h.x + h.y / 256, u = fract(beat);
  h = fxUnit(fxHash(c, R.count.w + 977 + uint(int(floor(beat)) & 0xFFFF))); f.h = h; f.age = u * span - R.grid.w / speed; f.high = max(0.0, -f.age * speed);
  float2 cell = floor(fxCellAt((float2(c) + float2(h.x + h.z / 256, h.y + h.w / 256)) * R.grid.z, F)) + 0.5, p = fxPoint(cell, F), px = fxPixel(p, F); f.foot = p; f.alive = true;
  if (fxInside(px, A)) { f.hit = seenAt(uint2(max(0.0, floor((p - F.cam.xy) / F.cam.z))), F, kept, layer, tiles); f.lands = f.hit.s > -1e8 && fxFacesUp(f.hit); f.s = f.hit.s > -1e8 ? f.hit.s : 1e6; }
  else { f.hit = { 0, 0, -1e9, 0 }; f.lands = false; f.s = 1e6; }
  f.ground = float3(groundOf(p), 0) + f.s * float3(1, 1, RISE); return f; }
static inline float2 fxAloft(FxFall f, float high, float carry, constant FxAir& A) { float2 w = -A.weather.xy * carry * high; return f.foot + float2((w.x - w.y) * 5.5, (w.x + w.y) * 3.4 - high * 5.5); }

vertex FxMark fxFallVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], constant FxRain& R [[buffer(6)]]) {
  uint kind = R.count.z; float speed = kind == 0 ? 16 : kind == 1 ? 1.5 : 0.8, rest = kind == 0 ? 0.24 : 0.9; FxFall f = fxFall(i, speed, rest, F, A, R, kept, layer, tiles); if (!f.alive) return fxNothing();
  float amount = kind == 0 ? A.weather.z : kind == 1 ? A.weather.w : A.clock.z; if (f.h.w >= min(1.0, amount)) return fxNothing();
  float3 day = min(1.0, fxLight(A, float3(0, 0, 1)) * 0.75 + 0.25); float pitch = fxPitch(F); FxMark m; m.kind = 0; m.size = 1; m.s = f.s + (f.high + 0.2) * TEXELS / RISE;
  float fade = smoothstep(0.0, 0.12, 1 - f.high / R.grid.w); fade = floor(fade * 4 + 0.5) / 4;
  if (kind == 0) { if (f.age >= 0) return fxNothing();
    float tall = max(0.7 + 0.8 * f.h.y, (4 + 4 * f.h.y) * pitch / 5.5); float2 a = fxCellAt(fxAloft(f, f.high, 0.28, A), F), b = fxCellAt(fxAloft(f, f.high + tall, 0.28, A), F); m.from = floor(a) + 0.5; m.to = float2(b.x - a.x, b.y - a.y) + m.from;
    const uint tones[3] = {0xC3D9E9, 0xA9C9E0, 0x93B2C7}; const float alphas[3] = {0.58, 0.42, 0.28}; uint k = min(2u, uint(f.h.z * 3)); float alpha = alphas[k] * fade; m.ink = float4(fxRGB(tones[k]) * day * alpha, alpha);
    return fxBounds(v, m, floor(min(m.from, m.to)) - 1, floor(max(m.from, m.to)) + 2, F, A); }
  if (f.age >= 0 && (!f.lands || (f.hit.info & WATER))) return fxNothing(); // a flake that meets water is gone
  float sway = (kind == 1 ? 0.35 : 0.2) * sin(2 * M_PI_F * ((0.35 + 0.45 * f.h.x) * min(0.0, f.age) + f.h.x)) * min(1.0, f.high); float2 a = fxCellAt(fxAloft(f, f.high, 0.3, A) + float2(sway * 8, -sway * 0.8), F);
  if (f.age > 0) fade = floor((1 - f.age / rest) * 4 + 1) / 4; bool ember = kind == 2 && f.h.z > 0.97; float side = max(1.0, round((f.h.y > 0.7 || ember ? 0.42 : 0.24) / pitch)); if (kind == 1 && f.h.y > 0.8) side = max(side, 2.0);
  m.kind = 2; m.from = floor(a); m.to = m.from + side; float alpha = (kind == 1 ? 0.92 : ember ? 0.95 : 0.75) * fade; float3 tone = kind == 1 ? fxRGB(0xF4F7FB) * day : ember ? fxRGB(0xFF8A3D) : fxRGB(0x2A2630) * day; m.ink = float4(tone * alpha, alpha);
  return fxBounds(v, m, m.from, m.to, F, A); }

// Pick from visible crowns, not from a CPU list of trees. A leaf starts at its
// own canopy colour, sways down to the foot of the tree and disappears behind
// any nearer roof. The lattice is anchored to the world, not to the viewport.
vertex FxMark fxLeafVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]],
                           device const Scene& S [[buffer(1)]], device const Ray* kept [[buffer(2)]],
                           device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]],
                           constant FxAir& A [[buffer(5)]], constant FxRain& R [[buffer(6)]]) {
  int2 grid = int2(i % R.count.x, i / R.count.x) + int2(R.grid.xy);
  float4 h = fxUnit(fxHash(grid, R.count.w));
  float beat = A.clock.x * (0.29 + 0.16 * h.y) + h.x;
  float4 leaf = fxUnit(fxHash(grid, R.count.w + uint(floor(beat))));
  float2 p = fxPoint(floor(fxCellAt((float2(grid) + leaf.xy) * R.grid.z, F)) + 0.5, F);
  if (!fxInside(fxPixel(p, F), A)) return fxNothing();
  Ray hit = seenAt(uint2(max(0.0, floor((p - F.cam.xy) / F.cam.z))), F, kept, layer, tiles);
  if (!isVoxel(hit)) return fxNothing();
  device const Slot& tree = S.slots[slotOf(hit)];
  if (!((tree.wear.x >> 8) & 32) || ((hit.a >> 24) & 15) != FOLIAGE) return fxNothing();
  float height = (hit.s * RISE - tree.pivot.z) / TEXELS;
  float4 seed = crownSeed(tree);
  if (height < 0.44 || leaf.z >= turned(seed, R.grid.w) * 0.72) return fxNothing();
  float t = fract(beat), sway = sin(11 * t + 6.28 * leaf.w);
  float2 drift = float2(3.4 * sway + 1.8 * A.weather.x, 5.5 * height + 0.7 * abs(sway)) * t;
  FxMark m; m.kind = 2; m.size = 1; m.from = floor(fxCellAt(p + drift, F));
  m.to = m.from + float2(abs(sway) < 0.45 ? 1 : 2, 1);
  m.s = hit.s + (0.18 - t * height) * TEXELS / RISE;
  float alpha = min(0.95, min(t, 1 - t) * 8);
  m.ink = float4(leafGold(seed) / 255 * (1 - 0.28 * A.sun.w), 1) * alpha;
  return fxBounds(v, m, m.from, m.to, F, A);
}

// Unlike global weather, a shower belongs to a moving plume, even under a clear sky.
// World-space height lets the usual mark fragment hide drops behind roofs and hills.
struct FxShower { float4 place; uint seed, style; float strength; }; // centre, radius in world units
vertex FxMark fxShowerVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]],
                            constant FxAir& A [[buffer(5)]], constant FxShower& source [[buffer(6)]]) {
  uint seed = fxMix(i ^ fxMix(source.seed)), style = source.style;
  bool rain = style == fxRainBank || style == fxThunder;
  float4 h = fxUnit(seed);
  float beat = A.clock.x * (rain ? 2.1 : style == fxEmberBank ? 0.5 : 0.28) * (0.84 + 0.32 * h.y) + h.x + h.w / 256;
  float u = fract(beat);
  float4 drop = fxUnit(fxMix(seed + uint(int(floor(beat))) * 977u));
  float angle = drop.x * 2 * M_PI_F;
  float2 d = float2(cos(angle), sin(angle)) * sqrt(drop.y) * source.place.w;
  // Spread along the bank's width, with a shallower row in the direction of the viewer.
  float2 xy = source.place.xy + float2(d.x + 0.58 * d.y, -d.x + 0.58 * d.y) * 0.64;
  float z = mix(source.place.z, -1.0, u);
  float2 p = projectWorld(float3(xy, z) * TEXELS);
  p.x += rain ? 1.8 * u : 1.45 * sin(6.28 * (drop.z + u) + u * 3);
  float2 cell = floor(fxCellAt(p, F));
  float alpha = source.strength * smoothstep(0.0, 0.09, u);
  FxMark m;
  m.s = z * TEXELS / RISE; m.size = 1;
  if (rain) {
    m.kind = 0; m.from = cell + 0.5; m.to = m.from - float2(1, 3 + floor(drop.z * 4));
    m.ink = float4(fxRGB(drop.w < 0.5 ? 0xA4D7FF : 0xD8F2FF), 1) * (alpha * 0.86);
    return fxBounds(v, m, floor(m.to) - 1, cell + 2, F, A);
  }
  m.kind = 2; m.from = cell; m.to = cell + (drop.w < 0.56 ? 2.0 : 1.0);
  float3 tint = style == fxSnowBank ? float3(1) : fxRGB(drop.z < 0.55 ? 0xFF722D : 0xFFDE67);
  m.ink = float4(tint, 1) * alpha;
  return fxBounds(v, m, m.from, m.to, F, A);
}

// Where a drop lands: a ring that opens on water and wet flats, two flecks thrown up from anything else.
vertex FxMark fxSplashVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], constant FxRain& R [[buffer(6)]]) {
  FxFall f = fxFall(i >> 1, 16, 0.24, F, A, R, kept, layer, tiles); if (f.age < 0 || !f.lands || f.h.w >= min(1.0, A.weather.z)) return fxNothing();
  float u = f.age / 0.24, pitch = fxPitch(F); float3 day = min(1.0, fxLight(A, float3(0, 0, 1)) * 0.75 + 0.25); bool pool = !isVoxel(f.hit); FxMark m; m.s = f.s + 14; float2 c = floor(fxCellAt(f.foot, F)); uint side = i & 1;
  if (f.h.y < (pitch > 1.5 ? 0.7 : 0.45)) return fxNothing(); // from far off a splash is one pixel, and a few are plenty
  if (pool) { if (side) return fxNothing(); float r = pitch > 1.5 ? 1 : max(2.0, floor((1.2 + 4.2 * u) / pitch + 0.5)); m.kind = 1; m.from = c; m.to = c; m.size = float2(r, max(1.0, round(r * 0.62))); float a = (u < 0.5 ? 0.5 : 0.28); m.ink = float4(fxRGB(0xC3E2EA) * day * a, a); return fxBounds(v, m, c - m.size, c + m.size + 1, F, A); }
  float n = max(1.0, round(0.2 / pitch)), out = floor((0.5 + 1.3 * u) / pitch + 0.5), up = floor(4 * u * (1 - u) * 1.8 / pitch + 0.5); m.kind = 2; m.from = c + float2(side ? max(1.0, out) : -max(1.0, out), -up); m.to = m.from + n; m.size = 1; float a = u < 0.6 ? 0.72 : 0.4; m.ink = float4(fxRGB(0xD3E0E8) * day * a, a); return fxBounds(v, m, m.from, m.to, F, A); }

fragment float4 fxMarkFragment(FxMark in [[stage_in]], constant Frame& F [[buffer(0)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]]) {
  float2 c = float2(fxCell(in.at.xy, F));
  if (in.kind == 0) { float2 d = in.to - in.from; bool steep = abs(d.y) >= abs(d.x); float along = steep ? d.y : d.x, t = ((steep ? c.y - in.from.y : c.x - in.from.x) + 0.5) / (along == 0 ? 1 : along), slack = 0.5 / max(1.0, abs(along)); if (t < -slack || t > 1 + slack) discard_fragment();
    float at = floor(steep ? in.from.x + d.x * t : in.from.y + d.y * t) - floor((in.size.x - 1) / 2), here = steep ? c.x : c.y; if (here < at || here >= at + in.size.x) discard_fragment(); }
  else if (in.kind == 1) { float2 d = abs(c - in.from), a = (d + float2(1, 0)) / in.size, b = (d + float2(0, 1)) / in.size, o = d / in.size; // the outermost art pixels of an ellipse, one thick
    if (dot(o, o) > 1.02 || (dot(a, a) <= 1.02 && dot(b, b) <= 1.02)) discard_fragment(); }
  else if (any(c < in.from) || any(c >= in.to)) discard_fragment();
  float open = fxOpen(fxDepths(in.at.xy, F, kept, layer, tiles), in.s); if (open == 0) discard_fragment(); return in.ink * open; }

// Lightning: one jagged stroke from the top of the view to the ground, two forks, and a pale wash. The sky says when; the slot of the clock says where.
vertex FxMark fxBoltVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], constant FxAir& A [[buffer(5)]], constant float4& target [[buffer(6)]]) {
  uint pass = i / 13, k = i % 13; int slot = int(floor(A.clock.x * 2)); float2 low = fxCellAt(fxPoint(0, F) * 0 + F.cam.xy + (float2(F.origin.xy)) * F.cam.z, F), size = A.view.xy / A.view.w; float4 h = fxUnit(fxHash(int2(slot, 0), 5)); FxMark m; m.kind = 0; m.s = 1e7;
  float x = (0.12 + 0.76 * h.x) * size.x, tall = (0.55 + 0.25 * h.y) * size.y;
  bool aimed = target.w > 0; float2 end = 0;
  if (aimed) {
    float2 p = projectWorld(target.xyz * TEXELS);
    if (!fxInside(fxPixel(p, F), A)) return fxNothing();
    end = fxCellAt(p, F); x = end.x - low.x; tall = end.y - low.y;
  }
  auto knee = [&](int n) { float t = float(n) / 9; return float2(x + (fxUnit(fxHash(int2(slot, n), 9)).x - 0.5) * 0.09 * size.x * (n == 0 ? 0 : 1 - t * t * 0.6), tall * t); };
  float2 a, b; if (k < 9) { a = knee(k); b = knee(k + 1); } else { uint n = (k - 9) / 2 ? 5 : 3; float way = n == 3 ? 1 : -1; float2 root = knee(n), bend = root + float2(way * 0.03, 0.035) * size.x; bool tip = (k - 9) & 1; a = tip ? bend : root; b = tip ? bend + float2(way * 0.035, 0.045) * size.x : bend; }
  float unit = max(1.0, round(2 / A.view.w)); m.size = (pass == 0 ? (k < 9 ? 4 : 2) : (k < 9 ? 2 : 1)) * unit; m.from = floor(low + a) + 0.5; m.to = floor(aimed && k == 8 ? end : low + b) + 0.5; float alpha = min(1.0, aimed ? target.w : A.clock.y) * (pass == 0 ? 0.45 : 0.95); m.ink = float4(fxRGB(pass == 0 ? 0x8FC4E6 : 0xF2F8FF) * alpha, alpha);
  return fxBounds(v, m, floor(min(m.from, m.to)) - m.size - 1, floor(max(m.from, m.to)) + m.size + 1, F, A); }

struct FxHaze { float4 at [[position]]; };
vertex FxHaze fxHazeVertex(uint v [[vertex_id]]) { return { float4(v == 1 ? 3 : -1, v == 2 ? 3 : -1, 0, 1) }; }
// Mist lies on the water in slow flat banks; anything standing taller than it stays clear.
fragment float4 fxHazeFragment(FxHaze in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* kept [[buffer(2)]], device const Ray* layer [[buffer(3)]], device const ushort* tiles [[buffer(4)]], constant FxAir& A [[buffer(5)]], constant float4& haze [[buffer(6)]]) { // mist, veil, wash
  int2 cell = fxCell(in.at.xy, F); float2 p = fxPoint(float2(cell) + 0.5, F); Ray r = seenAt(uint2(int2(in.at.xy) * F.origin.z + F.origin.xy), F, kept, layer, tiles); float4 ink = 0; if (r.s < -1e8) discard_fragment();
  if (haze.x > 0) { float3 at = float3(groundOf(p), 0) + r.s * float3(1, 1, RISE); int2 c = int2(floor((at.xy - S.land.xy) * S.land.z)); float level = any(c < 0) || any(c >= int2(S.landSize.xy)) ? -1e9 : S.ground[c.y * int(S.landSize.x) + c.x].y, over = (at.z - level) / TEXELS;
    if (level > -1e8 && over < 3.2) { float2 w = at.xy / TEXELS - A.weather.xy * A.clock.x * 0.35; float t = A.clock.x, bank = sin(w.x * 0.061 + 1.4 * sin(w.y * 0.047 + t * 0.021)) + 0.7 * sin(w.y * 0.113 - w.x * 0.05 + t * 0.03) + 0.3 * sin((w.x - w.y) * 0.27);
      float a = saturate(0.5 * bank + 0.35) * saturate(1.2 - over / 3.2) * haze.x; a = floor(a * 5 + fxBayer(cell) * 0.9) / 5 * 0.5; ink = float4(A.mist.xyz * a, a); } }
  if (haze.y > 0) { ink = float4(A.mist.xyz * haze.y, haze.y) + ink * (1 - haze.y); }
  if (haze.z > 0) { ink = float4(fxRGB(0xDCF1FF) * haze.z, haze.z) + ink * (1 - haze.z); }
  if (ink.a <= 0) discard_fragment(); return ink; }
