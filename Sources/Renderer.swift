import Foundation
import Metal
import QuartzCore
import simd

struct Uniforms {
    var camPos = V4(), camR = V4(), camU = V4(), camF = V4(), pPos = V4(), pR = V4(), pU = V4(), pF = V4()
    var sunDir = V4(), sunCol = V4(), zenith = V4(), horizon = V4(), cloud = V4()
    var mPos = V4(), mPrev = V4(), mRot = V4(), res = V4(), jit = V4(), opt = V4()
}
struct InstData { var m: simd_float4x4, pm: simd_float4x4, tint: V4, info: SIMD4<UInt32> }
struct Camera { var pos = V3.zero, fwd = V3(0, 0, -1), fov: Float = 62 }

let MAX_INST = 256
let FRAMES = 2

final class Renderer {
    let dev: MTLDevice, q: MTLCommandQueue
    private var pso: [String: MTLComputePipelineState] = [:]
    private let finishPSO: MTLRenderPipelineState
    private let alb: MTLTexture, nrm: MTLTexture, noise: MTLTexture
    private var sky: MTLTexture!
    private var skyTheme = -1.0 as Float
    private var vb: MTLBuffer!, ib: MTLBuffer!, mb: MTLBuffer!
    private var prim: [MTLAccelerationStructure] = [], first: [UInt32] = []
    private var tlas: [MTLAccelerationStructure] = [], scratch: [MTLBuffer] = [], descB: [MTLBuffer] = [], instB: [MTLBuffer] = []
    private let sem = DispatchSemaphore(value: FRAMES)
    private var frame = 0, reset = true
    private var lastCam: Uniforms?
    private var lastM: [Int: simd_float4x4] = [:], lastMarble = V3.zero
    private(set) var level: Level!
    // mesh slots
    private var partBase = 0, mPrism = 0, mPower = 0, mClock = 0, mGoal = 0, mGlow = 0, mCheck = 0, mShard = 0
    // render targets
    private var outW = 0, outH = 0, inW = 0, inH = 0
    private var T: [String: MTLTexture] = [:], bloom: [MTLTexture] = [], bloomU: [MTLTexture] = []
    var gpuMs: Double = 0
    var dim: Float = 0
    var skin = 0
    var memoryMB: Int { dev.currentAllocatedSize >> 20 }

