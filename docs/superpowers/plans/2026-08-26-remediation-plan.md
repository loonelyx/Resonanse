# Resonanse Remediation Plan — 2026-08-26

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Вернуть рабочее дерево в зелёное состояние, закрыть новую находку P2 (catalog recover fan-out), довести release-readiness до реального endpoint + governance.

**Architecture:** Три волны: (0) починка сломанного теста и коммит незавершённой работы; (1) hardening каталога по находкам ревизии от 2026-08-26; (2) release-readiness (endpoint, governance, device soak). Фазы 1–2 независимы друг от друга после Фазы 0.

**Tech Stack:** Flutter/Dart (client), Node.js/Express/SQLite (server), Jest, `flutter analyze/test`.

**Spec:** AUDIT.md (срез 2026-08-05, 68/70 закрыто) + security review рабочего дерева 2026-08-26 (находки N1–N4 сервер, C1–C4 клиент).

## Global Constraints

- Все SQLite-запросы — только параметризованные (`?`).
- Никогда не логировать токены/tickets/recovery keys.
- Strict release gate должен падать при `PENDING`; owner-risk mode только с env + `docs/release/OWNER_RISK_ACCEPTANCE.json`.
- Production schema v6; signup остаётся `disabled`.
- Постоянный Android key вне repo; не заменять между обновлениями.

---

## Сводка аудита (2026-08-26)

Проверено: `flutter analyze` (1 error), Flutter tests (247 pass, 1 файл не компилируется), ESLint (clean), Jest 183/183, `npm audit` (0 vulns), release gate (падает по дизайну — governance PENDING), ревизия auth/media/catalog/WS (агенты) и клиентский sweep.

| ID | Sev | Где | Суть |
|----|-----|-----|------|
| R0 | **блокер CI** | `test/library_store_test.dart:39` | Тест мутатирует final `onConfigure` → compile error; полный `flutter test` красный |
| N1 | **P2** | `server/catalog/service.js:362-388`, `index.js:2250-2266` | `/play`/`/ingest` с client permalink → некэшируемый fan-out к SoundCloud (до ~7 исходящих запросов + spawn yt-dlp на miss); лимитер только per-IP 12/min; нет негативного кэша; риск cross-tenant ban у SoundCloud |
| N2 | P3 | `soundcloud_provider.js:136-143` | Public-web scraping default-on во всех не-prod средах, включая unset `NODE_ENV` |
| N3 | P3 | `catalog/downloader.js:141-144` | `file` в FFmpeg protocol_whitelist сетевого входа (redirect→file при компрометации CDN) |
| N4 | P3 | `soundcloud_provider.js:456` | `artwork_url` без allowlist-валидации уходит клиентам (трекинг слушателей по IP) |
| C1 | P3 | `search_overlay.dart:17-19,187` | Touch-targets категорий 32px < 48dp Material (регрессия диффа) |
| C2 | P3 | `home_screen.dart:346,428` | Безусловные debugPrint в release/profile |
| C3 | P3 | `home_screen.dart:477-481` | `.then(setState)` без `mounted` |
| C4 | P3 | `home_screen.dart:861` | TODO: кнопка настроек ничего не делает |
| G1 | процесс | `docs/release/GOVERNANCE_APPROVAL.json` | approvedBy/approvedAt/legal поля пусты — gate намеренно красный (P2-27/P2-28) |
| G2 | процесс | deploy | Реального HTTPS/WSS endpoint нет; APK использует `.invalid`; device smoke/soak не проведены |

Из AUDIT.md остаются открытыми 24 пункта P3 (крупные файлы, room password bcrypt 72-byte truncation, `/status` exposure, catalog pagination и др.) — в бэклог, не в этот план.

---

### Task 1: Починить сломанный тест library_store_test [R0]

**Files:**
- Modify: `test/library_store_test.dart:35-43`

**Interfaces:**
- Produces: зелёный `flutter analyze` и компилируемый тестовый suite; поведение `_guardOptions` не меняется — вместо мутации создаётся новый `OpenDatabaseOptions`.

- [x] **Step 1: Заменить мутацию на конструирование нового options**

