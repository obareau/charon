import CharonCore
import CharonIO
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    tab("Envoyer des fichiers", .send)
                    tab("Atelier de banks", .workshop)
                    Spacer()
                }
                Group {
                    if model.tab == .send { SendView(model: model) } else { WorkshopView(model: model) }
                }
                .padding(12)
                .background(Color(hex: Theme.panel))
                .overlay(Rectangle().stroke(Color(hex: Theme.edge), lineWidth: 1))
            }
            PreviewView(model: model)
            HStack(spacing: 0) {
                Screen(lines: model.log)
                Rectangle().fill(Color(hex: 0x1C1916)).frame(width: 2)
                Crossing(trip: model.trip).frame(width: 400)
            }
            .frame(height: 104)
            .overlay(Rectangle().stroke(Color(hex: 0x1C1916), lineWidth: 2))
        }
        .padding(16)
        .background(Color(hex: Theme.chassis).ignoresSafeArea())
        .foregroundColor(Color(hex: Theme.ink))
        .font(Theme.mono())
        .tint(Color(hex: Theme.orange))
        .preferredColorScheme(.dark)
        .onDrop(of: [.fileURL], isTargeted: nil) { Drop.urls($0) { model.add($0) } }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("C H A R O N").font(Theme.mono(19, .bold)).foregroundColor(Color(hex: Theme.bright))
                Faint("passeur SysEx — DX7 / Volca FM")
            }
            .fixedSize()
            Spacer(minLength: 20)
            SectionLabel("Sortie MIDI")
            Picker("Sortie MIDI", selection: $model.destination) {
                if model.destinations.isEmpty { Text("aucune interface détectée").tag(Int32?.none) }
                ForEach(model.destinations) { d in
                    Text(d.isLoopback ? "\(d.name)  ⟲ bouclage" : d.name).tag(Int32?.some(d.id))
                }
            }
            .labelsHidden().frame(maxWidth: 300)
            SectionLabel("Canal")
            Picker("Canal", selection: $model.channel) {
                Text("ne pas toucher").tag(0)
                ForEach(1...16, id: \.self) { Text("\($0)").tag($0) }
            }
            .labelsHidden().frame(width: 140)
        }
    }

    private func tab(_ title: String, _ value: Model.Tab) -> some View {
        let on = model.tab == value
        return Button { model.tab = value } label: {
            Text(title).font(Theme.mono(11))
                .foregroundColor(Color(hex: on ? Theme.bright : Theme.faint))
                .padding(.horizontal, 18).padding(.vertical, 8)
                .background(Color(hex: on ? Theme.panel : 0x241F1C))
                .overlay(Rectangle().fill(Color(hex: on ? Theme.orange : Theme.edge)).frame(height: on ? 2 : 1),
                         alignment: .top)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

enum Drop {
    static func urls(_ providers: [NSItemProvider], _ then: @escaping ([URL]) -> Void) -> Bool {
        let group = DispatchGroup(), lock = NSLock()
        var found: [(Int, URL)] = []
        for (i, p) in providers.enumerated() where p.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { lock.lock(); found.append((i, url)); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { then(found.sorted { $0.0 < $1.0 }.map(\.1)) }
        return true
    }
}

struct SendButton: View {
    @ObservedObject var model: Model
    let title: String, ready: Bool, action: () -> Void
    var body: some View {
        if model.job != nil {
            Button("Interrompre") { model.cancelSending() }.buttonStyle(KeyStyle())
        } else {
            Button(title, action: action).buttonStyle(KeyStyle(main: true))
                .disabled(!ready || model.destination == nil)
        }
    }
}

struct SendView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Button("Ouvrir des .syx…") { model.openFiles() }.buttonStyle(KeyStyle())
                Button("Vider") { model.clearFiles() }.buttonStyle(KeyStyle()).disabled(model.files.isEmpty)
                Spacer()
                Faint("ou dépose des fichiers dans la fenêtre")
            }
            Table(columns: [.init(title: "Fichier"), .init(title: "#", width: 40),
                            .init(title: "Format", width: 170), .init(title: "Taille", width: 80),
                            .init(title: "Canal", width: 60), .init(title: "État", width: 130)],
                  rows: model.files.map { f in
                      [f.name, "\(f.message.index + 1)", f.message.formatName, "\(f.message.raw.count) o",
                       f.message.channel.map(String.init) ?? "—", f.message.status]
                  },
                  tints: model.files.map {
                      $0.message.checksumOK.map { $0 ? Theme.ok : Theme.bad } ?? Theme.warn
                  },
                  label: "Messages à envoyer",
                  selection: $model.fileSelection, onTouch: model.touchFile, onDelete: model.removeFiles)
            HStack(spacing: 8) {
                SectionLabel("Délai entre messages")
                Stepper("\(model.delay) ms", value: $model.delay, in: 0...5000, step: 50)
                Spacer()
                Button("Ouvrir dans l'atelier") { model.openInWorkshop() }.buttonStyle(KeyStyle())
                    .disabled(model.selectedBank == nil)
                SendButton(model: model, title: "Envoyer la sélection", ready: !model.fileSelection.isEmpty,
                           action: model.sendFiles)
            }
        }
    }
}

