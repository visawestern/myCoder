import SwiftUI
import MyCoderCore
import MyCoderStorage

/// Explicit fixtures can observe genuine passive controls without changing the
/// normal cursor styling, real owner sampler, storage access or user settings.
package enum PassiveRecordedEvidenceControl: Hashable {
    case journal, memory, search, chronology
}

@MainActor
package struct PassiveRecordedEvidenceFixture {
    package let language: AppLanguage
    package let filePalette: RecordedFileJournalPalette
    package let memoryPalette: StoredProjectMemoryPalette
    package let captureButton: @MainActor (PassiveRecordedEvidenceControl, UUID, PrimitiveButtonStyleConfiguration, Bool) -> Void
    package let captureDraft: @MainActor (UUID, Binding<String>) -> Void
    package let presentFiles: @MainActor (PassiveRecordedFileJournal, Bool) -> Void
    package let presentMemory: @MainActor (PassiveStoredProjectMemory, Bool) -> Void
    package let presentChronology: @MainActor (PassiveRecordedChronology, Bool) -> Void

    package init(language: AppLanguage, filePalette: RecordedFileJournalPalette,
                 memoryPalette: StoredProjectMemoryPalette,
                 captureButton: @escaping @MainActor (PassiveRecordedEvidenceControl, UUID, PrimitiveButtonStyleConfiguration, Bool) -> Void,
                 captureDraft: @escaping @MainActor (UUID, Binding<String>) -> Void,
                 presentFiles: @escaping @MainActor (PassiveRecordedFileJournal, Bool) -> Void,
                 presentMemory: @escaping @MainActor (PassiveStoredProjectMemory, Bool) -> Void,
                 presentChronology: @escaping @MainActor (PassiveRecordedChronology, Bool) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.language = language
        self.filePalette = filePalette
        self.memoryPalette = memoryPalette
        self.captureButton = captureButton
        self.captureDraft = captureDraft
        self.presentFiles = presentFiles
        self.presentMemory = presentMemory
        self.presentChronology = presentChronology
    }

    /// - Input: one previously localized fixed UI key.
    /// - Output: fixture-localized label without reading the process settings.
    /// - What: affects appearance only, not selection or requests.
    /// - Dependencies: explicit fixture language.
    func label(_ key: String) -> String { LocalizationRuntime.t(key, language: language) }
}

/// Captures the actual mounted primitive configuration; it never triggers it.
@MainActor
package struct PassiveRecordedEvidenceCaptureStyle: PrimitiveButtonStyle {
    let fixture: PassiveRecordedEvidenceFixture
    let control: PassiveRecordedEvidenceControl
    let visit: UUID
    let enabled: Bool

    /// - Input: SwiftUI's real primitive configuration.
    /// - Output: the unchanged label and its test-only capture callback.
    /// - What: does not simulate or reconstruct the action.
    /// - Dependencies: the current rendered control visit.
    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onAppear { fixture.captureButton(control, visit, configuration, enabled) }
            .onChange(of: visit) { _, updated in fixture.captureButton(control, updated, configuration, enabled) }
            .onChange(of: enabled) { _, updated in fixture.captureButton(control, visit, configuration, updated) }
    }
}

@MainActor
struct PassiveRecordedEvidenceButtonStyle: ViewModifier {
    let fixture: PassiveRecordedEvidenceFixture?
    let control: PassiveRecordedEvidenceControl
    let visit: UUID?
    let enabled: Bool

    /// - Input: the actual read button and optional explicit fixture.
    /// - Output: ordinary hand-cursor style or captured primitive configuration.
    /// - What: preserves the production style when no test fixture is supplied.
    /// - Dependencies: SwiftUI buttonStyle.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let fixture, let visit {
            content.buttonStyle(PassiveRecordedEvidenceCaptureStyle(fixture: fixture, control: control, visit: visit, enabled: enabled))
        } else {
            content.buttonStyle(HandCursorButtonStyle())
        }
    }
}

/// The disclosure uses SwiftUI's own expansion binding. Only the explicit
/// fixture supplies this style to capture the real disclosure action.
@MainActor
private struct PassiveRecordedEvidenceCaptureDisclosure: DisclosureGroupStyle {
    let fixture: PassiveRecordedEvidenceFixture
    let visit: UUID

    /// - Input: the mounted disclosure label, expansion binding and content.
    /// - Output: a captured button for the actual binding and expanded content.
    /// - What: no independent visibility state or reconstructed chronology.
    /// - Dependencies: SwiftUI DisclosureGroupStyle.Configuration.
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                configuration.label
            }
            .buttonStyle(PassiveRecordedEvidenceCaptureStyle(fixture: fixture, control: .chronology, visit: visit, enabled: true))
            if configuration.isExpanded { configuration.content }
        }
    }
}

@MainActor
struct PassiveRecordedEvidenceDisclosureStyle: ViewModifier {
    let fixture: PassiveRecordedEvidenceFixture?
    let visit: UUID?

    /// - Input: the production disclosure and optional fixture visit.
    /// - Output: unchanged system disclosure or a test capture of its binding.
    /// - What: neither constructs nor reads new timeline records.
    /// - Dependencies: the existing disclosure content.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let fixture, let visit {
            content.disclosureGroupStyle(PassiveRecordedEvidenceCaptureDisclosure(fixture: fixture, visit: visit))
        } else {
            content
        }
    }
}
