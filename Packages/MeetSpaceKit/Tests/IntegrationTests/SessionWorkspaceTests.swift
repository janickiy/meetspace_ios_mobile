import Foundation
import Testing
import MeetSpaceCore
import MeetSpaceAPI
import MeetSpaceStorage
import MeetSpaceRealtime
@testable import MeetSpaceFeatures

private struct WorkspaceProbe: ServerProbing {
    /// Имитирует недоступность сервера при запросе версии.
    /// - Parameter origin: Сервер, указанный проверяемой моделью.
    func check(_ origin: ServerOrigin) async throws -> ServerVersion { throw APIError.offline }
}
private actor WorkspacePreferences: ConfigurationStore {
    /// Возвращает начальную конфигурацию приложения для тестового сценария.
    func load() -> AppConfiguration { AppConfiguration() }
    /// Принимает изменение конфигурации без записи на диск.
    /// - Parameter value: Конфигурация, переданная приложением.
    func save(_ value: AppConfiguration) {}
}
private struct WorkspaceSockets: RealtimeSocketFactory {
    /// Возвращает ошибку отсутствия сети при попытке открыть канал событий.
    /// - Parameter url: Адрес запрошенного соединения.
    func connect(_ url: URL) async throws -> any RealtimeSocket { throw APIError.offline }
}
private func conversationResponse(_ id: UUID) throws -> NetworkResponse {
    var object = try JSONSerialization.jsonObject(with: Fixture.conversation()) as! [String: Any]
    object["id"] = id.uuidString
    return try Fixture.response(["status": "ok", "item": object])
}
private func pageResponse(_ messages: [ChatMessage] = []) throws -> NetworkResponse {
    let items = try messages.map { try JSONSerialization.jsonObject(with: WireJSON.encoder().encode($0)) }
    return try Fixture.response(["status": "ok", "items": items, "unreadCount": 0])
}
private actor Gate {
    var started = false
    private(set) var cancelledAtReturn: Bool?
    private var continuation: CheckedContinuation<Void, Never>?
    /// Приостанавливает операцию до явного разрешения теста.
    func wait() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
        cancelledAtReturn = Task.isCancelled
    }
    /// Возобновляет операцию, приостановленную тестом.
    func release() { continuation?.resume(); continuation = nil }
}
private func waitFor(_ condition: @escaping @Sendable () async -> Bool) async throws {
    for _ in 0..<200 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw APIError.timeout
}

@Test @MainActor func restoredAccountsSwitchWithoutSharingStateAndLogoutOnlyRemovesSelected() async throws {
    let a = try Fixture.account(), b = try Fixture.account(UUID(), server: ServerOrigin("https://second.example"))
    let credentialsA = Fixture.credentials()
    let credentialsB = SessionCredentials(accessToken: "second-token", sessionCookie: "second-cookie", expiresAt: Date().addingTimeInterval(3600))
    let secrets = TestSecrets(), index = MemoryAccountIndexStore()
    try await secrets.write(WireJSON.encoder().encode(credentialsA), for: a.key)
    try await secrets.write(WireJSON.encoder().encode(credentialsB), for: b.key)
    try await index.save(AccountIndex(accounts: [a, b], activeID: a.id))
    let transport = RoutedTransport { request, _ in
        if request.url?.path.hasSuffix("/me") == true {
            let id = request.url?.host == "second.example" ? b.user.id : a.user.id
            return try Fixture.response(["status": "ok", "user": Fixture.user(id)])
        }
        if request.url?.path.hasSuffix("/logout") == true { return NetworkResponse(status: 200) }
        throw APIError.offline
    }
    let identity = IdentityModel(dependencies: AppDependencies(serverProbe: WorkspaceProbe(), configuration: WorkspacePreferences(),
        credentials: secrets, accounts: index, transport: { transport }, sockets: WorkspaceSockets()))
    await identity.restore()
    let previous = try #require(identity.messaging)
    #expect(previous.account.id == a.id)
    await identity.switchAccount(b)
    #expect(identity.messaging?.account.id == b.id && !previous.active)
    await #expect(throws: CancellationError.self) { try await previous.client.currentUser() }
    let beforeA = await secrets.read(a.key), beforeB = await secrets.read(b.key)
    #expect(beforeA != nil && beforeB != nil)
    await identity.logout(b)
    #expect(identity.messaging == nil && identity.index.accounts.map(\.id) == [a.id])
    let afterA = await secrets.read(a.key), afterB = await secrets.read(b.key)
    #expect(afterA != nil && afterB == nil)
    await identity.switchAccount(a)
    #expect(identity.messaging?.account.id == a.id)
    let requests = await transport.requests.filter { $0.url?.path.hasSuffix("/me") == true }
    #expect(requests.filter { $0.url?.host == "second.example" }.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer second-token" })
    await identity.logout(a)
}

