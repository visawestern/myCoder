import Foundation

/// Sends one prompt to a local model and returns its raw answer.
package protocol LocalCompilerTransporting: Sendable {
    /// - Input: `candidate`; `prompt`; `system`.
    /// - Output: текст ответа модели.
    /// - What: контракт транспорта локального компилятора.
    /// - Dependencies: `LocalModelCandidate`.
    func complete(candidate: LocalModelCandidate, prompt: String, system: String?) async throws -> String
}

/// Walks the user's local model list and returns the first successful answer.
/// A model that fails (unreachable, empty answer) is skipped — the next model
/// in the list is used (user directive D3).
package struct LocalModelRunner {
    package struct Outcome: Equatable {
        package let text: String
        package let candidate: LocalModelCandidate

        package init(text: String, candidate: LocalModelCandidate) {
            self.text = text
            self.candidate = candidate
        }
    }

    package let directory: LocalModelDirectory
    package let transport: LocalCompilerTransporting

    package init(directory: LocalModelDirectory, transport: LocalCompilerTransporting) {
        self.directory = directory
        self.transport = transport
    }

    /// - Input: `prompt`; `system`.
    /// - Output: итог первого успешного ответа.
    /// - What: перебирает кандидатов, пропуская сбойные, и запоминает последнюю ошибку.
    /// - Dependencies: `directory`, `transport`, `LocalCompilerError`, `Outcome`.
    package func run(prompt: String, system: String?) async throws -> Outcome {
        guard !directory.candidates.isEmpty else { throw LocalCompilerError.noLocalModels }
        var lastError = LocalCompilerError.noLocalModels
        for candidate in directory.candidates {
            do {
                let text = try await transport.complete(candidate: candidate, prompt: prompt, system: system)
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lastError = .emptyResponse(model: candidate.model)
                    continue
                }
                return Outcome(text: text, candidate: candidate)
            } catch let error as LocalCompilerError {
                lastError = error
            } catch {
                lastError = .transportFailed(model: candidate.model, reason: error.localizedDescription)
            }
        }
        throw lastError
    }
}
