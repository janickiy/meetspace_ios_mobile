# Этап 02. Утечки памяти и жизненный цикл объектов MeetSpace

3 декабря 2026 года · MeetSpace 0.2.18 · ветка `codex/workspace-design-nov22` · исходный коммит `78d939650200ea337cf9e9956fa6e93ee42ab870`.

**Статус этапа — BLOCKED для полной приёмки.** Исправлены восемь воспроизведённых дефектов. Регрессионные тесты на хосте и проверки на симуляторе прошли. Доступны 16 графов памяти и короткие профили Instruments. Сохранение непрерывной трассы всей серии заблокировано ошибкой архиватора Xcode. Для отдельного замера процесса расширения BroadcastUpload нужен физический iPhone или iPad с активной системной трансляцией ReplayKit. На момент проверки `xcrun xcdevice list` показал 0 доступных физических устройств iOS. Последующие этапы не запускались.

За исходное состояние принято рабочее дерево с правками этапа 01. Его разница с HEAD сохранена локально в `artifacts/audit-stage02/input-stage01.patch`. Состояние «до» в тестах соответствует прежней реализации соответствующего участка. Удержание памяти в моделях, блокировки при завершении операций и незакрытые дескрипторы измерялись раздельно.

## Исправления и доказательства на macOS

Пути ниже отсчитываются от `Packages/MeetSpaceKit`. В тестах использованы локальные подмены сети, CallKit и медиа. Для файлов и сокетов использованы реальные временные каталоги и Unix-сокеты.

| Приоритет и сценарий | Владелец и исправление | До → после очистки |
|---|---|---|
| P1 · Потеря владельца активной трансляции | В `Sources/Broadcast/BroadcastUploadConnection.swift` вызов метода через слабую ссылку удерживал объект на весь цикл чтения. Теперь очередь владеет сокетом, а освобождение объекта прерывает чтение. | При 10 активных каналах через 5,5 с оставалось 10 подключений и 30 сокетов → 0 и 0. |
| P1 · Выход из аккаунта во время скачивания записи | В `Sources/Features/RecordingsModel.swift` метод `close()` ждал отменённую передачу, которая могла ждать `downloads.close()`. Теперь модель отсоединяет операцию, закрывает загрузчик и затем ожидает очистку. Обработчик прогресса слабо захватывает модель. | При задержанном завершении 1 модель оставалась до внешней разблокировки → 0, временный файл удалён. Зависание воспроизведено с тестовым загрузчиком. |
| P1 · Скачанные вложения после выхода из диалога | В `Sources/Features/MessagingModel.swift` аккаунт продолжал хранить все загрузки. Уход из чата отменяет скачивания, сбрасывает состояния и удаляет временные файлы. | На 25/50/75/100 выходах оставалось 25/50/75/100 загрузок → 0/0/0/0. Все 100 файлов удалены до выхода из аккаунта. |
| P1 · Рост истории скрытого диалога | В том же файле очищаются история и поиск, отменяется чтение, устаревшие ответы игнорируются. В `Sources/Features/LiveMessagesView.swift` временное перекрытие окна отделено от ухода из диалога. | После 100 событий WebSocket оставались 101 сообщение и 1 результат поиска → 0 и 0. Сохраняются черновик и сокет аккаунта, при возврате история запрашивается заново. |
| P2 · Запрос выхода завис после дедлайна | В `Sources/Features/ConferenceSession.swift` задача выхода удерживала всю сессию во время ожидания сети. Теперь на время запроса захватываются репозиторий и ID встречи. | После тайм-аута и снятия внешней ссылки 1 сессия → 0 ещё до ответа транспорта. |
| P2 · Задержка heartbeat личного звонка | В `Sources/Features/DirectCallCoordinator.swift` задача больше не держит координатор на протяжении сетевого ожидания. Поздний ответ проверяет отмену и актуальность вызова. | После закрытия аккаунта 1 координатор и 1 остановленный тестовый движок → 0 и 0 до разблокировки сети. |
| P2 · Срок хранения команд CallKit | В том же координаторе `completedActions` очищается по сроку действия команд и при закрытии. Повторные и просроченные команды отбрасываются. | После 100 уникальных команд с повторами и продвижения часов на 31 с оставалось 100 ID → 0. После следующей команды 101 → 1. Выполнено 101 уникальное действие. |
| P2 · Накопление ID системных звонков | Координатор очищает `failedReports` и `reportedConnected` при подтверждённом завершении, смене звонка и закрытии аккаунта. Локальное завершение до ответа сервера сохраняет защиту от повторов. | После 10 отказов показа и 10 подключений оставалось 10 + 10 ID → 0 + 0. Все 10 тестовых сокетов закрыты по одному разу. |

