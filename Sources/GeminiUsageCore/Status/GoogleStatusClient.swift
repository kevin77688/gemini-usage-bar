import Foundation

// CONTRACT (owned by the "core-logic" agent): keep every public signature unchanged; implement
// the bodies. See docs/DESIGN.md §3.4.

public enum GoogleStatusParser {
    /// Parses a Google status `incidents.json` feed (Workspace or Cloud — same schema:
    /// `[{id, begin, end, modified, external_desc, severity, status_impact, uri,
    ///    affected_products:[{id,title}], currently_affected_products?, most_recent_update:{when,status,text}, updates:[…]}]`)
    /// and returns ACTIVE incidents (end == null) affecting any of `services`.
    public static func parseIncidents(_ data: Data, feed: StatusService.Feed, services: [StatusService], now: Date) throws -> [StatusIncident] {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw UsageError.other("The Google status feed could not be read (invalid JSON).")
        }
        let list: [Any]
        if let array = json as? [Any] {
            list = array
        } else if let wrapped = CoreLogicJSON.array(CoreLogicJSON.object(json)?["incidents"]) {
            list = wrapped
        } else {
            throw UsageError.other("Unexpected Google status feed format.")
        }

        var tracked: [StatusService] = []
        for service in services where service.feed == feed && !tracked.contains(where: { $0.id == service.id }) {
            tracked.append(service)
        }
        guard !tracked.isEmpty else { return [] }

        let incidents = list.compactMap { item -> StatusIncident? in
            guard let object = item as? [String: Any] else { return nil }
            return incident(from: object, feed: feed, tracked: tracked, now: now)
        }
        return incidents.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            return (lhs.updatedAt ?? .distantPast) > (rhs.updatedAt ?? .distantPast)
        }
    }

    /// Maps `most_recent_update.status` / `status_impact` / `severity` to a severity.
    /// AVAILABLE -> operational, SERVICE_INFORMATION -> minor, SERVICE_DISRUPTION -> major,
    /// SERVICE_OUTAGE -> critical, *MAINTENANCE -> maintenance; else severity low/medium/high -> minor/major/critical.
    public static func severity(status: String?, severity: String?) -> StatusSeverity {
        statusSeverity(status) ?? levelSeverity(severity) ?? .minor
    }

    /// First meaningful line of an update text: skips "**Summary**"/"**Description**" headers,
    /// strips markdown bold and links, trims bullets.
    public static func summary(from text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        // Incident reports ("# Incident Report", "## Date/Time of the Issue", …) open with metadata or
        // boilerplate; their "## Summary" section is the meaningful part.
        if let reportSummary = StatusText.reportSummary(lines) {
            return reportSummary
        }
        for line in lines {
            if let content = StatusText.meaningfulContent(of: line) {
                return content
            }
        }
        return nil
    }

    // MARK: - Internals

    private static func incident(from object: [String: Any], feed: StatusService.Feed, tracked: [StatusService], now: Date) -> StatusIncident? {
        guard isActive(object, now: now),
              let id = CoreLogicJSON.text(object["id"]) ?? CoreLogicJSON.text(object["number"]) else { return nil }

        let productIDs = affectedProductIDs(object)
        let matched = tracked.filter { productIDs.contains($0.id) }
        guard !matched.isEmpty else { return nil }

        let update = latestUpdate(object)
        let severity = statusSeverity(CoreLogicJSON.string(update?["status"]))
            ?? statusSeverity(CoreLogicJSON.string(object["status_impact"]))
            ?? levelSeverity(CoreLogicJSON.string(object["severity"]))
            ?? .minor
        let summary = summary(from: CoreLogicJSON.string(update?["text"]))
            ?? summary(from: CoreLogicJSON.string(object["external_desc"]))
            ?? severity.label
        let begin = CoreLogicJSON.date(object["begin"])
        let updatedAt = CoreLogicJSON.date(update?["when"])
            ?? CoreLogicJSON.date(object["modified"])
            ?? CoreLogicJSON.date(update?["modified"])
            ?? CoreLogicJSON.date(object["created"])
            ?? begin

        return StatusIncident(
            id: id,
            feed: feed,
            serviceIDs: matched.map(\.id),
            serviceNames: matched.map(\.name),
            severity: severity,
            summary: summary,
            begin: begin,
            updatedAt: updatedAt,
            url: incidentURL(feed: feed, uri: CoreLogicJSON.text(object["uri"]), id: id)
        )
    }

    /// Active = `end` is null/missing (an `end` still in the future also counts as active).
    private static func isActive(_ object: [String: Any], now: Date) -> Bool {
        guard let end = object["end"], !(end is NSNull) else { return true }
        guard let text = CoreLogicJSON.string(end) else { return false }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        guard let date = CoreLogicJSON.date(text) else { return false }
        return date > now
    }

    /// `currently_affected_products` when present (even if empty), else `affected_products`.
    private static func affectedProductIDs(_ object: [String: Any]) -> Set<String> {
        if let current = CoreLogicJSON.value(object, ["currently_affected_products", "currentlyAffectedProducts"]) {
            return productIDs(in: current)
        }
        return productIDs(in: CoreLogicJSON.value(object, ["affected_products", "affectedProducts"]))
    }

    private static func productIDs(in value: Any?) -> Set<String> {
        guard let list = CoreLogicJSON.array(value) else { return [] }
        var ids = Set<String>()
        for item in list {
            if let id = CoreLogicJSON.text(CoreLogicJSON.value(CoreLogicJSON.object(item), ["id", "product_id", "productId"])) ?? CoreLogicJSON.text(item) {
                ids.insert(id)
            }
        }
        return ids
    }

    /// `most_recent_update`, else the newest entry of `updates`.
    private static func latestUpdate(_ object: [String: Any]) -> [String: Any]? {
        if let update = CoreLogicJSON.object(object["most_recent_update"]) { return update }
        let updates = (CoreLogicJSON.array(object["updates"]) ?? []).compactMap { $0 as? [String: Any] }
        return updates.max { lhs, rhs in
            (CoreLogicJSON.date(lhs["when"]) ?? .distantPast) < (CoreLogicJSON.date(rhs["when"]) ?? .distantPast)
        }
    }

    private static func statusSeverity(_ raw: String?) -> StatusSeverity? {
        guard let status = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !status.isEmpty else { return nil }
        if status.contains("MAINTENANCE") { return .maintenance }
        switch status {
        case "AVAILABLE": return .operational
        case "SERVICE_INFORMATION": return .minor
        case "SERVICE_DISRUPTION": return .major
        case "SERVICE_OUTAGE": return .critical
        default: return nil
        }
    }

    private static func levelSeverity(_ raw: String?) -> StatusSeverity? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "low": return .minor
        case "medium": return .major
        case "high": return .critical
        default: return nil
        }
    }

    /// Feed dashboard URL + `uri` ("incidents/<id>").
    private static func incidentURL(feed: StatusService.Feed, uri: String?, id: String) -> URL? {
        var path = uri ?? "incidents/\(id)"
        if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
            return URL(string: path)
        }
        while path.hasPrefix("/") { path.removeFirst() }
        return URL(string: path, relativeTo: feed.dashboardURL)?.absoluteURL
    }
}