struct WorkshopView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                source("Bank A", \.bankA, $model.bankA.selection)
                source("Bank B", \.bankB, $model.bankB.selection)
                VStack(spacing: 10) {
                    arrow("A →", "Ajouter les voix sélectionnées dans la bank A") { model.take(from: \.bankA) }
                    arrow("B →", "Ajouter les voix sélectionnées dans la bank B") { model.take(from: \.bankB) }
                    Spacer().frame(height: 10)
                    arrow("↑", "Monter") { model.move(-1) }
                    arrow("↓", "Descendre") { model.move(1) }
                    arrow("✕", "Retirer de la bank en construction") { model.removeChosen() }
                }
                .frame(width: 60)
                VStack(alignment: .leading, spacing: 8) {
                    Cartridge(seed: model.chosen.isEmpty ? nil : model.chosen.map(\.label).joined()) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("TA BANK").foregroundColor(Color(hex: model.chosen.isEmpty ? Theme.section : 0x8A3A12))
                                Spacer(minLength: 4)
                                Text("\(model.chosen.count) / 32").foregroundColor(Color(hex: model.chosen.isEmpty ? Theme.faint : Theme.chassis))
                            }
                            .font(Theme.mono(10, .bold))
                            Slots(filled: model.chosen.count).equatable().frame(height: 20)
                        }
                    }
                    .help("Les places libres seront muettes")
                    Table(columns: [.init(title: "Voix")],
                          rows: model.chosen.enumerated().map { [String(format: "%02d ← ", $0 + 1) + $1.label] },
                          label: "Bank en construction", selection: $model.chosenSelection,
                          onTouch: { if $0 < model.chosen.count { model.touch(model.chosen[$0].voice) } },
                          onDelete: model.removeChosen)
                }
            }
            HStack(spacing: 8) {
                Button("Vider la bank") { model.clearChosen() }.buttonStyle(KeyStyle()).disabled(model.chosen.isEmpty)
                Spacer()
                Button("Enregistrer la bank…") { model.saveBank() }.buttonStyle(KeyStyle())
                    .disabled(model.chosen.isEmpty)
                SendButton(model: model, title: "Envoyer vers la machine", ready: !model.chosen.isEmpty,
                           action: model.sendBank)
            }
        }
    }

    private func source(_ title: String, _ side: ReferenceWritableKeyPath<Model, Model.Bank>,
                        _ selection: Binding<IndexSet>) -> some View {
        let bank = model[keyPath: side]
        return VStack(alignment: .leading, spacing: 8) {
            Button { model.loadBank(side) } label: {
                Cartridge(seed: bank.voices.isEmpty ? nil : bank.file) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title.uppercased()).font(Theme.mono(10, .bold))
                            .foregroundColor(Color(hex: bank.voices.isEmpty ? Theme.section : 0x8A3A12))
                        Text(bank.voices.isEmpty ? "Charger une bank…" : (bank.file as NSString).deletingPathExtension)
                            .font(Theme.mono(11, .bold)).lineLimit(1).truncationMode(.middle)
                            .foregroundColor(Color(hex: bank.voices.isEmpty ? Theme.ink : Theme.chassis))
                    }
                }
            }
            .buttonStyle(.plain)
            .help(bank.voices.isEmpty ? "Clique pour choisir une bank, ou dépose un .syx ici" : "\(bank.caption). Clique pour en changer")
            .accessibilityLabel(bank.voices.isEmpty ? "\(title), vide. Charger une bank" : "\(title), \(bank.caption). Changer de bank")
            Table(columns: [.init(title: "Voix")], rows: bank.rows, label: title, selection: selection,
                  onTouch: { if $0 < bank.voices.count { model.touch(bank.voices[$0]) } })
        }
        .onDrop(of: [.fileURL], isTargeted: nil) {
            Drop.urls($0) { if let url = $0.first { model.loadBank(side, from: url) } }
        }
    }

    private func wide(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }.buttonStyle(KeyStyle())
    }

    private func arrow(_ title: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        wide(title, action).help(help).accessibilityLabel(help)
    }
}

