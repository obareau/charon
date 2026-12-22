import Foundation

/// Réglages communs au moteur.
public enum FM {
    public static let rate = 44100.0
    /// Les enveloppes et le LFO avancent par blocs.
    public static let block = 64
    static let blocksPerSecond = rate / Double(block)
    static let unit = 16_777_216.0              // une octave (2^24), en hauteur comme en niveau
    /// Volume d'une porteuse dans le mélange : fixe, une voix faible s'entend faible.
    public static let carrierGain = 0.2
    static let silence = 0.000244140625         // 2^-12, soit −72 dB
}

/// Une note en train de sonner.
///
/// `render` est fait pour le fil audio : ni allocation, ni verrou. Toute la mémoire
/// est réservée à la création, qui, elle, se fait ailleurs.
/// Même calcul que `charon/fm.py`, qui rend la note d'un bloc.
public final class Note {
    /// Un opérateur : réglages résolus pour cette note, puis état courant.
    private struct Op {
        var rates = (0, 0, 0, 0), targets = (0, 0, 0, 0), firstLevelIsZero = false
        var scaling = 0
        var logFreq = 0.0, fixed = false, ampMod = 0.0
        var modulators: UInt8 = 0, isCarrier = false, takesFeedback = false

        var level = 0, stage = 0, target = 0, inc = 0, hold = 0, rising = false
        var phase = 0.0, step = 0.0, gain = 0.0, gainStep = 0.0, gainEnd = 0.0, out = 0.0
    }

    private let ops = UnsafeMutablePointer<Op>.allocate(capacity: 6)
    private let feedbackSource: Int, feedbackAmount: Double
    private var y0 = 0.0, y1 = 0.0

    private var pitch = 0.0, pitchStage = 0
    private let pitchTargets: (Double, Double, Double, Double)
    private let pitchSteps: (Double, Double, Double, Double), pitchIsFlat: Bool

    private var lfoPhase = 0.5, lfoCount = 0, lfoRandom = 0, blocks = 0
    private let lfoStep: Double, lfoWave: Int
    private let fadeWait: Double, fadeStep: Double
    private let vibrato: Double, tremolo: Double

    private var held = true, releasePending = false
    /// Niveau de la porteuse la plus forte à la fin du dernier bloc.
    public private(set) var loudness = 0.0
    /// Niveau d'un opérateur (0 = OP1) à la fin du dernier bloc.
    func operatorGain(_ i: Int) -> Double { ops[i].gainEnd }

    public init(voice: Voice, note played: Int, velocity: Int) {
        let note = played + voice.transpose - 24
        let algorithm = Algorithm.all[voice.algorithm - 1]
        feedbackSource = algorithm.feedback.source - 1
        feedbackAmount = voice.feedback == 0 ? 0 : pow(2, Double(voice.feedback - 9))

        for i in 0..<6 {
            let p = voice.operators[i]
            var op = Op()
            let out = Note.outLevel(p, note, velocity)
            func target(_ k: Int) -> Int {
                max(16, ((Note.scaleLevel(p.levels[k]) >> 1) << 6) + out - 4256) << 16
            }
            op.rates = (p.rates[0], p.rates[1], p.rates[2], p.rates[3])
            op.targets = (target(0), target(1), target(2), target(3))
            op.firstLevelIsZero = p.levels[0] == 0
            op.scaling = (p.rateScaling * min(31, max(0, Note.floorDiv(note, 3) - 7))) >> 3
            op.logFreq = Note.logFreq(p, note)
            op.fixed = p.fixed
            op.ampMod = voice.lfoAmpDepth == 0 ? 0 : Tables.ampModSens[p.ampModSens]
            op.modulators = algorithm.modulators[i + 1].reduce(0) { $0 | (1 << UInt8($1 - 1)) }
            op.isCarrier = algorithm.carriers.contains(i + 1)
            op.takesFeedback = voice.feedback != 0 && algorithm.feedback.target == i + 1
            Note.advance(&op, to: 0)
            (ops + i).initialize(to: op)
        }

        let unit = Double(FM.block) / (21.3 * FM.rate)
        let levels = voice.pitchLevels.map { Tables.pitchLevel[$0] / 32 }
        let steps = voice.pitchRates.map { Tables.pitchRate[$0] * unit }
        pitchTargets = (levels[0], levels[1], levels[2], levels[3])
        pitchSteps = (steps[0], steps[1], steps[2], steps[3])
        pitchIsFlat = Set(voice.pitchLevels).count == 1
        pitch = levels[3]

        lfoStep = Tables.lfoHz[voice.lfoSpeed] / FM.blocksPerSecond
        lfoWave = voice.lfoWave
        vibrato = Double((voice.lfoPitchDepth * 165) >> 6) / 256 * Tables.pitchModSens[voice.pitchModSens] / 256
        tremolo = Double((voice.lfoAmpDepth * 165) >> 6) / 256
        if voice.lfoDelay == 0 {
            (fadeWait, fadeStep) = (-1, .infinity)
        } else {
            let d = 99 - voice.lfoDelay
            let a = (16 + (d & 15)) << (1 + (d >> 4))
            let u = 25190424 / FM.blocksPerSecond / 4294967296
            fadeWait = (0.5 / (u * Double(a))).rounded(.up)      // silence, puis montée
            fadeStep = u * Double(max(0x80, a & 0xFF80)) * 2
        }
    }

