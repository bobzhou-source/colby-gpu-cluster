#include "Layout.h"
// The crowd: one quad per body over the finished picture, tested against the kept rays. Nothing is traced again for a body that walks.
struct CrowdBody { short x, y, z; uchar yaw, phase, kind, posture; ushort look; uchar health, generation; ushort flags; char leftX, leftY, rightX, rightY, leftLift, rightLift; uchar stands, sag; uint tint, coat, metal; uchar size, glow, edge, spare; }; // 40 bytes, see Contract.swift
// close: the finer model's sheet: y = width, height << 16, z = foot cell, w = model (0 = none); its directions are in the ways table
struct CrowdSheet { uint offset, size, foot, record; float4 body; uint4 close; };       // first cell, ~0 = not traced yet | width, height << 16 | foot cell | model, 0 = not at hand | height, belt (below 0 = lies along +x), neck, lean in texels
struct CrowdOrder { uint record, offset, size, foot; float cell; float pad0; uint way; float pad2; float4 pad3; };
struct CrowdView { float4 step; float4 target; uint4 counts; };            // blend, sheet cell, device pixel in projected units, how calm the clothes are | target pixels | rows before, rows now
constant uint COAT = 0xFF00FE, TROUSERS = 0xFE00FF, METAL = 0xFD00FD, STEEL = 0xAEB8C4, OWN_LEGS = 1u << 28, SHINES = 1u << 29, TORN_OFF = 0xFFFF; // an outfit of its own: a part of somebody

static inline float crowdHash(uint x) { x ^= x >> 16; x *= 0x7FEB352Du; x ^= x >> 15; x *= 0x846CA68Bu; x ^= x >> 16; return float(x >> 8) / 16777216; }

static inline float3 crowdFace(uint face, float2 turn) { if (face == 3) return float3(0, 0, 1); float3 l = turnBack(float3(1, 1, 0), turn), n = face == 1 ? float3(sign(l.x), 0, 0) : float3(0, sign(l.y), 0); return float3(turn.x * n.x - turn.y * n.y, turn.y * n.x + turn.x * n.y, 0); }
static inline uint2 crowdLamps(float2 pp, constant Frame& F, device const Scene& S) { int2 b = int2(floor((pp - F.bins.xy) * F.bins.z)); if (any(b < 0) || b.x >= int(F.size.z) || b.y >= int(F.size.w)) return 0; uint k = b.y * F.size.z + b.x; return uint2(S.lampStart[k], S.lampStart[k + 1]); }

static inline uint2 crowdAttr(device const Model& m, device const Scene& S, Found f) { device const Brick& b = S.bricks[f.brick]; uint word = f.cell.z * 2 + (f.cell.y >> 2), bit = 1u << uint((f.cell.y & 3) * 8 + f.cell.x), rank = 0;
  if (!(b.flags & 1)) { for (uint i = 0; i < word; i++) rank += popcount(b.open[i]); rank += popcount(b.open[word] & (bit - 1)); }
  return (!(b.open[word] & bit) ? S.attrs[m.base.y] : (b.flags & 2) ? S.attrs[b.base + rank] : m.base.w ? S.attrs[m.base.y + S.indices[m.base.z + b.base + rank]] : S.attrs[m.base.y + b.base + rank]); }

// ---- Lost parts: head, left arm, right arm, left leg, right leg, everything above the belt; 6 and 7 are the forearms held out in front. A figure faces +x, its left is -y ----
static inline void partBox(uint part, float4 body, thread float3& lo, thread float3& hi) { lo = -1e3; hi = 1e3; float belt = body.y, neck = body.z; bool left = part == 1 || part == 3 || part == 6;
  if (belt < 0) { if (part == 0) { lo.x = 7; lo.y = -4.5; hi.y = 4.5; } else if (part == 5) lo.x = -2; else if (part == 3 || part == 4) { hi.x = -2; if (left) hi.y = 0; else lo.y = 0; } else { lo.x = -2; hi.x = 14; if (left) hi.y = part == 6 ? -4.5 : -3.5; else lo.y = part == 7 ? 4.5 : 3.5; if (part < 3) hi.x = 7; else lo.x = 7; } return; }
  if (part == 0) { lo.z = neck; return; } if (part == 5) { lo.z = belt; return; } if (part == 3 || part == 4) { hi.z = belt; if (left) hi.y = 0; else lo.y = 0; return; }
  lo.z = belt; hi.z = neck; if (part > 5) { lo.x = body.w + 4; if (left) hi.y = 0; else lo.y = 0; } else if (left) hi.y = -3; else lo.y = 3; }
static inline float2 partSpan(uint part, float4 body, float3 o, float3 inv) { float3 lo, hi; partBox(part, body, lo, hi); float3 a = (lo - o) * inv, b = (hi - o) * inv, n = min(a, b), f = max(a, b); return float2(max(n.x, max(n.y, n.z)), min(f.x, min(f.y, f.z))); }
static inline int missingPart(float3 q, uint lost, float4 body) {
  for (int k = 0; k < 8; k++) {
    if (!((lost >> (k < 6 ? k : k - 5)) & 1)) continue;
    float3 lo, hi; partBox(uint(k), body, lo, hi);
    if (all(q >= lo) && all(q < hi)) return k; }
  return -1; }
// The figure without what `lost` names, or only the part `only`. raw: the ray ends in the wound itself.
static bool carve(device const Model& m, device const Scene& S, float3 o, float3 d, uint lost, int only, float4 body, thread Found& f, thread bool& raw, float grain, float from = -1e9) {
  float voxel = m.origin.w * grain; d = select(d, float3(1e-6), abs(d) < 1e-6); float3 inv = 1 / d, mo = o / voxel - m.origin.xyz, md = d / voxel; raw = false; f = {1e9, 0, 0, 0, 0};
  if (only >= 0) { bool found = false; for (int k = only; k < 8; k += 5) { float2 t = partSpan(uint(k), body, o, inv); Found g = {min(t.y, f.t), 0, 0, 0, 0}; if (t.x < t.y && t.x < f.t && walkModel(m, S, mo, md, t.x, min(t.y, f.t), g)) { f = g; raw = g.t < t.x + 0.05; found = true; } if (only < 1 || only > 2) break; } return found; }
  for (int i = 0; i < 12; i++) { f = {1e9, 0, 0, 0, 0}; if (!walkModel(m, S, mo, md, from, 1e9, f)) return false; int gone = missingPart(o + d * (f.t + 0.02), lost, body);
    if (gone < 0) { raw = raw && f.t < from + 0.05; return true; } from = max(partSpan(uint(gone), body, o, inv).y, f.t) + 1e-3; raw = true; }
  return false; }