/// Le panneau de l'instrument : algorithme, écran de la voix, cadran, faders, clavier.
struct PreviewView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                AlgorithmView(voice: model.voice, gauges: model.gauges).frame(width: 250)
                VStack(alignment: .leading, spacing: 9) {
                    display
                    HStack(spacing: 6) {
                        LampKey(title: "Auto", lit: model.auto) { model.auto.toggle() }
                            .help("Jouer chaque voix dès qu'on la choisit")
                        Spacer(minLength: 0)
                        ForEach([0.25, 1, 3], id: \.self) { t in
                            LampKey(title: t < 1 ? "bref" : "\(Int(t)) s", lit: model.hold == t) { model.hold = t }
                                .help("Durée de la note jouée à la sélection")
                        }
                        Button("Couper") { model.silence() }.buttonStyle(KeyStyle())
                    }
                    HStack(spacing: 8) {
                        SectionLabel("Clavier MIDI")
                        keyboards
                    }
                }
                VUMeter(gauges: model.gauges).frame(width: 150)
                Fader(label: "VÉLOCITÉ", value: Binding(get: { Double(model.velocity) }, set: { model.velocity = Int($0.rounded()) }),
                      range: 1...127, normal: 100)
                Fader(label: "VOLUME", value: $model.volume, range: 0...100, normal: 50)
            }
            .frame(height: 122)
            KeyboardView(model: model)
        }
    }

    private var display: some View {
        VStack(alignment: .leading, spacing: -3) {
            Text(model.voice?.name ?? "CHARON").font(Theme.lcdLarge)
            Text(model.voice.map { v in
                "algorithme \(v.algorithm)" + (v.feedback > 0 ? " · feedback \(v.feedback)" : "") + (v.isMute ? " · muette" : "")
            } ?? model.caption).font(Theme.lcdFont)
        }
        .lineLimit(1)
        .foregroundColor(Color(hex: Theme.lcdInk))
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50, alignment: .leading)
        .background(Color(hex: Theme.lcd))
        .overlay(Rectangle().stroke(Color(hex: 0x1C1916), lineWidth: 2))
        .accessibilityElement(children: .combine)
    }

    private var keyboards: some View {
        Picker("Clavier MIDI", selection: $model.input) {
            Text("aucun").tag("")
            Text("toutes les entrées").tag("*")
            ForEach(Array(Set(model.inputs)).sorted(), id: \.self) { Text($0).tag($0) }
            if !["", "*"].contains(model.input) && !model.inputs.contains(model.input) {
                Text("\(model.input) (débranché)").tag(model.input)
            }
        }
        .labelsHidden()
        .help("Un clavier branché au Mac joue la voix choisie")
    }
}

