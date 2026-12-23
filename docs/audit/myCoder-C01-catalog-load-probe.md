# C01: масштаб видимого справочника — проверка на вымышленных карточках

## Что именно проверено

Ветка `f700158a1e6a5f1274050a55d969578e67b241b4`.
В `myCoder/Sources/UILayer/Views/Settings/SkillsSettingsView.swift`
поле поиска передаётся в `AgentResourceLibraryView`. Чистый
`AgentResourceLibraryLogic.filterSkills` из
`myCoder/Sources/Storage/AgentResourceCatalog.swift`
(блоб `0726fbd359dc65793b75abf9c26f2bba27a71be1`) проверяет ровно
четыре поля: имя, описание, категорию и идентификатор. Он сохраняет
порядок карточек и убирает пробелы по краям запроса. Отдельный поиск
по версии руководства, источнику и версии платформы этот путь не
реализует. Контрольный пример показывает, что такие запросы не находят
заведомо верную карточку, когда эти сведения не повторены в строке
имени, описания, категории или идентификатора.

Из этого файла для автономной проверки взяты без изменений только
декларация `CatalogSkillItem`, метод `filterSkills` и используемый им
чистый метод `filterCatalogItems`. Установка, использование ресурсов,
регистры, пользовательские каталоги, реальные навыки, сетевые операции,
состояние чатов и приложение не участвовали.

Файл `fixtures/C01CatalogDisplayProbe.swift` также содержит отдельный
**контрольный пример требуемого пользовательского поведения**, не код
рабочего каталога. Он содержит карточки с явно указанными платформой,
технологией, версией самого руководства, версиями стека, автором,
источником, датой редактирования и состоянием подтверждения.
Сценарии ручных фильтров проверяют:

- Три справочные карточки SwiftUI/macOS для одной и той же длинной строки:
  версию 26.0 с доказательством, устаревший диапазон и неподтверждённую
  совместимость (дата редактирования есть, даты проверки нет). Заданная
  пользователем версия 26.0 не делает последнюю карточку подтверждённой.
- Карточку iOS исключает отдельный выбранный фильтр платформы.
  Версия руководства не сравнивается как версия платформы.
- Статическая страница и страница с содержимым после обработки JavaScript
  различаются явным выбором вида примера; никаких браузеров и внешних
  страниц для этого не открывают.
- Результаты без совпадений, регистр имени, краевые пробелы и кириллица.
- Страницы по 48 карточек: точное количество результатов, первая,
  вторая, средняя, последняя и следующая за концом страницы.
  Контрольные выборки не повторяют друг друга.

## Нативный прогон

Apple Swift 6.3.1, x86_64, macOS; флаги `-O -swift-version 6
-warnings-as-errors`. В каждой из двух подборок 5 000 и 20 000
вымышленных карточек. По 15 измеренных повторов для каждой операции
после отдельного прогрева. В финальном прогоне 120 временных замеров;
первый прогон на тех же условиях вывел только агрегаты (тоже 120
замеров), поэтому сделан один повтор с добавленным выводом отдельных
замеров. Никакие условия поиска не менялись. Время монотонное.
Количество результатов проверено при каждом замере. Обе подборки прошли
все контрольные условия; в обоих прогонах получен маркер PASS, финальный процесс завершился с кодом 0.

| Операция (финальный прогон) | 5 000, медиана / максимум, мс | 20 000, медиана / максимум, мс |
| --- | ---: | ---: |
| Существующий текстовый фильтр, 4 совпадения | 49,227 / 50,714 | 196,030 / 219,929 |
| Существующий текстовый фильтр, 0 совпадений | 45,353 / 46,613 | 183,172 / 186,471 |
| Контроль ручных фасетов + выдача 1 карточки | 0,677 / 0,700 | 2,785 / 2,985 |
| Контроль открытой страницы из 48 карточек без фасетов | 2,333 / 4,106 | 11,532 / 17,994 |

Последние две строки — пример иной функциональности и иных условий,
**не ускорение рабочего каталога**. Чистый текстовый фильтр измерен без
SwiftUI, чтения установленных ресурсов и показа результатов. Ни эти
цифры, ни успешный прогон контрольного примера не доказывают скорость
отображения или завершение C01 в приложении.

Полный исходный вывод финального прогона (отдельные замеры в исходном порядке):
 
