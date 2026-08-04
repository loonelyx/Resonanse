# Resonanse protocol contracts

`openapi.json` is the HTTP contract and `websocket.schema.json` is the full-duplex
room protocol contract. Both describe protocol version `1` and are checked by
`server/tests/contracts.test.js` against the route/event inventory.

Every native HTTP request except infrastructure/media routes sends
`x-resonanse-client: Resonanse` and `x-resonanse-protocol: 1`. Authenticated
routes additionally use `Authorization: Bearer ...`. WebSocket connects with a
one-time ticket, never the long-lived Bearer token, then the first application
message is `join`.

Compatibility rules:

- additive optional fields are allowed within protocol v1;
- changing meaning/type, removing a field, adding a required field, changing
  authentication or changing leader/order semantics requires protocol v2;
- server publishes `protocolVersion` and `minSupportedProtocolVersion` in
  `/status`; client blocks versions below the minimum before room use;
- unknown WS message types are ignored by the client and counted/rejected by the
  server according to its protocol budget;
- stable machine error codes use lower snake case; localized `error`/`message`
  text is display-only and must not drive client branching.

Important machine codes currently include `auth_rate_limited`,
`signup_invite_required`, `signup_disabled`, `recovery_already_used`,
`governance_unavailable`, `policy_acceptance_required`, `account_suspended`,
`owner_has_active_room`, `upload_probe_busy`, `room_closed`,
`leadership_changed`, `catalog_disabled`, catalog quota/tool/provider codes,
moderation `invalid_report`/`report_*` codes, and WS join reasons
`invalid_password`, `room_full`, `already_in_room`, `room_not_found`.

When changing a route or WS type, update server validation/handler, Flutter
parser/sender, the relevant contract, protocol tests and user-facing migration
notes in the same change.
