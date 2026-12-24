# P01 и P03: измерения, которые можно повторить

Эти отдельные проверки не обращаются к модели и не требуют проекта,
пользовательской базы или истории. В них только созданные тестом данные.
Они не меняют автопрокрутку, пользовательские настройки или код приложения.

## P01: когда последнее сообщение входит в видимую область

`NativeLocalHistoryFirstFrameProbeTests` запускает настоящий локальный
`MessageStore` и проверяет геометрию строки в смонтированной ленте
`ChatPanelView`. Сравниваются 11 и 4 000 строк; три независимых повтора для
синхронного и отложенного навигатора с чередованием порядка. Каждый
повтор создаёт свою базу в памяти и уникальный текст фиксированной длины
(идентификатор тестовой сессии и номер строки фиксированной ширины).
Это не даёт предыдущему повтору прогреть те же ключи кэша отрисовки и
высоты. Фиксируются отдельно:
`first_visible_ms` — пересечение последней строки с видимой областью,
`navigator_complete_ms` — готовность полного индекса навигатора.
До чтения последней строки в ленте нет; после чтения в навигаторе
должен быть правильный последний идентификатор и точное число строк.
Перед зачётом пересечения проверяются положительные ширина и высота строки,
конечные координаты и конечная положительная высота видимого вертикального
интервала. Соприкосновение границ без пересечения не считается видимостью.
Время фиксируется при наблюдении результата после очередной раскладки,
поэтому включает задержку опроса; это не момент вывода пикселя.

Оба варианта используют **одинаковый запрос SQLite** и текущий код ленты.
Это сравнение переноса индекса с критического пути, а не повторное
измерение запроса SQLite и не время «от клика до пикселя». Измерения
пока не получены: код теста проверен компилятором нативно, но проверка
интерфейса не запускалась в настоящей отдельной учётной записи.

## P03: задержка главной очереди при декодировании восьми миниатюр

Apple Swift 6.3.1, Mac x86_64, `-O`, порядок процессов до/после/после/до,
один прогрев исключён в каждом процессе, по 5 холодных пакетов в процессе.
Каждый пакет: четыре PNG 2400×1600 и четыре JPEG 1800×2400 с разной
синтетической текстурой. Производственные кэши, старый синхронный
и новый асинхронный, стартуют пустыми каждый раз. Каждый запрос стартует
на главном акторе. Отдельно фиксируется максимальный разрыв между
вызовами таймера главной очереди (период 5 мс). Размер и цвета в двух
контрольных точках проверяются после измерения для всех 160 изображений.
Обе программы собраны с `-warnings-as-errors` и завершились с кодом 0.

| Метрика, мс | До, минимум / медиана / максимум | После, минимум / медиана / максимум |
| --- | ---: | ---: |
| Первое готовое декодирование | 19.547 / 31.840 / 37.010 | 20.369 / 28.669 / 39.178 |
| Восемь готовых миниатюр | 146.832 / 231.401 / 266.183 | 47.685 / 64.966 / 82.982 |
| Максимальный разрыв главной очереди | 146.863 / 231.438 / 266.221 | 5.485 / 6.111 / 7.629 |

В тесте очередь больше не блокируется на всё время декодирования пакета.
Это не время первого кадра или отзывчивость реального окна приложения.
Диапазоны времени первой миниатюры перекрываются; отдельное ускорение
её показа этим измерением не доказано.

### Сырые результаты нативного прогона

Ниже полный измеренный вывод четырёх процессов (20 выборок), в исходном порядке.
Инициализационные прогоны не печатались. Все процессы завершились с кодом 0.

