#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct U {
    float4 camPos, camR, camU, camF;      // camR/camU pre-scaled by the half-frustum
    float4 pPos, pR, pU, pF;              // previous frame's camera
    float4 sunDir, sunCol, zenith, horizon, cloud;
    float4 mPos, mPrev, mRot;             // marble centre+radius, previous centre, orientation
    float4 res;                           // w h 1/w 1/h
    float4 jit;                           // jitter xy, frame, time
    float4 opt;                           // skin, fogTop, reset, exposure
};
struct Inst { float4x4 m, pm; float4 tint; uint4 info; };   // info: firstTri, material override
struct Vtx { packed_float3 p, n; };
constant float PI = 3.14159265;
constexpr sampler LIN(filter::linear, address::clamp_to_edge);
constexpr sampler REP(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
constexpr sampler SKY(filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge);

// ───────────── noise ─────────────
static uint pcg(thread uint& s) { s = s * 747796405u + 2891336453u; uint w = ((s >> ((s >> 28) + 4)) ^ s) * 277803737u; return (w >> 22) ^ w; }
static float rnd(thread uint& s) { return float(pcg(s) >> 8) * (1.0 / 16777216.0); }
static uint hashu(uint3 p) { uint h = p.x * 374761393u + p.y * 668265263u + p.z * 2147483647u; h = (h ^ (h >> 13)) * 1274126177u; h ^= h >> 16; h *= 2246822519u; return h ^ (h >> 13); }
static float h1(int3 p) { return float(hashu(uint3(p)) & 0xffffff) / 16777215.0; }
static int wrapi(int a, int n) { int r = a % n; return r < 0 ? r + n : r; }
static float vnoise(float2 p, int per, int seed) {
    int2 i = int2(floor(p)); float2 f = fract(p); f = f * f * f * (f * (f * 6 - 15) + 10);
    float a = h1(int3(wrapi(i.x, per), wrapi(i.y, per), seed)), b = h1(int3(wrapi(i.x + 1, per), wrapi(i.y, per), seed));
    float c = h1(int3(wrapi(i.x, per), wrapi(i.y + 1, per), seed)), d = h1(int3(wrapi(i.x + 1, per), wrapi(i.y + 1, per), seed));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}
static float fbm(float2 p, int per, int seed, int oct) { float s = 0, a = 0.5, t = 0; for (int i = 0; i < oct; i++) { s += a * vnoise(p, per, seed + i); t += a; p *= 2; per *= 2; a *= 0.5; } return s / t; }
// returns F1, F2, cell id hash
static float3 voro(float2 p, int per, int seed) {
    int2 i = int2(floor(p)); float2 f = fract(p); float a = 9, b = 9, id = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        int3 c = int3(wrapi(i.x + x, per), wrapi(i.y + y, per), seed);
        float2 o = float2(x, y) + float2(h1(c), h1(c + int3(0, 0, 97))) - f;
        float d = length(o);
        if (d < a) { b = a; a = d; id = h1(c + int3(0, 0, 191)); } else if (d < b) b = d;
    }
    return float3(a, b, id);
}

// ───────────── surface textures, painted once at start-up ─────────────
static float3 chip(float t, bool dark) {
    const float3 a[6] = { float3(.58,.26,.17), float3(.80,.62,.38), float3(.20,.29,.27), float3(.36,.33,.31), float3(.92,.88,.80), float3(.47,.53,.47) };
    const float3 b[6] = { float3(.78,.74,.64), float3(.55,.38,.18), float3(.05,.12,.12), float3(.30,.46,.42), float3(.60,.22,.14), float3(.12,.22,.22) };
    int i = min(5, int(t * 6)); return dark ? b[i] : a[i];
}
kernel void paint(texture2d_array<float, access::write> alb [[texture(0)]], texture2d_array<float, access::write> hgt [[texture(1)]],
                  uint3 g [[thread_position_in_grid]]) {
    float2 uv = (float2(g.xy) + 0.5) / float(alb.get_width());
    float3 c = 0; float r = 0.5, h = 0.5;
    if (g.z < 2) {                                      // terrazzo: three sizes of stone chip in a cement binder
        bool dk = g.z == 1;
        float grain = fbm(uv * 64, 64, 3, 4);
        c = dk ? float3(.055,.115,.115) : float3(.77,.72,.64);
        c *= 0.88 + 0.24 * grain; r = 0.16;
        const int per[3] = { 46, 22, 11 }; const float keep[3] = { .55, .5, .36 };
        for (int k = 0; k < 3; k++) {
            float2 w = (float2(fbm(uv * 24, 24, 40 + k, 3), fbm(uv * 24, 24, 50 + k, 3)) - 0.5) * 0.35;
            float3 v = voro(uv * per[k] + w, per[k], 7 + k * 13 + g.z * 100);
            float kp = fract(v.z * 17.3);
            float edge = smoothstep(0.10, 0.15, v.y - v.x) * step(kp, keep[k]) * smoothstep(0.62, 0.58, v.x);
            float3 cc = chip(v.z, dk) * (0.82 + 0.36 * fbm(uv * 48 + v.z * 9, 48, 21, 4));
            c = mix(c, cc, edge); r = mix(r, 0.07 + 0.05 * fract(v.z * 5.1), edge);
        }
        r += 0.10 * smoothstep(.5, .8, fbm(uv * 5, 5, 77, 5));
        h = 0.5 + 0.02 * grain;
    } else if (g.z == 2) {                              // walnut: long grain, growth figure, fine pores
        float warp = fbm(float2(uv.x * 3, uv.y * 6), 3, 5, 4);
        float ring = fbm(float2(uv.x * 2, uv.y * 18 + warp * 5), 18, 9, 5);
        float fig = 0.5 + 0.5 * sin((uv.y * 9 + warp * 2.2) * 2 * PI);
        float pore = smoothstep(.62, .8, vnoise(float2(uv.x * 16, uv.y * 256), 256, 31)) * 0.8;
        c = mix(float3(.13,.062,.030), float3(.36,.195,.095), saturate(ring * 0.75 + fig * 0.35));
        c *= 1 - 0.45 * pore; r = 0.33 + 0.25 * pore; h = 0.5 - 0.12 * pore + 0.05 * ring;
    } else if (g.z == 3) {                              // limestone: soft mottling and pits
        float a = fbm(uv * 6, 6, 61, 6), b = fbm(uv * 40, 40, 62, 4);
        float pit = smoothstep(.70, .80, vnoise(uv * 70, 70, 66)) * smoothstep(.45, .6, a);
        c = mix(float3(.60,.54,.45), float3(.80,.75,.66), a) * (0.88 + 0.22 * b) * (1 - 0.4 * pit);
        r = 0.72 + 0.15 * b; h = 0.5 + 0.12 * b - 0.35 * pit;
    } else {                                            // fired clay with hairline cracks
        float a = fbm(uv * 5, 5, 81, 6), b = fbm(uv * 60, 60, 82, 3);
        float2 w = float2(fbm(uv * 8, 8, 83, 4), fbm(uv * 8, 8, 84, 4)) - 0.5;
        float3 v = voro(uv * 5 + w * 1.6, 5, 85);
        float cr = 1 - smoothstep(0.0, 0.035, v.y - v.x);
        c = mix(float3(.47,.17,.085), float3(.68,.31,.17), a) * (0.8 + 0.4 * b) * (0.9 + 0.2 * v.z);
        c = mix(c, float3(.10,.045,.03), cr); r = 0.68 + .2 * b; h = 0.5 + 0.1 * b - 0.4 * cr;
    }
    alb.write(float4(sqrt(saturate(c)), r), g.xy, g.z); hgt.write(float4(h), g.xy, g.z);
}
kernel void bumps(texture2d_array<float, access::read> h [[texture(0)]], texture2d_array<float, access::write> o [[texture(1)]], uint3 g [[thread_position_in_grid]]) {
    uint n = h.get_width(), m = n - 1;
    float a = h.read(uint2((g.x + 1) & m, g.y), g.z).x - h.read(uint2((g.x + m) & m, g.y), g.z).x;
    float b = h.read(uint2(g.x, (g.y + 1) & m), g.z).x - h.read(uint2(g.x, (g.y + m) & m), g.z).x;
    o.write(float4(float2(a, b) * 1.6 * 0.5 + 0.5, 0, 0), g.xy, g.z);
}

