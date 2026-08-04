# Data export, deletion and restore reconciliation

## Export

Пользователь получает собственную копию через Android UI/API. Operator check:

```bash
curl --fail --show-error \
  -H 'x-resonanse-client: Resonanse' \
  -H 'x-resonanse-protocol: 1' \
  -H 'Authorization: Bearer <USER_ACCESS_TOKEN>' \
  https://api.example.org/account/export \
  --output resonanse-account-export.json
```

Проверить, что export не содержит `token_secret`, `password_hash`,
`ownership_hash`, raw IP, auth abuse keys или media signing secrets.

## Live deletion drill

1. Создать test account, room/chat, catalog membership, block и report.
2. Создать проверенный backup и записать его manifest SHA-256.
3. Удалить аккаунт штатным Android flow с паролем/recovery key.
4. Убедиться: `/profile` возвращает 401, WS закрыт, owned room отсутствует,
   authored chat удалён, catalog membership удалён, unreferenced media удалено.
5. Убедиться: локальная account-scoped SQLite, artwork и recovery namespace
   очищены; другой Android account не затронут.
6. Проверить, что moderation record потерял user link, comment и evidence.

## Backups и восстановление

Удалённые данные могут оставаться только в зашифрованных backup до ротации:
7 daily, 4 weekly, 6 monthly. Внешний encrypted deletion registry должен
содержать user ID, request time, completion time и крайний backup-expiry без
пароля, recovery key или содержимого аккаунта.

После любого restore и до открытия traffic:

1. проверить backup штатным `npm run db:verify`;
2. применить все deletion registry entries новее backup timestamp через
   контролируемую operator procedure;
3. повторить запросы отсутствия profile/chat/catalog данных;
4. удалить восстановленные media files, на которые больше нет DB references;
5. записать operator, время, backup checksum и результат reconciliation.

Если deletion registry не существует или не проверен, restore нельзя считать
privacy-safe, а production traffic нельзя открывать.

## Запрос через оператора

Запрос идентифицируется только после безопасной проверки владения аккаунтом.
Нельзя просить пользователя прислать пароль, access token или recovery key.
Целевой срок ответа и обязательные сроки юрисдикции заполняются в подписанном
governance record.