```dart
  OpenDatabaseOptions? _guardOptions(OpenDatabaseOptions? options) {
    if (options == null) return null;
    final OnDatabaseConfigureFn? original = options.onConfigure;
    if (original == null) return options;
    return OpenDatabaseOptions(
      options.version,
      onConfigure: (Database db) async {
        await original(_AndroidStyleDatabase(db));
      },
      onCreate: options.onCreate,
      onUpgrade: options.onUpgrade,
      onDowngrade: options.onDowngrade,
      onOpen: options.onOpen,
      readOnly: options.readOnly,
      singleInstance: options.singleInstance,
      foreignKeys: options.foreignKeys,
    );
  }
```

- [x] **Step 2: Убрать лишний импорт**

Удалить строку `import 'package:sqflite/sqflite.dart';` (элементы уже приходят из `sqflite_common_ffi`) — закрывает info-находку analyzer.

- [x] **Step 3: Прогнать анализатор и тест**

Run: `flutter analyze && flutter test test/library_store_test.dart`
Expected: `No issues found!`, тест проходит.

- [x] **Step 4: Полный прогон**

Run: `flutter test`
Expected: все тесты проходят (247+ новых). Если полный прогон снова зависает без вывода >5 мин — расследовать отдельно до коммита.

- [x] **Step 5: Commit всей незавершённой работы Фазы 0**

Незакоммиченный дифф (19 файлов) функционально цел и покрыт тестами (183 server / новые Dart tests). Коммитить одной пачкой:

```bash
git add -A
git commit -m "feat: catalog sourceUrl recovery, dev public-web default, search overlay refactor"
```

---

### Task 2: Негативный кэш и per-user бюджет для _recoverDiscovery [N1]

**Files:**
- Modify: `server/catalog/service.js:362-388`
- Test: `server/tests/catalog.test.js`

**Interfaces:**
- Consumes: существующие `this.discoveryCache` (Map), `provider.resolveUrl(permalink)` → `{catalogId, ...track}` | null.
- Produces: приватные `this.recoveryFailures = new Map()` (key `${catalogId}|${permalink}` → expiresAt), `this.recoveryBudget = new Map()` (userId → {count, windowStart}); `_recoverDiscovery(catalogId, sourceUrl, userId)` — новая сигнатура; вызов из `_ensurePersistentTrack(catalogId, {sourceUrl})` прокидывает userId из ingest/play. Константы: `RECOVERY_FAILURE_TTL_MS = 60_000`, `RECOVERY_BUDGET_WINDOW_MS = 60_000`, `RECOVERY_BUDGET_MAX = 5` на пользователя на окно.

- [x] **Step 1: Пишем падающие тесты (TDD)**

В `server/tests/catalog.test.js` рядом с существующими recovery-тестами добавить три кейса:
1. Два подряд `/play` с одним и тем же `(catalogId, sourceUrl)` при недоступном апстриме → `resolveUrl` вызван ровно 1 раз (негативный кэш работает).
2. Шестой запрос за минуту от одного userId → 429 без вызова `resolveUrl` (бюджет).
3. Негативная запись истекает через TTL → второй resolve происходит (использовать fake timers или инъекцию clock, как это уже сделано в других тестах каталога).

```js
it('negative recovery result is cached for the TTL', async () => {
  // arrange: provider.resolveUrl resolves null once; spy counts calls
  await service.play('cat-missing', 'user-1', fakeReq, { sourceUrl: PERMALINK });
  await service.play('cat-missing', 'user-1', fakeReq, { sourceUrl: PERMALINK });
  expect(resolveUrlSpy).toHaveBeenCalledTimes(1);
});

it('recovery budget rejects after max attempts per user per window', async () => {
  for (let i = 0; i < RECOVERY_BUDGET_MAX; i += 1) {
    await service.play(`cat-missing-${i}`, 'user-1', fakeReq, { sourceUrl: PERMALINK });
  }
  await expect(
    service.play('cat-final', 'user-1', fakeReq, { sourceUrl: PERMALINK }),
  ).rejects.toMatchObject({ status: 429 });
});
```

- [x] **Step 2: Запустить, убедиться что падают**

Run: `cd server && npx jest tests/catalog.test.js -t "recovery"`
Expected: FAIL — негативного кэша/бюджета нет.

