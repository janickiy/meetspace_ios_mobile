# Этап 08. Финальное тестирование, нагрузка и регрессии MeetSpace

3 декабря 2026 года · `codex/workspace-design-nov22` · HEAD `78d939650200ea337cf9e9956fa6e93ee42ab870` · 0.2.18 (20)

**Итог приёмки — FAIL.** В выполненных сценариях открытых P0 не выявлено. Обе чистые сборки и нативные тесты прошли. Обязательная проверка доступности не пройдена на iPhone и iPad. Полный сквозной прогон на двух физических устройствах и матрица старых версий ОС остаются **BLOCKED**. Решение о готовности к выпуску по этим результатам принимать рано.

## Среда и объём

Локальная рабочая копия на старте содержала изменения этапов 01–07. Исходное состояние Git сохранено в `artifacts/audit-stage08/baseline.txt` и `before.diff`. Здесь и далее `A` означает локальный каталог `artifacts/audit-stage08` от корня репозитория. Логи, диагностические исходники и xcresult остаются локальными. Состояние окружения записано в `$A/env.txt`. Использованы macOS 27.2 arm64, Xcode 27.2 (27B52), Swift 6.4.2. Номер версии, подпись и схема обычного запуска приложения не менялись.

## Сборки и диагностика

| Проверка | Статус | Результат и источник |
| --- | --- | --- |
| Генератор, состав модулей, локализация, аудит документов, контраст, версия | PASS | `$A/checks-final.log`, `contrast.json`, `source-release.json`. Проверка документов охватывает 7 файлов, 23 строки функций и 21 экран. Сверка с внешними исходниками не запускалась. |
| SwiftPM на macOS | PASS | 301 тест, 295 прошли, 6 пропущены по условиям окружения, 0 сбоев. Все шесть отдельно выполнены на стендах ниже. Итоговый лог — `$A/host-postflight.log`. |
| Debug и Release, generic iOS Simulator | PASS | Два новых каталога DerivedData. В обоих продуктах проверены исполняемые файлы приложения и вложенного BroadcastUpload.appex, SDK симулятора и совпадение 0.2.18 (20). После правок зон нажатия обе сборки повторены в `$A/verified/`. См. `$A/verified/{Debug,Release}.log`, `{Debug,Release}-products.txt` и `{Debug,Release}.path`. |
| Архив Release, generic iOS | PASS | `$A/MeetSpace-Unsigned.xcarchive`, `archive.log`, `archive-verify.log`, `archive.json`. Прошли 66 проверок исходников и продукта до последней правки областей нажатия, включая расширение, ресурсы, лицензии и отсутствие тестовых пакетов. |
| Подпись для распространения и экспорт в App Store | BLOCKED | Локальная сборка с `CODE_SIGNING_ALLOWED=NO`. Подпись, профили и экспорт не проверялись. |
| Swift 6, полная проверка изоляции | PASS с предупреждениями | Два предупреждения изоляции в промежуточном UI-тесте устранены переносом сброса ориентации в метод запуска приложения на MainActor. В пересобранных собственных модулях и UI-тестах предупреждений изоляции не найдено. В поставляемом swift-nio-ssh остаются предупреждения о Sendable и разделяемом состоянии. Это отдельный риск обновления зависимости. См. `$A/warnings-final.json`. |
| Thread Sanitizer и Address Sanitizer | PASS | На macOS вначале прошли 12 из 12 тестов под каждым санитайзером. После исправления превью чата в расширенной выборке прошли 23 из 23 под каждым санитайзером, включая 11 проверок betaChat. Подключение библиотек подтверждено через `otool -L`. Диагностик TSan и ASan нет. В выборке 6 нагрузочных сценариев, открытие чата, цикл конференции, отмена передач, обновление сессии, устаревший ответ сокета и переход в фон. См. `$A/{thread,address}-postflight.log`, `sanitizer-libs.txt` и `postflight.sh`. |

## Симуляторы и интерфейс

| Среда | Статус | Последний завершённый результат по каждому методу |
| --- | --- | --- |
| iPhone 17 · MeetSpace Profile QA, iOS 27.2 | FAIL | Нативные 15/15. Из 62 UI-тестов прошли 58, не прошёл 1, пропущены 3. |
| iPad Pro 11″ M5, iPadOS 27.2, обычная тестовая сборка | FAIL | Нативные 15/15. Из 62 UI-тестов прошли 38, не прошёл 1, пропущен 1, без завершённого результата 22. |
| Та же модель iPad, диагностическая копия с готовым рабочим пространством | FAIL | Из 29 выбранных UI-тестов прошли 28, не прошёл 1. Только эта серия подтвердила 22 сценария. |
| iOS и iPadOS 18, проверка совместимости, и 26, полный набор | BLOCKED | Установлены лишь среды 27.2. Все четыре попытки выбора устройств зафиксированы в `$A/shared-dd/missing-runtimes.log`. |

