import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices

/// R11 diagnostic for the *actual* StreamAttemptBox and URLSession.AsyncBytes
/// task it observes. The fake protocol handles every request for the exact
/// synthetic host. No production streamer/diagnostic settings, provider, DB,
/// AppState, window, or real network route is accessed by the fixture.
@MainActor
@Suite("StreamAttemptBox weak URLSession task lifetime (R11 diagnostic)", .serialized)
struct StreamAttemptWeakTaskLifetimeTests {
    private typealias FakeProtocol = DirectChatStreamerSilenceTests.ScriptedSSEProtocol
    private let moment = Date(timeIntervalSince1970: 1_000_000)

    private final class WeakWitness<T: AnyObject> {
        private weak var object: T?
        init(_ object: T?) { self.object = object }
        var isReleased: Bool { object == nil }
    }

    private final class Owners {
        var box: StreamAttemptBox?
        var task: URLSessionDataTask?
        init(box: StreamAttemptBox, task: URLSessionDataTask) {
            self.box = box
            self.task = task
        }
    }

    private enum FixtureError: Error {
        case nonHTTPResponse
        case incompleteObservation
    }

    private enum Event: Sendable {
        case reader(URLSessionDataTask)
        case observer(Int)
    }

    @Test("Release actual observed task before releasing its StreamAttemptBox")
    func referentBeforeContainer() async throws {
        for round in 0..<8 {
            marker("referent-first begin \(round)")
            let owners = try await completedAttempt()
            let taskWitness = WeakWitness(owners.task)
            let boxWitness = WeakWitness(owners.box)
            try #require(!taskWitness.isReleased && !boxWitness.isReleased)
            // Do not explicitly clear the actual box's weak slot. Its weak
            // referent must disappear while the original box is still live.
            marker("referent-first release-task \(round)")
            owners.task = nil
            let taskReleased = await awaitRelease(taskWitness)
            try #require(taskReleased, "Foundation task release was not observed; ownership order unproven")
            try #require(!boxWitness.isReleased)
            let retainedResult = owners.box?.result().content
            let snapshot = owners.box?.silenceSnapshot(at: moment, minutes: 1)
            #expect(retainedResult == "AB")
            #expect(snapshot?.elapsed == 0)
            marker("referent-first task-released \(round)")
            owners.box = nil
            let boxReleased = await awaitRelease(boxWitness)
            try #require(boxReleased)
            marker("referent-first round-pass \(round)")
        }
    }

    @Test("Release actual StreamAttemptBox while the exact task remains retained")
    func containerBeforeReferent() async throws {
        for round in 0..<8 {
            marker("container-first begin \(round)")
            let owners = try await completedAttempt()
            let taskWitness = WeakWitness(owners.task)
            let boxWitness = WeakWitness(owners.box)
            try #require(!taskWitness.isReleased && !boxWitness.isReleased)
            // The exact task from AsyncBytes remains owned by this fixture,
            // never by the weak field in the box. Observe the box deinit first.
            marker("container-first release-box \(round)")
            owners.box = nil
            let boxReleased = await awaitRelease(boxWitness)
            try #require(boxReleased)
            try #require(!taskWitness.isReleased)
            marker("container-first box-released \(round)")
            owners.task = nil
            let taskReleased = await awaitRelease(taskWitness)
            try #require(taskReleased, "Foundation task release was not observed; ownership order unproven")
            marker("container-first round-pass \(round)")
        }
    }

    @Test("A cancelled observed task cannot retain its old attempt or contaminate a separate replacement")
    func cancelledAttemptAndReplacement() async throws {
        let fixedTime = moment
        let oldBox = StreamAttemptBox(now: { fixedTime })
        let (host, request, session) = try makeFixture()
        let first = SendableBox(false)
        let releaseLate = SendableBox(false)
        let oldTask = SendableBox<URLSessionDataTask?>(nil)
        FakeProtocol.register(host: host, responses: [[
            .send("data: {\"choices\":[{\"delta\":{\"content\":\"OLD\"}}]}\n\n"),
            .waitUntil { releaseLate.value },
            .send("data: {\"choices\":[{\"delta\":{\"content\":\"LATE\"}}]}\n\ndata: [DONE]\n\n")
        ]])
        // The old fake HTTP stream waits after its partial event; the exact
        // observed URLSession task and old box remain distinct from its successor.
        let oldReader = Task.detached {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw FixtureError.nonHTTPResponse
            }
            oldBox.markResponded(task: bytes.task)
            oldTask.set(bytes.task)
            for try await line in bytes.lines {
                try Task.checkCancellation()
                if let update = oldBox.ingest(line, contextBytes: 0), update.content == "OLD" {
                    first.set(true)
                }
            }
            try Task.checkCancellation()
        }
        defer {
            oldReader.cancel()
            oldTask.value?.cancel()
            releaseLate.set(true)
            session.invalidateAndCancel()
            FakeProtocol.finish(host: host)
        }
        let deadline = ContinuousClock.now + .seconds(4)
        while !first.value, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(first.value)
        try #require(oldTask.value != nil)
        let taskWitness = WeakWitness(oldTask.value)
        #expect(oldBox.result().content == "OLD" && !oldBox.sawDone)
        marker("cancel-replace old-observed")

