import Foundation
import Testing
import MeetSpaceCore
import MeetSpaceAPI
import MeetSpaceRealtime

private enum SimulatedDisconnect: Error { case closed }
private actor ControlledSocket: RealtimeSocket {
    let stream: AsyncThrowingStream<Data, Error>
    let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private(set) var closeCount = 0
    private(set) var closed = false
    private var delayClose = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Создаёт управляемый тестом поток входящих сообщений сокета.
    init() { (stream, continuation) = AsyncThrowingStream.makeStream() }
    /// Ожидает очередное сообщение из входящего потока тестового сокета.
    func receive() async throws -> Data {
        var iterator = stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw SimulatedDisconnect.closed }
        return value
    }
    /// Помещает сообщение во входящий поток тестового сокета.
    /// - Parameter value: Байты входящего сообщения.
    func emit(_ value: Data) { continuation.yield(value) }
    /// Задерживает завершение закрытия до явного разрешения теста.
    func holdClose() { delayClose = true }
    /// Разрешает завершить все уже начатые операции закрытия.
    func releaseClose() {
        delayClose = false
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
    /// Завершает поток тестового сокета ошибкой разрыва соединения.
    func close() async {
        closeCount += 1
        continuation.finish(throwing: SimulatedDisconnect.closed)
        if delayClose { await withCheckedContinuation { waiters.append($0) } }
        closed = true
    }
}
private actor ControlledSockets: RealtimeSocketFactory {
    var sockets: [ControlledSocket] = []
    var urls: [URL] = []
    /// Создаёт управляемый сокет и запоминает адрес подключения.
    /// - Parameter url: Адрес сервера событий.
    func connect(_ url: URL) -> any RealtimeSocket {
        urls.append(url); let socket = ControlledSocket(); sockets.append(socket); return socket
    }
    /// Передаёт сообщение выбранному экземпляру тестового сокета.
    /// - Parameters:
    ///   - data: Байты входящего события.
    ///   - index: Индекс соединения в порядке создания.
    func emit(_ data: Data, on index: Int) async { await sockets[index].emit(data) }
    /// Имитирует разрыв конкретного соединения.
    /// - Parameter index: Индекс соединения в порядке создания.
    func drop(_ index: Int) async { await sockets[index].close() }
}
private actor RealtimeObservations {
    var tickets = 0
    var events = 0
    var connected = 0
    var authenticationRequests = 0
    var delays: [Double] = []
    /// Выдаёт новый тестовый билет и учитывает число запросов на подключение.
    func ticket() -> String { tickets += 1; return "fixture-ticket-\(tickets)" }
    /// Учитывает полученное событие или состояние подключения.
    /// - Parameter update: Обновление канала событий пользователя.
    func receive(_ update: UserRealtimeUpdate) {
        switch update {
        case .event: events += 1
        case .state(.connected): connected += 1
        case .authenticationRequired: authenticationRequests += 1
        default: break
        }
    }
    /// Запоминает запрошенную задержку и сокращает ожидание в тесте переподключения.
    /// - Parameter delay: Интервал до следующей попытки.
    func pause(_ delay: Double) async throws {
        delays.append(delay); try await Task.sleep(for: .milliseconds(5))
    }
}
private func eventually(_ predicate: @escaping @Sendable () async -> Bool) async throws {
    for _ in 0..<200 {
        if await predicate() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw SimulatedDisconnect.closed
}

/// Ошибка выдачи билета отменённого подключения не завершает новую подписку.
@Test(arguments: [ClientError.sessionExpired, .accountMismatch])
func stoppedRealtimeIgnoresLateTicketRejection(_ rejection: ClientError) async throws {
    let sockets = ControlledSockets(), observed = RealtimeObservations()
    let realtime = UserRealtime(origin: Fixture.origin, ticket: {
        let ticket = await observed.ticket()
        switch await observed.tickets {
        case 1:
            // A cancelled transport may still surface its original error.
            do { try await Task.sleep(for: .seconds(10)) }
            catch { throw rejection }
            throw APIError.timeout
        case 2: return ticket
        default: throw rejection
        }
    }, sockets: sockets, sleep: { try await observed.pause($0) })
    let consumer = Task { for await update in realtime.updates { await observed.receive(update) } }
    await realtime.start()
    try await eventually { await observed.tickets == 1 }
    await realtime.stop()
    await realtime.start()
    try await eventually { await observed.connected == 1 }
    let staleRequests = await observed.authenticationRequests
    #expect(staleRequests == 0)
    #expect(await sockets.urls.count == 1)

    // A genuine rejection during the next reconnect must still reach the consumer.
    await sockets.drop(0)
    try await eventually { await observed.authenticationRequests > staleRequests }
    await realtime.finish()
    await consumer.value
    #expect(await observed.tickets == 3)
    #expect(await observed.authenticationRequests == 1)
    #expect(await observed.delays.count == 1)
}

@Test func reconnectUsesFreshTicketsDeduplicatesAndStopsOnCancellation() async throws {
    let sockets = ControlledSockets(), observed = RealtimeObservations()
    let realtime = UserRealtime(origin: Fixture.origin, ticket: { await observed.ticket() },
        sockets: sockets, sleep: { try await observed.pause($0) })
    let consumer = Task { for await update in realtime.updates { await observed.receive(update) } }
    await realtime.start()
    try await eventually { await observed.connected == 1 }
    let message = try Fixture.message()
    let payload = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(message))
    let event = try Fixture.data(["version": 1, "id": UUID().uuidString, "type": "message.created",
                                 "data": ["conversationId": Fixture.conversationID.uuidString, "message": payload]])
    await sockets.emit(event, on: 0); await sockets.emit(event, on: 0)
    try await eventually { await observed.events == 1 }
    await sockets.drop(0)
    try await eventually { await observed.connected == 2 }
    await sockets.emit(event, on: 1)
    try await Task.sleep(for: .milliseconds(20))
    #expect(await observed.events == 1)
    #expect(await observed.tickets == 2)
    let urls = await sockets.urls
    #expect(urls.count == 2 && urls[0] != urls[1])
    #expect(urls.allSatisfy { $0.scheme == "wss" && $0.path == "/api/v1/ws" && $0.user == nil })
    #expect(await observed.delays.count == 1)
    let delay = try #require(await observed.delays.first)
    #expect((0.8...1.2).contains(delay))
    await realtime.finish(); await consumer.value
    await realtime.start()
    try await Task.sleep(for: .milliseconds(20))
    #expect(await sockets.urls.count == 2)
}

