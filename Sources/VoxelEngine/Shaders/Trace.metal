#include "Layout.h"
// Finding surfaces: view rays, sun rays, movers, zoom. Every kernel works on listed 16x16 tiles, one threadgroup per tile.

// ---- Walking bricks: walkBrick is in Layout.h ----

// ---- Instances ----
static inline bool trySlot(uint id, device const Scene& S, float3 o, float3 d, float tmin, thread Found& best) {
  device const Slot& I = S.slots[id]; device const Model& m = S.models[uint(I.high.w)]; float voxel = I.pivot.w * m.origin.w;
  if (!walkModel(m, S, toModel(o - I.pivot.xyz, I.rot) / voxel - m.origin.xyz, toModel(d, I.rot) / voxel, tmin, best.t, best)) return false;
  best.slot = id; return true; }
// View rays: a voxel level with the ground covers it, and where two instances share a surface the later one wins, whatever order the lists hold them in.
constant float SAME = 0.02;
// Voxels of a coarse level lie on a grid of their own and stick out past the model. Only rays through its true box may find it: that box decides what is drawn again when it changes.
static inline bool passesBox(device const Slot& I, float3 o, float3 d) { float3 lo = (I.low.xyz - o) / d, hi = (I.high.xyz - o) / d, a = min(lo, hi), b = max(lo, hi); return max(a.x, max(a.y, a.z)) <= min(b.x, min(b.y, b.z)) + 0.01; }
static inline void lookAt(uint id, device const Scene& S, float3 o, thread Found& best) { if (!passesBox(S.slots[id], o, float3(-1, -1, -RISE))) return; Found f = best; f.t = best.t + SAME;
  if (trySlot(id, S, o, float3(-1, -1, -RISE), -1e9, f) && (best.brick == 0 || f.t < best.t - SAME || id > best.slot)) best = f; }
static inline bool crossesBox(device const Slot& I, float3 p, float3 d, float limit) {
  float3 lo = (I.low.xyz - p) / d, hi = (I.high.xyz - p) / d, a = min(lo, hi), b = max(lo, hi);
  return max(max(a.x, a.y), max(a.z, 0.0)) < min(limit, min(b.x, min(b.y, b.z))); }
static inline uint directionCell(float3 p, float2 lean, constant Frame& F) { int w = int(F.sunCells.w); int2 c = clamp(int2((p.xy - lean * p.z - F.sunCells.xy) / F.sunCells.z), 0, w - 1); return uint(c.y * w + c.x); }
static inline bool shades(uint id, device const Scene& S, float3 p, float3 ray) {
  device const Slot& I = S.slots[id]; if (I.high.z <= p.z || !(I.wear.x & (2 << 8)) || !crossesBox(I, p, ray, 1e9)) return false;
  Found f = {1e9, 0, 0, 0, 0}; return trySlot(id, S, p, ray, 0, f); }
static inline bool sunPast(float3 p, constant Frame& F, device const Scene& S, float highest) {
  uint k = directionCell(p, F.sunRay.xy, F);
  for (uint i = S.sunStart[k]; i < S.sunStart[k + 1]; i++) { uint id = S.sunList[i]; if (S.slots[id].low.z < highest && shades(id, S, p, F.sunRay.xyz)) return false; }
  return true; }
bool sunReaches(float3 p, constant Frame& F, device const Scene& S) { return F.sunRay.w == 0 || sunPast(p, F, S, 1e9); }
Found alongMirror(float3 p, float limit, constant Frame& F, device const Scene& S) {
  Found best = {limit, 0, 0, 0, 0}; float3 d = float3(-1, -1, RISE); uint k = directionCell(p, d.xy / RISE, F);
  for (uint i = S.mirrorStart[k]; i < S.mirrorStart[k + 1]; i++) { uint id = S.mirrorList[i]; if (S.slots[id].high.z > p.z && crossesBox(S.slots[id], p, d, best.t)) trySlot(id, S, p, d, 0, best); }
  return best; }
Ray describe(Found f, device const Scene& S) {
  if (f.brick == 0) return {0, 0, -1e9, 0};
  device const Brick& b = S.bricks[f.brick]; device const Model& m = S.models[uint(S.slots[f.slot].high.w)];
  uint own = m.base.y, word = f.cell.z * 2 + (f.cell.y >> 2), bit = 1u << uint((f.cell.y & 3) * 8 + f.cell.x), rank = 0;
  if (!(b.flags & 1)) { for (uint i = 0; i < word; i++) rank += popcount(b.open[i]); rank += popcount(b.open[word] & (bit - 1)); }
  uint2 a = !(b.open[word] & bit) ? S.attrs[own] : (b.flags & 2) ? S.attrs[b.base + rank] : m.base.w ? S.attrs[own + S.indices[m.base.z + b.base + rank]] : S.attrs[own + b.base + rank];
  return {a.x, a.y | (a.y == 0 ? FACE_NORMAL : 0), -f.t, f.slot << 3 | f.face}; }