### Регрессионные тесты

Все восемь тестов воспроизводили проблему до соответствующей правки и прошли после неё. В `Tests/IntegrationTests` добавлены следующие проверки.

- `RealtimeStressTests.swift` — `hiddenChatDoesNotAccumulateRealtimeHistory`.
- `SessionWorkspaceTests.swift` — `repeatedChatVisitsReleaseDownloadedAttachments`.
- `RecordingsTests.swift` — `recordingsClosingAccountUnblocksTransferAndReleasesModel`.
- `ConferenceSessionTests.swift` — `conferenceSessionTimedOutLeaveReleasesDiscardedSessionBeforeTransportReturns`.
- `DirectCallCoordinatorTests.swift` — `directCallClosedAccountReleasesCoordinatorDuringStalledHeartbeat`, `directCallExpiresCompletedActionsAcrossLongLivedAccount`, `directCallRetiresSystemReportIDsAfterEachTerminalState`.

В `Tests/BroadcastTests/BroadcastLifecycleStressTests.swift` добавлен `droppingUploadConnectionClosesLiveChannelWithoutWaitingForHeartbeatTimeout`. Тест проверяет слабую ссылку и удаление файлов канала. В `BroadcastTests.swift` явно закреплён срок жизни подключения, для которого проверяется тайм-аут.

### Владение ресурсами

- **PASS · Переписка.** При выходе в список `MessagingModel` и общий поток принадлежат аккаунту. При закрытии модели `UserRealtime.finish()` останавливает задачу, закрывает сокет и завершает поток. В `Sources/Realtime/UserRealtime.swift` закрытие транспорта отменяет задачу и инвалидирует URLSession. Пройдено 30 переподключений без пересечения сокетов.
- **PASS · Звонки.** В `ConferenceSession.leave()` и `detachAttempt()` проверены отмена опроса микрофона, таймеров и подписок, остановка медиа. В `DirectCallCoordinator.end()` проверен путь до `stopMedia()`. За 30 конференций после `awaitDeparture()` осталось 0 сессий, 0 тестовых движков и 0 контроллеров трансляции по слабым ссылкам. Отдельно пройдено 30 циклов ответа и завершения личного звонка. Тест `conferenceWorkspaceRepeatedDismissPreservesLateLeaveBarrier` подтверждает ожидание отложенного выхода при повторном входе. Для гостя аналогичный путь `AppModel.departingGuest` проверен по коду, отдельной серии гостевых звонков в Instruments не было.
- **PASS · Канал трансляции на хосте.** В штатном сценарии после 5 прогревочных и 100 измеряемых циклов на каждой отметке в 25 циклов оставалось 3 дескриптора процесса, 0 сокетов в обеих версиях. В отдельной серии владелец исчезал при работающем heartbeat. Через 5 и 10 каналов до исправления было 23 и 43 дескриптора, из них 15 и 30 сокетов. После — 3 и 3 дескриптора, 0 сокетов. Обе стороны канала работали в одном процессе macOS. Дополнительно прошёл штатный тест 30 циклов освобождения сокетов и файлов сессии.
- **BLOCKED · Процесс ReplayKit.** В `BroadcastExtension/SampleHandler.swift` проверена очистка конвертера, источника событий давления памяти и подключения. Для завершения приёмки нужно снять отдельные профили приложения и BroadcastUpload на устройстве при запуске, паузе, возобновлении и остановке демонстрации. Сравнить живые объекты и дескрипторы после повторных запусков и завершения очистки.

