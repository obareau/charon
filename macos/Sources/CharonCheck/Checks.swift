import CharonCore
import CharonIO
import CoreMIDI
import Foundation

func expect(_ ok: Bool, _ what: String) {
    if !ok { fail("ÉCHEC : \(what)") }
    print("✓ \(what)")
}

/// Compte les allocations du fil courant, par le crochet de malloc.
private var watched: pthread_t?
private var allocations = 0
private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
private func countingAllocations(_ body: () -> Void) -> Int {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return -1 }
    let hook = symbol.assumingMemoryBound(to: Logger?.self)
    watched = pthread_self()
    allocations = 0
    hook.pointee = { _, _, _, _, _, _ in if pthread_equal(pthread_self(), watched) != 0 { allocations += 1 } }
    body()
    hook.pointee = nil
    return allocations
}

func firstVoice(_ messages: [Message]) -> Voice {
    guard let p = messages.first.flatMap({ SysEx.voices($0.raw) })?.first,
          let v = Voice(packed: p) else { fail("bank attendue") }
    return v
}

/// Tire `frames` échantillons par paquets irréguliers, comme un vrai périphérique.
private func pull(_ s: Synth, _ frames: Int, sizes: [Int] = [512]) -> [Float] {
    var out = [Float](repeating: 0, count: frames), at = 0, k = 0
    out.withUnsafeMutableBufferPointer { b in
        while at < frames {
            let n = min(sizes[k % sizes.count], frames - at)
            s.render(into: b.baseAddress! + at, frames: n)
            at += n
            k += 1
        }
    }
    return out
}