@Test @MainActor func logoutRemovesUnreadableInactiveSessionAndKeepsCurrentWorkspace() async throws {
    let active = try Fixture.account(UUID()), inactive = try Fixture.account(UUID())
    let index = MemoryAccountIndexStore(), secrets = TestSecrets()
    let activeCredentials = try WireJSON.encoder().encode(Fixture.credentials())
    await secrets.write(activeCredentials, for: active.key)
    await secrets.write(Data("invalid stored session".utf8), for: inactive.key)
    try await index.save(AccountIndex(accounts: [active, inactive], activeID: active.id))
    let transport = RoutedTransport { request, _ in
        if request.url?.path == "/api/v1/auth/me" {
            return try Fixture.response(["status": "ok", "user": Fixture.user(active.user.id)])
        }
        throw APIError.offline
    }
    let dependencies = AppDependencies(serverProbe: WorkspaceProbe(), configuration: WorkspacePreferences(),
        credentials: secrets, accounts: index, transport: { transport }, sockets: WorkspaceSockets())
    let identity = IdentityModel(dependencies: dependencies)
    await identity.restore()
    let workspace = try #require(identity.messaging)
    await identity.logout(inactive)

    let saved = await index.load()
    #expect(identity.error == nil && identity.information?.contains("не подтверждено") == true)
    #expect(identity.index == saved && saved.accounts.map(\.id) == [active.id] && saved.activeID == active.id)
    #expect(identity.messaging === workspace && workspace.active)
    #expect(await secrets.read(active.key) == activeCredentials)
    #expect(await secrets.read(inactive.key) == nil)
    #expect(await transport.requests.allSatisfy { $0.url?.path != "/api/v1/auth/logout" })
    await identity.logout(active)

    let relaunched = AppModel(dependencies: dependencies)
    await relaunched.restore()
    #expect(relaunched.identity.index.accounts.isEmpty)
    #expect(relaunched.identity.messaging == nil && relaunched.identity.error == nil)
}

@Test @MainActor func passwordLoginCanReplaceAnUnreadableSavedSessionAfterRetry() async throws {
    let account = try Fixture.account()
    let index = MemoryAccountIndexStore(), secrets = TestSecrets()
    let unreadable = Data("invalid stored session".utf8)
    await secrets.write(unreadable, for: account.key)
    try await index.save(AccountIndex(accounts: [account], activeID: account.id))
    let transport = RoutedTransport { request, _ in
        guard request.url?.path == "/api/v1/auth/login" else { throw APIError.offline }
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
        #expect(body["email"] == account.user.email.lowercased())
        return body["password"] == "corrected-fixture" ? try Fixture.login() : NetworkResponse(status: 401)
    }
    let identity = IdentityModel(dependencies: AppDependencies(serverProbe: WorkspaceProbe(), configuration: WorkspacePreferences(),
        credentials: secrets, accounts: index, transport: { transport }, sockets: WorkspaceSockets()))
    await identity.restore()
    #expect(identity.messaging == nil)
    await identity.login(server: account.server, email: account.user.email, password: "rejected-fixture")
    #expect(identity.error == userMessage(APIError.httpStatus(401)))
    #expect(await secrets.read(account.key) == unreadable)
    await identity.login(server: account.server, email: account.user.email, password: "corrected-fixture")
    #expect(identity.messaging?.account.id == account.id && identity.error == nil)
    let saved = try #require(await secrets.read(account.key))
    #expect(try WireJSON.decoder().decode(SessionCredentials.self, from: saved).validated().sessionCookie == "fixture-cookie")
    await identity.logout(account)
}

