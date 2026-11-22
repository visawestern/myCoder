import Testing
import Foundation
@testable import myCoder

/// Чистые типы из GUI-файла MyCoderApp.swift, покрываемые без запуска Scene.
@Suite("MyCoderApp — чистые типы")
struct MyCoderAppPureTypesTests {
    @Test("ProjectCreationMode: два варианта с rawValue")
    func projectCreationModes() {
        #expect(ProjectCreationMode.allCases.count == 2)
        #expect(ProjectCreationMode.empty.rawValue == "empty")
        #expect(ProjectCreationMode.wizard.rawValue == "wizard")
        #expect(ProjectCreationMode(rawValue: "empty") == .empty)
        #expect(ProjectCreationMode(rawValue: "bogus") == nil)
    }

    @Test("PendingSpecNodePrompt: Equatable")
    func pendingPrompt() {
        let a = PendingSpecNodePrompt(id: "1", sessionID: "s", text: "t")
        let b = PendingSpecNodePrompt(id: "1", sessionID: "s", text: "t")
        let c = PendingSpecNodePrompt(id: "2", sessionID: "s", text: "t")
        #expect(a == b)
        #expect(a != c)
    }
}