// ---- On two feet: everything above the hips comes from the sheet, moved up and down with them, and only the legs are traced, from the hips to where the soles are. All in the figure's frame, texels, the body's place at the origin ----
struct Legs { float3 left, right, kneeL, kneeR; float hip; };
static inline float3 kneeOf(float3 hip, float3 sole, float bone) { float3 d = sole - hip; float l = max(length(d), 1e-3), h = sqrt(max(0.0, bone * bone - l * l / 4)); float3 w = d / l, ahead = float3(1, 0, 0) - w * w.x; return hip + d / 2 + ahead / max(length(ahead), 1e-3) * h; }
static inline float3 inReach(float3 hip, float3 sole, float all, bool down) { float3 d = sole - hip; float l = length(d); if (down) all *= 1.12; return l > all ? hip + d * (all / l) : sole; } // a planted one gives a little, then its heel comes up
static inline Legs legsOf(float3 left, float3 right, uint stands, float sag) { Legs g; float belt = 9.3, bone = belt * 0.53, all = bone * 2 - 0.05; // as long on every figure; the poses' own belts bob, and here only the legs may lift it
  // The hips ride as high as the straighter leg lets them, so the body rises over a planted foot and sinks as the feet part.
  float2 a = left.xy - float2(0, -2), b = right.xy - float2(0, 2); float low = min(left.z + sqrt(max(9.0, all * all - dot(a, a))), right.z + sqrt(max(9.0, all * all - dot(b, b)))); g.hip = clamp(low - sag, belt * 0.5, belt);
  left = inReach(float3(0, -2, g.hip), left, all, stands & 2); right = inReach(float3(0, 2, g.hip), right, all, stands & 4); g.left = left; g.right = right; g.kneeL = kneeOf(float3(0, -2, g.hip), left + float3(0, 0, 1), bone); g.kneeR = kneeOf(float3(0, 2, g.hip), right + float3(0, 0, 1), bone); return g; }
static inline void limbBox(float3 o, float3 d, float3 a, float3 b, float3 half_, uint paint, thread float& t, thread float3& n, thread uint& got) {
  float3 w = b - a; float l = length(w); w /= max(l, 1e-3); float3 u = normalize(cross(float3(0, 1, 0), w)), v = cross(w, u), m = o - (a + b) / 2, h = float3(half_.x, half_.y, l / 2 + half_.z);
  float3 p = float3(dot(m, u), dot(m, v), dot(m, w)), q = float3(dot(d, u), dot(d, v), dot(d, w)); q = select(q, float3(1e-6), abs(q) < 1e-6); float3 x = -p / q, k = h / abs(q), lo = x - k, hi = x + k; float in_ = max(lo.x, max(lo.y, lo.z)), out_ = min(hi.x, min(hi.y, hi.z));
  if (in_ >= out_ || in_ >= t) return; t = in_; got = paint; n = -(lo.x == in_ ? u * sign(q.x) : lo.y == in_ ? v * sign(q.y) : w * sign(q.z)); }
static bool onLegs(float3 o, float3 d, Legs g, uint trousers, thread float& t, thread float3& n, thread uint& leg) {
  t = 1e9; leg = 0; uint shoe = 0x2E2939; float3 up = float3(0, 0, 1);
  limbBox(o, d, float3(0, -2, g.hip), g.kneeL, float3(1.15, 1.05, 0.5), trousers, t, n, leg); limbBox(o, d, g.kneeL, g.left + up, float3(1, 1, 0.3), trousers, t, n, leg); limbBox(o, d, g.left + float3(-1, 0, 0.6), g.left + float3(2, 0, 0.6), float3(0.6, 1.05, 0.3), shoe, t, n, leg);
  limbBox(o, d, float3(0, 2, g.hip), g.kneeR, float3(1.15, 1.05, 0.5), trousers, t, n, leg); limbBox(o, d, g.kneeR, g.right + up, float3(1, 1, 0.3), trousers, t, n, leg); limbBox(o, d, g.right + float3(-1, 0, 0.6), g.right + float3(2, 0, 0.6), float3(0.6, 1.05, 0.3), shoe, t, n, leg);
  return leg != 0; }

// ---- The dead: a stretched-out figure in 13 pieces, each laid down by its own turn, see CorpsePose.swift. The table holds the pieces' rooms, then per skeleton and piece the way back to the figure ----
constant int LAID = 16, PIECES = 13; // CrowdV.part from LAID on: a corpse, less LAID its skeleton
constant uint GONE_WITH[PIECES] = {32, 0, 33, 34, 36, 34, 36, 8, 16, 8, 16, 0, 0}; // what a body can lose, as in CrowdBody.flags
static bool corpse(device const Model& m, device const Scene& S, float3 po, float3 pd, uint lost, device const float4* T, int id, int k, thread Found& f, thread bool& raw, thread float3& at, thread float3& n, float grain) {
  float voxel = m.origin.w * grain; raw = false; device const float4* B = T + PIECES * 2 + 256 * PIECES * 3 + k * 2; float3 inv = 1 / pd, a = (B[0].xyz - po) * inv, b = (B[1].xyz - po) * inv, lo = min(a, b), hi = max(a, b); float t0 = max(lo.x, max(lo.y, lo.z)), t1 = min(hi.x, min(hi.y, hi.z)); if (t0 >= t1) return false;
  f = {t1, 0, 0, 0, 0}; if (!walkModel(m, S, po / voxel - m.origin.xyz, pd / voxel, t0, t1, f)) return false; at = po + pd * (f.t + 0.02); device const float4* r = T + PIECES * 2 + (id * PIECES + k) * 3;
  float3 e = f.face == 1 ? float3(-sign(pd.x), 0, 0) : f.face == 2 ? float3(0, -sign(pd.y), 0) : float3(0, 0, -sign(pd.z)); n = r[0].xyz * e.x + r[1].xyz * e.y + r[2].xyz * e.z;
  // Raw where a piece that is gone was joined on.
  if (k == 0) raw = (e.x > 0 && at.x > 6 && abs(at.y) < 3 && (lost & 1)) || (abs(e.y) > 0 && at.x > 2 && (lost & (at.y < 0 ? 2 : 4)));
  if (k == 1) raw = (e.x > 0 && (lost & 32)) || (e.x < 0 && at.x < -4 && (lost & (at.y < 0.5 ? 8 : 16)));
  return true; }

// One pose from 16 sides. A cell: colour 24 | material 4 | occlusion 4, then depth from the foot in quarter texels 16 | face 2 | cloth 2 | light of its own 8 | found.
kernel void crowdSheet(device const Scene& S [[buffer(1)]], device uint2* sheets [[buffer(2)]], constant CrowdOrder& O [[buffer(3)]], uint3 g [[thread_position_in_grid]]) {
  float t = float(O.way + g.z) * M_PI_F / 8; float4 rot = float4(cos(t), sin(t), 0, 0); float2 pp = (float2(g.xy) + 0.5 - float2(O.foot & 0xFFFF, O.foot >> 16)) * O.cell + float2(250, 30);
  device const Model& m = S.models[O.record]; float voxel = m.origin.w * O.pad0; Found f = {1e9, 0, 0, 0, 0}; uint2 o = 0;
  if (walkModel(m, S, toModel(float3(groundOf(pp), 0), rot) / voxel - m.origin.xyz, toModel(float3(-1, -1, -RISE), rot) / voxel, -1e9, 1e9, f)) {
    uint2 a = crowdAttr(m, S, f); uint paint = a.x & 0xFFFFFF, key = paint == COAT ? 1 : paint == TROUSERS ? 2 : paint == METAL ? 3 : 0;
    o = uint2(a.x, uint(clamp(-f.t * 4 + 32768, 0.0, 65535.0)) | f.face << 16 | key << 18 | ((a.y >> 16) & 255) << 20 | 1u << 31); }
  uint w = O.size & 0xFFFF, h = O.size >> 16; sheets[O.offset + (g.z * h + g.y) * w + g.x] = o; }

