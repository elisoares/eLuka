import AppKit

/// Paleta pastel rotativa usada no destaque da palavra atual.
/// O texto destacado é sempre desenhado em preto (ver TextViewRepresentable),
/// então todas as cores são claras o bastante para manter contraste alto
/// tanto no modo claro quanto no escuro.
enum ColorPalette {
    static let colors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.95, blue: 0.55, alpha: 1), // amarelo
        NSColor(srgbRed: 0.70, green: 0.95, blue: 0.70, alpha: 1), // verde claro
        NSColor(srgbRed: 0.68, green: 0.85, blue: 1.00, alpha: 1), // azul claro
        NSColor(srgbRed: 1.00, green: 0.82, blue: 0.58, alpha: 1), // laranja claro
        NSColor(srgbRed: 1.00, green: 0.76, blue: 0.84, alpha: 1), // rosa claro
        NSColor(srgbRed: 0.84, green: 0.78, blue: 1.00, alpha: 1), // lilás
        NSColor(srgbRed: 0.64, green: 0.94, blue: 0.90, alpha: 1)  // turquesa
    ]

    /// Sorteia o índice da próxima cor, nunca repetindo a anterior.
    static func nextIndex(avoiding last: Int?) -> Int {
        let candidates = colors.indices.filter { $0 != last }
        return candidates.randomElement() ?? 0
    }
}