func checkSynth(_ messages: [Message]) {
    let voice = firstVoice(messages), second = Int(FM.rate)
    do {
        for (n, a) in Algorithm.all.enumerated() {
            let p = a.places
            for i in 1...6 {
                for j in 1...6 where j != i && p[i].row == p[j].row && abs(p[i].column - p[j].column) < 0.99 {
                    fail("ÉCHEC : algorithme \(n + 1), OP\(i) et OP\(j) se recouvrent")
                }
                for m in a.modulators[i] where p[m].row <= p[i].row { fail("ÉCHEC : algorithme \(n + 1), OP\(m) sous sa cible") }
            }
        }
        expect(true, "les 32 algorithmes se dessinent sans recouvrement")
    }
    do {
        let s = Synth()
        _ = pull(s, 1000)
        expect(s.readMeters().peak == 0, "cadrans au repos : rien")
        s.noteOn(voice, note: 60, velocity: 100, key: 60)
        let top = Double(pull(s, second / 4).reduce(0) { max($0, abs($1)) })
        let m = s.readMeters()
        expect(abs(m.peak - top) < 0.05 && m.operators.contains { $0 > 0.01 }, "la crête lue est celle du son (\(m.peak), \(top))")
        s.stop()
        _ = pull(s, second / 4); _ = s.readMeters(); _ = pull(s, 1000)
        let rest = s.readMeters()
        expect(rest.peak == 0 && rest.operators.allSatisfy { $0 == 0 }, "et tout retombe à zéro")
    }
    func peak<S: Sequence>(_ x: S) -> Float where S.Element == Float { x.reduce(0) { max($0, abs($1)) } }
    func jump(_ x: [Float]) -> Float { zip(x, x.dropFirst()).reduce(0) { max($0, abs($1.1 - $1.0)) } }

    do {
        // assez doux pour que le limiteur n'intervienne pas : il a son propre essai
        let s = Synth(), held = 300, soft = 12
        s.noteOn(voice, note: 60, velocity: soft, key: 60, hold: Double(held * FM.block) / FM.rate)
        let got = pull(s, 500 * FM.block, sizes: [512, 1, 63, 471, 64, 1024])
        let want = samples(voice, note: 60, velocity: soft, held: held, tail: 200)
        let top = want.reduce(0) { max($0, abs($1)) }
        expect(top > 0.1 && top < 0.9, "essai sous le limiteur (crête \(top))")
        let gap = zip(got, want).prefix(400 * FM.block).reduce(0) { max($0, abs(Double($1.0) - $1.1)) }
        expect(gap < 1e-3, "une note jouée = la note calculée (écart \(gap))")
    }
    do {
        let s = Synth()
        s.noteOn(voice, note: 60, velocity: 100, key: 60, hold: 0.5)
        let want = samples(voice, note: 60, velocity: 100, held: 345, tail: 0)
        let top = want.reduce(0) { max($0, abs($1)) }, got = peak(pull(s, second / 2))
        expect(top > 0.9 && got > 0.8 && got < 1, "le limiteur rabat \(top) à \(got)")
    }
    do {
        let s = Synth()
        s.noteOn(voice, note: 60, velocity: 100, key: 60)
        _ = pull(s, second)
        expect(peak(pull(s, second / 10)) > 0.02, "la note dure tant que la touche est tenue")
        s.noteOff(key: 60)
        _ = pull(s, second * 2)
        expect(peak(pull(s, second)) == 0 && s.idleSeconds > 0.9, "elle s'éteint une fois relâchée")
    }
    do {
        let s = Synth()
        s.noteOn(voice, note: 60, velocity: 127, key: 60)
        let before = pull(s, second / 4)
        s.stop()
        let after = pull(s, second / 4)
        expect(jump(after) <= jump(before) * 1.2, "couper ne fait pas de clic")
        expect(peak(after.dropFirst(FM.block * 9)) == 0, "couper fait taire en 12 ms")
    }
    do {
        let s = Synth()
        for n in 0..<100 {
            s.noteOn(voice, note: 36 + n % 60, velocity: 127, key: n)
            _ = pull(s, 200)
        }
        expect(peak(pull(s, second)) <= 1, "cent notes à la fois : borné, sans planter")
        s.stop()
        _ = pull(s, second / 10)
        expect(peak(pull(s, 1000)) == 0, "et tout se tait")
    }
    do {
        let s = Synth()
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        for n in 0..<20 { s.noteOn(voice, note: 40 + n, velocity: 100, key: n, hold: 0.1) }
        s.render(into: buffer, frames: 512)             // premiers accès aux tables
        for n in 0..<20 { s.noteOn(voice, note: 50 + n, velocity: 100, key: n, hold: 0.1) }
        s.noteOff(key: 3)
        let count = countingAllocations { for _ in 0..<600 { s.render(into: buffer, frames: 512) } }
        let control = countingAllocations { _ = [Int](repeating: 1, count: 1000).map { $0 + 1 } }
        if ProcessInfo.processInfo.environment["SANS_MALLOC"] == nil {  // ThreadSanitizer remplace malloc
            expect(control > 0, "le compteur d'allocations fonctionne")
            expect(count == 0, "aucune allocation sur le fil audio (\(count))")
        }
    }
    do {                                                // interface et audio en même temps
        let s = Synth(), done = DispatchSemaphore(value: 0)
        let audio = Thread {
            let b = UnsafeMutablePointer<Float>.allocate(capacity: 256)
            for _ in 0..<4000 { s.render(into: b, frames: 256) }
            b.deallocate()
            done.signal()
        }
        audio.start()
        for i in 0..<3000 {
            s.noteOn(voice, note: 40 + i % 50, velocity: 90, key: i % 20, hold: i % 3 == 0 ? 0.05 : nil,
                     cutOthers: i % 7 == 0)
            if i % 2 == 0 { s.noteOff(key: i % 20) }
            if i % 50 == 0 { usleep(500) }
        }
        done.wait()
        expect(true, "3000 notes pendant que l'audio tourne")
    }
}

/// Attend en laissant vivre le fil principal, où arrivent les rappels.
func wait(_ seconds: Double, until ready: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !ready() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return ready()
}

