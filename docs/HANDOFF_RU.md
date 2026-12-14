# DDOptimizer — актуальная передача разработки (14.12.2026)

**Роль нового чата: разработчик.** Репозиторий `Sir-Modak/DDOptimizer`, рабочая ветка `experiment/static-texture-memory`. Продолжать с её фактического HEAD, не с main, старой codex-ветки или нового проекта. Источник требований — [AGENTS.md](../AGENTS.md) и [активное TEX-PROD §0](CHAT_DEVELOPER_TASK_TEX_PROD_RU.md). Этот checkpoint заменяет прежнюю устаревшую передачу от 03.12; её история доступна в commit `59bbbb6c8045ecaa81d7c95ea837dadaa6f5ce84`. Последние явные указания владельца имеют приоритет. Никаких Codex, локальных LLM, платных средств или новых раннеров. Не переносить владельцу длинные отчёты и не требовать ручной отладки.

## 1. Что уже сделано и что осталось

- Публичная и принятая `v0.2.5` → `911c3175299cb5e7e6c36a37a3487520b9d4172d`. Stable branch `fix/ddoptimizer-0.2.5-user-facing-status` → `785c8b3fab8aad32af9a8fc69f4e25ea767c7360`. Core SHA256 015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22. [Финальная приёмка](CURATOR_AUDIT_0_2_5_USER_STATUS_RU.md). Сохранять существующие пять функций; не пересобирать принятую версию.
- TEX-V1 PoC принят на восьми штатных RGB24 backgrounds. [Приёмка](TEX_V1_REPORT_RU.md), run 49163113361. Logical 351.487 MiB; matched delta −287.492 MiB Private / −297.465 MiB WS. Механизм доказан. Не повторять одиночный PoC, групповой PoC или старые P5.1/P5.2 audits.
- TEX-PROD 0.2.6: runtime build `de58776cadbddcd5d9785df16603ecc4303d1c69`, функциональная QA `7caa2f714860ef045e94a5e9688c84463ced0961`. Build 49169340733, 78 fixtures, clean install/uninstall и upgrade fixture PASS. [Актуальный отчёт с первичными receipts](TEX_PROD_REPORT_RU.md). Actual release 8/8, 6/6 status enabled, 5/5 disabled, GPU hashes, native preview/drag/inspector, alpha, transition, restart/rollback 0.2.5 подтверждены. Save/reopen и native source refresh/replacement/duplicate не подтверждены. **Эффективность runtime не принята**: 7691.793 vs 4844.746 Private MiB и 2656.078 vs 2216.590 WS MiB после readback/GC, arms несопоставимы; enabled plateau timeout. Не заявлять, что причина уже найдена. 
- Единственная активная работа: TEX-PROD §0 (коммит задания `59bbbb6c8045ecaa81d7c95ea837dadaa6f5ce84`). Локализовать аномалию, исправить её, подтвердить чистый пользовательский выигрыш коротким matched A/B без тяжёлого observer, оценить расширение на уже проверенные stock backgrounds и закрыть применимые оставшиеся регрессии. Цель порядка 300 MiB реальной экономии WS или больше при полезном расширении, не подгонять тест. Не снимать release gate по одним fixtures/старому PoC.
- CAT-V1 закрыт в `catalog/virtualization-prototype` (b6a6c665...), CPU 0.3.0/C6-F закрыт STOP в `cpu/ddoptimizer-0.3.0`. Не возобновлять, не начинать общий scheduler, video/RT rewrite и другие направления. P2 native external import/isolation guard остаётся. Не обходить. 

## 2. Где продолжать, без восстановления инфраструктуры

Основной Windows x64, интерактивный не elevated runner `ddoptimizer`. Единственный допустимый хост для новых подготовительных TEX-PROD проверок — DESKTOP-CR6BKMP. Unity 6000.3.6f1, Steam build 26266074, game SHA A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A. Hash игры — маркер QA, не глобальная пользовательская блокировка совместимости. 

