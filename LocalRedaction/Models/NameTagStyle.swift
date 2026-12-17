import Foundation

/// How a person's name is replaced in the redacted document.
enum NameTagStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// `[NOMBRE 1]`, `[NOMBRE 2]`, …
    case numbered
    /// `JCHL`
    case initials

    static let defaultsKey = "nameTagStyle"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .numbered: "Tachado completo — [NOMBRE 1]"
        case .initials: "Iniciales — JCHL"
        }
    }

    var shortName: String {
        switch self {
        case .numbered: "[NOMBRE 1]"
        case .initials: "JCHL"
        }
    }

    var usesInitials: Bool { self != .numbered }

    /// Connecting words in Spanish names that are not part of the initials:
    /// "María de la Cruz" → "MC".
    private static let particles: Set<String> = [
        "de", "del", "la", "las", "los", "y", "e", "da", "das", "do", "dos", "van", "von", "der", "di"
    ]

    /// Honorifics that can be caught at the start of a name ("Lic. Ana Ruiz").
    private static let honorifics: Set<String> = [
        "c", "sr", "sra", "srta", "lic", "licda", "ing", "dr", "dra", "mtro", "mtra", "arq", "c.p", "cp"
    ]

    /// Initials for a name, or nil when nothing usable remains.
    func initials(for name: String) -> String? {
        let words = name
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .map { word in word.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }

        var letters: [String] = []
        for (index, word) in words.enumerated() {
            let lower = word.lowercased()
            if index > 0, Self.particles.contains(lower) { continue }
            if letters.isEmpty, Self.honorifics.contains(lower.replacingOccurrences(of: ".", with: "")) {
                continue
            }
            guard let first = word.first(where: \.isLetter) else { continue }
            letters.append(String(first).uppercased())
        }
        guard !letters.isEmpty else { return nil }

        switch self {
        case .numbered: return nil
        case .initials: return letters.joined()
        }
    }
}
