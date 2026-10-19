# Deployment in containers (Docker / Podman Compose)

Действует там же, где [server/PRODUCTION_RUNBOOK.md](../../server/PRODUCTION_RUNBOOK.md):
один origin, ровно один обратный прокси перед ним, SQLite и медиа на диске одного хоста.
Меняется только способ запуска — вместо systemd и hand-made nginx-конфига это
`docker-compose.yml`. Оба документа описывают одну и ту же поддерживаемую топологию;
горизонтальных реплик с общей SQLite нет ни там, ни там.

## Состав

| файл | что в нём |
|---|---|
| `docker-compose.yml` | два сервиса: `server` и `caddy` (профиль `proxy`); сеть `edge` с фиксированной подсетью |
| `docker/server.Dockerfile` | Node 20, пути как в systemd-базлайне (`/opt/resonanse`), ffmpeg/ffprobe из apt, yt-dlp из закреплённого venv |
| `docker/Caddyfile.example` | TLS публичного API-домена, edge-secret, одиночный hop |
| `docker/resonanse.env.example` | секреты и адреса приложения (копия → `docker/resonanse.env`, не коммитится) |
| `docker/compose.env.example` | переменные самого compose (копия → `.env` рядом с `docker-compose.yml`) |

Веб-клиента в этом наборе нет намеренно — причина и след в разделе
«Почему в этом наборе нет веб-клиента» ниже.

## Ограничения, которые в контейнере обходятся дороже всего

**Один экземпляр сервера.** `server/database_lock.js` защищает SQLite single-process
локом; `scale` и расшаренный между нодами volume не поддерживаются.

**Origin не смотрит наружу.** В production `validateProductionProxyConfig`
(`server/proxy_security.js`) требует, чтобы `HOST` был private или loopback адресом:
`HOST=0.0.0.0` в контейнере не стартует. Проверено на живом сервере:

```
{"level":"error","event":"ERROR server startup","details":"Production HOST must be a private or loopback IP address"}
```

Поэтому compose даёт origin статический адрес `172.30.0.10` в фиксированной подсети и
не публикует 4444.

**Все запросы проходят edge-admission.** Без корректных заголовков фронта сервер
отвечает `404` на любой путь, включая служебные пробы. Матрица снята с запущенного
процесса (`NODE_ENV=production`):

| заголовки запроса | `/health/live` |
|---|---|
| `X-Resonanse-Edge-Secret` + одиночный `X-Forwarded-For` + `X-Forwarded-Proto: https` | `200` |
| без каких-либо заголовков | `404` |
| неверный edge-secret | `404` |
| дополнительно `X-Real-IP` | `404` |
| `X-Forwarded-For` с двумя хопами (через запятую) | `404` |
| `X-Forwarded-Proto: http` | `404` |

Отсюда два следствия, которые легко пропустить: `HEALTHCHECK` в образе несёт эти
заголовки сам (иначе контейнер выглядел бы вечно unhealthy), а `docker compose exec
server node -e ...` для диагностики — тоже. И `npm run smoke:production` нужно
запускать против **публичного https-адреса фронта**, а не против `172.30.0.10:4444`:
секрет подставляет фронт, а не скрипт.

**Лок и hostname контейнера.** Проверено на этом же коде:

- лок с **нашим** hostname и мёртвым PID (после жёсткого kill контейнера) — сервер
  забирает его себе и стартует;
- лок с **чужим** hostname — `DATABASE_ALREADY_LOCKED`, старт откажется: чужой hostname
  считается живым независимо от PID (`database_lock.js:90`), потому что sharing базы
  страшнее отказа.

Docker по умолчанию выдаёт контейнеру hostname из ID, и при пересоздании он меняется,
такой лок становится тупиком. В `docker-compose.yml` поэтому зафиксирован
`hostname: resonanse`, а `init: true` ставит tini PID 1, чтобы SIGTERM доходил до node:
`index.js` вешает на SIGTERM `gracefulShutdown`, тот закрывает WS → HTTP →
`db.closeDatabase()`, а он отпускает лок (`database.js:2483`). `stop_grace_period: 120s`
соответствует `TimeoutStopSec=120` из `resonanse.service.example`.