## Симулятор iPhone 17 · MeetSpace Profile QA

**PASS · Серии переходов, освобождение моделей и размер кеша.** На одном iPhone 17 с iOS 27.2 (24B8117) выполнено два прогона MeetSpace-Debug с одними и теми же данными `App/UITestDependencies.swift` и аргументами `-uitesting -conference-speaking`. В каждом прогоне сначала выполнены 6 открытий диалога, 6 переходов к записям и 2 конференции для прогрева. В таблице счётчики начинаются после прогрева.

- 100 раз открыли чат, дождались истории и вернулись в список. Отдельно 100 раз открыли «Записи встреч» и вернулись во «Встречи». Сценарий управлял маршрутами модели с отключённой анимацией и проверял события появления и исчезновения реальных экранов SwiftUI.
- 10 раз создали конференцию, включили тестовый микрофон, дождались `.connected`, закрыли конференцию через `dismissConference()` и дождались `awaitDeparture()`. Работа с физическим микрофоном и реальным SFU в эту серию не входила.
- Перед снимками выдерживали паузу на очистку около 1,6 с, после выхода из аккаунта — 3 с. Слабые ссылки отслеживали маркеры экранов, сессии и модель переписки. Каждый из 16 снимков получен командой `leaks --noContent --outputGraph` в формате Xcode Memory Graph. Снимки разобраны через `heap`, `leaks` и `leaks --trace` из командной строки.

| Контрольная точка | Живая куча до, байт | Живая куча после, байт | Маркеры закрытых экранов | Сессии | Модели каждого из пяти типов |
|---|---:|---:|---:|---:|---:|
| Прогрев | 20 312 671 | 20 303 841 | 0 | 1 | 1 |
| 50 чатов | 20 920 615 | 20 957 081 | 0 | 1 | 1 |
| 100 чатов | 20 966 423 | 21 002 121 | 0 | 1 | 1 |
| 50 переходов к записям | 21 091 878 | 21 108 024 | 0 | 1 | 1 |
| 100 переходов к записям | 21 119 341 | 21 144 936 | 0 | 1 | 1 |
| 5 конференций | 21 318 719 | 21 361 233 | 0 | 1 | 1 |
| 10 конференций | 21 344 911 | 21 340 833 | 0 | 1 | 1 |
| Выход из аккаунта | 17 721 094 | 17 723 094 | 0 | 0 | 0 |

Количество объектов совпало в обоих прогонах. Пять типов — `MessagingModel`, `UserRealtime`, `RecordingsModel`, `DirectCallCoordinator`, `ConferenceWorkspace`. В графах после десятого звонка виден путь `AppModel → IdentityModel → ConferenceWorkspace.departing → ConferenceSession`. Это последняя сессия, которую рабочая область сохраняет для проверки выхода. При повторном входе предыдущие сессии освобождались. После завершения аккаунта ни одна сессия не осталась.

В обеих сериях файловый кеш `Library/Caches` во всех точках содержал 4 файла общим объёмом 546 024 байта. После правок за вторые 50 чатов куча выросла на 45 040 байт, за вторые 50 переходов — на 36 912 байт, за вторые 5 конференций уменьшилась на 20 400 байт. Прирост от прогрева до последнего звонка составил 1 036 992 байта. После закрытия аккаунта куча стала меньше прогретой на 2 580 747 байт. Устойчивого накопления отслеживаемых типов и файлов на этом интервале не обнаружено. Эти данные не доказывают стабилизацию всей памяти при произвольно долгой работе.

**Instruments.** В исходном профиле `before/leaks.trace` (85 с) в интерфейсе Instruments проверены Allocations и Leaks. Для All Heap Allocations показано 20,13 МиБ устойчивых выделений (114 433 блока). Leaks показывает один блок 32 байта с тем же адресом, что и в восьми исходных графах. Профиль охватывает часть серии. Точные счётчики по типам и пути владения для сравнения взяты из всех 16 графов. Изменения RSS и physical footprint при подключении профилировщика не использовались как доказательство утечки.

