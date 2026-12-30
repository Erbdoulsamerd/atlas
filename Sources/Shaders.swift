let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Inst { float4 a, an, b, bn; int4 id; };          // pos+size, normal+delay, pos+size, normal+aspect
struct Live { float hi, hiFade, hover, pad; };
struct U {
    float4x4 vp; float4 eye; float4 bg; float4 accent;
    float2 view; float2 cursor;                         // points
    float t, square, inside, veil;
    float lens, lensR, night, px;
    float bill, fog, fogAt, pad;
};
struct V {
    float4 pos [[position]];
    float2 uv; float2 local; float2 halfPx;
    float fade, hiFade, hover;
    int slot [[flat]]; int hi [[flat]];
};

static float ease(float x) { x = saturate(x); return x*x*x*(x*(x*6-15)+10); }

vertex V vtx(uint vid [[vertex_id]], uint iid [[instance_id]],
             const device Inst* inst [[buffer(0)]], const device Live* live [[buffer(1)]], constant U& u [[buffer(2)]]) {
    Inst i = inst[iid]; Live l = live[iid];
    float k = ease(u.t * 1.35 - i.an.w * 0.35);
    float3 p = mix(i.a.xyz, i.b.xyz, k);
    float3 n = normalize(mix(i.an.xyz, i.bn.xyz, k) + float3(0, 0, 1e-4));
    float size = mix(i.a.w, i.b.w, k);

    float3 toEye = normalize(u.eye.xyz - p);
    n = normalize(mix(n, toEye, u.bill) + float3(0, 0, 1e-4));     // loose shapes turn every picture to you
    float facing = dot(n, toEye);
    float3 right = normalize(cross(float3(0,1,0), n) + float3(1e-5, 0, 0));
    float3 up = cross(n, right);
    if (facing < 0) right = -right;                     // pictures read correctly from behind

    // True proportions on the globe, a tight square crop on the gradient.
    float ar = clamp(i.bn.w, 0.45, 2.2);
    float2 full = float2(sqrt(ar), 1/sqrt(ar)) * 0.90;
    full /= max(1.0, max(full.x, full.y) / 1.02);
    float2 half_ = mix(full, float2(0.97), u.square) * size * 0.5;

    float2 c = float2(vid & 1, vid >> 1) * 2 - 1;
    float4 center = u.vp * float4(p, 1);
    float4 corner = u.vp * float4(p + right * c.x * half_.x + up * c.y * half_.y, 1);

    // Cursor lens: a fisheye that pushes neighbours aside as it magnifies.
    float mag = 1;
    if (u.lens > 0.001 && center.w > 0) {
        float2 s = (center.xy / center.w * float2(0.5, -0.5) + 0.5) * u.view;
        float2 d = s - u.cursor;
        float r = length(d) / u.lensR;
        if (r < 1) {
            float q = u.lens;
            float gain = (q + 1) / (q * r + 1);
            mag = gain;                                 // grow exactly as fast as the spacing: no gaps
            float2 o = corner.xy / corner.w - center.xy / center.w;
            float2 moved = d * (gain - 1);
            corner.xy = (center.xy / center.w + moved / u.view * float2(2, -2) + o * mag) * corner.w;
            if (facing > 0 || u.inside > 0.5) corner.z -= (1 - r) * min(q, 1.0) * 2e-4 * corner.w;    // nearest the cursor sits on top
        }
    }

    V v;
    v.pos = corner;
    v.pos.z -= (l.hover * 0.004) * v.pos.w * 0.1;
    float crop = i.bn.w;                                // image is stored stretched to a square
    float shown = half_.x / half_.y;
    float2 span = crop > shown ? float2(shown / crop, 1) : float2(1, crop / shown);
    v.uv = 0.5 + float2(c.x, -c.y) * 0.5 * span;
    v.local = c;
    float dist = max(1e-4, center.w);
    v.halfPx = half_ * u.px / dist * mag;
    float outside = mix(0.13, 1.0, smoothstep(-0.02, 0.16, facing));
    v.fade = mix(outside, 1.0, u.inside) * (1 - u.fog * smoothstep(u.fogAt, u.fogAt + 1.5, dist)) * (1 - u.veil) * smoothstep(0.0, 0.25, size / max(1e-5, max(i.a.w, i.b.w)));
    v.hiFade = l.hiFade; v.hover = l.hover;
    v.slot = i.id.x; v.hi = int(l.hi);
    return v;
}

fragment float4 frag(V v [[stage_in]], constant U& u [[buffer(2)]],
                     array<texture2d_array<float>, 24> minis [[texture(0)]],
                     texture2d_array<float> his [[texture(24)]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, max_anisotropy(4), address::clamp_to_edge);
    float2 dx = dfdx(v.uv), dy = dfdy(v.uv);
    float3 c = minis[v.slot / 2048].sample(s, v.uv, v.slot % 2048, gradient2d(dx, dy)).rgb;
    if (v.hi >= 0 && v.hiFade > 0) c = mix(c, his.sample(s, v.uv, v.hi, gradient2d(dx, dy)).rgb, v.hiFade);

    float2 h = v.halfPx;
    float rad = min(min(h.x, h.y) * 0.07, 9.0);
    float2 q = abs(v.local) * h - h + rad;
    float d = length(max(q, 0)) + min(max(q.x, q.y), 0.0) - rad;    // distance to edge, pixels

    float edge = smoothstep(-1.6, -0.4, d) * smoothstep(16.0, 60.0, min(h.x, h.y));
    c = mix(c, mix(float3(0), float3(1), u.night), edge * 0.10);
    c = mix(c, u.accent.rgb, v.hover * smoothstep(-5.5, -4.5, d));
    return float4(mix(u.bg.rgb, c, v.fade), saturate(0.5 - d));
}
"""