@Test @MainActor func lateHistoryCannotReplaceAnotherSelectedConversation() async throws {
    let a = Fixture.conversationID, b = UUID(), gate = Gate()
    let messageA = try Fixture.message(), messageB = try Fixture.message(id: UUID(), conversation: b)
    let transport = RoutedTransport { request, _ in
        let path = request.url!.path
        let id = path.contains(b.uuidString.lowercased()) ? b : a
        if path.hasSuffix("/messages") {
            if id == a { await gate.wait() }
            return try pageResponse([id == a ? messageA : messageB])
        }
        return try conversationResponse(id)
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets())
    let first = Task { await model.open(a) }
    try await waitFor { await gate.started }
    await model.open(b)
    await gate.release(); await first.value
    #expect(model.conversation?.id == b)
    #expect(model.timeline.messages.map(\.id) == [messageB.id])
    await model.close(); _ = try await client.close()
}

@Test @MainActor func lateHistoryAndSearchPagesPreserveNewChatAfterCancellation() async throws {
    let source = Fixture.conversationID, target = UUID(), history = Gate(), search = Gate()
    let old = try Fixture.message(), current = try Fixture.message(id: UUID(), conversation: target)
    let transport = RoutedTransport { request, _ in
        let url = try #require(request.url)
        let id = url.path.contains(target.uuidString.lowercased()) ? target : source
        guard url.path.contains("/messages") else { return try conversationResponse(id) }
        if id == target { return try pageResponse([current]) }
        if url.query?.contains("before=") == true {
            let gate = url.path.hasSuffix("/search") ? search : history
            await gate.wait()
            return try pageResponse([old])
        }
        return try Fixture.response(["items": [], "nextCursor": "older", "unreadCount": 0])
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets())
    await model.open(source)
    await model.searchMessages("old")
    let paging = Task { await model.loadOlder() }
    let searching = Task { await model.searchMessages("old", more: true) }
    try await waitFor { await history.started }
    try await waitFor { await search.started }
    paging.cancel()
    await model.open(target)
    await model.searchMessages("current")
    await history.release(); await search.release()
    await paging.value; await searching.value
    #expect(await history.cancelledAtReturn == true)
    #expect(model.timeline.messages == [current] && model.searchResults == [current])
    #expect(!model.searching && !model.historyLoadingMore && model.error == nil)
    await model.close(); _ = try await client.close()
}

@Test @MainActor func messageSearchCursorBelongsToOneQueryAndPage() async throws {
    let first = try Fixture.message(sequence: "2", text: "alpha")
    let older = try Fixture.message(id: UUID(), sequence: "1", text: "alpha before")
    let other = try Fixture.message(id: UUID(), sequence: "3", text: "beta")
    let transport = RoutedTransport { request, _ in
        let url = try #require(request.url)
        if url.path.hasSuffix("/messages/search") {
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if params.contains(where: { $0.name == "q" && $0.value == "beta" }) { return try pageResponse([other]) }
            if params.contains(where: { $0.name == "before" && $0.value == "alpha-page" }) { return try pageResponse([older]) }
            let json = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(first))
            return try Fixture.response(["items": [json], "nextCursor": "alpha-page", "unreadCount": 0])
        }
        if url.path.hasSuffix("/messages") { return try pageResponse() }
        return try conversationResponse(Fixture.conversationID)
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets())
    await model.open(Fixture.conversationID)
    await model.searchMessages("alpha")
    // Поле изменилось, но отложенный поиск ещё не заменил кнопку старой страницы.
    await model.searchMessages("beta", more: true)
    #expect(model.searchResults.map(\.id) == [first.id] && model.searchCursor == "alpha-page")
    await model.searchMessages("alpha", more: true)
    #expect(model.searchResults.map(\.id) == [older.id, first.id] && model.searchCursor == nil)
    await model.searchMessages("alpha", more: true)
    await model.searchMessages("beta")
    #expect(model.searchResults == [other])
    #expect(await transport.requests.filter { $0.url?.path.hasSuffix("/messages/search") == true }.count == 3)
    await model.close(); _ = try await client.close()
}

@Test @MainActor func lateSendFailureStaysInOriginalConversation() async throws {
    let source = Fixture.conversationID, target = UUID(), gate = Gate()
    let transport = RoutedTransport { request, _ in
        let path = try #require(request.url).path
        if path.hasSuffix("/messages") {
            if request.httpMethod == "POST" { await gate.wait(); throw APIError.offline }
            return try pageResponse()
        }
        return try conversationResponse(path.contains(target.uuidString.lowercased()) ? target : source)
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets())
    await model.open(source)
    model.text = "First"; model.send()
    try await waitFor { await gate.started }
    await model.open(target)
    model.text = "Second"
    await gate.release()
    try await waitFor { await MainActor.run { model.pending.first?.failed == true } }
    #expect(model.pending.first?.conversation == source)
    #expect(model.conversation?.id == target && model.text == "Second")
    #expect(model.error == nil)
    await model.close(); _ = try await client.close()
}

