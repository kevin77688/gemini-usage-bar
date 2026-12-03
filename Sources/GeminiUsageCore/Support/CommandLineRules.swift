import Foundation

/// The command line's grammar (DESIGN §4.5), free of AppKit so every action/modifier combination
/// can be checked. The app's `CommandLineInterface` runs what `request(for:)` decides.
public enum CommandLineRules {
    /// Options that do something; at most one per invocation.
    public enum Action: String, CaseIterable, Sendable {
        case version = "--version"
        case renderPreview = "--render-preview"
        case renderIcons = "--render-icons"
        case diagnose = "--diagnose"
        case listBrowsers = "--list-browsers"

        /// Takes a value (`--render-preview <png>`, `--diagnose [target]`), also as `--option=value`.
        public var takesValue: Bool {
            switch self {
            case .renderPreview, .renderIcons, .diagnose: return true
            case .version, .listBrowsers: return false
            }
        }
    }

    /// Options that only change an action.
    public enum Modifier: String, CaseIterable, Sendable {
        case state = "--state"
        case dark = "--dark"

        /// The actions it belongs to.
        public var actions: [Action] {
            switch self {
            case .state: return [.renderPreview]
            case .dark: return [.renderPreview, .renderIcons]
            }
        }

        public var takesValue: Bool { self == .state }

        /// "--render-preview or --render-icons"
        public var actionList: String {
            actions.map(\.rawValue).joined(separator: " or ")
        }
    }

    public enum Request: Equatable, Sendable {
        case help
        /// No option of ours: launch the menu bar app.
        case launch
        case run(Action)
        /// Exit 2 with this message.
        case invalid(String)
    }

    /// What `args` (without the executable path) ask for. Single-dash arguments (Finder's
    /// `-psn_…`, `-NSDocumentRevisionsDebugMode YES`, `-AppleLanguages …`) are the system's and
    /// launch the app; every "--" argument has to be one of ours, used where it belongs: an
    /// unknown option, a second action, a repeated option, a value on a flag that takes none, or
    /// a modifier without its action (or with another one) is invalid instead of launching the
    /// menu bar app, which a script would wait on forever.
    public static func request(for args: [String]) -> Request {
        if args.contains("--help") || args.contains("-h") {
            return .help
        }
        let options = args.filter { $0.hasPrefix("--") }
        let known = Set(Action.allCases.map(\.rawValue) + Modifier.allCases.map(\.rawValue) + ["--help"])
        if let unknown = options.first(where: { !known.contains(optionName($0)) }) {
            return .invalid("Unknown option \(optionName(unknown)). Run --help for usage.")
        }
        var seen = Set<String>()
        var actions: [Action] = []
        var modifiers: [Modifier] = []
        for option in options {
            let name = optionName(option)
            let hasInlineValue = option.count > name.count
            if let action = Action(rawValue: name) {
                guard action.takesValue || !hasInlineValue else { return unexpected(option) }
                actions.append(action)
            } else if let modifier = Modifier(rawValue: name) {
                guard modifier.takesValue || !hasInlineValue else { return unexpected(option) }
                modifiers.append(modifier)
            } else {
                // "--help=x": not the plain flag handled above.
                return unexpected(option)
            }
            guard seen.insert(name).inserted else {
                return .invalid("\(name) was given more than once. Run --help for usage.")
            }
        }
        if actions.count > 1 {
            return .invalid("\(actions[0].rawValue) and \(actions[1].rawValue) can't be used together. Run --help for usage.")
        }
        let action = actions.first
        for modifier in modifiers where !(action.map(modifier.actions.contains) ?? false) {
            let context = action.map { "doesn't work with \($0.rawValue); it " } ?? ""
            return .invalid("\(modifier.rawValue) \(context)only works with \(modifier.actionList). Run --help for usage.")
        }
        return action.map(Request.run) ?? .launch
    }

    /// "--state" for "--state=error".
    public static func optionName(_ argument: String) -> String {
        String(argument.prefix { $0 != "=" })
    }

