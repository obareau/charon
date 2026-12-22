import CoreMIDI
import Foundation

/// La sortie MIDI réelle : lister les machines, leur envoyer du SysEx.
public final class MIDIOutput {
    public struct Destination: Hashable, Identifiable {
        /// Identifiant CoreMIDI, stable d'un branchement à l'autre.
        public let id: Int32
        public let name: String
        /// Un port de bouclage n'est pas une machine : y envoyer ne va nulle part.
        public var isLoopback: Bool {
            ["iac driver", "gestionnaire iac", "loopmidi", "midi through"]
                .contains { name.lowercased().contains($0) }
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case unavailable, vanished, refused(Int32), stalled, cancelled
        public var errorDescription: String? {
            switch self {
            case .unavailable: return "CoreMIDI ne répond pas"
            case .vanished: return "l'interface choisie a disparu — rebranche-la ou choisis-en une autre"
            case .refused(let code): return "CoreMIDI a refusé l'envoi (erreur \(code))"
            case .stalled: return "l'envoi est resté bloqué — la machine a-t-elle été débranchée ?"
            case .cancelled: return "envoi interrompu"
            }
        }
    }

    private var client = MIDIClientRef()
    private let queue = DispatchQueue(label: "charon.sysex", qos: .userInitiated)

    /// Branchement ou débranchement ; appelé sur le fil principal.
    public var onChange: (() -> Void)?

    public init() throws {
        let status = MIDIClientCreateWithBlock("Charon" as CFString, &client) { [weak self] event in
            guard event.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async { self?.onChange?() }
        }
        guard status == noErr else { throw Failure.unavailable }
    }

    deinit { MIDIClientDispose(client) }

    /// Relu à chaque appel : une liste gardée viserait un port débranché.
    public var destinations: [Destination] {
        (0..<MIDIGetNumberOfDestinations()).compactMap { i in
            let ref = MIDIGetDestination(i)
            var id: Int32 = 0, name: Unmanaged<CFString>?
            guard ref != 0, MIDIObjectGetIntegerProperty(ref, kMIDIPropertyUniqueID, &id) == noErr else { return nil }
            MIDIObjectGetStringProperty(ref, kMIDIPropertyDisplayName, &name)
            return Destination(id: id, name: name.map { $0.takeRetainedValue() as String } ?? "?")
        }
    }

    /// Un envoi en cours, qu'on peut interrompre entre deux messages.
    public final class Job {
        private let lock = NSLock()
        private var cancelled = false, sent = 0
        /// Octets à envoyer, tous messages compris.
        public let total: Int
        init(total: Int) { self.total = max(1, total) }
        /// Part des octets que CoreMIDI a déjà fait partir, 0…1.
        public var fraction: Double { lock.lock(); defer { lock.unlock() }; return min(1, Double(sent) / Double(total)) }
        func report(_ bytes: Int) { lock.lock(); sent = bytes; lock.unlock() }
        public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    /// Envoie les messages l'un après l'autre, chacun entier. `delay` sépare deux
    /// messages, jamais les morceaux d'un seul : un SysEx tronqué n'est que du bruit.
    /// `progress` (messages partis) et `completion` arrivent sur le fil principal.
    @discardableResult
    public func send(_ messages: [[UInt8]], to id: Int32, delay: TimeInterval = 0.2,
                     progress: @escaping (Int) -> Void = { _ in },
                     completion: @escaping (Result<Int, Failure>) -> Void) -> Job {
        let job = Job(total: messages.reduce(0) { $0 + $1.count })
        queue.async {
            var result = Result<Int, Failure>.success(messages.count), before = 0
            for (i, message) in messages.enumerated() {
                if i > 0 { Thread.sleep(forTimeInterval: delay) }
                if job.isCancelled { result = .failure(.cancelled); break }
                if let failure = Self.transmit(message, to: id, sent: { job.report(before + $0) }) { result = .failure(failure); break }
                before += message.count
                job.report(before)
                DispatchQueue.main.async { progress(i + 1) }
            }
            DispatchQueue.main.async { completion(result) }
        }
        return job
    }

    /// Ce que CoreMIDI relit pendant l'envoi ; libéré quand il a fini, pas avant.
    private final class Transfer {
        let bytes: UnsafeMutablePointer<UInt8>
        let request = UnsafeMutablePointer<MIDISysexSendRequest>.allocate(capacity: 1)
        let done = DispatchSemaphore(value: 0)

        init(_ message: [UInt8]) {
            bytes = .allocate(capacity: message.count)
            bytes.initialize(from: message, count: message.count)
        }
        deinit { bytes.deallocate(); request.deallocate() }
    }

    private static func transmit(_ message: [UInt8], to id: Int32, sent: (Int) -> Void) -> Failure? {
        // résolu au dernier moment, par identifiant : un branchement entre le choix et
        // le clic enverrait sinon le dump vers la mauvaise machine
        var ref = MIDIObjectRef(), type = MIDIObjectType.other
        guard MIDIObjectFindByUniqueID(id, &ref, &type) == noErr,
              type == .destination || type == .externalDestination else { return .vanished }

        let transfer = Transfer(message)
        let retained = Unmanaged.passRetained(transfer)
        transfer.request.initialize(to: MIDISysexSendRequest(
            destination: ref, data: UnsafePointer(transfer.bytes), bytesToSend: UInt32(message.count),
            complete: false, reserved: (0, 0, 0),
            completionProc: { request in
                Unmanaged<Transfer>.fromOpaque(request.pointee.completionRefCon!).takeRetainedValue().done.signal()
            },
            completionRefCon: retained.toOpaque()))

        let status = MIDISendSysex(transfer.request)
        guard status == noErr else {
            retained.release()
            return .refused(status)
        }
        // 3125 octets par seconde sur le câble ; au triple, plus rien n'arrivera
        let limit = DispatchTime.now() + Double(message.count) / 3125 * 3 + 2
        while transfer.done.wait(timeout: min(limit, .now() + 0.05)) == .timedOut {
            if DispatchTime.now() >= limit {
                transfer.request.pointee.complete = true    // demande l'abandon ; CoreMIDI libère
                return .stalled
            }
            sent(message.count - Int(min(transfer.request.pointee.bytesToSend, UInt32(message.count))))
        }
        // le rappel de CoreMIDI est peut-être encore en train de rendre la main
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { withExtendedLifetime(transfer) {} }
        return nil
    }
}
