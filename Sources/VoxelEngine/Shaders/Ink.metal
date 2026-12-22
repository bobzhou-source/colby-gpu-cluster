// Ink: painter's-order quads. Each covers whole device pixels and decides its own coverage, so Quartz's rules can be reproduced exactly.
#include <metal_stdlib>
using namespace metal;
struct Instance { float4 rect, m0, m1, src, color, offsets; uint4 ids; };
struct Varying { float4 at [[position]]; uint id [[flat]]; };
constant int depthTarget [[function_constant(0)]];
constant int customBlend [[function_constant(1)]];
constant bool to0 = depthTarget == 0, to1 = depthTarget == 1, to2 = depthTarget == 2, to3 = depthTarget == 3;
struct Paint { float4 c0 [[color(0), function_constant(to0)]]; float4 c1 [[color(1), function_constant(to1)]];
               float4 c2 [[color(2), function_constant(to2)]]; float4 c3 [[color(3), function_constant(to3)]]; };
constant bool needs = customBlend >= 0;
constant bool in0 = needs && to0, in1 = needs && to1, in2 = needs && to2, in3 = needs && to3;
struct Below { float4 c0 [[color(0), function_constant(in0)]]; float4 c1 [[color(1), function_constant(in1)]];
               float4 c2 [[color(2), function_constant(in2)]]; float4 c3 [[color(3), function_constant(in3)]]; };
