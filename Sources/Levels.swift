import Foundation
import simd

enum Power: Int { case none = 0, dash, leap, glide, anchor
    var name: String { ["", "Dash", "Leap", "Glide", "Anchor"][rawValue] }
    var blurb: String { ["", "a burst of speed", "one enormous jump", "fall like a feather", "stop dead, instantly"][rawValue] }
    var tint: V3 { [V3(1,1,1), V3(1.0,0.36,0.10), V3(0.25,0.85,0.35), V3(0.35,0.65,1.0), V3(0.75,0.35,0.95)][rawValue] }
}
enum PickKind { case prism, power(Power), clock }
struct Pickup { var kind: PickKind; var p: V3; var taken = false; var back: Float = 0 }

/// Pose of a moving part as a pure function of level time.
enum Motion {
    case still(V3)
    case slide(V3, V3, period: Float, phase: Float)
    case spin(V3, speed: Float, phase: Float)
    func pose(_ t: Float) -> Pose {
        switch self {
        case .still(let p): return Pose(p: p, q: Pose.id.q)
        case .slide(let a, let b, let T, let ph):
            let c = 0.5 - 0.5 * cos((t / T + ph) * TAU)
            let k = min(max(c * 1.3 - 0.15, 0), 1)          // dwell at both ends
            let s = k * k * (3 - 2 * k)
            return Pose(p: a + (b - a) * s, q: Pose.id.q)
        case .spin(let p, let w, let ph): return Pose(p: p, q: rot(t * w + ph, V3(0, 1, 0)))
        }
    }
}
struct Part { var mesh: Mesh; var motion: Motion; var solid = true; var crumble = false }

enum BotOp { case go(Float, Float, Float), jump, use, hold(Float), near(Int, V3), push(Float) }

struct Theme { var sunDir: V3, sunCol: V3, zenith: V3, horizon: V3, cloud: V3, exposure: Float
    static let morning = Theme(sunDir: normalize(V3(-0.55, 0.52, -0.45)), sunCol: V3(4.6, 3.9, 3.0), zenith: V3(0.07, 0.24, 0.70), horizon: V3(0.66, 0.78, 0.92), cloud: V3(1, 1, 1), exposure: 0.62)
    static let noon = Theme(sunDir: normalize(V3(0.35, 0.80, -0.30)), sunCol: V3(5.0, 4.6, 4.0), zenith: V3(0.04, 0.19, 0.66), horizon: V3(0.54, 0.74, 0.95), cloud: V3(1, 1, 1), exposure: 0.55)
    static let golden = Theme(sunDir: normalize(V3(0.70, 0.27, -0.62)), sunCol: V3(5.6, 3.2, 1.5), zenith: V3(0.16, 0.26, 0.52), horizon: V3(1.0, 0.68, 0.44), cloud: V3(1, 0.93, 0.88), exposure: 0.72)
    static let dusk = Theme(sunDir: normalize(V3(-0.72, 0.20, -0.60)), sunCol: V3(4.6, 1.9, 1.0), zenith: V3(0.07, 0.12, 0.40), horizon: V3(0.88, 0.50, 0.42), cloud: V3(0.90, 0.84, 0.98), exposure: 0.74)
}

final class Level {
    let name: String, hint: String, par: Float, theme: Theme
    var stat = Mesh(), parts: [Part] = [], picks: [Pickup] = [], winds: [Wind] = []
    var checks: [V3] = [], goal = V3.zero, start = V3.zero, yaw: Float = 0
    var bot: [BotOp] = []
    var killY: Float = -100
    var loop: (z: Float, R: Float, shift: Float)? = nil      // a loop whose track slides sideways by `shift`
    var sideView: (lo: V3, hi: V3, eye: V3)? = nil
    init(_ n: String, _ h: String, par: Float, _ t: Theme, _ build: (Level) -> Void) {
        name = n; hint = h; self.par = par; theme = t
        build(self)
        killY = (stat.tris.map { $0.lo.y }.min() ?? 0) - 7
        // Supporting columns fall away into the cloud, one under each large slab.
        for c in columns {
            let r: Float = c.w
            stat.append(Mesh.lathe([.init(0.01, -1.0), .init(r * 1.5, -1.0), .init(r * 1.5, -1.25), .init(r * 1.12, -1.6), .init(r, -1.7), .init(r, -70)],
                                   seg: 32, { $0 == 1 ? .brass : .stone }), trs(V3(c.x, c.y, c.z)))
        }
    }
    private var columns: [V4] = []

