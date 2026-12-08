import Foundation
import os

/// Chooses who reads a Quick Add note (horizon#5, under the shared gate of
/// workout-tracker-ios#12): Apple's on-device model when the switch is on and
/// the device can run it, the `parse-capture` edge function otherwise — and
/// always the edge function when the on-device attempt fails in any way.
///
/// The switch is OFF by default and stays off until the eval passes the
/// threshold written in `HorizonTests/CaptureEvalTests.swift` (`CaptureEvalGate`,
/// set before any result was seen).
/// The edge function is unchanged; it is the fallback, and its errors reach
/// QuickCaptureView's `friendlyError` exactly as before.
struct CaptureRouter {
    typealias Engine = @Sendable (String, CaptureParser.Context) async throws -> ParsedCapture

    struct Result {
        var capture: ParsedCapture
        /// `on_device:ios27.0` or `anthropic:parse-capture` (issue 12's `parsed_by`).
        var parsedBy: String
        /// Why the on-device attempt was not used, when it was tried and failed.
        var fallbackReason: String?
    }

    static let onDeviceDefaultsKey = "capture.onDevice"
    static let serverTag = "anthropic:parse-capture"

    var useOnDevice: Bool
    /// nil = the device can't run the model (older phone, Apple Intelligence off).
    var onDevice: Engine?
    var onDeviceTag: String = OnDeviceCaptureParser.parsedByTag
    var server: Engine
    /// The on-device attempt gets this long, then the server reads the note.
    /// Measured 2026-12-08: on the iOS 27.0 simulator the model reported
    /// `.available` and a parse never returned (8+ minutes), so an unbounded
    /// await would leave Quick Add spinning forever.
    var onDeviceTimeout: Duration = .seconds(20)

    static func live(defaults: UserDefaults = .standard) -> CaptureRouter {
        let onDevice: Engine = { text, context in
            try await OnDeviceCaptureParser.parse(text: text, context: context)
        }
        let server: Engine = { text, context in
            try await CaptureParser.parse(text: text, context: context)
        }
        return CaptureRouter(useOnDevice: defaults.bool(forKey: onDeviceDefaultsKey),
                             onDevice: OnDeviceCaptureParser.isAvailable ? onDevice : nil,
                             server: server)
    }

    func parse(text: String, context: CaptureParser.Context) async throws -> Result {
        var reason: String?
        if useOnDevice {
            if let onDevice, text.count <= CaptureInput.maxOnDeviceCharacters {
                do {
                    let capture = try await CaptureDeadline.run(onDeviceTimeout) { try await onDevice(text, context) }
                    if !capture.isEmpty { return Result(capture: capture, parsedBy: onDeviceTag) }
                    reason = "empty"
                } catch is CancellationError {
                    throw CancellationError()
                } catch is CaptureDeadline.Expired {
                    reason = "timeout"
                    Self.log.info("on-device capture parse timed out; using the server")
                } catch {
                    reason = String(describing: type(of: error))
                    Self.log.info("on-device capture parse failed (\(reason ?? "", privacy: .public)); using the server")
                }
            } else {
                reason = onDevice == nil ? "unavailable" : "too_long"
            }
        }
        // Errors here propagate unchanged: friendlyError reads CaptureServerError.
        let capture = try await server(text, context)
        return Result(capture: capture, parsedBy: Self.serverTag, fallbackReason: reason)
    }

    private static let log = Logger(subsystem: "com.stephanieraymos.horizon", category: "capture")
}

/// Races an operation against a deadline without waiting for the loser: a
/// task group would still wait for a model call that ignores cancellation.
enum CaptureDeadline {
    struct Expired: Error {}

    static func run<T: Sendable>(_ limit: Duration,
                                 _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let gate = Gate<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.start(continuation)
                gate.add(Task {
                    do { gate.finish(.success(try await operation())) } catch { gate.finish(.failure(error)) }
                })
                gate.add(Task {
                    try? await Task.sleep(for: limit)
                    gate.finish(.failure(Expired()))
                })
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
    }

    /// Resumes the continuation exactly once, with whichever result comes
    /// first (even one that arrives before the continuation is installed),
    /// then cancels both racers.
    private final class Gate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var early: Swift.Result<T, Error>?
        private var tasks: [Task<Void, Never>] = []
        private var done = false

        func start(_ c: CheckedContinuation<T, Error>) {
            lock.lock()
            if let early { lock.unlock(); c.resume(with: early); return }
            continuation = c
            lock.unlock()
        }

        func add(_ task: Task<Void, Never>) {
            lock.lock()
            let finished = done
            if !finished { tasks.append(task) }
            lock.unlock()
            if finished { task.cancel() }
        }

        func finish(_ result: Swift.Result<T, Error>) {
            lock.lock()
            guard !done else { lock.unlock(); return }
            done = true
            let c = continuation
            continuation = nil
            if c == nil { early = result }
            let racers = tasks
            tasks = []
            lock.unlock()
            c?.resume(with: result)
            racers.forEach { $0.cancel() }
        }
    }
}

extension ParsedCapture {
    var isEmpty: Bool { packing.isEmpty && todos.isEmpty && shopping.isEmpty }
}

/// Which engine read each Quick Add note, kept on this device so the on-device
/// trial can be measured on her phone (coverage, fallbacks, latency). No note
/// text and no item text is stored — counts and tags only. The item tables
/// have no `parsed_by` column; adding one needs a migration.
enum CaptureParseLog {
    struct Entry: Codable, Equatable {
        var at: Date
        var parsedBy: String
        var fallbackReason: String?
        var milliseconds: Int
        var items: Int
    }

    static let defaultsKey = "capture.parseLog.v1"
    static let maxEntries = 100

    static func record(_ entry: Entry, defaults: UserDefaults = .standard) {
        var all = entries(defaults: defaults)
        all.append(entry)
        if all.count > maxEntries { all.removeFirst(all.count - maxEntries) }
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: defaultsKey) }
    }

    static func entries(defaults: UserDefaults = .standard) -> [Entry] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }
}
