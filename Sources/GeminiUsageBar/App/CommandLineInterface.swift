import AppKit
import Foundation
import GeminiUsageCore
import Security
import SwiftUI

// CONTRACT (owned by the "app-shell" agent): implement. See docs/DESIGN.md §4.5.
//   --help
//   --render-preview <out.png> [--dark] [--state data|setup|error|incident]
//   --diagnose [gemini|antigravity|status|all]   (redacted output; never prints cookies)
//   --list-browsers

enum CommandLineInterface {
    /// Returns an exit code when a CLI flag was handled, nil to launch the app normally.
    @MainActor
    static func runIfRequested(arguments: [String]) -> Int32? {
        let args = Array(arguments.dropFirst())
        // Single-dash arguments (Finder's `-psn_…`, `-NSDocumentRevisionsDebugMode YES`,
        // `-AppleLanguages …`) launch the app; every "--" argument has to be one of ours.
        if args.contains("--help") || args.contains("-h") {
            print(helpText)
            return ExitCode.success
        }
        if let unknown = args.first(where: { $0.hasPrefix("--") && !knownOptions.contains(optionName($0)) }) {
            printError("Unknown option \(optionName(unknown)). Run --help for usage.")
            return ExitCode.usage
        }
        if args.contains("--version") {
            print("GeminiUsageBar \(AppInfo.version) (\(AppInfo.build))")
            return ExitCode.success
        }
        if hasFlag("--render-preview", in: args) {
            return renderPreview(args)
        }
        if hasFlag("--render-icons", in: args) {
            return renderMenuBarIcons(args)
        }
        if hasFlag("--diagnose", in: args) {
            return diagnose(args)
        }
        if args.contains("--list-browsers") {
            return listBrowsers()
        }
        // Every action has returned by now, so a "--" argument left over is a modifier without its
        // action (`--state incident` alone) or a malformed action (`--version=1`). Exit instead of
        // starting the menu bar app, which a script would wait on forever.
        if let stray = args.first(where: { $0.hasPrefix("--") }) {
            let name = optionName(stray)
            if let actions = modifierActions[name] {
                printError("\(name) only works with \(actions). Run --help for usage.")
            } else {
                printError("Unexpected argument \(stray). Run --help for usage.")
            }
            return ExitCode.usage
        }
        return nil
    }

    /// Every "--" option the CLI understands (also in the `--flag=value` form).
    private static let knownOptions = Set([
        "--help", "--version", "--render-preview", "--render-icons", "--diagnose", "--list-browsers",
    ]).union(modifierActions.keys)

    /// Options that only modify an action, with the actions they belong to.
    private static let modifierActions: [String: String] = [
        "--state": "--render-preview",
        "--dark": "--render-preview or --render-icons",
    ]

    /// "--state" for "--state=error".
    private static func optionName(_ argument: String) -> String {
        String(argument.prefix { $0 != "=" })
    }

    enum ExitCode {
        static let success: Int32 = 0
        static let failure: Int32 = 1
        static let usage: Int32 = 2
    }

    static let helpText = """
    GeminiUsageBar — Gemini usage limits in the macOS menu bar.

    Usage:
      GeminiUsageBar                         Launch the menu bar app.
      GeminiUsageBar --help                  Show this help.
      GeminiUsageBar --version               Print the version.

      GeminiUsageBar --render-preview <out.png> [--dark] [--state data|setup|error|incident]
          Render the popover with sample data (no network, no credentials) to a PNG at 2x.

      GeminiUsageBar --render-icons <out.png> [--dark]
          Render every menu bar icon variant (usage levels × status dot × colour mode) to a PNG.

      GeminiUsageBar --diagnose [gemini|antigravity|status|all]
          Run the real fetchers with the saved settings and print a redacted summary:
          plan, usage percentages, reset times, credits, fetch path and errors.
          Cookie values, tokens and Keychain secrets are never printed — cookie names only.
          The in-app Google sign-in lives in the app's WebKit store; check it in the running app.

      GeminiUsageBar --list-browsers
          List browser profiles that have a cookie store (does not touch the Keychain).

    Exit status: 0 on success, 1 when a check failed, 2 on invalid arguments.
    """

    // MARK: - Argument helpers

    private static func hasFlag(_ flag: String, in args: [String]) -> Bool {
        args.contains { $0 == flag || $0.hasPrefix(flag + "=") }
    }

