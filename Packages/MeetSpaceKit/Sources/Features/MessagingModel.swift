import Foundation
import Observation
import MeetSpaceCore
import MeetSpaceAPI
import MeetSpaceStorage
import MeetSpaceRealtime
import MeetSpaceMedia

public struct PendingMessage: Identifiable {
    public var id: UUID { draft.id }
    public let conversation: UUID
    public let draft: MessageDraft
    public var failed = false
}
public struct UploadState: Identifiable {
    public var id: UUID { file.id }
    public let conversation: UUID
    public let file: StagedFile
    public var progress = 0.0
    public var attachment: Attachment?
    public var error: String?
}
public struct DownloadState: Identifiable {
    public let id: UUID
    public let filename: String
    public var progress = 0.0
    public var url: URL?
    public var error: String?
}

@MainActor @Observable public final class MessagingModel {
    public let account: AccountRecord
    public let client: AuthenticatedClient
    public let repository: MessagingRepository
    public private(set) var conversations: [Conversation] = []
    public private(set) var listState: LoadState = .loading
    public private(set) var listCursor: String?
    public private(set) var unreadCount = 0
    public private(set) var conversation: Conversation?
    public private(set) var timeline = MessageTimeline()
    public private(set) var historyState: LoadState = .loading
    public private(set) var historyCursor: String?
    public private(set) var historyLoadingMore = false
    public private(set) var searchResults: [ChatMessage] = []
    private var searchPage: (query: String, cursor: String)?
    public var searchCursor: String? { searchPage?.cursor }
    public private(set) var searching = false
    public private(set) var hiddenMessageIDs: Set<UUID> = []
    private var hiddenThreadPreview = ""
    public private(set) var selectedMessageIDs: Set<UUID> = []
    public private(set) var selectingMessages = false
    public private(set) var hidingMessages = false
    public private(set) var forwarding = false
    public private(set) var realtimeState: RealtimeState = .disconnected
    public private(set) var pending: [PendingMessage] = []
    private(set) var lastSubmittedDraftID: UUID?
    public private(set) var uploads: [UploadState] = []
    public private(set) var downloads: [UUID: DownloadState] = [:]
    public var error: String?
    public var text = ""
    public var reply: ChatMessage?
    public var editing: ChatMessage?
    public var listSearch = ""
    public var onlyUnread = false
    public var groupFilter = false
    public var directFilter = false
    public private(set) var active = true
    public private(set) var savingEdit = false
    @ObservationIgnored public var onCallUpdate: (@MainActor (DirectCall) -> Void)?
    @ObservationIgnored public var onRealtimeConnected: (@MainActor () -> Void)?
    @ObservationIgnored private let realtime: UserRealtime
    @ObservationIgnored private let hiddenStore: any HiddenChatMessagesStore
    @ObservationIgnored private var hiddenLoaded = false
    @ObservationIgnored private let files: AccountFileStore
    @ObservationIgnored private var realtimeTask: Task<Void, Never>?
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var listEpoch = UUID()
    @ObservationIgnored private var historyEpoch = UUID()
    @ObservationIgnored private var selectedConversationID: UUID?
    @ObservationIgnored private var selectionEpoch = UUID()
    @ObservationIgnored private var searchEpoch = UUID()
    @ObservationIgnored private var editEpoch = UUID()
    @ObservationIgnored private var foreground = true
    @ObservationIgnored private var callActive = false
    @ObservationIgnored private var visible = false
    @ObservationIgnored private let notificationAudio = AudioSettingsModel()

    /// Настраивает историю, обмен сообщениями и работу с вложениями одного аккаунта.
    /// - Parameters:
    ///   - client: Авторизованный клиент аккаунта.
    ///   - downloads: Транспорт для скачивания вложений.
    ///   - sockets: Фабрика соединений для событий в реальном времени.
    ///   - files: Локальное хранилище вложений аккаунта.
    ///   - hiddenMessages: Хранилище сообщений, скрытых на этом устройстве.
    public init(client: AuthenticatedClient, downloads: any RequestTransport = URLSessionRequestTransport(),
                sockets: any RealtimeSocketFactory = URLSessionSocketFactory(), files: AccountFileStore? = nil,
                hiddenMessages: any HiddenChatMessagesStore = DeviceHiddenChatMessagesStore.shared) {
        account = client.account; self.client = client; self.hiddenStore = hiddenMessages
        let repository = MessagingRepository(client: client, downloads: downloads)
        self.repository = repository
        realtime = UserRealtime(origin: client.account.server, ticket: { try await repository.ticket().ticket }, sockets: sockets)
        self.files = files ?? AccountFileStore(account: client.account)
    }