```text
rows=5000 checks=fixture_identity,existing_fields,version_status,content_kind,page_boundaries PASS
rows=5000 operation=existing-text-match samples_ms=49.227,49.193,49.171,48.471,49.261,49.881,49.977,50.676,50.323,50.714,49.688,48.557,48.766,48.618,48.662
rows=5000 operation=existing-text-match samples=15 expected=4 min_ms=48.471 median_ms=49.227 max_ms=50.714
rows=5000 operation=existing-text-no-match samples_ms=46.104,46.613,46.313,44.934,45.046,45.509,44.832,44.508,45.046,45.353,45.006,45.030,45.869,45.811,45.788
rows=5000 operation=existing-text-no-match samples=15 expected=0 min_ms=44.508 median_ms=45.353 max_ms=46.613
rows=5000 operation=reference-manual-filter-page samples_ms=0.692,0.668,0.674,0.670,0.670,0.677,0.673,0.675,0.689,0.679,0.677,0.690,0.683,0.688,0.700
rows=5000 operation=reference-manual-filter-page samples=15 expected=1 min_ms=0.668 median_ms=0.677 max_ms=0.700
rows=5000 operation=reference-manual-unfiltered-page samples_ms=2.668,2.604,2.667,3.287,2.954,2.210,2.304,4.106,2.333,2.294,2.271,2.364,2.307,2.310,2.305
rows=5000 operation=reference-manual-unfiltered-page samples=15 expected=48 min_ms=2.210 median_ms=2.333 max_ms=4.106
rows=20000 checks=fixture_identity,existing_fields,version_status,content_kind,page_boundaries PASS
rows=20000 operation=existing-text-match samples_ms=203.005,195.871,195.598,196.813,219.929,195.410,194.828,195.809,195.461,196.668,198.013,198.848,196.030,198.779,194.585
rows=20000 operation=existing-text-match samples=15 expected=4 min_ms=194.585 median_ms=196.030 max_ms=219.929
rows=20000 operation=existing-text-no-match samples_ms=183.147,186.340,182.906,180.674,183.006,183.172,185.423,186.471,183.964,183.542,181.180,183.560,182.376,184.841,183.122
rows=20000 operation=existing-text-no-match samples=15 expected=0 min_ms=180.674 median_ms=183.172 max_ms=186.471
rows=20000 operation=reference-manual-filter-page samples_ms=2.785,2.985,2.791,2.778,2.799,2.808,2.778,2.791,2.779,2.751,2.752,2.743,2.748,2.793,2.893
rows=20000 operation=reference-manual-filter-page samples=15 expected=1 min_ms=2.743 median_ms=2.785 max_ms=2.985
rows=20000 operation=reference-manual-unfiltered-page samples_ms=13.568,10.518,10.085,13.550,11.532,10.995,10.453,12.761,11.677,11.066,10.587,11.106,17.994,12.311,11.852
rows=20000 operation=reference-manual-unfiltered-page samples=15 expected=48 min_ms=10.085 median_ms=11.532 max_ms=17.994
C01_SYNTHETIC_RESULT=PASS
```

Исходный вывод первого прогона, до добавления отдельных времён
(не входит в показатели таблицы; оставлен для прозрачности):
 
```text
rows=5000 checks=fixture_identity,existing_fields,version_status,content_kind,page_boundaries PASS
rows=5000 operation=existing-text-match samples=15 expected=4 min_ms=50.428 median_ms=51.197 max_ms=70.643
rows=5000 operation=existing-text-no-match samples=15 expected=0 min_ms=47.253 median_ms=48.258 max_ms=48.863
rows=5000 operation=reference-manual-filter-page samples=15 expected=1 min_ms=0.705 median_ms=0.726 max_ms=0.850
rows=5000 operation=reference-manual-unfiltered-page samples=15 expected=48 min_ms=2.626 median_ms=3.024 max_ms=4.422
rows=20000 checks=fixture_identity,existing_fields,version_status,content_kind,page_boundaries PASS
rows=20000 operation=existing-text-match samples=15 expected=4 min_ms=206.892 median_ms=238.263 max_ms=566.646
rows=20000 operation=existing-text-no-match samples=15 expected=0 min_ms=210.297 median_ms=212.134 max_ms=296.472
rows=20000 operation=reference-manual-filter-page samples=15 expected=1 min_ms=5.691 median_ms=6.472 max_ms=8.096
rows=20000 operation=reference-manual-unfiltered-page samples=15 expected=48 min_ms=14.913 median_ms=22.957 max_ms=42.075
C01_SYNTHETIC_RESULT=PASS
```

## Повторение проверки

Из корня репозитория на Mac, с установленным Swift. Файлы извлекаются
только из зафиксированной версии Git в новый временный каталог.
Извлекаются три названных фрагмента; ни один другой метод файла не
компилируется. К пользователю, его данным и профилю не обращаются.

```bash
set -eu
scratch="$(mktemp -d /private/tmp/mycoder-c01.XXXXXXXX)"
source=myCoder/Sources/Storage/AgentResourceCatalog.swift
ref=f700158a1e6a5f1274050a55d969578e67b241b4
git show "$ref:$source" > "$scratch/Original.swift"
{
  printf 'import Foundation\n\n'
  sed -n '18,48p;179,188p;240,251p' "$scratch/Original.swift"
} > "$scratch/ExistingDisplayPredicate.swift"
swiftc -O -swift-version 6 -warnings-as-errors -package-name C01DisplayProbe \
  -module-cache-path "$scratch/module-cache" \
  "$scratch/ExistingDisplayPredicate.swift" \
  docs/audit/fixtures/C01CatalogDisplayProbe.swift -o "$scratch/catalog-probe"
"$scratch/catalog-probe"
```

## Смысл для последующей проверки интерфейса

Сейчас `AgentResourceLibraryView.body` запрашивает `visibleItems` как
для проверки пустого списка, так и для `ForEach` внутри обычного VStack.
`visibleItems` строит сведения обо всех совпадающих карточках, включая
состояние установки, версию и зависимости для фактического домашнего
каталога. Поэтому замер только строки фильтра не включает остальные
издержки. Отдельное представление безопасных кратких полей и
ограниченного по размеру видимого результата — разумная цель именно
отображения; подробности пользователь откроет по своему выбору.
Не следует подменять этим проверку реального экрана или автоматизировать
выбор/применение навыков.

Для закрытия относящейся к справочнику части C01 надо проверить
фактический видимый список на выделенной тестовой учётной записи
и воспроизвести те же контрольные сценарии в реальном UI. Замерить
время первого отображения и обновления видимого результата при ручных
изменениях фильтров; убедиться в корректном раскрытии разных карточек,
источников, версий и статусов. Измерение и контрольный пример не
закрывают остальные требования C01: смены, память задачи, журнал
изменений и независимую проверку результата.