Для каждой платформы предусмотрено 62 UI-теста. На iPad с учётом отдельных проверок после входа прошли 60 тестов, один не прошёл и один пропущен из-за размера экрана. Сводка объединяет разные сборки и запуски. **Единого успешного прогона всей матрицы нет.** Если обычный тест прошёл, он имеет приоритет. Для остальных показана проверка после входа при наличии результата. Прерванный запуск не заменяет завершённый. Полная история по методу и типу сборки находится в `$A/iPhone-ui-history.json` и `$A/iPad-ui-history.json`, подсчёт в `$A/coverage-final.py`.

На iPhone пропущены две проверки поворота только для iPad и широкая компоновка от 840 × 450 пунктов. На iPad пропущена проверка фильтра встреч для телефона. Каждая из этих проверок прошла на подходящем экране. В полном прогоне `PhoneRepeat1` из 77 тестов прошли 73, один не прошёл и три пропущены. Повторы `PhoneCheck2–7` охватывают изменённые сценарии. У iPad были повторные задержки системной клавиатуры, поэтому тесты разделены на серии. Названия исходных запусков через обёртку — `AuditiPhone20261203161926` и `AuditiPad20261203162025`. Логи последующих запусков, пакеты `.xcresult` и сводки `*-summary.json` находятся в `$A`.

<details>
<summary>Сценарии, подтверждённые только после входа в диагностической копии iPad (22)</summary>

- `testConferenceHighlightsOnlyTheParticipantWhoIsSpeaking`
- `testConferenceRecordingOffersServerFormatsAndStopsWithConfirmation`
- `testConferenceResumesAfterRotationWithCaptureOff`
- `testCreateGroupWithSelectedMember`
- `testDirectCallAcceptedOnOtherDeviceHasNoCaptureControls`
- `testDirectIncomingAnswerControlsMinimizeAndEnd`
- `testDirectOutgoingCancelFromConversation`
- `testLiveChatHeaderPreferencesAndHistory`
- `testLiveMeetingActionCard`
- `testMobileScheduleShowsSeparateDateAndTimeControls`
- `testOrdinaryPushOptInAndDisableWithFixtureToken`
- `testScreenConflictKeepsDirectCallAndMicrophoneWithFixtures`
- `testScreenShareStartStopAndRestartInConferenceWithFixtures`
- `testSearchAndOpenDirectConversation`
- `testStage07CalendarCreateRescheduleCancelAndViews`
- `testStage07FolderRemovalPreservesChat`
- `testStage07RecordingAccessDeniedNeverStartsPlayer`
- `testStage07RecordingsStatusAndNativePlayerWithLocalFixture`
- `testStage07SettingsPersistProfilePreferencesAndSSHDisabled`
- `testStage08AccountDeletionRequiresPasswordAndConfirmation`
- `testTwoParticipantConferenceTilesKeepVideoProportions`
- `testWideMeetingPrejoinAndSpeakerStage`

</details>

На обеих платформах после повторов не пройден один и тот же метод `testAccessibilityStage08CoreScreens`. Приостановленные проверки полного входа на iPad остаются **BLOCKED** по причинам ниже.

Приложение в UI-сценариях запускается через `App/MeetSpaceApp.swift` с `-uitesting`. Сервер, сигнализация, медиа, уведомления и хранилища подменены в `App/UITestDependencies.swift`. В новых сценариях `-slow-network` задерживает вход, операции с сообщениями и подключение к сокету конференции на 750 мс с поддержкой отмены. Это не измерение пропускной способности или потери пакетов. Нативные XCTest отдельно используют платформенные реализации, в том числе WebRTC M156, Keychain и UIKit.

**Путь входа.** Во время двух неуспешных проверок адреса на iPad клавиатура ещё открывалась, форма смещалась и на экране оставалось введённое значение. После ожидания клавиатуры и сверки всего адреса HTTP и HTTPS прошли на iPhone (`PhoneCheck4`) и iPad (`PadBatch10`). Неверный адрес даёт ожидаемую ошибку, для верного адреса открывается форма с заблокированной отправкой пустых полей. Повторный вход после ошибки с сохранением почты, исправлением пароля и переходом в профиль прошёл в `PhoneCheck2` и `PadBatch11`. Для этого сценария использовались экранная клавиатура и тестовый сервер.