// Somebody in a crowd of many coats, seen from afar: the coat's hue, muted, and nearly as bright as everyone else's. Bit 27 of the coat, as bit 26 says it hangs on a wall.
static inline bool manyCoats(uint coat) { return (coat >> 27) & 1; }
static inline float3 quietCoat(uint coat) { float3 c = rgbOf(coat); float l = dot(c, float3(0.3, 0.59, 0.11)); return mix(c, float3(l), 0.6) * mix(1.0, 100 / l, 0.7); }

// A tint keeps the light and dark of what it lies on.
static inline float3 dyed(float3 c, uint tint) { return mix(c, min(255.0, rgbOf(tint) * (0.35 + 1.05 * dot(c, float3(0.3, 0.59, 0.11)) / 255)), float(tint >> 24) / 255); }

struct CrowdV { float4 at [[position]]; float3 foot [[flat]]; int2 cell0 [[flat]]; uint first [[flat]]; uint size [[flat]]; float2 turn [[flat]]; float lit [[flat]]; uint2 cloth [[flat]]; float3 flat_ [[flat]]; uint hurt [[flat]], blood [[flat]], record [[flat]], seed [[flat]], root [[flat]]; int part [[flat]]; float4 body [[flat]]; float2 tumble [[flat]]; float grain [[flat]]; uint cling [[flat]]; float3 alongX [[flat]], alongY [[flat]], start [[flat]], along [[flat]]; uint walks [[flat]]; float3 left [[flat]], right [[flat]], kneeL [[flat]], kneeR [[flat]]; float hip [[flat]], raised [[flat]]; float2 heading [[flat]]; float4 legs [[flat]]; float big [[flat]]; uint tint [[flat]], metal [[flat]], shine [[flat]]; uint2 armour [[flat]]; }; // big: its size, 1 as usual; shine: CrowdBody.glow | edge << 8; hurt: CrowdBody.flags; root: the sheet's foot cell; cling: row + 1 of a body hanging on a wall, 0 for all others; alongX to along: a view ray as a piece of a corpse sees it, from where it meets the ground beside the foot; the rest for whoever walks: raised: how far the hips lift the sheet, in texels, heading: which way the legs face, legs: where on the view they are
struct CrowdSpot { float3 foot; float height, big; uint pose; uint2 cloth; uint blood; int part; bool here; };
static inline CrowdSpot crowdSpot(uint i, constant CrowdView& C, device const CrowdBody* before, device const CrowdBody* now, device const ushort* outfit, device const uint4* entries, device const uint2* builds, device const CrowdSheet* poses, device const uint2* cloth) {
  CrowdSpot o; o.here = false; CrowdBody b = now[i]; uint k = outfit[uint(b.kind) * 32 + min(uint(b.posture), 31u)]; o.part = -1; if (k == TORN_OFF) { o.part = int(b.health & 7); k = outfit[uint(b.spare ? b.spare : b.health >> 4) * 32]; if (k == TORN_OFF || o.part > 5) k = 0; b.phase = 0; } if (b.generation == 0 || k == 0) return o;
  float3 p = float3(b.x, b.y, b.z); if (C.step.x < 1 && i < C.counts.x) { CrowdBody a = before[i]; if (a.generation == b.generation) p = mix(float3(a.x, a.y, a.z), p, C.step.x); }
  uint4 e = entries[k - 1]; uint2 f = builds[e.x + (uint(b.look) >> 8) % e.y]; o.pose = builds[f.x + (uint(b.phase) * f.y >> 8)].x; o.cloth = cloth[e.z + (uint(b.look) & 255) % (e.w & 255)]; o.blood = e.w >> 8; if (b.coat) o.cloth.x = (o.cloth.x & 0xFF000000) | (b.coat & 0xFFFFFF); o.big = 1;
  uint first = builds[f.x].x;
  if (b.size && b.size != 32 && C.counts.z) {
    uint slot = b.size < 26 ? 0 : b.size < 32 ? 1 : b.size < 44 ? 2 : 3;
    uint base = C.counts.z + slot / 2;
    uint cut = builds[base + 2 * o.pose][slot & 1];
    if (cut) { o.pose = cut; first = builds[base + 2 * first][slot & 1]; if (!first) first = cut; }
  }
  if (poses[o.pose].offset == ~0u && poses[o.pose].close.w == 0 && poses[first].offset != ~0u) o.pose = first;
  o.foot = p * (TEXELS / 64); o.height = (o.part >= 0 ? 7 : max(poses[o.pose].body.x, 4.0)) * o.big; o.here = true; return o; }
static inline float2 crowdPixel(float2 pp, constant Frame& F) { return ((pp - F.cam.xy) / F.cam.z - float2(F.origin.xy)) / float(F.origin.z); }
static inline float4 crowdClip(float2 q, float2 size) { return float4(q.x / size.x * 2 - 1, 1 - q.y / size.y * 2, 0.5, 1); }
static inline float4 crowdClip(float2 q, constant CrowdView& C) { return crowdClip(q, C.target.xy); }
static inline float crowdDepth(float s) { return clamp(0.4 - s * 2e-5, 0.0, 0.85); }

// Sole positions interpolate in world space: a planted foot and its contact stay together.
static inline Legs planted(uint i, CrowdBody row, CrowdSpot b, constant CrowdView& C, device const CrowdBody* before, float2 heading) {
  float3 p1 = float3(row.x, row.y, row.z), L = p1 + float3(row.leftX, row.leftY, row.leftLift), R = p1 + float3(row.rightX, row.rightY, row.rightLift);
  if (C.step.x < 1 && i < C.counts.x) { CrowdBody a = before[i]; if (a.generation == row.generation && a.stands) { float3 p0 = float3(a.x, a.y, a.z); L = mix(p0 + float3(a.leftX, a.leftY, a.leftLift), L, C.step.x); R = mix(p0 + float3(a.rightX, a.rightY, a.rightLift), R, C.step.x); } }
  return legsOf(turnBack(L * (TEXELS / 64) - b.foot, heading) / b.big, turnBack(R * (TEXELS / 64) - b.foot, heading) / b.big, row.stands, float(row.sag) * (TEXELS / 64)); }

