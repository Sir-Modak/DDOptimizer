# DDOptimizer 0.2.2 — финальная кураторская проверка TLS hotfix

Дата: 09.12.2026  
Ветка: `fix/ddoptimizer-0.2.2-tls`

## Итог

**CURATOR PASS.**

Дефект публичного Manager 0.2.1 с `SecureChannelFailure` воспроизведён, причина подтверждена и исправлена installer-only патчем 0.2.2.

Runtime DDOptimizer и пять оптимизаций не изменялись.

## Исходный дефект

Публичный 0.2.1 использовал .NET Framework `HttpWebRequest` без явного TLS 1.2.

На целевом Windows self-hosted runner это воспроизводилось реальным запросом к публичному GitHub Releases API:

- baseline run `48199707923`;
- результат: `SecureChannelFailure`;
- вложенная ошибка: «Не удалось создать защищенный канал SSL/TLS».

## Исправление

В `installer/UpdateSource.cs` HTTPS updater перед запросом явно выбирает TLS 1.2:

`ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072`

Штатная проверка сертификатов не отключена. Certificate-validation callback/bypass не добавлялся.

Setup/Manager version: `0.2.2`.

Runtime core остаётся 0.2.1, SHA256:

`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

## Проверка кандидата

Точный product source revision проверенного кандидата:

`5fbe67d61c39208602844df2ad8e21b7ba1ce920`

Validation run:

`48200063095` — **success**

Artifact:

`16234984401 / DDOptimizer-0.2.2-TLS-Hotfix-Candidate`

Artifact digest:

`sha256:9135543dad9c2b04537f382215f7043ae383da4637af420899e23e736d47fb37`

Проверено:
- frozen runtime/source guard — PASS;
- updater source fixtures — PASS;
- explicit-only network policy — PASS;
- реальный TLS 1.2 GitHub probe — PASS;
- Setup compile/selftest — PASS;
- installer compatibility matrix — PASS;
- transactional installer E2E/rollback — PASS;
- live DD — повторно не требовался, runtime byte-identical.

## Пакет

Публичный пользовательский пакет:

`DDOptimizer-0.2.2-GUI-Setup.zip`

SHA256:

`89678E1278EB2265BE600FF33A6B9EEDE9ABA25A6A66BFCFB7D326287AD8EFF1`

Setup EXE SHA256:

`566D5449B31C346FB17499B1F9B3D0A982DD0ED13052B339795C1F29CD8AC2BB`

BepInEx archive SHA256:

`F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7`

## GitHub Release

Создан публичный Release:

- tag: `v0.2.2`;
- release id: `474533137`;
- target: `5fbe67d61c39208602844df2ad8e21b7ba1ce920`;
- draft: false;
- prerelease: false.

Assets:
- `DDOptimizer-0.2.2-GUI-Setup.zip`;
- `ddoptimizer-update.json`;
- checksum text asset.

Manifest:
- version `0.2.2`;
- package SHA256 совпадает с проверенным candidate;
- minimumInstallerVersion `0.2.1`;
- recommendedInstallerVersion `0.2.2`.

Это позволяет автоматически обновиться тем установкам 0.2.1, где системный TLS и раньше случайно позволял подключиться. Установки 0.2.1, которые получают `SecureChannelFailure`, требуют один ручной запуск Setup 0.2.2.

## Публичный канал

Первый publication run `48200554526` создал Release успешно, но мгновенная curl-проверка asset сразу после публикации получила HTTP 403. Поэтому весь workflow формально завершился failure.

Этот 403 не принят как доказательство исправности или неисправности продукта.

После публикации выполнена отдельная проверка **реальным кодом Manager 0.2.2**, без GitHub token и без установки в DD:

- run `48200698071`;
- conclusion: `success`;
- `PUBLIC_0_2_2_MANAGER_FLOW=PASS`.

Проверка выполнила полный путь:
1. запрос `/releases/latest`;
2. выбор `ddoptimizer-update.json`;
3. parsing/version policy;
4. скачивание публичного ZIP;
5. SHA256 validation;
6. безопасное извлечение Setup.

Таким образом пользовательский GitHub updater channel подтверждён фактическим кодом Manager.

## Решение

**DDOptimizer 0.2.2 — CURATOR PASS.**

0.2.2 является текущим публичным installer/manager release. Runtime core остаётся принятым 0.2.1.

Новых функциональных работ этим hotfix не открывается.
