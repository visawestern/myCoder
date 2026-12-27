import Foundation
import Testing
@testable import MyCoderStorage

@Suite("Additional reviewed CMake, UI, document, quality, media, planning and research reference packs", .serialized)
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

    @Test("Quality pack preserves source-section selectors and distinct raw and attributed CC notices")
    func actualQualityPack() throws {
        let id = "reviewed-reference-pack-019"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "3d67489b0569aaf8b143f9909f774de4729e48c1f7fa8a07eaaf46c6e00dfa83")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 40 && Set(editions.map(\.guideID)).count == 40)
        #expect(editions.filter { $0.licenseID == "CC-BY-4.0" }.count == 6)
        #expect(editions.filter { $0.licenseID == "CC-BY-3.0" }.count == 16)
        #expect(editions.filter { $0.licenseID == "BSD-3-Clause" }.count == 9)
        #expect(editions.filter { $0.licenseID == "MIT" }.count == 9)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var explicitAnchors = 0
        var headingSelectors = 0
        var separateNotices = 0
        for (row, edition) in zip(rows, editions) {
            let p = try #require(row["provenance"] as? [String: Any])
            let review = try #require(p["independentReview"] as? [String: Any])
            let oneBased = try #require(review["sourceCandidateIndex"] as? Int)
            let zeroBased = try #require(review["sourceCandidateOriginalZeroBasedIndex"] as? Int)
            #expect(oneBased == zeroBased + 1 && oneBased > 0)
            let raw = try #require(p["licenseSHA256"] as? String)
            let notice = try #require(edition.licenseNotice)
            if let stored = p["licenseNoticeSHA256"] as? String {
                separateNotices += 1
                #expect(raw != stored)
                #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
                #expect(p["licenseNoticeKind"] as? String == "cc-attributed-source-license-link-and-changes")
            } else {
                #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == raw)
            }
            let path = try #require(p["path"] as? String)
            if let anchor = p["sourceAnchor"] as? String {
                let line = try #require(p["sourceAnchorStartLine"] as? Int)
                let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
                #expect(edition.sourceLocator == path + "#" + anchor)
                #expect(line > 0 && VersionedSkillCatalogIdentity.validDigest(digest))
                switch p["sourceAnchorKind"] as? String {
                case "upstream-explicit-anchor": explicitAnchors += 1
                case "editorial-heading-selector": headingSelectors += 1
                default: Issue.record("Unknown source section kind")
                }
            } else {
                #expect(edition.sourceLocator == path)
            }
        }
        #expect(explicitAnchors == 25 && headingSelectors == 4 && separateNotices == 22)
    }

    @Test("Five silent local MoviePy references retain the complete exact MIT notice")
    func actualMoviePyPack() throws {
        let id = "reviewed-reference-pack-020"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "33bd47e08c2aeccf1c4ccc98bbc1c0b86551b6effc4c3e297a120dd6969269dc")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 5 && Set(editions.map(\.guideID)).count == 5)
        for edition in editions {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:Zulko/moviepy")
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "05ecc6144af83d1b87b64f3e36f4367349ac4486afbf29e57341b7c4745dd38a")
        }
    }

    @Test("Quantitative planning pack keeps exact independent BSD rights by upstream source")
    func actualPlanningPack() throws {
        let id = "reviewed-reference-pack-021"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "f8bf70a27d467fd2ecd6a7eababbd076319b91c35a7bb0c1db79399475c700cb")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 32 && Set(editions.map(\.guideID)).count == 32)
        let rights = [
            "github:networkx/networkx": "5b433b90f755eb9bbd06feff1d1a4f5f232c5208a185694199e45fa95d762792",
            "github:scipy/scipy": "c29fb8e5936f33237a8b15256b4c6e93037f05bbf58c3d7b5755aede4c200173",
            "github:numpy/numpy": "01fb016849aa427edb1bbbbd55f91c26ca6cadb32a5b20e7f000655dd05b0760",
            "github:hgrecco/pint": "46e43fb463fe2e0e28b32c900bbbdb6f376959df3936e1c134566860a55b2112"
        ]
        #expect(editions.filter { $0.sourceOrigin == "github:networkx/networkx" }.count == 10)
        #expect(editions.filter { $0.sourceOrigin == "github:scipy/scipy" }.count == 14)
        #expect(editions.filter { $0.sourceOrigin == "github:numpy/numpy" }.count == 3)
        #expect(editions.filter { $0.sourceOrigin == "github:hgrecco/pint" }.count == 5)
        for edition in editions {
            #expect(edition.licenseID == "BSD-3-Clause")
            let expected = try #require(rights[edition.sourceOrigin])
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == expected)
        }
    }

    @Test("Research pack keeps current-fact methodology distinct from local source and section receipts")
    func actualResearchPack() throws {
        let id = "reviewed-reference-pack-022"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "0b3e3074395fa0979b3789c60ff0111505135dbf0550f00454d4206da6f49cd6")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 46 && Set(editions.map(\.guideID)).count == 46)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var sourceSections = 0
        var attributed = 0
        for (row, edition) in zip(rows, editions) {
            let p = try #require(row["provenance"] as? [String: Any])
            let path = try #require(p["path"] as? String)
            let raw = try #require(p["licenseSHA256"] as? String)
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
            if let anchor = p["sourceAnchor"] as? String {
                sourceSections += 1
                #expect(edition.licenseID == "BSD-3-Clause")
                #expect(edition.sourceOrigin == "github:scikit-learn/scikit-learn")
                let line = try #require(p["sourceAnchorStartLine"] as? Int)
                let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
                #expect(edition.sourceLocator == path + "#" + anchor)
                #expect(line > 0 && VersionedSkillCatalogIdentity.validDigest(digest))
                #expect(raw == stored)
            } else {
                attributed += 1
                #expect(edition.licenseID == "CC-BY-4.0")
                #expect(edition.sourceOrigin == "github:github/docs")
                #expect(edition.sourceLocator == path)
                #expect(raw != stored)
            }
        }
        #expect(sourceSections == 31 && attributed == 15)
    }

    @Test("PostgreSQL17 pack retains 38 exact full-license logical guides and 31 source sections")
    func actualPostgreSQLPack() throws {
        let id = "reviewed-reference-pack-023"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "877c8c08d3d52cd05393b830b7c18baf62d7a3eb06ba56dca7e060314481d050")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 38 && Set(editions.map(\.guideID)).count == 38)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var anchored = 0
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "PostgreSQL" && edition.sourceOrigin == "github:postgres/postgres")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            let raw = try #require(p["licenseSHA256"] as? String)
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            #expect(raw == "9bf20ee493926a7e17a74bc7f05089fbc014269667b1540bc35a6b194a40c9de")
            #expect(raw == stored && VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == raw)
            let path = try #require(p["path"] as? String)
            if let anchor = p["sourceAnchor"] as? String {
                anchored += 1
                let line = try #require(p["sourceAnchorStartLine"] as? Int)
                let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
                #expect(edition.sourceLocator == path + "#" + anchor)
                #expect(line > 0 && VersionedSkillCatalogIdentity.validDigest(digest))
            } else {
                #expect(edition.sourceLocator == path)
            }
        }
        #expect(anchored == 31)
    }

    @Test("Defensive reference pack retains exact reviewed source and rights receipts without execution")
    func actualDefensiveReferencePack() throws {
        let id = "reviewed-reference-pack-024"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "b72ab5aef0166e11ec9cfb0bedeb95f0e8b050f60c52fa96ad9e471845b99a4c")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 40 && Set(editions.map(\.guideID)).count == 40)
        #expect(editions.filter { $0.licenseID == "BSD-3-Clause" }.count == 2)
        #expect(editions.filter { $0.licenseID == "MIT" }.count == 6)
        #expect(editions.filter { $0.licenseID == "CC-BY-4.0" }.count == 23)
        #expect(editions.filter { $0.licenseID == "CC0-1.0" }.count == 4)
        #expect(editions.filter { $0.licenseID == "CC-BY-3.0" }.count == 5)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var anchored = 0
        for (row, edition) in zip(rows, editions) {
            let p = try #require(row["provenance"] as? [String: Any])
            let path = try #require(p["path"] as? String)
            let raw = try #require(p["licenseSHA256"] as? String)
            let stored = p["licenseNoticeSHA256"] as? String ?? raw
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
            if let selector = p["sourceAnchor"] as? String {
                anchored += 1
                #expect(edition.sourceLocator == path + "#" + selector)
            } else {
                #expect(edition.sourceLocator == path)
            }
        }
        #expect(anchored == 39)
    }

    @Test("Matplotlib reference rights remain the actual project-specific license, not a substituted SPDX ID")
    func actualMatplotlibPack() throws {
        let id = "reviewed-reference-pack-025"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "278f06bc9d79381b8f192a6e9b1062fa6f22cf88009e329af34904a57bfb042a")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 22 && Set(editions.map(\.guideID)).count == 22)
        for edition in editions {
            #expect(edition.licenseID == "LicenseRef-Matplotlib")
            #expect(edition.sourceOrigin == "github:matplotlib/matplotlib")
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 4_830)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "5a1a81ea301728c8bba2933da832c0cd62229daf20893a024ab3d53244468dbc")
        }
    }

    @Test("Local handoff pack keeps exact original and corrected source review receipt identities")
    func actualHandoffPack() throws {
        let id = "reviewed-reference-pack-026"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "3083ad270d5cfbbc968e2a3c050db45dee46381942c528613dfd7a8e6024699e")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 18 && Set(editions.map(\.guideID)).count == 18)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var corrected = 0
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "CC-BY-4.0")
            let p = try #require(row["provenance"] as? [String: Any])
            let review = try #require(p["independentReview"] as? [String: Any])
            let idx = try #require(review["sourceCandidateIndex"] as? Int)
            let prior = try #require(review["sourceCandidateOriginalZeroBasedIndex"] as? Int)
            #expect(idx == prior + 1 && idx > 0)
            let receipt = try #require(review["independentReviewReceiptBlob"] as? String)
            if receipt == "2b74eb6ddc7b93f2bcd2f1a59900144669e61fda" {
                corrected += 1
            } else {
                #expect(receipt == "0374ac191285a9667f326cab3ad9a3a502128a34")
            }
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
            #expect(row["guidanceExcerptCandidate"] == nil)
        }
        #expect(corrected == 3)
    }

    @Test("Go1.24 reference pack retains full BSD notice, exact source and declared release evidence")
    func actualGoPack() throws {
        let id = "reviewed-reference-pack-027"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "ad4a926d96b37f4ef9af1d1a0f40daa29dfcf583efb9564c36660e9a2e5de44e")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 37 && Set(editions.map(\.guideID)).count == 37)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var sections = 0
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "BSD-3-Clause" && edition.sourceOrigin == "github:golang/go")
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "911f8f5782931320f5b8d1160a76365b83aea6447ee6c04fa6d5591467db9dad")
            let p = try #require(row["provenance"] as? [String: Any])
            #expect(p["upstreamVersionDeclared"] as? String == "go1.24.0")
            let path = try #require(p["path"] as? String)
            if let section = p["sourceAnchor"] as? String {
                sections += 1
                #expect(edition.sourceLocator == path + "#" + section)
            } else {
                #expect(edition.sourceLocator == path)
            }
        }
        #expect(sections == 15)
    }

    @Test("Pillow local image guide pack preserves the exact full MIT-CMU notice")
    func actualPillowPack() throws {
        let id = "reviewed-reference-pack-028"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "099d3902e6d7ff48801e4c68092eb183e86167a0b2e6ae24b6046aca090937af")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 28 && Set(editions.map(\.guideID)).count == 28)
        for edition in editions {
            #expect(edition.licenseID == "MIT-CMU" && edition.sourceOrigin == "github:python-pillow/Pillow")
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_453)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "17f240ae101143707e5e7303a5d800450d9ccc7475b463cedb555cefdb3c6ece")
        }
    }

    @Test("NumPy reference pack has 40 exact distinct source sections and full BSD notice")
    func actualNumPyPack() throws {
        let id = "reviewed-reference-pack-029"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "edd4915f40c67723eb6f384704ef1c25cf8af672772d9b32cbad40c6ee81514b")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 40 && Set(editions.map(\.guideID)).count == 40)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "BSD-3-Clause" && edition.sourceOrigin == "github:numpy/numpy")
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "1be1df33863f97a7bc1c4d67980bd6c69c9a6fef0a5ee76e6ad6cb91e56e8491")
            let p = try #require(row["provenance"] as? [String: Any])
            let path = try #require(p["path"] as? String)
            let anchor = try #require(p["sourceAnchor"] as? String)
            let line = try #require(p["sourceAnchorStartLine"] as? Int)
            let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(line > 0 && VersionedSkillCatalogIdentity.validDigest(digest))
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 40)
    }

}
