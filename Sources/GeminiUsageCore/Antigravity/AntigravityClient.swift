import Foundation

// CONTRACT (owned by the "core-logic" agent): keep every public signature unchanged; implement
// the bodies. See docs/DESIGN.md §3.3 and Sources/GeminiUsageChecks/Fixtures/AntigravityFixtures.swift.

public enum AntigravityParser {
    /// Parses `agy -p /usage --output-format json` stdout:
    /// `{"status":"SUCCESS","command":{"name":"usage","data":{"description":…,"groups":[{"name":…,
    ///   "description":"Models within this group: A, B","buckets":[{"id":"gemini-weekly","name":…,
    ///   "window":"weekly","remaining_fraction":1,"reset_time":"2026-12-09T08:18:31Z"}, …]}]}}, "response":"<tsv>"}`
    /// Falls back to the tab-separated `response` text when `command.data` is missing.
    /// `reset_time` "1970-01-01T00:00:00Z" means "window not started" -> `resetsAt = nil`.
    public static func parse(_ data: Data, now: Date) throws -> AntigravityUsage {
        if let object = jsonObject(in: data) {
            return try parse(object: object, now: now)
        }
        // Not JSON (e.g. an agy without `--output-format json`): try the plain tab-separated table.
        let text = String(decoding: data, as: UTF8.self)
        if let usage = usageFromText(text, note: nil, now: now) {
            return usage
        }
        throw failure(from: text, fallback: noDataMessage)
    }

    // MARK: - Messages

    static let noDataMessage = "agy returned no usage data"
    static let signedOutMessage = "The Antigravity CLI is signed out. Run agy in Terminal (or open Antigravity) and sign in with Google."

    /// Statuses treated as success (the CLI reports "SUCCESS").
    private static let successStatuses: Set<String> = ["SUCCESS", "SUCCEEDED", "OK"]

    // MARK: - JSON

