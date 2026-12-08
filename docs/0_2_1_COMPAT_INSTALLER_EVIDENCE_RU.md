# DDOptimizer 0.2.1 — compatibility/installer evidence

Дата: 08.12.2026  
Задание: `docs/CHAT_DEVELOPER_TASK_0_2_1_COMPAT_INSTALLER_RU.md`  
Рабочая ветка: `release/ddoptimizer-0.2.1-status`  
**Точный tested source HEAD:** `95b4f2446c278c2898913454a9b826990425fc6e`  
Финальный acceptance run: `48105507299`, job `147616026167`, conclusion `success`.

Этот receipt фиксирует результат разработчика. Он не означает принятие релиза владельцем/куратором и не является разрешением на merge/tag/release или замену личной установки.

## Собственные артефакты

- DDOptimizer.dll SHA256: `B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`.
- Runtime artifact: `16187604380`, `DDOptimizer-0.2.1-status-runtime`; outer artifact SHA256 `076619C719BBDED03B7F66710F499C76FD7262C17ACFBF8F8F909C2DC717131C`.
- Installer artifact: `16188098333`, `DDOptimizer-0.2.1-GUI-Setup`; outer artifact SHA256 `3C20464D4989A42EAA4A120AF050A8936BD25ABE5AF31564DE5E4F32B6539DBA`.
- Autonomous user ZIP `DDOptimizer-0.2.1-GUI-Setup.zip` SHA256: `F5C717C66E066384B084CB39F7D835FE0A98981FA5E10B2630C09282D76D56AB`.
- `DDOptimizer-Setup.exe` SHA256: `B646A417C06AB2284B58AA7C8BC9CE0EA255090F2FE799A5DAFEB6B8C7D16C5B`.
- Bundled BepInEx 5.4.23.4 ZIP SHA256: `F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7`.
- User ZIP содержит только `DDOptimizer-Setup.exe`, `BepInEx_win_x64_5.4.23.4.zip`, `README.txt`, `SHA256.txt`; CRC проверен после скачивания artifact.

Rollback source 0.2.0 взят из принятого P7 artifact `16117747410`: пользовательский ZIP SHA256 `9B6E94C732A198F838520F0139C7FD2533BE2757725E041F31371BEACC69585C`, runtime SHA256 `00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36`.

## Что изменено

- Installer/discovery принимает технически распознаваемую DD независимо от Steam layout, BuildID и SHA256 чужих DD/Unity DLL; эти значения остаются диагностикой/verified-baseline marker.
- Runtime global foreign-DLL hash gate удалён. Собственные BepInEx/Harmony hashes остаются fail-closed; оптимизации допускаются существующими адресными type/signature/IL/Harmony guards.
- Наличие стороннего BepInEx plugin/patcher само по себе больше не является глобальным отказом.
- Frozen optimization cores не менялись:
  - `src/ThumbnailPatch.cs` blob `56f8d870453adbff72924a3875c66a2f192b7701`;
  - `src/CatalogTexturePatch.cs` blob `657c8835ee4265046d49b2513ee9a238601ad1dd`;
  - `src/CatalogLayoutPatch.cs` blob `b5dc49d693767a64f683739e4e176747ee522f13`.
- Для thumbnail-группы добавлен минимальный fallback plan: несовместимый decoder/tracking boundary не обязан отключать независимые функции.
- Status badge привязан к фактическому `DynamicDungeons.MainMenu.CampaignLoader`; неизвестное/переходное состояние fail-closed, secondary display отбрасывается, foreground/title-marker не используются.
- Добавлена только foundation будущего updater: GitHub Releases/direct URL source model, manifest parser и SHA256 package verifier. Сетевой updater/автозагрузка не включены.

## Read-only диагностика

Core mismatch diagnostic: run `48098676986`, artifact `16185027737`, SHA256 `868F023BBB7C7A4DBD1F16F78E38C5A77E779E72BC344D177F395CEB3A40CCA7`.

На текущей runner-копии DD все проверенные assemblies загружались из ожидаемых путей. Фактический UnityEngine.CoreModule.dll SHA256 равен прежнему pin `A2FCD98B8E1C9BE221D2B2F3A7089119669D14BA00512A746B27E663EB735467`. Поэтому точная причина ранее наблюдавшегося live `CoreModule changed` **не воспроизведена и не установлена**; глобальный hash gate всё равно удалён согласно новому контракту совместимости.

