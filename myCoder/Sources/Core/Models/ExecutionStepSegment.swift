import Foundation

public struct ExecutionStepSegment: Identifiable {
    public let id: String
    public let stepNumber: Int
    public let isComplete: Bool
    public let isActive: Bool
    public let parts: [MessagePartContent]

    public init(id: String, stepNumber: Int, isComplete: Bool,
                isActive: Bool, parts: [MessagePartContent]) {
        self.id = id
        self.stepNumber = stepNumber
        self.isComplete = isComplete
        self.isActive = isActive
        self.parts = parts
    }

    public var showsStepHeader: Bool { stepNumber > 0 }
}
