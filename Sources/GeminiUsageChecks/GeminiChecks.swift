import Foundation
import GeminiUsageCore

// Owned by the "core-gemini" agent: add fixture-based checks here.
enum GeminiChecks {
    static func run(_ t: CheckRunner) {
        capturedFixtures(t)
        parserTolerance(t)
        usagePageHTML(t)
        urlEncoding(t)
        accountIndexes(t)
        signInFlow(t)
        fetchChain(t)
        sessionConfiguration(t)
    }
}

// MARK: - Helpers

private extension GeminiChecks {
    static let signedOutMessage = "Not signed in to Gemini — sign in again."
    static let now = iso("2026-12-02T08:00:00Z")
    /// Fake values only — never real session data.
    static let fakeCookie = "SID=fake-sid-value; __Secure-1PSID=fake-1psid-value; __Secure-1PSIDTS=fake-ts"
    static let fakeUserAgent = "Mozilla/5.0 (Macintosh) GeminiUsageChecks/1.0"
    static let defaultCredentials = GeminiCredentials(cookieHeader: fakeCookie, userAgent: fakeUserAgent, accountIndex: 0)

    static func parse(_ text: String, path: GeminiFetchPath = .graphQL) throws -> GeminiAppUsage {
        try GeminiUsageParser.parseGraphQL(Data(text.utf8), path: path, now: now)
    }

    static func usageError(_ error: Error) -> UsageError? {
        error as? UsageError
    }

    static func isSignedOut(_ error: Error) -> Bool {
        if case .signedOut? = usageError(error) { return true }
        return false
    }

    static func isSchemaChanged(_ error: Error) -> Bool {
        if case .schemaChanged? = usageError(error) { return true }
        return false
    }

    static func checkWindow(
        _ t: CheckRunner,
        _ window: UsageWindow?,
        id: String,
        title: String,
        kind: UsageWindow.Kind,
        used: Double,
        resetsAt: Date?,
        credits: Int?,
        file: String = #fileID,
        line: Int = #line
    ) {
        guard let window else {
            t.expect(false, "missing window \(id)", file: file, line: line)
            return
        }
        t.expectEqual(window.id, id, file: file, line: line)
        t.expectEqual(window.title, title, file: file, line: line)
        t.expectEqual(window.kind, kind, file: file, line: line)
        t.expectClose(window.usedFraction, used, tolerance: 1e-12, "usedFraction of \(id)", file: file, line: line)
        t.expectEqual(window.duration, kind.defaultDuration, "duration of \(id)", file: file, line: line)
        t.expectEqual(window.remainingCredits, credits, "credits of \(id)", file: file, line: line)
        if let resetsAt {
            t.expectClose(window.resetsAt?.timeIntervalSince1970, resetsAt.timeIntervalSince1970, tolerance: 1, "resetsAt of \(id)", file: file, line: line)
        } else {
            t.expect(window.resetsAt == nil, "resetsAt of \(id) should be nil", file: file, line: line)
        }
    }

    /// The numbers of the captured Pro account (current query, legacy query and /usage page agree).
    static func checkCapturedProAccount(_ t: CheckRunner, _ usage: GeminiAppUsage, file: String = #fileID, line: Int = #line) {
        t.expectEqual(usage.plan, .pro, file: file, line: line)
        t.expectEqual(usage.rawSubscriptionTier, "TIER1", file: file, line: line)
        t.expectEqual(usage.extraUsageEnabled, false, file: file, line: line)
        checkWindow(t, usage.fiveHour, id: "gemini.fiveHour", title: "5-hour limit", kind: .fiveHour, used: 0,
                    resetsAt: iso("2026-12-02T10:02:56.993Z"), credits: 2400, file: file, line: line)
        checkWindow(t, usage.weekly, id: "gemini.weekly", title: "Weekly limit", kind: .weekly, used: 0.00864372,
                    resetsAt: iso("2026-12-08T03:02:56.993Z"), credits: 47965, file: file, line: line)
        t.expectEqual(usage.weekly?.usedPercent, 1, "0.86% shows as 1% like the web page", file: file, line: line)
        t.expectEqual(usage.fiveHour?.usedPercent, 0, file: file, line: line)
        t.expectEqual(usage.windows.map(\.id), ["gemini.fiveHour", "gemini.weekly"], file: file, line: line)
    }

    /// A GraphQL body with a single weekly pool whose `windowRefreshesAt` is the given JSON value.
    static func singlePoolBody(windowRefreshesAt value: String) -> String {
        #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":{"subscriptionTier":"TIER1","pools":[{"poolType":"GXU_WEEKLY","percentageUsed":0.5,"gxu":{"windowRefreshesAt":"#
            + value
            + #"}}]}}}},"path":[]}]"#
    }

    /// `getUsageInfo: null` with one GraphQL error (`code` is a JSON literal).
    static func usageErrorBody(code: String, message: String = "Something failed", path: String = #"["viewer","rpcs","getUsageInfo"]"#) -> String {
        #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}},"errors":[{"message":""#
            + message
            + #"","errorType":"DATA_FETCHING_EXCEPTION","path":"#
            + path
            + #","extensions":{"status":{"code":"#
            + code
            + #"}}}],"path":[]}]"#
    }
}

// MARK: - Captured fixtures

