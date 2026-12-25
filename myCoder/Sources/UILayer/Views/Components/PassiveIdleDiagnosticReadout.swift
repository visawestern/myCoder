import Foundation
import SwiftUI

/// Local opt-in readout. No capture until the user presses Start, no periodic
/// observation, no account data, no persisted setting or telemetry.
@MainActor
package struct PassiveIdleDiagnosticReadout: View {
    package static let isEnabled = ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_IDLE_RECEIPT"] == "1"
    package let runtime: PassiveStructuralPanelRuntime
    package let expectedScope: PassiveStructuralPanelRuntime.Scope?
    package let expectedSource: UUID
    private let ownerIsCurrent: @MainActor () -> Bool
    @State private var result: PassiveIdleDiagnosticReceipt?

    /// - Input: current panel runtime and immutable owner/source captured by its chrome.
    /// - Output: local readout, initially without a diagnostic capture.
    /// - What: retain only the same view-owned runtime; no scene-wide registry.
    /// - Dependencies: exact local passive scope.
    package init(runtime: PassiveStructuralPanelRuntime, expectedScope: PassiveStructuralPanelRuntime.Scope?,
                 expectedSource: UUID, ownerIsCurrent: @escaping @MainActor () -> Bool) {
        self.runtime = runtime
        self.expectedScope = expectedScope
        self.expectedSource = expectedSource
        self.ownerIsCurrent = ownerIsCurrent
    }

    private var isCurrent: Bool {
        guard ownerIsCurrent(), let expectedScope, let scope = runtime.scope else { return false }
        return scope.owner.windowID == expectedScope.owner.windowID
            && scope.owner.displayGeneration == expectedScope.owner.displayGeneration
            && scope.owner.chatID.utf8.elementsEqual(expectedScope.owner.chatID.utf8)
            && scope.projectRoot.utf8.elementsEqual(expectedScope.projectRoot.utf8)
            && scope.hydrationVisitID == expectedScope.hydrationVisitID
            && runtime.sourceRevision == expectedSource
    }

    private var canStartCapture: Bool {
        guard isCurrent, let scope = runtime.scope, runtime.window != nil,
              runtime.freshInitialStamp == nil, runtime.expectedCorrection == nil,
              let publication = runtime.published, runtime.desired == publication,
              publication.stamp.owner == scope.owner,
              publication.stamp.owner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8),
              publication.stamp.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8),
              publication.stamp.layoutRevision == expectedSource else { return false }
        return runtime.anchor.viewportReceipt(stamp: publication.stamp, presentedIDs: publication.ids) != nil
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Button(L.t("Start idle receipt")) {
                    // Native publication is not observable; check the actual
                    // latest acknowledgement at click time, not at old body creation.
                    guard canStartCapture, runtime.beginIdleDiagnosticCapture() else {
                        result = nil
                        return
                    }
                    result = runtime.idleDiagnosticReceipt
                }
                Button(L.t("Read")) {
                    result = isCurrent ? runtime.idleDiagnosticReceipt : nil
                }
                Button(L.t("Stop")) {
                    result = isCurrent ? runtime.endIdleDiagnosticCapture() : nil
                }
                Spacer(minLength: 0)
            }
            if let result {
                Text(verbatim: label(result)).lineLimit(2).help(label(result))
            } else {
                Text(L.t("No idle receipt")).lineLimit(2)
            }
        }
        .buttonStyle(.plain)
        .font(.caption)
        .padding(.horizontal, 8)
        .frame(height: 50)
        .disabled(!isCurrent)
        .background(Color.mimo.backgroundAlt)
    }

    /// - Input: one content-free snapshot read explicitly by the user.
    /// - Output: last concrete arm, claim, acknowledgement and release counts.
    /// - What: no inferred success or memory-byte claim.
    /// - Dependencies: captured scalar counts and monotonic duration.
    private func label(_ result: PassiveIdleDiagnosticReceipt) -> String {
        var fields = [L.t("Arms") + " \(result.armCount)"]
        if let groups = result.armedGroupCount { fields.append(L.t("Groups") + " \(groups)") }
        if let elapsed = result.elapsedAtClaim, let groups = result.claimedGroupCount {
            let parts = elapsed.components
            let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
            fields.append(L.t("Claimed") + " \(groups) @ \(String(format: "%.3f s", seconds))")
        }
        if let rows = result.preparedHiddenRows { fields.append(L.t("Prepared hidden rows") + " \(rows)") }
        if result.nativeAcknowledged { fields.append(L.t("Native acknowledgement")) }
        for attempt in result.releaseAttempts {
            fields.append(L.t("Pool entries") + " \(attempt.before)→\(attempt.after) (\(attempt.released))")
        }
        return fields.joined(separator: " · ")
    }
}

extension ChatPanelView {
    /// - Input: existing panel chrome, its actual local runtime and QA opt-in.
    /// - Output: unchanged chrome by default; fixed strip outside the feed only in QA.
    /// - What: explicit controls cannot scroll, change messages or acquire another panel.
    /// - Dependencies: current exact scene/store scope and local readout.
    @ViewBuilder
    package func idleDiagnosticChrome<Content: View>(_ content: Content) -> some View {
        if PassiveIdleDiagnosticReadout.isEnabled {
            content.safeAreaInset(edge: .top, spacing: 0) {
                PassiveIdleDiagnosticReadout(runtime: passiveStructuralRuntime, expectedScope: idleDiagnosticScope,
                    expectedSource: passiveStructuralRuntime.sourceRevision,
                    ownerIsCurrent: { idleDiagnosticScope != nil })
                    .id(passiveStructuralRuntime.sourceRevision)
            }
        } else {
            content
        }
    }

    /// - Input: this actual current panel and its immutable local owner.
    /// - Output: exact same owned local scope, or disabled diagnostic controls.
    /// - What: reject stale visit or other scene; native acknowledgement is checked at Start.
    /// - Dependencies: existing store/selection identity and passive runtime.
    private var idleDiagnosticScope: PassiveStructuralPanelRuntime.Scope? {
        let runtime = passiveStructuralRuntime
        guard let scope = runtime.scope, passiveScrollSceneID == scope.owner.windowID,
              messageStore.currentSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              messageStore.partsHydrationVisitID == scope.hydrationVisitID,
              appState.selectedSession?.id.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              appState.toolWorkingDirectory.utf8.elementsEqual(scope.projectRoot.utf8) else { return nil }
        return scope
    }
}
