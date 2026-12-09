# DDOptimizer 0.2.5 — user-facing status/version UX hotfix

Дата: 09.12.2026  
Ветка: `fix/ddoptimizer-0.2.5-user-facing-status`  
Статус: ACTIVE — LOCAL/OFFLINE PASS, LIVE PENDING  
Issue: #8

## Дефекты

1. При фактически активных 5/5 оптимизациях runtime badge может показывать:
   `Неизвестная сборка DD: активны только функции, прошедшие адресные проверки.`

   Это внутренний diagnostic distinction, а не полезное пользовательское предупреждение. Установщик при этом может корректно распознавать ту же официальную Steam-копию.

2. Setup/Manager выводит внутренние термины:
   - `verified baseline`;
   - BuildID/SHA256 как часть обычного explanatory UI;
   - `SessionMonitor` / `Diagnostics`;
   - `runtime core 0.2.1`.

3. Пользовательская версия расходится: Setup/Manager 0.2.4, runtime badge 0.2.1.

## Цель

Сделать один понятный пользовательский продукт `DDOptimizer 0.2.5`.

В обычном успешном состоянии пользователь должен видеть только итог, необходимый для принятия решения.

## Runtime UI

- Assembly/BepInPlugin version: `0.2.5`.
- При 5/5:
  `DDOptimizer 0.2.5 — РАБОТАЕТ (5/5)`
- Никакой второй строки про unknown build/baseline/hash.
- VerifiedBaseline и hash/build diagnostics можно сохранять внутри CompatibilityGate/logging.
- Partial/Error/Unsupported по-прежнему должны объяснять конкретную пользовательски значимую проблему.

## Setup/Manager UI

Убрать из обычного пользовательского UI:
- verified baseline / baseline;
- BuildID и SHA256 как explanatory text;
- SessionMonitor / Diagnostics;
- внутреннее деление Setup version vs runtime core version.

Оставить:
- найден ли Dynamic Dungeons Editor;
- установлен ли DDOptimizer;
- можно ли установить/обновить/удалить;
- конкретную ошибку целостности/совместимости, если операция невозможна;
- понятное управление обновлениями.

В dropdown не показывать номер Steam BuildID; достаточно `Steam` / `выбрано вручную`.

## Версия и обновление

Setup/Manager и runtime должны публично иметь версию `0.2.5`.

Runtime действительно пересобирается, поэтому:
- получить новый exact runtime SHA256;
- обновить installer payload pins/journal compatibility;
- поддержать переход с принятого runtime 0.2.1/Setup 0.2.4;
- не менять механику пяти оптимизаций.

## Acceptance

1. Runtime deterministic build PASS.
2. Runtime Assembly/BepIn version = 0.2.5.
3. Diff runtime-механики ограничен версией и user-facing status path; пять optimization patch implementations не меняются.
4. Synthetic lifecycle/compile tests PASS.
5. Differential RealBinding: новый runtime не хуже принятого runtime на одной и той же текущей DD. Если baseline test устарел относительно DD, это должно быть доказано одинаковым результатом baseline/candidate, а не проигнорировано.
6. Installer/Manager 0.2.5 build/selftest PASS.
7. Installer matrix PASS.
8. Transactional install/update/uninstall/rollback PASS.
9. Upgrade с runtime `B042F4A7...4289` -> 0.2.5 PASS с сохранением cfg.
10. User-facing static audit: обычные Setup strings не содержат `verified baseline`, `SessionMonitor`, `Diagnostics`, `runtime core`, BuildID/SHA explanatory prose.
11. Live DD:
    - 5/5 оптимизаций активны;
    - main menu badge exact `DDOptimizer 0.2.5 — РАБОТАЕТ (5/5)`;
    - badge single-line, без `Неизвестная сборка`;
    - badge скрыт editor/player output и возвращается в main menu;
    - штатный exit;
    - после проверки личная установка восстановлена к исходному состоянию, если live harness выполняет временную установку.
12. Public package `DDOptimizer-0.2.5-GUI-Setup.zip`.
13. Public Manager flow без GitHub token: latest -> manifest -> ZIP -> SHA256 -> extract Setup.
14. После принятия удалить старый пользовательский Release v0.2.4; оставить v0.2.5 единственным публичным Release.
15. README описывает продукт пользовательскими терминами; внутренние test/diagnostic компоненты не рекламируются.

## Текущее evidence

- Product/candidate source: `043d32800df4fea567917c4e0eb3eb7aeaeac88d`.
- Runtime SHA256: `015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22`.
- Setup SHA256: `FFFEF57A60BF17A19C7C0A703696285323EEAE5F22052336D795B65D7DA9956B`.
- Local package SHA256: `943DE584EEFAECF8BA5BB4CDD3E8984068C6EA9AACE691DCAE0A7FD89EA3A30B`.
- Differential RealBinding run `48383484899`: accepted runtime и candidate оба PASS.
- Local-runner run `48391307029`, без `upload-artifact/download-artifact`: deterministic build, synthetic exact user status, static user-facing audit, updater fixtures/TLS, Setup selftest, installer matrix 15/15, clean install/uninstall и public predecessor `B042...4289` → 0.2.5 upgrade PASS.
- Candidate сохранён локально: `%LOCALAPPDATA%\SirModak\DDOptimizer\release-candidates\0.2.5\043d32800df4`.
- Live attempt остановлен на preflight с `Reason=live-editor-active`; `RuntimeUpdated=false`, probe не устанавливался. Это безопасный внешний blocker: личный Dynamic Dungeons Editor был открыт.
- Подготовлен quota-free local live workflow; запускать его только после закрытия DD. Он использует exact локальный candidate и после теста восстанавливает public 0.2.4 runtime.

До live acceptance Release не публиковать.