@Test(arguments: [true, false]) @MainActor func lateMessageActionFailureStaysInOriginalConversation(pin: Bool) async throws {
    let source = Fixture.conversationID, target = UUID(), gate = Gate()
    let message = try Fixture.message()
    let transport = RoutedTransport { request, _ in
        let path = try #require(request.url).path
        if path.contains("/pins/") || request.httpMethod == "DELETE" { await gate.wait(); throw APIError.offline }
        let id = path.contains(target.uuidString.lowercased()) ? target : source
        if path.hasSuffix("/messages") { return try pageResponse(id == source ? [message] : []) }
        return try conversationResponse(id)
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets())
    await model.open(source)
    let action = Task { @MainActor in
        if pin { await model.pin(message) } else { await model.delete(message) }
    }
    try await waitFor { await gate.started }
    await model.open(target)
    await gate.release()
    await action.value
    #expect(model.conversation?.id == target && model.error == nil)
    await model.close(); _ = try await client.close()
}

@Test @MainActor func lateEditAcknowledgementDoesNotClearReopenedEditor() async throws {
    let source = Fixture.conversationID, target = UUID(), gate = Gate()
    let message = try Fixture.message(), updated = try Fixture.message(version: 2, text: "Edited")
    let transport = RoutedTransport { request, _ in
        let path = try #require(request.url).path
        if request.httpMethod == "PATCH" {
            await gate.wait()
            return try Fixture.response(["item": JSONSerialization.jsonObject(with: WireJSON.encoder().encode(updated))])
        }
        let id = path.contains(target.uuidString.lowercased()) ? target : source
        if path.hasSuffix("/messages") { return try pageResponse(id == source ? [message] : []) }
        return try conversationResponse(id)
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets())
    await model.open(source)
    model.editing = message; model.text = updated.text; model.send()
    try await waitFor { await gate.started }
    await model.open(target)
    await model.open(source)
    model.editing = message; model.text = updated.text
    await gate.release()
    try await waitFor { await MainActor.run { model.timeline.messages.first?.version == 2 } }
    #expect(model.editing?.id == message.id && model.text == updated.text)
    await model.close(); _ = try await client.close()
}