Menu lifecycle diagnostic: run `48099089001`, artifact `16185521189`, SHA256 `02B49D7FCF639FA57F9A37306F824B7967846D497067DE833A74053A61DC7659`. В Assembly-CSharp подтверждён `DynamicDungeons.MainMenu.CampaignLoader` с instance `Start()`.

## Acceptance

| № | Проверка | Результат | Evidence / ограничение |
|---|---|---|---|
| 1 | Build/compile затронутых компонентов | PASS | reproducible runtime build ×2; installer/fixtures compile; run 48105507299 |
| 2 | Установка в известную Steam-папку | PASS fixture | installer matrix `steam-supported`; личная Steam-установка не менялась |
| 3 | Установка в распознаваемую non-Steam копию | PASS fixture | `nonsteam-supported`, Unicode/spaces |
| 4 | Отличающийся BuildID/hash чужой DLL не блокирует сам по себе | PASS fixture/E2E | wrong build, changed game hash и non-Steam changed hash установились |
| 5 | Неполная/невалидная DD отклоняется | PASS fixture | missing exe / Assembly-CSharp / VideoModule |
| 6 | Повреждённый собственный payload/BepInEx отклоняется | PASS | `STATUS_BEPINEX_TAMPER_REJECTED=PASS`; installer selftest hashes |
| 7 | Фактические runtime bindings | PASS read-only | `STATUS_REAL_BINDINGS=PASS` на фактических DD/Unity metadata; editor не запускался |
| 8 | Пять оптимизаций на поддерживаемой конфигурации | PARTIAL PROOF | frozen cores + RealBinding PASS; принятая 0.2.0 ранее имела live 5/5, но **новая 0.2.1 live activation NOT TESTED** |
| 9 | Несовместимость одной точки изолируется | PASS offline policy | `ThumbnailInstallPlanTests`; **живой сторонний Harmony conflict NOT TESTED** |
| 10 | menu→editor→playback/secondary→menu | PASS policy / **live NOT TESTED** | fail-closed lifecycle fixture + actual controller metadata + primary-display gate; реальный DD transition не запускался |
| 11 | Partial/Error/Unsupported не протекают вне menu | PASS source/policy / **live NOT TESTED** | все состояния проходят через общий `Draw(mainMenu)`; визуальный live proof отсутствует |
| 12 | Uninstall/rollback ownership/config | PASS fixture/E2E | clean, simulated DD update, exact 0.2.0→0.2.1 upgrade/uninstall; config restore |
| 13 | Update-source foundation offline | PASS | parser/source/package-hash/tamper unit fixture; runtime network отсутствует |

Installer matrix: `MATRIX_RESULT=PASS;COUNT=15`.  
E2E: `STATUS_LOCAL_CLEAN_E2E=PASS`, `STATUS_LOCAL_POST_UPDATE_E2E=PASS`, `STATUS_LOCAL_UPGRADE_E2E=PASS`.

## NOT TESTED / не заявлять как PASS

- Фактическая загрузка **нового 0.2.1 runtime** в работающем DD и live-состояние всех пяти оптимизаций.
- Реальный визуальный lifecycle badge `menu → editor/workspace → playback/secondary → menu`.
- Live визуальная проверка Partial/Error/Unsupported.
- Реальный конфликт со сторонним Harmony plugin на конкретной hook-точке.
- Точная историческая причина пользовательского `UnityEngine.CoreModule.dll изменён` — текущая read-only runner-копия mismatch не воспроизвела.

Эти пункты не проверялись, потому что запуск/замена личной DD-установки без отдельного допуска запрещены. Fixture/simulation не выдаются за live runtime proof.

## Ограничения действий

В ходе задания не выполнялись merge, release, tag, изменение default branch или установка 0.2.1 в личную DD. Оригинальные DD/Unity DLL не изменялись и не включались в пользовательский пакет. Стабильная 0.2.0 и CPU-ветка не были целями записи этого задания.

**Результат разработчика:** implementation + targeted acceptance + autonomous installer package готовы для независимой проверки куратора; релиз разработчиком не объявляется принятым.
