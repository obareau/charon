// Outil de vérification : expose le noyau à `tests/test_swift.py`, qui le compare
// à la version Python. N'est pas livré avec l'app.
import CharonCore
import Foundation

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(2)
}

func read(_ path: String) -> [Message] {
    guard let data = FileManager.default.contents(atPath: path) else { fail("illisible : \(path)") }
    return SysEx.split([UInt8](data))
}

func int(_ s: String) -> Int {
    guard let n = Int(s) else { fail("nombre attendu : \(s)") }
    return n
}

/// Blocs bruts, sans fondu ni limiteur : `held` blocs tenus puis `tail` relâchés.
func samples(_ voice: Voice, note: Int, velocity: Int, held: Int, tail: Int) -> [Double] {
    let n = Note(voice: voice, note: note, velocity: velocity)
    var out = [Double](repeating: 0, count: (held + tail) * FM.block)
    out.withUnsafeMutableBufferPointer { b in
        for i in 0..<(held + tail) {
            if i == held { n.release() }
            n.render(into: b.baseAddress! + i * FM.block)
        }
    }
    return out
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "inspect" where args.count == 2:
    for m in read(args[1]) {
        let names = SysEx.voices(m.raw)?.map(SysEx.name(ofPacked:))
            ?? Voice(single: m).map { [$0.name] } ?? []
        let fields = [m.formatName, m.status, m.channel.map(String.init) ?? "-"] + names
        print(fields.joined(separator: "\t"))
    }

case "rebuild" where args.count == 5:                   // fichier, canal, i,j,k, sortie
    guard let all = read(args[1]).first.flatMap({ SysEx.voices($0.raw) }) else { fail("pas une bank") }
    let picked = args[3].split(separator: ",").map { all[int(String($0))] }
    guard let bank = SysEx.buildBank(picked, channel: int(args[2])) else { fail("assemblage refusé") }
    try Data(bank).write(to: URL(fileURLWithPath: args[4]))

case "render" where args.count == 7:                    // fichier, note, vélocité, tenue, queue, sortie
    var data = Data()
    for m in read(args[1]) {
        let voices = SysEx.voices(m.raw)?.compactMap(Voice.init(packed:)) ?? [Voice(single: m)].compactMap { $0 }
        for v in voices {
            samples(v, note: int(args[2]), velocity: int(args[3]), held: int(args[4]), tail: int(args[5]))
                .withUnsafeBytes { data.append(contentsOf: $0) }
        }
    }
    try data.write(to: URL(fileURLWithPath: args[6]))

case "bench" where args.count == 2:                     // 16 notes à la fois
    let voices = read(args[1]).first.flatMap { SysEx.voices($0.raw) }?.compactMap(Voice.init(packed:)) ?? []
    let notes = (0..<16).map { Note(voice: voices[$0 % voices.count], note: 48 + $0, velocity: 100) }
    let buffer = UnsafeMutablePointer<Double>.allocate(capacity: FM.block)
    let seconds = 10.0, start = Date()
    var worst = 0.0
    for _ in 0..<Int(seconds * FM.rate / Double(FM.block)) {
        let t = DispatchTime.now().uptimeNanoseconds
        buffer.update(repeating: 0, count: FM.block)
        for n in notes { n.render(into: buffer) }
        worst = max(worst, Double(DispatchTime.now().uptimeNanoseconds - t) / 1e9)
    }
    let load = Date().timeIntervalSince(start) / seconds * 100
    print(String(format: "16 notes : %.1f %% d'un cœur ; pire bloc %.2f ms sur %.2f",
                 load, worst * 1000, Double(FM.block) / FM.rate * 1000))

case "synth" where args.count == 2:
    checkSynth(read(args[1]))

case "midi":
    checkMIDI()
    checkKeyboard()

case "audio" where args.count == 2:                     // vraie sortie son, presque muette
    checkAudio(read(args[1]))

default:
    fail("usage : CharonCheck inspect|rebuild|render|bench|synth|midi|audio …")
}
