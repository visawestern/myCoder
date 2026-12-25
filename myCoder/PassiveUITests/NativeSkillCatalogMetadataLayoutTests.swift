import AppKit
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

/// Real mounted reference-card and metadata-line geometry, only supplied
/// synthetic values. Neither the catalogue loader nor AppState is mounted.
/// This is not a glyph/OCR, accessibility or full catalogue test; exact
/// localized strings are independently covered by the pure metadata test.
@MainActor
@Suite("Standalone reference metadata wrapping", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_REFERENCE_METADATA"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeSkillCatalogMetadataLayoutTests {
    private static let narrow: CGFloat = 280
    private static let wide: CGFloat = 620
    private static let palette = SkillCatalogReferencePalette(
        textPrimary: .white, textSecondary: .gray, textMuted: .gray, surface: .black, border: .white
    )
    private static let language: AppLanguage = .english

    fileprivate enum Sample {
        case card(SkillCatalogReferenceCard)
        case date(String)
    }

    @MainActor @Observable
    fileprivate final class Fixture {
        var sample: Sample
        var width: CGFloat
        var revision = 0
        var sizes: [Int: CGSize] = [:]

        init(sample: Sample, width: CGFloat) {
            self.sample = sample
            self.width = width
        }

        func present(_ sample: Sample, width: CGFloat) {
            self.sample = sample
            self.width = width
            revision += 1
        }

        var size: CGSize? { sizes[revision] }
    }

    @Test("The actual card independently wraps both declared metadata fields")
    func cardWrapsVersionAndSource() async throws {
        try requireSyntheticHost()
        let medium = String(repeating: "fixture metadata ", count: 12) + "end"
        let long = String(repeating: "fixture metadata ", count: 24) + "end"
        let short = try card(version: "v1", source: "fixture")
        let fixture = Fixture(sample: .card(short), width: Self.narrow)
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }

        let base = try await measure("short reference card", fixture: fixture, mount: mount)
        let mediumVersion = try card(version: medium, source: "fixture")
        fixture.present(.card(mediumVersion), width: Self.narrow)
        let versionHeight = try await measure("medium version at fixed width", fixture: fixture, mount: mount)
        #expect(versionHeight.height > base.height + 22)

        let longVersion = try card(version: long, source: "fixture")
        fixture.present(.card(longVersion), width: Self.narrow)
        let longVersionHeight = try await measure("long version at fixed width", fixture: fixture, mount: mount)
        #expect(longVersionHeight.height > versionHeight.height + 22)

        let mediumSource = try card(version: "v1", source: medium)
        fixture.present(.card(mediumSource), width: Self.narrow)
        let sourceHeight = try await measure("medium source at fixed width", fixture: fixture, mount: mount)
        #expect(sourceHeight.height > base.height + 22)

        let longSource = try card(version: "v1", source: long)
        fixture.present(.card(longSource), width: Self.narrow)
        let longSourceHeight = try await measure("long source at fixed width", fixture: fixture, mount: mount)
        #expect(longSourceHeight.height > sourceHeight.height + 22)

        let bothLong = try card(version: long, source: long)
        fixture.present(.card(bothLong), width: Self.narrow)
        let narrowBoth = try await measure("both metadata lines at narrow width", fixture: fixture, mount: mount)
        #expect(narrowBoth.height > longVersionHeight.height + 22)
        #expect(narrowBoth.height > longSourceHeight.height + 22)

        fixture.present(.card(bothLong), width: Self.wide)
        let wideBoth = try await measure("both metadata lines at wider width", fixture: fixture, mount: mount)
        #expect(wideBoth.height + 22 < narrowBoth.height)

        // A remount with the original values must restore its original size.
        fixture.present(.card(short), width: Self.narrow)
        let restored = try await measure("short reference card remount", fixture: fixture, mount: mount)
        #expect(sameSize(restored, base))
    }

    @Test("The catalogue's actual declared-date row wraps, rather than clipping long labels")
    func catalogDateWraps() async throws {
        try requireSyntheticHost()
        let short = SkillCatalogReferenceMetadataDisplay.catalogDate("2024-01-02", language: Self.language)
        let mediumValue = String(repeating: "fixture metadata ", count: 12) + "end"
        let longValue = String(repeating: "fixture metadata ", count: 24) + "end"
        let medium = SkillCatalogReferenceMetadataDisplay.catalogDate(mediumValue, language: Self.language)
        let long = SkillCatalogReferenceMetadataDisplay.catalogDate(longValue, language: Self.language)
        let fixture = Fixture(sample: .date(short), width: Self.narrow)
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }

        let base = try await measure("short catalogue-date row", fixture: fixture, mount: mount)
        fixture.present(.date(medium), width: Self.narrow)
        let mediumSize = try await measure("medium catalogue date at narrow width", fixture: fixture, mount: mount)
        #expect(mediumSize.height > base.height + 22)
        fixture.present(.date(long), width: Self.narrow)
        let narrowSize = try await measure("long catalogue date at narrow width", fixture: fixture, mount: mount)
        #expect(narrowSize.height > mediumSize.height + 22)
        fixture.present(.date(long), width: Self.wide)
        let wideSize = try await measure("long catalogue date at wider width", fixture: fixture, mount: mount)
        #expect(wideSize.height + 22 < narrowSize.height)
    }

    @Test("The actual card wraps declared requirements independently and restores original geometry")
    func cardWrapsRequirements() async throws {
        try requireSyntheticHost()
        let short = try card(version: "v1", source: "fixture", requirements: ["Swift 6.2"])
        let longLabel = String(repeating: "synthetic runtime ", count: 24) + "end"
        let long = try card(version: "v1", source: "fixture", requirements: [longLabel, "macOS 26"])
        let fixture = Fixture(sample: .card(short), width: Self.narrow)
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let base = try await measure("short requirements", fixture: fixture, mount: mount)
        fixture.present(.card(long), width: Self.narrow)
        let narrow = try await measure("long requirements at narrow width", fixture: fixture, mount: mount)
        #expect(narrow.height > base.height + 22)
        fixture.present(.card(long), width: Self.wide)
        let wide = try await measure("long requirements at wide width", fixture: fixture, mount: mount)
        #expect(wide.height + 22 < narrow.height)
        fixture.present(.card(short), width: Self.narrow)
        let restored = try await measure("short requirements restored", fixture: fixture, mount: mount)
        #expect(sameSize(restored, base))
    }

    private func card(version: String, source: String,
                      requirements: [String]? = nil) throws -> SkillCatalogReferenceCard {
        // All non-metadata fields are identical. The fixture inventory only
        // projects its explicitly supplied in-memory record, no resource load.
        let item = CatalogSkillItem(id: "synthetic-reference", name: "Fixture card",
                                   description: "Short description", category: "Fixture",
                                   version: version, dependencies: requirements, sourceRepo: source)
        let inventory = SkillCatalogManualInventory(skills: [item])
        return try #require(inventory.page(for: SkillCatalogManualBrowseSelection()).cards.first)
    }

    private func requireSyntheticHost() throws {
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty, "The synthetic mounted card needs WindowServer")
    }

    private struct Content: View {
        @Bindable var fixture: Fixture

        @ViewBuilder
        private var content: some View {
            switch fixture.sample {
            case .card(let card):
                SkillCatalogReferenceCardContent(
                    card: card, language: NativeSkillCatalogMetadataLayoutTests.language,
                    palette: NativeSkillCatalogMetadataLayoutTests.palette
                )
            case .date(let label):
                SkillCatalogReferenceMetadataLine(
                    label: label, color: NativeSkillCatalogMetadataLayoutTests.palette.textMuted
                )
            }
        }

        var body: some View {
            let revision = fixture.revision
            VStack(alignment: .leading, spacing: 12) {
                content
                    .frame(width: fixture.width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        fixture.sizes[revision] = size
                    }
                    .id(revision)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.black)
            .environment(\.interfaceFontScale, 1)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private func sameSize(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
    }

    private func measure(_ message: String, fixture: Fixture, mount: Mount) async throws -> CGSize {
        try #require(mount.host.window === mount.window, "The real reference leaf must be mounted")
        let deadline = ContinuousClock.now + .seconds(3)
        var last: CGSize?
        var matches = 0
        var stable: CGSize?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let size = fixture.size, size.width.isFinite, size.height.isFinite,
               abs(size.width - fixture.width) <= 1, size.height > 4,
               size.height < mount.host.bounds.height {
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
        let detail = "\(message); revision=\(fixture.revision), width=\(fixture.width), observed=\(String(describing: fixture.size))"
        return try #require(stable, Comment(rawValue: detail))
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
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
