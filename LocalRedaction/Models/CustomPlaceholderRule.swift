import Foundation

/// A global substitution: this original text is always replaced with `placeholder`
/// instead of a numbered tag such as `[NOMBRE 2]`.
struct CustomPlaceholderRule: Identifiable, Hashable, Codable, Sendable {
    var id: UUID
    var originalText: String
    var placeholder: String

    init(id: UUID = UUID(), originalText: String, placeholder: String) {
        self.id = id
        self.originalText = originalText
        self.placeholder = placeholder
    }

    var normalizedKey: String {
        TextSpanLocator.normalized(originalText)
    }
}
