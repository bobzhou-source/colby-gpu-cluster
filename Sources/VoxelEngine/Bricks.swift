import Foundation
import simd

// MARK: GPU layouts (shared with Core)
//
// All brick data lives in one buffer, `BrickPool.heap`, addressed in 32-bit words. One buffer means one hard
// byte cap and no share that runs out while another has room. A second buffer, `BrickPool.models`, holds one
// GPUModel per resident (model, level) and per edited (instance, level). Matching Metal:
//
//   struct VoxelModel { float4 origin; uint4 dims; uint4 more; };
//     origin.xyz  corner in voxels of this level; origin.w = model texels per voxel (1, 2, 4 ... 32)
//     dims.xyz    size in bricks; dims.w = heap word of the grid, x fastest, then y, then z
//     more.x      heap word of the palette; more.y = level
//   grid word     0 = empty, else the heap word of a brick. BURIED (64) is a solid brick nobody can see.
//   brick         34 words: occ[16], open[16], base, flags. Voxel x,y,z is bit (y&3)*8+x of word z*2+(y>>2).
//     occ         something is here; open = a side of it can be seen, so it has paint
//     flags       1 = every open voxel shares the first paint; 2 = direct paint (made by an edit)
//     base        direct: heap word of the first voxel paint; else index of the first ushort into the palette
//   paint         3 words: rgb24 | material<<24,  normal16 | emission<<16 | ao<<24,  group16 | coverage<<16
//     normal16    octahedral 8+8 bits in the model's frame; 0xFFFF = use the face the ray hit
//
//   inline uint3 paintOf(device const uint* heap, uint palette, uint brick, int3 c) {
//     device const uint* b = heap+brick; uint word = uint(c.z*2+(c.y>>2)), bit = 1u<<uint((c.y&3)*8+c.x), rank = 0;
//     uint at = 4;                                         // NEUTRAL: a cut face whose paint is not known
//     if (b[16+word]&bit) {
//       if (!(b[33]&1)) { for (uint i = 0; i < word; i++) rank += popcount(b[16+i]); rank += popcount(b[16+word]&(bit-1)); }
//       at = b[33]&2 ? b[32]+3*rank : palette+3*uint(((device const ushort*)heap)[b[32]+rank]); }
//     return uint3(heap[at], heap[at+1], heap[at+2]); }

enum BrickLayout {
    /// Bricks are 8 voxels wide; level k halves the detail k times; the coarsest level of a model never leaves.
    static let levels = 6, coarsest = 5
    static let empty: UInt32 = 0, neutral = 4, buried: UInt32 = 64, firstFree = 128
    static let words = 34, open = 16, base = 32, flags = 33
    static let uniform: UInt32 = 1, direct: UInt32 = 2
    static let texelsPerUnit: Float = 36
}

struct GPUModel: Equatable { var origin: SIMD4<Float>, dims: SIMD4<UInt32>, more: SIMD4<UInt32> }

/// The paint of one voxel, 12 bytes on both sides.
struct VoxelPaint: Hashable {
    var paint, shape, extra: UInt32
    static let faceNormal: UInt32 = 0xFFFF
    static let neutral = VoxelPaint(paint: 0x808080, shape: faceNormal, extra: 255 << 16)
    var color: UInt32 { paint & 0xFFFFFF }
    var material: UInt8 { UInt8(paint >> 24) }
    var normalCode: UInt32 { shape & 0xFFFF }
    var emission: UInt32 { shape >> 16 & 255 }
    var ao: UInt32 { shape >> 24 }
    var group: UInt32 { extra & 0xFFFF }
    var coverage: UInt32 { extra >> 16 & 255 }
}

extension VoxelPaint {
    init(_ b: Box) {
        paint = b.color & 0xFFFFFF | UInt32(b.material.rawValue) << 24
        shape = (b.normal.map(Self.encode) ?? Self.faceNormal) | UInt32(b.emission) << 16 | UInt32(b.ao) << 24
        extra = UInt32(b.emissionGroup) | 255 << 16
    }
    /// 254 steps put the axes exactly on the lattice, and leave 0xFFFF free.
    static func encode(_ v: SIMD3<Float>) -> UInt32 {
        let l = abs(v.x) + abs(v.y) + abs(v.z)
        guard l > 0, l.isFinite else { return faceNormal }
        var p = SIMD2(v.x, v.y) / l
        if v.z < 0 { p = SIMD2((1 - abs(p.y)) * (p.x >= 0 ? 1 : -1), (1 - abs(p.x)) * (p.y >= 0 ? 1 : -1)) }
        return UInt32(((p.x * 0.5 + 0.5) * 254).rounded()) | UInt32(((p.y * 0.5 + 0.5) * 254).rounded()) << 8
    }
    static func decode(_ e: UInt32) -> SIMD3<Float> {
        let f = SIMD2(Float(e & 255), Float(e >> 8 & 255)) / 254 * 2 - 1
        var n = SIMD3(f.x, f.y, 1 - abs(f.x) - abs(f.y))
        if n.z < 0 { n = SIMD3((1 - abs(f.y)) * (f.x >= 0 ? 1 : -1), (1 - abs(f.x)) * (f.y >= 0 ? 1 : -1), n.z) }
        return simd_normalize(n)
    }
}