@Test @MainActor func queuedRefreshFromPreviousChatCannotRedirectOutgoingMessage() async throws {
    let first = Fixture.conversationID, second = UUID(), gate = Gate()
    let transport = RoutedTransport { request, _ in
        let path = try #require(request.url).path
        let id = path.contains(second.uuidString.lowercased()) ? second : first
        if path.hasSuffix("/messages"), request.httpMethod == "POST" {
            let draft = try WireJSON.decoder().decode(MessageDraft.self, from: #require(request.httpBody))
            let message = try Fixture.message(requestID: draft.id, conversation: id, text: draft.text)
            return try Fixture.response(["item": JSONSerialization.jsonObject(with: WireJSON.encoder().encode(message))])
        }
        if path.hasSuffix("/messages") { return try pageResponse() }
        return try conversationResponse(id)
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(),
                                     secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets())
    await model.open(first)
    let refresh = Task { await gate.wait(); await model.reloadHistory(first) }
    try await waitFor { await gate.started }
    await model.open(second)
    model.text = "Message for the second conversation"
    await gate.release()
    await refresh.value
    #expect(model.conversation?.id == second)
    model.send()
    try await waitFor { await transport.requests.contains { $0.httpMethod == "POST" } }
    let posts = await transport.requests.filter { $0.httpMethod == "POST" }
    #expect(posts.map { $0.url?.path } == ["/api/v1/conversations/\(second.uuidString.lowercased())/messages"])
    await model.close()
    _ = try await client.close()
}

@Test @MainActor func closingUnloadedChatPreventsReadOnRetryUntilReopened() async throws {
    actor DetailAttempts {
        var count = 0
        func next() -> Int { count += 1; return count }
    }
    let id = Fixture.conversationID, message = try Fixture.message()
    let attempts = DetailAttempts(), retryGate = Gate()
    let transport = RoutedTransport { request, _ in
        let path = try #require(request.url).path
        if path.hasSuffix("/chat/read") {
            return try Fixture.response(["item": ["unreadCount": 0, "lastReadMessageId": message.id.uuidString]])
        }
        if path.hasSuffix("/messages") { return try pageResponse([message]) }
        if path.hasSuffix(id.uuidString.lowercased()) {
            switch await attempts.next() {
            case 1: throw APIError.offline
            case 2: await retryGate.wait()
            default: break
            }
            return try conversationResponse(id)
        }
        return try pageResponse()
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(),
                                     secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets())
    await model.open(id)
    #expect(model.historyState == .offline && model.conversation == nil)
    let retry = Task { await model.reloadHistory(id) }
    try await waitFor { await retryGate.started }
    model.hide(id)
    await retryGate.release()
    await retry.value
    await model.reloadHistory(id)
    // Allow the 300 ms read-receipt debounce to expire while the conversation is hidden.
    try await Task.sleep(for: .milliseconds(500))
    let readsWhileHidden = await transport.requests.filter { $0.url?.path.hasSuffix("/chat/read") == true }.count
    #expect(readsWhileHidden == 0)
    await model.open(id)
    try await waitFor {
        await transport.requests.filter { $0.url?.path.hasSuffix("/chat/read") == true }.count > readsWhileHidden
    }
    await model.close()
    _ = try await client.close()
}

@Test @MainActor func repeatedChatVisitsReleaseDownloadedAttachments() async throws {
    let id = Fixture.conversationID
    let message = try Fixture.message()
    let account = try Fixture.account(UUID())
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let transport = RoutedTransport { request, _ in
        let path = request.url?.path ?? ""
        if path.hasSuffix("/messages") { return try pageResponse([message]) }
        if path.hasSuffix("/download") {
            return try Fixture.response(["url": "https://objects.example/file", "expiresAt": "2099-01-01T00:00:00Z"])
        }
        if path == "/file" { return NetworkResponse(status: 200, data: Data("file".utf8)) }
        return try conversationResponse(id)
    }
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, downloads: transport, sockets: WorkspaceSockets(),
                               files: AccountFileStore(account: account, baseDirectory: root))
    var files: [URL] = []
    for _ in 0..<100 {
        await model.open(id)
        #expect(model.conversation?.id == id && model.historyState == .content)
        #expect(model.timeline.messages.map(\.id) == [message.id])
        let file = try WireJSON.decoder().decode(Attachment.self, from: Fixture.data([
            "id": UUID().uuidString, "conversationId": id.uuidString, "ownerId": account.user.id.uuidString,
            "filename": "file.txt", "mimeType": "text/plain", "size": 4, "status": "ready", "expiresAt": "2099-01-01T00:00:00Z"]))
        model.download(file)
        try await waitFor { await MainActor.run { model.downloads[file.id]?.url != nil } }
        let url = try #require(model.downloads[file.id]?.url)
        #expect(try Data(contentsOf: url) == Data("file".utf8))
        files.append(url)
        model.hide(id)
        #expect(model.downloads.isEmpty && model.timeline.messages.isEmpty)
    }
    let saved = files
    try await waitFor { saved.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } }
    await model.close()
    _ = try await client.close()
}

private actor SendAttempts {
    var identifiers: [UUID] = []
    /// Имитирует неудачу первой отправки и учитывает идентификатор черновика при повторе.
    /// - Parameter request: Запрос отправки сообщения.
    func accept(_ request: URLRequest) throws -> NetworkResponse {
        let draft = try WireJSON.decoder().decode(MessageDraft.self, from: request.httpBody!)
        identifiers.append(draft.id)
        if identifiers.count == 1 { throw APIError.offline }
        let message = try Fixture.message(requestID: draft.id, text: draft.text)
        return try Fixture.response(["status": "ok", "item": JSONSerialization.jsonObject(with: WireJSON.encoder().encode(message))])
    }
}
@Test func chatScrollPreservesOlderMessagesAndFollowsOwnSend() {
    let empty = ThreadScrollTarget(lastMessageID: nil, submittedDraftID: nil)
    let page = ThreadScrollTarget(lastMessageID: UUID(), submittedDraftID: nil)
    let incoming = ThreadScrollTarget(lastMessageID: UUID(), submittedDraftID: nil)
    let sent = ThreadScrollTarget(lastMessageID: incoming.lastMessageID, submittedDraftID: UUID())
    #expect(page.followsLatest(after: empty, endVisible: false))
    #expect(!page.followsLatest(after: page, endVisible: false)) // Подгружена предыдущая страница.
    #expect(!incoming.followsLatest(after: page, endVisible: false))
    #expect(incoming.followsLatest(after: page, endVisible: true))
    #expect(sent.followsLatest(after: incoming, endVisible: false))
    #expect(!empty.followsLatest(after: sent, endVisible: true))
    let delivered = ThreadScrollTarget(lastMessageID: UUID(), submittedDraftID: sent.submittedDraftID)
    #expect(!delivered.followsLatest(after: sent, endVisible: false))
}

