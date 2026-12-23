import Testing
@testable import MyCoderCore

@Suite("Git change report evidence")
struct GitEvidencePresentationTests {
    @Test("A reported path does not need a nonzero line count")
    func reportedRows() {
        let row = MimoVcsFileDiff(path: "demo/sample.swift", status: "added", additions: 0, deletions: 0)
        let report = RightPanelGitPresentation(
            branch: "main", branches: ["main"], additions: 0, deletions: 0, files: [row])
        #expect(report.evidenceScope == .fileRows)
        #expect(report.evidenceScope.notice == nil)
        #expect(report.hasChanges)
    }

    @Test("Summary counts are not evidence of particular files")
    func summaryOnly() {
        let report = RightPanelGitPresentation(
            branch: "main", branches: ["main"], additions: 21, deletions: 3, files: [])
        #expect(report.evidenceScope == .totalsOnly)
        #expect(report.evidenceScope.notice == "Summary totals only; no file rows")
        #expect(report.files.isEmpty)
    }

    @Test("An empty report is not proof that the working tree is clean")
    func noRows() {
        let report = RightPanelGitPresentation(
            branch: "main", branches: [], additions: 0, deletions: 0, files: [])
        #expect(report.evidenceScope == .noRows)
        #expect(report.evidenceScope.notice == "No file rows reported")
    }

    @Test("Report and availability limits have translations in every language")
    func translatedEvidenceLabels() {
        let labels = [
            "Reported Git diff",
            "Summary totals only; no file rows",
            "No file rows reported",
            RightPanelGitPresentation.provenanceNotice,
            "Reported files",
            "File availability does not verify edits, a commit or publication.",
            "File unavailable"
        ]
        for label in labels {
            for language in AppLanguage.allCases {
                let translated = AppLocalization.string(forEnglish: label, language: language)
                #expect(!translated.isEmpty)
                if language == .english { #expect(translated == label) }
                else { #expect(translated != label) }
            }
        }
        #expect(AppLocalization.string(
            forEnglish: RightPanelGitPresentation.provenanceNotice, language: .russian)
            == "Источник и время здесь не записаны. Авторство, коммит и публикация не подтверждены.")
    }
}
