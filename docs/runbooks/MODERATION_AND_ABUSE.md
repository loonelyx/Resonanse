# Moderation and abuse response

`RESONANSE_MODERATION_TOKEN` — отдельный минимум 32-byte secret. Он хранится
только в operator secret store, не попадает в APK, Nginx access log и metrics.

## Queue

```bash
curl --fail --show-error \
  -H 'x-resonanse-moderation-token: <TOKEN>' \
  'https://api.example.org/admin/moderation/reports?status=open&limit=100'
```

Рассматривать oldest-first. Не копировать evidence в Telegram/личные заметки.
Категории violence/illegal content проверяются первыми. Срочная достоверная
угроза жизни эскалируется по применимому праву; оператор не обещает emergency
response внутри приложения.

## Решение

```bash
curl --fail --show-error -X PATCH \
  -H 'content-type: application/json' \
  -H 'x-resonanse-moderation-token: <TOKEN>' \
  --data '{"status":"reviewed","resolutionNote":"bounded note"}' \
  https://api.example.org/admin/moderation/reports/<REPORT_ID>
```

Статусы: `open`, `reviewed`, `actioned`, `dismissed`. Note — максимум 500
символов, без credentials и лишних персональных данных.

Временная suspension:

```bash
curl --fail --show-error -X PUT \
  -H 'content-type: application/json' \
  -H 'x-resonanse-moderation-token: <TOKEN>' \
  --data '{"durationHours":24,"reason":"harassment"}' \
  https://api.example.org/admin/moderation/users/<USER_ID>/suspension
```

Она отзывает WS tickets и текущие sockets; HTTP middleware возвращает
`account_suspended`. Снять её можно `DELETE` по тому же URL.

## Target SLA до утверждения владельцем

- credible immediate harm: первичная проверка до 1 часа;
- illegal content/security abuse: до 24 часов;
- harassment/spam/copyright: до 72 часов;
- appeal: отдельный запрос через официальный operator contact.

Это operational targets, не юридическое обещание. До release владелец назначает
primary/backup moderator и проводит drill: report → review → suspension →
unsuspend → retention cleanup.