**BLOCKED · Непрерывная запись Instruments всей серии.** При записи с лимитом 210 с `xctrace` сообщил об ошибке сканирования AttributeGraph и об исключении `NSRangeException` при сохранении архива. Повтор с лимитами 58 и 17 с также завершился ошибкой сериализации в `XRSharingArchiver`. Эти три незавершённых архива исключены из анализа и удалены. Журналы сохранены в `after/trace.log`, `short/trace.log` и `retry/trace.log`. Каждый дополнительный короткий сценарий после прогрева выполнил 10 открытий чата, 10 переходов к записям, 3 конференции и выход из аккаунта. Их счётчики не включены в основную таблицу.

**PASS · Короткие контрольные профили.** Сохранены и проверены отдельные записи `alloc/allocations.trace` (Allocations, 12 с) и `check/leaks.trace` (Leaks, 10 с). В интерфейсе Instruments второго профиля видны 22,29 МиБ живых выделений в куче (127 117 блоков) и один блок Malloc 32 Bytes в Leaks. Исходная и повторная записи захватывают разные части сценария, поэтому их абсолютные объёмы нельзя напрямую сравнивать. Для контроля роста использованы одинаковые точки основной серии. Укороченный сценарий сохранён в `driver-short.swift`. На выделенный симулятор возвращена обычная Debug-сборка, совпадение бинарного файла проверено. Симулятор снова выключен.

**Оставшийся сигнал `leaks`.** Во всех восьми снимках каждого процесса присутствовал один и тот же внутри процесса безымянный блок 32 байта, включая прогрев и выход из аккаунта. Адрес не менялся, новых блоков за время измерения не появилось. Отдельный запуск с `SIMCTL_CHILD_MallocStackLogging=1` после такого же прогрева показал одно выделение 48 байт по пути SwiftUI → RenderBox → Metal → dyld_sim → `libobjc.map_images_nolock` → `calloc` (`stack/stack-check.log`). Размер изменился, поэтому однозначно приписать исходные 32 байта тому же стеку нельзя. Владелец в коде приложения для этого сигнала не подтверждён. Нулевое число утечек для процесса не заявляется.

## Медиа и сквозные сценарии

В `Sources/Media/NativePeer.swift` проверена очистка получателей аудио, измерений, очереди кандидатов, дорожек и делегата. В `NativeConferenceMediaEngine.swift` проверены отвязка рендереров, снятие наблюдателя NotificationCenter и делегата аудио, отмена NWPathMonitor, закрытие соединения, ожидание остановки захвата и очистка коллекций. В `ConferenceVideoRenderer.swift` проверена отвязка видеодорожки при удалении представления. Физические камера, микрофон, системный CallKit и сервер SFU в этот замер не входили.

**PASS · 7/7 тестов на симуляторе.** На обычной сборке из рабочей копии прошли все 5 `MediaIntegrationTests`, включая четыре цикла создания предложения и закрытия WebRTC без физического захвата, проверку аудио при скрытии видео, остановку демонстрации и отбрасывание устаревших кадров. Прошли два UI-теста с локальными данными — переписка с выходом из аккаунта и отмена исходящего вызова из чата. После тестов вспомогательный сбор системной диагностики Xcode не нашёл `simctl` в своём окружении. Итог `xcresulttool` — 7 успешных тестов и 0 ошибок. Сам `simctl` доступен через указанный ниже `DEVELOPER_DIR`.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
UDID=6395D305-46C5-4FA8-90FE-FDAA246555C6
xcodebuild -project MeetSpace.xcodeproj -scheme MeetSpace-Debug \
  -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath artifacts/local-iphone/FormsDerivedData -disableAutomaticPackageResolution \
  -jobs 4 -parallel-testing-enabled NO -resultBundlePath artifacts/audit-stage02/media.xcresult \
  -only-testing:MeetSpaceTests/MediaIntegrationTests \
  -only-testing:MeetSpaceUITests/FoundationUITests/testAuthenticatedChatSendAndLogout \
  -only-testing:MeetSpaceUITests/FoundationUITests/testDirectOutgoingCancelFromConversation test
