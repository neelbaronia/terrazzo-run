import Foundation
import simd

enum Phase { case ready, playing, finished, fell }
enum GameEvent { case prism(Int, Int), power(Power), use(Power), clock, check, needPrisms(Int), finish, fall, bounce, crumble, go }

typealias R2 = SIMD2<Float>
struct Shard { var p: V3, v: V3, axis: V3, age: Float, tint: V3 }

final class Game {
    let level: Level
    var bodies: [Body] = []
    var partBody: [Int] = []            // body index per part, -1 when not solid
    var crumbleT: [Float]
    var picks: [Pickup]
    var m = Marble(), prevM = Marble()
    var time: Float = 0                 // simulation clock, drives moving parts
    var clock: Float = 0                // what the player is scored on
    var frozen: Float = 0
    var phase = Phase.ready, phaseT: Float = 0
    var held = Power.none, glide: Float = 0
    var checkpoint: V3? = nil, checkIdx = -1
    var shards: [Shard] = []
    var events: [GameEvent] = []
    var got: Int { picks.filter { if case .prism = $0.kind { return $0.taken }; return false }.count }
    var total: Int { picks.filter { if case .prism = $0.kind { return true }; return false }.count }
    private var acc: Float = 0, nag: Float = 0
    var alpha: Float { acc / PHYS_DT }
    var lastDir = V3(0, 0, -1)

    init(_ l: Level) {
        level = l; picks = l.picks; crumbleT = Array(repeating: -1, count: l.parts.count)
        bodies.append(Body(l.stat.tris, isStatic: true))
        for p in l.parts {
            if p.solid && !p.mesh.tris.isEmpty { bodies.append(Body(p.mesh.tris, isStatic: false)); partBody.append(bodies.count - 1) } else { partBody.append(-1) }
        }
        spawn(l.start); poseParts(); poseParts()
    }
    func spawn(_ p: V3) { m = Marble(); m.p = p + V3(0, Marble.r + 0.6, 0); prevM = m; glide = 0; acc = 0 }

    func partPose(_ i: Int, _ t: Float) -> Pose {
        var p = level.parts[i].motion.pose(t)
        if let q = level.partTilt[i] { p.q = q * p.q }
        if crumbleT[i] > 0 {
            let k = crumbleT[i]
            if k < 0.7 { p.p += V3(sin(k * 90), 0, cos(k * 77)) * 0.025 }
            else { let f = k - 0.7; p.p.y -= 9 * f * f; p.q = rot(f * 0.9, V3(1, 0.2, 0.6)) }
        }
        return p
    }
    private func poseParts() {
        for i in level.parts.indices where partBody[i] >= 0 { let b = bodies[partBody[i]]; b.prev = b.pose; b.pose = partPose(i, time) }
    }

    func use() {
        guard phase == .playing, held != .none else { return }
        events.append(.use(held))
        switch held {
        case .dash: m.v += lastDir * 12; m.w += cross(V3(0, 1, 0), lastDir) * (12 / Marble.r)
        case .leap: m.v.y = max(m.v.y, 0) + 14; m.sinceGround = 1; m.sinceJump = 0
        case .glide: glide = 5
        case .anchor: m.v = V3(0, min(m.v.y, 0), 0); m.w = .zero
        case .none: break
        }
        held = .none
    }

    func respawn() {
        if let c = checkpoint { spawn(c); phase = .playing; phaseT = 0; held = .none }
        for i in crumbleT.indices { crumbleT[i] = -1; if partBody[i] >= 0 { bodies[partBody[i]].enabled = true } }
    }

    func update(_ dtIn: Float, _ inp: MoveInput, facing: V3) {
        acc += min(dtIn, 0.08)
        lastDir = facing
        phaseT += dtIn; nag -= dtIn
        while acc >= PHYS_DT { acc -= PHYS_DT; prevM = m; tick(PHYS_DT, inp) }
        for i in shards.indices { shards[i].age += dtIn; shards[i].v.y -= 9 * dtIn; shards[i].p += shards[i].v * dtIn }
        shards.removeAll { $0.age > 0.9 }
    }