    /// The JSON object printed by agy. Tolerates log lines before/after it.
    static func jsonObject(in data: Data) -> [String: Any]? {
        if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return object
        }
        let text = String(decoding: data, as: UTF8.self)
        // One-line JSON surrounded by log lines: prefer the last complete object.
        for line in text.components(separatedBy: .newlines).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { continue }
            if let object = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] {
                return object
            }
        }
        // Pretty-printed JSON surrounded by other text.
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            let slice = String(text[start...end])
            if let object = (try? JSONSerialization.jsonObject(with: Data(slice.utf8))) as? [String: Any] {
                return object
            }
        }
        return nil
    }

    static func parse(object: [String: Any], now: Date) throws -> AntigravityUsage {
        let command = CoreLogicJSON.object(object["command"])
        let data = CoreLogicJSON.object(command?["data"]) ?? CoreLogicJSON.object(object["data"])
        let note = CoreLogicJSON.text(data?["description"])
        let message = errorMessage(in: object)

        if let status = CoreLogicJSON.text(object["status"]), !successStatuses.contains(status.uppercased()) {
            throw failure(from: message, fallback: "agy reported \(status)")
        }
        if CoreLogicJSON.bool(object["is_error"]) == true {
            throw failure(from: message, fallback: "agy reported an error")
        }
        if let data, let groups = structuredGroups(in: data, now: now), !groups.isEmpty {
            return AntigravityUsage(groups: groups, note: note, fetchedAt: now)
        }
        if let response = CoreLogicJSON.string(object["response"]),
           let usage = usageFromText(response, note: note, now: now) {
            return usage
        }
        throw failure(from: message, fallback: noDataMessage)
    }

    /// Human-readable text of a failed run: `response`, `error` (string or `{message}`), `message`.
    private static func errorMessage(in object: [String: Any]) -> String? {
        let error = object["error"]
        let candidates: [String?] = [
            CoreLogicJSON.text(object["response"]),
            CoreLogicJSON.text(error),
            CoreLogicJSON.text(CoreLogicJSON.object(error)?["message"]),
            CoreLogicJSON.text(object["message"]),
        ]
        let texts = candidates.compactMap { $0 }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    // MARK: - Structured `command.data.groups`

    private static func structuredGroups(in data: [String: Any], now: Date) -> [AntigravityGroup]? {
        guard let rawGroups = CoreLogicJSON.array(CoreLogicJSON.value(data, ["groups", "quota_groups", "quotaGroups"])) else {
            return nil
        }
        var groups: [AntigravityGroup] = []
        for case let rawGroup as [String: Any] in rawGroups {
            guard let name = CoreLogicJSON.text(CoreLogicJSON.value(rawGroup, ["name", "display_name", "displayName", "title", "id"])) else {
                continue
            }
            var group = AntigravityGroup(name: name, models: models(in: rawGroup))
            let buckets = CoreLogicJSON.array(CoreLogicJSON.value(rawGroup, ["buckets", "limits", "windows"])) ?? []
            for case let bucket as [String: Any] in buckets {
                if let window = window(from: bucket, groupName: name) {
                    assign(window, to: &group)
                }
            }
            guard group.fiveHour != nil || group.weekly != nil else { continue }
            if let index = groups.firstIndex(where: { $0.name == name }) {
                // Same group reported twice: merge rather than produce duplicate ids.
                if groups[index].fiveHour == nil { groups[index].fiveHour = group.fiveHour }
                if groups[index].weekly == nil { groups[index].weekly = group.weekly }
                if groups[index].models.isEmpty { groups[index].models = group.models }
            } else {
                groups.append(group)
            }
        }
        return groups
    }

    private static func window(from bucket: [String: Any], groupName: String) -> UsageWindow? {
        let bucketID = CoreLogicJSON.text(CoreLogicJSON.value(bucket, ["id", "bucket_id", "bucketId"]))
        let bucketName = CoreLogicJSON.text(CoreLogicJSON.value(bucket, ["name", "display_name", "displayName", "title"]))
        let windowLabel = CoreLogicJSON.text(CoreLogicJSON.value(bucket, ["window", "window_type", "windowType", "period"]))
        let kind = windowKind(window: windowLabel, bucketID: bucketID, name: bucketName)
        guard kind != .other else { return nil }

        let usedFraction: Double?
        if let remaining = fraction(CoreLogicJSON.value(bucket, ["remaining_fraction", "remainingFraction"])) {
            usedFraction = 1 - remaining
        } else if let used = fraction(CoreLogicJSON.value(bucket, ["used_fraction", "usedFraction"])) {
            usedFraction = used
        } else {
            usedFraction = nil
        }
        let resetsAt = resetDate(CoreLogicJSON.value(bucket, ["reset_time", "resetTime", "resets_at", "resetsAt"]))
        let id = bucketID ?? "\(slug(groupName))-\(kind == .fiveHour ? "5h" : "weekly")"
        return makeWindow(id: id, kind: kind, usedFraction: usedFraction, resetsAt: resetsAt)
    }

    private static func makeWindow(id: String, kind: UsageWindow.Kind, usedFraction: Double?, resetsAt: Date?) -> UsageWindow {
        UsageWindow(
            id: "antigravity.\(id)",
            title: kind == .fiveHour ? "5-hour" : "Weekly",
            kind: kind,
            usedFraction: usedFraction,
            resetsAt: resetsAt
        )
    }

    private static func assign(_ window: UsageWindow, to group: inout AntigravityGroup) {
        switch window.kind {
        case .fiveHour where group.fiveHour == nil: group.fiveHour = window
        case .weekly where group.weekly == nil: group.weekly = window
        default: break
        }
    }

    /// "5h"/"weekly" (or variants), else the bucket id suffix ("-5h"/"-weekly"), else the bucket name.
    static func windowKind(window: String?, bucketID: String?, name: String?) -> UsageWindow.Kind {
        if let window {
            let token = String(window.lowercased().filter { $0.isLetter || $0.isNumber })
            switch token {
            case "5h", "5hr", "5hrs", "5hour", "5hours", "fivehour", "fivehours", "fivehourly", "300m", "300min":
                return .fiveHour
            case "weekly", "week", "1w", "7d", "7day", "7days", "168h", "sevenday", "sevendays":
                return .weekly
            default:
                break
            }
        }
        if let id = bucketID?.lowercased() {
            if id == "5h" || id.hasSuffix("-5h") || id.hasSuffix("_5h") { return .fiveHour }
            if id == "weekly" || id.hasSuffix("-weekly") || id.hasSuffix("_weekly") || id.hasSuffix("-week") { return .weekly }
        }
        if let name = name?.lowercased() {
            if ["five hour", "five-hour", "5-hour", "5 hour", "5h"].contains(where: { name.contains($0) }) { return .fiveHour }
            if name.contains("week") { return .weekly }
        }
        return .other
    }

    /// A 0...1 fraction from a number or numeric string; "73%" strings are read as percentages.
    private static func fraction(_ value: Any?) -> Double? {
        if let string = CoreLogicJSON.text(value), string.hasSuffix("%") {
            return percentFraction(string)
        }
        guard let number = CoreLogicJSON.double(value) else { return nil }
        return min(max(number, 0), 1)
    }

    /// "73%" -> 0.73; a bare number > 1 is read as a percentage, otherwise as a fraction.
    private static func percentFraction(_ text: String) -> Double? {
        var string = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPercent = string.hasSuffix("%")
        if isPercent { string.removeLast() }
        guard let number = Double(string.trimmingCharacters(in: .whitespaces)), number.isFinite else { return nil }
        let value = (isPercent || number > 1) ? number / 100 : number
        return min(max(value, 0), 1)
    }

    /// Reset times at or before 1970-01-02 mean "window not started".
    private static func resetDate(_ value: Any?) -> Date? {
        guard let date = CoreLogicJSON.date(value), date > notStartedCutoff else { return nil }
        return date
    }

    private static let notStartedCutoff = Date(timeIntervalSince1970: 24 * 60 * 60)

    // MARK: - Models

    private static func models(in group: [String: Any]) -> [String] {
        if let list = CoreLogicJSON.array(CoreLogicJSON.value(group, ["models", "model_names", "modelNames"])) {
            let names = list.compactMap { item -> String? in
                CoreLogicJSON.text(item)
                    ?? CoreLogicJSON.text(CoreLogicJSON.value(CoreLogicJSON.object(item), ["display_name", "displayName", "name", "id"]))
            }
            if !names.isEmpty { return names }
        }
        return models(fromDescription: CoreLogicJSON.string(group["description"]))
    }

    /// "Models within this group: A, B, Orchestrator (Neon)" -> ["A", "B", "Orchestrator (Neon)"].
    /// Splits on commas outside parentheses.
    static func models(fromDescription description: String?) -> [String] {
        guard let description, let colon = description.firstIndex(of: ":") else { return [] }
        var models: [String] = []
        var current = ""
        var depth = 0
        func flush() {
            var name = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasSuffix(".") { name.removeLast() }
            name = name.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { models.append(name) }
            current = ""
        }
        for character in description[description.index(after: colon)...] {
            switch character {
            case "(", "[", "{":
                depth += 1
                current.append(character)
            case ")", "]", "}":
                depth = max(0, depth - 1)
                current.append(character)
            case ",", ";", "\n":
                if depth == 0 {
                    flush()
                } else {
                    current.append(character)
                }
            default:
                current.append(character)
            }
        }
        flush()
        return models
    }

    // MARK: - Tab-separated fallback ("group \t name \t 73% \t reset"; the percentage is REMAINING)

    static func usageFromText(_ text: String, note: String?, now: Date) -> AntigravityUsage? {
        var order: [String] = []
        var groups: [String: AntigravityGroup] = [:]
        for line in text.components(separatedBy: .newlines) {
            let columns = line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            guard columns.count >= 3, !columns[0].isEmpty, let remaining = percentFraction(columns[2]) else { continue }
            let groupName = columns[0]
            let kind = windowKind(window: nil, bucketID: nil, name: columns[1])
            guard kind != .other else { continue }
            let resetsAt = columns.count > 3 ? resetDate(columns[3]) : nil
            let window = makeWindow(
                id: "\(slug(groupName))-\(kind == .fiveHour ? "5h" : "weekly")",
                kind: kind,
                usedFraction: 1 - remaining,
                resetsAt: resetsAt
            )
            if groups[groupName] == nil {
                order.append(groupName)
                groups[groupName] = AntigravityGroup(name: groupName)
            }
            assign(window, to: &groups[groupName]!)
        }
        let list = order.compactMap { groups[$0] }
        return list.isEmpty ? nil : AntigravityUsage(groups: list, note: note, fetchedAt: now)
    }

    /// "Claude and GPT models" -> "claude-and-gpt-models".
    static func slug(_ text: String) -> String {
        var slug = ""
        var pendingDash = false
        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if pendingDash && !slug.isEmpty { slug.append("-") }
                slug.unicodeScalars.append(scalar)
                pendingDash = false
            } else {
                pendingDash = true
            }
        }
        return slug.isEmpty ? "group" : slug
    }

    // MARK: - Failures

    /// `.signedOut` when `text` talks about signing in / authentication, else `.toolFailed(<first line>)`
    /// (ANSI codes stripped, token-like strings redacted, at most 200 characters).
    static func failure(from text: String?, fallback: String) -> UsageError {
        let cleaned = stripANSI(text ?? "")
        if mentionsSignIn(cleaned + "\n" + fallback) {
            return .signedOut(signedOutMessage)
        }
        let line = cleaned
            .components(separatedBy: .newlines)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return .toolFailed(truncated(redacted(line ?? fallback), to: 200))
    }

    static func mentionsSignIn(_ text: String) -> Bool {
        let lower = text.lowercased()
        let needles = [
            "sign in", "signed in", "sign-in", "signin", "signed out",
            "log in", "logged in", "log-in", "login", "logged out",
            "authenticat", "unauthorized", "reauth",
        ]
        return needles.contains { lower.contains($0) }
    }

    private static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }

    /// Defence in depth: never surface anything that looks like a token in an error message.
    private static func redacted(_ line: String) -> String {
        let patterns = [
            #"ya29\.[A-Za-z0-9_\-\.]+"#,
            #"1//[A-Za-z0-9_\-]{10,}"#,
            #"(?i)bearer\s+[A-Za-z0-9_\-\.=+/]+"#,
            #"[A-Za-z0-9_\-\.=+]{40,}"#,
        ]
        return patterns.reduce(line) { result, pattern in
            result.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
        }
    }

    private static func truncated(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }
}

