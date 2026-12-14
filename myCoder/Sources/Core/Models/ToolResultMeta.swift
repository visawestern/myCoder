/// Метаданные результата вызова инструмента, известные ещё до загрузки
/// самого текста. Живёт в Core (модулизация, раунд 1); RAM-хранилище
/// `ToolResultStore` остаётся в приложении.
package struct ToolResultMeta: Equatable, Sendable {
    /// Идентификатор вызова (callID): ключ, по которому результат
    /// запрашивается из хранилища.
    package let callID: String
    /// True, когда в хранилище существует непустой текст результата.
    package let hasStoredResult: Bool
    /// Длина хранимого текста результата (символы), 0 — когда результата
    /// нет. Позволяет оценивать объём/токены без чтения текста.
    package let length: Int

    package init(callID: String, hasStoredResult: Bool, length: Int) {
        self.callID = callID
        self.hasStoredResult = hasStoredResult
        self.length = length
    }
}
