#include "Layout.h"
// What a fight throws about and what it leaves behind. Gore.swift says what starts; goreLand works out once where each bit lands, and from then on its place is a formula of the clock.
// Stains are no objects: they are painted on whatever surface the kept rays show at their place, so they can neither float nor shine through a wall. Each is painted once, into a
// layer that lies under the view like the kept rays do. A frame only lights that layer, so blood costs what is seen of it and not what was shed.
struct GoreThrow { float4 at, along, normal, looks; uint4 ring, what; float4 mark; }; // see Gore.swift
struct GoreBit { float4 from, speed, hop, rest, last; uint4 look; };                  // birth | first flight, its seconds | second flight, its seconds | where it touches, size | where it stays, life | colour, kind, seed, gravity or last size
struct GoreMark { float4 at, normal, along, more; uint4 look; };                      // birth | radius | stretch | seconds to grow, rain so far, how flat it struck | colour, kind, seed
struct GoreView { float4 time, target; uint4 ring; float4 air, span; };               // now, rain so far, what the end of the fight leaves, night | pixels, pixel, cell | first slot, slots, oldest, count | snow, wind, wet | painted until, where kept times and rain start, which stains
static_assert(sizeof(GoreThrow) == 112 && sizeof(GoreBit) == 96 && sizeof(GoreMark) == 80 && sizeof(GoreView) == 80, "Gore.swift counts on these");
enum : uint { DROP, CHIP, SPARK, PUFF, FIRE, TRACER, MUZZLE, LAY };
enum : uint { NONE, SPOT, SPATTER, POOL, SMEAR, SCORCH, POCK };
constant uint BORROWS = 1u << 16, FLAT = 1u << 17;
constant float AIRTIME = 1.8;

static inline float goreRand(thread uint& s) { s += 0x9E3779B9; return crowdHash(s); }
static inline float3 goreBall(thread uint& s) { float z = goreRand(s) * 2 - 1, a = goreRand(s) * 2 * M_PI_F, r = sqrt(1 - z * z); return float3(r * cos(a), r * sin(a), z) * pow(goreRand(s), 0.4); }
static inline float3 goreMix(uint a, uint b, float t) { return mix(rgbOf(a), rgbOf(b), t); }
static inline uint gorePack(float3 c) { uint3 u = uint3(clamp(c, 0.0, 255.0)); return u.x << 16 | u.y << 8 | u.z; }

struct GoreHit { float t; float3 at, n; uint colour; bool found, wet, edge; };
// Along the arc in short chords, each against the bricks near both of its ends and the ground below.
static GoreHit goreFlight(float3 o, float3 v, float g, float limit, constant Frame& F, device const Scene& S) {
  GoreHit h = {limit, 0, float3(0, 0, 1), 0x7A7468, false, false, false}; const int steps = 18; float dt = limit / steps; float3 a = o;
  for (int i = 0; i < steps; i++) { float t = float(i + 1) * dt; float3 b = o + v * t; b.z -= 0.5 * g * t * t; float3 d = b - a; d = select(d, float3(1e-4), abs(d) < 1e-4);
    Found best = {1, 0, 0, 0, 0}; uint k[2] = {~0u, ~0u}; binOf(projectWorld(a), F, k[0]); binOf(projectWorld(b), F, k[1]);
    for (int e = 0; e < 2; e++) { if (k[e] == ~0u || (e == 1 && k[1] == k[0])) continue;
      for (uint j = S.viewStart[k[e]]; j < S.viewStart[k[e] + 1]; j++) { uint id = S.viewList[j]; if (crossesBox(S.slots[id], a, d, best.t)) trySlot(id, S, a, d, 0, best); } }
    int2 c = int2(floor((b.xy - S.land.xy) * S.land.z)); bool ground = false; float f = 1;
    if (all(c >= 0) && all(c < int2(S.landSize.xy))) { float2 l = S.ground[c.y * int(S.landSize.x) + c.x]; float top = max(l.x, l.y);
      if (b.z < top) { f = saturate((a.z - top) / max(1e-3, a.z - b.z)); if (!best.brick || f < best.t) { ground = true; h.at = float3((a + d * f).xy, top); h.wet = l.y >= l.x; h.edge = a.z < top - 1.5; h.colour = S.paint[c.y * int(S.landSize.x) + c.x] & 0xFFFFFF; } } }
    if (ground || best.brick) { h.found = true; h.t = (float(i) + (ground ? f : best.t)) * dt; if (ground) return h;
      h.at = a + d * best.t; h.colour = describe(best, S).a & 0xFFFFFF; float2 r = S.slots[best.slot].rot.xy;
      if (best.face == 3) h.n = float3(0, 0, -sign(d.z)); else { float3 l = turnBack(d, r), n = best.face == 1 ? float3(-sign(l.x), 0, 0) : float3(0, -sign(l.y), 0); h.n = float3(r.x * n.x - r.y * n.y, r.y * n.x + r.x * n.y, 0); }
      return h; }
    a = b; }
  h.at = a; return h; }