public final class AntigravityClient: @unchecked Sendable {
    /// Where `locateBinary` looks. `.current` is the real environment; checks inject temp dirs.
    public struct SearchContext: Sendable {
        public var environment: [String: String]
        public var homeDirectory: URL
        /// Defaults to /opt/homebrew/bin and /usr/local/bin.
        public var systemBinDirectories: [URL]
        /// Defaults to /Applications and ~/Applications (searched for Gemini.app, then Antigravity.app).
        public var applicationDirectories: [URL]

        public init(environment: [String: String], homeDirectory: URL, systemBinDirectories: [URL], applicationDirectories: [URL]) {
            self.environment = environment
            self.homeDirectory = homeDirectory
            self.systemBinDirectories = systemBinDirectories
            self.applicationDirectories = applicationDirectories
        }

        public static var current: SearchContext {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return SearchContext(
                environment: ProcessInfo.processInfo.environment,
                homeDirectory: home,
                systemBinDirectories: [
                    URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
                    URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
                ],
                applicationDirectories: [
                    URL(fileURLWithPath: "/Applications", isDirectory: true),
                    home.appendingPathComponent("Applications", isDirectory: true),
                ]
            )
        }
    }

    public static let missingBinaryMessage = "Antigravity CLI (agy) not found. Install Antigravity or set its path in Settings."