@Test @MainActor func uncertainSendRetriesSameRequestAndProducesOneMessage() async throws {
    let attempts = SendAttempts()
    let transport = RoutedTransport { request, _ in
        if request.httpMethod == "POST" { return try await attempts.accept(request) }
        if request.url!.path.hasSuffix("/messages") { return try pageResponse() }
        return try conversationResponse(Fixture.conversationID)
    }
    let client = AuthenticatedClient(account: try Fixture.account(), credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets())
    await model.open(Fixture.conversationID)
    model.text = "Retry once"; model.send()
    try await waitFor { await MainActor.run { model.pending.first?.failed == true } }
    let id = try #require(model.pending.first?.id); model.retry(id)
    try await waitFor { await MainActor.run { model.pending.isEmpty } }
    #expect(model.lastSubmittedDraftID == id)
    #expect(await attempts.identifiers == [id, id])
    #expect(model.timeline.messages.count == 1 && model.timeline.messages[0].clientRequestId == id)
    model.hide(Fixture.conversationID)
    await model.open(Fixture.conversationID)
    #expect(model.lastSubmittedDraftID == nil)
    await model.close(); _ = try await client.close()
}

@Test @MainActor func switchingChatCancelsAllTransfersBeforeAwaitingTheirCleanup() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let files = ["first.txt", "second.txt"].map { base.appendingPathComponent($0) }
    for file in files { try Data("sample".utf8).write(to: file) }
    let source = Fixture.conversationID, target = UUID(), account = try Fixture.account()
    let first = Gate(), second = Gate(), firstID = UUID(), secondID = UUID()
    let transport = RoutedTransport { request, _ in
        let path = try #require(request.url).path
        if path.hasSuffix("/init") {
            let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Any]
            let name = try #require(body?["filename"] as? String)
            let id = name == "first.txt" ? firstID : secondID
            return try Fixture.response(["item": [
                "id": id.uuidString, "conversationId": source.uuidString, "ownerId": account.user.id.uuidString,
                "filename": name, "mimeType": "text/plain", "size": 6, "status": "pending", "expiresAt": "2099-01-01T00:00:00Z"],
                "uploadUrl": "/api/v1/conversations/\(source.uuidString.lowercased())/attachments/\(id.uuidString.lowercased())/content"])
        }
        if path.hasSuffix("/content") {
            let gate = path.contains(firstID.uuidString.lowercased()) ? first : second
            await gate.wait()
            return NetworkResponse(status: 200)
        }
        if path.hasSuffix("/messages") { return try pageResponse() }
        return try conversationResponse(path.contains(target.uuidString.lowercased()) ? target : source)
    }
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets(), files: AccountFileStore(account: account, baseDirectory: base))
    await model.open(source)
    await model.importFiles(files)
    try await waitFor { await first.started }
    try await waitFor { await second.started }
    let staged = model.uploads.map(\.file.url)
    let switching = Task { await model.open(target) }
    try await waitFor { await MainActor.run { model.uploads.isEmpty } }
    await second.release()
    try await waitFor { await second.cancelledAtReturn != nil }
    #expect(await second.cancelledAtReturn == true)
    await first.release()
    await switching.value
    #expect(await first.cancelledAtReturn == true)
    #expect(model.conversation?.id == target && model.uploads.isEmpty)
    #expect(staged.count == 2 && staged.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    #expect(await transport.requests.allSatisfy { $0.url?.path.hasSuffix("/finalize") != true })
    await model.close(); _ = try await client.close()
}

