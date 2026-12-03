# Этап 01. Аудит архитектуры MeetSpace для iOS

**Результат этапа — PASS.** Все обязательные проверки этапа прошли. В проверенных сценариях открытых ошибок P0 и P1 нет.

3 декабря 2026 года. Исходная ревизия `78d939650200ea337cf9e9956fa6e93ee42ab870`, ветка `codex/workspace-design-nov22`, версия приложения `0.2.18`. До начала аудита рабочее дерево было чистым. Инструменты проверки — Xcode 27.2 (27B52), Apple Swift 6.4.2, macOS arm64 и симуляторы iPhone 17 и iPhone 18 Pro с iOS 27.2.

## Подтверждённые ошибки приложения

Исправлены пять ошибок в пользовательских сценариях — две P1 и три P2. Для каждой удалось воспроизвести сбой тестом на прежней реализации и получить успешный результат после правки.

### P1. Смена личного чата во время обновления

После перехода из A в B отложенное обновление A снова делало A текущим. Тест зафиксировал отправку нового текста по адресу A.

Модель запоминает выбранный диалог при переходе и отбрасывает обновления другого диалога. Тест проверяет и выбранный чат B, и адрес запроса отправки.

`queuedRefreshFromPreviousChatCannotRedirectOutgoingMessage`. [Реализация](../Packages/MeetSpaceKit/Sources/Features/MessagingModel.swift) · [Тесты переписки](../Packages/MeetSpaceKit/Tests/IntegrationTests/SessionWorkspaceTests.swift)

### P1. Ошибка при входе во встречу по ссылке

Сервер подтверждал вступление. Если затем чтение встречи или её запуск организатором возвращали HTTP 503, клиент закрывал сценарий с ошибкой и отправлял ноль запросов выхода.

Клиент запоминает идентификатор подтверждённого участия и запрашивает выход. Если сервер недоступен, следующая попытка входа сначала повторяет выход. Закрытие рабочего пространства также ожидает или повторяет выход. Проверены обе точки отказа, повторная потеря сети и закрытие аккаунта.

`conferenceWorkspaceFailedInviteSetupLeavesBeforeRetry`, `conferenceWorkspaceRetriesUnconfirmedInviteDepartureBeforeAnotherJoin`, `conferenceWorkspaceCloseRetriesUnconfirmedInviteDeparture`. [Реализация](../Packages/MeetSpaceKit/Sources/Features/ConferenceWorkspace.swift) · [Тесты конференций](../Packages/MeetSpaceKit/Tests/IntegrationTests/ConferenceWorkspaceTests.swift)

### P2. Прочтение после закрытия диалога

Пользователь успевал выйти до первой успешной загрузки. После восстановления связи клиент отправлял отметку о прочтении для скрытого чата.

Видимость теперь привязана к выбранному идентификатору с момента открытия. Тест регистрирует ноль запросов отметки после ухода и один при повторном открытии.

`closingUnloadedChatPreventsReadOnRetryUntilReopened`. [Экран переписки](../Packages/MeetSpaceKit/Sources/Features/LiveMessagesView.swift) · [Тест](../Packages/MeetSpaceKit/Tests/IntegrationTests/SessionWorkspaceTests.swift)

### P2. Выход из неактивного аккаунта с повреждённой сессией

Ошибка декодирования сохранённой сессии прерывала выход до удаления локальной записи.

Выбранный аккаунт удаляется с устройства. Пользователь видит, что отзыв сессии на сервере не подтверждён. Тест проверяет сохранность текущего рабочего пространства и его учётных данных. Ошибки самого чтения хранилища по-прежнему передаются вызывающему коду.

`logoutRemovesUnreadableInactiveSessionAndKeepsCurrentWorkspace`. [Реализация](../Packages/MeetSpaceKit/Sources/Features/IdentityModel.swift) · [Тест](../Packages/MeetSpaceKit/Tests/IntegrationTests/SessionWorkspaceTests.swift)

### P2. Потеря маршрута регистрации

