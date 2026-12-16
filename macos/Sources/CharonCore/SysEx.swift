import Foundation

/// Le format SysEx DX7 / Volca FM — portage de `charon/sysex.py`.
/// Détail du format : `docs/format-sysex.md`.
public enum SysEx {
    public static let sox: UInt8 = 0xF0, eox: UInt8 = 0xF7, yamaha: UInt8 = 0x43
    public static let bulkSize = 4104, singleSize = 163
    public static let voicesPerBank = 32, packedSize = 128
    static let nameOffset = 118

    static let bulkHeader: [UInt8] = [sox, yamaha, 0x00, 0x09, 0x20, 0x00]

    /// Voix de remplissage : tous niveaux à zéro, elle n'émet rien.
    public static let emptyVoice = [UInt8](repeating: 0, count: nameOffset) + Array("INIT      ".utf8)

    /// Isole chaque F0…F7 ; ignore le rembourrage et un dernier message tronqué.
    public static func split(_ blob: [UInt8]) -> [Message] {
        var out: [Message] = [], i = 0
        while let start = blob[i...].firstIndex(of: sox),
              let end = blob[(start + 1)...].firstIndex(of: eox) {
            out.append(Message(raw: Array(blob[start...end]), index: out.count))
            i = end + 1
        }
        return out
    }

    /// Bloc couvert par la somme de contrôle ; nil si le format est inconnu.
    static func dataRange(_ msg: [UInt8]) -> Range<Int>? {
        switch msg.count {
        case bulkSize: return 6..<(6 + 4096)
        case singleSize: return 6..<(6 + 155)
        default: return nil
        }
    }

    /// Somme Yamaha : complément à deux du total, sur 7 bits.
    static func checksum<S: Sequence>(_ data: S) -> UInt8 where S.Element == UInt8 {
        UInt8((128 - (data.reduce(0) { $0 + Int($1) } & 0x7F)) & 0x7F)
    }

    /// Réécrit le canal (1-16) sans toucher au sous-statut ni aux données : la
    /// somme de contrôle ne couvre pas l'en-tête.
    public static func setChannel(_ msg: [UInt8], _ channel: Int) -> [UInt8] {
        precondition((1...16).contains(channel), "canal MIDI hors bornes (1-16)")
        guard msg.count > 2 else { return msg }
        var out = msg
        out[2] = (out[2] & 0xF0) | UInt8(channel - 1)
        return out
    }

    /// Les 32 voix compressées d'un bulk ; nil si ce n'en est pas un.
    public static func voices(_ bulk: [UInt8]) -> [[UInt8]]? {
        guard bulk.count == bulkSize else { return nil }
        return (0..<voicesPerBank).map { Array(bulk[(6 + $0 * packedSize)..<(6 + ($0 + 1) * packedSize)]) }
    }

    public static func name(ofPacked voice: [UInt8]) -> String {
        cleanName(voice[nameOffset..<(nameOffset + 10)])
    }

    static func cleanName(_ bytes: ArraySlice<UInt8>) -> String {
        var s = bytes.map { (32..<127).contains($0) ? $0 : 32 }
        while s.last == 32 { s.removeLast() }
        return s.isEmpty ? "(sans nom)" : String(decoding: s, as: UTF8.self)
    }

    /// Assemble une bank. Les voix sont recopiées telles quelles, jamais
    /// réencodées ; les emplacements libres reçoivent une voix muette.
    public static func buildBank(_ chosen: [[UInt8]], channel: Int = 1) -> [UInt8]? {
        guard chosen.count <= voicesPerBank, chosen.allSatisfy({ $0.count == packedSize }) else { return nil }
        let filler = Array(repeating: emptyVoice, count: voicesPerBank - chosen.count)
        let block = Array((chosen + filler).joined())
        return setChannel(bulkHeader + block + [checksum(block), eox], channel)
    }
}

/// Un message, et ce qu'on a pu en déduire.
public struct Message: Equatable {
    public let raw: [UInt8]
    public let index: Int

    public init(raw: [UInt8], index: Int = 0) {
        self.raw = raw
        self.index = index
    }

    public var isYamaha: Bool { raw.count >= 2 && raw[1] == SysEx.yamaha }
    public var isWellFormed: Bool { raw.count >= 2 && raw.first == SysEx.sox && raw.last == SysEx.eox }

    /// Canal annoncé, 1-16 — pour un message Yamaha seulement.
    public var channel: Int? { isYamaha && raw.count > 2 ? Int(raw[2] & 0x0F) + 1 : nil }

    public var isBank: Bool { raw.count == SysEx.bulkSize }

    /// Une autre machine peut émettre 163 octets : l'en-tête fait foi.
    public var isSingleVoice: Bool { raw.count == SysEx.singleSize && isYamaha && raw[3] == 0 }

    /// nil si la somme n'est pas calculable (format inconnu).
    public var checksumOK: Bool? {
        SysEx.dataRange(raw).map { SysEx.checksum(raw[$0]) == raw[raw.count - 2] }
    }

    public var formatName: String {
        switch raw.count {
        case SysEx.bulkSize: return "DX7 — bulk 32 voix"
        case SysEx.singleSize: return "DX7 — voix seule"
        default: return "brut (\(raw.count) o)"
        }
    }

    public var status: String {
        guard isWellFormed else { return "malformé" }
        switch checksumOK {
        case nil: return "non vérifiable"
        case true?: return "somme OK"
        case false?: return "SOMME FAUSSE"
        }
    }
}
