# DDOptimizer 0.2.1 — кураторская проверка compatibility/installer

Дата: 08.12.2026  
Роль: куратор  
Ветка: `release/ddoptimizer-0.2.1-status`

## Проверенная база

- HEAD после реализации разработчика: `af96b83742a1f6cea66c3e95e0efb0f4d621c12f`.
- Точный source HEAD, на котором выполнен финальный CI: `95b4f2446c278c2898913454a9b826990425fc6e`.
- Между tested source HEAD и текущим HEAD только два evidence-документа; runtime/installer code после тестированного SHA не менялся.
- Финальный Windows validation: run `48105507299`, conclusion `success`.

## Независимая проверка diff

От постановочного HEAD `605a792f0da4829413971622a5467bcdd6df2ba8` ветка ушла вперёд на 43 коммита.

Проверено по фактическому diff и исходникам:

1. `CompatibilityGate` больше не блокирует runtime по SHA256 DD/Unity DLL или Steam BuildID. Эти признаки используются только для `VerifiedBaseline`.
2. Строгий runtime gate оставлен для поставляемых DDOptimizer версий BepInEx/Harmony.
3. Installer/backend перешли от точного BuildID/game hash к структурному распознаванию DD; Steam остаётся одним из способов обнаружения.
4. Замороженные cores `ThumbnailPatch.cs`, `CatalogTexturePatch.cs`, `CatalogLayoutPatch.cs` разработчик не изменял.
5. Добавлен fallback plan для минимальной изоляции несовместимой thumbnail-группы.
6. Status overlay больше не использует foreground/title marker и получает отдельный `mainMenu` gate.
7. `MainMenuGate` привязан к фактическому типу `DynamicDungeons.MainMenu.CampaignLoader`; неизвестное/неоднозначное состояние скрывает badge.
8. Добавлена offline foundation update source: GitHub Releases/direct manifest, HTTPS/package hash, explicit request; сетевой updater в runtime не включён.
9. Installer/rollback/payload integrity покрыты targeted fixtures/E2E; CI зелёный.

## Что НЕ доказано

Ключевой остаточный риск — практический runtime:

- новый `DDOptimizer 0.2.1` ещё не загружался в работающем DD в финальном acceptance;
- фактическая активация всех пяти оптимизаций новой DLL — NOT TESTED;
- фактический UI lifecycle `main menu -> editor -> playback/secondary -> main menu` — NOT TESTED;
- визуальные состояния Partial/Error/Unsupported — NOT TESTED;
- историческая причина конкретного пользовательского `UnityEngine.CoreModule.dll изменён` не воспроизведена, хотя глобальная архитектурная причина ложной блокировки устранена.

Unit/fixture/metadata проверки не заменяют эти пункты.

## Кураторское решение

**Implementation gate: PASS с оговоркой. Release/user acceptance gate: BLOCKED.**

Следующий шаг — один контролируемый практический прогон именно собранного автономного пакета 0.2.1 на пользовательской DD:
1. install/update с сохранением rollback;
2. запуск DD;
3. в main menu проверить badge и состояние оптимизаций;
4. перейти editor/workspace -> playback/player output -> вернуться menu; badge должен отсутствовать вне menu;
5. собрать штатный диагностический evidence;
6. после результата либо принять 0.2.1, либо выдать адресное исправление.

Этот прогон требует отдельного явного допуска владельца на изменение его установленной копии и запуск сценария. До него не merge/tag/release и не объявлять 0.2.1 принятой.
