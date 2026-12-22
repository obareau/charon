import AppKit
import CharonCore
import CharonIO
import UniformTypeIdentifiers

/// L'état de l'app. Fil principal.
final class Model: ObservableObject {
    struct File { let name: String; let message: Message }

    struct Bank {
        var caption = "aucune"
        var file = ""
        var voices: [[UInt8]] = []
        var selection = IndexSet()
        var rows: [[String]] { voices.enumerated().map { [Model.label($0, $1)] } }
    }

    struct Pick { let label: String; let voice: [UInt8] }

    enum Tab { case send, workshop }

    @Published var tab = Tab.send
    @Published private(set) var log = ["Prêt. Branche le Volca, choisis le port, dépose un .syx."]

    // sortie MIDI
    @Published private(set) var destinations: [MIDIOutput.Destination] = []
    @Published var destination: Int32? { didSet { rememberDestination() } }
    @Published var channel = 0                          // 0 : ne pas toucher
    @Published var delay = 200                          // ms entre deux messages
    @Published private(set) var job: MIDIOutput.Job?
    /// Où en est la barque.
    enum Trip { case docked, crossing(MIDIOutput.Job, Int), arrived(Int), stranded(Double) }
    @Published private(set) var trip = Trip.docked

    // envoi de fichiers
    @Published private(set) var files: [File] = []
    @Published var fileSelection = IndexSet()

    // atelier
    @Published var bankA = Bank()
    @Published var bankB = Bank()
    @Published private(set) var chosen: [Pick] = []
    @Published var chosenSelection = IndexSet()

    // préécoute
    @Published private(set) var voice: Voice?
    @Published private(set) var caption = "choisis une voix"
    @Published var auto = true
    @Published var hold = 1.0
    @Published var velocity = 100
    /// 0…100. À mi-course, −12 dB : une note seule atteint presque le plein niveau.
    @Published var volume = 50.0 { didSet { applyVolume() } }
    @Published private(set) var note = 60
    @Published private(set) var heldNotes: Set<Int> = []
    /// Note que la préécoute tient en ce moment.
    @Published private(set) var previewNote: Int?
    private var previewEnd: DispatchWorkItem?
    @Published private(set) var inputs: [String] = []
    @Published var input = "" { didSet { chooseInput() } }      // "" : aucun, "*" : tous

    private let output: MIDIOutput?, keyboard: MIDIInput?
    private let audio = AudioOutput()
    /// Les cadrans : ils ne tournent que pendant qu'il y a du son.
    lazy var gauges = Gauges(audio)
    private let defaults = UserDefaults.standard
    private static let mouseKeys = 1000, previewKey = 2000     // à côté des notes MIDI

    init() {
        output = try? MIDIOutput()
        keyboard = try? MIDIInput()
        if output == nil { say("✗ CoreMIDI ne répond pas : l'envoi est impossible, la préécoute marche.") }
        refreshPorts(announce: false)
        output?.onChange = { [weak self] in self?.refreshPorts(announce: true) }
        keyboard?.onChange = { [weak self] in self?.inputs = self?.keyboard?.sources ?? [] }
        keyboard?.onEvent = { [weak self] in self?.receive($0) }
        audio.onFailure = { [weak self] in self?.say("✗ préécoute : \($0)") }
        volume = defaults.object(forKey: "volume") as? Double ?? 50
        applyVolume()
        inputs = keyboard?.sources ?? []
        input = defaults.string(forKey: "clavier") ?? ""
        chooseInput()
    }

    static func label(_ index: Int, _ voice: [UInt8]) -> String {
        String(format: "%02d · ", index + 1) + SysEx.name(ofPacked: voice)
    }

