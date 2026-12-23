import SwiftUI

enum Screen { case menu, playing, paused, finished }
final class HUDClock: ObservableObject { @Published var t: Float = 0; @Published var frozen = false }
final class AppState: ObservableObject {
    @Published var screen = Screen.menu
    @Published var index = 0
    @Published var got = 0
    @Published var total = 0
    @Published var held = Power.none
    @Published var message = ""
    @Published var result: Float = 0
    @Published var newBest = false
    @Published var stats = ""
    @Published var best: [String: Float] = (UserDefaults.standard.dictionary(forKey: "best") as? [String: Float]) ?? [:] { didSet { UserDefaults.standard.set(best, forKey: "best") } }
    @Published var skin = UserDefaults.standard.integer(forKey: "skin") { didSet { UserDefaults.standard.set(skin, forKey: "skin"); changed() } }
    @Published var quality = UserDefaults.standard.object(forKey: "quality") as? Int ?? 1 { didSet { UserDefaults.standard.set(quality, forKey: "quality"); changed() } }
    @Published var sound = UserDefaults.standard.object(forKey: "sound") as? Float ?? 0.8 { didSet { UserDefaults.standard.set(sound, forKey: "sound"); changed() } }
    @Published var music = UserDefaults.standard.object(forKey: "music") as? Bool ?? true { didSet { UserDefaults.standard.set(music, forKey: "music"); changed() } }
    @Published var sens = UserDefaults.standard.object(forKey: "sens") as? Float ?? 1 { didSet { UserDefaults.standard.set(sens, forKey: "sens") } }
    let clock = HUDClock()
    var changed: () -> Void = {}, act: (Action) -> Void = { _ in }
    enum Action { case select(Int), play, resume, restart, menu, next, quit }
}
func fmt(_ t: Float) -> String { String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }
let SKINS = ["Cat's eye", "Ultramarine", "Ember", "Steel", "Porcelain"]
private let ink = Color(red: 0.11, green: 0.09, blue: 0.075), cream = Color(red: 0.98, green: 0.955, blue: 0.91), brass = Color(red: 0.93, green: 0.72, blue: 0.40)
private func serif(_ s: CGFloat, _ w: Font.Weight = .regular) -> Font { .system(size: s, weight: w, design: .serif) }
private func ui(_ s: CGFloat, _ w: Font.Weight = .medium) -> Font { .system(size: s, weight: w) }

private struct Plaque: ViewModifier { var pad: CGFloat = 14
    func body(content: Content) -> some View { content.padding(pad).background(ink.opacity(0.80), in: RoundedRectangle(cornerRadius: 6)).foregroundStyle(cream) } }
private struct Choice: ButtonStyle { var main = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(ui(15, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 11).padding(.horizontal, 18)
            .background(main ? brass : cream.opacity(0.12), in: RoundedRectangle(cornerRadius: 5)).foregroundStyle(main ? ink : cream).opacity(c.isPressed ? 0.7 : 1).contentShape(Rectangle()) } }

struct ClockView: View { @ObservedObject var c: HUDClock
    var body: some View { Text(fmt(c.t)).font(serif(34, .medium)).monospacedDigit().foregroundStyle(c.frozen ? brass : cream) } }

