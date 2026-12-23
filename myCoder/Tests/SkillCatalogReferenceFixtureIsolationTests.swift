import Foundation
import Testing
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// Local, synthetic files through the real read-only bundle reader.
/// No AppState, app bundle, mounted view, user defaults or installed skills.
@Suite("Read-only reference bundle fixture isolation")
struct SkillCatalogReferenceFixtureIsolationTests {
    @Test("Two same-named resources return only their respective synthetic card")
    func explicitBundleOwnership() throws {
        try SyntheticFixtureDirectory.withDirectory { first in
            try SyntheticFixtureDirectory.withDirectory { second in
                let left = try makeBundle(in: first, contents: payload(id: "left-card"))
                let right = try makeBundle(in: second, contents: payload(id: "right-card"))
                #expect(left.resource.lastPathComponent == right.resource.lastPathComponent)
                let leftDocument = try #require(SkillCatalogReferenceBundleLogic.read(left.bundle))
                let rightDocument = try #require(SkillCatalogReferenceBundleLogic.read(right.bundle))
                #expect(leftDocument.skills.map(\.id) == ["left-card"])
                #expect(rightDocument.skills.map(\.id) == ["right-card"])
            }
        }
    }

    @Test("A resource linked outside its bundle and malformed JSON are unavailable, not empty catalogs")
    func failsClosedForForeignResourceAndMalformedJSON() throws {
        try SyntheticFixtureDirectory.withDirectory { donorRoot in
            let donor = try makeBundle(in: donorRoot, contents: payload(id: "donor-card"))
            try SyntheticFixtureDirectory.withDirectory { linkedRoot in
                let linked = try makeBundle(in: linkedRoot, contents: nil, linkTo: donor.resource)
                if let found = linked.bundle.url(forResource: "agent_resource_catalog", withExtension: "json") {
                    #expect(found.resolvingSymlinksInPath() == donor.resource.resolvingSymlinksInPath())
                }
                #expect(SkillCatalogReferenceBundleLogic.read(linked.bundle) == nil)
            }
            let intact = try #require(SkillCatalogReferenceBundleLogic.read(donor.bundle))
            #expect(intact.skills.map(\.id) == ["donor-card"])
        }
        try SyntheticFixtureDirectory.withDirectory { malformedRoot in
            let malformed = try makeBundle(in: malformedRoot, contents: Data("not-json".utf8))
            #expect(SkillCatalogReferenceBundleLogic.read(malformed.bundle) == nil)
        }
    }

    private func payload(id: String) -> Data {
        Data("""
        {"version":2,"updatedAt":"2026-01-01","skills":[
          {"id":"\(id)","name":"Synthetic card","description":"Fixture only","category":"Examples",
           "version":"1.0","sourceRepo":"local-fixture"}
        ],"mcpServers":[]}
        """.utf8)
    }

    private func makeBundle(in fixture: SyntheticFixtureDirectory, contents: Data?,
                            linkTo: URL? = nil) throws -> (bundle: Bundle, resource: URL) {
        // The hierarchy uses fixed literal component names below the owned fixture.
        let bundleURL = fixture.root.appendingPathComponent("ReferenceFixture.bundle", isDirectory: true)
        let bundleContents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let resources = bundleContents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try #require(resources.resolvingSymlinksInPath().path.hasPrefix(fixture.root.resolvingSymlinksInPath().path + "/"))
        let plist: [String: String] = [
            "CFBundleIdentifier": "local.reference.fixture.\(UUID().uuidString)",
            "CFBundlePackageType": "BNDL"
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: bundleContents.appendingPathComponent("Info.plist"))
        let resource = resources.appendingPathComponent("agent_resource_catalog.json")
        if let contents {
            try contents.write(to: resource)
        } else if let linkTo {
            try FileManager.default.createSymbolicLink(at: resource, withDestinationURL: linkTo)
        }
        return (try #require(Bundle(url: bundleURL)), resource)
    }
}