    private let customPath: String?
    private let searchContext: SearchContext?
    private let workingDirectory: URL?

    /// - Parameter customPath: user override; nil/empty = auto-detect.
    public init(customPath: String? = nil) {
        self.customPath = customPath
        self.searchContext = nil
        self.workingDirectory = nil
    }

    /// Testing seam: fixed lookup context and working directory (nil = the default app-support dir).
    public init(customPath: String?, searchContext: SearchContext, workingDirectory: URL?) {
        self.customPath = customPath
        self.searchContext = searchContext
        self.workingDirectory = workingDirectory
    }

    /// Search order: customPath, $ANTIGRAVITY_CLI_PATH, ~/.gemini/bin/agy, ~/.local/bin/agy,
    /// /opt/homebrew/bin/agy, /usr/local/bin/agy, then Gemini.app/Antigravity.app bundled helpers.
    public static func locateBinary(customPath: String?) -> URL? {
        locateBinary(customPath: customPath, in: .current)
    }

    /// `locateBinary(customPath:)` against an explicit context. Only executable regular files count;
    /// on Apple silicon, Mach-O files without an arm64 slice (Intel-only builds, which would run
    /// under Rosetta) are skipped. `$PATH` (absolute entries) is searched last.
    public static func locateBinary(customPath: String?, in context: SearchContext) -> URL? {
        var intelOnly: [URL] = []
        return lookup(customPath: customPath, in: context, intelOnly: &intelOnly)
    }

