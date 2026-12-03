import Foundation
import Testing
import CryptoKit
import MeetSpaceCore
import MeetSpaceAPI
import MeetSpaceStorage
import MeetSpaceRealtime
@testable import MeetSpaceFeatures

enum Fixture {
    static let userID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    static let conversationID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    static let messageID = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    static let origin = try! ServerOrigin("https://fixture.example")
    /// Сериализует тестовый JSON с упорядоченными ключами.
    /// - Parameter object: Поля тестового объекта.
    static func data(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
    /// Формирует JSON зарегистрированного пользователя для ответов API.
    /// - Parameter id: Идентификатор пользователя.
    static func user(_ id: UUID = userID) -> [String: Any] {
        ["id": id.uuidString, "email": "\(id.uuidString)@example.test", "displayName": "Fixture", "isAdmin": false,
         "createdAt": "2026-10-01T10:00:00Z", "updatedAt": "2026-10-01T10:00:00.123Z"]
    }
    /// Формирует запись аккаунта для тестового пользователя на выбранном сервере.
    /// - Parameters:
    ///   - id: Идентификатор пользователя.
    ///   - server: Сервер аккаунта.
    static func account(_ id: UUID = userID, server: ServerOrigin = origin) throws -> AccountRecord {
        AccountRecord(server: server, user: try WireJSON.decoder().decode(AccountUser.self, from: data(user(id))))
    }
    /// Готовит успешный ответ входа с сессионными данными для тестового клиента.
    /// - Parameter id: Идентификатор вошедшего пользователя.
    static func login(_ id: UUID = userID) throws -> NetworkResponse {
        NetworkResponse(status: 200, headers: ["Content-Type": "application/json",
            "Set-Cookie": "meetrix_session=fixture-cookie; Path=/api/v1/auth; HttpOnly; Secure, meetrix_account_\(id.uuidString.lowercased())=fixture-cookie; Path=/api/v1/auth; HttpOnly; Secure"],
            data: try data(["accessToken": "fixture-renewed-token", "tokenType": "Bearer", "expiresIn": 3600, "user": user(id)]))
    }
    /// Создаёт тестовые сессионные данные с выбранным сроком действия.
    /// - Parameter expired: Считать сессию уже истёкшей.
    static func credentials(expired: Bool = false) -> SessionCredentials {
        SessionCredentials(accessToken: "fixture-token", sessionCookie: "fixture-cookie", expiresAt: Date().addingTimeInterval(expired ? -60 : 3600))
    }
    /// Формирует сообщение для проверки истории, редактирования и повторной отправки.
    /// - Parameters:
    ///   - id: Идентификатор сообщения.
    ///   - requestID: Клиентский идентификатор отправки.
    ///   - version: Версия сообщения.
    ///   - sequence: Порядковый номер в истории в формате API.
    ///   - conversation: Идентификатор чата.
    ///   - deleted: Признак удалённого сообщения.
    ///   - text: Текст сообщения.
    static func message(id: UUID = messageID, requestID: UUID = UUID(), version: Int = 1, sequence: String = "9007199254740993",
                        conversation: UUID = conversationID, deleted: Bool = false, text: String = "Fixture") throws -> ChatMessage {
        var object: [String: Any] = ["id": id.uuidString, "sequence": sequence, "conversationId": conversation.uuidString,
            "senderId": userID.uuidString, "senderName": "Fixture", "clientRequestId": requestID.uuidString, "text": text,
            "version": version, "createdAt": "2026-10-01T10:00:00Z", "updatedAt": "2026-10-01T10:00:00Z", "attachments": NSNull()]
        if deleted { object["deletedAt"] = "2026-10-01T10:01:00Z" }
        return try WireJSON.decoder().decode(ChatMessage.self, from: data(object))
    }
    /// Кодирует тестовую личную беседу в JSON.
    static func conversation() throws -> Data {
        try data(["id": conversationID.uuidString, "type": "direct", "peer": ["id": UUID().uuidString, "displayName": "Peer"],
                  "description": "", "updatedAt": "2026-10-01T10:00:00Z", "preview": "", "unreadCount": 0, "notificationsEnabled": true])
    }
    /// Возвращает HTTP 200 с JSON-телом для тестового запроса.
    /// - Parameter object: Поля тела ответа.
    static func response(_ object: [String: Any]) throws -> NetworkResponse {
        NetworkResponse(status: 200, headers: ["content-type": "application/json"], data: try data(object))
    }
}
actor RoutedTransport: RequestTransport {
    typealias Handler = @Sendable (URLRequest, URL?) async throws -> NetworkResponse
    private let handler: Handler
    private(set) var requests: [URLRequest] = []
    /// Подключает обработчик ответов к тестовому HTTP-транспорту.
    /// - Parameter handler: Функция, формирующая ответ на запрос.
    init(_ handler: @escaping Handler) { self.handler = handler }
    /// Запоминает исходящий запрос и передаёт его обработчику тестового транспорта.
    /// - Parameters:
    ///   - request: Отправляемый запрос.
    ///   - limit: Лимит ответа из контракта транспорта.
    ///   - uploadFile: Файл для загрузки из контракта транспорта.
    ///   - progress: Обработчик прогресса передачи.
    func send(_ request: URLRequest, limit: Int, uploadFile: URL?, progress: TransferProgress?) async throws -> NetworkResponse {
        requests.append(request)
        return try await handler(request, uploadFile)
    }
}
private struct QuietSockets: RealtimeSocketFactory {
    /// Имитирует незавершённое подключение сокета до отмены задачи.
    /// - Parameter url: Адрес сервера событий.
    func connect(_ url: URL) async throws -> any RealtimeSocket {
        try await Task.sleep(for: .seconds(3600)); throw CancellationError()
    }
}

@Test func concurrentUnauthorizedRequestsRefreshOnceAndRetryOnce() async throws {
    let transport = RoutedTransport { request, _ in
        if request.url?.path.hasSuffix("/refresh") == true {
            try await Task.sleep(for: .milliseconds(30)); return try Fixture.login()
        }
        if request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token" { return NetworkResponse(status: 401) }
        return try Fixture.response(["status": "ok", "user": Fixture.user()])
    }
    let secrets = TestSecrets(), account = try Fixture.account()
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(), secureStore: secrets, transport: transport)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<12 { group.addTask { _ = try await client.currentUser() } }
        try await group.waitForAll()
    }
    let requests = await transport.requests
    #expect(requests.filter { $0.url?.path.hasSuffix("/refresh") == true }.count == 1)
    #expect(requests.filter { $0.url?.path.hasSuffix("/me") == true }.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
    let refresh = try #require(requests.first { $0.url?.path.hasSuffix("/refresh") == true })
    let object = try JSONSerialization.jsonObject(with: #require(refresh.httpBody)) as? [String: String]
    #expect(object?["userId"] == account.user.id.uuidString.lowercased())
    #expect(await secrets.read(account.key) != nil)
}

