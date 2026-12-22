#include "Layout.h"
// Finding surfaces: view rays, sun rays, movers, zoom. Every kernel works on listed 16x16 tiles, one threadgroup per tile.

// ---- Walking bricks ----
static inline bool walkBrick(device const Brick& b, float3 o, float3 d, float3 inv, float t0, float t1, int3 stepv, thread int3& cell, thread float& hit, thread uint& face) {
  int3 c = clamp(int3(floor(o + d * t0)), 0, 7);
  float3 next = (select(float3(c), float3(c + 1), stepv > 0) - o) * inv, delta = abs(inv); float t = t0;
  for (int i = 0; i < 24; i++) {
    if ((b.occupied[c.z * 2 + (c.y >> 2)] >> uint((c.y & 3) * 8 + c.x)) & 1) { cell = c; hit = t; return true; }
    if (next.x < next.y && next.x < next.z) { t = next.x; next.x += delta.x; c.x += stepv.x; face = 1; if (uint(c.x) > 7) return false; }
    else if (next.y < next.z) { t = next.y; next.y += delta.y; c.y += stepv.y; face = 2; if (uint(c.y) > 7) return false; }
    else { t = next.z; next.z += delta.z; c.z += stepv.z; face = 3; if (uint(c.z) > 7) return false; }
    if (t > t1) return false; }
  return false; }

// o and d in voxels of the model: the first solid voxel with t in (tmin, tmax).
static inline bool walkModel(device const Model& m, device const Scene& S, float3 o, float3 d, float tmin, float tmax, thread Found& f) {
  int3 n = int3(m.dims.xyz); if (n.x == 0) return false;
  d = select(d, float3(1e-7), abs(d) < 1e-7); float3 inv = 1 / d, a = -o * inv, b = (float3(n) * 8 - o) * inv, lo = min(a, b), hi = max(a, b);
  float t0 = max(max(lo.x, lo.y), max(lo.z, tmin)), t1 = min(min(hi.x, hi.y), min(hi.z, tmax)); if (t0 >= t1) return false;
  uint face = lo.x >= lo.y && lo.x >= lo.z ? 1 : lo.y >= lo.z ? 2 : 3;
  int3 stepv = select(int3(-1), int3(1), d > 0), c = clamp(int3(floor((o + d * t0) / 8)), 0, n - 1);
  float3 next = (select(float3(c), float3(c + 1), stepv > 0) * 8 - o) * inv, delta = abs(inv) * 8; float t = t0;
  for (int i = 0; i < 512; i++) {
    uint id = S.grid[m.dims.w + uint((c.z * n.y + c.y) * n.x + c.x)]; float exit = min(next.x, min(next.y, next.z));
    if (id != 0) { if (id > 1) id += m.base.x - 2; int3 cell; float hit;
      if (walkBrick(S.bricks[id], o - float3(c * 8), d, inv, t, min(exit, t1), stepv, cell, hit, face)) { f.t = hit; f.brick = id; f.face = face; f.cell = cell; return true; } }
    if (exit >= t1) return false;
    if (next.x < next.y && next.x < next.z) { t = next.x; next.x += delta.x; c.x += stepv.x; face = 1; if (uint(c.x) >= uint(n.x)) return false; }
    else if (next.y < next.z) { t = next.y; next.y += delta.y; c.y += stepv.y; face = 2; if (uint(c.y) >= uint(n.y)) return false; }
    else { t = next.z; next.z += delta.z; c.z += stepv.z; face = 3; if (uint(c.z) >= uint(n.z)) return false; } }
  return false; }

// ---- Instances ----
static inline float3 turnBack(float3 v, float2 r) { return float3(r.x * v.x + r.y * v.y, r.x * v.y - r.y * v.x, v.z); }
// rot.zw is the slope of a tilted deck. Height changes linearly across the ground, so a ray stays straight in the model.
static inline float3 toModel(float3 v, float4 r) { return turnBack(float3(v.xy, v.z - dot(r.zw, v.xy)), r.xy); }
static inline bool trySlot(uint id, device const Scene& S, float3 o, float3 d, float tmin, thread Found& best) {
  device const Slot& I = S.slots[id]; device const Model& m = S.models[uint(I.high.w)]; float voxel = I.pivot.w * m.origin.w;
  if (!walkModel(m, S, toModel(o - I.pivot.xyz, I.rot) / voxel - m.origin.xyz, toModel(d, I.rot) / voxel, tmin, best.t, best)) return false;
  best.slot = id; return true; }
