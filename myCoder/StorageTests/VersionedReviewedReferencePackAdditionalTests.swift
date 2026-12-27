import Foundation
import Testing
@testable import MyCoderStorage

@Suite("Additional reviewed CMake, UI and document reference packs", .serialized)
struct VersionedReviewedReferencePackAdditionalTests {
    @Test("CMake pack retains exact full raw BSD notice and immutable editions")
    func actualCMakePack() throws {
        let id = "reviewed-reference-pack-016"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "172d0eecdde67f6cb0c4986d4679793ae47935c31ec4dec3960747be726439e2")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 45)
        #expect(Set(editions.map(\.guideID)).count == 45)
        for edition in editions {
            #expect(edition.licenseID == "BSD-3-Clause")
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "0676e30827684487aa0ea8f72f01e9460a6320fa34a2888df0ad1dd3e8a06eb8")
        }
    }

    @Test("UI pack keeps primary and supplemental rights receipts, including current W3C notice")
    func actualReviewedUIPack() throws {
        let id = "reviewed-reference-pack-017"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "c318815fc4ec926b1e5a6406763577691ad3ed58e2d9dc3ee739f101ed01ed93")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 38)
        #expect(editions.filter { $0.licenseID == "CC-BY-4.0" }.count == 16)
        #expect(editions.filter { $0.licenseID == "W3C-20150513" }.count == 17)
        #expect(editions.filter { $0.licenseID == "MIT" }.count == 5)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var currentW3CNotices = 0
        for (row, edition) in zip(rows, editions) {
            let p = try #require(row["provenance"] as? [String: Any])
            let raw = try #require(p["licenseSHA256"] as? String)
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            let notice = try #require(edition.licenseNotice)
            #expect(raw != stored && VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
            if notice.contains("https://www.w3.org/copyright/software-license-2023/") {
                currentW3CNotices += 1
                #expect(notice.contains("World Wide Web Consortium"))
                #expect(!notice.contains("MIT, ERCIM, Keio, Beihang"))
                #expect(notice.contains("All Rights Reserved"))
            }
            if edition.licenseID == "W3C-20150513" {
                #expect(p["licenseEvidenceKind"] as? String == "repository-policy-statement")
                #expect(raw == "232da9c6c2b9f7e19e5d85cc7cf43760d80b7c4174406ac6404fa2c1b51d531b")
            }
        }
        // 17 own W3C drafts and two React editions with supplemental geometry rights.
        #expect(currentW3CNotices == 19)
    }

    @Test("Document pack keeps 31 actual anchored and 16 whole-source editions with complete root notices")
    func actualDocumentPack() throws {
        let id = "reviewed-reference-pack-018"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "271ded9f83b48538104c191ec506f05c01c7d5a1befd0b724d5139a221af1d5a")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 47)
        #expect(Set(editions.map(\.guideID)).count == 47)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var anchored = 0
        for (row, edition) in zip(rows, editions) {
            let p = try #require(row["provenance"] as? [String: Any])
            let path = try #require(p["path"] as? String)
            let raw = try #require(p["licenseSHA256"] as? String)
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            let notice = try #require(edition.licenseNotice)
            #expect(raw == stored && VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == raw)
            #expect(edition.licenseID == "MIT" || edition.licenseID == "BSD-2-Clause")
            if let anchor = p["sourceAnchor"] as? String {
                anchored += 1
                let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
                let line = try #require(p["sourceAnchorStartLine"] as? Int)
                #expect(edition.sourceLocator == path + "#" + anchor)
                #expect(line > 0 && VersionedSkillCatalogIdentity.validDigest(digest))
            } else {
                #expect(edition.sourceLocator == path)
            }
        }
        #expect(anchored == 31)
    }
}