    // MARK: building blocks. `y` is always the height of the walking surface.
    static func slab(_ w: Float, _ d: Float, top: Mat = .terrazzo, surf: Surf = .stone) -> Mesh {
        var m = Mesh.box(V3(w, 0.34, d), at: V3(0, -0.17, 0), bevel: 0.035, .stone, top: top)
        m.append(Mesh.box(V3(w - 0.06, 0.07, d - 0.06), at: V3(0, -0.37, 0), bevel: 0.01, .brass))
        m.append(Mesh.box(V3(w - 0.24, 0.5, d - 0.24), at: V3(0, -0.65, 0), bevel: 0.03, .walnut))
        m.solidBox(V3(w, 0.9, d), V3(0, -0.45, 0), surf)
        return m
    }
    func plat(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ top: Mat = .terrazzo, _ surf: Surf = .stone, column: Bool = true) {
        stat.append(Level.slab(w, d, top: top, surf: surf), trs(V3(x, y, z)))
        if column && min(w, d) >= 4.9 { columns.append(V4(x, y, z, min(min(w, d) * 0.13, 1.3))) }
    }
    static func frame(_ a: V3, _ b: V3) -> simd_quatf {
        let f = normalize(b - a), r = normalize(cross(f, V3(0, 1, 0))), u = cross(r, f)
        return simd_quatf(simd_float3x3(columns: (r, u, -f)))
    }
    func ramp(_ a: V3, _ b: V3, _ w: Float, _ top: Mat = .terrazzo, _ surf: Surf = .stone) {
        stat.append(Level.slab(w, length(b - a), top: top, surf: surf), trs((a + b) / 2, Level.frame(a, b)))
    }
    func curb(_ a: V3, _ b: V3, _ h: Float = 0.42) {
        let q = Level.frame(a, b), l = length(b - a)
        stat.append(Mesh.box(V3(0.24, h, l), at: V3(0, h / 2, 0), bevel: 0.05, .walnut, solid: true), trs((a + b) / 2, q))
        stat.append(Mesh.box(V3(0.12, 0.05, l - 0.1), at: V3(0, h + 0.02, 0), bevel: 0.02, .brass), trs((a + b) / 2, q))
    }
    func block(_ c: V3, _ s: V3, _ m: Mat = .stone) { stat.append(Mesh.box(s, bevel: 0.06, m, solid: true), trs(c)) }
    func prism(_ x: Float, _ y: Float, _ z: Float) { picks.append(Pickup(kind: .prism, p: V3(x, y + 0.6, z))) }
    func power(_ k: Power, _ x: Float, _ y: Float, _ z: Float) { picks.append(Pickup(kind: .power(k), p: V3(x, y + 0.65, z))) }
    func clock(_ x: Float, _ y: Float, _ z: Float) { picks.append(Pickup(kind: .clock, p: V3(x, y + 0.65, z))) }
    func check(_ x: Float, _ y: Float, _ z: Float) { checks.append(V3(x, y, z)) }
    func end(_ x: Float, _ y: Float, _ z: Float) { goal = V3(x, y, z) }
    @discardableResult func slide(_ a: V3, _ b: V3, _ w: Float, _ d: Float, _ T: Float, _ ph: Float = 0) -> Int {
        parts.append(Part(mesh: Level.slab(w, d, top: .dark), motion: .slide(a, b, period: T, phase: ph))); return parts.count - 1
    }
    func sweeper(_ x: Float, _ y: Float, _ z: Float, _ len: Float, _ speed: Float) {
        var m = Mesh.box(V3(len, 0.34, 0.3), at: V3(0, 0.32, 0), bevel: 0.08, .rubber, solid: true)
        for s in [Float(-1), 1] { m.append(Mesh.box(V3(0.12, 0.4, 0.36), at: V3(s * len * 0.42, 0.32, 0), bevel: 0.03, .brass)) }
        m.append(Mesh.lathe([.init(0.42, 0), .init(0.42, 0.5), .init(0.3, 0.72), .init(0.001, 0.8)], { _ in .brass }, solid: true))
        parts.append(Part(mesh: m, motion: .spin(V3(x, y, z), speed: speed, phase: 0)))
    }
    func turntable(_ x: Float, _ y: Float, _ z: Float, _ r: Float, _ speed: Float) {
        let m = Mesh.lathe([.init(0.001, -0.8), .init(r * 0.8, -0.8), .init(r - 0.1, -0.42), .init(r - 0.04, -0.4), .init(r - 0.04, -0.32), .init(r, -0.3), .init(r, -0.03), .init(r - 0.03, 0),
                            .init(r - 0.35, 0), .init(r - 0.5, 0), .init(1.1, 0), .init(0.95, 0), .init(0.001, 0)], seg: 72,
                           { [.walnut, .walnut, .brass, .brass, .brass, .stone, .stone, .dark, .brass, .dark, .brass, .terrazzo][$0] }, solid: true)
        parts.append(Part(mesh: m, motion: .spin(V3(x, y, z), speed: speed, phase: 0)))
        columns.append(V4(x, y, z, r * 0.2))
    }
    func fan(_ p: V3, _ dir: V3, _ R: Float, _ len: Float, _ str: Float) {
        let q = simd_quatf(from: V3(0, 1, 0), to: dir)
        // open drum with a floor plate, rim and a spinning rotor
        let drum = Mesh.lathe([.init(0.001, -0.5), .init(R * 0.98, -0.5), .init(R, -0.45), .init(R, 0.02), .init(R - 0.06, 0.08), .init(R - 0.16, 0.08), .init(R - 0.2, 0.0), .init(R - 0.2, -0.3), .init(0.001, -0.3)],
                              seg: 56, { [.walnut, .walnut, .walnut, .brass, .brass, .brass, .steel, .steel][$0] }, solid: true)
        stat.append(drum, trs(p, q))
        var rotor = Mesh.lathe([.init(R * 0.17, -0.25), .init(R * 0.17, -0.08), .init(R * 0.1, 0), .init(0.001, 0.02)], seg: 28, { _ in .brass })
        for i in 0..<5 {
            let blade = Mesh.box(V3(R * 0.62, 0.035, R * 0.3), at: V3(R * 0.44, 0, 0), bevel: 0.015, .brass)
            rotor.append(blade, trs(V3(0, -0.12, 0), rot(Float(i) / 5 * TAU, V3(0, 1, 0)) * rot(0.42, V3(1, 0, 0))))
        }
        var tilted = Mesh(); tilted.append(rotor, trs(.zero))
        parts.append(Part(mesh: tilted, motion: .spin(p, speed: 11, phase: 0), solid: false))
        partTilt[parts.count - 1] = q
        winds.append(Wind(pos: p, dir: dir, radius: R, length: len, strength: str))
    }
    var partTilt: [Int: simd_quatf] = [:]
    func bumper(_ x: Float, _ y: Float, _ z: Float) {
        stat.append(Mesh.lathe([.init(0.7, 0), .init(0.7, 0.1), .init(0.56, 0.16), .init(0.56, 0.24), .init(0.68, 0.34), .init(0.68, 0.66), .init(0.56, 0.76), .init(0.5, 0.84), .init(0.36, 0.92), .init(0.001, 0.94)],
                               { [.brass, .brass, .steel, .rubber, .rubber, .rubber, .brass, .brass, .brass][$0] }, solid: true, surf: .bumper), trs(V3(x, y, z)))
    }
    func crumble(_ x: Float, _ y: Float, _ z: Float, _ w: Float = 3, _ d: Float = 3) {
        let m = Mesh.box(V3(w, 0.4, d), at: V3(0, -0.2, 0), bevel: 0.06, .terracotta, solid: true)
        parts.append(Part(mesh: m, motion: .still(V3(x, y, z)), crumble: true))
    }
    func spring(_ x: Float, _ y: Float, _ z: Float, _ w: Float = 2.4) {
        stat.append(Mesh.box(V3(w, 0.16, w), at: V3(0, 0.0, 0), bevel: 0.07, .rubber, solid: true, surf: .rubber), trs(V3(x, y, z)))
        stat.append(Mesh.box(V3(w + 0.16, 0.06, w + 0.16), at: V3(0, 0.02, 0), bevel: 0.02, .brass), trs(V3(x, y, z)))
    }
    func road(_ f: [Mesh.Frame], _ w: Float, lip: Float = 0, _ top: Mat = .terrazzo) {
        let h = w / 2
        let sec: [SIMD2<Float>] = lip > 0
            ? [.init(-h, -0.4), .init(h, -0.4), .init(h, lip), .init(h - 0.22, lip), .init(h - 0.22, 0), .init(-h + 0.22, 0), .init(-h + 0.22, lip), .init(-h, lip)]
            : [.init(-h, -0.4), .init(h, -0.4), .init(h, 0), .init(-h, 0)]
        stat.append(Mesh.sweep(f, sec, { i in lip > 0 ? [.walnut, .stone, .brass, .stone, top, .stone, .brass, .stone][i] : [.walnut, .stone, top, .stone][i] }))
    }
    func pipe(_ a: V3, _ b: V3, _ R: Float, _ ang: Float) {
        let n = 26
        var sec: [SIMD2<Float>] = []
        for i in 0...n { let t = -ang + 2 * ang * Float(i) / Float(n); sec.append(.init((R + 0.4) * sin(t), R - (R + 0.4) * cos(t))) }
        for i in 0...n { let t = ang - 2 * ang * Float(i) / Float(n); sec.append(.init(R * sin(t), R - R * cos(t))) }
        let q = Level.frame(a, b), r = q.act(V3(1, 0, 0)), u = q.act(V3(0, 1, 0))
        let k = 10
        let fr = (0...k).map { Mesh.Frame(p: a + (b - a) * Float($0) / Float(k), right: r, up: u) }
        stat.append(Mesh.sweep(fr, sec, { $0 < n ? .walnut : ($0 == n || $0 == 2 * n + 1 ? .brass : .terrazzo) }))
    }
}

