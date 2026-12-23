import Foundation
import simd

typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>
let TAU = Float.pi * 2

enum Mat: UInt32 { case terrazzo = 0, dark, brass, walnut, stone, ice, rubber, prism, glow, steel, terracotta }

/// Physical behaviour of a surface.
enum Surf: UInt8 { case stone, ice, rubber, bumper }

struct Tri { var a: V3, b: V3, c: V3, n: V3, lo: V3, hi: V3, surf: Surf }

/// Render geometry plus an optional, simpler collision hull.
struct Mesh {
    var verts: [Float] = []      // px py pz nx ny nz
    var idx: [UInt32] = []
    var mats: [UInt32] = []
    var tris: [Tri] = []

    var vcount: Int { verts.count / 6 }

    @discardableResult mutating func v(_ p: V3, _ n: V3) -> UInt32 {
        verts += [p.x, p.y, p.z, n.x, n.y, n.z]
        return UInt32(vcount - 1)
    }
    /// Adds a triangle, flipping the winding if needed so it agrees with its normals.
    mutating func tri(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ m: Mat) {
        idx += [a, b, c]; mats.append(m.rawValue)
    }
    mutating func quad(_ p: [V3], _ n: [V3], _ m: Mat) {
        let i = (0..<4).map { v(p[$0], n[$0]) }
        tri(i[0], i[1], i[2], m); tri(i[0], i[2], i[3], m)
    }
    mutating func collide(_ a: V3, _ b: V3, _ c: V3, out: V3, _ s: Surf) {
        var n = cross(b - a, c - a)
        let l = length(n)
        if l < 1e-7 { return }
        n /= l
        if dot(n, out) < 0 { n = -n }
        tris.append(Tri(a: a, b: b, c: c, n: n, lo: min(a, min(b, c)), hi: max(a, max(b, c)), surf: s))
    }
    mutating func append(_ o: Mesh, _ x: simd_float4x4 = matrix_identity_float4x4) {
        let base = UInt32(vcount)
        func P(_ p: V3) -> V3 { let q = x * V4(p, 1); return V3(q.x, q.y, q.z) }
        func N(_ p: V3) -> V3 { let q = x * V4(p, 0); return normalize(V3(q.x, q.y, q.z)) }
        for i in 0..<o.vcount {
            let k = i * 6
            v(P(V3(o.verts[k], o.verts[k+1], o.verts[k+2])), N(V3(o.verts[k+3], o.verts[k+4], o.verts[k+5])))
        }
        idx += o.idx.map { $0 + base }
        mats += o.mats
        for t in o.tris { collide(P(t.a), P(t.b), P(t.c), out: N(t.n), t.surf) }
    }

    // MARK: primitives