    /// The value of `--flag value` or `--flag=value`; nil when the flag is absent or has no value
    /// (the next argument is another option).
    public static func value(of flag: String, in args: [String]) -> String? {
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

    /// `--diagnose` never prints the account e-mail in full: "k•••@example.com".
    public static func maskedEmail(_ email: String) -> String {
        guard let at = email.firstIndex(of: "@"), let first = email.first, first != "@" else { return "(hidden)" }
        return "\(first)•••\(email[at...])"
    }

    /// `--list-browsers` rows: id, display name, "(needs Full Disk Access)" for flagged profiles
    /// and "← selected" for the saved choice (`BrowserProfile.listedID`, so a saved Firefox
    /// default-profile placeholder marks the profile it reads). A saved profile that privacy
    /// protection hides (`BrowserProfile.lookup` resolves it, flagged, but no row lists it) gets
    /// a row of its own after its browser's rows, so the output still shows what is selected.
    public static func browserListLines(_ profiles: [BrowserProfile], selectedID: String?) -> [String] {
        var rows = profiles
        var selectedRow = selectedID.flatMap { BrowserProfile.listedID(forSelection: $0, in: profiles) }
        if selectedRow == nil, let selectedID,
           let hidden = BrowserProfile.lookup(selectedID, in: profiles), hidden.needsFullDiskAccess,
           let last = rows.lastIndex(where: { $0.browser == hidden.browser }) {
            rows.insert(hidden, at: last + 1)
            selectedRow = hidden.id
        }
        let width = (rows.map(\.id.count).max() ?? 0) + 2
        return rows.map { profile in
            var line = "  " + profile.id.padding(toLength: width, withPad: " ", startingAt: 0) + profile.displayName
            if profile.needsFullDiskAccess { line += "  " + BrowserProfile.fullDiskAccessNote }
            if profile.id == selectedRow { line += "  ← selected" }
            return line
        }
    }

    // MARK: - Whose permissions a command has

    // macOS attributes file access to the app responsible for a process. Run from a terminal, the
    // CLI has that terminal app's privacy permissions (Full Disk Access), not GeminiUsageBar's;
    // opened through LaunchServices (`open -a`, whose child launchd starts), it has the app's own.

    /// A command that runs GeminiUsageBar with `arguments` through LaunchServices, so with the
    /// app's own permissions, and prints its output: `open -W` waits for the run to end, and the
    /// output goes to a file in the user's private temporary folder (`$TMPDIR`, mode 0700).
    /// - Parameters:
    ///   - appPath: the GeminiUsageBar.app to open.
    ///   - outputName: the output file's name inside `$TMPDIR`.
    public static func launchServicesCommand(appPath: String, arguments: String, outputName: String) -> String {
        let output = "\"$TMPDIR/\(outputName)\""
        return "open -W -n --stdout \(output) -a \(shellQuoted(appPath)) --args \(arguments) && cat \(output)"
    }

    /// Extra `--diagnose` lines for browser cookies that failed with `permissionDenied`.
    /// - Parameters:
    ///   - appPath: the GeminiUsageBar.app to suggest in the `open` command.
    ///   - launchedByLaunchServices: this run already had the app's own permissions (its parent
    ///     is launchd, as after `open`), so the error's advice is about the app itself.
    public static func fullDiskAccessDiagnoseHint(appPath: String, launchedByLaunchServices: Bool) -> [String] {
        if launchedByLaunchServices {
            return ["(This run had GeminiUsageBar's own permissions: the advice above is about the app itself.)"]
        }
        return [
            "Run from a terminal, this command has that terminal app's permissions, not GeminiUsageBar's.",
            "To check with the app's own permissions, run:",
            "  " + launchServicesCommand(appPath: appPath, arguments: "--diagnose gemini", outputName: "gub-diagnose.txt"),
        ]
    }

    /// Lines printed after the `--list-browsers` rows when run from a terminal, whose permissions
    /// decide what the marks say (none when the run already had the app's own permissions).
    public static func browserListFootnote(appPath: String, launchedByLaunchServices: Bool) -> [String] {
        guard !launchedByLaunchServices else { return [] }
        return [
            "",
            "Run from a terminal, the marks show what that terminal app may read, not GeminiUsageBar.",
            "For the app's own view, run:",
            "  " + launchServicesCommand(appPath: appPath, arguments: "--list-browsers", outputName: "gub-browsers.txt"),
        ]
    }

    /// `path` as one shell word: unchanged when it holds only safe characters, else single-quoted.
    static func shellQuoted(_ path: String) -> String {
        let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789/._-+@%:,")
        if !path.isEmpty, path.allSatisfy(safe.contains) { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func unexpected(_ argument: String) -> Request {
        .invalid("Unexpected argument \(argument). Run --help for usage.")
    }
}
