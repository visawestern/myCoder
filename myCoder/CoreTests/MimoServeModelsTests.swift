import Testing
import Foundation
@testable import MyCoderCore

@MainActor
@Suite("Mimo Serve API Models")
struct MimoServeModelsTests {

    // MARK: - Health Response

    @Test("Decode health response from JSON")
    func decodeHealthResponse() throws {
        let json = #"{"healthy":true,"version":"0.1.0"}"#
        let data = json.data(using: .utf8)!
        let response = try JSONDecoder().decode(MimoHealthResponse.self, from: data)

        #expect(response.healthy == true)
        #expect(response.version == "0.1.0")
    }

    @Test("Decode unhealthy health response")
    func decodeUnhealthyResponse() throws {
        let json = #"{"healthy":false,"version":"0.0.1"}"#
        let data = json.data(using: .utf8)!
        let response = try JSONDecoder().decode(MimoHealthResponse.self, from: data)

        #expect(response.healthy == false)
    }

    // MARK: - Project Response

    @Test("Decode project response from JSON")
    func decodeProjectResponse() throws {
        let json = """
        {
            "id": "global",
            "worktree": "/Users/apple/projects/mimo-macos",
            "time": {"created": 1781178496145, "updated": 1781851620535},
            "sandboxes": []
        }
        """
        let data = json.data(using: .utf8)!
        let response = try JSONDecoder().decode(MimoProjectResponse.self, from: data)

        #expect(response.id == "global")
        #expect(response.worktree == "/Users/apple/projects/mimo-macos")
        #expect(response.sandboxes.isEmpty)
    }

    // MARK: - Session Response

    @Test("Decode session response from JSON")
    func decodeSessionResponse() throws {
        let json = """
        {
            "id": "ses_1234567890",
            "slug": "gentle-planet",
            "projectID": "global",
            "directory": "/Users/apple/projects/test",
            "title": "Test Session",
            "version": "0.1.0",
            "summary": {"additions": 10, "deletions": 5, "files": 3},
            "time": {"created": 1781851397123, "updated": 1781851643613},
            "project": {"id": "global", "worktree": "/"}
        }
        """
        let data = json.data(using: .utf8)!
        let response = try JSONDecoder().decode(MimoSessionResponse.self, from: data)

        #expect(response.id == "ses_1234567890")
        #expect(response.slug == "gentle-planet")
        #expect(response.title == "Test Session")
        #expect(response.summary?.additions == 10)
        #expect(response.summary?.deletions == 5)
        #expect(response.summary?.files == 3)
    }

    @Test("Decode sessions array from JSON")
    func decodeSessionsArray() throws {
        let json = """
        [
            {
                "id": "ses_001",
                "slug": "session-one",
                "projectID": "global",
                "directory": "/test",
                "title": "Session 1",
                "version": "0.1.0",
                "summary": {"additions": 0, "deletions": 0, "files": 0},
                "time": {"created": 1000, "updated": 2000},
                "project": {"id": "global", "worktree": "/"}
            },
            {
                "id": "ses_002",
                "slug": "session-two",
                "projectID": "global",
                "directory": "/test",
                "title": "Session 2",
                "version": "0.1.0",
                "summary": {"additions": 5, "deletions": 2, "files": 1},
                "time": {"created": 3000, "updated": 4000},
                "project": {"id": "global", "worktree": "/"}
            }
        ]
        """
        let data = json.data(using: .utf8)!
        let sessions = try JSONDecoder().decode([MimoSessionResponse].self, from: data)

        #expect(sessions.count == 2)
        #expect(sessions[0].id == "ses_001")
        #expect(sessions[1].id == "ses_002")
    }

    // MARK: - Session Status Response

    @Test("Decode session status response")
    func decodeSessionStatusResponse() throws {
        let json = """
        {
            "id": "ses_1234567890",
            "status": "running",
            "title": "Building feature",
            "time": {"created": 1000, "updated": 2000}
        }
        """
        let data = json.data(using: .utf8)!
        let response = try JSONDecoder().decode(MimoSessionStatusResponse.self, from: data)

        #expect(response.id == "ses_1234567890")
        #expect(response.status == "running")
    }

