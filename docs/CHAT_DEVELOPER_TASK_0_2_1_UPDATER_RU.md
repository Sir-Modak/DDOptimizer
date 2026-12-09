# DDOptimizer 0.2.1 — полноценный пользовательский updater

Дата: 09.12.2026  
Роль исполнителя: разработчик  
Рабочая ветка: `release/ddoptimizer-0.2.1-updater`  
Базовый HEAD: `26e6e57ff0a2c1c25790e69b5291d84d5e205439`  
Статус: COMPLETED — CURATOR PASS  
Связанное issue: #4

> Финальная приёмка: `docs/CURATOR_AUDIT_0_2_1_UPDATER_RU.md`. Updater source `831f28bf7375f60778122206dabecbbd3b4e2e05`; validation `48168703967`; Release `v0.2.1` publication `48196046599` — PASS. Runtime не изменён. Новых действий по этому ТЗ без отдельного поручения не выполнять. После завершения ТЗ владелец отдельно разрешил сделать репозиторий публичным; public GitHub Releases channel подтверждён без авторизации run `48197468997`.

## 1. Цель

До первой внешней раздачи DDOptimizer довести уже существующую update foundation до нормального пользовательского сценария:

`Проверить обновления -> показать доступную версию -> скачать -> проверить -> установить -> безопасно завершить/откатить при ошибке`.

Главный источник — GitHub Releases репозитория `Sir-Modak/DDOptimizer`. Второй источник — явно заданный direct HTTPS manifest URL.

Никаких фоновых проверок, служб, автозапуска updater и сетевой зависимости обычного runtime.

## 2. Что сохраняется неизменным

Принятая куратором функциональность 0.2.1 не пересматривается.

**Не менять runtime и пять оптимизаций.** Точный `DDOptimizer.dll` должен остаться:

`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

Не менять без доказанной необходимости:
- `src/`;
- patch cores;
- настройки FPS/VSync;
- модель совместимости DD;
- статусный badge;
- игровые/Unity DLL;
- BepInEx/Harmony version/pins.

Это installer/manager/update-delivery этап.

## 3. Пользовательский сценарий

У установленного DDOptimizer должен существовать очевидный способ открыть менеджер обновлений без поиска файлов вручную.

Выбрать самый простой надёжный Windows-механизм из уже существующей установки:
- предпочтительно нормальный `Modify/Change`/manager entry через Windows registration;
- если это ненадёжно на поддерживаемой Windows — минимальный per-user Start Menu entry.

Не создавать лишний tray/background process.

В обычном окне менеджера/установщика добавить:
- текущую версию;
- кнопку `Проверить обновления`;
- состояние проверки;
- если доступна новая стабильная версия — номер версии и краткое описание/ссылку на release notes;
- кнопку `Скачать и установить`;
- понятные ошибки сети/manifest/hash;
- отсутствие обновления должно быть нормальным состоянием, а не ошибкой.

Проверка обновлений выполняется **только по явному действию пользователя**.

## 4. GitHub Releases

Использовать существующий `GitHubReleaseUpdateSource`, но реализовать полный путь получения latest stable release.

Контракт публичного release:
- release не draft;
- prerelease игнорируется по умолчанию;
- prerelease допускается только при явном opt-in, без включения такого opt-in по умолчанию в 0.2.1;
- release содержит asset `ddoptimizer-update.json`;
- manifest указывает точный пользовательский пакет;
- пакет содержит финальный setup и необходимые offline dependencies.

Updater должен:
1. получить metadata release;
2. найти ровно один ожидаемый manifest asset;
3. получить manifest;
4. проверить schema/version;
5. сравнить доступную версию с установленной;
6. при подтверждении пользователя скачать package во временную папку;
7. проверить SHA256;
8. только после этого передать обновление существующему install/update механизму;
9. удалить временные файлы после успеха/ошибки насколько это безопасно.

GitHub API/asset download должен работать без GitHub token для публичного release.

**Важно:** репозиторий сейчас private и Releases отсутствуют. Это не повод создавать release/tag или менять visibility. Реальный внешний GitHub-channel нельзя объявлять live-проверенным до отдельного решения владельца о публичном канале. До этого его parser/transport проверяется fixture/mock/offline контрактом. Direct HTTPS path может использоваться как независимый канал.

## 5. Direct HTTPS source

Существующий `DirectUrlUpdateSource` довести до рабочего сценария с тем же manifest/package contract.

Для удалённых update manifest/package/release-notes:
- разрешать только `https://`;
- обычный `http://` отклонять;
- локальные/file URL не разрешать;
- не обходить certificate validation;
- redirects допустимы только стандартные HTTPS redirects; финальный package URL также HTTPS.

Direct source не должен быть скрытым произвольным URL из конфига runtime. Это явное действие пользователя/manager UI или отдельный поддержанный параметр installer.

## 6. Версии

Сравнение версий не делать строковым.