@Test func cancellingTerminatedRealtimeSubscriptionReleasesItsSocket() async throws {
    let sockets = ControlledSockets(), observed = RealtimeObservations()
    let realtime = UserRealtime(origin: Fixture.origin, ticket: { await observed.ticket() }, sockets: sockets)
    let consumer = Task { for await update in realtime.updates { await observed.receive(update) } }
    await realtime.start()
    try await eventually { await observed.connected == 1 }
    let socket = try #require(await sockets.sockets.first)
    consumer.cancel()
    await consumer.value
    var iterator = realtime.updates.makeAsyncIterator()
    #expect(await iterator.next() == nil)
    do { try await eventually { await socket.closed } }
    catch { Issue.record("The receive loop outlived the terminated subscription") }
    await realtime.finish()
    #expect(await socket.closeCount == 1)
}

@Test func finishWaitsForBackgroundStopToReleaseItsSocket() async throws {
    let sockets = ControlledSockets(), observed = RealtimeObservations()
    let realtime = UserRealtime(origin: Fixture.origin, ticket: { await observed.ticket() }, sockets: sockets)
    let consumer = Task { for await update in realtime.updates { await observed.receive(update) } }
    await realtime.start()
    try await eventually { await observed.connected == 1 }
    // Временная остановка сохраняет подписку для следующего подключения.
    await realtime.stop()
    await realtime.start()
    try await eventually { await observed.connected == 2 }
    let socket = try #require(await sockets.sockets.last)
    await socket.holdClose()
    let background = Task { await realtime.stop() }
    try await eventually { await socket.closeCount > 0 }
    let release = Task {
        try await Task.sleep(for: .milliseconds(50))
        await socket.releaseClose()
    }
    await realtime.finish()
    #expect(await socket.closed)
    try await release.value
    await background.value
    await consumer.value
    #expect(await socket.closeCount == 1)
}

@Test func productionTransportsRejectUnencryptedEndpointsBeforeNetworking() async throws {
    await #expect(throws: APIError.tls) { try await URLSessionSocketFactory().connect(URL(string: "ws://127.0.0.1:1/api/v1/ws")!) }
    await #expect(throws: APIError.tls) {
        try await URLSessionRequestTransport().send(URLRequest(url: URL(string: "http://127.0.0.1:1/")!),
            limit: 10, uploadFile: nil, progress: nil)
    }
}
