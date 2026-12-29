import Foundation

extension WebToolProtocolEmulator {
    /// Parse `k=v` pairs: `path=.`, `path="my dir"`, `limit=5`.
    /// - Input: `text` — String
    /// - Output: [String: String]
    /// - What: Parse `k=v` pairs: `path=.`, `path="my dir"`, `limit=5`.
    /// - Dependencies: `Za`, `NSRegularExpression`
    package static func parseShortTagArgs(_ text: String, preserveEmptyValues: Bool = false) -> [String: String] {
        if preserveEmptyValues { return ListDirectoryPathArguments.strictPairs(text) }
        var args: [String: String] = [:]
        let scanner = text as NSString
        let pattern = "([A-Za-z_][A-Za-z0-9_.-]*)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|(\\S+))"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return args }
        for m in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length)) where m.numberOfRanges >= 6 {
            guard let key = substring(in: m, at: 1, of: scanner) else { continue }
            let value = substring(in: m, at: 3, of: scanner, allowEmpty: preserveEmptyValues)
                ?? substring(in: m, at: 4, of: scanner, allowEmpty: preserveEmptyValues)
                ?? substring(in: m, at: 5, of: scanner)
                ?? ""
            args[key.trimmingCharacters(in: .whitespacesAndNewlines)] = value
        }
        return args
    }

}