    /// `locateBinary(customPath:in:)`, throwing `UsageError.toolMissing` when nothing usable is
    /// found: `missingBinaryMessage`, or, when only Intel-only builds were found, a message naming
    /// the first of them.
    public static func resolveBinary(customPath: String?, in context: SearchContext = .current) throws -> URL {
        var intelOnly: [URL] = []
        if let binary = lookup(customPath: customPath, in: context, intelOnly: &intelOnly) {
            return binary
        }
        if let intel = intelOnly.first {
            throw UsageError.toolMissing(
                "agy at \(intel.path) is an Intel-only build, which would need Rosetta. Install the Apple silicon version of Antigravity."
            )
        }
        throw UsageError.toolMissing(missingBinaryMessage)
    }

    /// The search behind `locateBinary`; Intel-only candidates it skipped are appended to `intelOnly`.
    private static func lookup(customPath: String?, in context: SearchContext, intelOnly: inout [URL]) -> URL? {
        let home = context.homeDirectory
        for candidate in [customPath, context.environment["ANTIGRAVITY_CLI_PATH"]] {
            if let url = resolveUserPath(candidate, home: home, intelOnly: &intelOnly) { return url }
        }
        let fixed = [
            home.appendingPathComponent(".gemini/bin/agy"),
            home.appendingPathComponent(".local/bin/agy"),
        ] + context.systemBinDirectories.map { $0.appendingPathComponent("agy") }
        for url in fixed {
            if let found = executableFile(url, intelOnly: &intelOnly) { return found }
        }
        for directory in context.applicationDirectories {
            for app in ["Gemini.app", "Antigravity.app"] {
                if let found = searchBundle(directory.appendingPathComponent(app, isDirectory: true), intelOnly: &intelOnly) {
                    return found
                }
            }
        }
        for entry in (context.environment["PATH"] ?? "").split(separator: ":") where entry.hasPrefix("/") {
            let url = URL(fileURLWithPath: String(entry), isDirectory: true).appendingPathComponent("agy")
            if let found = executableFile(url, intelOnly: &intelOnly) {
                return found
            }
        }
        return nil
    }