// `piece`: which part of a corpse, -1 for a whole body. Whoever is not drawn that way gets no corner.
static inline CrowdV crowdSet(uint v, uint i, int piece, constant Frame& F, device const Scene& S, device const CrowdBody* before, device const CrowdBody* now, constant CrowdView& C, device const Ray* rays, device const Ray* layer, device const ushort* tiles, device const ushort* outfit,
                              device const uint4* entries, device const uint2* builds, device const CrowdSheet* poses, device const uint2* cloth, constant SkyTable& sky, device const uint* ways, device const float4* T) {
  CrowdV o = {}; o.at = float4(-2, -2, 0, 1); CrowdSpot b = crowdSpot(i, C, before, now, outfit, entries, builds, poses, cloth); if (!b.here) return o;
  CrowdSheet sheet = poses[b.pose]; CrowdBody row = now[i]; bool torn = b.part >= 0, laid = !torn && sheet.body.y < -1.5; uint way = ((uint(row.yaw) + 8) >> 4) & 15;
  o.armour = row.metal >> 24 ? uint2(cloth[(row.metal >> 24) & 15].x, cloth[row.metal >> 28].x) : uint2(STEEL);
  uint foff = sheet.offset; bool fine = false; if (laid) fine = sheet.close.w != 0; else if (!torn && sheet.close.w != 0) { uint fv = ways[b.pose * 16 + way]; if (fv != ~0u) { fine = true; foff = fv; } }
  uint fsz = fine ? sheet.close.y : sheet.size, fft = fine ? sheet.close.z : sheet.foot; float step = (fine ? C.step.y * 0.5 : C.step.y) * b.big;
  float pixel = C.step.z, tall = (torn ? 40 * b.big : b.height) * 5.5 / TEXELS / pixel; if (laid) tall = 28 * b.big * 5.5 / TEXELS / pixel; bool small = tall < (laid ? 7 : 5) || (torn || laid ? sheet.record == 0 && sheet.close.w == 0 : foff == ~0u);
  if ((laid && !small) != (piece >= 0)) return o;
  // A shot throws the shoulder back for a moment.
  if (row.posture == 3 && row.phase && !torn) { float w = float(row.yaw) * M_PI_F / 128; b.foot.xy -= float2(cos(w), sin(w)) * (float(row.phase) / 255 * 1.4); }
  float2 c = projectWorld(b.foot), q0, q1; if (small) tall = b.height * 5.5 / TEXELS / pixel;
  o.big = b.big; o.tint = row.tint; o.metal = row.metal ? row.metal : STEEL; o.shine = uint(row.glow) | uint(row.edge) << 8; o.foot = b.foot; o.cloth = b.cloth; o.first = ~0u; o.lit = 1; o.hurt = row.flags; o.blood = b.blood; o.record = fine ? sheet.close.w : sheet.record; o.grain = fine ? 0.5 : 1; o.seed = i * 7919 + row.look; o.part = b.part; o.body = sheet.body; o.root = fft; o.cling = !torn && ((b.cloth.x >> 26) & 1) ? i + 1 : 0;
  if (small) { float2 q = floor(crowdPixel(c, F)); if (((b.cloth.x >> 25) & 1) && !torn) { float wide = max(2.0, round(tall * 1.3)), high = max(1.0, round(tall * 0.55)); q0 = q - float2(round(wide * 0.5), high); q1 = q + float2(round(wide * 0.5), 0); } else { q0 = q - float2(0, max(1.0, round(tall))); q1 = q + float2(max(1.0, round(tall * 0.3)), 0); } }
  else if (torn) { float w = float(row.yaw) * M_PI_F / 128, f = float(row.phase) * M_PI_F / 128, r = (b.part == 5 ? 17 : b.part == 0 ? 7 : 10) * 7.8 / TEXELS * b.big; o.turn = float2(cos(w), sin(w)); o.tumble = float2(cos(f), sin(f)); o.first = 0; float2 m = c - float2(0, 3 * 5.5 / TEXELS); q0 = floor(crowdPixel(m - r, F)); q1 = ceil(crowdPixel(m + r, F)); }
  else if (laid) { float w = float(row.yaw) * M_PI_F / 128; o.turn = float2(cos(w), sin(w)); o.first = 0; o.part = LAID + int(row.health); o.size = uint(piece); if (row.flags & 63 & GONE_WITH[piece]) return o;
    device const float4* r = T + PIECES * 2 + (int(row.health) * PIECES + piece) * 3; device const float4* B = T + PIECES * 2 + 256 * PIECES * 3 + piece * 2; float3 lo = B[0].xyz, hi = B[1].xyz;
    if (piece >= 11 && manyCoats(b.cloth.x) && crowdHash(o.seed + 311) < 0.65) return o; // most people had nothing with them
    if (piece >= 11) { float4 box = float4(uint4(sheet.size, sheet.size >> 8, sheet.size >> 16, sheet.size >> 24) & 255) - 64; lo = max(lo, float3(box.xz, 0)); hi = min(hi, float3(box.yw, float(sheet.foot))); if (hi.y - lo.y < (piece == 11 ? 2.9 : 2.7) + 0.4) return o; } // no more than the hands reach over
    o.start = float3(r[0].w, r[1].w, r[2].w); float3 X = turnBack(float3(1, 0, 0), o.turn), Y = turnBack(float3(0, 1, 0), o.turn), D = turnBack(float3(-1, -1, -RISE), o.turn);
    o.alongX = float3(dot(r[0].xyz, X), dot(r[1].xyz, X), dot(r[2].xyz, X)); o.alongY = float3(dot(r[0].xyz, Y), dot(r[1].xyz, Y), dot(r[2].xyz, Y)); o.along = float3(dot(r[0].xyz, D), dot(r[1].xyz, D), dot(r[2].xyz, D)); o.along = select(o.along, float3(1e-6), abs(o.along) < 1e-6);
    o.alongX /= b.big; o.alongY /= b.big; o.along /= b.big;
    o.start -= float3(r[0].z, r[1].z, r[2].z) * (o.foot.z / b.big); q0 = 1e9; q1 = -1e9; for (uint k = 0; k < 8; k++) { float3 q = float3(k & 1 ? hi.x : lo.x, k & 2 ? hi.y : lo.y, k & 4 ? hi.z : lo.z) - float3(r[0].w, r[1].w, r[2].w), p = (r[0].xyz * q.x + r[1].xyz * q.y + r[2].xyz * q.z) * b.big;
      float2 at = projectWorld(b.foot + float3(o.turn.x * p.x - o.turn.y * p.y, o.turn.y * p.x + o.turn.x * p.y, p.z)); q0 = min(q0, at); q1 = max(q1, at); }
    q0 = floor(crowdPixel(q0 - step, F)); q1 = ceil(crowdPixel(q1 + step, F)); }
  else { uint w = fsz & 0xFFFF, h = fsz >> 16; float t = float(way) * M_PI_F / 8; o.turn = float2(cos(t), sin(t)); o.first = fine ? foff : foff + way * w * h; o.size = fsz;
    o.cell0 = int2(floor(c / step)) - int2(fft & 0xFFFF, fft >> 16); q0 = floor(crowdPixel(float2(o.cell0) * step, F)); q1 = ceil(crowdPixel(float2(o.cell0 + int2(w, h)) * step, F));
    if (row.stands && sheet.body.y > 0 && !(row.flags & 63) && tall >= 12 && !(b.cloth.x & OWN_LEGS)) {
      float yaw = float(row.yaw) * M_PI_F / 128; o.heading = float2(cos(yaw), sin(yaw)); o.walks = 1;
      Legs g = planted(i, row, b, C, before, o.heading); o.left = g.left; o.right = g.right; o.kneeL = g.kneeL; o.kneeR = g.kneeR; o.hip = g.hip;
      int up = int(round((g.hip - sheet.body.y) * b.big * 5.5 / TEXELS / step)); o.raised = float(up) * step * TEXELS / 5.5; o.cell0.y -= up;
      float3 ends[5] = {g.left, g.right, g.kneeL, g.kneeR, float3(0, 0, g.hip)}; float2 lo = 1e9, hi = -1e9; for (uint k = 0; k < 5; k++) { float2 at = projectWorld(b.foot + float3(o.heading.x * ends[k].x - o.heading.y * ends[k].y, o.heading.y * ends[k].x + o.heading.x * ends[k].y, ends[k].z) * b.big); lo = min(lo, at); hi = max(hi, at); }
      o.legs = float4(lo - 4.5 * b.big * 5.5 / TEXELS, hi + 4.5 * b.big * 5.5 / TEXELS); q0 = floor(min(crowdPixel(float2(o.cell0) * step, F), crowdPixel(o.legs.xy, F))); q1 = ceil(max(crowdPixel(float2(o.cell0 + int2(w, h)) * step, F), crowdPixel(o.legs.zw, F))); } }
  if (any(q1 < 0) || any(q0 > C.target.xy)) return o;
  // The floor under the feet already knows whether the sun reaches it.
  int2 at = int2(floor((c - F.cam.xy) / F.cam.z)); Ray under = {0, 0, -1e9, 0}; if (all(at >= F.origin.xy) && all(at < F.origin.xy + int2(C.target.xy) * F.origin.z)) under = seenAt(uint2(at), F, rays, layer, tiles);
  if (abs(under.s * RISE - b.foot.z) < 8) o.lit = (under.info & LIT) ? 1 : 0;
  // Far away a body is one flat colour, lit once.
  if (small) { float3 coat = rgbOf(b.cloth.x); if (C.step.w > 0 && manyCoats(b.cloth.x)) coat = mix(coat, quietCoat(b.cloth.x), C.step.w);
    if (row.tint >> 24) coat = dyed(coat, row.tint);
    Surface m = {mix(coat, rgbOf(b.blood), torn ? 0.8 : float((row.flags >> 8) & 15) / 24), 0, normalize(float3(0.5, -0.3, 0.8)), 0, 0, float(row.glow) / 255, false};
    o.flat_ = haze(shade(m, sky, 0, 1, int2(0), b.foot + float3(0, 0, b.height * 0.7), S.lamps, crowdLamps(c, F, S), o.lit, false), b.foot.z, int2(0), sky);
    if ((b.cloth.x >> 25) & 1) { if (torn) o.flat_ *= 0.62; else o.flat_ = mix(mix(o.flat_, float3(dot(o.flat_, float3(0.3, 0.59, 0.11))), 0.4) * 0.6, float3(96, 52, 46), 0.2); } // mounds of the fallen, well below those on their feet
    o.flat_ = mix(o.flat_, float3(110, 117, 142), 0.85 * sky.air.x * (1 - float(max(row.glow, row.edge)) / 255)); } // after dark everyone is nearly one soft tone, see crowdBody
  o.at = crowdClip(mix(q0, q1, float2(v & 1, v >> 1)), C); return o; }