/// Cinq octaves, de do1 à do6 (do3 = 60, la convention Yamaha).
struct KeyboardView: View {
    @ObservedObject var model: Model
    private static let notes = 36...96
    private static let black: Set<Int> = [1, 3, 6, 8, 10]
    private static let whites = notes.filter { !black.contains($0 % 12) }

    static func rect(_ note: Int, _ size: CGSize) -> CGRect {
        let w = size.width / CGFloat(whites.count)
        if black.contains(note % 12) {
            let x = CGFloat(whites.firstIndex(of: note - 1)! + 1) * w
            return CGRect(x: x - w * 0.3, y: 0, width: w * 0.6, height: size.height * 0.6)
        }
        return CGRect(x: CGFloat(whites.firstIndex(of: note)!) * w, y: 0, width: w, height: size.height)
    }

    static func note(at point: CGPoint, _ size: CGSize) -> Int? {
        // les touches noires sont posées par-dessus : elles répondent d'abord
        notes.first { black.contains($0 % 12) && rect($0, size).contains(point) }
            ?? whites.first { rect($0, size).contains(point) }
    }

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let held = model.heldNotes.union(model.previewNote.map { [$0] } ?? [])
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x120F0D)))
                for n in Self.whites {
                    // tenue, la touche s'enfonce : on ne voit plus sa tranche
                    let r = Self.rect(n, size).insetBy(dx: 0.75, dy: 0), down = held.contains(n)
                    context.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(Color(hex: 0x7C7260)))
                    let top = Path(roundedRect: CGRect(x: r.minX, y: 0, width: r.width, height: r.height - (down ? 1 : 5)), cornerRadius: 3)
                    context.fill(top, with: .color(Color(hex: down ? Theme.orange : n == model.note ? 0xE8B48E : 0xEDE3CE)))
                    context.fill(top, with: .linearGradient(Gradient(colors: [.black.opacity(down ? 0.4 : 0.22), .clear]),
                                                            startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height * (down ? 0.5 : 0.22))))
                    if n % 12 == 0 {
                        context.draw(Text("do\(n / 12 - 2)").font(Theme.mono(9))
                            .foregroundColor(Color(hex: down ? 0xFFF1E2 : 0x6B6150)), at: CGPoint(x: r.midX, y: r.maxY - 14))
                    }
                }
                for n in Self.notes where Self.black.contains(n % 12) {
                    let r = Self.rect(n, size), down = held.contains(n)
                    context.fill(Path(roundedRect: r.insetBy(dx: -1, dy: 0).offsetBy(dx: 1, dy: down ? 0 : 2), cornerRadius: 2), with: .color(.black.opacity(0.45)))
                    context.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(Color(hex: 0x0C0A09)))
                    let top = CGRect(x: r.minX + 2, y: 0, width: r.width - 4, height: r.height - (down ? 2 : 7))
                    context.fill(Path(roundedRect: top, cornerRadius: 2), with: .color(Color(hex: down ? Theme.orange : n == model.note ? 0x8A4A22 : 0x2E2925)))
                    context.fill(Path(CGRect(x: top.minX + 1, y: top.maxY - 2, width: top.width - 2, height: 1)), with: .color(.white.opacity(0.22)))
                }
                context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: 2)), with: .color(Color(hex: 0x6E2E0C)))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { model.press(Self.note(at: $0.location, geo.size)) }
                .onEnded { _ in model.press(nil) })
        }
        .frame(height: 70)
        .accessibilityLabel("Clavier de préécoute")
    }
}

/// Le journal, sur un écran LCD à matrice de points.
struct Screen: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(lines.indices, id: \.self) { Text(lines[$0]).id($0) }
                }
                .font(Theme.lcdFont)
                .foregroundColor(Color(hex: Theme.lcdInk))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .textSelection(.enabled)
            }
            .onChange(of: lines) { proxy.scrollTo($0.count - 1, anchor: .bottom) }
        }
        .background(Color(hex: Theme.lcd))
        .environment(\.colorScheme, .light)
    }
}
