# DDOptimizer 0.2.1 — финальная кураторская проверка compatibility/installer

Дата финализации: 09.12.2026  
Роль: куратор  
Ветка: `release/ddoptimizer-0.2.1-status`

## Итог

**Curator acceptance: PASS.**

DDOptimizer 0.2.1 в объёме активного ТЗ `docs/CHAT_DEVELOPER_TASK_0_2_1_COMPAT_INSTALLER_RU.md` подтверждён как рабочий пользовательский кандидат. Прежний verdict `Release/user acceptance gate: BLOCKED` снят после успешного live acceptance на пользовательской Dynamic Dungeons Editor.

Это решение **не является** разрешением на merge, tag/release, изменение default branch или постоянную замену личной установки владельца. Эти действия остаются отдельными решениями владельца.

## Зафиксированная продуктовая точка

Финальный продуктовый source revision:

`e651cd79cd5a2e0ef977f49c4df68a9c36a6832c`

Финальный product CI:

- workflow run `48122746191`;
- job `status_release`;
- conclusion: `success`.

Точный runtime:

`DDOptimizer.dll` SHA256  
`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

Финальный live-проверенный installer artifact:

- artifact `16195603027 / DDOptimizer-0.2.1-GUI-Setup`;
- artifact digest `sha256:1b9ae9ec5950e4d4631375f4646a792f1d8f41c518579e979a6f6c1882135511`;
- user ZIP SHA256 `6BC58CF61A9A41CF9D6CAB16594FC548DF9425D772B74A87637D25029370BCCA`;
- `DDOptimizer-Setup.exe` SHA256 `1832111A0626C6C1D340847AEC7859EEC29AF05BDE69C9813FFBA7602272F3B3`.

После `e651cd79...` продуктовые `src/`, `installer/` и `scripts/` не изменялись. Последующие коммиты касались acceptance harness, workflow, diagnostics/evidence и статуса проекта.

## Что независимо проверено куратором

### 1. Новая модель совместимости

По фактическому diff и исходникам подтверждено:

- глобальная блокировка runtime по SHA256 чужих DD/Unity DLL снята;
- Steam BuildID и hashes чужих файлов используются как диагностика/verified baseline, а не как универсальный запрет;
- installer допускает структурно валидную Steam/non-Steam копию DD;
- строгая integrity-проверка сохранена для собственных поставляемых DDOptimizer/BepInEx/Harmony/payload;
- оригинальные DD/Unity DLL не заменяются;
- адресные guards конкретных оптимизаций сохранены;
- сторонний BepInEx plugin сам по себе не является глобальной причиной отказа.

### 2. Status badge

Подтверждено по исходникам и live-run:

- badge привязан к фактическому `DynamicDungeons.MainMenu.CampaignLoader`;
- неизвестное/неоднозначное состояние fail-closed;
- foreground/title marker не используются как признак main menu;
- primary-display filter сохранён.

### 3. Installer/rollback

Финальный product CI подтверждает targeted installer matrix, integrity checks, upgrade/uninstall E2E и отсутствие побочного изменения реальной Windows registration/manager.

### 4. Foundation обновлений

Подтверждена только заложенная архитектурная основа:

- GitHub Releases source model;
- direct URL source model;
- manifest parser;
- HTTPS/package SHA256 verification;
- explicit request policy;
- prerelease opt-in model;
- обычный runtime не зависит от сети.

Полноценный сетевой updater не включён и не заявляется реализованным.

## Live acceptance — первичное доказательство

Финальный live-run:

- workflow `48125931084`;
- job `status_live_acceptance`;
- conclusion: `success`;
- harness revision `37299c24afbeced72f33d1582b52f5943cba4e0b`;
- evidence artifact `16197487956 / DDOptimizer-0.2.1-Live-Acceptance`;
- artifact digest `sha256:957e0990daa6a055edaa28ebef347ec7435f4e144a54f184108028c3c7e16985`.

Куратор независимо прочитал `live-acceptance.json` из artifact. Фактически зафиксировано:

- `Status = pass`;
- `ProofComplete = true`;
- переход runtime `7ACC140845D4C52BA750E5ADFAA8A1590445780D175A4086D29CE5219A75B811 -> B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`;
- `SetupExitCode = 0`;
- `Features = "1 1 1 1 1"`;
- main menu: badge eligible/rendered/active;
- editor: `eligible=0 rendered=0 active=0`;
- player output: `eligible=0 rendered=0 active=0 shown=1`;
- возврат в main menu: badge снова eligible/rendered/active;
- `ExitCode = 0`;
- `ConfigUnchanged = true`;
- preset transaction не изменён;
- acceptance probe установлен и затем удалён;
- rollback: `restored-original-0.2.1`.

Тем самым два исходных пользовательских дефекта закрыты практическим proof: новая 0.2.1 реально активирует 5/5 оптимизаций и badge не остаётся вне главного меню.

## Post-live verification

Независимая read-only проверка:

- workflow `48126309891`;
- job `status_lifecycle_diag`;
- conclusion: `success`;
- artifact `16196248260 / DDOptimizer-0.2.1-Lifecycle-Expanded`;
- artifact digest `sha256:1b63978c7e4169b84d92b743329dd5556296ba92c623a636bdba6225e66aaeff`.

Куратор независимо прочитал JSON artifact. `InstalledState` подтверждает:

- установленный predecessor SHA256 `7ACC140845D4C52BA750E5ADFAA8A1590445780D175A4086D29CE5219A75B811`;
- journal существует и валиден;
- journal указывает тот же predecessor SHA256;
- `JournalOwnsLoader = true`;
- `LoaderState = Pinned`;
- `OtherExtensions = false`;
- deployment lock отсутствует;
- `EditorProcessCount = 0`;
- временный scenario probe отсутствует;
- config/preset transaction hashes соответствуют состоянию после rollback.

Следовательно live acceptance не оставил тестовую 0.2.1 или probe как постоянное изменение личной установки.

## Acceptance по активному ТЗ

1. Build/compile — PASS.
2. Известная Steam-папка — PASS fixture/E2E.
3. Структурно валидная non-Steam копия — PASS fixture/E2E.
4. Иной BuildID/hash чужой DD не блокирует сам по себе — PASS.
5. Невалидная/неполная DD отклоняется — PASS.
6. Повреждённый собственный payload/BepInEx отклоняется — PASS.
7. Runtime bindings — PASS.
8. Пять оптимизаций в работающем DD — **PASS live**.
9. Изоляция несовместимой thumbnail-группы — PASS targeted policy/fixture.
10. `menu -> editor -> player output -> menu` — **PASS live**.
11. Badge не протекает из main menu — **PASS live для Active; общий gate для Partial/Error/Unsupported подтверждён source/policy tests**.
12. Uninstall/rollback ownership — PASS fixture/E2E + live rollback.
13. Update-source foundation — PASS unit/offline.

## Остаточные ограничения

Они не блокируют текущий PASS:

- live-сессия имела `Display.displays.Length = 1`; реальное отдельное native окно `Dynamic Dungeon Player` было открыто, но физический Unity `displayIndex > 0` на multi-monitor конфигурации отдельно не воспроизводился. Secondary-display suppression подтверждён кодом/unit policy.
- состояния `Unsupported/Partial/Error` отдельно не форсировались live; они проходят через тот же menu gate и покрыты source/policy tests.
- историческая точная причина старого сообщения `UnityEngine.CoreModule.dll изменён` не воспроизведена. Это больше не блокирующий риск, поскольку глобальный foreign-DLL hash gate удалён по новой модели совместимости.
- совместимость с произвольными будущими сборками DD не гарантируется: адресный patch guard может корректно отключить несовместимую оптимизацию.

## Кураторское решение

**DDOptimizer 0.2.1 — CURATOR PASS в объёме активного ТЗ.**

Активная разработка этого исправления завершена. 0.2.0 сохраняется как предыдущая стабильная rollback-точка до отдельного решения владельца о постоянной установке/публикации 0.2.1.

Без отдельного решения владельца не выполнять:

- merge;
- tag/GitHub Release;
- изменение default branch;
- постоянную замену личной установки;
- дальнейшее расширение updater;
- возобновление CPU-ветки в рамках этого задания.
