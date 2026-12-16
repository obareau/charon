import AVFoundation
import CharonCore

/// La sortie son de la préécoute. S'ouvre à la première note, se referme après dix
/// secondes de silence, et suit la sortie par défaut du Mac. Fil principal.
public final class AudioOutput {
    public let synth = Synth()
    private let engine = AVAudioEngine()
    private let source: AVAudioSourceNode
    private var observer: NSObjectProtocol?, idleTimer: Timer?

    /// La sortie n'a pas pu se rouvrir après un changement de périphérique.
    public var onFailure: ((String) -> Void)?

    public init() {
        let synth = self.synth
        source = AVAudioSourceNode { _, _, frames, buffers in
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            guard let out = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            synth.render(into: out, frames: Int(frames))
            return noErr
        }
        engine.attach(source)
        connect()
        // casque branché ou débranché : le moteur s'arrête de lui-même
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, self.idleTimer != nil else { return }
            do {
                self.connect()
                try self.engine.start()
            } catch {
                self.close()
                self.onFailure?(error.localizedDescription)
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        idleTimer?.invalidate()
        engine.stop()
    }

    /// 0…1, appliqué en aval du synthé : aussi aux notes déjà en cours.
    public var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    public var isOpen: Bool { engine.isRunning }

    private func connect() {
        let format = AVAudioFormat(standardFormatWithSampleRate: FM.rate, channels: 1)!
        engine.connect(source, to: engine.mainMixerNode, format: format)
    }

    /// À appeler avant de jouer ; sans effet si la sortie est déjà ouverte.
    public func open() throws {
        if !engine.isRunning { try engine.start() }
        guard idleTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.synth.idleSeconds > 10 else { return }
            self.close()
        }
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    public func close() {
        idleTimer?.invalidate()
        idleTimer = nil
        engine.stop()
    }
}