@Test @MainActor func cancellingUploadStopsBeforeFinalizeAndRemovesStagedFile() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let file = base.appendingPathComponent("sample.txt"); try Data("sample".utf8).write(to: file)
    let attachmentID = UUID(), account = try Fixture.account()
    let transport = RoutedTransport { request, _ in
        if request.url!.path.hasSuffix("/init") {
            return try Fixture.response(["item": [
                "id": attachmentID.uuidString, "conversationId": Fixture.conversationID.uuidString, "ownerId": account.user.id.uuidString,
                "filename": "sample.txt", "mimeType": "text/plain", "size": 6, "status": "pending", "expiresAt": "2099-01-01T00:00:00Z"],
                "uploadUrl": "/api/v1/conversations/\(Fixture.conversationID.uuidString.lowercased())/attachments/\(attachmentID.uuidString.lowercased())/content"])
        }
        if request.url!.path.hasSuffix("/content") {
            try await Task.sleep(for: .seconds(60))
            return NetworkResponse(status: 200)
        }
        if request.url!.path.hasSuffix("/messages") { return try pageResponse() }
        return try conversationResponse(Fixture.conversationID)
    }
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: WorkspaceSockets(), files: AccountFileStore(account: account, baseDirectory: base))
    await model.open(Fixture.conversationID)
    await model.importFiles([file])
    try await waitFor { await transport.requests.contains { $0.url?.path.hasSuffix("/content") == true } }
    let upload = try #require(model.uploads.first)
    await model.cancelUpload(upload.id)
    #expect(model.uploads.isEmpty && !FileManager.default.fileExists(atPath: upload.file.url.path))
    #expect(await transport.requests.allSatisfy { $0.url?.path.hasSuffix("/finalize") != true })
    let cancelledImport = Task { @MainActor in await model.importFiles([file]) }
    cancelledImport.cancel()
    await cancelledImport.value
    #expect(model.error == nil && model.uploads.isEmpty)
    #expect(await transport.requests.filter { $0.url?.path.hasSuffix("/init") == true }.count == 1)
    await model.close(); _ = try await client.close()
}

private actor ReauthenticationSecrets: SecureStore {
    private var values: [CredentialKey: Data] = [:]
    let pendingWrite: Gate

    init(pendingWrite: Gate) { self.pendingWrite = pendingWrite }

    func read(_ key: CredentialKey) -> Data? { values[key] }

    func write(_ value: Data, for key: CredentialKey) async throws {
        if try WireJSON.decoder().decode(SessionCredentials.self, from: value).accessToken == "old-refresh-token" {
            await pendingWrite.wait()
        }
        values[key] = value
    }

    func delete(_ key: CredentialKey) { values[key] = nil }
}

@Test @MainActor func passwordLoginKeepsNewCredentialsAfterPriorWorkspaceRefresh() async throws {
    let account = try Fixture.account()
    let pendingWrite = Gate(), index = MemoryAccountIndexStore()
    let secrets = ReauthenticationSecrets(pendingWrite: pendingWrite)
    try await secrets.write(WireJSON.encoder().encode(Fixture.credentials()), for: account.key)
    try await index.save(AccountIndex(accounts: [account], activeID: account.id))
    let transport = RoutedTransport { request, _ in
        switch request.url?.path {
        case "/api/v1/auth/me":
            return try Fixture.response(["status": "ok", "user": Fixture.user()])
        case "/api/v1/auth/refresh":
            return try Fixture.response(["accessToken": "old-refresh-token", "tokenType": "Bearer",
                                         "expiresIn": 3600, "user": Fixture.user()])
        case "/api/v1/auth/login":
            return try Fixture.login()
        case "/api/v1/auth/logout":
            return NetworkResponse(status: 200)
        default:
            throw APIError.offline
        }
    }
    let identity = IdentityModel(dependencies: AppDependencies(
        serverProbe: WorkspaceProbe(), configuration: WorkspacePreferences(), credentials: secrets,
        accounts: index, transport: { transport }, sockets: WorkspaceSockets()))
    await identity.restore()
    let previous = try #require(identity.messaging)
    let refresh = Task { try await previous.client.refresh() }
    defer { Task { await pendingWrite.release() } }
    try await waitFor { await pendingWrite.started }

    let replacement = Task { await identity.login(server: account.server, email: account.user.email, password: "fixture-password") }
    try await waitFor { @MainActor in !previous.active }
    await pendingWrite.release()
    _ = await refresh.result
    await replacement.value

    #expect(identity.error == nil && identity.messaging !== previous)
    let saved = try #require(await secrets.read(account.key))
    let credentials = try WireJSON.decoder().decode(SessionCredentials.self, from: saved)
    #expect(credentials.accessToken == "fixture-renewed-token")
    await identity.logout(account)
}
