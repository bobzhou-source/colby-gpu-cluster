#include "Layout.h"
// The crowd: one quad per body over the finished picture, tested against the kept rays. Nothing is traced again for a body that walks.
struct CrowdBody { short x, y, z; uchar yaw, phase, kind, posture; ushort look; uchar health, generation; ushort flags; }; // 16 bytes, see Contract.swift
struct CrowdSheet { uint offset, size, foot; float height; };              // first cell, ~0 = not traced yet | width, height << 16 | foot cell | texels
struct CrowdOrder { uint record, offset, size, foot; float cell; float pad0, pad1, pad2; float4 pad3; };
struct CrowdView { float4 step; float4 target; uint4 counts; };            // blend, sheet cell, device pixel in projected units | target pixels | rows before, rows now
constant uint COAT = 0xFF00FE, TROUSERS = 0xFE00FF;

static inline float3 crowdFace(uint face, float2 turn) { if (face == 3) return float3(0, 0, 1); float3 l = turnBack(float3(1, 1, 0), turn), n = face == 1 ? float3(sign(l.x), 0, 0) : float3(0, sign(l.y), 0); return float3(turn.x * n.x - turn.y * n.y, turn.y * n.x + turn.x * n.y, 0); }
static inline uint2 crowdLamps(float2 pp, constant Frame& F, device const Scene& S) { int2 b = int2(floor((pp - F.bins.xy) * F.bins.z)); if (any(b < 0) || b.x >= int(F.size.z) || b.y >= int(F.size.w)) return 0; uint k = b.y * F.size.z + b.x; return uint2(S.lampStart[k], S.lampStart[k + 1]); }

// One pose from 16 sides. A cell: colour 24 | material 4 | occlusion 4, then depth from the foot in quarter texels 16 | face 2 | cloth 2 | found.
kernel void crowdSheet(device const Scene& S [[buffer(1)]], device uint2* sheets [[buffer(2)]], constant CrowdOrder& O [[buffer(3)]], uint3 g [[thread_position_in_grid]]) {
  float t = float(g.z) * M_PI_F / 8; float4 rot = float4(cos(t), sin(t), 0, 0); float2 pp = (float2(g.xy) + 0.5 - float2(O.foot & 0xFFFF, O.foot >> 16)) * O.cell + float2(250, 30);
  device const Model& m = S.models[O.record]; float voxel = m.origin.w; Found f = {1e9, 0, 0, 0, 0}; uint2 o = 0;
  if (walkModel(m, S, toModel(float3(groundOf(pp), 0), rot) / voxel - m.origin.xyz, toModel(float3(-1, -1, -RISE), rot) / voxel, -1e9, 1e9, f)) {
    device const Brick& b = S.bricks[f.brick]; uint word = f.cell.z * 2 + (f.cell.y >> 2), bit = 1u << uint((f.cell.y & 3) * 8 + f.cell.x), rank = 0;
    if (!(b.flags & 1)) { for (uint i = 0; i < word; i++) rank += popcount(b.open[i]); rank += popcount(b.open[word] & (bit - 1)); }
    uint a = (!(b.open[word] & bit) ? S.attrs[m.base.y] : (b.flags & 2) ? S.attrs[b.base + rank] : m.base.w ? S.attrs[m.base.y + S.indices[m.base.z + b.base + rank]] : S.attrs[m.base.y + b.base + rank]).x;
    uint paint = a & 0xFFFFFF, key = paint == COAT ? 1 : paint == TROUSERS ? 2 : 0;
    o = uint2(a, uint(clamp(-f.t * 4 + 32768, 0.0, 65535.0)) | f.face << 16 | key << 18 | 1u << 31); }
  uint w = O.size & 0xFFFF, h = O.size >> 16; sheets[O.offset + (g.z * h + g.y) * w + g.x] = o; }

struct CrowdV { float4 at [[position]]; float3 foot [[flat]]; int2 cell0 [[flat]]; uint first [[flat]]; uint size [[flat]]; float2 turn [[flat]]; float lit [[flat]]; uint2 cloth [[flat]]; float3 flat_ [[flat]]; };
struct CrowdSpot { float3 foot; float height; uint pose; uint2 cloth; bool here; };
static inline CrowdSpot crowdSpot(uint i, constant CrowdView& C, device const CrowdBody* before, device const CrowdBody* now, device const ushort* outfit, device const uint4* entries, device const uint2* builds, device const CrowdSheet* poses, device const uint2* cloth) {
  CrowdSpot o; o.here = false; CrowdBody b = now[i]; uint k = outfit[uint(b.kind) * 16 + min(uint(b.posture), 15u)]; if (b.generation == 0 || (b.flags & 1) || k == 0) return o;
  float3 p = float3(b.x, b.y, b.z); if (C.step.x < 1 && i < C.counts.x) { CrowdBody a = before[i]; if (a.generation == b.generation) p = mix(float3(a.x, a.y, a.z), p, C.step.x); }
  uint4 e = entries[k - 1]; uint2 f = builds[e.x + (uint(b.look) >> 8) % e.y]; o.pose = f.x + (uint(b.phase) * f.y >> 8); o.cloth = cloth[e.z + (uint(b.look) & 255) % e.w];
  if (poses[o.pose].offset == ~0u && poses[f.x].offset != ~0u) o.pose = f.x; // not traced yet: the first pose of its cycle is nearer the truth than a block
  o.foot = p * (TEXELS / 64); o.height = max(poses[o.pose].height, 4.0); o.here = true; return o; }
