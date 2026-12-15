import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Чистые мутации LSP-конфига: ветви ошибок и upsert (пустой файл, args,
/// languages, замена). Без диска/сети — на `Data`.
@Suite("LSP config mutation — чистые ветви")
struct LSPConfigMutationEdgeTests {

    private let source = Data(#"{"lspServers":{"swift":{"command":"sourcekit"}}}"#.utf8)

    @Test("LSPConfigMutationError: все описания")
    func errorDescriptions() {
        #expect(LSPConfigMutationError.invalidJSON.errorDescription?.contains("valid JSON") == true)
        #expect(LSPConfigMutationError.missingServersObject.errorDescription?.contains("lspServers") == true)
        #expect(LSPConfigMutationError.targetMissing("x").errorDescription?.contains("x") == true)
        #expect(LSPConfigMutationError.encodingFailed.errorDescription?.contains("encoded") == true)
    }

    @Test("decodeRoot: битый JSON — invalidJSON")
    func decodeRootInvalid() {
        #expect(throws: LSPConfigMutationError.invalidJSON) {
            try LSPConfigMutationLogic.decodeRoot(Data("not json".utf8))
        }
    }

    @Test("decodeServers: нет lspServers — missingServersObject")
    func decodeServersMissing() {
        let root = (try? JSONSerialization.jsonObject(with: Data(#"{"other":{}}"#.utf8)) as? [String: Any])!
        #expect(throws: LSPConfigMutationError.missingServersObject) {
            try LSPConfigMutationLogic.decodeServers(root)
        }
    }

    @Test("setDisabled: false снимает флаг disabled")
    func setDisabledFalseRemovesFlag() throws {
        let withFlag = Data(#"{"lspServers":{"x":{"command":"c","disabled":true}}}"#.utf8)
        let out = try LSPConfigMutationLogic.setDisabled(data: withFlag, id: "x", disabled: false)
        let root = try #require(JSONSerialization.jsonObject(with: out) as? [String: Any])
        let servers = try #require(root["lspServers"] as? [String: Any])
        let entry = try #require(servers["x"] as? [String: Any])
        #expect(entry["disabled"] == nil)
        #expect(entry["command"] as? String == "c")
    }

    @Test("setDisabled/remove: отсутствующий id — targetMissing")
    func targetMissingBranches() {
        #expect(throws: LSPConfigMutationError.targetMissing("ghost")) {
            try LSPConfigMutationLogic.setDisabled(data: source, id: "ghost", disabled: true)
        }
        #expect(throws: LSPConfigMutationError.targetMissing("ghost")) {
            try LSPConfigMutationLogic.remove(data: source, id: "ghost")
        }
    }

    @Test("upsert: пустые данные создают конфиг с нуля")
    func upsertEmptyData() throws {
        let out = try LSPConfigMutationLogic.upsertServer(
            data: Data(), id: "new", command: "cmd", args: [], languages: [])
        let root = try #require(JSONSerialization.jsonObject(with: out) as? [String: Any])
        let servers = try #require(root["lspServers"] as? [String: Any])
        let entry = try #require(servers["new"] as? [String: Any])
        #expect(entry["command"] as? String == "cmd")
        #expect(entry["args"] == nil)
        #expect(entry["languages"] == nil)
    }

    @Test("upsert: args и languages попадают в запись, существующий id заменяется")
    func upsertWithArgsAndReplace() throws {
        let out = try LSPConfigMutationLogic.upsertServer(
            data: source, id: "swift", command: "newcmd",
            args: ["--stdio"], languages: ["swift"])
        let root = try #require(JSONSerialization.jsonObject(with: out) as? [String: Any])
        let servers = try #require(root["lspServers"] as? [String: Any])
        #expect(servers.count == 1)
        let entry = try #require(servers["swift"] as? [String: Any])
        #expect(entry["command"] as? String == "newcmd")
        #expect(entry["args"] as? [String] == ["--stdio"])
        #expect(entry["languages"] as? [String] == ["swift"])
    }

    @Test("remove: успешное удаление сохраняет соседей")
    func removeSuccess() throws {
        let src = Data(#"{"lspServers":{"a":{"command":"a"},"b":{"command":"b"}}}"#.utf8)
        let out = try LSPConfigMutationLogic.remove(data: src, id: "a")
        let root = try #require(JSONSerialization.jsonObject(with: out) as? [String: Any])
        let servers = try #require(root["lspServers"] as? [String: Any])
        #expect(servers["a"] == nil)
        #expect(servers["b"] != nil)
    }
}
