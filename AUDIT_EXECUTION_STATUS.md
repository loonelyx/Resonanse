# Результаты выполнения плана аудита

Дата: 2026-09-06

## Свежая проверка после последних изменений

- `flutter analyze` — **0 issues**.
- `dart format --output=none --set-exit-if-changed lib test` — **160 файлов, 0 изменений**.
- `flutter test` — **435 passed, 2 skipped**.
- `npm run lint` — **успешно**.
- `npm test -- --runInBand` — **29 suites, 245 tests passed**.
- `node scripts/bench-indexes.js` — реально выполнен на 40k messages / 40k reports / 20k tracks:
  - chat write: **x59.5**;
  - catalog prune: **x450.1**;
  - stored filename count: **x15.0**;
  - chat export: **x3.5**.
- `git diff --check` — чисто.
- Release APK с pinned signing certificate — собран.
- Split-per-ABI APK — собраны: arm64 **24,298,009 bytes**, armeabi-v7a **22,083,831 bytes**, x86_64 **25,766,058 bytes**.

## Выполнено в этом проходе

1. Исправлен Windows Flutter asset manifest: glob `assets/icon/*.svg` заменён явным списком SVG.
2. Добавлены timeout cleanup callbacks для `_playCatalogTrack`, `setLocalPlaybackIntent` и `stop`.
3. `prepareRoomPlayback` получил bounded exponential backoff; добавлен focused test.
4. `_pendingServerCopies` ограничен 512 элементами; добавлен bounded-queue test.
5. Frame-level debug logging `RoomController` выполняется только в assert/debug режиме.
6. Добавлен migration test наличия v8 indexes, отсутствия redundant indexes и `sqlite_stat1`.
7. После этих изменений снова прогнаны полный Flutter suite и полный Node suite.

## Осталось

### Кодовые пункты

- `/account/export` по-прежнему собирает полный JSON в памяти — редкий endpoint, оставлен без рискованного streaming refactor.
- Prepared statements не внедрены: отдельный benchmark не показал достаточно доказанной отдачи для широкого refactor.
- `getTrack` не объединён в JOIN — небольшой выигрыш, текущие параллельные запросы сохраняют поведение.
- Остались второстепенные линейные обходы карт и отдельные оптимизации structured logger.
- Среда не позволяет выполнить device frame profiling, jank/heat measurement и long-running server soak.

## Состояние рабочего дерева

Изменения не коммитил и не пушил. В рабочем дереве есть намеренный большой remediation diff, а также:

- `plan.md` в корне проекта;
- `.hermes/plans/2026-09-06_111748-finish-performance-audit.md`;
- тестовый benchmark `server/scripts/bench-indexes.js`;
- новые focused tests для full player/prefetch и изменения текущих тестов.

План в корне: `D:\.cursor\projects\Resonanse\plan.md`.