private actor RefreshGate {
    private var released = false
    private var blocked: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !released { await withCheckedContinuation { blocked.append($0) } }
    }

    func release() {
        released = true
        for waiter in blocked { waiter.resume() }
        blocked.removeAll()
    }
}

@Test func concurrentRefreshRejectionExpiresEveryWaiter() async throws {
    for status in [401, 403] {
        let gate = RefreshGate()
        let transport = RoutedTransport { request, _ in
            if request.url?.path.hasSuffix("/refresh") == true {
                await gate.wait()
                return NetworkResponse(status: status)
            }
            return NetworkResponse(status: 401)
        }
        let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(),
                                         secureStore: TestSecrets(), transport: transport)
        let requests = (0..<12).map { _ in Task {
            do { _ = try await client.currentUser(); return false }
            catch ClientError.sessionExpired { return true }
            catch { return false }
        } }
        for _ in 0..<250 {
            if await transport.requests.count == 13 { break }
            try await Task.sleep(for: .milliseconds(4))
        }
        await gate.release()
        var expiredCount = 0
        for request in requests where await request.value { expiredCount += 1 }
        #expect(expiredCount == 12)
        #expect(await transport.requests.filter { $0.url?.path.hasSuffix("/refresh") == true }.count == 1)
        await #expect(throws: ClientError.sessionExpired) { try await client.currentUser() }
        #expect(await transport.requests.count == 13)
        _ = try await client.close()
        var expirations = 0
        for await _ in client.events { expirations += 1 }
        #expect(expirations == 1)
    }
}