private extension GeminiChecks {
    static func capturedFixtures(_ t: CheckRunner) {
        t.suite("Gemini parser: captured current query") {
            let usage = try parse(GeminiFixtures.currentQuerySignedIn)
            checkCapturedProAccount(t, usage)
            t.expectEqual(usage.path, .graphQL)
            t.expectEqual(usage.fetchedAt, now)
            t.expectEqual(usage.canSeeUsageLimits, true)
            t.expectEqual(usage.attributes, GeminiAccountAttributes(
                isDasherAccount: false,
                isTier1ConsumerAccount: true,
                isTier2ConsumerAccount: false,
                isTierNeonConsumerAccount: false
            ))
            t.expectEqual(usage.accountEmail, nil)
            // 6 fractional digits are kept, not truncated to whole seconds.
            t.expectClose(usage.fiveHour?.resetsAt?.timeIntervalSince1970,
                          iso("2026-12-02T10:02:56Z").timeIntervalSince1970 + 0.993639, tolerance: 1e-5)
            t.expectClose(usage.weekly?.resetsAt?.timeIntervalSince1970,
                          iso("2026-12-08T03:02:56Z").timeIntervalSince1970 + 0.993843, tolerance: 1e-5)
            // The path is passed through untouched.
            t.expectEqual(try parse(GeminiFixtures.currentQuerySignedIn, path: .html).path, .html)
        }

        t.suite("Gemini parser: XSSI prefix, Ultra, extra usage on") {
            t.expect(GeminiFixtures.currentQueryWithXSSIPrefix.hasPrefix(")]}'"), "fixture carries the XSSI guard")
            t.expect(GeminiUsageParser.stripXSSIPrefix(GeminiFixtures.currentQueryWithXSSIPrefix).hasPrefix("[{\"data\""), "guard + newline removed")
            t.expectEqual(GeminiUsageParser.stripXSSIPrefix(")]}'\n\n[1]"), "[1]")
            t.expectEqual(GeminiUsageParser.stripXSSIPrefix(")]}',\n[1]"), "[1]")
            t.expectEqual(GeminiUsageParser.stripXSSIPrefix("\n)]}'[1]"), "[1]")
            t.expectEqual(GeminiUsageParser.stripXSSIPrefix("[1]"), "[1]", "no prefix: unchanged")
            t.expectEqual(GeminiUsageParser.stripXSSIPrefix(""), "")

            let usage = try parse(GeminiFixtures.currentQueryWithXSSIPrefix)
            t.expectEqual(usage.plan, .ultra)
            t.expectEqual(usage.rawSubscriptionTier, "TIER2")
            t.expectEqual(usage.extraUsageEnabled, true)
            t.expectEqual(usage.canSeeUsageLimits, true)
            t.expectEqual(usage.attributes?.isTier2ConsumerAccount, true)
            // Extra-usage pools are listed FIVE_HOURLY first here (main pools too) — matched by poolType.
            checkWindow(t, usage.fiveHour, id: "gemini.fiveHour", title: "5-hour limit", kind: .fiveHour, used: 0.42,
                        resetsAt: iso("2026-12-02T12:15:00Z"), credits: 1392)
            checkWindow(t, usage.weekly, id: "gemini.weekly", title: "Weekly limit", kind: .weekly, used: 0.18,
                        resetsAt: iso("2026-12-07T09:00:00.5Z"), credits: 39674)
            t.expectClose(usage.weekly?.resetsAt?.timeIntervalSince1970,
                          iso("2026-12-07T09:00:00Z").timeIntervalSince1970 + 0.5, tolerance: 1e-6, "1 fractional digit")
            t.expectEqual(usage.fiveHour?.usedPercent, 42)
        }

        t.suite("Gemini parser: legacy query") {
            let usage = try parse(GeminiFixtures.legacyQuerySignedIn, path: .graphQLLegacy)
            checkCapturedProAccount(t, usage) // credits mapped by order: weekly 47965, 5-hour 2400
            t.expectEqual(usage.path, .graphQLLegacy)
            t.expectEqual(usage.attributes, nil, "legacy query has no viewer.status")
            t.expectEqual(usage.canSeeUsageLimits, nil, "legacy featureGates is an array of strings: ignored")
        }

        t.suite("Gemini parser: signed out") {
            for (name, body) in [("anonymous", GeminiFixtures.legacyQueryAnonymous), ("viewerNull", GeminiFixtures.viewerNull)] {
                t.expectThrows(name) {
                    _ = try parse(body)
                } where: { error in
                    usageError(error) == .signedOut(signedOutMessage) && usageError(error)?.isAuthProblem == true
                }
            }
        }

        t.suite("Gemini parser: empty pools") {
            let usage = try parse(GeminiFixtures.emptyPools)
            t.expect(usage.fiveHour == nil, "no 5-hour window")
            t.expect(usage.weekly == nil, "no weekly window")
            t.expect(usage.windows.isEmpty, "no windows")
            t.expectEqual(usage.plan, .pro)
            t.expectEqual(usage.extraUsageEnabled, false)
        }

        t.suite("Gemini parser: not JSON / wrong shape") {
            t.expectThrows("404 page") {
                _ = try parse(GeminiFixtures.notFoundHTML)
            } where: { error in
                // Never echo the body into the error.
                let text = (error as? UsageError)?.errorDescription ?? ""
                return isSchemaChanged(error) && !text.contains("404.") && !text.contains("<") && !text.contains("That")
            }
            let malformed = [
                "", "   ", "not json", "null", "42", "[]", "[1,2]", "{}",
                #"[{"data":{}}]"#,
                #"[{"data":{"viewer":{}}}]"#,
                #"[{"data":{"viewer":{"rpcs":{}}},"path":[]}]"#,
                #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}},"path":[]}]"#,
                #"[{"errors":[{"message":"PersistedQueryNotFound"}]}]"#,
            ]
            for body in malformed {
                t.expectThrows("body \(body.prefix(40))") { _ = try parse(body) } where: { isSchemaChanged($0) }
            }
            t.expectThrows("invalid UTF-8") {
                _ = try GeminiUsageParser.parseGraphQL(Data([0xFF, 0xFE, 0x5B]), path: .graphQL, now: now)
            } where: { isSchemaChanged($0) }
        }
    }
}

// MARK: - Tolerance (synthetic variants of the real shape)