static Paint paint(float4 c) { Paint p; if (to0) p.c0 = c; if (to1) p.c1 = c; if (to2) p.c2 = c; if (to3) p.c3 = c; return p; }
vertex Varying inkCorner(uint v [[vertex_id]], uint i [[instance_id]], constant Instance *all [[buffer(0)]], constant float2 &size [[buffer(1)]]) {
    float4 r = all[i].rect;
    float2 p = (r.xy + r.zw * float2(v & 1, v >> 1)) / size;
    return { float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1), i };
}
// PDF separable blends on premultiplied colour, for modes the blender lacks.
static float4 mixed(float4 s, float4 d) {
    float3 cs = s.a > 0 ? s.rgb / s.a : 0, cd = d.a > 0 ? d.rgb / d.a : 0, b = cs;
    switch (customBlend) {
    case 1: b = cs * cd; break;
    case 3: b = select(1 - 2 * (1 - cs) * (1 - cd), 2 * cs * cd, cd <= 0.5); break;
    case 4: b = min(cs, cd); break;
    case 5: b = max(cs, cd); break;
    case 6: b = select(min(1.0, cd / max(1 - cs, 1e-6)), float3(0), cd == 0); break;
    case 7: b = select(1 - min(1.0, (1 - cd) / max(cs, 1e-6)), float3(1), cd == 1); break;
    case 8: { float3 g = select(sqrt(cd), ((16 * cd - 12) * cd + 4) * cd, cd <= 0.25);
              b = select(cd + (2 * cs - 1) * (g - cd), cd - (1 - 2 * cs) * cd * (1 - cd), cs <= 0.5); break; }
    case 9: b = select(1 - 2 * (1 - cs) * (1 - cd), 2 * cs * cd, cs <= 0.5); break;
    case 10: b = abs(cs - cd); break;
    case 11: b = cs + cd - 2 * cs * cd; break;
    }
    return float4(s.rgb * (1 - d.a) + d.rgb * (1 - s.a) + s.a * d.a * b, s.a + d.a - s.a * d.a);
}
fragment Paint inkPaint(Varying in [[stage_in]], Below below, constant Instance *all [[buffer(0)]], constant float4 *stops [[buffer(1)]],
                   array<texture2d<float>, 64> art [[texture(0)]], array<texture2d<float>, 8> masks [[texture(64)]]) {
    constant Instance &q = all[in.id];
    float2 at = in.at.xy;
    float cover = 1;
    if (q.ids.z) cover *= masks[q.ids.z - 1].read(uint2(floor(at) + q.offsets.xy)).r;
    if (q.ids.w) cover *= masks[q.ids.w - 1].read(uint2(floor(at) + q.offsets.zw)).r;
    if (cover == 0) discard_fragment();
    float4 c = q.color;
    switch (q.ids.x) {
    case 1: {
        // Quartz softens the outline by coverage but takes whole texels inside it.
        float2 p = at - q.src.zw, t = q.m0.xy * p.x + q.m0.zw * p.y + q.m1.xy, k = abs(q.m0.xy) + abs(q.m0.zw); // Quartz ramps an edge over the sum of its slopes
        float2 edge = saturate((min(t + k / 2, q.m1.zw) - max(t - k / 2, 0.0)) / min(k, q.m1.zw)) * min(1.0, q.m1.zw / k);
        if (q.color.w == 0) edge = step(1.02 / 256, edge); // a hard edge must reach more than 1/256 into a pixel
        if (edge.x * edge.y <= 0) discard_fragment();
        // A pixel the image covers only in part takes the outermost texel; the rest sample at their centre.
        float2 last = q.m1.zw - 1, pick = clamp(floor(t), 0.0, last), slack = k / 4096;
        if (q.m0.y == 0 && q.m0.z == 0) {
            bool2 low = t - k / 2 < -slack, high = t + k / 2 > q.m1.zw + slack;
            pick = select(pick, last, high && (!low || t >= q.m1.zw));
            pick = select(pick, float2(0), low && (!high || t < q.m1.zw)); }
        c = art[q.ids.y].read(uint2(pick + q.src.xy)) * (q.color.x * edge.x * edge.y);
        break; }
    case 2: {
        // Quartz averages down to whole-pixel size first, then places that copy with a stepped blend of neighbours.
        constexpr float blend_[9] = {0, 1, 2, 4, 8, 12, 14, 15, 16};
        float2 p = at - q.src.zw, t = q.m0.xy * p.x + q.m0.zw * p.y + q.m1.xy, k = abs(q.m0.xy) + abs(q.m0.zw); // Quartz ramps an edge over the sum of its slopes
        float2 edge = saturate((min(t + k / 2, q.m1.zw) - max(t - k / 2, 0.0)) / min(k, q.m1.zw)) * min(1.0, q.m1.zw / k);
        if (q.color.w == 0) edge = step(1.02 / 256, edge); // a hard edge must reach more than 1/256 into a pixel
        if (edge.x * edge.y <= 0) discard_fragment();
        float2 size = q.color.yz, cell = q.m1.zw / size, u = t / cell - 0.5, j = floor(u), r = floor((u - j) * 8 + 0.5);
        float2 f = float2(blend_[int(r.x)], blend_[int(r.y)]) / 16;
        float2 a = clamp(j, 0.0, size - 1) * cell, b = clamp(j + 1, 0.0, size - 1) * cell;
        float4 sum = 0;
        for (float y = floor(a.y + 1e-4); y < b.y + cell.y - 1e-4; y++) {
            float wy = (1 - f.y) * max(0.0, min(y + 1, a.y + cell.y) - max(y, a.y)) + f.y * max(0.0, min(y + 1, b.y + cell.y) - max(y, b.y));
            if (wy <= 0) continue;
            for (float x = floor(a.x + 1e-4); x < b.x + cell.x - 1e-4; x++) {
                float wx = (1 - f.x) * max(0.0, min(x + 1, a.x + cell.x) - max(x, a.x)) + f.x * max(0.0, min(x + 1, b.x + cell.x) - max(x, b.x));
                if (wx > 0) sum += art[q.ids.y].read(uint2(min(float2(x, y), q.m1.zw - 1) + q.src.xy)) * (wx * wy); } }
        c = sum * (q.color.x * edge.x * edge.y / (cell.x * cell.y));
        break; }
    case 3: {
        float2 p = floor(at) - q.m0.xy;
        p -= floor(p / q.m0.zw) * q.m0.zw;
        float2 v = (p + 0.5) / q.m0.zw * q.m1.zw, t = clamp(float2(ceil(v.x - 1e-3) - 1, ceil(v.y - 1e-3) - 1), 0.0, q.m1.zw - 1); // a tie takes the lower texel
        c *= art[q.ids.y].read(uint2(t + q.src.xy));
        break; }
    case 4: {
        float t = dot(q.m0.xy, at) + q.m0.z;
        constant float4 *s = stops + q.ids.y; int n = int(q.m1.x), k = 0;
        while (k < n && s[k * 2 + 1].x <= t) k++;
        float4 g = k == 0 ? s[0] : k == n ? s[n * 2 - 2] : mix(s[k * 2 - 2], s[k * 2], (t - s[k * 2 - 1].x) / (s[k * 2 + 1].x - s[k * 2 - 1].x));
        c *= float4(g.rgb * g.a, g.a);
        break; }
    case 6: return paint(0);
    }
    c *= cover;
    if (needs) { float4 d = to0 ? below.c0 : to1 ? below.c1 : to2 ? below.c2 : below.c3; c = mixed(c, d); }
    return paint(c);
}
struct Layer { float4 c1 [[color(1), function_constant(to0)]]; float4 c2 [[color(2), function_constant(to1)]]; float4 c3 [[color(3), function_constant(to2)]]; };
fragment Paint inkFlatten(Varying in [[stage_in]], Layer above) { return paint(to0 ? above.c1 : to1 ? above.c2 : above.c3); }

// A finished ink layer over whatever the target holds. `shift` moves it by whole or part pixels; outside it is clear.
struct Placed { float4 at [[position]]; float2 uv; };
vertex Placed inkLayerCorner(uint v [[vertex_id]], constant float4 &box [[buffer(0)]]) {
    float2 c = float2(v & 1, v >> 1);
    return { float4(box.xy + box.zw * c, 0, 1), c }; }
fragment float4 inkLayer(Placed in [[stage_in]], texture2d<float> ink [[texture(0)]], constant bool &exact [[buffer(0)]]) {
    if (exact) return ink.read(uint2(in.uv * float2(ink.get_width(), ink.get_height())));
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    return ink.sample(smooth, in.uv); }
