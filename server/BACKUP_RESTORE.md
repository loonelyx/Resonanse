# SQLite production profile и backup/restore

Этот runbook описывает поддерживаемый контур данных Resonanse. Он покрывает
SQLite schema v5, `server/uploads` и `server/catalog-media`. Конфигурационные
секреты, reverse-proxy config и operational logs в backup автоматически не
включаются: их нужно хранить отдельно в зашифрованном secret/config backup.

## Гарантии runtime

- сервер держит эксклюзивный `<database>.lock` от начала инициализации до
  закрытия SQLite;
- второй Node-процесс с той же базой не запускается;
- lock живого PID и неизвестный/повреждённый lock обрабатываются fail closed;
- lock отсутствующего PID атомарно переносится и заменяется новым;
- SQLite работает в WAL, `foreign_keys=ON` включается на каждом соединении;
- `synchronous=FULL` используется в production, `NORMAL` — в dev/test;
- `PASSIVE` checkpoint запускается каждые 5 минут, а graceful shutdown делает
  `TRUNCATE` checkpoint перед закрытием;
- в production на POSIX каталог БД получает `0700`, DB/WAL/SHM/lock и backup —
  `0600`. На Windows POSIX mode не является ACL-гарантией: права каталога
  обязан ограничить оператор.

Настройки:

| Переменная | Default | Ограничение |
|---|---:|---|
| `RESONANSE_DB_PATH` | `server/resonanse.db` | абсолютный или относительный путь DB |
| `RESONANSE_DB_LOCK_PATH` | `<DB>.lock` | общий для server/restore/offline backup |
| `RESONANSE_DB_SYNCHRONOUS` | prod `FULL`, иначе `NORMAL` | `NORMAL`, `FULL`, `EXTRA`; prod не принимает `NORMAL` |
| `RESONANSE_DB_BUSY_TIMEOUT_MS` | `5000` | 100–60000 |
| `RESONANSE_DB_WAL_AUTOCHECKPOINT_PAGES` | `1000` | 1–100000 |
| `RESONANSE_DB_JOURNAL_SIZE_LIMIT_BYTES` | `67108864` | 1 MiB–1 GiB |
| `RESONANSE_DB_CHECKPOINT_INTERVAL_MS` | `300000` | 10 секунд–24 часа |
| `RESONANSE_BACKUP_DIR` | `server/backups` | default output CLI |

## Два режима backup

### 1. Online SQLite-only

Допустим при работающем сервере. Используется SQLite Online Backup API, поэтому
WAL учитывается корректно. Результат консистентен внутри SQLite, но не содержит
аудиофайлы.

PowerShell:

```powershell
cd server
npm run db:backup -- --output D:\backups\resonanse-online.sqlite3
npm run db:verify -- --backup D:\backups\resonanse-online.sqlite3
```

Bash:

```bash
cd server
npm run db:backup -- --output /srv/backups/resonanse-online.sqlite3
npm run db:verify -- --backup /srv/backups/resonanse-online.sqlite3
```

Создаются:

- `resonanse-online.sqlite3` — завершённый SQLite snapshot;
- `resonanse-online.sqlite3.manifest.json` — schema version, размер, SHA-256,
  timestamp и consistency marker.

### 2. Полный offline bundle с media

Используется для disaster recovery. Сначала остановите сервер. Флаг
`--include-media` сам захватывает DB lock, поэтому команда откажется работать,
если сервер ещё жив, и не даст серверу стартовать посреди копирования.

```powershell
cd server
npm run db:backup -- `
  --output D:\backups\resonanse-full.sqlite3 `
  --include-media
npm run db:verify -- `
  --backup D:\backups\resonanse-full.sqlite3 `
  --media
```

Дополнительно создаётся `resonanse-full.sqlite3.media/`:

```text
room-uploads/   копия RESONANSE_UPLOADS_DIR
catalog-media/  копия RESONANSE_CATALOG_MEDIA_DIR без .staging
```