    private func tick(_ dt: Float, _ inp: MoveInput) {
        time += dt
        for b in bodies { b.touched = false }
        poseParts()
        var i2 = inp
        if phase == .ready { i2 = MoveInput(); if phaseT > 1.6 { phase = .playing; phaseT = 0; events.append(.go) } }
        if phase == .finished { i2 = MoveInput(); m.v *= 1 - 3 * dt; m.v += (level.goal + V3(0, 1.5, 0) - m.p) * 9 * dt; m.v.y += 20 * dt }
        glide = max(0, glide - dt); m.gravityScale = glide > 0 ? (m.v.y < 0 ? 0.16 : 0.6) : 1
        if let l = level.loop {     // the loop corkscrews sideways; ease the marble along with it
            let a = R2(l.z - m.p.z, l.R - m.p.y), rad = length(a)
            if rad < l.R && rad > l.R - 1.3 && m.p.y > 0.75 {
                var th = atan2(a.x, a.y); if th < 0 { th += TAU }
                let k = th / TAU, x = l.shift * k * k * (3 - 2 * k), dx = l.shift * 6 * k * (1 - k) / TAU
                let om = (a.y * -m.v.z + a.x * m.v.y) / (rad * rad)
                m.v.x += ((x - m.p.x) * 40 + (dx * om - m.v.x) * 12) * dt
            }
        }
        m.step(dt, i2, bodies, level.winds)
        guard phase == .playing || phase == .ready else { return }
        if phase == .playing { if frozen > 0 { frozen -= dt } else { clock += dt } }

        for i in level.parts.indices where level.parts[i].crumble {
            let b = bodies[partBody[i]]
            if crumbleT[i] < 0 { if b.touched { crumbleT[i] = 0.001; events.append(.crumble) } }
            else { crumbleT[i] += dt; if crumbleT[i] > 0.95 { b.enabled = false }; if crumbleT[i] > 5 { crumbleT[i] = -1; b.enabled = true } }
        }
        for i in picks.indices {
            if picks[i].taken {
                if case .power = picks[i].kind { picks[i].back -= dt; if picks[i].back < 0 { picks[i].taken = false } }
                continue
            }
            if length(picks[i].p - m.p) > 0.95 { continue }
            switch picks[i].kind {
            case .prism: picks[i].taken = true; events.append(.prism(got, total)); burst(picks[i].p, prismTint(i))
            case .power(let k): if held == .none { held = k; picks[i].taken = true; picks[i].back = 6; events.append(.power(k)) }
            case .clock: picks[i].taken = true; frozen += 3; events.append(.clock); burst(picks[i].p, V3(1, 0.8, 0.4))
            }
        }
        for (i, c) in level.checks.enumerated() where i > checkIdx && length(m.p - c) < 1.9 { checkIdx = i; checkpoint = c; events.append(.check) }
        let g = m.p - (level.goal + V3(0, 0.6, 0))
        if length(V3(g.x, g.y * 0.8, g.z)) < 1.15 {
            if got == total { phase = .finished; phaseT = 0; events.append(.finish); for k in 0..<3 { burst(level.goal + V3(0, 1 + Float(k) * 0.4, 0), prismTint(k)) } }
            else if nag <= 0 { nag = 2.5; events.append(.needPrisms(total - got)) }
        }
        if m.p.y < min(level.killY, (m.p.y > 900 ? 0 : level.killY)) || m.p.y < level.killY { phase = .fell; phaseT = 0; events.append(.fall) }
    }
    func burst(_ p: V3, _ t: V3) {
        for _ in 0..<9 { shards.append(Shard(p: p, v: V3(.random(in: -3...3), .random(in: 1...5), .random(in: -3...3)) + m.v * 0.3, axis: normalize(V3(.random(in: -1...1), 1, .random(in: -1...1))), age: 0, tint: t)) }
    }
}
func prismTint(_ i: Int) -> V3 { [V3(1.0, 0.45, 0.08), V3(0.10, 0.72, 0.62), V3(0.95, 0.20, 0.35), V3(0.30, 0.45, 1.0), V3(0.95, 0.75, 0.12)][i % 5] }

