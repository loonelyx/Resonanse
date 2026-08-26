# Privacy and content governance release package

Статус: **DRAFT / OWNER RISK ACCEPTED / NOT LEGALLY APPROVED**. Технические
механизмы готовы. Владелец разрешил неофициальный direct APK с каталогом, но это
не подтверждает юридические выводы кодом или тестами.

## Что уже реализовано

- явный checkbox и versioned acceptance при создании аккаунта;
- production signup fail-closed, пока `RESONANSE_GOVERNANCE_PUBLISHED` не true;
- JSON export и подтверждённое password/recovery-key удаление аккаунта;
- account-scoped локальная SQLite и очистка Android-данных после удаления;
- block/unblock, server-side фильтрация history/live chat и Android safety UX;
- report по user/room/message, сохранение bounded evidence и operator review;
- отдельный moderation token, статусы решений и временная suspension;
- 90/365-day report cleanup, удаление chat вместе с комнатой, 100-message cap;
- redaction evidence/comment при удалении связанного аккаунта;
- production catalog/public-web и yt-dlp default-off, отсутствие bundled
  yt-dlp/FFmpeg/FFprobe binaries.

## Обязательные решения владельца

1. Указать юридическое имя/статус оператора, применимое право, территорию,
   возрастной порог и способ официальной связи.
2. Указать реальных hosting/backup/CDN/processors и страны обработки.
3. Проверить сроки логов и backup у фактической инфраструктуры.
4. Опубликовать неизменяемые HTTPS-версии privacy/terms и сохранить их хеши.
5. Назначить человека, который читает moderation queue и takedown requests.
6. Решить, включается ли вообще SoundCloud-каталог. Если да — получить
   документированное разрешение/заключение по API, download, storage и rights.
7. По возможности подписать formal JSON records. Пока вместо этого действует
   отдельный `OWNER_RISK_ACCEPTANCE.json`, который не выдаётся за approval.

## Release gates

| Возможность | Условие |
|---|---|
| Регистрация production | governance record APPROVED + published docs |
| Комнаты и чат | moderation owner назначен, token настроен, abuse drill пройден |
| SoundCloud search/resolve | public-web + bounded yt-dlp fallback приняты владельцем; official API/legal approval отсутствуют |
| Download/transcode/store | явно принято владельцем, но остаётся provider/content risk |
| Signed public APK | explicit owner-risk `npm run release:gate` проходит в CI |

`SOUNDCLOUD_PUBLIC_WEB_ENABLED=true` включён по прямому решению владельца для
неофициальной сборки. Хрупкость bootstrap, provider/content risk и обязанность
takedown от этого не исчезают.

## Доказательства перед подписью

- export/delete/backup-restoration drill по
  `docs/runbooks/DATA_RIGHTS_AND_ERASURE.md`;
- report/block/suspension drill по `docs/runbooks/MODERATION_AND_ABUSE.md`;
- content takedown drill по `docs/runbooks/CONTENT_TAKEDOWN.md`;
- реальные public URLs, operator contact, log ACL/rotation и backup inventory;
- независимый privacy/legal review с датой, scope и перечнем исключений.

До formal approval P2-27 и P2-28 остаются внешними gap. Owner-risk gate позволяет
выпуск только потому, что владелец явно принял их, а не потому, что они исчезли.