func checkMIDI() {
    // une « machine » virtuelle, le temps de l'essai
    var client = MIDIClientRef(), port = MIDIEndpointRef()
    let lock = NSLock()
    var received: [UInt8] = []
    let name = "Essai Charon é \(getpid())"
    guard MIDIClientCreateWithBlock("essai" as CFString, &client, nil) == noErr,
          MIDIDestinationCreateWithBlock(client, name as CFString, &port, { list, _ in
              lock.lock(); defer { lock.unlock() }
              for p in list.unsafeSequence() {
                  let data = UnsafeRawPointer(p) + MemoryLayout<MIDIPacket>.offset(of: \MIDIPacket.data)!
                  received += UnsafeRawBufferPointer(start: data, count: Int(p.pointee.length))
              }
          }) == noErr, let midi = try? MIDIOutput() else {
        print("CoreMIDI indisponible, rien à vérifier")
        return
    }
    guard let machine = midi.destinations.first(where: { $0.name.contains(name) }) else {
        fail("ÉCHEC : la destination « \(name) » n'apparaît pas : \(midi.destinations.map(\.name))")
    }
    expect(!machine.isLoopback, "la machine apparaît, accents compris")

    let bank = SysEx.buildBank([SysEx.emptyVoice], channel: 3)!
    let small: [UInt8] = [0xF0, 0x43, 0x10, 0x01, 0x05, 0xF7]
    var result: Result<Int, MIDIOutput.Failure>?, steps: [Int] = []
    let crossing = midi.send([bank, small], to: machine.id, delay: 0.1, progress: { steps.append($0) }) { result = $0 }
    var seen: [Double] = []
    _ = wait(10) { seen.append(crossing.fraction); return result != nil }
    expect(seen == seen.sorted() && seen.last == 1 && Set(seen).count > 5,
           "l'avancement suit les octets partis (\(Set(seen).count) paliers)")
    _ = wait(0.3) { false }
    lock.lock()
    expect(result == .success(2) && steps == [1, 2], "deux messages envoyés, avancement suivi")
    expect(received == bank + small, "reçus à l'identique, octet pour octet (\(received.count) o)")
    lock.unlock()

    result = nil
    let job = midi.send([small, small, small], to: machine.id, delay: 0.3) { result = $0 }
    _ = wait(0.15) { false }
    job.cancel()
    expect(wait(3) { result != nil } && result == .failure(.cancelled), "un envoi s'interrompt entre deux messages")

    var changed = false
    midi.onChange = { changed = true }
    MIDIEndpointDispose(port)
    expect(wait(3) { changed }, "le débranchement est signalé")
    result = nil
    midi.send([small], to: machine.id) { result = $0 }
    expect(wait(3) { result != nil } && result == .failure(.vanished), "envoyer vers un port disparu échoue clairement")
}

/// Un clavier virtuel joue ; seules ses notes doivent arriver.
func checkKeyboard() {
    var client = MIDIClientRef(), source = MIDIEndpointRef()
    let name = "Clavier essai \(getpid())"
    guard MIDIClientCreateWithBlock("essai clavier" as CFString, &client, nil) == noErr,
          MIDISourceCreateWithProtocol(client, name as CFString, ._1_0, &source) == noErr,
          let input = try? MIDIInput() else { return }
    func play(_ words: [UInt32]) {
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, words.count, words)
        MIDIReceivedEventList(source, &list)
    }
    var events: [MIDIInput.Event] = []
    input.onEvent = { events.append($0) }
    guard let seen = input.sources.first(where: { $0.contains(name) }) else {
        fail("ÉCHEC : le clavier virtuel n'apparaît pas")
    }
    play([0x2090_3C64])
    _ = wait(0.3) { false }
    expect(events.isEmpty, "aucun clavier choisi : rien n'est joué")

    input.listen(to: .named(seen))
    // note, horloge, SysEx dont le 2e mot ressemble à une note, note à vélocité 0, relâchement
    play([0x2090_3C64, 0x10F8_0000, 0x3016_2090, 0x2090_4040, 0x2095_3C00, 0x2080_4000, 0x20B0_7B00])
    _ = wait(2) { events.count >= 4 }
    _ = wait(0.1) { false }
    expect(events == [.on(note: 60, velocity: 100), .off(note: 60), .off(note: 64), .allOff],
           "les notes du clavier arrivent, et elles seules")
    input.listen(to: .none)
    MIDIEndpointDispose(source)
}

func checkAudio(_ messages: [Message]) {
    let output = AudioOutput()
    output.volume = 0.25
    do { try output.open() } catch { fail("ÉCHEC : \(error.localizedDescription)") }
    expect(output.isOpen, "la sortie s'ouvre")
    // niveau 1 sur toute la ligne : quasi inaudible, mais bien joué
    output.synth.noteOn(firstVoice(messages), note: 60, velocity: 1, key: 60, hold: 0.1)
    expect(output.synth.idleSeconds == 0, "une note est en cours")
    expect(wait(6) { output.synth.idleSeconds > 0 }, "le périphérique l'a consommée jusqu'au bout")
    expect(wait(16) { !output.isOpen }, "la sortie se referme après dix secondes de silence")
    do { try output.open() } catch { fail("ÉCHEC : \(error.localizedDescription)") }
    expect(output.isOpen, "et se rouvre")
    expect(output.volume == 0.25, "le volume survit à la fermeture")
    output.close()
}