**Отдельная проверка рабочего пространства на iPad.** В нескольких запусках при смене фокуса и показе системного запроса о сохранении пароля XCTest ждал уведомления об окончании анимаций по 60 с за каждое действие. Дважды подряд подобные ожидания наблюдались и на чистом симуляторе. Были прерваны только процессы собственных прогонов. В снятых образцах главный поток ожидал события в системном цикле. Эти наблюдения не позволяют считать приложение зависшим или приписать задержку определённой причине.

Для проверки функций после входа создал отдельную копию исходников в `$A/ui-diagnostic`. При сочетании Debug, `-uitesting` и `-qa-fixture` после восстановления вызывается обычный метод входа модели на синтетическом аккаунте с локальным транспортом. Проверка формы входа в этой серии исключена, проверки самих функций сохранены. Для аудита доступности экран приветствия открыт до перехода к рабочему пространству. Изменения этой копии в код приложения не переносились. Патч, команды и сводки сохранены в `$A/ui-diagnostic.patch`, `init-diag.sh`, `diag-test.sh`, `diag-run.py`, `diag-run.log`, `PadBatch12`, `PadBatch13` и `PadCheck5`.

**Доступность.** Метод `testAccessibilityStage08CoreScreens` проверяет семь категорий на семи экранах. На iPhone в `PhoneRepeat1` оставалось 35 замечаний. В `PhoneCheck2` после исправления областей нажатия их 33, в том числе 16 по Dynamic Type, 13 по контрасту и 4 по возможной обрезке текста. На iPad первый завершённый аудит `PadUI3` дал 48 замечаний, включая пять по областям нажатия. Подробный разбор исходного состояния iPad находится в `$A/ax-review.md`. Повторные замечания о вкладках и аватарах учитываются на каждом экране отдельно.

Увеличение Inter подтверждено на iPhone и iPad для 43 сочетаний размера и стиля, двух начертаний и 12 категорий Dynamic Type. Также на обеих семьях прошёл `testAccessibilityStage08LargeTextLiveFlow`. Эти проверки не гарантируют видимость текста внутри всех реальных контейнеров. На приветствии четыре сообщения об обрезке не содержат идентификатора элемента. Нужна ручная сверка стартового экрана и вкладок при крупном тексте, контраста подписей на фактическом фоне и элементов со статусом частичной поддержки Dynamic Type. Новых исключений аудита не добавлено.

**FAIL · Повторная проверка iPad.** В `PadCheck5` осталось 44 замечания. Из них 22 относятся к масштабированию, 16 к контрасту, одно к пограничному контрасту, четыре к возможной обрезке текста и одно к размеру области нажатия. Число замечаний об областях нажатия на iPad снизилось с пяти до одного, на iPhone с двух до нуля. Внутренний `SwiftUI.VerticalTextView` поля `messageComposer` на iPad сообщает XCTest рамку 257,5 × 16 пунктов при внешней области высотой не менее 48. Ввод и отправка проходят. Для закрытия P2 нужно подтвердить доступность поля при касании у его границ и с VoiceOver. Открытые записи и их привязка к экранам находятся в `$A/{PhoneCheck2,PadCheck5}-ax.json`. Указаны отдельные срабатывания, один компонент может повторяться на нескольких экранах.

**Повторяемость UI-тестов.** После правок профиля отправка сообщения и выход из аккаунта прошли в `PadCheck6`. В обычной сборке iPad также прошли скрытие сообщения и обновление превью в боковой колонке, восстановление черновика, загрузка следующей страницы ссылок и создание конференции с отправкой сообщения (`PadStandard`). В `PadBatch13` отдельно проверены действия с камерой и микрофоном, индикатор речи, демонстрация экрана, настройки звонков, календарь и воспроизведение записи. На iPhone после ожидания закрытия клавиатуры перед созданием встречи прошли повторные проверки геометрии плиток и восстановления захвата в выключенном состоянии (`PhoneCheck6`). Остаточный риск P2 — нестабильное ожидание завершения системных анимаций в обычных тестах iPad. Для оценки частоты нужен непрерывный прогон на выделенном Mac без параллельной сборки других проектов.

**Итог повторов.** В обычном прогоне `PadCheck7` успешно проверены материалы контакта и группы, отказ в доступе к камере и выход из конференции с выключенным захватом. В следующем сценарии снова возникли повторные минутные ожидания XCTest при входе. После исправления синхронизации поворота, возврата к списку чатов и фокуса поля имени все три сценария прошли в `Diagnostic2` с готовым рабочим пространством. На iPhone итоговые `PhoneCheck6` и `PhoneCheck7` прошли полностью, 5/5 и 2/2 соответственно.

