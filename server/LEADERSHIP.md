# Передача лидерства в комнатах

## Поведение при выходе лидера

Когда лидер комнаты выходит, происходит автоматическая передача лидерства:

1. **Если в комнате остались участники:**
   - Лидерство передаётся участнику, который дольше всех находится в комнате
   - Определяется по полю `joined_at` в таблице `room_participants`
   - Все участники получают уведомление `leaderChanged`

2. **Если комната пустая:**
   - Комната автоматически удаляется
   - Причина: `leader_left_empty`

## Серверная логика

```javascript
// При выходе лидера
if (room.leaderId === userId) {
  if (room.users.length === 0) {
    // Удаляем пустую комнату
    await clearRoom(roomId, 'leader_left_empty');
  } else {
    // Получаем участников, отсортированных по времени присоединения
    const participants = await db.getRoomParticipantsSortedByJoinTime(roomId);
    
    // Новый лидер - первый в списке (самый старый участник)
    const newLeader = participants[0];
    room.leaderId = newLeader.user_id;
    
    // Обновляем в БД
    await db.updateRoomState(roomId, { leaderId: room.leaderId });
    
    // Уведомляем всех
    broadcastToRoom(roomId, {
      type: 'leaderChanged',
      oldLeaderId: userId,
      newLeaderId: room.leaderId,
    });
  }
}
```

## WebSocket сообщение

**Server → Client:**
```json
{
  "type": "leaderChanged",
  "oldLeaderId": "user_123",
  "newLeaderId": "user_456"
}
```

## Клиентская обработка (Flutter)

```dart
case 'leaderChanged':
  final String oldLeaderId = data['oldLeaderId']?.toString() ?? '';
  final String newLeaderId = data['newLeaderId']?.toString() ?? '';
  leaderId = newLeaderId;
  notifyListeners();
  break;
```

## Логирование

```
[2026-05-03T11:29:19.970Z] ROOM leader transferred | room=room_123 oldLeader=user_123 newLeader=user_456
```

## Причины удаления комнаты

- `leader_left_empty` - Лидер вышел, комната пустая
- `leader_left_no_participants` - Лидер вышел, нет участников в БД
- `leader_left_error` - Ошибка при передаче лидерства
- `empty` - Комната опустела (не связано с лидером)