    /// The value of `--flag value` or `--flag=value`; nil when the flag is absent or has no value.
    private static func value(of flag: String, in args: [String]) -> String? {
        for (index, arg) in args.enumerated() {
            if arg.hasPrefix(flag + "=") {
                let value = String(arg.dropFirst(flag.count + 1))
                return value.isEmpty ? nil : value
            }
            if arg == flag {
                let next = index + 1
                guard next < args.count, !args[next].hasPrefix("-") else { return nil }
                return args[next]
            }
        }
        return nil
    }

    private static func printError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private static func outputURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    private static func writePNG(_ cgImage: CGImage, scale: CGFloat, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        // Point size = pixels / scale, so the PNG carries 144 dpi metadata at 2x.
        rep.size = NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw UsageError.other("Could not encode the PNG.")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - --render-preview

    @MainActor
    private static func renderPreview(_ args: [String]) -> Int32 {
        guard let path = value(of: "--render-preview", in: args) else {
            printError("--render-preview needs an output path, e.g. --render-preview /tmp/popover.png")
            return ExitCode.usage
        }
        let state: PreviewData.State
        if hasFlag("--state", in: args) {
            guard let raw = value(of: "--state", in: args), let parsed = PreviewData.State(rawValue: raw.lowercased()) else {
                let states = PreviewData.State.allCases.map(\.rawValue).joined(separator: "|")
                printError("--state must be one of \(states)")
                return ExitCode.usage
            }
            state = parsed
        } else {
            state = .data
        }
        // However the render ends, remove the state's preview defaults suite (and its plist in
        // ~/Library/Preferences), which earlier builds left behind.
        defer { PreviewData.removeSuite(for: state) }
        let dark = args.contains("--dark")

        // SwiftUI/AppKit drawing needs an NSApplication; .accessory keeps it out of the Dock.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? app.effectiveAppearance
        app.appearance = appearance

        let (store, settings, webSession) = PreviewData.makeStore(state: state)
        let content = PopoverView(store: store, settings: settings, webSession: webSession, actions: .noop)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)

        let scale: CGFloat = 2
        var cgImage: CGImage?
        // Dynamic NSColors inside the view resolve against the current drawing appearance.
        appearance.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: content)
            renderer.proposedSize = ProposedViewSize(width: PopoverView.width, height: nil)
            renderer.scale = scale
            cgImage = renderer.cgImage
        }

        guard let cgImage else {
            printError("Rendering failed: ImageRenderer produced no image.")
            return ExitCode.failure
        }
        let url = outputURL(path)
        do {
            try writePNG(cgImage, scale: scale, to: url)
        } catch {
            printError("Could not write \(url.path): \(error.localizedDescription)")
            return ExitCode.failure
        }
        print("Wrote \(url.path) (\(cgImage.width)×\(cgImage.height) px, state \(state.rawValue), \(dark ? "dark" : "light"))")
        return ExitCode.success
    }

    // MARK: - --render-icons

    /// A grid of menu bar icons + titles as the status item draws them, for checking the renderer.
    @MainActor
    private static func renderMenuBarIcons(_ args: [String]) -> Int32 {
        guard let path = value(of: "--render-icons", in: args) else {
            printError("--render-icons needs an output path, e.g. --render-icons /tmp/icons.png")
            return ExitCode.usage
        }
        let dark = args.contains("--dark")
        NSApplication.shared.setActivationPolicy(.accessory)
        guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return ExitCode.failure }

        let rows: [(UsageLevel, Double)] = [(.normal, 0.24), (.warning, 0.78), (.critical, 0.95)]
        let columns: [(colorize: Bool, severity: StatusSeverity)] = [
            (true, .operational), (true, .major), (true, .critical),
            (false, .operational), (false, .minor), (false, .critical),
        ]
        let cell = NSSize(width: 76, height: 26)
        let padding: CGFloat = 8
        let canvas = NSSize(width: padding * 2 + cell.width * CGFloat(columns.count),
                            height: padding * 2 + cell.height * CGFloat(rows.count))
        let scale: CGFloat = 2

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(canvas.width * scale),
            pixelsHigh: Int(canvas.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            printError("Could not create a bitmap.")
            return ExitCode.failure
        }
        // Set the point size before creating the context so drawing in points lands at 2x.
        rep.size = canvas
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            printError("Could not create a bitmap context.")
            return ExitCode.failure
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(origin: .zero, size: canvas).fill()

            for (rowIndex, row) in rows.enumerated() {
                for (columnIndex, column) in columns.enumerated() {
                    let origin = NSPoint(
                        x: padding + CGFloat(columnIndex) * cell.width,
                        y: canvas.height - padding - CGFloat(rowIndex + 1) * cell.height
                    )
                    let image = MenuBarIconRenderer.image(level: row.0, severity: column.severity, colorize: column.colorize)
                    let iconRect = NSRect(x: origin.x + 4, y: origin.y + (cell.height - 18) / 2, width: 18, height: 18)
                    if image.isTemplate {
                        // The menu bar tints template images with the label colour; tint inside a
                        // transparency layer so only the icon's own pixels are affected.
                        context.cgContext.beginTransparencyLayer(in: iconRect, auxiliaryInfo: nil)
                        image.draw(in: iconRect)
                        NSColor.labelColor.setFill()
                        iconRect.fill(using: .sourceAtop)
                        context.cgContext.endTransparencyLayer()
                    } else {
                        image.draw(in: iconRect)
                    }
                    var attributes: [NSAttributedString.Key: Any] = [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                        .foregroundColor: NSColor.labelColor,
                    ]
                    if column.colorize {
                        attributes[.foregroundColor] = MenuBarIconRenderer.color(for: row.0)
                    }
                    let title = MenuBarIconRenderer.title(fraction: row.1, style: .iconAndPercent)
                    let text = NSAttributedString(string: title, attributes: attributes)
                    let textSize = text.size()
                    text.draw(at: NSPoint(x: iconRect.maxX, y: origin.y + (cell.height - textSize.height) / 2))
                }
            }
        }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = rep.cgImage else { return ExitCode.failure }
        let url = outputURL(path)
        do {
            try writePNG(cgImage, scale: scale, to: url)
        } catch {
            printError("Could not write \(url.path): \(error.localizedDescription)")
            return ExitCode.failure
        }
        print("Wrote \(url.path) (rows: 24% / 78% / 95%; columns: colour ×3 status, template ×3 status)")
        return ExitCode.success
    }

    // MARK: - --list-browsers

    @MainActor
    private static func listBrowsers() -> Int32 {
        let profiles = BrowserCookieImporter().availableProfiles()
        let selected = savedSettings().browserProfileID
        guard !profiles.isEmpty else {
            let names = BrowserKind.allCases.map(\.displayName).joined(separator: ", ")
            print("No browser profiles with a cookie store found (looked for \(names)).")
            return ExitCode.success
        }
        print("Browser profiles with a cookie store (listing them needs no Keychain access):")
        let width = (profiles.map(\.id.count).max() ?? 0) + 2
        for profile in profiles {
            var line = "  " + profile.id.padding(toLength: width, withPad: " ", startingAt: 0) + profile.displayName
            if profile.browser == .safari { line += "  (needs Full Disk Access)" }
            if profile.id == selected { line += "  ← selected" }
            print(line)
        }
        return ExitCode.success
    }

    // MARK: - --diagnose

    enum DiagnoseTarget: String, CaseIterable {
        case gemini, antigravity, status, all
    }

    @MainActor
    private static func diagnose(_ args: [String]) -> Int32 {
        var target = DiagnoseTarget.all
        if let raw = value(of: "--diagnose", in: args) {
            guard let parsed = DiagnoseTarget(rawValue: raw.lowercased()) else {
                printError("--diagnose takes one of: \(DiagnoseTarget.allCases.map(\.rawValue).joined(separator: ", "))")
                return ExitCode.usage
            }
            target = parsed
        }
        // Line-buffer stdout so progress shows up even when piped.
        setvbuf(stdout, nil, _IOLBF, 0)
        let diagnostics = Diagnostics(settings: savedSettings())
        return runUntilDone {
            await diagnostics.run(target)
        }
    }

    /// The app's saved preferences. A bare binary (`swift run`) has no bundle id, so read the
    /// installed app's defaults domain instead. Read-only: nothing here assigns a setting.
    @MainActor
    static func savedSettings() -> AppSettings {
        if Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier {
            return AppSettings.shared
        }
        if Bundle.main.bundleIdentifier == nil, let defaults = UserDefaults(suiteName: AppInfo.bundleIdentifier) {
            return AppSettings(defaults: defaults)
        }
        return AppSettings.shared
    }

    /// Runs `operation` on the main actor while spinning the main run loop until it finishes.
    @MainActor
    private static func runUntilDone(_ operation: @escaping @MainActor () async -> Int32) -> Int32 {
        let box = ExitCodeBox()
        Task { @MainActor in
            box.value = await operation()
        }
        while box.value == nil {
            _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        return box.value ?? ExitCode.failure
    }

    @MainActor
    private final class ExitCodeBox {
        var value: Int32?
    }
}

