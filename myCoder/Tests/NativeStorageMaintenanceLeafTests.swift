import AppKit
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

/// Independent layout test of two real, passive storage leaves. Only supplied
/// fixture values change. No application preferences, storage, delete/VACUUM
/// commands, AX queries, window activation or simulated clicks are involved.
/// Geometry proves a branch consumes layout space, not its exact displayed
/// text, pixel rendering or button behavior. The projection tests cover the
/// exact values; existing guarded full-app integration tests cover actions.
@MainActor
@Suite("Profile-independent mounted storage leaf layout", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_STORAGE_LEAF_ONLY"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeStorageMaintenanceLeafTests {
    private static let contentWidth: CGFloat = 620
    private enum SyntheticFailure: Error { case blocked }

    @MainActor @Observable
    final class Fixture {
        var stats = Fixture.makeStats(projectCount: 0)
        var summary: BulkChatDeletionSummary?
        var observation = StorageResetObservation()
        var deleteDays = 30.0
        var usageSize: CGSize?
        var cleanupSize: CGSize?
        var unexpectedRequests: [StorageMaintenanceRequest] = []

        nonisolated static func makeStats(projectCount: Int) -> StorageStats {
            let projects = [
                (projectId: "Fixture A", active: 1, archived: 1),
                (projectId: "Fixture B", active: 2, archived: 0)
            ]
            return StorageStats(databaseSize: 64_000, snapshotSize: 12_000, messageCount: 9,
                                sessionCountsByProject: Array(projects.prefix(projectCount)))
        }

        var presentation: StorageMaintenancePresentation {
            StorageMaintenancePresentation(stats: stats, bulkDeletionSummary: summary,
                                           resetObservation: observation, language: .russian)
        }
    }

    @Test("Cleanup layout responds independently to the warning and mixed outcome")
    func cleanupLayout() async throws {
        try requireSyntheticHost()
        let fixture = Fixture()
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }

        let baseline = try await measure("Initial cleanup card", in: mount, read: { fixture.cleanupSize })

        fixture.observation = fixture.observation.recordingCacheClearFailure(true)
        let warning = try await measure("Failure warning adds height", in: mount, read: { fixture.cleanupSize }) {
            $0.height > baseline.height + 4
        }

        var mixed = BulkChatDeletionSummary()
        mixed.attempt { 2 }
        mixed.attempt { throw SyntheticFailure.blocked }
        mixed.attempt { 2 }
        fixture.summary = mixed
        let both = try await measure("Mixed outcome adds space beside the warning", in: mount,
                                     read: { fixture.cleanupSize }) {
            $0.height > warning.height + 4
        }

        fixture.observation = fixture.observation.recordingCacheClearFailure(false)
        let mixedOnly = try await measure("Successful cache result removes only warning height", in: mount,
                                          read: { fixture.cleanupSize }) {
            $0.height < both.height - 4
        }
        #expect(mixedOnly.height > baseline.height + 4)
        #expect(abs((both.height - mixedOnly.height) - (warning.height - baseline.height)) <= 2)

        fixture.summary = BulkChatDeletionSummary()
        let noMatches = try await measure("One-line outcome consumes less height than the mixed outcome",
                                          in: mount, read: { fixture.cleanupSize }) {
            $0.height < mixedOnly.height - 4
        }
        #expect(noMatches.height > baseline.height + 4)

        fixture.summary = nil
        _ = try await measure("Clearing the passive result restores baseline geometry", in: mount,
                              read: { fixture.cleanupSize }) {
            sameSize($0, baseline)
        }
        // Merely rendering different supplied snapshots never issues a storage request.
        #expect(fixture.unexpectedRequests.isEmpty)
    }

    @Test("Per-project rows expand and contract the real usage and size card")
    func usageLayout() async throws {
        try requireSyntheticHost()
        let fixture = Fixture()
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }

        let baseline = try await measure("Initial usage-size card", in: mount, read: { fixture.usageSize })
        fixture.stats = Fixture.makeStats(projectCount: 1)
        let first = try await measure("First project and section add layout height", in: mount,
                                      read: { fixture.usageSize }) {
            $0.height > baseline.height + 20
        }
        fixture.stats = Fixture.makeStats(projectCount: 2)
        _ = try await measure("Second project adds another row of height", in: mount,
                              read: { fixture.usageSize }) {
            $0.height > first.height + 4
        }
        // Physical sizes stay identical while the number of project rows changes.
        fixture.stats = Fixture.makeStats(projectCount: 0)
        _ = try await measure("Removing project rows restores the same card", in: mount,
                              read: { fixture.usageSize }) {
            sameSize($0, baseline)
        }
        #expect(fixture.unexpectedRequests.isEmpty)
    }

    private func requireSyntheticHost() throws {
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty, "The synthetic layout fixture needs WindowServer")
    }

    private struct Content: View {
        @Bindable var fixture: Fixture
        let palette = StorageMaintenancePalette(textPrimary: .white, textSecondary: .gray, textMuted: .gray,
                                                 success: .green, error: .red, brand: .blue)

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                StorageUsageContent(presentation: fixture.presentation, palette: palette)
                    .frame(width: NativeStorageMaintenanceLeafTests.contentWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: {
                        fixture.usageSize = $0
                    }
                StorageCleanupContent(
                    presentation: fixture.presentation, palette: palette, deleteDays: $fixture.deleteDays,
                    onRequest: { fixture.unexpectedRequests.append($0) }
                )
                    .frame(width: NativeStorageMaintenanceLeafTests.contentWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: {
                        fixture.cleanupSize = $0
                    }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.black)
            .environment(\.interfaceFontScale, 1)
        }
    }

    private func sameSize(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
    }

    private func measure(_ message: String, in mount: Mount, read: () -> CGSize?,
                         matching: (CGSize) -> Bool = { _ in true }) async throws -> CGSize {
        try #require(mount.host.window === mount.window, "The real leaf must be mounted")
        let deadline = ContinuousClock.now + .seconds(3)
        var last: CGSize?
        var matches = 0
        var stable: CGSize?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let size = read(), size.width.isFinite, size.height.isFinite,
               abs(size.width - Self.contentWidth) <= 1, size.height > 4,
               size.height < mount.host.bounds.height, matching(size) {
                matches = last.map { sameSize($0, size) } == true ? matches + 1 : 1
                last = size
                if matches >= 3 {
                    stable = size
                    break
                }
            } else {
                last = nil
                matches = 0
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        let detail = "\(message); observed geometry=\(String(describing: read())), host bounds=\(mount.host.bounds)"
        return try #require(stable, Comment(rawValue: detail))
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            _ = NSApplication.shared
            let frame = NSRect(x: 0, y: 0, width: 940, height: 860)
            host = NSHostingView(rootView: root)
            host.frame = frame
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
