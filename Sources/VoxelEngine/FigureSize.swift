import simd

/// A model cut, not an instance transform. One texel is always 1/36 of a world unit.
/// Encoded in 32nds so the simulation, GPU lookup and pointer have exactly the same keys.
public enum FigureSize {
    public static func nearest(_ size: Float) -> Float {
        if size < 23.5 / 32 { return 21.0 / 32 }
        if size < 29.0 / 32 { return 26.0 / 32 }
        if size < 35.0 / 32 { return 1 }
        if size < 41.0 / 32 { return 38.0 / 32 }
        return 44.0 / 32
    }
    public static func code(_ size: Float) -> UInt8 {
        let cut = nearest(size)
        return cut == 1 ? 0 : UInt8(cut * 32)
    }
    static func slot(_ code: UInt8) -> Int { code < 26 ? 0 : code < 32 ? 1 : code < 44 ? 2 : 3 }
    /// The feet stay on the ground. Length is added to the legs and chest, not the face.
    /// The head on a body's back is at +x; keep the neck at the same hinge for CorpsePose.
    public static func cut(_ source: [Box], size: Float, joints: SIMD3<Float>?) -> (boxes: [Box], joints: SIMD3<Float>?) {
        guard size != 1 else { return (source, joints) }
        let j = joints ?? [0, 255, 0], lying = j.x < 0, articulated = j.y < 255 && j.x != 0
        let width = articulated ? 1 + (size - 1) * 0.72 : size
        let neck = lying ? j.y : (j.y * size).rounded(), head = 1 + (size - 1) * 0.3
        func place(_ p: SIMD3<Float>) -> SIMD3<Float> {
            if lying { return [neck + (p.x - j.y) * (p.x < j.y ? size : head), p.y * width, p.z * width] }
            if articulated && p.z >= j.y { return [j.z * width + (p.x - j.z) * head, p.y * head, neck + (p.z - j.y) * head] }
            return [p.x * width, p.y * width, p.z * size]
        }
        var boxes = source
        for i in boxes.indices {
            let b = source[i]
            var lo = place(b.low).rounded(.toNearestOrAwayFromZero), hi = place(b.high).rounded(.toNearestOrAwayFromZero)
            // Thin edges, toes and pupils must survive. Keep the outside edge on both sides.
            for d in 0..<3 where hi[d] <= lo[d] {
                if d != 2 && b.high[d] <= 0 { lo[d] = hi[d] - 1 } else { hi[d] = lo[d] + 1 }
            }
            boxes[i].low = lo; boxes[i].high = hi
        }
        return (boxes, articulated && !lying ? [(j.x * size).rounded(), neck, (j.z * width).rounded()] : joints)
    }
}
