import Foundation

enum RedactionEngine {
    /// Tags numbered in document order among currently selected items of each type.
    /// Custom placeholders replace the numbered tag and do not consume a number.
    /// Deselected rows use a dash and are skipped in the count.
    /// With an initials `nameStyle`, selected names become their initials
    /// ("JCHL"); two different names with the same initials get "JCHL 2".
    static func numberedTags(
        for candidates: [RedactionCandidate],
        customPlaceholders: [String: String] = [:],
        nameStyle: NameTagStyle = .numbered
    ) -> [UUID: String] {
        var counters: [PIIType: Int] = [:]
        var tags: [UUID: String] = [:]
        var initialsOwners: [String: [String]] = [:]

        for candidate in candidates {
            let key = TextSpanLocator.normalized(candidate.originalText)
            if let custom = customPlaceholders[key], !custom.isEmpty {
                tags[candidate.id] = custom
                continue
            }
            if candidate.isSelected,
               candidate.type == .name,
               nameStyle.usesInitials,
               let initials = nameStyle.initials(for: candidate.originalText) {
                var owners = initialsOwners[initials, default: []]
                if !owners.contains(key) {
                    owners.append(key)
                    initialsOwners[initials] = owners
                }
                let position = (owners.firstIndex(of: key) ?? 0) + 1
                tags[candidate.id] = position == 1 ? initials : "\(initials) \(position)"
                continue
            }
            if candidate.isSelected {
                let next = (counters[candidate.type] ?? 0) + 1
                counters[candidate.type] = next
                tags[candidate.id] = "[\(candidate.type.tagLabel) \(next)]"
            } else {
                tags[candidate.id] = "[\(candidate.type.tagLabel) -]"
            }
        }

        return tags
    }

    /// Replaces selected candidates with their numbered tags. Whitespace and PDF
    /// line breaks inside a span are treated as interchangeable so a wrapped
    /// address still redacts.
    static func redact(text: String, candidates: [RedactionCandidate]) -> String {
        var index = RedactionIndex()
        index.synchronize(token: "ad-hoc", text: text, candidates: candidates)
        return index.apply(
            text: text,
            tags: numberedTags(for: candidates),
            selectedIDs: Set(candidates.filter(\.isSelected).map(\.id))
        )
    }

    /// Redacts a document title (usually a file name) with the same tags as its
    /// body. File names spell things loosely, so matching here is looser than in
    /// the text: case and accents are ignored ("PEREZ" matches "Pérez"), spaces in
    /// a finding also match `_`, `-` or `.` ("Juan_Perez"), and each surname or
    /// given name of a selected name is also redacted on its own ("Contrato Perez").
    static func redactTitle(
        _ title: String,
        candidates: [RedactionCandidate],
        tags: [UUID: String]
    ) -> String {
        let characters = Array(title.precomposedStringWithCanonicalMapping)
        guard !characters.isEmpty else { return title }
        // Fold each character on its own so folded and original stay aligned.
        let folded = characters.map { character -> Character in
            let base = String(character).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            return base.count == 1 ? Character(base) : character
        }
        let foldedText = String(folded)

        var needles: [(text: String, tag: String)] = []
        for candidate in candidates where candidate.isSelected {
            guard let tag = tags[candidate.id] else { continue }
            needles.append((candidate.originalText, tag))
            if candidate.type == .name {
                for part in candidate.originalText.split(whereSeparator: { !$0.isLetter }) where part.count >= 3 {
                    if !titleNameParticles.contains(part.lowercased()) {
                        needles.append((String(part), tag))
                    }
                }
            }
        }
        // Whole findings first, so "Juan Pérez" wins over its parts.
        needles.sort { $0.text.count > $1.text.count }

        var claimed = [Bool](repeating: false, count: characters.count)
        var replacements: [(start: Int, end: Int, tag: String)] = []
        for needle in needles {
            let tokens = needle.text
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .split { $0.isWhitespace }
                .map { NSRegularExpression.escapedPattern(for: String($0)) }
            guard !tokens.isEmpty else { continue }
            let pattern = #"(?<![\p{L}\p{N}])"# + tokens.joined(separator: #"[\s_.\-]+"#) + #"(?![\p{L}\p{N}])"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: foldedText, range: NSRange(foldedText.startIndex..., in: foldedText)) {
                guard let range = Range(match.range, in: foldedText) else { continue }
                let start = foldedText.distance(from: foldedText.startIndex, to: range.lowerBound)
                let end = foldedText.distance(from: foldedText.startIndex, to: range.upperBound)
                guard start < end, !claimed[start..<end].contains(true) else { continue }
                claimed.replaceSubrange(start..<end, with: repeatElement(true, count: end - start))
                replacements.append((start, end, needle.tag))
            }
        }
        guard !replacements.isEmpty else { return title }