vertex CrowdV crowdCorner(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const CrowdBody* before [[buffer(2)]], device const CrowdBody* now [[buffer(3)]], constant CrowdView& C [[buffer(4)]],
                          device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]], device const ushort* outfit [[buffer(8)]], device const uint4* entries [[buffer(9)]], device const uint2* builds [[buffer(10)]],
                          device const CrowdSheet* poses [[buffer(11)]], device const uint2* cloth [[buffer(12)]], constant SkyTable& sky [[buffer(13)]], device const uint* ways [[buffer(14)]], device const float4* T [[buffer(15)]]) { return crowdSet(v, i, -1, F, S, before, now, C, rays, layer, tiles, outfit, entries, builds, poses, cloth, sky, ways, T); }
// A corpse, every piece in a square of its own: together they cover little more than the body does.
vertex CrowdV corpseCorner(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const CrowdBody* before [[buffer(2)]], device const CrowdBody* now [[buffer(3)]], constant CrowdView& C [[buffer(4)]],
                          device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]], device const ushort* outfit [[buffer(8)]], device const uint4* entries [[buffer(9)]], device const uint2* builds [[buffer(10)]],
                          device const CrowdSheet* poses [[buffer(11)]], device const uint2* cloth [[buffer(12)]], constant SkyTable& sky [[buffer(13)]], device const uint* ways [[buffer(14)]], device const float4* T [[buffer(15)]], device const uint* rows [[buffer(16)]]) { uint k = v % 6; return crowdSet(k < 3 ? k : k - 2, rows[i], int(v / 6), F, S, before, now, C, rays, layer, tiles, outfit, entries, builds, poses, cloth, sky, ways, T); }

struct CrowdP { float4 colour [[color(0)]]; float depth [[depth(any)]]; };
// Blood on a figure sticks to its own texels, so it walks with them: up to three wounds, the first in the chest, wider the worse it is, and a few specks. The rest of the figure stays clear.
static inline bool bloodied(float3 q, uint hurt, uint seed, float4 body) { float level = float((hurt >> 8) & 15) / 15; if (level == 0) return false; int3 b = int3(floor(q)); bool lies = body.y < 0;
  float ragged = crowdHash(uint(b.x * 73856093 + b.y * 19349663 + b.z * 83492791)); if (ragged < 0.02 + 0.08 * level) return true;
  for (uint i = 0; i < 1 + uint(level * 2.9); i++) { float u = crowdHash(seed + i * 977), v = crowdHash(seed + i * 977 + 5) * 8 - 4, along = i == 0 ? (lies ? 2.5 : (body.y + body.z) / 2) : lies ? mix(-15.0, 13.0, u) : mix(5.0, body.x * 0.85, u);
    if (length(float2((lies ? q.x : q.z) - along, q.y - v)) < (2.2 + 2.6 * level) * (0.6 + 0.6 * ragged)) return true; }
  return false; }
static inline float3 rawFlesh(float3 q, uint blood) { float n = crowdHash(uint(int(floor(q.x)) * 73856093 + int(floor(q.y)) * 19349663 + int(floor(q.z)) * 83492791)); return n > 0.82 ? float3(226, 208, 180) : rgbOf(blood) * (n > 0.4 ? 1.12 : 0.7) + float3(14, 0, 2); }
// The contact shadow of a body hanging on a wall lies in the cells beside its outline: one on either side, a second away from the sun, from the feet to the chest.
constant float CLING_DARK = 0.35, CLING_TALL = 0.7, CLING_REACH = 11; // how much of the wall's light is lost | part of the body's height | texels from the body to its wall
static inline bool clingShade(CrowdV in, int2 l, int size, float step, float2 pp, float near, constant Frame& F, device const uint2* sheets) {
  float up = float(int(in.root >> 16) - l.y) * step; if (up < 0 || up > in.body.x * CLING_TALL * 5.5 / TEXELS) return false;
  float ahead = dot(groundOf(pp) + near - in.foot.xy, in.turn); if (ahead < 0 || ahead > CLING_REACH) return false;
  int w = int(in.size & 0xFFFF), away = F.sunRay.w > 0 ? (F.sunRay.x > F.sunRay.y ? -1 : 1) : 0;
  for (int k = -2; k <= 2; k++) { if (k == 0 || (abs(k) == 2 && k != 2 * away)) continue;
    for (int j = 0; j < size; j++) { int x = l.x - k * size + (k > 0 ? j : -j); if (x >= 0 && x < w && (sheets[in.first + uint(l.y * w + x)].y >> 31)) return true; } }
  return false; }
