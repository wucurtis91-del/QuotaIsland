import Foundation

public enum CodexCardPrompt {
    private static let attachments = "# Files mentioned by the user:"
    private static let generated = "This is an app-generated request"

    /// Older hooks already trimmed these two headers to 28 characters.
    public static func isBoilerplate(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return [attachments, generated].contains { value == String($0.prefix(28)) || value.hasPrefix($0) }
    }

    public static func preview(_ prompt: String) -> String? {
        let value = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix(attachments) {
            let lines = value.components(separatedBy: .newlines)
            guard let marker = lines.firstIndex(of: "## My request:") else { return nil }
            return lines.dropFirst(marker + 1).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        return isBoilerplate(value) ? nil : value
    }

    public static func isEphemeralRequest(_ prompt: String, transcript: String?) -> Bool {
        guard prompt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(generated) else { return false }
        return !(transcript.map { FileManager.default.fileExists(atPath: $0) } ?? false)
    }
}
