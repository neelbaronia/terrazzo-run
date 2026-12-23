import Foundation
import simd

struct Pose { var p: V3; var q: simd_quatf
    static let id = Pose(p: .zero, q: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) }

/// A rigid collider: static level geometry or a kinematic mover.
final class Body {
    var tris: [Tri]
    var pose = Pose.id, prev = Pose.id
    var lo = V3(repeating: 1e9), hi = V3(repeating: -1e9)
    var radius: Float = 0
    var isStatic: Bool
    var enabled = true
    var touched = false
    init(_ t: [Tri], isStatic: Bool) {
        tris = t; self.isStatic = isStatic
        for x in t { lo = min(lo, x.lo); hi = max(hi, x.hi); radius = max(radius, max(length(x.a), max(length(x.b), length(x.c)))) }
    }
}

struct Contact { var p: V3, n: V3, depth: Float, face: Bool, vel: V3, surf: Surf, body: Int; var jn: Float = 0; var bounce: Float = 0 }

struct MoveInput { var dir = SIMD2<Float>(0, 0); var jump = false }

struct Wind { var pos: V3, dir: V3, radius: Float, length: Float, strength: Float }

/// Rolling-sphere dynamics. Unit mass, solid-sphere inertia (2/5 r^2).
struct Marble {
    static let r: Float = 0.4
    static let gravity: Float = 20
    static let maxRoll: Float = 13
    var p = V3.zero, v = V3.zero, w = V3.zero
    var q = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var gravityScale: Float = 1
    var sinceGround: Float = 1, sinceJump: Float = 1, jumpBuffer: Float = 0
    var grounded: Bool { sinceGround < 0.05 }
    var groundSurf = Surf.stone
    // per-frame reports for audio
    var hit: Float = 0, hitSurf = Surf.stone, jumped = false, slip: Float = 0

    mutating func step(_ dt: Float, _ inp: MoveInput, _ bodies: [Body], _ winds: [Wind]) {
        let r = Marble.r
        v.y -= Marble.gravity * gravityScale * dt
        for f in winds {
            let d = p - f.pos, h = dot(d, f.dir)
            let rad = length(d - f.dir * h)
            if h > -0.5 && h < f.length && rad < f.radius {
                let k = f.strength * (1 - max(h, 0) / f.length) * (1 - 0.35 * rad / f.radius)
                v += f.dir * k * dt
                v -= f.dir * dot(v, f.dir) * 0.9 * dt
            }
        }
        let want = V3(inp.dir.x, 0, inp.dir.y)
        let mag = min(length(want), 1)
        sinceGround += dt; sinceJump += dt
        jumpBuffer = inp.jump ? 0.1 : max(0, jumpBuffer - dt)

        var cs = contacts(bodies)
        var onGround = false
        for c in cs where c.n.y > 0.3 { onGround = true; groundSurf = c.surf }
        if !cs.isEmpty { sinceGround = onGround ? 0 : sinceGround }

        if !cs.isEmpty {
            // Drive: torque toward the spin that would roll us along the wanted direction.
            let grip: Float = groundSurf == .ice ? 0.5 : 1
            if mag > 0.02 {
                let axis = cross(V3(0, 1, 0), want / max(length(want), 1e-5))
                let target = axis * (Marble.maxRoll * mag / r)
                var d = target - V3(w.x, w.y * 0.9, w.z)
                let along = dot(w, axis)
                if along > Marble.maxRoll * mag / r { d -= axis * dot(d, axis) }  // never brake a fast marble that is still being pushed
                let lim = 15 * 3.5 / r * dt * grip
                let l = length(d); if l > lim { d *= lim / l }
                w += d
            } else {
                let l = length(w), lim = 7 * 3.5 / r * dt * grip
                w *= l > lim ? (1 - lim / l) : 0
            }
        } else if mag > 0.02 {
            let dir = want / length(want)
            if dot(v, dir) < Marble.maxRoll * 0.8 { v += want * 7 * dt }
        }

        // Contact solve: normal + Coulomb friction acting at the contact patch.
        for i in cs.indices {
            let vn = dot(v - cs[i].vel, cs[i].n)
            let e: Float = cs[i].surf == .rubber ? 0.0 : 0.38
            if vn < -1.6 { cs[i].bounce = -vn * e }
            if -vn > hit { hit = -vn; hitSurf = cs[i].surf }
            if cs[i].surf == .bumper { cs[i].bounce = 13 }
            if cs[i].surf == .rubber && cs[i].n.y > 0.6 { cs[i].bounce = 15.5; hit = max(hit, 9); hitSurf = .rubber }
        }
        for _ in 0..<6 {
            for i in cs.indices {
                let n = cs[i].n
                let vn = dot(v - cs[i].vel, n)
                let old = cs[i].jn
                cs[i].jn = max(0, old + (cs[i].bounce - vn))
                v += n * (cs[i].jn - old)
                let rv = -n * r
                var slipV = v + cross(w, rv) - cs[i].vel
                slipV -= n * dot(slipV, n)
                let s = length(slipV)
                if s > 1e-5 {
                    let mu: Float = cs[i].surf == .ice ? 0.05 : 1.0
                    let j = min(s / 3.5, mu * max(cs[i].jn, 0) * 0.35)
                    let imp = slipV * (-j / s)
                    v += imp
                    w += cross(rv, imp) * (2.5 / (r * r))
                    slip = max(slip, s)
                }
            }
        }
        if jumpBuffer > 0 && sinceJump > 0.2 && sinceGround < 0.07 {
            var n = V3(0, 1, 0); var base = V3.zero
            if let c = cs.max(by: { $0.n.y < $1.n.y }), c.n.y > 0.3 { n = normalize(c.n + V3(0, 0.6, 0)); base = c.vel }
            let cur = dot(v - base, n)
            if cur < 7.6 { v += n * (7.6 - cur) }
            sinceJump = 0; jumpBuffer = 0; sinceGround = 1; jumped = true
        }
        for c in cs { bodies[c.body].touched = true; if c.depth > 0.0005 { p += c.n * (c.depth - 0.0005) * 0.6 } }
        let sp = length(v); if sp > 45 { v *= 45 / sp }
        w *= 1 - 0.15 * dt
        p += v * dt
        let wl = length(w)
        if wl > 1e-4 { q = simd_normalize(simd_quatf(angle: wl * dt, axis: w / wl) * q) }
    }