static inline uint2 pixel(uint2 attr) { return uint2(attr.x, ((attr.y >> 16) & 255) << 20); } // what the sheet would hold for a voxel found on the spot, less its place
constant bool CORPSES [[function_constant(20)]]; // compiled twice: a program for corpses alone is far quicker
fragment CrowdP crowdBody(CrowdV in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const uint2* sheets [[buffer(2)]], constant CrowdView& C [[buffer(4)]], device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]], device const float4* laid [[buffer(9)]], constant SkyTable& sky [[buffer(13)]]) {
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); float near = CORPSES ? 0 : seenAt(P, F, rays, layer, tiles).s; CrowdP o; float2 pp = (in.at.xy * float(F.origin.z) + float2(F.origin.xy)) * F.cam.z + F.cam.xy;
  if (!CORPSES && in.first == ~0u) { float s = in.foot.z / RISE + (projectWorld(in.foot).y - pp.y) * TEXELS / 6.8; if (near > s + 6) discard_fragment(); 
    // After dark a far body is laid thinly over what it stands on, so it is a shade lighter than lawn and road alike: a group reads as people, and nobody is a hole or a spark.
    o.colour = float4(in.flat_ / 255, 1 - 0.6 * sky.air.x); o.depth = crowdDepth(s); return o; }
  bool close = in.grain < 1; float big = in.big, own = close ? C.step.y * 0.5 : C.step.y, step = own * big; int2 c = int2(floor(pp / C.step.y)), l = int2(floor(pp / step)) - in.cell0; uint2 a = 0; float s = 0; float3 n = float3(0, 0, 1), at = 0; bool raw = false; Found f; device const Model& M = S.models[in.record];
  bool torn = !CORPSES && in.part >= 0, walks = !CORPSES && in.walks, rim = false; uint leg = 0;
  if (CORPSES) { float2 mid = (floor(pp / step) + 0.5) * step; float2 g = groundOf(mid) - in.foot.xy; float3 e;
    if (!corpse(M, S, in.start + in.alongX * g.x + in.alongY * g.y, in.along, in.hurt & 63, laid, in.part - LAID, int(in.size), f, raw, at, e, in.grain)) discard_fragment(); s = -f.t; near = seenAt(P, F, rays, layer, tiles).s; a = pixel(crowdAttr(M, S, f)); n = float3(in.turn.x * e.x - in.turn.y * e.y, in.turn.y * e.x + in.turn.x * e.y, e.z); }
  else if (torn) { // A part on its own turns freely, so it is traced here, a few hundred pixels at a time.
    float4 B = in.body; float3 middle = in.part == 0 ? float3(1, 0, B.z + 3) : in.part == 5 ? float3(B.w, 0, B.y + 7) : in.part < 3 ? float3(B.w + 1, in.part == 1 ? -4 : 4, (B.y + B.z) / 2) : float3(0, in.part == 3 ? -2 : 2, B.y / 2);
    float2 mid = (float2(c) + 0.5) * C.step.y; float3 o3 = turnBack(float3(groundOf(mid), 0) - in.foot - float3(0, 0, 3 * big), in.turn) / big, d3 = turnBack(float3(-1, -1, -RISE), in.turn) / big; float2 t = in.tumble;
    o3 = float3(t.x * o3.x - t.y * o3.z, o3.y, t.y * o3.x + t.x * o3.z) + middle; d3 = float3(t.x * d3.x - t.y * d3.z, d3.y, t.y * d3.x + t.x * d3.z);
    if (!carve(M, S, o3, d3, 0, in.part, B, f, raw, in.grain)) discard_fragment(); s = -f.t; at = o3 + d3 * (f.t + 0.02); a = pixel(crowdAttr(M, S, f)); float3 e = f.face == 1 ? float3(-sign(d3.x), 0, 0) : f.face == 2 ? float3(0, -sign(d3.y), 0) : float3(0, 0, -sign(d3.z));
    e = float3(t.x * e.x + t.y * e.z, e.y, -t.y * e.x + t.x * e.z); n = float3(in.turn.x * e.x - in.turn.y * e.y, in.turn.y * e.x + in.turn.x * e.y, e.z); }
  else { int w = int(in.size & 0xFFFF), h = int(in.size >> 16); bool off = any(l < 0) || l.x >= w || l.y >= h; if (off && !walks) discard_fragment(); float4 rot = float4(in.turn, 0, 0); float3 o3 = 0;
    // The sheet stands on the same lattice as its cells (half a one close up), so nothing shifts when the finer figure takes over.
    int2 root = int2(in.root & 0xFFFF, in.root >> 16); bool cut = (in.hurt & 63) && in.record != 0;
    if (cut || (in.hurt & 0xF00)) o3 = turnBack(float3(groundOf((float2(l) + 0.5 - float2(root)) * own + float2(250, 30)), 0), in.turn);
    if (walks) { if (!off) a = sheets[in.first + uint(l.y * w + l.x)]; bool found = a.y >> 31; float3 d3 = turnBack(float3(-1, -1, -RISE), in.turn);
      // The legs drawn on the sheet itself are left out: what hides behind them lies lower still, so nothing of the body is missed.
      if (found) { s = (float(a.y & 0xFFFF) - 32768) / 4; o3 = turnBack(float3(groundOf((float2(l) + 0.5 - float2(root)) * own + float2(250, 30)), 0), in.turn); at = o3 - s * d3; found = at.z >= in.body.y - 1 || (abs(at.y) >= 3 && at.z >= 3); n = crowdFace((a.y >> 16) & 3, in.turn); at -= turnBack(n, in.turn) * 0.3; s = s * big + in.raised / RISE; }
      if (all(pp >= in.legs.xy) && all(pp <= in.legs.zw)) { Legs g = {in.left, in.right, in.kneeL, in.kneeR, in.hip}; float t; float3 e = 0; uint got; float2 mid = (floor(pp / step) + 0.5) * step; d3 = turnBack(float3(-1, -1, -RISE), in.heading);
        // From the body's own height, as the sheet is: `s` gets the rest of the way below.
        float3 low = float3(in.foot.xy - in.foot.z / RISE, 0), lo3 = turnBack(float3(groundOf(mid), 0) - low, in.heading) / big;
        if (onLegs(lo3, d3, g, in.cloth.y & 0xFFFFFF, t, e, got) && (!found || -t * big > s)) { found = true; leg = got; s = -t * big; a.x = leg; at = lo3 + d3 * t; n = float3(in.heading.x * e.x - in.heading.y * e.y, in.heading.y * e.x + in.heading.x * e.y, e.z);
          // The dark outline on the side away from the light: nothing of the legs in the next cell to the right or below.
          for (int k = 0; k < 2 && !rim; k++) { float t2; float3 n2; uint got2; rim = !onLegs(turnBack(float3(groundOf(mid + (k ? float2(0, step) : float2(step, 0))), 0) - low, in.heading) / big, d3, g, 1, t2, n2, got2); } } }
      if (!found) discard_fragment(); }
    else if (cut) { float3 d3 = toModel(float3(-1, -1, -RISE), rot); if (!carve(M, S, o3, d3, in.hurt & 63, -1, in.body, f, raw, in.grain)) discard_fragment(); s = -f.t * big; at = o3 + d3 * (f.t + 0.02); a = pixel(crowdAttr(M, S, f)); n = crowdFace(f.face, in.turn); }
    else { a = sheets[in.first + uint(l.y * w + l.x)]; 
      if (!(a.y >> 31)) { if (!in.cling || !clingShade(in, l, close ? 2 : 1, step, pp, near, F, sheets)) discard_fragment();
        // Behind every body, and each row a hair deeper than the last, so that shadows never add up.
        o.colour = float4(0, 0, 0, CLING_DARK); o.depth = crowdDepth(near - 1) + float(in.cling) * 6e-8; return o; }
      s = (float(a.y & 0xFFFF) - 32768) / 4; n = crowdFace((a.y >> 16) & 3, in.turn); if (in.hurt & 0xF00) at = o3 - s * turnBack(float3(-1, -1, -RISE), in.turn) - turnBack(n, in.turn) * 0.3; s *= big; }
    s += in.foot.z / RISE; }
  if (near > s + (torn ? 3 : CORPSES ? 1.5 : 0.5)) discard_fragment();
  uint paint = a.x & 0xFFFFFF, key = leg ? 0 : in.part >= 0 || (in.hurt & 63) ? (paint == COAT ? 1 : paint == TROUSERS ? 2 : paint == METAL ? 3 : 0) : (a.y >> 18) & 3;
  float3 rgb = key ? rgbOf(key == 1 ? in.cloth.x : key == 2 ? in.cloth.y : in.metal) : rgbOf(paint == 0xFC00FC ? in.armour.x : paint == 0xFB00FB ? in.armour.y : a.x);
  float glow = float(in.shine & 255) / 255; if ((in.cloth.x & SHINES) && !leg) glow = max(glow, float((a.y >> 20) & 255) / 255); float ao = leg ? 0 : float(a.x >> 28) * 17;
  // One tone from head to knee, lit from one side, on dark feet.
  if (C.step.w > 0 && manyCoats(in.cloth.x)) { bool feet = !CORPSES && in.part < 0 && in.body.y > 0 && (projectWorld(in.foot).y - pp.y) * TEXELS / 5.5 < 0.22 * in.body.x;
    rgb = mix(rgb, quietCoat(in.cloth.x) * (feet ? 0.5 : 1), 0.88 * C.step.w); n = normalize(mix(n, float3(0.5, -0.3, 0.8), 0.75 * C.step.w)); ao *= 1 - C.step.w; }
  if (in.tint >> 24) rgb = dyed(rgb, in.tint);
  if (raw) rgb = rawFlesh(at, in.blood); else if (bloodied(at, torn ? max(in.hurt, 0x500u) : in.hurt, in.seed, in.body)) rgb = rgbOf(in.blood) * (crowdHash(uint(int(at.x) * 31 + int(at.z) * 57)) * 0.3 + 0.8);
  if (torn) { rgb = mix(rgb, float3(dot(rgb, float3(0.3, 0.59, 0.11))), 0.35) * (raw ? 0.72 : 0.6); n = normalize(n + float3(0, 0, 1)); } // torn parts step back behind those on their feet
  else if ((in.cloth.x >> 25) & 1) { rgb = mix(rgb, float3(dot(rgb, float3(0.3, 0.59, 0.11))), 0.45) * (raw ? 0.7 : 0.58); n = normalize(n + float3(0, 0, 1)); } // a body at rest has lost its colour and lies in the shade of those on their feet
  else if (leg) { if (rim) rgb *= 0.5; }
  else if (!raw) { int w = int(in.size & 0xFFFF), h = int(in.size >> 16); if (l.x + 1 >= w || l.y + 1 >= h || !(sheets[in.first + uint(l.y * w + l.x + 1)].y >> 31) || !(sheets[in.first + uint((l.y + 1) * w + l.x)].y >> 31)) rgb *= 0.5; } // only the living have a dark outline, on the side away from the light, so one stands out from the next in a crush
  if (((in.cloth.x >> 24) & 1) && !CORPSES && !leg && in.part < 0 && !raw && (l.x == 0 || l.y == 0 || !(sheets[in.first + uint(l.y * int(in.size & 0xFFFF) + l.x - 1)].y >> 31) || !(sheets[in.first + uint((l.y - 1) * int(in.size & 0xFFFF) + l.x)].y >> 31))) rgb = mix(rgb, float3(236, 255, 196), 0.5);
  if ((in.shine >> 8) && !CORPSES && in.part < 0) { int w = int(in.size & 0xFFFF), h = int(in.size >> 16); bool inside = true;
    for (int k = 0; k < 4 && inside; k++) { int2 q = l + int2(k == 0 ? -1 : k == 1 ? 1 : 0, k == 2 ? -1 : k == 3 ? 1 : 0); inside = all(q >= 0) && q.x < w && q.y < h && (sheets[in.first + uint(q.y * w + q.x)].y >> 31); }
    if (!inside && !leg) { rgb = mix(rgb, float3(255, 238, 190), float(in.shine >> 8) / 255); glow = max(glow, float(in.shine >> 8) / 255); } }
  Surface m = {rgb, raw || leg ? 0 : min((a.x >> 24) & 15, 8u), n, raw ? 0 : ao, 0, raw ? 0 : glow, false};
  float3 p = float3(groundOf(pp), 0) + s * float3(1, 1, RISE); float3 seen = shade(m, sky, 0, 1, c, p, S.lamps, crowdLamps(pp, F, S), in.lit, false);
  // After dark the moon draws a thin cold line along the top and its own side of whoever is up, at least a pixel wide. What a lamp lights better stays as it is.
  if (sky.air.x > 0 && !CORPSES && !leg && in.part < 0 && !raw && glow == 0 && !((in.cloth.x >> 25) & 1)) { int w = int(in.size & 0xFFFF), r = max(close ? 2 : 1, int(ceil(C.step.z / step))), x = l.x + (sky.sun.x > sky.sun.y ? r : -r), y = l.y - r;
    if (y < 0 || !(sheets[in.first + uint(y * w + l.x)].y >> 31) || x < 0 || x >= w || !(sheets[in.first + uint(l.y * w + x)].y >> 31)) seen += max(0.0, float3(126, 158, 208) - seen) * (0.5 * sky.air.x * (1 - 0.5 * sky.air.y)); }
  o.colour = float4(haze(seen, p.z, c, sky) / 255, 1); o.depth = crowdDepth(s); return o; }

