# Этап 06. Дубли, мёртвый код и ресурсы MeetSpace

3 декабря 2026 года · `codex/workspace-design-nov22` · HEAD `78d939650200ea337cf9e9956fa6e93ee42ab870`

## Границы проверки

Исходная копия уже содержала изменения этапов 01–05. Сравнение проведено с её снимком перед этапом 06. В локальном каталоге `artifacts/audit-stage06/` сохранены `before.txt` с корнем, HEAD и статусом Git, `before.tar` с исходниками и `stage06.diff` с изменениями этого этапа. В отчёте пути к модулям указаны относительно `Packages/MeetSpaceKit/Sources/`.

Проверены входы обычного запуска, деморежима, Debug с `-uitesting`, macOS-рендерера и расширения. Для отбора кандидатов применялись поиск по ссылкам и сравнение повторяющихся блоков Swift. Для каждого кандидата отдельно проверены видимость, вызовы, платформенные условия, системные делегаты и обращения по строковым именам.

Изменено 25 файлов, включая манифест и четыре файла с тестами. В 19 файлах прикладного Swift-кода добавлено 72 и удалено 163 строки, итого на 91 строку меньше. Объём тестов вырос на 56 строк. Публичные объявления сохранены. Цели Xcode, версии приложения, зависимости и сетевые контракты не менялись.

## Дубли

| Приоритет и цель | Что объединено | Доказательство эквивалентности |
| --- | --- | --- |
| P2 · MeetSpaceFeatures | Четыре варианта подписи количества участников заменены вызовами `Features/ParticipantCountText.swift` | `ChatComponents`, `MeetingListCard`, `RecordingLibraryEntry` и `ConferenceRoomLayout` выбирали те же три формы с исключением для 11–14. Обновлены оба вызова в `ChatContactSheet`. В карточке сохранена подпись организатора, в конференции используется весь roster, при неизвестном количестве в записи по-прежнему возвращается nil. |
| P2 · MeetSpaceDesignSystem, MeetSpaceFeatures | Два преобразователя RGB заменены одним `MSTheme.adaptive` с видимостью `package` | В `Features/ConferenceRoomPanel.swift` и `DesignSystem/Theme.swift` совпадали выбор темы UIKit/AppKit, разбор каналов и непрозрачность. Сохранены все 11 пар цветов панели и приглашения. Удалены локальный инициализатор Color и ставшие ненужными импорты. |
| P2 · MeetSpaceAPI | Три HTTP-делегата сведены к `RejectRedirectsDelegate` в `API/RequestTransport.swift` | В `ServerProbe`, `RecordingDownloads` и `RequestTransport` решение при перенаправлении всегда было nil. У каждого транспорта осталась своя сессия с исходными ограничениями. Тест проверяет однократный ответ для того же и другого хоста. |
| P2 · MeetSpaceAPI | Три локальных `sid(_:)` заменены одной внутренней функцией в `API/RequestTransport.swift` | `ConferenceRepository`, `MessagingRepository` и `DirectCallsRepository` одинаково применяли `uuidString.lowercased()`. Все 26 вызовов сохранены. |
| P2 · MeetSpaceCalling | Два сброса данных звонка объединены в `Calling/NativeSystemCalling.swift`, метод `resetCallState()` | В обоих местах удалялись ожидающие действия, дескрипторы и исходящие звонки, затем сбрасывался аудиомост. Отказ по ожидающим действиям и завершение подписок остались в `invalidate()`, уведомления об активации и сбросе остались в `providerDidReset`. |
| P2 · MeetSpaceFeatures | Два обработчика ошибок передачи экрана объединены в `Features/ConferenceSession.swift`, метод `failScreenShare(epoch:)` | Оба пути проверяли поколение подключения, выставляли одно сообщение и останавливали демонстрацию. Проверки событий и кадров остались раздельными. Добавлен тест с некорректным размером буфера. |

## Мёртвый код

