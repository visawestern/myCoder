import Foundation

package struct ExecutionStepSegment: Identifiable {
    package let id: String
    package let stepNumber: Int
    package let isComplete: Bool
    package let isActive: Bool
    package let parts: [MessagePartContent]

    package init(id: String, stepNumber: Int, isComplete: Bool,
                isActive: Bool, parts: [MessagePartContent]) {
        self.id = id
        self.stepNumber = stepNumber
        self.isComplete = isComplete
        self.isActive = isActive
        self.parts = parts
    }

    package var showsStepHeader: Bool { stepNumber > 0 }
}