@Test func repeated401ExpiresWithoutInfiniteRefresh() async throws {
    let transport = RoutedTransport { request, _ in
        request.url?.path.hasSuffix("/refresh") == true ? try Fixture.login() : NetworkResponse(status: 401)
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    await #expect(throws: ClientError.sessionExpired) { try await client.currentUser() }
    #expect(await transport.requests.count == 3)
    await #expect(throws: ClientError.sessionExpired) { try await client.currentUser() }
    #expect(await transport.requests.count == 3)
}

@Test func forbiddenAndOfflineDoNotDestroySessions() async throws {
    let secrets = TestSecrets(), account = try Fixture.account()
    try await secrets.write(WireJSON.encoder().encode(Fixture.credentials()), for: account.key)
    for status in [403, 429, 500] {
        let transport = RoutedTransport { _, _ in NetworkResponse(status: status) }
        let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(), secureStore: secrets, transport: transport)
        await #expect(throws: APIError.httpStatus(status)) { try await client.currentUser() }
        #expect(await transport.requests.count == 1)
        #expect(await secrets.read(account.key) != nil)
    }
    let offline = RoutedTransport { _, _ in throw APIError.offline }
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(expired: true), secureStore: secrets, transport: offline)
    await #expect(throws: APIError.offline) { try await client.currentUser() }
    #expect(await secrets.read(account.key) != nil)
}

private actor DelayedSecrets: SecureStore {
    var data: Data?
    var writing = false
    var writes = 0
    var callerCancelled = false
    var closeReturned = false
    private var released = false
    func recordCancellation() { callerCancelled = true }
    func recordClose() { closeReturned = true }
    private var gate: CheckedContinuation<Void, Never>?
    /// Возвращает текущее содержимое тестовой записи учётных данных.
    /// - Parameter key: Ключ запрошенных данных.
    func read(_ key: CredentialKey) -> Data? { data }
    /// Ожидает разрешения теста и сохраняет новые учётные данные.
    /// - Parameters:
    ///   - value: Записываемые байты.
    ///   - key: Ключ записи.
    func write(_ value: Data, for key: CredentialKey) async {
        writing = true
        writes += 1
        if !released { await withCheckedContinuation { gate = $0 } }
        data = value
    }
    /// Разрешает отложенной записи учётных данных завершиться.
    func release() { released = true; gate?.resume(); gate = nil }
    /// Очищает тестовую запись с учётными данными.
    /// - Parameter key: Ключ удаляемых данных.
    func delete(_ key: CredentialKey) { data = nil }
}

@Test(arguments: [false, true]) func cancelledRefreshWaiterReleasesBeforeWriteCompletes(otherCaller: Bool) async throws {
    let secrets = DelayedSecrets(), account = try Fixture.account()
    let transport = RoutedTransport { request, _ in
        if request.url?.path.hasSuffix("/refresh") == true { return try Fixture.login() }
        return try Fixture.response(["user": Fixture.user()])
    }
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(expired: true),
                                     secureStore: secrets, transport: transport)
    let cancelled = Task {
        do { _ = try await client.currentUser() }
        catch is CancellationError { await secrets.recordCancellation() }
    }
    for _ in 0..<250 {
        if await secrets.writing { break }
        try await Task.sleep(for: .milliseconds(4))
    }
    #expect(await secrets.writing)
    let remaining = otherCaller ? Task { try await client.currentUser() } : nil
    cancelled.cancel()
    for _ in 0..<250 {
        if await secrets.callerCancelled { break }
        try await Task.sleep(for: .milliseconds(4))
    }
    let releasedBeforeWrite = await secrets.callerCancelled
    await secrets.release()
    try await cancelled.value
    #expect(releasedBeforeWrite)
    let user = try await (remaining ?? Task { try await client.currentUser() }).value
    #expect(user.id == account.user.id)
    #expect(await secrets.writes == 1)
    #expect(await transport.requests.count == 2)
    _ = try await client.close()
}