xcrun xcresulttool get test-results summary --path artifacts/audit-stage02/media.xcresult
```

## Команды и материалы проверки

Окружение — macOS 27.2.1, Xcode 27.2 (27B52), Swift 6.4.2. Рабочий каталог — корень репозитория.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -version
xcrun simctl list devices available
swift test --package-path Packages/MeetSpaceKit --filter 'stage08ThirtyConferenceScreenCyclesReleaseResources|stage08ThirtyBroadcastSocketLeasesReleaseDescriptorsAndFenceOldFrames'
swift test --package-path Packages/MeetSpaceKit
python3 scripts/verify_foundation.py
git diff --check
```

**PASS · SwiftPM.** Успешны 258 тестов, 6 пропущены по условиям запуска. Пять сценариев с реальным сервером и один с SSH не запускались. Обязательный фильтр отдельно прошёл 2/2. Проверка воспроизводимости проекта и `git diff --check` прошли.

**Воспроизведение на симуляторе.** В локальном каталоге `artifacts/audit-stage02` сохранены диагностическая копия проекта, сценарий `run.py`, обработчик `graphs.py`, графы, журналы и трассы. В рабочее приложение диагностические изменения не внесены. В копии только `App/MeetSpaceApp.swift` и `Packages/MeetSpaceKit/Sources/Features/DestinationView.swift` содержат код управления серией и счётчики. После первой серии в копии обновлены шесть изменённых исходников приложения. Для каждой серии запускали отдельный процесс, в пределах серии PID неизменен.

```sh
D=artifacts/audit-stage02
UDID=6395D305-46C5-4FA8-90FE-FDAA246555C6
xcodebuild -project "$D/fixture/MeetSpace.xcodeproj" -scheme MeetSpace-Debug \
  -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$D/dd" \
  -clonedSourcePackagesDirPath "$PWD/artifacts/local-iphone/FormsDerivedData/SourcePackages" \
  -disableAutomaticPackageResolution -jobs 6 build
xcrun simctl install "$UDID" "$D/dd/Build/Products/Debug-iphonesimulator/MeetSpace.app"
xcrun simctl launch --terminate-running-process "$UDID" com.meetspace.ios -uitesting -conference-speaking
```

Для запуска серии каталог `$D/$RUN` содержит файл `pid` с PID запущенного процесса и `tmp` с путём к tmp контейнера из `simctl get_app_container`. Перед новым запуском удаляются только сигнальные файлы сценария из этого tmp. При повторении нужен новый каталог без старых графов. Ниже приведена схема команд для серии после исправлений. Графы и запись Instruments независимы. Запись Instruments шла параллельно с серией. До исправлений лимит записи был 85 с.

```sh
RUN=after
PID=$(cat "$D/$RUN/pid")
xcrun xctrace record --template Leaks --device "$UDID" --attach "$PID" \
  --time-limit 210s --output "$D/$RUN/leaks.trace" --no-prompt &
python3 "$D/run.py" "$RUN"
wait
python3 "$D/graphs.py" "$RUN"
xcrun xctrace export --input "$D/before/leaks.trace" --toc --output "$D/before/toc.xml"
heap --noContent --addresses=ConferenceSession "$D/$RUN/calls2.memgraph"
# Адрес из соответствующего снимка
ADDRESS=$(heap --noContent --addresses=ConferenceSession "$D/$RUN/calls2.memgraph" | awk '/: ConferenceSession \(/{sub(/:/,"",$1); print $1;exit}')
leaks --noContent --trace="$ADDRESS" "$D/$RUN/calls2.memgraph"
```

Для проверки дескрипторов локальный `Probe.swift` компилировался через `xcrun swiftc -swift-version 6 -parse-as-library` вместе с `BroadcastTypes.swift`, `BroadcastWire.swift`, `BroadcastHostChannel.swift` и каждой из двух версий `BroadcastUploadConnection.swift`. Замер использует слабые ссылки, `fcntl` и `getsockopt`. Результаты находятся в `before.log` и `after.log`. Журналы воспроизведения и исправлений сохранены рядом, включая `*-red.log`, `final-stress.log`, `final-host.log` и `foundation.log`. Диагностические материалы в `artifacts` локальные и не входят в Git.
