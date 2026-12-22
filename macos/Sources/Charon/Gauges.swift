import AppKit
import CharonCore
import CharonIO
import SwiftUI

/// Lit les niveaux du synthé trente fois par seconde, seulement tant qu'il sonne.
final class Gauges {
    private let audio: AudioOutput
    private let views = NSHashTable<NSView>.weakObjects()
    private var timer: Timer?, last = 0.0, quiet = 0
    /// Crête en dB, avec la retombée de l'aiguille ; −60 au repos.
    private(set) var level = -60.0
    /// 0…1 pour chaque opérateur, OP1 en premier.
    private(set) var operators = [Double](repeating: 0, count: 6)

    init(_ audio: AudioOutput) { self.audio = audio }

    func watch(_ view: NSView) { views.add(view) }

    func wake() {
        quiet = 0
        guard timer == nil else { return }
        last = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)               // aussi pendant qu'on glisse un fader
        timer = t
    }

    private static func db(_ x: Double) -> Double { x <= 0.001 ? -60 : 20 * log10(x) }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime, m = audio.synth.readMeters()
        let on = audio.isOpen
        level = max(on ? Self.db(m.peak) : -60, level - (now - last) * 45, -60)
        last = now
        operators = m.operators.map { on ? min(1, max(0, (Self.db($0) + 60) / 60)) : 0 }
        let silent = level <= -60 && operators.allSatisfy { $0 == 0 }
        quiet = silent ? quiet + 1 : 0
        views.allObjects.forEach { $0.needsDisplay = true }
        if quiet > 15 { timer?.invalidate(); timer = nil }
    }

    /// −60 dB à gauche, 0 à droite, le haut de l'échelle étalé.
    static func place(_ db: Double) -> Double { pow(max(0, min(1, (db + 60) / 60)), 1.8) }
}

/// Une vue AppKit redessinée par les cadrans, sans réveiller SwiftUI.
struct GaugeView: NSViewRepresentable {
    let gauges: Gauges
    let paint: (Gauges, CGRect) -> Void

    func makeNSView(context: Context) -> Drawing {
        let v = Drawing()
        gauges.watch(v)
        return v
    }
    func updateNSView(_ v: Drawing, context: Context) { v.view = self; v.needsDisplay = true }

    final class Drawing: NSView {
        var view: GaugeView?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) { if let view { view.paint(view.gauges, bounds) } }
    }
}

private func ink(_ s: String, _ size: CGFloat, _ color: Int) -> NSAttributedString {
    NSAttributedString(string: s, attributes: [.font: NSFont(name: "Menlo-Bold", size: size) ?? .boldSystemFont(ofSize: size),
                                               .foregroundColor: NSColor(hex: color)])
}

/// Vumètre à aiguille : le vrai niveau de la préécoute, avant le volume.
struct VUMeter: View {
    let gauges: Gauges
    private static let half = 0.66
    private static let marks: [(Double, String)] = [(-60, "60"), (-20, "20"), (-12, "12"), (-6, "6"), (0, "0")]

    var body: some View {
        GaugeView(gauges: gauges) { g, box in
            let w = box.width, h = box.height, c = NSPoint(x: w / 2, y: h * 1.1), radius = min(h * 0.86, w * 0.62)
            func at(_ x: Double, _ r: CGFloat) -> NSPoint {
                let a = (x * 2 - 1) * Self.half
                return NSPoint(x: c.x + r * sin(a), y: c.y - r * cos(a))
            }
            func line(_ from: NSPoint, _ to: NSPoint, _ width: CGFloat, _ color: Int) {
                let p = NSBezierPath()
                p.move(to: from); p.line(to: to); p.lineWidth = width
                NSColor(hex: color).setStroke(); p.stroke()
            }
            NSColor(hex: 0xEDE3CE).setFill(); box.fill()
            let hot = Gauges.place(-6)
            for k in 0..<40 {
                let x = Double(k) / 40, y = Double(k + 1) / 40
                line(at(x, radius), at(y, radius), y > hot ? 3 : 1.2, y > hot ? Theme.orange : 0x1C1916)
            }
            for (db, name) in Self.marks {
                let x = Gauges.place(db), color = db >= -6 ? Theme.orange : 0x1C1916
                line(at(x, radius), at(x, radius + 4), 1.2, color)
                let t = ink(name, 7.5, color), p = at(x, radius + 10)
                t.draw(at: NSPoint(x: p.x - t.size().width / 2, y: p.y - t.size().height / 2))
            }
            line(c, at(Gauges.place(g.level), radius + 5), 1.5, 0x1C1916)
            NSColor(hex: 0x1C1916).setFill(); NSRect(x: 0, y: h - 17, width: w, height: 17).fill()
            ink("NIVEAU", 8.5, Theme.bright).draw(at: NSPoint(x: 7, y: h - 14))
            let v = ink(g.level <= -60 ? "-∞" : "\(Int(g.level.rounded())) dB", 8.5, g.level > -6 ? 0xFF8A4A : Theme.faint)
            v.draw(at: NSPoint(x: w - 7 - v.size().width, y: h - 14))
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(hex: Theme.edge), lineWidth: 2))
        .help("Le niveau de la préécoute, en crête, avant le réglage de volume")
        .accessibilityElement().accessibilityLabel("Niveau de la préécoute")
    }
}

