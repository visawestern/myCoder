import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

@MainActor
@Suite("RepoRoot — robust repo-relative paths (audit B6)")
struct RepoRootTests {

    @Test func rootContainsPackageManifest() {
        let manifest = RepoRoot.url.appendingPathComponent("Package.swift")
        #expect(FileManager.default.fileExists(atPath: manifest.path),
                "RepoRoot.url should point at a directory containing Package.swift")
    }

    @Test(arguments: [true, false])
    func sourceTextReadsFixtureOrReportsMissingFile(fixtureExists: Bool) throws {
        let relativePath = fixtureExists
            ? "myCoder/CoreTests/RepoRootTests.swift"
            : "myCoder/CoreTests/MissingRepoRootFixture-\(UUID().uuidString).swift"
        let result = Result { try RepoRoot.sourceText(relativePath) }
        if fixtureExists {
            let expected = try Data(contentsOf: URL(fileURLWithPath: #filePath))
            let actual = try result.get()
            #expect(Data(actual.utf8) == expected)
        } else {
            guard case .failure(let error) = result else {
                Issue.record("Reading a missing fixture must fail")
                return
            }
            #expect((error as? CocoaError)?.code == .fileReadNoSuchFile)
        }
    }

    @Test func urlIsStableAcrossCalls() {
        #expect(RepoRoot.url == RepoRoot.url)
    }
}
