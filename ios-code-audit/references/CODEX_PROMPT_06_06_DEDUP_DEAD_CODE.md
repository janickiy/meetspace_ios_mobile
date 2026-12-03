# Этап 06. Удаление дублей, мёртвого кода и ресурсов

## Кандидаты

Ищи повторяющиеся SwiftUI-представления, модели, сетевые адаптеры и обработку ошибок, а также неиспользуемые типы, флаги, ресурсы и зависимости. У похожих экранов в `Packages/MeetSpaceKit/Sources/Features` сначала установи вызывающие стороны. Например, `MessagesView.swift` и `LiveMessagesView.swift` обслуживают разные источники данных. Сверь вход через деморежим, рабочий аккаунт, `App/UITestDependencies.swift` и отдельный продукт `FoundationPreviewRenderer`. Объединяй код, только если сохраняются контракты всех потребителей.

## Проверка использования

- В `Packages/MeetSpaceKit/Package.swift` проверь SwiftPM-продукты, платформенные условия и объявления ресурсов. Учитывай поиск по имени через `Bundle.module`: набор иконок и шрифты в DesignSystem, фотографии чатов и конференций в Features, подписанные файлы установщика в Installer. Найди места загрузки, записи манифеста, лицензии и динамические ключи локализации.
- Для системных входов проверь `App/MeetSpaceAppDelegate.swift`, callbacks CallKit и push. В `BroadcastExtension/Info.plist` система находит `SampleHandler` по `NSExtensionPrincipalClass`. Проверь также делегаты, селекторы и ветки условной компиляции iOS, macOS и Debug.
- Сопоставь члены Xcode-целей с `scripts/generate_xcode_project.py`. Если состав цели изменился, обнови проект штатным генератором. Для проверки согласованности используй `python3 scripts/generate_xcode_project.py --check`. Ссылки на ресурсы и локализацию дополнительно проверяет `python3 scripts/verify_foundation.py`.

## Подтверждение

Проверь сборку затронутых продуктов SwiftPM, приложения и встроенного расширения в схемах `MeetSpace-Debug` и `MeetSpace-Release`. Для Release используй `xcodebuild -project MeetSpace.xcodeproj -scheme MeetSpace-Release -configuration Release -destination 'generic/platform=iOS Simulator' build`. Для изменённого ресурса пройди сценарий его загрузки в собранном приложении. Если использование неоднозначно, сохрани кандидата и укажи, какой проверки не хватило.

В `audit-reports/STAGE_06_REPORT.md` для каждого удаления укажи доказательство и затронутые цели. Критерии — доступны прежние функции и API, проходят сборки всех доступных целей.
