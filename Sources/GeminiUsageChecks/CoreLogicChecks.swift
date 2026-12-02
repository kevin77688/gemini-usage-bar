import Foundation
@_spi(Testing) import GeminiUsageCore

// Owned by the "core-logic" agent: checks for Antigravity (parser, lookup, client), Google status
// (parser, client), formatting and pace. Deterministic: no network, no real agy, fixed clocks.
// Opt-in live checks: LIVE_AGY=1 (runs the real `agy -p /usage`), LIVE_STATUS=1 (fetches both feeds).
// The synthetic Mach-O files written by the lookup checks are only inspected, never executed.
enum CoreLogicChecks {
    static func run(_ t: CheckRunner) {
        antigravityParser(t)
        antigravityLookup(t)
        antigravityClient(t)
        statusParser(t)
        statusClient(t)
        formatting(t)
        pace(t)
        live(t)
    }

    // MARK: - Antigravity parser

    static func antigravityParser(_ t: CheckRunner) {
        t.suite("CoreLogic: Antigravity parser") {
            let now = iso("2026-12-02T09:00:00Z")

            // Real capture: two groups, nothing used, Claude group not started.
            let fresh = try AntigravityParser.parse(data(AntigravityFixtures.usageFresh), now: now)
            t.expectEqual(fresh.groups.map(\.name), ["Gemini Models", "Claude and GPT models"])
            t.expectEqual(fresh.fetchedAt, now)
            t.expectEqual(fresh.windows.count, 4)
            t.expect(fresh.windows.allSatisfy { $0.usedFraction == 0 }, "fresh: every window 0% used")
            t.expect(fresh.note?.hasPrefix("Within each group, models share a weekly limit and a 5-hour limit.") == true, "note = data.description")
            let gemini = fresh.groups[0]
            t.expectEqual(gemini.models.count, 6)
            t.expectEqual(gemini.models, [
                "Gemini 4 Neon", "Gemini 4 Carbon", "Gemini 4 Hydrogen",
                "Orchestrator (Neon)", "Orchestrator (Carbon)", "Orchestrator (Argon)",
            ])
            t.expectEqual(gemini.shortName, "Gemini")
            t.expectEqual(gemini.fiveHour?.id, "antigravity.gemini-5h")
            t.expectEqual(gemini.fiveHour?.title, "5-hour")
            t.expectEqual(gemini.fiveHour?.kind, .fiveHour)
            t.expectEqual(gemini.fiveHour?.duration, 5 * 3600)
            t.expectEqual(gemini.fiveHour?.resetsAt, iso("2026-12-02T13:18:31Z"))
            t.expectEqual(gemini.weekly?.id, "antigravity.gemini-weekly")
            t.expectEqual(gemini.weekly?.title, "Weekly")
            t.expectEqual(gemini.weekly?.kind, .weekly)
            t.expectEqual(gemini.weekly?.resetsAt, iso("2026-12-09T08:18:31Z"))
            let claude = fresh.groups[1]
            t.expectEqual(claude.models, ["Claude Opus 5.5", "Claude Sonnet 5.5"])
            t.expectEqual(claude.shortName, "Claude + GPT")
            t.expectEqual(claude.fiveHour?.id, "antigravity.3p-5h")
            t.expectEqual(claude.weekly?.id, "antigravity.3p-weekly")
            t.expect(claude.fiveHour?.resetsAt == nil && claude.weekly?.resetsAt == nil, "1970 reset_time = not started")

            // Partially used, camelCase keys on one bucket.
            let partial = try AntigravityParser.parse(data(AntigravityFixtures.usagePartial), now: now)
            t.expectEqual(partial.groups.count, 1)
            t.expectClose(partial.groups.first?.weekly?.usedFraction, 0.09)
            t.expectClose(partial.groups.first?.fiveHour?.usedFraction, 0.735)
            t.expectEqual(partial.groups.first?.weekly?.usedPercent, 9)
            t.expectEqual(partial.groups.first?.weekly?.resetsAt, iso("2026-12-09T08:18:31Z"), "camelCase resetTime")
            t.expectEqual(partial.groups.first?.models, ["Gemini 4 Neon"])
            t.expectEqual(partial.note, nil)

            // Only the tab-separated text (percentages there are REMAINING).
            let text = try AntigravityParser.parse(data(AntigravityFixtures.usageTextOnly), now: now)
            t.expectEqual(text.groups.map(\.name), ["Gemini Models"])
            t.expectClose(text.groups.first?.weekly?.usedFraction, 0.27)
            t.expectClose(text.groups.first?.fiveHour?.usedFraction, 0.60)
            t.expectEqual(text.groups.first?.weekly?.id, "antigravity.gemini-models-weekly")
            t.expectEqual(text.groups.first?.fiveHour?.id, "antigravity.gemini-models-5h")
            t.expectEqual(text.groups.first?.fiveHour?.title, "5-hour")
            t.expectEqual(text.groups.first?.fiveHour?.resetsAt, iso("2026-12-02T13:18:31Z"))
            t.expectEqual(text.groups.first?.models, [])

            // CLI failure.
            t.expectThrows("usageError fixture -> signedOut", { _ = try AntigravityParser.parse(data(AntigravityFixtures.usageError), now: now) }, where: isSignedOut)
            t.expectThrows("UNAUTHENTICATED status", { _ = try AntigravityParser.parse(data(#"{"status":"UNAUTHENTICATED"}"#), now: now) }, where: isSignedOut)
            t.expectThrows("ERROR status", {
                _ = try AntigravityParser.parse(data(#"{"status":"ERROR","response":"Quota service unavailable (code 14)\nretry later"}"#), now: now)
            }, where: { toolFailedMessage($0) == "Quota service unavailable (code 14)" })
            let longLine = String(repeating: "quota error ", count: 30) // 360 characters
            t.expectThrows("first line trimmed to 200 chars", {
                _ = try AntigravityParser.parse(data(#"{"status":"FAILED","response":"\#(longLine)"}"#), now: now)
            }, where: { toolFailedMessage($0)?.count == 200 && toolFailedMessage($0)?.hasSuffix("…") == true })
            t.expectThrows("token-like text redacted", {
                _ = try AntigravityParser.parse(data(#"{"status":"ERROR","response":"refresh failed for ya29.a0AfH6SMBexampletoken"}"#), now: now)
            }, where: { toolFailedMessage($0) == "refresh failed for [redacted]" })
            t.expectThrows("SUCCESS without data", { _ = try AntigravityParser.parse(data(#"{"status":"SUCCESS","response":""}"#), now: now) },
                           where: { toolFailedMessage($0) == "agy returned no usage data" })
            t.expectThrows("empty output", { _ = try AntigravityParser.parse(Data(), now: now) },
                           where: { toolFailedMessage($0) == "agy returned no usage data" })
            t.expectThrows("non-JSON output", {
                _ = try AntigravityParser.parse(data("panic: runtime error: invalid memory address\ngoroutine 1 [running]"), now: now)
            }, where: { toolFailedMessage($0) == "panic: runtime error: invalid memory address" })

            // Tolerance: log lines around the JSON, pretty-printed JSON, raw tab-separated stdout.
            let logged = try AntigravityParser.parse(data("Checking for updates…\n" + AntigravityFixtures.usageFresh + "\nbye\n"), now: now)
            t.expectEqual(logged.groups.count, 2, "JSON line among log lines")
            let pretty = try AntigravityParser.parse(data("""
            note: using cached credentials
            {
              "status": "SUCCESS",
              "command": {"data": {"groups": [{"name": "Gemini Models",
                "buckets": [{"id": "gemini-5h", "window": "5h", "remaining_fraction": 0.5, "reset_time": "2026-12-02T13:18:31Z"}]}]}}
            }
            """), now: now)
            t.expectClose(pretty.groups.first?.fiveHour?.usedFraction, 0.5)
            let tsv = try AntigravityParser.parse(data("Gemini Models\tFive Hour Limit Remaining\t40%\t2026-12-02T13:18:31Z\n"), now: now)
            t.expectClose(tsv.groups.first?.fiveHour?.usedFraction, 0.6, "plain tab-separated stdout")

            // String fractions, percent strings, windows inferred from id/name, synthesized ids,
            // fractional seconds, the 1970-01-02 cutoff.
            let lenient = try AntigravityParser.parse(data(#"""
            {"status":"SUCCESS","command":{"data":{"groups":[
              {"name":"Gemini Models","description":"Models within this group: Orchestrator (Neon, Carbon), Gemini 4 Neon.","buckets":[
                {"id":"gemini-5h","remaining_fraction":"0.25","reset_time":"2026-12-02T13:18:31.123456Z"},
                {"id":"gemini-weekly","remaining_fraction":"40%","reset_time":"1970-01-02T00:00:00Z"},
                {"id":"gemini-daily","window":"daily","remaining_fraction":0.1}]},
              {"name":"Experimental Models","buckets":[
                {"name":"Weekly Limit Remaining","remainingFraction":0,"resetTime":"1970-01-02T00:00:01Z"}]}]}}}
            """#), now: now)
            t.expectEqual(lenient.groups.count, 2)
            let first = lenient.groups.first
            t.expectEqual(first?.models, ["Orchestrator (Neon, Carbon)", "Gemini 4 Neon"], "commas inside parentheses kept")
            t.expectClose(first?.fiveHour?.usedFraction, 0.75, "window from id suffix, string fraction")
            t.expectClose(first?.fiveHour?.resetsAt?.timeIntervalSince(iso("2026-12-02T13:18:31Z")), 0.123, tolerance: 0.001, "6 fractional digits")
            t.expectClose(first?.weekly?.usedFraction, 0.6, "percent string")
            t.expectEqual(first?.weekly?.resetsAt, nil, "reset at 1970-01-02 = not started")
            let experimental = lenient.groups.last
            t.expectEqual(experimental?.weekly?.id, "antigravity.experimental-models-weekly", "synthesized id")
            t.expectEqual(experimental?.weekly?.usedFraction, 1)
            t.expectEqual(experimental?.weekly?.resetsAt, iso("1970-01-02T00:00:01Z"), "after the cutoff is a real date")
            t.expectEqual(experimental?.fiveHour, nil)
            t.expectEqual(experimental?.models, [], "no description, no models")
        }
    }

    // MARK: - agy lookup

    static func antigravityLookup(_ t: CheckRunner) {
        t.suite("CoreLogic: agy lookup") {
            let root = try makeTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let home = root.appendingPathComponent("home", isDirectory: true)
            let apps = root.appendingPathComponent("Applications", isDirectory: true)
            let homeApps = home.appendingPathComponent("Applications", isDirectory: true)
            let systemBin = root.appendingPathComponent("usr/local/bin", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let script = "#!/bin/sh\nexit 0\n"

            func locate(_ custom: String? = nil, _ environment: [String: String] = [:]) -> String? {
                let context = AntigravityClient.SearchContext(
                    environment: environment,
                    homeDirectory: home,
                    systemBinDirectories: [systemBin],
                    applicationDirectories: [apps, homeApps]
                )
                return AntigravityClient.locateBinary(customPath: custom, in: context).map(realPath)
            }

            t.expectEqual(locate(), nil, "nothing installed")

            let tooDeep = apps.appendingPathComponent("Antigravity.app/Contents/Resources/a/b/c/agy")
            try writeFile(tooDeep, script)
            t.expectEqual(locate(), nil, "bundled agy 5 levels below Contents is ignored")

            let homeBundled = homeApps.appendingPathComponent("Gemini.app/Contents/Library/Helpers/bin/agy")
            try writeFile(homeBundled, script)
            t.expectEqual(locate(), realPath(homeBundled), "bundled agy 4 levels below Contents (~/Applications)")

            let appBundled = apps.appendingPathComponent("Antigravity.app/Contents/Resources/app/bin/agy")
            try writeFile(appBundled, script)
            t.expectEqual(locate(), realPath(appBundled), "/Applications before ~/Applications")

            let systemAgy = systemBin.appendingPathComponent("agy")
            try writeFile(systemAgy, script, executable: false)
            t.expectEqual(locate(), realPath(appBundled), "non-executable agy is skipped")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: systemAgy.path)
            t.expectEqual(locate(), realPath(systemAgy), "system bin dirs before app bundles")

            let localAgy = home.appendingPathComponent(".local/bin/agy")
            try writeFile(localAgy, script)
            t.expectEqual(locate(), realPath(localAgy), "~/.local/bin before system bin dirs")

            let geminiAgy = home.appendingPathComponent(".gemini/bin/agy")
            try writeFile(geminiAgy, script)
            t.expectEqual(locate(), realPath(geminiAgy), "~/.gemini/bin/agy first among defaults")

            let envAgy = root.appendingPathComponent("env/agy-from-env")
            try writeFile(envAgy, script)
            t.expectEqual(locate(nil, ["ANTIGRAVITY_CLI_PATH": envAgy.path]), realPath(envAgy), "$ANTIGRAVITY_CLI_PATH before defaults")

            let customAgy = home.appendingPathComponent("tools/my-agy")
            try writeFile(customAgy, script)
            t.expectEqual(locate(customAgy.path, ["ANTIGRAVITY_CLI_PATH": envAgy.path]), realPath(customAgy), "custom path first")
            t.expectEqual(locate("~/tools/my-agy"), realPath(customAgy), "~ expands to the home directory")
            t.expectEqual(locate("  \(customAgy.path)\n"), realPath(customAgy), "custom path is trimmed")
            t.expectEqual(locate(root.appendingPathComponent("missing/agy").path), realPath(geminiAgy), "missing custom path falls back")
            t.expectEqual(locate(""), realPath(geminiAgy), "empty custom path = auto-detect")
            t.expectEqual(locate(apps.appendingPathComponent("Antigravity.app").path), realPath(appBundled), "custom .app bundle is searched")
            t.expectEqual(locate(home.appendingPathComponent(".gemini").path), realPath(geminiAgy), "custom directory containing bin/agy")

            let pathDir = root.appendingPathComponent("path-bin", isDirectory: true)
            let pathAgy = pathDir.appendingPathComponent("agy")
            try writeFile(pathAgy, script)
            let pathOnly = AntigravityClient.SearchContext(
                environment: ["PATH": "relative/bin:\(pathDir.path)"],
                homeDirectory: root.appendingPathComponent("empty-home"),
                systemBinDirectories: [],
                applicationDirectories: []
            )
            t.expectEqual(AntigravityClient.locateBinary(customPath: nil, in: pathOnly).map(realPath), realPath(pathAgy), "$PATH searched last")
            let nothingInstalled = AntigravityClient.SearchContext(
                environment: [:],
                homeDirectory: root.appendingPathComponent("empty-home"),
                systemBinDirectories: [],
                applicationDirectories: []
            )
            t.expectEqual(try AntigravityClient.resolveBinary(customPath: nil, in: pathOnly).path, pathAgy.path, "resolveBinary = locateBinary when found")
            t.expectThrows("resolveBinary: nothing installed", {
                _ = try AntigravityClient.resolveBinary(customPath: nil, in: nothingInstalled)
            }, where: { ($0 as? UsageError) == .toolMissing(AntigravityClient.missingBinaryMessage) })

            // CPU architecture: synthetic Mach-O headers, read but never executed.
            let arch = root.appendingPathComponent("arch", isDirectory: true)
            func machO(_ relative: String, _ cpuTypes: [Int32], universal: Bool = false, bigEndian: Bool = false) throws -> URL {
                let url = arch.appendingPathComponent(relative)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try machOHeader(cpuTypes, universal: universal, bigEndian: bigEndian).write(to: url)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                return url
            }
            let intelThin = try machO("intel-thin/agy", [CPU_TYPE_X86_64])
            let intelFat = try machO("intel-fat/agy", [CPU_TYPE_X86_64, CPU_TYPE_X86], universal: true)
            let universalAgy = try machO("universal/agy", [CPU_TYPE_X86_64, CPU_TYPE_ARM64], universal: true)
            let armThin = try machO("arm-thin/agy", [CPU_TYPE_ARM64])
            let powerPC = try machO("ppc/agy", [CPU_TYPE_POWERPC], bigEndian: true)
            t.expectEqual(AntigravityClient.machOCPUTypes(atPath: intelThin.path), [CPU_TYPE_X86_64], "thin x86_64")
            t.expectEqual(AntigravityClient.machOCPUTypes(atPath: intelFat.path), [CPU_TYPE_X86_64, CPU_TYPE_X86], "universal without arm64")
            t.expectEqual(AntigravityClient.machOCPUTypes(atPath: universalAgy.path), [CPU_TYPE_X86_64, CPU_TYPE_ARM64], "universal with arm64")
            t.expectEqual(AntigravityClient.machOCPUTypes(atPath: armThin.path), [CPU_TYPE_ARM64], "thin arm64")
            t.expectEqual(AntigravityClient.machOCPUTypes(atPath: powerPC.path), [CPU_TYPE_POWERPC], "big-endian thin Mach-O")
            t.expectEqual(AntigravityClient.machOCPUTypes(atPath: geminiAgy.path), nil, "#! script is not Mach-O")
            t.expectEqual(AntigravityClient.machOCPUTypes(atPath: arch.path), nil, "directory")
            t.expectEqual(AntigravityClient.machOCPUTypes(atPath: arch.appendingPathComponent("missing").path), nil, "missing file")

            #if arch(arm64)
            t.expectEqual(locate(intelThin.path), realPath(geminiAgy), "Intel-only custom agy skipped, lookup continues")
            t.expectEqual(locate(intelFat.path), realPath(geminiAgy), "universal agy without an arm64 slice skipped")
            t.expectEqual(locate(powerPC.path), realPath(geminiAgy), "other non-arm64 agy skipped")
            t.expectEqual(locate(universalAgy.path), realPath(universalAgy), "universal agy with an arm64 slice")
            t.expectEqual(locate(armThin.path), realPath(armThin), "arm64 agy")
            t.expectEqual(locate(arch.appendingPathComponent("arm-thin").path), realPath(armThin), "custom directory holding an arm64 agy")

            // Only Intel-only builds around: none is picked, and the error says why.
            var intelOnly = nothingInstalled
            intelOnly.environment = ["PATH": intelFat.deletingLastPathComponent().path]
            func intelMessage(_ url: URL) -> UsageError {
                .toolMissing("agy at \(url.path) is an Intel-only build, which would need Rosetta. Install the Apple silicon version of Antigravity.")
            }
            t.expectEqual(AntigravityClient.locateBinary(customPath: intelThin.path, in: intelOnly), nil, "Intel-only builds are never picked")
            t.expectThrows("only Intel-only builds", {
                _ = try AntigravityClient.resolveBinary(customPath: intelThin.path, in: intelOnly)
            }, where: { ($0 as? UsageError) == intelMessage(intelThin) })
            t.expectThrows("only an Intel-only build in $PATH", {
                _ = try AntigravityClient.resolveBinary(customPath: nil, in: intelOnly)
            }, where: { ($0 as? UsageError) == intelMessage(intelFat) })
            t.expectThrows("only a PowerPC build: the generic message", {
                _ = try AntigravityClient.resolveBinary(customPath: powerPC.path, in: nothingInstalled)
            }, where: { ($0 as? UsageError) == .toolMissing(AntigravityClient.missingBinaryMessage) })

            // App bundle: an Intel-only helper doesn't hide a native one deeper inside.
            let archApps = root.appendingPathComponent("arch-apps", isDirectory: true)
            let bundleIntel = archApps.appendingPathComponent("Antigravity.app/Contents/MacOS/agy")
            let bundleNative = archApps.appendingPathComponent("Antigravity.app/Contents/Resources/tools/agy")
            for (url, source) in [(bundleIntel, intelThin), (bundleNative, armThin)] {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: source, to: url)
            }
            var bundled = nothingInstalled
            bundled.applicationDirectories = [archApps]
            t.expectEqual(AntigravityClient.locateBinary(customPath: nil, in: bundled).map(realPath), realPath(bundleNative),
                          "bundle search continues past an Intel-only agy")
            #endif
        }
    }

    // MARK: - Antigravity client (fake agy scripts)

    static func antigravityClient(_ t: CheckRunner) {
        t.suite("CoreLogic: Antigravity client (fake agy)") {
            let root = try makeTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = root.appendingPathComponent("usage.json")
            try (AntigravityFixtures.usageFresh + "\n").write(to: fixture, atomically: true, encoding: .utf8)
            let errorFixture = root.appendingPathComponent("usage-error.json")
            try (AntigravityFixtures.usageError + "\n").write(to: errorFixture, atomically: true, encoding: .utf8)
            let workdir = root.appendingPathComponent("support/GeminiUsageBar/agy-workdir", isDirectory: true)
            let expectedWorkdir = realPath(root) + "/support/GeminiUsageBar/agy-workdir"
            let noLookup = AntigravityClient.SearchContext(
                environment: [:],
                homeDirectory: root.appendingPathComponent("home"),
                systemBinDirectories: [],
                applicationDirectories: []
            )

            func fakeAgy(_ name: String, _ body: String) throws -> AntigravityClient {
                let url = root.appendingPathComponent(name)
                try writeFile(url, "#!/bin/sh\n\(body)\n")
                return AntigravityClient(customPath: url.path, searchContext: noLookup, workingDirectory: workdir)
            }
            // Runs that should finish by themselves get a timeout far above their usual few
            // milliseconds: on a busy machine launching a fresh script alone can take seconds.
            func fetch(_ client: AntigravityClient, timeout: TimeInterval = 30) -> (result: Result<AntigravityUsage, Error>, seconds: TimeInterval) {
                let start = Date()
                let result = blocking { try await client.fetchUsage(timeout: timeout) }
                return (result, Date().timeIntervalSince(start))
            }
            func expectFailure(_ result: Result<AntigravityUsage, Error>, _ message: String, line: Int = #line, _ predicate: (Error) -> Bool) {
                switch result {
                case .success: t.expect(false, "\(message): expected an error", line: line)
                case .failure(let error): t.expect(predicate(error), "\(message): unexpected error \(error)", line: line)
                }
            }

            // A descriptor this process leaves inheritable (no FD_CLOEXEC); agy must not get it.
            let marker = open("/dev/null", O_RDONLY)
            let inheritable = marker >= 0 ? fcntl(marker, F_DUPFD, 40) : -1
            if marker >= 0 { close(marker) }
            defer { if inheritable >= 0 { close(inheritable) } }
            t.expect(inheritable >= 40, "inheritable marker descriptor opened")

            // Arguments, environment, working directory (created), stdin = /dev/null, no stray descriptors.
            let ok = try fakeAgy("agy-ok", """
            if [ "$*" != "-p /usage --output-format json --print-timeout 25s" ]; then echo "unexpected arguments: $*" >&2; exit 2; fi
            if [ "$AGY_CLI_DISABLE_AUTO_UPDATE" != "true" ]; then echo "auto-update not disabled" >&2; exit 3; fi
            if [ "$(/bin/pwd -P)" != "\(expectedWorkdir)" ]; then echo "unexpected working directory" >&2; exit 4; fi
            if IFS= read -r line; then echo "stdin is not empty" >&2; exit 5; fi
            if [ -e /dev/fd/\(inheritable) ]; then echo "descriptor \(inheritable) leaked into agy" >&2; exit 6; fi
            echo "agy: checking quota" >&2
            /bin/cat "\(fixture.path)"
            """)
            switch fetch(ok).result {
            case .success(let usage):
                t.expectEqual(usage.groups.map(\.name), ["Gemini Models", "Claude and GPT models"])
                t.expectEqual(usage.groups.first?.fiveHour?.resetsAt, iso("2026-12-02T13:18:31Z"))
            case .failure(let error):
                t.expect(false, "fake agy failed: \(error)")
            }
            t.expect(FileManager.default.fileExists(atPath: workdir.path), "working directory created")
            t.expectEqual(AntigravityClient.locateBinary(customPath: root.appendingPathComponent("agy-ok").path, in: noLookup).map(realPath),
                          realPath(root.appendingPathComponent("agy-ok")))
            // Every later run must give back its pipes (checked at the end of this suite). The pipes
            // of the run above close right after it returns.
            usleep(200_000)
            let descriptorBaseline = openDescriptorCount()

            // agy is its own responsible process for macOS privacy (TCC) checks, so it can't use
            // GeminiUsageBar's permissions such as Full Disk Access. Observable only through the
            // private responsibility API; skipped where it is missing.
            if let responsiblePID = responsiblePIDFunction() {
                let pidFile = root.appendingPathComponent("responsible.pid")
                let release = root.appendingPathComponent("responsible.release")
                let held = try fakeAgy("agy-responsible", """
                echo $$ > "\(pidFile.path).tmp" && /bin/mv "\(pidFile.path).tmp" "\(pidFile.path)"
                i=0
                while [ ! -f "\(release.path)" ] && [ $i -lt 200 ]; do /bin/sleep 0.05; i=$((i+1)); done
                /bin/cat "\(fixture.path)"
                """)
                let observed = blocking { () async throws -> (child: pid_t, responsible: pid_t, group: pid_t) in
                    let task = Task { try await held.fetchUsage(timeout: 30) }
                    var child: pid_t = 0
                    // Generous: on a busy machine launching a fresh script can take seconds.
                    let deadline = Date().addingTimeInterval(20)
                    while child == 0, Date() < deadline {
                        if let pid = readPID(pidFile) { child = pid } else { try await Task.sleep(nanoseconds: 20_000_000) }
                    }
                    let responsible = child > 0 ? responsiblePID(child) : -1
                    let group = child > 0 ? getpgid(child) : -1
                    FileManager.default.createFile(atPath: release.path, contents: Data())
                    _ = try await task.value
                    return (child, responsible, group)
                }
                switch observed {
                case .success(let ids):
                    t.expect(ids.child > 0, "fake agy recorded its pid")
                    t.expectEqual(ids.responsible, ids.child, "agy is its own responsible process")
                    t.expectEqual(ids.group, ids.child, "agy leads its own process group")
                case .failure(let error):
                    t.expect(false, "responsibility run failed: \(error)")
                }
            } else {
                print("  (skipped the responsibility check: responsibility_get_pid_responsible_for_pid is unavailable)")
            }

            // ~700 KB on both pipes before the JSON: needs concurrent draining.
            let chatty = try fakeAgy("agy-chatty", """
            i=0
            while [ $i -lt 4000 ]; do
              echo "stderr line $i ..........................................................................." >&2
              echo "stdout line $i ..........................................................................."
              i=$((i+1))
            done
            /bin/cat "\(fixture.path)"
            """)
            let chattyRun = fetch(chatty)
            switch chattyRun.result {
            case .success(let usage): t.expectEqual(usage.groups.count, 2, "JSON after 360 KB of stdout noise")
            case .failure(let error): t.expect(false, "chatty agy failed: \(error)")
            }
            // A child blocked on a full pipe would only end at the 30 s timeout.
            t.expect(chattyRun.seconds < 25, "chatty agy finished in \(chattyRun.seconds)s")

            // 9 MB on stderr, past the 8 MB capture limit: the rest is drained and dropped, never
            // blocking agy, and stdout is still read.
            let flood = fetch(try fakeAgy("agy-flood", """
            /usr/bin/head -c 9437184 /dev/zero >&2
            /bin/cat "\(fixture.path)"
            """))
            switch flood.result {
            case .success(let usage): t.expectEqual(usage.groups.count, 2, "JSON after 9 MB of stderr")
            case .failure(let error): t.expect(false, "flooding agy failed: \(error)")
            }
            t.expect(flood.seconds < 25, "flooding agy finished in \(flood.seconds)s")

            // Each stream keeps exactly its first `capturedOutputLimit` bytes, also when a read
            // crosses the limit: 999-byte writes make reads end off the 64 KiB grid. A 251-byte
            // cycle would show a dropped, repeated or misplaced chunk.
            let limit = AntigravityClient.capturedOutputLimit
            let cycle = Data((0..<251).map { UInt8($0) })
            var pattern = Data(capacity: limit + 100_003 + cycle.count)
            while pattern.count < limit + 100_003 { pattern.append(cycle) }
            pattern = pattern.prefix(limit + 100_003)
            let patternFile = root.appendingPathComponent("flood.bin")
            try pattern.write(to: patternFile)
            let capped = root.appendingPathComponent("agy-capped")
            try writeFile(capped, """
            #!/bin/sh
            exec 3>&2
            /bin/dd if="\(patternFile.path)" bs=999 2>/dev/null
            /bin/dd if="\(patternFile.path)" bs=999 of=/dev/fd/3 2>/dev/null
            """)
            switch blocking({ try await AntigravityClient.runCapturingOutput(executable: capped, timeout: 30) }) {
            case .success(let output):
                t.expect(!output.timedOut, "capped run finished by itself")
                t.expectEqual(output.stdout.count, limit, "stdout capped exactly at the limit")
                t.expectEqual(output.stderr.count, limit, "stderr capped exactly at the limit")
                t.expect(output.stdout == pattern.prefix(limit), "stdout keeps the first bytes, in order")
                t.expect(output.stderr == pattern.prefix(limit), "stderr keeps the first bytes, in order")
            case .failure(let error):
                t.expect(false, "capped run failed: \(error)")
            }

            // Failures.
            expectFailure(fetch(try fakeAgy("agy-fail", """
            echo "Error: quota backend unavailable (code 14)" >&2
            echo "retrying later" >&2
            exit 7
            """)).result, "non-zero exit") { toolFailedMessage($0) == "Error: quota backend unavailable (code 14)" }
            expectFailure(fetch(try fakeAgy("agy-quiet-fail", "exit 3")).result, "non-zero exit, no output") {
                toolFailedMessage($0) == "agy exited with status 3"
            }
            expectFailure(fetch(try fakeAgy("agy-logged-out", """
            echo "Error: you are not logged in. Run agy to sign in with Google." >&2
            exit 1
            """)).result, "signed out (stderr)", isSignedOut)
            expectFailure(fetch(try fakeAgy("agy-error-json", "/bin/cat \"\(errorFixture.path)\"\nexit 1")).result, "signed out (JSON)", isSignedOut)
            expectFailure(fetch(try fakeAgy("agy-empty", "exit 0")).result, "no output") {
                toolFailedMessage($0) == "agy returned no usage data"
            }
            switch fetch(try fakeAgy("agy-text", #"printf 'Gemini Models\tWeekly Limit Remaining\t73%%\t2026-12-09T08:18:31Z\n'"#)).result {
            case .success(let usage): t.expectClose(usage.groups.first?.weekly?.usedFraction, 0.27, "plain-text agy output")
            case .failure(let error): t.expect(false, "plain-text agy failed: \(error)")
            }

            let notAProgram = root.appendingPathComponent("agy-not-a-program")
            try writeFile(notAProgram, "this is not a program\n")
            expectFailure(fetch(AntigravityClient(customPath: notAProgram.path, searchContext: noLookup, workingDirectory: workdir)).result, "launch failure") {
                toolFailedMessage($0)?.hasPrefix("Couldn't start agy") == true
            }
            expectFailure(fetch(AntigravityClient(customPath: root.appendingPathComponent("nope/agy").path, searchContext: noLookup, workingDirectory: workdir)).result, "missing binary") {
                $0 as? UsageError == .toolMissing(AntigravityClient.missingBinaryMessage)
            }

            // Hard timeout: SIGTERM once it expires. Whether or not the fake reached its first line
            // by then, SIGTERM ends it, so only the timer matters here.
            let slow = fetch(try fakeAgy("agy-slow", "exec /bin/sleep 30"), timeout: 1)
            expectFailure(slow.result, "timeout") { toolFailedMessage($0) == "agy timed out" }
            t.expect(slow.seconds >= 0.9 && slow.seconds < 4, "SIGTERM after the timeout (took \(slow.seconds)s)")

            // The signal checks below need the fake set up (trap set, helper started) before its
            // SIGTERM, which it shows by touching `ready`. A timeout counts from the spawn, and on a
            // busy machine starting a script, or a fork in it, can take seconds (or fail for a while
            // when the machine is out of processes): a timeout could fire first and prove nothing,
            // which made these checks flaky. So the fetch is cancelled once `ready` exists instead.
            // Cancellation sends SIGTERM, then SIGKILL, through the runner's `terminate()` like a
            // timeout does, and the fetch's own timeout is far beyond the wait. Just before that,
            // the kernel's record of how the process in `pidFile` handles SIGTERM is read. A fake
            // that ended before it was set up is started again, within `budget` in all.
            typealias ReadyRun = (result: Result<AntigravityUsage, Error>, pid: pid_t?, term: TermDisposition?, cancelledAt: Date)
            func cancelOnceReady(_ client: AntigravityClient, ready: URL, pidFile: URL, budget: TimeInterval = 120) -> ReadyRun? {
                let deadline = Date().addingTimeInterval(budget)
                while true {
                    for file in [ready, pidFile] { try? FileManager.default.removeItem(at: file) }
                    let attempt = blocking(timeout: budget + 30) { () async -> ReadyRun? in
                        let ended = ResultBox<Void>()
                        let task = Task {
                            defer { ended.result = .success(()) }
                            return try await client.fetchUsage(timeout: budget + 60)
                        }
                        while !FileManager.default.fileExists(atPath: ready.path) {
                            guard ended.result == nil, Date() < deadline else {
                                task.cancel()
                                _ = await task.result
                                return nil
                            }
                            try? await Task.sleep(nanoseconds: 20_000_000)
                        }
                        let pid = readPID(pidFile)
                        let term = pid.flatMap { termDisposition(of: $0) }
                        let cancelledAt = Date()
                        task.cancel()
                        return (result: await task.result, pid: pid, term: term, cancelledAt: cancelledAt)
                    }
                    if case .success(let run?) = attempt { return run }
                    guard Date() < deadline else { return nil }
                    print("  (fake agy ended before it was set up; starting it again)")
                }
            }

            // SIGTERM goes to agy's whole process group, so helpers it started go too. This process
            // ignores SIGTERM meanwhile: agy must start with default handlers anyway. A shell can't
            // trap a signal that was ignored when it started, so a caught SIGTERM proves it.
            let groupPIDFile = root.appendingPathComponent("helper-agy.pid")
            let helperFile = root.appendingPathComponent("helper.pid")
            let groupReady = root.appendingPathComponent("helper.ready")
            let groupAgy = try fakeAgy("agy-helper", """
            trap 'exit 0' TERM
            echo $$ > "\(groupPIDFile.path)"
            /bin/sleep 30 &
            echo $! > "\(helperFile.path)"
            : > "\(groupReady.path)"
            wait
            """)
            let previousTERM = signal(SIGTERM, SIG_IGN)
            let grouped = cancelOnceReady(groupAgy, ready: groupReady, pidFile: groupPIDFile)
            signal(SIGTERM, previousTERM)
            if let grouped {
                expectFailure(grouped.result, "cancelled once set up") { $0 is CancellationError }
                t.expect(grouped.term?.caught == true && grouped.term?.ignored == false,
                         "agy has default signal handlers, not this process's SIG_IGN (SIGTERM \(grouped.term?.description ?? "unknown"))")
                if let helper = readPID(helperFile) {
                    let gone = waitUntilGone(helper, within: 10)
                    t.expect(gone, "helper in agy's process group terminated too")
                    if !gone { kill(helper, SIGKILL) }
                } else {
                    t.expect(false, "helper recorded its pid")
                }
                if let pid = grouped.pid {
                    t.expect(waitUntilGone(pid, within: 10), "agy with a helper ended and was reaped")
                } else {
                    t.expect(false, "agy with a helper recorded its pid")
                }
            } else {
                t.expect(false, "fake agy never got set up (trap set, helper started) within 120 s")
            }

            // SIGKILL ~2 s after SIGTERM when agy ignores SIGTERM. The fake gives up by itself
            // after 30 s, so a missing SIGKILL can't leave it running forever.
            let stubbornFile = root.appendingPathComponent("stubborn.pid")
            let stubbornReady = root.appendingPathComponent("stubborn.ready")
            let stubbornAgy = try fakeAgy("agy-stubborn", """
            trap '' TERM
            echo $$ > "\(stubbornFile.path)"
            : > "\(stubbornReady.path)"
            exec /bin/sleep 30
            """)
            if let stubborn = cancelOnceReady(stubbornAgy, ready: stubbornReady, pidFile: stubbornFile) {
                expectFailure(stubborn.result, "cancelled (SIGTERM ignored)") { $0 is CancellationError }
                t.expect(stubborn.term?.ignored == true, "the fake ignores SIGTERM (SIGTERM \(stubborn.term?.description ?? "unknown"))")
                if let pid = stubborn.pid {
                    let gone = waitUntilGone(pid, within: 15)
                    let seconds = Date().timeIntervalSince(stubborn.cancelledAt)
                    t.expect(gone, "stubborn agy was killed and reaped")
                    t.expect(seconds >= 1.5 && seconds < 6, "SIGKILL ~2 s after SIGTERM (gone \(seconds)s after it)")
                    if !gone { kill(pid, SIGKILL) }
                } else {
                    t.expect(false, "stubborn agy recorded its pid")
                }
            } else {
                t.expect(false, "fake agy never got set up (SIGTERM ignored) within 120 s")
            }

            // Task cancellation stops the process promptly.
            let cancellable = try fakeAgy("agy-cancel", "exec /bin/sleep 30")
            let start = Date()
            let cancelled = blocking { () async throws -> AntigravityUsage in
                let task = Task { try await cancellable.fetchUsage(timeout: 20) }
                try await Task.sleep(nanoseconds: 300_000_000)
                task.cancel()
                return try await task.value
            }
            expectFailure(cancelled, "cancellation") { $0 is CancellationError }
            t.expect(Date().timeIntervalSince(start) < 4, "cancelled promptly")

            let descriptorsAfter = settledDescriptorCount(atMost: descriptorBaseline)
            t.expect(descriptorsAfter <= descriptorBaseline, "no descriptors leaked (\(descriptorsAfter) open, \(descriptorBaseline) before)")
        }
    }

    // MARK: - Google status parser

    static func statusParser(_ t: CheckRunner) {
        t.suite("CoreLogic: Google status parser") {
            let now = iso("2026-12-02T09:00:00Z")
            let catalog = StatusService.catalog
            let defaults = catalog.filter(\.defaultEnabled)
            func service(_ id: String) -> [StatusService] { catalog.filter { $0.id == id } }

            // Workspace: active Gemini incident only (Gmail unrelated, the other one resolved).
            let workspace = try GoogleStatusParser.parseIncidents(data(StatusFixtures.workspace), feed: .workspace, services: catalog, now: now)
            t.expectEqual(workspace.map(\.id), ["Rk7tBGy2Wq3NzXe8LmPa"])
            if let incident = workspace.first {
                t.expectEqual(incident.feed, .workspace)
                t.expectEqual(incident.serviceIDs, ["npdyhgECDJ6tB66MxXyo"])
                t.expectEqual(incident.serviceNames, ["Gemini app"])
                t.expectEqual(incident.severity, .major, "most_recent_update.status wins over status_impact")
                t.expectEqual(incident.summary, "Mitigating elevated error rates with Gemini conversations.", "**Summary:** on the same line")
                t.expectEqual(incident.begin, iso("2026-12-02T06:40:00Z"))
                t.expectEqual(incident.updatedAt, iso("2026-12-02T08:10:44Z"))
                t.expectEqual(incident.url?.absoluteString, "https://www.google.com/appsstatus/dashboard/incidents/Rk7tBGy2Wq3NzXe8LmPa")
            }
            t.expectEqual(try GoogleStatusParser.parseIncidents(data(StatusFixtures.workspace), feed: .workspace, services: catalog.filter { $0.feed == .cloud }, now: now), [], "no Workspace service tracked")
            t.expectEqual(try GoogleStatusParser.parseIncidents(data(StatusFixtures.workspace), feed: .workspace, services: service("sqTm5ZmzCmb66kvyzcNS"), now: now), [], "Gemini Notebook not affected")

            // An `end` still in the future counts as active.
            let during = try GoogleStatusParser.parseIncidents(data(StatusFixtures.workspace), feed: .workspace, services: defaults, now: iso("2026-09-11T15:00:00Z"))
            let ongoing = during.first { $0.id == "fJ4691Pe2g9KsTbP8g5F" }
            t.expect(ongoing != nil, "active until its end time")
            t.expectEqual(ongoing?.summary, "Mitigated intermittent elevated error rates with Gemini 3.1 Pro models on Gemini Web and Gemini App.", "summary on the line after **Summary:**")
            t.expectEqual(ongoing?.severity, .operational, "AVAILABLE -> operational")

            // Cloud: currently_affected_products wins; empty list = recovered; resolved dropped.
            let cloud = try GoogleStatusParser.parseIncidents(data(StatusFixtures.cloud), feed: .cloud, services: catalog, now: now)
            t.expectEqual(cloud.map(\.id), ["Vx3nQ8bTzK5mRw2YpLcD", "Ge5rWq1ZpX8nTc3VmLaJ"], "worst first")
            if let vertex = cloud.first {
                t.expectEqual(vertex.feed, .cloud)
                t.expectEqual(vertex.serviceIDs, ["Z0FZJAMvEB4j3NbCJs6B"], "Gemini Code Assist recovered (not in currently_affected_products)")
                t.expectEqual(vertex.serviceNames, ["Vertex Gemini API"])
                t.expectEqual(vertex.severity, .critical)
                t.expectEqual(vertex.summary, "Vertex AI Gemini API customers are experiencing increased error rates on the global endpoint.")
                t.expectEqual(vertex.updatedAt, iso("2026-12-02T08:41:27Z"))
                t.expectEqual(vertex.url?.absoluteString, "https://status.cloud.google.com/incidents/Vx3nQ8bTzK5mRw2YpLcD")
            }
            if cloud.count == 2 {
                t.expectEqual(cloud[1].serviceNames, ["Gemini Enterprise"], "affected_products when currently_affected_products is absent")
                t.expectEqual(cloud[1].severity, .minor, "no update status -> status_impact before severity")
                t.expectEqual(cloud[1].summary, "Customers using Gemini Enterprise may see delayed responses in the web app.")
            }
            t.expectEqual(try GoogleStatusParser.parseIncidents(data(StatusFixtures.cloud), feed: .cloud, services: defaults, now: now).map(\.id), ["Vx3nQ8bTzK5mRw2YpLcD"])
            t.expectEqual(try GoogleStatusParser.parseIncidents(data(StatusFixtures.cloud), feed: .cloud, services: service("deUeOEPYanfJ9w8cpyBJ"), now: now), [], "recovered product not reported")

            // Tolerance: id from `number`, products as plain ids, newest of `updates` without
            // most_recent_update, "+0000" offsets, missing uri.
            let lenient = try GoogleStatusParser.parseIncidents(data(#"""
            [{"number":"42","begin":"2026-12-02T08:00:00Z","end":null,"severity":"high","affected_products":["npdyhgECDJ6tB66MxXyo"],
              "updates":[{"when":"2026-12-02T08:30:00.250Z","status":"SERVICE_INFORMATION","text":"Older update"},
                         {"when":"2026-12-02T08:45:00+0000","status":"SERVICE_OUTAGE","text":"**Summary**\nGemini is unavailable for some users."}]},
             {"id":"no-products","end":null,"severity":"high"},
             "not an incident"]
            """#), feed: .workspace, services: catalog, now: now)
            t.expectEqual(lenient.count, 1)
            t.expectEqual(lenient.first?.id, "42")
            t.expectEqual(lenient.first?.severity, .critical)
            t.expectEqual(lenient.first?.summary, "Gemini is unavailable for some users.")
            t.expectEqual(lenient.first?.updatedAt, iso("2026-12-02T08:45:00Z"))
            t.expectEqual(lenient.first?.url?.absoluteString, "https://www.google.com/appsstatus/dashboard/incidents/42")

            t.expectThrows("invalid JSON") { _ = try GoogleStatusParser.parseIncidents(data("<html></html>"), feed: .cloud, services: catalog, now: now) }
            t.expectThrows("not a list") { _ = try GoogleStatusParser.parseIncidents(data(#"{"error":1}"#), feed: .cloud, services: catalog, now: now) }

            // Severity mapping.
            let severity = GoogleStatusParser.severity(status:severity:)
            t.expectEqual(severity("AVAILABLE", "high"), .operational)
            t.expectEqual(severity("SERVICE_INFORMATION", "high"), .minor)
            t.expectEqual(severity("SERVICE_DISRUPTION", nil), .major)
            t.expectEqual(severity("SERVICE_OUTAGE", nil), .critical)
            t.expectEqual(severity("service_disruption", nil), .major, "case-insensitive")
            t.expectEqual(severity("SCHEDULED_MAINTENANCE", "high"), .maintenance)
            t.expectEqual(severity("UNDER_MAINTENANCE", nil), .maintenance)
            t.expectEqual(severity(nil, "low"), .minor)
            t.expectEqual(severity(nil, "medium"), .major)
            t.expectEqual(severity(nil, "high"), .critical)
            t.expectEqual(severity("SOMETHING_NEW", "high"), .critical, "unknown status -> severity")
            t.expectEqual(severity(nil, nil), .minor)

            // Summary extraction (header styles from the live feeds).
            let summary = GoogleStatusParser.summary(from:)
            t.expectEqual(summary("**Summary:** Mitigated intermittent errors."), "Mitigated intermittent errors.")
            t.expectEqual(summary("**Summary:**\nMitigated intermittent errors.\n**Description:**\nMore."), "Mitigated intermittent errors.")
            t.expectEqual(summary("**Summary**\nGemini conversations may experience elevated error rates."), "Gemini conversations may experience elevated error rates.")
            t.expectEqual(summary("**summary**\nGmail Android App users may see errors."), "Gmail Android App users may see errors.")
            t.expectEqual(summary("**Title** : Some customers may not see their history.\n**Description**"), "Some customers may not see their history.")
            t.expectEqual(summary("**Title :** Some customers may not see their history.\n**Description :**"), "Some customers may not see their history.")
            t.expectEqual(summary("**Title:**\nInvestigating issues with Classroom."), "Investigating issues with Classroom.")
            t.expectEqual(summary("**Description** We are experiencing an issue with Gmail."), "We are experiencing an issue with Gmail.")
            t.expectEqual(summary("**Description** \\\nBetween 04:36 and 06:45 PST, customers saw errors."), "Between 04:36 and 06:45 PST, customers saw errors.")
            t.expectEqual(summary("# Incident Report\n## Summary\nOn Friday, customers experienced errors."), "On Friday, customers experienced errors.")
            t.expectEqual(summary("""
            ## Incident Report
            ## Date/Time of the Issue (All time US/Pacific)
            **Incident First Occurrence**
            Incident Start: 08 October 2026 04:00
            **Total Duration:** 18 hours, 11 minutes
            ## Summary
            On Wednesday, 8 October 2026, Google Cloud Storage experienced elevated latency.
            ## Root Cause
            A configuration change.
            """), "On Wednesday, 8 October 2026, Google Cloud Storage experienced elevated latency.", "report: Summary section preferred over metadata")
            t.expectEqual(summary("# Preliminary Incident Report\nWe apologize for the inconvenience.\n## Summary\nCustomers saw errors."), "Customers saw errors.")
            t.expectEqual(summary("# Incident Report\nWe apologize for the inconvenience."), "We apologize for the inconvenience.", "report without a Summary section")
            t.expectEqual(summary("**Customer Impact**\nUsers saw errors."), "Users saw errors.", "whole-line bold label is a header")
            t.expectEqual(summary("Summary: Plain label text"), "Plain label text")
            t.expectEqual(summary("Summary\nAfter a bare label."), "After a bare label.")
            t.expectEqual(summary("**Gemini is unavailable for some users.**"), "Gemini is unavailable for some users.", "bold sentence is content")
            t.expectEqual(summary("- See [https\\://cloud.google.com/support](https://cloud.google.com/support) for **help**."), "See https://cloud.google.com/support for help.")
            t.expectEqual(summary("* Cloud Run"), "Cloud Run")
            t.expectEqual(summary("\r\n\n  The issue with Google Voice has been resolved.  "), "The issue with Google Voice has been resolved.")
            t.expectEqual(summary("[Resolved] Inbound emails were delayed."), "[Resolved] Inbound emails were delayed.")
            t.expectEqual(summary("Users may see &quot;Something went wrong&quot; errors."), "Users may see \"Something went wrong\" errors.")
            t.expectEqual(summary(nil), nil)
            t.expectEqual(summary(""), nil)
            t.expectEqual(summary("**Summary**\n\n**Description**\n---"), nil)
        }
    }

    // MARK: - Google status client (stubbed network)

    static func statusClient(_ t: CheckRunner) {
        t.suite("CoreLogic: Google status client") {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubURLProtocol.self]
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            let client = GoogleStatusClient(session: session, requestTimeout: 5)
            let store = StubURLProtocol.store
            let workspaceURL = StatusService.Feed.workspace.incidentsURL.absoluteString
            let cloudURL = StatusService.Feed.cloud.incidentsURL.absoluteString
            let defaults = StatusService.catalog.filter(\.defaultEnabled)
            let geminiApp = StatusService.catalog.filter { $0.id == "npdyhgECDJ6tB66MxXyo" }
            let ok = { (body: String) in StubRoute(status: 200, body: data(body)) }

            // Both feeds, fetched concurrently and merged.
            store.reset([workspaceURL: ok(StatusFixtures.workspace), cloudURL: ok(StatusFixtures.cloud)])
            switch blocking({ try await client.fetch(services: defaults) }) {
            case .success(let snapshot):
                t.expectEqual(snapshot.incidents.map(\.id), ["Vx3nQ8bTzK5mRw2YpLcD", "Rk7tBGy2Wq3NzXe8LmPa"], "merged, worst first")
                t.expectEqual(snapshot.checkedServiceIDs, defaults.map(\.id))
                t.expectEqual(snapshot.overall, .critical)
                t.expectEqual(snapshot.headline, "Vertex Gemini API: Vertex AI Gemini API customers are experiencing increased error rates on the global endpoint.")
            case .failure(let error):
                t.expect(false, "status fetch failed: \(error)")
            }
            t.expectEqual(Set(store.requestedURLs), [workspaceURL, cloudURL])
            t.expect(!store.sawCookieHandling, "status requests never handle cookies")

            // Only the feeds the tracked services need.
            store.reset([workspaceURL: ok(StatusFixtures.workspace), cloudURL: ok(StatusFixtures.cloud)])
            let workspaceOnly = blocking { try await client.fetch(services: geminiApp) }
            t.expectEqual((try? workspaceOnly.get())?.incidents.map(\.id), ["Rk7tBGy2Wq3NzXe8LmPa"])
            t.expectEqual(store.requestedURLs, [workspaceURL], "cloud feed not fetched")

            // One feed failing -> partial result.
            store.reset([workspaceURL: ok(StatusFixtures.workspace), cloudURL: StubRoute(status: 503, body: data("Service Unavailable"))])
            switch blocking({ try await client.fetch(services: defaults) }) {
            case .success(let snapshot):
                t.expectEqual(snapshot.incidents.map(\.id), ["Rk7tBGy2Wq3NzXe8LmPa"])
                t.expectEqual(snapshot.checkedServiceIDs, ["npdyhgECDJ6tB66MxXyo"], "only services of the feed that loaded")
            case .failure(let error):
                t.expect(false, "partial fetch failed: \(error)")
            }

            // Every needed feed failing -> error.
            store.reset([workspaceURL: StubRoute(status: 500, body: Data()), cloudURL: StubRoute(status: 503, body: Data())])
            switch blocking({ try await client.fetch(services: defaults) }) {
            case .success: t.expect(false, "expected an error when every feed fails")
            case .failure(let error):
                let isHTTP = (error as? UsageError).map { [UsageError.http(500), .http(503)].contains($0) } ?? false
                t.expect(isHTTP, "unexpected error \(error)")
            }
            store.reset([workspaceURL: ok("<html>not json</html>")])
            t.expect((try? blocking({ try await client.fetch(services: geminiApp) }).get()) == nil, "malformed feed -> error")

            // Nothing tracked -> no request.
            store.reset([:])
            let empty = try blocking { try await client.fetch(services: []) }.get()
            t.expectEqual(empty.incidents, [])
            t.expectEqual(empty.checkedServiceIDs, [])
            t.expectEqual(store.requestedURLs, [])

            // Hard overall timeout.
            store.reset([workspaceURL: StubRoute(status: 200, body: Data(), hang: true)])
            let impatient = GoogleStatusClient(session: session, requestTimeout: 0.3)
            let start = Date()
            switch blocking({ try await impatient.fetch(services: geminiApp) }) {
            case .success: t.expect(false, "expected a timeout")
            case .failure(let error):
                if case UsageError.network = error {} else { t.expect(false, "unexpected error \(error)") }
            }
            t.expect(Date().timeIntervalSince(start) < 3, "timed out promptly")
        }
    }

    // MARK: - Formatting

    static func formatting(_ t: CheckRunner) {
        t.suite("CoreLogic: formatting") {
            let posix = Locale(identifier: "en_US_POSIX")
            var taipei = Calendar(identifier: .gregorian)
            taipei.timeZone = TimeZone(identifier: "Asia/Taipei")!
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            let now = iso("2026-12-02T08:00:00Z") // 16:00 in Taipei
            func later(_ days: Double = 0, _ hours: Double = 0, _ minutes: Double = 0, _ seconds: Double = 0) -> Date {
                now.addingTimeInterval(days * 86400 + hours * 3600 + minutes * 60 + seconds)
            }

            // Countdown.
            let countdown = { UsageFormatting.countdown(to: $0, now: now) }
            t.expectEqual(countdown(later(0, 2, 13)), "2h 13m")
            t.expectEqual(countdown(later(0, 2, 13, 59)), "2h 13m", "rounded down")
            t.expectEqual(countdown(later(4, 3)), "4d 3h")
            t.expectEqual(countdown(later(4, 3, 59)), "4d 3h")
            t.expectEqual(countdown(later(0, 0, 12)), "12m")
            t.expectEqual(countdown(later(0, 0, 1)), "1m")
            t.expectEqual(countdown(later(0, 0, 0, 59)), "<1m")
            t.expectEqual(countdown(later(0, 0, 0, -30)), "<1m")
            t.expectEqual(countdown(later(0, 2)), "2h", "no zero minutes")
            t.expectEqual(countdown(later(1, 0, 30)), "1d", "no zero hours")
            t.expectEqual(countdown(later(6, 23, 59)), "6d 23h")

            // Reset descriptions.
            func reset(_ date: Date?, _ style: ResetTimeStyle, calendar: Calendar = taipei, at moment: Date = now) -> String? {
                UsageFormatting.resetDescription(date, style: style, now: moment, calendar: calendar, locale: posix)
            }
            t.expectEqual(reset(nil, .countdown), nil)
            t.expectEqual(reset(later(0, 0, 0, -1), .countdown), "Resetting…")
            t.expectEqual(reset(now, .absolute), "Resetting…")
            t.expectEqual(reset(later(0, 2, 13), .countdown), "Resets in 2h 13m")
            t.expectEqual(reset(later(4, 3), .countdown), "Resets in 4d 3h")
            t.expectEqual(reset(later(0, 0, 12), .countdown), "Resets in 12m")
            t.expectEqual(reset(iso("2026-12-02T10:02:00Z"), .absolute), "Resets at 6:02 PM", "same day (Taipei)")
            t.expectEqual(reset(iso("2026-12-08T03:02:00Z"), .absolute), "Resets Dec 8 at 11:02 AM", "other day (Taipei)")
            let lateNight = iso("2026-12-02T15:00:00Z") // 23:00 Taipei, 15:00 UTC
            t.expectEqual(reset(iso("2026-12-02T20:00:00Z"), .absolute, at: lateNight), "Resets Dec 3 at 4:00 AM", "next day in Taipei")
            t.expectEqual(reset(iso("2026-12-02T20:00:00Z"), .absolute, calendar: utc, at: lateNight), "Resets at 8:00 PM", "same day in UTC")
            let antigravity5h = iso("2026-12-02T13:18:31Z")
            t.expectEqual(reset(antigravity5h, .absolute, at: iso("2026-12-02T09:00:00Z")), "Resets at 9:18 PM")
            t.expectEqual(reset(antigravity5h, .countdown, at: iso("2026-12-02T09:00:00Z")), "Resets in 4h 18m")
            let localized = UsageFormatting.resetDescription(iso("2026-12-08T03:02:00Z"), style: .absolute, now: now, calendar: taipei, locale: Locale(identifier: "en_GB"))
            t.expectEqual(localized, "Resets 8 Dec at 11:02", "locale-aware templates")
            t.expect(!(reset(iso("2026-12-02T10:02:00Z"), .absolute) ?? "").unicodeScalars.contains("\u{202F}"), "no narrow no-break space")

            // Percentages.
            t.expectEqual(UsageFormatting.percentString(nil), "—")
            t.expectEqual(UsageFormatting.percentString(0.00864372), "1%", "rounded like the web page")
            t.expectEqual(UsageFormatting.percentString(0.24), "24%")
            t.expectEqual(UsageFormatting.percentString(0), "0%")
            t.expectEqual(UsageFormatting.percentString(0.996), "100%")
            t.expectEqual(UsageFormatting.percentString(1), "100%")
            t.expectEqual(UsageFormatting.percentString(1.4), "100%", "clamped")
            t.expectEqual(UsageFormatting.percentString(-0.2), "0%", "clamped")
            t.expectEqual(UsageFormatting.percentString(.nan), "—")

            // Updated.
            t.expectEqual(UsageFormatting.updatedDescription(nil, now: now), "Never updated")
            t.expectEqual(UsageFormatting.updatedDescription(later(0, 0, 0, -10), now: now), "Updated just now")
            t.expectEqual(UsageFormatting.updatedDescription(later(0, 0, 0, 30), now: now), "Updated just now", "future = just now")
            t.expectEqual(UsageFormatting.updatedDescription(later(0, 0, -1), now: now), "Updated 1 min ago")
            t.expectEqual(UsageFormatting.updatedDescription(later(0, 0, -3, -20), now: now), "Updated 3 min ago")
            t.expectEqual(UsageFormatting.updatedDescription(later(0, 0, -59, -59), now: now), "Updated 59 min ago")
            t.expectEqual(UsageFormatting.updatedDescription(later(0, -1), now: now), "Updated 1 hr ago")
            t.expectEqual(UsageFormatting.updatedDescription(later(0, -2, -5), now: now), "Updated 2 hr ago")

            // Credits.
            t.expectEqual(UsageFormatting.creditsDescription(nil, locale: posix), nil)
            t.expectEqual(UsageFormatting.creditsDescription(2400, locale: posix), "2,400 credits left")
            t.expectEqual(UsageFormatting.creditsDescription(1, locale: posix), "1 credit left")
            t.expectEqual(UsageFormatting.creditsDescription(0, locale: posix), "0 credits left")
            t.expectEqual(UsageFormatting.creditsDescription(1_234_567, locale: Locale(identifier: "en_US")), "1,234,567 credits left")
            t.expectEqual(UsageFormatting.creditsDescription(2400, locale: Locale(identifier: "de_DE")), "2.400 credits left")

            // Levels and persisted raw values.
            t.expectEqual(UsageLevel.level(for: nil), .normal)
            t.expectEqual(UsageLevel.level(for: 0.69), .normal)
            t.expectEqual(UsageLevel.level(for: 0.7), .warning)
            t.expectEqual(UsageLevel.level(for: 0.899), .warning)
            t.expectEqual(UsageLevel.level(for: 0.9), .critical)
            t.expectEqual(UsageLevel.level(for: 1), .critical)
            t.expectEqual(ResetTimeStyle.allCases.map(\.rawValue), ["countdown", "absolute"])
        }
    }

    // MARK: - Pace

    static func pace(_ t: CheckRunner) {
        t.suite("CoreLogic: pace") {
            let now = iso("2026-12-02T08:00:00Z")
            let fiveHours: TimeInterval = 5 * 3600
            let reset = now.addingTimeInterval(3 * 3600) // 2 of 5 hours elapsed -> 40% expected
            func pace(_ used: Double?, resetsAt: Date? = reset, duration: TimeInterval? = fiveHours) -> PaceInfo? {
                PaceCalculator.pace(usedFraction: used, resetsAt: resetsAt, duration: duration, now: now)
            }

            let under = pace(0.12)
            t.expectClose(under?.expectedFraction, 0.4)
            t.expectEqual(under?.state, .under)
            t.expectEqual(under?.tooltip, "Under pace: 12% used, 40% expected by now")
            t.expectEqual(pace(0.43)?.state, .onPace)
            t.expectEqual(pace(0.43)?.tooltip, "On pace: 43% used, 40% expected by now")
            t.expectEqual(pace(0.45)?.state, .onPace, "+5 points is still on pace")
            t.expectEqual(pace(0.35)?.state, .onPace, "-5 points is still on pace")
            t.expectEqual(pace(0.46)?.state, .over)
            t.expectEqual(pace(0.34)?.state, .under)
            t.expectEqual(pace(0.62)?.tooltip, "Over pace: 62% used, 40% expected by now")
            t.expectEqual(pace(0, resetsAt: now.addingTimeInterval(fiveHours))?.state, .onPace, "window just started")
            t.expectClose(pace(0.5, resetsAt: now.addingTimeInterval(3.5 * 86400), duration: 7 * 86400)?.expectedFraction, 0.5, "weekly")

            t.expectEqual(pace(nil), nil, "unknown usage")
            t.expectEqual(pace(0.2, resetsAt: nil), nil, "not started (no reset time)")
            t.expectEqual(pace(0.2, duration: nil), nil, "unknown duration")
            t.expectEqual(pace(0.2, duration: 0), nil, "zero duration")
            t.expectEqual(pace(0.2, resetsAt: now), nil, "resetting now")
            t.expectEqual(pace(0.2, resetsAt: now.addingTimeInterval(-60)), nil, "reset in the past")
            t.expectEqual(pace(0.2, resetsAt: now.addingTimeInterval(fiveHours + 3600)), nil, "window has not started yet")

            // With a parsed Antigravity window.
            let usage = try AntigravityParser.parse(data(AntigravityFixtures.usageFresh), now: now)
            let window = usage.groups.first?.fiveHour
            let fromWindow = PaceCalculator.pace(usedFraction: window?.usedFraction, resetsAt: window?.resetsAt, duration: window?.duration, now: iso("2026-12-02T09:00:00Z"))
            t.expectEqual(fromWindow?.state, .under)
            t.expectEqual(fromWindow?.tooltip, "Under pace: 0% used, 14% expected by now")
            let notStarted = usage.groups.last?.fiveHour
            t.expectEqual(PaceCalculator.pace(usedFraction: notStarted?.usedFraction, resetsAt: notStarted?.resetsAt, duration: notStarted?.duration, now: now), nil)
        }
    }

    // MARK: - Live (opt-in)

    static func live(_ t: CheckRunner) {
        let environment = ProcessInfo.processInfo.environment
        if environment["LIVE_AGY"] == "1" {
            t.suite("CoreLogic: LIVE agy /usage") {
                let binary = AntigravityClient.locateBinary(customPath: nil)
                t.expect(binary != nil, "agy located")
                print("  agy: \(binary?.path ?? "not found")")
                let start = Date()
                switch blocking({ try await AntigravityClient().fetchUsage(timeout: 45) }) {
                case .success(let usage):
                    t.expect(!usage.groups.isEmpty, "live agy returned groups")
                    for group in usage.groups {
                        let windows = group.windows.map { window in
                            let reset = UsageFormatting.resetDescription(window.resetsAt, style: .countdown, now: Date()) ?? "not started"
                            return "\(window.title) \(UsageFormatting.percentString(window.usedFraction)) used (\(reset))"
                        }
                        print("  \(group.name) [\(group.models.count) models]: \(windows.joined(separator: "; "))")
                    }
                case .failure(let error):
                    t.expect(false, "live agy failed: \(error)")
                }
                print(String(format: "  took %.1fs", Date().timeIntervalSince(start)))
            }
        }
        if environment["LIVE_STATUS"] == "1" {
            t.suite("CoreLogic: LIVE Google status feeds") {
                switch blocking({ try await GoogleStatusClient().fetch(services: StatusService.catalog) }) {
                case .success(let snapshot):
                    t.expectEqual(Set(snapshot.checkedServiceIDs), Set(StatusService.catalog.map(\.id)), "both feeds fetched and parsed")
                    print("  \(snapshot.incidents.count) active incident(s) — \(snapshot.overall.label): \(snapshot.headline)")
                case .failure(let error):
                    t.expect(false, "live status failed: \(error)")
                }
            }
        }
    }

    // MARK: - Helpers

    static func data(_ string: String) -> Data {
        Data(string.utf8)
    }

    static func isSignedOut(_ error: Error) -> Bool {
        if case UsageError.signedOut = error { return true }
        return false
    }

    static func toolFailedMessage(_ error: Error) -> String? {
        if case UsageError.toolFailed(let message) = error { return message }
        return nil
    }

    final class ResultBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Result<Value, Error>?

        var result: Result<Value, Error>? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    struct TimedOut: Error, CustomStringConvertible {
        var seconds: TimeInterval
        var description: String { "gave up waiting after \(Int(seconds)) s" }
    }

    /// Runs async work from the synchronous check runner (the work never needs the main thread).
    /// Gives up after `timeout`, so a hang fails the check instead of blocking the run forever.
    static func blocking<Value: Sendable>(timeout: TimeInterval = 90, _ body: @escaping @Sendable () async throws -> Value) -> Result<Value, Error> {
        let box = ResultBox<Value>()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            let result: Result<Value, Error>
            do {
                result = .success(try await body())
            } catch {
                result = .failure(error)
            }
            box.result = result
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + timeout) == .success, let result = box.result else {
            return .failure(TimedOut(seconds: timeout))
        }
        return result
    }

    /// Pid written by a fake agy (`echo $$ > file`).
    static func readPID(_ url: URL) -> pid_t? {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return nil }
        return pid
    }

    /// How a process handles SIGTERM, as the kernel records it.
    struct TermDisposition: Sendable, CustomStringConvertible {
        var caught: Bool
        var ignored: Bool
        var description: String { caught ? "caught" : ignored ? "ignored" : "default" }
    }

    /// `pid`'s SIGTERM handling, read without sending it a signal (macOS `ps` can't show it);
    /// nil when there is no such process.
    static func termDisposition(of pid: pid_t) -> TermDisposition? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let term = sigset_t(1) << (SIGTERM - 1)
        return TermDisposition(caught: info.kp_proc.p_sigcatch & term != 0, ignored: info.kp_proc.p_sigignore & term != 0)
    }

    /// Polls until no process `pid` exists any more.
    static func waitUntilGone(_ pid: pid_t, within seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            errno = 0
            if kill(pid, 0) == -1 && errno == ESRCH { return true }
            if Date() >= deadline { return false }
            usleep(20_000)
        }
    }

    /// Descriptors currently open in this process.
    static func openDescriptorCount() -> Int {
        let limit = min(Int(getdtablesize()), 65_536)
        return (0..<Int32(limit)).filter { fcntl($0, F_GETFD) != -1 }.count
    }

    /// `openDescriptorCount()` once it is at most `limit`, or after 10 s (descriptors of a finished
    /// run are closed asynchronously, right after it returns; the bound only matters on failure).
    static func settledDescriptorCount(atMost limit: Int) -> Int {
        let deadline = Date().addingTimeInterval(10)
        var count = openDescriptorCount()
        while count > limit, Date() < deadline {
            usleep(50_000)
            count = openDescriptorCount()
        }
        return count
    }

    typealias ResponsiblePIDFunction = @convention(c) (pid_t) -> pid_t

    /// `responsibility_get_pid_responsible_for_pid` (private libSystem API), when present.
    static func responsiblePIDFunction() -> ResponsiblePIDFunction? {
        // RTLD_DEFAULT is `((void *)-2)`, a macro Swift doesn't import.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ResponsiblePIDFunction.self)
    }

    /// A synthetic Mach-O executable header: thin (little-endian `mach_header_64`, or a big-endian
    /// 32-bit `mach_header` for PowerPC) or universal (big-endian fat header, one slice per CPU
    /// type). No load commands: these files are only inspected, never executed.
    static func machOHeader(_ cpuTypes: [Int32], universal: Bool, bigEndian: Bool = false) -> Data {
        func encoded(_ words: [UInt32], bigEndian: Bool) -> [UInt8] {
            words.flatMap { word -> [UInt8] in
                let little = (0..<4).map { UInt8(truncatingIfNeeded: word >> (8 * $0)) }
                return bigEndian ? little.reversed() : little
            }
        }
        func padded(_ bytes: [UInt8], to size: Int) -> [UInt8] {
            bytes + [UInt8](repeating: 0, count: max(0, size - bytes.count))
        }
        func thin(_ cpu: Int32) -> [UInt8] {
            if bigEndian {
                // magic, cputype, cpusubtype, filetype (MH_EXECUTE), ncmds, sizeofcmds, flags
                return encoded([0xFEED_FACE, UInt32(bitPattern: cpu), 0, 2, 0, 0, 0], bigEndian: true)
            }
            // magic, cputype, cpusubtype, filetype (MH_EXECUTE), ncmds, sizeofcmds, flags, reserved
            return encoded([0xFEED_FACF, UInt32(bitPattern: cpu), 0, 2, 0, 0, 0, 0], bigEndian: false)
        }
        guard universal else { return Data(padded(thin(cpuTypes[0]), to: 4096)) }
        var header = encoded([0xCAFE_BABE, UInt32(cpuTypes.count)], bigEndian: true)
        for (index, cpu) in cpuTypes.enumerated() {
            // fat_arch: cputype, cpusubtype, offset, size, align (2^12)
            header += encoded([UInt32(bitPattern: cpu), 0, UInt32(4096 * (index + 1)), 4096, 12], bigEndian: true)
        }
        var file = padded(header, to: 4096)
        for cpu in cpuTypes {
            file += padded(thin(cpu), to: 4096)
        }
        return Data(file)
    }

    static func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GeminiUsageChecks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func writeFile(_ url: URL, _ contents: String, executable: Bool = true) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
    }

    /// Physical path (resolves /var -> /private/var).
    static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: Stubbed URL loading

    struct StubRoute {
        var status: Int
        var body: Data
        var hang = false
    }

    final class StubStore: @unchecked Sendable {
        private let lock = NSLock()
        private var routes: [String: StubRoute] = [:]
        private var requested: [String] = []
        private var cookieHandling = false

        func reset(_ routes: [String: StubRoute]) {
            lock.lock()
            defer { lock.unlock() }
            self.routes = routes
            requested = []
            cookieHandling = false
        }

        func route(for request: URLRequest) -> StubRoute? {
            lock.lock()
            defer { lock.unlock() }
            let url = request.url?.absoluteString ?? ""
            requested.append(url)
            if request.httpShouldHandleCookies { cookieHandling = true }
            return routes[url]
        }

        var requestedURLs: [String] {
            lock.lock()
            defer { lock.unlock() }
            return requested
        }

        var sawCookieHandling: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cookieHandling
        }
    }

    final class StubURLProtocol: URLProtocol {
        static let store = StubStore()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let route = Self.store.route(for: request) else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            if route.hang { return }
            let response = HTTPURLResponse(url: url, statusCode: route.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: route.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }
}
