import Foundation

// CONTRACT (owned by the "core-logic" agent): keep every public signature unchanged; implement
// the bodies. See docs/DESIGN.md §3.4.

public enum GoogleStatusParser {
    /// Parses a Google status `incidents.json` feed (Workspace or Cloud — same schema:
    /// `[{id, begin, end, modified, external_desc, severity, status_impact, uri,
    ///    affected_products:[{id,title}], currently_affected_products?, most_recent_update:{when,status,text}, updates:[…]}]`)
    /// and returns ACTIVE incidents (end == null) affecting any of `services`.
    public static func parseIncidents(_ data: Data, feed: StatusService.Feed, services: [StatusService], now: Date) throws -> [StatusIncident] {
        []
    }

    /// Maps `most_recent_update.status` / `status_impact` / `severity` to a severity.
    /// AVAILABLE -> operational, SERVICE_INFORMATION -> minor, SERVICE_DISRUPTION -> major,
    /// SERVICE_OUTAGE -> critical, *MAINTENANCE -> maintenance; else severity low/medium/high -> minor/major/critical.
    public static func severity(status: String?, severity: String?) -> StatusSeverity {
        .minor
    }

    /// First meaningful line of an update text: skips "**Summary**"/"**Description**" headers,
    /// strips markdown bold and links, trims bullets.
    public static func summary(from text: String?) -> String? {
        nil
    }
}

public final class GoogleStatusClient: @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Fetches only the feeds needed by `services` (concurrently) and merges active incidents.
    public func fetch(services: [StatusService]) async throws -> StatusSnapshot {
        _ = session
        return StatusSnapshot(incidents: [], checkedServiceIDs: services.map(\.id), fetchedAt: Date())
    }
}
