# DDOptimizer 0.2.1 updater — финальная кураторская проверка

Дата финализации: 09.12.2026  
Роль: куратор  
Ветка: `release/ddoptimizer-0.2.1-updater`

## Итог

**Curator acceptance: PASS.**

Updater реализован без изменения принятого runtime DDOptimizer. Релиз `v0.2.1` создан в GitHub Releases из точного проверенного installer package candidate.

После первоначальной приёмки владелец отдельно разрешил публичность. Репозиторий переведён в `public`, а внешний GitHub Releases channel отдельно проверен без авторизации.

## Зафиксированная продуктовая точка

Updater source revision:

`831f28bf7375f60778122206dabecbbd3b4e2e05`

Принятый runtime остался побайтово прежним:

`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

Updater validation:

- workflow run `48168703967`;
- conclusion: `success`;
- artifact `16221362134 / DDOptimizer-0.2.1-Updater-Setup-Candidate`;
- artifact digest `sha256:89d89a59e25687668956e4eccf19a2f9e0cb6e72d6929e1954052fbcf8902c33`.

Проверенный пользовательский ZIP:

`DDOptimizer-0.2.1-GUI-Setup.zip`  
SHA256:
`5EEA917D4F89694FC809CBB1BC98F635352D60034F1729FFCAED9582457BD56A`

Setup EXE SHA256:

`85D98AC2BDCB58360CE83867CA739FEFFCB8B74DA40EAC39C793D1D7D624DBB8`

## Что подтверждено

- кнопка явной проверки обновлений;
- latest stable GitHub Release как источник по умолчанию;
- direct HTTPS manifest как альтернативный источник;
- никакой фоновой сетевой активности;
- обычный `DDOptimizer.dll` не обращается в сеть;
- Semantic Version сравнивается численно;
- same/older/prerelease не предлагаются как stable update;
- malformed manifest отклоняется;
- missing/duplicate GitHub manifest asset отклоняется;
- HTTP/file URL и credential-bearing URL отклоняются;
- package SHA256 проверяется до запуска нового setup;
- minimumInstallerVersion учитывается;
- network failure и tampered package не меняют предыдущую рабочую установку;
- update handoff передаёт текущий DD root;
- manager single-writer handoff;
- сохранены существующие ownership/journal/config/rollback механизмы;
- installer compatibility matrix PASS;
- transactional installer regression PASS;
- отказ обновления восстанавливает predecessor;
- Windows registration/manager integration не повреждает чужое состояние.

Live DD повторно не запускался и не требовался, потому что runtime byte-identical принятой 0.2.1.

## GitHub Release

Release publication workflow:

- run `48196046599`;
- conclusion: `success`.

Создан Release:

- tag: `v0.2.1`;
- name: `DDOptimizer 0.2.1`;
- release id: `474511492`;
- target: `831f28bf7375f60778122206dabecbbd3b4e2e05`;
- draft: false;
- prerelease: false.

Assets:

1. `DDOptimizer-0.2.1-GUI-Setup.zip`
   - SHA256 `5EEA917D4F89694FC809CBB1BC98F635352D60034F1729FFCAED9582457BD56A`
2. `ddoptimizer-update.json`
3. `SHA256.txt`

Одноразовый publish-workflow после успешной публикации удалён из рабочей ветки, чтобы исключить случайную повторную попытку создать тот же release.

## Публичный канал распространения

После отдельного решения владельца репозиторий `Sir-Modak/DDOptimizer` переведён в public.

Публичные метаданные репозитория:
- описание: performance optimization mod for Dynamic Dungeons Editor;
- homepage: latest GitHub Release;
- topics: `dynamic-dungeons`, `bepinex`, `unity`, `performance`, `optimization`, `windows`.

Публичный updater path проверен **без GitHub-авторизации** на GitHub-hosted runner:

- workflow run `48197468997`;
- `PUBLIC_RELEASE_CHANNEL=PASS`;
- получен `/releases/latest`;
- найден ровно один `ddoptimizer-update.json`;
- manifest version = `0.2.1`;
- пакет скачан по manifest `packageUrl`;
- SHA256 скачанного ZIP совпал с `5EEA917D4F89694FC809CBB1BC98F635352D60034F1729FFCAED9582457BD56A`.

При переводе private -> public GitHub делает Actions history/logs видимыми. Поэтому старые workflow logs, содержавшие технические данные self-hosted runner, были удалены через GitHub API с сохранением самих workflow runs и artifacts. Run `48197468997` зафиксировал `HISTORICAL_LOG_CLEANUP=PASS` для 304 завершённых runs.

Одноразовые workflows для readiness/publication/public-channel cleanup после выполнения удалены из рабочей ветки.

## Кураторское решение

**DDOptimizer 0.2.1 updater — CURATOR PASS.**

Активная разработка updater завершена. Runtime и пять оптимизаций заморожены.

Не менять без отдельного решения владельца:
- visibility репозитория;
- default branch;
- merge веток;
- постоянную установку на ПК владельца;
- дальнейшую функциональность updater.