// How full a patch of ground is, as the moment it has room again: six stains at once, then one every five seconds. What falls on a soaked patch changes nothing anyone can see.
constant uint PATCHES = 4096; // the word behind them counts the stains laid
static inline bool goreRoom(device atomic_uint* patches, float3 at, float birth) { int3 c = int3(floor(at / 22)); device atomic_uint& p = patches[uint(c.x * 73856093 ^ c.y * 19349663 ^ c.z * 83492791) % PATCHES]; uint now = uint(max(0.0, birth) * 1000), full = max(now, atomic_load_explicit(&p, memory_order_relaxed));
  if (full > now + 24000) return false; atomic_fetch_max_explicit(&p, full + 12000, memory_order_relaxed); return true; }

// Only what really lies there takes a place in the ring, so 8000 are enough for a long siege.
static inline void goreKeep(device GoreMark* marks, device atomic_uint* patches, GoreMark m) { marks[atomic_fetch_add_explicit(&patches[PATCHES], 1, memory_order_relaxed) % 8000] = m; }

kernel void goreLand(constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device GoreBit* bits [[buffer(2)]], device GoreMark* marks [[buffer(3)]], device const GoreThrow* list [[buffer(4)]], constant GoreView& V [[buffer(5)]], device atomic_uint* patches [[buffer(6)]], uint2 g [[thread_position_in_grid]]) {
  GoreThrow T = list[g.y]; uint i = g.x; if (i >= max(T.ring.y, T.ring.w)) return;
  uint kind = T.what.x & 255, mark = (T.what.x >> 8) & 255, seed = T.what.w + i * 0x85EBCA6B; float r0 = goreRand(seed), r1 = goreRand(seed), birth = T.at.w; bool first = i == 0;
  float3 at = T.at.xyz; uint colour = gorePack(goreMix(T.what.y, T.what.z, r0));
  if (T.what.x & BORROWS) { GoreHit from = goreFlight(at + T.normal.xyz * 4, -T.normal.xyz * 40, 0, 1, F, S); if (from.found && !from.wet) colour = gorePack(rgbOf(from.colour) * (0.7 + 0.45 * r0)); }
  GoreMark m = {}; m.look = uint4(colour, mark, seed, 0); m.more = float4(T.mark.w, V.time.y, 1, 0); float radius = mix(T.mark.x, T.mark.y, r1);
  if (kind == LAY) { GoreHit h = goreFlight(at, T.along.xyz * 50, 0, 1, F, S); if (h.found && !h.wet && !h.edge && (mark == SCORCH || goreRoom(patches, h.at, birth))) { float3 way = mark == SMEAR ? T.normal.xyz : float3(cos(r0 * 6.28), sin(r0 * 6.28), 0); way -= h.n * dot(way, h.n);
      m.at = float4(h.at, birth); m.normal = float4(h.n, radius); m.along = float4(length(way) > 1e-3 ? normalize(way) : float3(0, 0, 1), T.mark.z); goreKeep(marks, patches, m); } return; }
  uint slot = kind == DROP ? (T.ring.x + i) % 6000 : kind <= SPARK ? 6000 + (T.ring.x + i) % 6000 : 12000 + (T.ring.x + i) % 4000;
  // The bit whose stain is the largest flies down the middle of the spray.
  float3 dir = T.along.xyz + goreBall(seed) * T.normal.w * (first && mark == SPATTER ? 0.35 : 1); if (T.what.x & FLAT) { float a = (float(i) + r0) / float(max(T.ring.y, 1u)) * 2 * M_PI_F; dir = float3(cos(a), sin(a), 0.05); }
  float3 v = length(dir) > 1e-4 ? normalize(dir) * T.along.w * (T.what.x & FLAT ? 0.85 + 0.15 * r1 : first ? 0.8 : 0.35 + 0.65 * r1) : 0; if (kind == TRACER) v = normalize(T.along.xyz) * T.along.w;
  float size = mix(T.looks.x, T.looks.y, r1); GoreBit b; b.look = uint4(colour, kind, seed, as_type<uint>(T.looks.w)); b.from = float4(at, birth); b.speed = float4(v, 1e9); b.hop = 0; b.rest = float4(at, size); b.last = float4(at, T.looks.z);
  if (kind >= PUFF) { if (kind <= FIRE) { b.hop = float4(T.mark.y, T.mark.x, 0, 0); b.last.w *= 0.75 + 0.5 * r0; } if (kind == MUZZLE) b.speed.xyz = T.along.xyz; if (i < T.ring.y) bits[slot] = b; return; }
  GoreHit h = goreFlight(at, v, T.looks.w, AIRTIME, F, S); b.speed.w = h.t; b.rest.xyz = b.last.xyz = h.at; float3 stain = h.at, n = h.n, struck = v - float3(0, 0, T.looks.w * h.t); bool lies = h.found && !h.wet && !h.edge;
  if (kind == DROP) b.last.w = h.t;
  else if (!h.found || h.wet) b.last.w = min(b.last.w, h.t);
  else { float3 out = struck - n * dot(struck, n); out = out * 0.55 - n * dot(struck, n) * (0.28 + 0.2 * r0); b.hop.xyz = out; GoreHit h2 = goreFlight(h.at + n * 0.6, out, T.looks.w, 1.4, F, S); b.hop.w = h2.t; b.last.xyz = h2.at; if (!h2.found || h2.wet) b.last.w = min(b.last.w, h.t + h2.t);
    lies = h2.found && !h2.wet && !h2.edge; stain = h2.at; n = h2.n; birth += h2.t; struck = out; }
  if (i < T.ring.y) bits[slot] = b;
  if (i < T.ring.w) { if (lies && goreRoom(patches, stain, birth)) { float3 way = struck - n * dot(struck, n); float share = length(way) / max(1.0, length(struck)); m.at = float4(stain, birth + h.t); m.normal = float4(n, radius * (first || mark != SPATTER ? 1 : 0.6)); m.along = float4(length(way) > 1e-2 ? normalize(way) : n.z > 0.5 ? float3(1, 0, 0) : float3(0, 0, -1), T.mark.z * share); m.more.z = share; goreKeep(marks, patches, m); } } }