    // MARK: - Provider Response

    @Test("Decode provider response")
    func decodeProviderResponse() throws {
        let json = """
        {
            "id": "openai",
            "name": "OpenAI",
            "models": {
                "gpt-4o": {"id": "gpt-4o", "name": "GPT-4o", "status": "active"},
                "gpt-4o-mini": {"id": "gpt-4o-mini", "name": "GPT-4o Mini", "status": "active"}
            }
        }
        """
        let data = json.data(using: .utf8)!
        let response = try JSONDecoder().decode(MimoProviderResponse.self, from: data)

        #expect(response.id == "openai")
        #expect(response.name == "OpenAI")
        #expect(response.models.count == 2)
    }

    @Test("Decode provider model with variants capabilities and limits")
    func decodeFullProviderModel() throws {
        let json = """
        {
            "id": "mycoder-auto-free",
            "name": "Internal Model",
            "providerID": "mimo",
            "status": "active",
            "capabilities": {"reasoning": true, "toolcall": true},
            "variants": {
                "low": {"reasoningEffort": "low"},
                "high": {"reasoningEffort": "high"}
            },
            "limit": {"context": 128000, "output": 8192},
            "cost": {"input": 0, "output": 0}
        }
        """
        let data = json.data(using: .utf8)!
        let model = try JSONDecoder().decode(MimoProviderModel.self, from: data)

        #expect(model.capabilities?.reasoning == true)
        #expect(model.variants?["high"]?.reasoningEffort == "high")
        #expect(model.limit?.context == 128000)
        #expect(model.cost?.output == 0)
    }

    // MARK: - Добор DTO (2026-11-21)

    @Test("Decode file content/status responses")
    func decodeFileResponses() throws {
        let content = try JSONDecoder().decode(MimoFileContentResponse.self, from: Data("""
        {"path":"/tmp/a.swift","content":"print(1)","size":42}
        """.utf8))
        #expect(content.path == "/tmp/a.swift")
        #expect(content.size == 42)

        // Без size → nil (старые ответы).
        let noSize = try JSONDecoder().decode(MimoFileContentResponse.self, from: Data("""
        {"path":"/tmp/b","content":""}
        """.utf8))
        #expect(noSize.size == nil)

        let status = try JSONDecoder().decode(MimoFileStatusResponse.self, from: Data("""
        {"path":"/tmp/a.swift","status":"modified","additions":3,"deletions":1}
        """.utf8))
        #expect(status.additions == 3)
        #expect(status.deletions == 1)
        let noCounts = try JSONDecoder().decode(MimoFileStatusResponse.self, from: Data("""
        {"path":"/tmp/a.swift","status":"added"}
        """.utf8))
        #expect(noCounts.additions == nil)
    }

    @Test("Decode VCS diff: keyed-форма, bare-массив, file-алиас и дефолты")
    func decodeVcsDiff() throws {
        let keyed = try JSONDecoder().decode(MimoVcsDiffResponse.self, from: Data("""
        {"files":[{"path":"a.swift","status":"modified","additions":2,"deletions":1}]}
        """.utf8))
        #expect(keyed.files.count == 1)
        #expect(keyed.files[0].additions == 2)

        // Bare-массив вместо keyed-объекта.
        let bare = try JSONDecoder().decode(MimoVcsDiffResponse.self, from: Data("""
        [{"path":"b.md","status":"added"}]
        """.utf8))
        #expect(bare.files.map(\.path) == ["b.md"])
        #expect(bare.files[0].status == "added")
        #expect(bare.files[0].additions == 0, "дефолты: additions/deletions = 0")

        // Путь через алиас `file`.
        let aliased = try JSONDecoder().decode(MimoVcsFileDiff.self, from: Data("""
        {"file":"c.txt","additions":1}
        """.utf8))
        #expect(aliased.path == "c.txt")
        #expect(aliased.status == "modified", "дефолт статуса")

        // Round-trip: encode → decode (дефолтный encode).
        let data = try JSONEncoder().encode(aliased)
        let back = try JSONDecoder().decode(MimoVcsFileDiff.self, from: data)
        #expect(back == aliased)
    }