После выбора другого сервера форма регистрации переключалась на вход. Каталог деморежима позволял открыть форму авторизации без выбранного сервера.

Модель сохраняет выбранную форму, направляет на проверку адреса и возвращает к исходному действию. Проверены регистрация при смене сервера, вход и регистрация из деморежима с пустой конфигурацией.

`registrationReturnsToRegistrationAfterChangingServer`, `demoCatalogChoosesServerBeforeOpeningRequestedAuthForm`. [Модель](../Packages/MeetSpaceKit/Sources/Features/AppModel.swift) · [Экран](../Packages/MeetSpaceKit/Sources/Features/MeetSpaceRootView.swift) · [Тесты](../Packages/MeetSpaceKit/Tests/FeaturesTests/AppModelTests.swift)

## Архитектура и границы состояния

- **Запуск и зависимости.** `MeetSpaceApp` создаёт одну корневую модель. Рабочая конфигурация подключает клиент API, Keychain, файловое хранилище, WebSocket и медиасервисы. В Debug аргумент `-uitesting` выбирает фикстуры. Демоинтерфейс использует отдельный набор данных. [Точка входа](../App/MeetSpaceApp.swift) · [Сборка зависимостей](../Packages/MeetSpaceKit/Sources/Features/AppModel.swift) · [Фикстуры](../App/UITestDependencies.swift)
- **Модули.** В пакете десять модулей приложения. API и Storage зависят от Core, Realtime использует Core и API, Media связывает WebRTC с Broadcast, Calling использует Media. Features собирает пользовательские сценарии. Расширение ReplayKit имеет отдельную точку входа. Минимальная версия приложения — iOS 18. [Манифест](../Packages/MeetSpaceKit/Package.swift) · [Конфигурация Xcode](../scripts/generate_xcode_project.py) · [Расширение](../BroadcastExtension/SampleHandler.swift)
- **Аккаунт и навигация.** `IdentityModel.restore` восстанавливает выбранную запись, `install` создаёт модели аккаунта. Каждая вкладка владеет своим стеком переходов. При смене аккаунта корневой экран очищает все три стека. Проверены восстановление двух аккаунтов с разными серверами, закрытие прежнего клиента и сохранность второго аккаунта при выходе. [Модель аккаунта](../Packages/MeetSpaceKit/Sources/Features/IdentityModel.swift) · [Корневой экран](../Packages/MeetSpaceKit/Sources/Features/MeetSpaceRootView.swift) · [Вкладки](../Packages/MeetSpaceKit/Sources/Features/WorkspaceView.swift)
- **Переписка и файлы.** Модель чата владеет выбранным диалогом, историей, очередью отправки и задачей прочтения. Проверены запоздалый результат истории, повтор отправки с тем же идентификатором и отмена загрузки до финализации. На локальном сервере два клиента обменялись сообщениями через WebSocket. Получатель скачал вложения из личного и группового чата, содержимое побайтово совпало с оригиналом. [Модель](../Packages/MeetSpaceKit/Sources/Features/MessagingModel.swift) · [Сценарий с сервером](../Packages/MeetSpaceKit/Tests/IntegrationTests/LoopbackContractTests.swift)
- **Звонки и фон.** `ConferenceWorkspace` управляет входом и выходом, `ConferenceSession` владеет медиасессией. Жизненным циклом прямого звонка управляет `DirectCallCoordinator`. Корневой экран отдельно передаёт им изменения фазы приложения. Тесты охватывают отмену исходящего звонка, запоздалое принятие после закрытия аккаунта и уход в фон во время ожидания разрешения на захват. [Конференция](../Packages/MeetSpaceKit/Sources/Features/ConferenceSession.swift) · [Прямые звонки](../Packages/MeetSpaceKit/Sources/Features/DirectCallCoordinator.swift)
- **Проверка мест возможного падения.** Просмотрены принудительные извлечения значений и построение словарей по уникальному ключу в затронутых путях. Для истории переписки проверен источник уникальности идентификаторов, для дорожек конференции — проверка повторов на входе. В обследованных сценариях воспроизводимого падения P0 не выявлено.