static inline float3 gorePlace(GoreBit b, float a, constant GoreView& V) { uint kind = b.look.y; float g = as_type<float>(b.look.w);
  if (kind == PUFF || kind == FIRE) { float k = b.hop.x; float3 p = b.from.xyz + b.speed.xyz * ((1 - exp(-k * a)) / k); p.z += b.hop.y * a; p.xy += V.air.yz * (a * a / (a + 1.5) * 12); return p; }
  if (kind == TRACER) return b.from.xyz + b.speed.xyz * a; if (kind == MUZZLE) return b.from.xyz;
  if (a < b.speed.w) return b.from.xyz + b.speed.xyz * a - float3(0, 0, 0.5 * g * a * a); a -= b.speed.w;
  if (a < b.hop.w) return b.rest.xyz + b.hop.xyz * a - float3(0, 0, 0.5 * g * a * a); return b.last.xyz; }

struct GoreV { float4 at [[position]]; float2 head [[flat]], tail [[flat]]; float r [[flat]], s [[flat]], age [[flat]]; float3 colour [[flat]]; uint kind [[flat]], seed [[flat]]; };
vertex GoreV goreCorner(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const GoreBit* bits [[buffer(3)]], constant GoreView& V [[buffer(4)]], constant SkyTable& sky [[buffer(13)]]) {
  GoreV o = {}; o.at = float4(-2, -2, 0, 1); GoreBit b = bits[V.ring.x + (V.ring.z + i) % V.ring.y]; float a = V.time.x - b.from.w, life = b.last.w; if (a < 0 || a >= life || b.rest.w <= 0) return o;
  uint kind = b.look.y; if (kind <= SPARK && crowdHash(b.look.z + 77) < ramp(2, 4, V.target.z * TEXELS / 5.5)) return o; // thinned out with distance, before all of them are left away
  float cell = V.target.w, u = a / life, size = b.rest.w, unit = 5.5 / TEXELS; float3 p = gorePlace(b, a, V), q = p; if (kind < PUFF || kind == TRACER) q = gorePlace(b, max(0.0, a - (kind == TRACER ? 0.05 : kind == SPARK ? 0.045 : 0.028)), V);
  if (kind == PUFF || kind == FIRE) size = mix(size, as_type<float>(b.look.w), 1 - (1 - u) * (1 - u)) * 2 * (1 + 1.2 * ramp(0.42, 0.62, V.target.z));
  float2 h = projectWorld(p), t = projectWorld(q), pad; float r = max(size * 0.5 * unit, 0.5 * cell); if (r < cell) { h = (floor(h / cell) + 0.5) * cell; t = (floor(t / cell) + 0.5) * cell; r = 0.55 * cell; }
  o.s = p.z / RISE; o.r = r; o.age = u; o.kind = kind; o.seed = b.look.z; o.head = h; o.tail = t; pad = r + cell;
  if (kind == MUZZLE) { float2 way = projectWorld(p + b.speed.xyz * 10) - projectWorld(p); o.tail = length(way) > 1e-3 ? normalize(way) : 0; pad = r * 5 + cell; t = h; }
  float2 q0 = crowdPixel(min(h, t) - pad, F), q1 = crowdPixel(max(h, t) + pad, F); if (any(q1 < 0) || any(q0 > V.target.xy)) return o;
  float3 rgb = rgbOf(b.look.x); if (kind == SPARK) rgb = mix(rgb, float3(255, 90, 24), u); else if (kind != TRACER && kind != MUZZLE && kind != FIRE) { Surface m = {rgb, 0, normalize(float3(0.4, 0.2, 0.9)), 0, 0, 0, false}; rgb = haze(shade(m, sky, 0, 1, int2(0), p, S.lamps, crowdLamps(h, F, S), 0.8, false), p.z, int2(0), sky); }
  o.colour = rgb; o.at = crowdClip(mix(floor(q0), ceil(q1), float2(v & 1, v >> 1)), V.target.xy); return o; }

