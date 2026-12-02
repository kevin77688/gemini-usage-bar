import Foundation

public enum StatusSeverity: Int, Codable, Comparable, Hashable, Sendable, CaseIterable {
    case operational = 0
    case maintenance = 1
    case minor = 2
    case major = 3
    case critical = 4

    public static func < (lhs: StatusSeverity, rhs: StatusSeverity) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .operational: return "Operational"
        case .maintenance: return "Maintenance"
        case .minor: return "Service information"
        case .major: return "Service disruption"
        case .critical: return "Service outage"
        }
    }
}

/// A Google product on one of Google's public status dashboards.
public struct StatusService: Codable, Hashable, Sendable, Identifiable {
    public enum Feed: String, Codable, Hashable, Sendable, CaseIterable {
        /// Google Workspace Status Dashboard (consumer Gemini app lives here).
        case workspace
        /// Google Cloud Service Health (Vertex Gemini API, Code Assist, ...).
        case cloud

        public var incidentsURL: URL {
            switch self {
            case .workspace: return URL(string: "https://www.google.com/appsstatus/dashboard/incidents.json")!
            case .cloud: return URL(string: "https://status.cloud.google.com/incidents.json")!
            }
        }

        /// Base for links; incidents carry a relative `uri` like "incidents/abc123".
        public var dashboardURL: URL {
            switch self {
            case .workspace: return URL(string: "https://www.google.com/appsstatus/dashboard/")!
            case .cloud: return URL(string: "https://status.cloud.google.com/")!
            }
        }
    }

    /// Product id as used in the feed's `affected_products[].id`.
    public var id: String
    public var name: String
    public var feed: Feed
    public var defaultEnabled: Bool

    public init(id: String, name: String, feed: Feed, defaultEnabled: Bool) {
        self.id = id
        self.name = name
        self.feed = feed
        self.defaultEnabled = defaultEnabled
    }

    /// Product ids verified against products.json of both dashboards (Dec 2026).
    public static let catalog: [StatusService] = [
        StatusService(id: "npdyhgECDJ6tB66MxXyo", name: "Gemini app", feed: .workspace, defaultEnabled: true),
        StatusService(id: "sqTm5ZmzCmb66kvyzcNS", name: "Gemini Notebook", feed: .workspace, defaultEnabled: false),
        StatusService(id: "Z0FZJAMvEB4j3NbCJs6B", name: "Vertex Gemini API", feed: .cloud, defaultEnabled: true),
        StatusService(id: "deUeOEPYanfJ9w8cpyBJ", name: "Gemini Code Assist", feed: .cloud, defaultEnabled: false),
        StatusService(id: "cxUh24jPxEXgyRlaVhuk", name: "Gemini Enterprise", feed: .cloud, defaultEnabled: false),
        StatusService(id: "p5rCvyraXdeC6HFE8XJJ", name: "Vertex Veo API", feed: .cloud, defaultEnabled: false),
        StatusService(id: "zeBmbgdSyHGTvPAiXwVS", name: "Vertex Imagen API", feed: .cloud, defaultEnabled: false),
    ]

    public static var defaultEnabledIDs: Set<String> {
        Set(catalog.filter(\.defaultEnabled).map(\.id))
    }

    /// AI Studio has no machine-readable feed; linked from the UI only.
    public static let aiStudioStatusURL = URL(string: "https://aistudio.google.com/status")!
}

public struct StatusIncident: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var feed: StatusService.Feed
    /// Tracked services this incident affects (subset of the catalog).
    public var serviceIDs: [String]
    public var serviceNames: [String]
    public var severity: StatusSeverity
    /// First meaningful line of the latest update, markdown stripped.
    public var summary: String
    public var begin: Date?
    public var updatedAt: Date?
    public var url: URL?

    public init(
        id: String,
        feed: StatusService.Feed,
        serviceIDs: [String],
        serviceNames: [String],
        severity: StatusSeverity,
        summary: String,
        begin: Date? = nil,
        updatedAt: Date? = nil,
        url: URL? = nil
    ) {
        self.id = id
        self.feed = feed
        self.serviceIDs = serviceIDs
        self.serviceNames = serviceNames
        self.severity = severity
        self.summary = summary
        self.begin = begin
        self.updatedAt = updatedAt
        self.url = url
    }
}

public struct StatusSnapshot: Codable, Equatable, Sendable {
    /// Active (unresolved) incidents affecting tracked services, worst first.
    public var incidents: [StatusIncident]
    public var checkedServiceIDs: [String]
    public var fetchedAt: Date

    public init(incidents: [StatusIncident], checkedServiceIDs: [String], fetchedAt: Date) {
        self.incidents = incidents.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            return (lhs.updatedAt ?? .distantPast) > (rhs.updatedAt ?? .distantPast)
        }
        self.checkedServiceIDs = checkedServiceIDs
        self.fetchedAt = fetchedAt
    }

    public var overall: StatusSeverity { incidents.map(\.severity).max() ?? .operational }

    public var headline: String {
        guard let worst = incidents.first else { return "All tracked Gemini services operational" }
        let names = worst.serviceNames.joined(separator: ", ")
        return names.isEmpty ? worst.summary : "\(names): \(worst.summary)"
    }
}
