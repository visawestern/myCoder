import Foundation
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@Suite("One localized context action per row")
struct MessageContextDestinationTests {
    @Test("A receipt wins over summaries, multiple parts and unloaded prompts")
    func destination() {
        let time = Date(timeIntervalSince1970: 10)
        let receipt = PointRequestSnapshot(requestID: "r", userID: "u", assistantID: "a",
            mode: .pointContext, recordedAt: time, sessionID: "s", projectRoot: "/tmp/test",
            prompt: "A", materials: [], sources: [], omitted: 0)
        var info = MessageSendInfo(sentAt: time)
        info.pointRequest = receipt
        var row = Message(id: "u", role: .user, content: "A")
        #expect(MessageContextDestination(row) == .absent)
        row.contextSummary = "Точечный контекст выключен."
        #expect(MessageContextDestination(row) == .saved)
        #expect(ContextInterfaceCopy.promptTitle(hasPrompt: MessageContextDestination.hasPrompt(row), language: .english) == "Context assembly log")
        row.sendInfo = info
        #expect(MessageContextDestination(row) == .request(receipt))
        row.parts = [.compiledContext("")]
        #expect(MessageContextDestination(row) == .request(receipt))
        #expect(ContextInterfaceCopy.promptTitle(hasPrompt: MessageContextDestination.hasPrompt(row), language: .english) == "Final prompt")
        row.parts.append(.compiledContext("## Запрос\nA"))
        #expect(MessageContextDestination(row) == .request(receipt))
        #expect(MessageContextSheetLogic.content(for: row).text == "## Запрос\nA")
        row.contextSummary = nil
        row.sendInfo = nil
        #expect(MessageContextDestination(row) == .saved)
        let assistant = Message(id: "a", role: .assistant, content: "", sendInfo: info)
        #expect(MessageContextDestination(assistant) == .absent)
    }

    @Test("Known context stage and title copy is localized for every installed language; literal suffix is unchanged")
    func exactStageProjection() {
        let detail = " /tmp/ไทย_Читаю индекс проекта_e\u{0301} "
        for language in AppLanguage.allCases {
            let titles = ContextStageLogLogic.Stage.allCases.map { ContextAssemblyLogLogic.title(for: $0) }
            let generated = ContextStageLogLogic.Stage.allCases.map { ContextStageLogLogic.line(for: $0) }
            let localTitles = titles.map { ContextInterfaceCopy.stageTitle($0, language: language) }
            let localStages = generated.map { ContextInterfaceCopy.stage($0, language: language) }
            for (raw, label) in zip(generated, localStages) {
                let rawLine = raw + " · " + detail
                let projected = ContextInterfaceCopy.stage(rawLine, language: language)
                let expected = label + " · " + detail
                #expect(Data(projected.utf8) == Data(expected.utf8))
            }
            if language == .russian {
                #expect(localTitles == titles && localStages == generated)
            } else {
                #expect((localTitles + localStages).joined().range(of: "[А-ЯЁа-яё]", options: .regularExpression) == nil)
            }
        }
        #expect(ContextInterfaceCopy.summary("Читаю индекс проекта", language: .english) == "Читаю индекс проекта")
        #expect(ContextInterfaceCopy.stage("Чтение файлов", language: .english) == "Чтение файлов")
        #expect(ContextInterfaceCopy.stageTitle("Читаю индекс проекта", language: .english) == "Читаю индекс проекта")
        #expect(ContextInterfaceCopy.stageTitle("Чтение файлов", language: .english) == "Reading files")
        #expect(ContextInterfaceCopy.stage("Читаю индекс проекта", language: .english) == "Reading project index")
        let unknown = "Error: Читаю индекс проекта · ไทย e\u{0301}"
        #expect(Data(ContextInterfaceCopy.stage(unknown, language: .english).utf8) == Data(unknown.utf8))
        let completion = ContextStageLogLogic.doneLine(fileCount: 4, memoryCount: 2, hasGraph: true, hasImpact: true)
        #expect(ContextInterfaceCopy.stage(completion, language: .english)
            == "Context assembled: Files: 4, Memory: 2, Graph: yes, Relationships: yes")
        let invalid = "Контекст собран: файлов: user"
        #expect(ContextInterfaceCopy.stage(invalid, language: .english) == invalid)
        let entry = ContextAssemblyLogLogic.begin(message: "ไทย", projectRoot: detail).entries[0]
        let expected = "Recording request, chat history and project scope: " + detail
        #expect(Data(ContextInterfaceCopy.stage(entry.processing, language: .english).utf8) == Data(expected.utf8))
    }

    @Test("Tabs and archived automatic summaries follow the interface language")
    func labels() {
        let keys = ["Итоговый промпт", "Инструкции", "Задача", "Диалог", "Память", "Навыки",
                    "Связи", "Файлы", "Пробелы", "Контекст", "Запрос"]
        let summary = "Собран точечный контекст: файлов: 2, память: 3, приложенные файлы, состояние задачи"
        let statuses: [SendContextStatus] = [.compiled, .chatContext, .projectlessFirstTurn, .projectless,
                                              .noEvidence, .failed, .disabled]
        let saved = statuses.map { SendContextPreparationLogic.summary(.init(modelText: "", status: $0)) }
        for language in AppLanguage.allCases {
            let tabs = keys.map { ContextInterfaceCopy.tab($0, language: language) }
            let captions = (saved + [summary, "Собран точечный контекст: 43 Б", "Контекст не собран."]).map {
                ContextInterfaceCopy.summary($0, language: language)
            }
            #expect(tabs.allSatisfy { !$0.isEmpty })
            #expect(captions.allSatisfy { !$0.isEmpty })
            if language == .russian {
                #expect(tabs == keys)
                #expect(ContextInterfaceCopy.summary(summary, language: language) == summary)
            } else {
                #expect((tabs + captions).joined().range(of: "[А-ЯЁа-яё]", options: .regularExpression) == nil)
            }
        }
        #expect(ContextInterfaceCopy.summary(summary, language: .english).contains("Files 2 · Memory 3"))
        #expect(ContextInterfaceCopy.summary("Unrecognized diagnostic", language: .english) == "Unrecognized diagnostic")
        let raw = "## Запрос\nСырой текст пользователя"
        #expect(TurnPresentation.inspectionTabs(raw).first?.body == raw)
    }
}