// ───────────── sky: a cloud sea marched once per level into a panorama ─────────────
kernel void noise3d(texture3d<float, access::write> o [[texture(0)]], uint3 g [[thread_position_in_grid]]) {
    float N = o.get_width(); float3 p = (float3(g) + 0.5) / N; float s = 0, tot = 0, a = 1; int per = 4;
    for (int k = 0; k < 4; k++) {
        float3 q = p * per; int3 i = int3(floor(q)); float3 f = fract(q); float d = 9;
        for (int z = -1; z <= 1; z++) for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            int3 c = i + int3(x, y, z); int3 w = int3(wrapi(c.x, per), wrapi(c.y, per), wrapi(c.z, per) + k * 1000);
            float3 e = float3(x, y, z) + float3(h1(w), h1(w + int3(311, 0, 0)), h1(w + int3(0, 733, 0))) - f;
            d = min(d, dot(e, e));
        }
        s += a * (1 - saturate(sqrt(d))); tot += a; a *= 0.5; per *= 2;
    }
    o.write(float4(s / tot), g);
}
static float cloudD(float3 p, texture3d<float> n, bool fine) {
    constexpr sampler s(filter::linear, address::repeat);
    float big = n.sample(s, float3(p.x, 900, p.z) / 9000).x * 0.55 + n.sample(s, float3(p.x + 700, 300, p.z) / 3100).x * 0.45;
    float top = -640 + 760 * smoothstep(0.32, 0.78, big);
    float d = (top - p.y) / 110;
    if (d < -2.2) return 0;
    d += (n.sample(s, p / 900).x - 0.55) * 4.2;
    if (fine) d += (n.sample(s, p / 230).x - 0.5) * 1.5;
    return saturate(d);
}
static float3 clearSky(float3 d, constant U& u) {
    float h = max(d.y, 0.0), mu = dot(d, u.sunDir.xyz);
    float3 c = mix(u.horizon.xyz, u.zenith.xyz, 1 - exp(-h * 3.6));
    c = mix(c, u.zenith.xyz * 0.75, h * h * 0.5);
    float3 s = u.sunCol.xyz / 5;
    c += s * (0.22 * pow(saturate(mu), 8) * (1 - h * 0.5) + 0.5 * pow(saturate(mu), 90) + 1.4 * pow(saturate(mu), 900));
    return c;
}
kernel void skyPaint(texture2d<float, access::write> o [[texture(0)]], texture3d<float> n [[texture(1)]], constant U& u [[buffer(0)]], uint2 g [[thread_position_in_grid]],
                     constant uint& y0 [[buffer(1)]]) {
    constexpr sampler s3(filter::linear, address::repeat);
    g.y += y0;
    if (g.y >= o.get_height()) return;
    float2 uv = (float2(g) + 0.5) / float2(o.get_width(), o.get_height());
    float th = uv.y * PI, ph = uv.x * 2 * PI;
    float3 d = float3(sin(th) * cos(ph), cos(th), sin(th) * sin(ph));
    float3 L = u.sunDir.xyz, sc = u.sunCol.xyz;
    float3 c = clearSky(d, u);
    if (d.y > 0.01) {                                   // high thin cirrus
        float3 p = d * (5200 / (d.y + 0.06));
        float w = n.sample(s3, float3(p.x, 0, p.z * 0.35) / 26000).x * 0.6 + n.sample(s3, float3(p.x, 900, p.z * 0.25) / 7000).x * 0.4;
        float a = smoothstep(0.50, 0.82, w) * smoothstep(0.01, 0.22, d.y) * 0.55;
        float mu = saturate(dot(d, L));
        c = mix(c, (u.horizon.xyz * 0.65 + sc * (0.10 + 0.25 * pow(mu, 6))) * u.cloud.xyz, a);
    }
    if (d.y < 0.03) {
        float top = 260;                                // eye sits 320 m above the highest billow
        float3 ro = float3(0, 520, 0);
        float t0 = max(0.0, (top - ro.y) / min(d.y, -0.0005)), t1 = min((-700 - ro.y) / min(d.y, -0.0005), 60000.0);
        if (d.y < -0.0005 && t0 < 60000) {
            uint seed = hashu(uint3(g, 5)); float T = 1; float3 acc = 0; float mu = dot(d, L);
            float phase = mix(0.75, 2.4, pow(saturate(mu * 0.5 + 0.5), 7.0));
            float dt = clamp((t1 - t0) / 110, 9.0, 260.0), t = t0 + dt * rnd(seed), depth = t1; bool got = false;
            for (int i = 0; i < 150 && t < t1 && T > 0.01; i++) {
                float3 p = ro + d * t; float q = cloudD(p, n, true);
                if (q > 0.01) {
                    if (!got) { got = true; depth = t; }
                    float od = 0, st = 22; float3 lp = p;
                    for (int k = 0; k < 6; k++) { lp += L * st; od += cloudD(lp, n, k < 3) * st; st *= 1.75; }
                    float ex = od * 0.011;
                    float lit = exp(-ex) * 0.72 + exp(-ex * 0.22) * 0.30;
                    float up = saturate((p.y + 640) / 700);
                    float3 am = mix(u.zenith.xyz, u.horizon.xyz, 0.55) * (0.28 + 0.62 * up);
                    float3 col = (sc * 0.215 * lit * phase + am) * u.cloud.xyz;
                    float a = 1 - exp(-q * dt * 0.020);
                    acc += T * a * col; T *= 1 - a;
                }
                t += dt; dt = max(dt, t * 0.004);
            }
            float haze = 1 - exp(-depth / 21000);
            float3 far = clearSky(normalize(float3(d.x, 0.015, d.z)), u);
            float3 deep = mix(u.horizon.xyz * 0.55, u.zenith.xyz, 0.5) * 0.6;
            float3 cl = acc + T * deep;
            c = mix(cl, far, haze);
        }
    }
    o.write(float4(min(c, 40), 1), g);
}