// MARK: - Diagnostics

/// `--diagnose`: runs the real clients and prints a redacted summary. Never prints cookie values,
/// Keychain secrets or tokens — only cookie names and counts.
@MainActor
private struct Diagnostics {
    let settings: AppSettings

    private enum Outcome {
        /// `partial`: some of the check worked (e.g. one status feed didn't load); counts as a failure.
        case ok, partial, failed, skipped
    }

    private let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    func run(_ target: CommandLineInterface.DiagnoseTarget) async -> Int32 {
        print("GeminiUsageBar \(AppInfo.version) (\(AppInfo.build)) diagnostics — \(isoFormatter.string(from: Date()))")
        print("Cookie values, tokens and Keychain secrets are never printed; only cookie names are shown.")
        printSettings()

        var results: [(String, Outcome)] = []
        if target == .gemini || target == .all {
            results.append(("gemini", await diagnoseGemini()))
        }
        if target == .antigravity || target == .all {
            results.append(("antigravity", await diagnoseAntigravity()))
        }
        if target == .status || target == .all {
            results.append(("status", await diagnoseStatus()))
        }

        let summary = results.map { name, outcome -> String in
            switch outcome {
            case .ok: return "\(name) ok"
            case .partial: return "\(name) PARTIAL"
            case .failed: return "\(name) FAILED"
            case .skipped: return "\(name) skipped"
            }
        }
        print("")
        print("Summary: " + summary.joined(separator: " · "))
        let failed = results.contains { $0.1 == .failed || $0.1 == .partial }
        return failed ? CommandLineInterface.ExitCode.failure : CommandLineInterface.ExitCode.success
    }