static inline float goreFar(float2 p, float2 a, float2 b) { float2 d = b - a; float t = saturate(dot(p - a, d) / max(1e-6, dot(d, d))); return length(p - a - d * t); }
fragment CrowdP goreSolid(GoreV in [[stage_in]], constant Frame& F [[buffer(0)]], constant GoreView& V [[buffer(4)]], device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]]) {
  float2 pp = (in.at.xy * float(F.origin.z) + float2(F.origin.xy)) * F.cam.z + F.cam.xy, c = (floor(pp / V.target.w) + 0.5) * V.target.w; if (goreFar(c, in.head, in.tail) > in.r) discard_fragment();
  if (seenAt(uint2(int2(in.at.xy) * F.origin.z + F.origin.xy), F, rays, layer, tiles).s > in.s + 2.5) discard_fragment();
  CrowdP o; float light = in.kind == SPARK || in.r < V.target.w * 1.2 ? 1 : c.y < in.head.y - 0.1 * V.target.w ? 1.16 : 0.82; o.colour = float4(min(in.colour * light, 255.0) / 255, 1); o.depth = crowdDepth(in.s + 1); return o; }
fragment CrowdP goreAir(GoreV in [[stage_in]], constant Frame& F [[buffer(0)]], constant GoreView& V [[buffer(4)]], device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]]) {
  float2 pp = (in.at.xy * float(F.origin.z) + float2(F.origin.xy)) * F.cam.z + F.cam.xy; float cell = V.target.w; int2 k = int2(floor(pp / cell)); float2 c = (float2(k) + 0.5) * cell, d = c - in.head; CrowdP o; float s = in.s; float4 out = 0;
  if (in.kind == TRACER) { if (goreFar(c, in.head, in.tail) > in.r) discard_fragment(); float t = 1 - saturate(length(d) / max(cell, length(in.tail - in.head))); out = float4(in.colour, 1) * (0.2 + 0.8 * t); }
  else if (in.kind == MUZZLE) { float along = dot(d, in.tail), aside = abs(d.x * in.tail.y - d.y * in.tail.x), r = in.r, reach = r * 4.5, far = length(d); bool cone = along > 0 && along < reach && aside < r * 0.75 * (1 - along / reach), wing = any(in.tail != 0) && abs(along) < r * 0.4 && aside < r * 1.7;
    if (far > r && !cone && !wing) discard_fragment(); bool core = far < r * 0.7 || (cone && aside < r * 0.35 && along < reach * 0.6); out = float4(core ? float3(255, 250, 226) : in.colour, 1) * (core ? 1 : 0.85); s += r * TEXELS / 5.5; }
  else { float2 q = d / in.r; float block = max(cell, 5.5 / TEXELS); uint h = in.seed + uint(int(floor(d.x / block)) * 374761393 + int(floor(d.y / block)) * 668265263); float n = crowdHash(h), wide = crowdHash(in.seed + uint(int(floor(q.x * 2.5 + 8)) * 73 + int(floor(q.y * 2.5 + 8)) * 179)), rr = dot(q, q);
    if (rr > 1 - 0.3 * n - 0.3 * wide) discard_fragment(); s += in.r * TEXELS / 5.5 * 0.6; float left = 1 - in.age;
    if (in.kind == FIRE) { float heat = left * 1.15 - rr * 0.35 + (wide - 0.5) * 0.35; float3 fire = heat > 0.72 ? float3(255, 244, 190) : heat > 0.5 ? float3(255, 186, 62) : heat > 0.3 ? float3(242, 108, 30) : heat > 0.14 ? float3(150, 44, 20) : float3(44, 38, 36); out = float4(fire, 1) * min(1.0, 0.35 + left * 2.2); }
    else { float a = min(0.85, left * 1.5) * (1 - 0.55 * rr) * (0.75 + 0.25 * wide); a = floor(a * 5 + float(bayer16(k)) / 16) / 5; if (a <= 0) discard_fragment(); out = float4(min(in.colour * (0.98 - 0.2 * q.y + 0.1 * (wide - 0.5)), 255.0), 1) * a; } }
  if (seenAt(uint2(int2(in.at.xy) * F.origin.z + F.origin.xy), F, rays, layer, tiles).s > s + 3) discard_fragment();
  o.colour = float4(out.rgb / 255, out.a); o.depth = crowdDepth(s + 2); return o; }