// ───────────── scene access ─────────────
struct Scene {
    instance_acceleration_structure as; const device Inst* inst; const device Vtx* v; const device uint* idx; const device uint* mat;
    texture2d_array<float> alb, nrm; texture2d<float> sky; constant U& u;
};
struct Hit { float t; float3 p, n, gn, op, on; uint mat; float4 tint; uint inst; };
struct Mtl { float3 alb, n, emi; float rough, metal, f0; };

static float3 qrot(float4 q, float3 v) { return v + 2 * cross(q.xyz, cross(q.xyz, v) + q.w * v); }
static float3 qinv(float4 q, float3 v) { return qrot(float4(-q.xyz, q.w), v); }
static float3 skyAt(thread const Scene& s, float3 d, float lod) {
    float2 uv = float2(atan2(d.z, d.x) / (2 * PI), acos(clamp(d.y, -1.0, 1.0)) / PI);
    return s.sky.sample(SKY, uv, level(lod)).xyz;
}
static float sphere(float3 ro, float3 rd, float4 sp) {
    float3 o = ro - sp.xyz; float b = dot(o, rd), c = dot(o, o) - sp.w * sp.w, h = b * b - c;
    if (h < 0) return -1; h = sqrt(h); return -b - h;
}
static bool traceScene(thread const Scene& s, float3 ro, float3 rd, float tmax, thread Hit& h) {
    intersector<triangle_data, instancing> it; it.assume_geometry_type(geometry_type::triangle); it.force_opacity(forced_opacity::opaque);
    auto r = it.intersect(ray(ro, rd, 0.0005, tmax), s.as);
    if (r.type == intersection_type::none) return false;
    const device Inst& in = s.inst[r.instance_id];
    uint t = in.info.x + r.primitive_id;
    const device Vtx& a = s.v[s.idx[t*3]]; const device Vtx& b = s.v[s.idx[t*3+1]]; const device Vtx& c = s.v[s.idx[t*3+2]];
    float2 bc = r.triangle_barycentric_coord; float w = 1 - bc.x - bc.y;
    h.t = r.distance; h.p = ro + rd * h.t; h.inst = r.instance_id;
    h.op = float3(a.p) * w + float3(b.p) * bc.x + float3(c.p) * bc.y;
    h.on = normalize(float3(a.n) * w + float3(b.n) * bc.x + float3(c.n) * bc.y);
    float3 g = cross(float3(b.p) - float3(a.p), float3(c.p) - float3(a.p));
    float3x3 M = float3x3(in.m[0].xyz, in.m[1].xyz, in.m[2].xyz);
    h.n = normalize(M * h.on); h.gn = normalize(M * g);
    if (dot(h.gn, h.n) < 0) h.gn = -h.gn;
    if (dot(h.gn, rd) > 0) { h.gn = -h.gn; h.n = -h.n; }
    if (dot(h.n, rd) > -0.01) h.n = normalize(h.n - rd * (dot(h.n, rd) + 0.01));
    h.mat = in.info.y != 0xffffffffu ? in.info.y : s.mat[t]; h.tint = in.tint;
    return true;
}
static bool blocked(thread const Scene& s, float3 ro, float3 rd, float tmax) {
    intersector<triangle_data, instancing> it; it.assume_geometry_type(geometry_type::triangle); it.force_opacity(forced_opacity::opaque); it.accept_any_intersection(true);
    return it.intersect(ray(ro, rd, 0.001, tmax), s.as).type != intersection_type::none;
}
/// Sun visibility. A glass marble dims its shadow at the rim and focuses light in the middle.
static float sunVis(thread const Scene& s, float3 ro, float3 rd, bool withMarble) {
    float k = 1;
    if (withMarble) {
        float3 o = s.u.mPos.xyz - ro; float b = dot(o, rd);
        if (b > 0) {
            float d = length(o - rd * b) / s.u.mPos.w;
            if (d < 1) k = s.u.opt.x > 2.5 ? 0.0 : (0.16 + 2.6 * smoothstep(0.42, 0.0, d) + 0.35 * smoothstep(0.7, 0.3, d)) ;
        }
    }
    if (k <= 0) return 0;
    return blocked(s, ro, rd, 200) ? 0 : k;
}
static Mtl surface(thread const Scene& s, thread const Hit& h, float dist) {
    Mtl m; m.n = h.n; m.emi = 0; m.metal = 0; m.f0 = 0.04; m.rough = 0.5; m.alb = 0.5;
    int layer = -1; float scale = 0.25, bump = 0;
    switch (h.mat) {
        case 0: layer = 0; scale = 0.36; break;
        case 1: layer = 1; scale = 0.36; break;
        case 3: layer = 2; scale = 0.42; bump = 0.5; m.f0 = 0.045; break;
        case 4: layer = 3; scale = 0.22; bump = 0.9; break;
        case 10: layer = 4; scale = 0.3; bump = 1.2; break;
        default: break;
    }
    float3 an = abs(h.on);
    if (layer >= 0) {
        float2 uv; float3 T, B;
        if (an.y >= an.x && an.y >= an.z) { uv = h.op.xz; T = float3(1,0,0); B = float3(0,0,1); }
        else if (an.x > an.z) { uv = h.op.zy; T = float3(0,0,1); B = float3(0,1,0); }
        else { uv = h.op.xy; T = float3(1,0,0); B = float3(0,1,0); }
        float cosv = max(0.15, abs(dot(normalize(h.p - s.u.camPos.xyz), h.n)));
        float lod = log2(max(1e-4, dist * length(s.u.camU.xyz) * 2 * s.u.res.w / sqrt(cosv) * scale * 1024.0)) - 0.6;
        float4 t = s.alb.sample(REP, uv * scale, layer, level(lod));
        m.alb = t.xyz * t.xyz; m.rough = t.w;
        if (bump > 0) {
            float2 b = (s.nrm.sample(REP, uv * scale, layer, level(lod)).xy * 2 - 1) * bump;
            float3x3 M = float3x3(s.inst[h.inst].m[0].xyz, s.inst[h.inst].m[1].xyz, s.inst[h.inst].m[2].xyz);
            m.n = normalize(h.n - M * (T * b.x + B * b.y));
        }
        if (h.mat <= 1 && an.y > 0.9) {                 // thin brass dividers let into the terrazzo, as in a real floor
            float2 g = abs(fract(h.op.xz / 2 + 0.5) - 0.5) * 2;
            float fw = dist * length(s.u.camU.xyz) * 2 * s.u.res.w / cosv;
            float l = min(g.x, g.y), k = 1 - smoothstep(0.014, 0.014 + max(fw, 0.003), l);
            k *= saturate(0.02 / max(fw, 0.001));
            m.alb = mix(m.alb, float3(.80,.56,.27), k); m.metal = k; m.rough = mix(m.rough, 0.22, k);
        }
    } else if (h.mat == 2) { m.alb = float3(.86,.61,.29); m.metal = 1; m.rough = 0.17 + 0.10 * fbm(h.op.xz * 3 + h.op.y * 7, 4096, 3, 2); }
    else if (h.mat == 5) { m.alb = float3(.62,.80,.86); m.rough = 0.03; m.f0 = 0.08; }
    else if (h.mat == 6) { m.alb = float3(.74,.17,.10); m.rough = 0.42; }
    else if (h.mat == 7) { m.alb = h.tint.xyz * 0.55; m.rough = 0.015; m.f0 = 0.10; m.emi = h.tint.xyz * 0.55; }
    else if (h.mat == 8) { m.alb = 0.1; m.emi = h.tint.xyz * h.tint.w; m.rough = 0.4; }
    else if (h.mat == 9) { m.alb = float3(.22,.23,.25); m.metal = 1; m.rough = 0.34; }
    m.rough = clamp(m.rough, 0.01, 1.0);
    return m;
}
static float fogAt(thread const Scene& s, float3 p) { return smoothstep(0.0, 30.0, s.u.opt.y - p.y); }

