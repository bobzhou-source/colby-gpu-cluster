// Memory shared by every engine shader. Core owns this file; Layout.swift mirrors it byte for byte (CoreTests check that).
// Lengths are native texels, 36 to a world unit, unless a name says otherwise. Screen maths follows the app's projection:
//   projected.x = (x - y) * 5.5 + 250,  projected.y = (x + y) * 3.4 - z * 5.5 + 30   (x, y, z in world units)
#ifndef ENGINE_LAYOUT
#define ENGINE_LAYOUT
#include <metal_stdlib>
using namespace metal;

constant float RISE = 2 * 3.4 / 5.5;        // height gained per unit walked along +x and +y toward the viewer
constant float TEXELS = 36;

// ---- G-buffer: one 16-byte record per sample, in a buffer, addressed as a torus (rayAt below) ----
struct Ray {
  uint a;                                   // colour 24 | material 4 | ambient occlusion 4 (x17 = 0...255)
  uint b;                                   // normal 16 | emission 8 | emission group 8. 0 = no voxel here: ground, water or sky
  float s;                                  // place on the view ray: hit = ground point + s * (1, 1, RISE). Larger is nearer; -1e9 = nothing
  uint info;                                // face 3 (1 x, 2 y, 3 z) | instance slot 27 | WATER | LIT
};
constant uint LIT = 0x80000000;             // the sun reaches this sample
constant uint WATER = 0x40000000;           // open water; a, b and the slot describe what it mirrors (Effects writes them)
constant uint FACE_NORMAL = 0xFFFF;         // normal field: use the face in info; otherwise octahedral 8+8 in model axes

struct Frame {                              // constants of one view, buffer(0) in every engine shader
  float4 cam;                               // projected x, y of sample (0, 0); projected units per sample; lattice cell for hard pixels, 0 = smooth
  float4 bins;                              // projected origin of the view bins, 1 / bin size; w = lightning strength applied when the picture is shown
  float4 sunRay;                            // toward the sun, per unit of height; w = 1 when there are shadows
  float4 sunCells;                          // ground origin of the direction cells, cell size, cells per side
  int4 origin;                              // absolute sample at the view's top left; z = samples per device pixel side; w = tiles per row of the torus
  uint4 size;                               // torus width and height in samples; bin columns and rows
  float4 look;                              // building shadows 0/1, outline strength, texels per sample, time in seconds
  float4 ink;                               // shadow colour 0...255, w = opacity of one shadow
};

// ---- World ----
struct Slot {                               // one instance. A slot number never changes while the instance lives
  float4 pivot;                             // world texels; w = texels per voxel of level 0
  float4 rot;                               // cos, sin of yaw; deck slope dz/dx, dz/dy
  float4 low, high;                         // bounds in world texels; high.w = index into models
  uint4 wear;                               // snow 0...15 | flags << 8 (1 solid, 2 casts, 4 outline, 8 flat, 16 catches snow, 32 deciduous); first word in lit; group count; glow colour
};
struct Model { float4 origin; uint4 dims; uint4 base; }; // origin in voxels, w = 2^level; dims in bricks, w = first grid cell; base: brick, palette, index, 1 = palette
struct Brick { uint occupied[16]; uint open[16]; uint base, flags; }; // z*2 + y/4 words, bit (y&3)*8 + x. flags 1: one attribute for all; 2: base is absolute (made by an edit)
struct Lamp { float4 point; float4 colour; float4 beam; }; // world texels, radius | rgb 0...255, strength | direction xy, slope, 1 = beam

struct Scene {                              // buffer(1) in every engine shader: pointers, so one binding carries the whole world
  device const Slot* slots; device const Model* models; device const uint* grid; device const Brick* bricks; device const uint2* attrs; device const ushort* indices;
  device const uint* viewStart; device const uint* viewList; device const float* viewNear; // instances per screen bin, nearest first
  device const uint* sunStart; device const uint* sunList;       // instances per cell along the sun
  device const uint* mirrorStart; device const uint* mirrorList; // and along the mirrored view ray
  device const uint* lampStart; device const Lamp* lamps;        // each screen bin has its own run of lamps
  device const uint* lit;                                        // one bit per emission group, per slot
  device const float2* ground;                                   // height, water surface (-1e9 = dry), both world texels, row-major
  device const uint* paint;                                      // ground colour per cell
  device const uint4* skin;                                      // what each cell is made of and what lies on it, see GroundSkin
  float4 land;                                                   // ground origin in texels, 1 / cell, its highest point
  uint4 landSize;                                                // columns, rows, 1 = `skin` holds the whole ground
};

