# Third-party notices and release licensing boundary

Статус: рабочий inventory, **не юридическое заключение**.

## Приложение

Flutter/Dart packages перечислены в `pubspec.lock`; Android Gradle dependencies
фиксируются lock/build metadata конкретной release-сборки. Экран лицензий
Flutter и notice-файлы зависимостей должны прикладываться к release archive.
Локально изменённый `third_party/adaptive_platform_ui` сохраняет собственный
`LICENSE` и не должен публиковаться без него.

## Сервер

Точный dependency graph фиксируется `server/package-lock.json`. Перед каждой
публикацией выполняются `npm ci`, `npm audit --audit-level=high` и сохранение
machine-readable license inventory. Наличие permissive package license не
разрешает использование чужого музыкального контента.

```bash
cd server
npm run licenses:report > third-party-licenses.json
```

Срез 2026-08-04 содержит 557 package records. Lockfile metadata для `busboy` и
`streamsearch` возвращает `UNKNOWN`, поэтому их LICENSE/notice нужно проверить и
зафиксировать вручную до APPROVED release; inventory не является legal approval.

## FFmpeg/FFprobe

Начиная с remediation 2026-08-03 Resonanse **не зависит** от npm-пакетов
`ffmpeg-static` и `ffprobe-static` и не распространяет их binaries. Сервер
использует проверенные оператором внешние `ffmpeg`/`ffprobe` из `PATH` либо
абсолютные `FFMPEG_PATH`/`FFPROBE_PATH`.

Конкретная системная сборка FFmpeg может быть GPL/LGPL и включать кодеки с
дополнительными патентными/лицензионными условиями. Оператор обязан сохранить
её `ffmpeg -version`, configure flags, source-offer/notice obligations и решение
юриста. Удаление bundled binary сокращает distribution scope, но не является
автоматическим разрешением на транскодирование контента.

## yt-dlp и Python transport

Resonanse не включает `yt-dlp` в APK, npm package или repository binary. Это
опциональный внешний server-side extractor, закреплённый в
`server/tools/requirements-ytdlp.txt`. Проверенный срез: `yt-dlp 2026.07.04`
(upstream распространяется по Unlicense) и `curl-cffi 0.15.0` (MIT). Перед
deployment оператор сохраняет полный Python dependency/license inventory и
проверяет notices всех транзитивных extras. Наличие permissive tool license не
даёт прав на извлекаемый контент и не разрешает обход DRM.

## SoundCloud и правообладатели

SoundCloud является товарным знаком соответствующего владельца; Resonanse не
аффилирован с ним. Official API credentials, public-web bootstrap, получение
stream URL, download, storage и transcode — разные операции и требуют отдельной
проверки ToS/прав. Владелец включил public-web/yt-dlp/download/storage/transcode
в owner-risk режиме; это не является APPROVED content/legal record.
