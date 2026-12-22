import Foundation
import os

/// Polyphonie temps réel : l'interface dépose des ordres, le fil audio les exécute.
///
/// Le fil audio n'attend jamais. Il *tente* le verrou ; si l'interface l'occupe, il
/// prend les ordres au bloc suivant, 1,5 ms plus tard. Il ne libère pas non plus de
/// mémoire : une note finie part dans une corbeille que l'interface vide.
public final class Synth: @unchecked Sendable {
    public static let polyphony = 16
    private static let slotCount = 24                   // de la marge pour les fondus
    private static let commandCount = 128
    private static let cutBlocks = 7                    // ~10 ms : couper net ferait un clic
    private static let maxTail = Int(4 * FM.blocksPerSecond)

    private enum Command {
        case on(Unmanaged<Note>, key: Int, holdBlocks: Int)
        case off(key: Int)
        case cutAll
    }

    private struct Slot {
        var note: Unmanaged<Note>?
        var key = 0, age = 0
        var holdBlocks = -1                             // −1 : tant que la touche est tenue
        var held = false, tail = 0
        var cut = 0                                     // blocs de fondu restants, 0 = aucun
        var dead = false
    }

    // partagé, sous verrou
    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private let commands = UnsafeMutablePointer<Command>.allocate(capacity: commandCount)
    private var pending = 0
    private let trash = UnsafeMutablePointer<Unmanaged<Note>>.allocate(capacity: slotCount)
    private var trashed = 0

    // au fil audio seulement
    private let slots = UnsafeMutablePointer<Slot>.allocate(capacity: slotCount)
    private let noteBuffer = UnsafeMutablePointer<Double>.allocate(capacity: FM.block)
    private let mix = UnsafeMutablePointer<Double>.allocate(capacity: FM.block)
    private var position = FM.block, age = 0, gain = 1.0

    /// Ce qui s'affiche : crête et niveaux des opérateurs de la note la plus récente.
    private let gains = UnsafeMutablePointer<Double>.allocate(capacity: 6)          // fil audio
    private let shownGains = UnsafeMutablePointer<Double>.allocate(capacity: 6)     // sous verrou
    private var blockPeak = 0.0, shownPeak = 0.0

    /// Nombre de notes en cours et blocs de silence écoulés, écrits sous verrou.
    private var sounding = 0, quietBlocks = 0

    public init() {
        lock.initialize(to: os_unfair_lock())
        slots.initialize(repeating: Slot(), count: Self.slotCount)
        noteBuffer.initialize(repeating: 0, count: FM.block)
        mix.initialize(repeating: 0, count: FM.block)
        gains.initialize(repeating: 0, count: 6)
        shownGains.initialize(repeating: 0, count: 6)
    }

    /// À ne détruire qu'une fois la sortie audio arrêtée.
    deinit {
        for i in 0..<pending { if case .on(let n, _, _) = commands[i] { n.release() } }
        for i in 0..<trashed { trash[i].release() }
        for i in 0..<Self.slotCount { slots[i].note?.release() }
        lock.deallocate(); commands.deallocate(); trash.deallocate()
        slots.deallocate(); noteBuffer.deallocate(); mix.deallocate()
        gains.deallocate(); shownGains.deallocate()
    }

    // MARK: - Côté interface

    /// Joue une note. `key` l'identifie pour `noteOff` ; avec `hold`, elle se
    /// relâche seule après ce délai. `cutOthers` fait taire ce qui sonne déjà.
    public func noteOn(_ voice: Voice, note: Int, velocity: Int, key: Int,
                       hold: Double? = nil, cutOthers: Bool = false) {
        let n = Unmanaged.passRetained(Note(voice: voice, note: note, velocity: velocity))
        let blocks = hold.map { max(1, Int(($0 * FM.blocksPerSecond).rounded())) } ?? -1
        if cutOthers { post(.cutAll) }
        if !post(.on(n, key: key, holdBlocks: blocks)) { n.release() }
    }

    public func noteOff(key: Int) { post(.off(key: key)) }

    /// Fait taire toutes les notes, en 10 ms.
    public func stop() { post(.cutAll) }

    /// Secondes écoulées sans rien à jouer ; 0 si une note sonne ou attend.
    public var idleSeconds: Double {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return pending > 0 || sounding > 0 ? 0 : Double(quietBlocks) / FM.blocksPerSecond
    }

    /// Pour les cadrans. `peak` : crête depuis la dernière lecture, avant le volume ;
    /// `operators` : niveau des six opérateurs, OP1 en premier. Un seul lecteur.
    public func readMeters() -> (peak: Double, operators: [Double]) {
        os_unfair_lock_lock(lock)
        let peak = shownPeak
        shownPeak = 0
        var gains = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
        withUnsafeMutableBytes(of: &gains) { $0.copyMemory(from: UnsafeRawBufferPointer(start: shownGains, count: 48)) }
        os_unfair_lock_unlock(lock)
        return (peak, [gains.0, gains.1, gains.2, gains.3, gains.4, gains.5])
    }

    @discardableResult
    private func post(_ command: Command) -> Bool {
        os_unfair_lock_lock(lock)
        let accepted = pending < Self.commandCount
        if accepted {
            (commands + pending).initialize(to: command)
            pending += 1
        }
        let finished = (0..<trashed).map { trash[$0] }
        trashed = 0
        os_unfair_lock_unlock(lock)
        finished.forEach { $0.release() }
        return accepted
    }

