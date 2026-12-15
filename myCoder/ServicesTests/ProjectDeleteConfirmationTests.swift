import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Confirmation gate for destructive project deletion (plan Раздел 8 п.24/п.54:
/// "требование ввода названия проекта для подтверждения деструктивной операции",
/// GitHub "type repo name to delete" pattern).
@MainActor
@Suite("Project deletion confirmation gate (plan Раздел 8 п.24/п.54)")
struct ProjectDeleteConfirmationTests {

    @Test func exactNameConfirms() {
        #expect(ProjectDeleteConfirmation.isConfirmed(projectName: "my-app", typed: "my-app"))
    }

    @Test func emptyOrMismatchRejects() {
        #expect(!ProjectDeleteConfirmation.isConfirmed(projectName: "my-app", typed: ""))
        #expect(!ProjectDeleteConfirmation.isConfirmed(projectName: "my-app", typed: "my-ap"))
        #expect(!ProjectDeleteConfirmation.isConfirmed(projectName: "my-app", typed: "myapp"))
    }

    @Test func caseSensitiveLikeGitHub() {
        #expect(!ProjectDeleteConfirmation.isConfirmed(projectName: "MyApp", typed: "myapp"))
    }

    @Test func trimmingIsAppliedToTypedInputOnly() {
        // Leading/trailing whitespace from the field must not bypass the gate.
        #expect(ProjectDeleteConfirmation.isConfirmed(projectName: "my-app", typed: " my-app "))
    }

    @Test func deletePathScopeIsDataOnly() {
        // Директива владельца 2026-12-13: служебной папки в проекте нет;
        // удаление чистит только namespace в основной базе.
        let text = ProjectDeleteConfirmation.deletionDescription(projectPath: "/Users/test/Projects/MyApp")
        #expect(text.contains("mycoder.db"))
        #expect(!text.contains("MyApp/.mycoder"), "в тексте не должно быть служебной папки проекта")
    }
}
