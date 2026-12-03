import Foundation
import Testing
import MeetSpaceCore
import MeetSpaceAPI
import MeetSpaceRealtime
import MeetSpaceFeatures

private actor StressRealtimeSocket: RealtimeSocket {
    let stream: AsyncThrowingStream<Data, Error>
    let continuation: AsyncThrowingStream<Data, Error>.Continuation
    var closed = false
    /// Создаёт управляемый тестом поток входящих сообщений сокета.
    init() { (stream, continuation) = AsyncThrowingStream.makeStream() }
    /// Ожидает очередное сообщение из входящего потока тестового сокета.
    func receive() async throws -> Data {
        var iterator = stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw RealtimeError.disconnected }
        return value
    }
    /// Помещает сообщение во входящий поток тестового сокета.
    /// - Parameter data: Байты входящего сообщения.
    func emit(_ data: Data) { continuation.yield(data) }
    /// Помечает тестовый сокет закрытым и завершает поток событий.
    func close() { closed = true; continuation.finish() }
}
private actor StressRealtimeSockets: RealtimeSocketFactory {
    var sockets: [StressRealtimeSocket] = []
    var tickets: Set<String> = []
    var overlap = false
    /// Создаёт очередной сокет и отмечает пересечение с прежним подключением.
    /// - Parameter url: Адрес соединения с билетом подключения.
    func connect(_ url: URL) async -> any RealtimeSocket {
        if let last = sockets.last, await !last.closed { overlap = true }
        let ticket = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ticket" }?.value ?? ""
        #expect(!ticket.isEmpty && tickets.insert(ticket).inserted)
        let socket = StressRealtimeSocket(); sockets.append(socket); return socket
    }
}
private actor StressRealtimeCounter {
    var connected = 0, events = 0
    /// Учитывает полученное событие или состояние подключения.
    /// - Parameter update: Обновление канала событий пользователя.
    func record(_ update: UserRealtimeUpdate) {
        switch update { case .state(.connected): connected += 1; case .event: events += 1; default: break }
    }
}
private func stressRealtimeWait(attempts: Int = 500, _ predicate: @escaping @Sendable () async -> Bool) async throws {
    for _ in 0..<attempts { if await predicate() { return }; try await Task.sleep(for: .milliseconds(2)) }
    throw APIError.timeout
}
@Test func stage08ThirtyReconnectsUseFreshTicketsWithoutSocketOverlap() async throws {
    let sockets = StressRealtimeSockets(), counter = StressRealtimeCounter()
    let realtime = UserRealtime(origin: Fixture.origin, ticket: { UUID().uuidString }, sockets: sockets,
        sleep: { _ in try Task.checkCancellation(); await Task.yield() })
    let consumer = Task { for await update in realtime.updates { await counter.record(update) } }
    await realtime.start()
    let payload = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(Fixture.message()))
    let event = try Fixture.data(["version": 1, "id": UUID().uuidString, "type": "message.created",
        "data": ["conversationId": Fixture.conversationID.uuidString, "message": payload]])
    for index in 0...30 {
        try await stressRealtimeWait { await counter.connected == index + 1 }
        let socket = await sockets.sockets[index]
        await socket.emit(event) // Same event survives all reconnects without duplicate delivery.
        if index == 0 { try await stressRealtimeWait { await counter.events == 1 } }
        if index < 30 { await socket.close() }
    }
    await realtime.finish(); await consumer.value
    #expect(await counter.events == 1)
    #expect(await sockets.sockets.count == 31)
    #expect(await sockets.tickets.count == 31)
    #expect(await !sockets.overlap)
    for socket in await sockets.sockets { #expect(await socket.closed) }
    await realtime.start(); await Task.yield()
    #expect(await sockets.sockets.count == 31)
}

