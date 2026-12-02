import Foundation

/// `agy -p /usage --output-format json` output captured from agy 1.5.6 on 2026-12-02 (real, unmodified).
enum AntigravityFixtures {
    static let usageFresh = #"""
    {"conversation_id":"","status":"SUCCESS","response":"Gemini Models\tWeekly Limit Remaining\t100%\t2026-12-09T08:18:31Z\nGemini Models\tFive Hour Limit Remaining\t100%\t2026-12-02T13:18:31Z\nClaude and GPT models\tWeekly Limit Remaining\t100%\t1970-01-01T00:00:00Z\nClaude and GPT models\tFive Hour Limit Remaining\t100%\t1970-01-01T00:00:00Z\n","duration_seconds":0,"num_turns":0,"usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0},"command":{"name":"usage","data":{"description":"Within each group, models share a weekly limit and a 5-hour limit. Quota is consumed proportionally to the cost of the tokens. Thus, limits will last longer with shorter tasks or using more cost-effective models. The 5-hour limit smooths out aggregate demand to fairly distribute global capacity across all users, while your weekly limit is tied directly to your individual tier.","groups":[{"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen, Orchestrator (Neon), Orchestrator (Carbon), Orchestrator (Argon)","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"2026-12-09T08:18:31Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"2026-12-02T13:18:31Z"}]},{"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
    """#

    /// Synthetic: partially used windows (fractions as doubles), camelCase keys tolerated.
    static let usagePartial = #"""
    {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remainingFraction":0.91,"resetTime":"2026-12-09T08:18:31Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.265,"reset_time":"2026-12-02T13:18:31Z"}]}]}}}
    """#

    /// Synthetic: only the tab-separated `response` text (no structured command data).
    static let usageTextOnly = #"""
    {"status":"SUCCESS","response":"Gemini Models\tWeekly Limit Remaining\t73%\t2026-12-09T08:18:31Z\nGemini Models\tFive Hour Limit Remaining\t40%\t2026-12-02T13:18:31Z\n"}
    """#

    /// Synthetic: CLI reported a failure.
    static let usageError = #"""
    {"status":"ERROR","response":"You are not signed in. Run agy and sign in with Google.","command":{"name":"usage"}}
    """#
}
