# DDOptimizer

Мод для Dynamic Dungeons Editor Windows x64, Steam AppID 1694430, BuildID 26266074 (Unity Mono). Публичный релиз 0.2.0 не принят. Контрольная альфа: [prototype/0.1.0-alpha](prototype/0.1.0-alpha).

## Измеренная база P4

Коммит [5c7a43f](https://github.com/Sir-Modak/DDOptimizer/commit/5c7a43f83cd0333e4062da8c25cb8f9c078a7020), [неизменяемый tag](https://github.com/Sir-Modak/DDOptimizer/tree/p4-measured-2026-12-05), [долговечный исходный архив и отчёт](https://github.com/Sir-Modak/DDOptimizer/blob/757c3dd2d3348d3df8f29401c7bca66258a4c835/baseline/P4-measured.zip) (SHA256 outer 2AE31C5AFB1BFE6E4BE36B9C984B61B4A0FDE98109B347688C742AF2A9C3BAE1). SHA256 runtime C3DF8F3B0C2EFA65D7F8C91FDD75717D661AE5F223BC122E775B056275B87206. [Аудит и фактические цифры](docs/CURATOR_AUDIT_P5_RU.md). P4 принят частично: 2/4 окна, статическая сцена Private −48.91%, Dedicated −39.23%; динамическая Private −42.30%, Dedicated −39.17%, main-camera FPS +24.97%, CPU +1.59% относительных. Одна последовательная пара, не универсальная гарантия. Каталог/recovery, внешний импорт/drag/reimport/save/reopen, пиксельное качество и полный rollback профиля не приняты.

## P5.0 — пользовательский кандидат

[Действующее задание](docs/CHAT_DEVELOPER_TASK_P5_0_RU.md). Предпочтительный явный preset существующей DLL, без trial/control и FPS cap. Не изменяет runtime. [Инструкция пользователя](docs/USER_PRESET_RU.md). Пользовательский ZIP отделён от QA. До фактического подтверждения P5.0 не считать обычный режим принятым. Установщик сохраняет старую конфигурацию при явном выборе, отдельное восстановление не затирает неизвестные изменения. Удаление сохраняет конфиг и логи.

## Разработка

[План и checkpoints](docs/DEVELOPMENT_PLAN_RU.md), [карта R1](docs/research/R1_ARCHITECTURE_RU.md), [протокол эталона](docs/REFERENCE_BENCHMARK_RU.md), [аудит](docs/AUDIT_0.2.0_RU.md). Старые тестовые пакеты не являются пользовательским релизом. Не запускать isolated import на обычном профиле и не повторять P4 без нового задания.

Воспроизведение измеренного runtime: checkout точного измеренного коммита, на соответствующей Windows x64 Steam-установке выполнить scripts/Build.ps1 -VerifyReproducible с закреплёнными архивами зависимостей из scripts/Dependencies.psd1, сверить SHA256 DLL и все входные hashes с исходным build.json. Оригинальные DLL игры не входят в пакет.

## P5.M — автоматический дорелизный мониторинг

[Активное задание](docs/CHAT_DEVELOPER_TASK_PRERELEASE_MONITOR_RU.md) · [Инструкция](docs/USER_PRESET_RU.md). Отдельный пользовательский кандидат с локальным SessionMonitor.Enabled=true, Diagnostics=false, пять прежних hooks без изменений, 10 s JSONL, PDH вне render thread, отдельный Collect CMD и Disable CMD. Измеренный архив P4/P5.0 не заменяется. Статус подтверждать receipt Windows QA; не объявлять выпуск принятым до практической проверки.