/// Follows a level's waypoint script; used to prove every level can be finished.
final class Bot {
    let ops: [BotOp]; var i = 0; var wait: Float; var holdT: Float = 0
    var speedK: Float
    init(_ o: [BotOp], wait: Float, speedK: Float = 1) { ops = o; self.wait = wait; self.speedK = speedK }
    private var anchor: SIMD2<Float>? = nil
    func drive(_ g: Game, _ dt: Float) -> MoveInput {
        var inp = MoveInput()
        if g.phase != .playing { return inp }
        let p = SIMD2(g.m.p.x, g.m.p.z), v = SIMD2(g.m.v.x, g.m.v.z)
        func steer(_ want: SIMD2<Float>) { var d = (want - v) * 0.6; let l = length(d); if l > 1 { d /= l }; inp.dir = d }
        if wait > 0 { wait -= dt; steer(.zero); return inp }
        while i < ops.count {
            switch ops[i] {
            case .go(let x, let z, let s):
                let d = SIMD2(x, z) - p, l = length(d)
                // passed when close, or when the target plane is behind us at speed
                if l < 0.55 || (l < 1.6 && dot(d, v) < 0 && length(v) > 5) { i += 1; anchor = SIMD2(x, z); continue }
                steer(d / l * s * speedK); return inp
            case .jump: if g.m.grounded { inp.jump = true; i += 1; if case .go(let x, let z, let s)? = i < ops.count ? ops[i] : nil { let d = SIMD2(x, z) - p; steer(normalize(d) * s) }; return inp }
                if g.m.sinceGround > 0.4 { i += 1 }; steer(v); return inp
            case .use: g.use(); i += 1
            case .hold(let t): holdT += dt; if holdT > t { holdT = 0; i += 1; continue }; steer(((anchor ?? p) - p) * 3); return inp
            case .near(let part, let q):
                let mp = g.partPose(part, g.time).p
                let ahead = g.partPose(part, g.time + 0.4).p
                if length(mp - q) < 0.15 && length(ahead - q) < 0.15 { i += 1; continue }
                // ride along if standing on something that moves, otherwise wait at the last waypoint
                if let b = g.bodies.first(where: { !$0.isStatic && $0.touched }) { let bp = SIMD2(b.pose.p.x, b.pose.p.z), bv = SIMD2(b.pose.p.x - b.prev.p.x, b.pose.p.z - b.prev.p.z) / PHYS_DT; steer((bp - p) * 2 + bv) }
                else { steer(((anchor ?? p) - p) * 2) }
                return inp
            case .push(let t): holdT += dt; if holdT > t { holdT = 0; i += 1; continue }; inp.dir = SIMD2(0, -1); return inp
            }
        }
        steer(.zero); return inp
    }
}

/// Plays every level with the bot (levels run in parallel). `only` limits it to one level, 1-based.
func selfTest(verbose: Bool, only: Int? = nil) -> Bool {
    var out = Array(repeating: "", count: LEVELS.count), good = Array(repeating: true, count: LEVELS.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: LEVELS.count) { n in
        if let o = only, o != n + 1 { return }
        let l = LEVELS[n]
        var best: Float = .infinity, wins = 0, why: [String] = []
        let tries = 24
        for k in 0..<tries {
            let g = Game(l), b = Bot(l.bot, wait: Float(k) * 0.35, speedK: [1, 1.12, 0.9][k % 3])
            var t: Float = 0
            while t < 120 && g.phase != .fell && g.phase != .finished {
                let h = V3(g.m.v.x, 0, g.m.v.z)
                g.update(1 / 60, b.drive(g, 1 / 60), facing: length(h) > 0.5 ? normalize(h) : V3(0, 0, -1)); t += 1 / 60
            }
            if g.phase == .finished { wins += 1; best = min(best, g.clock) }
            else { why.append(String(format: "     try%d op%d at (%.1f %.1f %.1f) v=%.1f %d/%d", k, b.i, g.m.p.x, g.m.p.y, g.m.p.z, length(g.m.v), g.got, g.total)) }
        }
        var s = String(format: "%2d %@ wins %d/%d best %.2f par %.0f", n + 1, l.name.padding(toLength: 17, withPad: " ", startingAt: 0), wins, tries, best, l.par)
        if verbose || wins == 0 { s += "\n" + why.prefix(5).joined(separator: "\n") }
        lock.lock(); out[n] = s; good[n] = wins > 0; lock.unlock()
    }
    print(out.filter { !$0.isEmpty }.joined(separator: "\n"))
    return !good.contains(false)
}