public final class GoogleStatusClient: @unchecked Sendable {
    private let session: URLSession
    private let requestTimeout: TimeInterval

    public init(session: URLSession = .shared) {
        self.session = session
        self.requestTimeout = 15
    }

    /// Testing seam: custom per-feed timeout (the default is 15 s).
    public init(session: URLSession, requestTimeout: TimeInterval) {
        self.session = session
        self.requestTimeout = requestTimeout
    }

    /// Fetches only the feeds needed by `services` (concurrently) and merges active incidents.
    public func fetch(services: [StatusService]) async throws -> StatusSnapshot {
        let feeds = StatusService.Feed.allCases.filter { feed in services.contains { $0.feed == feed } }
        guard !feeds.isEmpty else {
            return StatusSnapshot(incidents: [], checkedServiceIDs: [], fetchedAt: Date())
        }

        let results = await withTaskGroup(of: (StatusService.Feed, Result<[StatusIncident], Error>).self) { group in
            for feed in feeds {
                group.addTask {
                    do {
                        return (feed, .success(try await self.incidents(feed: feed, services: services)))
                    } catch {
                        return (feed, .failure(error))
                    }
                }
            }
            var collected: [StatusService.Feed: Result<[StatusIncident], Error>] = [:]
            for await (feed, result) in group {
                collected[feed] = result
            }
            return collected
        }

        var incidents: [StatusIncident] = []
        var succeeded = Set<StatusService.Feed>()
        var firstError: Error?
        for feed in feeds {
            switch results[feed] {
            case .success(let list)?:
                incidents += list
                succeeded.insert(feed)
            case .failure(let error)?:
                if firstError == nil { firstError = error }
            case nil:
                break
            }
        }
        if succeeded.isEmpty {
            throw firstError ?? UsageError.other("Google status feeds unavailable.")
        }
        var checked: [String] = []
        for service in services where succeeded.contains(service.feed) && !checked.contains(service.id) {
            checked.append(service.id)
        }
        return StatusSnapshot(incidents: incidents, checkedServiceIDs: checked, fetchedAt: Date())
    }

    private func incidents(feed: StatusService.Feed, services: [StatusService]) async throws -> [StatusIncident] {
        var request = URLRequest(url: feed.incidentsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout)
        request.httpShouldHandleCookies = false // public feed: never attach Google session cookies
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, statusCode) = try await load(request)
        guard (200..<300).contains(statusCode) else {
            throw UsageError.http(statusCode)
        }
        return try GoogleStatusParser.parseIncidents(data, feed: feed, services: services, now: Date())
    }

    /// The request with a hard overall deadline (URLRequest's timeout is only an idle timeout).
    private func load(_ request: URLRequest) async throws -> (Data, Int) {
        let session = self.session
        let timeout = requestTimeout
        do {
            return try await withThrowingTaskGroup(of: (Data, Int).self) { group in
                group.addTask {
                    let (data, response) = try await session.data(for: request)
                    return (data, (response as? HTTPURLResponse)?.statusCode ?? 200)
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(max(timeout, 0.01) * 1_000_000_000))
                    throw URLError(.timedOut)
                }
                guard let first = try await group.next() else { throw URLError(.unknown) }
                group.cancelAll()
                return first
            }
        } catch let error as URLError {
            if error.code == .cancelled, Task.isCancelled { throw CancellationError() }
            throw UsageError.network(error.localizedDescription)
        }
    }
}