// The light of a shot or a blast on whatever surface is near it, for the frame or two it lasts.
struct GoreG { float4 at [[position]]; float3 from [[flat]], colour [[flat]]; float r [[flat]]; };
/// One light from the app: shots and blasts of a group and moment merged, the nearest to the middle of the picture first. See Gore.lights.
struct GoreL { float4 from; float4 colour; float r; };
vertex GoreG goreGlowCorner(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const GoreL* list [[buffer(3)]], constant GoreView& V [[buffer(4)]]) {
  GoreG o = {}; o.at = float4(-2, -2, 0, 1); GoreL l = list[i]; o.from = l.from.xyz; o.r = l.r; o.colour = l.colour.xyz * (0.4 + 0.6 * V.time.w); float2 c = projectWorld(o.from), pad = o.r * float2(5.5 * 1.43, 5.5 * 1.1) / TEXELS, q0 = crowdPixel(c - pad, F), q1 = crowdPixel(c + pad, F);
  if (any(q1 < 0) || any(q0 > V.target.xy)) return o; o.at = crowdClip(mix(q0, q1, float2(v & 1, v >> 1)), V.target.xy); return o; }
fragment float4 goreGlow(GoreG in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]]) {
  // Outside the light's own circle no surface can be reached by it: tested before the ray is read, which is what most of a glow quad spends its time on.
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); float2 pp = projectedOf(P, F), off = (pp - projectWorld(in.from)) * float2(1, 1.3); if (dot(off, off) > in.r * in.r * 5.5 * 5.5 * 2.02 / (TEXELS * TEXELS)) discard_fragment();
  Ray h = rays[rayAt(P, F)]; if (h.s < -1e8) discard_fragment(); float3 p = float3(groundOf(pp), 0) + h.s * float3(1, 1, RISE), d = in.from - p; float f = 1 - dot(d, d) / (in.r * in.r); if (f <= 0) discard_fragment();
  float3 n = isVoxel(h) ? normalOf(h, S.slots[slotOf(h)]) : float3(0, 0, 1), own = isVoxel(h) ? rgbOf(h.a) / 255 : 0.5; return float4(clamp(in.colour / 255 * (f * f * (0.3 + 0.7 * max(0.0, dot(n, d) / max(1.0, length(d)))) * (0.25 + 0.75 * own)), 0.0, 1.0), 0); }

// ---- The kept layer ----
struct GoreS { float4 at [[position]]; float3 foot [[flat]], n [[flat]], way [[flat]], colour [[flat]]; float r [[flat]], before [[flat]], stretch [[flat]], age [[flat]], last [[flat]], power [[flat]], share [[flat]], far [[flat]]; float2 when [[flat]]; uint kind [[flat]], seed [[flat]], done [[flat]]; };
struct GoreK { float4 colour [[color(0)]]; float2 when [[color(1)]]; }; // premultiplied and dry of light | the latest birth and the rain that had fallen by then
enum : uint { LANDED, GROWING, ALL, COMING }; // what landed since; what still spreads, an eighth at a time; everything everywhere; pools so new that the processor has not counted them yet
static inline float gorePool(float r, float a, float seconds) { float g = saturate(a / max(0.1, seconds)); return a <= 0 ? 0 : r * (0.25 + 0.75 * (1 - (1 - g) * (1 - g))); }
static inline uint goreTile(int2 t, constant Frame& F) { int2 n = int2(F.size.xy >> 4); return uint(((t.y % n.y + n.y) % n.y) * F.origin.w + (t.x % n.x + n.x) % n.x); }
vertex GoreS goreStainCorner(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const GoreMark* marks [[buffer(3)]], constant GoreView& V [[buffer(4)]], constant float* served [[buffer(6)]]) {
  GoreS o = {}; o.at = float4(-2, -2, 0, 1); uint mode = uint(V.span.w), head = V.ring.x % 8000, slot = mode == GROWING ? i * 8 + V.ring.z : mode == COMING ? (head + i) % 8000 : (head + 8000 - V.ring.w + i) % 8000; GoreMark m = marks[slot]; float a = V.time.x - m.at.w, last = V.span.x - m.at.w, r = m.normal.w; if (r <= 0 || a < 0 && mode == GROWING) return o; // one painted into the layer ahead of its landing shows only when it lands, see goreBlood
  uint kind = m.look.y; bool wall = m.normal.z < 0.5, pool = kind == POOL, runs = wall && kind <= SPATTER; if (mode == LANDED ? pool : mode == GROWING ? !(pool && last < m.more.x) && !(runs && last < 14) : mode == COMING ? !pool || a > 1 : false) return o;
  // Whatever spreads is as far as its turn has brought it, on every tile alike: the next turn goes on from exactly there.
  if ((pool || runs) && mode != GROWING) a = served[slot & 7] - m.at.w;
  float px = V.target.z * TEXELS / 5.5, away = ramp(1.6, 3.6, px); // the oldest make room gently; from afar a drop is less than a pixel and only the large ones count
  o.power = (mode == COMING ? 1 : min(1.0, float((slot + 8000 - head) % 8000 + 1) / 800)) * (kind == SPOT || kind == POCK ? 1 - away * (1 - ramp(0.5, 1.2, r / px)) : 1); if (o.power <= 0.01) return o;
  o.before = 0; o.done = !pool || a >= m.more.x; if (pool) { o.before = mode == GROWING ? gorePool(r, last, m.more.x) : 0; r = gorePool(r, a, m.more.x); if (r <= 0) return o; }
  o.foot = m.at.xyz; o.n = m.normal.xyz; o.way = m.along.xyz; o.r = r; o.stretch = m.along.w; o.age = a; o.last = mode == GROWING ? max(0.0, last) : 0; o.share = m.more.z; o.far = away; o.kind = kind; o.seed = m.look.z; o.colour = rgbOf(m.look.x);
  o.when = float2(m.at.w - V.span.y, m.more.y - V.span.z + (kind == POCK ? 3e4 : kind == SCORCH ? 18 : 0)); // rain takes soot more slowly and leaves holes alone
  // The quad lies on the surface itself, turned the way the blood went: as small as it can be, but never smaller than the shape goreStain draws with the same seed, or its edge is a straight line.
  bool ahead = kind == SPATTER && o.share >= 0.5; float3 x = o.way, y = cross(o.n, o.way), mid = o.foot; float s0 = crowdHash(o.seed + 101), s1 = crowdHash(o.seed + 733), oval = pool ? 0.72 + 0.62 * s0 : 0.68 + 0.8 * s0, reach = r * (1.8 + 1.6 * s0);
  float2 e = kind == SPATTER ? reach : pool ? r * 1.09 * float2(oval, 1 / oval) + 3 : kind == SPOT ? (r + 1.5) * 1.14 * float2(oval * (1 + m.along.w), 1 / oval) : kind == SCORCH ? r * 1.62 : r * 1.17 + 1; float down = 0;
  if (ahead) { float back = r * 0.85 + 2; mid += x * (reach - back) * 0.5; e = float2((reach + back) * 0.5, min(r * (0.72 + 0.24 * s1) + 0.6 * reach, r * 1.7) + 1); } else if (kind == SMEAR) { mid += x * m.along.w * 0.5; e = float2(m.along.w * 0.5 + r, r); }
  if (runs) { float3 u = normalize(cross(o.n, float3(0, 0, 1))), z = float3(0, 0, 1); e = abs(float2(dot(x, u), dot(x, z))) * e.x + abs(float2(dot(y, u), dot(y, z))) * e.y; x = u; y = z; down = 16; } // it runs down a wall
  e += 1.5 + V.target.z * TEXELS / 4.8; if (abs(o.n.z) > 0.9) e += 8.1; // room on screen for the same shape one kerb lower or higher: 10 texels of step
  float3 ex = x * e.x, low = y * (e.y + down), top = y * e.y; float2 c[4] = {crowdPixel(projectWorld(mid - ex - low), F), crowdPixel(projectWorld(mid + ex - low), F), crowdPixel(projectWorld(mid - ex + top), F), crowdPixel(projectWorld(mid + ex + top), F)};
  float2 q0 = min(min(c[0], c[1]), min(c[2], c[3])), q1 = max(max(c[0], c[1]), max(c[2], c[3])); if (any(q1 < 0) || any(q0 > V.target.xy)) return o;
  o.at = crowdClip(c[v], V.target.xy); return o; }

