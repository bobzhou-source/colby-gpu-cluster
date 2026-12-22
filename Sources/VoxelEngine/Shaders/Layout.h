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
  float4 bins;                              // projected origin of the view bins, 1 / bin size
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
  uint4 wear;                               // snow 0...15 | flags << 8 (1 solid, 2 casts, 4 outline, 8 flat receiver); first word in lit; group count; glow colour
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
  float4 land;                                                   // ground origin in texels, 1 / cell, spare
  uint4 landSize;                                                // columns, rows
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
// Projected point -> where its view ray crosses height 0, world texels. World position of a hit: float3(groundOf(p), 0) + s * float3(1, 1, RISE).
inline float2 groundOf(float2 p) { float a = (p.x - 250) / 5.5, b = (p.y - 30) / 3.4; return float2(a + b, b - a) * 0.5 * TEXELS; }
inline float2 projectWorld(float3 texels) { float3 a = texels / TEXELS; return float2((a.x - a.y) * 5.5 + 250, (a.x + a.y) * 3.4 - a.z * 5.5 + 30); }

// ---- Brick lookup (Trace.metal). d points away from p; distances are in units of d ----
struct Found { float t; uint brick, face, slot; int3 cell; };    // brick 0 = nothing
bool sunReaches(float3 p, constant Frame& F, device const Scene& S);          // p already lifted off its surface
Found alongMirror(float3 p, constant Frame& F, device const Scene& S);        // from water up along (-1, -1, RISE)
Ray describe(Found f, device const Scene& S);                                 // a, b, face and slot of what was found

// ---- Water.metal (Effects). Called by lighting for ground samples with WATER set; colours 0...255 ----
// mirrored: the reflected surface already lit, or haze. light: what a flat white matte surface shows here now, 0...1, shadows and lamps included. air: night, snow, wet, overcast.
float3 waterColour(Ray r, float3 bed, float3 mirrored, float3 light, uint2 P, constant Frame& F, device const Scene& S, float4 air);
#endif