    /// Runs `agy -p /usage --output-format json` (env AGY_CLI_DISABLE_AUTO_UPDATE=true,
    /// cwd = a private app-support dir, stdin closed), kills it after `timeout`.
    /// Throws `UsageError.toolMissing` / `.toolFailed` / `.signedOut` (when agy reports not logged in).
    public func fetchUsage(timeout: TimeInterval = 45) async throws -> AntigravityUsage {
        let timeout = timeout.isFinite ? min(max(timeout, 1), 3600) : 45
        let context = searchContext ?? .current
        let customPath = self.customPath
        let workingDirectory = self.workingDirectory

        // File-system work happens on a background queue, never on the caller's actor.
        let (binary, directory) = try await Self.runInBackground { () throws -> (URL, URL) in
            let binary = try Self.resolveBinary(customPath: customPath, in: context)
            return (binary, Self.prepareWorkingDirectory(workingDirectory ?? Self.defaultWorkingDirectory))
        }

        var environment = ProcessInfo.processInfo.environment
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"

        let output: AntigravityProcessRunner.Output
        do {
            output = try await AntigravityProcessRunner.run(
                executable: binary,
                arguments: Self.arguments(timeout: timeout),
                environment: environment,
                currentDirectory: directory,
                timeout: timeout
            )
        } catch let error as AntigravityProcessRunner.LaunchError {
            throw UsageError.toolFailed("Couldn't start agy: \(error.message)")
        }
        if output.timedOut {
            throw UsageError.toolFailed("agy timed out")
        }
        return try Self.interpret(output, now: Date())
    }

    // MARK: - Internals

    /// `--print-timeout` leaves agy ~5 s less than our hard timeout so it can report cleanly.
    static func arguments(timeout: TimeInterval) -> [String] {
        let budget = timeout > 10 ? timeout - 5 : timeout / 2
        let seconds = max(1, Int(budget.rounded(.down)))
        return ["-p", "/usage", "--output-format", "json", "--print-timeout", "\(seconds)s"]
    }

    static func interpret(_ output: AntigravityProcessRunner.Output, now: Date) throws -> AntigravityUsage {
        if let object = AntigravityParser.jsonObject(in: output.stdout) {
            return try AntigravityParser.parse(object: object, now: now)
        }
        let stdoutText = String(decoding: output.stdout, as: UTF8.self)
        let succeeded = output.exitCode == 0 && !output.terminatedBySignal
        if succeeded, let usage = AntigravityParser.usageFromText(stdoutText, note: nil, now: now) {
            return usage
        }
        let stderrText = String(decoding: output.stderr, as: UTF8.self)
        let text = [stderrText, stdoutText].first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let fallback: String
        if output.terminatedBySignal {
            fallback = "agy was terminated by signal \(output.exitCode)"
        } else if output.exitCode != 0 {
            fallback = "agy exited with status \(output.exitCode)"
        } else {
            fallback = AntigravityParser.noDataMessage
        }
        throw AntigravityParser.failure(from: text, fallback: fallback)
    }

