import Foundation
import Observation
import MyCoderStorage

/// One exact displayed preview, invalidated even if the same edition is reopened.
struct ManualGuideBrowserPreview: Equatable, Sendable {
    let id: UUID
    let pageRevision: UUID
    let historyRevision: UUID
    let page: VersionedSkillSearchPage
    let body: VersionedSkillEditionBody
}

/// Only one metadata page, one history page and at most two explicitly
/// disclosed immutable bodies are kept. All late replies are owner rejected.
@MainActor @Observable
final class SkillCatalogIndexBrowser {
    private let database: DatabaseManager
    private let manualChooser: Bool
    private var retiredManualChooser = false
    private(set) var draft = SkillCatalogSearchDraft()
    private(set) var pageRevision = UUID()
    private(set) var historyRevision = UUID()
    private(set) var pageStatus = SkillCatalogIndexReadStatus.idle
    private(set) var historyStatus = SkillCatalogIndexReadStatus.idle
    private(set) var bodyStatus = SkillCatalogIndexReadStatus.idle
    private(set) var historyGuideID: String?
    private(set) var historyVersionDraft = ""
    private(set) var previewIDs: [Int64] = []
    private(set) var previewInHistory = false
    private(set) var comparisonIDs: [Int64] = []
    private(set) var shelfUpdating = false
    private(set) var shelfWriteFailed = false
    private var reloadAfterShelfWrite = false
    private var storedPage: VersionedSkillSearchPage?
    private var storedHistory: VersionedSkillEditionPage?
    private var storedExactEdition: VersionedSkillEditionMetadataReceipt?
    private var storedBodies: [VersionedSkillEditionBody] = []
    private var cursor: VersionedSkillSearchCursor?
    private var previousCursors: [VersionedSkillSearchCursor?] = []
    private var historyCursor: VersionedSkillEditionCursor?
    private var previousHistoryCursors: [VersionedSkillEditionCursor?] = []
    private var bodyRevision = UUID()
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var bodyTask: Task<Void, Never>?

    /// - Input: exact database and whether this is a read-only composer chooser.
    /// - Output: an independent browser with its visible shelf initially selected.
    /// - What: manual choosers cannot mutate shelf preferences or enter hidden selection.
    /// - Dependencies: existing bounded local browser and exact SQLite manager.
    init(database: DatabaseManager, manualChooser: Bool = false) {
        self.database = database
        self.manualChooser = manualChooser
    }

    var manualPreview: ManualGuideBrowserPreview? {
        guard manualChooser, !retiredManualChooser, !shelfUpdating, let page, page.query.shelfVisibility == .visible,
              bodyStatus == .ready, bodies.count == 1, let body = bodies.first else { return nil }
        return .init(id: bodyRevision, pageRevision: pageRevision, historyRevision: historyRevision,
                     page: page, body: body)
    }

    var page: VersionedSkillSearchPage? {
        guard let storedPage, storedPage.generation == database.startupReadReceipt,
              storedPage.query == draft.query else { return nil }
        return storedPage
    }

    var history: VersionedSkillEditionPage? {
        guard let storedHistory, let page, storedHistory.catalogRevision == page.catalogRevision,
              storedHistory.generation == database.startupReadReceipt,
              historyGuideID?.utf8.elementsEqual(storedHistory.guideID.utf8) == true else { return nil }
        return storedHistory
    }

    var exactEdition: VersionedSkillEditionMetadataReceipt? {
        guard let storedExactEdition, let page, storedExactEdition.catalogRevision == page.catalogRevision,
              storedExactEdition.generation == database.startupReadReceipt,
              historyGuideID?.utf8.elementsEqual(storedExactEdition.edition.guideID.utf8) == true,
              historyVersionDraft.utf8.elementsEqual(storedExactEdition.edition.versionLabel.utf8) else { return nil }
        return storedExactEdition
    }

    var historyHits: [VersionedSkillSearchHit] {
        if let exactEdition { return [exactEdition.edition] }
        return history?.editions ?? []
    }

    var bodies: [VersionedSkillEditionBody] {
        guard let page, (!previewInHistory || history != nil || exactEdition != nil), storedBodies.allSatisfy({
                  $0.generation == database.startupReadReceipt && $0.catalogRevision == page.catalogRevision
              }),
              storedBodies.map(\.edition.editionID) == previewIDs else { return [] }
        return storedBodies
    }

    var hasPreviousPage: Bool { page != nil && !previousCursors.isEmpty }
    var hasPreviousHistoryPage: Bool { history != nil && !previousHistoryCursors.isEmpty }
    var canCompare: Bool { history != nil && comparisonIDs.count == 2 }

