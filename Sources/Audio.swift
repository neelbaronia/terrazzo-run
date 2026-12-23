import AVFoundation

/// Every sound is synthesised here: no samples, no files.
final class Audio {
    private struct Voice { var f: Float, ph: Float = 0, a: Float, d: Float, pan: Float = 0, atk: Float = 0, lp: Bool = false }
    private let engine = AVAudioEngine()
    private var lock = os_unfair_lock_s()
    private var pending: [(Float, Voice)] = []            // delay seconds, voice
    private var voices: [Voice] = []
    private var roll: Float = 0, rollT: Float = 0, wind: Float = 0, windT: Float = 0, bright: Float = 0.3
    var volume: Float = 0.8, musicOn = true
    private var sr: Float = 48000, seed: UInt32 = 1, l1: Float = 0, l2: Float = 0, w1: Float = 0, w2: Float = 0, b1: Float = 0, rollPh: Float = 0
    private var dl = [Float](repeating: 0, count: 1 << 16), dr = [Float](repeating: 0, count: 1 << 16), di = 0
    private var beat: Float = 0, step = 0, chord = 0

    func start() {
        sr = Float(engine.outputNode.outputFormat(forBus: 0).sampleRate); if sr < 8000 { sr = 48000 }
        voices.reserveCapacity(128)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: Double(sr), channels: 2)!
        let n = AVAudioSourceNode(format: fmt) { [unowned self] _, _, count, abl -> OSStatus in
            let b = UnsafeMutableAudioBufferListPointer(abl)
            self.render(Int(count), b[0].mData!.assumingMemoryBound(to: Float.self), b[1].mData!.assumingMemoryBound(to: Float.self)); return noErr }
        engine.attach(n); engine.connect(n, to: engine.mainMixerNode, format: fmt)
        try? engine.start()
    }
    private func noise() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(Int32(bitPattern: seed)) / 2147483648 }
    private func post(_ v: [(Float, Voice)]) { os_unfair_lock_lock(&lock); pending += v; os_unfair_lock_unlock(&lock) }

    func motion(roll r: Float, wind w: Float, surf: Surf) { rollT = r; windT = w; bright = surf == .ice ? 0.5 : surf == .rubber ? 0.12 : 0.28 }
    func hit(_ v: Float, _ s: Surf) {
        let a = min(v / 14, 1); let k = a * a * 0.5 + a * 0.12
        switch s {
        case .rubber, .bumper: post([(0, Voice(f: 150, a: k * 1.2, d: 9)), (0, Voice(f: 242, a: k * 0.7, d: 14)), (0, Voice(f: 420, a: k * 0.3, d: 24))])
        default: post([(0, Voice(f: 2130, a: k * 0.32, d: 70)), (0, Voice(f: 3890, a: k * 0.22, d: 95)), (0, Voice(f: 6120, a: k * 0.12, d: 130)), (0, Voice(f: 118, a: k * 0.8, d: 32)), (0, Voice(f: 205, a: k * 0.4, d: 40))])
        }
    }
    private func bell(_ f: Float, _ a: Float, _ t: Float = 0, _ d: Float = 3.2) -> [(Float, Voice)] {
        [(t, Voice(f: f, a: a, d: d, pan: 0)), (t, Voice(f: f * 2.756, a: a * 0.35, d: d * 2.2, pan: 0.3)), (t, Voice(f: f * 5.404, a: a * 0.16, d: d * 4, pan: -0.3))] }
    private static let scale: [Float] = [0, 2, 4, 7, 9, 12, 14, 16, 19, 21, 24]
    private func note(_ i: Int, _ base: Float = 392) -> Float { base * pow(2, Audio.scale[min(i, 10)] / 12) }
    func play(_ e: GameEvent) {
        switch e {
        case .prism(let n, let of): post(bell(note(n - 1 + max(0, 6 - of)), 0.16) + bell(note(n + max(0, 6 - of)), 0.07, 0.07))
        case .power: post(bell(330, 0.12) + bell(495, 0.10, 0.09))
        case .use(let p): post((0..<7).map { i in (Float(i) * 0.022, Voice(f: (p == .anchor ? 520 - Float(i) * 55 : 220 + Float(i) * 95), a: 0.10, d: 10, atk: 0.01)) })
        case .clock: post(bell(880, 0.10) + bell(660, 0.10, 0.12) + bell(440, 0.10, 0.24))
        case .check: post(bell(523, 0.12) + bell(784, 0.10, 0.1))
        case .needPrisms: post([(0, Voice(f: 196, a: 0.18, d: 9)), (0.13, Voice(f: 165, a: 0.18, d: 8))])
        case .finish: post([0, 2, 4, 5, 7].enumerated().flatMap { bell(note($1), 0.14, Float($0) * 0.11, 1.8) })
        case .fall: post((0..<12).map { (Float($0) * 0.05, Voice(f: 420 * pow(0.9, Float($0)), a: 0.08, d: 9, atk: 0.02)) })
        case .crumble: post((0..<6).map { _ in (Float.random(in: 0...0.35), Voice(f: .random(in: 240...900), a: 0.07, d: .random(in: 30...60), pan: .random(in: -0.5...0.5))) })
        case .go: post(bell(784, 0.10, 0, 4))
        case .bounce: break
        }
    }
    func jump() { post([(0, Voice(f: 310, a: 0.07, d: 22)), (0.02, Voice(f: 470, a: 0.05, d: 24))]) }
    func click() { post([(0, Voice(f: 1800, a: 0.05, d: 80)), (0, Voice(f: 900, a: 0.05, d: 60))]) }

    private func render(_ n: Int, _ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>) {
        let dt = 1 / sr
        if os_unfair_lock_trylock(&lock) {
            var keep: [(Float, Voice)] = []
            for p in pending { if p.0 <= 0 { if voices.count < 110 { voices.append(p.1) } } else { keep.append((p.0 - Float(n) * dt, p.1)) } }
            pending = keep; os_unfair_lock_unlock(&lock)
        }
        if musicOn {        // a slow kalimba wandering over four chords
            beat += Float(n) * dt
            if beat > 0.46 { beat = 0; step += 1; if step % 16 == 0 { chord = (chord + 1) % 4 }
                let root: Float = [146.8, 110.0, 123.5, 98.0][chord], tones: [Float] = [1, 1.5, 2, 2.5, 3, 4, 5]
                if step % 16 == 0 { for k in [Float(0.5), 1, 1.5, 2.5] { voices.append(Voice(f: root * k, a: 0.035, d: 0.42, pan: k - 1.2, atk: 1.2)) } }
                if noise() > -0.1 { let f = root * 2 * tones[Int(abs(noise()) * 6.99)] / (abs(noise()) > 0.5 ? 1 : 2); let p = noise() * 0.6; voices.append(Voice(f: f, a: 0.040, d: 2.6, pan: p, atk: 0.004)); voices.append(Voice(f: f * 3.01, a: 0.008, d: 9, pan: p)) } }
        }
        let N = (1 << 16) - 1
        for i in 0..<n {
            roll += (rollT - roll) * 0.0012; wind += (windT - wind) * 0.0004
            var l: Float = 0, r: Float = 0
            let x = noise(), g = bright * (0.25 + 0.75 * min(roll / 13, 1))
            l1 += (x - l1) * g; l2 += (l1 - l2) * g * 0.7; b1 += (l2 - b1) * 0.012
            rollPh += roll * dt * 0.4 * 6.2832 / 0.8; if rollPh > 6.2832 { rollPh -= 6.2832 }
            let ro = (l2 - b1) * min(roll / 11, 1.2) * 0.34 * (0.82 + 0.18 * sin(rollPh)); l += ro; r += ro
            w1 += (noise() - w1) * 0.03; w2 += (w1 - w2) * 0.05; let wi = w2 * (0.35 + min(wind / 14, 2.2)) * 0.9; l += wi; r += wi * 0.9
            var send: Float = 0
            for k in voices.indices {
                voices[k].ph += voices[k].f * dt; if voices[k].ph > 1 { voices[k].ph -= 1 }
                var s = sin(voices[k].ph * 6.2831853)
                if voices[k].atk > 0 { voices[k].atk -= dt; s *= voices[k].a * 0.5; let up = max(0, voices[k].atk); s *= 1 / (1 + up * 12) } else { s *= voices[k].a; voices[k].a *= 1 - voices[k].d * dt }
                l += s * (1 - max(0, voices[k].pan) * 0.6); r += s * (1 + min(0, voices[k].pan) * 0.6); send += s
            }
            // small cross-fed echo network stands in for a hall
            let a = dl[(di - 7411) & N] * 0.5 + dl[(di - 11987) & N] * 0.32, b = dr[(di - 8933) & N] * 0.5 + dr[(di - 13441) & N] * 0.32
            dl[di & N] = send * 0.30 + b * 0.72; dr[di & N] = send * 0.30 + a * 0.72; di = (di + 1) & N
            l += a; r += b
            L[i] = tanh(l * 1.1) * volume; R[i] = tanh(r * 1.1) * volume
        }
        voices.removeAll { $0.a < 0.0004 }
    }
}