@Test func switchDrainsRefreshAfterInitiatorCancellation() async throws {
    let secrets = DelayedSecrets(), account = try Fixture.account()
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(expired: true),
        secureStore: secrets, transport: RoutedTransport { _, _ in try Fixture.login() })
    let initiating = Task { try await client.refresh() }
    for _ in 0..<250 {
        if await secrets.writing { break }
        try await Task.sleep(for: .milliseconds(4))
    }
    #expect(await secrets.writing)
    initiating.cancel()
    let waiting = Task {
        do { try await client.refresh() }
        catch is CancellationError { await secrets.recordCancellation() }
    }
    let closing = Task {
        _ = try await client.close(logout: false)
        await secrets.recordClose()
    }
    for _ in 0..<250 {
        if await secrets.callerCancelled { break }
        try await Task.sleep(for: .milliseconds(4))
    }
    let waiterReleased = await secrets.callerCancelled
    // A second close waits for the same write without changing the first caller's logout decision.
    let repeated = Task {
        let revoked = try await client.close(logout: true)
        #expect(!revoked)
        await secrets.recordClose()
    }
    for _ in 0..<25 {
        if await secrets.closeReturned { break }
        try await Task.sleep(for: .milliseconds(4))
    }
    let closeReturned = await secrets.closeReturned
    await secrets.release()
    await #expect(throws: CancellationError.self) { try await initiating.value }
    try await waiting.value
    try await closing.value
    try await repeated.value
    #expect(waiterReleased && !closeReturned)
    #expect(await secrets.read(account.key) != nil)
    #expect(await secrets.writes == 1)
}

@Test func logoutDrainsRefreshWriteBeforeKeychainDeletion() async throws {
    let secrets = DelayedSecrets()
    let transport = RoutedTransport { request, _ in
        request.url?.path.hasSuffix("/refresh") == true ? try Fixture.login() : NetworkResponse(status: 200)
    }
    let account = try Fixture.account()
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(expired: true), secureStore: secrets, transport: transport)
    let refreshing = Task { try await client.refresh() }
    for _ in 0..<100 {
        if await secrets.writing { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await secrets.writing)
    let closing = Task { try await client.close(logout: true) }
    try await Task.sleep(for: .milliseconds(20)); await secrets.release()
    _ = try? await refreshing.value; _ = try await closing.value
    #expect(await secrets.read(account.key) == nil)
}

@Test func refreshRejectsChangedAccountAndMalformedCookie() async throws {
    let transport = RoutedTransport { _, _ in try Fixture.login(UUID()) }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(expired: true), secureStore: TestSecrets(), transport: transport)
    await #expect(throws: ClientError.accountMismatch) { try await client.refresh() }
    #expect(throws: (any Error).self) {
        try SessionCookie.extract(headers: ["set-cookie": "meetrix_session=abc; Path=/; Secure"], origin: Fixture.origin, userID: Fixture.userID, fallback: nil)
    }
    #expect(throws: ClientError.missingSession) {
        try SessionCredentials(accessToken: "bad\r\nheader", sessionCookie: nil, expiresAt: Date()).validated()
    }
}

@Test func fiveAccountsPerOriginAndMetadataContainNoSessionSecrets() throws {
    var index = AccountIndex()
    for _ in 0..<5 { try index.upsert(Fixture.account(UUID())) }
    #expect(throws: ClientError.accountLimit) { try index.upsert(Fixture.account(UUID())) }
    try index.upsert(Fixture.account(UUID(), server: ServerOrigin("https://other.example")))
    #expect(try index.validated().accounts.count == 6)
    let encoded = String(decoding: try WireJSON.encoder().encode(index), as: UTF8.self)
    #expect(!encoded.contains("accessToken") && !encoded.contains("sessionCookie"))
    var duplicate = index; duplicate.accounts.append(index.accounts[0])
    #expect(throws: ClientError.storage) { try duplicate.validated() }
}

