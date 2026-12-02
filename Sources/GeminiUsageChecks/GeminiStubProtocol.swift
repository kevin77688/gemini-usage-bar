import Foundation

// Owned by the "core-gemini" agent: test helpers for GeminiChecks (stubbed HTTP + async bridge).

/// Canned HTTP response served by `GeminiStubURLProtocol`.
struct GeminiStubResponse {
    var status: Int = 200
    var headers: [String: String] = [:]
    var body = Data()
    var error: URLError?

    static func json(_ text: String, status: Int = 200) -> GeminiStubResponse {
        GeminiStubResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(text.utf8))
    }

    static func html(_ text: String, status: Int = 200) -> GeminiStubResponse {
        GeminiStubResponse(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(text.utf8))
    }

    static func redirect(to location: String, status: Int = 302) -> GeminiStubResponse {
        GeminiStubResponse(status: status, headers: ["Location": location, "Content-Type": "text/html; charset=utf-8"], body: Data("<html><body>Moved</body></html>".utf8))
    }

    static func failure(_ code: URLError.Code) -> GeminiStubResponse {
        GeminiStubResponse(error: URLError(code))
    }
}

/// URL loading stub, registered only on sessions from `makeSession()` (never globally).
/// Records every request it receives and answers with the installed handler.
final class GeminiStubURLProtocol: URLProtocol {
    private static let state = GeminiStubState()

    /// Installs `handler` and clears the recorded requests.
    static func reset(_ handler: @escaping @Sendable (URLRequest) -> GeminiStubResponse) {
        state.reset(handler)
    }

    static var recordedRequests: [URLRequest] {
        state.requests
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GeminiStubURLProtocol.self]
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let stub = Self.state.respond(to: request)
        guard let client else { return }
        if let error = stub.error {
            client.urlProtocol(self, didFailWithError: error)
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)
        else {
            client.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if (300..<400).contains(stub.status),
           let location = stub.headers["Location"],
           let target = URL(string: location, relativeTo: url)?.absoluteURL {
            // Mirrors CFNetwork: the session asks the task delegate; if it refuses, the 3xx response
            // below is delivered as the payload. (If it follows, these calls are ignored.)
            client.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: stub.body)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class GeminiStubState: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (URLRequest) -> GeminiStubResponse)?
    private var recorded: [URLRequest] = []

    func reset(_ handler: @escaping @Sendable (URLRequest) -> GeminiStubResponse) {
        lock.withLock {
            self.handler = handler
            recorded = []
        }
    }

    var requests: [URLRequest] {
        lock.withLock { recorded }
    }

    func respond(to request: URLRequest) -> GeminiStubResponse {
        let handler: (@Sendable (URLRequest) -> GeminiStubResponse)? = lock.withLock {
            recorded.append(request)
            return self.handler
        }
        return handler?(request) ?? GeminiStubResponse(status: 599)
    }
}

/// Bridges the synchronous checks to async APIs.
///
/// The operation runs on a detached task (global concurrency pool) while the calling thread waits
/// on a semaphore. Nothing involved needs the main thread: URLSession delivers task-delegate
/// callbacks on its own delegate queue and the stub protocol runs on the URL-loading thread, so
/// blocking the main thread here cannot deadlock. A timeout turns a hang into a failed check.
enum GeminiAsync {
    struct TimedOut: Error, CustomStringConvertible {
        var description: String { "async operation timed out" }
    }

    static func run<T: Sendable>(timeout: TimeInterval = 20, _ operation: @escaping @Sendable () async throws -> T) -> Result<T, Error> {
        let box = GeminiResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let result: Result<T, Error>
            do {
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            box.set(result)
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success, let result = box.get() else {
            return .failure(TimedOut())
        }
        return result
    }
}

private final class GeminiResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<T, Error>?

    func set(_ result: Result<T, Error>) {
        lock.withLock { value = result }
    }

    func get() -> Result<T, Error>? {
        lock.withLock { value }
    }
}