private extension GeminiChecks {
    static func parserTolerance(_ t: CheckRunner) {
        t.suite("Gemini parser: tolerant field handling") {
            // Shuffled keys, numbers as strings / ints, credits as numbers, missing gxu, unknown pool
            // types, extra-usage flag only on the extra branch, legacy-style featureGates array.
            let body = #"""
            [{"path":[],"data":{"viewer":{"status":{"featureGates":["CAN_ENROLL_IN_AUREUS"]},
              "if_extra_usage_enabled":{"rpcs":{"getUsageInfo":{"useOverageAiCredits":true,"pools":[
                {"remainingCredits":1500,"poolType":"GXU_FIVE_HOURLY"},
                {"remainingCredits":"9000.0","poolType":"GXU_WEEKLY"},
                {"remainingCredits":"5","poolType":"GXU_MONTHLY"}]}}},
              "rpcs":{"getUsageInfo":{"pools":[
                {"poolType":"GXU_MONTHLY","percentageUsed":0.5},
                {"percentageUsed":"0.25","poolType":"GXU_FIVE_HOURLY"},
                {"poolType":"GXU_WEEKLY","percentageUsed":1,"gxu":{"windowRefreshesAt":"2026-12-08T03:02:56Z"}}],
                "subscriptionTier":"TIER_HELIUM"}}}}}]
            """#
            let usage = try parse(body)
            checkWindow(t, usage.fiveHour, id: "gemini.fiveHour", title: "5-hour limit", kind: .fiveHour, used: 0.25, resetsAt: nil, credits: 1500)
            checkWindow(t, usage.weekly, id: "gemini.weekly", title: "Weekly limit", kind: .weekly, used: 1,
                        resetsAt: iso("2026-12-08T03:02:56Z"), credits: 9000)
            t.expectEqual(usage.plan, .other("TIER_HELIUM"))
            t.expectEqual(usage.extraUsageEnabled, true, "falls back to the extra-usage branch")
            t.expectEqual(usage.canSeeUsageLimits, nil)
            t.expectEqual(usage.attributes, nil)

            // Legacy {pool:"gxu"} entries are matched by position, unknown main pools included.
            let legacy = #"[{"data":{"viewer":{"if_extra_usage_enabled":{"rpcs":{"getUsageInfo":{"pools":[{"pool":"gxu","remainingCredits":"10"},{"pool":"gxu","remainingCredits":"20"},{"pool":"gxu","remainingCredits":"30"}]}}},"rpcs":{"getUsageInfo":{"subscriptionTier":"TIER1","pools":[{"poolType":"GXU_FIVE_HOURLY","percentageUsed":0.1},{"poolType":"GXU_DAILY","percentageUsed":0.2},{"poolType":"GXU_WEEKLY","percentageUsed":0.3}]}}}},"path":[]}]"#
            let byOrder = try parse(legacy)
            t.expectEqual(byOrder.fiveHour?.remainingCredits, 10)
            t.expectEqual(byOrder.weekly?.remainingCredits, 30)
            t.expectEqual(byOrder.extraUsageEnabled, nil)

            // No extra-usage branch at all, no credits.
            let bare = try parse(#"[{"data":{"viewer":{"rpcs":{"getUsageInfo":{"pools":[{"poolType":"gxu_weekly","percentageUsed":0.7}]}}}}}]"#)
            t.expectEqual(bare.weekly?.remainingCredits, nil)
            t.expectClose(bare.weekly?.usedFraction, 0.7, "pool type compared case-insensitively")
            t.expectEqual(bare.plan, nil, "no tier, no attributes: plan unknown")

            // A single result object instead of an array.
            let single = try parse(#"{"data":{"viewer":{"rpcs":{"getUsageInfo":{"subscriptionTier":"TIER2","pools":[]}}}}}"#)
            t.expectEqual(single.plan, .ultra)

            // getUsageInfo delivered in a __defer__ chunk is folded into the main result.
            let deferred = #"[{"data":{"viewer":{"rpcs":{"id":"ViewerRpcs__viewer_rpcs_v1"},"status":{"featureGates":{"canSeeUsageLimits":false}}}},"path":[]},{"data":{"__typename":"ViewerRpcs","getUsageInfo":{"subscriptionTier":"TIER1","useOverageAiCredits":false,"pools":[{"poolType":"GXU_WEEKLY","percentageUsed":0.5,"gxu":{"windowRefreshesAt":"2026-12-08T03:02:56Z"}}]}},"path":["viewer","rpcs","__defer__:2:UsagePage$defer$Usage"]}]"#
            let merged = try parse(deferred)
            t.expectClose(merged.weekly?.usedFraction, 0.5, "deferred getUsageInfo")
            t.expectEqual(merged.canSeeUsageLimits, false)
            t.expectEqual(merged.plan, .pro)

            // Deferred value replaces an explicit null placeholder; list indexes in deferred paths.
            let nullPlaceholder = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}},"path":[]},{"data":{"getUsageInfo":{"pools":[{"poolType":"GXU_WEEKLY","percentageUsed":0.25}]}},"path":["viewer","rpcs","__defer__:0:x"]},{"data":{"gxu":{"windowRefreshesAt":"2026-12-08T03:02:56Z"}},"path":["viewer","rpcs","getUsageInfo","pools",0,"__defer__:1:y"]}]"#
            let filled = try parse(nullPlaceholder)
            t.expectClose(filled.weekly?.usedFraction, 0.25, "null placeholder filled by deferred chunk")
            t.expectClose(filled.weekly?.resetsAt?.timeIntervalSince1970, iso("2026-12-08T03:02:56Z").timeIntervalSince1970, tolerance: 1e-6, "deferred into pools[0]")
        }

        t.suite("Gemini parser: timestamps") {
            let base = iso("2026-12-02T10:02:56Z").timeIntervalSince1970
            let cases: [(String, Double)] = [
                (#""2026-12-02T10:02:56Z""#, base),
                (#""2026-12-02T10:02:56.9Z""#, base + 0.9),
                (#""2026-12-02T10:02:56.993Z""#, base + 0.993),
                (#""2026-12-02T10:02:56.993639Z""#, base + 0.993639),
                (#""2026-12-02T10:02:56.993639123Z""#, base + 0.993639123),
                (#""2026-12-02T15:32:56.5+05:30""#, base + 0.5),
                (#""2026-12-02T02:02:56-0800""#, base),
                (#""2026-12-02t10:02:56.25z""#, base + 0.25),
                (#""2026-12-02T10:02:56.25""#, base + 0.25),
                (#"{"seconds":"\#(Int(base))","nanos":993639000}"#, base + 0.993639),
                ("\(Int(base) * 1000)", base),
                (#""2028-02-29T00:00:00Z""#, iso("2028-02-29T00:00:00Z").timeIntervalSince1970),
            ]
            for (value, expected) in cases {
                let usage = try parse(singlePoolBody(windowRefreshesAt: value))
                t.expectClose(usage.weekly?.resetsAt?.timeIntervalSince1970, expected, tolerance: 1e-5, "windowRefreshesAt \(value)")
            }
            for invalid in [#""not a date""#, #""2026-13-02T10:02:56Z""#, #""2027-02-29T10:00:00Z""#, #""2026-12-02T10:02:56.Z""#, "null", "true"] {
                let usage = try parse(singlePoolBody(windowRefreshesAt: invalid))
                t.expect(usage.weekly != nil, "window kept despite bad timestamp \(invalid)")
                t.expect(usage.weekly?.resetsAt == nil, "unparseable timestamp \(invalid) -> nil")
            }
        }

        t.suite("Gemini parser: GraphQL error classification") {
            let expectations: [(String, UsageError?)] = [
                (usageErrorBody(code: "7", message: "The caller does not have permission"), .signedOut(signedOutMessage)),
                (usageErrorBody(code: "16"), .signedOut(signedOutMessage)),
                (usageErrorBody(code: #""UNAUTHENTICATED""#), .signedOut(signedOutMessage)),
                (usageErrorBody(code: "3", message: "Request had insufficient authentication scopes."), .signedOut(signedOutMessage)),
                (usageErrorBody(code: "8", message: "Quota exceeded"), .rateLimited),
                (usageErrorBody(code: "14", message: "The service is currently unavailable."), .http(503)),
                (usageErrorBody(code: "3", message: "Request contains an invalid argument."), nil), // drift
                (usageErrorBody(code: "13", message: "Internal error encountered."), nil), // drift
                // Only an unrelated upsell RPC failed with 16 while usage is null: signed out (anonymous shape).
                (usageErrorBody(code: "16", message: "x", path: #"["viewer","if_workspace_upsell_enabled","rpcs","fetchRecommendations"]"#), .signedOut(signedOutMessage)),
                (#"[{"data":null,"errors":[{"message":"x","extensions":{"status":{"code":16}}}]}]"#, .signedOut(signedOutMessage)),
            ]
            for (body, expected) in expectations {
                t.expectThrows("expected \(expected.map { "\($0)" } ?? "schemaChanged")") {
                    _ = try parse(body)
                } where: { error in
                    if let expected { return usageError(error) == expected }
                    return isSchemaChanged(error)
                }
            }
        }
    }
}

// MARK: - /usage HTML

private extension GeminiChecks {
    static func usagePageHTML(_ t: CheckRunner) {
        t.suite("Gemini /usage page HTML") {
            let usage = try GeminiUsageParser.parseUsagePageHTML(GeminiFixtures.usagePageHTML, now: now)
            checkCapturedProAccount(t, usage)
            t.expectEqual(usage.path, .html)
            t.expectEqual(usage.accountEmail, "someone@example.com")
            t.expectEqual(usage.canSeeUsageLimits, true)
            t.expectEqual(usage.attributes?.isTier1ConsumerAccount, true)
            t.expectEqual(usage.fetchedAt, now)

            // Attribute order / quoting / case, and a ">" inside a quoted attribute value.
            let reordered = GeminiFixtures.usagePageHTML.replacingOccurrences(
                of: #"<script type="application/json" data-bg3-relay-preload nonce="n0nce">"#,
                with: #"<SCRIPT nonce='a>b' DATA-BG3-RELAY-PRELOAD="" type=application/json>"#
            )
            t.expect(reordered != GeminiFixtures.usagePageHTML, "fixture rewritten")
            let reorderedUsage = try GeminiUsageParser.parseUsagePageHTML(reordered, now: now)
            checkCapturedProAccount(t, reorderedUsage)

            // Lots of unrelated scripts (≈1 MB page) before the preload block.
            let filler = String(repeating: "<script nonce=\"n0nce\">var x = '<b>' + 1;</script><div>Usage limits</div>\n", count: 12_000)
            let bigPage = GeminiFixtures.usagePageHTML.replacingOccurrences(of: "<body>", with: "<body>" + filler)
            let started = Date()
            let bigUsage = try GeminiUsageParser.parseUsagePageHTML(bigPage, now: now)
            t.expect(Date().timeIntervalSince(started) < 5, "large page parsed quickly")
            t.expectClose(bigUsage.weekly?.usedFraction, 0.00864372)

            t.expectThrows("signed-out usage page") {
                _ = try GeminiUsageParser.parseUsagePageHTML(GeminiFixtures.signedOutUsagePageHTML, now: now)
            } where: { usageError($0) == .signedOut(signedOutMessage) }
            t.expectThrows("Google sign-in page") {
                _ = try GeminiUsageParser.parseUsagePageHTML(GeminiFixtures.googleSignInPageHTML, now: now)
            } where: { isSignedOut($0) }

            // Preload present but the embedded result says signed out.
            let signedOutPreload = #"<html><body><script data-bg3-relay-preload type="application/json">{"events":[{"id":"usage:0","kind":"chunk","chunk":"[{\"data\":{\"viewer\":null},\"path\":[]}]"}]}</script></body></html>"#
            t.expectThrows("preload with viewer null") {
                _ = try GeminiUsageParser.parseUsagePageHTML(signedOutPreload, now: now)
            } where: { isSignedOut($0) }

            // Signed in (email known) but no preload block: the page format changed.
            let noPreload = #"<html><head><title>Usage</title><script>window.WIZ_global_data = {"oPEP7c":"someone@example.com"};</script></head><body>Usage limits</body></html>"#
            t.expectThrows("signed-in page without preload") {
                _ = try GeminiUsageParser.parseUsagePageHTML(noPreload, now: now)
            } where: { isSchemaChanged($0) }
            let movedData = #"<html><body><script>var d = {"percentageUsed":0.5};</script></body></html>"#
            t.expectThrows("usage fields outside a preload block") {
                _ = try GeminiUsageParser.parseUsagePageHTML(movedData, now: now)
            } where: { isSchemaChanged($0) }
            let garbledPreload = #"<html><body><script data-bg3-relay-preload>{"events":[{"kind":"chunk","chunk":"[{\"data\":{\"somethingElse\":1},\"path\":[]}]"}]}</script></body></html>"#
            t.expectThrows("preload without usage") {
                _ = try GeminiUsageParser.parseUsagePageHTML(garbledPreload, now: now)
            } where: { isSchemaChanged($0) }
        }

        t.suite("Gemini sign-in detection and account email") {
            t.expect(GeminiUsageParser.looksLikeSignInPage(GeminiFixtures.googleSignInPageHTML), "accounts.google.com sign-in form")
            t.expect(GeminiUsageParser.looksLikeSignInPage(GeminiFixtures.signedOutUsagePageHTML), "ServiceLogin link")
            t.expect(GeminiUsageParser.looksLikeSignInPage("<html><head><title>Sign in - Google Accounts</title></head></html>"), "sign-in title")
            t.expect(GeminiUsageParser.looksLikeSignInPage(#"<script>var u = "https:\/\/accounts.google.com\/ServiceLogin?continue=x";</script>"#), "escaped ServiceLogin URL")
            t.expect(!GeminiUsageParser.looksLikeSignInPage(GeminiFixtures.usagePageHTML), "signed-in usage page")
            t.expect(!GeminiUsageParser.looksLikeSignInPage(GeminiFixtures.notFoundHTML), "404 page")
            t.expect(!GeminiUsageParser.looksLikeSignInPage(#"<a href="https://accounts.google.com/SignOutOptions?hl=en">Sign out</a>"#), "sign-out link")

            t.expectEqual(GeminiUsageParser.extractAccountEmail(fromHTML: GeminiFixtures.usagePageHTML), "someone@example.com")
            t.expectEqual(GeminiUsageParser.extractAccountEmail(fromHTML: #"{"oPEP7c":"someone@example.com"}"#), "someone@example.com")
            t.expectEqual(GeminiUsageParser.extractAccountEmail(fromHTML: #"{"oPEP7c" : "first.last\x40example.co.uk"}"#), "first.last@example.co.uk")
            t.expectEqual(GeminiUsageParser.extractAccountEmail(fromHTML: #"{"oPEP7c":"","x":1}"#), nil)
            t.expectEqual(GeminiUsageParser.extractAccountEmail(fromHTML: #"{"oPEP7c":"not an email"}"#), nil)
            t.expectEqual(GeminiUsageParser.extractAccountEmail(fromHTML: GeminiFixtures.signedOutUsagePageHTML), nil)
        }
    }
}

// MARK: - URL encoding

private extension GeminiChecks {
    static func urlEncoding(_ t: CheckRunner) {
        t.suite("Gemini GraphQL URL") {
            let url = GeminiWebClient.graphQLURL(accountIndex: 0, query: .current)
            let text = url.absoluteString
            t.expect(text.hasPrefix("https://gemini.google.com/u/0/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery?query_signature="), "base URL")
            t.expect(text.contains("query_signature=2%2FkQMkcXOADdujzEdpmM%2BsSd9GyTeqxydhOIheQmmrcaQ%3D&variables="), "signature strictly encoded")

            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~%")
            for query in GeminiQuery.defaults {
                let url = GeminiWebClient.graphQLURL(accountIndex: 3, query: query)
                t.expect(url.path.hasPrefix("/u/3/"), "account index in path")
                guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                    t.expect(false, "URL parses")
                    continue
                }
                let rawPairs = (components.percentEncodedQuery ?? "").split(separator: "&")
                t.expectEqual(rawPairs.count, 2)
                for pair in rawPairs {
                    let value = pair.split(separator: "=", maxSplits: 1).last ?? ""
                    t.expect(value.unicodeScalars.allSatisfy { unreserved.contains($0) }, "only unreserved characters + escapes in \(pair.prefix(20))")
                }
                let items = components.queryItems ?? []
                t.expectEqual(items.map(\.name), ["query_signature", "variables"])
                t.expectEqual(items.first?.value, query.signature, "signature round-trips")
                t.expectEqual(items.last?.value, query.variablesJSON, "variables round-trip to the exact JSON")
                t.expect((try? JSONSerialization.jsonObject(with: Data(query.variablesJSON.utf8))) is [String: Any], "variables are a JSON object")
            }
            t.expect(GeminiWebClient.graphQLURL(accountIndex: -4, query: .legacy).path.hasPrefix("/u/0/"), "negative index clamps to 0")
            t.expectEqual(GeminiWebClient.usageURL(accountIndex: 2).absoluteString, "https://gemini.google.com/u/2/usage")
        }
    }
}

// MARK: - Account index and the sign-in window's rules

private extension GeminiChecks {
    static func url(_ text: String) -> URL {
        URL(string: text)!
    }

    static func accountIndexes(_ t: CheckRunner) {
        t.suite("Gemini account index in URLs") {
            let cases: [(String, Int)] = [
                ("https://gemini.google.com/u/1/usage", 1),
                ("https://gemini.google.com/u/0/app", 0),
                ("https://gemini.google.com/u/3", 3),
                ("https://gemini.google.com/u/12/app?hl=en#chat", 12),
                ("https://gemini.google.com/app", 0),
                ("https://gemini.google.com/", 0),
                ("https://gemini.google.com", 0),
                ("https://gemini.google.com/app?authuser=2", 2),
                ("https://gemini.google.com/usage?hl=en&authuser=4", 4),
                ("https://gemini.google.com/u/1/app?authuser=2", 1),      // the path wins
                ("https://gemini.google.com/app?authuser=someone%40example.com", 0),
                ("https://gemini.google.com/u/x/app", 0),
                ("https://gemini.google.com/u/x/app?authuser=3", 3),
                ("https://gemini.google.com/u/-1/app", 0),
                ("https://gemini.google.com/app?authuser=-2", 0),
                ("https://gemini.google.com/x/u/2/app", 0),                // /u/ must come first
                ("https://gemini.google.com/user/2/app", 0),
            ]
            for (text, expected) in cases {
                t.expectEqual(GeminiWebClient.accountIndex(in: url(text)), expected, text)
            }
            for index in 0...4 {
                t.expectEqual(GeminiWebClient.accountIndex(in: GeminiWebClient.usageURL(accountIndex: index)), index, "usage URL \(index)")
                t.expectEqual(GeminiWebClient.accountIndex(in: GeminiWebClient.graphQLURL(accountIndex: index, query: .current)), index, "GraphQL URL \(index)")
            }
        }

        t.suite("Gemini add-account sign-in URL") {
            let addSession = GeminiWebClient.addSessionURL(accountIndex: 1)
            t.expectEqual(addSession.absoluteString, "https://accounts.google.com/AddSession?continue=https%3A%2F%2Fgemini.google.com%2Fu%2F1%2Fusage")
            t.expectEqual(addSession.host, "accounts.google.com")
            t.expectEqual(addSession.path, "/AddSession")
            let items = URLComponents(url: addSession, resolvingAgainstBaseURL: false)?.queryItems ?? []
            t.expectEqual(items.map(\.name), ["continue"])
            t.expectEqual(items.first?.value, GeminiWebClient.usageURL(accountIndex: 1).absoluteString, "continues to account 1's usage page")
            t.expectEqual(GeminiWebClient.addSessionURL(accountIndex: -3), GeminiWebClient.addSessionURL(accountIndex: 0), "negative index clamps to 0")
        }
    }

    static func signInFlow(_ t: CheckRunner) {
        let addAccount1 = GeminiWebClient.addSessionURL(accountIndex: 1)

        t.suite("Sign-in window: first sign-in") {
            // Account 0, no session yet: the first signed-in account-0 page is success (any path).
            var flow = GeminiSignInFlow(accountIndex: 0, sessionExisted: false)
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/0/usage")), .signedIn)
            flow = GeminiSignInFlow(accountIndex: 0, sessionExisted: false)
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/app")), .signedIn, "no /u/ = account 0")

            // Account 1 in a fresh store: Google lands on account 0 after the first sign-in -> offer
            // the add-account sign-in once; landing on /u/1/ (any path) is success.
            flow = GeminiSignInFlow(accountIndex: 1, sessionExisted: false)
            flow.noteNavigation(to: url("https://accounts.google.com/v3/signin/identifier?continue=x"))
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/0/app")),
                          .offerAddAccount(opened: 0, addAccountURL: addAccount1))
            t.expect(flow.offeredAddAccount)
            flow.noteNavigation(to: addAccount1)
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/1/app")), .signedIn)
        }

        t.suite("Sign-in window: Google has no such account") {
            // Offered once, never again (no loop): later mismatches only explain.
            var flow = GeminiSignInFlow(accountIndex: 3, sessionExisted: false)
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/0/app")),
                          .offerAddAccount(opened: 0, addAccountURL: GeminiWebClient.addSessionURL(accountIndex: 3)))
            flow.noteNavigation(to: GeminiWebClient.addSessionURL(accountIndex: 3))
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/1/usage")), .accountUnavailable(opened: 1))
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/app")), .accountUnavailable(opened: 0))
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/app?authuser=2")), .accountUnavailable(opened: 2))
            // ...but the right account still succeeds if the user gets there.
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/3/app")), .signedIn)

            // Negative indexes are account 0.
            var clamped = GeminiSignInFlow(accountIndex: -2, sessionExisted: false)
            t.expectEqual(clamped.accountIndex, 0)
            t.expectEqual(clamped.verdict(forSignedInPage: url("https://gemini.google.com/u/0/usage")), .signedIn)
        }

        t.suite("Sign-in window: Sign In Again") {
            // Session for account 0 exists and the user wants account 1 (the UX-1 scenario):
            // /u/1/usage is redirected to /u/0/app -> add-account sign-in -> /u/1/usage = success.
            var flow = GeminiSignInFlow(accountIndex: 1, sessionExisted: true)
            t.expect(flow.requiresSignInNavigation)
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/0/app")),
                          .offerAddAccount(opened: 0, addAccountURL: addAccount1))
            flow.noteNavigation(to: addAccount1)
            t.expect(flow.passedThroughSignIn)
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/1/usage")), .signedIn)

            // Already signed in to the wanted account: no auto-close until a pass through Google's sign-in.
            flow = GeminiSignInFlow(accountIndex: 0, sessionExisted: true)
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/0/usage")), .alreadySignedIn)
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/app")), .alreadySignedIn)
            for other in [
                "https://gemini.google.com/u/0/usage",
                "https://www.google.com/",
                "https://myaccount.google.com/",
                "http://accounts.google.com/ServiceLogin",            // not https
                "https://accounts.google.com.example.invalid/",
                "https://notaccounts.google.com/",
            ] {
                flow.noteNavigation(to: url(other))
            }
            flow.noteNavigation(to: nil)
            t.expect(!flow.passedThroughSignIn, "only https://accounts.google.com counts")
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/0/usage")), .alreadySignedIn)
            t.expect(!flow.offeredAddAccount, "the right account never triggers the add-account offer")
            flow.noteNavigation(to: url("https://ACCOUNTS.google.com/AccountChooser?continue=x"))
            t.expect(flow.passedThroughSignIn)
            t.expectEqual(flow.verdict(forSignedInPage: url("https://gemini.google.com/u/0/usage")), .signedIn)
        }

        t.suite("Sign-in window: what the app does when it ends") {
            typealias Flow = GeminiSignInFlow
            // A sign-in may be another account: new credentials, whatever the source was.
            t.expectEqual(Flow.followUp(after: .signedIn, usingWebSession: true), .adoptSession)
            t.expectEqual(Flow.followUp(after: .signedIn, usingWebSession: false), .adoptSession)
            // "Use This Account" keeps the session in use: a plain refresh, so its numbers stay and
            // thresholds already notified don't fire again.
            t.expectEqual(Flow.followUp(after: .keptSession, usingWebSession: true), .refresh)
            // ...unless another source was picked while the window was open: the user chose this one.
            t.expectEqual(Flow.followUp(after: .keptSession, usingWebSession: false), .adoptSession)
            // Closed early: re-check the in-app session now; other sources ignore the WebKit store.
            t.expectEqual(Flow.followUp(after: .cancelled, usingWebSession: true), .refresh)
            t.expectEqual(Flow.followUp(after: .cancelled, usingWebSession: false), .nothing)
        }

        t.suite("Sign-in window: navigation policy") {
            for text in [
                "https://accounts.google.com/v3/signin/identifier",
                "https://gemini.google.com/u/1/usage",
                "https://login.microsoftonline.com/common/oauth2",
                "HTTPS://accounts.google.com/",
                "about:blank",
                "about:srcdoc",
            ] {
                t.expect(GeminiSignInFlow.allowsMainFrameNavigation(to: url(text)), "allowed: \(text)")
            }
            for text in [
                "data:text/html,<form>password</form>",
                "javascript:alert(1)",
                "http://accounts.google.com/",
                "file:///etc/hosts",
                "blob:https://gemini.google.com/1234",
                "mailto:someone@example.com",
                "itms-apps://apps.apple.com/",
            ] {
                let target = URL(string: text) ?? url("data:,")
                t.expect(!GeminiSignInFlow.allowsMainFrameNavigation(to: target), "cancelled: \(text)")
            }
            t.expect(!GeminiSignInFlow.allowsMainFrameNavigation(to: nil), "no URL: cancelled")

            // window.open / target=_blank from the main frame: any https page loads in place.
            let main = GeminiSignInFlow.NewWindowSource.mainFrame
            t.expect(GeminiSignInFlow.loadsNewWindowRequest(to: url("https://support.google.com/accounts"), from: main))
            t.expect(GeminiSignInFlow.loadsNewWindowRequest(to: url("https://login.microsoftonline.com/common"), from: main), "any https host")
            t.expect(!GeminiSignInFlow.loadsNewWindowRequest(to: url("data:text/html,fake"), from: main), "data:")
            t.expect(!GeminiSignInFlow.loadsNewWindowRequest(to: url("http://example.com/"), from: main), "http:")
            t.expect(!GeminiSignInFlow.loadsNewWindowRequest(to: url("javascript:alert(1)"), from: main), "javascript:")
            t.expect(!GeminiSignInFlow.loadsNewWindowRequest(to: url("about:blank"), from: main), "about:blank has nothing to load")
            t.expect(!GeminiSignInFlow.loadsNewWindowRequest(to: nil, from: main), "no URL")
        }

        t.suite("Sign-in window: new windows from subframes") {
            // Google's account menu (an ogs.google.com frame) may open Google pages ("Add another
            // account", "Manage your Google Account").
            let accountMenu = GeminiSignInFlow.NewWindowSource.subframe(scheme: "https", host: "ogs.google.com")
            for text in [
                "https://accounts.google.com/AddSession?continue=https%3A%2F%2Fgemini.google.com%2F",
                "https://myaccount.google.com/",
                "https://support.google.com/accounts",
                "https://google.com/",
                "https://www.google.com/search?q=x",
                "HTTPS://ACCOUNTS.Google.COM/SignOutOptions",
            ] {
                t.expect(GeminiSignInFlow.loadsNewWindowRequest(to: url(text), from: accountMenu), "Google page: \(text)")
            }
            t.expect(GeminiSignInFlow.loadsNewWindowRequest(
                to: url("https://accounts.google.com/"),
                from: .subframe(scheme: "HTTPS", host: "Accounts.Google.com")
            ), "origin compared case-insensitively")
            // Every other host or scheme from a Google frame is refused.
            for text in [
                "https://example.com/",
                "https://evilgoogle.com/",
                "https://google.com.evil.example/",
                "https://accounts.google.com.evil.example/",
                "https://google.com@evil.example/",
                "https://googleusercontent.com/",
                "https://www.google.co.uk/",
                "https://accounts.google.com./",
                "https://xn--ggle-0nda.com/",
                "https://127.0.0.1/",
                "https://[::1]/",
                "http://accounts.google.com/",
                "data:text/html,fake",
                "javascript:alert(1)",
                "about:blank",
                "file:///etc/hosts",
            ] {
                let target = URL(string: text) ?? url("data:,")
                t.expect(!GeminiSignInFlow.loadsNewWindowRequest(to: target, from: accountMenu), "refused: \(text)")
            }
            t.expect(!GeminiSignInFlow.loadsNewWindowRequest(to: nil, from: accountMenu), "no URL")
            // A frame that is not Google's own (an embed, a generated preview, a sandboxed frame,
            // an unknown source) cannot open even a Google page.
            for source in [
                GeminiSignInFlow.NewWindowSource.subframe(scheme: "https", host: "example.com"),
                .subframe(scheme: "https", host: "gemini.usercontent.goog"),
                .subframe(scheme: "https", host: "evilgoogle.com"),
                .subframe(scheme: "https", host: "google.com.evil.example"),
                .subframe(scheme: "http", host: "ogs.google.com"),
                .subframe(scheme: "", host: ""),
                .subframe(scheme: nil, host: nil),
                .subframe(scheme: "https", host: nil),
            ] {
                t.expect(!GeminiSignInFlow.loadsNewWindowRequest(to: url("https://accounts.google.com/"), from: source), "source refused: \(source)")
            }
        }
    }
}

// MARK: - Fetch chain (stubbed HTTP)

private extension GeminiChecks {
    static func isQuery(_ request: URLRequest, _ query: GeminiQuery) -> Bool {
        guard let url = request.url,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return false }
        return items.first(where: { $0.name == "query_signature" })?.value == query.signature
    }

    static func isUsagePage(_ request: URLRequest) -> Bool {
        request.url?.path.hasSuffix("/usage") == true
    }

    static func fetch(
        _ credentials: GeminiCredentials = defaultCredentials,
        htmlOnly: Bool = false,
        _ handler: @escaping @Sendable (URLRequest) -> GeminiStubResponse
    ) -> (result: Result<GeminiAppUsage, Error>, requests: [URLRequest]) {
        GeminiStubURLProtocol.reset(handler)
        let session = GeminiStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let client = GeminiWebClient(session: session)
        let result = GeminiAsync.run {
            if htmlOnly {
                return try await client.fetchUsageFromHTML(credentials: credentials)
            }
            return try await client.fetchUsage(credentials: credentials)
        }
        return (result, GeminiStubURLProtocol.recordedRequests)
    }

    static func error(of result: Result<GeminiAppUsage, Error>) -> UsageError? {
        if case .failure(let error) = result { return error as? UsageError }
        return nil
    }

    static func usage(of result: Result<GeminiAppUsage, Error>) -> GeminiAppUsage? {
        try? result.get()
    }

    /// Errors must never carry cookie values.
    static func expectNoSecrets(_ t: CheckRunner, _ result: Result<GeminiAppUsage, Error>, file: String = #fileID, line: Int = #line) {
        guard case .failure(let error) = result else { return }
        let texts = [String(describing: error), (error as? UsageError)?.errorDescription ?? "", error.localizedDescription]
        t.expect(!texts.contains { $0.contains("fake-") }, "error text must not contain cookie values", file: file, line: line)
    }

    static func fetchChain(_ t: CheckRunner) {
        t.suite("Gemini fetch chain: fallbacks") {
            // Current signature retired (404 HTML) -> legacy succeeds.
            var run = fetch { request in
                if isQuery(request, .current) { return .html(GeminiFixtures.notFoundHTML, status: 404) }
                if isQuery(request, .legacy) { return .json(GeminiFixtures.legacyQuerySignedIn) }
                return .html("unexpected", status: 500)
            }
            t.expectEqual(usage(of: run.result)?.path, .graphQLLegacy)
            t.expectEqual(usage(of: run.result)?.weekly?.remainingCredits, 47965)
            t.expectEqual(run.requests.count, 2)
            t.expect(run.requests.first.map { isQuery($0, .current) } == true, "current query tried first")
            t.expect(run.requests.last.map { isQuery($0, .legacy) } == true, "legacy query second")

            // Schema drift (JSON without viewer) also moves on.
            run = fetch { request in
                if isQuery(request, .current) { return .json(#"[{"data":{},"path":[]}]"#) }
                if isQuery(request, .legacy) { return .json(GeminiFixtures.legacyQuerySignedIn) }
                return .html("unexpected", status: 500)
            }
            t.expectEqual(usage(of: run.result)?.path, .graphQLLegacy, "drift -> next query")
            t.expectEqual(run.requests.count, 2)

            // Both signatures retired -> server-rendered /usage page.
            run = fetch { request in
                if isUsagePage(request) { return .html(GeminiFixtures.usagePageHTML) }
                return .html(GeminiFixtures.notFoundHTML, status: 404)
            }
            t.expectEqual(usage(of: run.result)?.path, .html)
            t.expectEqual(usage(of: run.result)?.accountEmail, "someone@example.com")
            t.expectEqual(usage(of: run.result)?.fiveHour?.remainingCredits, 2400)
            t.expectEqual(run.requests.count, 3)
            if run.requests.count == 3 {
                let page = run.requests[2]
                t.expectEqual(page.url, GeminiWebClient.usageURL(accountIndex: 0))
                t.expect(page.value(forHTTPHeaderField: "Accept")?.hasPrefix("text/html") == true, "HTML Accept header")
                t.expect(page.value(forHTTPHeaderField: "Cookie") == fakeCookie, "cookie sent to /usage")
            }

            // Both retired and the page is signed out.
            run = fetch { request in
                if isUsagePage(request) { return .html(GeminiFixtures.signedOutUsagePageHTML) }
                return .html(GeminiFixtures.notFoundHTML, status: 404)
            }
            t.expectEqual(error(of: run.result), .signedOut(signedOutMessage))
            t.expectEqual(run.requests.count, 3)
        }

        t.suite("Gemini fetch chain: terminal outcomes") {
            // Signed out on the current query: no further attempts.
            var run = fetch { _ in .json(GeminiFixtures.legacyQueryAnonymous) }
            t.expectEqual(error(of: run.result), .signedOut(signedOutMessage))
            t.expectEqual(run.requests.count, 1, "signed out -> exactly one request")
            expectNoSecrets(t, run.result)

            run = fetch { _ in .json("{}", status: 429) }
            t.expectEqual(error(of: run.result), .rateLimited)
            t.expectEqual(run.requests.count, 1)

            for status in [401, 403] {
                run = fetch { _ in .html("<html>Forbidden</html>", status: status) }
                t.expectEqual(error(of: run.result), .signedOut(signedOutMessage), "HTTP \(status)")
                t.expectEqual(run.requests.count, 1)
            }

            run = fetch { _ in .html("<html>Unavailable</html>", status: 503) }
            t.expectEqual(error(of: run.result), .http(503))
            t.expectEqual(run.requests.count, 1)
            expectNoSecrets(t, run.result)

            run = fetch { _ in .failure(.notConnectedToInternet) }
            if case .network? = error(of: run.result) {
                t.expect(true)
            } else {
                t.expect(false, "URLError -> .network, got \(String(describing: error(of: run.result)))")
            }
            expectNoSecrets(t, run.result)

            // 200 with Google's sign-in page instead of JSON.
            run = fetch { _ in .html(GeminiFixtures.googleSignInPageHTML) }
            t.expectEqual(error(of: run.result), .signedOut(signedOutMessage))
            t.expectEqual(run.requests.count, 1)

            // XSSI-guarded JSON mislabeled as text/html is still parsed as JSON.
            run = fetch { _ in .html(GeminiFixtures.currentQueryWithXSSIPrefix) }
            t.expectEqual(usage(of: run.result)?.plan, .ultra)
            t.expectEqual(run.requests.count, 1)

            // No cookie at all: no request is made.
            run = fetch(GeminiCredentials(cookieHeader: "  \n", userAgent: fakeUserAgent)) { _ in .json(GeminiFixtures.currentQuerySignedIn) }
            t.expectEqual(error(of: run.result), .signedOut(signedOutMessage))
            t.expectEqual(run.requests.count, 0)
        }

        t.suite("Gemini fetch chain: redirects") {
            // Cookies rejected: Google redirects to accounts.google.com. Not followed -> signed out.
            var run = fetch { request in
                if request.url?.host == "accounts.google.com" { return .html(GeminiFixtures.googleSignInPageHTML) }
                return .redirect(to: "https://accounts.google.com/ServiceLogin?continue=https://gemini.google.com/")
            }
            t.expectEqual(error(of: run.result), .signedOut(signedOutMessage))
            t.expectEqual(run.requests.count, 1, "redirect to accounts.google.com not followed")
            t.expect(!run.requests.contains { $0.url?.host == "accounts.google.com" }, "no request (or cookie) sent off-site")

            // Same for the HTML page.
            run = fetch(htmlOnly: true) { request in
                if request.url?.host == "accounts.google.com" { return .html(GeminiFixtures.googleSignInPageHTML) }
                return .redirect(to: "https://accounts.google.com/v3/signin/identifier")
            }
            t.expectEqual(error(of: run.result), .signedOut(signedOutMessage))
            t.expectEqual(run.requests.count, 1)

            // Same-site redirect is followed and keeps the explicit headers.
            run = fetch { request in
                if request.url?.path.hasSuffix("/moved") == true { return .json(GeminiFixtures.currentQuerySignedIn) }
                return .redirect(to: "/u/0/_/BardChatUi/moved")
            }
            t.expectEqual(usage(of: run.result)?.path, .graphQL)
            t.expectEqual(run.requests.count, 2)
            if run.requests.count == 2 {
                t.expect(run.requests[1].value(forHTTPHeaderField: "Cookie") == fakeCookie, "cookie kept on same-site redirect")
                t.expectEqual(run.requests[1].value(forHTTPHeaderField: "User-Agent"), fakeUserAgent)
            }

            // A redirect to another signed-in account index is refused.
            run = fetch(GeminiCredentials(cookieHeader: fakeCookie, userAgent: fakeUserAgent, accountIndex: 1)) { request in
                if request.url?.path.hasPrefix("/u/0/") == true { return .json(GeminiFixtures.currentQuerySignedIn) }
                return .redirect(to: "https://gemini.google.com/u/0/app")
            }
            if case .signedOut? = error(of: run.result) {
                t.expect(true)
            } else {
                t.expect(false, "account switch redirect -> signedOut, got \(String(describing: run.result))")
            }
            t.expectEqual(run.requests.count, 1)

            // The same account named by authuser= instead of /u/<n>/ is followed.
            run = fetch(GeminiCredentials(cookieHeader: fakeCookie, userAgent: fakeUserAgent, accountIndex: 1)) { request in
                if request.url?.path.hasSuffix("/moved") == true { return .json(GeminiFixtures.currentQuerySignedIn) }
                return .redirect(to: "https://gemini.google.com/_/BardChatUi/moved?authuser=1")
            }
            t.expectEqual(usage(of: run.result)?.path, .graphQL, "authuser=1 redirect followed for account 1")
            t.expectEqual(run.requests.count, 2)
        }

        t.suite("Gemini fetch chain: request shape") {
            let creds = GeminiCredentials(cookieHeader: fakeCookie, userAgent: fakeUserAgent, accountIndex: 2)
            let run = fetch(creds) { request in
                isQuery(request, .current) ? .json(GeminiFixtures.currentQuerySignedIn) : .html("unexpected", status: 500)
            }
            t.expectEqual(usage(of: run.result)?.path, .graphQL)
            t.expectEqual(usage(of: run.result)?.plan, .pro)
            t.expectEqual(run.requests.count, 1)
            if let request = run.requests.first {
                t.expectEqual(request.httpMethod, "GET")
                t.expectEqual(request.url?.host, "gemini.google.com")
                t.expect(request.url?.path.hasPrefix("/u/2/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery") == true, "/u/<n>/ prefix")
                t.expectEqual(request.url, GeminiWebClient.graphQLURL(accountIndex: 2, query: .current))
                t.expect(request.value(forHTTPHeaderField: "Cookie") == fakeCookie, "Cookie header forwarded verbatim")
                t.expectEqual(request.value(forHTTPHeaderField: "User-Agent"), fakeUserAgent)
                t.expectEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
                t.expectEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en-US,en;q=0.9")
                t.expectEqual(request.value(forHTTPHeaderField: "Referer"), "https://gemini.google.com/")
            }
        }
    }
}

// MARK: - Default session

private extension GeminiChecks {
    static func sessionConfiguration(_ t: CheckRunner) {
        t.suite("Gemini default session") {
            let client = GeminiWebClient()
            let config = client.sessionConfiguration
            // timeoutIntervalForRequest is an idle timeout (restarts on every byte); the resource
            // timeout caps the whole request so a trickling response cannot block refreshes.
            t.expectEqual(config.timeoutIntervalForRequest, 20, "idle timeout")
            t.expectEqual(config.timeoutIntervalForResource, 60, "whole-request limit")
            t.expectEqual(config.httpShouldSetCookies, false)
            t.expectEqual(config.httpCookieAcceptPolicy, .never)
            t.expectEqual(config.requestCachePolicy, .reloadIgnoringLocalCacheData)

            // A session passed in is used as is.
            let stubSession = GeminiStubURLProtocol.makeSession()
            defer { stubSession.invalidateAndCancel() }
            let custom = GeminiWebClient(session: stubSession).sessionConfiguration
            t.expectEqual(custom.timeoutIntervalForRequest, 10, "caller's session kept")
            t.expect(custom.protocolClasses?.contains { $0 == GeminiStubURLProtocol.self } == true, "caller's protocol classes kept")
        }
    }
}