    // MARK: Output helpers

    private func section(_ title: String) {
        print("")
        print(title)
    }

    private func line(_ label: String, _ value: String) {
        let padded = label.count < 20 ? label.padding(toLength: 20, withPad: " ", startingAt: 0) : label + " "
        print("  " + padded + value)
    }

    private func seconds(since start: Date) -> String {
        String(format: "%.2f s", Date().timeIntervalSince(start))
    }

    /// Client errors are built without secrets (DESIGN §6); only their description is shown.
    private func describe(_ error: Error) -> String {
        error.localizedDescription
    }

    private func percent(_ fraction: Double?) -> String {
        guard let fraction else { return "?" }
        return "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    private func resetText(_ date: Date?, notStartedMeansNil: Bool) -> String {
        guard let date else {
            return notStartedMeansNil ? "not started" : "reset time unknown"
        }
        return "resets \(isoFormatter.string(from: date)) (\(relativeFormatter.localizedString(for: date, relativeTo: Date())))"
    }

    private func windowSummary(_ window: UsageWindow, notStartedMeansNil: Bool) -> String {
        var parts = ["\(percent(window.usedFraction)) used", resetText(window.resetsAt, notStartedMeansNil: notStartedMeansNil)]
        if let credits = window.remainingCredits {
            parts.append("\(credits) credits left")
        }
        return parts.joined(separator: " · ")
    }

    private func maskedEmail(_ email: String) -> String {
        guard let at = email.firstIndex(of: "@"), let first = email.first else { return "(hidden)" }
        return "\(first)•••\(email[at...])"
    }

    // MARK: Sections

    private func printSettings() {
        section("Settings")
        var source = settings.credentialSource.title
        if settings.credentialSource == .browser {
            source += " (\(settings.browserProfileID ?? "no profile selected"))"
        }
        line("Credential source", source)
        line("Google account", "/u/\(settings.accountIndex)/")
        line("Sources", "Gemini app \(settings.geminiAppEnabled ? "on" : "off") · Antigravity \(settings.antigravityEnabled ? "on" : "off")")
        let tracked = settings.trackedStatusServices.map(\.name)
        line("Tracked status", tracked.isEmpty ? "none" : tracked.joined(separator: ", "))
    }

