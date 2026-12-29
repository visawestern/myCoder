import AppKit
import Foundation
import Testing
@testable import MyCoderUI
import MyCoderStorage

@MainActor
@Suite("myCoder logo resources")
struct LogoBundleResolutionTests {
    @Test func loadsRealMark() throws {
        let image = try #require(MiMoLogoLoader.image)
        #expect(image.isValid)
        #expect(image.size.width > 0)
        #expect(MiMoLogoLoader.resourceBundle.bundleURL == AgentResourceCatalog.catalogBundle.bundleURL)
    }

    @Test func relocatedAppReadsPackagedMarkWithoutBuildCache() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Relocated.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        let storage = resources.appendingPathComponent("myCoder_MyCoderStorage.bundle")
        try files.createDirectory(at: storage, withIntermediateDirectories: true)
        defer { do { try files.removeItem(at: root) } catch { Issue.record(error) } }
        let source = try #require(AgentResourceCatalog.catalogBundle.url(
            forResource: "myCoderMark", withExtension: "png"))
        try files.copyItem(at: source, to: storage.appendingPathComponent("myCoderMark.png"))
        let bundle = try #require(Bundle(url: app))
        let resolved = MiMoLogoLoader.resolveBundle(in: bundle)
        let url = try #require(resolved.url(forResource: MiMoLogoLoader.resourceName, withExtension: "png"))
        #expect(url.deletingLastPathComponent().resolvingSymlinksInPath().path == storage.resolvingSymlinksInPath().path)
        #expect(NSImage(contentsOf: url)?.isValid == true)
    }
}