// ---- Addressing ----
inline uint rayAt(uint2 P, constant Frame& F) { return (P.y % F.size.y) * F.size.x + P.x % F.size.x; }
// Tiles that hold movers keep composed rays in a side layer; everything else reads the kept surface.
inline Ray seenAt(uint2 P, constant Frame& F, device const Ray* kept, device const Ray* layer, device const ushort* tiles) {
  uint2 t = (P >> 4) % (F.size.xy >> 4); uint n = tiles[t.y * uint(F.origin.w) + t.x];
  return n ? layer[(n - 1) * 256 + (P.y & 15) * 16 + (P.x & 15)] : kept[rayAt(P, F)]; }
inline bool isVoxel(Ray r) { return r.b != 0 && !(r.info & WATER); }
inline uint slotOf(Ray r) { return (r.info & 0x3FFFFFFF) >> 3; }
// Sample -> projected point. With a lattice the point is the centre of its cell: that is what keeps street pixels hard.
inline float2 projectedOf(uint2 P, constant Frame& F) { float2 p = (float2(P) + 0.5) * F.cam.z + F.cam.xy; return F.cam.w > 0 ? (floor(p / F.cam.w) + 0.5) * F.cam.w : p; }
inline int2 cellOf(uint2 P, constant Frame& F) { return F.cam.w > 0 ? int2(floor(((float2(P) + 0.5) * F.cam.z + F.cam.xy) / F.cam.w)) : int2(P); }
struct Found { float t; uint brick, face, slot; int3 cell; };    // brick 0 = nothing
// Walking a model. Shared by the view and the crowd sheets.
inline bool walkBrick(device const Brick& b, float3 o, float3 d, float3 inv, float t0, float t1, int3 stepv, thread int3& cell, thread float& hit, thread uint& face) {
  int3 c = clamp(int3(floor(o + d * t0)), 0, 7);
  float3 next = (select(float3(c), float3(c + 1), stepv > 0) - o) * inv, delta = abs(inv); float t = t0;
  for (int i = 0; i < 24; i++) {
    if ((b.occupied[c.z * 2 + (c.y >> 2)] >> uint((c.y & 3) * 8 + c.x)) & 1) { cell = c; hit = t; return true; }
    if (next.x < next.y && next.x < next.z) { t = next.x; next.x += delta.x; c.x += stepv.x; face = 1; if (uint(c.x) > 7) return false; }
    else if (next.y < next.z) { t = next.y; next.y += delta.y; c.y += stepv.y; face = 2; if (uint(c.y) > 7) return false; }
    else { t = next.z; next.z += delta.z; c.z += stepv.z; face = 3; if (uint(c.z) > 7) return false; }
    if (t > t1) return false; }
  return false; }
inline bool walkModel(device const Model& m, device const Scene& S, float3 o, float3 d, float tmin, float tmax, thread Found& f) {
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
inline float3 turnBack(float3 v, float2 r) { return float3(r.x * v.x + r.y * v.y, r.x * v.y - r.y * v.x, v.z); }
inline float3 toModel(float3 v, float4 r) { return turnBack(float3(v.xy, v.z - dot(r.zw, v.xy)), r.xy); }

// Projected point -> where its view ray crosses height 0, world texels. World position of a hit: float3(groundOf(p), 0) + s * float3(1, 1, RISE).
inline float2 groundOf(float2 p) { float a = (p.x - 250) / 5.5, b = (p.y - 30) / 3.4; return float2(a + b, b - a) * 0.5 * TEXELS; }
inline float2 projectWorld(float3 texels) { float3 a = texels / TEXELS; return float2((a.x - a.y) * 5.5 + 250, (a.x + a.y) * 3.4 - a.z * 5.5 + 30); }

// ---- Brick lookup (Trace.metal). d points away from p; distances are in units of d ----
bool sunReaches(float3 p, constant Frame& F, device const Scene& S);          // p already lifted off its surface
Found alongMirror(float3 p, float limit, constant Frame& F, device const Scene& S); // from water up along (-1, -1, RISE)
Ray rockAlongMirror(float3 p, float limit, device const Scene& S);            // the canyon wall the same ray meets first: b 0 = none, and then a face = something else shuts the view
Ray describe(Found f, device const Scene& S);                                 // a, b, face and slot of what was found

// ---- Water.metal (Effects). Called by lighting for ground samples with WATER set; colours 0...255 ----
// mirrored: the reflected surface already lit, or haze. light: what a flat white matte surface shows here now, 0...1, shadows and lamps included. air: night, snow, wet, overcast.
float3 waterColour(Ray r, float3 bed, float3 mirrored, float3 light, uint2 P, constant Frame& F, device const Scene& S, float4 air, float winter);
#endif