    private func contacts(_ bodies: [Body]) -> [Contact] {
        let r = Marble.r
        var out: [Contact] = []
        for (bi, b) in bodies.enumerated() where b.enabled {
            var c = p
            if !b.isStatic {
                if simd_length(p - b.pose.p) > b.radius + r { continue }
                c = b.pose.q.inverse.act(p - b.pose.p)
            }
            if any(c + r .< b.lo) || any(c - r .> b.hi) { continue }
            b.tris.withUnsafeBufferPointer { ts in
                for t in ts {
                    if c.x + r < t.lo.x || c.x - r > t.hi.x || c.z + r < t.lo.z || c.z - r > t.hi.z || c.y + r < t.lo.y || c.y - r > t.hi.y { continue }
                    let side = dot(c - t.a, t.n)
                    if side < -0.15 || side > r { continue }
                    let (q, face) = closest(c, t)
                    let d = c - q, l = length(d)
                    if l >= r || l < 1e-6 { continue }
                    let n = face ? t.n : d / l
                    if dot(n, t.n) < 0 { continue }
                    let depth = face ? r - side : r - l
                    var wp = q, wn = n, vel = V3.zero
                    if !b.isStatic {
                        wp = b.pose.p + b.pose.q.act(q); wn = b.pose.q.act(n)
                        vel = (wp - (b.prev.p + b.prev.q.act(q))) / PHYS_DT
                    }
                    out.append(Contact(p: wp, n: wn, depth: depth, face: face, vel: vel, surf: t.surf, body: bi))
                }
            }
        }
        if out.count < 2 { return out }
        // Drop seams: an edge contact lying in the plane of a face we already rest on is not a real edge.
        var keep = out.filter { $0.face }
        for e in out where !e.face {
            if keep.contains(where: { dot(e.p - $0.p, $0.n) < 0.012 && ($0.face || dot(e.n, $0.n) > 0.995) }) { continue }
            keep.append(e)
        }
        var res: [Contact] = []
        for k in keep where !res.contains(where: { dot($0.n, k.n) > 0.9999 && $0.body == k.body }) { res.append(k) }
        return res
    }
}
let PHYS_DT: Float = 1.0 / 240

/// Closest point on a triangle; `face` is true when it lies in the interior.
func closest(_ p: V3, _ t: Tri) -> (V3, Bool) {
    let ab = t.b - t.a, ac = t.c - t.a, ap = p - t.a
    let d1 = dot(ab, ap), d2 = dot(ac, ap)
    if d1 <= 0 && d2 <= 0 { return (t.a, false) }
    let bp = p - t.b, d3 = dot(ab, bp), d4 = dot(ac, bp)
    if d3 >= 0 && d4 <= d3 { return (t.b, false) }
    let vc = d1 * d4 - d3 * d2
    if vc <= 0 && d1 >= 0 && d3 <= 0 { return (t.a + ab * (d1 / (d1 - d3)), false) }
    let cp = p - t.c, d5 = dot(ab, cp), d6 = dot(ac, cp)
    if d6 >= 0 && d5 <= d6 { return (t.c, false) }
    let vb = d5 * d2 - d1 * d6
    if vb <= 0 && d2 >= 0 && d6 <= 0 { return (t.a + ac * (d2 / (d2 - d6)), false) }
    let va = d3 * d6 - d5 * d4
    if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 { return (t.b + (t.c - t.b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))), false) }
    let k = 1 / (va + vb + vc)
    return (t.a + ab * (vb * k) + ac * (vc * k), true)
}

/// Segment cast used to keep the camera out of the scenery. Returns fraction 0...1.
func rayFraction(_ o: V3, _ d: V3, _ bodies: [Body]) -> Float {
    var best: Float = 1
    for b in bodies where b.enabled {
        var ro = o, rd = d
        if !b.isStatic { let qi = b.pose.q.inverse; ro = qi.act(o - b.pose.p); rd = qi.act(d) }
        let slo = min(ro, ro + rd), shi = max(ro, ro + rd)
        for t in b.tris {
            if any(slo .> t.hi) || any(shi .< t.lo) { continue }
            let den = dot(rd, t.n); if den > -1e-6 { continue }
            let k = dot(t.a - ro, t.n) / den
            if k < 0 || k >= best { continue }
            let (q, f) = closest(ro + rd * k, t)
            if f || length(q - (ro + rd * k)) < 1e-3 { best = k }
        }
    }
    return best
}
