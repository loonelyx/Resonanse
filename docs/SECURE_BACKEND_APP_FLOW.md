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

```bash
flutter build ipa \
  --dart-define=API_BASE_URL=https://api.example.com \
  --dart-define=WS_URL=wss://api.example.com
```

`API_BASE_URL` и `WS_URL` не должны быть IP VPS.

## Network model

Recommended chain:

1. Resonanse app
2. Cloudflare/WAF/reverse proxy
3. VPS backend
4. Private object storage/internal disk

The VPS should accept traffic only from the proxy/WAF.

## App backend protections currently implemented

- No hardcoded LAN/VPS IP in `api_config.dart`.
- HTTP client sends Resonanse protocol headers.
- WebSocket client sends Resonanse protocol headers.
- Server can require proxy-injected `x-resonanse-edge-secret` via `RESONANSE_EDGE_SECRET`.
- Server rejects generic HTTP/WS clients without Resonanse protocol headers.
- Direct `/uploads` static serving is disabled.
- Uploaded tracks are returned as short-lived signed `/media/:token/:filename` URLs.
- `/rooms` does not expose current track URLs.
- Server logs do not include chat text or full track URLs.
- Upload requires room upload token and leader status.

## Important note about `RESONANSE_EDGE_SECRET`

Do not put `RESONANSE_EDGE_SECRET` in the mobile app.

It should be injected by Cloudflare Worker / reverse proxy / Nginx when forwarding requests to the VPS.

If direct app requests include this secret, it can be extracted from APK/IPA.

## Server environment variables

- `RESONANSE_EDGE_SECRET` — optional shared secret between proxy and backend origin.
- `RESONANSE_ALLOWED_ORIGINS` — comma-separated CORS origins for web/edge clients.
- `TRUST_PROXY_HOPS` — Express trusted proxy hops, default `1`.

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
