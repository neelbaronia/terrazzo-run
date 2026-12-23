import AppKit
import MetalKit
import SwiftUI
import GameController

let args = CommandLine.arguments
func shaderSource() -> String {
    let u = Bundle.main.url(forResource: "Shaders", withExtension: "metal") ?? URL(fileURLWithPath: args[0]).deletingLastPathComponent().appendingPathComponent("Shaders.metal")
    return (try? String(contentsOf: u, encoding: .utf8)) ?? ""
}
if args.contains("--selftest") { exit(selfTest(verbose: args.contains("-v")) ? 0 : 1) }
if let i = args.firstIndex(of: "--shot") { do { try shot(Array(args[(i + 1)...]), source: shaderSource()); exit(0) } catch { print(error); exit(1) } }

final class GameView: MTKView {
    var keys = Set<UInt16>(), onKey: (UInt16, NSEvent.ModifierFlags) -> Void = { _, _ in }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) { if e.modifierFlags.contains(.command) { super.keyDown(with: e); return }; if !e.isARepeat { keys.insert(e.keyCode); onKey(e.keyCode, e.modifierFlags) } }
    override func keyUp(with e: NSEvent) { keys.remove(e.keyCode) }
}

final class App: NSObject, NSApplicationDelegate, MTKViewDelegate, NSWindowDelegate {
    var win: NSWindow!, view: GameView!, r: Renderer!, audio = Audio(), s = AppState(), game: Game!, chase = Chase()
    var last = CACurrentMediaTime(), captured = false, msgT: Float = 0, menuT: Float = 0, fallT: Float = 0, showStats = args.contains("--stats"), statT = 0.0, frames = 0
    var bot: Bot?

