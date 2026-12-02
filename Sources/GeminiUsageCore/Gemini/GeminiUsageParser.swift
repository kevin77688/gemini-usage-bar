import Foundation

// CONTRACT (owned by the "core-gemini" agent): keep every public signature in this file
// unchanged; implement the bodies. See docs/DESIGN.md §3.1 and the fixtures in
// Sources/GeminiUsageChecks/Fixtures/GeminiFixtures.swift.

public enum GeminiUsageParser {
    /// Removes Google's XSSI guard prefix `)]}'` (and following whitespace) if present.
    public static func stripXSSIPrefix(_ text: String) -> String {
        var rest = Substring(text)
        rest = rest.drop(while: { $0 == "\u{FEFF}" || $0.isWhitespace })
        guard rest.hasPrefix(")]}'") else { return text }
        rest = rest.dropFirst(4)
        if rest.first == "," { rest = rest.dropFirst() } // `)]}',` variant
        return String(rest.drop(while: { $0.isWhitespace }))
    }

    /// Parses an `executeQuery` response body (a JSON array of GraphQL results, possibly with
    /// `__defer__` chunks). Throws:
    /// - `UsageError.signedOut` when `getUsageInfo` is null and the errors are auth/permission (code 7/16),
    ///   or `viewer` is null;
    /// - `UsageError.schemaChanged` when the body is not the expected shape (HTML, 404 page, missing viewer).
    public static func parseGraphQL(_ data: Data, path: GeminiFetchPath, now: Date) throws -> GeminiAppUsage {
        guard let text = String(data: data, encoding: .utf8) else {
            throw UsageError.schemaChanged("response is not UTF-8 text")
        }
        let body = stripXSSIPrefix(text).trimmingCharacters(in: leadingJunk)
        if body.isEmpty {
            throw UsageError.schemaChanged("empty response")
        }
        if body.hasPrefix("<") {
            throw UsageError.schemaChanged("expected JSON but received an HTML page")
        }
        guard let json = GeminiJSON.parse(Data(body.utf8)) else {
            throw UsageError.schemaChanged("response is not valid JSON")
        }
        return try parseResults(results(fromJSON: json), path: path, now: now)
    }

    /// Parses the `<script type="application/json" data-bg3-relay-preload>` block embedded in the
    /// /usage HTML: `{"events":[{"id":"usage:0","kind":"chunk","chunk":"<GraphQL JSON string>"}]}`.
    /// Also fills `accountEmail` from `WIZ_global_data.oPEP7c` when present.
    public static func parseUsagePageHTML(_ html: String, now: Date) throws -> GeminiAppUsage {
        let blocks = GeminiHTMLScanner.relayPreloadBodies(in: html).map(preloadResults(fromBlock:))
        var candidates = blocks.filter { !$0.isEmpty }
        if candidates.count > 1 {
            // Normally one block per query; also try them together in case chunks were split.
            candidates.append(candidates.flatMap { $0 })
        }

        var failures: [UsageError] = []
        for results in candidates {
            do {
                var usage = try parseResults(results, path: .html, now: now)
                usage.accountEmail = extractAccountEmail(fromHTML: html)
                return usage
            } catch let error as UsageError {
                failures.append(error)
            }
        }

        // An explicit answer from the embedded data (signed out, rate limited...) wins.
        if let decisive = failures.first(where: { if case .schemaChanged = $0 { return false } else { return true } }) {
            throw decisive
        }
        if looksLikeSignInPage(html) {
            throw UsageError.signedOut(signedOutMessage)
        }
        if !blocks.isEmpty {
            if case .schemaChanged(let reason)? = failures.first {
                throw UsageError.schemaChanged("usage page: \(reason)")
            }
            throw UsageError.schemaChanged("usage page preload block has no data")
        }
        // No preload block at all. A signed-in page (account email present) or one that still
        // mentions usage fields means the page format changed; otherwise the session is gone.
        if extractAccountEmail(fromHTML: html) != nil || GeminiHTMLScanner.containsUsageData(html) {
            throw UsageError.schemaChanged("usage page has no preload data block")
        }
        throw UsageError.signedOut(signedOutMessage)
    }

    /// `"oPEP7c":"<email>"` from WIZ_global_data, if present.
    public static func extractAccountEmail(fromHTML html: String) -> String? {
        GeminiHTMLScanner.accountEmail(in: html)
    }

    /// True when an HTML body is a Google sign-in / account chooser page rather than Gemini.
    public static func looksLikeSignInPage(_ html: String) -> Bool {
        GeminiHTMLScanner.looksLikeSignInPage(html)
    }
}

// MARK: - Internals

extension GeminiUsageParser {
    static let signedOutMessage = "Not signed in to Gemini — sign in again."

