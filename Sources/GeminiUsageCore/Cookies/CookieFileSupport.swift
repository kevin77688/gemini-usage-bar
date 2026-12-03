import Darwin
import Foundation

/// Keeps cookies whose domain equals one of the suffixes or ends with ".<suffix>"
/// ("google.com" keeps ".google.com", "gemini.google.com"; not "notgoogle.com").
struct CookieDomainFilter: Sendable {
    let suffixes: [String]

    init(_ raw: [String]) {
        suffixes = raw.compactMap { suffix in
            let normalized = CookieMatching.normalizedDomain(suffix)
            return normalized.isEmpty ? nil : normalized
        }
    }

    var isEmpty: Bool { suffixes.isEmpty }

    func matches(_ domain: String) -> Bool {
        let normalized = CookieMatching.normalizedDomain(domain)
        guard !normalized.isEmpty else { return false }
        return suffixes.contains { normalized == $0 || normalized.hasSuffix("." + $0) }
    }
}

/// Private, short-lived copies of cookie databases that browsers keep locked.
enum CookieDatabaseSnapshot {
    /// Copies `database` plus its `-shm` and `-wal` siblings (in that order, which keeps the copy
    /// consistent while the browser appends to the log) into a fresh 0700 directory under
    /// `temporaryRoot`, runs `body` with the copied database URL and always deletes the directory.
    static func withPrivateCopy<T>(
        of database: URL,
        temporaryRoot: URL,
        browserName: String,
        _ body: (URL) throws -> T
    ) throws -> T {
        let fileManager = FileManager.default
        let directory = try makePrivateDirectory(in: temporaryRoot)
        defer { try? fileManager.removeItem(at: directory) }

        let copy = directory.appendingPathComponent(database.lastPathComponent, isDirectory: false)
        do {
            try fileManager.copyItem(at: database, to: copy)
        } catch {
            if CookieFileErrors.isPermissionError(error) {
                throw CookieFileErrors.fullDiskAccessDenied(reading: "\(browserName)'s cookie file")
            }
            if CookieFileErrors.isMissingFile(error) {
                throw UsageError.other("\(browserName)'s cookie database disappeared while reading it. Try again.")
            }
            throw UsageError.other("Couldn't copy \(browserName)'s cookie database.")
        }
        _ = chmod(copy.path, 0o600)
        for suffix in ["-shm", "-wal"] {
            let source = URL(fileURLWithPath: database.path + suffix)
            guard fileManager.fileExists(atPath: source.path) else { continue }
            let target = URL(fileURLWithPath: copy.path + suffix)
            do {
                try fileManager.copyItem(at: source, to: target)
                // Copies keep the source mode; SQLite must be able to update the -shm read marks.
                _ = chmod(target.path, 0o600)
            } catch {
                // A sidecar that vanished mid-copy (checkpoint) is fine; SQLite rebuilds from what is there.
                try? fileManager.removeItem(at: target)
            }
        }
        return try body(copy)
    }

    static let directoryPrefix = "GeminiUsageBar-cookies-"

    /// Creates `<root>/GeminiUsageBar-cookies-<UUID>` with mode 0700.
    static func makePrivateDirectory(in root: URL) throws -> URL {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: root.path) {
            try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        }
        removeStaleCopies(in: root)
        let directory = root.appendingPathComponent(directoryPrefix + UUID().uuidString, isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else {
            throw UsageError.other("Couldn't create a private temporary folder for reading browser cookies.")
        }
        // mkdir honours the umask; make the mode explicit.
        _ = chmod(directory.path, 0o700)
        return directory
    }

    /// Deletes copies left behind by a process that died mid-read (older than `age`, so a
    /// concurrent read is never disturbed).
    static func removeStaleCopies(in root: URL, olderThan age: TimeInterval = 600) {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for entry in entries where entry.lastPathComponent.hasPrefix(directoryPrefix) {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff {
                try? fileManager.removeItem(at: entry)
            }
        }
    }
}

enum CookieFileErrors {
    /// Appended to the Full Disk Access advice: a rebuilt or updated (re-signed) app no longer
    /// matches the existing grant, although System Settings still shows it switched on.
    static let fullDiskAccessRegrantHint =
        "If it's already on (for example after updating the app), remove GeminiUsageBar from the list and add it again."

    /// Where Full Disk Access is switched on, worded the same everywhere (errors, Settings, setup
    /// card, CLI).
    static let fullDiskAccessPane = "System Settings → Privacy & Security → Full Disk Access"

    /// macOS privacy protection (Full Disk Access) keeps `subject` ("Firefox's profiles") from
    /// GeminiUsageBar. macOS 27 protects every browser's data folder this way (Safari's on every
    /// macOS), and only Full Disk Access, which the user switches on in System Settings, lifts it.
    static func fullDiskAccessDenied(reading subject: String) -> UsageError {
        .permissionDenied(
            "GeminiUsageBar can't read \(subject). Switch GeminiUsageBar on in \(fullDiskAccessPane). "
                + fullDiskAccessRegrantHint
        )
    }

    static func isPermissionError(_ error: Error) -> Bool {
        posixCode(of: error).map { $0 == EPERM || $0 == EACCES }
            ?? ((error as NSError).domain == NSCocoaErrorDomain && (error as NSError).code == NSFileReadNoPermissionError)
    }

    static func isMissingFile(_ error: Error) -> Bool {
        if let code = posixCode(of: error) { return code == ENOENT }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain
            && (nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError)
    }

    /// The POSIX errno behind a Foundation file error, if any.
    static func posixCode(of error: Error) -> Int32? {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain { return Int32(nsError.code) }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return posixCode(of: underlying)
        }
        return nil
    }

    /// `stat` outcome that distinguishes "missing" from "present but protected by privacy settings"
    /// without opening (or prompting for) the file.
    enum Presence {
        case present
        case protected
        case missing
    }

    static func presence(of url: URL) -> Presence {
        var info = stat()
        if stat(url.path, &info) == 0 { return .present }
        let code = errno
        return (code == EPERM || code == EACCES) ? .protected : .missing
    }

    /// Whether a folder can be listed or a file read: opens `url` read-only (non-blocking, so a
    /// FIFO can't stall it) and closes it again, reading nothing.
    /// `.protected` on EPERM/EACCES: privacy protection such as macOS 27's for other apps' data
    /// folders, which `stat` alone doesn't always reveal, or plain file modes. `.missing` on
    /// ENOENT and every other failure.
    ///
    /// Never prompts: the protection of browser data folders doesn't allow prompting, and Full
    /// Disk Access is only ever switched on by the user in System Settings.
    static func readability(of url: URL) -> Presence {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY)
        if descriptor >= 0 {
            close(descriptor)
            return .present
        }
        let code = errno
        return (code == EPERM || code == EACCES) ? .protected : .missing
    }
}
