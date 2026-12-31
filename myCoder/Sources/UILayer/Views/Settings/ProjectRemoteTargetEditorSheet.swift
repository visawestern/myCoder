import SwiftUI
import MyCoderCore
import MyCoderStorage

/// Explicit passive metadata editor. Every row and action retain the original
/// window-owned session. There is no peer verification or SSH permission UI.
@MainActor
struct ProjectRemoteTargetEditorSheet: View {
    @Bindable var session: ProjectRemoteTargetEditorSession
    @Environment(\.dismiss) private var dismiss
    private let fixture: ProjectRemoteTargetEditorNativeFixture?
    private var labels: ProjectRemoteTargetEditorLabels { .localized(session.language) }
    private var palette: ProjectRemoteTargetEditorPalette { fixture?.palette ?? .current }

    init(session: ProjectRemoteTargetEditorSession, fixture: ProjectRemoteTargetEditorNativeFixture? = nil) {
        self.session = session
        self.fixture = fixture
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let failure = session.failure {
                Text(verbatim: failureMessage(failure))
                    .interfaceFont(size: 12)
                    .foregroundColor(palette.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("remote-target-editor.failure")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let formID = session.formID { form(formID) }
                    if let pending = session.pendingRevoke, let revokeID = session.revokeID {
                        removeConfirmation(pending, proposalID: revokeID)
                    }
                    listing
                }
            }
            footer
        }
        .padding(20)
        .frame(minWidth: 630, idealWidth: 700, minHeight: 470, idealHeight: 580)
        .environment(\.layoutDirection, session.language.isRTL ? .rightToLeft : .leftToRight)
        .task { await session.firstPage() }
        .onDisappear { session.close() }
        .interactiveDismissDisabled(session.busy)
        .accessibilityIdentifier("remote-target-editor.sheet")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: labels.title)
                .interfaceFont(size: 20, weight: .semibold)
            Text(verbatim: session.projectName)
                .interfaceFont(size: 13, weight: .semibold)
            Text(verbatim: session.projectRoot)
                .interfaceFont(size: 11, design: .monospaced)
                .textSelection(.enabled)
                .foregroundColor(palette.textSecondary)
            Text(verbatim: labels.notice)
                .interfaceFont(size: 12)
                .foregroundColor(palette.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("remote-target-editor.unverified-notice")
        }
    }

    private var listing: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let page = session.page {
                if page.records.isEmpty {
                    Text(verbatim: labels.empty)
                        .interfaceFont(size: 12)
                        .foregroundColor(palette.textMuted)
                }
                ForEach(page.records, id: \.target.id) { record in
                    targetRow(record)
                }
            }
        }
    }

    /// - Input: one exact current passive row, not an executable connection.
    /// - Output: localized metadata, literal address/fingerprint and explicit edit/remove controls.
    /// - What: always label the fingerprint unverified.
    /// - Dependencies: present editor session and public fingerprint renderer.
    private func targetRow(_ record: ManagedProjectRemoteTargetRecord) -> some View {
        let target = record.target
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: target.endpoint.host)
                        .interfaceFont(size: 13, weight: .semibold)
                        .textSelection(.enabled)
                    Text(verbatim: "\(labels.login): \(target.endpoint.login)   \(labels.port): \(target.endpoint.port)")
                        .interfaceFont(size: 11)
                        .foregroundColor(palette.textSecondary)
                }
                Spacer()
                Text(verbatim: labels.recorded)
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(palette.warning)
                observed(Button(labels.edit) { session.beginEdit(record) }
                    .disabled(!session.canModify)
                    .accessibilityIdentifier("remote-target-editor.edit"), control: .edit(target.id, target.revision))
                observed(Button(labels.revoke) { session.requestRevoke(record) }
                    .disabled(!session.canModify)
                    .accessibilityIdentifier("remote-target-editor.remove"), control: .remove(target.id, target.revision))
            }
            Text(verbatim: String(decoding: target.remoteRoot, as: UTF8.self))
                .interfaceFont(size: 11, design: .monospaced)
                .textSelection(.enabled)
            Text(verbatim: ProjectRemoteTargetFingerprint.render(target.hostKeySHA256) ?? "")
                .interfaceFont(size: 10, design: .monospaced)
                .foregroundColor(palette.textSecondary)
                .textSelection(.enabled)
        }
        .padding(10)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("remote-target-editor.row")
    }

    /// - Input: the exact current local form identity.
    /// - Output: literal fields and Save/Cancel callbacks bound to that identity.
    /// - What: never let a disappeared Save button submit a later record's draft.
    /// - Dependencies: form-bound session action.
    private func form(_ formID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: session.editing == nil ? labels.add : labels.edit)
                .interfaceFont(size: 15, weight: .semibold)
            TextField(labels.host, text: $session.draft.host)
                .accessibilityIdentifier("remote-target-editor.host")
            TextField(labels.login, text: $session.draft.login)
                .accessibilityIdentifier("remote-target-editor.login")
            TextField(labels.port, text: $session.draft.port)
                .accessibilityIdentifier("remote-target-editor.port")
            TextField(labels.remoteRoot, text: $session.draft.remoteRoot)
                .accessibilityIdentifier("remote-target-editor.root")
            TextField(labels.fingerprint, text: $session.draft.fingerprint)
                .accessibilityIdentifier("remote-target-editor.fingerprint")
            Text(verbatim: labels.fingerprintHelp)
                .interfaceFont(size: 11)
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(labels.cancel) { session.cancelForm(id: formID) }
                observed(Button(labels.save) { Task { await session.save(id: formID) } }
                    .accessibilityIdentifier("remote-target-editor.save"), control: .save(formID), prominent: true)
            }
        }
        .padding(10)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .disabled(!session.canInteract)
    }

    /// - Input: current explicit row removal proposal.
    /// - Output: local confirmation showing the affected endpoint and passive scope.
    /// - What: no implicit removal; require a second explicit action.
    /// - Dependencies: retained session proposal.
    private func removeConfirmation(_ record: ManagedProjectRemoteTargetRecord, proposalID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: labels.revokeTitle)
                .interfaceFont(size: 14, weight: .semibold)
            Text(verbatim: record.target.endpoint.host)
                .interfaceFont(size: 12, weight: .medium)
            Text(verbatim: labels.revokeBody)
                .interfaceFont(size: 11)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(labels.cancel) { session.cancelRevoke(id: proposalID) }
                observed(Button(labels.revoke, role: .destructive) { Task { await session.confirmRevoke(id: proposalID) } }
                    .accessibilityIdentifier("remote-target-editor.confirm-remove"),
                    control: .confirmRemove(record.target.id, proposalID))
            }
        }
        .padding(10)
        .background(palette.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .disabled(!session.canInteract)
    }

    private var footer: some View {
        HStack {
            observed(Button(labels.add) { session.beginAdd() }
                .disabled(!session.canModify)
                .accessibilityIdentifier("remote-target-editor.add"), control: .add)
            Button(labels.first) { Task { await session.firstPage() } }
                .disabled(!session.canPage)
                .accessibilityIdentifier("remote-target-editor.first")
            Button(labels.next) { Task { await session.nextPage() } }
                .disabled(!session.canPage || session.page?.nextCursor == nil)
                .accessibilityIdentifier("remote-target-editor.next")
            if session.busy { ProgressView().controlSize(.small) }
            Spacer()
            Button(labels.close) {
                session.close()
                dismiss()
            }
            .disabled(session.busy)
        }
    }

    /// - Input: the actual sheet button and its synthetic observation identity.
    /// - Output: unchanged production control, or its real primitive configuration observed in a test.
    /// - What: test fixture never introduces a different mutation action or reads user appearance.
    /// - Dependencies: optional test-only fixture and native primitive button style.
    @ViewBuilder private func observed<Content: View>(_ content: Content,
        control: ProjectRemoteTargetEditorNativeFixture.Control, prominent: Bool = false) -> some View {
        if let fixture {
            content.buttonStyle(ProjectRemoteTargetEditorCaptureStyle { fixture.capture(control, $0, $1) })
                .id(control)
        } else if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content
        }
    }

    /// - Input: package-safe typed metadata failure.
    /// - Output: selected-language actionable text with no storage diagnostic data.
    /// - What: never expose raw SQL, credential paths or local host errors.
    /// - Dependencies: explicit editor labels.
    private func failureMessage(_ failure: ProjectRemoteTargetRegistryFailure) -> String {
        switch failure {
        case .invalidInput: labels.invalidInput
        case .stale: labels.stale
        case .unavailable: labels.unavailable
        }
    }
}