/// L'algorithme de la voix, comme sur le capot du DX7. Chaque opérateur se remplit
/// au niveau de son enveloppe : orange, il s'entend ; jaune, il en module un autre.
struct AlgorithmView: View {
    let voice: Voice?
    let gauges: Gauges

    var body: some View {
        GaugeView(gauges: gauges) { g, box in
            NSColor(hex: Theme.well).setFill(); box.fill()
            guard let voice else {
                let t = ink("ALGORITHME", 9, Theme.edge)
                return t.draw(at: NSPoint(x: box.midX - t.size().width / 2, y: box.midY - 6))
            }
            let algorithm = Algorithm.all[voice.algorithm - 1], places = algorithm.places
            let columns = (places.dropFirst().map(\.column).max() ?? 0) + 1
            let rows = (places.dropFirst().map(\.row).max() ?? 0) + 1
            let size = NSSize(width: 24, height: 19), foot: CGFloat = 13, left: CGFloat = 34
            let dx = min(38, (box.width - left - 14) / CGFloat(columns)), dy = min(30, (box.height - foot - 8) / CGFloat(rows))
            let x0 = left + (box.width - left - 14 - dx * CGFloat(columns)) / 2 + dx / 2
            let base = box.height - foot - size.height / 2 - (box.height - foot - 8 - dy * CGFloat(rows)) / 2 - (dy - size.height) / 2
            func center(_ op: Int) -> NSPoint {
                NSPoint(x: x0 + dx * CGFloat(places[op].column), y: base - dy * CGFloat(places[op].row))
            }
            func path(_ points: [NSPoint], _ color: Int, _ width: CGFloat = 1.5) {
                let p = NSBezierPath()
                p.move(to: points[0]); points.dropFirst().forEach { p.line(to: $0) }
                p.lineWidth = width; NSColor(hex: color).setStroke(); p.stroke()
            }
            let wire = 0x9A8F7E, half = size.height / 2
            for op in 1...6 {
                let to = center(op)
                for m in algorithm.modulators[op] {
                    let from = center(m), bend = to.y - half - (dy - size.height) / 2
                    path([from, NSPoint(x: from.x, y: bend), NSPoint(x: to.x, y: bend), to], wire)
                }
            }
            let bus = base + half + 5, feet = algorithm.carriers.map(center)
            feet.forEach { path([$0, NSPoint(x: $0.x, y: bus)], wire) }
            path([NSPoint(x: feet.map(\.x).min()!, y: bus), NSPoint(x: feet.map(\.x).max()!, y: bus)], wire)
            if voice.feedback > 0 {
                let from = center(algorithm.feedback.source), to = center(algorithm.feedback.target)
                let side = max(from.x, to.x) + size.width / 2 + 4
                path([NSPoint(x: from.x, y: from.y + half), NSPoint(x: from.x, y: from.y + half + 3), NSPoint(x: side, y: from.y + half + 3),
                      NSPoint(x: side, y: to.y - half - 3), NSPoint(x: to.x, y: to.y - half - 3), NSPoint(x: to.x, y: to.y - half)], Theme.section, 1)
            }
            for op in 1...6 {
                let c = center(op), r = NSRect(x: c.x - size.width / 2, y: c.y - half, width: size.width, height: size.height)
                let carrier = algorithm.carriers.contains(op), level = g.operators[op - 1]
                NSColor(hex: Theme.chassis).setFill(); r.fill()
                NSColor(hex: carrier ? Theme.orange : Theme.warn).setFill()
                NSRect(x: r.minX, y: r.maxY - r.height * level, width: r.width, height: r.height * level).fill()
                NSColor(hex: carrier ? Theme.orange : Theme.warn).setStroke()
                let p = NSBezierPath(rect: r.insetBy(dx: 0.75, dy: 0.75)); p.lineWidth = 1.5; p.stroke()
                let t = ink("\(op)", 10, level > 0.55 ? 0x1C1916 : Theme.bright)
                t.draw(at: NSPoint(x: c.x - t.size().width / 2, y: c.y - t.size().height / 2))
            }
            ink("ALG", 7.5, Theme.faint).draw(at: NSPoint(x: 7, y: 6))
            ink("\(voice.algorithm)", 15, Theme.bright).draw(at: NSPoint(x: 6, y: 14))
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(hex: Theme.edge), lineWidth: 2))
        .help("L'algorithme de la voix. En orange, les opérateurs qu'on entend ; en jaune, ceux qui les modulent. Chacun se remplit au niveau de son enveloppe")
        .accessibilityElement()
        .accessibilityLabel(voice.map { "Algorithme \($0.algorithm)" } ?? "Aucune voix")
    }
}