struct CrowdF { float4 at [[position]]; float3 foot [[flat]]; float2 lean [[flat]]; float r [[flat]];
  float2 turn [[flat]], span [[flat]], heading [[flat]]; float3 left [[flat]], right [[flat]], kneeL [[flat]], kneeR [[flat]];
  float hip [[flat]], belt [[flat]], big [[flat]], cell [[flat]]; uint record [[flat]], lost [[flat]]; float2 neckLean [[flat]]; };
vertex CrowdF crowdShade(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const CrowdBody* before [[buffer(2)]], device const CrowdBody* now [[buffer(3)]], constant CrowdView& C [[buffer(4)]], device const ushort* outfit [[buffer(8)]],
                         device const uint4* entries [[buffer(9)]], device const uint2* builds [[buffer(10)]], device const CrowdSheet* poses [[buffer(11)]], device const uint2* cloth [[buffer(12)]]) {
  CrowdF o = {}; o.at = float4(-2, -2, 0, 1); CrowdSpot b = crowdSpot(i, C, before, now, outfit, entries, builds, poses, cloth); if (!b.here) return o;
  if (F.sunRay.w > 1) {
    CrowdSheet sheet = poses[b.pose]; CrowdBody row = now[i]; bool laid = sheet.body.y < -1.5, piece = b.part >= 0;
    // A distant figure is itself a rectangle. Join its bottom row on precisely the same pixel grid.
    float3 base = b.foot;
    if (S.landSize.x) {
      int2 tile = clamp(int2(floor((base.xy - S.land.xy) * S.land.z)), 0, int2(S.landSize.xy) - 1);
      float2 land = S.ground[tile.y * int(S.landSize.x) + tile.x];
      base.z = min(base.z, max(land.x, land.y)); }
    float tall = b.height * 5.5 / TEXELS / C.step.z;
    if (tall < 5 && !piece && !laid) {
      float2 at = floor(crowdPixel(projectWorld(base), F));
      float wide = max(1.0, round(tall * 0.3));
      if ((b.cloth.x >> 25) & 1) { wide = 2 * round(max(2.0, round(tall * 1.3)) * 0.5); at.x -= wide / 2; }
      o.at = crowdClip(at + float2(v & 1, v >> 1) * float2(wide, 1), C); o.at.z = 0.9;
      o.foot = base; o.r = b.foot.z - base.z; return o; }
    float yaw = float(row.yaw) * M_PI_F / 128, t = laid || piece ? yaw : float((uint(row.yaw) + 8) >> 4) * M_PI_F / 8;
    o.turn = float2(cos(t), sin(t)); o.big = b.big; o.foot = b.foot; o.belt = sheet.body.y;
    o.cell = max(C.step.y * b.big, C.step.z);
    o.record = laid || piece ? 0 : sheet.record;
    o.lost = piece ? 0 : row.flags & 63; o.neckLean = sheet.body.zw;
    o.span = float2(sheet.close.x & 65535, sheet.close.x >> 16) / 8;
    if (laid) o.span = float2(17, 7); else if (piece) o.span = float2(5, 4);
    else if (!sheet.close.x) o.span = float2(5);
    if (row.stands && o.belt > 0 && !piece && !(row.flags & 63) && b.height * 5.5 / TEXELS >= 12 * C.step.z && !(b.cloth.x & OWN_LEGS)) {
      o.heading = float2(cos(yaw), sin(yaw)); Legs g = planted(i, row, b, C, before, o.heading);
      o.left = g.left; o.right = g.right; o.kneeL = g.kneeL; o.kneeR = g.kneeR; o.hip = g.hip; }
    // Bound the receiver, not the foot plane. Airborne bodies can be many storeys above it.
    float drop = b.foot.z - base.z;
    o.r = drop / b.big;
    float2 a = projectWorld(base), end = projectWorld(base - float3(F.sunRay.xy * (b.height + min(drop, 18.0)), 0));
    float radius = (length(o.span) + 4) * b.big;
    float2 pad = float2(radius * 7.8 + 90, radius * 4.9 + 108) / TEXELS;
    float2 q0 = crowdPixel(min(a, end) - pad, F), q1 = crowdPixel(max(a, end) + pad, F);
    q0.y = min(q0.y, crowdPixel(projectWorld(b.foot) - pad, F).y);
    if (any(q1 < 0) || any(q0 > C.target.xy)) return o;
    o.at = crowdClip(mix(floor(q0), ceil(q1), float2(v & 1, v >> 1)), C); o.at.z = 0.9; return o; }
  if (poses[b.pose].body.y < 0 && b.part < 0) b.height = 14; o.foot = b.foot; o.r = b.height * 0.17; o.lean = -F.sunRay.xy * b.height; float2 c0 = projectWorld(b.foot), c1 = projectWorld(b.foot + float3(o.lean, 0)), pad = float2(o.r * 7.8, o.r * 4.9) / TEXELS, q0 = crowdPixel(min(c0, c1) - pad, F), q1 = crowdPixel(max(c0, c1) + pad, F);
  if (any(q1 < 0) || any(q0 > C.target.xy)) return o; o.at = crowdClip(mix(q0, q1, float2(v & 1, v >> 1)), C); o.at.z = 0.9; return o; }