    static let fiveHourID = "gemini.fiveHour"
    static let weeklyID = "gemini.weekly"
    static let fiveHourTitle = "5-hour limit"
    static let weeklyTitle = "Weekly limit"

    private static let leadingJunk = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))

    /// Normalises a parsed body to the list of GraphQL results (an array, or a single object).
    private static func results(fromJSON json: Any) throws -> [Any] {
        if let array = json as? [Any] { return array }
        if let object = json as? [String: Any] { return [object] }
        throw UsageError.schemaChanged("unexpected JSON shape")
    }

    /// GraphQL results embedded in one relay preload block (`{"events":[{"chunk":"<json>"}]}`).
    private static func preloadResults(fromBlock data: Data) -> [Any] {
        guard let json = GeminiJSON.parse(data) else { return [] }
        let events: [Any]
        if let object = json as? [String: Any] {
            events = GeminiJSON.array(object["events"]) ?? [object]
        } else if let array = json as? [Any] {
            events = array
        } else {
            return []
        }

        var results: [Any] = []
        for case let event as [String: Any] in events {
            guard let chunk = event["chunk"] else { continue }
            let parsed: Any?
            if let text = chunk as? String {
                parsed = GeminiJSON.parse(Data(stripXSSIPrefix(text).utf8))
            } else {
                parsed = chunk
            }
            if let array = parsed as? [Any] {
                results.append(contentsOf: array)
            } else if let object = parsed as? [String: Any] {
                results.append(object)
            }
        }
        return results
    }

    // MARK: GraphQL results

    /// Shared by the GraphQL and HTML paths: picks the main result, folds `__defer__` chunks into
    /// it, then reads `viewer.rpcs.getUsageInfo` (+ extra-usage branch and account status).
    static func parseResults(_ results: [Any], path: GeminiFetchPath, now: Date) throws -> GeminiAppUsage {
        let elements = results.compactMap { $0 as? [String: Any] }
        guard !elements.isEmpty else {
            throw UsageError.schemaChanged("response has no GraphQL results")
        }
        let errors = elements.flatMap { element in
            (GeminiJSON.array(element["errors"]) ?? []).compactMap { $0 as? [String: Any] }
        }

        guard let mainIndex = mainResultIndex(elements),
              var data = GeminiJSON.object(elements[mainIndex]["data"])
        else {
            throw missingUsageError(errors: errors, viewerIsNull: false, fallback: "response has no data")
        }
        for (index, element) in elements.enumerated() where index != mainIndex {
            mergeDeferred(element, into: &data)
        }

        let viewerValue = data["viewer"]
        if GeminiJSON.isNull(viewerValue) {
            throw missingUsageError(errors: errors, viewerIsNull: true, fallback: "viewer is null")
        }
        guard let viewer = GeminiJSON.object(viewerValue) else {
            throw missingUsageError(errors: errors, viewerIsNull: false, fallback: "response has no viewer")
        }
        guard let usageInfo = GeminiJSON.object(GeminiJSON.value(viewer, "rpcs", "getUsageInfo")) else {
            throw missingUsageError(errors: errors, viewerIsNull: false, fallback: "usage data (getUsageInfo) missing")
        }
        return makeUsage(viewer: viewer, usageInfo: usageInfo, path: path, now: now)
    }

    /// The main result: `path` absent or `[]`, preferring one that already carries usage data.
    private static func mainResultIndex(_ elements: [[String: Any]]) -> Int? {
        func isMain(_ element: [String: Any]) -> Bool {
            guard let path = element["path"], !GeminiJSON.isNull(path) else { return true }
            return (GeminiJSON.array(path) ?? [0]).isEmpty
        }
        func viewer(_ element: [String: Any]) -> Any? {
            GeminiJSON.object(element["data"])?["viewer"]
        }
        if let index = elements.firstIndex(where: { isMain($0) && GeminiJSON.object(GeminiJSON.value(viewer($0), "rpcs", "getUsageInfo")) != nil }) {
            return index
        }
        if let index = elements.firstIndex(where: { isMain($0) && viewer($0) != nil }) { return index }
        if let index = elements.firstIndex(where: { viewer($0) != nil }) { return index }
        return elements.firstIndex(where: { isMain($0) && $0["data"] != nil })
    }

    /// Folds a `__defer__` (or other incremental) result into the main `data` at its `path`,
    /// ignoring the `__defer__:…` labels. Existing non-null values are kept.
    private static func mergeDeferred(_ element: [String: Any], into data: inout [String: Any]) {
        guard let patch = GeminiJSON.object(element["data"]),
              let rawPath = GeminiJSON.array(element["path"]), !rawPath.isEmpty
        else { return }
        let path = rawPath.filter { component in
            guard let key = component as? String else { return true }
            return !key.hasPrefix("__defer__")
        }
        if let merged = merging(patch, into: data, at: path[...]) as? [String: Any] {
            data = merged
        }
    }

    private static func merging(_ patch: [String: Any], into base: Any?, at path: ArraySlice<Any>) -> Any? {
        guard let component = path.first else {
            guard let object = base as? [String: Any] else {
                return base == nil ? patch : base // never overwrite an explicit null / scalar
            }
            return deepMerge(object, patch)
        }
        if let key = component as? String {
            guard var object = base as? [String: Any] else { return base }
            if let merged = merging(patch, into: object[key], at: path.dropFirst()) {
                object[key] = merged
            }
            return object
        }
        if let index = GeminiJSON.int(component), var array = base as? [Any], array.indices.contains(index) {
            if let merged = merging(patch, into: array[index], at: path.dropFirst()) {
                array[index] = merged
            }
            return array
        }
        return base
    }

    private static func deepMerge(_ base: [String: Any], _ patch: [String: Any]) -> [String: Any] {
        var result = base
        for (key, value) in patch {
            switch (result[key], value) {
            case let (existing as [String: Any], incoming as [String: Any]):
                result[key] = deepMerge(existing, incoming)
            case (nil, _), (is NSNull, _):
                result[key] = value
            default:
                break
            }
        }
        return result
    }

    // MARK: Errors

    /// Explains why usage data is absent: signed out (code 7/16, auth messages, null viewer),
    /// rate limited / unavailable, or schema drift (`schemaChanged`, which the client treats as
    /// "try the next query").
    private static func missingUsageError(errors: [[String: Any]], viewerIsNull: Bool, fallback: String) -> UsageError {
        let usageErrors = errors.filter(affectsUsage)
        if usageErrors.contains(where: isAuthError) {
            return .signedOut(signedOutMessage)
        }
        if let transient = usageErrors.lazy.compactMap(transientError).first {
            return transient
        }
        if viewerIsNull {
            return .signedOut(signedOutMessage)
        }
        if !usageErrors.isEmpty {
            if let code = usageErrors.lazy.compactMap(rpcCode).first {
                return .schemaChanged("usage query failed with status \(code)")
            }
            return .schemaChanged(fallback)
        }
        if errors.contains(where: isAuthError) {
            return .signedOut(signedOutMessage)
        }
        return .schemaChanged(fallback)
    }

    /// Errors on the usage path (or global ones) as opposed to unrelated upsell RPCs.
    private static func affectsUsage(_ error: [String: Any]) -> Bool {
        let path = (GeminiJSON.array(error["path"]) ?? []).compactMap { $0 as? String }
        if path.isEmpty || path.contains("getUsageInfo") { return true }
        return path == ["viewer"] || path == ["viewer", "rpcs"]
    }

    private static let rpcCodesByName: [String: Int] = [
        "UNKNOWN": 2, "INVALID_ARGUMENT": 3, "DEADLINE_EXCEEDED": 4, "NOT_FOUND": 5,
        "PERMISSION_DENIED": 7, "RESOURCE_EXHAUSTED": 8, "FAILED_PRECONDITION": 9,
        "INTERNAL": 13, "UNAVAILABLE": 14, "UNAUTHENTICATED": 16,
    ]

    /// `google.rpc.Code` of a GraphQL error (`extensions.status.code`, numeric or by name).
    private static func rpcCode(_ error: [String: Any]) -> Int? {
        let candidates: [Any?] = [
            GeminiJSON.value(error, "extensions", "status", "code"),
            GeminiJSON.value(error, "extensions", "status", "status"),
            GeminiJSON.value(error, "extensions", "code"),
            error["errorType"],
        ]
        for candidate in candidates {
            if let number = candidate as? NSNumber, !GeminiJSON.isBoolean(number) {
                return number.intValue
            }
            if let text = GeminiJSON.string(candidate)?.trimmingCharacters(in: .whitespaces) {
                if let code = Int(text) { return code }
                if let code = rpcCodesByName[text.uppercased()] { return code }
            }
        }
        return nil
    }

    private static func isAuthError(_ error: [String: Any]) -> Bool {
        if let code = rpcCode(error), code == 7 || code == 16 { return true }
        let details = GeminiJSON.array(GeminiJSON.value(error, "extensions", "status", "details")) ?? []
        for case let detail as [String: Any] in details {
            let reason = GeminiJSON.string(detail["reason"])?.uppercased() ?? ""
            if reason == "UNAUTHENTICATED" || reason == "PERMISSION_DENIED" { return true }
        }
        let message = (GeminiJSON.string(error["message"]) ?? "").lowercased()
        return message.contains("permission") || message.contains("authenticat")
    }

    /// Server-side conditions where retrying another query would not help.
    private static func transientError(_ error: [String: Any]) -> UsageError? {
        switch rpcCode(error) {
        case 8: return .rateLimited
        case 14: return .http(503)
        case 4: return .http(504)
        default: return nil
        }
    }

    // MARK: Usage

    private static func makeUsage(viewer: [String: Any], usageInfo: [String: Any], path: GeminiFetchPath, now: Date) -> GeminiAppUsage {
        let tier = GeminiJSON.string(usageInfo["subscriptionTier"])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let attributes = accountAttributes(GeminiJSON.value(viewer, "status", "accountAttributes"))
        // Current query: a dictionary of gates. (Legacy `getUserStatus.featureGates` is an array of strings.)
        let canSeeUsageLimits = GeminiJSON.object(GeminiJSON.value(viewer, "status", "featureGates"))
            .flatMap { GeminiJSON.bool($0["canSeeUsageLimits"]) }

        let extraInfo = GeminiJSON.object(GeminiJSON.value(viewer, "if_extra_usage_enabled", "rpcs", "getUsageInfo"))
        let extraPools = (GeminiJSON.array(extraInfo?["pools"]) ?? []).map { GeminiJSON.object($0) }

        var fiveHour: UsageWindow?
        var weekly: UsageWindow?
        for (index, element) in (GeminiJSON.array(usageInfo["pools"]) ?? []).enumerated() {
            guard let pool = GeminiJSON.object(element),
                  let poolType = GeminiJSON.string(pool["poolType"])?.trimmingCharacters(in: .whitespaces).uppercased()
            else { continue }

            let id: String, title: String, kind: UsageWindow.Kind
            switch poolType {
            case "GXU_FIVE_HOURLY" where fiveHour == nil:
                (id, title, kind) = (fiveHourID, fiveHourTitle, .fiveHour)
            case "GXU_WEEKLY" where weekly == nil:
                (id, title, kind) = (weeklyID, weeklyTitle, .weekly)
            default:
                continue // unknown pool type (or a duplicate)
            }

            let resetsAt = GeminiTimestamp.date(from: GeminiJSON.value(pool, "gxu", "windowRefreshesAt") ?? pool["windowRefreshesAt"])
            let credits = GeminiJSON.int(pool["remainingCredits"])
                ?? remainingCredits(poolType: poolType, index: index, extraPools: extraPools)
            let window = UsageWindow(
                id: id,
                title: title,
                kind: kind,
                usedFraction: GeminiJSON.double(pool["percentageUsed"]),
                resetsAt: resetsAt,
                remainingCredits: credits
            )
            if kind == .fiveHour { fiveHour = window } else { weekly = window }
        }

        return GeminiAppUsage(
            plan: GeminiPlan.from(subscriptionTier: tier, attributes: attributes),
            rawSubscriptionTier: tier,
            attributes: attributes,
            fiveHour: fiveHour,
            weekly: weekly,
            extraUsageEnabled: GeminiJSON.bool(usageInfo["useOverageAiCredits"]) ?? GeminiJSON.bool(extraInfo?["useOverageAiCredits"]),
            canSeeUsageLimits: canSeeUsageLimits,
            accountEmail: nil,
            fetchedAt: now,
            path: path
        )
    }

    /// `if_extra_usage_enabled…pools[]` entry for a main pool: matched by `poolType`, or — for the
    /// legacy shape (`{"pool":"gxu", …}` without a type) — by position.
    private static func remainingCredits(poolType: String, index: Int, extraPools: [[String: Any]?]) -> Int? {
        for case let entry? in extraPools {
            if GeminiJSON.string(entry["poolType"])?.trimmingCharacters(in: .whitespaces).uppercased() == poolType {
                return GeminiJSON.int(entry["remainingCredits"])
            }
        }
        if extraPools.indices.contains(index), let entry = extraPools[index], GeminiJSON.string(entry["poolType"]) == nil {
            return GeminiJSON.int(entry["remainingCredits"])
        }
        return nil
    }

    private static func accountAttributes(_ value: Any?) -> GeminiAccountAttributes? {
        guard let object = GeminiJSON.object(value) else { return nil }
        return GeminiAccountAttributes(
            isDasherAccount: GeminiJSON.bool(object["isDasherAccount"]),
            isTier1ConsumerAccount: GeminiJSON.bool(object["isTier1ConsumerAccount"]),
            isTier2ConsumerAccount: GeminiJSON.bool(object["isTier2ConsumerAccount"]),
            isTierNeonConsumerAccount: GeminiJSON.bool(object["isTierNeonConsumerAccount"])
        )
    }
}
