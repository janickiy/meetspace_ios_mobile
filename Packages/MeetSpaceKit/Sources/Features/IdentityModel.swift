import Foundation
import Observation
import MeetSpaceCore
import MeetSpaceAPI
import MeetSpaceStorage
import MeetSpaceCalling

/// Serializes identity mutations. Every active workspace is a fresh, immutable account scope.
@MainActor @Observable public final class IdentityModel {
    public private(set) var index = AccountIndex()
    public private(set) var messaging: MessagingModel?
    public private(set) var conferences: ConferenceWorkspace?
    public private(set) var calls: DirectCallCoordinator?
    public private(set) var calendar: CalendarModel?
    public private(set) var folders: FoldersModel?
    public private(set) var settings: SettingsModel?
    public private(set) var recordings: RecordingsModel?
    public let notifications: PushRegistrationModel
    public private(set) var busy = false
    public private(set) var deletingAccount = false
    public var addingAccount = false
    public var error: String?
    public var information: String?
    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let systemCalling: any SystemCalling
    @ObservationIgnored private var sessionEvents: Task<Void, Never>?
    @ObservationIgnored private var epoch = UUID()

    /// Подготавливает службы авторизации, звонков и уведомлений для сессии аккаунта.
    /// - Parameter dependencies: Сервисы и хранилища приложения.
    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        systemCalling = dependencies.calling()
        notifications = PushRegistrationModel(platform: dependencies.notifications(), store: dependencies.pushStore)
    }

    /// Читает сохранённый список аккаунтов и восстанавливает рабочее пространство активного пользователя.
    public func restore() async {
        guard !busy, messaging == nil else { return }
        busy = true; defer { busy = false }
        do {
            index = try await dependencies.accounts.load().validated()
            guard let account = index.accounts.first(where: { $0.id == index.activeID }) else { return }
            try await activateStored(account, allowOffline: true)
        } catch { self.error = userMessage(error) }
    }

    /// Регистрирует пользователя и сообщает, подтвердил ли сервер регистрацию.
    /// - Parameters:
    ///   - server: Проверенный адрес сервера регистрации.
    ///   - email: Почта нового пользователя.
    ///   - password: Пароль нового аккаунта.
    ///   - confirmation: Повторный ввод пароля для проверки.
    ///   - name: Отображаемое имя пользователя.
    public func register(server: ServerOrigin?, email: String, password: String, confirmation: String, name: String) async -> Bool {
        guard !busy else { return false }
        busy = true; error = nil; information = nil; defer { busy = false }
        do {
            guard let server, password == confirmation else { throw ClientError.invalidInput }
            _ = try await AuthenticationGateway(origin: server, transport: dependencies.transport())
                .register(email: email, password: password, name: name)
            information = "Аккаунт создан. Войдите с новым паролем."
            return true
        } catch { self.error = userMessage(error); return false }
    }

    /// Авторизует пользователя на сервере и открывает рабочее пространство аккаунта.
    /// - Parameters:
    ///   - server: Проверенный адрес сервера входа.
    ///   - email: Почта пользователя.
    ///   - password: Пароль для входа.
    public func login(server: ServerOrigin?, email: String, password: String) async {
        guard !busy else { return }
        busy = true; error = nil; information = nil; defer { busy = false }
        do {
            guard let server else { throw ClientError.invalidInput }
            let normalized = try AccountValidation.email(email)
            let existing = index.accounts.first { $0.server == server && $0.user.email.lowercased() == normalized }
            guard existing != nil || index.accounts.filter({ $0.server == server }).count < 5 else { throw ClientError.accountLimit }
            var cookie: String?
            if let existing, let saved = try await dependencies.credentials.read(existing.key) {
                // Reuse a valid cookie to rotate the old session. A password login can replace an unreadable session.
                cookie = try? WireJSON.decoder().decode(SessionCredentials.self, from: saved).validated().sessionCookie
            }
            let signed = try await AuthenticationGateway(origin: server, transport: dependencies.transport())
                .login(email: normalized, password: password, previousCookie: cookie)
            var next = index; try next.upsert(signed.account)
            // Both clients use the same secure-store key on password reauthentication.
            if messaging?.account.id == signed.account.id {
                await retireWorkspace()
                messaging = nil
            }
            try await dependencies.credentials.write(WireJSON.encoder().encode(signed.credentials), for: signed.account.key)
            do { try await dependencies.accounts.save(next) }
            catch {
                // A newly created session that cannot be indexed must not remain orphaned locally.
                if existing == nil { try? await dependencies.credentials.delete(signed.account.key) }
                throw error
            }
            index = next
            await install(client(signed.account, credentials: signed.credentials))
        } catch { self.error = userMessage(error) }
    }

    /// Переключает рабочее пространство на сохранённый аккаунт.
    /// - Parameter account: Аккаунт из локального списка.
    public func switchAccount(_ account: AccountRecord) async {
        guard !busy, index.accounts.contains(where: { $0.id == account.id }) else { return }
        error = nil
        if messaging?.account.id == account.id {
            addingAccount = false
            return
        }
        busy = true; defer { busy = false }
        do { try await activateStored(account, allowOffline: true) }
        catch { self.error = userMessage(error) }
    }

    /// Завершает сессию выбранного аккаунта и обновляет локальный список.
    /// - Parameter account: Аккаунт, из которого выполняется выход.
    public func logout(_ account: AccountRecord) async {
        guard !busy else { return }
        busy = true; error = nil; information = nil; defer { busy = false }
        do {
            let active = messaging?.account.id == account.id
            let target: AuthenticatedClient?
            var pushRemoved = true
            if active {
                epoch = UUID(); sessionEvents?.cancel(); sessionEvents = nil
                await closeFeatures()
                target = messaging?.client
                notifications.suspendDelivery()
                await calls?.close(); calls = nil
                await conferences?.close(); conferences = nil
                pushRemoved = await notifications.detach()
                await messaging?.close(); messaging = nil
            } else if let data = try await dependencies.credentials.read(account.key),
                      let saved = try? WireJSON.decoder().decode(SessionCredentials.self, from: data).validated() {
                target = client(account, credentials: saved)
            } else { target = nil }
            if !active, let target { pushRemoved = await notifications.cleanup(repository: NotificationDeviceRepository(client: target)) }
            let revoked = try await target?.close(logout: true) ?? false
            try await dependencies.credentials.delete(account.key)
            let filesRemoved = await clearTemporaryFiles(for: account)
            var next = index; next.remove(account.id)
            try await dependencies.accounts.save(next); index = next
            if !filesRemoved { error = userMessage(ClientError.storage) }
            if !revoked { information = "Аккаунт удалён с устройства. Завершение сессии на сервере не подтверждено." }
            if !pushRemoved {
                information = "Аккаунт удалён с устройства. Удаление push-привязки на сервере не подтверждено; новые регистрации заблокированы до повторного входа и очистки."
            }
        } catch { self.error = userMessage(error) }
    }

    /// Удаляет активный аккаунт после подтверждения паролем и очищает связанные локальные данные.
    /// - Parameters:
    ///   - account: Текущий аккаунт для удаления.
    ///   - password: Пароль для подтверждения операции.
    public func deleteAccount(_ account: AccountRecord, password: String) async -> Bool {
        guard !busy, messaging?.account.id == account.id, let client = messaging?.client else { return false }
        guard calls?.isActive != true, calls?.busy != true, calls?.pendingPeer == nil,
              conferences?.call == nil, conferences?.busy != true else {
            error = "Сначала завершите звонок и выйдите из встречи."; return false
        }
        busy = true; deletingAccount = true; error = nil; information = nil
        defer { busy = false; deletingAccount = false }
        guard let pushPause = await notifications.prepareAccountDeletion(origin: account.server, userID: account.user.id) else {
            error = "Удаление не подтверждено. Проверьте подключение и состояние аккаунта перед повтором."
            return false
        }
        do { try await client.deleteAccount(password: password) }
        catch {
            if messaging?.account.id == account.id { await notifications.restoreAccountDeletionPause(pushPause) }
            switch error {
            case AccountDeletionError.passwordRejected, ClientError.invalidInput:
                self.error = "Неверный пароль аккаунта. Проверьте пароль и повторите."
            case AccountDeletionError.notAuthorized:
                self.error = "Удаление отклонено. Проверьте пароль или войдите в аккаунт снова."
            case AccountDeletionError.conflict:
                self.error = "Сначала завершите звонки, закройте свои встречи и передайте владение групповыми чатами."
            case AccountDeletionError.unavailable:
                self.error = "Этот сервер не поддерживает удаление аккаунта в приложении."
            default:
                self.error = "Удаление не подтверждено. Проверьте подключение и состояние аккаунта перед повтором."
            }
            return false
        }
        // DELETE committed. Subsequent local storage errors cannot turn that into a failed DELETE.
        epoch = UUID(); sessionEvents?.cancel(); sessionEvents = nil
        notifications.suspendDelivery()
        await closeFeatures()
        await calls?.close(); calls = nil
        await conferences?.close(); conferences = nil
        let pushClean = await notifications.accountDeletionConfirmed(origin: account.server, userID: account.user.id)
        await messaging?.close(); messaging = nil
        _ = try? await client.close()
        var localClean = pushClean
        do { try await dependencies.credentials.delete(account.key) } catch { localClean = false }
        if !(await clearTemporaryFiles(for: account)) { localClean = false }
        do { try await DeviceHiddenChatMessagesStore.shared.erase(scope: account.id) } catch { localClean = false }
        index.remove(account.id)
        do { try await dependencies.accounts.save(index) } catch { localClean = false }
        information = localClean ? "Аккаунт удалён на сервере." : "Сервер подтвердил удаление аккаунта. Не удалось полностью очистить локальные данные."
        return true
    }

    /// Восстанавливает сессию сохранённого аккаунта и открывает его рабочее пространство.
    /// - Parameters:
    ///   - account: Запись аккаунта для восстановления.
    ///   - allowOffline: Допускается ли открытие сессии по сохранённым данным при отсутствии сети.
    private func activateStored(_ account: AccountRecord, allowOffline: Bool) async throws {
        // A persisted DELETE confirmation takes precedence over leftover credentials/index
        // entries after a failed local write. Never restore that workspace in offline mode.
        if try await notifications.isAccountDeletionConfirmed(origin: account.server, userID: account.user.id) {
            var cleaned = true
            do { try await dependencies.credentials.delete(account.key) } catch { cleaned = false }
            if !(await clearTemporaryFiles(for: account)) { cleaned = false }
            do { try await DeviceHiddenChatMessagesStore.shared.erase(scope: account.id) } catch { cleaned = false }
            index.remove(account.id)
            do { try await dependencies.accounts.save(index) } catch { cleaned = false }
            information = cleaned ? "Аккаунт удалён на сервере." : "Сервер подтвердил удаление аккаунта. Не удалось полностью очистить локальные данные."
            throw cleaned ? ClientError.sessionExpired : ClientError.storage
        }
        guard let data = try await dependencies.credentials.read(account.key) else { throw ClientError.missingSession }
        let saved = try WireJSON.decoder().decode(SessionCredentials.self, from: data).validated()
        let candidate = client(account, credentials: saved)
        do {
            var updated = account
            do { updated.user = try await candidate.currentUser() }
            catch APIError.offline where allowOffline { }
            catch APIError.timeout where allowOffline { }
            var next = index; try next.upsert(updated)
            try await dependencies.accounts.save(next); index = next
            await install(candidate)
        } catch {
            _ = try? await candidate.close()
            if error is ClientError, [ClientError.sessionExpired, .accountMismatch].contains(error as? ClientError ?? .storage) {
                try await dependencies.credentials.delete(account.key)
                _ = await clearTemporaryFiles(for: account)
                var next = index; next.remove(account.id)
                try await dependencies.accounts.save(next); index = next
            }
            throw error
        }
    }

    /// Удаляет временные вложения и записи выбранного аккаунта и возвращает итог очистки.
    /// - Parameter account: Аккаунт, чьи временные файлы удаляются.
    private func clearTemporaryFiles(for account: AccountRecord) async -> Bool {
        var cleared = true
        do { try await AccountFileStore(account: account).clear() }
        catch { cleared = false }
        do { try URLSessionRecordingDownloader.clearCache(for: account) }
        catch { cleared = false }
        return cleared
    }

    /// Создаёт API-клиент, привязанный к серверу и учётным данным одного аккаунта.
    /// - Parameters:
    ///   - account: Аккаунт, которому принадлежат запросы.
    ///   - credentials: Учётные данные для авторизации запросов.
    private func client(_ account: AccountRecord, credentials: SessionCredentials) -> AuthenticatedClient {
        AuthenticatedClient(account: account, credentials: credentials, secureStore: dependencies.credentials,
                            transport: dependencies.transport())
    }

    /// Закрывает прежнее рабочее пространство и дожидается записи обновлённой сессии.
    private func retireWorkspace() async {
        epoch = UUID()
        sessionEvents?.cancel(); sessionEvents = nil
        await closeFeatures()
        if let previous = messaging {
            notifications.suspendDelivery()
            await calls?.close(); calls = nil
            await conferences?.close(); conferences = nil
            _ = await notifications.detach()
            await previous.close()
            _ = try? await previous.client.close()
        }
    }

    /// Подключает модели рабочего пространства к авторизованному клиенту.
    /// - Parameter client: Клиент открываемого аккаунта.
    private func install(_ client: AuthenticatedClient) async {
        await retireWorkspace()
        let current = epoch
        let workspace = MessagingModel(client: client, downloads: dependencies.transport(), sockets: dependencies.sockets)
        messaging = workspace; addingAccount = false
        calendar = CalendarModel(repository: CalendarRepository(client: client), preferences: dependencies.calendarPreferences(client.account.key))
        folders = FoldersModel(repository: FoldersRepository(client: client))
        recordings = RecordingsModel(client: client, downloads: dependencies.recordingDownloads(client.account))
        let initialProfile = index.accounts.first(where: { $0.id == client.account.id })?.user
        settings = SettingsModel(repository: SettingsRepository(client: client), initialProfile: initialProfile) { [weak self] user in
            guard let self, self.epoch == current, !self.busy, user.id == client.account.user.id,
                  let position = self.index.accounts.firstIndex(where: { $0.id == client.account.id }) else { throw ClientError.scopeMismatch }
            self.busy = true; defer { self.busy = false }
            var next = self.index; next.accounts[position].user = user
            try await self.dependencies.accounts.save(next)
            self.index = next
        }
        conferences = ConferenceWorkspace(repository: ConferenceRepository(client: client),
            sockets: dependencies.conferenceSockets, makeMedia: dependencies.media, makeBroadcast: dependencies.broadcast,
            canUseMedia: { [weak self] in self?.deletingAccount != true && self?.calls?.isActive != true && self?.calls?.busy != true })
        let calls = DirectCallCoordinator(repository: DirectCallsRepository(client: client),
            conferenceRepository: ConferenceRepository(client: client), system: systemCalling,
            sockets: dependencies.conferenceSockets, makeMedia: dependencies.media, makeBroadcast: dependencies.broadcast,
            canUseMedia: { [weak self] in self?.deletingAccount != true && self?.conferences?.call == nil && self?.conferences?.busy != true })
        self.calls = calls
        workspace.onCallUpdate = { [weak calls] call in Task { await calls?.receive(call) } }
        workspace.onRealtimeConnected = { [weak calls] in Task { await calls?.reconcile() } }
        _ = await notifications.attach(repository: NotificationDeviceRepository(client: client))
        sessionEvents = Task { [weak self] in
            for await _ in client.events {
                guard let self else { return }
                // Identity mutations may themselves trigger the expiry event; let them finish first.
                while self.busy && self.epoch == current && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard !Task.isCancelled, self.epoch == current else { return }
                self.busy = true
                await self.closeFeatures()
                self.notifications.suspendDelivery()
                await self.calls?.close(); self.calls = nil
                await self.conferences?.close(); self.conferences = nil
                _ = await self.notifications.detach()
                await workspace.close(); _ = try? await client.close()
                self.messaging = nil; self.addingAccount = false
                do {
                    try await self.dependencies.credentials.delete(client.account.key)
                    _ = await self.clearTemporaryFiles(for: client.account)
                    var next = self.index; next.remove(client.account.id)
                    try await self.dependencies.accounts.save(next); self.index = next
                    self.error = "Сессия завершена. Войдите снова."
                } catch { self.error = userMessage(error) }
                self.busy = false
            }
        }
        workspace.start()
    }
    /// Закрывает модели текущего аккаунта и освобождает их ресурсы.
    private func closeFeatures() async {
        calendar?.close(); calendar = nil
        folders?.close(); folders = nil
        settings?.close(); settings = nil
        let previous = recordings; recordings = nil
        await previous?.close()
    }
}

