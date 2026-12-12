import AVFoundation
import AppKit
import Accelerate

/// Motor de vozes neurais da Microsoft (via edge-tts em Python, instalado por build.sh).
enum EdgeEngine {
    static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("eLuka", isDirectory: true)
    }
    static var pythonURL: URL { supportDir.appendingPathComponent("venv/bin/python") }
    static var scriptURL: URL? { Bundle.main.url(forResource: "eluka_tts", withExtension: "py") }

    static var isAvailable: Bool {
        scriptURL != nil && FileManager.default.isExecutableFile(atPath: pythonURL.path)
    }
}

/// Equalizador de 5 bandas (aplicado às vozes Microsoft) + barras de nível ao vivo.
enum EQ {
    static let key = "eluka.eq"
    static let frequencies: [Float] = [100, 400, 1000, 3000, 8000]
    static let labels = ["100 Hz", "400 Hz", "1 kHz", "3 kHz", "8 kHz"]
    static let flat = "0,0,0,0,0"
    static let barCount = 16

    static func parse(_ s: String) -> [Double] {
        let v = s.split(separator: ",").compactMap { Double($0) }
        return v.count == frequencies.count ? v : [0, 0, 0, 0, 0]
    }
    static func encode(_ v: [Double]) -> String { v.map { String(Int($0.rounded())) }.joined(separator: ",") }
    static func stored() -> [Float] {
        parse(UserDefaults.standard.string(forKey: key) ?? flat).map { Float($0) }
    }
}

/// Fala o texto em trechos: sintetiza o trecho N+1 enquanto toca o N e
/// usa as fronteiras de palavra do serviço para destacar a palavra atual.
/// O áudio passa por AVAudioEngine (player → EQ → saída) para equalizar e medir o nível.
final class EdgeSpeaker: NSObject {
    private struct Word { let time: Double; let range: NSRange }
    private enum LoadState { case pending, loading, ready }
    private struct Chunk {
        let range: NSRange
        let text: String
        var state: LoadState = .pending
        var audioURL: URL?
        var words: [Word] = []
    }

    var onWord: ((NSRange) -> Void)?
    var onFinish: (() -> Void)?
    var onError: ((String) -> Void)?
    var onLevels: (([Float]) -> Void)?
    var volume: Float = 1 { didSet { if engineReady { node.volume = volume } } }

    private var chunks: [Chunk] = []
    private var generation = 0
    private var index = 0
    private var timer: Timer?
    private var wordIndex = -1
    private var waitingFor: Int?
    private var queuedIndex: Int?
    private var paused = false
    private var voice = ""
    private var rate = "+0%"
    private var pitch = "+0Hz"