// ---- Ground: a height field met along the view ray ----
// A side met below z = 0 is rock. face 1 is the +x side, 2 the +y side; 0 is a top, or a miss when s is -1e9.
struct GroundHit { float s; uint face; };
// Rock lies in bands. The band is the first seam at or above the hit, in world units. Anything below -16 uses the -16 pigment.
static inline uint cliffColour(float worldZ, uint face) {
  if (worldZ > -1.0 / TEXELS) return (7u << 24) | 0x6C7F50u; // one texel of sod where the wall meets z = 0
  int band = 0; if (worldZ > -16) { float seams[11] = {-16, -14, -12, -10, -9, -7.5, -6, -4.5, -3, -1.5, 0};
    for (int i = 1; i < 11; i++) { if (seams[i] >= worldZ) { band = i; break; } } }
  uint x = 0x6F6F72u, y = 0x595F69u;
  if (band == 0) x = y = 0x4B6765u;
  else if (band == 2 || band == 6 || band == 10) { x = 0x595F69u; y = 0x49505Cu; }
  else if (band == 3 || band == 8) { x = 0x8B8D71u; y = 0x8B7C63u; }
  return (1u << 24) | (face == 1 ? x : y); } // stone
static inline GroundHit groundAlong(float2 g, device const Scene& S) {
  float cell = 1 / S.land.z, s = S.land.w / RISE, stop = s - 20 * TEXELS; bool above = true; int2 n = int2(S.landSize.xy); if (n.x == 0) return {-1e9, 0};
  float2 q = (g + s - S.land.xy) * S.land.z; int2 c = int2(floor(q));
  // Most of the sky passes the land by. One look at the whole ray settles that; the walk below would take every cell to find the same nothing. One cell to spare for rounding.
  float2 far = q - 20 * TEXELS * S.land.z, wide = float2(n); float aside = q.x - q.y; if (any(q < -1) || any(far > wide + 1) || aside > wide.x + 1 || aside < -wide.y - 1) return {-1e9, 0};
  for (int i = 0; i < 200 && s > stop; i++) {
    if (all(c >= 0) && all(c < n)) { float2 h = S.ground[c.y * n.x + c.x]; float top = max(h.x, h.y), low = s - min(q.x - float(c.x), q.y - float(c.y)) * cell; // s where the ray leaves this cell
      if (low * RISE <= top + 0.04) {
        float entry = s * RISE; bool fromSide = !(above || i == 0);
        bool skinned = S.landSize.z && (S.skin[c.y * n.x + c.x].x >> 24);
        if (fromSide) { // the land's outer edge: a city's own voxels draw that cliff, a land made by hand hangs in the air
          if (!skinned) return {-1e9, 0}; float2 rest = q - float2(c); uint face = c.x == n.x - 1 && (c.y != n.y - 1 || rest.x >= rest.y) ? 1u : 2u; float along = face == 1 ? q.y : q.x; int k = int(floor(along / 3)); uint r = uint(k) * 0x9E3779B1u; r ^= r >> 15; r *= 0x85EBCA77u; r ^= r >> 13;
          float edge = min(along, float(face == 1 ? n.y : n.x) - along) * cell, deep = TEXELS * (1.1 + 1.3 * float(r & 255) / 255 + min(2.2, edge / (5 * TEXELS)));
          return entry < min(h.x, 0.0) - deep ? GroundHit{-1e9, 0} : entry < h.x - 0.04 ? GroundHit{s, face} : GroundHit{min(s, top / RISE), 0}; }
        if (entry < h.x - 0.04 && (entry < 0 || skinned)) { float2 rest = q - float2(c); return {s, rest.x >= rest.y ? 1u : 2u}; }
        return {min(s, top / RISE), 0}; }
      above = true;
    } else above = false;
    float2 rest = q - float2(c); float run = min(rest.x, rest.y) + 1e-4; q -= run; s -= run * cell; c = int2(floor(q)); }
  return {-1e9, 0}; }

