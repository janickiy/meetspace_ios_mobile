---
name: ios-code-audit
description: Поэтапный аудит приложения MeetSpace для iPhone и iPad в репозитории meetspace_ios_mobile. Используй для проверки и исправления дефектов в MeetSpaceKit, приложении и расширении ReplayKit. Поддерживает полный аудит, отдельный этап и режим «только отчёт».
---

# Аудит meetspace_ios_mobile

Выбери этап по номеру, теме или имени файла. Названия файлов и порядок взяты из `MEETSPACE_IOS_AUDIT_8_STAGES.zip`. Инструкции внутри адаптированы к рабочему дереву `meetspace_ios_mobile`. Для полного аудита проходи этапы последовательно. Для отдельного этапа открой только его промпт. Если вопрос объединяет несколько тем, выбери соответствующие разделы этих этапов. При просьбе объяснить порядок работы или дать план опиши его в чате.

| Этап | Тема | Промпт для MeetSpace |
| --- | --- | --- |
| 01 | Аудит архитектуры и исправление ошибок | [CODEX_PROMPT_01_01_AUDIT_AND_BUG_FIXES.md](references/CODEX_PROMPT_01_01_AUDIT_AND_BUG_FIXES.md) |
| 02 | Утечки памяти и жизненный цикл объектов | [CODEX_PROMPT_02_02_MEMORY_LEAKS.md](references/CODEX_PROMPT_02_02_MEMORY_LEAKS.md) |
| 03 | WebRTC, камера, микрофон и видеоконференции | [CODEX_PROMPT_03_03_WEBRTC_MEDIA.md](references/CODEX_PROMPT_03_03_WEBRTC_MEDIA.md) |
| 04 | Оптимизация Swift и SwiftUI | [CODEX_PROMPT_04_04_SWIFTUI_PERFORMANCE.md](references/CODEX_PROMPT_04_04_SWIFTUI_PERFORMANCE.md) |
| 05 | Swift Concurrency и сеть | [CODEX_PROMPT_05_05_CONCURRENCY_NETWORK.md](references/CODEX_PROMPT_05_05_CONCURRENCY_NETWORK.md) |
| 06 | Удаление дублей, мёртвого кода и ресурсов | [CODEX_PROMPT_06_06_DEDUP_DEAD_CODE.md](references/CODEX_PROMPT_06_06_DEDUP_DEAD_CODE.md) |
| 07 | Безопасность iOS-клиента | [CODEX_PROMPT_07_07_SECURITY.md](references/CODEX_PROMPT_07_07_SECURITY.md) |
| 08 | Регрессия, нагрузка и финальная проверка | [CODEX_PROMPT_08_08_FINAL_TESTS.md](references/CODEX_PROMPT_08_08_FINAL_TESTS.md) |

## Работа с проектом

- Выполняй команды из корня проверяемой рабочей копии. Определи её через `git rev-parse --show-toplevel`, сверь `MeetSpace.xcodeproj` и `Packages/MeetSpaceKit/Package.swift`. Запиши `git rev-parse HEAD` и `git status --short --branch` до правок. При изменении структуры найди текущую реализацию по символу и его вызовам.
- Приложение запускается из `App/MeetSpaceApp.swift`. Рабочий режим подключает платформенные сервисы, а аргумент Debug-сборки `-uitesting` выбирает зависимости из `App/UITestDependencies.swift`. Указывай, какой путь использовал тест. Код пакета находится в `Packages/MeetSpaceKit/Sources`, модульные и интеграционные тесты — в `Packages/MeetSpaceKit/Tests`. Системные тесты и тесты интерфейса — в `Tests/MeetSpaceTests` и `Tests/MeetSpaceUITests`. Точка входа расширения ReplayKit — `BroadcastExtension/SampleHandler.swift`.
- Схемы приложения — `MeetSpace-Debug` и `MeetSpace-Release`. Параметры генерации Xcode-проекта задаёт `scripts/generate_xcode_project.py`, состав модулей и ресурсов пакета — `Packages/MeetSpaceKit/Package.swift`. Матрицу CI сверяй с `.github/workflows/ios.yml`. Перед проверками симулятора определи доступные среды через `xcodebuild -version` и `xcrun simctl list devices available`. Если выбран Command Line Tools, укажи установленный полный Xcode через `DEVELOPER_DIR` для текущего запуска.
- Документы `docs/ios` и `docs/stage08` содержат материалы предыдущих этапов разработки. Проверяй выводы на текущей ревизии. Для изменений клиента сохраняй совместимость с действующими REST/WebSocket-контрактами и Pion SFU. Для системных проверок используй тестовые аккаунты и локальные фикстуры или согласованный стенд.

## Исправления и отчёты

При запуске этапа исправляй подтверждённые дефекты и покрывай существенные исправления регрессионной проверкой. При запросе «только отчёт» ограничься анализом и проверками. Соблюдай границы пользовательских изменений в рабочей копии.

Оцени находки по влиянию. P0 — падение, потеря данных или критическая проблема безопасности либо ресурсов. P1 — серьёзное нарушение функции или производительности. P2 — проблема архитектуры или дублирование. P3 — косметический дефект.

Сохраняй результат в указанный в этапе файл `audit-reports/STAGE_NN_REPORT.md`. Привяжи выводы к путям, сценариям и фактическим командам. Укажи исправления, метрики до и после, оставшиеся риски и пропущенные проверки. Различай данные SwiftPM на macOS, симулятора, физического устройства и стенда. Отметь обязательные проверки как `PASS`, `FAIL` или `BLOCKED` с причиной. Перед переходом к следующему этапу устрани сбой обязательной проверки или зафиксируй блокирующую зависимость и останови последовательный проход.