    /// - Input: literal local draft field.
    /// - Output: no current stale result; the next explicit search obtains one page.
    /// - What: erases prior page/preview authority on every changed selection.
    /// - Dependencies: SwiftUI input binding.
    func edit(_ keyPath: WritableKeyPath<SkillCatalogSearchDraft, String>, to value: String) {
        guard !retiredManualChooser, !shelfUpdating, !draft[keyPath: keyPath].utf8.elementsEqual(value.utf8) else { return }
        draft[keyPath: keyPath] = value
        cancelPage()
    }

    /// - Input: latest recorded check selector.
    /// - Output: new draft with no stale results.
    /// - What: cancel pending reads before the next manual search.
    /// - Dependencies: catalog draft and page lifetime.
    func selectEvidence(_ evidence: VersionedSkillSearchQuery.Evidence) {
        guard !retiredManualChooser, !shelfUpdating, draft.evidence != evidence else { return }
        draft.evidence = evidence
        cancelPage()
    }

    /// - Input: the explicit visible/hidden library-only selector.
    /// - Output: new metadata page for the requested shelf.
    /// - What: never affects the operational registry or task ranking.
    /// - Dependencies: exact browse query and cancellation of old receipts.
    func selectShelf(_ visibility: VersionedSkillSearchQuery.ShelfVisibility) {
        guard !manualChooser, !shelfUpdating, visibility != .all, draft.shelfVisibility != visibility else { return }
        draft.shelfVisibility = visibility
        search()
    }

    /// - Input: an explicit current card's hide or restore control.
    /// - Output: a fresh bounded metadata page after an admitted shelf preference write.
    /// - What: invalidates old controls immediately; the storage transaction checks its exact snapshot.
    /// - Dependencies: currently rendered revision, detached local storage and view lifetime.
    func setShelfHidden(_ hidden: Bool, editionID: Int64, presented: UUID) {
        guard !manualChooser, !shelfUpdating, presented == pageRevision, let page,
              page.query.shelfVisibility == (hidden ? .visible : .hidden),
              let hit = page.hits.first(where: { $0.editionID == editionID }) else { return }
        cancelPage()
        shelfUpdating = true
        shelfWriteFailed = false
        reloadAfterShelfWrite = true
        pageStatus = .loading
        let source = database
        Task { [weak self] in
            let succeeded = await Task.detached(priority: .userInitiated) {
                do {
                    try source.setVersionedSkillHiddenInShelf(hidden, selected: hit, page: page)
                    return true
                } catch { return false }
            }.value
            guard let self else { return }
            self.shelfUpdating = false
            guard self.reloadAfterShelfWrite else { return }
            self.search()
            self.shelfWriteFailed = !succeeded
        }
    }

    /// - Input: current manual filter draft and prepared local database generation.
    /// - Output: one new metadata-only page, or an honest unavailable state.
    /// - What: user-initiated browsing only; no body preload or external request.
    /// - Dependencies: VersionedSkillSearchQuery.
    func search() {
        guard !retiredManualChooser else { return }
        if shelfUpdating {
            reloadAfterShelfWrite = true
            pageStatus = .loading
            return
        }
        reloadAfterShelfWrite = false
        shelfWriteFailed = false
        cancelPage()
        guard let query = draft.query else {
            pageStatus = .unavailable
            return
        }
        loadPage(query, at: nil)
    }

    /// - Input: the currently rendered result page's revision.
    /// - Output: next or prior metadata-only page.
    /// - What: never repeats stale buttons or tries to reconstruct an opaque cursor.
    /// - Dependencies: VersionedSkillSearchCursor and the current read receipt.
    func navigatePage(forward: Bool, presented: UUID) {
        guard !retiredManualChooser, presented == pageRevision, let page else { return }
        let target: VersionedSkillSearchCursor?
        if forward {
            guard let next = page.nextCursor else { return }
            previousCursors.append(cursor)
            target = next
        } else {
            guard !previousCursors.isEmpty else { return }
            target = previousCursors.removeLast()
        }
        loadPage(page.query, at: target, expectedCatalogRevision: page.catalogRevision, previousPage: page)
    }

