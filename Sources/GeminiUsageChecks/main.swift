import Foundation

// Fixture-based checks for GeminiUsageCore. Run: `swift run GeminiUsageChecks`
let runner = CheckRunner()
ModelChecks.run(runner)
GeminiChecks.run(runner)
CookieChecks.run(runner)
CoreLogicChecks.run(runner)
AppLogicChecks.run(runner)
exit(runner.finish())
