import AVFoundation

enum VoiceLanguage: String, CaseIterable, Identifiable {
    case portuguese = "pt"
    case english = "en"
    case italian = "it"
    case german = "de"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .portuguese: return "Português"
        case .english: return "Inglês"
        case .italian: return "Italiano"
        case .german: return "Alemão"
        }
    }
}

enum VoiceGender: Int, CaseIterable {
    case male, female, unspecified

    var title: String {
        switch self {
        case .male: return "Masculino"
        case .female: return "Feminino"
        case .unspecified: return "Não especificado"
        }
    }
}

struct VoiceEntry: Identifiable, Hashable {
    let id: String
    let baseName: String
    let language: VoiceLanguage
    let languageLabel: String
    let gender: VoiceGender
    let quality: Int

    var displayName: String {
        var s = "\(baseName) — \(languageLabel)"
        if id.hasPrefix("edge:") { s += " · Neural Microsoft" }
        else if quality >= 3 { s += " · Premium" } else if quality == 2 { s += " · Aprimorada" }
        return s
    }
}

struct VoiceSection: Identifiable {
    let language: VoiceLanguage
    let gender: VoiceGender
    let voices: [VoiceEntry]

    var id: String { "\(language.rawValue)-\(gender.rawValue)" }
    var title: String { "\(language.title) · \(gender.title)" }
}

/// Lista as vozes instaladas, filtra por idioma (PT/EN/IT/DE) e separa por gênero.
final class VoiceCatalog: ObservableObject {
    @Published private(set) var sections: [VoiceSection] = []
    @Published private(set) var missingLanguages: [VoiceLanguage] = []
    private(set) var entries: [VoiceEntry] = []

    init() { reload() }

    func reload() {
        var found: [VoiceEntry] = []
        let edgeOK = EdgeEngine.isAvailable
        if edgeOK { found += Self.edgeEntries() }
        for voice in AVSpeechSynthesisVoice.speechVoices() {
            let code = String(voice.language.prefix(2)).lowercased()
            guard let lang = VoiceLanguage(rawValue: code) else { continue }
            if lang == .portuguese {
                // Só pt-BR (nunca Portugal) e só como reserva: com o motor Microsoft, nenhuma voz do sistema.
                if edgeOK || voice.language.replacingOccurrences(of: "_", with: "-") != "pt-BR" { continue }
            }
            let base = Self.baseName(voice.name)
            if Self.novelty.contains(base.lowercased()) { continue }
            found.append(VoiceEntry(
                id: voice.identifier,
                baseName: base,
                language: lang,
                languageLabel: Self.languageLabel(voice.language),
                gender: Self.gender(of: voice, baseName: base),
                quality: voice.quality.rawValue
            ))
        }
        found.sort {
            if $0.quality != $1.quality { return $0.quality > $1.quality }
            return $0.baseName.localizedCaseInsensitiveCompare($1.baseName) == .orderedAscending
        }

        guard found != entries else { return }
        entries = found

        var built: [VoiceSection] = []
        for lang in VoiceLanguage.allCases {
            for gender in VoiceGender.allCases {
                let list = found.filter { $0.language == lang && $0.gender == gender }
                if !list.isEmpty { built.append(VoiceSection(language: lang, gender: gender, voices: list)) }
            }
        }
        sections = built
        missingLanguages = VoiceLanguage.allCases.filter { lang in !found.contains { $0.language == lang } }
    }

    func contains(_ id: String) -> Bool { entries.contains { $0.id == id } }

    /// Melhor voz no idioma preferido do sistema; senão a primeira disponível.
    func defaultVoiceID() -> String {
        if contains("edge:pt-BR-FranciscaNeural") { return "edge:pt-BR-FranciscaNeural" }
        for tag in Locale.preferredLanguages {
            guard let lang = VoiceLanguage(rawValue: String(tag.prefix(2)).lowercased()) else { continue }
            if let best = entries.filter({ $0.language == lang }).max(by: { $0.quality < $1.quality }) {
                return best.id
            }
        }
        return entries.first?.id ?? ""
    }

    // MARK: - Vozes neurais Microsoft