let LEVELS: [Level] = [
    Level("First Light", "Roll with W A S D. Look with the mouse or arrow keys. Reach the ring.", par: 16, .morning) { L in
        L.plat(0, 0, 0, 8, 8); L.plat(0, 0, -12, 4, 16); L.plat(0, 0, -24, 8, 8); L.plat(12, 0, -24, 16, 4); L.plat(24, 0, -24, 8, 8)
        L.ramp(V3(24, 0, -28), V3(24, 2.5, -38), 4); L.plat(24, 2.5, -43, 10, 10)
        L.curb(V3(-3.88, 0, -20), V3(-3.88, 0, -28)); L.curb(V3(-3.88, 0, -27.88), V3(4, 0, -27.88)); L.curb(V3(27.88, 0, -20), V3(27.88, 0, -28))
        L.prism(0, 0, -12); L.prism(12, 0, -24); L.prism(24, 1.25, -33)
        L.end(24, 2.5, -44)
        L.bot = [.go(0, -12, 9), .go(0, -23, 5), .go(12, -24, 9), .go(23.5, -24, 5), .go(24, -33, 8), .go(24, -44, 7)]
    },
    Level("Stepping Stones", "Space jumps. Press E or click to use what you are carrying.", par: 16, .noon) { L in
        L.plat(0, 0, 0, 6, 8); L.plat(0, 0, -10, 5, 6, .dark); L.plat(0, 0, -19.5, 5, 6); L.plat(0, 1, -27.5, 5, 6, .dark)
        L.plat(7.6, 1, -27.5, 5.6, 5); L.plat(15.4, 2, -27.5, 5, 5, .dark); L.plat(15.4, 6, -36, 7, 7)
        L.prism(0, 0, -10); L.prism(0, 0, -19.5); L.prism(8, 1, -27.5); L.power(.leap, 15.4, 2, -27.5)
        L.end(15.4, 6, -37)
        L.bot = [.go(0, -3.3, 8), .jump, .go(0, -12.3, 7), .jump, .go(0, -22.6, 8), .jump, .go(0, -27, 4), .go(2, -27.5, 6), .jump, .go(8, -27.5, 5), .go(6.5, -27.5, 4), .go(10.6, -27.5, 9), .jump,
                 .go(15.4, -27.5, 3), .go(15.4, -26.5, 3), .go(15.4, -29.4, 5), .use, .go(15.4, -37, 7)]
    },
    Level("Prism Court", "The ring stays dark until every prism is collected.", par: 55, .golden) { L in
        L.plat(0, 0, 0, 12, 12); L.ramp(V3(0, 0, -6), V3(0, 1.5, -15), 3); L.plat(0, 1.5, -20, 10, 10, .dark)
        L.ramp(V3(6, 0, 0), V3(15, -1.5, 0), 3); L.plat(20, -1.5, 0, 10, 10, .dark); L.plat(0, 0, 10.5, 3, 9); L.plat(0, 0, 20, 10, 10, .dark)
        L.plat(-10.5, 0, 0, 9, 1.4); L.plat(-20, 0, 0, 10, 10, .dark)
        L.prism(-3, 1.5, -21); L.prism(3, 1.5, -21); L.prism(18, -1.5, 3); L.prism(22.5, -1.5, -2.5); L.prism(-3, 0, 21); L.prism(3, 0, 21); L.prism(-20, 0, 3); L.prism(-20, 0, -3)
        L.bumper(20, -1.5, 0.4); L.bumper(0, 1.5, -22.5); L.bumper(-22.5, 0, 0)
        L.start = V3(0, 0, 4); L.end(0, 0, 0)
        L.bot = [.go(1.8, 1, 5), .go(1.8, -2.5, 4), .go(0, -5.5, 5), .go(0, -15, 7), .go(-3, -21, 5), .go(0, -19.5, 4), .go(3, -21, 5), .go(0, -16, 4), .go(0, -4, 5),
                 .go(4, 0, 4), .go(14.5, 0, 6), .go(18, 3, 4), .go(22.8, 2.6, 4), .go(22.5, -2.5, 4), .go(18, -2.5, 4), .go(15.6, 0, 3), .go(4.5, 0, 6), .go(0, 4.5, 4), .go(0, 14.5, 7), .go(-3, 21, 4), .go(3, 21, 4), .go(0, 16, 4), .go(0, 4, 5),
                 .go(-3.5, 0.5, 3), .go(-5.4, 0, 3), .go(-14.5, 0, 5), .go(-20, 3, 4), .go(-19, 0, 4), .go(-20, -3, 4), .go(-16, 0, 3), .go(-14.8, 0, 3), .go(-6, 0, 5), .go(0, 0, 5)]
    },
    Level("The Long Slope", "Gravity is free. Steering is not.", par: 15, .morning) { L in
        L.plat(0, 0, 0, 8, 6); L.ramp(V3(0, 0, -3), V3(0, -8, -43), 10)
        L.curb(V3(-4.88, 0, -3), V3(-4.88, -8, -43)); L.curb(V3(4.88, 0, -3), V3(4.88, -8, -43))
        func y(_ z: Float) -> Float { (z + 3) * 0.2 }
        for (x, z) in [(-2.2, -14), (2.2, -23), (-2.2, -32)] as [(Float, Float)] { L.block(V3(x, y(z) + 0.4, z), V3(5, 1.6, 0.7)); L.prism(-x * 1.25, y(z), z) }
        L.plat(0, -8, -49, 10, 12, .dark); L.ramp(V3(0, -8, -55), V3(0, -6.5, -61), 6); L.plat(0, -8.5, -75, 12, 16)
        L.curb(V3(-5.88, -8.5, -82.88), V3(5.88, -8.5, -82.88), 1.0)
        L.prism(0, -5.6, -64); L.end(0, -8.5, -78)
        L.bot = [.go(2.8, -9, 8), .go(2.9, -15.5, 8), .go(-2.9, -22, 7), .go(-2.9, -24.5, 8), .go(2.9, -31, 7), .go(2.9, -33.5, 8), .go(0, -44, 11), .go(0, -60.6, 13), .jump, .go(0, -78, 11)]
    },
    Level("Drift", "The dark slabs keep their own schedule.", par: 32, .noon) { L in
        L.plat(0, 0, 0, 6, 6); let a = L.slide(V3(0, 0, -5.1), V3(0, 0, -16.1), 4, 4, 8)
        L.plat(0, 0, -21.2, 5, 6); let b = L.slide(V3(4.6, 0, -21.2), V3(4.6, 5, -21.2), 4, 4, 7, 0.3); L.plat(9.5, 5, -21.2, 5.6, 6)
        let c = L.slide(V3(14.4, 5, -21.2), V3(26.4, 5, -21.2), 4, 4, 8, 0.6); L.plat(31.5, 5, -21.2, 6, 6)
        L.prism(0, 0.3, -10.6); L.prism(4.6, 3, -21.2); L.prism(20.4, 5.3, -21.2); L.end(32, 5, -21.2)
        L.bot = [.go(0, -1.8, 4), .near(a, V3(0, 0, -5.1)), .go(0, -5.1, 4), .near(a, V3(0, 0, -16.1)), .go(0, -21.2, 5), .go(1.4, -21.2, 4), .near(b, V3(4.6, 0, -21.2)), .go(4.6, -21.2, 4),
                 .near(b, V3(4.6, 5, -21.2)), .go(9.5, -21.2, 4), .go(11, -21.2, 3), .near(c, V3(14.4, 5, -21.2)), .go(14.4, -21.2, 4), .near(c, V3(26.4, 5, -21.2)), .go(32, -21.2, 5)]
    },
    Level("Updraft", "Ride the column of air, then glide the last gap.", par: 26, .golden) { L in
        L.plat(0, 0, 0, 6, 8); L.fan(V3(0, -0.4, -6.6), V3(0, 1, 0), 2.4, 13, 46); L.plat(0, 5, -13, 6, 7)
        L.plat(0, 5, -24, 3, 15, .dark); L.fan(V3(-4.5, 5.6, -21), V3(1, 0, 0), 1.5, 9, 13); L.fan(V3(4.5, 5.6, -27), V3(-1, 0, 0), 1.5, 9, 13)
        L.plat(0, 5, -35, 6, 7); L.power(.glide, 0, 5, -34); L.plat(0, 2, -57, 9, 9, .dark)
        L.prism(0, 5.5, -6.6); L.prism(0, 5, -24); L.prism(0, 5.9, -46); L.end(0, 2, -58)
        L.bot = [.go(0, -3, 5), .go(0, -6.6, 3), .hold(1.6), .go(0, -13, 6), .go(0, -17, 5), .go(0, -31, 8), .go(0, -34, 5), .go(0, -38, 9), .jump, .use, .go(0, -58, 9)]
    },
    Level("Half Moon", "Carry your speed up the walls.", par: 20, .dusk) { L in
        L.plat(0, 0, 0, 8, 6); L.pipe(V3(0, 0, -3), V3(0, -4, -51), 5, 1.42); L.plat(0, -4, -56, 10, 10, .dark)
        L.curb(V3(-5, -4, -60.88), V3(5, -4, -60.88), 1.0)
        for (i, z) in [Float(-12), -21, -30, -39].enumerated() {
            let s: Float = i % 2 == 0 ? 1 : -1, y0 = (z + 3) / 12
            L.picks.append(Pickup(kind: .prism, p: V3(s * 3.1, y0 + 5 - 3.35, z)))
        }
        L.end(0, -4, -57)
        L.bot = [.go(0, -4, 5), .go(3.9, -12, 8), .go(0, -16, 5), .go(-3.9, -21, 8), .go(0, -25, 5), .go(3.9, -30, 8), .go(0, -34, 5), .go(-3.9, -39, 8), .go(0, -45, 5), .go(0, -57, 6)]
    },
    Level("Terracotta", "Old tiles. Do not linger.", par: 20, .golden) { L in
        L.plat(0, 0, 0, 6, 6); for i in 0..<6 { L.crumble(0, 0, -4.55 - 3.05 * Float(i)) }
        L.plat(0, 0, -24.4, 6, 6); L.check(0, 0, -24.4)
        for x in [Float(4.6), 9.6, 14.6, 19.6] { L.crumble(x, 0, -24.4) }
        L.plat(26, 0, -24.4, 6, 6)
        L.prism(0, 0, -10.6); L.prism(0, 0, -16.7); L.prism(12.1, 0.7, -24.4); L.clock(19.6, 0, -24.4); L.end(26.8, 0, -24.4)
        L.bot = [.go(0, -20, 8), .go(0, -24.4, 4), .go(6, -24.4, 7), .jump, .go(11, -24.4, 7), .jump, .go(16, -24.4, 7), .jump, .go(21, -24.4, 7), .jump, .go(26.8, -24.4, 6)]
    },
    Level("Clockwork", "Everything turns. Pick your moment, or jump the arm.", par: 30, .morning) { L in
        L.plat(0, 0, 0, 6, 6); L.plat(0, 0, -9, 7, 12); L.sweeper(0, 0, -9, 6.6, 1.3)
        L.turntable(0, 0, -20.1, 5, 0.9); L.plat(0, 0, -28.2, 6, 6); L.check(0, 0, -28.2)
        L.turntable(8.1, 0, -28.2, 5, -1.0); L.sweeper(8.1, 0, -28.2, 8.6, 1.1); L.plat(17.2, 0, -28.2, 8, 7)
        L.bumper(16, 0, -26.4); L.bumper(16, 0, -30)
        L.prism(2.4, 0, -9); L.prism(3.2, 0, -20.1); L.prism(8.1, 0, -31.4); L.power(.anchor, 0, 0, -28.2); L.end(18.6, 0, -28.2)
        L.bot = [.go(2.4, -4.5, 6), .go(2.4, -13, 9), .go(0.4, -14.3, 4), .go(0.4, -16.8, 5), .go(3.2, -20.1, 4), .go(0, -24, 4), .go(0, -28.2, 5), .go(4.4, -28.4, 5), .go(8.1, -31.4, 6), .go(11.6, -28.6, 6), .go(13.4, -28.2, 7), .go(18.6, -28.2, 5)]
    },
    Level("Helix", "Two turns down. The rail runs out halfway.", par: 26, .dusk) { L in
        func at(_ th: Float, _ r: Float = 8) -> V3 { V3(r * cos(th), -5.5 * th / TAU, -r * sin(th)) }
        let N = 108, T: Float = 2.25 * TAU
        let fr = (0...N).map { i -> Mesh.Frame in
            let th = T * Float(i) / Float(N)
            return .init(p: at(th), right: V3(cos(th), 0, -sin(th)), up: V3(0, 1, 0)) }
        let half = N / 2
        L.road(Array(fr[0...half]), 3.6, lip: 0.4); L.road(Array(fr[half...N]), 3.6, lip: 0, .dark)
        L.plat(8, 0, 3.5, 6, 7); let e = at(T); L.plat(e.x - 4.5, e.y, e.z, 9, 7)
        L.stat.append(Mesh.lathe([.init(0.001, 3), .init(1.2, 2.6), .init(2.2, 1.6), .init(2.6, 0), .init(2.6, -0.3), .init(2.3, -0.5), .init(2.3, -80)], { $0 == 4 || $0 == 0 ? .brass : .stone }, solid: true))
        for k in [0.3, 0.8, 1.3, 1.8] as [Float] { let p = at(k * TAU, k < 1 ? 8.6 : 7.4); L.prism(p.x, p.y, p.z) }
        L.start = V3(8, 0, 4.5); L.end(e.x - 6, e.y, e.z)
        L.bot = [.go(8, 0.5, 5)] + (1...36).map { let p = at(Float($0) / 36 * T, $0 <= 16 ? 8.6 : 7.4); return .go(p.x, p.z, 7) } + [.go(e.x - 6, e.z, 5)]
    },
    Level("Full Circle", "Take the dash. Hold forward. Trust the loop.", par: 14, .noon) { L in
        L.start = V3(0, 6, 0.8); L.plat(0, 6, 0, 6, 6); L.power(.dash, 0, 6, -1.5)
        let R: Float = 3.4, z0: Float = -26
        L.ramp(V3(0, 6, -3), V3(0, 0, -18), 4); L.curb(V3(-1.88, 6, -3), V3(-1.88, 0, -18)); L.curb(V3(1.88, 6, -3), V3(1.88, 0, -18))
        L.plat(0, 0, -22, 4, 8); L.curb(V3(-1.88, 0, -18), V3(-1.88, 0, -26)); L.curb(V3(1.88, 0, -18), V3(1.88, 0, -26))
        let fr = (0...72).map { i -> Mesh.Frame in
            let k = Float(i) / 72, th = k * TAU, s = k * k * (3 - 2 * k)
            return .init(p: V3(5 * s, R * (1 - cos(th)), z0 - R * sin(th)), right: V3(1, 0, 0), up: V3(0, cos(th), sin(th))) }
        L.loop = (z0, R, 5); L.sideView = (V3(-3, 0, z0 - R - 0.3), V3(8, 2 * R + 1, z0 + R + 1.5), V3(-8.5, R + 0.4, z0 + 2.0)); L.road(fr, 4, lip: 0.32)
        L.plat(5, 0, -34, 4, 16, .dark); L.plat(5, 0, -47, 10, 10); L.curb(V3(0, 0, -51.88), V3(10, 0, -51.88), 1.1)
        L.prism(2.6, 2 * R - 1.25, z0); L.prism(5, 0, -36); L.end(5, 0, -48)
        L.bot = [.go(0, -3, 6), .go(0, -17.5, 20), .use, .push(1.7), .go(5, -48, 8)]
    },
    Level("The Observatory", "Everything you have learned, end to end.", par: 45, .dusk) { L in
        L.plat(0, 0, 0, 6, 6); L.ramp(V3(0, 0, -3), V3(0, 2, -11), 3); L.plat(0, 2, -15, 8, 8, .dark); L.sweeper(0, 2, -15, 7, 1.2)
        for i in 0..<3 { L.crumble(0, 2, -20.55 - 3.05 * Float(i)) }
        L.plat(0, 2, -31.3, 6, 6); L.check(0, 2, -31.3); L.fan(V3(0, 1.6, -36.8), V3(0, 1, 0), 2.4, 13, 46); L.plat(0, 7, -43, 7, 7)
        let m = L.slide(V3(5.6, 7, -43), V3(17, 7, -43), 4, 4, 8); L.plat(22.1, 7, -43, 6, 6); L.check(22.1, 7, -43)
        L.turntable(30.2, 7, -43, 5, 1.0); L.plat(38.4, 7, -43, 6.2, 6); L.power(.dash, 38.4, 7, -43)
        L.ramp(V3(41.5, 7, -43), V3(55, 3, -43), 5); L.plat(71, 1.5, -43, 18, 12); L.curb(V3(79.88, 1.5, -49), V3(79.88, 1.5, -37), 1.2)
        L.prism(2.8, 2, -15); L.prism(0, 2, -23.6); L.prism(0, 7.6, -36.8); L.prism(11.3, 7.3, -43); L.prism(30.2, 7, -39.8); L.prism(58.5, 3.2, -43); L.end(75, 1.5, -43)
        L.bot = [.go(0, -10, 6), .go(2.8, -12.5, 5), .go(2.8, -17, 8), .go(0, -19.5, 6), .go(0, -28, 8), .go(0, -31.3, 4), .go(0, -33.5, 5), .go(0, -36.8, 3), .hold(1.6), .go(0, -43, 6), .go(2.2, -43, 3),
                 .near(m, V3(5.6, 7, -43)), .go(5.6, -43, 4), .near(m, V3(17, 7, -43)), .go(22.1, -43, 5), .go(25, -41.5, 5), .go(30.2, -39.8, 5), .go(35.2, -42, 5), .go(38.4, -43, 4), .go(42, -43, 6), .use, .go(54.4, -43, 18), .jump, .go(75, -43, 9)]
    },
]