// Water mirrors rock as one tone: its courses, repeated in the water, would rule it with lines.
constant uint MIRRORED_ROCK = (1u << 24) | 0x5E646Bu;
// The canyon is ground, not a model, so a mirrored ray has to be stopped by it here. Otherwise the water shows what lies behind the cliff.
Ray rockAlongMirror(float3 p, float limit, device const Scene& S) {
  int2 n = int2(S.landSize.xy); if (n.x == 0) return {0, 0, 0, 0};
  float cell = 1 / S.land.z, t = 0; limit = min(limit, (S.land.w - p.z) / RISE); float2 q = (p.xy - S.land.xy) * S.land.z; int2 c = int2(floor(q));
  for (int i = 0; i < 120; i++) { float2 rest = q - float2(c); bool alongX = rest.x <= rest.y; float run = (alongX ? rest.x : rest.y) + 1e-4;
    q -= run; t += run * cell; c = int2(floor(q)); if (t >= limit || any(c < 0) || any(c >= n)) break;
    float2 h = S.ground[c.y * n.x + c.x]; float z = p.z + t * RISE; uint face = alongX ? 1 : 2;
    if (z < h.x - 0.04) return {MIRRORED_ROCK, FACE_NORMAL, -t, face};
    if (z < h.y - 0.04) return {0, 0, -t, face}; } // the side of higher water
  return {0, 0, 0, 0}; }

static inline bool binOf(float2 p, constant Frame& F, thread uint& k) { int2 c = int2(floor((p - F.bins.xy) * F.bins.z)); if (any(c < 0) || c.x >= int(F.size.z) || c.y >= int(F.size.w)) return false; k = c.y * F.size.z + c.x; return true; }
static inline Ray look(float2 pp, constant Frame& F, device const Scene& S) {
  float3 o = float3(groundOf(pp), 0); GroundHit g = groundAlong(o.xy, S); Found best = {-g.s, 0, 0, 0, 0}; uint k;
  if (binOf(pp, F, k)) for (uint i = S.viewStart[k]; i < S.viewStart[k + 1]; i++) { if (-S.viewNear[i] > best.t + SAME) break; lookAt(S.viewList[i], S, o, best); }
  if (best.brick) return describe(best, S);
  if (g.face != 0) return {cliffColour(g.s * RISE / TEXELS, g.face), 0, g.s, g.face};
  uint water = 0; if (g.s > -1e8) { int2 c = clamp(int2((o.xy + g.s - S.land.xy) * S.land.z), 0, int2(S.landSize.xy) - 1); float2 h = S.ground[c.y * int(S.landSize.x) + c.x]; if (h.y >= h.x) water = WATER; }
  return {0, 0, g.s, water}; }

// Which side a face shows the viewer, in world axes.
static inline float3 faceNormal(uint face, float2 r) { if (face == 3) return float3(0, 0, 1);
  float3 l = turnBack(float3(1, 1, 0), r), n = face == 1 ? float3(sign(l.x), 0, 0) : float3(0, sign(l.y), 0); return float3(r.x * n.x - r.y * n.y, r.y * n.x + r.x * n.y, 0); }
// 0 dark, 1 lit, 2 ask the world from p, which has left the surface along its normal.
static inline uint towardSun(Ray h, uint2 P, constant Frame& F, device const Scene& S, thread float3& p) {
  if (F.sunRay.w == 0 || h.s < -1e8) return 1;
  float3 at = float3(groundOf(projectedOf(P, F)), 0) + h.s * float3(1, 1, RISE);
  if (!isVoxel(h)) { p = at + float3(0, 0, F.sunRay.w > 1 ? 0.25 : 2); return 2; }
  device const Slot& I = S.slots[slotOf(h)]; float3 n = faceNormal(h.info & 7, I.rot.xy); if (dot(n, F.sunRay.xyz) <= 0) return 0;
  p = at + n * max(1.5, 0.6 * I.pivot.w * S.models[uint(I.high.w)].origin.w); return 2; }

// ---- Kernels ----
struct Pass { uint block; uint spare0, spare1, spare2; };  // samples that share one ray along each side: 4 for a coarse first look
kernel void traceView(constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device Ray* rays [[buffer(2)]], device const uint2* tiles [[buffer(3)]], constant Pass& W [[buffer(4)]],
                      uint3 g [[threadgroup_position_in_grid]], uint3 l [[thread_position_in_threadgroup]]) {
  uint n = W.block; if (l.x * n >= 16 || l.y * n >= 16) return;
  uint2 P = tiles[g.x] * 16 + l.xy * n; Ray h = look(projectedOf(P + n / 2, F), F, S);
  for (uint y = 0; y < n; y++) for (uint x = 0; x < n; x++) rays[rayAt(P + uint2(x, y), F)] = h; }