// View rays: a voxel level with the ground covers it, and where two instances share a surface the later one wins, whatever order the lists hold them in.
constant float SAME = 0.02;
static inline void lookAt(uint id, device const Scene& S, float3 o, thread Found& best) { Found f = best; f.t = best.t + SAME;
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
Found alongMirror(float3 p, constant Frame& F, device const Scene& S) {
  Found best = {1e9, 0, 0, 0, 0}; float3 d = float3(-1, -1, RISE); uint k = directionCell(p, d.xy / RISE, F);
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
// Land entered from its open side, below the surface, is a cut cliff. Its own voxels draw that, so there is no ground there.
static inline float groundAlong(float2 g, device const Scene& S) {
  float cell = 1 / S.land.z, s = S.land.w / RISE, stop = s - 20 * TEXELS; bool above = true; int2 n = int2(S.landSize.xy); if (n.x == 0) return -1e9;
  float2 q = (g + s - S.land.xy) * S.land.z; int2 c = int2(floor(q));
  for (int i = 0; i < 200 && s > stop; i++) {
    if (all(c >= 0) && all(c < n)) { float2 h = S.ground[c.y * n.x + c.x]; float top = max(h.x, h.y), low = s - min(q.x - float(c.x), q.y - float(c.y)) * cell; // s where the ray leaves this cell
      if (low * RISE <= top + 0.04) return above || i == 0 ? min(s, top / RISE) : -1e9;
      above = true;
    } else above = false;
    float2 rest = q - float2(c); float run = min(rest.x, rest.y) + 1e-4; q -= run; s -= run * cell; c = int2(floor(q)); }
  return -1e9; }

static inline bool binOf(float2 p, constant Frame& F, thread uint& k) { int2 c = int2(floor((p - F.bins.xy) * F.bins.z)); if (any(c < 0) || c.x >= int(F.size.z) || c.y >= int(F.size.w)) return false; k = c.y * F.size.z + c.x; return true; }
static inline Ray look(float2 pp, constant Frame& F, device const Scene& S) {
  float3 o = float3(groundOf(pp), 0); float g = groundAlong(o.xy, S); Found best = {-g, 0, 0, 0, 0}; uint k;
  if (binOf(pp, F, k)) for (uint i = S.viewStart[k]; i < S.viewStart[k + 1]; i++) { if (-S.viewNear[i] > best.t + SAME) break; lookAt(S.viewList[i], S, o, best); }
  if (best.brick) return describe(best, S);
  uint water = 0; if (g > -1e8) { int2 c = clamp(int2((o.xy + g - S.land.xy) * S.land.z), 0, int2(S.landSize.xy) - 1); float2 h = S.ground[c.y * int(S.landSize.x) + c.x]; if (h.y >= h.x) water = WATER; }
  return {0, 0, g, water}; }

// Which side a face shows the viewer, in world axes.
static inline float3 faceNormal(uint face, float2 r) { if (face == 3) return float3(0, 0, 1);
  float3 l = turnBack(float3(1, 1, 0), r), n = face == 1 ? float3(sign(l.x), 0, 0) : float3(0, sign(l.y), 0); return float3(r.x * n.x - r.y * n.y, r.y * n.x + r.x * n.y, 0); }
// 0 dark, 1 lit, 2 ask the world from p, which has left the surface along its normal.
static inline uint towardSun(Ray h, uint2 P, constant Frame& F, device const Scene& S, thread float3& p) {
  if (F.sunRay.w == 0 || h.s < -1e8) return 1;
  float3 at = float3(groundOf(projectedOf(P, F)), 0) + h.s * float3(1, 1, RISE);
  if (!isVoxel(h)) { p = at + float3(0, 0, 2); return 2; }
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
kernel void confirmSky(constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device Ray* rays [[buffer(2)]], device const uint2* tiles [[buffer(3)]], uint3 g [[threadgroup_position_in_grid]], uint3 l [[thread_position_in_threadgroup]]) {
  uint2 P = tiles[g.x] * 16 + l.xy; uint k = rayAt(P, F); if (rays[k].b != 0 || rays[k].s > -1e8) return;
  Ray h = look(projectedOf(P, F), F, S); if (h.b == 0 && h.s < -1e8) return;
  float3 p; uint v = towardSun(h, P, F, S, p); if (v == 2) v = sunPast(p, F, S, 1e9); h.info |= v ? LIT : 0; rays[k] = h; }