struct Root: View {
    @ObservedObject var s: AppState
    var body: some View {
        ZStack { switch s.screen {
            case .menu: Menu(s: s)
            case .playing: HUD(s: s).allowsHitTesting(false)
            case .paused: Panel(s: s, title: "Paused", sub: LEVELS[s.index].name) { Button("Resume") { s.act(.resume) }.buttonStyle(Choice(main: true)); Button("Restart level") { s.act(.restart) }.buttonStyle(Choice()); Button("All levels") { s.act(.menu) }.buttonStyle(Choice()) }
            case .finished: Finish(s: s)
        } }.frame(maxWidth: .infinity, maxHeight: .infinity).environment(\.colorScheme, .dark)
    }
}
struct HUD: View { @ObservedObject var s: AppState
    var body: some View {
        ZStack {
            VStack { HStack(alignment: .top) {
                Text(LEVELS[s.index].name).font(serif(17)).modifier(Plaque(pad: 11)); Spacer()
                if s.total > 0 { HStack(spacing: 7) { ForEach(0..<s.total, id: \.self) { i in Hex().fill(i < s.got ? brass : cream.opacity(0.18)).frame(width: 11, height: 20) } }.modifier(Plaque(pad: 11)).accessibilityLabel("\(s.got) of \(s.total) prisms") }
            }; Spacer() }
            VStack { ClockView(c: s.clock).modifier(Plaque(pad: 9)); Spacer() }
            VStack { Spacer(); if !s.message.isEmpty { Text(s.message).font(serif(21)).multilineTextAlignment(.center).modifier(Plaque()).padding(.bottom, 46) } }
            VStack { Spacer(); HStack { if !s.stats.isEmpty { Text(s.stats).font(.system(size: 11, design: .monospaced)).modifier(Plaque(pad: 7)) }; Spacer()
                if s.held != .none { HStack(spacing: 11) { Circle().fill(Color(red: Double(s.held.tint.x), green: Double(s.held.tint.y), blue: Double(s.held.tint.z))).frame(width: 22, height: 22).overlay(Circle().stroke(brass, lineWidth: 2.5).padding(-4))
                    VStack(alignment: .leading, spacing: 1) { Text(s.held.name).font(serif(18, .medium)); Text("E or click").font(ui(11)).foregroundStyle(cream.opacity(0.7)) } }.modifier(Plaque()) } } }
        }.padding(20)
    }
}
struct Hex: Shape { func path(in r: CGRect) -> Path { Path { p in let k = r.height * 0.28; p.move(to: .init(x: r.midX, y: r.minY)); p.addLine(to: .init(x: r.maxX, y: k)); p.addLine(to: .init(x: r.maxX, y: r.maxY - k)); p.addLine(to: .init(x: r.midX, y: r.maxY)); p.addLine(to: .init(x: r.minX, y: r.maxY - k)); p.addLine(to: .init(x: r.minX, y: k)); p.closeSubpath() } } }
struct Panel<C: View>: View { @ObservedObject var s: AppState; let title: String, sub: String; @ViewBuilder var content: C
    var body: some View { VStack(alignment: .leading, spacing: 10) { Text(title).font(serif(36)); Text(sub).font(ui(14)).foregroundStyle(cream.opacity(0.75)).padding(.bottom, 10); content }.frame(width: 270).modifier(Plaque(pad: 26)) } }
struct Finish: View { @ObservedObject var s: AppState
    var body: some View { let l = LEVELS[s.index]
        Panel(s: s, title: fmt(s.result), sub: s.newBest ? "\(l.name): your best yet" : "\(l.name): best \(fmt(s.best[l.name] ?? s.result))") {
            Text(s.result <= l.par ? "Under par (\(fmt(l.par)))" : "Par is \(fmt(l.par))").font(ui(14, .semibold)).foregroundStyle(s.result <= l.par ? brass : cream).padding(.bottom, 8)
            if s.index + 1 < LEVELS.count { Button("Next level") { s.act(.next) }.buttonStyle(Choice(main: true)) }
            Button("Try again") { s.act(.restart) }.buttonStyle(Choice()); Button("All levels") { s.act(.menu) }.buttonStyle(Choice()) } }
}
struct Menu: View { @ObservedObject var s: AppState
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Terrazzo Run").font(serif(42)).padding(.bottom, 16)
                ScrollView { VStack(spacing: 2) { ForEach(LEVELS.indices, id: \.self) { i in let l = LEVELS[i], b = s.best[l.name]
                    Button { s.act(.select(i)) } label: { HStack { Text("\(i + 1)").font(ui(13)).monospacedDigit().frame(width: 24, alignment: .leading).opacity(0.6); Text(l.name).font(serif(17)); Spacer()
                        if let b { Text(fmt(b)).font(ui(13)).monospacedDigit().foregroundStyle(b <= l.par ? brass : cream.opacity(0.75)) } }
                        .padding(.vertical, 5).padding(.horizontal, 10).background(s.index == i ? cream.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle()) }.buttonStyle(.plain) } } }
                Text(LEVELS[s.index].hint).font(ui(13)).foregroundStyle(cream.opacity(0.8)).fixedSize(horizontal: false, vertical: true).padding(.vertical, 12)
                Button("Play") { s.act(.play) }.buttonStyle(Choice(main: true)).keyboardShortcut(.defaultAction)
                Divider().padding(.vertical, 14)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                    GridRow { Text("Marble"); Picker("", selection: $s.skin) { ForEach(SKINS.indices, id: \.self) { Text(SKINS[$0]) } }.labelsHidden() }
                    GridRow { Text("Detail"); Picker("", selection: $s.quality) { Text("Light").tag(0); Text("Medium").tag(1); Text("High").tag(2) }.pickerStyle(.segmented).labelsHidden() }
                    GridRow { Text("Mouse"); Slider(value: $s.sens, in: 0.3...2.5) }
                    GridRow { Text("Volume"); Slider(value: $s.sound, in: 0...1) }
                    GridRow { Text("Music"); Toggle("", isOn: $s.music).labelsHidden().toggleStyle(.switch).controlSize(.small) }
                }.font(ui(13))
            }.padding(.horizontal, 26).padding(.top, 34).padding(.bottom, 20).frame(width: 340).frame(maxHeight: .infinity).background(ink.opacity(0.84)).foregroundStyle(cream).tint(brass)
            Spacer()
        }
    }
}