kernel void traceSun(constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device Ray* rays [[buffer(2)]], device const uint2* tiles [[buffer(3)]], constant Pass& W [[buffer(4)]],
                     uint3 g [[threadgroup_position_in_grid]], uint3 l [[thread_position_in_threadgroup]]) {
  uint n = W.block; if (l.x * n >= 16 || l.y * n >= 16) return;
  uint2 P = tiles[g.x] * 16 + l.xy * n; Ray h = rays[rayAt(P, F)]; float3 p; uint v = towardSun(h, P + n / 2, F, S, p);
  // With shadows on buildings off, street level does not shade the canyon either: that is how the app looks today.
  if (v == 2) v = sunPast(p, F, S, F.look.x == 0 && !isVoxel(h) && p.z < -TEXELS ? -18 : 1e9);
  for (uint y = 0; y < n; y++) for (uint x = 0; x < n; x++) { uint k = rayAt(P + uint2(x, y), F); rays[k].info = (rays[k].info & ~LIT) | (v ? LIT : 0); } }
// Movers against the kept surface. Static bricks are walked again only for a mover's own sun ray.
kernel void traceMovers(constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* rays [[buffer(2)]], device const uint2* tiles [[buffer(3)]],
                        device Ray* layer [[buffer(5)]], device const uint* start [[buffer(6)]], device const uint* list [[buffer(7)]], uint3 g [[threadgroup_position_in_grid]], uint3 l [[thread_position_in_threadgroup]]) {
  uint2 P = tiles[g.x] * 16 + l.xy; uint a = start[g.x], b = start[g.x + 1]; Ray h = rays[rayAt(P, F)]; uint v = h.info & LIT ? 1 : 0; h.info &= ~LIT;
  Found best = {-h.s, 0, 0, 0, 0}; float3 o = float3(groundOf(projectedOf(P, F)), 0), p;
  for (uint i = a; i < b; i++) lookAt(list[i], S, o, best);
  bool moved = best.brick != 0; if (moved) h = describe(best, S);
  if (moved || v) { v = towardSun(h, P, F, S, p);
    if (v == 2) { v = 1; for (uint i = a; i < b && v; i++) v = !shades(list[i], S, p, F.sunRay.xyz); if (v && moved) v = sunPast(p, F, S, 1e9); } }
  h.info |= v ? LIT : 0; layer[g.x * 256 + l.y * 16 + l.x] = h; }
// Zoom: the old surface stands in for the new view. Depth along the ray does not depend on zoom, so this is exact where a sample falls.
kernel void reproject(constant Frame& F [[buffer(0)]], constant Frame& O [[buffer(1)]], device const Ray* old [[buffer(2)]], device Ray* rays [[buffer(3)]], constant int4& view [[buffer(4)]], constant int4& before [[buffer(5)]], uint2 g [[thread_position_in_grid]]) {
  uint2 P = uint2(view.xy) + g; float2 q = ((float2(P) + 0.5) * F.cam.z + F.cam.xy - O.cam.xy) / O.cam.z; bool in = all(q >= float2(before.xy)) && all(q < float2(before.xy + before.zw));
  Ray h = {0, 0, -1e9, LIT}; if (in) h = old[rayAt(uint2(q), O)]; rays[rayAt(P, F)] = h; }
// Nothing may look like sky until the resident bricks agree. Real sky is cheap to confirm: its bins are nearly empty.
// Every sample passes through here, so this also notes which tiles hold water, as fxMirror does for traced ones. Otherwise the water pass would search the whole view while a zoom lasts.
kernel void confirmSky(constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device Ray* rays [[buffer(2)]], device const uint2* tiles [[buffer(3)]], device uint* kinds [[buffer(5)]], threadgroup atomic_uint& count [[threadgroup(0)]],
                       uint3 g [[threadgroup_position_in_grid]], uint3 l [[thread_position_in_threadgroup]], uint n [[thread_index_in_threadgroup]]) {
  uint2 T = tiles[g.x], P = T * 16 + l.xy; uint k = rayAt(P, F); uint info = rays[k].info;
  if (rays[k].b == 0 && rays[k].s <= -1e8) { Ray h = look(projectedOf(P, F), F, S);
    if (h.b != 0 || h.s >= -1e8) { float3 p; uint v = towardSun(h, P, F, S, p); if (v == 2) v = sunPast(p, F, S, 1e9); h.info |= v ? LIT : 0; rays[k] = h; info = h.info; } }
  if (n == 0) atomic_store_explicit(&count, 0, memory_order_relaxed); threadgroup_barrier(mem_flags::mem_threadgroup);
  if (info & WATER) atomic_fetch_add_explicit(&count, 1, memory_order_relaxed); threadgroup_barrier(mem_flags::mem_threadgroup);
  if (n == 0) { uint c = atomic_load_explicit(&count, memory_order_relaxed); uint2 t = T % (F.size.xy >> 4); kinds[t.y * uint(F.origin.w) + t.x] = c == 0 ? 0 : c == 256 ? 2 : 1; } }
