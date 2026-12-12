import SwiftUI
import AppKit
import UniformTypeIdentifiers
import NaturalLanguage

// MARK: - Idioma detectado

enum DetectedLang: String {
    case pt, en, it, de

    var flag: String { ["pt": "🇧🇷", "en": "🇬🇧", "it": "🇮🇹", "de": "🇩🇪"][rawValue]! }
    var name: String { ["pt": "Português", "en": "Inglês", "it": "Italiano", "de": "Alemão"][rawValue]! }
    var voiceID: String {
        switch self {
        case .pt: return "edge:pt-BR-AntonioNeural"
        case .en: return "edge:en-US-AndrewNeural"
        case .it: return "edge:it-IT-DiegoNeural"
        case .de: return "edge:de-DE-FlorianMultilingualNeural"
        }
    }
    var voiceName: String {
        switch self { case .pt: return "Antonio"; case .en: return "Andrew"; case .it: return "Diego"; case .de: return "Florian" }
    }

    static func detect(_ text: String) -> DetectedLang? {
        let sample = String(text.prefix(1500))
        guard sample.trimmingCharacters(in: .whitespacesAndNewlines).count >= 8 else { return nil }
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.portuguese, .english, .italian, .german]
        r.processString(sample)
        switch r.dominantLanguage {
        case .portuguese: return .pt
        case .english: return .en
        case .italian: return .it
        case .german: return .de
        default: return nil
        }
    }
}

// MARK: - Modelo do app (texto + ações compartilhadas entre botões e menus)

final class AppModel: NSObject, ObservableObject {
    @Published var text = "" {
        didSet {
            detected = DetectedLang.detect(text)
            if speech.state == .paused && oldValue != text {
                speech.textEditedWhilePaused(old: oldValue, new: text)
            }
            // Colagem direta no editor (⌘V): texto novo grande de uma vez → escolhe a voz do idioma
            if !suppressAuto && speech.state == .idle && !text.isEmpty
                && (oldValue.isEmpty || text.count - oldValue.count > 40) {
                autoSelectVoice()
            }
        }
    }
    @Published private(set) var detected: DetectedLang?
    private var suppressAuto = false

    /// Troca a voz para a padrão do idioma detectado (só vozes Microsoft).
    func autoSelectVoice() {
        guard EdgeEngine.isAvailable, let d = DetectedLang.detect(text) else { return }
        UserDefaults.standard.set(d.voiceID, forKey: SettingsKey.voiceID)
        speech.schedulePrefetch()
    }
    let speech: SpeechManager

    /// Acesso para o serviço do macOS ("Dai Luca, parla!"), que chega fora da hierarquia SwiftUI.
    static weak var shared: AppModel?

    init(speech: SpeechManager) {
        self.speech = speech
        super.init()
        Self.shared = self
        speech.currentText = { [weak self] in self?.text ?? "" }
    }

    /// Texto vindo de fora (menu Serviços): substitui o conteúdo e lê na hora.
    func readExternal(_ incoming: String) {
        speech.stop()
        suppressAuto = true            // a voz já veio escolhida pelo menu Serviços
        text = incoming
        suppressAuto = false
        NSApp.activate(ignoringOtherApps: true)
        speech.play(text: incoming)
    }

    var canPlay: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func playOrResume() {
        switch speech.state {
        case .idle: if canPlay { speech.play(text: text) }
        case .paused: speech.resume()
        case .speaking: break
        }
    }

    func pause() { speech.pause() }
    func stop() { speech.stop() }

    func togglePlayPause() {
        if speech.state == .speaking { speech.pause() } else { playOrResume() }
    }

    func clear() {
        speech.stop()
        text = ""
    }