static inline float2 crowdPixel(float2 pp, constant Frame& F) { return ((pp - F.cam.xy) / F.cam.z - float2(F.origin.xy)) / float(F.origin.z); }
static inline float4 crowdClip(float2 q, constant CrowdView& C) { return float4(q.x / C.target.x * 2 - 1, 1 - q.y / C.target.y * 2, 0.5, 1); }
static inline float crowdDepth(float s) { return clamp(0.4 - s * 2e-5, 0.0, 0.85); }

vertex CrowdV crowdCorner(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const CrowdBody* before [[buffer(2)]], device const CrowdBody* now [[buffer(3)]], constant CrowdView& C [[buffer(4)]],
                          device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]], device const ushort* outfit [[buffer(8)]], device const uint4* entries [[buffer(9)]], device const uint2* builds [[buffer(10)]],
                          device const CrowdSheet* poses [[buffer(11)]], device const uint2* cloth [[buffer(12)]], constant SkyTable& sky [[buffer(13)]]) {
  CrowdV o = {}; o.at = float4(-2, -2, 0, 1); CrowdSpot b = crowdSpot(i, C, before, now, outfit, entries, builds, poses, cloth); if (!b.here) return o;
  CrowdSheet sheet = poses[b.pose]; float2 c = projectWorld(b.foot), q0, q1; float pixel = C.step.z, tall = b.height * 5.5 / TEXELS / pixel; bool small = tall < 5 || sheet.offset == ~0u;
  o.foot = b.foot; o.cloth = b.cloth; o.first = ~0u; o.lit = 1;
  if (small) { float2 q = floor(crowdPixel(c, F)); q0 = q - float2(0, max(1.0, round(tall))); q1 = q + float2(max(1.0, round(tall * 0.3)), 0); }
  else { uint way = ((uint(now[i].yaw) + 8) >> 4) & 15, w = sheet.size & 0xFFFF, h = sheet.size >> 16; float t = float(way) * M_PI_F / 8; o.turn = float2(cos(t), sin(t)); o.first = sheet.offset + way * w * h; o.size = sheet.size;
    o.cell0 = int2(floor(c / C.step.y)) - int2(sheet.foot & 0xFFFF, sheet.foot >> 16); q0 = floor(crowdPixel(float2(o.cell0) * C.step.y, F)); q1 = ceil(crowdPixel(float2(o.cell0 + int2(w, h)) * C.step.y, F)); }
  if (any(q1 < 0) || any(q0 > C.target.xy)) return o;
  // The floor under the feet already knows whether the sun reaches it.
  int2 at = int2(floor((c - F.cam.xy) / F.cam.z)); Ray under = {0, 0, -1e9, 0}; if (all(at >= F.origin.xy) && all(at < F.origin.xy + int2(C.target.xy) * F.origin.z)) under = seenAt(uint2(at), F, rays, layer, tiles);
  if (abs(under.s * RISE - b.foot.z) < 8) o.lit = (under.info & LIT) ? 1 : 0;
  // Far away a body is one flat colour, lit once.
  if (small) { Surface m = {rgbOf(b.cloth.x), 0, normalize(float3(0.5, -0.3, 0.8)), 0, 0, 0, false}; o.flat_ = haze(shade(m, sky, 0, 1, int2(0), b.foot + float3(0, 0, b.height * 0.7), S.lamps, crowdLamps(c, F, S), o.lit, false), b.foot.z, int2(0), sky);
    o.flat_ = mix(o.flat_, float3(110, 117, 142), 0.85 * sky.air.x); } // after dark everyone is nearly one soft tone, see crowdBody
  o.at = crowdClip(mix(q0, q1, float2(v & 1, v >> 1)), C); return o; }