    deinit {
        ops.deinitialize(count: 6)
        ops.deallocate()
    }

    /// Relâche la touche, au début du prochain bloc.
    public func release() { releasePending = true }

    /// Relâchée et éteinte : elle ne produira plus rien d'audible.
    public var isFinished: Bool {
        guard !held, loudness < FM.silence else { return false }
        for i in 0..<6 where ops[i].isCarrier && ops[i].stage < 4 && ops[i].rising { return false }
        return true
    }

    /// Ajoute un bloc de `FM.block` échantillons à `output`, sans le borner.
    public func render(into output: UnsafeMutablePointer<Double>) {
        let released = releasePending && held
        if released { held = false }

        // ── LFO ──
        blocks += 1
        // recalculée, pas accumulée : aucune dérive sur une note longue
        lfoPhase = 0.5 + lfoStep * Double(blocks)
        let wave = lfo()
        let fade = fadeStep == .infinity ? 1 : min(1, max(0, (Double(blocks) - fadeWait) * fadeStep))
        let bend = pitchEnvelope(released) + vibrato * fade * (2 * wave - 1)
        let dip = tremolo * fade * (1 - wave)

        // ── enveloppes ──
        loudness = 0
        for i in 0..<6 {
            let op = ops + i
            Note.step(&op.pointee, held: held, released: released)
            var level = Double(op.pointee.level)
            if op.pointee.ampMod != 0 {
                level *= max(0, 1 - exp(dip * op.pointee.ampMod * 64 * 0.07 + 12.2) / FM.unit)
            }
            let gain = exp2(level / FM.unit - 14)
            op.pointee.gain = op.pointee.gainEnd
            op.pointee.gainStep = (gain - op.pointee.gain) / Double(FM.block)
            op.pointee.gainEnd = gain
            op.pointee.step = exp2(op.pointee.logFreq + (op.pointee.fixed ? 0 : bend)) / FM.rate
            if op.pointee.isCarrier { loudness = max(loudness, gain) }
        }

        // ── opérateurs, de OP6 à OP1 : un modulateur précède toujours sa cible ──
        for n in 0..<FM.block {
            var mix = 0.0
            for i in stride(from: 5, through: 0, by: -1) {
                let op = ops + i
                var mod = op.pointee.takesFeedback ? (y0 + y1) * feedbackAmount : 0
                var sources = op.pointee.modulators
                while sources != 0 {
                    mod += ops[sources.trailingZeroBitCount].out
                    sources &= sources - 1
                }
                let gain = op.pointee.gain + op.pointee.gainStep * Double(n + 1)
                op.pointee.out = sin(2 * .pi * (op.pointee.phase + mod)) * gain
                op.pointee.phase += op.pointee.step
                if op.pointee.isCarrier { mix += op.pointee.out }
            }
            y0 = y1
            y1 = ops[feedbackSource].out
            output[n] += mix * FM.carrierGain
        }
    }

    // MARK: - Modulations lentes

    private func lfo() -> Double {
        let p = lfoPhase - lfoPhase.rounded(.down)
        func wrap(_ x: Double) -> Double { x - x.rounded(.down) }
        switch lfoWave {
        case 0: return 1 - abs(2 * p - 1)
        case 1: return wrap(0.5 - p)
        case 2: return wrap(p + 0.5)
        case 3: return p < 0.5 ? 1 : 0
        case 4: return 0.5 + 0.5 * sin(2 * .pi * p)
        default:                                            // échantillonné-bloqué
            while lfoCount < Int(lfoPhase) {
                lfoRandom = (lfoRandom * 179 + 17) & 0xFF
                lfoCount += 1
            }
            return Double((lfoRandom ^ 0x80) + 1) / 256
        }
    }