```
variant=before
sample=1 cold_thumbnails=8 first_decode_ms=20.068 all_decode_ms=147.764 max_main_queue_gap_ms=147.797 pulses=2
sample=2 cold_thumbnails=8 first_decode_ms=20.523 all_decode_ms=146.832 max_main_queue_gap_ms=146.863 pulses=1
sample=3 cold_thumbnails=8 first_decode_ms=19.547 all_decode_ms=148.328 max_main_queue_gap_ms=148.371 pulses=2
sample=4 cold_thumbnails=8 first_decode_ms=22.191 all_decode_ms=266.183 max_main_queue_gap_ms=266.221 pulses=2
sample=5 cold_thumbnails=8 first_decode_ms=32.057 all_decode_ms=231.444 max_main_queue_gap_ms=231.480 pulses=1
variant=after
sample=1 cold_thumbnails=8 first_decode_ms=20.369 all_decode_ms=51.226 max_main_queue_gap_ms=6.049 pulses=11
sample=2 cold_thumbnails=8 first_decode_ms=27.755 all_decode_ms=57.932 max_main_queue_gap_ms=6.022 pulses=12
sample=3 cold_thumbnails=8 first_decode_ms=20.700 all_decode_ms=54.064 max_main_queue_gap_ms=5.678 pulses=11
sample=4 cold_thumbnails=8 first_decode_ms=27.653 all_decode_ms=47.685 max_main_queue_gap_ms=6.309 pulses=10
sample=5 cold_thumbnails=8 first_decode_ms=24.267 all_decode_ms=59.818 max_main_queue_gap_ms=6.172 pulses=13
variant=after
sample=1 cold_thumbnails=8 first_decode_ms=29.584 all_decode_ms=70.114 max_main_queue_gap_ms=5.485 pulses=15
sample=2 cold_thumbnails=8 first_decode_ms=39.178 all_decode_ms=80.707 max_main_queue_gap_ms=6.913 pulses=17
sample=3 cold_thumbnails=8 first_decode_ms=33.965 all_decode_ms=82.314 max_main_queue_gap_ms=6.418 pulses=17
sample=4 cold_thumbnails=8 first_decode_ms=31.678 all_decode_ms=73.755 max_main_queue_gap_ms=6.023 pulses=15
sample=5 cold_thumbnails=8 first_decode_ms=38.515 all_decode_ms=82.982 max_main_queue_gap_ms=7.629 pulses=17
variant=before
sample=1 cold_thumbnails=8 first_decode_ms=34.420 all_decode_ms=240.315 max_main_queue_gap_ms=240.365 pulses=1
sample=2 cold_thumbnails=8 first_decode_ms=34.514 all_decode_ms=231.359 max_main_queue_gap_ms=231.397 pulses=1
sample=3 cold_thumbnails=8 first_decode_ms=31.623 all_decode_ms=227.415 max_main_queue_gap_ms=227.457 pulses=1
sample=4 cold_thumbnails=8 first_decode_ms=32.172 all_decode_ms=264.538 max_main_queue_gap_ms=264.586 pulses=1
sample=5 cold_thumbnails=8 first_decode_ms=37.010 all_decode_ms=248.954 max_main_queue_gap_ms=249.005 pulses=2
```

### Повторить проверку кэша без запуска приложения

Из корня репозитория на Mac с уже установленным Swift. Команды только
читают названные версии файлов из Git и собирают во временный каталог.
Два проектных импорта старого файла удаляются для автономной сборки;
декодер и кэш остаются без правок. Новый файл компилируется с оригинальной
обёрткой `AppImageSendableBox`.

```bash
set -e
scratch="$(mktemp -d /private/tmp/mycoder-p03.XXXXXXXX)"
source=myCoder/Sources/ServicesLayer
old=bdb4e9eaa64345612f8ac775623bbe94ead37f79
new=9de36e627e5e036ce872c87042602df53052b8a9
probe=docs/audit/fixtures/P03ThumbnailDecodeBenchmark.swift

git show "$old:$source/ChatBase64ImageCache.swift" > "$scratch/BeforeOriginal.swift"
sed '/^import MyCoderCore$/d; /^import MyCoderStorage$/d' \
  "$scratch/BeforeOriginal.swift" > "$scratch/Before.swift"
git show "$new:$source/ChatBase64ImageCache.swift" > "$scratch/After.swift"
git show "$new:$source/ChatThumbnailCache.swift" > "$scratch/ThumbnailOriginal.swift"
{
  printf 'import AppKit\n'
  awk '/^package struct AppImageSendableBox:/{copy=1}
       copy {print}
       copy && /^}/{exit}' "$scratch/ThumbnailOriginal.swift"
} > "$scratch/Sendable.swift"

swiftc -O -swift-version 6 -warnings-as-errors -package-name MyCoderThumbProbe \
  -module-cache-path "$scratch/module-cache" \
  "$scratch/Before.swift" "$probe" -o "$scratch/before"
swiftc -O -swift-version 6 -warnings-as-errors -package-name MyCoderThumbProbe \
  -module-cache-path "$scratch/module-cache" -D AFTER \
  "$scratch/After.swift" "$scratch/Sendable.swift" "$probe" -o "$scratch/after"

for variant in before after after before; do
  printf 'variant=%s\n' "$variant"
  "$scratch/$variant"
done
```

### Два теста интерфейса

Оба теста по умолчанию выключены. Использовать только **существующую
отдельную учётную запись macOS для испытаний** и временную копию проекта.
`NativeMountedQATestHost` проверяет действительного пользователя,
домашний каталог и временный каталог. Подмена `HOME` обычного логина
не считается изоляцией. Не ослаблять проверку ради замеров.

В подготовленной тестовой сессии запустить отдельно:

```bash
MYCODER_QA_HISTORY_FIRST_FRAME=1 swift test --disable-automatic-resolution \
  --filter NativeLocalHistoryFirstFrameProbeTests
MYCODER_QA_NATIVE_P03=1 swift test --disable-automatic-resolution \
  --filter EmbeddedThumbnailResponsivenessTests
```

Для P03 использовать один и тот же тест и его проверку изоляции в копиях на
`bdb4e9eaa64345612f8ac775623bbe94ead37f79` (исходное состояние) и на
`9de36e627e5e036ce872c87042602df53052b8a9`. Это нативное чтение
изображения из смонтированного `TappableChatImage`: тест требует увидеть
оба цвета, а не просто успешную раскладку. Повторять по отдельности,
сравнивать первый доступный снимок и разрыв таймера, не смешивать их
со временем готовности картинки внутри кэша. Аналогично P01 эти два
варианта интерфейса не запускались; проверена только компиляция тестов.