    @Test("Decode session create response")
    func decodeSessionCreate() throws {
        let response = try JSONDecoder().decode(MimoSessionCreateResponse.self, from: Data("""
        {"id":"s1","slug":"s-1","projectID":"p1","directory":"/tmp/p","title":"Chat"}
        """.utf8))
        #expect(response.id == "s1")
        #expect(response.title == "Chat")
    }

    @Test("Decode message response: части всех видов + textContent")
    func decodeMessageParts() throws {
        let response = try JSONDecoder().decode(MimoMessageResponse.self, from: Data("""
        {
          "info":{"id":"m1","role":"assistant","agent":"coder","modelID":"mm",
                  "providerID":"pp","variant":"high",
                  "model":{"modelID":"mm","providerID":"pp","variant":"high"}},
          "parts":[
            {"type":"text","text":"первый"},
            {"type":"reasoning","text":"думаю"},
            {"type":"step-start"},
            {"type":"step-finish"},
            {"type":"text","text":"второй"},
            {"type":"tool-invocation","toolName":"write_file","input":"{}",
             "result":"ok","callID":"c1"},
            {"type":"image","mediaType":"image/png","data":"QQ=="},
            {"type":"file","mime":"image/png","url":"data:image/png;base64,QQ=="},
            {"type":"file","mime":"application/pdf","url":"data:application/pdf;base64,QQ=="},
            {"type":"unknown-thing"}
          ]
        }
        """.utf8))
        let info = try #require(response.info)
        #expect(info.role == "assistant")
        #expect(info.model?.variant == "high")

        let parts = try #require(response.parts)
        #expect(parts.count == 10)
        #expect(parts[0] == .text("первый"))
        #expect(parts[1] == .reasoning("думаю"))
        #expect(parts[2] == .stepStart)
        #expect(parts[3] == .stepFinish)
        if case .toolInvocation(let tool, let input, let result, let callID) = parts[5] {
            #expect(tool == "write_file")
            #expect(input == "{}")
            #expect(result == "ok")
            #expect(callID == "c1")
        } else {
            Issue.record("expected toolInvocation")
        }
        if case .image(let mime, let data) = parts[6] {
            #expect(mime == "image/png")
            #expect(data == "QQ==")
        } else {
            Issue.record("expected image")
        }
        #expect(parts[7] == .image(mediaType: "image/png", data: "QQ=="),
                "file + image mime + data-URL декодируется в image")
        #expect(parts[8] == .other, "file + не-image mime → other")
        #expect(parts[9] == .other, "неизвестный тип → other")