**Границы проверки.** Первая пара чистых сборок и архив предшествовали исправлению областей нажатия. Вторая пара чистых сборок в `$A/verified` учитывает эти исправления. Последующие правки отладочного ответа сервера, UI-тестов и интеграционных проверок проверены отдельными сборками тестовых целей. Для воспроизведения использованы `$A/{standard.py,verify-ipad.py,tablet-final.py,diagnostic-recheck.py}` и списки `*-list.txt`. Диагностический режим предназначен только для синтетических данных. Временные симуляторы удалены, исходный набор включённых устройств восстановлен. Сводки и логи сохранены, промежуточные каталоги компиляции очищены по списку `$A/derived-cleanup.txt`. Для повторного прогона нужны новые каталоги сборки и актуальные идентификаторы устройств.

## Сквозные сценарии на локальном стенде

Пять пропущенных по умолчанию серверных тестов прошли отдельно. Использованы одноразовые данные, изолированная VM Lima, локальные HTTP/WS и тестовый адаптер. Для RTP использовался Pion SFU. Время в таблице относится к тестам SwiftPM. Детали запусков, версии и нулевые счётчики после удаления окружения сохранены в `$A/backend/{run.sh,summary.json,cleanup.json}`.

| Сценарий | Статус | Наблюдение |
| --- | --- | --- |
| Два клиента, сообщения, файлы | PASS | 26,158 с. После отключения восстановлены 53 сообщения без дублей. Файлы в личном и групповом чатах совпали побайтно. Выход одного клиента сохранил сеанс другого. |
| Гость, конференция, чат, выход и повторный вход | PASS | 3,681 с для REST. Отдельно в трёх циклах два узла получили синтетические Opus и VP8. Переслано 1 243 пакета, отброшено 0. После выхода 0 комнат, медиаподключений, опубликованных дорожек и подписок. См. `$A/backend/sfu/sfu-cleanup.json`. |
| Личный звонок, пропущенный вызов, освобождение SFU | PASS | 53,407 с. Использован тестовый транспорт push. После выхода 0 медиаподключений, дорожек и подписок. |
| Демонстрация экрана | PASS | 10 запусков и остановок, конфликт презентаций и закрытие сокета отправителя. Передача аудио продолжалась при остановке видео. Итоговые счётчики SFU обнулены. Поток VP8 синтетический. |
| Календарь, папки, настройки, записи и удаление тестовой учётной записи | PASS | 3,908 с и 3,336 с соответственно. Применялись только данные временного стенда. |
| Шестой пропущенный тест, локальный установщик | PASS | `installerNativeSSHHandshakePinningAndStdin` с одноразовыми вариантами Ed25519 и ECDSA P-256 за 3,322 и 3,426 с. Локальная имитация без развёртывания сервера. См. `$A/installer/{ed25519,ecdsa-p256}.log`. |

Серверные сценарии используют ревизию `0bd1248a2411842515af4e02f1e95821616748fb`, для календаря, папок, настроек, записей и удаления аккаунта — `9e6058c31cc07bff0f48d8f7f6a40106c55c4881`. Это разные зафиксированные версии стенда. Проверка обмена между двумя установленными iOS-клиентами по HTTPS/WSS остаётся **BLOCKED** без согласованного стенда и пары устройств.

## Нагрузка и память

**PASS · SwiftPM.** Три последовательных прогона по 6 тестов и 30 циклов на сценарий, 18 из 18 тестов, 540 циклов. Проверены входящий звонок, демонстрация в конференции, локальный канал трансляции, переподключение WebSocket, подготовка загрузки максимального размера, скачивание записи и отмена. По `$A/stress-latest/host-stress.json` время команд составило 14,647 / 6,101 / 9,679 с, медиана 9,679 с. Пиковые суммы RSS дерева SwiftPM составили 950 640 / 884 512 / 856 128 КиБ. Общие страницы могут учитываться дважды. Ранние серии также прошли, но первая команда в `stress-final` ждала освобождения SwiftPM. Из-за параллельных сборок и симуляторов времена не подходят для сравнения быстродействия ревизий.

**PASS · Модели на macOS.** В одном процессе Swift Testing (PID 67312) сделаны три серии по 100 посещений чата с непустой историей и загрузкой, 50 входов и выходов из конференции. Всего 300 посещений, 300 временных файлов, 150 входов и выходов, 150 переключений камеры и 450 переключений микрофона. Чаты заняли 3,815 с, конференции 12,153 с, весь тест с паузами 19,031 с. Тестовый видеотрек менялся с 1 до 0, после каждого выхода проверялись выключенные источники, однократное закрытие движка и сокета, освобождение сессии, сокета, движка и объекта трансляции. После закрытия диалога история и загрузки очищались.

