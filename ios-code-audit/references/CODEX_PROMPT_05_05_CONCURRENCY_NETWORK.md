# Этап 05. Swift Concurrency и сеть

## Маршруты проверки

- Начни с `Packages/MeetSpaceKit/Sources/API/Authentication.swift`. Проследи, как актор `AuthenticatedClient` обрабатывает одновременные 401, обновляет токен и cookie, повторяет запрос и завершает сессию. Различай отказ 403 на обычном ресурсе и отказ при обновлении сессии. Проверь выход или смену аккаунта во время записи обновлённых данных.
- В `Packages/MeetSpaceKit/Sources/Features/MessagingModel.swift` проверь смену диалога при незавершённой загрузке истории, пагинацию, повтор отправки и отмену вложения. Проследи отмену до транспорта и удаления временного файла. У изменяемого состояния после каждого существенного `await` проверь владельца и актуальность результата. Проверь отмену дочерних задач и `AsyncStream`, границы `Sendable`, приоритеты и возможные взаимные ожидания.
- В `Packages/MeetSpaceKit/Sources/Realtime/UserRealtime.swift` проверь выдачу свежего билета, единственность активного сокета, дедупликацию и восстановление данных через REST после подключения. Сверяй heartbeat с `docs/ios/REALTIME_PROTOCOL.md`: пользовательский канал использует серверный ping и ответ WebSocket pong. У канала конференции отдельный билет и сигнализация в `Packages/MeetSpaceKit/Sources/Realtime/ConferenceSignaling.swift`.

## Сценарии и проверки

На локальных фикстурах воспроизведи конкурирующие запросы, задержанный ответ, отзыв сессии и отмену при закрытии диалога. Проверь остановку reconnect после выхода, ограниченную задержку с jitter и восстановление при потере сети или возврате из фона. Для перехода Wi-Fi ↔ сотовая сеть укажи, проверялся ли физический интерфейс или имитировался разрыв транспорта.

Выборочный прогон пакетных тестов со строгой диагностикой конкурентности:

```sh
swift test --package-path Packages/MeetSpaceKit -Xswiftc -strict-concurrency=complete --filter 'concurrentUnauthorizedRequestsRefreshOnceAndRetryOnce|repeated401ExpiresWithoutInfiniteRefresh|forbiddenAndOfflineDoNotDestroySessions|lateHistoryCannotReplaceAnotherSelectedConversation|cancellingUploadStopsBeforeFinalizeAndRemovesStagedFile|reconnectUsesFreshTicketsDeduplicatesAndStopsOnCancellation'
```

Эти тесты используют управляемые ответы и сокеты. Для изменённого контракта сопоставь поведение с `docs/ios/API_CONTRACTS.md` и текущей реализацией сервера, если она доступна.

## Приёмка

Повторный 401 завершает сессию, отменённый запрос освобождает ресурсы, поздний ответ сохраняет состояние текущего диалога, а при переподключении действует один сокет данного канала. В `audit-reports/STAGE_05_REPORT.md` зафиксируй порядок событий, конечное состояние, обнаруженные гонки или блокировки и результаты выбранных проверок.
