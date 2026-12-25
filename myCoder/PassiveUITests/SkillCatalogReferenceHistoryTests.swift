import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@Suite("Manual read-only reference revision comparison")
struct SkillCatalogReferenceHistoryTests {

    @Test("Bundled authored editions stay manual-only and exact stack/task/version selection finds distinct guides")
    func bundledManualReferencesStayPassive() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let document = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(document.catalog == active && active.skills.count == 52 && active.mcpServers.count == 26)
        #expect(active.skills.allSatisfy { $0.version == "1.0.0" && !$0.id.hasPrefix("manual-") })
        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
            referenceHistory: document.referenceHistory, manualReferences: document.manualReferences)
        let existing = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
                                                   referenceHistory: document.referenceHistory)
        var browser = SkillCatalogManualBrowseState(inventory: inventory)
        #expect(!inventory.manualReferencesUnavailable && inventory.invalidCount == 0)
        #expect(inventory.catalogEntryCount == 52 && inventory.manualReferenceCount == 9)
        #expect(browser.page.totalMatches == 61)
        #expect(browser.page.cards.filter { $0.manualReference == nil } ==
            existing.page(for: SkillCatalogManualBrowseSelection()).cards)
        let manual = browser.page.cards.filter { $0.manualReference != nil }
        #expect(manual.compactMap { $0.manualReference?.guideID } == [
            "manual-pwa-render-planning", "manual-3d-model-workflow", "manual-3d-video-workflow",
            "manual-swift-architecture-planning", "manual-rust-architecture-planning", "manual-react-architecture-planning",
            "manual-static-html-source-reading", "manual-swift-architecture-planning", "manual-swiftui-macos-line-wrapping"
        ])
        #expect(manual.allSatisfy { $0.referenceArchive.versions.isEmpty && $0.manualReference?.author == "OpenAI Dot" })
        #expect(manual.map { $0.provenance.version } == ["1.0", "1.0", "1.0", "1.0", "1.0", "1.0", "1.0", "1.1", "1.0"])
        #expect(manual.prefix(6).allSatisfy { $0.manualReference?.editedAt == "2026-12-25" })
        #expect(manual.suffix(3).allSatisfy { $0.manualReference?.editedAt == "2026-12-26" })
        browser.setVersionFilter(.declared("1.0"))
        #expect(browser.page.totalMatches == 8)
        browser.setStack("pwa")
        browser.setTask("render-planning")
        #expect(browser.page.cards.map(\.id) == ["manual-reference:manual-pwa-render-planning@1.0"])
        browser.setStack("3d")
        browser.setTask("3d-model")
        #expect(browser.page.cards.map(\.id) == ["manual-reference:manual-3d-model-workflow@1.0"])
        browser.setQuery("geometry-verification")
        #expect(browser.page.totalMatches == 1)
        browser.setTask("3d-video")
        #expect(browser.page.totalMatches == 0)
        browser.setQuery("")
        #expect(browser.page.cards.map(\.id) == ["manual-reference:manual-3d-video-workflow@1.0"])
        browser.setTask("project-planning")
        for stack in ["swift", "rust", "react"] {
            browser.setStack(stack)
            #expect(browser.page.cards.map(\.id) == ["manual-reference:manual-\(stack)-architecture-planning@1.0"])
        }
        browser.setStack("Rust")
        #expect(browser.page.totalMatches == 0)
        browser.setStack("rust")
        browser.setVersionFilter(.declared("1.0.0"))
        #expect(browser.page.totalMatches == 0)
        browser.setStack(nil)
        browser.setTask(nil)
        #expect(browser.page.totalMatches == 52 && browser.page.cards.allSatisfy { $0.manualReference == nil })
    }

    @Test("The real bundled static HTML and JavaScript/PWA manuals stay distinct by stack, task, and version")
    func separatesStaticSourceAndRenderedPageGuides() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let document = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(document.catalog == active && active.skills.count == 52 && active.mcpServers.count == 26)
        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
            referenceHistory: document.referenceHistory, manualReferences: document.manualReferences)
        var browser = SkillCatalogManualBrowseState(inventory: inventory)
        let sourceID = "manual-reference:manual-static-html-source-reading@1.0"
        let renderID = "manual-reference:manual-pwa-render-planning@1.0"
        browser.setVersionFilter(.declared("1.0"))
        browser.setStack("html")
        #expect(Set(browser.page.cards.map(\.id)) == Set([sourceID, renderID]))
        browser.setTask("source-reading")
        let source = try #require(browser.page.cards.first)
        #expect(browser.page.cards.map(\.id) == [sourceID])
        #expect(source.manualReference?.stackTags == ["html", "static-html"])
        #expect(source.manualReference?.editedAt == "2026-12-26")
        #expect(source.provenance.version == "1.0" && source.referenceArchive.versions.isEmpty)
        #expect(source.provenance.declaredRequirements?.count == 2)
        browser.setTask("render-planning")
        #expect(browser.page.cards.map(\.id) == [renderID])
        browser.setStack("static-html")
        #expect(browser.page.totalMatches == 0)
        browser.setTask("source-reading")
        #expect(browser.page.cards.map(\.id) == [sourceID])
        browser.setStack("pwa")
        #expect(browser.page.totalMatches == 0)
        browser.setTask("render-planning")
        #expect(browser.page.cards.map(\.id) == [renderID])
        browser.setVersionFilter(.declared("1.0.0"))
        #expect(browser.page.totalMatches == 0)
        #expect(!active.skills.contains { $0.id == "manual-static-html-source-reading" || $0.id == sourceID })
    }

    @Test("The real bundled Swift guide keeps its original edition and a source-pinned authored revision")
    func selectsTwoRealSwiftManualEditions() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let document = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(document.catalog == active && active.skills.count == 52 && active.mcpServers.count == 26)
        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
            referenceHistory: document.referenceHistory, manualReferences: document.manualReferences)
        var browser = SkillCatalogManualBrowseState(inventory: inventory)
        let guide = "manual-swift-architecture-planning"
        let firstID = "manual-reference:\(guide)@1.0"
        let revisedID = "manual-reference:\(guide)@1.1"
        browser.setStack("swift")
        browser.setTask("project-planning")
        #expect(browser.page.cards.map(\.id) == [firstID, revisedID])
        browser.setVersionFilter(.declared("1.0"))
        #expect(browser.page.cards.map(\.id) == [firstID])
        let original = try #require(browser.page.cards.first)
        #expect(original.manualReference?.guideID == guide && original.manualReference?.editedAt == "2026-12-25")
        #expect(original.provenance.declaredSource == "Новая справка, основана на структуре visawestern/myCoder @ d396e3b2 (Package.swift; docs/CODING_STANDARDS.md). Не независимое подтверждение совместимости.")
        #expect(original.provenance.declaredRequirements?.first == "Исходный проект Swift/SwiftPM и его фактический граф целей")
        browser.setVersionFilter(.declared("1.1"))
        #expect(browser.page.cards.map(\.id) == [revisedID])
        let revised = try #require(browser.page.cards.first)
        #expect(revised.manualReference?.guideID == guide && revised.manualReference?.editedAt == "2026-12-26")
        #expect(revised.manualReference?.author == "OpenAI Dot" && revised.provenance.version == "1.1")
        #expect(revised.provenance.declaredSource == "Новая авторская редакция на основе visawestern/myCoder @ d396e3b2194e1d3391a0cd7f428eccb55b06e33f, Package.swift (blob cabeb37a52abdcfe0c698e89fd20fca8b67cb999). Декларации проекта, не независимая проверка совместимости.")
        #expect(revised.provenance.declaredRequirements == [
            "Для примера myCoder: swift-tools-version: 6.0 (декларация Package.swift)",
            "Минимальная цель примера: macOS 26.0 (декларация Package.swift)",
            "Для изменения хранения — локальная синтетическая SQLite и точный контракт модуля"
        ])
        #expect(original.referenceArchive.versions.isEmpty && revised.referenceArchive.versions.isEmpty)
        #expect(!active.skills.contains { $0.id == guide || $0.id == firstID || $0.id == revisedID })
        browser.setVersionFilter(.declared("1.0.0"))
        #expect(browser.page.totalMatches == 0)
    }

    @Test("Find the actual long SwiftUI/macOS line guide, open only its current edition, and read the declared web mismatch warning")
    func findsLongSwiftUILineGuideAndWarning() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let document = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(document.catalog == active && active.skills.count == 52 && active.mcpServers.count == 26)
        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
            referenceHistory: document.referenceHistory, manualReferences: document.manualReferences)
        var browser = SkillCatalogManualBrowseState(inventory: inventory)
        let lineID = "manual-reference:manual-swiftui-macos-line-wrapping@1.0"
        browser.setStack("swiftui")
        browser.setTask("line-wrapping")
        browser.setVersionFilter(.declared("1.0"))
        browser.setQuery("SwiftUI")
        #expect(browser.page.cards.map(\.id) == [lineID])
        let line = try #require(browser.page.cards.first)
        #expect(line.manualReference?.stackTags == ["swiftui", "macos", "swift"])
        #expect(line.manualReference?.taskTags == ["line-wrapping", "layout-verification", "metadata-rendering"])
        #expect(line.provenance.declaredSource == "Новая авторская справка: visawestern/myCoder @ e885a33f24017fb35058f6dc14bfe69ef88cda43; SkillCatalogReferenceCardContent.swift (blob de4417d2e27248dd7c3242f45560600f5f9770fe), NativeSkillCatalogMetadataLayoutTests.swift (blob 22d237b244ca506b6c1c049a374a9e278d48ce49). Геометрия локальной фикстуры, не общая совместимость ОС.")
        #expect(line.provenance.declaredRequirements == [
            "SwiftUI/macOS и подходящий нативный тестовый хост",
            "Контрольные короткие и длинные строки, фиксированные ширины 280 и 620 pt для примера myCoder",
            "Отдельная проверка точного текста и измеряемой геометрии, включая возврат исходного размера"
        ])
        #expect(line.manualReference?.author == "OpenAI Dot" && line.manualReference?.editedAt == "2026-12-26")
        #expect(line.referenceArchive.versions.isEmpty)
        let presented = browser.revision
        browser.toggleManualDetail(cardID: lineID, presentedRevision: presented)
        #expect(browser.expandedManualID == lineID && browser.comparisonPresentation == nil)
        browser.setStack("macos")
        #expect(browser.expandedManualID == nil && browser.page.cards.map(\.id) == [lineID])
        browser.toggleManualDetail(cardID: lineID, presentedRevision: presented)
        #expect(browser.expandedManualID == nil)
        browser.toggleManualDetail(cardID: lineID, presentedRevision: browser.revision)
        #expect(browser.expandedManualID == lineID)
        browser.setTask("render-planning")
        #expect(browser.page.totalMatches == 0 && browser.expandedManualID == nil)
        browser.setTask("line-wrapping")
        browser.setVersionFilter(.declared("1.1"))
        #expect(browser.page.totalMatches == 0)
        browser.setVersionFilter(.declared("1.0.0"))
        #expect(browser.page.totalMatches == 0)
        #expect(!active.skills.contains { $0.id == lineID || $0.id == "manual-swiftui-macos-line-wrapping" })

        browser.setQuery("")
        browser.setStack("static-html")
        browser.setTask("source-reading")
        browser.setVersionFilter(.declared("1.0"))
        let source = try #require(browser.page.cards.first)
        #expect(browser.page.cards.map(\.id) == ["manual-reference:manual-static-html-source-reading@1.0"])
        #expect(source.description.contains("Если сведения появляются только после отрисовки JavaScript или зависят от состояния PWA, исходник недостаточен: для отдельной проверки используйте руководство по отображению JavaScript/PWA."))
        browser.setTask("render-planning")
        #expect(browser.page.totalMatches == 0)
        browser.setStack("pwa")
        let rendered = try #require(browser.page.cards.first)
        #expect(browser.page.cards.map(\.id) == ["manual-reference:manual-pwa-render-planning@1.0"])
        #expect(rendered.provenance.declaredRequirements?.contains(
            "Браузерный движок с отрисовкой и возможность измерить готовое визуальное состояние") == true)
        browser.setTask("source-reading")
        #expect(browser.page.totalMatches == 0)
    }

    @Test("Only explicitly declared editions get manual cards; duplicates/foreign collisions and invalid tags cannot alias")
    func manualEditionIdentityAndMalformedSections() throws {
        let current: [String: Any] = [
            "version": 2, "updatedAt": "2026-12-25", "mcpServers": [],
            "skills": [["id": "manual-reference:manual-collision@1.0", "name": "Existing",
                        "description": "Current", "category": "Catalog"]]
        ]
        func reference(_ id: String, _ version: String, tags: [String] = ["rust"]) -> [String: Any] {
            ["id": id, "version": version, "name": "Authored",
             "description": "Passive guide", "category": "Manual", "stackTags": tags,
             "taskTags": ["planning"], "embeddedMarkdown": "UNPROJECTED-CATALOG-PAYLOAD"]
        }
        var input = current
        input["manualReferences"] = [
            reference("manual-guide", "1.0"), reference("manual-guide", "2.0"),
            reference("manual-dup", "1.0"), reference("manual-dup", "1.0"),
            reference("manual-collision", "1.0"), reference("manual-invalid", "1.0", tags: ["Rust"]),
            reference("foreign-guide", "1.0")
        ]
        let data = try JSONSerialization.data(withJSONObject: input)
        let doc = try SkillCatalogReferenceDocument.decode(data)
        let active = try AgentResourceCatalog.load(from: data)
        #expect(doc.catalog == active)
        let inventory = SkillCatalogManualInventory(skills: doc.skills, manualReferences: doc.manualReferences)
        var state = SkillCatalogManualBrowseState(inventory: inventory)
        #expect(inventory.catalogEntryCount == 1 && inventory.manualReferenceCount == 2 && inventory.invalidCount == 5)
        state.setStack("rust")
        state.setTask("planning")
        #expect(state.page.cards.map(\.id) == ["manual-reference:manual-guide@1.0", "manual-reference:manual-guide@2.0"])
        state.setVersionFilter(.declared("2.0"))
        #expect(state.page.cards.map(\.id) == ["manual-reference:manual-guide@2.0"])
        #expect(!String(describing: state.page.cards).contains("UNPROJECTED-CATALOG-PAYLOAD"))
        input["manualReferences"] = [["id": "manual-broken"]]
        let malformedData = try JSONSerialization.data(withJSONObject: input)
        let malformed = try SkillCatalogReferenceDocument.decode(malformedData)
        let failClosed = SkillCatalogManualInventory(skills: malformed.skills,
                                                      manualReferences: malformed.manualReferences)
        #expect(failClosed.catalogEntryCount == 1 && failClosed.manualReferenceCount == 0)
        #expect(failClosed.manualReferencesUnavailable)
    }

    @Test("Manual-only metadata and exact filters are distinguishable in all supported locales")
    func manualReferenceLabels() {
        let en = SkillCatalogManualReferenceLabels.localized(.english)
        let ru = SkillCatalogManualReferenceLabels.localized(.russian)
        #expect(en.manual == "Manual reference (read-only, not installable)")
        #expect(ru.manual == "Ручная справка (только чтение, не устанавливается)")
        #expect(en.stack == "Declared stack" && en.task == "Declared task")
        #expect(ru.stack == "Заявленный стек" && ru.task == "Заявленная задача")
        let labels = AppLanguage.allCases.map { SkillCatalogManualReferenceLabels.localized($0) }
        #expect(Set(labels.map(\.manual)).count == AppLanguage.allCases.count)
        #expect(labels.allSatisfy { $0.stack != $0.task && !$0.unavailable.isEmpty })
    }

    @Test("Bundled manual edition is comparable, not active or a claimed historical skill")
    func bundledNewManualEditionIsPassive() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let skillID = "verification-before-completion"
        let edition = "mycoder-manual-2026-12-25"
        let document = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(document.catalog == active)
        let matches = active.skills.filter { $0.id == skillID }
        #expect(matches.count == 1)
        let skill = try #require(matches.first)
        #expect(skill.name == "Verification Before Completion")
        #expect(skill.description == "Verify the change by running/building before claiming it is done.")
        #expect(skill.category == "Workflow")
        #expect(skill.version == "1.0.0" && skill.sourceRepo == "obra/superpowers")
        #expect(skill.bundlePath == nil && skill.relatedMCPIds == nil && skill.dependencies == [])
        let originalMarkdown = """
        ---
        name: verification-before-completion
        description: Verify the change by running/building before claiming it is done.
        ---
        # Verification Before Completion

        Verify the change by running/building before claiming it is done.

        Plans and skills are reusable artifacts: keep them general, concrete, and side-effect-aware.
        """ + "\n"
        #expect(skill.embeddedMarkdown == originalMarkdown)
        #expect(!active.skills.contains { $0.id == edition || $0.version == edition })

        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
                                                    referenceHistory: document.referenceHistory)
        var browser = SkillCatalogManualBrowseState(inventory: inventory)
        browser.setQuery(skillID)
        let card = try #require(browser.page.cards.first { $0.id == skillID })
        #expect(!inventory.declaredVersions.contains(edition))
        #expect(!card.referenceArchive.hasUnavailableRecords)
        let options = card.referenceArchive.pickerVersions(page: 0, first: .catalogEntry, second: .stored(edition))
        #expect(options.filter { $0.version == edition }.count == 1)
        let pair = try #require(card.compareVersions(.catalogEntry, .stored(edition)))
        #expect(pair.first.provenance.version == skill.version && pair.first.name == skill.name)
        #expect(pair.first.description == skill.description && pair.first.author == nil)
        #expect(pair.second.name == "myCoder: проверка перед отметкой «выполнено»")
        #expect(pair.second.provenance.version == edition && pair.second.category == "Ручная справка myCoder")
        #expect(pair.second.description.hasPrefix(
            "Новая ручная справка для myCoder. Это не архив старой версии и не обновление устанавливаемого навыка."))
        #expect(pair.second.provenance.declaredSource == "visawestern/myCoder @ 3a32d13e (docs/CODING_STANDARDS.md; docs/audit/myCoder-next-improvement-book.html)")
        #expect(pair.second.author == "OpenAI Dot" && pair.second.editedAt == "2026-12-25")
        #expect(pair.second.verifiedAt == nil && pair.second.provenance.declaredRequirements == nil)
    }
    @Test("Two explicitly stored versions compare their own metadata without altering the active catalog")
    func comparesStoredVersions() throws {
        let data = Data("""
        {
          "version":1,"updatedAt":"2026-01-02","skills":[
            {"id":"a","name":"Catalog entry","description":"Current","category":"Example","version":"3.0"}
          ],"mcpServers":[],
          "referenceHistory":[
            {"skillID":"a","version":"2.0","name":"Two","description":"Second","category":"Old",
             "sourceRepo":"fixture/source-2","dependencies":["Swift 6.2"],"author":"Author two",
             "editedAt":"2024-04-01","verifiedAt":"2024-04-05"},
            {"skillID":"a","version":"1.0","name":"One","description":"First","sourceRepo":"fixture/source-1",
             "dependencies":[],"editedAt":"2023-03-01"}
          ]
        }
        """.utf8)
        let active = try AgentResourceCatalog.load(from: data)
        let doc = try readOwnedReferenceBundle(data)
        #expect(doc.catalog == active)
        #expect(active.skills.map(\.id) == ["a"])
        let inventory = SkillCatalogManualInventory(skills: doc.skills, updatedAt: doc.updatedAt,
                                                    referenceHistory: doc.referenceHistory)
        let page = inventory.page(for: SkillCatalogManualBrowseSelection())
        #expect(page.totalMatches == 1)
        let card = try #require(page.cards.first)
        #expect(card.referenceArchive.versions.map(\.version) == ["2.0", "1.0"])
        #expect(!card.referenceArchive.hasUnavailableRecords)
        let result = card.compareVersions(.stored("2.0"), .stored("1.0"))
        let pair = try #require(result)
        #expect(pair.first.name == "Two" && pair.second.name == "One")
        #expect(pair.first.description == "Second" && pair.second.description == "First")
        #expect(pair.first.category == "Old" && pair.second.category == nil)
        #expect(pair.first.provenance.version == "2.0" && pair.second.provenance.version == "1.0")
        #expect(pair.first.provenance.declaredSource == "fixture/source-2")
        #expect(pair.second.provenance.declaredSource == "fixture/source-1")
        #expect(pair.first.provenance.declaredRequirements == ["Swift 6.2"])
        #expect(pair.second.provenance.declaredRequirements == [])
        #expect(pair.first.author == "Author two" && pair.second.author == nil)
        #expect(pair.first.editedAt == "2024-04-01" && pair.second.editedAt == "2023-03-01")
        #expect(pair.first.verifiedAt == "2024-04-05" && pair.second.verifiedAt == nil)
        let current = try #require(card.compareVersions(.catalogEntry, .stored("1.0")))
        #expect(current.first.provenance.version == "3.0")
        #expect(current.first.author == nil && current.first.editedAt == nil && current.first.verifiedAt == nil)
        #expect(card.compareVersions(.stored("2.0"), .stored("2.0")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("unknown")) == nil)
    }

    @Test("Large declared history gives bounded picker pages and retains exact selected off-page records")
    func boundedArchiveNavigation() throws {
        let history = (0..<205).map { index in
            ["skillID": "a", "version": "v\(index)", "name": "Stored", "description": "Own \(index)"]
        }
        let document: [String: Any] = [
            "version": 1, "updatedAt": "2026-01-02",
            "skills": [["id": "a", "name": "Current", "description": "Reference", "category": "Example"]],
            "mcpServers": [], "referenceHistory": history
        ]
        let data = try JSONSerialization.data(withJSONObject: document)
        let doc = try SkillCatalogReferenceDocument.decode(data)
        let inventory = SkillCatalogManualInventory(skills: doc.skills, referenceHistory: doc.referenceHistory)
        let card = try #require(inventory.page(for: SkillCatalogManualBrowseSelection()).cards.first)
        let archive = card.referenceArchive
        #expect(archive.pageCount == 3)
        #expect(archive.page(0).map(\.version) == (0..<100).map { "v\($0)" })
        #expect(archive.page(900).map(\.version) == (200..<205).map { "v\($0)" })
        let options = archive.pickerVersions(page: 2, first: .stored("v0"), second: .stored("v100"))
        #expect(options.map(\.version) == ["v200", "v201", "v202", "v203", "v204", "v0", "v100"])
        let selected = try #require(card.compareVersions(.stored("v0"), .stored("v100")))
        #expect(selected.first.description == "Own 0")
        #expect(selected.second.description == "Own 100")
        #expect(archive.pickerVersions(page: 0, first: .stored("v0"), second: .stored("v0")).count == 100)
    }

    @Test("Missing or invalid history leaves the current catalog visible and never creates versions")
    func missingAndMalformedHistory() throws {
        let prefix = """
        {"version":1,"updatedAt":"2026-01-02","skills":[
          {"id":"a","name":"Current","description":"Reference","category":"Example","version":"3.0"}
        ],"mcpServers":[]
        """
        for (suffix, unavailable) in [("}", false), (",\"referenceHistory\":[]}", false),
            (",\"referenceHistory\":[{\"skillID\":12}]}", true)] {
            let data = Data((prefix + suffix).utf8)
            let doc = try SkillCatalogReferenceDocument.decode(data)
            let inventory = SkillCatalogManualInventory(skills: doc.skills, referenceHistory: doc.referenceHistory)
            let page = inventory.page(for: SkillCatalogManualBrowseSelection())
            let card = try #require(page.cards.first)
            #expect(page.totalMatches == 1)
            #expect(card.provenance.version == "3.0")
            #expect(card.referenceArchive.versions.isEmpty)
            #expect(card.referenceArchive.hasUnavailableRecords == unavailable)
            #expect(card.compareVersions(.catalogEntry, .stored("1.0")) == nil)
        }
    }

    @Test("Ambiguous, current-version, foreign or Unicode-alias records cannot become a comparison")
    func rejectsAmbiguousAndForeignVersions() throws {
        let data = Data("""
        {
          "version":1,"updatedAt":"2026-01-02","skills":[
            {"id":"caf\u{00e9}","name":"Current","description":"Reference","category":"Example","version":"3.0"}
          ],"mcpServers":[],
          "referenceHistory":[
            {"skillID":"caf\u{00e9}","version":"2.0","name":"Duplicate one","description":"A"},
            {"skillID":"caf\u{00e9}","version":"2.0","name":"Duplicate two","description":"B"},
            {"skillID":"caf\u{00e9}","version":"3.0","name":"Current collision","description":"C"},
            {"skillID":"cafe\u{0301}","version":"1.0","name":"Foreign alias","description":"D"},
            {"skillID":"other","version":"1.1","name":"Foreign","description":"E"},
            {"skillID":"caf\u{00e9}","version":"v\u{00e9}","name":"Good","description":"Own"},
            {"skillID":"caf\u{00e9}","version":"  ","name":"Missing version","description":"F"},
            {"skillID":"caf\u{00e9}","version":"invalid\\u0000","name":"Control tag","description":"G"}
          ]
        }
        """.utf8)
        let doc = try SkillCatalogReferenceDocument.decode(data)
        let inventory = SkillCatalogManualInventory(skills: doc.skills, referenceHistory: doc.referenceHistory)
        let card = try #require(inventory.page(for: SkillCatalogManualBrowseSelection()).cards.first)
        #expect(card.referenceArchive.versions.map(\.version) == ["v\u{00e9}"])
        #expect(card.referenceArchive.hasUnavailableRecords)
        #expect(card.compareVersions(.catalogEntry, .stored("2.0")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("3.0")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("1.0")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("1.1")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("ve\u{0301}")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("invalid\u{0000}")) == nil)
        let valid = try #require(card.compareVersions(.catalogEntry, .stored("v\u{00e9}")))
        #expect(valid.second.name == "Good")
    }

    private func readOwnedReferenceBundle(_ data: Data) throws -> SkillCatalogReferenceDocument {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reference-history-fixture-\(UUID()).bundle")
        defer { try? FileManager.default.removeItem(at: root) } // Only this unique test fixture.
        let contents = root.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "local.reference.history.\(UUID())", "CFBundlePackageType": "BNDL"
        ], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        try data.write(to: resources.appendingPathComponent("agent_resource_catalog.json"))
        let bundle = try #require(Bundle(url: root))
        let read = SkillCatalogReferenceBundleLogic.read(bundle)
        return try #require(read)
    }
}