        // textContent — текстовые части, соединённые \n.
        #expect(response.textContent == "первый\nвторой")
    }

    @Test("Decode message response: tool-invocation с фолбэк-ключами")
    func decodeToolInvocationFallbacks() throws {
        let response = try JSONDecoder().decode(MimoMessageResponse.self, from: Data("""
        {"parts":[{"type":"tool-call","name":"edit_file","arguments":"{}","id":"call-9"}]}
        """.utf8))
        let parts = try #require(response.parts)
        if case .toolInvocation(let tool, let input, let result, let callID) = parts[0] {
            #expect(tool == "edit_file", "name-фолбэк")
            #expect(input == "{}", "arguments-фолбэк")
            #expect(result == nil)
            #expect(callID == "call-9", "id-фолбэк")
        } else {
            Issue.record("expected toolInvocation")
        }
        #expect(response.info == nil)
    }

    @Test("SyncStartRequest/Response: encode + три формы декодинга")
    func syncStart() throws {
        let request = SyncStartRequest(prompt: "go", files: ["a.swift"])
        let data = try JSONEncoder().encode(request)
        let requestBack = try JSONDecoder().decode(SyncStartRequest.self, from: data)
        #expect(requestBack.prompt == "go")
        #expect(requestBack.files == ["a.swift"])

        // session-форма.
        let withSession = try JSONDecoder().decode(SyncStartResponse.self, from: Data("""
        {"session":{"id":"s1","slug":"s-1","projectID":"p1","directory":"/tmp/p",
                    "title":"T","version":"1","time":{"created":1,"updated":2}}}
        """.utf8))
        #expect(withSession.success)
        #expect(withSession.session?.id == "s1")

        // id-форма (без session).
        let idOnly = try JSONDecoder().decode(SyncStartResponse.self, from: Data("""
        {"id":"s2","title":"T2"}
        """.utf8))
        #expect(idOnly.session?.id == "s2")
        #expect(idOnly.session?.slug == "", "дефолты при id-форме")

        // Пустой ответ.
        let empty = try JSONDecoder().decode(SyncStartResponse.self, from: Data("{}".utf8))
        #expect(empty.session == nil)
        #expect(empty.success)
    }

    @Test("Decode message part: tool с state-объектом (OpenCode-форма)")
    func decodeToolStateBranch() throws {
        let response = try JSONDecoder().decode(MimoMessageResponse.self, from: Data("""
        {"parts":[{"type":"tool","tool":"ask_user","callID":"c3",
                  "state":{"status":"completed",
                           "input":{"questions":[{"question":"Q?"}]},
                           "output":{"type":"text","value":"готово"}}}]}
        """.utf8))
        let parts = try #require(response.parts)
        if case .toolInvocation(let tool, let input, let result, let callID) = parts[0] {
            #expect(tool == "ask_user", "toolName из ключа tool")
            #expect(input?.contains("\"questions\"") == true, "input-объект → JSON: \(input ?? "nil")")
            #expect(result?.contains("готово") == true, "output-объект → JSON: \(result ?? "nil")")
            #expect(callID == "c3")
        } else {
            Issue.record("expected toolInvocation")
        }

        // pending-status → result = nil.
        let pending = try JSONDecoder().decode(MimoMessageResponse.self, from: Data("""
        {"parts":[{"type":"tool","tool":"t","state":{"status":"pending","input":{}}}]}
        """.utf8))
        let pendingParts = try #require(pending.parts)
        if case .toolInvocation(let tool, let input, let result, let callID) = pendingParts[0] {
            #expect(tool == "t")
            #expect(input == "{}" || input == nil)
            #expect(result == nil, "pending — результат ещё не готов")
            #expect(callID == nil)
        } else {
            Issue.record("expected toolInvocation")
        }
    }

    @Test("Decode message part: file + data (не data-URL) с image-mime")
    func decodeFileDataImage() throws {
        let response = try JSONDecoder().decode(MimoMessageResponse.self, from: Data("""
        {"parts":[{"type":"file","mime":"image/jpeg","data":"QUJD"}]}
        """.utf8))
        let parts = try #require(response.parts)
        #expect(parts[0] == .image(mediaType: "image/jpeg", data: "QUJD"))
    }

    @Test("Явные инициализаторы DTO (memberwise)")
    func explicitInits() {
        let model = MimoProviderModel(
            id: "m1", name: "Model", status: "active", providerID: "p1",
            capabilities: MimoModelCapabilities(reasoning: true, toolcall: false),
            variants: ["high": MimoModelVariant(reasoningEffort: "high")],
            limit: MimoModelLimit(context: 100, output: 10),
            cost: MimoModelCost(input: 0.1, output: 0.2)
        )
        #expect(model.capabilities?.reasoning == true)
        #expect(model.limit?.output == 10)

        let files = [MimoVcsFileDiff(path: "a.swift", status: "modified",
                                     additions: 1, deletions: 2)]
        let diff = MimoVcsDiffResponse(files: files)
        #expect(diff.files.first?.additions == 1)
        // Encode через явный encode(to:) — round-trip.
        if let data = try? JSONEncoder().encode(diff) {
            let back = try? JSONDecoder().decode(MimoVcsDiffResponse.self, from: data)
            #expect(back?.files == files)
        }
    }

    @Test("Decode config response с permission (Equatable)")
    func decodeConfig() throws {
        let config = try JSONDecoder().decode(MimoConfigResponse.self, from: Data("""
        {"providers":[{"id":"p1","name":"P","models":{}}],"model":"m1","theme":"dark",
         "permission":{"edit":"allow","bash":"ask","webfetch":"allow"}}
        """.utf8))
        #expect(config.model == "m1")
        #expect(config.theme == "dark")
        let permission = try #require(config.permission)
        #expect(permission.edit == "allow")
        #expect(permission.bash == "ask")

        // Пустой ответ: все поля optional.
        let minimal = try JSONDecoder().decode(MimoConfigResponse.self, from: Data("{}".utf8))
        #expect(minimal.providers == nil)
        #expect(minimal.permission == nil)
    }

    // MARK: - Edge ветви декодирования message part

    @Test("tool без state: input берётся из строкового ключа")
    func decodeToolWithoutState() throws {
        let response = try JSONDecoder().decode(MimoMessageResponse.self, from: Data("""
        {"parts":[{"type":"tool","tool":"read_file","input":"raw-input","id":"c9"}]}
        """.utf8))
        let parts = try #require(response.parts)
        if case .toolInvocation(let tool, let input, let result, let callID) = parts[0] {
            #expect(tool == "read_file")
            #expect(input == "raw-input")
            #expect(result == nil)
            #expect(callID == "c9")
        } else {
            Issue.record("expected toolInvocation")
        }

        // Без input и state — input == nil, имя по умолчанию.
        let bare = try JSONDecoder().decode(MimoMessageResponse.self, from: Data("""
        {"parts":[{"type":"tool"}]}
        """.utf8))
        let bareParts = try #require(bare.parts)
        if case .toolInvocation(let tool, let input, let result, let callID) = bareParts[0] {
            #expect(tool == "tool")
            #expect(input == nil)
            #expect(result == nil)
            #expect(callID == nil)
        } else {
            Issue.record("expected toolInvocation")
        }
    }

    @Test("tool state с input=null → inputJSON возвращает nil → fallback '{}'")
    func decodeToolStateNullInput() throws {
        let response = try JSONDecoder().decode(MimoMessageResponse.self, from: Data("""
        {"parts":[{"type":"tool","tool":"t","state":{"status":"completed","input":null,
         "output":{"type":"text","value":"ok"}}}]}
        """.utf8))
        let parts = try #require(response.parts)
        if case .toolInvocation(_, let input, let result, _) = parts[0] {
            #expect(input == "{}", "null input → fallback")
            #expect(result?.contains("ok") == true)
        } else {
            Issue.record("expected toolInvocation")
        }
    }

    @Test("tool state с bool/number/null значениями — JSONValue ветви")
    func decodeToolStateMixedJSONValues() throws {
        // status=true (bool), input=42 (number), output=null — все типы JSONValue.
        let response = try JSONDecoder().decode(MimoMessageResponse.self, from: Data("""
        {"parts":[{"type":"tool","tool":"t","state":{"status":true,"input":42,"output":null,
         "extra":{"flag":false,"list":[1,"two",null]}}}]}
        """.utf8))
        let parts = try #require(response.parts)
        // Декодирование не должно падать на смешанных типах.
        #expect(parts.count == 1)
        if case .toolInvocation(let tool, let input, _, _) = parts[0] {
            #expect(tool == "t")
            #expect(input == "{}", "number не корневой JSONObject → fallback '{}'")
        } else {
            Issue.record("expected toolInvocation")
        }
    }
}
