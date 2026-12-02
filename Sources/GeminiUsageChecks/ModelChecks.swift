import Foundation
import GeminiUsageCore

enum ModelChecks {
    static func run(_ t: CheckRunner) {
        t.suite("Models") {
            let window = UsageWindow(id: "w", title: "Weekly", kind: .weekly, usedFraction: 0.00864372, resetsAt: nil)
            t.expectEqual(window.usedPercent, 1, "0.86% rounds to 1% like the web page")
            t.expectEqual(window.duration, 7 * 24 * 3600)
            t.expectEqual(UsageWindow(id: "x", title: "", kind: .fiveHour, usedFraction: 1.7, resetsAt: nil).usedFraction, 1, "clamped")

            t.expectEqual(GeminiPlan.from(subscriptionTier: "TIER1", attributes: nil), .pro)
            t.expectEqual(GeminiPlan.from(subscriptionTier: "TIER2", attributes: nil), .ultra)
            t.expectEqual(GeminiPlan.from(subscriptionTier: "TIER_HELIUM", attributes: nil), .other("TIER_HELIUM"))
            t.expectEqual(GeminiPlan.from(subscriptionTier: nil, attributes: GeminiAccountAttributes(isTier1ConsumerAccount: true)), .pro)
            t.expectEqual(GeminiPlan.from(subscriptionTier: nil, attributes: nil), nil)
            t.expectEqual(GeminiPlan.pro.badge, "PRO")
            t.expectEqual(GeminiPlan.other("TIER_HELIUM").badge, "HELIUM")

            let snapshot = StatusSnapshot(
                incidents: [
                    StatusIncident(id: "a", feed: .cloud, serviceIDs: ["x"], serviceNames: ["Vertex Gemini API"], severity: .minor, summary: "Minor"),
                    StatusIncident(id: "b", feed: .workspace, serviceIDs: ["y"], serviceNames: ["Gemini app"], severity: .critical, summary: "Down"),
                ],
                checkedServiceIDs: ["x", "y"],
                fetchedAt: Date()
            )
            t.expectEqual(snapshot.overall, .critical)
            t.expectEqual(snapshot.incidents.first?.id, "b", "worst first")
            t.expectEqual(snapshot.headline, "Gemini app: Down")
            t.expectEqual(StatusSnapshot(incidents: [], checkedServiceIDs: [], fetchedAt: Date()).overall, .operational)
        }
    }
}
