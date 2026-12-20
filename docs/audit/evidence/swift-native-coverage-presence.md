# 6.5: когда LLVM обоснованно не включает файл в LCOV

Отдельный пакет без зависимостей, Swift 6.2.4 / LLVM 17.0.0, Linux x86_64. Это не полный прогон myCoder на macOS. Порог 95% и правила отбора строк не изменены.

| Случай | Компиляция | Есть `SF` и запись в сводке LLVM | `llvm-cov show` по точному пути |
|---|---|---|---|
| Обычная функция, её ветка не вызвана | В тестируемой цели | Да | У строки ветки счётчик 0 |
| Обычная функция, её целиком не вызвали | В тестируемой цели | Да | Три строки со счётчиком 0 |
| Файл содержит только объявление протокола | В тестируемой цели | Нет | Пустой вывод |
| Код выключен условием `#if` | В тестируемой цели | Нет | Пустой вывод |
| Исходник исключён в настройках цели | Нет | Нет | Пустой вывод |
| Исходник другого продукта с тем же именем, что и измеряемый файл | В отдельной программе | Нет | Пустой вывод, чужой файл не подставился |

Отсутствие `SF` и измеренные нули — разные случаи. Из первого нельзя сделать вывод ни о покрытии, ни о его отсутствии. Если тот же двоичный файл и профиль возвращают для точного пути исполняемые строки, которых нет в LCOV, отчёт неполон. Нужен существующий файл и сверка вывода с его физическими строками: неверный путь может заставить LLVM показать сведения о других файлах. Пустой результат также не доказывает, что нужная цель вообще попала в тестовый двоичный файл.

## Повторить на Linux

Использовать `swift` и `llvm-cov` из одного комплекта инструментов. Команды не меняют рабочее дерево.

```bash
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
mkdir -p Sources/Fixture Sources/BuildOnly Tests/FixtureTests
cat > Package.swift <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "CoveragePresence", products: [
    .library(name: "Fixture", targets: ["Fixture"]),
    .executable(name: "BuildOnly", targets: ["BuildOnly"])
], targets: [
    .target(name: "Fixture", exclude: ["Excluded.swift"]),
    .executableTarget(name: "BuildOnly"),
    .testTarget(name: "FixtureTests", dependencies: ["Fixture"])
])
SWIFT
cat > Sources/Fixture/Measure.swift <<'SWIFT'
public func measure(_ flag: Bool) -> Int {
    if flag {
        return 10
    }
    return 20
}
SWIFT
cat > Sources/Fixture/Uncalled.swift <<'SWIFT'
public func uncalled() -> Int {
    return 30
}
SWIFT
cat > Sources/Fixture/TypesOnly.swift <<'SWIFT'
public protocol TypesOnly {
    func validate() -> Bool
}
SWIFT
cat > Sources/Fixture/ConditionallyInactive.swift <<'SWIFT'
#if NEVER_DEFINED
public func inactive() -> Int {
    return 50
}
#endif
SWIFT
cat > Sources/Fixture/Basename.swift <<'SWIFT'
public func basename() -> Int {
    return 60
}
SWIFT
cat > Sources/Fixture/Excluded.swift <<'SWIFT'
public func excluded() -> Int {
    return 70
}
SWIFT
cat > Sources/BuildOnly/Basename.swift <<'SWIFT'
print("This executable is a separate product.")
SWIFT
cat > Tests/FixtureTests/MeasureTests.swift <<'SWIFT'
import Fixture
import Testing

@Test func coversOneBranch() {
    #expect(measure(true) == 10)
}
SWIFT
swift test --enable-code-coverage -j 2
data=$(swift test --show-codecov-path)
profile="${data%/*}/default.profdata"
binary="${data%/codecov/*}/CoveragePresencePackageTests.xctest"
llvm-cov export "$binary" -instr-profile "$profile" -format=lcov > native.lcov
llvm-cov export "$binary" -instr-profile "$profile" --summary-only > native-summary.json
grep -E '^(SF:|DA:5,0$|LH:0$)' native.lcov
for source in Sources/Fixture/*.swift Sources/BuildOnly/*.swift; do
    printf '\n%s\n' "$source"
    llvm-cov show "$binary" -instr-profile "$profile" --format=text --color=false \
      --show-line-counts --show-regions=false --show-expansions=false \
      --show-instantiations=false --sources "$PWD/$source"
done
```

Для приёмки #6.5 остаётся нативный запуск CI на целевой ревизии и контроль с намеренно непокрытой исполняемой строкой в самом myCoder. Этот пакет их не заменяет.
