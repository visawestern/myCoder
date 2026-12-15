import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("STO-27 configuration transfer UX")
struct AppConfigurationTransferLogicTests {
    @Test("global configuration import requires explicit replacement confirmation")
    func importRequiresConfirmation() {
        #expect(AppConfigurationTransferLogic.importRequiresConfirmation)
    }

    @Test("failed export produces a visible failure notice")
    func failedExportIsNotSilent() {
        let notice = AppConfigurationTransferLogic.notice(
            operation: .export,
            succeeded: false
        )
        #expect(notice.outcome == .failure)
        #expect(!notice.title.isEmpty)
        #expect(!notice.message.isEmpty)
    }

    @Test("failed import produces a visible failure notice")
    func failedImportIsNotSilent() {
        let notice = AppConfigurationTransferLogic.notice(
            operation: .import,
            succeeded: false
        )
        #expect(notice.outcome == .failure)
        #expect(!notice.title.isEmpty)
        #expect(!notice.message.isEmpty)
    }

    @Test("successful export/import notices carry success outcome and stable id")
    func successNotices() {
        let exported = AppConfigurationTransferLogic.notice(operation: .export, succeeded: true)
        #expect(exported.outcome == .success)
        #expect(exported.title == "Configuration exported")
        #expect(exported.id == "\(exported.title)|\(exported.message)")

        let imported = AppConfigurationTransferLogic.notice(operation: .import, succeeded: true)
        #expect(imported.outcome == .success)
        #expect(imported.title == "Configuration imported")
        #expect(imported.id != exported.id)
    }
}
