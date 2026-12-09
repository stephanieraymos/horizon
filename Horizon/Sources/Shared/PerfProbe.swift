#if DEBUG
import Foundation
import os

/// DEBUG-only request counter, for measuring duplicate loads at launch and on
/// foreground (horizon#2). Every call site is itself inside `#if DEBUG`, so a
/// Release build carries none of this. Copied from Orbit's `PerfProbe`.
///
/// Two kinds of counter:
/// - `load.<store>` / `join.load.<store>` / `skip.load.<store>` — from
///   `LoadFlight` and the freshness gates: a load sent, a caller that rode one
///   already in flight, a load a gate declined.
/// - `req <METHOD> <path>` — every HTTP request the Supabase client actually put
///   on the wire, counted by `PerfProbe.session`'s delegate. This is the number
///   that matters; the load counters explain where it came from.
///
/// Launch with `-horizonPerfDump YES` to dump ~10s after launch and 5s after
/// every foreground. The table goes to os_log (subsystem
/// com.stephanieraymos.horizon, category PerfProbe), stdout, and
/// `NSTemporaryDirectory()/perfprobe.txt`.
@MainActor
enum PerfProbe {
    static let isEnabled = UserDefaults.standard.bool(forKey: "horizonPerfDump")

    private static var counts: [String: Int] = [:]
    private static let startedAt = Date()
    private static let log = Logger(subsystem: "com.stephanieraymos.horizon", category: "PerfProbe")

    static func hit(_ label: String) {
        counts[label, default: 0] += 1
    }

    static func count(_ label: String) -> Int { counts[label] ?? 0 }

    /// Tests only.
    static func reset() { counts = [:] }

    /// The counters as a table, busiest first, with the total requests sent.
    static func table(reason: String) -> String {
        let since = Int(Date().timeIntervalSince(startedAt))
        let requests = counts.filter { $0.key.hasPrefix("req ") }.values.reduce(0, +)
        var lines = ["PerfProbe — \(reason) — \(since)s after launch — \(requests) requests"]
        let rows = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        let width = rows.map(\.key.count).max() ?? 0
        for (label, n) in rows {
            lines.append(label.padding(toLength: width, withPad: " ", startingAt: 0) + "  \(n)")
        }
        if rows.isEmpty { lines.append("(no counters)") }
        return lines.joined(separator: "\n")
    }

    static func dump(reason: String) {
        let text = table(reason: reason)
        print(text)
        log.notice("\(text, privacy: .public)")
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("perfprobe.txt")
        let entry = text + "\n\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(entry.utf8))
            try? handle.close()
        } else {
            try? Data(entry.utf8).write(to: url)
        }
    }

    /// Called once at launch: schedules the ~10s dump when the launch arg is set.
    static func scheduleLaunchDump() {
        _ = startedAt   // a lazy static: touch it now so "s after launch" is measured from launch
        guard isEnabled else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            dump(reason: "launch+10s")
        }
    }

    /// Called on each foreground; dumps a few seconds later so the foreground's
    /// own loads have landed in the counters.
    static func scheduleForegroundDump() {
        guard isEnabled else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            dump(reason: "foreground+5s")
        }
    }

    /// The URLSession the Supabase client uses in DEBUG: an ordinary default
    /// session whose delegate counts each finished task by method and path.
    /// supabase-swift's async `data(for:)` still reports metrics to the
    /// session's delegate, so every PostgREST, Storage and Auth request lands here.
    nonisolated static let session: URLSession = makeSession()

    private nonisolated static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        // Inert unless a unit test installs a handler (RequestStub).
        configuration.protocolClasses = [RequestStub.self] + (configuration.protocolClasses ?? [])
        return URLSession(configuration: configuration, delegate: RequestCounter(), delegateQueue: nil)
    }

    private final class RequestCounter: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didFinishCollecting metrics: URLSessionTaskMetrics) {
            let request = task.originalRequest
            let label = "req \(request?.httpMethod ?? "GET") \(request?.url?.path ?? "?")"
            Task { @MainActor in PerfProbe.hit(label) }
        }
    }
}

/// Test seam: answers the Supabase client's requests in unit tests, so a store's
/// real failure path runs with no network and no database (horizon#2).
final class RequestStub: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (status: Int, body: String)
    private static let box = OSAllocatedUnfairLock<Handler?>(initialState: nil)

    static var handler: Handler? {
        get { box.withLock { $0 } }
        set { box.withLock { $0 = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { handler != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let answer = handler(request)
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
