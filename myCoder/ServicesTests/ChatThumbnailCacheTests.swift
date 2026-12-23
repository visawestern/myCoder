import AppKit
import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// TDD for the scroll-stall fix: inline file thumbnails must be loaded and
/// scaled OFF the main thread and memoized, so scrolling through chat rows
/// does not re-decode full images on every materialization.
@Suite("Chat thumbnail cache — off-main, memoized, bounded")
struct ChatThumbnailCacheTests {

    // MARK: - Scalers

    @Test("Scaler keeps aspect ratio when scaling down")
    func scalerKeepsAspect() throws {
        let image = Self.makeImage(width: 400, height: 200)
        let scaled = ChatThumbnailScaler.scaled(image: image, toMaximumSide: 150)
        let result = try #require(scaled)
        #expect(result.size.width <= 150)
        #expect(result.size.height <= 150)
        // 400:200 = 2:1 → 150:75 (rounding tolerance ±1)
        #expect(abs(result.size.width - 150) <= 1)
        #expect(abs(result.size.height - 75) <= 1)
    }

    @Test("Scaler never upscales small images")
    func scalerDoesNotUpscale() throws {
        let image = Self.makeImage(width: 50, height: 30)
        let scaled = ChatThumbnailScaler.scaled(image: image, toMaximumSide: 150)
        let result = try #require(scaled)
        #expect(result.size == NSSize(width: 50, height: 30))
    }

    @Test("Scaler returns nil for empty image")
    func scalerEmptyImage() {
        let empty = NSImage(size: NSSize(width: 0, height: 0))
        #expect(ChatThumbnailScaler.scaled(image: empty, toMaximumSide: 150) == nil)
    }

    // MARK: - Store

    @Test("First request loads once, second request hits cache")
    func firstLoadsThenCaches() async throws {
        let loads = FixtureValue(0)
        let store = ChatThumbnailCache(loader: { _ in
            loads.update { $0 += 1 }
            return Self.makeImage(width: 60, height: 40)
        }, scaler: { image, _ in image })
        let file = try makeTempImageFile()
        defer { try? FileManager.default.removeItem(at: file) }

        let first = await store.thumbnail(for: file.path, side: 150)
        #expect(first != nil)
        #expect(loads.current == 1)

        let second = await store.thumbnail(for: file.path, side: 150)
        #expect(second != nil)
        #expect(loads.current == 1, "повторный запрос не должен декодировать снова")
        #expect(store.stats.hits >= 1)
    }

    @Test("Concurrent requests for the same path share one load")
    func concurrentRequestsShareOneLoad() async throws {
        let loads = FixtureValue(0)
        let store = ChatThumbnailCache(loader: { _ in
            loads.update { $0 += 1 }
            return Self.makeImage(width: 60, height: 40)
        }, scaler: { image, _ in image })
        let file = try makeTempImageFile()
        defer { try? FileManager.default.removeItem(at: file) }

        async let first = store.thumbnail(for: file.path, side: 150)
        async let second = store.thumbnail(for: file.path, side: 150)
        let a = await first
        let b = await second
        #expect(a != nil)
        #expect(b != nil)
        #expect(loads.current == 1)
    }

    @Test("Missing file returns nil without crashing")
    func missingFileReturnsNil() async {
        let loads = FixtureValue(0)
        let store = ChatThumbnailCache(loader: { _ in
            loads.update { $0 += 1 }
            return nil
        })
        let image = await store.thumbnail(for: "/nonexistent/path.png", side: 150)
        #expect(image == nil)
        #expect(loads.current == 1)
    }

