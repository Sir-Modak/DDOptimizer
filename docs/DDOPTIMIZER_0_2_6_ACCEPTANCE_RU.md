# DDOptimizer 0.2.6 — приёмка Dynamic Dungeons Editor 1.3

Дата проверки: 21.12.2026. Точная Steam-сборка DD: `27421972`, `Assembly-CSharp.dll` SHA256 `7B9BCAA7AE5C319EBA3B145BA8075C8EEC05D8411936C1944EE87D66120771BD`, Unity `6000.3.6f1`. Runtime DDOptimizer SHA256: `2E41D3C77C05570A7A4845C85D7DC0D3836A4F2E8E7B8E2F9AE31E43CFF2420B`.

## Практическая проверка

- Один временный owned copy эталонной кампании: 845 catalog-элементов, 675 video и 124 image.
- Catalog: обе секции раскрыты нативным `CollapsibleHeader`, два цикла scroll-offscreen-release-return; результат `1 1 1`.
- Static window: 3 ассета, 60+ секунд, camera render и view identity проверены.
- Animated window: 11 объектов, 8 активных видео, 60+ секунд; render, playback и view identity проверены.
- Recovery window: возврат к 3 static-ассетам, 60+ секунд, без накопительных pending.
- Optimized probe: 36 thumbnail starts / 36 completes, 14 evictions, 0 failed, 0 pending, 0 waiting.
- Control arm с отключёнными оптимизациями: 0 starts/completes/evictions; observer и все native-scene проверки прошли.
- Оба запуска завершены штатно через native exit; adapter удалён, DD-процесс отсутствует, временная scratch-кампания очищена.

## Совместимость и диагностика

Добавлены точные guards и observer mapping для DD 1.3 `OpenFileHandler.Load` (`888D7E43632697D471ECA0BC9ADBD301B889E61311132E20EC896DF04DA5B840`). Test adapter выбирает rows по нормализованному пути, раскрывает native catalog header и записывает обезличенный JSONL snapshot: focus, row lifecycle, visibility, generation, lazy state, counters и failure reason.

Focus хранится как отдельный факт; observer не принуждает окно к foreground. CPU окна optimized/control имеют разные focus-состояния и поэтому не используются для причинного вывода. RAM, catalog operations, render, view identity и lifecycle проверялись отдельно.

## Offline regression

- RealBinding DD 1.3: PASS.
- Deterministic runtime build: 2 совпадающих сборки.
- Synthetic C#/Harmony transpiler fixture: PASS.
- Research analyzer: PASS, report build `26266074` и `27421972`.
- GUI installer matrix: 15/15 PASS.
- Runtime header-only BepInEx rewrite: PASS; любые реальные изменения setting отклоняются.
- Upgrade от draft runtime `D1B9308…F62E59`: PASS с сохранением конфигурации.
