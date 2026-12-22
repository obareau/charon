import CharonIO
import SwiftUI

/// La traversée, sur l'écran à points : le Mac à gauche, la machine à droite, et
/// Charon entre les deux. La barque est là où en sont vraiment les octets envoyés.
struct Crossing: View {
    let trip: Model.Trip

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !moving)) { time in
            Canvas { ctx, size in draw(ctx, size, moving ? time.date.timeIntervalSinceReferenceDate : 0) }
        }
        .background(Color(hex: Theme.lcd))
        .accessibilityElement()
        .accessibilityLabel(caption)
    }

    private var moving: Bool { if case .crossing = trip { return true }; return false }

    private var fraction: Double {
        switch trip {
        case .docked: return 0
        case .crossing(let job, _): return job.fraction
        case .arrived: return 1
        case .stranded(let f): return f
        }
    }

    private var caption: String {
        switch trip {
        case .docked: return "à quai"
        case .crossing(let job, _): return "\(Int(job.fraction * 100)) %"
        case .arrived(let n): return n == 1 ? "1 message passé" : "\(n) messages passés"
        case .stranded: return "traversée interrompue"
        }
    }

    private static let mac = """
    ##############
    #oooooooooooo#
    #o##o##oooooo#
    #oooooooooooo#
    #o####o###ooo#
    #oooooooooooo#
    #o##ooooooooo#
    ##############
    .....####.....
    ...########...
    """.split(separator: "\n").map(Array.init)

    private static let machine = """
    ##################
    #oooooooooooooooo#
    #o####oo#o#o#o##o#
    #o####oooooooo##o#
    #oooooooooooooooo#
    #o##############o#
    #o#o##o#o##o##o#o#
    #o#o##o#o##o##o#o#
    ##################
    """.split(separator: "\n").map(Array.init)

    /// « o » : évidé, pour que le décor ne passe pas au travers.
    private static let boat = """
    .........####...............
    ........######..........##..
    .......###oo###.........##..
    .......##oooo##.........##..
    .......###oo###.........##..
    ......##########........##..
    .....#############......##..
    .....################...##..
    ....###########..##########.
    ....############......######
    ....############........##..
    ...#############........##..
    ...#############.#####..##..
    ...#############.#ooo#..##..
    ...#############.#o#o#..##..
    ...#############.#ooo#..##..
    ############################
    #oooooooooooooooooooooooooo#
    .##########################.
    ..########################..
    ....####################....
    """.split(separator: "\n").map(Array.init)

    private static let bayer: [[Double]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        let dot: CGFloat = 2.5, cols = Int(size.width / dot), rows = Int(size.height / dot), water = rows - 10
        guard cols > 100, rows > 30 else { return }
        var ink = [Bool](repeating: false, count: cols * rows)
        func set(_ x: Int, _ y: Int, _ on: Bool) {
            if (0..<cols).contains(x) && (0..<rows).contains(y) { ink[y * cols + x] = on }
        }
        func dither(_ x: Int, _ y: Int, _ density: Double) -> Bool { density > (Self.bayer[y % 4][x % 4] + 0.5) / 16 }
        for x in 0..<cols {
            // les reliefs de l'autre monde, estompés vers le bas par la brume
            let u = Double(x), ridge = 11 + 4 * sin(u * 0.055 + 1) + 2.5 * sin(u * 0.13) + 1.5 * sin(u * 0.31)
            for y in 0..<water where Double(water - y) < ridge {
                set(x, y, dither(x, y, 0.34 * (Double(water - y) / ridge)))
            }
            // l'eau : elle ne bouge que pendant la traversée
            for y in 0..<(rows - water) {
                let wave = sin(u * 0.3 + t * 2.4 + Double(y) * 1.7) + 0.7 * sin(u * 0.11 - t * 1.4 + Double(y))
                set(x, water + y, dither(x, water + y, 0.26 + 0.24 * wave + (y == 0 ? 0.12 : 0)))
            }
        }
        // les deux quais
        for y in water - 2..<rows {
            for x in 0..<cols where x < 22 || x >= cols - 26 { set(x, y, y == water - 2 || (x + (y / 3) * 4) % 8 != 0 && y % 3 != 0) }
        }
        func sprite(_ s: [[Character]], _ x0: Int, _ y0: Int) {
            // un liseré vide détache l'objet du décor
            for (y, line) in s.enumerated() { for (x, c) in line.enumerated() where c != "." {
                for dy in -2...0 { for dx in -2...2 { set(x0 + x + dx, y0 + y + dy, false) } }
            } }
            for (y, line) in s.enumerated() { for (x, c) in line.enumerated() where c != "." { set(x0 + x, y0 + y, c == "#") } }
        }
        sprite(Self.mac, 4, water - 12)
        sprite(Self.machine, cols - 22, water - 11)
        let from = 23.0, to = Double(cols - 27 - 28), bob = moving && sin(t * 3) > 0 ? 1 : 0
        sprite(Self.boat, Int((from + (to - from) * fraction).rounded()), water - 17 + bob)
        var path = Path()
        for y in 0..<rows { for x in 0..<cols where ink[y * cols + x] {
            path.addRect(CGRect(x: CGFloat(x) * dot, y: CGFloat(y) * dot, width: dot - 0.4, height: dot - 0.4))
        } }
        ctx.fill(path, with: .color(Color(hex: Theme.lcdInk)))
        ctx.draw(Text(caption).font(Theme.lcdFont).foregroundColor(Color(hex: Theme.lcdInk)),
                 at: CGPoint(x: size.width / 2, y: 13))
    }
}