    init(source: String) throws {
        guard let d = MTLCreateSystemDefaultDevice(), d.supportsRaytracing, let cq = d.makeCommandQueue() else {
            throw NSError(domain: "TerrazzoRun", code: 1, userInfo: [NSLocalizedDescriptionKey: "This Mac's graphics chip does not support Metal ray tracing."]) }
        dev = d; q = cq
        let o = MTLCompileOptions(); o.languageVersion = .version3_1
        let lib = try d.makeLibrary(source: source, options: o)
        for n in ["paint", "bumps", "noise3d", "skyPaint", "trace", "marblePass", "upscale", "temporal", "smoothIrr", "combine", "bloomDown", "bloomUp"] { pso[n] = try d.makeComputePipelineState(function: lib.makeFunction(name: n)!) }
        let rd = MTLRenderPipelineDescriptor(); rd.vertexFunction = lib.makeFunction(name: "fsv"); rd.fragmentFunction = lib.makeFunction(name: "finish"); rd.colorAttachments[0].pixelFormat = .bgra8Unorm
        finishPSO = try d.makeRenderPipelineState(descriptor: rd)
        func arr(_ f: MTLPixelFormat, _ mips: Bool) -> MTLTexture {
            let t = MTLTextureDescriptor(); t.textureType = .type2DArray; t.pixelFormat = f; t.width = 1024; t.height = 1024; t.arrayLength = 5
            t.mipmapLevelCount = mips ? 11 : 1; t.usage = [.shaderRead, .shaderWrite]; t.storageMode = .private; return d.makeTexture(descriptor: t)! }
        alb = arr(.rgba8Unorm, true); nrm = arr(.rg8Unorm, true); let h = arr(.r16Float, false)
        let n3 = MTLTextureDescriptor(); n3.textureType = .type3D; n3.pixelFormat = .r8Unorm; n3.width = 128; n3.height = 128; n3.depth = 128; n3.usage = [.shaderRead, .shaderWrite]; n3.storageMode = .private
        noise = d.makeTexture(descriptor: n3)!
        let cb = q.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        run(e, "paint", [alb, h], MTLSize(width: 1024, height: 1024, depth: 5)); run(e, "bumps", [h, nrm], MTLSize(width: 1024, height: 1024, depth: 5))
        run(e, "noise3d", [noise], MTLSize(width: 128, height: 128, depth: 128)); e.endEncoding()
        let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: alb); b.generateMipmaps(for: nrm); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        for _ in 0..<FRAMES {
            descB.append(d.makeBuffer(length: MAX_INST * MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride, options: .storageModeShared)!)
            instB.append(d.makeBuffer(length: MAX_INST * MemoryLayout<InstData>.stride, options: .storageModeShared)!)
        }
    }
    private func run(_ e: MTLComputeCommandEncoder, _ n: String, _ t: [MTLTexture], _ s: MTLSize) {
        let p = pso[n]!; e.setComputePipelineState(p)
        for (i, x) in t.enumerated() { e.setTexture(x, index: i) }
        e.dispatchThreads(s, threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    }

    // MARK: level loading
    private static func shared() -> [Mesh] {
        // hexagonal prism with pointed ends, flat facets
        func gem(_ r: Float, _ h: Float, _ tip: Float) -> Mesh {
            var m = Mesh()
            for i in 0..<6 {
                let a = Float(i) / 6 * TAU, b = Float(i + 1) / 6 * TAU
                let p = V3(cos(a) * r, h, sin(a) * r), q = V3(cos(b) * r, h, sin(b) * r), dn = V3(0, -2 * h, 0), n = V3(cos((a + b) / 2), 0, sin((a + b) / 2))
                m.quad([p, q, q + dn, p + dn], Array(repeating: n, count: 4), .prism)
                for s in [Float(1), -1] {
                    let A = V3(p.x, h * s, p.z), B = V3(q.x, h * s, q.z), C = V3(0, tip * s, 0); var nn = normalize(cross(B - A, C - A)); if dot(nn, A) < 0 { nn = -nn }
                    let i0 = m.v(A, nn), i1 = m.v(B, nn), i2 = m.v(C, nn); m.tri(i0, i1, i2, .prism)
                }
            }
            return m
        }
        // power-up: a glass core inside two crossed brass hoops
        var pw = Mesh.lathe((0...14).map { let a = -Float.pi / 2 + Float($0) / 14 * .pi; return SIMD2(max(0.001, 0.2 * cos(a)), 0.2 * sin(a)) }, seg: 32, { _ in .prism })
        pw.append(Mesh.torus(0.33, 0.028, .brass), trs(.zero, rot(.pi / 2, V3(1, 0, 0)))); pw.append(Mesh.torus(0.38, 0.028, .brass), trs(.zero, rot(.pi / 2, V3(0.2, 0, 1))))
        // hourglass
        var hg = Mesh.lathe([.init(0.001, -0.3), .init(0.2, -0.29), .init(0.21, -0.2), .init(0.13, -0.08), .init(0.03, 0), .init(0.13, 0.08), .init(0.21, 0.2), .init(0.2, 0.29), .init(0.001, 0.3)], seg: 32, { _ in .prism })
        for s in [Float(-1), 1] { hg.append(Mesh.lathe([.init(0.001, -0.03), .init(0.27, -0.03), .init(0.27, 0.03), .init(0.001, 0.03)], seg: 32, { _ in .brass }), trs(V3(0, 0.32 * s, 0))) }
        // goal: an armillary ring standing on a brass plinth
        var gl = Mesh.torus(1.25, 0.07, seg: 96, .brass); var up = Mesh(); up.append(gl, trs(V3(0, 1.3, 0), rot(.pi / 2, V3(1, 0, 0))))
        gl = up
        gl.append(Mesh.lathe([.init(1.5, 0.0), .init(1.5, 0.035), .init(1.4, 0.05), .init(1.25, 0.05), .init(1.22, 0.0)], seg: 72, { _ in .brass }))
        var glow = Mesh.torus(1.12, 0.022, seg: 96, ring: 10, .glow); up = Mesh(); up.append(glow, trs(V3(0, 1.3, 0), rot(.pi / 2, V3(1, 0, 0)))); glow = up
        glow.append(Mesh.lathe([.init(1.2, 0.02), .init(1.1, 0.02)], seg: 72, { _ in .glow }))
        var ck = Mesh.lathe([.init(1.35, 0.0), .init(1.35, 0.02), .init(1.2, 0.02), .init(1.2, 0.0)], seg: 64, { _ in .glow }); ck.append(Mesh.lathe([.init(1.45, 0), .init(1.45, 0.03), .init(1.36, 0.03)], seg: 64, { _ in .brass }))
        return [gem(0.17, 0.16, 0.40), pw, hg, gl, glow, ck, gem(0.045, 0.05, 0.11)]
    }

    func load(_ l: Level) {
        for _ in 0..<FRAMES { sem.wait() }; defer { for _ in 0..<FRAMES { sem.signal() } }
        level = l; lastM = [:]; reset = true; lastCam = nil
        let sh = Renderer.shared(); let meshes = [l.stat] + sh + l.parts.map { $0.mesh }
        (mPrism, mPower, mClock, mGoal, mGlow, mCheck, mShard) = (1, 2, 3, 4, 5, 6, 7); partBase = 1 + sh.count
        var v: [Float] = [], ix: [UInt32] = [], mt: [UInt32] = []; first = []; var ranges: [(Int, Int)] = []
        for m in meshes { let b = UInt32(v.count / 6); first.append(UInt32(mt.count)); ranges.append((ix.count, m.mats.count)); v += m.verts; ix += m.idx.map { $0 + b }; mt += m.mats }
        vb = dev.makeBuffer(bytes: v, length: v.count * 4, options: .storageModeShared); ib = dev.makeBuffer(bytes: ix, length: ix.count * 4, options: .storageModeShared); mb = dev.makeBuffer(bytes: mt, length: mt.count * 4, options: .storageModeShared)
        prim = []; let cb = q.makeCommandBuffer()!, e = cb.makeAccelerationStructureCommandEncoder()!; var keep: [MTLBuffer] = []
        for r in ranges {
            let g = MTLAccelerationStructureTriangleGeometryDescriptor(); g.vertexBuffer = vb; g.vertexStride = 24; g.vertexFormat = .float3; g.indexBuffer = ib; g.indexBufferOffset = r.0 * 4; g.indexType = .uint32; g.triangleCount = r.1; g.opaque = true
            let d = MTLPrimitiveAccelerationStructureDescriptor(); d.geometryDescriptors = [g]
            let s = dev.accelerationStructureSizes(descriptor: d), a = dev.makeAccelerationStructure(size: s.accelerationStructureSize)!, sc = dev.makeBuffer(length: max(16, s.buildScratchBufferSize), options: .storageModePrivate)!
            e.build(accelerationStructure: a, descriptor: d, scratchBuffer: sc, scratchBufferOffset: 0); prim.append(a); keep.append(sc)
        }
        e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        tlas = []; scratch = []
        for i in 0..<FRAMES { let s = dev.accelerationStructureSizes(descriptor: tdesc(i, MAX_INST)); tlas.append(dev.makeAccelerationStructure(size: s.accelerationStructureSize)!); scratch.append(dev.makeBuffer(length: s.buildScratchBufferSize, options: .storageModePrivate)!) }
        paintSky(l.theme)
        malloc_zone_pressure_relief(nil, 0)      // hand level-building scratch back to the system
    }
    private func tdesc(_ i: Int, _ n: Int) -> MTLInstanceAccelerationStructureDescriptor {
        let d = MTLInstanceAccelerationStructureDescriptor(); d.instancedAccelerationStructures = prim; d.instanceCount = n; d.instanceDescriptorBuffer = descB[i]; return d }

    private func paintSky(_ t: Theme) {
        if skyTheme == t.sunDir.x { return }; skyTheme = t.sunDir.x
        if sky == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg11b10Float, width: 4096, height: 2048, mipmapped: true); d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private; sky = dev.makeTexture(descriptor: d) }
        var u = Uniforms(); theme(&u, t)
        var last: MTLCommandBuffer!
        for y in stride(from: 0, to: 2048, by: 128) {     // tiles keep each submission short
            let cb = q.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!; e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0); var yy = UInt32(y); e.setBytes(&yy, length: 4, index: 1)
            run(e, "skyPaint", [sky, noise], MTLSize(width: 4096, height: 128, depth: 1)); e.endEncoding(); cb.commit(); last = cb
        }
        let cb = q.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: sky); b.endEncoding(); cb.commit(); last = cb; last.waitUntilCompleted()
    }
    private func theme(_ u: inout Uniforms, _ t: Theme) { u.sunDir = V4(t.sunDir, 0); u.sunCol = V4(t.sunCol, 0); u.zenith = V4(t.zenith, 0); u.horizon = V4(t.horizon, 0); u.cloud = V4(t.cloud, 0) }

    // MARK: targets
    func resize(_ w: Int, _ h: Int, scale: Float) {
        let iw = max(64, Int(Float(w) * scale)), ih = max(64, Int(Float(h) * scale)); if w == outW && h == outH && iw == inW && ih == inH { return }
        for _ in 0..<FRAMES { sem.wait() }; defer { for _ in 0..<FRAMES { sem.signal() } }
        (outW, outH, inW, inH) = (w, h, iw, ih); reset = true; T = [:]; bloom = []; bloomU = []
        func t(_ f: MTLPixelFormat, _ w: Int, _ h: Int, _ u: MTLTextureUsage = [.shaderRead, .shaderWrite]) -> MTLTexture { let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false); d.usage = u; d.storageMode = .private; return dev.makeTexture(descriptor: d)! }
        for n in ["irr", "irrA", "irrB", "histI0", "nd0", "nd1", "col"] { T[n] = t(.rgba16Float, iw, ih) }
        T["lit"] = t(.rgba16Float, iw, ih); T["alb"] = t(.rgba8Unorm, iw, ih); T["mo"] = t(.rg16Float, iw, ih); T["z"] = t(.r32Float, iw, ih)
        for n in ["pz", "len0", "len1"] { T[n] = t(.r16Float, iw, ih) }
        T["out0"] = t(.rg11b10Float, w, h); T["out1"] = t(.rg11b10Float, w, h)
        var bw = w / 2, bh = h / 2; for _ in 0..<5 { bloom.append(t(.rg11b10Float, max(bw, 4), max(bh, 4))); bloomU.append(t(.rg11b10Float, max(bw, 4), max(bh, 4))); bw /= 2; bh /= 2 }
    }

    // MARK: frame
    private func instances(_ g: Game, _ slot: Int) -> Int {
        let I = instB[slot].contents().bindMemory(to: InstData.self, capacity: MAX_INST), D = descB[slot].contents().bindMemory(to: MTLAccelerationStructureInstanceDescriptor.self, capacity: MAX_INST)
        var n = 0; var seen: [Int: simd_float4x4] = [:]; let t = g.time + g.alpha * PHYS_DT
        func add(_ mesh: Int, _ m: simd_float4x4, _ key: Int, tint: V4 = V4(1, 1, 1, 1)) {
            if n >= MAX_INST { return }
            I[n] = InstData(m: m, pm: lastM[key] ?? m, tint: tint, info: SIMD4(first[mesh], 0xffffffff, 0, 0)); seen[key] = m
            var d = MTLAccelerationStructureInstanceDescriptor(); d.accelerationStructureIndex = UInt32(mesh); d.mask = 0xff; d.options = .opaque
            func c(_ v: V4) -> MTLPackedFloat3 { MTLPackedFloat3Make(v.x, v.y, v.z) }
            d.transformationMatrix.columns = (c(m.columns.0), c(m.columns.1), c(m.columns.2), c(m.columns.3)); D[n] = d; n += 1
        }
        add(0, matrix_identity_float4x4, 0)
        for i in g.level.parts.indices where !(g.crumbleT[i] > 2.2) { let p = g.partPose(i, t); add(partBase + i, trs(p.p, p.q), 100 + i) }
        for (i, p) in g.picks.enumerated() where !p.taken {
            let bob = V3(0, 0.07 * sin(t * 2 + Float(i)), 0), r = rot(t * 1.4 + Float(i), V3(0, 1, 0))
            switch p.kind {
            case .prism: add(mPrism, trs(p.p + bob, r * rot(0.22, V3(0, 0, 1))), 1000 + i, tint: V4(prismTint(i), 1))
            case .power(let k): add(mPower, trs(p.p + bob, r), 1000 + i, tint: V4(k.tint, 1))
            case .clock: add(mClock, trs(p.p + bob, r), 1000 + i, tint: V4(1, 0.72, 0.3, 1))
            }
        }
        let open = g.got == g.total, q = rot(t * 0.5, V3(0, 1, 0))
        add(mGoal, trs(g.level.goal, q), 1, tint: V4(1, 1, 1, 1)); add(mGlow, trs(g.level.goal, q), 2, tint: open ? V4(1.0, 0.62, 0.25, 7 + 2 * sin(t * 3)) : V4(0.3, 0.32, 0.36, 0.25))
        for (i, c) in g.level.checks.enumerated() { add(mCheck, trs(c), 10 + i, tint: i <= g.checkIdx ? V4(0.2, 0.95, 0.65, 4) : V4(0.7, 0.75, 0.8, 0.4)) }
        for (i, s) in g.shards.prefix(60).enumerated() { add(mShard, trs(s.p, rot(s.age * 14, s.axis), max(0.05, 1 - s.age / 0.9) * 1.4), -1 - i, tint: V4(s.tint, 1)) }
        lastM = seen; return n
    }
    static func halton(_ i: Int, _ b: Int) -> Float { var f: Float = 1, r: Float = 0, i = i; while i > 0 { f /= Float(b); r += f * Float(i % b); i /= b }; return r }

    /// Draws one frame into `target`. `present` is handed the command buffer before commit.
    func draw(_ g: Game, _ cam: Camera, to target: MTLTexture, present: ((MTLCommandBuffer) -> Void)? = nil, wait: Bool = false) {
        sem.wait(); frame += 1; let slot = frame % FRAMES, odd = frame & 1
        var u = Uniforms(); theme(&u, level.theme)
        let f = normalize(cam.fwd), r = normalize(cross(f, V3(0, 1, 0))), up = cross(r, f), th = tan(cam.fov * .pi / 360), asp = Float(outW) / Float(outH)
        u.camPos = V4(cam.pos, 0); u.camF = V4(f, 0); u.camR = V4(r * th * asp, 0); u.camU = V4(up * th, 0)
        let p = lastCam ?? u; u.pPos = p.camPos; u.pR = p.camR; u.pU = p.camU; u.pF = p.camF
        let mp = simd_mix(g.prevM.p, g.m.p, V3(repeating: g.alpha)), mq = simd_slerp(g.prevM.q, g.m.q, g.alpha)
        let far = reset || length(mp - lastMarble) > 5
        u.mPos = V4(mp, Marble.r); u.mPrev = V4(far ? mp : lastMarble, 0); u.mRot = mq.vector; lastMarble = mp
        let ph = frame % 32 + 1, j = SIMD2(Renderer.halton(ph, 2) - 0.5, Renderer.halton(ph, 3) - 0.5)
        u.jit = V4(j.x, j.y, Float(frame % 65536), g.time); u.res = V4(Float(inW), Float(inH), 1 / Float(inW), 1 / Float(inH))
        u.opt = V4(Float(skin), level.killY + 2, reset ? 1 : 0, level.theme.exposure); lastCam = u
        let n = instances(g, slot)

        let cb = q.makeCommandBuffer()!; let ae = cb.makeAccelerationStructureCommandEncoder()!
        ae.build(accelerationStructure: tlas[slot], descriptor: tdesc(slot, n), scratchBuffer: scratch[slot], scratchBufferOffset: 0); ae.endEncoding()
        let e = cb.makeComputeCommandEncoder()!; let full = MTLSize(width: inW, height: inH, depth: 1); let US = MemoryLayout<Uniforms>.stride
        e.setAccelerationStructure(tlas[slot], bufferIndex: 0); e.useResources(prim, usage: .read); e.setBytes(&u, length: US, index: 1); e.setBuffer(instB[slot], offset: 0, index: 2); e.setBuffer(vb, offset: 0, index: 3); e.setBuffer(ib, offset: 0, index: 4); e.setBuffer(mb, offset: 0, index: 5)
        let nd = T["nd\(odd)"]!, pn = T["nd\(1 - odd)"]!
        run(e, "trace", [alb, nrm, sky, T["col"]!, T["alb"]!, T["irr"]!, nd, T["mo"]!, T["z"]!, T["pz"]!], full)
        // the marble gets its own pass over just the pixels it covers
        let rel = mp - cam.pos, dz = dot(rel, f)
        if dz > 0.1 { let sx = (dot(rel, r) / (dz * th * asp) * 0.5 + 0.5) * Float(inW), sy = (0.5 - dot(rel, up) / (dz * th) * 0.5) * Float(inH), rad = Marble.r / max(dz - Marble.r, 0.1) / th * 0.5 * Float(inH) * 1.35 + 3
            let x0 = max(0, Int(sx - rad)), y0 = max(0, Int(sy - rad)), x1 = min(inW, Int(sx + rad)), y1 = min(inH, Int(sy + rad))
            if x1 > x0 && y1 > y0 { var o = SIMD2(UInt32(x0), UInt32(y0)); e.setBytes(&o, length: 8, index: 6); run(e, "marblePass", [alb, nrm, sky, T["col"]!, nd], MTLSize(width: x1 - x0, height: y1 - y0, depth: 1)) } }
        e.setBytes(&u, length: US, index: 0)
        run(e, "temporal", [T["irr"]!, nd, T["mo"]!, T["pz"]!, T["histI0"]!, pn, T["len\(1 - odd)"]!, T["irrA"]!, T["len\(odd)"]!], full)
        for (k, (a, b)) in [("irrA", "histI0"), ("histI0", "irrB"), ("irrB", "irrA"), ("irrA", "irrB")].enumerated() { var s = Int32(1 << k); e.setBytes(&s, length: 4, index: 1); run(e, "smoothIrr", [T[a]!, nd, T[b]!], full) }
        run(e, "combine", [T["col"]!, T["alb"]!, T["irrB"]!, nd, T["lit"]!], full)
        let out = T["out\(odd)"]!; run(e, "upscale", [T["lit"]!, T["mo"]!, T["z"]!, T["out\(1 - odd)"]!, out], MTLSize(width: outW, height: outH, depth: 1)); e.endEncoding()
        reset = false
        let b = cb.makeComputeCommandEncoder()!
        for i in 0..<5 { var ft: Float = i == 0 ? 1 : 0; b.setBytes(&ft, length: 4, index: 0); run(b, "bloomDown", [i == 0 ? out : bloom[i-1], bloom[i]], MTLSize(width: bloom[i].width, height: bloom[i].height, depth: 1)) }
        for i in stride(from: 3, through: 0, by: -1) { run(b, "bloomUp", [i == 3 ? bloom[4] : bloomU[i+1], bloom[i], bloomU[i]], MTLSize(width: bloom[i].width, height: bloom[i].height, depth: 1)) }
        b.endEncoding()
        let rp = MTLRenderPassDescriptor(); rp.colorAttachments[0].texture = target; rp.colorAttachments[0].loadAction = .dontCare; rp.colorAttachments[0].storeAction = .store
        let re = cb.makeRenderCommandEncoder(descriptor: rp)!; re.setRenderPipelineState(finishPSO); re.setFragmentTexture(out, index: 0); re.setFragmentTexture(bloomU[0], index: 1); var k = V4(Float(frame % 1024), dim, 0, 0); re.setFragmentBytes(&k, length: 16, index: 0)
        re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); re.endEncoding()
        present?(cb)
        cb.addCompletedHandler { [weak self] c in if let s = self { s.gpuMs = s.gpuMs * 0.9 + (c.gpuEndTime - c.gpuStartTime) * 100; s.sem.signal() }; if let er = c.error { NSLog("GPU: \(er)") } }
        cb.commit(); if wait { cb.waitUntilCompleted() }
    }
}
