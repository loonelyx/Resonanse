# Production logging policy

Resonanse writes one JSON object per line to stdout. The process does not own
log files or rotation: systemd/journald, a container runtime or a dedicated
shipper must enforce retention and access.

Each record contains `timestamp`, `level`, `event` and, when applicable,
`requestId`, `connectionId` and redacted `details`. HTTP responses return the
generated correlation value in `X-Request-Id`. Client-provided request IDs are
not trusted. Values labelled `user`, `owner`, `room`, `activeRoom`, `leader`,
`catalog`, `file` or `track`, bearer credentials, media tickets/signatures and
common private device paths are removed before output.

Production policy:

- do not log chat text, passwords, recovery keys, access/refresh tokens,
  invite codes, upload/media tickets or full request bodies;
- keep application logs for 14 days by default and security/audit events for at
  most 30 days unless a documented incident requires a legal hold;
- restrict read access to the service operator and incident responders;
- encrypt off-host log transport/storage and record administrative access;
- search and delete correlated account data during a verified erasure request;
- never enable `RESONANSE_TEST_ACCESS_LOGS` outside isolated tests.

Example journald limits in `/etc/systemd/journald.conf.d/resonanse.conf`:

```ini
[Journal]
SystemMaxUse=2G
MaxRetentionSec=14day
Compress=yes
Seal=yes
```

Apply with `systemctl restart systemd-journald`. Before a release, send a sample
of signup/login/profile/room/upload/catalog failures through the actual log
pipeline and verify that secrets and stable account/room IDs are absent.
