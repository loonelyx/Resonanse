# Production deployment and rollback

This is the supported single-host baseline: TLS Nginx on the public interface,
one Node.js process bound to `127.0.0.1`, SQLite and media under
`/var/lib/resonanse`, and systemd ownership. Horizontal Node replicas sharing
one SQLite file are not supported.

The same baseline in containers (Compose instead of systemd, Caddy instead of a
hand-written nginx config, identical origin / single-hop / edge-secret invariants)
is documented in [docs/runbooks/DOCKER_DEPLOYMENT.md](../docs/runbooks/DOCKER_DEPLOYMENT.md).

## Prepare

1. Install Node.js 20 LTS, Nginx and a reviewed system FFmpeg/FFprobe build;
   record `ffmpeg -version`/configure flags and create an unprivileged
   `resonanse` user. Install the pinned external yt-dlp environment from
   `server/tools/requirements-ytdlp.txt`, record `yt-dlp --version` and verify
   `--list-impersonate-targets`. Resonanse does not bundle media-tool binaries.
2. Deploy a versioned source directory to `/opt/resonanse`, run `npm ci
   --omit=dev` in `server/`, and never copy a live `.db` as a deployment step.
3. Create `/var/lib/resonanse` mode `0700`, owned by `resonanse`.
4. Copy `deploy/resonanse.env.example` to
   `/etc/resonanse/resonanse.env`, replace every placeholder with independent
   secrets, and set file ownership `root:resonanse`, mode `0640`.
5. Install `deploy/resonanse.service.example` as
   `/etc/systemd/system/resonanse.service`; install the Nginx example only after
   `nginx -t` succeeds. Keep the origin port closed externally.
6. The owner-risk release intentionally sets `RESONANSE_CATALOG_ENABLED=true`
   and `SOUNDCLOUD_PUBLIC_WEB_ENABLED=true`. With the catalog enabled the
   server refuses to start in production without
   `RESONANSE_CATALOG_MEDIA_SECRET` (at least 32 characters): it signs every
   `/catalog/media` and `/catalog/audio` URL, and the development fallback (a
   random per-process secret) would invalidate all of them on each restart.
   Generate it once (`openssl rand -hex 32`) and keep it with the other
   secrets. Before starting it, verify the
   external FFmpeg/FFprobe/yt-dlp versions, storage/egress quotas, takedown path
   and the accepted-risk record. Confirm `/status.catalog.ytDlpReady=true` when
   the fallback is enabled, then perform an authenticated resolve/play smoke for
   a known public SoundCloud track from the VPS network. `ytDlpReady` verifies
   executable compatibility, not upstream reachability. This is not provider or
   legal approval.
7. The reference owner-risk env publishes the draft governance documents but
   keeps signup `disabled`. Signup invites were removed from the product, so the
   only modes are `disabled` and `public`: do not open public signup until a
   moderation owner has custody of the independent `RESONANSE_MODERATION_TOKEN`,
   and understand that persistent rate limits are then the only barrier to mass
   registration.
8. Before deployment, preserve the license inventory and require the release
   gate to pass:

   ```bash
   cd /opt/resonanse/server
   npm audit --audit-level=high
   npm run licenses:report > /var/lib/resonanse/release-licenses.json
   RESONANSE_RELEASE_RISK_MODE=owner_accepted \
   RESONANSE_CATALOG_RELEASE_ENABLED=true \
     npm run release:gate
   ```

## Deploy

```bash
sudo systemctl daemon-reload
sudo systemctl start resonanse
sudo systemctl reload nginx
sudo systemctl enable resonanse
cd /opt/resonanse/server
npm run smoke:production -- https://api.example.org
```

The smoke test must observe:

- `GET /health/live` → `200 {"ok":true}`;
- `GET /health/ready` → `200 {"ready":true}`;
- `GET /status` with client/protocol headers → compatible protocol/build data;
- `/admin/metrics` only when the metrics token is supplied through a protected
  monitoring path.

`/status` is a product compatibility response. Infrastructure must alert on
`/health/*`, not on usage/version fields.

## Monitoring baseline

Scrape `/admin/metrics` through the edge-secret boundary and additionally send
`X-Resonanse-Metrics-Token`. Do not expose or embed that token in the APK.
Expose moderation endpoints only to the operator path; never put the moderation
token in the APK, public proxy config or application logs.

Alert at minimum on:

- readiness non-200 for 2 minutes or any unexpected process restart;
- filesystem free space below 20%, backup age above 24 hours, or failed backup
  verification;
- HTTP 5xx ratio above 2% for 5 minutes and sustained 429/503 growth;
- RSS growth above the host budget, WS connections above 80% of configured
  capacity, catalog downloader unavailable when catalog is enabled;
- TLS certificate expiry below 14 days.

Capacity approval requires a production-like staging soak with the intended
room/WS/media mix. Record host size, concurrent users, bitrate, p95 HTTP latency,
event-loop lag, RSS, disk throughput, reconnect rate and the first saturated
resource. Repository unit tests are not a capacity result.

## Backup, restore and erasure

Schedule a daily encrypted off-host SQLite backup, a periodic stopped-service
full media bundle, and verification of every artifact. Follow
`BACKUP_RESTORE.md`; perform a clean-host restore drill before public release and
quarterly thereafter. Keep the last 7 daily, 4 weekly and 6 monthly verified
copies unless the published retention policy is shorter. An account deletion
drill must also prove expiry/removal from logs and retained backups according to
that policy.

## Rollback

1. Stop new deployment traffic and set readiness unavailable by stopping the
   service.
2. Preserve logs and the failed release directory; do not overwrite database or
   media blindly.
3. If schema/data did not change, repoint `/opt/resonanse` to the previous
   version and restart.
4. If data changed, use only a verified pre-deploy backup and the guarded restore
   CLI. Preserve the automatic `pre-restore` database.
5. Run the production smoke test and a two-device room join/play/reconnect check
   before reopening traffic.

Record deploy version, APK build, operator, backup manifest checksum, smoke
result, rollback decision and incident links in the release log.