/// После разрыва без повторной доставки событий список и открытый диалог восстанавливаются через REST.
@Test @MainActor func userRealtimeReconnectRestoresOpenConversationFromREST() async throws {
    let id = Fixture.conversationID, sockets = StressRealtimeSockets()
    let transport = RoutedTransport { request, _ in
        let path = request.url?.path ?? ""
        let count = await sockets.sockets.count
        if path.hasSuffix("/ws-ticket") {
            let ticket = String(repeating: count == 0 ? "a" : "b", count: 43)
            return try Fixture.response(["ticket": ticket, "expiresAt": "2099-01-01T00:00:00Z"])
        }
        if path.hasSuffix("/conversations") {
            return try Fixture.response(["items": [], "unreadCount": count])
        }
        if path.hasSuffix(id.uuidString.lowercased()) {
            return try Fixture.response(["item": JSONSerialization.jsonObject(with: Fixture.conversation())])
        }
        if path.hasSuffix("/messages") {
            let message = try Fixture.message(version: count, text: "snapshot-\(count)")
            return try Fixture.response(["items": [JSONSerialization.jsonObject(with: WireJSON.encoder().encode(message))],
                                         "unreadCount": 0])
        }
        if path.hasSuffix("/chat/read") { return try Fixture.response(["item": ["unreadCount": 0]]) }
        throw APIError.invalidResponse
    }
    let client = AuthenticatedClient(account: try Fixture.account(UUID()), credentials: Fixture.credentials(),
                                     secureStore: TestSecrets(), transport: transport)
    let model = MessagingModel(client: client, sockets: sockets)
    model.start()
    try await stressRealtimeWait { await model.realtimeState == .connected }
    await model.open(id)
    #expect(model.timeline.messages.first?.text == "snapshot-1")
    let first = try #require(await sockets.sockets.first)
    await first.close()

    // The production reconnect uses 0.8–1.2 seconds of jitter, then a debounced list refresh.
    try await stressRealtimeWait(attempts: 2500) { await model.unreadCount == 2 }
    try await stressRealtimeWait { await model.timeline.messages.first?.text == "snapshot-2" }
    #expect(model.timeline.messages.count == 1)
    #expect(model.realtimeState == .connected)
    #expect(await sockets.tickets.count == 2)
    #expect(await !sockets.overlap)
    let paths = await transport.requests.compactMap { $0.url?.path }
    let ticketIndex = try #require(paths.lastIndex { $0.hasSuffix("/ws-ticket") })
    let restored = paths.dropFirst(ticketIndex + 1)
    #expect(restored.contains { $0.hasSuffix(id.uuidString.lowercased()) })
    #expect(restored.contains { $0.hasSuffix("/messages") })
    #expect(restored.contains { $0.hasSuffix("/conversations") })
    await model.close()
    _ = try await client.close()
    for socket in await sockets.sockets { #expect(await socket.closed) }
}

@Test @MainActor func hiddenChatDoesNotAccumulateRealtimeHistory() async throws {
    let id = Fixture.conversationID
    let transport = RoutedTransport { request, _ in
        let path = request.url?.path ?? ""
        if path.hasSuffix("/ws-ticket") {
            return try Fixture.response(["ticket": String(repeating: "a", count: 43), "expiresAt": "2099-01-01T00:00:00Z"])
        }
        if path.hasSuffix(id.uuidString.lowercased()) {
            return try Fixture.response(["item": JSONSerialization.jsonObject(with: Fixture.conversation())])
        }
        let message = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(Fixture.message()))
        return try Fixture.response(["items": path.hasSuffix("/conversations") ? [] : [message], "unreadCount": 0])
    }
    let sockets = StressRealtimeSockets()
    let client = AuthenticatedClient(account: try Fixture.account(UUID()), credentials: Fixture.credentials(),
                                     secureStore: TestSecrets(), transport: transport)
    weak var previous: MessagingModel?
    do {
        let model = MessagingModel(client: client, sockets: sockets)
        previous = model
        model.start()
        try await stressRealtimeWait { await model.realtimeState == .connected }
        await model.open(id)
        await model.searchMessages("test")
        #expect(model.timeline.messages.count == 1 && model.searchResults.count == 1)
        model.text = "Черновик"
        model.hide(id)
        let socket = try #require(await sockets.sockets.first)
        #expect(await !socket.closed)
        for _ in 0..<100 {
            let message = try Fixture.message(id: UUID())
            let payload = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(message))
            await socket.emit(try Fixture.data(["version": 1, "id": UUID().uuidString, "type": "message.created",
                "data": ["conversationId": id.uuidString, "message": payload]]))
        }
        // The reconnect event follows all queued messages on the same stream.
        await socket.close()
        try await stressRealtimeWait { await model.realtimeState == .reconnecting }
        #expect(model.timeline.messages.count == 0)
        #expect(model.searchResults.count == 0)
        await model.open(id)
        #expect(model.text == "Черновик" && model.timeline.messages.count == 1)
        await model.close()
    }
    _ = try await client.close()
    #expect(previous == nil)
}
