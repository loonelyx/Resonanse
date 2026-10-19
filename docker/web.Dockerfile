# syntax=docker/dockerfile:1
# Flutter Web клиент Resonanse: сборка SDK того же канала stable, что требует
# pubspec (Dart >=3.9.2), и статика за nginx. Мобильные сборки (APK/IPA) живут
# в codemagic.yaml и в контейнерах не делаются.
#
#   docker build -f docker/web.Dockerfile --build-arg API_BASE_URL=https://api.example.org -t resonanse-web .
#
# API_BASE_URL обязателен: в release-сборке api_config.dart бросает StateError,
# если это не https (а WS_URL выводится из него, см. _deriveWebSocketUrl),
# поэтому домен вшивается в бандл на этапе сборки, а не в рантайме.

# ---- сборка ----------------------------------------------------------------
FROM ubuntu:24.04 AS web-build

# Версия Flutter = стабильный релиз с Dart >= 3.9.2 (проверка: releases_linux.json).
# FLUTTER_SHA256 — сумма официального tar.xz; оставляем её необязательной, но
# в прод-пайплайне её стоит задать: проект и так закрепляет бинарники снаружи.
ARG FLUTTER_VERSION=3.47.7
ARG FLUTTER_SHA256=

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      bash ca-certificates curl git unzip xz-utils zip \
 && rm -rf /var/lib/apt/lists/*

RUN set -eu; \
    url="https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"; \
    curl -fsSL --retry 3 -o /tmp/flutter.tar.xz "$url"; \
    if [ -n "${FLUTTER_SHA256}" ]; then \
      echo "${FLUTTER_SHA256}  /tmp/flutter.tar.xz" | sha256sum --check --strict; \
    else \
      echo "FLUTTER_SHA256 не задан — контроль суммы архива пропущен"; \
    fi; \
    mkdir -p /opt; \
    tar -xJf /tmp/flutter.tar.xz -C /opt; \
    rm /tmp/flutter.tar.xz; \
    git config --global --add safe.directory /opt/flutter; \
    /opt/flutter/bin/flutter --version

ENV PATH="/opt/flutter/bin:/opt/flutter/bin/cache/dart-sdk/bin:${PATH}"

WORKDIR /app

# зависимости отдельно от исходников: pub get пересобирается только при правке pubspec
COPY pubspec.yaml pubspec.lock ./
RUN flutter pub get

COPY lib/ ./lib/
COPY assets/ ./assets/
COPY shaders/ ./shaders/
COPY web/ ./web/

ARG API_BASE_URL=
ARG WS_URL=
RUN set -eu; \
    if [ -z "${API_BASE_URL}" ]; then \
      echo "API_BASE_URL не задан. Пример: --build-arg API_BASE_URL=https://api.example.org" >&2; \
      exit 1; \
    fi; \
    case "${API_BASE_URL}" in https://*) ;; *) echo "API_BASE_URL должен быть https" >&2; exit 1 ;; esac; \
    flutter build web --release \
      --dart-define=API_BASE_URL="${API_BASE_URL}" \
      ${WS_URL:+--dart-define=WS_URL=${WS_URL}}

# ---- раздача статики -------------------------------------------------------
FROM nginx:stable-alpine AS runtime

COPY docker/web.nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=web-build /app/build/web/ /usr/share/nginx/html/

EXPOSE 80

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD wget -q --spider http://127.0.0.1/ || exit 1
