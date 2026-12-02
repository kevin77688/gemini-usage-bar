import GeminiUsageCore
import SwiftUI

/// Google service status for the tracked Gemini services: a compact dot + headline that expands
/// into the active incidents, plus links to the three status pages.
struct StatusSectionView: View {
    let status: StatusSnapshot?
    let statusError: String?
    let severity: StatusSeverity
    let trackedServices: [StatusService]
    let now: Date
    @Binding var isExpanded: Bool
    let openURL: (URL) -> Void

    private var incidents: [StatusIncident] { status?.incidents ?? [] }
    private var hasIncidents: Bool { !incidents.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .padding(.top, 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.caption)
                        .foregroundStyle(hasIncidents ? Color.primary : Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if let contextLine {
                        contextText(contextLine)
                            .font(.system(size: 10))
                            .foregroundStyle(Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if hasIncidents {
                    Button {
                        isExpanded.toggle()
                    } label: {
                        HStack(spacing: 2) {
                            Text(isExpanded ? "Hide" : "Details")
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .font(.caption2)
                    }
                    .buttonStyle(LinkButtonStyle())
                    .fixedSize()
                    .padding(.top, 1)
                }
            }

            if hasIncidents && isExpanded {
                incidentsPanel
            }

            statusLinks
        }
    }

    // MARK: Header

    private var dotColor: Color {
        if hasIncidents { return .status(severity) }
        if trackedServices.isEmpty { return Color.secondary.opacity(0.5) }
        if status == nil { return statusError == nil ? Color.secondary.opacity(0.5) : .orange }
        return .status(severity)
    }

    private var headline: String {
        if hasIncidents, let status { return status.headline }
        if trackedServices.isEmpty { return "No Gemini services tracked" }
        if let status { return status.headline }
        if statusError != nil { return "Couldn't check Google service status" }
        return "Checking Google service status…"
    }

    private var contextLine: String? {
        if !hasIncidents && trackedServices.isEmpty {
            return "Pick services in Settings → Status services."
        }
        guard let status else { return statusError }
        let checked = "checked \(RelativeTime.ago(status.fetchedAt, now: now))"
        if hasIncidents {
            let count = incidents.count
            return (count == 1 ? "1 active incident" : "\(count) active incidents") + " · \(checked)"
        }
        let names = trackedServices.map(\.name)
        let shown = names.prefix(3).joined(separator: ", ")
        return "Tracks \(shown)" + (names.count > 3 ? " +\(names.count - 3)" : "") + " · \(checked)"
    }

    /// A check that failed while earlier results stay on screen: a feed that didn't load
    /// ("Couldn't check Vertex Gemini API.") or the whole poll.
    private var failedCheckNote: String? {
        guard status != nil, !trackedServices.isEmpty, let statusError, !statusError.isEmpty else { return nil }
        return statusError
    }

    /// The context line, with the failed-check note in orange (without it the headline above
    /// would claim more than was checked).
    private func contextText(_ line: String) -> Text {
        guard let note = failedCheckNote else { return Text(verbatim: line) }
        return Text("\(Text(verbatim: line)) · \(Text(verbatim: note).foregroundStyle(Color.orange))")
    }

    // MARK: Incidents

    private var incidentsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(incidents) { incident in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        SeverityBadge(severity: incident.severity)
                        if let updated = incident.updatedAt ?? incident.begin {
                            Text(UsageFormatting.updatedDescription(updated, now: now))
                                .font(.caption2)
                                .foregroundStyle(Color.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    if !incident.serviceNames.isEmpty {
                        Text(incident.serviceNames.joined(separator: ", "))
                            .font(.system(size: 12, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !incident.summary.isEmpty {
                        Text(incident.summary)
                            .font(.caption)
                            .foregroundStyle(Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        openURL(incident.url ?? incident.feed.dashboardURL)
                    } label: {
                        HStack(spacing: 2) {
                            Text("View incident")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 7, weight: .semibold))
                        }
                        .font(.caption2)
                    }
                    .buttonStyle(LinkButtonStyle())
                    .fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.status(severity).opacity(0.1))
        )
    }

    // MARK: Links

    private var statusLinks: some View {
        HStack(spacing: 5) {
            Text("Status pages:")
                .foregroundStyle(Color.secondaryText)
            link("Workspace", AppLinks.workspaceStatus)
            separator
            link("Cloud", AppLinks.cloudStatus)
            separator
            link("AI Studio", AppLinks.aiStudioStatus)
        }
        // Regular weight: macOS's .caption2 is medium, which made this line louder than the
        // headline it belongs to.
        .font(.system(size: 10))
        .padding(.leading, 14)
    }

    private var separator: some View {
        Text("·").foregroundStyle(Color.secondaryText)
    }

    private func link(_ title: String, _ url: URL) -> some View {
        Button(title) { openURL(url) }
            .buttonStyle(LinkButtonStyle())
            .fixedSize()
            .help(url.absoluteString)
    }
}