/// Radiance along a secondary ray: one hit, sun with shadow, ambient from the panorama.
__attribute__((noinline)) static float3 radiance(thread const Scene& s, float3 ro, float3 rd, float lodMiss, float dist0, bool marble) {
    Hit h; bool hit = traceScene(s, ro, rd, 300, h);
    float mt = marble ? sphere(ro, rd, s.u.mPos) : -1;
    if (mt > 0.002 && (!hit || mt < h.t)) {
        float3 p = ro + rd * mt, n = normalize(p - s.u.mPos.xyz);
        float f = 0.05 + 0.95 * pow(1 - saturate(dot(n, -rd)), 5.0);
        float3 body = skyAt(s, refract(rd, n, 0.7), 4) * mix(float3(.55,.75,.72), float3(.9,.55,.25), saturate(0.5 + 2 * qinv(s.u.mRot, n).x));
        if (s.u.opt.x > 2.5) body = 0.25 * skyAt(s, n, 5);
        return mix(body, skyAt(s, reflect(rd, n), 3), f);
    }
    if (!hit) return skyAt(s, rd, lodMiss);
    Mtl m = surface(s, h, dist0 + h.t);
    float3 L = s.u.sunDir.xyz; float nl = saturate(dot(m.n, L));
    float vis = nl > 0 ? sunVis(s, h.p + h.gn * 0.002, L, marble) : 0;
    float3 amb = skyAt(s, normalize(m.n + float3(0, 0.15, 0)), 7) * 0.62;
    float3 c = m.alb * (1 - m.metal) * (s.u.sunCol.xyz * nl * vis + amb) + m.emi;
    float3 F0 = mix(float3(m.f0), m.alb, m.metal);
    float3 R = reflect(rd, m.n); float fr = pow(1 - saturate(dot(m.n, -rd)), 5.0);
    c += (F0 + (max(float3(1 - m.rough), F0) - F0) * fr) * skyAt(s, R, 1 + m.rough * 6) * (m.metal > 0.5 ? 0.8 : 0.45);
    float fg = fogAt(s, h.p);
    return fg > 0 ? mix(c, skyAt(s, rd, 2), fg) : c;
}

