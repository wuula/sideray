import Foundation

/// A reply to the user is a short lead (spoken and shown) plus optional details after a line of `---`
/// (shown only when the user asks for them, never spoken). See `Persona.modeHint`.
struct ReplyParts: Equatable, Sendable {
    var lead: String
    var details: String?

    init(lead: String, details: String? = nil) { self.lead = lead; self.details = details }

    /// `streaming`: the text is still growing — a trailing line of only dashes may be the marker being typed,
    /// so it's held back instead of being shown or spoken.
    init(_ full: String, streaming: Bool = false) {
        var lines = full.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: Self.isMarker) {
            let lead = lines[..<i].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let details = lines[(i + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if lead.isEmpty {   // marker first: there's no lead, so the details are the reply
                self.lead = details
                self.details = nil
            } else {
                self.lead = lead
                self.details = details.isEmpty ? nil : details
            }
            return
        }
        if streaming, let last = lines.last {
            let t = last.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, t.allSatisfy({ $0 == "-" }) { lines.removeLast() }
        }
        lead = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        details = nil
    }

    private static func isMarker(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.count >= 3 && t.allSatisfy { $0 == "-" }
    }
}
