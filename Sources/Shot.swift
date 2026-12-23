import Foundation
import Metal
import ImageIO
import UniformTypeIdentifiers
import simd

/// Chase camera shared by the game and the offline capture mode.
struct Chase {
    var yaw: Float = 0, pitch: Float = 0.42, dist: Float = 5.6, eased: Float = 5.6, side: Float = 0
    var facing: V3 { V3(-sin(yaw), 0, -cos(yaw)) }
    mutating func camera(_ g: Game, _ dt: Float) -> Camera {
        let mp = simd_mix(g.prevM.p, g.m.p, V3(repeating: g.alpha)), look = mp + V3(0, 0.75 * max(0, rayFraction(mp, V3(0, 1.0, 0), g.bodies) - 0.2) / 0.8, 0)
        let f = V3(-sin(yaw) * cos(pitch), -sin(pitch), -cos(yaw) * cos(pitch))
        let hit = rayFraction(look, -f * (dist + 0.3), g.bodies), want = max(1.0, hit * (dist + 0.3) - 0.3)
        eased = want < eased ? want : eased + (want - eased) * min(1, dt * 4)
        let sp = min(length(g.m.v) / 25, 1)
        var cam = Camera(pos: look - f * eased, fwd: f, fov: 62 + 9 * sp)
        // some stretches (the loop) are filmed from a fixed spot beside the track
        if let z = g.level.sideView {
            let inside = all(mp .> z.lo) && all(mp .< z.hi)
            side = min(1, max(0, side + (inside ? dt : -dt) * 3))
            if side > 0 { let k = side * side * (3 - 2 * side); cam.pos = simd_mix(cam.pos, z.eye, V3(repeating: k)); cam.fwd = normalize(simd_mix(f, normalize(mp - z.eye), V3(repeating: k))) }
        }
        return cam
    }
}
func writePNG(_ t: MTLTexture, _ path: String) {
    var px = [UInt8](repeating: 0, count: t.width * t.height * 4); t.getBytes(&px, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
    let c = CGContext(data: &px, width: t.width, height: t.height, bitsPerComponent: 8, bytesPerRow: t.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!; CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
}
/// `--shot level seconds out.png [w h scale skin orbit]` plays the bot for a while and saves what it sees.
func shot(_ a: [String], source: String) throws {
    let r = try Renderer(source: source); func arg(_ i: Int, _ d: Float) -> Float { a.count > i ? Float(a[i]) ?? d : d }
    let l = LEVELS[Int(arg(0, 1)) - 1], g = Game(l), bot = Bot(l.bot, wait: 0); r.skin = Int(arg(6, 0)); r.load(l)
    let w = Int(arg(3, 1440)), h = Int(arg(4, 900)); r.resize(w, h, scale: arg(5, 0.67))
    let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false); td.usage = [.renderTarget, .shaderRead]; td.storageMode = .shared
    let tx = r.dev.makeTexture(descriptor: td)!; var ch = Chase(); ch.yaw = l.yaw; if let z = ProcessInfo.processInfo.environment["SHOT_DIST"], let d = Float(z) { ch.dist = d; ch.eased = d }; let N = Int(arg(1, 3) * 60); let orbit = arg(7, 0); var ms = 0.0, cnt = 0.0
    for i in 0..<N {
        let v = V3(g.m.v.x, 0, g.m.v.z); g.update(1 / 60, bot.drive(g, 1 / 60), facing: length(v) > 0.5 ? normalize(v) : ch.facing)
        if length(v) > 1.5 && ProcessInfo.processInfo.environment["SHOT_FIXED"] == nil { let want = atan2(-v.x, -v.z); var d = want - ch.yaw; while d > .pi { d -= TAU }; while d < -.pi { d += TAU }; ch.yaw += d * 0.05 }
        var c = ch.camera(g, 1 / 60)
        if orbit > 0 { let lo = g.bodies[0].lo, hi = g.bodies[0].hi, m = (lo + hi) / 2, R = length(V3(hi.x - lo.x, 0, hi.z - lo.z)) * 0.62 * orbit; c.pos = m + V3(R * 0.55, R * 0.62, R * 0.75); c.fwd = normalize(m - c.pos) }
        if i >= N - 90 { r.draw(g, c, to: tx, wait: true); if i > N - 40 { ms += r.gpuMs; cnt += 1 } }
    }
    writePNG(tx, a[2]); print(String(format: "gpu %.1f ms at %dx%d, gpu memory %d MB, phase %@", ms / cnt, w, h, r.memoryMB, "\(g.phase)"))
}