Поддержать минимум:
- `major.minor.patch`;
- равная версия = обновления нет;
- более старая remote version = не предлагать downgrade;
- prerelease не считать stable update;
- malformed version = безопасный отказ.

Downgrade — только отдельный будущий сценарий, не реализовывать сейчас.

## 7. Установка скачанного обновления

Не писать вторую систему установки.

Скачанный и проверенный пакет должен использовать существующие:
- ownership;
- journal;
- backup;
- config preservation;
- rollback;
- структурную проверку DD;
- проверку собственных payload/BepInEx/Harmony.

Если обновление запускает новый Setup.exe:
- передать/восстановить выбранный текущий DD root без ручного повторного поиска;
- не оставлять два одновременно работающих manager/setup процесса, которые могут менять одну установку;
- текущий manager не должен самоуничтожаться до успешной передачи управления;
- при неудаче пользователь остаётся на предыдущей рабочей версии.

Не требовать запущенного Steam.

## 8. Manifest contract

Сохранить минимальный формат:

```json
{
  "version": "0.2.2",
  "packageUrl": "https://...",
  "packageSHA256": "<64 hex>",
  "minimumInstallerVersion": "0.2.1",
  "recommendedInstallerVersion": "0.2.2",
  "releaseNotes": "https://..."
}
```

Допустимы назад-совместимые дополнительные поля.

Обязательно:
- неизвестные дополнительные поля не ломают старый parser;
- отсутствующий optional field допустим;
- обязательные поля проверяются;
- package SHA256 сверяется до запуска нового installer;
- minimumInstallerVersion реально учитывается: если текущий manager слишком старый для безопасного применения, он должен объяснить это и не запускать обновление вслепую.

## 9. Сеть и приватность

Обычный `DDOptimizer.dll` не обращается в сеть.

Manager не отправляет:
- путь к DD;
- сведения о лицензии/Steam;
- список файлов пользователя;
- конфиг;
- логи;
- hardware/profile identifiers.

Для GitHub проверки достаточно обычного GET публичных release metadata/assets.

Не добавлять telemetry.

## 10. Ошибки

Проверить и корректно обработать:
- сеть недоступна;
- DNS/TLS error;
- GitHub rate limit/API error;
- release отсутствует;
- manifest asset отсутствует/дублируется;
- manifest malformed;
- версия равна/старее;
- package download interrupted;
- package hash mismatch;
- package missing/corrupt;
- новый setup не стартовал;
- DD запущен;
- update transaction отказала.

Во всех этих случаях установленная рабочая версия должна остаться рабочей.

## 11. Acceptance

Минимально обязательны:

1. Build installer/manager — PASS.
2. Runtime SHA256 остался ровно `B042F4...C4289`.
3. Нет сетевого кода/вызова из `DDOptimizer.dll`.
4. При обычном запуске manager сеть не используется до клика `Проверить обновления`.
5. Stable latest newer version — корректно обнаруживается на fixture/mock.
6. Same/older/prerelease/malformed — корректно не предлагаются как stable update.
7. GitHub manifest selection — exact asset, duplicate/missing reject.
8. Direct URL: HTTPS PASS, HTTP/file reject.
9. Downloaded package hash PASS; tampered package reject до запуска.
10. minimumInstallerVersion enforced.
11. Network failure не меняет установленный DDOptimizer.
12. Update handoff использует текущий DD root и существующий transactional install path.
13. Simulated successful update сохраняет config/journal ownership.
14. Simulated failed update сохраняет предыдущую рабочую версию/rollback.
15. Manager остаётся доступен пользователю после установки без знания `%LOCALAPPDATA%` path.
16. Uninstall удаляет только принадлежащую DDOptimizer manager/update integration и не оставляет созданный entry/shortcut.
17. Existing 0.2.1 compatibility/installer regression suite — PASS без повторения старых тяжёлых runtime исследований.
18. Реальный live DD запуск не нужен, если `src/` и runtime действительно byte-identical; если runtime/hash изменился — STOP и вернуть задачу куратору до live проверки.

## 12. Пакет/релиз

В результате собрать новый **installer package candidate 0.2.1**, сохраняя exact runtime `B042...`.

Это новый installer package, поэтому прежний live-проверенный ZIP больше не является финальным дистрибутивом после этой доработки. Новый пакет должен пройти installer/update acceptance.

Не выполнять без отдельного разрешения владельца:
- GitHub tag;
- GitHub Release;
- изменение visibility репозитория;
- merge;
- изменение default branch;
- постоянную установку нового manager на ПК владельца;
- публикацию direct URL.

## 13. Evidence разработчика

Оставить один короткий evidence-файл с:
- exact HEAD;
- exact runtime SHA256;
- installer/package hashes;
- список PASS/NOT TESTED;
- подтверждение отсутствия product runtime drift;
- какие update paths проверены fixture/offline, а какие реально сетью;
- итоговый автономный package artifact.

Разработчик не объявляет публичный релиз готовым. Финальное решение — куратор.
