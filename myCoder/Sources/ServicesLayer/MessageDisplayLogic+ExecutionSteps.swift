import Foundation

import MyCoderCore
import MyCoderStorage

extension MessageDisplayLogic {
    /// - Input: части сообщения.
    /// - Output: сегменты по шагам выполнения.
    /// - What: копит преамбулу и части шагов, разрезая по маркерам.
    /// - Dependencies: `flushPreamble`, `ExecutionStepSegment`.
    package static func groupPartsByExecutionSteps(_ parts: [MessagePartContent]) -> [ExecutionStepSegment] {
        var segments: [ExecutionStepSegment] = []
        var stepIndex = 0
        var buffer: [MessagePartContent] = []
        var inStep = false

        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет накопленную преамбулу сегментом шага 0.
        /// - Dependencies: `buffer`, `segments`.
        func flushPreamble() {
            guard !buffer.isEmpty else { return }
            segments.append(
                ExecutionStepSegment(
                    id: "preamble-\(segments.count)",
                    stepNumber: 0,
                    isComplete: true,
                    isActive: false,
                    parts: buffer
                )
            )
            buffer = []
        }

        for part in parts {
            switch part {
            case .stepStart:
                flushPreamble()
                stepIndex += 1
                inStep = true
            case .stepFinish:
                segments.append(
                    ExecutionStepSegment(
                        id: "step-\(stepIndex)-\(segments.count)",
                        stepNumber: stepIndex,
                        isComplete: true,
                        isActive: false,
                        parts: buffer
                    )
                )
                buffer = []
                inStep = false
            case .reasoning:
                continue
            default:
                buffer.append(part)
            }
        }

        if !buffer.isEmpty {
            if inStep, stepIndex > 0 {
                segments.append(
                    ExecutionStepSegment(
                        id: "step-\(stepIndex)-active",
                        stepNumber: stepIndex,
                        isComplete: false,
                        isActive: true,
                        parts: buffer
                    )
                )
            } else {
                flushPreamble()
            }
        }

        return segments
    }

    /// - Input: исходные части и целевые.
    /// - Output: целевые части с добавленными маркерами шагов и context-частями.
    /// - What: переносит маркеры выполнения и части сборки контекста.
    /// - Dependencies: `isExecutionStepMarker`, `MessageResponseMergeLogic.isContextAssemblyPart`.
    package static func mergeExecutionStepParts(
        from source: [MessagePartContent],
        into target: [MessagePartContent]
    ) -> [MessagePartContent] {
        let markers = source.filter(isExecutionStepMarker)
        let contextParts = source.filter(MessageResponseMergeLogic.isContextAssemblyPart)
        guard !markers.isEmpty || !contextParts.isEmpty else { return target }

        var merged = markers
        // Спойлер сборки контекста не теряется при сворачивании thinking-
        // сообщения в ответ; дубль не добавляется.
        let missingContext = contextParts.filter { candidate in
            !target.contains(where: MessageResponseMergeLogic.isContextAssemblyPart)
                && candidate.id == contextParts.first?.id
        }
        merged.append(contentsOf: missingContext)
        for part in target where !isExecutionStepMarker(part)
            && !(MessageResponseMergeLogic.isContextAssemblyPart(part) && !missingContext.isEmpty) {
            merged.append(part)
        }
        return merged
    }

    /// - Input: `part`.
    /// - Output: true для `.stepStart`/`.stepFinish`.
    /// - What: классифицирует служебные маркеры шага.
    /// - Dependencies: `MessagePartContent`.
    package static func isExecutionStepMarker(_ part: MessagePartContent) -> Bool {
        if case .stepStart = part { return true }
        if case .stepFinish = part { return true }
        return false
    }

    /// - Input: части.
    /// - Output: части без служебных маркеров шагов.
    /// - What: фильтрует `isExecutionStepMarker`.
    /// - Dependencies: `isExecutionStepMarker`.
    package static func chatDisplayParts(_ parts: [MessagePartContent]) -> [MessagePartContent] {
        parts.filter { !isExecutionStepMarker($0) }
    }
}