## Дополнительные исправления

- Два помощника SwiftUI создавали карточки контакта и группы через инициализатор, изолированный на главном акторе. Компилятор диагностировал оба вызова. Сигнатуры помощников теперь явно указывают `@MainActor`. [Карточки чатов](../Packages/MeetSpaceKit/Sources/Features/ChatContactSheet.swift)
- Относительный `--output` в сценарии проверки сервера приводил к сборке бинарника в каталоге backend. Docker монтировал каталог вместо исполняемого файла и оставлял созданный контейнер после ошибки запуска. Скрипт разрешает путь до смены рабочего каталога и запоминает ID каждого своего контейнера до запуска. [Скрипт проверки](../scripts/run_backend_contract.py)

## Проверки и результаты

| Проверка | Результат | Наблюдение |
| --- | --- | --- |
| Проект и базовая конфигурация | PASS | Воспроизводятся файлы Xcode. Проверены модули, схемы, ресурсы, локализация и настройки TLS. `verify_audit.py` проверил 7 документов, 23 строки функций и 21 строку экранов. |
| SwiftPM, `FeaturesTests` | PASS | До правок 15 из 15, после 17 из 17. Проверены запоздалый ответ при смене адреса, отмена, повтор после отказа сети, переходы и стеки вкладок. |
| SwiftPM, весь пакет на macOS | PASS | 250 тестов прошли, 6 пропущены по условиям окружения, ошибок нет. Восемь новых регрессионных тестов прошли, один из них проверяет два варианта HTTP 503. |
| Закрытие и восстановление аккаунта | PASS | Новая модель приложения после выхода из обоих аккаунтов восстановила пустой индекс. В тесте `refreshedProfileLoadsNewAvatarAndDropsResponseAfterAccountSwitch` закрытая модель отбросила запоздалый ответ с фотографией. Проверены также запоздалые ответы гостевого входа и принятия звонка. |
| Локальный Go-сервер и два клиента Swift | PASS | Из шести условных тестов отдельно выполнен `actualBackendTwoClientsAndFiles`. Сначала проверен абсолютный путь вывода, после правки повторён относительный путь. Оба прогона успешны. В последнем тест занял 6,888 с. После завершения временных контейнеров и сетей проверки не осталось. |
| Debug, iPhone 17, четыре сценария XCTest | PASS | До правок 4 из 4 за 236,869 с, после 4 из 4 за 270,397 с. Проверены повтор входа и переход в профиль, отправка сообщения и выход, создание конференции с чатом и выходом, отмена прямого вызова. Использованы реальные экраны с `-uitesting` и тестовыми ответами. Время включает ожидания пользовательского интерфейса и запуск приложений. |
| Дополнительные проверки на iPhone 17 и iPhone 18 Pro | PASS | 3 из 3 на каждом устройстве. Системный Keychain симулятора сохранил запись второго сервера при удалении первой. Экраны контакта и группы открылись в деморежиме, проверки действий и содержимого прошли. |
| Release, iOS Simulator | PASS | `MeetSpace-Release` собран. При повторной сборке число мест с диагностикой `ActorIsolatedCall` в `ChatContactSheet.swift` снизилось с двух до нуля. |