**Файл лока всё-таки остался.** Так и должно быть после `kill -9`, OOM или падения хоста.
Порядок: убедиться, что второго процесса с этим volume нет, затем

```bash
docker compose down
docker run --rm -v resonanse_resonanse-data:/d alpine rm /d/resonanse.db.lock
docker compose up -d
```

Не удалять лок «на всякий случай» при живом контейнере: это ровно тот обход защиты,
который он держит.

## Запуск

```bash
git clone <repo> /opt/resonanse && cd /opt/resonanse

cp docker/resonanse.env.example docker/resonanse.env    # секреты, публичный домен, signup mode
cp docker/compose.env.example .env                      # подсеть сети edge и тег образа
cp docker/Caddyfile.example docker/Caddyfile            # имя сайта = тот же домен

# каждый секрет — отдельно, минимум 32 байта:
#   openssl rand -base64 32
# публичный адрес живёт в двух местах и обязан совпасть: RESONANSE_PUBLIC_BASE_URL
# (сервер строит из него подписанные media-URL) и имя сайта в docker/Caddyfile:
grep -o 'https://[^"]*' docker/resonanse.env | head -1
head -20 docker/Caddyfile | grep -E '^[a-z0-9.-]+\{'

docker compose build
docker compose --profile proxy up -d
docker compose ps             # server (healthy) и caddy
```

## Почему в этом наборе нет веб-клиента

Первая версия обвязки включала `docker/web.Dockerfile` (`flutter build web`) и
статический сервис за nginx. Это убрано, потому что клиент для web не собирается,
и проверка показала причину, а не только констатацию из README:

- 21 файл в `lib/` импортируют `dart:io` напрямую (`audio_player_service.dart`,
  `proxied_stream_audio_source.dart`, `socks5_tunnel.dart`,
  `artwork_cache_manager.dart` и др.) — без conditional-импортов и без
  web-реализаций, а dart2js/dart2wasm на `dart:io` отказывает компиляцией;
- `kIsWeb` встречается в клиенте один раз, и то как отрицательная проверка
  (`soundcloud_client.dart:220`);
- `web/index.html` — нетронутый шаблон Flutter (`$FLUTTER_BASE_HREF`,
  «A new Flutter project»), то есть веб-точка входа никогда не настраивалась.

README это и фиксирует: «Web | Не поддерживается: используются `dart:io`, нативное
аудио и файловые API». Пока это так, сервис раздачи бандла — мёртвый код в compose.
Когда web станет поддерживаемым, добавлять нужно два куска: Dockerfile сборки с
`--dart-define=API_BASE_URL=https://…` (release-валидация в `api_config.dart`
отвергает не-https) и второй site block в Caddyfile со `reverse_proxy` на статику.

Сервер с включённым каталогом не стартует без `RESONANSE_CATALOG_MEDIA_SECRET` —
это то же требование, что в systemd-ранбуке: без него подписанные `/catalog/media` и
`/catalog/audio` URL умирали бы при каждом рестарте.

## Проверка после старта

```bash
# изнутри — с заголовками фронта (см. матрицу выше)
docker compose exec server node -e "fetch('http://'+process.env.HOST+':'+process.env.HTTP_PORT+'/health/ready',{headers:{'x-resonanse-edge-secret':process.env.RESONANSE_EDGE_SECRET,'x-forwarded-for':'127.0.0.1','x-forwarded-proto':'https'}}).then(r=>r.json()).then(j=>console.log(j))"

docker compose logs --since 5m server | grep -E "listening|migrated|ERROR"

# снаружи — через фронт, как это делает клиент
curl -s https://api.<домен>/health/live            # {"ok":true}
docker compose exec -T server npm run smoke:production -- https://api.<домен>
```

## Медиа-инструменты: главное расхождение с systemd-ранбуком

`server/PRODUCTION_RUNBOOK.md` прямо держит yt-dlp и сборку FFmpeg **вне** repo и
вне приложения. В контейнере они внутри образа: `ffmpeg`/`ffprobe` из apt, а yt-dlp —
из отдельного venv, собранного по тому же закреплённому
`server/tools/requirements-ytdlp.txt` (`yt-dlp[curl-cffi]==2026.7.4`), путь
`YTDLP_PATH=/opt/ytdlp/bin/yt-dlp` уже проставлен в образе.