        replacements.sort { $0.start < $1.start }
        var output = ""
        var cursor = 0
        for replacement in replacements {
            output += String(characters[cursor..<replacement.start])
            output += replacement.tag
            cursor = replacement.end
        }
        output += String(characters[cursor...])
        return output
    }

    private static let titleNameParticles: Set<String> = ["del", "las", "los", "san", "santa", "van", "von"]

    fileprivate static func streetNumberCore(from address: String) -> String? {
        let normalized = TextSpanLocator.normalized(address)
        let pattern = #"(?i)(?:Calle|Avenida|Av\.|Boulevard|Blvd\.|Paseo|Calzada|Privada)\s+.+?\s+\d+[A-Za-z\-]?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                in: normalized,
                range: NSRange(normalized.startIndex..., in: normalized)
              ),
              let range = Range(match.range, in: normalized) else {
            return nil
        }
        let core = String(normalized[range])
        return core.count >= 12 ? core : nil
    }

    fileprivate static func expandTrailingAddressDetails(_ range: NSRange, in text: String) -> NSRange {
        let pattern = #"(?:,?\s*(?:C\.?P\.?\s*\d{5}|C[oó]digo\s+Postal\s*\d{5}|Col(?:onia)?\.?\s+[^,.]{2,40}|Depto\.?\s*[\w\-]+|Despacho\s+\d+|Piso\s+\d+|Alcald[ií]a\s+[^,.]{2,40}|Ciudad de México|Estado de México))+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let stringRange = Range(range, in: text) else {
            return range
        }

        let tail = String(text[stringRange.upperBound...])
        let tailNSRange = NSRange(tail.startIndex..., in: tail)
        guard let match = regex.firstMatch(in: tail, options: [.anchored], range: tailNSRange) else {
            return range
        }
        return NSRange(location: range.location, length: range.length + match.range.length)
    }
}

/// Locates each candidate once in the source text. Toggling Incluir only reapplies
/// those cached ranges — it does not scan the document again.
struct RedactionIndex: Sendable {
    private var token = ""
    private var utf16Length = -1
    private var spans: [Span] = []

    private struct Span: Sendable {
        var id: UUID
        var type: PIIType
        var ranges: [NSRange]
    }

    mutating func synchronize(token: String, text: String, candidates: [RedactionCandidate]) {
        let length = (text as NSString).length
        if token != self.token || length != utf16Length {
            self.token = token
            utf16Length = length
            spans = candidates.map { Self.makeSpan(for: $0, in: text) }
            return
        }

        let existing = Dictionary(uniqueKeysWithValues: spans.map { ($0.id, $0) })
        var next: [Span] = []
        next.reserveCapacity(candidates.count)
        for candidate in candidates {
            if let span = existing[candidate.id], span.type == candidate.type {
                next.append(span)
            } else {
                next.append(Self.makeSpan(for: candidate, in: text))
            }
        }
        spans = next
    }

    func apply(text: String, tags: [UUID: String], selectedIDs: Set<UUID>) -> String {
        let nsText = text as NSString
        var replacements: [(NSRange, String)] = []
        for span in spans where selectedIDs.contains(span.id) {
            guard let tag = tags[span.id] else { continue }
            for range in span.ranges where range.location + range.length <= nsText.length {
                replacements.append((range, tag))
            }
        }

        replacements.sort { lhs, rhs in
            if lhs.0.location == rhs.0.location {
                return lhs.0.length > rhs.0.length
            }
            return lhs.0.location < rhs.0.location
        }

        let output = NSMutableString(capacity: nsText.length)
        var cursor = 0
        for (range, tag) in replacements {
            if range.location < cursor { continue }
            if range.location > cursor {
                output.append(nsText.substring(with: NSRange(location: cursor, length: range.location - cursor)))
            }
            output.append(tag)
            cursor = range.location + range.length
        }
        if cursor < nsText.length {
            output.append(nsText.substring(from: cursor))
        }
        return output as String
    }

    private static func makeSpan(for candidate: RedactionCandidate, in text: String) -> Span {
        var ranges = TextSpanLocator.nsRanges(of: candidate.originalText, in: text)
        if candidate.type == .address {
            ranges = ranges.map { RedactionEngine.expandTrailingAddressDetails($0, in: text) }
            if let core = RedactionEngine.streetNumberCore(from: candidate.originalText) {
                for coreRange in TextSpanLocator.nsRanges(of: core, in: text) {
                    let covered = ranges.contains { NSIntersectionRange($0, coreRange).length == coreRange.length }
                    if !covered {
                        ranges.append(RedactionEngine.expandTrailingAddressDetails(coreRange, in: text))
                    }
                }
            }
        }
        ranges.sort { $0.location < $1.location }
        return Span(id: candidate.id, type: candidate.type, ranges: ranges)
    }
}