@Test func versionsAndIntegerSequencesPreventDuplicateOrResurrectedMessages() throws {
    let message = try Fixture.message()
    #expect(message.sequence == 9_007_199_254_740_993)
    let deleted = try Fixture.message(version: 3, deleted: true)
    let edited = try Fixture.message(version: 2)
    var timeline = MessageTimeline()
    timeline.merge([message, message, deleted, edited], conversation: Fixture.conversationID)
    timeline.merge([try Fixture.message(id: UUID(), conversation: UUID())], conversation: Fixture.conversationID)
    #expect(timeline.messages.count == 1 && timeline.messages[0].isDeleted)
    #expect(timeline.messages[0].attachments.isEmpty)
    #expect(throws: (any Error).self) { try Fixture.message(sequence: "9223372036854775808") }
}

@Test func messageTimelineReusesOrderedHistoryBetweenPagesAndLiveUpdates() throws {
    let chat = Fixture.conversationID
    let head = try Fixture.message(id: UUID(), sequence: "100")
    let next = try Fixture.message(id: UUID(), sequence: "101")
    let first = try Fixture.message(id: UUID(), sequence: "1")
    let tied = try Fixture.message(id: UUID(), sequence: "1")
    let other = try Fixture.message(id: UUID(), sequence: "2", conversation: UUID())
    var timeline = MessageTimeline()
    timeline.merge([head], conversation: chat)
    timeline.merge([next], conversation: chat)
    let visible = timeline.messages
    // SwiftUI запрашивает закреплённые сообщения, первую и последнюю строки и весь массив.
    let sameStorage = visible.withUnsafeBufferPointer { previous in
        timeline.messages.withUnsafeBufferPointer { $0.baseAddress == previous.baseAddress }
    }
    #expect(sameStorage)
    timeline.merge([head, tied, first, other, first], conversation: chat)
    let early = [first.id, tied.id].sorted { $0.uuidString < $1.uuidString }
    #expect(timeline.messages.map(\.id) == early + [head.id, next.id])
    #expect(visible == [head, next])

    let moved = try Fixture.message(id: next.id, version: 2, sequence: "40")
    let removed = try Fixture.message(id: head.id, version: 3, sequence: "100", deleted: true)
    timeline.merge([moved, removed, next, head], conversation: chat)
    #expect(timeline.messages.map(\.id) == early + [next.id, head.id])
    #expect(timeline.messages.last == removed)
    timeline.remove(Set(early))
    timeline.merge([head, next], conversation: chat)
    #expect(timeline.messages == [moved, removed])
}

@Test func serverCharacterAndFileLimitsAreEnforced() throws {
    try AccountValidation.registration(email: "A@Example.test", password: "a\u{301}a\u{301}a\u{301}a\u{301}", name: "")
    #expect(throws: ClientError.invalidInput) { try MessageDraft(text: String(repeating: "a", count: 4001)) }
    #expect(throws: ClientError.invalidInput) { try MessageDraft(text: "", attachmentIds: Array(repeating: UUID(), count: 6)) }
    #expect(throws: ClientError.invalidInput) { try MessageDraft(text: " \n") }
    #expect(try FilePolicy.mimeType(for: "Отчёт.PDF") == "application/pdf")
    for name in ["../report.pdf", "dir/report.txt", "a\\b.txt", "a..txt", "a\u{202e}.txt"] {
        #expect(throws: ClientError.invalidFileName) { try FilePolicy.validateName(name) }
    }
    #expect(throws: ClientError.unsupportedFile) { try FilePolicy.mimeType(for: "run.exe") }
}

@Test func accountTemporaryFilesAreIsolatedAndBounded() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let a = AccountFileStore(account: try Fixture.account(), baseDirectory: base)
    let b = AccountFileStore(account: try Fixture.account(UUID()), baseDirectory: base)
    let first = try await a.storeDownload(Data("a".utf8), filename: "file.txt")
    let second = try await b.storeDownload(Data("b".utf8), filename: "file.txt")
    #expect(first != second)
    await a.remove(second)
    #expect(FileManager.default.fileExists(atPath: second.path))
    try await a.clear()
    #expect(!FileManager.default.fileExists(atPath: first.path) && FileManager.default.fileExists(atPath: second.path))
    await #expect(throws: ClientError.fileTooLarge) { try await a.storeDownload(Data(), filename: "empty.txt") }
}

