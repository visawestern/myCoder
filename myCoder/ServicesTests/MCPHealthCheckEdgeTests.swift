import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `MCPHealthCheckLogic.resolveStdioCommand` (директория
/// вместо файла, не-исполняемый файл, пустой PATH) и `status` (свежий
/// результат). Чистая логика с инъецированным FileManager, без сети.
@Suite("Проверка здоровья MCP — граничные ветви")
struct MCPHealthCheckEdgeTests {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-edge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("resolveStdioCommand: директория с именем команды пропускается")
    func directoryIsSkipped() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fakeDir = dir.appendingPathComponent("mytool", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeDir, withIntermediateDirectories: true)
        #expect(MCPHealthCheckLogic.resolveStdioCommand("mytool", searchPath: dir.path,
                                                        fileManager: .default) == nil)
    }

    @Test("resolveStdioCommand: не-исполняемый файл пропускается")
    func nonExecutableSkipped() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("tool")
        try "text".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: tool.path)
        #expect(MCPHealthCheckLogic.resolveStdioCommand("tool", searchPath: dir.path,
                                                        fileManager: .default) == nil)
    }

    @Test("resolveStdioCommand: nil PATH → только прямой путь")
    func nilSearchPath() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("tool")
        try "x".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        #expect(MCPHealthCheckLogic.resolveStdioCommand("tool", searchPath: nil,
                                                        fileManager: .default) == nil)
        #expect(MCPHealthCheckLogic.resolveStdioCommand(tool.path, searchPath: nil,
                                                        fileManager: .default) == tool.path)
    }

    @Test("status: свежий результат → healthy/unhealthy")
    func freshStatus() {
        let now = Date()
        #expect(MCPHealthCheckLogic.status(isEnabled: true, lastCheck: now,
                                           lastStatus: true, now: now) == .healthy)
        #expect(MCPHealthCheckLogic.status(isEnabled: true, lastCheck: now,
                                           lastStatus: false, now: now) == .unhealthy)
        #expect(MCPHealthCheckLogic.status(isEnabled: false, lastCheck: now,
                                           lastStatus: true, now: now) == .unknown)
    }
}
