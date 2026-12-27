import Foundation
import Testing
@testable import MyCoderStorage

@Suite("Newest independently reviewed local reference packs", .serialized)
struct VersionedReviewedReferencePackNewestTests {

    @Test("FastAPI reference pack preserves 40 exact local design sections and complete MIT root notice")
    func actualFastAPIPack() throws {
        let id = "reviewed-reference-pack-043"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "ce8dd2807096e659208b08209d14c2c56cd0911a03da50217b76dcb82f9a21a4")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 40 && Set(editions.map(\.guideID)).count == 40)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:fastapi/fastapi")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_086)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "4ec89ffc81485b97fec584b2d4a961032eeffe834453894fd9c1274906cc744e")
            #expect(p["upstreamVersionDeclared"] as? String == "0.115.14")
            #expect(p["sourceAnchorKind"] as? String == "editorial-heading-selector")
            let anchor = try #require(p["sourceAnchor"] as? String)
            let path = try #require(p["path"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
            let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(digest))
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 40)
    }

    @Test("Python style pack preserves exact independent Black, pydocstyle and isort notices")
    func actualPythonStylePack() throws {
        let id = "reviewed-reference-pack-044"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "79023a7118682c1728487ab2252ff6208394cc604c1973978ad0125c669e61a5")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 35 && Set(editions.map(\.guideID)).count == 35)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var counts: [String: Int] = [:]
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            let bytes = Data(notice.utf8)
            let digest = VersionedSkillCatalogIdentity.digest(bytes)
            counts[edition.sourceOrigin, default: 0] += 1
            switch edition.sourceOrigin {
            case "github:psf/black":
                #expect(bytes.count == 1_080 && digest == "9c0428f0c3b4779850cf5bd96e11aaa8afc72d4a86d4a36223d7aba2e58d6e00")
                #expect(p["upstreamVersionDeclared"] as? String == "25.1.0")
            case "github:PyCQA/pydocstyle":
                #expect(bytes.count == 1_210 && digest == "2449878c93af4d10bbdb6618ac26d18877e0b893ecff597532b3867c4458aa93")
                #expect(p["upstreamVersionDeclared"] as? String == "6.3.0")
            case "github:PyCQA/isort":
                #expect(bytes.count == 1_089 && digest == "063294001c3d523dbacbab9dd54ac229982756ccaf592ca53240b2b0cdd82065")
                #expect(p["upstreamVersionDeclared"] as? String == "6.0.1")
            default:
                Issue.record("Unexpected Python style reference origin")
            }
            #expect(digest == p["licenseSHA256"] as? String)
            #expect(p["sourceAnchorKind"] as? String == "editorial-exact-source-section-selector")
            let anchor = try #require(p["sourceAnchor"] as? String)
            let path = try #require(p["path"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
            let section = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(section))
        }
        #expect(counts == ["github:psf/black": 15, "github:PyCQA/pydocstyle": 12, "github:PyCQA/isort": 8])
    }

    @Test("SQLAlchemy local design reference pack preserves actual literal RST anchors and MIT notice")
    func actualSQLAlchemyPack() throws {
        let id = "reviewed-reference-pack-045"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "cf741e99a7fbaa25bc5acc62176aad91f8a6e2f05bc9f2ac0ed9773e173cd178")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 42 && Set(editions.map(\.guideID)).count == 42)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:sqlalchemy/sqlalchemy")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_100)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "9821720b58d4a565b61321007a8ad43ab6991a3959e66cd5db4dd9eae69c7dfc")
            #expect(p["upstreamVersionDeclared"] as? String == "2.0.41")
            #expect(p["sourceAnchorKind"] as? String == "literal-rst-anchor")
            let anchor = try #require(p["sourceAnchor"] as? String)
            let path = try #require(p["path"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
            let section = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(section))
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 42)
    }

    @Test("Serde local reference pack has exact pinned chosen MIT notices, two releases and 35 sections")
    func actualSerdePack() throws {
        let id = "reviewed-reference-pack-046"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "988b8c52d88729a728c68699e127c1cef6244335320bb3ad25d4298d672eca64")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 35 && Set(editions.map(\.guideID)).count == 35)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var counts: [String: Int] = [:]
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            let bytes = Data(notice.utf8)
            let raw = try #require(p["licenseSHA256"] as? String)
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            #expect(raw == "23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3")
            #expect(VersionedSkillCatalogIdentity.digest(Data(bytes.prefix(1_023))) == raw)
            #expect(raw != stored && VersionedSkillCatalogIdentity.digest(bytes) == stored)
            #expect(p["licenseNoticeKind"] as? String == "complete-selected-mit-license-with-source-credit")
            counts[edition.sourceOrigin, default: 0] += 1
            if edition.sourceOrigin == "github:serde-rs/serde" {
                #expect(p["upstreamVersionDeclared"] as? String == "1.0.228")
                #expect(p["commit"] as? String == "a866b336f14aa57a07f0d0be9f8762746e64ecb4")
            } else {
                #expect(edition.sourceOrigin == "github:serde-rs/json")
                #expect(p["upstreamVersionDeclared"] as? String == "1.0.145")
                #expect(p["commit"] as? String == "efa66e3a1d61459ab2d325f92ebe3acbd6ca18b1")
            }
            #expect(p["sourceAnchorKind"] as? String == "editorial-source-section-selector")
            let anchor = try #require(p["sourceAnchor"] as? String)
            let path = try #require(p["path"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLine"] as? Int)
            let section = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end >= start && VersionedSkillCatalogIdentity.validDigest(section))
        }
        #expect(counts == ["github:serde-rs/serde": 19, "github:serde-rs/json": 16])
        #expect(Set(editions.map(\.sourceLocator)).count == 35)
    }

}
