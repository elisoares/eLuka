import AVFoundation
import AppKit

enum SettingsKey {
    static let voiceID = "eluka.voiceID"
    static let rate = "eluka.rate"
    static let volume = "eluka.volume"
    static let pitch = "eluka.pitch"
}

/// Lê as escolhas persistidas pelos @AppStorage da interface.
struct SpeechSettings {
    var voiceID: String
    var rate: Float
    var volume: Float
    var pitch: Float

    static var current: SpeechSettings {
        let d = UserDefaults.standard
        func value(_ key: String, _ fallback: Double) -> Float {
            Float(d.object(forKey: key) == nil ? fallback : d.double(forKey: key))
        }
        return SpeechSettings(
            voiceID: d.string(forKey: SettingsKey.voiceID) ?? "",
            rate: value(SettingsKey.rate, 0.5),
            volume: value(SettingsKey.volume, 1.0),
            pitch: value(SettingsKey.pitch, 1.0)
        )
    }
}

/// Dois motores: vozes do sistema (AVSpeechSynthesizer) e vozes neurais
/// Microsoft (ids "edge:<nome>", via EdgeSpeaker).
final class SpeechManager: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum State { case idle, speaking, paused }

    @Published private(set) var state: State = .idle
    @Published private(set) var highlightRange: NSRange?
    @Published private(set) var highlightColor: NSColor = ColorPalette.colors[0]
    @Published private(set) var currentWord = 0
    @Published private(set) var totalWords = 0
    @Published var errorMessage: String?
    @Published private(set) var levels = [Float](repeating: 0, count: EQ.barCount)
    @Published private(set) var peaks = [Float](repeating: 0, count: EQ.barCount)
    private var resumeLocation: Int?          // posição de retomada após edição em pausa
    private var elapsedBase: TimeInterval = 0
    private var resumedAt: Date?

    private let synthesizer = AVSpeechSynthesizer()
    private let edge = EdgeSpeaker()
    private var usingEdge = false
    private var fullText: NSString = ""
    private var wordStarts: [Int] = []
    private var baseOffset = 0                 // deslocamento do trecho atual dentro de fullText
    private var currentUtterance: AVSpeechUtterance?
    private var lastColorIndex: Int?
    private var pendingRestart = false
    private var restartWork: DispatchWorkItem?
    private var settings = SpeechSettings.current
    private var prefetchWork: DispatchWorkItem?
    /// Fornece o texto atual do editor (usado para pré-sintetizar o início).
    var currentText: (() -> String)?

    override init() {
        super.init()
        synthesizer.delegate = self
        edge.onWord = { [weak self] range in self?.applyWord(range) }
        edge.onFinish = { [weak self] in self?.finish() }
        edge.onError = { [weak self] message in self?.fail(message) }
        edge.onLevels = { [weak self] new in
            guard let self else { return }
            if new.allSatisfy({ $0 == 0 }) { self.levels = new; self.peaks = new; return }
            self.levels = zip(self.levels, new).map { max($1, $0 * 0.8) }   // queda suave das barras
            self.peaks = zip(self.peaks, new).map { max($1, $0 - 0.02) }    // marcador de pico que cai devagar
        }
    }

    // MARK: - Controles

    func play(text: String) {
        guard state == .idle,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        errorMessage = nil
        fullText = text as NSString
        wordStarts = Self.wordStarts(in: fullText)
        totalWords = wordStarts.count
        currentWord = 0
        highlightRange = nil
        lastColorIndex = nil
        pendingRestart = false
        settings = .current
        state = .speaking
        elapsedBase = 0
        resumedAt = Date()
        startEngine(from: 0)
    }

    func pause() {
        guard state == .speaking else { return }
        if usingEdge { edge.pause() } else { synthesizer.pauseSpeaking(at: .immediate) }
        state = .paused
        if let r = resumedAt { elapsedBase += Date().timeIntervalSince(r); resumedAt = nil }
    }

    func resume() {
        guard state == .paused else { return }
        state = .speaking
        resumedAt = Date()
        if pendingRestart {
            pendingRestart = false
            settings = .current
            restartFromCurrentSentence()
        } else if usingEdge {
            edge.resume()
        } else {
            synthesizer.continueSpeaking()
        }
    }

    func stop() {
        restartWork?.cancel()
        currentUtterance = nil            // ignora o didCancel que vem a seguir
        synthesizer.stopSpeaking(at: .immediate)
        edge.stop()
        finish()
    }

    /// Chamado quando voz, velocidade, volume ou tom mudam.
    /// Durante a leitura reinicia do começo da frase atual (com debounce para sliders).
    func settingsDidChange() {
        let old = settings
        settings = .current
        edge.volume = settings.volume
        let onlyVolume = old.voiceID == settings.voiceID && old.rate == settings.rate && old.pitch == settings.pitch
        switch state {
        case .idle:
            schedulePrefetch(delay: 0.8)
        case .paused:
            if !(onlyVolume && usingEdge) { pendingRestart = true }
        case .speaking:
            if onlyVolume && usingEdge { return }   // volume do Microsoft é ao vivo
            restartWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.restartFromCurrentSentence() }
            restartWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
    }

    /// Pré-sintetiza o primeiro trecho (vozes Microsoft) para o Play começar sem espera.
    func schedulePrefetch(delay: TimeInterval = 0.3) {
        prefetchWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .idle, let text = self.currentText?(),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let s = SpeechSettings.current
            guard s.voiceID.hasPrefix("edge:"), EdgeEngine.isAvailable else { return }
            self.edge.prefetch(text: text as NSString,
                               voice: String(s.voiceID.dropFirst("edge:".count)),
                               rate: s.rate, pitch: s.pitch)
        }
        prefetchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// O texto foi editado durante a pausa: remapeia a posição de retomada para o texto novo.
    func textEditedWhilePaused(old: String, new: String) {
        guard state == .paused else { return }
        if new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { stop(); return }
        let o = Array(old.utf16), n = Array(new.utf16)
        var prefix = 0
        while prefix < o.count, prefix < n.count, o[prefix] == n[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < o.count - prefix, suffix < n.count - prefix,
              o[o.count - 1 - suffix] == n[n.count - 1 - suffix] { suffix += 1 }
        let pos = resumeLocation ?? highlightRange?.location ?? baseOffset
        let mapped: Int
        if pos <= prefix { mapped = pos }
        else if pos >= o.count - suffix { mapped = pos + (n.count - o.count) }
        else { mapped = n.count - suffix }          // estava dentro do trecho editado: segue depois dele
        fullText = new as NSString
        wordStarts = Self.wordStarts(in: fullText)
        totalWords = wordStarts.count
        resumeLocation = min(max(0, mapped), fullText.length)
        highlightRange = nil
        currentWord = wordNumber(at: resumeLocation ?? 0)
        pendingRestart = true                       // ao continuar, recomeça a síntese do ponto certo
    }

    /// Volta um parágrafo: se já passou do começo do parágrafo atual, volta ao começo dele;
    /// se está no começo (ou apertou de novo), vai para o parágrafo anterior.
    func previousParagraph() {
        guard state != .idle else { return }
        let pos = resumeLocation ?? highlightRange?.location ?? baseOffset
        var starts: [Int] = []
        fullText.enumerateSubstrings(
            in: NSRange(location: 0, length: fullText.length),
            options: .byParagraphs
        ) { sub, range, _, _ in
            if let sub, !sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                starts.append(range.location)
            }
        }
        guard !starts.isEmpty else { return }
        var idx = starts.lastIndex(where: { $0 <= pos }) ?? 0
        if pos - starts[idx] < 25 && idx > 0 { idx -= 1 }
        jump(to: starts[idx])
    }

    private func jump(to location: Int) {
        restartWork?.cancel()
        resumeLocation = location
        highlightRange = nil
        currentWord = wordNumber(at: location)
        if state == .speaking { restartFromCurrentSentence() } else { pendingRestart = true }
    }

    /// Tempo de leitura em segundos (não conta o tempo em pausa).
    func elapsedSeconds() -> Int {
        let running = resumedAt.map { Date().timeIntervalSince($0) } ?? 0
        return Int(elapsedBase + running)
    }

    /// Chamado quando o equalizador muda (vale ao vivo nas vozes Microsoft).
    func equalizerChanged() { edge.setEQ(EQ.stored()) }

    // MARK: - Internos

    private func startEngine(from start: Int) {
        let offset = min(max(0, start), fullText.length)
        if settings.voiceID.hasPrefix("edge:") {
            usingEdge = true
            currentUtterance = nil
            baseOffset = offset
            edge.setEQ(EQ.stored())
            edge.start(text: fullText, from: offset,
                       voice: String(settings.voiceID.dropFirst("edge:".count)),
                       rate: settings.rate, pitch: settings.pitch, volume: settings.volume)
        } else {
            usingEdge = false
            edge.stop()
            startUtterance(from: offset)
        }
    }

    private func startUtterance(from offset: Int) {
        let utterance = AVSpeechUtterance(string: fullText.substring(from: offset))
        utterance.voice = AVSpeechSynthesisVoice(identifier: settings.voiceID)
        utterance.rate = min(max(settings.rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        utterance.pitchMultiplier = settings.pitch
        utterance.volume = settings.volume
        baseOffset = offset
        currentUtterance = utterance
        synthesizer.speak(utterance)
    }

    private func restartFromCurrentSentence() {
        guard state == .speaking else { return }
        // Continua de onde parou: recomeça na palavra que estava sendo lida.
        let start = resumeLocation ?? highlightRange?.location ?? baseOffset
        resumeLocation = nil
        currentUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)   // didCancel do utterance antigo é ignorado
        edge.stop()
        startEngine(from: start)
    }

    private func sentenceStart(containing location: Int) -> Int {
        var result = 0
        fullText.enumerateSubstrings(
            in: NSRange(location: 0, length: fullText.length),
            options: [.bySentences, .substringNotRequired]
        ) { _, range, _, stop in
            if range.location <= location { result = range.location } else { stop.pointee = true }
        }
        return result
    }

    private func applyWord(_ absolute: NSRange) {
        let range = NSIntersectionRange(absolute, NSRange(location: 0, length: fullText.length))
        guard range.length > 0 else { return }
        let index = ColorPalette.nextIndex(avoiding: lastColorIndex)
        lastColorIndex = index
        highlightColor = ColorPalette.colors[index]
        highlightRange = range
        currentWord = wordNumber(at: range.location + range.length - 1)
    }

    private func fail(_ message: String) {
        stop()
        errorMessage = message
    }

    private func finish() {
        currentUtterance = nil
        pendingRestart = false
        state = .idle
        highlightRange = nil
        currentWord = 0
        elapsedBase = 0
        resumedAt = nil
        resumeLocation = nil
        peaks = [Float](repeating: 0, count: EQ.barCount)
        levels = [Float](repeating: 0, count: EQ.barCount)
    }

    private func wordNumber(at location: Int) -> Int {
        var lo = 0, hi = wordStarts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if wordStarts[mid] <= location { lo = mid + 1 } else { hi = mid }
        }
        return lo   // quantidade de palavras iniciadas até aqui = número (base 1) da palavra
    }

    private static func wordStarts(in text: NSString) -> [Int] {
        var starts: [Int] = []
        text.enumerateSubstrings(
            in: NSRange(location: 0, length: text.length),
            options: [.byWords, .substringNotRequired]
        ) { _, range, _, _ in starts.append(range.location) }
        return starts
    }

    // MARK: - AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                           willSpeakRangeOfSpeechString characterRange: NSRange,
                           utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, utterance === self.currentUtterance else { return }
            self.applyWord(NSRange(location: characterRange.location + self.baseOffset,
                                   length: characterRange.length))
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, utterance === self.currentUtterance else { return }
            self.finish()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, utterance === self.currentUtterance else { return }
            self.finish()
        }
    }
}
