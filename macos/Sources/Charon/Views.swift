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
            Screen(lines: model.log)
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
                    HStack {
                        SectionLabel("Bank en construction")
                        Spacer()
                        Faint("\(model.chosen.count) / 32")
                    }
                    wide("Vider", model.clearChosen).disabled(model.chosen.isEmpty)
                    Faint("les places libres seront muettes").lineLimit(1)
                    Table(columns: [.init(title: "Voix")],
                          rows: model.chosen.enumerated().map { [String(format: "%02d ← ", $0 + 1) + $1.label] },
                          label: "Bank en construction", selection: $model.chosenSelection,
                          onTouch: { if $0 < model.chosen.count { model.touch(model.chosen[$0].voice) } },
                          onDelete: model.removeChosen)
                }
            }
            HStack(spacing: 8) {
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
            SectionLabel(title)
            wide("Charger une bank…") { model.loadBank(side) }
            Faint(bank.caption).lineLimit(1).truncationMode(.middle).help(bank.caption)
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

struct PreviewView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                SectionLabel("Préécoute")
                Faint(model.caption).lineLimit(1)
                Spacer(minLength: 8)
                Toggle("jouer à la sélection", isOn: $model.auto).toggleStyle(.checkbox)
                    .font(Theme.mono(11)).fixedSize()
                SectionLabel("Tenue")
                Picker("Tenue", selection: $model.hold) {
                    Text("brève").tag(0.25)
                    Text("1 s").tag(1.0)
                    Text("3 s").tag(3.0)
                }
                .labelsHidden().frame(width: 80)
                SectionLabel("Vélocité")
                Slider(value: Binding(get: { Double(model.velocity) }, set: { model.velocity = Int($0) }), in: 1...127)
                    .frame(width: 90)
                Faint("\(model.velocity)").frame(width: 26, alignment: .trailing)
                Button("Couper") { model.silence() }.buttonStyle(KeyStyle())
            }
            KeyboardView(model: model)
            HStack(spacing: 10) {
                SectionLabel("Clavier MIDI")
                Picker("Clavier MIDI", selection: $model.input) {
                    Text("aucun").tag("")
                    Text("toutes les entrées").tag("*")
                    ForEach(Array(Set(model.inputs)).sorted(), id: \.self) { Text($0).tag($0) }
                    if !["", "*"].contains(model.input) && !model.inputs.contains(model.input) {
                        Text("\(model.input) (débranché)").tag(model.input)
                    }
                }
                .labelsHidden().frame(maxWidth: 260)
                Faint("joue la voix choisie ci-dessus")
                Spacer()
                SectionLabel("Volume")
                Slider(value: $model.volume, in: 0...100).frame(width: 160)
                    .accessibilityLabel("Volume de la préécoute")
            }
        }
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
                let lit = model.heldNotes.isEmpty ? [model.note] : model.heldNotes
                let line = Color(hex: Theme.chassis)
                for n in Self.whites {
                    let r = Self.rect(n, size), on = lit.contains(n)
                    context.fill(Path(r), with: .color(Color(hex: on ? Theme.orange : 0xE4DAC6)))
                    context.stroke(Path(r), with: .color(line), lineWidth: 1)
                    if n % 12 == 0 {
                        context.draw(Text("do\(n / 12 - 2)").font(Theme.mono(9))
                            .foregroundColor(Color(hex: on ? 0xFFF1E2 : 0x7C7260)),
                                     at: CGPoint(x: r.midX, y: r.maxY - 9))
                    }
                }
                for n in Self.notes where Self.black.contains(n % 12) {
                    let r = Path(Self.rect(n, size))
                    context.fill(r, with: .color(Color(hex: lit.contains(n) ? Theme.orange : 0x1C1916)))
                    context.stroke(r, with: .color(line), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { model.press(Self.note(at: $0.location, geo.size)) }
                .onEnded { _ in model.press(nil) })
        }
        .frame(height: 62)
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
        .frame(height: 104)
        .background(Color(hex: Theme.lcd))
        .overlay(Rectangle().stroke(Color(hex: 0x1C1916), lineWidth: 2))
        .environment(\.colorScheme, .light)
    }
}
