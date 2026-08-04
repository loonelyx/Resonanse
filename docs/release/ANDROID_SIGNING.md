# Android release signing

Постоянный release-ключ создан 4 августа 2026 года и хранится вне
репозитория:

```text
C:\Users\Max\.resonanse-release\resonanse-release.p12
```

Alias: `resonanse_release`. Публичные параметры сертификата находятся в
`ANDROID_SIGNING_CERTIFICATE.json`. Пароли в репозитории, логах и документации
не хранятся.

Локальный пароль сохранён в
`C:\Users\Max\.resonanse-release\release-signing.credential.xml` через Windows
DPAPI. Этот файл открывается только тем же Windows-пользователем на том же
компьютере. ACL каталога отключает наследование и оставляет полный доступ только
текущему пользователю.

> DPAPI-файл не является резервной копией. Потеря Windows-профиля, компьютера,
> keystore или пароля навсегда лишит возможности выпускать обновления поверх уже
> установленного APK. Сохраните `.p12` и пароль отдельно в двух защищённых
> местах. Никогда не отправляйте их в Telegram и не добавляйте в Git.

## Локальная сборка

Gradle сначала читает `CM_KEYSTORE_*` из environment, затем использует
`android/key.properties` только как локальный fallback. Это не позволяет старому
development key незаметно перекрыть release credentials CI. Дополнительно каждая
release-задача сверяет SHA-256 сертификата с зафиксированным fingerprint и падает
при любом другом ключе; debug/profile эта проверка не затрагивает.

```powershell
$signingDir = 'C:\Users\Max\.resonanse-release'
$credential = Import-Clixml "$signingDir\release-signing.credential.xml"
$signingPassword = $credential.GetNetworkCredential().Password

$env:CM_KEYSTORE_PATH = "$signingDir\resonanse-release.p12"
$env:CM_KEYSTORE_PASSWORD = $signingPassword
$env:CM_KEY_ALIAS = $credential.UserName
$env:CM_KEY_PASSWORD = $signingPassword

try {
  flutter build apk --release `
    --dart-define=API_BASE_URL=https://api.example.org `
    --dart-define=WS_URL=wss://api.example.org
} finally {
  $env:CM_KEYSTORE_PATH = ''
  $env:CM_KEYSTORE_PASSWORD = ''
  $env:CM_KEY_ALIAS = ''
  $env:CM_KEY_PASSWORD = ''
  $signingPassword = $null
}
```

После сборки обязательно выполнить `apksigner verify --verbose --print-certs` и
сверить certificate SHA-256 с
`29fc301b471ffafd3693e35f7a8cfe76118b8318ff089d5d84f5ddc29c483b9a`.

## Текущий локальный кандидат

`dist/resonanse-1.0.0+6-signed-NONFUNCTIONAL-API-PLACEHOLDER.apk` подписан этим
ключом и прошёл `apksigner`, но собран с зарезервированными адресами
`https://api.resonanse.invalid` и `wss://api.resonanse.invalid`. Он предназначен
для проверки подписи и процесса сборки, а не для раздачи пользователям: сетевые
функции в нём заведомо не работают. Рядом находится SHA-256 файла.