static inline float goreCell(float2 q, uint seed) { int2 c = int2(floor(q)); return crowdHash(seed + uint(c.x * 374761393) + uint(c.y * 668265263)); }
fragment GoreK goreStain(GoreS in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], constant GoreView& V [[buffer(4)]], device const Ray* rays [[buffer(5)]]) {
  GoreK none = {float4(0), float2(0)}; uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); uint mode = uint(V.span.w);
  Ray h = rays[rayAt(P, F)]; if (h.s < -1e8 || (h.info & WATER)) return none; bool voxel = isVoxel(h), wall = in.n.z < 0.5, more = mode == GROWING;
  float3 p = float3(groundOf(projectedOf(P, F)), 0) + h.s * float3(1, 1, RISE); float lift = dot(p - in.foot, in.n); if (abs(lift) > (in.n.z > 0.9 ? 10.0 : 2.5)) return none; // flat ground: blood runs over a kerb, keeping its own shape
  // Whole texels, like everything else here.
  float3 d = floor(p - in.n * 0.01) + 0.5 - in.foot; d -= in.n * dot(d, in.n); float3 side = cross(in.n, in.way); float a = dot(d, in.way), b = dot(d, side), r = in.r, far = length(d), grain = goreCell(float2(a, b), in.seed), tone = 0.93 + 0.1 * grain, alpha = 0.84, soft = 0; bool in1 = false, halo = false; float3 rgb = in.colour;
  float s0 = crowdHash(in.seed + 101), s1 = crowdHash(in.seed + 733), s2 = crowdHash(in.seed + 1619);
  if (in.kind == SPOT) { float asp = 0.68 + 0.8 * s0, g = atan2(b, a * asp), lobes = 0.8 + 0.22 * sin(2 * g + s1 * 6.283) + 0.12 * sin(3 * g + s2 * 6.283), rr = length(float2(a / (asp * (1 + in.stretch)), b * asp)) / max(0.35, lobes); in1 = rr < r - (0.4 + 1.3 * s1) * grain; halo = rr < r + 1.5; }
  else if (in.kind == POOL) { // a puddle: oval in its own random direction, lobed and frayed by two grains; overlaps simply become one darker pool
    float asp = 0.72 + 0.62 * s0, g = atan2(b / asp, a * asp), lobes = 0.74 + 0.17 * sin(2 * g + s1 * 6.283) + 0.12 * sin(3 * g + s2 * 6.283) + 0.06 * sin(5 * g + (s0 + s1) * 6.283), ee = length(float2(a / asp, b * asp)), fray = (0.6 + 1.2 * s2) * grain, edge = r * lobes - fray, edge0 = in.before * lobes - fray; bool rim = in.done && ee > edge - 2;
    float prev = edge0 - max(0.7 * grain, 2.0), stop = edge - (in.done ? 0.7 * grain * (1 - s1) : max(0.7 * grain, 2.0)); in1 = ee < stop && ee >= prev; halo = in.done && ee < edge + 2.5 * grain && ee > edge - 2; tone = 0.84 + 0.07 * grain; alpha = 0.88; if (rim) tone *= 0.92; }
  else if (in.kind == SPATTER) { // a thrown spatter: its reach, width, wobble and drops all come from its seed
    if (in.share < 0.5) { b = 0; a = far; } float reach = r * (1.8 + 1.6 * s0), wid = 0.28 + 0.24 * s1, wob = in.share < 0.5 ? 0 : 0.2 * r * sin(a * 0.8 / max(1.0, r) + s0 * 6.283) * smoothstep(0.0, r * 0.4, a), bb = b - wob, w = length(float2((a - 0.12 * r) / (1.15 + 0.7 * s0), bb)); in1 = in.share < 0.5 ? far < r * (0.36 + 0.12 * s2) - 0.8 * grain : w < r * wid - 0.8 * grain; halo = w < r * wid + 1.5; soft = 0.55 * (1 - ramp(0.45, 1.1, in.share < 0.5 ? far / r : length(float2((a - 0.5 * r) / 1.4, bb)) / r));
    float2 q = in.share < 0.5 ? float2(dot(d, in.way), dot(d, side)) : float2(a, bb); if (!in1 && a > -0.3 * r && a < reach && abs(bb) < min(r * wid + 0.6 * max(0.0, a), r * (1.15 + 0.3 * goreCell(float2(floor(a / 3), 0), in.seed + 5)))) { float g = 3.2 + 2.8 * s2; float2 id = floor(q / g); float x = goreCell(id, in.seed), z = goreCell(id, in.seed + 7); float2 e = q - (id + 0.5) * g; e.x *= 0.65 + 0.3 * s1; in1 = x < (0.45 + 0.35 * s0) * (1 - a / reach) && length(e) < g * (0.16 + 0.36 * z); } }
  else if (in.kind == SMEAR) { in1 = a > -r && a < in.stretch + r && abs(b) < r * (0.65 + 0.35 * goreCell(float2(a / 4, 0), in.seed)) && goreCell(float2(a / 7, b), in.seed + 3) > 0.3; alpha = 0.85; }
  else if (in.kind == SCORCH) { // soot blown out from a blast: soft, ragged and never square; thin at the edge with holes in it
    float g = atan2(b, a), lobes = 0.78 + 0.2 * sin(3 * g + s0 * 6.283) + 0.13 * sin(5 * g + s1 * 6.283), wob = 0.22 * (sin(a * 0.55 + s0 * 6.283) * sin(b * 0.72 + s1 * 6.283) + 0.7 * sin((a - b) * 0.31 + s2 * 6.283)), w = far / max(0.35, r * lobes) + wob + 0.16 * (grain - 0.5); in1 = w < 1.0; alpha = (0.34 + 0.42 * (1 - ramp(0.15, 1.0, w))) * (0.75 + 0.25 * grain); }
  else { // a hole knocked in a surface: jagged, never a perfect circle
    float g = atan2(b, a), lobes = 0.84 + 0.2 * sin(3 * g + s0 * 6.283) + 0.13 * sin(4 * g + s1 * 6.283), rr = far / max(0.4, lobes) + 0.7 * (grain - 0.5); in1 = rr < r; if (rr > r * 0.66) { rgb = voxel ? rgbOf(h.a) * 0.62 : in.colour * 2; } alpha = 0.85; }
  if (more && in.kind != POOL) in1 = false;
  if (!in1 && wall && in.kind <= SPATTER && r > 1.6) { float lane = floor(dot(d, side) + dot(d, in.way) * abs(in.way.x + in.way.y)), x = goreCell(float2(lane, 0), in.seed + 11), long_ = (x - 0.5) * 30; float3 across = cross(in.n, float3(0, 0, 1)); float fell = -d.z - r * 0.4;
    in1 = x > 0.5 && abs(dot(d, across)) < r * 0.5 && d.z < 0 && fell < long_ * (1 - exp(-in.age / 4)) && !(more && fell < long_ * (1 - exp(-in.last / 4))); halo = halo && !more; }
  if (in.far > 0 && in.kind == SPATTER && !more) { alpha = mix(in1 ? alpha : 0.0, soft, in.far); if (alpha < 0.01) return none; }
  else if (!in1) { if (!(halo && in.kind <= POOL && V.air.x > 0.25) || grain > 0.6) return none; rgb = mix(rgb, float3(236, 200, 206), 0.55); alpha = 0.55 * min(1.0, V.air.x * 1.5); in.when.x = 3e4; } // soaked snow, which never dries
  if (dot(voxel ? normalOf(h, S.slots[slotOf(h)]) : float3(0, 0, 1), in.n) < 0.6) return none;
  alpha *= in.power; return {float4(min(rgb * tone, 255.0) / 255 * alpha, alpha), in.when}; }