    /// ~/Library/Application Support/GeminiUsageBar/agy-workdir
    static var defaultWorkingDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("GeminiUsageBar/agy-workdir", isDirectory: true)
    }

    private static func prepareWorkingDirectory(_ preferred: URL) -> URL {
        let manager = FileManager.default
        if (try? manager.createDirectory(at: preferred, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil {
            return preferred
        }
        let fallback = manager.temporaryDirectory.appendingPathComponent("GeminiUsageBar-agy-workdir", isDirectory: true)
        try? manager.createDirectory(at: fallback, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return fallback
    }

    private static func runInBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    /// A user-supplied path: an executable, a directory holding `agy` (or `bin/agy`), or an .app bundle.
    private static func resolveUserPath(_ raw: String?, home: URL, intelOnly: inout [URL]) -> URL? {
        guard var path = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        if path == "~" {
            path = home.path
        } else if path.hasPrefix("~/") {
            path = home.path + String(path.dropFirst())
        }
        guard path.hasPrefix("/") else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: isDirectory.boolValue)
        guard isDirectory.boolValue else { return executableFile(url, intelOnly: &intelOnly) }
        if url.pathExtension == "app" { return searchBundle(url, intelOnly: &intelOnly) }
        return executableFile(url.appendingPathComponent("agy"), intelOnly: &intelOnly)
            ?? executableFile(url.appendingPathComponent("bin/agy"), intelOnly: &intelOnly)
    }

    /// `url` when it is an executable file this Mac can run natively. On Apple silicon a Mach-O
    /// file without an arm64 slice is skipped (Intel-only ones are recorded in `intelOnly`): it
    /// would run under Rosetta, and macOS 27 then warns that GeminiUsageBar won't open in macOS 28.
    /// Scripts (`#!`) are left to the kernel.
    private static func executableFile(_ url: URL, intelOnly: inout [URL]) -> URL? {
        var isDirectory: ObjCBool = false
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              manager.isExecutableFile(atPath: url.path) else { return nil }
        #if arch(arm64)
        if let cpuTypes = machOCPUTypes(atPath: url.path), !cpuTypes.contains(CPU_TYPE_ARM64) {
            if cpuTypes.contains(where: { $0 == CPU_TYPE_X86_64 || $0 == CPU_TYPE_X86 }) {
                intelOnly.append(url)
            }
            return nil
        }
        #endif
        return url
    }

    /// An executable named `agy` inside `<app>/Contents`, at most 4 levels deep.
    private static func searchBundle(_ app: URL, intelOnly: inout [URL]) -> URL? {
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: contents.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        for relative in ["MacOS/agy", "Helpers/agy", "Resources/agy", "Resources/bin/agy", "Resources/app/bin/agy"] {
            if let found = executableFile(contents.appendingPathComponent(relative), intelOnly: &intelOnly) { return found }
        }
        guard let enumerator = FileManager.default.enumerator(
            at: contents,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return nil }
        for case let url as URL in enumerator {
            if enumerator.level >= 4 {
                enumerator.skipDescendants()
            }
            if url.lastPathComponent == "agy", let found = executableFile(url, intelOnly: &intelOnly) {
                return found
            }
        }
        return nil
    }

    // MARK: - Mach-O architectures

    /// The CPU types (`cpu_type_t`) a Mach-O file contains, read from its header without running
    /// it: one for a thin file, one per slice for a universal ("fat") file. nil when the file is
    /// not Mach-O (e.g. a `#!` script) or can't be read.
    @_spi(Testing)
    public static func machOCPUTypes(atPath path: String) -> [Int32]? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        // Enough for any slice table the kernel accepts (it must fit in the first 16 KB page).
        var bytes = [UInt8](repeating: 0, count: 16 * 1024)
        let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        guard count >= 8 else { return nil }
        return machOCPUTypes(in: Array(bytes[0..<count]))
    }

    static func machOCPUTypes(in bytes: [UInt8]) -> [Int32]? {
        func uint32(at offset: Int, bigEndian: Bool) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            let word = Array(bytes[offset..<offset + 4])
            return (bigEndian ? word : word.reversed()).reduce(0) { $0 << 8 | UInt32($1) }
        }
        guard let magic = uint32(at: 0, bigEndian: true) else { return nil }
        switch magic {
        case 0xCAFE_BABE, 0xCAFE_BABF: // FAT_MAGIC, FAT_MAGIC_64 (always big-endian)
            let entrySize = magic == 0xCAFE_BABF ? 32 : 20 // fat_arch_64 / fat_arch, cputype first
            guard let count = uint32(at: 4, bigEndian: true) else { return nil }
            // More slices than fit in the first page: the kernel refuses it (as it does a Java
            // class file, which shares the magic), so there is nothing runnable.
            guard Int(count) <= (16 * 1024 - 8) / entrySize else { return [] }
            return (0..<Int(count)).compactMap { index in
                uint32(at: 8 + index * entrySize, bigEndian: true).map { Int32(bitPattern: $0) }
            }
        case 0xCFFA_EDFE, 0xCEFA_EDFE: // MH_MAGIC_64, MH_MAGIC stored little-endian (arm64, x86)
            return uint32(at: 4, bigEndian: false).map { [Int32(bitPattern: $0)] }
        case 0xFEED_FACF, 0xFEED_FACE: // big-endian thin Mach-O (PowerPC)
            return uint32(at: 4, bigEndian: true).map { [Int32(bitPattern: $0)] }
        default:
            return nil
        }
    }
}