RSS процесса по `mach_task_basic_info` до серии — 46,73 МиБ, через 0,5 с после каждой серии — 54,02, 54,45 и 54,70 МиБ. Рост после первого прогрева составил 0,69 МиБ. Выборка из трёх точек не исключает медленного роста памяти. Исходник разового измерителя, команда и сырые данные сохранены в `$A/load/{Stage08LoadProbe.swift,run.sh,measurement.log,measurements.json}`. Измеритель исключён из штатного пакета после прогона.

**PASS · Нативный WebRTC на симуляторах.** На каждой семье прошёл `testNativePeerOfferAndCloseCyclesWithCaptureOff` с 50 циклами создания предложения, проверкой 16 медиасекций и закрытием peer без захвата. Число медиасекций не равно числу активных дорожек.

**PASS · Процесс приложения в iOS Simulator.** На отдельном iPhone 17 (27.2) запускалась диагностическая копия Debug с `-uitesting`, отключённой анимацией, счётчиками жизненного цикла и переключением экранов SwiftUI из кода. После прогрева (6 чатов, 2 встречи) процесс MeetSpace PID 5888 выполнил 100 входов и выходов из чата за 25,290 с, 50 подключений к конференции и выходов за 55,456 с, 50 включений предпросмотра и смен камеры, 150 переключений микрофона. Общая длительность с прогревом и паузами 110,042 с. В 50 из 50 выходов число активных тестовых дорожек вернулось с 1 к 0, живых сигнальных сокетов, медиадвижков и экранов в контрольных точках осталось 0.

| Контрольная точка | Прогрев | 50 чатов | 100 чатов | 25 встреч | 50 встреч | Выход из аккаунта |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| RSS MeetSpace, МиБ | 302,48 | 294,88 | 289,19 | 207,08 | 190,53 | 215,23 |

В `ConferenceWorkspace.departing` оставалась одна закрытая сессия для согласования выхода перед следующим входом. При выходе из аккаунта сессий и аккаунтов осталось 0. RSS измерен через `ps` при значительной нагрузке хоста. Уменьшение RSS само по себе не доказывает отсутствие утечек. Измерения относятся к состоянию до последней правки областей нажатия. Исходная диагностическая разница и данные — `$A/ios-load/{instrumentation.patch,build.sh,run.py,series.log,measurements.json,results.json}`. Временный симулятор удалён.

**PASS · Запись и проверка данных Instruments.** На том же симуляторе установлен обычный Debug из первой чистой сборки, исполняемые файлы сверены побайтно. Сценарий — приветствие в покое с `-uitesting`. Time Profiler, PID 8185, 15,682 с, всего 2 строки сэмплов и предупреждение об источнике данных. Вывод о CPU по этой записи невозможен. Allocations, PID 9111, 15,654 с, 150 строк статистики. В All Heap Allocations остались 52 077 блоков на 8 669 024 байта, всего выделено 8 851 360 байт. Размер кучи не сопоставим напрямую с RSS.

Первая запись превысила таймаут сохранения. В повторной записи с увеличенным ожиданием исходный парсер поставил BLOCKED для Allocations. Обе трассы повторно экспортированы исправленной функцией с проверкой PID и ненулевых строк. Исходные статусы сохранены отдельно. Материалы — `$A/ios-load/profile-retry/{cpu.trace,allocations.trace,receipt.json}` и `profile-verified-repo.json`.

**BLOCKED · Длительный звонок и оборудование.** Подключённых физических iPhone и iPad нет. Непрерывный двухчасовой разговор с реальными источниками не запускался, подтверждено 0 из 120 минут. Короткие циклы не суммируются. Для завершения нужны два клиента на согласованном стенде, контроль памяти, дорожек и соединений до, во время и после звонка. Отдельно остаются камера, микрофон, маршруты Bluetooth и динамика, прерывание системным вызовом, физическая смена сети, APNs и системный захват ReplayKit.

## Исправления этапа