- [x] **Step 3: Минимальная реализация**

В конструкторе `CatalogService`: `this.recoveryFailures = new Map(); this.recoveryBudget = new Map();`

```js
_recoverDiscoveryAllowed(userId) {
  const now = Date.now();
  const bucket = this.recoveryBudget.get(userId);
  if (!bucket || now - bucket.windowStart >= RECOVERY_BUDGET_WINDOW_MS) {
    this.recoveryBudget.set(userId, { count: 1, windowStart: now });
    return true;
  }
  if (bucket.count >= RECOVERY_BUDGET_MAX) return false;
  bucket.count += 1;
  return true;
}

async _recoverDiscovery(catalogId, sourceUrl, userId) {
  const permalink = String(sourceUrl || "").trim();
  if (!isSoundCloudPermalink(permalink) ||
      typeof this.provider.resolveUrl !== "function") return null;
  const failKey = `${catalogId}|${permalink}`;
  const failedUntil = this.recoveryFailures.get(failKey);
  if (failedUntil && failedUntil > Date.now()) return null;
  if (!this._recoverDiscoveryAllowed(String(userId))) {
    const error = new Error("catalog recovery budget exceeded");
    error.status = 429; error.code = "CATALOG_RECOVERY_LIMIT";
    throw error;
  }
  const discovered = await this.provider.resolveUrl(permalink);
  if (!discovered || discovered.catalogId !== String(catalogId)) {
    this.recoveryFailures.set(failKey, Date.now() + RECOVERY_FAILURE_TTL_MS);
    return null;
  }
  return this.db.upsertCatalogTrack(discovered);
}
```

Вызывающие места (`ingest`, `play`) передают `req.authenticatedUserId` вниз. Map-ы чистить лениво при записи (удалять просроченные ключи раз в N записей), чтобы не копить память.

- [x] **Step 4: Тесты зелёные + регресс**

Run: `cd server && npm test -- --runInBand`
Expected: 183+3 passed, 23 suites.

- [x] **Step 5: Commit**

```bash
git add server/catalog/service.js server/tests/catalog.test.js
git commit -m "fix(server): negative cache and per-user budget for catalog discovery recovery"
```

---

### Task 3: P3-hardening сервера [N2+N3+N4] — одна пачка

**Files:**
- Modify: `server/catalog/soundcloud_provider.js:136-143,456`
- Modify: `server/catalog/downloader.js:136-176`
- Test: `server/tests/catalog.test.js`

- [x] **Step 1 (N2): unset NODE_ENV ≠ dev.**

> **Исполнено иначе (2026-08-26):** README владельца документирует «public-web включён в development, работает сразу после `npm start`», а `npm start` не задаёт `NODE_ENV` — отключать дефолт при unset значило бы сломать задокументированный dev-workflow. Вместо смены дефолта добавлены `publicWebFlagUnset()` и startup-warning `CATALOG public-web development default active`, делающий молчаливое включение скрейпинга видимым в логах.

- [x] **Step 2 (N3): раздельные whitelist.** Для сетевого `-i` передавать `-protocol_whitelist http,https,tcp,tls,crypto` перед input; отдельный invocation-путь обложки сохраняет `file`. Тест: assert массива аргументов (уже есть паттерн проверки argv в downloader-тестах).

- [x] **Step 3 (N4): artwork allowlist.** В `_normalizeTrack` валидировать итоговый artwork URL через тот же host-allowlist, что `ytdlp_adapter.js:274` (`i.sndcdn.com` и родственные); невалидный → `null`. Тест: track с чужим хостом → `artworkUrl === null`.

- [x] **Step 4: Полный прогон + audit**

Run: `cd server && npm run lint && npm test -- --runInBand && npm audit --audit-level=high`
Expected: 0 lint, все тесты, 0 vulns.

- [x] **Step 5: Commit**

```bash
git add server/catalog/ server/tests/
git commit -m "fix(server): tighten ffmpeg whitelist, artwork allowlist, safe public-web defaults"
```

---

### Task 4: P3-полировка клиента [C1–C4]

