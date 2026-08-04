# Лидерство в комнатах

> Дата сверки: 2 августа 2026 года. Документ описывает реализованный и
> покрытый integration-тестами инвариант.

## Роли и основной инвариант

- `ownerId` задаётся сервером из authenticated user при `POST /rooms` и не
  меняется в течение жизни комнаты.
- Создатель атомарно записывается как `owner_id` и первоначальный `leader_id`.
- `leaderId` разрешает `requestUploadToken`, `play`, `pause`, `seek`, `track`,
  `transferLeadership` и `playlistEnded`.
- Гость, reconnect и дополнительный socket владельца не могут присвоить
  лидерство автоматически.
- Клиентские `ownerId/leaderId` не являются authority; решение принимает
  серверное состояние комнаты.

Владелец остаётся лидером, пока сам явно не передаст управление либо пока не
закроется его последний socket в этой комнате. Если лидерство было передано,
возвращение владельца не возвращает его автоматически.

## Первоначальное лидерство

Runtime восстанавливает лидера как `dbRoom.leader_id || dbRoom.owner_id`.
Поэтому даже если гость публичной комнаты подключился раньше создателя, он
видит `leaderId = ownerId` и получает `leader_required` на управляющую команду.
После входа владельца лидер не меняется.

Regression test покрывает сценарий guest-first → guest не лидер → owner join →
owner управляет комнатой.

## Явная передача

Текущий лидер отправляет:

```json
{
  "type": "transferLeadership",
  "targetUserId": "user_456"
}
```

Target обязан быть текущим участником. Сервер сначала сохраняет полный room
state, затем меняет `leaderId`, увеличивает `stateVersion` и рассылает
`leaderChanged` с
`reason: "transferred"` и после этого принимает leader-only команды только от
нового лидера. Владелец остаётся `ownerId`, но перестаёт быть `leaderId`.

## Передача после выхода

Когда у вышедшего пользователя закрыт последний socket этой комнаты:

1. один закрывшийся socket удаляется, но membership сохраняется, если у этого
   пользователя остался другой socket в комнате;
2. если вышел текущий лидер и участники остались, одна `BEGIN IMMEDIATE`
   транзакция удаляет membership, выбирает по `joined_at ASC, id ASC` самого
   раннего оставшегося участника и записывает его `leader_id`;
3. только после commit runtime удаляет ушедшего участника и меняет лидера;
4. при SQLite failure комната не продолжает работу: runtime закрывается с
   `persistence_error`, а room ID блокируется для join до рестарта;
5. участникам отправляется `leaderChanged`;
6. если участников нет, комната деактивируется одной lifecycle-транзакцией.

```json
{
  "type": "leaderChanged",
  "oldLeaderId": "user_123",
  "newLeaderId": "user_456"
}
```

## Несколько sockets

Несколько sockets одного user учитываются: membership/leadership не передаются,
пока не закрыт последний socket пользователя в этой комнате. DB-таблица
`active_user_rooms` и immediate transactions атомарно запрещают одному account
одновременно оказаться в разных активных комнатах.

Все room-bound сообщения разных sockets, явная/автоматическая передача и
disconnect-cleanup выполняются через одну per-room Promise chain. Это сохраняет
порядок изменений памяти, SQLite и broadcast даже при двух сокетах лидера.

## Persistence

`updateRoomState` получает полный набор `currentTrack`, `isPlaying`, `position`,
`lastStartedAt`, `leaderId` и обновляет только активную комнату; передача
лидерства не отправляет partial object, который мог бы затереть playback state.
Явная передача работает write-before-mutate/broadcast, а автоматическая — общей
транзакцией membership+succession. DB writes проходят общий scheduler, а room
operations — отдельную очередь комнаты.

## Причины закрытия

В runtime встречаются причины `leader_left_empty`, `empty`, `playlist_ended`,
`account_deleted`, `persistence_error` и server lifecycle причины. Эти строки —
диагностический protocol detail; UI должен иметь безопасный fallback для новых
значений. `persistence_error` означает fail-closed quarantine, а не успешное
сохранение закрытия комнаты.

История исходных дефектов и regression coverage: [../AUDIT.md](../AUDIT.md).