/// Server payloads and transport descriptions may contain private URLs. Only curated errors reach UI.
public func userMessage(_ error: any Error) -> String {
    switch error {
    case ClientError.accountLimit: "На этом сервере уже сохранено 5 аккаунтов."
    case ClientError.missingSession, ClientError.sessionExpired, ClientError.accountMismatch: "Сессия завершена. Войдите снова."
    case ClientError.invalidInput: "Проверьте введённые данные и ограничения полей."
    case ClientError.invalidFileName: "Недопустимое имя файла."
    case ClientError.unsupportedFile: "Этот тип файла не поддерживается сервером."
    case ClientError.fileTooLarge: "Размер файла должен быть от 1 байта до 10 МБ."
    case APIError.httpStatus(400), APIError.httpStatus(422): "Сервер отклонил данные. Проверьте поля."
    case APIError.httpStatus(401): "Не удалось войти. Проверьте почту и пароль."
    case APIError.httpStatus(403): "Недостаточно прав для этой операции."
    case APIError.httpStatus(404): "Объект недоступен или уже удалён."
    case APIError.httpStatus(409): "Данные уже существуют или были изменены. Обновите экран."
    case APIError.httpStatus(413): "Размер файла превышает лимит сервера."
    case APIError.httpStatus(429): "Слишком много запросов. Повторите немного позже."
    case APIError.offline, APIError.timeout: "Нет связи с сервером. Повторите попытку."
    case APIError.tls: "Не удалось проверить защищённое соединение."
    case is CancellationError: "Операция отменена."
    default: "Операция не выполнена. Повторите попытку."
    }
}