// ───────────── the marble ─────────────
struct Glass { float3 c; float a; };
static Glass inside(float3 q, float skin) {      // q in marble space, |q|<1
    Glass g; g.c = 0; g.a = 0;
    float rho = length(q.xz), ang = atan2(q.z, q.x);
    if (skin < 0.5) {                               // three twisted vanes
        float a = ang + q.y * 1.5; float k = a * 3 / (2 * PI); float id = floor(k + 0.5); float off = abs(k - id) * (2 * PI / 3) * rho;
        float w = 0.062 * smoothstep(0.80, 0.35, length(q)) + 0.012;
        float lim = 0.80 * sqrt(max(0.0, 1 - q.y * q.y * 1.15));
        g.a = (1 - smoothstep(w * 0.6, w, off)) * step(rho, lim);
        int i = wrapi(int(id), 3); g.c = i == 0 ? float3(1.0,.36,.05) : i == 1 ? float3(.98,.90,.74) : float3(.03,.42,.44);
        g.c = mix(g.c, float3(1,.93,.8), smoothstep(0.75, 0.95, rho / max(lim, 0.01)) * 0.6);
    } else if (skin < 1.5) {                        // smoky ultramarine swirl with silver flecks
        float a = ang * 2 + q.y * 5 + rho * 6; float v = sin(a) * 0.5 + 0.5; float sh = smoothstep(0.92, 0.7, length(q));
        g.a = pow(v, 3.0) * 0.55 * sh; g.c = mix(float3(.03,.09,.62), float3(.25,.65,1.0), v * v);
        float f = h1(int3(floor(q * 13 + 40))); if (f > 0.965) { g.a = sh; g.c = float3(1.3); }
    } else {                                        // ember ribbon
        float a = ang + q.y * 3.2; float rr = 0.55 + 0.13 * sin(q.y * 7); float off = abs(rho - rr);
        float v = smoothstep(-0.2, 0.5, sin(a * 2)); g.a = (1 - smoothstep(0.05, 0.08, off)) * v * smoothstep(.95, .75, abs(q.y));
        g.c = mix(float3(1.0,.10,.03), float3(1.0,.72,.15), 0.5 + 0.5 * sin(a * 6));
        float core = 1 - smoothstep(0.10, 0.17, rho); if (core * smoothstep(.8,.6,abs(q.y)) > g.a) { g.a = core * smoothstep(.8,.6,abs(q.y)); g.c = float3(.95,.93,.88); }
    }
    return g;
}
static float3 shadeMarble(thread const Scene& s, float3 ro, float3 rd, float t, thread uint& seed) {
    constant U& u = s.u; float r = u.mPos.w; float3 p = ro + rd * t, n = (p - u.mPos.xyz) / r, L = u.sunDir.xyz;
    float cosi = saturate(dot(n, -rd)); float3 R = reflect(rd, n);
    float vis = sunVis(s, u.mPos.xyz + L * (r + 0.01), L, false);
    float3 refl = radiance(s, p + n * 0.002, R, 0, t, false);
    if (u.opt.x > 2.5) {                            // solid marbles: brushed steel with a brass equator, or porcelain
        float3 q = qinv(u.mRot, n); float3 alb, F0; float rough; bool metal;
        if (u.opt.x < 3.5) { bool band = abs(q.y) < 0.16; bool line = abs(abs(q.y) - 0.18) < 0.02 || (abs(q.y) > .2 && fract(atan2(q.z, q.x) * 6 / (2 * PI)) < 0.03);
            F0 = band ? float3(.90,.62,.28) : float3(.62,.63,.65); if (line) F0 *= 0.15; alb = 0; metal = true; rough = 0.05; }
        else { float a = atan2(q.z, q.x); float w = sin(a * 5 + sin(q.y * 9) * 1.4) * sqrt(1 - q.y * q.y) + 0.35 * sin(q.y * 16); float k = smoothstep(0.42, 0.50, abs(w));
            alb = mix(float3(.86,.85,.80), float3(.02,.10,.36), k); F0 = 0.045; metal = false; rough = 0.04; }
        float3 F = F0 + (1 - F0) * pow(1 - cosi, 5.0);
        float3 hv = normalize(L - rd); float a2 = pow(rough + 0.03, 4.0) , nh = saturate(dot(n, hv)); float D = a2 / (PI * pow(nh * nh * (a2 - 1) + 1, 2.0));
        float3 c = refl * F + min(D * 0.25, 60.0) * F * u.sunCol.xyz * saturate(dot(n, L)) * vis;
        if (!metal) { float bounce = saturate(0.6 - 0.5 * n.y); float3 g = radiance(s, p + n * .002, normalize(n + float3(0, -0.6, 0)), 5, t, false);
            c += alb * (u.sunCol.xyz * saturate(dot(n, L)) * vis + mix(skyAt(s, n, 7), g, bounce) * 0.8); }
        return c;
    }
    float F = 0.04 + 0.96 * pow(1 - cosi, 5.0);
    float3 di = refract(rd, n, 1 / 1.5); float chord = -2 * dot(di, n) * r;
    float3 pe = p + di * chord, ne = (pe - u.mPos.xyz) / r; float3 dout = refract(di, -ne, 1.5); if (dot(dout, dout) < 0.5) dout = di;
    float3 back = radiance(s, pe + ne * 0.002, dout, 0.5, t, false);
    // march the coloured glass in marble space
    float3 q0 = qinv(u.mRot, n), qd = qinv(u.mRot, di), ql = qinv(u.mRot, L); float len = chord / r; const int N = 110;
    float3 acc = 0; float T = 1; float dt = len / N, x = dt * (0.35 + 0.3 * rnd(seed));
    float3 amb = skyAt(s, float3(0, 1, 0), 7) * 0.75 + skyAt(s, -rd, 7) * 0.25;
    float3 glow = radiance(s, u.mPos.xyz, float3(0, -1, 0), 5, t, false) * 0.35;
    for (int i = 0; i < N && T > 0.02; i++, x += dt) {
        float3 q = q0 + qd * x; if (dot(q, q) > 0.93) continue;
        Glass g = inside(q, u.opt.x); if (g.a < 0.01) continue;
        float a = 1 - pow(1 - min(g.a, 0.995), dt * 26);
        float lit = 0.35 + 0.65 * smoothstep(-0.7, 0.8, dot(q, ql));
        acc += T * a * g.c * (u.sunCol.xyz * vis * 0.42 * lit + amb * 0.8 + glow); T *= 1 - a;
    }
    float3 absorb = exp(-chord / r * (u.opt.x > 1.5 ? float3(.02,.07,.10) : u.opt.x > .5 ? float3(.22,.10,.02) : float3(.09,.03,.045)));
    float3 c = (acc + back * T) * absorb;
    // light gathered on the far side of the ball from the sun
    c += u.sunCol.xyz * vis * pow(saturate(dot(-L, ne) ), 14.0) * 0.55 * T;
    float glint = pow(saturate(dot(R, L)), 3500.0) * 90 + pow(saturate(dot(R, L)), 220.0) * 0.7;
    return mix(c, refl, F) + u.sunCol.xyz * glint * vis * 0.6;
}

// ───────────── main pass ─────────────
static float3 camDir(constant U& u, float2 px) { float2 q = px * u.res.zw * 2 - 1; return normalize(u.camF.xyz + u.camR.xyz * q.x - u.camU.xyz * q.y); }
static float2 project(float3 d, float3 R, float3 Up, float3 F, float2 res) {
    float z = dot(d, F); float2 q = float2(dot(d, R) / dot(R, R), -dot(d, Up) / dot(Up, Up)) / max(z, 1e-4); return (q * 0.5 + 0.5) * res;
}
static float3 cosine(float3 n, float2 r) { float a = r.x * 2 * PI, z = r.y * 2 - 1, k = sqrt(max(0.0, 1 - z * z)); return normalize(n * 1.001 + float3(k * cos(a), k * sin(a), z)); }