        // Complete a different actual box/task on its own fake host while the
        // old stream is still waiting. This is an attempt-level replacement,
        // not a claim about UI chat/session selection.
        let replacement = try await completedAttempt()
        #expect(oldBox.result().content == "OLD" && !oldBox.sawDone)
        #expect(replacement.box?.result().content == "AB" && replacement.box?.sawDone == true)
        marker("cancel-replace successor-complete")
        oldReader.cancel()
        oldTask.value?.cancel()
        releaseLate.set(true)
        switch await oldReader.result {
        case .success:
            Issue.record("Old cancelled reader unexpectedly completed normally")
        case .failure(let error):
            #expect(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
        oldTask.set(nil)
        session.invalidateAndCancel()
        let taskReleased = await awaitRelease(taskWitness)
        try #require(taskReleased, "Foundation cancelled-task release was not observed")
        #expect(FakeProtocol.requestCount(host: host) == 1)
        #expect(oldBox.result().content == "OLD" && !oldBox.sawDone)
        #expect(replacement.box?.result().content == "AB" && replacement.box?.sawDone == true)
        marker("cancel-replace old-task-released successor-unchanged")
    }

    /// - Input: no external host or data; creates one unique fake request.
    /// - Output: isolated URLSession with the existing scoped URLProtocol.
    /// - What: no cookies, credentials, URL cache or real endpoint forwarding.
    /// - Dependencies: Foundation and the existing ScriptedSSEProtocol fake.
    private func makeFixture() throws -> (String, URLRequest, URLSession) {
        let host = UUID().uuidString.lowercased() + ".silence.mycoder.test"
        let url = try #require(URL(string: "http://\(host)/v1/r11-fixture"))
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        return (host, request, URLSession(configuration: configuration))
    }

    /// - Input: only the fixed synthetic fixture and actual StreamAttemptBox.
    /// - Output: exact box and real URLSessionDataTask after a complete fake SSE read.
    /// - What: read actual AsyncBytes; sample the same weak task from a second task before EOF.
    /// - Dependencies: existing ScriptedSSEProtocol, StreamAttemptBox, URLSession, SendableBox.
    private func completedAttempt() async throws -> Owners {
        let fixedTime = moment
        let box = StreamAttemptBox(now: { fixedTime })
        let (host, request, session) = try makeFixture()
        let first = SendableBox(false)
        let samples = SendableBox(0)
        FakeProtocol.register(host: host, responses: [[
            .send("data: {\"choices\":[{\"delta\":{\"content\":\"A\"}}]}\n\n"),
            .waitUntil { samples.value == 8 },
            .send("data: {\"choices\":[{\"delta\":{\"content\":\"B\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n")
        ]])
        defer {
            session.invalidateAndCancel()
            FakeProtocol.finish(host: host)
        }
        // Avoid DirectChatStreamer.readStream/logAttemptEnd (their diagnostics
        // consult UserDefaults.standard). Call precisely the actual box methods
        // and real bytes.task used at that integration boundary instead.
        let task = try await readAndSample(session: session, request: request, box: box,
                                           time: fixedTime, first: first, samples: samples)
        #expect(FakeProtocol.requestCount(host: host) == 1)
        #expect(samples.value == 8)
        #expect(box.responded && box.sawDataLine && box.sawDone)
        #expect(box.finishReason == "stop")
        #expect(box.result().content == "AB")
        #expect(box.lastReceivedAt == fixedTime)
        marker("fake-SSE-complete samples=8")
        return Owners(box: box, task: task)
    }

    /// - Input: one private fake URLSession, one exact synthetic request and actual box.
    /// - Output: task identity returned by the reading AsyncBytes, after both tasks joined.
    /// - What: one child consumes the stream, the other samples the weak task eight times before EOF.
    /// - Dependencies: URLSession.bytes, structured task group, StreamAttemptBox.
    private func readAndSample(session: URLSession, request: URLRequest, box: StreamAttemptBox,
                               time: Date, first: SendableBox<Bool>, samples: SendableBox<Int>) async throws
        -> URLSessionDataTask {
        try await withThrowingTaskGroup(of: Event.self, returning: URLSessionDataTask.self) { group in
            group.addTask {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw FixtureError.nonHTTPResponse
                }
                box.markResponded(task: bytes.task)
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    if let update = box.ingest(line, contextBytes: 0), update.content == "A" {
                        first.set(true)
                    }
                }
                return .reader(bytes.task)
            }
            group.addTask {
                let deadline = ContinuousClock.now + .seconds(4)
                while !first.value, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(2))
                }
                guard first.value else { throw FixtureError.incompleteObservation }
                for _ in 0..<8 {
                    try Task.checkCancellation()
                    let snapshot = box.silenceSnapshot(at: time, minutes: 1)
                    guard snapshot.elapsed == 0 else { throw FixtureError.incompleteObservation }
                    samples.mutate { $0 += 1 }
                    await Task.yield()
                }
                return .observer(samples.value)
            }
            var observedTask: URLSessionDataTask?
            var observedSamples: Int?
            for try await event in group {
                switch event {
                case .reader(let task): observedTask = task
                case .observer(let count): observedSamples = count
                }
            }
            guard let observedTask, observedSamples == 8 else {
                throw FixtureError.incompleteObservation
            }
            return observedTask
        }
    }

    /// - Input: an independent stable-heap weak witness, never its strong referent.
    /// - Output: true only if actual deallocation was observed in a bounded interval.
    /// - What: distinguishes a missing Foundation release from a successful ownership check.
    /// - Dependencies: weak ARC zeroing and monotonic clock.
    private func awaitRelease<T>(_ witness: WeakWitness<T>) async -> Bool where T: AnyObject {
        let deadline = ContinuousClock.now + .seconds(3)
        while !witness.isReleased, !Task.isCancelled, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(10)) }
            catch { return false }
        }
        return witness.isReleased
    }

    private func marker(_ phase: String) {
        FileHandle.standardOutput.write(Data(("R11_SERVICE " + phase + "\n").utf8))
    }
}