    func applicationDidFinishLaunching(_ n: Notification) {
        do { r = try Renderer(source: shaderSource()) } catch { let a = NSAlert(); a.messageText = "Terrazzo Run can't start"; a.informativeText = error.localizedDescription; a.runModal(); NSApp.terminate(nil); return }
        let bar = NSMenu(), item = NSMenuItem(), m = NSMenu(); m.addItem(withTitle: "Quit Terrazzo Run", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); item.submenu = m; bar.addItem(item)
        let wi = NSMenuItem(), wm = NSMenu(title: "Window"); let fs = wm.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f"); fs.keyEquivalentModifierMask = [.command, .control]; wi.submenu = wm; bar.addItem(wi); NSApp.mainMenu = bar
        win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 850), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        win.title = "Terrazzo Run"; win.titlebarAppearsTransparent = true; win.titleVisibility = .hidden; win.collectionBehavior = .fullScreenPrimary; win.minSize = NSSize(width: 900, height: 640); win.delegate = self; win.center(); win.isReleasedWhenClosed = false
        view = GameView(frame: win.contentLayoutRect, device: r.dev); view.colorPixelFormat = .bgra8Unorm; view.preferredFramesPerSecond = 60; view.autoResizeDrawable = false; view.delegate = self
        (view.layer as? CAMetalLayer)?.maximumDrawableCount = 3; (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        let host = NSHostingView(rootView: Root(s: s)); let box = NSView(frame: view.frame); box.autoresizesSubviews = true
        for v in [view!, host] as [NSView] { v.frame = box.bounds; v.autoresizingMask = [.width, .height]; box.addSubview(v) }; win.contentView = box
        view.onKey = { [weak self] k, f in self?.key(k, f) }
        s.changed = { [weak self] in self?.apply() }; s.act = { [weak self] a in self?.act(a) }
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, self.captured else { return e }
            if e.type == .leftMouseDown || e.type == .rightMouseDown { self.game.use(); return nil }
            let k = 0.0026 * self.s.sens; self.look(Float(e.deltaX) * k, Float(e.deltaY) * k); return nil }
        audio.start(); if let i = args.firstIndex(of: "--level"), i + 1 < args.count { s.index = max(0, min(LEVELS.count - 1, (Int(args[i + 1]) ?? 1) - 1)) }
        load(s.index); apply(); win.makeKeyAndOrderFront(nil); win.makeFirstResponder(view); NSApp.activate(ignoringOtherApps: true)
        if args.contains("--keytest") { keyTest() }
        if args.contains("--play") { act(.play) }; if args.contains("--bot") { bot = Bot(LEVELS[s.index].bot, wait: 0) }
    }
    /// Sends real key events through the window and reports what the game did with them.
    func keyTest() {
        func k(_ t: Double, _ down: Bool, _ c: UInt16) { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [self] in
            win.sendEvent(NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: c)!) } }
        func log(_ t: Double, _ n: String) { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [self] in print(n, s.screen, String(format: "pos %.1f %.1f %.1f yaw %.2f", game.m.p.x, game.m.p.y, game.m.p.z, chase.yaw), "captured", captured); fflush(stdout) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.act(.play) }
        log(2.4, "start"); k(2.5, true, 13); log(3.4, "W held"); k(3.45, true, 49); log(3.65, "Space"); k(3.7, false, 49); k(3.7, false, 13); k(3.8, true, 124); k(4.1, false, 124); log(4.2, "Right arrow")
        k(4.3, true, 53); k(4.35, false, 53); log(4.5, "Esc"); k(4.6, true, 53); k(4.65, false, 53); log(4.8, "Esc"); k(4.9, true, 15); k(4.95, false, 15); log(5.1, "R")
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.3) { NSApp.terminate(nil) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    func windowDidResignKey(_ n: Notification) { view.keys = []; if s.screen == .playing && bot == nil { pause() } }
    func apply() { r.skin = s.skin; audio.volume = s.sound; audio.musicOn = s.music; r.dim = s.screen == .paused ? 1 : 0 }
    func look(_ x: Float, _ y: Float) { chase.yaw -= x; chase.pitch = min(1.35, max(-0.45, chase.pitch + y)) }
    func capture(_ on: Bool) { if on == captured { return }; captured = on; CGAssociateMouseAndMouseCursorPosition(on ? 0 : 1); if on { NSCursor.hide() } else { NSCursor.unhide() } }
    func say(_ m: String, _ t: Float = 2.6) { s.message = m; msgT = t }

    func load(_ i: Int) { s.index = i; r.load(LEVELS[i]); fresh() }
    func fresh() { game = Game(LEVELS[s.index]); chase = Chase(); chase.yaw = LEVELS[s.index].yaw; s.got = 0; s.total = game.total; s.held = .none; s.clock.t = 0; fallT = 0 }
    func act(_ a: AppState.Action) {
        audio.click()
        switch a {
        case .select(let i): if i != s.index { load(i) }
        case .play, .restart: fresh(); s.screen = .playing; if bot == nil { capture(true) }; say(LEVELS[s.index].hint, 4.5); win.makeFirstResponder(view)
        case .resume: s.screen = .playing; capture(true); win.makeFirstResponder(view)
        case .menu: s.screen = .menu; capture(false); fresh()
        case .next: load(min(s.index + 1, LEVELS.count - 1)); act(.play)
        case .quit: NSApp.terminate(nil)
        }
        apply()
    }
    func pause() { s.screen = .paused; capture(false); apply() }
    func key(_ k: UInt16, _ f: NSEvent.ModifierFlags) {
        switch (k, s.screen) {
        case (53, .playing): pause()
        case (53, .paused): act(.resume)
        case (53, .finished): act(.menu)
        case (15, .playing): if f.contains(.shift) || game.checkpoint == nil { act(.restart) } else { game.respawn() }
        case (15, .finished): act(.restart)
        case (36, .finished): if s.index + 1 < LEVELS.count { act(.next) } else { act(.menu) }
        case (36, .menu): act(.play)
        case (14, .playing): game.use()
        case (99, _): showStats.toggle(); if !showStats { s.stats = "" }
        default: break
        }
    }
    func input(_ dt: Float) -> MoveInput {
        let k = view.keys; var x: Float = 0, y: Float = 0
        if k.contains(0) { x -= 1 }; if k.contains(2) { x += 1 }; if k.contains(13) { y += 1 }; if k.contains(1) { y -= 1 }
        look((k.contains(124) ? 2.3 : 0) * dt - (k.contains(123) ? 2.3 : 0) * dt, (k.contains(126) ? -1.3 : 0) * dt + (k.contains(125) ? 1.3 : 0) * dt)
        var jump = k.contains(49)
        if let p = GCController.current?.extendedGamepad {
            x += p.leftThumbstick.xAxis.value; y += p.leftThumbstick.yAxis.value; look(p.rightThumbstick.xAxis.value * 2.8 * dt, -p.rightThumbstick.yAxis.value * 1.8 * dt)
            jump = jump || p.buttonA.isPressed; if p.buttonX.isPressed || p.rightTrigger.isPressed { game.use() } }
        let l = max(1, sqrt(x * x + y * y)); let f = chase.facing, rt = V3(-f.z, 0, f.x), d = (f * y + rt * x) / l
        return MoveInput(dir: SIMD2(d.x, d.z), jump: jump)
    }

    func mtkView(_ v: MTKView, drawableSizeWillChange: CGSize) {}
    func draw(in v: MTKView) {
        // render at the panel's sharpness up to a sensible ceiling, then upscale from fewer rays
        let bs = v.window?.backingScaleFactor ?? 2, b = v.bounds.size; let hi = min(b.height * bs, [1000, 1300, 1800][s.quality]), sc = hi / b.height
        let ds = CGSize(width: (b.width * sc).rounded(), height: hi.rounded()); if ds.width < 64 { return }; if v.drawableSize != ds { v.drawableSize = ds }
        r.resize(Int(ds.width), Int(ds.height), scale: [0.5, 0.6, 0.67][s.quality])
        let now = CACurrentMediaTime(), dt = Float(min(now - last, 0.1)); last = now
        var cam = Camera()
        if s.screen == .menu {
            menuT += dt; game.time += dt; let bd = game.bodies[0], lo = V3(bd.lo.x, bd.lo.y, bd.lo.z), hi = bd.hi; var m = (lo + hi) / 2; m.y = hi.y - 2
            let R = max(16, length(V3(hi.x - lo.x, 0, hi.z - lo.z)) * 0.62), a = menuT * 0.05 + 0.7
            cam.pos = m + V3(cos(a) * R, R * 0.36, sin(a) * R); cam.fwd = normalize(m - cam.pos); let rt = normalize(cross(cam.fwd, V3(0, 1, 0))); cam.pos -= rt * R * 0.22; cam.fov = 55
            audio.motion(roll: 0, wind: 2, surf: .stone)
        } else {
            let play = s.screen != .paused
            if play {
                let inp = bot?.drive(game, dt) ?? input(dt); let hv = V3(game.m.v.x, 0, game.m.v.z)
                game.update(dt, inp, facing: bot != nil && length(hv) > 0.5 ? normalize(hv) : chase.facing)
                if bot != nil && length(hv) > 1.5 { var d = atan2(-hv.x, -hv.z) - chase.yaw; while d > .pi { d -= TAU }; while d < -.pi { d += TAU }; chase.yaw += d * 0.05 }
                events(dt)
            }
            cam = chase.camera(game, dt)
            if game.phase == .fell { cam.pos.y = max(cam.pos.y, game.level.killY + 5); let mp = game.m.p; cam.fwd = normalize(mp - cam.pos) }
            audio.motion(roll: play && game.m.sinceGround < 0.05 ? length(game.m.w) * Marble.r : 0, wind: play ? length(game.m.v) : 0, surf: game.m.groundSurf)
        }
        guard let d = v.currentDrawable else { return }
        r.draw(game, cam, to: d.texture, present: { $0.present(d) })
        frames += 1; if now - statT > 0.5 { if showStats { var ti = task_vm_info_data_t(); var c = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4); _ = withUnsafeMutablePointer(to: &ti) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &c) } }
                s.stats = String(format: "%.0f fps  gpu %.1f ms  memory %d MB  %dx%d", Double(frames) / (now - statT), r.gpuMs, ti.phys_footprint >> 20, Int(ds.width), Int(ds.height)); if args.contains("--stats") { print(s.stats); fflush(stdout) } }; frames = 0; statT = now }
    }
    func events(_ dt: Float) {
        if game.m.hit > 1.6 { audio.hit(game.m.hit, game.m.hitSurf) }; game.m.hit = 0; if game.m.jumped { audio.jump(); game.m.jumped = false }; game.m.slip = 0
        for e in game.events { audio.play(e)
            switch e {
            case .prism(let n, let t): s.got = n; if n == t && t > 0 { say("The ring is lit") }
            case .power(let p): say("\(p.name): \(p.blurb)")
            case .needPrisms(let n): say(n == 1 ? "One prism left to find" : "\(n) prisms left to find")
            case .clock: say("Clock stopped for three seconds", 2)
            case .check: say("Checkpoint", 1.4)
            case .finish: let l = LEVELS[s.index], t = game.clock; s.result = t; s.newBest = t < (s.best[l.name] ?? .infinity); if s.newBest && bot == nil { s.best[l.name] = t }
            case .fall: say("", 0)
            default: break } }
        game.events = []
        if s.held != game.held { s.held = game.held }
        if abs(s.clock.t - game.clock) > 0.005 { s.clock.t = game.clock }; let fz = game.frozen > 0; if s.clock.frozen != fz { s.clock.frozen = fz }
        if msgT > 0 { msgT -= dt; if msgT <= 0 { s.message = "" } }
        if game.phase == .finished && game.phaseT > 1.1 && s.screen == .playing { s.screen = .finished; s.message = ""; capture(false) }
        if game.phase == .fell { fallT += dt; if fallT > 0.9 { fallT = 0; if game.checkpoint != nil { game.respawn() } else { fresh() } } }
    }
}
let app = NSApplication.shared, delegate = App()
app.setActivationPolicy(.regular); app.delegate = delegate; app.run()
