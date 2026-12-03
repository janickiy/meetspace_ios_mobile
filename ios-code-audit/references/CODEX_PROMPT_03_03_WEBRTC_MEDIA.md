# Этап 03. WebRTC, камера, микрофон и видеоконференции

## Путь от входа в комнату до видеоплитки

В `Packages/MeetSpaceKit/Sources` проследи получение билета через `API/ConferenceRepository.swift`, состояние комнаты в `Features/ConferenceSession.swift`, SDP/ICE и сообщения WebSocket в `Realtime/ConferenceSignaling.swift`. Проверь публикацию микрофона, камеры и экрана в `Media/NativeConferenceMediaEngine.swift`, доставку полученной дорожки из `Media/NativePeer.swift`, её привязку к участнику в `ConferenceSession` и показ в `Media/ConferenceVideoRenderer.swift`. При reconnect и ICE restart сверь число соединений, дорожек и плиток с фактическим составом конференции.

Для личного звонка проверь передачу аудиосессии между `Calling/NativeSystemCalling.swift` и `Media/CallAudioSessionBridge.swift`. Для демонстрации экрана проследи путь кадров из `BroadcastExtension/SampleHandler.swift` через App Group и модуль `Broadcast`. При отказе в разрешении, отмене, прерывании и выходе проверь остановку захвата и очистку старых сессий.

## Что запускать

- На хосте проверь состояние конференции с тестовыми зависимостями:

  ```sh
  swift test --package-path Packages/MeetSpaceKit --filter 'conferenceSession|conferenceMetersOnlySpeakingMicrophoneTracksAndClearsSilence'
  ```

- На iOS проверь тесты нативного WebRTC и активации звука. Подставь UUID доступного симулятора iPhone или iPad в `SIMULATOR_UDID`.

  ```sh
  xcodebuild test -project MeetSpace.xcodeproj -scheme MeetSpace-Debug \
    -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
    -only-testing:MeetSpaceTests/MediaIntegrationTests \
    -only-testing:MeetSpaceTests/CallAudioIntegrationTests
  ```

- Для сверки с Pion SFU используй `python3 scripts/run_webrtc_contract.py --backend "$BACKEND_DIR"` при наличии Go, Docker, образа MinIO и чистого локального checkout на ревизии, указанной в скрипте. Скрипт проверяет REST и синтетический RTP в изолированных контейнерах. Двусторонний звук и изображение подтверждай звонком между клиентами.

## Сценарии и приёмка

Проведи 50 циклов входа/выхода, 50 смен камеры, 50 переключений микрофона и отдельную двухчасовую конференцию на тестовом стенде. Проверь входящий системный звонок и смену ориентации iPhone/iPad. На физическом устройстве проверь разрешения, обе камеры при наличии, слышимость у второго участника и освобождение камеры и микрофона после выхода, ошибки и отмены.

В `audit-reports/STAGE_03_REPORT.md` приведи фактические счётчики и длительность, результат восстановления связи, число оставшихся peer connections, renderer и track. Укажи, какие результаты получены на фикстуре, симуляторе, SFU и физическом устройстве.
