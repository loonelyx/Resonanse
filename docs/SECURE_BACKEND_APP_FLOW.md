# Secure backend/app flow for Resonanse

## Главное ограничение

Нельзя надёжно спрятать endpoint от владельца устройства, если приложение напрямую к нему подключается. Даже если строки нет в APK/IPA, домен можно увидеть через сетевой трафик.

Поэтому приложение должно знать только публичный домен edge/proxy, а реальный VPS/object storage должны быть закрыты инфраструктурно.

## Release build

В release нельзя оставлять IP, LAN hosts или object storage URL. Собирай приложение только с публичным доменом edge/proxy:

```bash
flutter build apk \
  --dart-define=API_BASE_URL=https://api.example.com \
  --dart-define=WS_URL=wss://api.example.com
```

`API_BASE_URL` и `WS_URL` не должны быть IP VPS. iOS сейчас не входит в
подтверждённую support matrix; не используйте `flutter build ipa` как
production-инструкцию до реализации и device-проверки всех platform channels.

## Network model

Recommended chain:

1. Resonanse app
2. Cloudflare/WAF/reverse proxy
3. VPS backend
4. Private object storage/internal disk

The VPS should accept traffic only from the proxy/WAF.

## App backend protections currently implemented

- No hardcoded LAN/VPS IP in `api_config.dart`.
- HTTP/WS client sends Resonanse protocol headers. Это compatibility markers,
  а не аутентификация: их может повторить любой клиент.
- Server can require proxy-injected `x-resonanse-edge-secret` via `RESONANSE_EDGE_SECRET`.
- Server скрывает API за `404` без protocol headers, но это не security boundary.
- Direct `/uploads` static serving is disabled.
- Room uploads возвращаются как bearer `/media/:token/:filename` URL. Они не
  подписаны HMAC и имеют абсолютный TTL 12 часов; GET не продлевает срок.
- Catalog media использует отдельный HMAC-signed URL.
- Room и catalog media URL не доверяют request `Host`: production использует
  canonical HTTPS `RESONANSE_PUBLIC_BASE_URL`, dev/LAN — local socket address.
- `/rooms` does not expose current track URLs.
- Server logs do not include chat text or full track URLs.
- Upload requires room upload token and leader status.
- Room create/join/control/chat работают fail closed при SQLite failure. Control
  публикуется только после записи, automatic leadership succession транзакционна,
  а неоднозначная lifecycle-ошибка закрывает и карантинит runtime комнаты.
- SQLite работает в WAL (`FULL` synchronous в production), каждый process
  удерживает ownership lock, periodic/shutdown checkpoint задокументированы.
  Online backup использует SQLite Backup API; checksum/integrity/FK/schema и
  offline media bundle/restore проверяются CLI и regression tests. Runbook:
  `server/BACKUP_RESTORE.md`.
- Signup mode — `public` или `disabled` (production default `disabled`). Коды
  приглашений удалены из продукта, поэтому единственная защита от массовой
  регистрации — persistent SQLite buckets по keyed username/IP digest,
  применяемые до запуска bcrypt.

## Important note about `RESONANSE_EDGE_SECRET`

Do not put `RESONANSE_EDGE_SECRET` in the mobile app.

It should be injected by Cloudflare Worker / reverse proxy / Nginx when forwarding requests to the VPS.

If direct app requests include this secret, it can be extracted from APK/IPA.

## Server environment variables

- `RESONANSE_EDGE_SECRET` — shared secret минимум 32 bytes между proxy и backend
  origin; обязателен при `NODE_ENV=production`.
- `RESONANSE_ALLOWED_ORIGINS` — comma-separated CORS origins; непустое значение
  обязательно при `NODE_ENV=production`. CORS не аутентифицирует native clients.
- `RESONANSE_PUBLIC_BASE_URL` — canonical HTTPS media origin; обязателен в production.
- `RESONANSE_AUTH_ABUSE_SECRET` — отдельный HMAC secret минимум 32 bytes для
  persistent auth buckets; обязателен в production.
- `RESONANSE_SIGNUP_MODE` — `disabled` или `public`; production default —
  `disabled`. Открывать регистрацию в production можно только осознанно: кроме
  persistent rate limits других барьеров больше нет.
- Поддерживается один production reverse proxy: `TRUST_PROXY_HOPS=1`, backend
  bindится только на private/loopback address (default `127.0.0.1`). Proxy обязан
  overwrite-ить XFF одним IP и выставлять HTTPS proto; backend отклоняет appended
  XFF, `Forwarded` и `X-Real-IP`. Reference —
  `server/deploy/nginx-resonanse.conf.example`.

## Current release gate

Production startup guards не делают сервер production-ready автоматически.
Strict release gate сохраняет fail-closed `APPROVED` mode; неофициальный release
явно использует проверяемый `owner_accepted` record и не превращает его в legal
approval.
Room create/join races, initial leader hijack, legacy SQLite migration,
unauthenticated WS slot exhaustion, upload quota/transaction isolation и
fail-open room persistence и persistent auth abuse controls уже закрыты. До
публикации остаются реальный HTTPS/WSS endpoint, live WAF/CDN/DDoS policy,
автоматизация encrypted off-host backup/retention, deployment/rollback,
privacy/legal/moderation gaps, real-device soak и независимый security review из
[полного аудита](../AUDIT.md).

## Object storage

The app should not receive raw object storage URLs. Use one of these:

1. Backend proxy streaming.
2. Short-lived signed CDN/media URLs.
3. Cloudflare R2 with private bucket and Worker-controlled access.

## Still recommended at infrastructure level

- Cloudflare WAF/rate limiting/bot fight mode.
- Firewall VPS ports to Cloudflare IP ranges only.
- Separate public edge domain from private origin.
- Nginx/Caddy request limits.
- fail2ban/ufw.
- TLS only.
- Logs without query strings/tokens.