    // áudio
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 5)
    private var engineReady = false
    private var playToken = 0
    private var isPlayingChunk = false

    // análise de espectro (thread de áudio)
    private let fftSetup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
    private var hann = [Float](repeating: 0, count: 1024)
    private var lastEmit = CFAbsoluteTimeGetCurrent()

    override init() {
        super.init()
        vDSP_hann_window(&hann, 1024, Int32(vDSP_HANN_NORM))
        setEQ(EQ.stored())
    }

    // MARK: - API

    func start(text: NSString, from start: Int, voice: String, rate: Float, pitch: Float, volume: Float) {
        stop()
        generation += 1
        self.voice = voice
        self.rate = Self.fmtRate(rate)
        self.pitch = Self.fmtPitch(pitch)
        self.volume = volume
        chunks = Self.makeChunks(text, from: start)
        guard !chunks.isEmpty else { onFinish?(); return }
        index = 0
        waitingFor = 0
        request(0)
    }

    private static func fmtRate(_ r: Float) -> String { String(format: "%+d%%", Int(((r - 0.5) * 250).rounded())) }
    private static func fmtPitch(_ p: Float) -> String { String(format: "%+dHz", Int(((p - 1) * 60).rounded())) }

    // MARK: - Pré-síntese do primeiro trecho (a fala começa na hora ao apertar Play)

    private struct Pre {
        let key: String
        var result: Result<(URL, [(Double, String)]), Error>?
        var waiter: ((Result<(URL, [(Double, String)]), Error>) -> Void)?
    }
    private var pre: Pre?

    private func preKey(_ text: String, _ voice: String, _ rate: String, _ pitch: String) -> String {
        "\(voice)|\(rate)|\(pitch)|\(text)"
    }

    private func dropPre() {
        if let r = pre?.result, case .success(let v) = r { try? FileManager.default.removeItem(at: v.0) }
        pre = nil
    }

    /// Sintetiza em segundo plano o primeiro trecho do texto, para o Play responder sem espera.
    func prefetch(text: NSString, voice: String, rate: Float, pitch: Float) {
        guard let first = Self.makeChunks(text, from: 0).first else { return }
        let r = Self.fmtRate(rate), p = Self.fmtPitch(pitch)
        let key = preKey(first.text, voice, r, p)
        if pre?.key == key { return }
        dropPre()
        pre = Pre(key: key)
        let t = first.text
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result: Result<(URL, [(Double, String)]), Error>
            do { result = .success(try Self.synthesize(text: t, voice: voice, rate: r, pitch: p)) }
            catch { result = .failure(error) }
            DispatchQueue.main.async {
                guard let self, self.pre?.key == key else {
                    if case .success(let v) = result { try? FileManager.default.removeItem(at: v.0) }
                    return
                }
                if let w = self.pre?.waiter { self.pre = nil; w(result) }
                else if case .success = result { self.pre?.result = result }
                else { self.pre = nil }      // falha silenciosa: o Play tenta de novo
            }
        }
    }

    func setEQ(_ gains: [Float]) {
        for (i, band) in eq.bands.enumerated() where i < gains.count {
            band.filterType = .parametric
            band.frequency = EQ.frequencies[i]
            band.bandwidth = 1.0
            band.gain = max(-12, min(12, gains[i]))
            band.bypass = false
        }
    }

    func pause() {
        paused = true
        if engineReady { node.pause() }
        timer?.invalidate()
        onLevels?([Float](repeating: 0, count: EQ.barCount))
    }

    func resume() {
        paused = false
        if let q = queuedIndex {
            queuedIndex = nil
            play(q)
        } else if engineReady, isPlayingChunk {
            node.play()
            startTimer()
        }
    }

    func stop() {
        generation += 1
        playToken += 1
        timer?.invalidate()
        if engineReady { node.stop() }
        isPlayingChunk = false
        for c in chunks { if let u = c.audioURL { try? FileManager.default.removeItem(at: u) } }
        chunks = []
        waitingFor = nil
        queuedIndex = nil
        paused = false
        wordIndex = -1
        onLevels?([Float](repeating: 0, count: EQ.barCount))
    }

    // MARK: - Fila de trechos

    private func request(_ i: Int) {
        guard i < chunks.count, chunks[i].state == .pending else { return }
        chunks[i].state = .loading
        let gen = generation
        let text = chunks[i].text
        let voice = self.voice, rate = self.rate, pitch = self.pitch
        if i == 0, let p = pre, p.key == preKey(text, voice, rate, pitch) {
            if let r = p.result {
                pre = nil
                DispatchQueue.main.async { [weak self] in self?.finished(i, gen, r) }
            } else {
                pre?.waiter = { [weak self] r in self?.finished(i, gen, r) }
            }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<(URL, [(Double, String)]), Error>
            do { result = .success(try Self.synthesize(text: text, voice: voice, rate: rate, pitch: pitch)) }
            catch { result = .failure(error) }
            DispatchQueue.main.async { self?.finished(i, gen, result) }
        }
    }

    private func finished(_ i: Int, _ gen: Int, _ result: Result<(URL, [(Double, String)]), Error>) {
        guard gen == generation, i < chunks.count else {
            if case .success(let r) = result { try? FileManager.default.removeItem(at: r.0) }
            return
        }
        switch result {
        case .failure(let error):
            generation += 1
            onError?(error.localizedDescription)
        case .success(let (url, raw)):
            let ns = chunks[i].text as NSString
            var cursor = 0
            var words: [Word] = []
            for (t, w) in raw {
                let r = ns.range(of: w, options: [], range: NSRange(location: cursor, length: ns.length - cursor))
                guard r.location != NSNotFound else { continue }
                words.append(Word(time: t, range: NSRange(location: chunks[i].range.location + r.location, length: r.length)))
                cursor = r.location + r.length
            }
            chunks[i].audioURL = url
            chunks[i].words = words
            chunks[i].state = .ready
            if waitingFor == i { play(i) }
        }
    }

    // MARK: - Reprodução (AVAudioEngine)

    private func prepareEngine(format: AVAudioFormat) throws {
        if !engineReady {
            engine.attach(node)
            engine.attach(eq)
            engine.connect(node, to: eq, format: format)
            engine.connect(eq, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
                self?.analyze(buffer)
            }
            engine.prepare()
            engineReady = true
        }
        if !engine.isRunning { try engine.start() }
    }

    private func play(_ i: Int) {
        waitingFor = nil
        if paused { queuedIndex = i; return }
        guard i < chunks.count, let url = chunks[i].audioURL else { return }
        do {
            let file = try AVAudioFile(forReading: url)
            try prepareEngine(format: file.processingFormat)
            playToken += 1
            let token = playToken
            node.stop()                       // zera a linha do tempo do player
            node.volume = volume
            node.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                DispatchQueue.main.async { self?.chunkEnded(token) }
            }
            index = i
            wordIndex = -1
            node.play()
            isPlayingChunk = true
            startTimer()
            request(i + 1)
        } catch {
            generation += 1
            onError?("Falha ao tocar o áudio: \(error.localizedDescription)")
        }
    }

    private func chunkEnded(_ token: Int) {
        guard token == playToken, index < chunks.count else { return }
        timer?.invalidate()
        isPlayingChunk = false
        if let u = chunks[index].audioURL { try? FileManager.default.removeItem(at: u) }
        chunks[index].audioURL = nil
        let next = index + 1
        if next >= chunks.count {
            onLevels?([Float](repeating: 0, count: EQ.barCount))
            onFinish?()
        } else if chunks[next].state == .ready {
            play(next)
        } else {
            waitingFor = next
            request(next)
        }
    }

    // MARK: - Destaque sincronizado

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard engineReady, isPlayingChunk, index < chunks.count,
              let nodeTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: nodeTime) else { return }
        let now = Double(playerTime.sampleTime) / playerTime.sampleRate
        let words = chunks[index].words
        var i = wordIndex
        while i + 1 < words.count && words[i + 1].time <= now { i += 1 }
        if i != wordIndex && i >= 0 {
            wordIndex = i
            onWord?(words[i].range)
        }
    }

    // MARK: - Espectro para as barras (roda na thread de áudio)

    private func analyze(_ buffer: AVAudioPCMBuffer) {
        let nowT = CFAbsoluteTimeGetCurrent()
        guard nowT - lastEmit >= 0.04,
              let channel = buffer.floatChannelData?[0], buffer.frameLength >= 1024 else { return }
        lastEmit = nowT

        var samples = [Float](repeating: 0, count: 1024)
        vDSP_vmul(channel, 1, hann, 1, &samples, 1, 1024)
        var real = [Float](repeating: 0, count: 512)
        var imag = [Float](repeating: 0, count: 512)
        var mags = [Float](repeating: 0, count: 512)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                samples.withUnsafeBufferPointer { sp in
                    sp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: 512) {
                        vDSP_ctoz($0, 2, &split, 1, 512)
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, 10, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, 512)
            }
        }

        let sampleRate = Float(buffer.format.sampleRate)
        let binHz = sampleRate / 1024
        let bars = EQ.barCount
        var levels = [Float](repeating: 0, count: bars)
        for b in 0..<bars {
            let lo = 80 * powf(9000 / 80, Float(b) / Float(bars))
            let hi = 80 * powf(9000 / 80, Float(b + 1) / Float(bars))
            let i0 = max(1, Int(lo / binHz))
            let i1 = min(511, max(i0 + 1, Int(hi / binHz)))
            var sum: Float = 0
            for i in i0..<i1 { sum += mags[i] }
            let mean = sum / Float(i1 - i0)
            let db = 10 * log10f(mean / (1024 * 1024 / 4) + 1e-12)
            levels[b] = max(0, min(1, (db + 80) / 55))
        }
        DispatchQueue.main.async { [weak self] in self?.onLevels?(levels) }
    }

    // MARK: - Síntese (processo Python)

    private static func synthesize(text: String, voice: String, rate: String, pitch: String) throws -> (URL, [(Double, String)]) {
        guard let script = EdgeEngine.scriptURL else {
            throw NSError(domain: "eLuka", code: 10, userInfo: [NSLocalizedDescriptionKey: "Motor Microsoft não encontrado no app."])
        }
        let tmp = FileManager.default.temporaryDirectory
        let id = UUID().uuidString
        let textURL = tmp.appendingPathComponent("eluka-\(id).txt")
        let audioURL = tmp.appendingPathComponent("eluka-\(id).mp3")
        try text.write(to: textURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: textURL) }

        let proc = Process()
        proc.executableURL = EdgeEngine.pythonURL
        // "--rate=-8%": com espaço, o argparse trata valores negativos como opção nova
        proc.arguments = [script.path, "--voice", voice, "--rate=\(rate)", "--pitch=\(pitch)",
                          "--text-file", textURL.path, "--out", audioURL.path]
        let out = Pipe(), err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        try proc.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: audioURL)
            let msg = String(data: errData, encoding: .utf8)?
                .split(separator: "\n").last.map(String.init) ?? "erro desconhecido"
            throw NSError(domain: "eLuka", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "Voz Microsoft falhou (precisa de internet): \(msg)"
            ])
        }

        var words: [(Double, String)] = []
        for line in String(decoding: outData, as: UTF8.self).split(separator: "\n") {
            guard let d = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let t = o["t"] as? Double, let w = o["w"] as? String else { continue }
            words.append((t, w))
        }
        return (audioURL, words)
    }

    // MARK: - Divisão em trechos

    private static func makeChunks(_ text: NSString, from start: Int) -> [Chunk] {
        guard start < text.length else { return [] }
        var ranges: [NSRange] = []
        var curStart = -1, curEnd = 0
        text.enumerateSubstrings(
            in: NSRange(location: start, length: text.length - start),
            options: [.bySentences, .substringNotRequired]
        ) { _, _, enclosing, _ in
            if curStart < 0 { curStart = enclosing.location }
            curEnd = enclosing.location + enclosing.length
            // trechos crescentes: o primeiro é uma frase só (curta) para a fala começar logo
            let limit = ranges.count == 0 ? 1 : (ranges.count == 1 ? 100 : (ranges.count == 2 ? 400 : 700))
            if curEnd - curStart >= limit {
                ranges.append(NSRange(location: curStart, length: curEnd - curStart))
                curStart = -1
            }
        }
        if curStart >= 0 { ranges.append(NSRange(location: curStart, length: curEnd - curStart)) }

        // primeiro trecho longo: separa a cabeça (~70 caracteres, em pontuação ou espaço)
        if let r0 = ranges.first, r0.length > 70 {
            var cut = NSNotFound
            let punct = CharacterSet(charactersIn: ",;:–—")
            let win = NSRange(location: r0.location + 25, length: 45)
            let p = text.rangeOfCharacter(from: punct, options: .backwards, range: win)
            if p.location != NSNotFound { cut = p.location + 1 }
            else {
                let w = text.rangeOfCharacter(from: .whitespaces, options: .backwards, range: win)
                if w.location != NSNotFound { cut = w.location + 1 }
            }
            if cut != NSNotFound, cut < r0.location + r0.length {
                ranges[0] = NSRange(location: r0.location, length: cut - r0.location)
                ranges.insert(NSRange(location: cut, length: r0.location + r0.length - cut), at: 1)
            }
        }

        var split: [NSRange] = []
        for r in ranges {
            var rem = r
            while rem.length > 1500 {
                let ws = text.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards,
                                               range: NSRange(location: rem.location + 600, length: 500))
                let cut = ws.location != NSNotFound ? ws.location + 1 : rem.location + 1000
                split.append(NSRange(location: rem.location, length: cut - rem.location))
                rem = NSRange(location: cut, length: rem.location + rem.length - cut)
            }
            split.append(rem)
        }
        return split.compactMap { r in
            let s = text.substring(with: r)
            return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : Chunk(range: r, text: s)
        }
    }
}