- **P1 · Запуск CI.** Разбор версии в `scripts/ci_simulators.py` падал на суффиксе `iOS-27-2-iPhone19-4` до выбора устройства любой семьи. Теперь сравнивается числовая версия. Добавлены три теста в `scripts/test_ci_simulators.py` и шаг в `.github/workflows/ios.yml`. Логи до исправления находятся в `$A/before-parser/`, после — в `$A/runtime-tests.log`.
- **P2 · Изоляция сборок.** В общих DerivedData компиляция не находила `SecureEndpointScheme`. В отдельном каталоге тот же код собирается. Параметр `--derived-data-path` позволяет обёртке выбирать отдельный каталог без удаления пользовательских кешей. Прежние ошибки сохранены в `$A/shared-dd/`.
- **P1 · Изоляция XCTest.** До старта нативного теста приложение пыталось восстановить ранее выбранное рабочее пространство. Запрос завершился ошибкой DNS. В генераторе для TestAction обеих схем заданы независимые аргументы с `-uitesting`. Проверки добавлены в `scripts/verify_foundation.py` и `KeychainIntegrationTests.testHostLaunchUsesFixtureWorkspace`. Обычный LaunchAction не менялся.
- **P3 · Доступность.** В `MeetSpaceRootView.swift` увеличены мелкие подписи приветствия, усилен контраст деталей иллюстрации, добавлено произношение названия без декоративной точки. Проверка статических цветов и динамический аудит XCTest учитываются отдельно.
- **P2 · Регрессионные сценарии.** В `FoundationUITests.swift` устранено обращение к рамке ещё отсутствующей вкладки, уточнены фокус клавиатуры, доступность поля ввода во время перехода и прокрутка до конца первой страницы ссылок. Добавлены проверки сохранения черновика, поворота и возврата конференции без самопроизвольного включения захвата. В `SessionWorkspaceTests.swift` и `ConferenceSessionTests.swift` усилены проверки содержимого, дорожек и освобождения ресурсов на каждом цикле.

- **P2 · Профилировщик.** В `scripts/profile_simulator.py` поддержана таблица Statistics внутри дорожки Allocations, когда в первом запуске нет прежней схемы heap. Длительность записи сохранена, ожидание записи файла увеличено в пределах общего лимита. Пять тестов обёрток прошли в `$A/script-regression.log`.
- **P2 · Области нажатия.** На iPad XCTest измерял только текст и значки вместо контролов. Заданы явные интерактивные области и области доступности для фильтров чатов, кнопки вложения, поля сообщения и переключателя вида записей в `ChatComponents.swift`, `LiveMessagesView.swift` и `RecordingLibraryContent.swift`. В `TypographyAccessibilityTests.swift` добавлено шесть сочетаний размера и стиля. На iPad поиск отправленного сообщения ограничен историей, чтобы не нажимать на совпадающее превью бокового списка.
- **P2 · Превью скрытого сообщения.** На iPad в боковой колонке после скрытия сообщения оставался его текст. В `App/UITestDependencies.swift` отладочный сервер теперь возвращает идентификатор последнего сообщения, как в контракте. В `ChatActionsTests.swift` проверены очистка превью и повторное открытие приложения. В рабочий сетевой клиент изменения не вносились.
- **P2 · Действия на планшете.** В `FoundationUITests.swift` поиск ссылок ограничен карточкой контакта, а выход из карточки учитывает постоянно видимый список чатов. При проверке зазора над клавиатурой учитывается измеренная высота панели вкладок iPad, только если панель действительно находится в зазоре. Создание конференции ожидает закрытия клавиатуры после подтверждения названия. Проверка ошибки адреса ожидает обновления дерева доступности, сверяет текст ошибки для HTTP и отсутствие подтверждения сервера.

- **P2 · Поворот и системные окна.** При повороте смена пропорций опережала завершение анимации. На записи из `PadBatch12` видна наклонённая рамка, а XCTest не мог рассчитать точку нажатия камеры. Теперь для обеих ориентаций проверяются две последовательные стабильные выборки размера и положения окна. На видеозаписи `PadStandard` кнопка выхода перекрыта системным запросом «Сохранить пароль?». Тест отклоняет только опознанный запрос сохранения, а распознавание экрана учитывает русскую и английскую подписи. Возврат из переписки после очистки истории учитывает двухколоночную раскладку iPad.

## Связь с этапами 01–07

В колонке интерфейса указаны методы `FoundationUITests` без префикса `test`. Таблица показывает покрытие сценариев. Результат каждого запуска и ограничения приведены выше.

