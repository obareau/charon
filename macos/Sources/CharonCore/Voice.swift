/// Les paramètres d'une voix DX7, lus pour l'oreille seulement : il n'existe
/// volontairement aucun chemin retour vers des octets.
public struct Voice: Equatable {
    public struct Operator: Equatable {
        var rates: [Int], levels: [Int]
        var breakPoint: Int, leftDepth: Int, rightDepth: Int, leftCurve: Int, rightCurve: Int
        var rateScaling: Int, ampModSens: Int, velocitySens: Int, outputLevel: Int
        var fixed: Bool, coarse: Int, fine: Int
        var detune: Int                         // 0-14, 7 = juste
    }

    public let name: String
    /// `operators[0]` est OP1.
    public let operators: [Operator]
    let pitchRates: [Int], pitchLevels: [Int]
    /// 1-32, comme sur la machine.
    public let algorithm: Int
    public let feedback: Int
    let lfoSpeed: Int, lfoDelay: Int, lfoPitchDepth: Int, lfoAmpDepth: Int, lfoWave: Int
    let pitchModSens: Int
    let transpose: Int                          // 24 = aucune

    /// Aucune porteuse n'a de niveau : c'est le cas des voix de remplissage.
    public var isMute: Bool {
        Algorithm.all[algorithm - 1].carriers.allSatisfy {
            operators[$0 - 1].outputLevel == 0 || operators[$0 - 1].levels.allSatisfy { $0 == 0 }
        }
    }

    /// Une voix de bank (128 octets compressés).
    public init?(packed p: [UInt8]) {
        guard p.count == SysEx.packedSize else { return nil }
        // une bank abîmée doit sonner faux, pas planter : tout est borné
        func v(_ i: Int, _ top: Int = 99) -> Int { min(Int(p[i]), top) }
        func bits(_ i: Int, _ shift: Int, _ mask: Int) -> Int { (Int(p[i]) >> shift) & mask }

        operators = (0..<6).reversed().map { n in           // OP6 vient en premier
            let o = n * 17
            return Operator(
                rates: (0..<4).map { v(o + $0) }, levels: (4..<8).map { v(o + $0) },
                breakPoint: v(o + 8), leftDepth: v(o + 9), rightDepth: v(o + 10),
                leftCurve: bits(o + 11, 0, 3), rightCurve: bits(o + 11, 2, 3),
                rateScaling: bits(o + 12, 0, 7),
                ampModSens: bits(o + 13, 0, 3), velocitySens: bits(o + 13, 2, 7),
                outputLevel: v(o + 14),
                fixed: bits(o + 15, 0, 1) == 1, coarse: bits(o + 15, 1, 31), fine: v(o + 16),
                detune: min(bits(o + 12, 3, 15), 14))
        }
        pitchRates = (102..<106).map { v($0) }
        pitchLevels = (106..<110).map { v($0) }
        algorithm = bits(110, 0, 31) + 1
        feedback = bits(111, 0, 7)
        (lfoSpeed, lfoDelay, lfoPitchDepth, lfoAmpDepth) = (v(112), v(113), v(114), v(115))
        lfoWave = min(bits(116, 1, 7), 5)
        pitchModSens = bits(116, 4, 7)
        transpose = v(117, 48)
        name = SysEx.name(ofPacked: p)
    }

    /// Un message « voix seule » (163 octets, paramètres non compressés).
    public init?(single message: Message) {
        guard message.isSingleVoice else { return nil }
        let d = Array(message.raw[6..<(6 + 155)])
        func v(_ i: Int, _ top: Int = 99) -> Int { min(Int(d[i]), top) }

        operators = (0..<6).reversed().map { n in
            let o = n * 21
            return Operator(
                rates: (0..<4).map { v(o + $0) }, levels: (4..<8).map { v(o + $0) },
                breakPoint: v(o + 8), leftDepth: v(o + 9), rightDepth: v(o + 10),
                leftCurve: Int(d[o + 11] & 3), rightCurve: Int(d[o + 12] & 3),
                rateScaling: v(o + 13, 7),
                ampModSens: Int(d[o + 14] & 3), velocitySens: v(o + 15, 7),
                outputLevel: v(o + 16),
                fixed: d[o + 17] & 1 == 1, coarse: Int(d[o + 18] & 31), fine: v(o + 19),
                detune: v(o + 20, 14))
        }
        pitchRates = (126..<130).map { v($0) }
        pitchLevels = (130..<134).map { v($0) }
        algorithm = v(134, 31) + 1
        feedback = v(135, 7)
        (lfoSpeed, lfoDelay, lfoPitchDepth, lfoAmpDepth) = (v(137), v(138), v(139), v(140))
        lfoWave = v(142, 5)
        pitchModSens = v(143, 7)
        transpose = v(144, 48)
        name = SysEx.cleanName(d[145..<155])
    }
}
