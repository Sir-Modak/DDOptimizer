# DDOptimizer 0.2.5 — user-facing status/version UX hotfix

Дата: 09.12.2026  
Ветка: `fix/ddoptimizer-0.2.5-user-facing-status`  
Статус: COMPLETED — CURATOR PASS / RELEASED  
Issue: #8

> Финальная приёмка: `docs/CURATOR_AUDIT_0_2_5_USER_STATUS_RU.md`. Local validation `48400525039` — PASS; publication/final public Manager validation `48437365545` — PASS; Release `v0.2.5` опубликован; старый публичный `v0.2.4` удалён. Новых действий по этому ТЗ без отдельного поручения не выполнять.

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

- Final local-runner run: `48400525039` — **success**.
- Runtime SHA256: `015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22`.
- Setup SHA256: `7F7E992FE5ACF2F5F591138BC969BBAD6C1688B6251AC470CE5CD2CD2C483918`.
- Local package SHA256: `1BEC0B5E9EE0E7D96F4131320C35943E296E4F3482CF81B9AD76E3818355E922`.
- Candidate: `%LOCALAPPDATA%\SirModak\DDOptimizer\release-candidates\0.2.5\911c3175299c`.
- PASS: synthetic exact user status, user-facing source audit, updater fixtures/TLS, Setup selftest.
- PASS: preset runtime-version header apply/restore; реальное изменение настройки по-прежнему отвергается.
- PASS: installer matrix 15/15.
- PASS: clean install/uninstall и public predecessor `B042...4289` → 0.2.5 upgrade.
- PASS: live DD — features `1 1 1 1 1`; exact badge `DDOptimizer 0.2.5 — РАБОТАЕТ (5/5)`; badge скрыт в editor/player output и возвращается в main menu; normal exit.
- PASS: rollback после live к public 0.2.4 runtime и исходной конфигурации.
- GitHub Actions artifacts не использовались; сборка/проверки выполнялись на локальном Windows runner.

Release `v0.2.5` опубликован и является единственным публичным пользовательским Release.