    /// Запускает получение событий переписки для активного аккаунта.
    public func start() {
        guard active, realtimeTask == nil else { return }
        realtimeTask = Task { [weak self, realtime] in
            await realtime.start()
            for await update in realtime.updates {
                guard let self, self.active, !Task.isCancelled else { return }
                switch update {
                case .state(let state):
                    self.realtimeState = state
                    if state == .connected {
                        self.onRealtimeConnected?()
                        // Subscription first, then a new REST head: the protocol has no replay.
                        self.scheduleListRefresh()
                        if let id = self.conversation?.id { await self.reloadHistory(id) }
                    }
                case .event(let event):
                    if let call = event.call { self.onCallUpdate?(call) }
                    else { self.receive(event) }
                case .authenticationRequired: self.error = "Сессия завершена. Войдите снова."
                }
            }
        }
        scheduleListRefresh()
    }

    /// Согласует получение событий и звуковые уведомления с видимостью приложения.
    /// - Parameter value: Приложение находится на переднем плане.
    public func setForeground(_ value: Bool) async {
        foreground = value
        if !value { notificationAudio.stop() }
        guard active else { return }
        if value { await realtime.start(); scheduleListRefresh(); markVisibleRead() }
        else { readTask?.cancel(); if !callActive { await realtime.stop() } }
    }
    /// Учитывает активный звонок при выборе режима соединения с сервером событий.
    /// - Parameter value: Пользователь участвует в звонке.
    public func setCallActive(_ value: Bool) async {
        callActive = value
        guard active else { return }
        if value || foreground { await realtime.start() }
        else { await realtime.stop() }
    }
    /// Останавливает обработку событий и освобождает ресурсы переписки при закрытии аккаунта.
    public func close() async {
        guard active else { return }
        notificationAudio.stop()
        active = false; visible = false
        releaseThreadResources()
        listEpoch = UUID()
        selectedConversationID = nil; selectionEpoch = UUID()
        let running = Array(tasks.values)
        for task in running { task.cancel() }
        listTask?.cancel(); realtimeTask?.cancel()
        await realtime.finish(); await repository.cancelDownloads()
        for task in running { await task.value }
        tasks = [:]; pending = []; uploads = []
        conversations = []; conversation = nil; text = ""; reply = nil; editing = nil
        do { try await files.clear() } catch { self.error = userMessage(error) }
    }

