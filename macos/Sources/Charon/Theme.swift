import AppKit
import CoreText
import SwiftUI

/// Palette DX7 (1983) : châssis brun, membrane beige, LCD vert-jaune, accent orange.
/// Les mêmes valeurs que la version Python (`STYLE_TEMPLATE` dans app.py).
enum Theme {
    static let chassis = 0x2B2724, panel = 0x322D28, well = 0x211E1B, edge = 0x554D43
    static let ink = 0xCFC6B6, bright = 0xEFE7D6, faint = 0x9A8F7E, section = 0xC08A4A
    static let key = 0xC6BCA8, orange = 0xC2551F, amber = 0x4E3418
    static let lcd = 0xA9BE55, lcdInk = 0x23300F
    static let ok = 0x9BC24A, warn = 0xE3A72C, bad = 0xFF6B4A

    static func mono(_ size: CGFloat = 12, _ weight: Font.Weight = .regular) -> Font {
        .custom("Menlo", size: size).weight(weight)
    }

    /// Police de l'écran, embarquée ; sans elle on retombe sur Menlo, lisible.
    static let lcdFont = lcd(13), lcdLarge = lcd(22)

    private static func lcd(_ size: CGFloat) -> Font {
        dots ? .custom("DotGothic16-Regular", size: size) : mono(size - 1)
    }

    private static let dots: Bool = {
        if let url = Bundle.main.url(forResource: "DotGothic16-Regular", withExtension: "ttf"),
           CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) {
            return true
        }
        return false
    }()
}

extension Color {
    init(hex: Int) { self.init(nsColor: NSColor(hex: hex)) }
}

extension NSColor {
    convenience init(hex: Int) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Touche à membrane : beige, liseré bas qui la bombe. Orange pour l'action principale.
struct KeyStyle: ButtonStyle {
    var main = false

    private struct Cap: View {
        let configuration: ButtonStyleConfiguration, main: Bool
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let face = enabled ? (main ? Theme.orange : Theme.key) : 0x4A443D
            let rim = enabled ? (main ? 0x6E2E0C : 0x7C7260) : 0x3D372F
            configuration.label
                .font(Theme.mono(11, main ? .bold : .semibold))
                .lineLimit(1)
                .foregroundColor(Color(hex: enabled ? (main ? 0xFFF1E2 : Theme.chassis) : 0x7A7264))
                .padding(.horizontal, 13).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color(hex: face)))
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.white.opacity(enabled && !configuration.isPressed ? 0.35 : 0)).frame(height: 1).padding(.horizontal, 2)
                }
                .background(RoundedRectangle(cornerRadius: 3).fill(Color(hex: rim))
                    .offset(y: configuration.isPressed ? 0 : 3))
                .offset(y: configuration.isPressed ? 2 : 0)
                .contentShape(Rectangle())
        }
    }

    func makeBody(configuration: Configuration) -> some View { Cap(configuration: configuration, main: main) }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(Theme.mono(10, .bold)).foregroundColor(Color(hex: Theme.section)).fixedSize()
    }
}

struct Faint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(Theme.mono(11)).foregroundColor(Color(hex: Theme.faint)) }
}