    /// - Input: exact visible current head and its revision.
    /// - Output: one metadata-only list for that guide's immutable stored editions.
    /// - What: never loads a body just because historical metadata is disclosed.
    /// - Dependencies: DatabaseManager.listVersionedSkillEditions.
    func toggleHistory(_ id: Int64, presented: UUID) {
        guard !retiredManualChooser, presented == pageRevision, let found = page?.hits.first(where: { $0.editionID == id }) else { return }
        if historyGuideID?.utf8.elementsEqual(found.guideID.utf8) == true {
            cancelHistory()
            return
        }
        cancelHistory()
        historyGuideID = found.guideID
        loadHistory(guideID: found.guideID, before: nil)
    }

    /// - Input: current edition list's exact revision and displayed guide.
    /// - Output: adjacent bounded history page.
    /// - What: clears previously selected comparisons and open bodies before page changes.
    /// - Dependencies: immutable descending edition ID cursor.
    func navigateHistory(forward: Bool, presented: UUID) {
        guard !retiredManualChooser, presented == historyRevision, let history else { return }
        let target: VersionedSkillEditionCursor?
        if forward {
            guard let next = history.nextCursor else { return }
            previousHistoryCursors.append(historyCursor)
            target = next
        } else {
            guard !previousHistoryCursors.isEmpty else { return }
            target = previousHistoryCursors.removeLast()
        }
        loadHistory(guideID: history.guideID, before: target)
    }

    /// - Input: literal older version label for the already disclosed guide.
    /// - Output: revoked old history/body actions until the exact lookup is submitted.
    /// - What: does not turn a current-head filter into a historical search.
    /// - Dependencies: current guide and history revision.
    func editHistoryVersion(to value: String) {
        guard !retiredManualChooser, historyGuideID != nil, !historyVersionDraft.utf8.elementsEqual(value.utf8) else { return }
        historyTask?.cancel()
        historyTask = nil
        historyRevision = UUID()
        historyStatus = .idle
        storedHistory = nil
        storedExactEdition = nil
        historyCursor = nil
        previousHistoryCursors = []
        comparisonIDs = []
        cancelBody()
        historyVersionDraft = value
    }

    /// - Input: the explicit version draft and current selected guide.
    /// - Output: one exact archived version metadata receipt, or the ordinary paged guide history.
    /// - What: reads metadata only and refuses a stale catalog revision.
    /// - Dependencies: the indexed one-guide/version reader.
    func searchHistoryVersion() {
        guard !retiredManualChooser, let guideID = historyGuideID else { return }
        if historyVersionDraft.isEmpty {
            previousHistoryCursors = []
            loadHistory(guideID: guideID, before: nil)
        } else {
            loadExactEdition(guideID: guideID, versionLabel: historyVersionDraft)
        }
    }

    /// - Input: one exact presented edition ID and the list revision from its actual control.
    /// - Output: at most one verified literal body.
    /// - What: accepts only a current metadata row that declares its actual digest.
    /// - Dependencies: DatabaseManager.readVersionedSkillEditionBody.
    func togglePreview(_ id: Int64, inHistory: Bool, presented: UUID) {
        guard !retiredManualChooser, let hit = hit(id, inHistory: inHistory, presented: presented), hit.bodySHA256 != nil else { return }
        if previewIDs == [id] && previewInHistory == inHistory {
            cancelBody()
            return
        }
        loadBodies([hit], listRevision: presented, inHistory: inHistory)
    }

    /// - Input: actual edition control and its history revision.
    /// - Output: at most two selected metadata references for explicit comparison.
    /// - What: selecting a reference has no body retrieval or model effect.
    /// - Dependencies: exact history page and integer edition identity.
    func toggleComparison(_ id: Int64, presented: UUID) {
        guard !manualChooser, hit(id, inHistory: true, presented: presented)?.bodySHA256 != nil else { return }
        cancelBody()
        if let index = comparisonIDs.firstIndex(of: id) { comparisonIDs.remove(at: index) }
        else if comparisonIDs.count < 2 { comparisonIDs.append(id) }
    }

    /// - Input: two explicitly selected distinct versions on the current history page.
    /// - Output: two bounded independently verified guide bodies.
    /// - What: never loads all editions or treats the comparison as an execution request.
    /// - Dependencies: the same exact body reader as individual disclosure.
    func compare(presented: UUID) {
        guard !manualChooser, presented == historyRevision, comparisonIDs.count == 2 else { return }
        let hits = comparisonIDs.compactMap { hit($0, inHistory: true, presented: presented) }
        guard hits.count == 2, hits.allSatisfy({ $0.bodySHA256 != nil }) else { return }
        loadBodies(hits, listRevision: presented, inHistory: true)
    }