@Test func websocketUsesPublishedNamesAndIgnoresUnknownPayloads() throws {
    let message = try Fixture.message()
    let payload = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(message))
    let event = try Fixture.data(["version": 1, "id": UUID().uuidString, "type": "message.created",
                                 "data": ["conversationId": Fixture.conversationID.uuidString, "message": payload]])
    #expect(try UserEvent.decode(event)?.message?.id == message.id)
    #expect(try UserEvent.decode(event)?.notificationsEnabled == nil)
    for enabled in [false, true] {
        let delivery = try Fixture.data(["version": 1, "id": UUID().uuidString, "type": "message.created",
            "data": ["conversationId": Fixture.conversationID.uuidString, "message": payload,
                     "notificationsEnabled": enabled]])
        #expect(try UserEvent.decode(delivery)?.notificationsEnabled == enabled)
    }
    let unknown = try Fixture.data(["version": 1, "type": "user.presence", "data": ["arbitrary": 7]])
    #expect(try UserEvent.decode(unknown) == nil)
    let mismatched = try Fixture.data(["version": 1, "id": UUID().uuidString, "type": "message.updated",
                                      "data": ["conversationId": UUID().uuidString, "message": payload]])
    #expect(throws: (any Error).self) { try UserEvent.decode(mismatched) }
    var dedup = EventDeduplicator(capacity: 2); let id = UUID()
    let first = dedup.accept(id), duplicate = dedup.accept(id)
    #expect(first && !duplicate)
    _ = dedup.accept(UUID()); _ = dedup.accept(UUID())
    let evicted = dedup.accept(id); #expect(evicted)
    #expect(ReconnectPolicy.delay(attempt: 100, jitter: 1) == 30)
}

@Test func authenticatedFileURLCannotEscapeAccountOriginOrConversation() async throws {
    let account = try Fixture.account(), attachmentID = UUID()
    let attachment = try WireJSON.decoder().decode(Attachment.self, from: Fixture.data([
        "id": attachmentID.uuidString, "conversationId": Fixture.conversationID.uuidString, "ownerId": account.user.id.uuidString,
        "filename": "file.txt", "mimeType": "text/plain", "size": 4, "status": "ready", "expiresAt": "2099-01-01T00:00:00Z"]))
    let transport = RoutedTransport { _, _ in
        try Fixture.response(["url": "https://unrelated.example/private", "expiresAt": "2099-01-01T00:00:00Z", "authenticated": true])
    }
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    await #expect(throws: ClientError.scopeMismatch) { try await MessagingRepository(client: client).download(Fixture.conversationID, attachment: attachment) }
    #expect(await transport.requests.count == 1)
}

@Test func signedDownloadNeverReceivesBearerAndRejectsCorruptBytes() async throws {
    let account = try Fixture.account(), bytes = Data("safe".utf8)
    let checksum = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    let attachment = try WireJSON.decoder().decode(Attachment.self, from: Fixture.data([
        "id": UUID().uuidString, "conversationId": Fixture.conversationID.uuidString, "ownerId": account.user.id.uuidString,
        "filename": "file.txt", "mimeType": "text/plain", "size": 4, "checksum": checksum, "status": "ready", "expiresAt": "2099-01-01T00:00:00Z"]))
    let transport = RoutedTransport { _, _ in
        try Fixture.response(["url": "https://objects.example/file", "expiresAt": "2099-01-01T00:00:00Z"])
    }
    let objects = RoutedTransport { request, _ in
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil && request.value(forHTTPHeaderField: "Cookie") == nil)
        return NetworkResponse(status: 200, data: Data("evil".utf8))
    }
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    await #expect(throws: APIError.invalidResponse) {
        try await MessagingRepository(client: client, downloads: objects).download(Fixture.conversationID, attachment: attachment)
    }
    #expect(await objects.requests.count == 1)
}
