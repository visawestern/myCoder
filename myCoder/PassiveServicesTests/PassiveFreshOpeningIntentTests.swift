import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// A real in-memory local opening read, without AppState, model requests,
/// profile, live history store or native scroll. This proves only the
/// independent pre-mount authority, not ordinary first-paint timing.
@Suite("Fresh passive local opening authority")
struct PassiveFreshOpeningIntentTests {
    private typealias Intent = PassiveFreshOpeningIntent
    private typealias Window = PassiveChatPresentationWindow

    private var ready: Intent.Conditions {
        .init(isLocal: true, hasCachedOrMergedRows: false, hasPublishedNonemptyBody: false,
              hasInteraction: false, hasFocusOrSeek: false, hasLiveOrUnsavedRows: false)
    }

    @Test("Exact new local opening shows the structural suffix without claiming physical bottom")
    func freshOpeningProof() throws {
        let fixture = try Fixture()
        var intent = Intent()
        let checked1 = intent.begin(scope: fixture.scope, previousVisitID: UUID(), conditions: ready)
        try #require(checked1)
        let checked2 = consume(&intent, fixture: fixture)
        let proof = try #require(checked2)
        #expect(proof.coverage.hiddenRawIDs == fixture.raw.prefix(40).map(\.id))
        #expect(proof.coverage.hiddenDisplayedIDs == fixture.canonical.messages.prefix(40).map(\.id))
        #expect(proof.coverage.latestUserAnchors.count == 10)
        let evidence = try #require(Window.Evidence.validatedFreshOpening(
            proof: proof, canonical: fixture.canonical, scope: fixture.scope,
            sourceRevision: fixture.revision, databaseGeneration: fixture.generation
        ))
        #expect(!evidence.confirmedBottom)
        var window = Window(canonical: fixture.canonical, evidence: evidence)
        #expect(window.hiddenPrefixCount == 40)
        let presentation = window.presentation(canonical: fixture.canonical, owner: fixture.scope.owner)
        #expect(presentation.messages.map(\.id) == fixture.raw.suffix(20).map(\.id))
        #expect(presentation.messages.map(\.content) == fixture.raw.suffix(20).map(\.content))
        #expect(presentation.messages.map(\.isFinished) == fixture.raw.suffix(20).map(\.isFinished))
        #expect(presentation.messages.map(\.timestamp) == fixture.raw.suffix(20).map(\.timestamp))
        #expect(presentation.lastMessageID == fixture.canonical.lastMessageID)
        #expect(presentation.pairKeys == fixture.canonical.pairKeys)
        #expect(fixture.raw.count == 60 && fixture.canonical.count == 60)
        let visible = try #require(presentation.messages.first?.id)
        let plan = try #require(window.planOlderTurns(owner: fixture.scope.owner, revision: window.revision,
                                                       preserving: visible, count: 1))
        let checked3 = window.commit(plan)
        try #require(checked3)
        #expect(window.presentation(canonical: fixture.canonical, owner: fixture.scope.owner).count == 22)
        let revealedAnchor = try #require(window.presentedIDs.first)
        // Fresh-opening intent is never idle-rehide authority. The existing
        // timer must still present its independent physical-bottom proof.
        #expect(window.idleRehideCandidate(canonical: fixture.canonical, evidence: evidence,
                    baselineHiddenIDs: proof.coverage.hiddenDisplayedIDs,
                    authorizedGroupIDs: [revealedAnchor]) == nil)
        #expect(fixture.canonical.count == 60)
        // The opening ledger cannot produce a second proof for the same visit.
        let checked4 = consume(&intent, fixture: fixture) == nil
        #expect(checked4)
        let checked5 = !intent.begin(scope: fixture.scope, previousVisitID: UUID(), conditions: ready)
        #expect(checked5)
    }

    @Test("A stale opening or prior body cannot authorize a fresh presentation")
    func staleAndPublished() throws {
        let fixture = try Fixture()
        var intent = Intent()
        let checked6 = !intent.begin(scope: fixture.scope, previousVisitID: fixture.scope.hydrationVisitID, conditions: ready)
        #expect(checked6)
        let checked7 = intent.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked7)
        let foreignScene = Intent.Scope(owner: .init(windowID: UUID(), chatID: fixture.session,
                                                      displayGeneration: UUID()), projectRoot: fixture.root.path,
                                        hydrationVisitID: fixture.scope.hydrationVisitID,
                                        openingID: fixture.scope.openingID)
        let checked8 = consume(&intent, fixture: fixture, scope: foreignScene) == nil
        #expect(checked8)
        let oldOpening = Intent.Scope(owner: fixture.scope.owner, projectRoot: fixture.root.path,
                                      hydrationVisitID: fixture.scope.hydrationVisitID, openingID: UUID())
        let checked9 = consume(&intent, fixture: fixture, scope: oldOpening) == nil
        #expect(checked9)
        let wrongProject = Intent.Scope(owner: fixture.scope.owner, projectRoot: "/other-fixture",
                                        hydrationVisitID: fixture.scope.hydrationVisitID, openingID: fixture.scope.openingID)
        let checked10 = consume(&intent, fixture: fixture, scope: wrongProject) == nil
        #expect(checked10)
        intent.noteNonemptyPublication(scope: fixture.scope)
        let checked11 = consume(&intent, fixture: fixture) == nil
        #expect(checked11)

        var cancelled = Intent()
        let checked12 = cancelled.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked12)
        cancelled.cancel()
        let checked13 = consume(&cancelled, fixture: fixture) == nil
        #expect(checked13)

        var fresh = Intent()
        let checked14 = fresh.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked14)
        let checked15 = consume(&fresh, fixture: fixture)
        let proof = try #require(checked15)
        #expect(Window.Evidence.validatedFreshOpening(proof: proof, canonical: fixture.canonical,
                    scope: oldOpening, sourceRevision: fixture.revision,
                    databaseGeneration: fixture.generation) == nil)
        #expect(Window.Evidence.validatedFreshOpening(proof: proof, canonical: fixture.canonical,
                    scope: fixture.scope, sourceRevision: UUID(), databaseGeneration: fixture.generation) == nil)
        let otherDB = DatabaseManager.createInMemory()
        let otherGeneration = try #require(otherDB.startupReadReceipt)
        #expect(Window.Evidence.validatedFreshOpening(proof: proof, canonical: fixture.canonical,
                    scope: fixture.scope, sourceRevision: fixture.revision, databaseGeneration: otherGeneration) == nil)
    }

    @Test("Cached, painted, user-directed, live, remote and lazy openings fail open")
    func disqualifyingConditions() throws {
        let fixture = try Fixture()
        for flag in 0..<6 {
            let blocked = Intent.Conditions(isLocal: flag != 0, hasCachedOrMergedRows: flag == 1,
                hasPublishedNonemptyBody: flag == 2, hasInteraction: flag == 3,
                hasFocusOrSeek: flag == 4, hasLiveOrUnsavedRows: flag == 5)
            var initial = Intent()
            let checked16 = !initial.begin(scope: fixture.scope, previousVisitID: nil, conditions: blocked)
            #expect(checked16)
            var changed = Intent()
            let checked17 = changed.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
            try #require(checked17)
            let checked18 = consume(&changed, fixture: fixture, conditions: blocked) == nil
            #expect(checked18)
        }
        var lazy = Intent()
        let checked19 = lazy.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked19)
        let checked20 = consume(&lazy, fixture: fixture, eager: false) == nil
        #expect(checked20)
        #expect(fixture.canonical.count == 60)
    }

    @Test("Same-ID text or lite part changes, missing rows, protected state and foreign generation reject")
    func exactSourceChanges() throws {
        let fixture = try Fixture()
        var textChanged = fixture.raw
        textChanged[0].content = "Changed after load"
        var partsChanged = fixture.raw
        partsChanged[0].parts[0] = .text("Changed lite part")
        var finishedChanged = fixture.raw
        finishedChanged[0].isFinished.toggle()
        var missing = fixture.raw
        missing.remove(at: 3)
        for raw in [textChanged, partsChanged, finishedChanged, missing] {
            var intent = Intent()
            let checked21 = intent.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
            try #require(checked21)
            let checked22 = consume(&intent, fixture: fixture, raw: raw) == nil
            #expect(checked22)
        }
        var protected = Intent()
        let checked23 = protected.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked23)
        let checked24 = consume(&protected, fixture: fixture, protectedIDs: [fixture.raw[0].id]) == nil
        #expect(checked24)
        var foreign = Intent()
        let checked25 = foreign.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked25)
        let otherDB = DatabaseManager.createInMemory()
        let otherGeneration = try #require(otherDB.startupReadReceipt)
        let checked26 = consume(&foreign, fixture: fixture, generation: otherGeneration) == nil
        #expect(checked26)
        let unanchored = try Fixture(take: 59)
        var unanchoredIntent = Intent()
        let checked27 = unanchoredIntent.begin(scope: unanchored.scope, previousVisitID: nil, conditions: ready)
        try #require(checked27)
        #expect(unanchored.raw.first?.role == .assistant)
        let checked28 = consume(&unanchoredIntent, fixture: unanchored) == nil
        #expect(checked28)
    }

    @Test("Canonically equivalent send and tool-result metadata bytes still revoke opening proof")
    func unicodeMetadataChanges() throws {
        let fixture = try Fixture(unicodeMetadata: true)
        let composed = "caf\u{00e9}"
        let decomposed = "cafe\u{0301}"
        #expect(composed == decomposed)
        #expect(!composed.utf8.elementsEqual(decomposed.utf8))
        let index = try #require(fixture.raw.firstIndex(where: { $0.id == "row-5" }))
        let original = fixture.raw[index]
        let info = try #require(original.sendInfo)
        #expect(info.modelID?.utf8.elementsEqual(composed.utf8) == true)
        let originalKey = try #require(original.toolResultMeta.keys.first)
        #expect(originalKey.utf8.elementsEqual(composed.utf8))
        let meta = try #require(original.toolResultMeta[originalKey])
        var cases: [[Message]] = []
        for field in 0..<5 {
            var raw = fixture.raw
            var changed = info
            switch field {
            case 0: changed.modelID = decomposed
            case 1: changed.providerID = decomposed
            case 2: changed.systemPrompt = decomposed
            case 3: changed.variant = decomposed
            default: changed.tools = [decomposed]
            }
            #expect(changed == info) // the former synthesized comparison was insufficient
            raw[index].sendInfo = changed
            cases.append(raw)
        }
        var changedKey = fixture.raw
        changedKey[index].toolResultMeta = [decomposed: meta]
        #expect(changedKey[index].toolResultMeta == original.toolResultMeta)
        cases.append(changedKey)
        var changedCallID = fixture.raw
        changedCallID[index].toolResultMeta = [
            originalKey: .init(callID: decomposed, hasStoredResult: meta.hasStoredResult, length: meta.length)
        ]
        #expect(changedCallID[index].toolResultMeta == original.toolResultMeta)
        cases.append(changedCallID)
        for raw in cases {
            var intent = Intent()
            let checked29 = intent.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
            try #require(checked29)
            let checked30 = consume(&intent, fixture: fixture, raw: raw) == nil
            #expect(checked30)
        }
        // Same source, same exact metadata remains eligible.
        var unchanged = Intent()
        let checked31 = unchanged.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked31)
        let checked32 = consume(&unchanged, fixture: fixture) != nil
        #expect(checked32)
    }

    @Test("Stored collection evidence changes revoke exact fresh-opening proof")
    func collectionMetadataChanges() throws {
        let composed = "caf\u{00e9}"
        let decomposed = "cafe\u{0301}"
        let original = try collectionFact(mode: composed, entered: true, seconds: 12.25)
        let alias = try collectionFact(mode: decomposed, entered: true, seconds: 12.25)
        #expect(original == alias)
        #expect(!original.modeRaw.utf8.elementsEqual(alias.modeRaw.utf8))
        let fixture = try Fixture(collectionMetadata: original)
        let index = try #require(fixture.raw.firstIndex(where: { $0.id == "row-4" }))
        let loaded = try #require(fixture.raw[index].sendInfo?.recordedContextCollection)
        #expect(loaded.modeRaw.utf8.elementsEqual(composed.utf8))
        let variants: [RecordedContextCollectionFact?] = [
            nil, alias,
            try collectionFact(mode: "normal", entered: true, seconds: 12.25),
            try collectionFact(mode: composed, entered: false, seconds: 12.25),
            try collectionFact(mode: composed, entered: true, seconds: 12.5)
        ]
        for variant in variants {
            var raw = fixture.raw
            raw[index].sendInfo?.recordedContextCollection = variant
            var changed = Intent()
            let began = changed.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
            try #require(began)
            let rejected = consume(&changed, fixture: fixture, raw: raw) == nil
            #expect(rejected)
        }
        var unchanged = Intent()
        let began = unchanged.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(began)
        let accepted = consume(&unchanged, fixture: fixture) != nil
        #expect(accepted)

        // Historical absent fact and a newly rendered fact must not compare equal.
        let historical = try Fixture(unicodeMetadata: true)
        let oldIndex = try #require(historical.raw.firstIndex(where: { $0.id == "row-5" }))
        let oldInfo = try #require(historical.raw[oldIndex].sendInfo)
        #expect(oldInfo.recordedContextCollection == nil)
        var added = historical.raw
        added[oldIndex].sendInfo?.recordedContextCollection = original
        var oldIntent = Intent()
        let oldBegan = oldIntent.begin(scope: historical.scope, previousVisitID: nil, conditions: ready)
        try #require(oldBegan)
        let rejected = consume(&oldIntent, fixture: historical, raw: added) == nil
        #expect(rejected)
    }

    private func collectionFact(mode: String, entered: Bool, seconds: Double) throws -> RecordedContextCollectionFact {
        let bytes = try JSONSerialization.data(withJSONObject: [
            "modeRaw": mode, "enteredPointCollection": entered, "observedAt": seconds
        ])
        return try JSONDecoder().decode(RecordedContextCollectionFact.self, from: bytes)
    }

    @Test("Assistant local preparation metadata invalidates a stale exact opening proof")
    func localPreparationChanges() throws {
        let first = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial,
            observedAt: Date(timeIntervalSinceReferenceDate: 1)))
        let second = try #require(RecordedLocalPreparationAttempt(ordinal: 2, kind: .busyRetry,
            observedAt: Date(timeIntervalSinceReferenceDate: 2)))
        let original = try #require(RecordedLocalPreparationAttempts([first]))
        let fixture = try Fixture(preparationMetadata: original)
        let index = try #require(fixture.raw.firstIndex(where: { $0.id == "row-5" }))
        #expect(fixture.raw[index].recordedLocalPreparationAttempts == original)
        for changed in [nil, original.appending(second)] {
            var raw = fixture.raw
            raw[index].recordedLocalPreparationAttempts = changed
            var intent = Intent()
            let began = intent.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
            try #require(began)
            let rejected = consume(&intent, fixture: fixture, raw: raw) == nil
            #expect(rejected)
        }
        var unchanged = Intent()
        let began = unchanged.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(began)
        let accepted = consume(&unchanged, fixture: fixture) != nil
        #expect(accepted)
    }

    @Test("Only the completed exact publication can consume, even after identical bytes return")
    func completedPublicationIsOneShot() throws {
        let fixture = try Fixture()
        var missing = Intent()
        let checked33 = missing.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked33)
        let checked34 = consume(&missing, fixture: fixture, complete: false) == nil
        #expect(checked34)

        var stale = Intent()
        let checked35 = stale.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked35)
        let checked36 = stale.complete(scope: fixture.scope, sourceRevision: fixture.revision)
        try #require(checked36)
        let changedRevision = UUID()
        let checked37 = !stale.complete(scope: fixture.scope, sourceRevision: changedRevision)
        #expect(checked37)
        let checked38 = consume(&stale, fixture: fixture, revision: changedRevision, complete: false) == nil
        #expect(checked38)
        let checked39 = consume(&stale, fixture: fixture, complete: false) == nil
        #expect(checked39)

        var visit = Intent()
        let checked40 = visit.begin(scope: fixture.scope, previousVisitID: nil, conditions: ready)
        try #require(checked40)
        let checked41 = visit.complete(scope: fixture.scope, sourceRevision: fixture.revision)
        try #require(checked41)
        let other = Intent.Scope(owner: .init(windowID: fixture.scope.owner.windowID, chatID: "other",
                                                displayGeneration: UUID()), projectRoot: fixture.root.path,
                                 hydrationVisitID: UUID(), openingID: UUID())
        let checked42 = visit.begin(scope: other, previousVisitID: fixture.scope.hydrationVisitID, conditions: ready)
        try #require(checked42)
        let checked43 = visit.complete(scope: other, sourceRevision: UUID())
        try #require(checked43)
        let returned = Intent.Scope(owner: .init(windowID: fixture.scope.owner.windowID, chatID: fixture.session,
                                                   displayGeneration: UUID()), projectRoot: fixture.root.path,
                                    hydrationVisitID: UUID(), openingID: UUID())
        let checked44 = visit.begin(scope: returned, previousVisitID: other.hydrationVisitID, conditions: ready)
        try #require(checked44)
        let checked45 = visit.complete(scope: returned, sourceRevision: fixture.revision)
        try #require(checked45)
        let checked46 = consume(&visit, fixture: fixture, scope: fixture.scope, complete: false) == nil
        #expect(checked46)
        let checked47 = consume(&visit, fixture: fixture, scope: returned, complete: false) != nil
        #expect(checked47)
    }

    private func consume(_ intent: inout Intent, fixture: Fixture, scope: Intent.Scope? = nil,
                         conditions: Intent.Conditions? = nil, eager: Bool = true,
                         raw: [Message]? = nil, protectedIDs: Set<String> = [],
                         generation: DatabaseStartupReadReceipt? = nil, revision: UUID? = nil,
                         complete: Bool = true) -> Intent.Proof? {
        let raw = raw ?? fixture.raw
        if complete { _ = intent.complete(scope: fixture.scope, sourceRevision: fixture.revision) }
        return intent.consume(scope: scope ?? fixture.scope, sourceRevision: revision ?? fixture.revision,
            conditions: conditions ?? ready, eager: eager, databaseGeneration: generation ?? fixture.generation,
            read: fixture.read, raw: raw, canonical: ChatFeedRenderLogic.snapshot(from: raw),
            protectedRawIDs: protectedIDs)
    }

    private struct Fixture {
        let root: URL
        let read: PassiveOpeningTailRead
        let generation: DatabaseStartupReadReceipt
        let scope: Intent.Scope
        let session = UUID().uuidString
        let revision = UUID()
        var raw: [Message] { read.messages }
        var canonical: ChatFeedSnapshot { ChatFeedRenderLogic.snapshot(from: raw) }

        init(take: Int = 60, unicodeMetadata: Bool = false,
             collectionMetadata: RecordedContextCollectionFact? = nil,
             preparationMetadata: RecordedLocalPreparationAttempts? = nil) throws {
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            root = FileManager.default.temporaryDirectory.appendingPathComponent("fresh-opening-\(UUID())")
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
            try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
            try db.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
            for n in 0..<64 {
                let id = "row-\(n)"
                let composed = "caf\u{00e9}"
                let metadata: String?
                if n == 4, let collectionMetadata {
                    var info = MessageSendInfo(modelID: "fixture", sentAt: Date(timeIntervalSinceReferenceDate: 3))
                    info.recordedContextCollection = collectionMetadata
                    metadata = MessageMetadataCodec.encode(sendInfo: info, contextSummary: "Fixture")
                } else if n == 5, let preparationMetadata {
                    metadata = MessageMetadataCodec.encode(sendInfo: nil, contextSummary: nil,
                        recordedLocalPreparationAttempts: preparationMetadata)
                } else {
                    metadata = unicodeMetadata && n == 5 ? MessageMetadataCodec.encode(
                        sendInfo: .init(modelID: composed, providerID: composed, temperature: 0.3, topP: 0.9,
                                        maxTokens: 100, systemPrompt: composed, variant: composed, tools: [composed]),
                        contextSummary: "Fixture") : nil
                }
                try db.insertMessage(id: id, sessionId: session,
                    role: n.isMultiple(of: 2) ? "user" : "assistant",
                    content: n.isMultiple(of: 7) ? "Error response \(n)" : "Text \(n)",
                    metadata: metadata, isFinished: !n.isMultiple(of: 5))
                try db.insertMessagePart(id: "\(id)-part", messageId: id, type: "text",
                                         content: "Part \(n)", sequenceOrder: 0)
                if unicodeMetadata && n == 5 {
                    try db.insertMessagePart(id: "\(id)-tool", messageId: id, type: "tool_call",
                                             toolName: "fixture", toolArgs: "{}", toolResult: "Fixture",
                                             toolCallId: composed, sequenceOrder: 1)
                }
            }
            read = bridge.loadPassiveOpeningTail(sessionId: session, take: take)
            generation = try #require(db.startupReadReceipt)
            _ = try #require(read.witness)
            scope = .init(owner: .init(windowID: UUID(), chatID: session, displayGeneration: UUID()),
                          projectRoot: root.path, hydrationVisitID: UUID(), openingID: UUID())
            #expect(!FileManager.default.fileExists(atPath: root.path))
        }
    }
}