    /// (nome curto do serviço, gênero)
    private static let edgeList: [(String, VoiceGender)] = [
        ("pt-BR-FranciscaNeural", .female), ("pt-BR-ThalitaMultilingualNeural", .female),
        ("pt-BR-AntonioNeural", .male),
        ("en-US-AvaNeural", .female), ("en-US-EmmaNeural", .female), ("en-US-AriaNeural", .female),
        ("en-US-JennyNeural", .female), ("en-US-MichelleNeural", .female), ("en-US-AnaNeural", .female),
        ("en-US-AvaMultilingualNeural", .female), ("en-US-EmmaMultilingualNeural", .female),
        ("en-US-AndrewNeural", .male), ("en-US-BrianNeural", .male), ("en-US-GuyNeural", .male),
        ("en-US-ChristopherNeural", .male), ("en-US-RogerNeural", .male), ("en-US-EricNeural", .male),
        ("en-US-SteffanNeural", .male), ("en-US-AndrewMultilingualNeural", .male),
        ("en-US-BrianMultilingualNeural", .male),
        ("en-GB-SoniaNeural", .female), ("en-GB-LibbyNeural", .female), ("en-GB-MaisieNeural", .female),
        ("en-GB-RyanNeural", .male), ("en-GB-ThomasNeural", .male),
        ("en-AU-NatashaNeural", .female), ("en-AU-WilliamMultilingualNeural", .male),
        ("it-IT-ElsaNeural", .female), ("it-IT-IsabellaNeural", .female),
        ("it-IT-DiegoNeural", .male), ("it-IT-GiuseppeMultilingualNeural", .male),
        ("de-DE-KatjaNeural", .female), ("de-DE-AmalaNeural", .female),
        ("de-DE-SeraphinaMultilingualNeural", .female),
        ("de-DE-ConradNeural", .male), ("de-DE-KillianNeural", .male),
        ("de-DE-FlorianMultilingualNeural", .male)
    ]

    private static func edgeEntries() -> [VoiceEntry] {
        edgeList.compactMap { short, gender in
            let parts = short.split(separator: "-", maxSplits: 2).map(String.init)
            guard parts.count == 3,
                  let lang = VoiceLanguage(rawValue: parts[0].lowercased()) else { return nil }
            var name = parts[2].replacingOccurrences(of: "Neural", with: "")
            if name.hasSuffix("Multilingual") {
                name = String(name.dropLast("Multilingual".count)) + " (Multilingual)"
            }
            return VoiceEntry(id: "edge:" + short, baseName: name, language: lang,
                              languageLabel: languageLabel("\(parts[0])-\(parts[1])"),
                              gender: gender, quality: 4)
        }
    }

    // MARK: - Helpers

    /// "Eddy (Português (Brasil))" -> "Eddy"; "Zoe (Premium)" -> "Zoe".
    private static func baseName(_ name: String) -> String {
        let head = name.components(separatedBy: " (").first ?? name
        return head.trimmingCharacters(in: .whitespaces)
    }

    private static func languageLabel(_ code: String) -> String {
        let id = code.replacingOccurrences(of: "-", with: "_")
        let label = Locale(identifier: "pt_BR").localizedString(forIdentifier: id) ?? code
        return label.prefix(1).uppercased() + label.dropFirst()
    }

    private static func gender(of voice: AVSpeechSynthesisVoice, baseName: String) -> VoiceGender {
        if voice.gender == .male { return .male }
        if voice.gender == .female { return .female }
        let key = baseName.lowercased()
        if maleNames.contains(key) { return .male }
        if femaleNames.contains(key) { return .female }
        return .unspecified
    }

    /// Vozes de efeito/novidade do macOS — fora da lista.
    private static let novelty: Set<String> = [
        "bad news", "bahh", "bells", "boing", "bubbles", "cellos", "deranged",
        "good news", "hysterical", "jester", "organ", "pipe organ", "superstar",
        "trinoids", "whisper", "wobble", "zarvox"
    ]

    private static let maleNames: Set<String> = [
        "alex", "daniel", "fred", "tom", "aaron", "arthur", "evan", "gordon", "lee",
        "oliver", "rishi", "nathan", "ralph", "albert", "bruce", "junior", "eddy",
        "reed", "rocko", "grandpa", "luca", "cosimo", "felipe", "markus", "yannick",
        "viktor", "hans"
    ]

    private static let femaleNames: Set<String> = [
        "samantha", "karen", "moira", "tessa", "fiona", "victoria", "allison", "ava",
        "susan", "kate", "serena", "martha", "veena", "nicky", "zoe", "flo", "grandma",
        "sandy", "shelley", "kathy", "princess", "agnes", "vicki", "matilda",
        "luciana", "joana", "catarina", "fernanda", "alice", "federica", "paola",
        "emma", "elsa", "silvia", "anna", "petra", "helena", "marlene", "steffi"
    ]
}