    private func diagnoseGemini() async -> Outcome {
        section("Gemini app" + (settings.geminiAppEnabled ? "" : " (disabled in settings)"))
        let usageURL = GeminiWebClient.usageURL(accountIndex: settings.accountIndex)

        let cookieHeader: String
        let userAgent: String
        switch settings.credentialSource {
        case .none:
            line("Credentials", "not connected — open GeminiUsageBar and connect your Google account")
            return .skipped

        case .webLogin:
            line("Credentials", "in-app Google sign-in")
            line("Result", "skipped — the session lives in the app's own WebKit store; use the running app")
            line("", "(open the popover: errors show under “Gemini app”, “Sign in again” fixes expired sessions)")
            return .skipped

        case .manual:
            guard let manual = loadManualCookie() else {
                line("Credentials", "pasted cookie")
                line("Result", "FAILED — no pasted cookie found in the Keychain (service \(KeychainStore.service))")
                return .failed
            }
            line("Credentials", "pasted cookie (Keychain service \(KeychainStore.service), account \(manual.account))")
            cookieHeader = manual.header
            userAgent = BrowserKind.chrome.userAgent

        case .browser:
            let importer = BrowserCookieImporter()
            let profiles = importer.availableProfiles()
            guard let profileID = settings.browserProfileID, let profile = profiles.first(where: { $0.id == profileID }) else {
                line("Credentials", "browser cookies")
                line("Result", "FAILED — browser profile \(settings.browserProfileID ?? "(none)") not found; run --list-browsers")
                return .failed
            }
            line("Credentials", "browser cookies — \(profile.displayName)")
            if profile.browser != .firefox && profile.browser != .safari {
                let keychainName = profile.browser == .chrome ? "Chrome" : profile.browser.displayName
                line("", "(macOS may ask once for Keychain access to “\(keychainName) Safe Storage”)")
            }
            do {
                let cookies = try await Task.detached {
                    try importer.cookies(for: profile, domainSuffixes: ["google.com"])
                }.value
                cookieHeader = CookieHeaderBuilder.header(for: usageURL, from: cookies)
                line("Imported", "\(cookies.count) google.com cookie\(cookies.count == 1 ? "" : "s")")
            } catch {
                line("Result", "FAILED — \(describe(error))")
                return .failed
            }
            userAgent = profile.browser.userAgent
        }

        let names = CookieHeaderBuilder.cookieNames(in: cookieHeader)
        let hasSession = CookieHeaderBuilder.looksLikeGoogleSession(cookieHeader)
        line("Cookies", "\(names.count) for \(usageURL.host ?? "gemini.google.com") · Google session cookie \(hasSession ? "present" : "MISSING")")
        if !names.isEmpty {
            line("Cookie names", names.joined(separator: ", "))
        }
        guard !cookieHeader.isEmpty else {
            line("Result", "FAILED — no cookies to send")
            return .failed
        }

        let started = Date()
        do {
            let credentials = GeminiCredentials(cookieHeader: cookieHeader, userAgent: userAgent, accountIndex: settings.accountIndex)
            let usage = try await GeminiWebClient().fetchUsage(credentials: credentials)
            line("Result", "OK in \(seconds(since: started)) via \(usage.path.rawValue)")
            printGeminiUsage(usage)
            return .ok
        } catch {
            line("Result", "FAILED after \(seconds(since: started)) — \(describe(error))")
            if (error as? UsageError)?.isAuthProblem == true {
                line("", settings.credentialSource == .manual
                     ? "Google rejected the pasted cookie: paste a fresh one in the app."
                     : "Sign in again (or re-paste the cookie) in the app.")
            }
            return .failed
        }
    }

    private func printGeminiUsage(_ usage: GeminiAppUsage) {
        var plan = usage.plan.map { "\($0.displayName) (\($0.badge))" } ?? "unknown"
        if let tier = usage.rawSubscriptionTier {
            plan += " · subscriptionTier \(tier)"
        }
        line("Plan", plan)
        if let fiveHour = usage.fiveHour {
            line(fiveHour.title, windowSummary(fiveHour, notStartedMeansNil: false))
        } else {
            line("5-hour limit", "not reported")
        }
        if let weekly = usage.weekly {
            line(weekly.title, windowSummary(weekly, notStartedMeansNil: false))
        } else {
            line("Weekly limit", "not reported")
        }
        if let extra = usage.extraUsageEnabled {
            line("Extra usage", extra ? "On" : "Off")
        }
        if let canSee = usage.canSeeUsageLimits {
            line("canSeeUsageLimits", canSee ? "yes" : "no")
        }
        if let email = usage.accountEmail {
            line("Account", maskedEmail(email))
        }
    }