| Этап и исправление | Действия в приложении и UI-тест | Точная проверка и граница |
| --- | --- | --- |
| 01. Маршрут входа, смена аккаунта | Повторить вход после ошибки, выбрать профиль, сменить аккаунт. `ServerCheckWithKeyboardAndLoginRetryReachProfile`, `AccountCardsShowAndSwitchCurrentWorkspace` | `registrationReturnsToRegistrationAfterChangingServer`, `demoCatalogChoosesServerBeforeOpeningRequestedAuthForm`, `logoutRemovesUnreadableInactiveSessionAndKeepsCurrentWorkspace`. Повреждённую запись и возврат к регистрации проверяет модель. |
| 01. Адресат и отметки прочтения | Открыть диалог, отправить сообщение, выйти. `AuthenticatedChatSendAndLogout`, `LiveChatHeaderPreferencesAndHistory` | `queuedRefreshFromPreviousChatCannotRedirectOutgoingMessage`, `closingUnloadedChatPreventsReadOnRetryUntilReopened`. Устаревшие ответы задаёт управляемый транспорт. |
| 01. Незавершённый вход по приглашению | Открыть карточку, войти и выйти. `LiveMeetingActionCard`, `ConferenceCreateMediaControlsChatAndLeave` | `conferenceWorkspaceFailedInviteSetupLeavesBeforeRetry`, `conferenceWorkspaceRetriesUnconfirmedInviteDepartureBeforeAnotherJoin`, `conferenceWorkspaceCloseRetriesUnconfirmedInviteDeparture`. Ошибка 503 после вступления проверяется ниже UI. |
| 02. Уход из диалога и остановка загрузок | Открыть вложение, просмотреть запись, выйти. `MessageAttachmentAndSelectionHaveIndependentTapTargets`, `Stage07RecordingsStatusAndNativePlayerWithLocalFixture` | `repeatedChatVisitsReleaseDownloadedAttachments` (100), `hiddenChatDoesNotAccumulateRealtimeHistory`, `recordingsClosingAccountUnblocksTransferAndReleasesModel`. Состояние файлов и слабые ссылки проверяют модели. |
| 02. Освобождение звонка, команд и сокетов | Принять звонок, свернуть и завершить, перезапустить демонстрацию. `DirectIncomingAnswerControlsMinimizeAndEnd`, `ScreenShareStartStopAndRestartInConferenceWithFixtures` | `conferenceSessionTimedOutLeaveReleasesDiscardedSessionBeforeTransportReturns`, `directCallClosedAccountReleasesCoordinatorDuringStalledHeartbeat`, `directCallExpiresCompletedActionsAcrossLongLivedAccount`, `directCallRetiresSystemReportIDsAfterEachTerminalState`, `droppingUploadConnectionClosesLiveChannelWithoutWaitingForHeartbeatTimeout`. Системный вызов CallKit не поступает. |
| 03. CallKit, переподключение, замена дорожки и остановка ReplayKit | Войти, переключить медиа, показать экран и выйти. `ConferenceCreateMediaControlsChatAndLeave`, `ConferenceDeniedCameraPermissionKeepsCaptureOffAndCanLeave`, `ScreenShareStartStopAndRestartInConferenceWithFixtures` | Нативные `CallAudioIntegrationTests`, `MediaIntegrationTests`. Модели `conferenceSessionReconnectClearsDisconnectNoticeAndRebuildsICE`, `conferenceSessionReplacesScreenReceiverOnTheSameMID`, `extensionStopPreservesReasonExactlyOnceAcrossRestart`. Захват на устройстве и реальный системный picker остаются отдельными проверками. |
| 04. История и прокрутка, миниатюры, плитки | Открыть историю, карточку контакта и конференцию, сменить ориентацию. `LiveChatHeaderPreferencesAndHistory`, `ContactInfoCardAndCompactTabs`, `ConferenceHighlightsOnlyTheParticipantWhoIsSpeaking`, `TwoParticipantConferenceTilesKeepVideoProportions`, `IPadWorkspaceAdaptsToRotation` | `messageTimelineReusesOrderedHistoryBetweenPagesAndLiveUpdates`, `chatScrollPreservesOlderMessagesAndFollowsOwnSend`, `profileThumbnailReusesRasterAndInvalidatesOnPhotoOrSizeChange`, `chatThumbnailDownsamplesLocalFileAndRejectsStaleURL`. Геометрия и цвет в тесте не измеряют FPS и энергопотребление. |
| 05. Конкурентное обновление, повторный вход и устаревшие события WebSocket | Вход после ошибки, переключение аккаунта, повтор при отсутствии сети. `ServerCheckWithKeyboardAndLoginRetryReachProfile`, `AccountCardsShowAndSwitchCurrentWorkspace`, `OfflineStateCanRetryInExplicitDemo` | `concurrentRefreshRejectionExpiresEveryWaiter`, `cancelledRefreshWaiterReleasesBeforeWriteCompletes`, `switchDrainsRefreshAfterInitiatorCancellation`, `passwordLoginKeepsNewCredentialsAfterPriorWorkspaceRefresh`, `stoppedRealtimeIgnoresLateTicketRejection`, `finishWaitsForBackgroundStopToReleaseItsSocket`. Демонстрация offline не воспроизводит аппаратное переключение сети. |
| 05. Отмена передач и поздние ответы | Поиск, отправка, действия сообщения, переход из одного диалога в другой. `SearchAndOpenDirectConversation`, `AuthenticatedChatSendAndLogout`, `ForwardCommentFromAnnaToGroup` | `switchingChatCancelsAllTransfersBeforeAwaitingTheirCleanup`, `messageSearchCursorBelongsToOneQueryAndPage`, `lateSendFailureStaysInOriginalConversation`, `lateMessageActionFailureStaysInOriginalConversation`, `lateEditAcknowledgementDoesNotClearReopenedEditor`. |
| 06. Объединённые компоненты, локализация, REST, IPC | Просмотреть группу, материалы и приглашение, отправить сообщение конференции. `GroupInfoCardAndMembership`, `ChatInfoMaterialsPaginateWithoutButtons`, `DemoConferenceInvitationAdaptsToWindow`, `ConferenceCreateMediaControlsChatAndLeave` | `participantCountUsesRussianPluralForms`, `offsetPaginationPreservesQueryOrderAndInclusiveBounds`, `localSocketFramesPauseStopAndNewLease`, `invalidBroadcastFrameStopsOnlyScreenSharing`. Дополнительно нужны чистые сборки приложения с расширением и проверка поставляемых ресурсов. |
| 07. Выбор клиента, удаление данных, лента, зависимости | Переключить профиль, открыть уведомления, удалить синтетический аккаунт, открыть установщик. `AccountCardsShowAndSwitchCurrentWorkspace`, `WorkspaceNotificationFiltersKeepTheirLabelsAndToggle`, `Stage08AccountDeletionRequiresPasswordAndConfirmation`, `BetaInstallerNavigationAndValidation` | `stage07RestoredAndSwitchedProfilesUseFreshAccountMetadataWithoutReplacingCredentials`, `stage07AccountCleanupRemovesOnlySelectedRecordingCache`, `inboxIsBoundToOneSessionIncludingReloginToTheSameAccount`, `secureEndpointsRequireHostAndRejectUserInfoAndFragments`, `installerPreflightRequiresReviewedBytes`, нативные тесты Keychain и `verify_release.py`. Проверка конфигурации не подтверждает доставку APNs и поведение заблокированного устройства. |