struct CrowdP { float4 colour [[color(0)]]; float depth [[depth(any)]]; };
fragment CrowdP crowdBody(CrowdV in [[stage_in]], constant Frame& F [[buffer(0)]], device const Scene& S [[buffer(1)]], device const uint2* sheets [[buffer(2)]], constant CrowdView& C [[buffer(4)]], device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]], constant SkyTable& sky [[buffer(13)]]) {
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); float near = seenAt(P, F, rays, layer, tiles).s; CrowdP o; float2 pp = (in.at.xy * float(F.origin.z) + float2(F.origin.xy)) * F.cam.z + F.cam.xy;
  if (in.first == ~0u) { float s = in.foot.z / RISE + (projectWorld(in.foot).y - pp.y) * TEXELS / 6.8; if (near > s + 6) discard_fragment(); 
    // After dark a far body is laid thinly over what it stands on, so it is a shade lighter than lawn and road alike: a group reads as people, and nobody is a hole or a spark.
    o.colour = float4(in.flat_ / 255, 1 - 0.6 * sky.air.x); o.depth = crowdDepth(s); return o; }
  int2 c = int2(floor(pp / C.step.y)), l = c - in.cell0; int w = int(in.size & 0xFFFF), h = int(in.size >> 16); if (any(l < 0) || l.x >= w || l.y >= h) discard_fragment();
  uint2 a = sheets[in.first + uint(l.y * w + l.x)]; if (!(a.y >> 31)) discard_fragment(); float s = (float(a.y & 0xFFFF) - 32768) / 4 + in.foot.z / RISE; if (near > s + 0.5) discard_fragment();
  uint key = (a.y >> 18) & 3; Surface m = {key ? rgbOf(key == 1 ? in.cloth.x : in.cloth.y) : rgbOf(a.x), min((a.x >> 24) & 15, 8u), crowdFace((a.y >> 16) & 3, in.turn), float(a.x >> 28) * 17, 0, 0, false};
  float3 p = float3(groundOf(pp), 0) + s * float3(1, 1, RISE); o.colour = float4(haze(shade(m, sky, 0, 1, c, p, S.lamps, crowdLamps(pp, F, S), in.lit, false), p.z, c, sky) / 255, 1); o.depth = crowdDepth(s); return o; }

struct CrowdF { float4 at [[position]]; float3 foot [[flat]]; float2 lean [[flat]]; float r [[flat]]; };
vertex CrowdF crowdShade(uint v [[vertex_id]], uint i [[instance_id]], constant Frame& F [[buffer(0)]], device const CrowdBody* before [[buffer(2)]], device const CrowdBody* now [[buffer(3)]], constant CrowdView& C [[buffer(4)]], device const ushort* outfit [[buffer(8)]],
                         device const uint4* entries [[buffer(9)]], device const uint2* builds [[buffer(10)]], device const CrowdSheet* poses [[buffer(11)]], device const uint2* cloth [[buffer(12)]]) {
  CrowdF o = {}; o.at = float4(-2, -2, 0, 1); CrowdSpot b = crowdSpot(i, C, before, now, outfit, entries, builds, poses, cloth); if (!b.here) return o;
  o.foot = b.foot; o.r = b.height * 0.17; o.lean = -F.sunRay.xy * b.height; float2 c0 = projectWorld(b.foot), c1 = projectWorld(b.foot + float3(o.lean, 0)), pad = float2(o.r * 7.8, o.r * 4.9) / TEXELS, q0 = crowdPixel(min(c0, c1) - pad, F), q1 = crowdPixel(max(c0, c1) + pad, F);
  if (any(q1 < 0) || any(q0 > C.target.xy)) return o; o.at = crowdClip(mix(q0, q1, float2(v & 1, v >> 1)), C); o.at.z = 0.9; return o; }
// Only on sunny ground at the height the body stands on. The depth test lets one shadow through per pixel.
fragment float4 crowdFoot(CrowdF in [[stage_in]], constant Frame& F [[buffer(0)]], device const Ray* rays [[buffer(5)]], device const Ray* layer [[buffer(6)]], device const ushort* tiles [[buffer(7)]]) {
  uint2 P = uint2(int2(in.at.xy) * F.origin.z + F.origin.xy); Ray under = seenAt(P, F, rays, layer, tiles); if (!(under.info & LIT)) discard_fragment();
  float3 p = float3(groundOf(projectedOf(P, F)), 0) + under.s * float3(1, 1, RISE); if (abs(p.z - in.foot.z) > 8) discard_fragment();
  float2 d = p.xy - in.foot.xy, l = in.lean; float t = saturate(dot(d, l) / max(1.0, dot(l, l))); if (length(d - l * t) > in.r * (1 - 0.4 * t)) discard_fragment(); return float4(F.ink.xyz / 255, F.ink.w); }
