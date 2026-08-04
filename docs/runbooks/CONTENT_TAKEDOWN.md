# Content rights and takedown runbook

## Release stance

Formal content/legal approval отсутствует, но владелец принял риск и включил
каталог для неофициального direct APK:

- `SOUNDCLOUD_PUBLIC_WEB_ENABLED=true` используется без official API credentials;
- bounded external `yt-dlp` разрешает только SoundCloud permalink и не меняет
  scope takedown/удаления;
- search/import/play/ingest, download/storage/transcode включены на принятом риске;
- все жалобы и удаления должны обрабатываться по этому runbook, даже если
  формальный moderation owner ещё не назначен;
- внешние FFmpeg/FFprobe не дают прав на исходный контент.

## Запрос правообладателя

Зафиксировать дату, контакт, конкретный URL/catalog ID, основание и требуемый
scope. Не требовать лишние документы. Подтвердить получение через официальный
канал и назначить case ID.

Operator action:

1. остановить новые ingestion jobs соответствующего catalog ID;
2. удалить user memberships через штатный catalog API;
3. удалить catalog row/media только когда больше нет законных references;
4. очистить discovery cache перезапуском service при необходимости;
5. проверить signed media URL после удаления — должен возвращать 404;
6. учесть backup expiry и legal hold в case record;
7. сообщить заявителю результат без раскрытия данных пользователей.

Сроки и процедура counter-notice зависят от юрисдикции и должны быть заполнены
в formal content/legal record. Public-web bootstrap уже включён как основной
owner-risk provider; его отказ должен завершаться контролируемой ошибкой, а не
обходом ограничений media host/takedown.