| Что | Источник / доступ |
|---|---|
| Product patch, guards, eight portable stock identities | `src/StaticTexturePatch.cs`, `src/StaticTexturePolicy.cs`, `src/DDOptimizer.cs` |
| Build, package, fixtures | `scripts/Build.ps1`, `tests/Windows-TexProdBuild.ps1`, `tests/StaticTextureFixture.cs`, existing installer/manager |
| Product observer, launcher/rollback | `tests/TexProdProbe.cs`, `tests/Windows-TexProdAcceptance.ps1`, `tests/Windows-TexProdArm.ps1`, `.github/workflows/ddoptimizer-tex-v1.yml` |
| Accepted PoC source / measurement pattern | `tests/TexV1Probe.cs`, `tests/TexV1Policy.cs`, plateau correction 49163113361, native PSAPI |
| Local benchmark files | `%LOCALAPPDATA%/DDOptimizer/BenchmarkAssets/reference-story/reference.ddstory` and `workload.json`, `tools/benchmark/fixed-workload.json`; see AGENTS hashes |
| Stock provenance / extra candidate records | `[IO.Path]::GetTempPath()` + `ddoptimizer-tex-stock-49158654665/stock.tsv`, SHA256 873F6A347189B0A0E5CA25F9FF39C71ED92C425A85FB321BDE9B996ACB2548B7; 15 candidates / 12 bounded records, not all runtime-eligible |
| Frozen eight assets | same temp root + `ddoptimizer-tex-prepared-49163052981/group.tsv`, SHA256 60B0F2B03151D81299D2D46C5271A37FABE69CBC8742E4D33A726AF01415DBC8 |
| Existing built candidate | same temp root + `ddoptimizer-tex-prod-49169340733`; exact runtime hash and package in TEX_PROD_REPORT_RU.md |
| Old QA preparation | same temp root + `ddoptimizer-tex-prod-qa-49171244115`; historical receipt, not authorization or reusable live pin after regenerated journal |

Local paths above are derived from existing scripts; current local presence not rechecked during transfer. If temporary outputs no longer exist, recover from existing package artifact (retention seven days) or reproduce with existing scripts and verified source revisions, not from scratch. Source stock file can be reconstructed by narrowly rerunning existing `Windows-TexV1Stock.ps1` with provenance guards only if it is actually missing. Verify hashes before reuse. No upload of personal asset paths, raw manifests, keys or campaign data. Do not copy entire logs to GitHub. All required code and reproducibility instructions are in Git; logs and run IDs are evidence links, not dependencies on the former chat's memory.

## 3. Why memory matters and what not to re-investigate

Владелец хочет снизить фактическое потребление RAM на слабом ноутбуке, где наблюдалось около 3.8 GB при пяти активных оптимизациях. Старые обезличенные данные сравнительного Runtime Attribution (13.12) дают технический ориентир, не новое поручение: Intel UHD / ~12 GiB vs RTX 4060 / ~32 GiB; обе Unity/D3D11. Stable WS 3919.8 vs 1925.8 MiB, Private 3982.9 vs 4484.5, GPU Shared 1872.2 vs 315.6, Unity Allocated 899.5 vs 921.5. Уже перед Story.FromDataClass WS 3521.2 vs 1742.8 MiB. Большая часть различия наблюдалась до этой границы; карты/размеры камер не полностью сопоставимы. Не утверждать причинность GPU/WS, не складывать GPU Shared с WS. 15 крупных RGB24 (~522.6 MiB logical) присутствовали на каждой машине; это другой набор и не гарантированный выигрыш. Ранее сценовые маски/RT и видеопути не дали подтверждённого нового безопасного резерва. TEX-V1 позднее подтвердил конкретный stock mechanism и частичный резерв, не решение всей разницы. **Не требовать нового сбора на втором ноутбуке, включения SessionMonitor, Codex или повторения старых измерений.** 
   
## 4. Как работать дальше

Прочитать AGENTS, активное ТЗ §0 и итоговые разделы отчётов. Сверить текущий HEAD, не откатывать более свежую работу. Безопасную диагностику, реализацию, build, fixtures и dry-run выполнять самостоятельно. Реальный новый live launch/замена DLL/config — один конкретный допуск владельца на подготовленную последовательность, если он ещё не получен для неё; старые допуски не переносятся автоматически. Запускать только owned scratch и точно восстанавливать 0.2.5; без forced focus/кликов, личных данных, внешнего импорта или изменения FPS/quality. Не публиковать, не merge, не менять личную установку постоянно. 
   
Сохранить фактический результат, SHA и первичные evidence в этой ветке и `TEX_PROD_REPORT_RU.md`. В ответе владельцу — короткий итог в MiB/%, текущий результат, что ещё не проверено; не выдавать план вместо исполнения. Если требуется независимая приёмка — один короткий handoff куратору по протоколу. Не утверждать, что другой чат автоматически запущен.

Файл запуска нового чата: [START_DEVELOPER_RU.txt](START_DEVELOPER_RU.txt).