## Воспроизведение

Команды выполняются из корня проекта на Mac с полным Xcode. Для новых прогонов нужны свободные имена каталогов и меток. Локальные вспомогательные сценарии в `$A` фиксируют параметры этой проверки.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
A="$PWD/artifacts/audit-stage08"
xcodebuild -version
xcrun simctl list devices available
python3 scripts/generate_xcode_project.py --check
python3 -m unittest discover -s scripts -p 'test_*simulator*.py' -v
python3 scripts/verify_audit.py
python3 scripts/verify_foundation.py
python3 scripts/verify_contrast.py --report "$A/contrast.json"
python3 scripts/verify_release.py --report "$A/source-release.json"
swift test --package-path Packages/MeetSpaceKit --jobs 2 -Xswiftc -strict-concurrency=complete
python3 scripts/measure_host_stress.py --repeat 3 --output "$(mktemp -d)"
for config in Debug Release; do
  xcodebuild -project MeetSpace.xcodeproj -scheme "MeetSpace-$config" -configuration "$config" \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$(mktemp -d)" build
done
stamp=$(date +%Y%m%d%H%M%S)
for family in iPhone iPad; do
  python3 scripts/ci_simulators.py --family "$family" --runtime-major 27 --scope full \
    --label "Audit$family$stamp" --derived-data-path "$(mktemp -d)"
done
git diff --check
```

Для чистых сборок использовались локальные исходники зависимостей через `-clonedSourcePackagesDirPath` с `-skipPackageUpdates -disableAutomaticPackageResolution -jobs 3`. Точные команды сборок, архива и санитайзеров находятся в `$A/{build.sh,archive.sh,sanitizers.sh}`, итоговый прогон пакета и санитайзеров — в `$A/postflight.sh`. Повторные запуски использовали `$A/retest.sh` (сборка и тестирование) и `$A/reuse.sh` (тестирование собранного продукта). Списки тестов и параметры серий iPad сохранены в `$A/PadBatch*-list.txt`, `pad-loop.py` и `pad-remaining.py`. Для сравнения сводок использовались `python3 "$A/combine.py"` и `python3 "$A/ax-find.py" PhoneCheck2 PadCheck5`. Для Instruments на временном симуляторе выполнялась команда `python3 scripts/profile_simulator.py --simulator "$udid" --output "$A/ios-load/profile" --seconds 15`. Повторный экспорт из сохранённых трасс выполнен через `PYTHONPATH="$PWD" python3 "$A/ios-load/verify-profile-repo.py"`.

Серверный прогон использовал `python3 scripts/<имя>.py --backend <рабочая-копия> --minio-image meetspace-stage03-minio:local --output <новый-каталог>` для `run_backend_contract`, `run_webrtc_contract`, `run_calls_contract`, `run_replaykit_contract` и `stage08_backend_contract`. Временные рабочие копии и VM удалены после прогона.
