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

    @Test("Scikit-image reference pack retains the exact per-file license map and complete root notice")
    func actualScikitImagePack() throws {
        let id = "reviewed-reference-pack-047"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "7d04b71689f71871e276e9f0fd8df33851281f4a16a1b726a2f42f7e4cd48926")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 35 && Set(editions.map(\.guideID)).count == 35)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var thresholding = 0
        for (row, edition) in zip(rows, editions) {
            #expect(edition.sourceOrigin == "github:scikit-image/scikit-image")
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 6_435)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "611d3207504dcb4a808df209d2e7c9b4f2e89fe690f84735c0d548160966b527")
            let content = try #require(row["content"] as? [String: Any])
            #expect(content["kind"] as? String == "reviewedBody")
            let p = try #require(row["provenance"] as? [String: Any])
            let path = try #require(p["path"] as? String)
            if path == "skimage/filters/thresholding.py" {
                thresholding += 1
                #expect(edition.licenseID == "BSD-2-Clause")
            } else {
                #expect(edition.licenseID == "BSD-3-Clause")
            }
            #expect(p["applicableFileLicenseID"] as? String == edition.licenseID)
            #expect(p["upstreamVersionDeclared"] as? String == "0.25.2")
            #expect(p["sourceAnchorKind"] as? String == "editorial-exact-function-selector")
            let anchor = try #require(p["sourceAnchor"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
            let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(digest))
        }
        #expect(thresholding == 3 && Set(editions.map(\.sourceLocator)).count == 35)
    }

    @Test("SymPy elementary math reference pack preserves complete multi-notice BSD root license and exact sections")
    func actualSymPyPack() throws {
        let id = "reviewed-reference-pack-048"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "922594eeec8dda81eb7fe175337fc69b203fb70d94f17c35042fab6123b75bdb")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 38 && Set(editions.map(\.guideID)).count == 38)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "BSD-3-Clause" && edition.sourceOrigin == "github:sympy/sympy")
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 7_885)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "07a5e9819f727b4986ad2829c7a29a6320d42575f720eb24d71b7fef573a0286")
            let p = try #require(row["provenance"] as? [String: Any])
            #expect(p["upstreamVersionDeclared"] as? String == "1.14.0")
            #expect(p["sourceAnchorKind"] as? String == "editorial-explicit-heading-or-subsection-selector")
            let path = try #require(p["path"] as? String)
            let anchor = try #require(p["sourceAnchor"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
            let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(digest))
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 38)
    }

    @Test("SwiftUI local library guides retain three exact independent releases, MIT notices and Git line selectors")
    func actualSwiftUILibraryPack() throws {
        let id = "reviewed-reference-pack-049"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "b09408993dd595b7323e453a51d94b363cc42f08f7b6fb369ba1fee6bbe199b1")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 36 && Set(editions.map(\.guideID)).count == 36)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var counts: [String: Int] = [:]
        var sections = 0
        var sourceTaxonomyRefinements = 0
        var uiKitSnapshots = 0
        var appKitSnapshots = 0
        var neutralSnapshots = 0
        var isolatedHosts = 0
        var neutralReducers = 0
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            let bytes = Data(notice.utf8)
            let digest = VersionedSkillCatalogIdentity.digest(bytes)
            counts[edition.sourceOrigin, default: 0] += 1
            switch edition.sourceOrigin {
            case "github:pointfreeco/swift-snapshot-testing":
                #expect(bytes.count == 1_073 && digest == "5b31e3500e1add0ccd688abaa98c9a4086200a4a738e780760b57be97f5f6a4d")
                #expect(p["upstreamVersionDeclared"] as? String == "1.18.7")
            case "github:nalexn/ViewInspector":
                #expect(bytes.count == 1_063 && digest == "96d567c22c145707eef4202619d170470b987b7abab987944670bfd88f27380b")
                #expect(p["upstreamVersionDeclared"] as? String == "0.10.2")
            case "github:pointfreeco/swift-composable-architecture":
                #expect(bytes.count == 1_073 && digest == "d6223684f3dccee7f72cf51a3272db01fe1c5bc3e3a06c39f367517ed112a742")
                #expect(p["upstreamVersionDeclared"] as? String == "1.20.2")
            default:
                Issue.record("Unexpected SwiftUI reference origin")
            }
            #expect(digest == p["licenseSHA256"] as? String)
            let path = try #require(p["path"] as? String)
            let stack = try #require(edition.stack)
            if p["taxonomyRefinement"] != nil {
                sourceTaxonomyRefinements += 1
                if edition.sourceOrigin == "github:pointfreeco/swift-snapshot-testing" {
                    if path.hasSuffix("/SwiftUIView.swift") {
                        uiKitSnapshots += 1
                        #expect(Set(["UIKit", "iOS", "tvOS"]).isSubset(of: Set(stack)))
                        #expect(!stack.contains("macOS") && !stack.contains("AppKit"))
                    } else if path.hasSuffix("/NSView.swift") || path.hasSuffix("/NSImage.swift") {
                        appKitSnapshots += 1
                        #expect(Set(["AppKit", "macOS"]).isSubset(of: Set(stack)))
                        #expect(!stack.contains("SwiftUI") && !stack.contains("UIKit"))
                    } else {
                        neutralSnapshots += 1
                        #expect(stack == ["Swift", "SnapshotTesting"])
                    }
                } else if edition.sourceOrigin == "github:nalexn/ViewInspector" {
                    isolatedHosts += 1
                    #expect(edition.tags.contains("isolated-host-fixture"))
                    #expect(Set(["AppKit", "UIKit"]).isSubset(of: Set(stack)))
                } else {
                    neutralReducers += 1
                    #expect(stack == ["Swift", "Composable Architecture"])
                }
            }
            if let anchor = p["sourceAnchor"] as? String {
                sections += 1
                let start = try #require(p["sourceAnchorStartLine"] as? Int)
                let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
                let section = try #require(p["sourceAnchorSectionSHA256"] as? String)
                #expect(p["sourceAnchorKind"] as? String == "exact-git-line-range")
                #expect(anchor == "L\(start)-L\(end - 1)")
                #expect(edition.sourceLocator == path + "#" + anchor)
                #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(section))
            } else {
                #expect(edition.sourceLocator == path)
            }
        }
        #expect(counts == ["github:pointfreeco/swift-snapshot-testing": 12,
                           "github:nalexn/ViewInspector": 14, "github:pointfreeco/swift-composable-architecture": 10])
        #expect(sections == 19)
        #expect(sourceTaxonomyRefinements == 21)
        #expect(uiKitSnapshots == 3 && appKitSnapshots == 2 && neutralSnapshots == 7)
        #expect(isolatedHosts == 3 && neutralReducers == 6)
    }

    @Test("Catch2 reference pack retains complete exact Boost license and both distinct generator source ranges")
    func actualCatch2Pack() throws {
        let id = "reviewed-reference-pack-050"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "50d9f9000d6275ef9710de65ef73a0f6ffec97b1d1a3df5674695c2bd238d6a0")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 35 && Set(editions.map(\.guideID)).count == 35)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var generatorRanges: Set<String> = []
        var sections = 0
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "BSL-1.0" && edition.sourceOrigin == "github:catchorg/Catch2")
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_338)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "c9bff75738922193e67fa726fa225535870d2aa1059f91452c411736284ad566")
            let p = try #require(row["provenance"] as? [String: Any])
            #expect(p["upstreamVersionDeclared"] as? String == "3.8.1")
            let path = try #require(p["path"] as? String)
            if let anchor = p["sourceAnchor"] as? String {
                sections += 1
                let start = try #require(p["sourceAnchorStartLine"] as? Int)
                let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
                let section = try #require(p["sourceAnchorSectionSHA256"] as? String)
                #expect(edition.sourceLocator == path + "#" + anchor)
                #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(section))
                if p["sourceAnchorKind"] as? String == "exact-git-line-range" {
                    #expect(path == "src/catch2/generators/catch_generators_range.hpp")
                    #expect(anchor == "L\(start)-L\(end - 1)")
                    generatorRanges.insert(anchor)
                }
            } else {
                #expect(edition.sourceLocator == path)
            }
        }
        #expect(sections == 34 && generatorRanges == ["L20-L63", "L66-L104"])
        #expect(Set(editions.map(\.sourceLocator)).count == 35)
    }

    @Test("Itertools local iterator guide pack has full chosen MIT notice and 34 distinct Rustdoc sections")
    func actualItertoolsPack() throws {
        let id = "reviewed-reference-pack-051"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "112c5a7cb2cef79f10d02a31430ebef8e143dce01062eb0dcb572e46c47b2897")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 34 && Set(editions.map(\.guideID)).count == 34)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:rust-itertools/itertools")
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_043)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "7576269ea71f767b99297934c0b2367532690f8c4badc695edf8e04ab6a1e545")
            let p = try #require(row["provenance"] as? [String: Any])
            #expect(p["upstreamVersionDeclared"] as? String == "0.14.0")
            #expect(p["sourceAnchorKind"] as? String == "editorial-exact-rustdoc-method-selector")
            let path = try #require(p["path"] as? String)
            let anchor = try #require(p["sourceAnchor"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
            let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(digest))
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 34)
    }

}
