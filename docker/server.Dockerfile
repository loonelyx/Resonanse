# syntax=docker/dockerfile:1
# Resonanse API и сервер синхронизации комнат — контейнерный вариант той же
# конфигурации, что описана в server/PRODUCTION_RUNBOOK.md (systemd + nginx + SQLite).
#
# Контекст сборки — корень репозитория (см. .dockerignore):
#   docker build -f docker/server.Dockerfile -t resonanse-server .
# Серверу нужен соседний каталог ../docs: index.js отдаёт из него
# /governance/privacy и /governance/terms.
#
# В прод-манифесте стоит закрепить базовые образы по digest, а не по тегу —
# так же, как в проекте закреплены yt-dlp и FFmpeg-сборки.

# ---- сборка Node-зависимостей ----------------------------------------------
FROM node:20-bookworm AS build

# sqlite3 и bcrypt несут prebuilt-бинарники, но не под каждую платформу/libc.
# Инструментарий нужен, когда prebuild нет: node-gyp собирает локально. В
# финальный образ это не попадает.
RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 make g++ \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/resonanse/server

# зависимости отдельно от исходников: слой пересобирается только при правке
# package-lock.json
COPY server/package.json server/package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund

COPY server/ ./
COPY docs/ /opt/resonanse/docs/

# ---- закреплённое внешнее окружение yt-dlp ---------------------------------
# Ранбук держит yt-dlp вне repo и закрепляет версии (server/tools/
# requirements-ytdlp.txt). В образе это отдельный venv: в bookworm системный
# pip заблокирован PEP 668, и смешивать зависимости сервера с тулзой для
# ingesta нельзя в принципе. Закреплены сами пакеты; транзитивные зависимости
# pip берёт по своим метаданным — если нужен полный lock, соберите его
# (`pip freeze`) и монтируйте вместо requirements-ytdlp.txt.
FROM python:3.12-slim-bookworm AS ytdlp

COPY server/tools/requirements-ytdlp.txt /tmp/requirements-ytdlp.txt
RUN python -m venv /opt/ytdlp \
 && /opt/ytdlp/bin/pip install --no-cache-dir -r /tmp/requirements-ytdlp.txt \
 && /opt/ytdlp/bin/yt-dlp --version

# ---- рантайм ---------------------------------------------------------------
FROM node:20-bookworm-slim AS runtime

# ffmpeg/ffprobe: ingest каталога и проверка загружаемых в комнаты медиа.
# Сервер ищет их по FFMPEG_PATH/FFPROBE_PATH или в PATH.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates ffmpeg \
 && rm -rf /var/lib/apt/lists/*

COPY --from=ytdlp /opt/ytdlp /opt/ytdlp

# Путь сервера повторяет systemd-базлайн: /opt/resonanse/server с
# WorkingDirectory из ранбука, данные — вне кода, в /var/lib/resonanse.
WORKDIR /opt/resonanse/server
COPY --from=build --chown=root:root /opt/resonanse/server ./
COPY --from=build /opt/resonanse/docs /opt/resonanse/docs

RUN groupadd --system --gid 10001 resonanse \
 && useradd --system --uid 10001 --gid 10001 --home-dir /var/lib/resonanse \
      --shell /usr/sbin/nologin resonanse \
 && mkdir -p /var/lib/resonanse \
 && chown -R resonanse:resonanse /var/lib/resonanse \
 && chmod 0700 /var/lib/resonanse

# NODE_ENV=production по умолчанию: прокси-инварианты (private/loopback HOST,
# ровно один hop, RESONANSE_EDGE_SECRET >= 32 байт) проверяются именно в
# production, и fail-closed здесь безопаснее, чем «контейнер сам решил, что он dev».
#
# HOST не задан: в production resolveProxyConfig берёт 127.0.0.1, а наружу
# сервер смотрит только через фронт. Для docker-compose значение задаётся
# явно (статический private-адрес сети edge) — см. docker-compose.yml.
ENV NODE_ENV=production \
    RESONANSE_DB_PATH=/var/lib/resonanse/resonanse.db \
    RESONANSE_UPLOADS_DIR=/var/lib/resonanse/uploads \
    RESONANSE_CATALOG_MEDIA_DIR=/var/lib/resonanse/catalog-media \
    RESONANSE_BACKUP_DIR=/var/lib/resonanse/backups \
    FFMPEG_PATH=/usr/bin/ffmpeg \
    FFPROBE_PATH=/usr/bin/ffprobe \
    YTDLP_PATH=/opt/ytdlp/bin/yt-dlp \
    PATH=/opt/ytdlp/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

USER 10001:10001

EXPOSE 4444

# Данные живут вне кода. read_only корневого слоя и tmpfs для /tmp задаются на
# стороне compose — они зеркалят ProtectSystem=strict, PrivateTmp=true и
# ReadWritePaths=/var/lib/resonanse из resonanse.service.example.
VOLUME ["/var/lib/resonanse"]

# liveness — /health/live. Проба обязана нести заголовки фронта: в production
# checkEdgeRequest (proxy_security.js) отвечает 404 на всё без
# X-Resonanse-Edge-Secret, без одиночного X-Forwarded-For и без
# X-Forwarded-Proto: https, а при наличии Forwarded или X-Real-IP — тоже 404.
# Без этих заголовков контейнер выглядел бы вечно unhealthy.
#
# Готовность /health/ready в healthcheck не участвует: до прогрева БД она 503,
# и оркестратор убивал бы контейнер, который просто ещё не поднялся.
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=5 \
    CMD node -e "const h=process.env.HOST||'127.0.0.1';const p=process.env.HTTP_PORT||'4444';fetch('http://'+h+':'+p+'/health/live',{headers:{'x-resonanse-edge-secret':process.env.RESONANSE_EDGE_SECRET||'','x-forwarded-for':'127.0.0.1','x-forwarded-proto':'https'}}).then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"

CMD ["node", "index.js"]
