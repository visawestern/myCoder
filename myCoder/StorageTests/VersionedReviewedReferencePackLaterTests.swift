import Foundation
import Testing
@testable import MyCoderStorage

@Suite("Later independently reviewed local reference packs", .serialized)
struct VersionedReviewedReferencePackLaterTests {
    @Test("Polars 46 exact editorial docstring selectors and full raw MIT root notice")
    func actualPolarsPack() throws {
        let id = "reviewed-reference-pack-030"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "bf9082ab7654eea51e1a387e06e98c2b185f1e99577dc994ab5a368014872683")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 46 && Set(editions.map(\.guideID)).count == 46)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:pola-rs/polars")
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_143)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "4d20ca90c471a6f3d736055da756db1ce24038c2869a4df5c78be5668dafa15b")
            let p = try #require(row["provenance"] as? [String: Any])
            let path = try #require(p["path"] as? String)
            let anchor = try #require(p["sourceAnchor"] as? String)
            let line = try #require(p["sourceAnchorStartLine"] as? Int)
            let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(p["sourceAnchorKind"] as? String == "editorial-python-api-docstring-selector")
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(line > 0 && VersionedSkillCatalogIdentity.validDigest(digest))
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 46)
    }

    @Test("Packaging reference pack selects exact permissible BSD or MIT rights rather than claiming Apache delivery")
    func actualPackagingPack() throws {
        let id = "reviewed-reference-pack-031"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "a226134acd1b0a4d8550797ee4d46b38983e42eba83b5be62991a2172dbadbbf")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 30 && Set(editions.map(\.guideID)).count == 30)
        #expect(editions.filter { $0.licenseID == "BSD-2-Clause" }.count == 14)
        #expect(editions.filter { $0.licenseID == "MIT" }.count == 14)
        #expect(editions.filter { $0.licenseID == "BSD-3-Clause" }.count == 2)
        let rights = [
            "github:pypa/packaging": "b70e7e9b742f1cc6f948b34c16aa39ffece94196364bc88ff0d2180f0028fac5",
            "github:pypa/build": "aaf9a29ca5907971ccf07de025375db34539a8d5eeebce20b46099805722106f",
            "github:pypa/setuptools": "86da0f01aeae46348a3c3d465195dc1ceccde79f79e87769a64b8da04b2a4741",
            "github:pypa/wheel": "30c23618679108f3e8ea1d2a658c7ca417bdfc891c98ef1a89fa4ff0c9828654",
            "github:pypa/flit": "35b4f1dec512e617077fd6980dbb43ef8c2887adc5d0185edb4c04da175dd816"
        ]
        for edition in editions {
            let expected = try #require(rights[edition.sourceOrigin])
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == expected)
        }
        #expect(editions.filter { $0.sourceOrigin == "github:pypa/packaging" }.count == 14)
        #expect(editions.filter { $0.sourceOrigin == "github:pypa/build" }.count == 3)
        #expect(editions.filter { $0.sourceOrigin == "github:pypa/setuptools" }.count == 8)
        #expect(editions.filter { $0.sourceOrigin == "github:pypa/wheel" }.count == 3)
        #expect(editions.filter { $0.sourceOrigin == "github:pypa/flit" }.count == 2)
    }
    @Test("Browser reference pack retains distinct attributed, root and per-file rights receipts")
    func actualBrowserPack() throws {
        let id = "reviewed-reference-pack-032"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "296140781696654bb26dae42c1c8098893cdadc593097de3984afdb0974b4ec4")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 34 && Set(editions.map(\.guideID)).count == 34)
        #expect(editions.filter { $0.licenseID == "CC-BY-4.0" }.count == 18)
        #expect(editions.filter { $0.licenseID == "BSD-3-Clause" }.count == 9)
        #expect(editions.filter { $0.licenseID == "MIT" }.count == 2)
        #expect(editions.filter { $0.licenseID == "BSD-2-Clause" }.count == 5)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var sections = 0
        for (row, edition) in zip(rows, editions) {
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            let raw = try #require(p["licenseSHA256"] as? String)
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
            let path = try #require(p["path"] as? String)
            if let anchor = p["sourceAnchor"] as? String {
                sections += 1
                #expect(edition.sourceLocator == path + "#" + anchor)
            } else {
                #expect(edition.sourceLocator == path)
            }
            if edition.licenseID == "BSD-2-Clause" {
                #expect(edition.sourceOrigin == "github:WebKit/WebKit")
                #expect(p["licensePath"] as? String == path)
                #expect(p["licenseBlob"] as? String == p["sourceBlob"] as? String)
                #expect(raw == p["sourceSHA256"] as? String)
                #expect(raw != stored)
                let header = try #require(p["licenseHeaderSHA256"] as? String)
                #expect(VersionedSkillCatalogIdentity.validDigest(header))
            }
        }
        #expect(sections == 26)
    }

    @Test("Tokio local-concurrency references preserve the actual separate per-crate MIT notice")
    func actualTokioPack() throws {
        let id = "reviewed-reference-pack-033"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "47cd597c23e700c20e3de703bf0b5b65b4977078b11f138ed3e7e5528e24fa79")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 39 && Set(editions.map(\.guideID)).count == 39)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var macros = 0
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:tokio-rs/tokio")
            let p = try #require(row["provenance"] as? [String: Any])
            let path = try #require(p["licensePath"] as? String)
            let notice = try #require(edition.licenseNotice)
            let digest = VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
            if path == "tokio-macros/LICENSE" {
                macros += 1
                #expect(digest == "0b83dc40cba89b9922bb84b0a9c7d2768ce37c1d7e138b7424fd4549915778c9")
            } else {
                #expect(digest == "253cd04c6714889df2d32f3f64d669179a1c95c76ac43c40882c52eb06bc3552")
            }
            #expect(digest == p["licenseSHA256"] as? String)
        }
        #expect(macros == 1)
    }

    @Test("Pydantic reference pack retains 40 distinct source sections and full exact MIT notice")
    func actualPydanticPack() throws {
        let id = "reviewed-reference-pack-035"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "6718576ce2b36cfa5098fc043de3015b9d193086fe44601a088b3a293299d1f5")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 40 && Set(editions.map(\.guideID)).count == 40)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:pydantic/pydantic")
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_129)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "a9e186f3ca16b5eef84318e7a701721351a00cb7b8ae3a4394b67b49e3529ef3")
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

    @Test("Trimesh local geometry reference pack has full exact MIT notice and no repeated literal tags")
    func actualTrimeshPack() throws {
        let id = "reviewed-reference-pack-036"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "bf9ca1548f1cb9ec83eab10179729566fcc359718a3230fed87bb2a2e6984ab7")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 34 && Set(editions.map(\.guideID)).count == 34)
        for edition in editions {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:mikedh/trimesh")
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_090)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "fe27b5ef8710676cc85255da28a32f394e2ef3f4ce47075a1c732a9ea1d7bd03")
            #expect(Set(edition.tags.map { Data($0.utf8) }).count == edition.tags.count)
        }
        let first = try #require(editions.first)
        #expect(first.guideID == "reference-trimesh-mesh-constructor-raw")
        #expect(first.tags.filter { $0 == "trimesh" }.count == 1)
    }

    @Test("SQLite reference pack keeps exact source-specific public-domain declaration and bounded separate notice")
    func actualSQLitePack() throws {
        let id = "reviewed-reference-pack-037"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "edfb3f67aba320e30ba96a749fec1f715ac4c329067c404ca4e57533fc803ec7")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 35 && Set(editions.map(\.guideID)).count == 35)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var sections = 0
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "LicenseRef-SQLite-Public-Domain")
            #expect(edition.sourceOrigin == "github:sqlite/sqlite")
            let p = try #require(row["provenance"] as? [String: Any])
            #expect(p["licenseEvidenceKind"] as? String == "repository-policy-statement")
            let raw = try #require(p["licenseSHA256"] as? String)
            #expect(raw == "a7a58d6022c090c528e3167026167b3141d682efc6a3c188b473ba59f1788fc7")
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            let notice = try #require(edition.licenseNotice)
            #expect(raw != stored && VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
            let header = try #require(p["sourceHeaderSHA256"] as? String)
            #expect(VersionedSkillCatalogIdentity.validDigest(header))
            #expect(p["sourceHeaderStartLine"] as? Int == 1 && p["sourceHeaderEndLine"] as? Int == 9)
            let path = try #require(p["path"] as? String)
            if let anchor = p["sourceAnchor"] as? String {
                sections += 1
                #expect(edition.sourceLocator == path + "#" + anchor)
            } else {
                #expect(edition.sourceLocator == path)
            }
        }
        #expect(sections == 15)
    }

    @Test("PDF reference pack retains exact BSD root notice and distinct reviewed editions from 12 whole-source paths")
    func actualPDFPack() throws {
        let id = "reviewed-reference-pack-038"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "06a64b3acc8949c40eb7e59e449a3d3c482e4b0258c51b255b2b6e77fc9fe91b")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 28 && Set(editions.map(\.guideID)).count == 28)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "BSD-3-Clause" && edition.sourceOrigin == "github:py-pdf/pypdf")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_605)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "a97ac230e5f33ef10a5367a850eb01f91f1a0b064e34742c7794d2294557f524")
            #expect(p["licensePath"] as? String == "LICENSE")
            #expect(p["upstreamVersionDeclared"] as? String == "6.1.1")
            #expect(edition.sourceLocator == p["path"] as? String)
            #expect(p["sourceAnchor"] == nil)
            #expect(Set(edition.tags.map { Data($0.utf8) }).count == edition.tags.count)
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 12)
        #expect(Set(editions.map(\.sourceRevision)).count == 28)
    }

    @Test("Frictionless reference pack keeps exact MIT notice and 46 editorial sections")
    func actualFrictionlessPack() throws {
        let id = "reviewed-reference-pack-039"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "26ff67995d4432d2a7f48ba91168c53cb09ad0db2dfe352f05d2b6e2ce70285a")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 46 && Set(editions.map(\.guideID)).count == 46)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:frictionlessdata/frictionless-py")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_097)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "5f9048803ee2da9e8ab18f365e056a2b0c42ac4afab85381ccf0564e6a6025b1")
            #expect(p["upstreamVersionDeclared"] as? String == "5.18.1")
            let anchor = try #require(p["sourceAnchor"] as? String)
            let path = try #require(p["path"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
            let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
            let kind = try #require(p["sourceAnchorKind"] as? String)
            #expect(["editorial-markdown-heading-selector", "editorial-exact-source-section-selector"].contains(kind))
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(digest))
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 46)
    }

    @Test("DuckDB reference pack keeps exact local docs release and complete MIT notice")
    func actualDuckDBPack() throws {
        let id = "reviewed-reference-pack-040"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "50a4b36504eeaffe842d81ee0378d7481e5c669dbcf37da5807493a7320257c0")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 45 && Set(editions.map(\.guideID)).count == 45)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:duckdb/duckdb-web")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_072)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "7e17fd31249fa875cb3b1c5e05c6c3e99b75509f6a2804ca176c217834de1dcb")
            #expect(p["upstreamVersionDeclared"] as? String == "1.3")
            #expect(p["sourceAnchorKind"] as? String == "editorial-markdown-heading-selector")
            let anchor = try #require(p["sourceAnchor"] as? String)
            let path = try #require(p["path"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLineExclusive"] as? Int)
            let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end > start && VersionedSkillCatalogIdentity.validDigest(digest))
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 45)
    }

    @Test("Cargo local planning pack selects full MIT option with explicit source credit and exact sections")
    func actualCargoPack() throws {
        let id = "reviewed-reference-pack-041"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "adf10c3897b06b187fa4319fe39cadca6fac321c9ca1ec7c3e1c02703c262330")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 35 && Set(editions.map(\.guideID)).count == 35)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        var sections = 0
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "MIT" && edition.sourceOrigin == "github:rust-lang/cargo")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            #expect(p["licensePath"] as? String == "LICENSE-MIT")
            #expect(p["licenseSHA256"] as? String == "23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3")
            #expect(p["licenseNoticeKind"] as? String == "complete-selected-mit-license-with-explicit-source-credit")
            #expect(p["upstreamVersionDeclared"] as? String == "0.90.0")
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
            #expect(stored != p["licenseSHA256"] as? String)
            let path = try #require(p["path"] as? String)
            if let anchor = p["sourceAnchor"] as? String {
                sections += 1
                let start = try #require(p["sourceAnchorStartLine"] as? Int)
                let end = try #require(p["sourceAnchorEndLine"] as? Int)
                let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
                #expect(p["sourceAnchorKind"] as? String == "editorial-heading-selector")
                #expect(edition.sourceLocator == path + "#" + anchor)
                #expect(start > 0 && end >= start && VersionedSkillCatalogIdentity.validDigest(digest))
            } else {
                #expect(edition.sourceLocator == path)
            }
        }
        #expect(sections == 33 && Set(editions.map(\.sourceLocator)).count == 35)
    }

    @Test("Flutter reference pack preserves exact BSD notice, local API sections and per-file copyright")
    func actualFlutterPack() throws {
        let id = "reviewed-reference-pack-042"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "f31d450628cd53ea4cd507b300ab988ca9b5db29b61b87c615e081af1363ffaf")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 38 && Set(editions.map(\.guideID)).count == 38)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            #expect(edition.licenseID == "BSD-3-Clause" && edition.sourceOrigin == "github:flutter/flutter")
            let p = try #require(row["provenance"] as? [String: Any])
            let notice = try #require(edition.licenseNotice)
            #expect(Data(notice.utf8).count == 1_519)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "a598db94b6290ffbe10b5ecf911057b6a943351c727fdda9e5f2891d68700a20")
            #expect(p["upstreamVersionDeclared"] as? String == "3.29.2")
            let anchor = try #require(p["sourceAnchor"] as? String)
            let path = try #require(p["path"] as? String)
            let start = try #require(p["sourceAnchorStartLine"] as? Int)
            let end = try #require(p["sourceAnchorEndLine"] as? Int)
            let digest = try #require(p["sourceAnchorSectionSHA256"] as? String)
            let header = try #require(p["perFileCopyrightHeaderSHA256"] as? String)
            #expect(p["perFileCopyrightHeaderStartLine"] as? Int == 1 && p["perFileCopyrightHeaderEndLine"] as? Int == 3)
            #expect(p["sourceAnchorKind"] as? String == "editorial-dart-api-comment-selector")
            #expect(edition.sourceLocator == path + "#" + anchor)
            #expect(start > 0 && end >= start && VersionedSkillCatalogIdentity.validDigest(digest))
            #expect(VersionedSkillCatalogIdentity.validDigest(header))
        }
        #expect(Set(editions.map(\.sourceLocator)).count == 38)
    }

}