    func say(_ text: String) {
        log.append(text)
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    // MARK: - Ports

    func refreshPorts(announce: Bool) {
        let old = destinations, new = output?.destinations ?? []
        guard new != old || !announce else { return }
        destinations = new
        if announce {
            new.filter { !old.contains($0) }.forEach { say("＋ interface branchée : \($0.name)") }
            old.filter { !new.contains($0) }.forEach { say("－ interface débranchée : \($0.name)") }
        }
        // garder le choix, sinon reprendre le dernier mémorisé, sinon une vraie machine
        let remembered = defaults.object(forKey: "sortie") as? Int
        if let current = destination, new.contains(where: { $0.id == current }) { return }
        choosing = false
        destination = new.first { Int($0.id) == remembered }?.id
            ?? new.first { !$0.isLoopback }?.id ?? new.first?.id
        choosing = true
    }

    private var choosing = true
    /// Seul un choix de l'utilisateur est retenu, pas un repli faute de mieux.
    private func rememberDestination() {
        if choosing, let destination { defaults.set(Int(destination), forKey: "sortie") }
    }

    // MARK: - Fichiers

    func add(_ urls: [URL]) {
        for url in urls {
            guard let messages = read(url) else { continue }
            files += messages.map { File(name: url.lastPathComponent, message: $0) }
            say("＋ \(url.lastPathComponent) — \(messages.count) message(s)")
        }
        fileSelection = IndexSet(files.indices)
        tab = .send
    }

    private func read(_ url: URL) -> [Message]? {
        guard let data = try? Data(contentsOf: url) else {
            say("⚠ \(url.lastPathComponent) : lecture impossible")
            return nil
        }
        let messages = SysEx.split([UInt8](data))
        if messages.isEmpty { say("⚠ \(url.lastPathComponent) : aucun message SysEx trouvé (F0…F7)") }
        return messages.isEmpty ? nil : messages
    }

    func openFiles() { add(pick(many: true)) }

    func removeFiles() {
        files = files.enumerated().filter { !fileSelection.contains($0.offset) }.map(\.element)
        fileSelection = []
        forget()
    }

    func clearFiles() {
        files = []
        fileSelection = []
        forget()
        say("Liste vidée.")
    }

    private func pick(many: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = many
        panel.allowedContentTypes = [.syx, .data]
        return panel.runModal() == .OK ? panel.urls : []
    }

    private func confirm(_ title: String, _ text: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Annuler")
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    // MARK: - Envoi

    func sendFiles() {
        let messages = fileSelection.filter { $0 < files.count }.map { files[$0].message }
        let bad = messages.filter { $0.checksumOK == false }.count
        if bad > 0 && !confirm(
            "Messages douteux",
            "\(bad) message(s) ont une somme de contrôle fausse. La machine les refusera "
                + "probablement, ou chargera un patch corrompu.", "Envoyer quand même") {
            return say("Envoi annulé.")
        }
        transmit(messages.map(\.raw))
    }

    func sendBank() {
        if let bank = SysEx.buildBank(chosen.map(\.voice)) { transmit([bank]) }
    }

    private func transmit(_ raw: [[UInt8]]) {
        guard job == nil, !raw.isEmpty, let output, let destination,
              let name = destinations.first(where: { $0.id == destination })?.name else { return }
        let messages = channel == 0 ? raw : raw.map { SysEx.setChannel($0, channel) }
        say("→ envoi de \(messages.count) message(s) vers « \(name) »"
            + (channel == 0 ? "…" : ", canal \(channel)…"))
        job = output.send(messages, to: destination, delay: Double(delay) / 1000, progress: { [weak self] n in
            self?.say("   \(n)/\(messages.count) — \(messages[n - 1].count) o")
        }, completion: { [weak self] result in
            let reached = self?.job?.fraction ?? 0
            self?.job = nil
            switch result {
            case .success(let n):
                self?.trip = .arrived(n)
                self?.say("✓ \(n) message(s) transmis.")
            case .failure(let failure):
                self?.trip = .stranded(reached)
                self?.say("✗ \(failure.errorDescription ?? "échec de l'envoi")")
            }
        })
        if let job { trip = .crossing(job, messages.count) }
    }

    func cancelSending() { job?.cancel() }

    // MARK: - Atelier

    func loadBank(_ side: ReferenceWritableKeyPath<Model, Bank>, from url: URL? = nil) {
        guard let url = url ?? pick(many: false).first, let messages = read(url) else { return }
        let file = url.lastPathComponent, banks = messages.filter(\.isBank)
        guard let bank = banks.first else {
            return say("⚠ \(file) ne contient aucune bank de 32 voix (4104 o).")
        }
        place(bank, named: file, side, note: banks.count > 1 ? " · \(banks.count) banks, la 1re prise" : "")
    }

    var selectedBank: File? { fileSelection.first { $0 < files.count && files[$0].message.isBank }.map { files[$0] } }

    /// Passe une bank de l'onglet d'envoi à l'atelier, du côté encore libre.
    func openInWorkshop() {
        guard let file = selectedBank else { return }
        place(file.message, named: file.name, bankA.voices.isEmpty ? \.bankA : \.bankB)
        tab = .workshop
    }

    private func place(_ bank: Message, named file: String, _ side: ReferenceWritableKeyPath<Model, Bank>,
                       note: String = "") {
        guard let voices = SysEx.voices(bank.raw) else { return }
        if bank.checksumOK == false && !confirm(
            "Somme de contrôle fausse", "Les voix de \(file) sont peut-être abîmées.", "Charger quand même") {
            return
        }
        self[keyPath: side] = Bank(
            caption: "\(file) — \(bank.status)\(note)",
            file: file,
            voices: voices)
        say("＋ \(file) — 32 voix")
    }

    func take(from side: KeyPath<Model, Bank>) {
        let bank = self[keyPath: side]
        let picked = bank.selection.map { Pick(label: Model.label($0, bank.voices[$0]), voice: bank.voices[$0]) }
        guard !picked.isEmpty else { return say("Rien de sélectionné dans cette bank.") }
        let free = SysEx.voicesPerBank - chosen.count
        guard free > 0 else { return say("La bank est pleine — 32 voix, retire-en avant d'ajouter.") }
        if picked.count > free {
            say("\(picked.count) voix choisies, \(free) emplacement(s) libre(s) : les \(free) premières sont prises.")
        }
        chosen += picked.prefix(free)
    }

    /// Décale la sélection d'un cran ; un groupe arrivé au bord ne se tasse pas.
    func move(_ delta: Int) {
        let rows = chosenSelection.filter { $0 < chosen.count }
        guard let first = rows.first, let last = rows.last,
              first + delta >= 0, last + delta < chosen.count else { return }
        for r in delta > 0 ? rows.reversed() : rows { chosen.swapAt(r, r + delta) }
        chosenSelection = IndexSet(rows.map { $0 + delta })
    }

    func removeChosen() {
        chosen = chosen.enumerated().filter { !chosenSelection.contains($0.offset) }.map(\.element)
        chosenSelection = []
    }

    func clearChosen() {
        chosen = []
        chosenSelection = []
    }

    func saveBank() {
        guard let bank = SysEx.buildBank(chosen.map(\.voice)) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "bank-custom.syx"
        panel.allowedContentTypes = [.syx]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(bank).write(to: url, options: .atomic)
            let mute = SysEx.voicesPerBank - chosen.count
            say("✓ bank enregistrée : \(url.lastPathComponent) — \(chosen.count) voix"
                + (mute > 0 ? ", \(mute) muettes" : ""))
        } catch {
            say("✗ enregistrement impossible : \(error.localizedDescription)")
        }
    }

    // MARK: - Préécoute

    func touchFile(_ row: Int) {
        guard row < files.count else { return }
        let message = files[row].message
        if let voice = Voice(single: message) { return show(voice) }
        forget()
        caption = message.isBank ? "une bank s'écoute voix par voix, dans l'atelier"
            : "format inconnu, rien à faire entendre"
    }

    func touch(_ packed: [UInt8]) { if let voice = Voice(packed: packed) { show(voice) } }

    private func show(_ voice: Voice) {
        self.voice = voice
        caption = "\(voice.name) · algorithme \(voice.algorithm)" + (voice.isMute ? " · muette" : "")
        if auto { play(note, velocity, key: Model.previewKey, hold: hold, cut: true) }
    }

    private func forget() {
        voice = nil
        caption = "choisis une voix"
        silence()
    }

    private func play(_ note: Int, _ velocity: Int, key: Int, hold: Double? = nil, cut: Bool = false) {
        guard let voice else { return }
        do {
            try audio.open()
            audio.synth.noteOn(voice, note: note, velocity: velocity, key: key, hold: hold, cutOthers: cut)
            gauges.wake()
            if let hold { showPreview(note, hold) }
        } catch {
            auto = false                                // une fois suffit, pas à chaque clic
            say("✗ préécoute : \(error.localizedDescription)")
        }
    }

    private func showPreview(_ note: Int, _ hold: Double) {
        previewEnd?.cancel()
        previewNote = note
        let end = DispatchWorkItem { [weak self] in self?.previewNote = nil }
        previewEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: end)
    }

    /// Courbe au carré : l'oreille entend le milieu du curseur comme un milieu.
    private func applyVolume() {
        audio.volume = Float(volume * volume / 10_000)
        defaults.set(volume, forKey: "volume")
    }

    func silence() {
        audio.synth.stop()
        heldNotes = []
        previewEnd?.cancel()
        previewNote = nil
    }

    /// Clavier à l'écran : `nil` quand la souris se relève.
    func press(_ new: Int?) {
        if let old = mouseNote, old != new {
            audio.synth.noteOff(key: Model.mouseKeys + old)
            heldNotes.remove(old)
        }
        if let new, new != mouseNote {
            note = new
            heldNotes.insert(new)
            play(new, velocity, key: Model.mouseKeys + new)
        }
        mouseNote = new
    }
    private var mouseNote: Int?

    private func receive(_ event: MIDIInput.Event) {
        switch event {
        case .on(let n, let v):
            heldNotes.insert(n)
            play(n, v, key: n)
        case .off(let n):
            heldNotes.remove(n)
            audio.synth.noteOff(key: n)
        case .allOff: silence()
        }
    }

    private func chooseInput() {
        defaults.set(input, forKey: "clavier")
        keyboard?.listen(to: input.isEmpty ? .none : input == "*" ? .all : .named(input))
        silence()
    }
}

extension UTType {
    static let syx = UTType(filenameExtension: "syx") ?? .data
}
