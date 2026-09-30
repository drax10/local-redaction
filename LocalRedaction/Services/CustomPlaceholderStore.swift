import Foundation

actor CustomPlaceholderStore {
    static let shared = CustomPlaceholderStore()

    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(rootURL: URL? = nil) {
        let root: URL
        if let rootURL {
            root = rootURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            root = support.appendingPathComponent("RedaccionLocal", isDirectory: true)
        }
        fileURL = root.appendingPathComponent("placeholders.json")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        self.decoder = JSONDecoder()
    }

    func load() -> [CustomPlaceholderRule] {
        guard let data = try? Data(contentsOf: fileURL),
              let rules = try? decoder.decode([CustomPlaceholderRule].self, from: data) else {
            return []
        }
        return Self.deduplicated(rules)
    }

    func save(_ rules: [CustomPlaceholderRule]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try encoder.encode(Self.deduplicated(rules))
        let temp = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".\(fileURL.lastPathComponent).tmp")
        try data.write(to: temp, options: .atomic)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: fileURL)
        }
    }

    private static func deduplicated(_ rules: [CustomPlaceholderRule]) -> [CustomPlaceholderRule] {
        var seen = Set<String>()
        var unique: [CustomPlaceholderRule] = []
        for rule in rules {
            let key = rule.normalizedKey
            guard !key.isEmpty, !rule.placeholder.isEmpty, seen.insert(key).inserted else { continue }
            unique.append(rule)
        }
        return unique
    }
}