    // MARK: - Côté audio

    /// Remplit `output` ; n'importe quelle longueur.
    public func render(into output: UnsafeMutablePointer<Float>, frames: Int) {
        for i in 0..<frames {
            if position == FM.block {
                renderBlock()
                position = 0
            }
            output[i] = Float(mix[position])
            position += 1
        }
    }

    private func renderBlock() {
        if os_unfair_lock_trylock(lock) {
            for i in 0..<pending { execute(commands[i]) }
            pending = 0
            var active = 0
            for i in 0..<Self.slotCount where slots[i].note != nil {
                if slots[i].dead {
                    guard trashed < Self.slotCount else { continue }
                    trash[trashed] = slots[i].note!
                    trashed += 1
                    slots[i] = Slot()
                } else {
                    active += 1
                }
            }
            sounding = active
            shownPeak = max(shownPeak, blockPeak)
            blockPeak = 0
            shownGains.update(from: gains, count: 6)
            quietBlocks = active > 0 ? 0 : quietBlocks + 1
            os_unfair_lock_unlock(lock)
        }

        mix.update(repeating: 0, count: FM.block)
        for i in 0..<Self.slotCount where slots[i].note != nil && !slots[i].dead { play(slots + i) }
        limit()
        watch()
    }

    private func watch() {
        for n in 0..<FM.block { blockPeak = max(blockPeak, abs(mix[n])) }
        var newest = -1
        for i in 0..<Self.slotCount where slots[i].note != nil && !slots[i].dead {
            if newest < 0 || slots[i].age > slots[newest].age { newest = i }
        }
        guard newest >= 0 else { return gains.update(repeating: 0, count: 6) }
        slots[newest].note!._withUnsafeGuaranteedRef { note in
            for i in 0..<6 { gains[i] = note.operatorGain(i) }
        }
    }

    private func play(_ slot: UnsafeMutablePointer<Slot>) {
        slot.pointee.note!._withUnsafeGuaranteedRef { note in
            if slot.pointee.held && slot.pointee.holdBlocks == 0 {
                note.release()
                slot.pointee.held = false
            }
            if slot.pointee.holdBlocks > 0 { slot.pointee.holdBlocks -= 1 }

            noteBuffer.update(repeating: 0, count: FM.block)
            note.render(into: noteBuffer)

            if slot.pointee.cut > 0 {
                let total = Double(Self.cutBlocks * FM.block)
                let left = Double(slot.pointee.cut * FM.block)
                for n in 0..<FM.block { mix[n] += noteBuffer[n] * (left - Double(n + 1)) / total }
                slot.pointee.cut -= 1
                if slot.pointee.cut == 0 { slot.pointee.dead = true }
                return
            }
            for n in 0..<FM.block { mix[n] += noteBuffer[n] }

            if !slot.pointee.held {
                slot.pointee.tail += 1
                if note.isFinished || slot.pointee.tail > Self.maxTail {
                    slot.pointee.cut = Self.cutBlocks
                }
            }
        }
    }

    private func execute(_ command: Command) {
        switch command {
        case .on(let note, let key, let holdBlocks):
            release(key: key)                           // même touche rejouée
            makeRoom()
            guard let i = (0..<Self.slotCount).first(where: { slots[$0].note == nil }) else {
                // inatteignable en pratique : on perd la note plutôt que d'attendre
                if trashed < Self.slotCount { trash[trashed] = note; trashed += 1 }
                return
            }
            age += 1
            slots[i] = Slot(note: note, key: key, age: age, holdBlocks: holdBlocks, held: true)
        case .off(let key):
            release(key: key)
        case .cutAll:
            for i in 0..<Self.slotCount { cut(i) }
        }
    }

    private func release(key: Int) {
        for i in 0..<Self.slotCount where slots[i].held && slots[i].key == key {
            slots[i].note?._withUnsafeGuaranteedRef { $0.release() }
            slots[i].held = false
        }
    }

    private func cut(_ i: Int) {
        if slots[i].note != nil && !slots[i].dead && slots[i].cut == 0 { slots[i].cut = Self.cutBlocks }
    }

    /// Au-delà de 16 notes, la plus ancienne s'efface.
    private func makeRoom() {
        var count = 0, oldest = -1
        for i in 0..<Self.slotCount where slots[i].note != nil && slots[i].cut == 0 && !slots[i].dead {
            count += 1
            if oldest < 0 || slots[i].age < slots[oldest].age { oldest = i }
        }
        if count >= Self.polyphony { cut(oldest) }
    }

    /// Rabat le volume quand plusieurs notes satureraient, et le rend en ~0,3 s.
    private func limit() {
        var peak = 0.0
        for n in 0..<FM.block { peak = max(peak, abs(mix[n])) }
        let wanted = peak * gain > 0.9 ? 0.9 / peak : min(1, gain * 1.01, peak > 0 ? 0.9 / peak : 1)
        for n in 0..<FM.block {
            let g = gain + (wanted - gain) * Double(n + 1) / Double(FM.block)
            mix[n] = min(1, max(-1, mix[n] * g))
        }
        gain = wanted
    }
}