// Two flat tones with a hard edge, as the rest of the picture is drawn.
static inline float contactTone(float2 d) { float r = dot(d, d); return r < 0.45 ? 1 : r < 1 ? 0.5 : 0; }
static inline float soleShade(float3 q, float3 sole) {
  return contactTone((q.xy - sole.xy - float2(0.5, 0)) / float2(4.6, 3.3)) * (1 - ramp(1, 7, abs(q.z - sole.z))); }

// Cast from the actual receiver back into this pose. One depth for both contact and cast,
// so a herd never gets darker with each animal that walks over a pixel.
fragment float4 crowdFoot(CrowdF in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]], constant SkyTable& sky [[buffer(13)]]) {
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); Ray under = seenAt(P, F, rays, layer, tiles);
  if (F.sunRay.w > 1) {
    if (under.s < -1e8) discard_fragment();
    if (in.cell == 0) {
      if (under.s * RISE > in.foot.z + 6) discard_fragment();
      return float4(0.025, 0.054, 0.14, ((under.info & LIT) ? 0.36 : 0.22) / (1 + in.r / 150)); }
    float2 pp = projectedOf(P, F), mid = (floor(pp / in.cell) + 0.5) * in.cell;
    float3 p = float3(groundOf(mid), 0) + under.s * float3(1, 1, RISE);
    float3 rel = (p - in.foot) / in.big, q = turnBack(rel, in.turn);
    // A lower receiver on a hillside does not make a grounded animal airborne.
    float gap = max(0.0, -rel.z), air = ramp(4, 30, min(gap, in.r));
    float2 axes = max(float2(3.5), in.span * float2(0.86, 0.84) + 1.6);
    float3 walk = turnBack(rel, in.heading);
    // On two legs the soles touch, not the body: an oval under it would read as a second, round shadow.
    float contact = in.hip > 0 ? max(soleShade(walk, in.left), soleShade(walk, in.right)) : contactTone(q.xy / axes) * (1 - ramp(1, 10, abs(q.z)));
    float4 body = float4(0, in.belt, in.neckLean);
    if (in.lost && missingPart(float3(q.xy, 0), in.lost, body) >= 0) contact = 0;
    bool sunny = under.info & LIT;
    float amount = contact * (sunny ? 0.48 : 0.30);
    // Keep a bird's landing point readable rather than sending it a whole hill away at dusk.
    float3 ray = turnBack(F.sunRay.xyz, in.turn);
    ray.xy *= 1 - air;
    float3 o = q + ray * gap; o.xy *= 1 + 0.42 * air;
    bool hit = false;
    if (sunny || air > 0) {
      if (in.record) {
        device const Model& m = S.models[in.record]; Found f;
        float low = 0;
        if (in.hip > 0) {
          Legs legs = {in.left, in.right, in.kneeL, in.kneeR, in.hip}; float u; float3 n; uint colour;
          hit = onLegs(walk, turnBack(F.sunRay.xyz, in.heading), legs, 1, u, n, colour) && u >= -0.5;
          o.z += in.belt - in.hip; low = max(0.0, in.belt - 1 - o.z); }
        if (in.lost) {
          bool raw;
          hit = carve(m, S, o, ray, in.lost, -1, body, f, raw, 1, low);
        } else if (!hit) hit = walkModel(m, S, o / m.origin.w - m.origin.xyz, ray / m.origin.w, low, 1e9, f);
      } else if (!in.lost && q.z < 4) { float2 d = (o.xy + ray.xy * 3) / axes; hit = dot(d, d) <= 1; }
      if (hit) {
        float cast = mix(F.ink.w, max(0.21, F.ink.w * 0.92) / (1 + gap / 350), air);
        amount = max(amount, sunny ? cast : cast * 0.65); }
    }
    if (amount < 0.01) discard_fragment();
    return float4(mix(float3(0.025, 0.054, 0.14), float3(0.008, 0.024, 0.088), sky.air.x), amount); }
  if (!(under.info & LIT)) discard_fragment();
  float3 p = float3(groundOf(projectedOf(P, F)), 0) + under.s * float3(1, 1, RISE); if (abs(p.z - in.foot.z) > 8) discard_fragment();
  float2 d = p.xy - in.foot.xy, l = in.lean; float t = saturate(dot(d, l) / max(1.0, dot(l, l))); if (length(d - l * t) > in.r * (1 - 0.4 * t)) discard_fragment(); return float4(F.ink.xyz / 255, F.ink.w); }