**Files:**
- Modify: `lib/shared/widgets/search_overlay.dart:17-19,166,187` (вернуть 48/44px)
- Modify: `lib/app/home_screen.dart:346,428,477-481,861`
- Test: обновить затронутые expectations в `test/search_overlay_test.dart`

- [x] **Step 1 (C1): вернуть высоты 48px бар / 44px чипы**; поправить golden-free widget-тесты, если фиксируют высоту.
- [x] **Step 2 (C2): обернуть оба debugPrint в `assert(() { ... })`** как уже сделано для `[Palette]`.
- [x] **Step 3 (C3): `if (!mounted) return;` перед setState в `.then`.**
- [x] **Step 4 (C4): кнопка настроек** — либо открыть заглушку General settings screen, либо скрыть кнопку до готовности (решение владельца; минимальный вариант — `SizedBox.shrink` + комментарий).
- [x] **Step 5: Verify + commit**

Run: `flutter analyze && flutter test test/search_overlay_test.dart test/home_screen_test.dart` (если файла нет — полный прогон)
Expected: 0 issues, все зелёные.

```bash
git add lib/ test/
git commit -m "fix(ui): restore touch targets, gate debug prints, guard setState"
```

---

### Task 5: Release-readiness [G1+G2] — процессы, не код

Не автоматизируется агентом полностью; чек-лист владельца:

- [ ] Заполнить `docs/release/GOVERNANCE_APPROVAL.json`: approvedBy/approvedAt/reviewReference/legal поля, sha256 privacy/terms документов (см. `docs/PRIVACY_AND_CONTENT_GOVERNANCE.md`).
- [ ] Развернуть реальный HTTPS/WSS endpoint (reverse proxy по PRODUCTION_RUNBOOK.md), обновить dart-defines APK с `.invalid` на боевой URL.
- [ ] Device smoke: установка/вход/room join/upload/playback на ≥2 реальных Android устройствах, разных сетях (Wi-Fi/LTE).
- [ ] Live operations drill: backup → verify → restore по BACKUP_RESTORE.md на staging-копии.
- [ ] `npm run release:gate` → зелёный (или осознанный owner-risk прогон с записью).
- [ ] Real-device soak 48ч + проверка upgrade/rollback подписи (ANDROID_SIGNING.md).

---

## Порядок исполнения и зависимости

```
Task 1 ──► Task 2 ──► Task 3
   │
   └──────────────► Task 4   (независимо)
Task 5 (параллельно, владелец)
```

## Журнал исполнения (2026-08-26)

| Task | Коммит | Результат |
|---|---|---|
| 1 | `0455329` | тест починен; analyzer 0 issues; Flutter 249/249 |
| 2 | `f007c1e` | негативный кэш 60с + бюджет 5/min/user (`CATALOG_RECOVERY_LIMIT`→429); Jest 186/186 на момент коммита |
| 3 | `02b0d02` | artwork allowlist, ffmpeg per-input whitelist, startup-warning dev-default; N2 исполнен как visibility-warning (см. пометку выше) |
| 4 | `c8f1bc7` | 48px бар / 44px чипы, assert-гейты debugPrint, mounted-guard, SnackBar вместо TODO |

Финальная верификация: `flutter analyze` 0 issues; `flutter test` 249/249;
server ESLint clean; Jest **190/190** (23 suites); `npm audit --audit-level=high`
0 vulnerabilities; `release:gate` падает строго по governance-PENDING (дизайн).

Dev APK: `build/app/outputs/flutter-apk/app-profile.apk`, 89 362 518 bytes,
profile, dart-defines LAN `192.168.0.13:4444`.

Task 5 остаётся за владельцем (governance/legal данные, боевой endpoint,
device smoke/soak) — автоматизации не подлежит.

## Self-review

- Покрытие: все находки таблицы имеют task (R0→1, N1→2, N2-N4→3, C1-C4→4, G1-G2→5). ✓
- Placeholder-скан: код присутствует для Task 1–2; Task 3–4 — точные файлы/строки/expected-результаты без «TBD». ✓
- Типы/имена: `RECOVERY_*` константы и сигнатура `_recoverDiscovery(catalogId, sourceUrl, userId)` согласованы между шагами. ✓
