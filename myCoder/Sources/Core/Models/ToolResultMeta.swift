/// Метаданные результата вызова инструмента, известные ещё до загрузки
/// самого текста. Живёт в Core (модулизация, раунд 1); RAM-хранилище
/// `ToolResultStore` остаётся в приложении.
public struct ToolResultMeta: Equatable, Sendable {
    /// Идентификатор вызова (callID): ключ, по которому результат
    /// запрашивается из хранилища.
    public let callID: String
    /// True, когда в хранилище существует непустой текст результата.
    public let hasStoredResult: Bool
    /// Длина хранимого текста результата (символы), 0 — когда результата
    /// нет. Позволяет оценивать объём/токены без чтения текста.
    public let length: Int

    public init(callID: String, hasStoredResult: Bool, length: Int) {
        self.callID = callID
        self.hasStoredResult = hasStoredResult
        self.length = length
    }
}