// A tile traced anew starts without a stain.
vertex float4 goreWipeCorner(uint v [[vertex_id]]) { float2 q = float2(v & 1, (v >> 1) & 1); return float4(q.x * 2 - 1, 1 - q.y * 2, 0, 1); } // the whole layer; a scissor trims it to a tile
fragment GoreK goreWipe() { return {0, 0}; }

// The layer in the light of this moment, once per pixel however much was shed there. What moves in front of it hides it.
fragment float4 goreBlood(Screen in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], constant GoreView& V [[buffer(4)]], device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]], constant SkyTable& sky [[buffer(13)]], texture2d<float> blood [[texture(0)]], texture2d<float> birth [[texture(1)]]) {
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy), q = (P % F.size.xy) / uint(F.origin.z); float4 k = blood.read(q); float2 when = birth.read(q).xy; if (when.x < 2e4 && V.time.x < when.x + V.span.y) return 0; // laid ahead of its landing: shows when it falls
  float alpha = k.a * V.time.z * (1 - ramp(8, 34, V.time.y - V.span.z - when.y)), ft = ramp(0.42, 0.62, V.target.z); float3 rgb = k.a > 0.004 ? k.rgb / k.a * 255 : float3(0);
  if (ft > 0) { // whole town in view: soft red ground tint from the same layer instead of small sharp drops
    int2 dim = int2(F.size.xy / uint(F.origin.z)), cq = int2(q); int sp0 = int(1.0 + 3.0 * ft);
    int2 p0 = cq + int2(sp0, sp0), p1 = cq + int2(-sp0, sp0), p2 = cq + int2(sp0, -sp0), p3 = cq + int2(-sp0, -sp0);
    p0 = p0 % dim; p1 = (p1 % dim + dim) % dim; p2 = (p2 % dim + dim) % dim; p3 = (p3 % dim + dim) % dim;
    float4 acc = blood.read(q) + blood.read(uint2(p0)) + blood.read(uint2(p1)) + blood.read(uint2(p2)) + blood.read(uint2(p3));
    float ta = min(0.76, acc.a / 5 * (2.8 + 1.8 * ft)) * V.time.z * (1 - ramp(8, 34, V.time.y - V.span.z - when.y)); if (ta < 0.004 && alpha < 0.004) return 0;
    rgb = mix(rgb, acc.rgb / max(acc.a, 1e-4) * 255, ft); alpha = mix(alpha, ta, ft); }
  if (alpha < 0.004) return 0;
  Ray h = seenAt(P, F, rays, layer, tiles); if (abs(h.s - rays[rayAt(P, F)].s) > 0.01) return 0; bool voxel = isVoxel(h); float2 pp = projectedOf(P, F); float3 p = float3(groundOf(pp), 0) + h.s * float3(1, 1, RISE), n = voxel ? normalOf(h, S.slots[slotOf(h)]) : float3(0, 0, 1);
  if (when.y < 2e4) rgb *= mix(float3(1), float3(0.68, 0.7, 0.66), ramp(1, 20, V.time.x - V.span.y - when.x) * (1 - ft)); // it dries fast, so only fresh blood catches the eye
  int2 cell = cellOf(P, F); bool sunny = h.info & LIT, onBuildings = F.look.x > 0, flat = !voxel || ((S.slots[slotOf(h)].wear.x >> 8) & 8); uint2 run = crowdLamps(pp, F, S);
  Surface m = {rgb, 0, n, 0, 0, 0, false}; float3 c = shade(m, sky, 0, 1, cell, p, S.lamps, run, voxel && onBuildings && !sunny ? 0 : 1, false);
  if (flat) { c = lampPool(c, p, S.lamps, run, sky.weather.w); if (!sunny && !(voxel && onBuildings)) c = inShade(c, F.ink.w, F, sky); }
  // After dark a lamp makes blood brighter, never tan: only how bright it is comes from the light, the red stays its own.
  if (sky.air.x > 0) { float3 grey = float3(0.3, 0.59, 0.11); float top = min(1.9, 205 / max(1.0, max(rgb.x, max(rgb.y, rgb.z)))), k = dot(c, grey) / max(1.0, dot(rgb, grey)); c = mix(c, rgb * top * (1 - exp(-k / top)), sky.air.x); }
  return float4(haze(c, p.z, cell, sky) / 255 * alpha, alpha); }