Проверки запускались из корня репозитория. Для повторения серверного прогона переменная `AUDIT_BACKEND` должна указывать на чистую копию backend версии `0bd1248a2411842515af4e02f1e95821616748fb`. Требуются Go, запущенный Docker и образ `go-recorder-minio:local`. Каталог вывода серверного теста должен быть пустым. Для другого Mac укажите идентификатор доступного iPhone в `AUDIT_SIM`.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -version
swift --version
xcrun simctl list devices available
python3 scripts/generate_xcode_project.py --check
python3 scripts/verify_audit.py
python3 scripts/verify_foundation.py
swift test --package-path Packages/MeetSpaceKit --filter FeaturesTests
swift test --package-path Packages/MeetSpaceKit
python3 scripts/run_backend_contract.py --backend "$AUDIT_BACKEND" --output artifacts/audit-stage01/loopback-relative
AUDIT_SIM=6395D305-46C5-4FA8-90FE-FDAA246555C6
xcodebuild -project MeetSpace.xcodeproj -scheme MeetSpace-Debug \
  -destination "platform=iOS Simulator,id=$AUDIT_SIM" \
  -derivedDataPath artifacts/local-iphone/FormsDerivedData \
  -disableAutomaticPackageResolution -jobs 4 -parallel-testing-enabled NO \
  -only-testing:MeetSpaceUITests/FoundationUITests/testServerCheckWithKeyboardAndLoginRetryReachProfile \
  -only-testing:MeetSpaceUITests/FoundationUITests/testAuthenticatedChatSendAndLogout \
  -only-testing:MeetSpaceUITests/FoundationUITests/testConferenceCreateMediaControlsChatAndLeave \
  -only-testing:MeetSpaceUITests/FoundationUITests/testDirectOutgoingCancelFromConversation test
# Для повторения трёх дополнительных проверок на iPhone 18 Pro укажите AUDIT_SIM=A6650383-ECBF-4E16-ADEE-0C3342BAC11C.
xcodebuild -project MeetSpace.xcodeproj -scheme MeetSpace-Debug \
  -destination "platform=iOS Simulator,id=$AUDIT_SIM" \
  -derivedDataPath artifacts/local-iphone/FormsDerivedData \
  -disableAutomaticPackageResolution -jobs 4 -parallel-testing-enabled NO \
  -only-testing:MeetSpaceTests/KeychainIntegrationTests/testKeychainRoundTripUpdateAndScopedDeletion \
  -only-testing:MeetSpaceUITests/FoundationUITests/testContactInfoCardAndCompactTabs \
  -only-testing:MeetSpaceUITests/FoundationUITests/testGroupInfoCardAndMembership test
xcodebuild -project MeetSpace.xcodeproj -scheme MeetSpace-Release \
  -destination 'generic/platform=iOS Simulator' -configuration Release \
  -derivedDataPath artifacts/local-iphone/DirectDerivedData \
  -disableAutomaticPackageResolution -jobs 4 build
git diff --check
```

## Ограничения проверки

Первый запуск дополнительных тестов с каталогом сборки `ConferenceDerivedData` для iPhone 18 Pro остановился при компиляции. Компилятор не нашёл два типа приглашений из `Core/Conference.swift`. С каталогом `FormsDerivedData` те же исходники успешно собрались для обоих симуляторов. Локальные результаты XCTest сохранены в `artifacts/audit-stage01/` — `final-ui.xcresult`, `rechecked-cards-keychain.xcresult` и `iphone18-cards-keychain.xcresult`.

Пять условных проверок остались вне прогона. Для них нужны отдельные окружения календаря и записей, удаления аккаунта, конференций, прямых звонков с SFU и нативного SSH-установщика. Из [матрицы CI](../.github/workflows/ios.yml) с iOS 18 и 26 локально воспроизведены команды проверки исходников и SwiftPM. Интерфейс проверялся на iOS 27.2. Восстановление состояния проверялось через новый экземпляр модели и клиент локального сервера. Сверка старых внешних исходников через `verify_audit.py --source-root` не проводилась.

В Release остались предупреждения об устаревшем `allowBluetooth` в `AudioSettingsModel.swift` и о захвате `self` в `RecordingsModel.swift`. Связанных с ними сбоев в проверенных сценариях не наблюдалось. Измерение утечек памяти относится к этапу 02.

Незавершённый выход из конференции хранится в памяти рабочего пространства аккаунта. Если связь отсутствует до завершения процесса, приложение не может подтвердить итоговое состояние на сервере. Сетевая проверка вложений проводилась на изолированном Go-сервере через тестовый транспорт HTTP/WS на loopback. Она проверяет формат и поведение API. TLS развёрнутого сервера, физические камера и микрофон, системные вызовы через APNs и медиапоток через реальный SFU в этот прогон не входили.