Это осознанное отступление: изолированность «тулза на хосте» в обмене на
воспроизводимость образа. Проверить, что цепочка жива:

```bash
docker compose exec server /opt/ytdlp/bin/yt-dlp --version
docker compose exec server ffprobe -version
```

Ingest по-прежнему включается решением владельца: `RESONANSE_CATALOG_ENABLED`,
`SOUNDCLOUD_PUBLIC_WEB_ENABLED`, `RESONANSE_YTDLP_ENABLED` в `docker/resonanse.env`,
со всеми оговорками про accepted risk из ранбука. Обратите внимание:
`/status.catalog.ytDlpReady` проверяет совместимость исполняемого файла, а не
доступность SoundCloud, — прогон `node scripts/catalog-live-smoke.js` против публичного
адреса остаётся обязательным.

## Данные, бэкапы, обновление

`/var/lib/resonanse` — volume `resonanse_resonanse-data`. Файл лога и каталог media
живут там же; контейнер к коду на диске не пишет (для этого `read_only: true` и
`tmpfs: /tmp`, как `ProtectSystem=strict` + `PrivateTmp=true` + `ReadWritePaths` в
systemd-юните).

```bash
# бэкап — тот же SQLite backup API, что в базлайне, не копирование живого .db
docker compose exec -T server npm run db:backup -- --output /var/lib/resonanse/backups/pre-release.sqlite3
docker compose exec -T server npm run db:verify -- --backup /var/lib/resonanse/backups/pre-release.sqlite3
docker compose cp server:/var/lib/resonanse/backups/pre-release.sqlite3 ./

# обновление
docker compose down
git pull
docker compose build
docker compose --profile proxy up -d

# откат: образ по прежнему тегу и тот же volume
RESONANSE_IMAGE_TAG=prev docker compose --profile proxy up -d --no-build server
```

Полный bundle «SQLite + медиа» требует остановленного сервера и `--include-media` —
см. [BACKUP_RESTORE.md](../../server/BACKUP_RESTORE.md), в Docker он такой же.

## Что Docker-вариант НЕ повторяет за nginx-примером

`server/deploy/nginx-resonanse.conf.example` ставит `limit_req 10r/s` и `limit_conn 20`
на IP. В Caddy из коробки этого нет, и вместо него остаются ограничения приложения
(`express-rate-limit`, постоянные лимиты авторизации под `RESONANSE_AUTH_ABUSE_SECRET`,
лимиты ingest по объёму хранилища). Это осознанный пробел, а не «забыли»: если фронт обязан
резать трафик до приложения — включайте `rate_limit` в Caddy или возвращайтесь к
nginx-конфигу, оба варианта совместимы с теми же заголовочными инвариантами.

Мобильные сборки (APK/AAB, IPA) здесь не делаются: они остаются на `codemagic.yaml`,
потому что Docker-образ с Android SDK и подписочными ключами — это отдельная задача и
другая модель секретов.

## Что не проверено

Образы не собраны на машине автора (Docker CLI там нет) — первая сборка это и есть
первый тест. Проверено на живом коде без Docker: матрица edge-admission и health
(таблица выше), отказ `HOST=0.0.0.0` в production, поведение лока при чужом hostname и
при мёртвом PID, путь релиза лока через `gracefulShutdown → closeDatabase`, наличие всех
COPY-источников `docker/server.Dockerfile` с учётом `.dockerignore`, покрытие всех
обязательных production-переменных, `npm run lint` и `npm test` (251 тест, 30 suites —
зелёные после добавления файлов).

Отсутствие веб-клиента в compose — не пропуск, а следствие проверки: `flutter build web`
на этом коде не проходит, и `docker/web.Dockerfile` из первой версии был убран вместе с
сервисом. Проверено статикой по `lib/` (21 прямой `import 'dart:io'`, один `kIsWeb`) —
см. «Почему в этом наборе нет веб-клиента».

