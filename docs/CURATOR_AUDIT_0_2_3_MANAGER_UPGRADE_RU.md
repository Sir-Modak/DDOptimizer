# DDOptimizer 0.2.3 — финальная кураторская проверка manager-only upgrade hotfix

Дата: 09.12.2026  
Ветка: `fix/ddoptimizer-0.2.3-manager-upgrade`

## Итог

**CURATOR PASS.**

Исправлен ложный блок обновления Setup/Manager поверх уже установленного exact runtime, когда `org.ddoptimizer.core.cfg` после предыдущей установки был изменён пользователем или BepInEx.

Runtime DDOptimizer и пять оптимизаций не менялись.

## Дефект

В публичном Setup 0.2.2 повторная установка поверх уже установленного runtime `B042...4289` могла завершаться сообщением:

`Конфигурация DDOptimizer была изменена после предыдущей операции. Автоматическая замена остановлена.`

Причина: `InstallerEngine` для exact target runtime выбирал `Install-UserPreset.ps1`. Этот путь предназначен для первичной установки/preset apply и применяет byte-exact guard конфигурации.

Для обновления только Setup/Manager это было неверно: cfg и preset transaction вообще не должны изменяться.

## Исправление

В 0.2.3 существующая установка переводится на existing-install path, если есть install journal и:
- установлен exact target runtime; либо
- установлен известный predecessor.

Используется `Update-UserPreset.ps1`.

Если exact target runtime уже установлен, этот скрипт:
- валидирует install journal;
- проверяет runtime hash;
- проверяет pinned loader;
- возвращается без изменения cfg;
- не пере-применяет preset;
- не меняет preset transaction.

После этого Setup обновляет Manager/Windows registration.

Setup/Manager version: `0.2.3`.

Runtime core остаётся exact 0.2.1:

`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

TLS 1.2 fix из 0.2.2 сохранён.

## Проверка кандидата

Точный source revision проверенного кандидата:

`71a04deb5a7e9e5ed3a93828e2ccb2ba21c83e74`

Validation run:

`48240097258` — **success**

Artifact:

`16253962745 / DDOptimizer-0.2.3-Manager-Hotfix-Candidate`

Artifact digest:

`sha256:20709ef0a06da13b6b96731133f32f9a2acad5905030947f0a896162afe32794`

Machine-readable receipt:
- frozenRuntime: true;
- sourceFixtures: PASS;
- explicitNetworkPolicy: PASS;
- tls12Live: PASS;
- setupSelfTest: PASS;
- installerMatrix: PASS;
- transactionalRegression: PASS;
- managerConfigPreservation: PASS;
- liveDD: NOT TESTED / NOT REQUIRED: runtime byte-identical.

Специальный regression:
1. устанавливается exact target runtime;
2. cfg намеренно изменяется после установки;
3. Setup запускается повторно;
4. повторная установка завершается успешно;
5. runtime SHA256 не меняется;
6. cfg SHA256 до/после manager-only update совпадает.

Первый validation run `48239985131` завершился failure только потому, что старый `TlsLiveProbe.cs` был жёстко привязан к `v0.2.1`, тогда как public latest уже был `v0.2.2`. HTTPS-запрос при этом проходил. Probe сделан version-agnostic, после чего полный validation `48240097258` прошёл.

## Пакет

`DDOptimizer-0.2.3-GUI-Setup.zip`

SHA256:

`4D47F0A0A560B35490FCAC38413F7C11D923F5A1605BBC4B42593A6FF88451E3`

Setup EXE SHA256:

`8F32600610E59ECFD9C408E60073B4C9AD8BCFE9F5AE331749F44D202EE80B4D`

Embedded runtime SHA256:

`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

## GitHub Release

Публичный Release:
- tag: `v0.2.3`;
- release id: `474748182`;
- target: `71a04deb5a7e9e5ed3a93828e2ccb2ba21c83e74`;
- draft: false;
- prerelease: false.

Assets:
- `DDOptimizer-0.2.3-GUI-Setup.zip`;
- `ddoptimizer-update.json`;
- checksum text asset.

Release package digest совпадает с проверенным candidate:
`sha256:4d47f0a0a560b35490fcac38413f7c11d923f5a1605bbc4b42593a6ff88451e3`.

## Публичный updater channel

После публикации выполнена отдельная проверка **реальным кодом Manager 0.2.3**:

- run `48240522709`;
- conclusion: `success`;
- полный путь: `latest -> manifest -> ZIP -> SHA256 -> extract Setup`;
- скачанный Setup дополнительно проверен как FileVersion `0.2.3.0`.

GitHub token в пользовательском transport не используется.

## Публичные Actions-логи

После приёмки удалены только логи post-public self-hosted Windows runs, чтобы не оставлять наружу локальные пути/данные runner. Workflow runs и artifacts сохранены. Cleanup run `48240749568` — success.

## Решение

**DDOptimizer 0.2.3 — CURATOR PASS.**

0.2.3 является текущим публичным Setup/Manager release. Runtime core остаётся принятым 0.2.1.

Пользователи 0.2.1/0.2.2 могут установить 0.2.3 прямо поверх существующей установки. Предварительное удаление не требуется.