| Приоритет и цель | Удалено | Основание |
| --- | --- | --- |
| P2 · MeetSpace | Поле `AppPlatformRuntime.voip` и создание объекта в `App/MeetSpaceAppDelegate.swift` | В приложении было только присваивание. Инициализатор создавал поток, регистрация PushKit требовала отдельного `enable(validatedDeployment:)`. Такого вызова у приложения нет, что согласуется с `docs/stage05/CALLKIT_APNS_SETUP.md`. Фабрика, публичный адаптер, CallKit, APNs и их делегаты сохранены. |
| P2 · BroadcastUpload | Флаг `active` в `BroadcastExtension/SampleHandler.swift` | С начального состояния до остановки он совпадал с наличием `connection`. Установка и очистка происходят под тем же замком, что и проверка кадра. Сохранены `let connection`, идентификатор сессии, конвертер и независимые проверки паузы и завершения. |
| P3 · MeetSpaceAPI | Внутренний `EmptyBody` в `API/RequestTransport.swift` | Единственное вхождение было объявлением. Пустые тела запросов создаются непосредственно как данные. |
| P3 · MeetSpaceAPI | Свойство `BoundedUpload.task` и два присваивания в `API/BoundedUpload.swift` | Поле нигде не читалось. Локальный task запускается через resume, сессия отменяется через invalidateAndCancel. |
| P3 · MeetSpaceAPI | Поле progress и обработчик отправленных байтов старого `TransferDelegate` | Единственное создание делегата передавало nil. Рабочий прогресс загрузки остаётся в `BoundedUpload` и `RequestTransport`. |

## Ресурсы

- **P3 · MeetSpaceDesignSystem.** В `DesignSystem/Resources/ru.lproj/Localizable.strings` было 1 288 уникальных пар. Удалены 44 полные фразы, для которых нет вхождений в исходниках приложения, расширения, SwiftPM, рендерера и тестов, а также в служебных сценариях. Среди них заглушки о будущей авторизации, установке и просмотре записей. У всех удалённых записей значение совпадало с ключом. В `tr(_:)` используется стандартный возврат исходной строки при отсутствии перевода. Короткие и потенциально составные ключи оставлены. Осталось 1 244 пары, размер исходника уменьшился со 139 103 до 128 637 байт.
- Для воспроизведения точный перечень удалённых строк в исходном файле — 6, 19, 22, 28, 31, 38, 50, 116, 137, 150, 152, 167, 201, 213, 223, 302, 453, 472, 481, 510, 532, 539, 555, 586, 587, 621, 627, 636, 649, 659, 686, 699, 707, 762, 771, 773, 804, 818, 1027, 1042, 1044, 1075, 1105, 1119. Полный текст и список из 105 кандидатов сохранены в `asset-review.txt`. Включение в список само по себе не служило основанием для удаления.
- **P3 · MeetSpaceInstaller.** В `Packages/MeetSpaceKit/Package.swift` исключено копирование `Installer/Resources/provenance.json` (670 байт). На него ссылаются два документа в `docs/beta-0.2.0/`, поэтому файл сохранён в репозитории. `InstallerBundle` читает пять подписанных или проверяемых файлов, `InstallerRepository` загружает preflight.sh, `InstallerLibrary` читает уведомления о лицензиях. Все семь остались в комплекте. Общая разница по исходным ресурсам составляет 11 136 байт до упаковки и подписи.

## Что сохранено и почему

- `Features/WorkspaceView.swift` выбирает `LiveMessagesView` для аккаунта и `MessagesView` для демо. У `FoundationPreviewScene` есть собственный путь к демо-чату и ветке сообщений. `App/MeetSpaceApp.swift` подключает `UITestDependencies` только в Debug по аргументу запуска. Два флага удаления аккаунта из 20 параметров тестового запуска нужны ручным сценариям в `docs/stage08/ACCOUNT_DELETION.md`.
- `Realtime/ConferenceSignaling.swift` проверяет подпротокол go-recorder.v1, `Realtime/UserRealtime.swift` имеет другой контракт открытия и закрытия. Обработка URLError при проверке сервера дополнительно различает ошибки клиентского сертификата. Общие поля сообщений и репозиториев принадлежат разным моделям и протоколам. Публичные `Avatar`, `RealtimeConnection`, `decodePayload` и `systemAvailable` оставлены для внешних клиентов пакета.
- Сохранены системные входы UIApplicationDelegate, UNUserNotificationCenter, CXProvider, PKPushRegistry, делегаты WebRTC, селекторы и `NSExtensionPrincipalClass` в `BroadcastExtension/Info.plist`. Состав целей соответствует генератору. У приложения четыре исходника и два ресурса, у расширения один исходник и один ресурс, у системных и UI-тестов шесть и один исходник соответственно.
- `WorkspaceIcon` загружает 47 векторных контуров по строковым именам. Для `arrow.left` нет прямого литерала, но имена доступны через публичный инициализатор. Сохранены оба шрифта Inter, лицензии Inter, Lucide, WebRTC и SSH. `DemoChatAttachments` сопоставляет имена вложений с тремя фотографиями, `DemoConferenceView` загружает четвёртую. Побайтовых дублей ресурсов не обнаружено.
- SwiftPM предупреждает об отсутствии прямого использования `swift-collections`. NIOCore использует DequeModule транзитивно. Сохранено явное ограничение версии 1.3.0, поскольку без него при новом разрешении зависимостей допустим другой набор версий. WebRTC подключается только на iOS. Рендерер нужен для проверки на macOS.

