import CoreMIDI
import Foundation

/// Un clavier MIDI pour jouer les voix. On n'écoute que les notes.
public final class MIDIInput {
    public enum Choice: Equatable { case none, all, named(String) }
    public enum Event: Equatable {
        case on(note: Int, velocity: Int), off(note: Int), allOff
    }

    private var client = MIDIClientRef(), port = MIDIPortRef()
    private var connected: [MIDIEndpointRef] = []
    private var choice = Choice.none

    /// Les deux rappels arrivent sur le fil principal.
    public var onEvent: ((Event) -> Void)?
    public var onChange: (() -> Void)?

    public init() throws {
        let status = MIDIClientCreateWithBlock("Charon clavier" as CFString, &client) { [weak self] event in
            guard event.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.listen(to: self.choice)            // un clavier rebranché se reconnecte
                self.onChange?()
            }
        }
        guard status == noErr else { throw MIDIOutput.Failure.unavailable }
        let opened = MIDIInputPortCreateWithProtocol(client, "entrée" as CFString, ._1_0, &port) { [weak self] list, _ in
            for packet in list.unsafeSequence() {
                let count = Int(packet.pointee.wordCount)
                let words = UnsafeRawPointer(packet) + MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words)!
                let events = Self.parse(UnsafeBufferPointer(
                    start: words.assumingMemoryBound(to: UInt32.self), count: count))
                if !events.isEmpty { DispatchQueue.main.async { events.forEach { self?.onEvent?($0) } } }
            }
        }
        guard opened == noErr else { throw MIDIOutput.Failure.unavailable }
    }

    deinit { MIDIClientDispose(client) }

    public var sources: [String] {
        (0..<MIDIGetNumberOfSources()).map { Self.name(MIDIGetSource($0)) }
    }

    public func listen(to choice: Choice) {
        self.choice = choice
        connected.forEach { MIDIPortDisconnectSource(port, $0) }
        connected = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.filter {
            switch choice {
            case .none: return false
            case .all: return true
            case .named(let wanted): return Self.name($0) == wanted
            }
        }
        connected.forEach { MIDIPortConnectSource(port, $0, nil) }
    }

    /// Mots UMP → notes. Chaque type a sa longueur : sans elle, la suite d'un SysEx
    /// passerait pour des notes.
    static func parse(_ words: UnsafeBufferPointer<UInt32>) -> [Event] {
        var events: [Event] = [], i = 0
        while i < words.count {
            let w = words[i], type = w >> 28
            if type == 2 {
                let note = Int((w >> 8) & 0x7F), value = Int(w & 0x7F)
                switch (w >> 20) & 0xF {
                case 0x9 where value > 0: events.append(.on(note: note, velocity: value))
                case 0x8, 0x9: events.append(.off(note: note))
                case 0xB where note == 120 || note == 123: events.append(.allOff)
                default: break
                }
            }
            i += type <= 2 ? 1 : type <= 4 ? 2 : 4
        }
        return events
    }

    private static func name(_ ref: MIDIEndpointRef) -> String {
        var s: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(ref, kMIDIPropertyDisplayName, &s)
        return s.map { $0.takeRetainedValue() as String } ?? "?"
    }
}