    /// Box with chamfered edges whose normals blend, so edges catch the light like real cut stone.
    static func box(_ size: V3, at c: V3 = .zero, bevel bv: Float = 0.03, _ m: Mat, top: Mat? = nil,
                    solid: Bool = false, surf: Surf = .stone) -> Mesh {
        var r = Mesh()
        let h = size / 2
        let b = min(bv, min(h.x, min(h.y, h.z)) * 0.9)
        let ax: [V3] = [V3(1,0,0), V3(0,1,0), V3(0,0,1)]
        let inn = h - V3(repeating: b)
        // point on face `f` (axis,sign) at inner corner signs
        func pt(_ f: Int, _ s: V3) -> V3 { var p = s * inn; p[f] = s[f] * h[f]; return c + p }
        for f in 0..<3 { for sg in [Float(-1), 1] {
            let u = (f + 1) % 3, w = (f + 2) % 3
            var ps: [V3] = []
            for (a, d) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                var s = V3.zero; s[f] = sg; s[u] = a; s[w] = d
                ps.append(pt(f, s))
            }
            r.quad(ps, Array(repeating: ax[f] * sg, count: 4), f == 1 && sg > 0 ? (top ?? m) : m)
        } }
        for f in 0..<3 { let g = (f + 1) % 3, e = (f + 2) % 3
            for s1 in [Float(-1), 1] { for s2 in [Float(-1), 1] {
                var a = V3.zero; a[f] = s1; a[g] = s2; a[e] = -1
                var d = a; d[e] = 1
                let mm = (f == 1 && s1 > 0) || (g == 1 && s2 > 0) ? (top ?? m) : m
                r.quad([pt(f, a), pt(g, a), pt(g, d), pt(f, d)],
                       [ax[f]*s1, ax[g]*s2, ax[g]*s2, ax[f]*s1], mm)
            } }
        }
        for x in [Float(-1), 1] { for y in [Float(-1), 1] { for z in [Float(-1), 1] {
            let s = V3(x, y, z)
            let i = r.v(pt(0, s), ax[0]*x), j = r.v(pt(1, s), ax[1]*y), k = r.v(pt(2, s), ax[2]*z)
            r.tri(i, j, k, y > 0 ? (top ?? m) : m)
        } } }
        if solid { r.solidBox(size, c, surf) }
        return r
    }
    mutating func solidBox(_ size: V3, _ c: V3, _ surf: Surf) {
        let h = size / 2
        for f in 0..<3 { for sg in [Float(-1), 1] {
            let u = (f + 1) % 3, w = (f + 2) % 3
            var ps: [V3] = []
            for (a, d) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                var s = V3.zero; s[f] = sg; s[u] = a; s[w] = d
                ps.append(c + s * h)
            }
            var n = V3.zero; n[f] = sg
            collide(ps[0], ps[1], ps[2], out: n, surf); collide(ps[0], ps[2], ps[3], out: n, surf)
        } }
    }

    /// Surface of revolution about +Y. `profile` runs (radius, y); sharp corners are split automatically.
    static func lathe(_ profile: [SIMD2<Float>], seg: Int = 48, _ mat: (Int) -> Mat, solid: Bool = false, surf: Surf = .stone) -> Mesh {
        var r = Mesh()
        let n = profile.count
        var en: [SIMD2<Float>] = []
        for i in 0..<(n - 1) { let d = profile[i+1] - profile[i]; en.append(normalize(SIMD2(d.y, -d.x))) }
        for i in 0..<(n - 1) {
            func nn(_ k: Int, _ o: Int) -> SIMD2<Float> {
                if k < 0 || k >= en.count { return en[i] }
                return dot(en[k], en[o]) > 0.8 ? normalize(en[k] + en[o]) : en[o]
            }
            let n0 = nn(i - 1, i), n1 = nn(i + 1, i)
            for s in 0..<seg {
                let a0 = Float(s) / Float(seg) * TAU, a1 = Float(s + 1) / Float(seg) * TAU
                func P(_ q: SIMD2<Float>, _ a: Float) -> V3 { V3(q.x * cos(a), q.y, q.x * sin(a)) }
                let p = [P(profile[i], a0), P(profile[i+1], a0), P(profile[i+1], a1), P(profile[i], a1)]
                r.quad(p, [P(n0, a0), P(n1, a0), P(n1, a1), P(n0, a1)], mat(i))
                if solid {
                    let o = P(en[i], (a0 + a1) / 2)
                    r.collide(p[0], p[1], p[2], out: o, surf); r.collide(p[0], p[2], p[3], out: o, surf)
                }
            }
        }
        return r
    }

    static func torus(_ R: Float, _ q: Float, seg: Int = 64, ring: Int = 14, _ m: Mat) -> Mesh {
        lathe((0...ring).map { let a = Float($0) / Float(ring) * TAU; return SIMD2(R + q * cos(a), q * sin(a)) }, seg: seg, { _ in m })
    }

    struct Frame { var p: V3, right: V3, up: V3 }
    /// Sweeps a closed (x,y) section along frames. Section runs so that outward is to the left of travel.
    static func sweep(_ fr: [Frame], _ sec: [SIMD2<Float>], _ mat: (Int) -> Mat, surf: Surf = .stone) -> Mesh {
        var r = Mesh()
        let n = sec.count
        let area = (0..<n).reduce(Float(0)) { $0 + sec[$1].x * sec[($1+1)%n].y - sec[($1+1)%n].x * sec[$1].y }
        let sgn: Float = area > 0 ? 1 : -1
        let en = (0..<n).map { i -> SIMD2<Float> in let d = sec[(i+1)%n] - sec[i]; return normalize(SIMD2(d.y, -d.x)) * sgn }
        func blend(_ a: Int, _ b: Int) -> SIMD2<Float> { dot(en[a], en[b]) > 0.85 ? normalize(en[a] + en[b]) : en[b] }
        for i in 0..<n {
            let j = (i + 1) % n, n0 = blend((i + n - 1) % n, i), n1 = blend(j, i)
            for k in 0..<(fr.count - 1) {
                let A = fr[k], B = fr[k+1]
                func P(_ f: Frame, _ q: SIMD2<Float>) -> V3 { f.p + f.right * q.x + f.up * q.y }
                func N(_ f: Frame, _ q: SIMD2<Float>) -> V3 { normalize(f.right * q.x + f.up * q.y) }
                let p = [P(A, sec[i]), P(A, sec[j]), P(B, sec[j]), P(B, sec[i])]
                r.quad(p, [N(A, n0), N(A, n1), N(B, n1), N(B, n0)], mat(i))
                let o = N(A, en[i])
                r.collide(p[0], p[1], p[2], out: o, surf); r.collide(p[0], p[2], p[3], out: o, surf)
            }
        }
        // end caps (thin quads between matching section edges would be wrong for concave shapes, so fan from ear pairs)
        for (f, s) in [(fr[0], Float(-1)), (fr[fr.count-1], Float(1))] {
            let nn = normalize(cross(f.up, f.right)) * s
            for i in 0..<(n / 2 - 1) {
                let q = [i, i + 1, n - 2 - i, n - 1 - i].map { f.p + f.right * sec[$0].x + f.up * sec[$0].y }
                r.quad(q, Array(repeating: nn, count: 4), mat(0))
            }
        }
        return r
    }
}

func trs(_ p: V3, _ q: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), _ s: Float = 1) -> simd_float4x4 {
    var m = simd_float4x4(q)
    m.columns.0 *= s; m.columns.1 *= s; m.columns.2 *= s
    m.columns.3 = V4(p, 1)
    return m
}
func rot(_ a: Float, _ ax: V3) -> simd_quatf { simd_quatf(angle: a, axis: normalize(ax)) }
