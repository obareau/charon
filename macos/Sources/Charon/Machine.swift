import SwiftUI

/// Fader vertical, comme VOLUME et DATA ENTRY sur le DX7.
/// Le bouton va là où l'on clique ; double-clic : valeur d'origine.
struct Fader: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let normal: Double

    private var fraction: Double { (value - range.lowerBound) / (range.upperBound - range.lowerBound) }
    private func set(_ f: Double) { value = range.lowerBound + min(1, max(0, f)) * (range.upperBound - range.lowerBound) }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { g in
                let travel = g.size.height - 16, y = 8 + travel * (1 - fraction)
                Canvas { ctx, size in
                    let mid = size.width / 2
                    for k in 0...10 {
                        let ty = 8 + travel * Double(k) / 10, w: CGFloat = k % 5 == 0 ? 8 : 5
                        for x in [mid - 22, mid + 22 - w] {
                            ctx.fill(Path(CGRect(x: x, y: ty - 0.5, width: w, height: 1)), with: .color(Color(hex: Theme.faint).opacity(0.7)))
                        }
                    }
                    ctx.fill(Path(roundedRect: CGRect(x: mid - 3, y: 3, width: 6, height: size.height - 6), cornerRadius: 3), with: .color(Color(hex: 0x120F0D)))
                    let cap = CGRect(x: mid - 13, y: y - 8, width: 26, height: 16)
                    ctx.fill(Path(roundedRect: cap.offsetBy(dx: 0, dy: 3), cornerRadius: 2), with: .color(.black.opacity(0.55)))
                    ctx.fill(Path(roundedRect: cap, cornerRadius: 2), with: .linearGradient(
                        Gradient(colors: [Color(hex: 0x6A625A), Color(hex: 0x2F2A26)]), startPoint: CGPoint(x: 0, y: cap.minY), endPoint: CGPoint(x: 0, y: cap.maxY)))
                    ctx.fill(Path(CGRect(x: cap.minX + 1, y: y - 1, width: cap.width - 2, height: 2)), with: .color(Color(hex: Theme.bright)))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { set(1 - ($0.location.y - 8) / travel) })
                .simultaneousGesture(TapGesture(count: 2).onEnded { value = normal })
            }
            Text(label).font(Theme.mono(8, .bold)).foregroundColor(Color(hex: Theme.section)).fixedSize()
        }
        .frame(width: 58)
        .help("\(label.capitalized) : \(Int(value.rounded())). Double-clic : \(Int(normal))")
        .accessibilityElement().accessibilityLabel(label.capitalized).accessibilityValue("\(Int(value.rounded()))")
        .accessibilityAdjustableAction { set(fraction + ($0 == .increment ? 0.05 : -0.05)) }
    }
}

/// Touche à membrane avec son voyant.
struct LampKey: View {
    let title: String, lit: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle().fill(Color(hex: lit ? 0xFF5A2A : 0x6B5F50)).frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Color(hex: 0x3A332C), lineWidth: 1))
                Text(title)
            }
        }
        .buttonStyle(KeyStyle())
        .accessibilityAddTraits(lit ? .isSelected : [])
    }
}

/// Une cartouche de voix, à la façon des ROM du DX7. L'étiquette est tramée d'après
/// le nom du fichier : la même bank garde toujours la même.
struct Cartridge<Label: View>: View {
    let seed: String?                                       // nil : la fente est vide
    @ViewBuilder let label: () -> Label

    var body: some View {
        HStack(spacing: 0) {
            if let seed {
                Art(seed: seed).equatable().frame(width: 54)
            }
            label().padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .background(Color(hex: seed == nil ? 0x1B1815 : 0xE4DAC6))
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .padding(.top, 7).padding(.horizontal, 7).padding(.bottom, 12)
        .background(Shell(loaded: seed != nil).equatable())
        .frame(height: 72)
        .contentShape(Rectangle())
    }

    private struct Shell: View, Equatable {
        let loaded: Bool
        var body: some View {
            Canvas { ctx, size in
                let box = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 4)
                guard loaded else {
                    ctx.fill(box, with: .color(Color(hex: 0x14110F)))
                    return ctx.stroke(box, with: .color(Color(hex: Theme.edge)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
                ctx.fill(box, with: .linearGradient(Gradient(colors: [Color(hex: 0x4B443D), Color(hex: 0x1E1A17)]),
                                                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                var pins = Path(), x: CGFloat = 16
                while x < size.width - 20 { pins.addRect(CGRect(x: x, y: size.height - 7, width: 4, height: 7)); x += 8 }
                ctx.fill(pins, with: .color(Color(hex: 0xC99A3B)))
            }
        }
    }

    private struct Art: View, Equatable {
        let seed: String
        var body: some View {
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: Theme.orange)))
                let motif = Motif(seed), dot: CGFloat = 2, cols = Int(size.width / dot), rows = Int(size.height / dot) + 1
                var p = Path()
                for r in 0..<rows { for c in 0..<cols where motif.dot(c, r, of: cols, rows) {
                    p.addRect(CGRect(x: CGFloat(c) * dot, y: CGFloat(r) * dot, width: dot, height: dot))
                } }
                ctx.fill(p, with: .color(Color(hex: 0x1C1916)))
            }
            .accessibilityHidden(true)
        }
    }
}

/// Les 32 places de la bank en construction : pleines ou vides.
struct Slots: View, Equatable {
    let filled: Int
    var body: some View {
        Canvas { ctx, size in
            let w = size.width / 16, h = size.height / 2
            for i in 0..<32 {
                let r = CGRect(x: CGFloat(i % 16) * w, y: CGFloat(i / 16) * h, width: w - 2, height: h - 2)
                if i < filled { ctx.fill(Path(r), with: .color(Color(hex: Theme.orange))) }
                ctx.stroke(Path(r.insetBy(dx: 0.5, dy: 0.5)), with: .color(Color(hex: filled > 0 ? 0x5C4B3A : Theme.edge)), lineWidth: 1)
            }
        }
        .accessibilityElement().accessibilityLabel("\(filled) voix sur 32")
    }
}