    /// Substitui o texto pelo conteúdo do clipboard.
    func pasteFromClipboard() {
        guard let s = NSPasteboard.general.string(forType: .string),
              !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            NSSound.beep()
            return
        }
        speech.stop()
        text = s
        autoSelectVoice()
    }

    func importText() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Escolha um arquivo .txt para importar"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        var encoding = String.Encoding.utf8
        let content = (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, usedEncoding: &encoding))
            ?? (try? String(contentsOf: url, encoding: .isoLatin1))
        guard let content else {
            NSAlert(error: NSError(domain: "eLuka", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Não foi possível ler o arquivo como texto."
            ])).runModal()
            return
        }
        speech.stop()
        text = content
        autoSelectVoice()
    }

    func exportText() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "eLuka.txt"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

// MARK: - Interface

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var speech: SpeechManager
    @EnvironmentObject private var catalog: VoiceCatalog

    @AppStorage(SettingsKey.voiceID) private var voiceID = ""
    @AppStorage(SettingsKey.rate) private var rate = 0.5
    @AppStorage(SettingsKey.volume) private var volume = 1.0
    @AppStorage(SettingsKey.pitch) private var pitch = 1.0
    @AppStorage(EQ.key) private var eqString = EQ.flat
    @AppStorage("eluka.eqOpen") private var eqOpen = true

    var body: some View {
        VStack(spacing: 12) {
            controlBar
            if let message = speech.errorMessage {
                banner(message, button: "Fechar") { speech.errorMessage = nil }
            }
            if !EdgeEngine.isAvailable {
                banner("Vozes neurais Microsoft indisponíveis: motor não instalado. Rode ./build.sh na pasta do projeto (precisa de internet). Enquanto isso, só vozes do sistema.",
                       button: "Recarregar") { catalog.reload() }
            }
            if !catalog.missingLanguages.isEmpty { warningBanner }
            equalizerPanel
            editor
            statusBar
        }
        .padding(16)
        .frame(minWidth: 700, minHeight: 600)
        .onAppear { if !catalog.contains(voiceID) { voiceID = catalog.defaultVoiceID() } }
        .onChange(of: voiceID) { _, _ in speech.settingsDidChange() }
        .onChange(of: rate) { _, _ in speech.settingsDidChange() }
        .onChange(of: volume) { _, _ in speech.settingsDidChange() }
        .onChange(of: pitch) { _, _ in speech.settingsDidChange() }
        .onChange(of: eqString) { _, _ in speech.equalizerChanged() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            catalog.reload()
        }
    }

    private var voiceSelection: Binding<String> {
        Binding(
            get: { catalog.contains(voiceID) ? voiceID : catalog.defaultVoiceID() },
            set: { voiceID = $0 }
        )
    }

    // MARK: Barra superior

    private var controlBar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text("Voz").font(.callout.weight(.medium))
                Picker("Voz", selection: voiceSelection) {
                    ForEach(catalog.sections) { section in
                        Section(section.title) {
                            ForEach(section.voices) { voice in
                                Text(voice.displayName).tag(voice.id)
                            }
                        }
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .disabled(catalog.sections.isEmpty)

                languageBadge
            }
            .controlSize(.large)

            HStack(spacing: 20) {
                SliderField(title: "Velocidade", value: $rate, range: 0.3...0.7, step: 0.01,
                            display: String(format: "%.2f", rate))
                SliderField(title: "Volume", value: $volume, range: 0...1, step: 0.01,
                            display: "\(Int((volume * 100).rounded()))%")
                SliderField(title: "Tom", value: $pitch, range: 0.5...2.0, step: 0.05,
                            display: String(format: "%.2f", pitch))
                Button {
                    rate = 0.5; volume = 1.0; pitch = 1.0; eqString = EQ.flat
                } label: {
                    Label("Padrão", systemImage: "arrow.counterclockwise")
                }
                .disabled(rate == 0.5 && volume == 1.0 && pitch == 1.0 && EQ.parse(eqString).allSatisfy { $0 == 0 })
                .help("Restaurar velocidade, volume, tom e equalizador originais")
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.3)))
    }

    private var languageBadge: some View {
        HStack(spacing: 6) {
            if let d = model.detected {
                Text(d.flag).font(.system(size: 20))
                Text("Idioma detectado: \(d.name)").font(.callout.weight(.semibold))
            } else {
                Text("🏳️").font(.system(size: 20))
                Text("Idioma: aguardando texto").font(.callout)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(Color.secondary.opacity(0.18), in: Capsule())
        .help("Ao colar um texto, a voz muda sozinha: Português → Antonio, Inglês → Andrew, Italiano → Diego, Alemão → Florian")
    }

    private func banner(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(button, action: action)
        }
        .padding(12)
        .background(Color.orange.opacity(0.2), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.orange.opacity(0.6)))
    }

    // MARK: Aviso de vozes ausentes

    private var warningBanner: some View {
        let names = catalog.missingLanguages.map(\.title).joined(separator: ", ")
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            Text("Nenhuma voz instalada para: \(names). Instale em Ajustes do Sistema > Acessibilidade > Fala (Conteúdo Falado) > Voz do Sistema > Gerenciar Vozes…")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Abrir Ajustes") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("Recarregar") { catalog.reload() }
        }
        .padding(12)
        .background(Color.orange.opacity(0.2), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.orange.opacity(0.6)))
    }

    // MARK: Equalizador

    private func eqBinding(_ i: Int) -> Binding<Double> {
        Binding(
            get: { EQ.parse(eqString)[i] },
            set: { v in var all = EQ.parse(eqString); all[i] = v; eqString = EQ.encode(all) }
        )
    }

    private static let presets: [(String, [Double])] = [
        ("Plano", [0, 0, 0, 0, 0]),
        ("Voz clara", [-3, -2, 2, 4, 3]),
        ("Graves", [6, 3, 0, -2, -3]),
        ("Brilho", [-2, -1, 1, 4, 6]),
        ("Rádio", [-6, -2, 3, 5, -2])
    ]

    private var transportButtons: some View {
        let cols = [GridItem(.fixed(118), spacing: 8), GridItem(.fixed(118), spacing: 8)]
        return LazyVGrid(columns: cols, spacing: 8) {
            Button { model.playOrResume() } label: {
                Label(speech.state == .paused ? "Continuar" : "Play", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(speech.state == .speaking || (speech.state == .idle && !model.canPlay))
            .help("Reproduzir (⌘↩)")

            Button { model.pause() } label: {
                Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity)
            }
            .disabled(speech.state != .speaking)
            .help("Pausar (⌘↩)")

            Button { speech.previousParagraph() } label: {
                Label("Voltar", systemImage: "backward.end.fill").frame(maxWidth: .infinity)
            }
            .disabled(speech.state == .idle)
            .help("Voltar um parágrafo (⌥⌘←)")

            Button { model.stop() } label: {
                Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
            }
            .disabled(speech.state == .idle)
            .help("Parar (Esc)")

            Button { model.pasteFromClipboard() } label: {
                Label("Colar", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
            }
            .help("Colar o texto do clipboard (substitui o texto atual)")

            Button { model.clear() } label: {
                Label("Limpar", systemImage: "trash").frame(maxWidth: .infinity)
            }
            .disabled(model.text.isEmpty)
            .help("Apagar todo o texto (⌘K)")
        }
        .controlSize(.large)
        .frame(width: 244)
    }

    private var equalizerPanel: some View {
        VStack(spacing: 8) {
            HStack {
                Button {
                    eqOpen.toggle()
                } label: {
                    Label("Equalizador", systemImage: eqOpen ? "chevron.down" : "chevron.right")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.plain)
                Spacer()
                if eqOpen {
                    Text("Vale para as vozes Microsoft")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Menu("Predefinição") {
                        ForEach(Self.presets, id: \.0) { name, gains in
                            Button(name) { eqString = EQ.encode(gains) }
                        }
                    }
                    .fixedSize()
                }
            }
            HStack(alignment: .bottom, spacing: 16) {
                transportButtons
                Divider().frame(height: 110)
                LEDDisplay(speech: speech)
                    .frame(height: 118)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.3)))
    }

    // MARK: Editor

    private var editor: some View {
        TextViewRepresentable(
            text: $model.text,
            isEditable: speech.state != .speaking,
            highlightRange: speech.highlightRange,
            highlightColor: speech.highlightColor
        )
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.4)))
        .overlay(alignment: .topLeading) {
            if model.text.isEmpty {
                Text("Cole ou digite o texto aqui…")
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 19)
                    .padding(.top, 14)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Barra de status

    private var statusBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle().fill(stateColor).frame(width: 10, height: 10)
                Text(stateLabel).font(.callout.weight(.semibold))
            }
            .frame(width: 100, alignment: .leading)

            if speech.state == .idle {
                Text("\(wordCount) palavras · \(model.text.count) caracteres")
                    .font(.callout)
            } else {
                ProgressView(value: Double(speech.currentWord), total: Double(max(speech.totalWords, 1)))
                    .frame(width: 240)
                Text("Palavra \(speech.currentWord) de \(speech.totalWords)")
                    .font(.callout.monospacedDigit())
                Text(speech.state == .paused
                     ? "Pausado: edite à vontade; ao continuar, segue daqui"
                     : (speech.currentWord == 0
                        ? "Preparando a voz (conexão com a Microsoft)…"
                        : "Edição bloqueada durante a leitura (pause para editar)"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            readingTimeView
        }
        .padding(.horizontal, 4)
    }

    /// Tempo de leitura estimado (~160 palavras/min na velocidade 0.50, ajustado pela velocidade).
    private var estimatedSeconds: Int {
        let wpm = max(60.0, 160.0 * (1.0 + (rate - 0.5) * 2.5))
        let words = speech.state == .idle ? wordCount : max(speech.totalWords, 1)
        return Int((Double(words) / wpm * 60.0).rounded())
    }

    private static func clock(_ s: Int) -> String {
        String(format: "%d:%02d", s / 60, s % 60)
    }

    private var readingTimeView: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            HStack(spacing: 6) {
                Image(systemName: "clock")
                if speech.state == .idle {
                    Text("Tempo de leitura: ~\(Self.clock(estimatedSeconds))")
                } else {
                    Text("Tempo: \(Self.clock(speech.elapsedSeconds())) de ~\(Self.clock(max(estimatedSeconds, speech.elapsedSeconds())))")
                }
            }
            .font(.callout.monospacedDigit())
        }
    }

    private var wordCount: Int {
        model.text.split(whereSeparator: \.isWhitespace).count
    }

    private var stateLabel: String {
        switch speech.state {
        case .idle: return "PARADO"
        case .speaking: return "LENDO"
        case .paused: return "PAUSADO"
        }
    }

    private var stateColor: Color {
        switch speech.state {
        case .idle: return .gray
        case .speaking: return .green
        case .paused: return .orange
        }
    }
}

