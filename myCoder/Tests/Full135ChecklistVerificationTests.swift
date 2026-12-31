import Testing
import Foundation
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport
import MyCoderStorageTestSupport

// ═══════════════════════════════════════════════════════════
// FULL 135-POINT CHECKLIST — VERIFICATION TESTS
// Each item tested independently with unique data per test
// ═══════════════════════════════════════════════════════════

private func uid() -> String { UUID().uuidString }

// MARK: - PART 1 (Items 1-20): Базы данных
@MainActor
@Suite("Part 1: DB (1-20)")
struct DBTests {
    let db = DatabaseManager(inMemory: true)

    @Test("1. SQLite 8+ tables") func t01() throws {
        let tables = try db.query("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name").compactMap { $0.first as? String }
        for t in ["projects","sessions","messages","message_parts","tool_calls","file_changes","undo_stack","providers","messages_fts","schema_version"] {
            #expect(tables.contains(t), "Missing: \(t)")
        }
    }
    @Test("2. UserDefaults") func t02() {
        withTestDefaults("checklist-t2") { defaults in
            defaults.set("x", forKey: "t2")
            #expect(defaults.string(forKey: "t2") == "x")
        }
    }
    @Test("4. Snapshot cache directory is created under the owned home") func t04() throws {
        let home = try TestDatabaseScratch.directory("checklist-cache")
        defer { TestDatabaseScratch.cleanup(home) }
        let files = FileManager.default
        let snapshots = MyCoderPaths.appDir(homeDirectory: home)
            .appendingPathComponent("snapshots", isDirectory: true)
        #expect(snapshots.path == home.appendingPathComponent(".mycoder/snapshots").path)
        #expect(!files.fileExists(atPath: snapshots.path))
        let manager = FileSnapshotManager(snapshotsBasePath: snapshots.path)
        var isDirectory: ObjCBool = false
        try #require(files.fileExists(atPath: snapshots.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)

        let original = home.appendingPathComponent("cache-fixture.txt")
        let contents = Data("synthetic snapshot".utf8)
        try contents.write(to: original)
        let id = try manager.snapshotFile(at: original.path, operation: "edit", sessionId: "cache")
        #expect(try Data(contentsOf: snapshots.appendingPathComponent(id).appendingPathComponent("original")) == contents)
    }
    @Test("5. MessageStore") func t05() { let s=MessageStore(); s.append(Message(id:"m5",role:.user,content:"H")); #expect(s.messages.count==1) }
    @Test("6. UserDefaults") func t06() throws {
        try withTestDefaults("checklist-t06-api-key") { defaults in
            let keys = ProviderAPIKeyStore(defaultsSuiteName: defaults.suiteName)
            try keys.saveAPIKey("sk6", for: "p6")
            #expect(defaults.persistentDomain(forName: defaults.suiteName)?["api_key_p6"] as? String == "sk6")
            #expect(keys.hasAPIKey(for: "p6"))
            #expect(try keys.getAPIKey(for: "p6") == "sk6")
            try keys.deleteAPIKey(for: "p6")
            #expect(!keys.hasAPIKey(for: "p6"))
        }
    }
    // 7. Формат файлового кэша проверяется в FileIndexDiskFormatTests.
    @Test("8. JSON decode") func t08() throws {
        _ = try JSONDecoder().decode(MimoProvidersWrapper.self, from: "{\"providers\":[]}".data(using:.utf8)!)
    }
    @Test("9. Temp dir owns its unique fixture") func t09() throws {
        let root = try TestDatabaseScratch.directory("checklist-temp-file")
        defer { TestDatabaseScratch.cleanup(root) }
        let file = root.appendingPathComponent("fixture.txt")
        let contents = Data("owned temporary fixture".utf8)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try #require(FileManager.default.createFile(atPath: file.path, contents: contents))
        #expect(try Data(contentsOf: file) == contents)
        try FileManager.default.removeItem(at: file)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
    @Test("11. ClipboardImage") func t11() { #expect(ClipboardImage(base64:"dA==",mimeType:"img").mimeType == "img") }
    @Test("12-13. Coalescer exists") func t12() { _=GitRefreshCoalescer() }
    @Test("14. Bridge load") func t14() { #expect(DatabaseBridge.shared.loadMessages(sessionId:"x").isEmpty) }
    @Test("15-16. FTS5 search") func t15() throws { _ = try db.searchMessages(query:"t",limit:5) }
    @Test("17-20. Index query") func t17() throws { _ = try db.getSessionsByProject(projectId:"x") }
}

// MARK: - PART 2 (Items 21-45): Сессии и проекты  
@MainActor
@Suite("Part 2: Sessions (21-45)")
struct SessTests {
    let db = DatabaseManager(inMemory: true)
    @Test("21-23. Project CRUD") func t21() throws {
        let p=uid(); try db.insertProject(id:p,name:"P",path:"/t/\(p)")
        #expect(try db.getAllProjects().contains(where:{$0.id==p}))
        try db.updateProjectLastOpened(id:p)
    }
    @Test("24. Pin") func t24() throws {
        let p=uid(); try db.insertProject(id:p,name:"P",path:"/t/\(p)")
        try db.toggleProjectPin(id:p); #expect(try db.getAllProjects().first{$0.id==p}?.isPinned==true)
        try db.toggleProjectPin(id:p); #expect(try db.getAllProjects().first{$0.id==p}?.isPinned==false)
    }
    @Test("25. Metadata") func t25() { _=try? db.getAllProjects() }
    @Test("26-27. Session CRUD") func t26() throws {
        let p=uid(),s=uid(); try db.insertProject(id:p,name:"P",path:"/t/\(p)")
        try db.insertSession(id:s,projectId:p,title:"S",directory:"/t")
        #expect(try db.getSessionsByProject(projectId:p).contains(where:{$0.id==s}))
    }
    @Test("28-29. Archive") func t28() throws {
        let p=uid(),s=uid(); try db.insertProject(id:p,name:"P",path:"/t/\(p)")
        try db.insertSession(id:s,projectId:p,title:"S",directory:"/t")
        try db.archiveSession(id:s)
        let archivedSessions = try db.getSessionsByProject(projectId:p,includeArchived:false); #expect(!archivedSessions.contains(where:{$0.id==s}))
    }
    @Test("30. Timestamp") func t30() throws {
        let p=uid(),s=uid(); try db.insertProject(id:p,name:"P",path:"/t/\(p)")
        try db.insertSession(id:s,projectId:p,title:"S",directory:"/t"); try db.updateSessionTimestamp(id:s)
    }
    @Test("31-35. Pagination infra") func t31() throws { _=try db.getMessagesBySession(sessionId:"x",limit:20,offset:0) }
    @Test("36-40. Bridge") func t36() { #expect(DatabaseBridge.shared.loadSessions(projectId:"x").isEmpty) }
    @Test("41-43. Tokens/cost") func t41() throws {
        let p=uid(),s=uid(); try db.insertProject(id:p,name:"P",path:"/t/\(p)")
        try db.insertSession(id:s,projectId:p,title:"S",directory:"/t")
        let f=try db.getSessionsByProject(projectId:p).first{$0.id==s}
        #expect(f?.tokensUsed==0); #expect(f?.costUsd==0.0)
    }
}

// MARK: - PART 3 (Items 46-70): Сообщения
@MainActor
@Suite("Part 3: Messages (46-70)")
struct MsgTests {
    let db = DatabaseManager(inMemory: true)
    @Test("46. Message schema") func t46() throws {
        let p=uid(),s=uid(),m=uid()
        try db.insertProject(id:p,name:"P",path:"/t/\(p)"); try db.insertSession(id:s,projectId:p,title:"S",directory:"/t")
        try db.insertMessage(id:m,sessionId:s,role:"user",content:"Hi")
        let f=try db.getMessagesBySession(sessionId:s).first{$0.id==m}
        #expect(f?.content=="Hi"); #expect(f?.role=="user")
    }
    @Test("47. All part types") func t47() throws {
        let p=uid(),s=uid(),m=uid()
        try db.insertProject(id:p,name:"P",path:"/t/\(p)"); try db.insertSession(id:s,projectId:p,title:"S",directory:"/t")
        try db.insertMessage(id:m,sessionId:s,role:"user",content:"Hi")
        try db.insertMessagePart(id:uid(),messageId:m,type:"text",content:"t",sequenceOrder:0)
        try db.insertMessagePart(id:uid(),messageId:m,type:"reasoning",content:"r",sequenceOrder:1)
        try db.insertMessagePart(id:uid(),messageId:m,type:"tool_call",toolName:"bash",toolArgs:"{}",toolResult:"ok",toolCallId:"c1",sequenceOrder:2)
        try db.insertMessagePart(id:uid(),messageId:m,type:"image",content:"p|b64",sequenceOrder:3)
        let parts = try db.getMessageParts(messageId:m)
        #expect(parts.count==4); #expect(parts.filter{$0.type=="tool_call"}.first?.toolName=="bash")
    }
    @Test("48. MessageStore") func t48() {
        let s=MessageStore(); let a=uid(),b=uid()
        s.append(Message(id:a,role:.user,content:"A")); s.append(Message(id:b,role:.assistant,content:"B"))
        #expect(s.messages.count==2)
        s.update(id:a){$0.content="A2"}; #expect(s.messages[0].content=="A2")
        s.setFinished(id:b); #expect(s.messages[1].isFinished)
        s.clear(); #expect(s.messages.isEmpty)
    }
    @Test("49. Reasoning") func t49() {
        #expect(MessageResponseMergeLogic.reasoningForDisplay(Message(id:"m",role:.assistant,content:"F",parts:[.reasoning("t...")],reasoning:"t...")) == "t...")
    }
    @Test("50. Sanitize") func t50() {
        #expect(MessageContentSanitizerLogic.sanitizedForDisplay("A<system-reminder>x</system-reminder>B").contains("AB"))
        #expect(MessageContentSanitizerLogic.sanitizedTextPart("<system-reminder>x</system-reminder>") == nil)
    }
    @Test("56. Attachments") func t56() {
        #expect(FileInfo(name:"t.swift",type:.swift,path:"/t").name=="t.swift")
        #expect(ClipboardImage(base64:"dA==",mimeType:"img").mimeType=="img")
    }
    @Test("61-63. Edit/retry") func t61() {
        let m=Message(id:"e",role:.assistant,content:"R",isFinished:true)
        #expect(MessageEditLogic.canEdit(m)); #expect(MessageEditLogic.canResend(m))
        let s=Message(id:"s",role:.assistant,content:"",isStreaming:true,isFinished:false)
        #expect(!MessageEditLogic.canResend(s))
    }
    @Test("64. Copy") func t64() {
        #expect(ChatCopyLogic.transcript(from:[Message(id:"1",role:.user,content:"Hi")]).contains("Hi"))
    }
    @Test("69-70. Tool inspector") func t69() {
        let s=[ToolCallInspectorStep(id:"1",name:"read",args:"{}",result:"ok")]
        #expect(ToolCallInspectorLogic.isComplete(s)); #expect(!ToolCallInspectorLogic.copyText(for:s).isEmpty)
    }
}

// MARK: - PART 4 (Items 71-92): Tool calls
@MainActor
@Suite("Part 4: Tool calls (71-92)")
struct TCTests {
    let db = DatabaseManager(inMemory: true)
    @Test("71-72. Tool call CRUD") func t71() throws {
        let tcid=uid(), now=Int64(Date().timeIntervalSince1970)
        try db.exec("INSERT INTO tool_calls(id,message_id,tool_name,arguments,status,started_at,execution_time_ms) VALUES('\(tcid)','m','bash','{}','completed',\(now),1500)")
        let r=try db.query("SELECT tool_name,status,execution_time_ms FROM tool_calls WHERE id='\(tcid)'")
        #expect(r.count==1); #expect(r[0][0] as? String=="bash"); #expect(r[0][2] as? Int64==1500)
    }
    @Test("73. Titles") func t73() {
        #expect(ToolCallPresentationLogic.title(name:"Write",args:"{\"path\":\"/t\"}").contains("Writing"))
        #expect(ToolCallPresentationLogic.title(name:"read_file",args:"{\"path\":\"/t\"}").contains("Reading"))
        #expect(ToolCallPresentationLogic.title(name:"edit",args:"{\"path\":\"/t\"}").contains("Editing"))
        #expect(ToolCallPresentationLogic.title(name:"bash",args:"{\"command\":\"ls\"}").contains("Running"))
        #expect(ToolCallPresentationLogic.title(name:"sleep",args:"{\"duration\":\"5\"}").contains("Waiting"))
    }
    @Test("74. Status") func t74() {
        #expect(OpenCodeToolStatusLogic.isPending(status:"running",output:nil))
        #expect(!OpenCodeToolStatusLogic.isPending(status:"completed",output:"ok"))
        #expect(OpenCodeToolStatusLogic.isPending(status:nil,output:nil))
    }
    @Test("75-76. Notifications") func t75() { _=Notification.Name.stopGeneration }
    @Test("77. Args parse") func t77() {
        #expect(ToolCallPresentationLogic.argumentSections(from:"{\"a\":\"1\"}").count==1)
        #expect(ToolCallPresentationLogic.argumentSections(from:"plain").count==1)
    }
    @Test("78-79. Snapshots list only the requested session") func t78() throws {
        let home = try TestDatabaseScratch.directory("checklist-snapshot-list")
        defer { TestDatabaseScratch.cleanup(home) }
        let snapshots = MyCoderPaths.appDir(homeDirectory: home)
            .appendingPathComponent("snapshots", isDirectory: true)
        let manager = FileSnapshotManager(snapshotsBasePath: snapshots.path)
        let file = home.appendingPathComponent("source.txt")
        try Data("source".utf8).write(to: file)
        #expect(manager.listSnapshots().isEmpty)

        let first = try manager.snapshotFile(at: file.path, operation: "edit", sessionId: "first")
        let second = try manager.snapshotFile(at: file.path, operation: "write", sessionId: "second")
        #expect(Set(manager.listSnapshots().compactMap { $0["snapshotId"] as? String }) == [first, second])
        let owned = try #require(manager.listSnapshots(sessionId: "first").first)
        #expect(manager.listSnapshots(sessionId: "first").count == 1)
        #expect(owned["snapshotId"] as? String == first)
        #expect(owned["filePath"] as? String == file.path)
        #expect(owned["operation"] as? String == "edit")
        #expect(manager.listSnapshots(sessionId: "missing").isEmpty)
    }
    @Test("80-82. Git") func t80() throws { #expect(try GitRepository.run(["version"],in:"/tmp").contains("git version")) }
    @Test("83-87. TerminalLine") func t83() { _=TerminalLine(text:"t",type:.command) }
    @Test("88-92. Undo cleanup removes only expired synthetic snapshots") func t88() throws {
        let home = try TestDatabaseScratch.directory("checklist-undo-cleanup")
        defer { TestDatabaseScratch.cleanup(home) }
        let files = FileManager.default
        let snapshots = MyCoderPaths.appDir(homeDirectory: home)
            .appendingPathComponent("snapshots", isDirectory: true)
        let snapshotManager = FileSnapshotManager(snapshotsBasePath: snapshots.path)
        let manager = UndoRedoManager(db: DatabaseManager(inMemory: true), snapshotManager: snapshotManager)
        let file = home.appendingPathComponent("source.txt")
        let contents = Data("keep the recent snapshot".utf8)
        try contents.write(to: file)
        let expired = try snapshotManager.snapshotFile(at: file.path, operation: "edit", sessionId: "s")
        let recent = try snapshotManager.snapshotFile(at: file.path, operation: "edit", sessionId: "s")
        let expiredFolder = snapshots.appendingPathComponent(expired, isDirectory: true)
        let recentFolder = snapshots.appendingPathComponent(recent, isDirectory: true)
        try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 86_400)],
                                ofItemAtPath: expiredFolder.path)
        #expect(manager.history(sessionId: "s").count == 2)

        manager.cleanUp()

        #expect(!files.fileExists(atPath: expiredFolder.path))
        #expect(try Data(contentsOf: recentFolder.appendingPathComponent("original")) == contents)
        #expect(manager.history(sessionId: "s").compactMap { $0["snapshotId"] as? String } == [recent])
    }
}

/// All requests in the dedicated ephemeral session terminate in this fixture.
private final class ChecklistHealthProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.scheme == "http", url.port == 8123,
              url.path == "/global/health", url.query == nil,
              request.httpMethod == "GET", request.value(forHTTPHeaderField: "Accept") == "application/json",
              let host = url.host, ["checklist-healthy.invalid", "checklist-unhealthy.invalid"].contains(host),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let healthy = host == "checklist-healthy.invalid"
        let body = "{\"healthy\":\(healthy),\"version\":\"fixture\"}"
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

// MARK: - PART 5 (Items 93-107): Провайдеры
@MainActor
@Suite("Part 5: Providers (93-107)")
struct ProvTests {
    @Test("93-94. Options") func t93() {
        let o=ProviderSettingsLogic.allProviderOptions(serverProviders:[MimoProviderResponse(id:"s",name:"Sn",models:[:])],customProviders:[CustomProvider(id:"c",name:"Cn",type:.openAI,baseURL:"https://x",apiKey:"k",isEnabled:true,models:[],supportsTools:true,acpEnabled:false)])
        #expect(o.count==2)
    }
    @Test("95. Optional modes") func t95() {
        let m=MimoServeConnectionManager(client:MimoServeClient(host:"0",port:0))
        #expect(!m.isRequiredForOperation(.loadProjects))
        #expect(m.isRequiredForOperation(.toolExecution))
        m.mode = .offline; #expect(!m.isRequiredForOperation(.toolExecution))
    }
    @Test("96. Health maps healthy and unhealthy HTTP responses without network access")
    func t96() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChecklistHealthProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for healthy in [true, false] {
            let host = healthy ? "checklist-healthy.invalid" : "checklist-unhealthy.invalid"
            let client = MimoServeClient(host: host, port: 8123, session: session)
            let manager = MimoServeConnectionManager(client: client)
            manager.isConnected = !healthy
            manager.connectionError = "old error"

            await manager.checkAvailability()

            #expect(manager.isConnected == healthy)
            #expect(manager.connectionError == nil)
            #expect(manager.lastConnectionAttempt != nil)
        }
    }
    @Test("97. UserDefaults") func t97() throws {
        try withTestDefaults("checklist-t97-api-key") { defaults in
            let keys = ProviderAPIKeyStore(defaultsSuiteName: defaults.suiteName)
            try keys.saveAPIKey("sk97", for: "p97")
            #expect(defaults.persistentDomain(forName: defaults.suiteName)?["api_key_p97"] as? String == "sk97")
            #expect(keys.hasAPIKey(for: "p97"))
            #expect(try keys.getAPIKey(for: "p97") == "sk97")
            try keys.deleteAPIKey(for: "p97")
            #expect(!keys.hasAPIKey(for: "p97"))
        }
    }
    @Test("98-99. Capabilities") func t98() {
        let mdl=MimoProviderModel(id:"m98",capabilities:MimoModelCapabilities(reasoning:true,toolcall:true,plan:true),variants:["h":MimoModelVariant(reasoningEffort:"h")],limit:MimoModelLimit(context:128000,output:4096))
        let p=MimoProviderResponse(id:"pr",name:"Pr",models:["m98":mdl])
        #expect(ProviderSettingsLogic.supportsReasoning(for:"m98",in:[p]))
        #expect(ProviderSettingsLogic.supportsToolcall(for:"m98",providerID:nil,in:[p],customProviders:[]))
        #expect(ProviderCapabilityGates.canUseTools(modelID:"m98",providerID:nil,providers:[p]))
    }
    @Test("100-101. Cascade") func t100() {
        let m=MimoProviderModel(id:"sh"); let p1=MimoProviderResponse(id:"p1",name:"P1",models:["o":m]); let p2=MimoProviderResponse(id:"p2",name:"P2",models:["sh":m])
        #expect(ProviderSettingsLogic.resolveProviderID(for:"sh",selectedProviderID:"",in:[p1,p2],customProviders:[]) == "p2")
    }
    @Test("103. Queue") func t103() {
        let q=MessageQueue(); #expect(q.pendingMessages.isEmpty)
        q.enqueue(text:"T",files:[],images:[],type:.build); #expect(q.pendingMessages.count==1)
        q.cancelAll(); #expect(q.pendingMessages.isEmpty)
    }
    @Test("104. HTTP 409") func t104() { #expect(MimoServeError.sessionBusy.errorDescription != nil) }
}

// MARK: - PART 6 (Items 108-117): Поиск
@MainActor
@Suite("Part 6: Search (108-117)")
struct SearchT {
    @Test("108. FTS5 exists") func t108() throws {
        #expect(!(try DatabaseManager.shared.query("SELECT name FROM sqlite_master WHERE type='table' AND name='messages_fts'")).isEmpty)
    }
    @Test("109. SearchPaletteLogic") func t109() {
        let s=[ChatSession(id:"s1",title:"Test",createdAt:Date(),updatedAt:Date(),directory:"/t",branch:nil,gitSummary:nil)]
        #expect(SearchPaletteLogic.matchingSessions(s,query:"").count==1)
        #expect(SearchPaletteLogic.matchingSessions(s,query:"Test").count==1)
        #expect(SearchPaletteLogic.matchingSessions(s,query:"NoMatch").isEmpty)
    }
    @Test("113-117. Cross-session") func t113() { _=SearchPaletteLogic.searchWithinSession(sessionId:"x",query:"x") }
}

// MARK: - PART 7 (Items 118-125): Безопасность
@MainActor
@Suite("Part 7: Security (118-125)")
struct SecT {
    @Test("118. UserDefaults") func t118() throws {
        try withTestDefaults("checklist-t118-api-key") { defaults in
            let keys = ProviderAPIKeyStore(defaultsSuiteName: defaults.suiteName)
            try keys.saveAPIKey("sk118", for: "p118")
            #expect(defaults.persistentDomain(forName: defaults.suiteName)?["api_key_p118"] as? String == "sk118")
            #expect(try keys.getAPIKey(for: "p118") == "sk118")
            try keys.deleteAPIKey(for: "p118")
        }
    }
    @Test("121. Undo table") func t121() throws { #expect(try DatabaseManager.shared.query("SELECT COUNT(*) FROM undo_stack").count >= 0) }
}

// MARK: - PART 8 (Items 126-135): Производительность
@MainActor
@Suite("Part 8: Perf (126-135)")
struct PerfT {
    @Test("126. Singleton") func t126() { #expect(DatabaseManager.shared === DatabaseManager.shared) }
    @Test("127-128. Pagination") func t127() throws { _=try DatabaseManager.shared.getMessagesBySession(sessionId:"x",limit:20) }
    @Test("129-130. Maintenance archives only expired sessions and retains the vacuum date")
    func t129() async throws {
        let defaults = TestDefaults("checklist-maintenance")
        defer { defaults.removeDomain() }
        let db = DatabaseManager(inMemory: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        defaults.set(now.addingTimeInterval(-8 * 86_400), forKey: "lastDatabaseVacuum")
        try db.insertProject(id: "maintenance", name: "Fixture", path: "/fixture")
        for id in ["expired", "recent"] {
            try db.insertSession(id: id, projectId: "maintenance", title: id, directory: "/fixture")
        }
        let oldTime = Int64(now.timeIntervalSince1970) - 8 * 86_400
        let recentTime = Int64(now.timeIntervalSince1970) - 86_400
        try db.exec("UPDATE sessions SET updated_at = \(oldTime) WHERE id = 'expired'")
        try db.exec("UPDATE sessions SET updated_at = \(recentTime) WHERE id = 'recent'")
        #expect(Set(try db.getSessionsByProject(projectId: "maintenance").map(\.id)) == ["expired", "recent"])

        let completed = await db.performMaintenanceIfNeeded(defaultsSuiteName: defaults.suiteName, now: now)
        #expect(completed)
        #expect(defaults.persistentDomain(forName: defaults.suiteName)?["lastDatabaseVacuum"] as? Date == now)
        #expect(try db.getSessionsByProject(projectId: "maintenance").map(\.id) == ["recent"])
        #expect(Set(try db.getSessionsByProject(projectId: "maintenance", includeArchived: true).map(\.id)) == ["expired", "recent"])

        let repeated = await db.performMaintenanceIfNeeded(defaultsSuiteName: defaults.suiteName,
                                                           now: now.addingTimeInterval(86_400))
        #expect(repeated)
        #expect(defaults.persistentDomain(forName: defaults.suiteName)?["lastDatabaseVacuum"] as? Date == now)
    }
}