    /// - Input: the current view closing.
    /// - Output: no retained page action or disclosed text.
    /// - What: cancels local reads; late delivery cannot reanimate the old visit.
    /// - Dependencies: explicit revisions and task cancellation.
    func close() {
        if manualChooser { retiredManualChooser = true }
        reloadAfterShelfWrite = false
        shelfWriteFailed = false
        cancelPage()
    }

    /// - Input: requested edition ID in one current list.
    /// - Output: only authoritative metadata from that stored page.
    /// - What: the action's caller never provides its own digest or source.
    /// - Dependencies: current generation-filtered page.
    private func hit(_ id: Int64, inHistory: Bool, presented: UUID) -> VersionedSkillSearchHit? {
        if inHistory {
            guard presented == historyRevision else { return nil }
            return historyHits.first { $0.editionID == id }
        }
        guard presented == pageRevision else { return nil }
        return page?.hits.first { $0.editionID == id }
    }

    /// - Input: typed search and the opaque previous page cursor.
    /// - Output: bounded metadata if this same read remains current.
    /// - What: detached SQLite read, then main-actor presentation only.
    /// - Dependencies: exact filter revision and connection generation.
    private func loadPage(_ query: VersionedSkillSearchQuery, at cursor: VersionedSkillSearchCursor?,
                          expectedCatalogRevision: Int64? = nil,
                          previousPage: VersionedSkillSearchPage? = nil) {
        pageTask?.cancel()
        cancelHistory()
        storedPage = nil
        self.cursor = cursor
        pageRevision = UUID()
        let revision = pageRevision
        guard let generation = database.startupReadReceipt else {
            pageStatus = .unavailable
            return
        }
        pageStatus = .loading
        let source = database
        pageTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try? source.searchVersionedSkills(query, cursor: cursor, expectedGeneration: generation) // best-effort: failed exact metadata read becomes unavailable.
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, self.pageRevision == revision else { return }
            self.pageTask = nil
            guard source.startupReadReceipt == generation, let result, result.generation == generation,
                  result.query == query, self.draft.query == query,
                  expectedCatalogRevision == nil || result.catalogRevision == expectedCatalogRevision,
                  previousPage == nil || result.hasMatchingShelfSnapshot(previousPage) else {
                self.pageStatus = .unavailable
                return
            }
            self.storedPage = result
            self.pageStatus = .ready
        }
    }

    /// - Input: exact guide ID and one prior-edition cursor.
    /// - Output: a bounded metadata-only history page.
    /// - What: keeps the original head page and rejects late history after a new selection.
    /// - Dependencies: same generation and head-page revision.
    private func loadHistory(guideID: String, before: VersionedSkillEditionCursor?) {
        historyTask?.cancel()
        cancelBody()
        comparisonIDs = []
        storedHistory = nil
        storedExactEdition = nil
        historyCursor = before
        historyRevision = UUID()
        let revision = historyRevision, headRevision = pageRevision
        guard let page else {
            historyStatus = .unavailable
            return
        }
        let generation = page.generation, catalogRevision = page.catalogRevision
        historyStatus = .loading
        let source = database
        historyTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try? source.listVersionedSkillEditions(guideID: guideID, cursor: before, // best-effort: failed exact history read becomes unavailable.
                    limit: 20, expectedGeneration: generation)
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, self.historyRevision == revision,
                  self.pageRevision == headRevision else { return }
            self.historyTask = nil
            guard self.page?.generation == generation, self.page?.catalogRevision == catalogRevision,
                  let result, result.generation == generation, result.catalogRevision == catalogRevision,
                  result.guideID.utf8.elementsEqual(guideID.utf8),
                  self.historyGuideID?.utf8.elementsEqual(guideID.utf8) == true else {
                self.historyStatus = .unavailable
                return
            }
            self.storedHistory = result
            self.historyStatus = .ready
        }
    }

    /// - Input: exact guide ID and literal recorded version requested by the user.
    /// - Output: one metadata-only edition or unavailable; never an inferred match.
    /// - What: rejects late results after guide, filter, catalog revision or local view changes.
    /// - Dependencies: exact indexed edition metadata reader and current page receipt.
    private func loadExactEdition(guideID: String, versionLabel: String) {
        historyTask?.cancel()
        cancelBody()
        comparisonIDs = []
        storedHistory = nil
        storedExactEdition = nil
        historyRevision = UUID()
        let revision = historyRevision, headRevision = pageRevision
        guard let page else {
            historyStatus = .unavailable
            return
        }
        let generation = page.generation, catalogRevision = page.catalogRevision, source = database
        historyStatus = .loading
        historyTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try? source.readVersionedSkillEdition(guideID: guideID, versionLabel: versionLabel, // best-effort: failed exact edition lookup becomes unavailable.
                                                     expectedGeneration: generation)
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, self.historyRevision == revision,
                  self.pageRevision == headRevision else { return }
            self.historyTask = nil
            guard self.page?.generation == generation, self.page?.catalogRevision == catalogRevision,
                  let result, result.generation == generation, result.catalogRevision == catalogRevision,
                  result.edition.guideID.utf8.elementsEqual(guideID.utf8),
                  result.edition.versionLabel.utf8.elementsEqual(versionLabel.utf8),
                  self.historyGuideID?.utf8.elementsEqual(guideID.utf8) == true,
                  self.historyVersionDraft.utf8.elementsEqual(versionLabel.utf8) else {
                self.historyStatus = .unavailable
                return
            }
            self.storedExactEdition = result
            self.historyStatus = .ready
        }
    }

    /// - Input: exact selected list references, one or two, with the observed generation.
    /// - Output: literal checked bytes, or no preview if either edition is unavailable.
    /// - What: never loads another body or keeps old selection data after revocation.
    /// - Dependencies: exact edition ID, guide ID and recorded digest.
    private func loadBodies(_ hits: [VersionedSkillSearchHit], listRevision: UUID, inHistory: Bool) {
        cancelBody()
        guard (1...2).contains(hits.count), let page else { return }
        let generation = page.generation, catalogRevision = page.catalogRevision
        previewIDs = hits.map(\.editionID)
        previewInHistory = inHistory
        bodyStatus = .loading
        let revision = bodyRevision, headRevision = pageRevision, source = database
        bodyTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { () -> [VersionedSkillEditionBody]? in
                var output: [VersionedSkillEditionBody] = []
                for hit in hits {
                    guard !Task.isCancelled, let digest = hit.bodySHA256,
                          let body = try? source.readVersionedSkillEditionBody(guideID: hit.guideID, // best-effort: failed exact digest read yields no body.
                              editionID: hit.editionID, expectedDigest: digest, expectedGeneration: generation),
                          body.generation == generation, body.catalogRevision == catalogRevision,
                          body.edition.editionID == hit.editionID,
                          body.edition.guideID.utf8.elementsEqual(hit.guideID.utf8),
                          body.bodySHA256.utf8.elementsEqual(digest.utf8) else { return nil }
                    output.append(body)
                }
                return output
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, self.bodyRevision == revision,
                  self.pageRevision == headRevision else { return }
            self.bodyTask = nil
            guard self.page?.generation == generation, self.page?.catalogRevision == catalogRevision,
                  (!inHistory || self.historyRevision == listRevision),
                  let result else {
                self.bodyStatus = .unavailable
                return
            }
            self.storedBodies = result
            self.bodyStatus = .ready
        }
    }

    /// - Input: currently retained local preview tasks and body state.
    /// - Output: no disclosed body, prior preview revision or pending local body read.
    /// - What: revokes the preview receipt and clears only its presentation state.
    /// - Dependencies: body task cancellation and a fresh revision UUID.
    private func cancelBody() {
        bodyTask?.cancel()
        bodyTask = nil
        bodyRevision = UUID()
        bodyStatus = .idle
        previewIDs = []
        previewInHistory = false
        storedBodies = []
    }

    /// - Input: currently retained guide history, comparison and preview state.
    /// - Output: no guide history, stale selections or retained preview authority.
    /// - What: invalidates history delivery before revoking its dependent body disclosure.
    /// - Dependencies: history task cancellation, revision UUID and cancelBody().
    private func cancelHistory() {
        historyTask?.cancel()
        historyTask = nil
        historyRevision = UUID()
        historyStatus = .idle
        storedHistory = nil
        storedExactEdition = nil
        historyGuideID = nil
        historyVersionDraft = ""
        historyCursor = nil
        previousHistoryCursors = []
        comparisonIDs = []
        cancelBody()
    }

    /// - Input: currently retained metadata page and its dependent history state.
    /// - Output: empty page state and no previous page action authority.
    /// - What: revokes the page revision, cursors, history and body presentation.
    /// - Dependencies: page task cancellation, revision UUID and cancelHistory().
    private func cancelPage() {
        pageTask?.cancel()
        pageTask = nil
        pageRevision = UUID()
        pageStatus = .idle
        storedPage = nil
        cursor = nil
        previousCursors = []
        cancelHistory()
    }
}