// MARK: - Slider com rótulo e valor

struct SliderField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let display: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout.weight(.medium))
                Spacer()
                Text(display).font(.callout.monospacedDigit())
            }
            Slider(value: $value, in: range, step: step)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Display LED (estilo analisador de espectro clássico)

struct LEDDisplay: View {
    @ObservedObject var speech: SpeechManager

    private let bg = Color(red: 0.03, green: 0.06, blue: 0.04)

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                stateIcon
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    SevenSegmentText(text: Self.format(speech.elapsedSeconds()))
                }
                Spacer(minLength: 4)
                Text(stateLabel)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.35, green: 1.0, blue: 0.4))
            }
            .frame(height: 38)
            bars
        }
        .padding(10)
        .background(bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.white.opacity(0.18)))
    }

    private var stateLabel: String {
        switch speech.state {
        case .idle: return "PARADO"
        case .speaking: return "LENDO"
        case .paused: return "PAUSADO"
        }
    }

    @ViewBuilder private var stateIcon: some View {
        switch speech.state {
        case .speaking:
            Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(Color(red: 0.35, green: 1.0, blue: 0.4))
        case .paused:
            Image(systemName: "pause.fill").font(.system(size: 20)).foregroundStyle(Color(red: 1.0, green: 0.85, blue: 0.2))
        case .idle:
            Image(systemName: "stop.fill").font(.system(size: 20)).foregroundStyle(Color(red: 0.55, green: 0.6, blue: 0.55))
        }
    }

    private var bars: some View {
        Canvas { ctx, size in
            let n = max(speech.levels.count, 1)
            let rows = 10
            let gapX: CGFloat = 3, gapY: CGFloat = 2
            let cw = (size.width - gapX * CGFloat(n - 1)) / CGFloat(n)
            let ch = (size.height - gapY * CGFloat(rows - 1)) / CGFloat(rows)
            for c in 0..<n {
                let lit = Int((CGFloat(speech.levels[c]) * CGFloat(rows)).rounded())
                let peak = min(rows - 1, Int((CGFloat(speech.peaks[c]) * CGFloat(rows)).rounded()))
                for r in 0..<rows {
                    let rect = CGRect(x: CGFloat(c) * (cw + gapX),
                                      y: size.height - CGFloat(r + 1) * ch - CGFloat(r) * gapY,
                                      width: cw, height: ch)
                    let frac = Double(r) / Double(rows)
                    let on: Color = frac < 0.55 ? Color(red: 0.25, green: 0.95, blue: 0.25)
                        : (frac < 0.85 ? Color(red: 1.0, green: 0.88, blue: 0.15) : Color(red: 1.0, green: 0.4, blue: 0.2))
                    var color = Color(red: 0.07, green: 0.16, blue: 0.08)         // célula apagada
                    if r < lit { color = on }
                    if r == peak && peak >= lit && speech.peaks[c] > 0.05 { color = Color(white: 0.85) }
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
                }
            }
        }
    }

    static func format(_ total: Int) -> String {
        String(format: "%02d:%02d", min(total / 60, 99), total % 60)
    }
}

