# Этап 07. Безопасность iOS-клиента

## Границы проверки

- Начни с `Packages/MeetSpaceKit/Sources/Storage/KeychainStore.swift` и `Packages/MeetSpaceKit/Sources/API/Authentication.swift`. Проследи путь access token и cookie от входа до обновления, выхода и удаления аккаунта. Проверь привязку к серверу и пользователю, сохранение атрибутов Keychain после обновления и состав метаданных в UserDefaults. Проверь очистку временных вложений и кэшей конкретного аккаунта, включая сценарий отмены.
- Сверь нормализацию адреса в `Packages/MeetSpaceKit/Sources/Core/ServerOrigin.swift` с HTTP- и WebSocket-транспортами. Проверь HTTPS/WSS, ATS, стандартную проверку сертификатов, перенаправления, адреса вложений и подписанные ссылки скачивания. Проверь отсутствие токенов, параметров билета, паролей и содержимого переписки в логах.
- Сопоставь обработку уведомлений в `App/MeetSpaceAppDelegate.swift` с маршрутизацией приглашений и контекстом аккаунта. Проверь разрешения и общую группу приложения и ReplayKit-расширения в `App/MeetSpace.entitlements` и `BroadcastExtension/MeetSpaceBroadcast.entitlements`. Сверь назначение разрешений и декларации конфиденциальности в обоих targets.
- Для зависимостей проверь версии из `Packages/MeetSpaceKit/Package.swift` с фиксацией ревизий в `Packages/MeetSpaceKit/Package.resolved`. Для встроенного SSH-установщика проверь доверие к ключу хоста в `Packages/MeetSpaceKit/Sources/Installer/NativeInstallerTransport.swift` и подпись ресурсов в `Packages/MeetSpaceKit/Sources/Installer/InstallerBundle.swift`. Для воспроизведения используй локальные фикстуры.

## Сценарии и проверки

На тестовых данных проверь отзыв сессии, блокировку пользователя, переключение аккаунта, ссылку другого сервера и очистку push-регистрации при удалении учётной записи. Для LDAP проверяй представление ошибок, если выбранный контракт предусматривает такой вход.

Примеры пакетных регрессий на хосте:

```sh
swift test --package-path Packages/MeetSpaceKit --filter 'fiveAccountsPerOriginAndMetadataContainNoSessionSecrets|refreshRejectsChangedAccountAndMalformedCookie|authenticatedFileURLCannotEscapeAccountOriginOrConversation|signedDownloadNeverReceivesBearerAndRejectsCorruptBytes|productionTransportsRejectUnencryptedEndpointsBeforeNetworking'
```

Для проверки реального API Keychain на iOS получи UDID доступного симулятора через `xcrun simctl list devices available` и подставь его вместо `<UDID>`:

```sh
xcodebuild test -project MeetSpace.xcodeproj -scheme MeetSpace-Debug -destination 'platform=iOS Simulator,id=<UDID>' -only-testing:MeetSpaceTests/Stage08SecurityKeychainTests
```

## Приёмка

Системная проверка TLS действует, секреты остаются в защищённом хранилище и привязаны к аккаунту. Выявленные P0/P1 должны иметь исправление и регрессионный тест. В `audit-reports/STAGE_07_REPORT.md` укажи проверенную границу доверия, основание вывода, остаточный риск и среду проверки. Приводи обезличенные доказательства.
