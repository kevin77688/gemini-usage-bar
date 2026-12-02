import Foundation

extension GoogleStatusParser {
    /// Markdown cleanup for incident update texts, used by `summary(from:)`.
    ///
    /// Header styles seen in the live Workspace/Cloud feeds (Dec 2026): "**Summary**", "**Summary:**",
    /// "**Summary:** text", "**Title** : text", "**Title :** text", "**Description** text",
    /// "**Description** \" (hard break), "# Incident Report", "## Summary", "**summary**".
    enum StatusText {
        /// Section labels Google uses in incident texts.
        static let headerLabels: Set<String> = [
            "summary", "description", "title", "symptoms", "symptom", "workaround", "workarounds",
            "impact", "customer impact", "root cause", "mitigation", "remediation", "resolution",
            "next update", "next steps", "update", "status", "details", "additional details",
            "background", "affected products", "affected locations", "affected regions",
            "issue summary", "incident report", "preliminary incident report", "mini incident report",
            "diagnosis", "timeline", "current status", "what happened", "what we are doing",
        ]

        /// For texts that start with a markdown heading (incident reports): the first meaningful line of
        /// their Summary section, if there is one.
        static func reportSummary(_ lines: [String]) -> String? {
            guard let first = lines.first(where: { !trim($0).isEmpty }), isHeading(first),
                  let start = lines.firstIndex(where: isSummaryHeader) else { return nil }
            for line in lines[(start + 1)...] {
                if isHeading(line) { break } // next section
                if let content = meaningfulContent(of: line) { return content }
            }
            return nil
        }

        private static func isHeading(_ line: String) -> Bool {
            trim(line).range(of: #"^#{1,6}(\s|$)"#, options: .regularExpression) != nil
        }

        /// "## Summary", "**Summary:**", "Issue Summary", …
        private static func isSummaryHeader(_ line: String) -> Bool {
            let pattern = #"^(#{1,6}\s*|\*\*|__)?\s*(issue\s+)?summary\s*:?\s*(\*\*|__)?\s*:?$"#
            return trim(line).range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }

        /// The displayable content of one line, or nil when the line is blank, a heading, or only a
        /// section label.
        static func meaningfulContent(of rawLine: String) -> String? {
            var line = trim(rawLine)
            while line.hasSuffix("\\") { // markdown hard line break
                line.removeLast()
                line = trim(line)
            }
            guard !line.isEmpty else { return nil }
            if isHeading(line) { return nil }

            line = strippingBullet(line)
            if let rest = strippingHeaderLabel(line) {
                line = rest
            }
            line = collapsingWhitespace(strippingInlineMarkdown(line))
            guard line.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
            return line
        }

        // MARK: Pieces

        private static func strippingBullet(_ line: String) -> String {
            trim(line.replacingOccurrences(of: #"^([-*+•·‣▪]|[0-9]{1,3}[.)])\s+"#, with: "", options: .regularExpression))
        }

        /// The text after a leading section label ("" when the line is only a label), or nil when the
        /// line does not start with one.
        static func strippingHeaderLabel(_ line: String) -> String? {
            // "**Label**", "**Label:**", "**Label :** rest", "**Label** : rest", "**Label** rest"
            if let groups = captures(#"^(?:\*\*|__)(.+?)(?:\*\*|__)(.*)$"#, in: line) {
                let inner = trim(groups[0])
                var rest = groups[1]
                let label = trim(inner.trimmingCharacters(in: CharacterSet(charactersIn: ":：").union(.whitespaces)))
                let restStartsWithColon = trim(rest).hasPrefix(":") || trim(rest).hasPrefix("：")
                let hasColon = inner.hasSuffix(":") || inner.hasSuffix("：") || restStartsWithColon
                // A whole-line bold phrase without sentence punctuation ("**Customer Impact**") is a
                // sub-header; a bold sentence ("**Gemini is down for some users.**") is content.
                let wholeLine = trim(rest).isEmpty
                guard isKnownLabel(label) || ((hasColon || wholeLine) && isShortLabel(label)) else { return nil }
                rest = rest.replacingOccurrences(of: #"^[\s:：\-–—|\\]+"#, with: "", options: .regularExpression)
                return trim(rest)
            }
            // "Summary: rest" / "Summary:" with a known label.
            if let groups = captures(#"^([A-Za-z][A-Za-z ]{0,40}?)\s*[:：]\s*(.*)$"#, in: line), isKnownLabel(groups[0]) {
                return trim(groups[1])
            }
            // A bare known label ("Summary").
            if isKnownLabel(line) {
                return ""
            }
            return nil
        }

        private static func isKnownLabel(_ label: String) -> Bool {
            headerLabels.contains(trim(label).lowercased())
        }

        private static func isShortLabel(_ label: String) -> Bool {
            guard !label.isEmpty, label.count <= 40, let last = label.last, !".!?".contains(last) else { return false }
            return label.split(whereSeparator: { $0.isWhitespace }).count <= 4
        }

        static func strippingInlineMarkdown(_ text: String) -> String {
            let replacements: [(String, String)] = [
                (#"!?\[([^\]]*)\]\(([^)\s]*)(?:\s+"[^"]*")?\)"#, "$1"), // [text](url), ![alt](url)
                (#"<(https?://[^>\s]+)>"#, "$1"), // <https://…>
                (#"</?[A-Za-z][A-Za-z0-9]*(?:\s[^>]*)?/?>"#, " "), // HTML tags
                (#"\*\*(.+?)\*\*"#, "$1"), // **bold**
                (#"__(.+?)__"#, "$1"), // __bold__
                (#"(?<![\w*])\*(?!\s)([^*\n]+?)(?<!\s)\*(?![\w*])"#, "$1"), // *italic*
                (#"`([^`]*)`"#, "$1"), // `code`
                (#"\*\*"#, ""), // unbalanced bold markers
                (#"\\([!-/:-@\[-`{-~])"#, "$1"), // backslash escapes ("https\://")
            ]
            var result = text
            for (pattern, template) in replacements {
                result = result.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
            }
            let entities = ["&nbsp;": " ", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&amp;": "&"]
            for (entity, character) in entities {
                result = result.replacingOccurrences(of: entity, with: character)
            }
            return result
        }

        private static func collapsingWhitespace(_ text: String) -> String {
            trim(text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression))
        }

        private static func trim(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Capture groups 1...n of the first match (unmatched groups as "").
        private static func captures(_ pattern: String, in text: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }
}