    @Test("Same file after TTL refreshes without reloading")
    func ttlRefreshKeepsDecode() async throws {
        let now = FixtureValue(Date())
        let loads = FixtureValue(0)
        let store = ChatThumbnailCache(ttl: 2, now: { now.current }, loader: { _ in
            loads.update { $0 += 1 }
            return Self.makeImage(width: 20, height: 20)
        }, scaler: { image, _ in image })
        let file = try makeTempImageFile()
        defer { try? FileManager.default.removeItem(at: file) }

        _ = await store.thumbnail(for: file.path, side: 150)
        #expect(loads.current == 1)

        now.update { $0 = $0.addingTimeInterval(10) } // TTL истёк, файл не менялся
        let again = await store.thumbnail(for: file.path, side: 150)
        #expect(again != nil)
        #expect(loads.current == 1, "неизменный файл не должен декодироваться повторно")
        #expect(store.stats.refreshes >= 1)
    }

    @Test("Changed file after TTL is reloaded")
    func ttlChangedFileReloads() async throws {
        let now = FixtureValue(Date())
        let loads = FixtureValue(0)
        let store = ChatThumbnailCache(ttl: 2, now: { now.current }, loader: { _ in
            loads.update { $0 += 1 }
            return Self.makeImage(width: 20, height: 20)
        }, scaler: { image, _ in image })
        let file = try makeTempImageFile()
        defer { try? FileManager.default.removeItem(at: file) }

        _ = await store.thumbnail(for: file.path, side: 150)
        #expect(loads.current == 1)

        try Data("different-size".utf8).write(to: file) // размер/содержимое изменились
        now.update { $0 = $0.addingTimeInterval(10) }
        _ = await store.thumbnail(for: file.path, side: 150)
        #expect(loads.current == 2, "изменённый файл должен декодироваться заново")
        // Новая миниатюра закэширована: следующий запрос не грузит файл (F52).
        _ = await store.thumbnail(for: file.path, side: 150)
        #expect(loads.current == 2, "после перезагрузки новая миниатюра должна попасть в кэш")
    }

    @Test("LRU eviction drops the oldest entry")
    func lruEvictsOldest() async throws {
        let loads = FixtureValue(0)
        let store = ChatThumbnailCache(maxEntries: 4, loader: { _ in
            loads.update { $0 += 1 }
            return Self.makeImage(width: 10, height: 10)
        }, scaler: { image, _ in image })

        var files: [URL] = []
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }
        for _ in 0..<5 {
            let file = try makeTempImageFile()
            files.append(file)
            _ = await store.thumbnail(for: file.path, side: 150)
        }
        #expect(loads.current == 5)