Каждый regular file записан в manifest с относительным путём, размером и
SHA-256. Symlink и специальные filesystem entries запрещены. `.staging`
исключён намеренно: незавершённые ingest jobs восстанавливаются очередью, а не
частичными файлами.

После успешной проверки скопируйте весь набор — DB, manifest и `.media` — в
зашифрованное off-host хранилище. Один локальный диск не считается backup.

## Проверка

Обычная проверка выполняет:

1. SHA-256 и размер SQLite по manifest;
2. `PRAGMA integrity_check`;
3. `PRAGMA foreign_key_check`;
4. точное соответствие schema v5;
5. с `--media` — SHA-256/size/path inventory сохранённой `.media` копии.

После ручного восстановления media roots их можно сверить с manifest:

```powershell
npm run db:verify -- `
  --backup D:\backups\resonanse-full.sqlite3 `
  --media `
  --media-target
```

`--media-target` читает пути из текущих `RESONANSE_UPLOADS_DIR` и
`RESONANSE_CATALOG_MEDIA_DIR`; `.staging` при сравнении каталога игнорируется.

## Restore drill

Restore всегда выполняется при остановленном сервере. Команда захватывает тот же
process lock, требует manifest и явный `--force`, повторно проверяет snapshot,
копирует его во временный файл рядом с target, fsync-ит и проверяет staging.

```powershell
cd server
npm run db:restore -- `
  --backup D:\backups\resonanse-full.sqlite3 `
  --db D:\resonanse-data\resonanse.db `
  --force
```

Существующие DB/WAL/SHM не удаляются. Они перемещаются с согласованными именами:

```text
resonanse.db.pre-restore-<timestamp>
resonanse.db.pre-restore-<timestamp>-wal
resonanse.db.pre-restore-<timestamp>-shm
```

Если установка или финальная integrity-проверка не проходит, код возвращает
старый набор на место, а не оставляет частично установленную базу. Не удаляйте
`pre-restore` до завершения smoke test.

CLI восстанавливает SQLite, но не перезаписывает media roots автоматически. Для
полного drill при всё ещё остановленном сервере:

1. переименуйте текущие uploads/catalog-media в каталоги с
   `.pre-restore-<timestamp>`;
2. скопируйте `room-uploads` и `catalog-media` из `<backup>.media` в пути,
   заданные environment;
3. выполните `db:verify -- --backup ... --media --media-target`;
4. запустите сервер и проверьте `/status`, login, catalog library и playback;
5. при ошибке остановите сервер, верните сохранённые DB и media roots;
6. удаляйте pre-restore copies только после установленного retention window.

Такое разделение намеренно: массовая замена media — потенциально очень большая
и destructive операция, поэтому она остаётся явной операторской процедурой.

## Production permissions

На Linux запускайте сервис отдельным непривилегированным пользователем и храните
DB/media/backup вне checkout, например `/srv/resonanse/data`. Проверьте:

```bash
stat -c '%a %U:%G %n' /srv/resonanse/data /srv/resonanse/data/resonanse.db
```

На Windows ограничьте NTFS ACL service account и администраторами, например
через `icacls`; `chmod` из Node не заменяет Windows ACL. Backup directory должен
иметь те же или более строгие ограничения.

## Автоматизация и retention

- запускайте online DB backup чаще требуемого RPO;
- делайте полный offline bundle перед schema/deploy изменениями и периодически
  по утверждённому окну обслуживания;
- всегда запускайте `db:verify`, а не считайте успешный copy доказательством;
- шифруйте off-host copies и тестируйте decrypt;
- задайте численные RPO/RTO и retention до production;
- account deletion не переписывает старые backup: срок хранения и уничтожение
  backup должны быть частью privacy policy;
- минимум раз на релиз выполняйте restore drill в новом пустом каталоге и не
  подменяйте им backup текущей production базы.

Нельзя копировать live `.db` обычным `Copy-Item`/`cp`: в WAL могут находиться
подтверждённые транзакции, которых нет в основном файле. Используйте только этот
CLI или другую документированную SQLite Backup API процедуру.