kernel void trace(instance_acceleration_structure as [[buffer(0)]], constant U& u [[buffer(1)]], const device Inst* inst [[buffer(2)]],
                  const device Vtx* v [[buffer(3)]], const device uint* idx [[buffer(4)]], const device uint* mat [[buffer(5)]],
                  texture2d_array<float> alb [[texture(0)]], texture2d_array<float> nrm [[texture(1)]], texture2d<float> sky [[texture(2)]],
                  texture2d<float, access::write> oCol [[texture(3)]], texture2d<float, access::write> oAlb [[texture(4)]], texture2d<float, access::write> oIrr [[texture(5)]],
                  texture2d<float, access::write> oND [[texture(6)]], texture2d<float, access::write> oMo [[texture(7)]], texture2d<float, access::write> oZ [[texture(8)]],
                  texture2d<float, access::write> oPz [[texture(9)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= uint(u.res.x) || g.y >= uint(u.res.y)) return;
    Scene s{as, inst, v, idx, mat, alb, nrm, sky, u};
    uint seed = hashu(uint3(g, uint(u.jit.z)));
    float2 px = float2(g) + 0.5 + u.jit.xy; float3 ro = u.camPos.xyz, rd = camDir(u, px);
    Hit h; bool hit = traceScene(s, ro, rd, 400, h);
    float mt = sphere(ro, rd, u.mPos);
    float3 col = 0, al = 0, prevD; float4 irr = 0, nd = float4(0, 0, 0, 1e4); float dist = 1e4, fog = 0;
    if (mt > 0 && (!hit || mt < h.t)) {
        float3 p = ro + rd * mt; dist = mt;   // coloured by marblePass
        nd = float4((p - u.mPos.xyz) / u.mPos.w, mt); prevD = p - u.mPos.xyz + u.mPrev.xyz - u.pPos.xyz; al = 0;
    } else if (!hit) {
        float lod = 0; col = skyAt(s, rd, lod); float mu = dot(rd, u.sunDir.xyz);
        col += u.sunCol.xyz * 26 * smoothstep(0.99988, 0.99994, mu); prevD = rd;
    } else {
        Mtl m = surface(s, h, h.t); dist = h.t; nd = float4(m.n, h.t);
        prevD = (inst[h.inst].pm * float4(h.op, 1)).xyz - u.pPos.xyz;
        float3 P = h.p + h.gn * 0.002, L = u.sunDir.xyz, V = -rd;
        al = m.alb * (1 - m.metal);
        // one cosine-weighted bounce gives sky light, contact shading and colour bleed together
        float3 gd = cosine(h.gn, float2(rnd(seed), rnd(seed)));
        float3 gi = radiance(s, P, gd, 5, h.t, true); float gl = max(gi.x, max(gi.y, gi.z)); if (gl > 6) gi *= 6 / gl;
        float3 T = normalize(abs(L.y) < 0.9 ? cross(L, float3(0,1,0)) : cross(L, float3(1,0,0))), B = cross(L, T);
        float ra = rnd(seed) * 2 * PI, rr = sqrt(rnd(seed)) * 0.011;
        float3 sd = normalize(L + (T * cos(ra) + B * sin(ra)) * rr);
        float vis = dot(h.gn, L) > 0 ? sunVis(s, P, sd, true) : 0;
        irr = float4(gi, vis);
        // specular: a real ray, slightly jittered by roughness
        float3 F0 = mix(float3(m.f0), m.alb, m.metal);
        float2 xi = float2(rnd(seed), rnd(seed)); float a = m.rough * m.rough;
        float ct = sqrt((1 - xi.y * 0.45) / (1 + (a * a - 1) * xi.y * 0.45)), st = sqrt(max(0.0, 1 - ct * ct)); float3 N = m.n;
        float3 tx = normalize(abs(N.y) < 0.9 ? cross(N, float3(0,1,0)) : cross(N, float3(1,0,0))), ty = cross(N, tx);
        float3 H = normalize(N * ct + (tx * cos(xi.x * 2 * PI) + ty * sin(xi.x * 2 * PI)) * st);
        float3 R = reflect(rd, H); if (dot(R, h.gn) < 0.01) R = normalize(R + h.gn * (0.02 - dot(R, h.gn)));
        float nv = saturate(dot(N, V)); float3 F = F0 + (max(float3(1 - m.rough), F0) - F0) * pow(1 - nv, 5.0);
        float3 sp = 0; if (max(F.x, max(F.y, F.z)) > 0.012) { sp = radiance(s, P, R, m.rough * 5, h.t, true); sp = min(sp, 14.0); }
        col = sp * F * (h.mat == 4 ? 0.4 : 1.0) + m.emi;
        float3 hv = normalize(L + V); float a2 = max(a * a, 2e-4), nh = saturate(dot(N, hv)), nl = saturate(dot(N, L));
        float D = a2 / (PI * pow(nh * nh * (a2 - 1) + 1, 2.0)); float k = a * 0.5 + 1e-3; float G = 1 / ((nl * (1 - k) + k) * (nv * (1 - k) + k) * 4);
        col += min(F0 * D * G, 24.0) * nl * u.sunCol.xyz * vis;
        if (h.mat == 7) {                           // prisms pass tinted light straight through
            float3 th = refract(rd, h.n, 1 / 1.35); float3 b = radiance(s, h.p + th * 0.5, th, 1, h.t, true);
            col += b * h.tint.xyz * 0.75; al *= 0.25;
        }
        al *= 1 - max(F.x, max(F.y, F.z)) * 0.8;
        fog = fogAt(s, h.p); if (fog > 0) col = mix(col, skyAt(s, rd, 1), fog);
        al *= 1 - fog;
    }
    // motion points from this pixel to where the same point was last frame
    float2 now = float2(g) + 0.5 + u.jit.xy, was = project(prevD, u.pR.xyz, u.pU.xyz, u.pF.xyz, u.res.xy);
    oCol.write(float4(min(col, 60), 1), g); oAlb.write(float4(sqrt(saturate(al)), 1), g); oIrr.write(irr, g); oND.write(nd, g);
    oMo.write(float4(was - now, 0, 0), g); oZ.write(float4(0.05 / max(dist * dot(rd, normalize(u.camF.xyz)), 0.05)), g); oPz.write(float4(hit || mt > 0 ? length(prevD) : 1e4), g);
}

kernel void marblePass(instance_acceleration_structure as [[buffer(0)]], constant U& u [[buffer(1)]], const device Inst* inst [[buffer(2)]],
                  const device Vtx* v [[buffer(3)]], const device uint* idx [[buffer(4)]], const device uint* mat [[buffer(5)]], constant uint2& org [[buffer(6)]],
                  texture2d_array<float> alb [[texture(0)]], texture2d_array<float> nrm [[texture(1)]], texture2d<float> sky [[texture(2)]],
                  texture2d<float, access::write> oCol [[texture(3)]], texture2d<float, access::read> nd [[texture(4)]], uint2 g [[thread_position_in_grid]]) {
    g += org; if (g.x >= uint(u.res.x) || g.y >= uint(u.res.y)) return;
    float3 rd = camDir(u, float2(g) + 0.5 + u.jit.xy); float mt = sphere(u.camPos.xyz, rd, u.mPos);
    if (mt <= 0 || abs(nd.read(g).w - mt) > 0.004 * mt + 0.002) return;
    Scene s{as, inst, v, idx, mat, alb, nrm, sky, u}; uint seed = hashu(uint3(g, uint(u.jit.z) + 77));
    oCol.write(float4(min(shadeMarble(s, u.camPos.xyz, rd, mt, seed), 60), 1), g);
}

// ───────────── denoising: accumulate over time, then smooth along surfaces ─────────────
kernel void temporal(texture2d<float, access::read> irr [[texture(0)]], texture2d<float, access::read> nd [[texture(1)]], texture2d<float, access::read> mo [[texture(2)]],
                     texture2d<float, access::read> pz [[texture(3)]], texture2d<float, access::read> hI [[texture(4)]], texture2d<float, access::read> hN [[texture(5)]],
                     texture2d<float, access::read> hL [[texture(6)]], texture2d<float, access::write> oI [[texture(7)]], texture2d<float, access::write> oL [[texture(8)]],
                     constant U& u [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    int2 R = int2(u.res.xy); if (int(g.x) >= R.x || int(g.y) >= R.y) return;
    float4 c = irr.read(g), n = nd.read(g);
    if (n.w > 9e3) { oI.write(c, g); oL.write(float4(0), g); return; }
    float2 q = float2(g) + mo.read(g).xy; int2 b = int2(floor(q)); float2 f = q - float2(b); float ez = pz.read(g).x;
    float4 sum = 0; float len = 0, ws = 0;
    for (int k = 0; k < 4; k++) {
        int2 o = int2(k & 1, k >> 1), p = b + o; if (any(p < 0) || any(p >= R)) continue;
        float4 pn = hN.read(uint2(p));
        if (abs(pn.w - ez) > 0.02 * ez + 0.03 || dot(pn.xyz, n.xyz) < 0.85) continue;
        float w = (o.x ? f.x : 1 - f.x) * (o.y ? f.y : 1 - f.y); sum += hI.read(uint2(p)) * w; len += hL.read(uint2(p)).x * w; ws += w;
    }
    if (ws < 0.05 || u.opt.z > 0.5) { oI.write(c, g); oL.write(float4(1), g); return; }
    sum /= ws; len = min(len / ws + 1, 40.0);
    // keep moving shadows honest: history may not leave the range seen nearby this frame
    float lo = 9, hi = -9, gm = 0, g2 = 0, cnt = 0;
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) { int2 p = clamp(int2(g) + int2(x, y), int2(0), R - 1); float4 s = irr.read(uint2(p)); if (nd.read(uint2(p)).w > 9e3) continue;
        lo = min(lo, s.w); hi = max(hi, s.w); float l = dot(s.xyz, float3(.3,.6,.1)); gm += l; g2 += l * l; cnt += 1; }
    gm /= cnt; float sd = sqrt(max(0.0, g2 / cnt - gm * gm)), hl = dot(sum.xyz, float3(.3,.6,.1));
    float cl = clamp(hl, gm - sd * 1.3 - 0.01, gm + sd * 1.3 + 0.01); if (cl != hl) { sum.xyz *= mix(1.0, cl / max(hl, 1e-4), 0.35); }
    float sv = clamp(sum.w, lo, hi);
    oI.write(float4(mix(sum.xyz, c.xyz, max(1 / len, 0.035)), mix(sv, c.w, max(1 / len, 0.14))), g); oL.write(float4(len), g);
}
kernel void smoothIrr(texture2d<float, access::read> i [[texture(0)]], texture2d<float, access::read> nd [[texture(1)]], texture2d<float, access::write> o [[texture(2)]],
                      constant U& u [[buffer(0)]], constant int& st [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
    int2 R = int2(u.res.xy); if (int(g.x) >= R.x || int(g.y) >= R.y) return;
    float4 c = i.read(g), n = nd.read(g); if (n.w > 9e3) { o.write(c, g); return; }
    float3 p0 = camDir(u, float2(g) + 0.5) * n.w; const float kw[3] = { 0.375, 0.25, 0.0625 };
    float3 s = 0; float w = 0, sv = 0, vw = 0; float lc = dot(c.xyz, float3(.3,.6,.1));
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
        int2 p = int2(g) + int2(x, y) * st; if (any(p < 0) || any(p >= R)) continue;
        float4 m = nd.read(uint2(p)); if (m.w > 9e3) continue;
        float4 v = i.read(uint2(p)); float3 q = camDir(u, float2(p) + 0.5) * m.w;
        float k = kw[abs(x)] * kw[abs(y)] * pow(saturate(dot(m.xyz, n.xyz)), 24.0) * exp(-abs(dot(q - p0, n.xyz)) * 40 / (0.2 + 0.1 * n.w));
        float gk = k * exp(-abs(dot(v.xyz, float3(.3,.6,.1)) - lc) / (0.35 * lc + 0.05));
        s += v.xyz * gk; w += gk;
        if (st == 1 && abs(x) < 2 && abs(y) < 2) { sv += v.w * k; vw += k; }
    }
    o.write(float4(w > 0 ? s / w : c.xyz, vw > 0 ? sv / vw : c.w), g);
}
kernel void combine(texture2d<float, access::read> c [[texture(0)]], texture2d<float, access::read> a [[texture(1)]], texture2d<float, access::read> i [[texture(2)]],
                    texture2d<float, access::read> nd [[texture(3)]], texture2d<float, access::write> o [[texture(4)]], constant U& u [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= uint(u.res.x) || g.y >= uint(u.res.y)) return;
    float3 al = a.read(g).xyz; al *= al; float4 r = i.read(g); float4 n = nd.read(g);
    float3 x = c.read(g).xyz + al * (r.xyz + u.sunCol.xyz * saturate(dot(n.xyz, u.sunDir.xyz)) * r.w);
    x *= u.opt.w; o.write(float4(x / (1 + max(x.x, max(x.y, x.z)) * 0.05), 1), g);
}

// ───────────── temporal upscaling: rebuild a sharp full-size image from jittered smaller ones ─────────────
static float3 toY(float3 c) { return float3(dot(c, float3(.25,.5,.25)), dot(c, float3(.5,0,-.5)), dot(c, float3(-.25,.5,-.25))); }
static float3 toC(float3 y) { return float3(y.x + y.y - y.z, y.x + y.z, y.x - y.y - y.z); }
kernel void upscale(texture2d<float, access::read> lit [[texture(0)]], texture2d<float, access::read> mo [[texture(1)]], texture2d<float, access::read> z [[texture(2)]],
                    texture2d<float> hist [[texture(3)]], texture2d<float, access::write> o [[texture(4)]], constant U& u [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float2 os = float2(o.get_width(), o.get_height()), uv = (float2(g) + 0.5) / os, p = uv * u.res.xy; int2 R = int2(u.res.xy), c = int2(floor(p - u.jit.xy));
    float k = os.x * u.res.z; float3 sum = 0, m1 = 0, m2 = 0, soft = 0; float ws = 0, ss = 0, conf = 0, zb = -1; float2 mv = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        int2 i = clamp(c + int2(x, y), int2(0), R - 1); float3 v = toY(lit.read(uint2(i)).xyz);
        float2 d = float2(c + int2(x, y)) + 0.5 + u.jit.xy - p; float w = exp(-dot(d, d) * k * k * 1.1);
        sum += v * w / (1 + v.x); ws += w / (1 + v.x); conf = max(conf, w); float w2 = exp(-dot(d, d) * 1.7); soft += v * w2 / (1 + v.x); ss += w2 / (1 + v.x); m1 += v; m2 += v * v;
        float dz = z.read(uint2(i)).x; if (dz > zb) { zb = dz; mv = mo.read(uint2(i)).xy; }
    }
    float3 cur = sum / max(ws, 1e-5); soft /= max(ss, 1e-5); m1 /= 9; m2 /= 9; float3 sd = sqrt(max(m2 - m1 * m1, 0.0));
    float2 huv = uv + mv * u.res.zw;
    if (u.opt.z > 0.5 || any(huv < 0) || any(huv > 1)) { o.write(float4(max(toC(soft), 0.0), 1), g); return; }
    // Catmull-Rom history lookup keeps repeated resampling from blurring
    float2 sp = huv * os, t1 = floor(sp - 0.5) + 0.5, f = sp - t1;
    float2 w0 = f * (-0.5 + f * (1 - 0.5 * f)), w1 = 1 + f * f * (-2.5 + 1.5 * f), w2 = f * (0.5 + f * (2 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f), w12 = w1 + w2;
    float2 a = (t1 - 1) / os, b = (t1 + w2 / w12) / os, e = (t1 + 2) / os;
    float4 h = hist.sample(LIN, float2(b.x, b.y)) * (w12.x * w12.y) + hist.sample(LIN, float2(a.x, b.y)) * (w0.x * w12.y) + hist.sample(LIN, float2(e.x, b.y)) * (w3.x * w12.y)
             + hist.sample(LIN, float2(b.x, a.y)) * (w12.x * w0.y) + hist.sample(LIN, float2(b.x, e.y)) * (w12.x * w3.y);
    float hw = w12.x * w12.y + w0.x * w12.y + w3.x * w12.y + w12.x * w0.y + w12.x * w3.y;
    float3 H = toY(max(h.xyz / hw, 0.0)); float speed = length(mv) * k;
    float3 ext = sd * mix(1.6, 1.0, saturate(speed / 12)) + 0.002, q = (H - m1) / ext; float mq = max(abs(q.x), max(abs(q.y), abs(q.z)));
    if (mq > 1) H = m1 + (H - m1) / mq;
    float stale = saturate(mq - 0.8); cur = mix(cur, soft, stale); H = mix(H, soft, stale * 0.5);   // no usable past here: prefer smooth over blocky
    float al = clamp(conf * mix(0.10, 0.16, saturate(speed / 12)), 0.015, 0.2), wc = al / (1 + cur.x), wh = (1 - al) / (1 + H.x);
    o.write(float4(max(toC((cur * wc + H * wh) / (wc + wh)), 0.0), 1), g);
}

// ───────────── finishing ─────────────
kernel void bloomDown(texture2d<float> i [[texture(0)]], texture2d<float, access::write> o [[texture(1)]], constant float& first [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float2 r = 1 / float2(o.get_width(), o.get_height()), uv = (float2(g) + 0.5) * r; float3 s = 0; float w = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float3 c = i.sample(LIN, uv + float2(x, y) * r * 0.55).xyz; float k = (x ? 1 : 2) * (y ? 1 : 2);
        if (first > 0) { float l = max(c.x, max(c.y, c.z)); c *= smoothstep(1.0, 3.5, l); k /= 1 + l * 0.2; } s += c * k; w += k; }
    o.write(float4(s / w, 1), g);
}
kernel void bloomUp(texture2d<float> lo [[texture(0)]], texture2d<float> same [[texture(1)]], texture2d<float, access::write> o [[texture(2)]], uint2 g [[thread_position_in_grid]]) {
    float2 r = 1 / float2(o.get_width(), o.get_height()), uv = (float2(g) + 0.5) * r; float3 s = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) s += lo.sample(LIN, uv + float2(x, y) * r * 1.6).xyz * (x ? 1 : 2) * (y ? 1 : 2) / 16;
    o.write(float4(s * 0.75 + same.sample(LIN, uv).xyz * 0.5, 1), g);
}
struct VO { float4 p [[position]]; float2 uv; };
vertex VO fsv(uint i [[vertex_id]]) { float2 q = float2((i << 1) & 2, i & 2); return { float4(q * 2 - 1, 0, 1), float2(q.x, 1 - q.y) }; }
static float3 aces(float3 x) { // fitted filmic curve with hue-preserving matrix (Hill)
    const float3x3 A = float3x3(float3(.59719,.07600,.02840), float3(.35458,.90834,.13383), float3(.04823,.01566,.83777));
    const float3x3 B = float3x3(float3(1.60475,-.10208,-.00327), float3(-.53108,1.10813,-.07276), float3(-.07367,-.00605,1.07602));
    x = A * x; x = (x * (x + 0.0245786) - 0.000090537) / (x * (0.983729 * x + 0.4329510) + 0.238081); return saturate(B * x);
}
fragment float4 finish(VO in [[stage_in]], texture2d<float> c [[texture(0)]], texture2d<float> b [[texture(1)]], constant float4& k [[buffer(0)]]) {
    float2 r = 1 / float2(c.get_width(), c.get_height());
    float3 x = c.sample(LIN, in.uv).xyz;
    float3 nb = (c.sample(LIN, in.uv + float2(r.x, 0)).xyz + c.sample(LIN, in.uv - float2(r.x, 0)).xyz + c.sample(LIN, in.uv + float2(0, r.y)).xyz + c.sample(LIN, in.uv - float2(0, r.y)).xyz) / 4;
    x = max(0.0, x + clamp((x - nb) * 0.35, -0.12, 0.12)); x = x / max(0.02, 1 - max(x.x, max(x.y, x.z)) * 0.05);
    x += b.sample(LIN, in.uv).xyz * 0.10;
    float2 q = in.uv - 0.5; x *= 1 - dot(q, q) * 0.42;
    x = aces(x * 1.55); x = pow(x, 1 / 2.2);
    float l = dot(x, float3(.3,.6,.1)); x = mix(float3(l), x, 1.07);
    x = mix(x, x * float3(.55,.55,.6), k.y);
    uint sd = hashu(uint3(uint2(in.p.xy), uint(k.x))); x += (rnd(sd) - 0.5) * 0.012;
    return float4(x, 1);
}