        // Самая старая запись вытеснена → повторный запрос снова декодирует.
        _ = await store.thumbnail(for: files[0].path, side: 150)
        #expect(loads.current == 6)
        #expect(store.stats.evictions >= 1)
    }

    @MainActor
    @Test("UI caller loads and scales off the main actor")
    func uiCallerRemainsOffMain() async throws {
        let wasMain = FixtureValue<[Bool]>([])
        let store = ChatThumbnailCache(loader: { _ in
            wasMain.update { $0.append(Thread.isMainThread) }
            return Self.makeImage(width: 40, height: 20)
        }, scaler: { image, side in
            wasMain.update { $0.append(Thread.isMainThread) }
            return ChatThumbnailScaler.scaled(image: image, toMaximumSide: side)
        })
        let file = try makeTempImageFile()
        defer { try? FileManager.default.removeItem(at: file) }

        let thumbnail = try #require(await store.thumbnail(for: file.path, side: 20))
        #expect(thumbnail.size == NSSize(width: 20, height: 10))
        #expect(wasMain.current == [false, false])
    }

    @MainActor
    @Test("A retired thumbnail load cannot repopulate a reset cache")
    func retiredLoadCannotPopulateResetCache() async throws {
        let started = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let loads = FixtureValue(0)
        let store = ChatThumbnailCache(loader: { _ in
            loads.update { $0 += 1 }
            if loads.current == 1 {
                started.signal()
                guard proceed.wait(timeout: .now() + .seconds(20)) == .success else { return nil }
                return Self.makeImage(width: 24, height: 12)
            }
            return Self.makeImage(width: 12, height: 24)
        }, scaler: { image, _ in image })
        let file = try makeTempImageFile()
        defer { try? FileManager.default.removeItem(at: file) }

        let pending = Task { await store.thumbnail(for: file.path, side: 150) }
        let entered = await withCheckedContinuation { (ready: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                ready.resume(returning: started.wait(timeout: .now() + .seconds(10)) == .success)
            }
        }
        if entered { store.resetForTesting() }
        proceed.signal()
        let retired = await pending.value
        try #require(entered, "the first decode must be active before reset")
        #expect(retired?.size == NSSize(width: 24, height: 12))
        #expect(store.cachedThumbnail(for: file.path, side: 150) == nil)

        let current = await store.thumbnail(for: file.path, side: 150)
        #expect(current?.size == NSSize(width: 12, height: 24))
        #expect(loads.current == 2)
        #expect(store.stats.stores == 1)
    }

    @Test("An expired probe cannot schedule another decode after a new image is cached")
    func expiredProbeRechecksBeforeReserving() async throws {
        let clock = FixtureValue(Date())
        let readsUntilPause = FixtureValue<Int?>(nil)
        let parked = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let releasedInTime = FixtureValue(false)
        let loads = FixtureValue(0)
        let store = ChatThumbnailCache(now: {
            var pause = false
            readsUntilPause.update { remaining in
                if let count = remaining {
                    pause = count == 1
                    remaining = pause ? nil : count - 1
                }
            }
            if pause {
                parked.signal()
                let released = resume.wait(timeout: .now() + .seconds(15)) == .success
                releasedInTime.update { $0 = released }
            }
            return clock.current
        }, loader: { _ in
            var load = 0
            loads.update { count in
                count += 1
                load = count
            }
            return switch load {
            case 1: Self.makeImage(width: 30, height: 10)
            case 2: Self.makeImage(width: 10, height: 30)
            default: Self.makeImage(width: 30, height: 30)
            }
        }, scaler: { image, _ in image })
        let file = try makeTempImageFile()
        defer { try? FileManager.default.removeItem(at: file) }

        let old = await store.thumbnail(for: file.path, side: 150)
        #expect(old?.size == NSSize(width: 30, height: 10))
        try Data("changed-size".utf8).write(to: file)
        clock.update { $0 = $0.addingTimeInterval(10) }
        // First clock read checks TTL. The second is outside the lock, after
        // stat, so the late request has already observed the expired entry.
        readsUntilPause.update { $0 = 2 }
        let late = Task { await store.thumbnail(for: file.path, side: 150) }
        let entered = await withCheckedContinuation { (ready: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                ready.resume(returning: parked.wait(timeout: .now() + .seconds(10)) == .success)
            }
        }
        let current = entered ? await store.thumbnail(for: file.path, side: 150) : nil
        resume.signal()
        let result = await late.value
        try #require(entered && releasedInTime.current, "a stale probe must not hold the state lock")
        #expect(current?.size == NSSize(width: 10, height: 30))
        #expect(result?.size == current?.size)
        #expect(loads.current == 2, "the late request must reuse the newly published thumbnail")
        #expect(store.stats.stores == 2)
    }

    @Test("An older probe cannot refresh a rejected entry while its replacement decodes")
    func mismatchRetiresEntryBeforeReplacement() async throws {
        let clock = FixtureValue(Date())
        let readsUntilPause = FixtureValue<Int?>(nil)
        let signalRecheck = FixtureValue(false)
        let oldProbeParked = DispatchSemaphore(value: 0)
        let resumeOldProbe = DispatchSemaphore(value: 0)
        let oldProbeAdvanced = DispatchSemaphore(value: 0)
        let replacementEntered = DispatchSemaphore(value: 0)
        let resumeReplacement = DispatchSemaphore(value: 0)
        let oldResumedInTime = FixtureValue(false)
        let replacementResumedInTime = FixtureValue(false)
        let loads = FixtureValue(0)
        let store = ChatThumbnailCache(now: {
            var pause = false
            readsUntilPause.update { remaining in
                if let remainingCount = remaining {
                    pause = remainingCount == 1
                    remaining = pause ? nil : remainingCount - 1
                }
            }
            if pause {
                // This read happens after the old probe's unchanged stat.
                oldProbeParked.signal()
                let released = resumeOldProbe.wait(timeout: .now() + .seconds(20)) == .success
                oldResumedInTime.update { $0 = released }
            } else {
                var rechecked = false
                signalRecheck.update { armed in
                    rechecked = armed
                    armed = false
                }
                if rechecked { oldProbeAdvanced.signal() }
            }
            return clock.current
        }, loader: { _ in
            var count = 0
            loads.update { value in
                value += 1
                count = value
            }
            if count == 1 { return Self.makeImage(width: 30, height: 10) }
            if count == 2 {
                replacementEntered.signal()
                let released = resumeReplacement.wait(timeout: .now() + .seconds(20)) == .success
                replacementResumedInTime.update { $0 = released }
                guard released else { return nil }
                return Self.makeImage(width: 10, height: 30)
            }
            return Self.makeImage(width: 30, height: 30)
        }, scaler: { image, _ in image })
        let file = try makeTempImageFile()
        defer { try? FileManager.default.removeItem(at: file) }

        let seed = await store.thumbnail(for: file.path, side: 150)
        try #require(seed?.size == NSSize(width: 30, height: 10))
        clock.update { $0 = $0.addingTimeInterval(10) }
        readsUntilPause.update { $0 = 2 }
        let oldProbe = Task {
            defer { oldProbeAdvanced.signal() }
            return await store.thumbnail(for: file.path, side: 150)
        }
        guard await waitForSignal(oldProbeParked) else {
            resumeOldProbe.signal()
            _ = await oldProbe.value
            Issue.record("the old probe did not observe the original file")
            return
        }

        do {
            try Data("replacement-has-different-size".utf8).write(to: file)
        } catch {
            resumeOldProbe.signal()
            _ = await oldProbe.value
            throw error
        }
        let replacement = Task { await store.thumbnail(for: file.path, side: 150) }
        let entered = await waitForSignal(replacementEntered)
        signalRecheck.update { $0 = entered }
        resumeOldProbe.signal()
        // The old lookup must retry or finish before the replacement publishes.
        let advanced = entered ? await waitForSignal(oldProbeAdvanced) : false
        let whileLoading = advanced ? store.cachedThumbnail(for: file.path, side: 150)?.size : nil
        resumeReplacement.signal()
        let current = await replacement.value
        let oldResult = await oldProbe.value

        try #require(entered && advanced && oldResumedInTime.current && replacementResumedInTime.current)
        #expect(whileLoading == nil, "a rejected entry must not be refreshed by the earlier stat")
        #expect(current?.size == NSSize(width: 10, height: 30))
        #expect(oldResult?.size == current?.size)
        #expect(loads.current == 2)
        #expect(store.stats.refreshes == 0)
        #expect(store.stats.stores == 2)
    }

    private func waitForSignal(_ semaphore: DispatchSemaphore) async -> Bool {
        await withCheckedContinuation { (ready: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                ready.resume(returning: semaphore.wait(timeout: .now() + .seconds(10)) == .success)
            }
        }
    }

    private final class FixtureValue<Value: Sendable>: Sendable {
        private let storage: Mutex<Value>

        init(_ value: Value) {
            storage = Mutex(value)
        }

        var current: Value { storage.withLock { $0 } }

        func update(_ body: (inout Value) -> Void) {
            storage.withLock { value in body(&value) }
        }
    }

    // MARK: - Helpers

    private func makeTempImageFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("thumb-\(UUID().uuidString).png")
        try Data("fake-image-bytes".utf8).write(to: url)
        return url
    }

    private static func makeImage(width: Int, height: Int) -> NSImage {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return NSImage() }
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cg = ctx.makeImage() else { return NSImage() }
        return NSImage(cgImage: cg, size: NSSize(width: width, height: height))
    }
}