    /// Loads the pasted cookie from the Keychain item UsageStore writes. Returns the account name
    /// (not secret) and the header, which is only ever passed to GeminiWebClient — never printed.
    private func loadManualCookie() -> (account: String, header: String)? {
        let account = UsageStore.manualCookieAccount
        guard let value = KeychainStore.load(account: account) else { return nil }
        let header = CookieHeaderBuilder.normalizePastedHeader(value)
        return header.isEmpty ? nil : (account, header)
    }

    private func diagnoseAntigravity() async -> Outcome {
        section("Antigravity" + (settings.antigravityEnabled ? "" : " (disabled in settings)"))
        let custom = settings.antigravityPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let customPath = custom.isEmpty ? nil : custom
        do {
            line("agy", try AntigravityClient.resolveBinary(customPath: customPath).path)
        } catch {
            let reason = (error as? UsageError)?.errorDescription ?? "not found"
            line("agy", reason + (customPath.map { " (custom path \($0))" } ?? ""))
        }

        let started = Date()
        do {
            let usage = try await AntigravityClient(customPath: customPath).fetchUsage(timeout: 45)
            line("Result", "OK in \(seconds(since: started)) · \(usage.groups.count) group\(usage.groups.count == 1 ? "" : "s")")
            for group in usage.groups {
                line(group.name, group.models.isEmpty ? "" : group.models.joined(separator: ", "))
                for window in group.windows {
                    line("  " + window.title, windowSummary(window, notStartedMeansNil: true))
                }
            }
            return .ok
        } catch {
            line("Result", "FAILED after \(seconds(since: started)) — \(describe(error))")
            return .failed
        }
    }

    private func diagnoseStatus() async -> Outcome {
        section("Google status")
        let services = settings.trackedStatusServices
        guard !services.isEmpty else {
            line("Result", "skipped — no status services tracked")
            return .skipped
        }
        let feeds = StatusService.Feed.allCases.filter { feed in services.contains { $0.feed == feed } }
        line("Feeds", feeds.map(\.incidentsURL.absoluteString).joined(separator: ", "))

        let started = Date()
        do {
            let snapshot = try await GoogleStatusClient().fetch(services: services)
            // A feed that fails while the other loads still gives a snapshot, without its services.
            let checked = Set(snapshot.checkedServiceIDs)
            let unchecked = services.filter { !checked.contains($0.id) }
            if unchecked.isEmpty {
                line("Result", "OK in \(seconds(since: started))")
            } else {
                let failedFeeds = feeds.filter { feed in unchecked.contains { $0.feed == feed } }
                line("Result", "PARTIAL after \(seconds(since: started)) — couldn't load \(failedFeeds.map(\.incidentsURL.absoluteString).joined(separator: ", "))")
                line("Not checked", unchecked.map(\.name).joined(separator: ", "))
            }
            line("Overall", snapshot.overall.label + (unchecked.isEmpty ? "" : " (checked services only)"))
            line("Headline", snapshot.headline)
            if snapshot.incidents.isEmpty {
                line("Active incidents", "none" + (unchecked.isEmpty ? "" : " on the checked services"))
            }
            for incident in snapshot.incidents {
                let services = incident.serviceNames.isEmpty ? "" : incident.serviceNames.joined(separator: ", ") + ": "
                line("[\(incident.severity.label)]", services + incident.summary)
                var details: [String] = []
                if let begin = incident.begin { details.append("began \(isoFormatter.string(from: begin))") }
                if let updated = incident.updatedAt { details.append("updated \(isoFormatter.string(from: updated))") }
                if let url = incident.url { details.append(url.absoluteString) }
                if !details.isEmpty {
                    line("", details.joined(separator: " · "))
                }
            }
            return unchecked.isEmpty ? .ok : .partial
        } catch {
            line("Result", "FAILED after \(seconds(since: started)) — \(describe(error))")
            return .failed
        }
    }
}