    private func pitchEnvelope(_ released: Bool) -> Double {
        if pitchIsFlat { return pitch }
        if released { pitchStage = 3 }
        if pitchStage < 3 || (pitchStage == 3 && !held) {
            let target = Note.pick(pitchTargets, pitchStage), step = Note.pick(pitchSteps, pitchStage)
            if abs(target - pitch) <= step {
                pitch = target
                pitchStage += 1
            } else {
                pitch += target > pitch ? step : -step
            }
        }
        return pitch
    }

    // MARK: - Enveloppe d'un opérateur

    private static func advance(_ op: inout Op, to stage: Int) {
        op.stage = stage
        guard stage < 4 else { return }
        let rate = pick(op.rates, stage)
        op.target = pick(op.targets, stage)
        op.rising = op.target > op.level
        let q = min(63, ((rate * 41) >> 6) + op.scaling)
        op.inc = (4 + (q & 3)) << (8 + (q >> 2))
        op.hold = 0
        let fromNothing = stage == 0 && op.firstLevelIsZero
        if op.target == op.level || fromNothing {           // palier : on attend
            let r = min(99, rate + op.scaling)
            op.hold = r < 77 ? Tables.hold[r] : 20 * (99 - r)
            if r < 77 && fromNothing { op.hold /= 20 }
        }
    }

    private static func step(_ op: inout Op, held: Bool, released: Bool) {
        if released { advance(&op, to: 3) }
        if op.hold > 0 {
            op.hold -= FM.block
            if op.hold <= 0 {
                op.hold = 0
                advance(&op, to: op.stage + 1)
            }
        }
        guard op.hold == 0, op.stage < 3 || (op.stage == 3 && !held) else { return }
        let done: Bool
        if op.rising {
            op.level = max(op.level, 1716 << 16)
            op.level += (((17 << 24) - op.level) >> 24) * op.inc
            done = op.level >= op.target
        } else {
            op.level -= op.inc
            done = op.level <= op.target
        }
        if done {
            op.level = op.target
            advance(&op, to: op.stage + 1)
        }
    }

    // MARK: - Mises à l'échelle

    @inline(__always)
    private static func pick<T>(_ t: (T, T, T, T), _ i: Int) -> T {
        switch i { case 0: return t.0; case 1: return t.1; case 2: return t.2; default: return t.3 }
    }

    private static func floorDiv(_ a: Int, _ b: Int) -> Int { Int((Double(a) / Double(b)).rounded(.down)) }

    private static func scaleLevel(_ level: Int) -> Int {
        level >= 20 ? 28 + level : Tables.lowLevels[level]
    }

    /// Courbes 0-3 : −LIN, −EXP, +EXP, +LIN.
    private static func curve(_ group: Int, _ depth: Int, _ kind: Int) -> Int {
        let s = kind == 0 || kind == 3
            ? (group * depth * 329) >> 12
            : (Tables.expScale[min(group, 32)] * depth * 329) >> 15
        return kind < 2 ? -s : s
    }

    private static func outLevel(_ p: Voice.Operator, _ note: Int, _ velocity: Int) -> Int {
        let offset = note - p.breakPoint - 17
        let keyboard = offset >= 0
            ? curve((offset + 1) / 3, p.rightDepth, p.rightCurve)
            : curve((1 - offset) / 3, p.leftDepth, p.leftCurve)
        let level = min(127, scaleLevel(p.outputLevel) + keyboard) << 5
        let vel = Tables.velocity[min(127, max(0, velocity)) >> 1] - 239
        return max(0, level + (((p.velocitySens * vel + 7) >> 3) << 4))
    }

    /// Hauteur de l'opérateur, en log2(Hz).
    private static func logFreq(_ p: Voice.Operator, _ note: Int) -> Double {
        if p.fixed {
            return log2(10) * (Double(p.coarse & 3) + Double(p.fine) / 100)
                + Double(max(0, p.detune - 7)) * 13457 / FM.unit
        }
        var f = log2(440) + Double(note - 69) / 12
        f += 0.0209 * exp(-0.396 * f) / 7 * f * Double(p.detune - 7)
        return f + log2(p.coarse == 0 ? 0.5 : Double(p.coarse)) + log2(1 + Double(p.fine) / 100)
    }
}