    /// Загружает список бесед текущего аккаунта.
    /// - Parameter more: Добавить следующую страницу вместо обновления первой.
    public func refreshConversations(more: Bool = false) async {
        guard active else { return }
        if more && listCursor == nil { return }
        listEpoch = UUID(); let epoch = listEpoch
        let cursor = more ? listCursor : nil
        let search = String(listSearch.prefix(100)); let unread = onlyUnread; let type = groupFilter ? "group" : directFilter ? "direct" : nil
        if !more && conversations.isEmpty { listState = .loading }
        do {
            try await loadHiddenMessages()
            guard active, listEpoch == epoch else { return }
            let page = try await repository.conversations(cursor: cursor, search: search, type: type, unreadOnly: unread)
            try Task.checkCancellation()
            guard active, listEpoch == epoch else { return }
            let prior = more ? conversations : []
            var combined = Dictionary(prior.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            for item in page.items { combined[item.id] = item }
            conversations = combined.values.sorted { $0.updatedAt > $1.updatedAt }
            listCursor = nonempty(page.nextCursor); unreadCount = page.unreadCount
            listState = conversations.isEmpty ? .empty : .content
        } catch is CancellationError { }
        catch {
            guard active, listEpoch == epoch else { return }
            listState = error as? APIError == .offline ? .offline : .failed
            self.error = userMessage(error)
        }
    }

    /// Открывает переписку и загружает её историю.
    /// - Parameter id: Идентификатор беседы.
    public func open(_ id: UUID) async {
        guard active, !Task.isCancelled else { return }
        visible = true
        selectionEpoch = UUID(); let epoch = selectionEpoch
        if selectedConversationID != id {
            releaseThreadResources()
            selectedConversationID = id
            conversation = conversations.first { $0.id == id }
            await clearComposer()
            guard active, selectionEpoch == epoch else { return }
        }
        await reloadHistory(id)
    }
    /// Освобождает данные экрана и сохраняет черновик до выбора другой беседы.
    /// - Parameter id: Идентификатор закрываемой беседы.
    public func hide(_ id: UUID) {
        guard visible, selectedConversationID == id else { return }
        visible = false
        // Для превью локально скрытого сообщения достаточно текста предыдущего.
        let previous = hiddenMessageIDs.isEmpty ? "" : previousMessagePreview
        releaseThreadResources()
        hiddenThreadPreview = previous
    }

    /// Отменяет чтение и скачивание, освобождает историю, результаты поиска и временные файлы диалога.
    private func releaseThreadResources() {
        historyEpoch = UUID(); searchEpoch = UUID()
        readTask?.cancel(); readTask = nil
        cancelMessageSelection()
        historyState = .loading; historyCursor = nil; historyLoadingMore = false
        timeline = MessageTimeline(); hiddenThreadPreview = ""; lastSubmittedDraftID = nil
        searchResults = []; searchPage = nil; searching = false
        for id in downloads.keys { tasks[id]?.cancel() }
        let urls = downloads.values.compactMap(\.url)
        downloads = [:]
        if !urls.isEmpty {
            Task { [files] in
                for url in urls { await files.remove(url) }
            }
        }
    }

    /// Заново запрашивает сведения о беседе и первую страницу её истории.
    /// - Parameter id: Идентификатор беседы.
    public func reloadHistory(_ id: UUID) async {
        guard active, visible, selectedConversationID == id else { return }
        historyEpoch = UUID(); let epoch = historyEpoch
        historyState = .loading; historyCursor = nil; historyLoadingMore = false
        // Reset BEFORE the request; events received during the fetch are merged by version.
        timeline = MessageTimeline(); hiddenThreadPreview = ""
        do {
            try await loadHiddenMessages()
            guard active, historyEpoch == epoch else { return }
            let detail = try await repository.conversation(id)
            guard active, historyEpoch == epoch else { return }
            conversation = detail
            let page = try await repository.messages(id)
            try Task.checkCancellation()
            guard active, historyEpoch == epoch, conversation?.id == id else { return }
            merge(page.items, in: id); historyCursor = nonempty(page.nextCursor)
            historyState = timeline.messages.isEmpty ? .empty : .content
            markVisibleRead()
        } catch is CancellationError { }
        catch {
            guard active, historyEpoch == epoch else { return }
            historyState = error as? APIError == .offline ? .offline : .failed
            if case APIError.httpStatus(let status) = error, status == 403 || status == 404 {
                timeline = MessageTimeline(); conversation = nil; await clearComposer()
                guard active, historyEpoch == epoch else { return }
            }
            self.error = userMessage(error)
        }
    }
    /// Загружает более ранние сообщения по курсору открытой переписки.
    public func loadOlder() async {
        guard active, let id = conversation?.id, let cursor = historyCursor, !historyLoadingMore else { return }
        let epoch = historyEpoch; historyLoadingMore = true
        defer { if historyEpoch == epoch { historyLoadingMore = false } }
        do {
            let page = try await repository.messages(id, before: cursor)
            try Task.checkCancellation()
            guard active, historyEpoch == epoch else { return }
            merge(page.items, in: id); historyCursor = nonempty(page.nextCursor)
        } catch is CancellationError { }
        catch { if active, historyEpoch == epoch { self.error = userMessage(error) } }
    }
    /// Ищет сообщения в текущей беседе и обновляет список результатов.
    /// - Parameters:
    ///   - query: Текст запроса.
    ///   - more: Продолжить с курсора предыдущей страницы.
    public func searchMessages(_ query: String, more: Bool = false) async {
        guard active, visible, !Task.isCancelled, let id = conversation?.id else { return }
        // Поле ввода может уже измениться, пока отложенный поиск ещё не запущен.
        if more { guard !searching, searchPage?.query == query else { return } }
        searchEpoch = UUID(); let epoch = searchEpoch
        if !more { searchResults = []; searchPage = nil }
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count >= 2 else { searching = false; return }
        searching = true
        defer { if searchEpoch == epoch { searching = false } }
        do {
            let page = try await repository.messages(id, before: more ? searchCursor : nil, search: query)
            try Task.checkCancellation()
            guard active, conversation?.id == id, searchEpoch == epoch else { return }
            var results = MessageTimeline()
            results.merge(searchResults + page.items, conversation: id)
            searchResults = results.messages.filter { !hiddenMessageIDs.contains($0.id) }
            searchPage = nonempty(page.nextCursor).map { (query, $0) }
        } catch is CancellationError { }
        catch { if active, searchEpoch == epoch { self.error = userMessage(error) } }
    }

    public var canSend: Bool {
        active && !selectingMessages && !savingEdit && conversation != nil && historyState != .loading &&
        text.unicodeScalars.count <= 4000 &&
        uploads.allSatisfy { $0.attachment != nil } &&
        (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !uploads.isEmpty || editing?.attachments.isEmpty == false)
    }
    /// Отправляет черновик сообщения или сохраняет правку существующего.
    public func send() {
        guard canSend, let id = conversation?.id else { return }
        do {
            if let editing {
                let value = text; let message = editing
                editEpoch = UUID(); let epoch = editEpoch; savingEdit = true
                run(UUID()) { model in
                    defer { if model.editEpoch == epoch { model.savingEdit = false } }
                    do {
                        let updated = try await model.repository.edit(id, message: message.id, text: value)
                        guard model.active, model.conversation?.id == id else { return }
                        model.merge([updated], in: id)
                        if model.editEpoch == epoch, model.editing?.id == message.id, model.text == value {
                            model.text = ""; model.editing = nil
                        }
                    } catch {
                        if model.active, model.visible, model.editEpoch == epoch { model.error = userMessage(error) }
                    }
                }
                return
            }
            let draft = try MessageDraft(text: text, replyTo: reply?.id, attachmentIds: uploads.compactMap { $0.attachment?.id })
            pending.append(PendingMessage(conversation: id, draft: draft))
            lastSubmittedDraftID = draft.id
            text = ""; reply = nil
            let sentFiles = uploads; uploads = []
            for upload in sentFiles { Task { await files.remove(upload.file.url) } }
            retry(draft.id)
        } catch { self.error = userMessage(error) }
    }
    /// Повторяет отправку сообщения из очереди с исходным идентификатором.
    /// - Parameter id: Идентификатор черновика в очереди.
    public func retry(_ id: UUID) {
        guard active, tasks[id] == nil, let item = pending.first(where: { $0.id == id }) else { return }
        let epoch = selectionEpoch
        if let position = pending.firstIndex(where: { $0.id == id }) { pending[position].failed = false }
        run(id) { model in
            do {
                let message = try await model.repository.send(item.conversation, draft: item.draft)
                guard model.active else { return }
                if model.conversation?.id == item.conversation { model.merge([message], in: item.conversation) }
                model.pending.removeAll { $0.id == id }
                model.scheduleListRefresh()
            } catch {
                guard model.active, let index = model.pending.firstIndex(where: { $0.id == id }) else { return }
                model.pending[index].failed = true
                model.showActionError(error, in: item.conversation, epoch: epoch)
            }
        }
    }
    /// Показывает ошибку только в том сеансе просмотра, где запустили действие.
    /// - Parameters:
    ///   - error: Ошибка запроса.
    ///   - id: Исходная беседа.
    ///   - epoch: Идентификатор открытия беседы перед запросом.
    private func showActionError(_ error: Error, in id: UUID, epoch: UUID) {
        guard active, visible, !Task.isCancelled, selectionEpoch == epoch, conversation?.id == id else { return }
        self.error = userMessage(error)
    }
    /// Удаляет своё сообщение и обновляет историю и поиск.
    /// - Parameter message: Сообщение из открытой беседы.
    public func delete(_ message: ChatMessage) async {
        guard active, message.senderId == account.user.id, message.isActionable,
              let id = conversation?.id, message.conversationId == id, !hiddenMessageIDs.contains(message.id) else { return }
        let epoch = selectionEpoch
        do {
            let deleted = try await repository.delete(id, message: message.id)
            guard active, conversation?.id == id else { return }
            merge([deleted], in: id); updateSearch([deleted]); scheduleListRefresh()
        } catch { showActionError(error, in: id, epoch: epoch) }
    }

    public var selectableMessages: [ChatMessage] { timeline.messages.filter { $0.isActionable && !hiddenMessageIDs.contains($0.id) } }
    public var selectedMessages: [ChatMessage] {
        guard !selectedMessageIDs.isEmpty else { return [] }
        return timeline.messages.filter {
            selectedMessageIDs.contains($0.id) && $0.isActionable && !hiddenMessageIDs.contains($0.id)
        }
    }
    /// Включает режим группового выбора в переписке.
    /// - Parameter message: Первое сообщение для выделения или `nil` для пустого выбора.
    public func beginMessageSelection(_ message: ChatMessage? = nil) {
        guard active, !hidingMessages else { return }
        selectingMessages = true
        selectedMessageIDs = []
        if let message, message.conversationId == conversation?.id, message.isActionable,
           !hiddenMessageIDs.contains(message.id),
           (timeline.messages + searchResults).contains(where: { $0.id == message.id }) {
            timeline.merge([message], conversation: message.conversationId!)
            selectedMessageIDs.insert(message.id)
        }
    }
    /// Переключает выделение одного сообщения в текущей переписке.
    /// - Parameter id: Идентификатор сообщения.
    public func toggleMessageSelection(_ id: UUID) {
        guard active, selectingMessages, !hidingMessages, selectableMessages.contains(where: { $0.id == id }) else { return }
        if !selectedMessageIDs.insert(id).inserted { selectedMessageIDs.remove(id) }
    }
    /// Выделяет все доступные сообщения в истории или снимает выделение со всех.
    public func toggleAllMessages() {
        guard active, selectingMessages, !hidingMessages else { return }
        let ids = Set(selectableMessages.map(\.id))
        selectedMessageIDs = selectedMessageIDs == ids ? [] : ids
    }
    /// Закрывает режим выбора и сбрасывает список выделенных сообщений.
    public func cancelMessageSelection() { selectingMessages = false; selectedMessageIDs = [] }
    /// Скрывает выбранные сообщения только на этом устройстве, как в Android-версии. История на сервере сохраняется.
    @discardableResult public func hideSelectedMessages() async -> Bool {
        guard active, !hidingMessages, let id = conversation?.id, !selectedMessageIDs.isEmpty,
              selectedMessages.count == selectedMessageIDs.count else { return false }
        let ids = selectedMessageIDs, epoch = selectionEpoch
        hidingMessages = true; error = nil
        defer { hidingMessages = false }
        do {
            let stored = try await hiddenStore.hide(ids, scope: account.id)
            guard active else { return false }
            hiddenMessageIDs.formUnion(stored); hiddenLoaded = true
            timeline.remove(stored); searchResults.removeAll { stored.contains($0.id) }
            if historyState == .content && timeline.messages.isEmpty { historyState = .empty }
            if let reply, stored.contains(reply.id) { self.reply = nil }
            if let editing, stored.contains(editing.id) { self.editing = nil; text = "" }
            if conversation?.id == id, selectionEpoch == epoch { cancelMessageSelection() }
            pruneMessageSelection()
            return true
        } catch {
            if active { self.error = "Не удалось сохранить список удалённых на этом устройстве сообщений." }
            return false
        }
    }
    /// Возвращает текст для предварительного просмотра беседы с учётом скрытых сообщений.
    /// - Parameter item: Беседа в списке чатов.
    public func conversationPreview(_ item: Conversation) -> String {
        guard let last = item.lastMessageID, hiddenMessageIDs.contains(last) else { return item.preview }
        guard item.id == conversation?.id else { return "" }
        return visible ? previousMessagePreview : hiddenThreadPreview
    }

    private var previousMessagePreview: String {
        guard let previous = timeline.messages.last else { return "" }
        return previous.isDeleted ? "Сообщение удалено" : previous.shareText
    }
    /// Закрепляет или открепляет сообщение открытой беседы.
    /// - Parameter message: Сообщение, у которого меняется закрепление.
    public func pin(_ message: ChatMessage) async {
        guard active, message.isActionable, let id = conversation?.id, message.conversationId == id,
              !hiddenMessageIDs.contains(message.id) else { return }
        let epoch = selectionEpoch
        do {
            try await repository.pin(id, message: message.id, pinned: !message.pinned)
            guard active, conversation?.id == id else { return }
            await reloadHistory(id)
        } catch { showActionError(error, in: id, epoch: epoch) }
    }
    /// Пересылает сообщения в выбранную беседу. Форма использует один ключ запроса для всех повторных попыток с этим получателем.
    /// - Parameters:
    ///   - messages: Сообщения из исходной беседы.
    ///   - destination: Идентификатор чата-получателя.
    ///   - requestID: Ключ повтора одной и той же пересылки.
    @discardableResult public func forward(_ messages: [ChatMessage], to destination: UUID, requestID: UUID) async throws -> UUID {
        try await performForward(messages, requestID: requestID) { destination }
    }
    /// Пересылает сообщения в личный чат с указанным пользователем.
    /// - Parameters:
    ///   - messages: Сообщения из исходной беседы.
    ///   - userID: Идентификатор получателя.
    ///   - requestID: Ключ повтора одной и той же пересылки.
    @discardableResult public func forward(_ messages: [ChatMessage], toUser userID: UUID, requestID: UUID) async throws -> UUID {
        try await performForward(messages, requestID: requestID) {
            try await self.repository.direct(userID: userID).id
        }
    }
    /// Проверяет сообщения, определяет чат-получатель и выполняет пересылку.
    /// - Parameters:
    ///   - messages: Выбранные сообщения.
    ///   - requestID: Идентификатор операции для повторной отправки.
    ///   - destination: Асинхронно возвращает идентификатор целевой беседы.
    private func performForward(_ messages: [ChatMessage], requestID: UUID,
                                destination: () async throws -> UUID) async throws -> UUID {
        try Task.checkCancellation()
        guard active, !forwarding, let source = conversation?.id, !messages.isEmpty else { throw ClientError.invalidInput }
        func validMessages() -> Bool {
            active && conversation?.id == source && messages.allSatisfy({ original in
                  let current = (timeline.messages + searchResults).filter { $0.id == original.id }.max { $0.version < $1.version }
                  return original.conversationId == source && current?.conversationId == source &&
                      current?.isActionable == true && !hiddenMessageIDs.contains(original.id)
              })
        }
        guard validMessages() else { throw ClientError.invalidInput }
        forwarding = true
        defer { forwarding = false }
        let target = try await destination()
        try Task.checkCancellation()
        guard validMessages() else { throw ClientError.invalidInput }
        _ = try await repository.forward(target, source: source, messages: messages.map(\.id), requestID: requestID)
        try Task.checkCancellation()
        guard active else { throw CancellationError() }
        scheduleListRefresh()
        if conversation?.id == target { await reloadHistory(target) }
        return target
    }
    /// Загружает локальный набор скрытых сообщений активного аккаунта.
    private func loadHiddenMessages() async throws {
        guard !hiddenLoaded else { return }
        do {
            let ids = try await hiddenStore.load(scope: account.id)
            guard active else { throw CancellationError() }
            hiddenMessageIDs.formUnion(ids); hiddenLoaded = true
        } catch is CancellationError { throw CancellationError() }
        catch { throw ClientError.storage }
    }
    /// Убирает из выделения сообщения, которые уже нельзя выбрать.
    private func pruneMessageSelection() {
        guard !selectedMessageIDs.isEmpty else { return }
        selectedMessageIDs.formIntersection(Set(selectableMessages.map(\.id)))
    }
    /// Применяет новые версии сообщений к результатам поиска и убирает скрытые.
    /// - Parameter incoming: Изменения сообщений из истории или событий сервера.
    private func updateSearch(_ incoming: [ChatMessage]) {
        let updates = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        searchResults = searchResults.compactMap { old in
            if hiddenMessageIDs.contains(old.id) { return nil }
            if let fresh = updates[old.id], fresh.version >= old.version { return fresh }
            return old
        }
    }

    /// Копирует вложения в хранилище аккаунта и ставит их на отправку.
    /// - Parameter urls: Локальные адреса выбранных файлов.
    public func importFiles(_ urls: [URL]) async {
        guard active, visible, let id = conversation?.id, editing == nil else { return }
        let epoch = selectionEpoch
        guard urls.count + uploads.count <= FilePolicy.maximumAttachments else { error = "Можно приложить не больше 5 файлов."; return }
        for url in urls {
            do {
                let staged = try await files.stage(url)
                guard active, visible, !Task.isCancelled, selectionEpoch == epoch, conversation?.id == id,
                      editing == nil, uploads.count < FilePolicy.maximumAttachments else {
                    await files.remove(staged.url); return
                }
                uploads.append(UploadState(conversation: id, file: staged))
                retryUpload(staged.id)
            } catch {
                guard active, visible, !Task.isCancelled, selectionEpoch == epoch else { return }
                self.error = userMessage(error)
            }
        }
    }
    /// Запускает загрузку подготовленного вложения и обновляет её прогресс.
    /// - Parameter id: Идентификатор локальной копии файла.
    public func retryUpload(_ id: UUID) {
        guard active, tasks[id] == nil, let index = uploads.firstIndex(where: { $0.id == id }) else { return }
        let upload = uploads[index]; uploads[index].error = nil; uploads[index].progress = 0
        run(id) { model in
            do {
                let attachment = try await model.repository.upload(upload.conversation,
                    input: UploadInput(id: id, filename: upload.file.filename, mimeType: upload.file.mimeType, size: upload.file.size),
                    file: upload.file.url, progress: { [weak model] value in
                        Task { @MainActor in model?.uploadProgress(id, value) }
                    })
                guard model.active, let position = model.uploads.firstIndex(where: { $0.id == id }) else { return }
                model.uploads[position].attachment = attachment; model.uploads[position].progress = 1
            } catch {
                guard model.active, let position = model.uploads.firstIndex(where: { $0.id == id }) else { return }
                model.uploads[position].error = userMessage(error)
            }
        }
    }
    /// Отменяет отправку вложения и удаляет подготовленную копию.
    /// - Parameter id: Идентификатор вложения в очереди.
    public func cancelUpload(_ id: UUID) async {
        guard let index = uploads.firstIndex(where: { $0.id == id }) else { return }
        let upload = uploads.remove(at: index)
        let task = tasks[id]
        task?.cancel()
        await task?.value
        await files.remove(upload.file.url)
    }
    /// Скачивает вложение текущей беседы во временное хранилище аккаунта.
    /// - Parameter attachment: Метаданные вложения из сообщения.
    public func download(_ attachment: Attachment) {
        guard active, visible, let conversation = conversation?.id, tasks[attachment.id] == nil else { return }
        let id = attachment.id
        if downloads[id]?.url != nil { return }
        downloads[id] = DownloadState(id: id, filename: attachment.filename)
        run(id) { model in
            do {
                let data = try await model.repository.download(conversation, attachment: attachment, progress: { [weak model] value in
                    Task { @MainActor in
                        guard let model, model.active else { return }
                        model.downloads[id]?.progress = value
                    }
                })
                try Task.checkCancellation()
                guard model.active else { return }
                let url = try await model.files.storeDownload(data, filename: attachment.filename)
                guard model.active, !Task.isCancelled else { await model.files.remove(url); return }
                model.downloads[id]?.url = url; model.downloads[id]?.progress = 1
            } catch { if model.active { model.downloads[id]?.error = userMessage(error) } }
        }
    }
    /// Отменяет задачу скачивания вложения.
    /// - Parameter id: Идентификатор вложения.
    public func cancelDownload(_ id: UUID) { tasks[id]?.cancel() }

    /// Добавляет беседу из формы создания группы или чата и обновляет список. Отменой запроса и показом ошибок управляет форма.
    /// - Parameter item: Беседа, полученная от сервера.
    public func acceptConversation(_ item: Conversation) async {
        guard active else { return }
        if !conversations.contains(where: { $0.id == item.id }) { conversations.insert(item, at: 0) }
        listState = .content
        await refreshConversations()
    }
    /// Обновляет сведения о беседе в открытом чате и списке.
    /// - Parameter item: Актуальная версия беседы.
    func updateCachedConversation(_ item: Conversation) {
        guard active else { return }
        if conversation?.id == item.id { conversation = item }
        if let index = conversations.firstIndex(where: { $0.id == item.id }) { conversations[index] = item }
    }

    /// Применяет команду заголовка к личному или групповому чату.
    /// - Parameters:
    ///   - action: Выбранная команда.
    ///   - id: Идентификатор открытой беседы.
    func applyHeaderAction(_ action: ChatHeaderAction, to id: UUID) async throws {
        guard active, let item = conversation, item.id == id else { throw CancellationError() }
        switch action {
        case .mute where !item.isGroup:
            let updated = try await repository.setNotifications(id, enabled: !item.notificationsEnabled)
            guard active else { return }
            updateCachedConversation(updated)
            scheduleListRefresh()
        case .clear where !item.isGroup:
            try await repository.clearDirectHistory(id)
            guard active else { return }
            if conversation?.id == id {
                cancelMessageSelection()
                searchEpoch = UUID(); searchResults = []; searchPage = nil; searching = false
                reply = nil; editing = nil
                await reloadHistory(id)
            }
            scheduleListRefresh()
        case .hide where !item.isGroup:
            try await repository.hideDirectConversation(id)
            if active { await removedConversation(id) }
        case .leave where item.isGroup && item.myRole != "owner":
            try await repository.leaveGroup(id)
            if active { await removedConversation(id) }
        default:
            throw ClientError.invalidInput
        }
    }

    /// Убирает беседу из списка, закрывает её историю и очищает связанные черновики.
    /// - Parameter id: Идентификатор удалённой или скрытой беседы.
    public func removedConversation(_ id: UUID) async {
        conversations.removeAll { $0.id == id }
        if selectedConversationID == id {
            selectedConversationID = nil; selectionEpoch = UUID()
            releaseThreadResources()
            conversation = nil; await clearComposer()
        }
        pending.removeAll { $0.conversation == id }
        scheduleListRefresh()
    }

    /// Применяет событие аккаунта к сообщениям и списку бесед.
    /// - Parameter event: Событие канала пользователя.
    private func receive(_ event: UserEvent) {
        guard active else { return }
        if event.type == "conversation.member.removed", event.userID == account.user.id, let id = event.conversationID {
            // Revoke visible data immediately; never keep removed group history on screen.
            run(UUID()) { await $0.removedConversation(id) }
            return
        }
        if let id = event.conversationID, let message = event.message {
            if event.type == "message.created", message.isActionable, message.senderId != account.user.id,
               event.notificationsEnabled == true, !(visible && conversation?.id == id) {
                Task { [weak self] in
                    guard let self, self.active, self.foreground, !self.callActive,
                          ForegroundNotificationSound.enabled, AudioSessionUse.idle else { return }
                    await self.notificationAudio.test(.signals, respectingSilentMode: true)
                }
            }
            if conversation?.id == id { merge([message], in: id); markVisibleRead() }
            if message.senderId == account.user.id { pending.removeAll { $0.id == message.clientRequestId } }
        } else if visible, let id = event.conversationID, id == conversation?.id,
                  event.type != "conversation.read.updated" {
            run(UUID()) { await $0.reloadHistory(id) }
        }
        scheduleListRefresh()
    }
    /// Объединяет сообщения с историей указанной беседы.
    /// - Parameters:
    ///   - messages: Полученные версии сообщений.
    ///   - id: Идентификатор беседы.
    private func merge(_ messages: [ChatMessage], in id: UUID) {
        guard visible, selectedConversationID == id else { return }
        timeline.merge(messages.filter { !hiddenMessageIDs.contains($0.id) }, conversation: id)
        updateSearch(messages)
        pruneMessageSelection()
        let acknowledged = Set(messages.filter { $0.senderId == account.user.id }.map(\.clientRequestId))
        pending.removeAll { $0.conversation == id && acknowledged.contains($0.id) }
        if !timeline.messages.isEmpty { historyState = .content }
    }
    /// Планирует отправку отметки о прочтении для видимой переписки.
    private func markVisibleRead() {
        guard active, visible, foreground, let id = conversation?.id, let last = timeline.messages.last else { return }
        readTask?.cancel()
        readTask = Task { [weak self, repository] in
            do {
                try await Task.sleep(for: .milliseconds(300))
                _ = try await repository.markRead(id, through: last.id)
                guard let self, self.active, !Task.isCancelled else { return }
                self.scheduleListRefresh()
            } catch { /* Read receipts retry on visibility/resnapshot; message delivery stays usable. */ }
        }
    }
    /// Планирует отложенное обновление списка бесед.
    private func scheduleListRefresh() {
        listTask?.cancel()
        listTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            await self?.refreshConversations()
        }
    }
    /// Сбрасывает черновик, контекст редактирования и подготовленные вложения.
    private func clearComposer() async {
        let previous = uploads
        text = ""; reply = nil; editing = nil; uploads = []
        editEpoch = UUID(); savingEdit = false
        // Одна задержанная передача не должна дать остальным завершить отправку в покинутый чат.
        for upload in previous { tasks[upload.id]?.cancel() }
        for upload in previous {
            await tasks[upload.id]?.value
            await files.remove(upload.file.url)
        }
    }
    /// Записывает прогресс отправки для вложения, которое ещё находится в очереди.
    /// - Parameters:
    ///   - id: Идентификатор вложения.
    ///   - progress: Доля отправленных данных.
    private func uploadProgress(_ id: UUID, _ progress: Double) {
        guard active, let position = uploads.firstIndex(where: { $0.id == id }), uploads[position].attachment == nil else { return }
        uploads[position].progress = progress
    }
    /// Регистрирует асинхронную задачу и снимает её с учёта при завершении.
    /// - Parameters:
    ///   - id: Ключ задачи в очереди.
    ///   - operation: Работа с активной моделью переписки.
    private func run(_ id: UUID, operation: @escaping @MainActor (MessagingModel) async -> Void) {
        guard active, tasks[id] == nil else { return }
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            await operation(self)
            self.tasks[id] = nil
        }
    }
    /// Возвращает непустой курсор для следующей страницы.
    /// - Parameter value: Курсор из ответа сервера.
    private func nonempty(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
}