## Проверка изменений

Среда — macOS arm64, Swift 6.4.2, Xcode 27.2 (27B52), `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. Перед запуском выполнены `xcodebuild -version` и `xcrun simctl list devices available`. В локальном наборе доступна iOS 27.2. Матрица CI из `.github/workflows/ios.yml` дополнительно включает iOS 18 и 26 на iPhone и iPad.

- **PASS · Структура и ресурсы.** Запущены `python3 scripts/generate_xcode_project.py --check`, `python3 scripts/verify_foundation.py`, `python3 scripts/verify_audit.py`, `python3 scripts/verify_contrast.py --report artifacts/audit-stage06/contrast.json`, `plutil -lint` для русской таблицы и `git diff --check`. Проверено 40 сочетаний контраста. Сверка с отдельным внешним деревом исходников в verify_audit не запрашивалась.
- **PASS · SwiftPM и рендерер.** `swift build --package-path Packages/MeetSpaceKit --jobs 3` собрал продукты пакета. До правок отдельно выполнена сборка с `--product FoundationPreviewRenderer`. Два запуска `Packages/MeetSpaceKit/.build/debug/FoundationPreviewRenderer` до и после правок дали побайтно одинаковые PNG на 11 из 11 сцен. Проверены приветствие, встречи, чаты, переписка и профиль в вариантах для телефона и планшета, включая тёмную тему и крупный текст. Контрольные суммы сохранены в `screens.sha256`. Это рендеринг NSHostingView на macOS.
- **P2 · Устранена нестабильность теста срока действия команд звонка.** Один полный прогон при одновременных сборках зафиксировал два нарушения в `directCallExpiresCompletedActionsAcrossLongLivedAccount` (`swift-final-test.log`). В `Tests/IntegrationTests/DirectCallCoordinatorTests.swift` часы координатора фиксировались до reconcile, а дедлайны создавались позднее по Date(). При задержке больше секунды сдвига управляемых часов на 31 секунду не хватало для истечения 30-секундных команд. Теперь все 100 исходных команд и следующая команда созданы одной фабрикой по часам координатора. Лимиты, утверждения и логика приложения не изменены.
- **PASS · Тесты SwiftPM.** После исправления оба теста `directCallExpiresCompletedActionsAcrossLongLivedAccount` и `invalidBroadcastFrameStopsOnlyScreenSharing` прошли отдельным запуском. Затем `swift test --package-path Packages/MeetSpaceKit --jobs 3 -Xswiftc -strict-concurrency=complete` завершился с кодом 0. Из 295 объявленных тестов 289 прошли, 6 пропущены штатными условиями запуска (пять с отдельным backend и один с SSH-фикстурой). В том числе проверены 13 форм количества участников, отсутствие неизвестного числа у записи, два направления HTTP-перенаправления, остановка демонстрации при неверном кадре и подпись установщика. Логи `clock-targeted.log` и `strict.log`.

### Сборка и запуск на iOS

Вызов для симулятора из корня проекта, повторённый с парами `MeetSpace-Debug / Debug` и `MeetSpace-Release / Release`. Для локального кэша использованы `artifacts/local-iphone/FormsDerivedData` и `artifacts/local-iphone/DirectDerivedData` соответственно.

```sh
xcodebuild -project MeetSpace.xcodeproj -scheme "MeetSpace-$configuration" \
  -configuration "$configuration" -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$derivedData" -disableAutomaticPackageResolution -skipPackageUpdates -jobs 3 build
