import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Complete legal artifact text and local export", .serialized)
struct IndexedSkillLegalArtifactTests {
    @Test("All actual legal artifacts produce exact regular-file byte wrappers without writing a user file")
    func exportCompleteTextBytes() throws {
        for item in VersionedReviewedLegalArtifacts.approvedDescriptors {
            let reference = VersionedReviewedLegalArtifacts.Reference(id: item.id, sha256: item.sha256)
            let receipt = try VersionedReviewedLegalArtifacts.read(reference)
            let document = ReviewedLegalTextDocument(bytes: receipt.utf8)
            let wrapper = document.exactFileWrapper()
            #expect(wrapper.isRegularFile)
            let bytes = try #require(wrapper.regularFileContents)
            #expect(bytes == receipt.utf8)
            #expect(bytes.count == item.byteCount)
            #expect(Data(receipt.text.utf8) == bytes)
            #expect(VersionedSkillCatalogIdentity.digest(bytes) == item.sha256)
        }
    }

    @Test("Exact receipt and visit state rejects stale A to B to A and different DB epoch results")
    func staleLegalDisclosureVisits() throws {
        let originalDB = DatabaseManager.createInMemory()
        let otherDB = DatabaseManager.createInMemory()
        let rows = try VersionedReviewedReferencePack.bundledEditions(packID: "reviewed-reference-pack-001")
        let origin = try importedBodies(database: originalDB, rows: rows)
        let other = try importedBodies(database: otherDB, rows: rows)
        let a = origin[0]
        let b = origin[1]
        let unrelatedGeneration = other[0]
        #expect(a.generation != unrelatedGeneration.generation)
        let descriptor = try #require(VersionedReviewedLegalArtifacts.approvedDescriptors.first)
        let artifact = try VersionedReviewedLegalArtifacts.read(.init(id: descriptor.id, sha256: descriptor.sha256))
        var state = IndexedSkillLegalDisclosureState()
        let oldVisit = state.begin(a)
        state.reset()
        let bVisit = state.begin(b)
        let oldAccepted = state.complete([artifact], body: a, visit: oldVisit)
        #expect(!oldAccepted)
        #expect(state.receipts.isEmpty && state.loading)
        state.reset()
        let returnedVisit = state.begin(a)
        let bAccepted = state.complete([artifact], body: b, visit: bVisit)
        #expect(!bAccepted)
        let repeatedOldAccepted = state.complete([artifact], body: a, visit: oldVisit)
        #expect(!repeatedOldAccepted)
        let otherEpochAccepted = state.complete([artifact], body: unrelatedGeneration, visit: returnedVisit)
        #expect(!otherEpochAccepted)
        #expect(state.receipts.isEmpty && state.loading)
        let newAccepted = state.complete([artifact], body: a, visit: returnedVisit)
        #expect(newAccepted)
        #expect(state.receipts == [artifact] && !state.loading && !state.unavailable)
        state.reset()
        #expect(state.receipts.isEmpty && state.selected == nil && state.visit == nil)
        let closedAccepted = state.complete([artifact], body: a, visit: returnedVisit)
        #expect(!closedAccepted)
    }

    private func importedBodies(database: DatabaseManager, rows: [VersionedSkillImportEdition]) throws
        -> [VersionedSkillEditionBody] {
        let generation = try #require(database.startupReadReceipt)
        let subset = Array(rows.prefix(2))
        let receipts = try database.importReviewedSkillEditions(subset, expectedGeneration: generation)
        return try zip(subset, receipts).map { edition, receipt in
            guard case .reviewedBody(_, let digest) = edition.content else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return try #require(try database.readVersionedSkillEditionBody(guideID: edition.guideID,
                editionID: receipt.editionID, expectedDigest: digest, expectedGeneration: generation))
        }
    }

}


/// Offscreen, non-key native host. This verifies mounting the actual passive
/// legal-text component; physical screen visibility/user save action are not claimed.
@MainActor
@Suite("Offscreen native legal disclosure component", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_REFERENCE_METADATA"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeIndexedSkillLegalArtifactTests {
    @Test("Complete actual legal text installs an inert native scrollable component and exact export bytes")
    func actualMountedLegalArtifact() throws {
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let item = try #require(VersionedReviewedLegalArtifacts.approvedDescriptors.first)
        let receipt = try VersionedReviewedLegalArtifacts.read(.init(id: item.id, sha256: item.sha256))
        let palette = SkillCatalogReferencePalette(textPrimary: .white, textSecondary: .gray,
            textMuted: .gray, surface: .black, border: .white)
        let component = IndexedSkillLegalArtifactContent(receipt: receipt, language: .english, palette: palette)
        let frame = NSRect(x: -20_000, y: -20_000, width: 600, height: 500)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.alphaValue = 0
        let host = NSHostingView(rootView: component.frame(width: frame.width))
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(!window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0)
        try #require(!NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        #expect(host.fittingSize.width > 0 && host.fittingSize.height > 0)
        let doc = ReviewedLegalTextDocument(bytes: component.receipt.utf8)
        #expect(doc.exactFileWrapper().regularFileContents == receipt.utf8)
        #expect(Data(component.receipt.text.utf8) == receipt.utf8)
        #expect(component.receipt.utf8.count > VersionedSkillCatalogLimits.licenseNoticeBytes)
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}
