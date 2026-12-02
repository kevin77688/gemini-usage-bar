import Foundation

/// Minimal assertion harness (XCTest / swift-testing are unavailable with Command Line Tools only).
final class CheckRunner {
    private(set) var passed = 0
    private(set) var failures: [String] = []
    private var suite = ""

    func suite(_ name: String, _ body: () throws -> Void) {
        suite = name
        print("▸ \(name)")
        do {
            try body()
        } catch {
            fail("threw \(error)", file: #fileID, line: #line)
        }
    }

    func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "", file: String = #fileID, line: Int = #line) {
        if condition() {
            passed += 1
        } else {
            fail(message().isEmpty ? "expectation failed" : message(), file: file, line: line)
        }
    }

    func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: @autoclosure () -> String = "", file: String = #fileID, line: Int = #line) {
        if actual == expected {
            passed += 1
        } else {
            let note = message().isEmpty ? "" : " — \(message())"
            fail("expected \(expected), got \(actual)\(note)", file: file, line: line)
        }
    }

    func expectClose(_ actual: Double?, _ expected: Double, tolerance: Double = 1e-9, _ message: @autoclosure () -> String = "", file: String = #fileID, line: Int = #line) {
        guard let actual else {
            fail("expected ~\(expected), got nil \(message())", file: file, line: line)
            return
        }
        expect(abs(actual - expected) <= tolerance, "expected ~\(expected), got \(actual) \(message())", file: file, line: line)
    }

    /// Asserts `body` throws an error satisfying `predicate`.
    func expectThrows(_ message: String = "", file: String = #fileID, line: Int = #line, _ body: () throws -> Void, where predicate: (Error) -> Bool = { _ in true }) {
        do {
            try body()
            fail("expected an error \(message)", file: file, line: line)
        } catch {
            expect(predicate(error), "unexpected error \(error) \(message)", file: file, line: line)
        }
    }

    private func fail(_ message: String, file: String, line: Int) {
        let text = "[\(suite)] \(file):\(line): \(message)"
        failures.append(text)
        print("  ✗ \(text)")
    }

    func finish() -> Int32 {
        print("")
        if failures.isEmpty {
            print("✅ \(passed) checks passed")
            return 0
        }
        print("❌ \(failures.count) failed, \(passed) passed")
        return 1
    }
}

/// ISO-8601 helper for fixtures.
func iso(_ string: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: string) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: string)!
}