```

- **PASS · Release для симулятора.** Собраны приложение и BroadcastUpload. Локальная проверка `check-bundle.py` прочитала из собранного продукта все 1 244 русские пары и сравнила с исходной таблицей, сверила шесть SHA-256 установщика, файл лицензий SSH, отсутствие копии provenance.json и наличие двоичного файла расширения с `BroadcastUpload.SampleHandler`. Результаты в `Release.log` и `release-resources.txt`.
- **PASS · Debug для симулятора.** При первой проверке в старом вложенном `MeetSpaceTests.xctest` сохранилась копия provenance.json из предыдущей сборки. Копия Debug-продукта отложена отдельно, приложение собрано заново. Проверки до и после сборки тестового модуля подтвердили отсутствие файла во всём дереве .app и тот же результат по ресурсам и расширению, что в Release. Логи `Debug-incremental.log`, `Debug.log`, `debug-resources.txt`.
- **PASS · Дополнительная сборка под iPhoneOS.** `verify_release.py --app` на продукте симулятора отклонил именно проверку `product.device_sdk` из-за SDK iphonesimulator. Поэтому выполнена отдельная сборка `xcodebuild -project MeetSpace.xcodeproj -scheme MeetSpace-Release -configuration Release -destination 'generic/platform=iOS' -derivedDataPath artifacts/local-iphone/DirectDerivedData -disableAutomaticPackageResolution -skipPackageUpdates -jobs 3 CODE_SIGNING_ALLOWED=NO build`. Для этого продукта прошли проверка ресурсов и `python3 scripts/verify_release.py --app artifacts/local-iphone/DirectDerivedData/Build/Products/Release-iphoneos/MeetSpace.app --report artifacts/audit-stage06/verify-device.json`. Итог Packaging gate PASS. Артефакты — `device.log`, `device-resources.txt`, `verify-device.log`.
- **BLOCKED · Подпись для распространения.** Проверка `signing.distribution` требует подписанного архива. Этап не предусматривает публикацию. Запуск на физическом устройстве, реальные PushKit, CallKit и системный захват ReplayKit не выполнялись.

### Выборочная регрессия на симуляторе

`xcodebuild test -project MeetSpace.xcodeproj -scheme MeetSpace-Debug -configuration Debug -destination 'platform=iOS Simulator,id=6395D305-46C5-4FA8-90FE-FDAA246555C6' -derivedDataPath artifacts/local-iphone/FormsDerivedData -disableAutomaticPackageResolution -skipPackageUpdates -jobs 3 -parallel-testing-enabled NO`. В `qa.sh` перечислены шесть параметров `-only-testing` и путь к `QA.xcresult`. Выбран iPhone 17 · MeetSpace Profile QA, iOS 27.2.

- **PASS · Нативные тесты.** `CallAudioIntegrationTests/testProviderResetForgetsOldAudioOwnerBeforeNextActivation` и `MediaIntegrationTests/testScreenRejectsInvalidAndStaleFrameSession` проверили сброс аудиомоста и отбрасывание недопустимого и устаревшего кадра на iOS с WebRTC. Они не имитируют системную доставку звонка или полный цикл захвата экрана.
- **PASS · UI на Debug-фикстурах.** `FoundationUITests` с `-uitesting` проверил первый запуск (`testFirstLaunchDoesNotImplyAuthentication`), меню группы (`testGroupChatHeaderMenu`), приглашение (`testDemoConferenceInvitationAdaptsToWindow`) и весь мастер установщика (`testBetaInstallerNavigationAndValidation`). В двух демосценариях использован `-demo`, в установщике — `-installer-fixture`. Мастер прошёл от ввода адреса до завершения с локальным транспортом и реальным чтением комплекта из приложения. Удалённая установка не выполнялась.
- **PASS · Сводка XCTest.** Команда `xcrun xcresulttool get test-results summary --path artifacts/audit-stage06/QA.xcresult` подтвердила 6 из 6, без пропусков и ошибок. В `qa-summary.json` есть предупреждение MediaIntegrationTests о возможной задержке интерфейса при синхронной активации или деактивации аудиосессии на главном потоке. Задержку не измеряли. В `QA.log` вспомогательный сбор диагностики завершился с кодом 72 из-за недоступности simctl в дочернем процессе. С явным DEVELOPER_DIR обе команды `xcrun --find simctl` и `xcrun simctl list devices available` прошли. Дополнительный диагностический архив не получен.

## Итог

Обязательные проверки этапа 06 прошли. Удалены подтверждённые дубли, мёртвые поля и устаревшие строки, из пакета исключён служебный манифест. Код и ресурсы с внешними или динамическими потребителями сохранены. Сравнение рендерера и выборочные тесты покрывают перечисленные сценарии. Полная матрица устройств, серверные интеграции и проверка подписи для распространения в этот прогон не входят.

## Повторный аудит 3 декабря 2026 года

Рабочая ветка `codex/workspace-design-nov22`, HEAD `78d939650200ea337cf9e9956fa6e93ee42ab870`. Базой для сравнения служит рабочая копия после первого прохода. В `artifacts/audit-stage06-repeat/` сохранены исходное состояние Git, снимок файлов, перечень удалённых ключей и патч повторного прохода. Результаты выше относятся к первому проходу.

### Дубли и мёртвый код

| Приоритет и цель | Изменение | Основание |
| --- | --- | --- |
| P2 · MeetSpaceFeatures | Демо и рабочая конференция используют общую ленту чата в `Features/ConferenceRoomPanel.swift` | `DemoConferenceView.swift` и `LiveConferenceView.swift` одинаково строили прокручиваемую ленту, переходили к последнему сообщению по его ID и размещали общий редактор. Сохранены отступы 12 и 14 пунктов, даты, рендеринг автора и вложений и условия отправки в каждом режиме. |
| P3 · MeetSpaceFeatures | Одно вычисление инициалов в `Features/ChatComponents.swift` | Аватар чата и подписи звонков выбирали первый символ каждого из двух первых слов и переводили символы в верхний регистр. Явно заданные инициалы чата по-прежнему имеют приоритет. Аватар аккаунта имеет другие правила обработки пунктуации и сохраняет свою реализацию. |
| P2 · MeetSpaceAPI | Пагинация с числовым смещением вынесена в `API/RequestTransport.swift` | `ConferenceRepository` и `RecordingsRepository` одинаково ограничивали limit диапазоном 1…100 и offset диапазоном 0…1 000 000, возвращая `ClientError.invalidInput` за пределами. Все три запроса используют общий порядок параметров. Проверка охватывает обе границы и четыре выходящих за пределы случая. |
| P2 · MeetSpaceRealtime | Убрано повторное декодирование version и type в `Realtime/UserRealtime.swift` | Заголовок уже декодировал и проверял оба поля. Конверт теперь читает только id и data. Ранний возврат при неизвестном типе события и ошибки в известных событиях сохранены. |
| P2 · MeetSpaceBroadcast | Сигнатура MSB1, длина метаданных кадра и предел полезной нагрузки имеют по одному определению в `Broadcast/BroadcastWire.swift` | Отправитель и получатель используют те же значения. Новый тест фиксирует 12 байтов заголовка, сетевой порядок байтов и пределы 2 048 и 3 686 452 байта. Существующий тест проходит цикл кадров, остановки и повторного подключения по локальному сокету. |
| P3 · MeetSpaceMedia | Удалена неиспользуемая ветка создания RTP-трансивера с дорожкой в `Media/NativePeer.swift` | Во всех шести местах вызова тип и направление передавались без дорожки. Привязка дорожки по-прежнему происходит через sender.track при включении источника. |
| P3 · Debug-приложение и MeetSpaceInstaller | Объединена сериализация `conference.state` в `App/UITestDependencies.swift`, удалена лишняя операция с hash в `Installer/InstallerFixtureTransport.swift` | В обеих тестовых комнатах совпадала структура конверта. Сохранены участники, даты и условие HTTP 403. В плане установщика пустой hash сразу удалялся, а хеш вычислялся над тем же словарём без этого поля. |

Проверены обычная точка входа приложения, демо, `-uitesting`, рендерер macOS, CallKit, APNs и ReplayKit. Цели и зависимости совпадают с первым проходом. Делегаты открытия двух WebSocket сохраняют разные ошибки и условия согласования протокола. `WorkspaceIcon` принимает имя при вызове, поэтому контуры, шрифты и лицензии оставлены в бандле. Закреплённая версия `swift-collections` относится к транзитивной зависимости NIO.

### Ресурсы

**P3 · MeetSpaceDesignSystem.** Удалена ещё 61 пара из `DesignSystem/Resources/ru.lproj/Localizable.strings`. В 60 случаях Git показал удалённого Swift-потребителя. Фраза «Покинуть встречу?» находилась только в таблице с момента её добавления. Оба текущих диалога используют «Выйти из встречи?». Сверены вычисляемые статусы, описания разделов, фильтры, подписи установщика и динамические даты. Русская таблица входит в пакет как единственный ресурс этого вида. Значения удалённых пар совпадали с ключами, что эквивалентно возврату исходной строки из `tr` при отсутствии перевода.

В `artifacts/audit-stage06-repeat/localization-review.tsv` записаны все удалённые ключи, прежние потребители и их текущие замены. Количество пар за повторный проход уменьшилось с 1 244 до 1 183, размер таблицы с 128 637 до 123 796 байт. За оба прохода удалено 105 записей. Ресурсы установщика сверяются по исходному манифесту.

Номера строк относятся к таблице на начало повторного прохода. Коммиты позволяют воспроизвести поиск прежнего потребителя.

| Коммит | Номера строк |
| --- | --- |
| `260e6d7` | 4, 120, 428, 444, 445, 458, 499, 531, 543 |
| `1e178b7` | 37, 96, 165, 205 |
| `cc40446` | 39 |
| `2893038` | 50, 126, 190, 225, 273, 274, 278, 296, 298, 349, 471, 1004 |
| `4eb0577` | 52, 792, 839, 875 |
| `1345178` | 83, 148, 450, 1025 |
| `e5e116e` | 144, 554 |
| `25be51a` | 435, 472, 548, 786, 824, 1022, 1024 |
| `f9c8b2d` | 516, 537 |
| `af12510` | 595, 607, 609, 628, 629, 631, 657, 659, 681, 682, 700, 706, 712, 738 |
| `b1cba93` | 604, 732 |

### Повторная проверка

- **PASS · SwiftPM.** `swift test --package-path Packages/MeetSpaceKit --jobs 3 -Xswiftc -strict-concurrency=complete`. Прошёл 291 тест, шесть внешних сценариев штатно пропущены. Среди пройденных проверок есть границы REST-пагинации, неизвестные события WebSocket, сигнатура MSB1, обмен по локальному сокету и план установщика. Результаты в `swift-test.log`.
- **PASS · Сборки для симулятора.** `xcodebuild -project MeetSpace.xcodeproj -scheme MeetSpace-Debug -configuration Debug -destination 'generic/platform=iOS Simulator' build` и та же команда с `MeetSpace-Release` и `Release`. Использованы Xcode 27.2 (27B52), локальные каталоги DerivedData из первого прохода, `-disableAutomaticPackageResolution -skipPackageUpdates -jobs 3`. В каждом .app сверены все 1 183 локализованные пары, шесть SHA-256 установщика, лицензия и встроенный BroadcastUpload с `BroadcastUpload.SampleHandler`. Логи `Debug.log`, `Release.log` и `{debug,release}-resources.txt`.
- **PASS · Статика и рендерер.** Повторно запущены генератор проекта с `--check`, `verify_foundation.py`, `verify_audit.py`, `verify_contrast.py`, `plutil -lint` и `git diff --check`. `FoundationPreviewRenderer` создал те же 11 PNG, что и после первого прохода. Совпадение подтверждено SHA-256 в `render-checks.txt`. Сцены рендерера работают на macOS. Проверки панели конференции выполняются отдельно на iOS.
- **PASS · Сборка для iPhoneOS.** Команда Release с `-destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO` собрала приложение и расширение. `verify_release.py --app` подтвердил состав продукта. `device-resources.txt` содержит повторную сверку ресурсов. **BLOCKED · Подпись для распространения.** Требуется подписанный архив. Запуск на физическом устройстве в этом прогоне не выполнялся.
- **PASS · Нативный WebRTC и UI на iPhone 17, iOS 27.2.** `xcodebuild test` по схеме MeetSpace-Debug с выбором шести тестов из `qa.sh` завершился с кодом 0. В нативном тесте проверены циклы создания предложения WebRTC и закрытия RTP-трансиверов. В UI пройдены установщик, материалы личного и группового чатов, конференция с отправкой сообщения, входящий личный звонок и демоконференция с отправкой сообщения. В демо запускались `-uitesting -demo`, остальные UI-сценарии использовали `-uitesting` и локальные зависимости. Логи `QA.log` и `QA.xcresult`. `xcrun xcresulttool get test-results summary --path artifacts/audit-stage06-repeat/QA.xcresult` подтвердил 6 из 6.
- **Ограничения диагностики.** XCTest повторно зарегистрировал предупреждение об активации аудиосессии на главном потоке в тесте WebRTC. Дополнительный диагностический архив симулятора не собран из-за ошибки поиска simctl в дочернем процессе Xcode. Результаты всех шести тестов доступны в `qa-summary.json`. Физический захват ReplayKit и полная матрица устройств остаются за пределами выборочного прогона.