/// Relógio de 7 segmentos (MM:SS) com segmentos apagados visíveis.
struct SevenSegmentText: View {
    let text: String
    private let lit = Color(red: 0.3, green: 1.0, blue: 0.35)
    private let dim = Color(red: 0.07, green: 0.2, blue: 0.09)

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(text.enumerated()), id: \.offset) { _, ch in
                if ch == ":" {
                    VStack(spacing: 12) {
                        Rectangle().fill(lit).frame(width: 4, height: 4)
                        Rectangle().fill(lit).frame(width: 4, height: 4)
                    }
                } else {
                    digit(ch)
                }
            }
        }
    }

    private static let map: [Character: Set<Character>] = [
        "0": ["a", "b", "c", "d", "e", "f"], "1": ["b", "c"], "2": ["a", "b", "d", "e", "g"],
        "3": ["a", "b", "c", "d", "g"], "4": ["b", "c", "f", "g"], "5": ["a", "c", "d", "f", "g"],
        "6": ["a", "c", "d", "e", "f", "g"], "7": ["a", "b", "c"],
        "8": ["a", "b", "c", "d", "e", "f", "g"], "9": ["a", "b", "c", "d", "f", "g"]
    ]

    private func digit(_ ch: Character) -> some View {
        let on = Self.map[ch] ?? []
        return Canvas { ctx, size in
            let w = size.width, h = size.height, t: CGFloat = 4
            func seg(_ id: Character, _ r: CGRect) {
                ctx.fill(Path(roundedRect: r, cornerRadius: 1.5), with: .color(on.contains(id) ? lit : dim))
            }
            seg("a", CGRect(x: t, y: 0, width: w - 2 * t, height: t))
            seg("g", CGRect(x: t, y: h / 2 - t / 2, width: w - 2 * t, height: t))
            seg("d", CGRect(x: t, y: h - t, width: w - 2 * t, height: t))
            seg("f", CGRect(x: 0, y: t, width: t, height: h / 2 - t * 1.5))
            seg("b", CGRect(x: w - t, y: t, width: t, height: h / 2 - t * 1.5))
            seg("e", CGRect(x: 0, y: h / 2 + t / 2, width: t, height: h / 2 - t * 1.5))
            seg("c", CGRect(x: w - t, y: h / 2 + t / 2, width: t, height: h / 2 - t * 1.5))
        }
        .frame(width: 22, height: 36)
    }
}
