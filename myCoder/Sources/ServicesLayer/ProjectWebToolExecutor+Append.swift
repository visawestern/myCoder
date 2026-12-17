import Foundation

import MyCoderCore
import MyCoderStorage
/// Дописывание в конец файла (`append_file`) для прямых веб-инструментов.
///
/// Вынесено из `ProjectWebToolExecutor.swift`, чтобы файл не превышал лимит
/// строк (п. 7.1 книги: модель пишет большой файл частями).
extension ProjectWebToolExecutor {

    /// - Input: вызов `append_file` с path и content.
    /// - Output: ok-строка с диагностикой LSP или понятная ошибка.
    /// - What: в plan-режиме пишет только в память плана (виртуальный путь или
    ///   redirect), иначе дописывает к реальному файлу, создавая его при
    ///   отсутствии; проверяет лимит длины файла.
    /// - Dependencies: `PlanWorkspacePath`, `FileLengthGuardLogic`,
    ///   `performFileOperation`, `fileWriteResult`, `appendVirtualPlanFile`,
    ///   `appendPlanRedirect`.
    package func executeAppendFile(_ call: WebToolCall) async -> String {
        guard let path = call.arguments["path"], let content = call.arguments["content"] else {
            return "error: missing path/content"
        }
        if PlanWorkspacePath.isVirtual(path) {
            return await appendVirtualPlanFile(path, content: content)
        }
        if planWorkspaceRedirect {
            return await appendPlanRedirect(path: path, content: content)
        }
        let url = url(for: path)
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let updated = existing + content
        if let refusal = FileLengthGuardLogic.refusal(
            action: "append_file", path: path, content: updated
        ) {
            return refusal
        }
        do {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try performFileOperation(operation: "append_file", fileURL: url, execute: {
                try updated.write(to: url, atomically: true, encoding: .utf8)
            })
            return await fileWriteResult(path: url.path, displayPath: path, contentCount: updated.count)
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }
}
