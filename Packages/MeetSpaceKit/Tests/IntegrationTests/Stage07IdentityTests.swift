import Foundation
import CryptoKit
import Testing
import MeetSpaceCore
import MeetSpaceAPI
import MeetSpaceStorage
import MeetSpaceRealtime
@testable import MeetSpaceFeatures

private struct Stage07IdentityProbe: ServerProbing {
    /// Имитирует недоступность сервера при запросе версии.
    /// - Parameter origin: Сервер, указанный проверяемой моделью.
    func check(_ origin: ServerOrigin) async throws -> ServerVersion { throw APIError.offline }
}
private actor Stage07IdentityPreferences: ConfigurationStore {
    /// Возвращает начальную конфигурацию приложения для тестового сценария.
    func load() -> AppConfiguration { AppConfiguration() }
    /// Принимает изменение конфигурации без записи на диск.
    /// - Parameter value: Конфигурация, переданная приложением.
    func save(_ value: AppConfiguration) {}
}
private struct Stage07IdentitySockets: RealtimeSocketFactory {
    /// Возвращает ошибку отсутствия сети при попытке открыть канал событий.
    /// - Parameter url: Адрес запрошенного соединения.
    func connect(_ url: URL) async throws -> any RealtimeSocket { throw APIError.offline }
}
private func stage07IdentityUser(name: String) throws -> AccountUser {
    var value = Fixture.user(); value["displayName"] = name
    return try WireJSON.decoder().decode(AccountUser.self, from: Fixture.data(value))
}

@Test @MainActor func stage07RestoredAndSwitchedProfilesUseFreshAccountMetadataWithoutReplacingCredentials() async throws {
    // UUIDs can coincide across servers. The index lookup must use the whole account scope.
    let first = AccountRecord(server: Fixture.origin, user: try stage07IdentityUser(name: "Старое имя первого"))
    let second = AccountRecord(server: try ServerOrigin("https://second-profile.fixture"), user: try stage07IdentityUser(name: "Старое имя второго"))
    let secrets = TestSecrets(), accounts = MemoryAccountIndexStore()
    try await secrets.write(WireJSON.encoder().encode(Fixture.credentials(expired: true)), for: first.key)
    let secondCredentials = SessionCredentials(accessToken: "second-profile-token", sessionCookie: "second-profile-cookie", expiresAt: Date().addingTimeInterval(3600))
    try await secrets.write(WireJSON.encoder().encode(secondCredentials), for: second.key)
    try await accounts.save(AccountIndex(accounts: [first, second], activeID: first.id))
    let transport = RoutedTransport { request, _ in
        if request.url?.path == "/api/v1/auth/refresh" {
            #expect(request.url?.host == first.server.url.host)
            return try Fixture.login()
        }
        if request.url?.path == "/api/v1/auth/me" {
            let isFirst = request.url?.host == first.server.url.host
            #expect(request.value(forHTTPHeaderField: "Authorization") == (isFirst ? "Bearer fixture-renewed-token" : "Bearer second-profile-token"))
            var user = Fixture.user(); user["displayName"] = isFirst ? "Новое имя первого" : "Новое имя второго"
            return try Fixture.response(["status": "success", "user": user])
        }
        if request.url?.path == "/api/v1/auth/logout" { return NetworkResponse(status: 200) }
        throw APIError.offline
    }
    let identity = IdentityModel(dependencies: AppDependencies(serverProbe: Stage07IdentityProbe(), configuration: Stage07IdentityPreferences(),
        credentials: secrets, accounts: accounts, transport: { transport }, sockets: Stage07IdentitySockets()))

    await identity.restore()
    #expect(identity.error == nil && identity.messaging?.account.id == first.id)
    let firstSettings = try #require(identity.settings)
    #expect(firstSettings.profile.displayName == "Новое имя первого")
    #expect(firstSettings.displayName == "Новое имя первого" && !firstSettings.loaded)
    #expect(identity.index.accounts.first(where: { $0.id == first.id })?.user == firstSettings.profile)
    let firstClient = try #require(identity.messaging?.client)
    #expect(try await firstClient.currentUser() == firstSettings.profile)
    #expect(await transport.requests.filter { $0.url?.path == "/api/v1/auth/refresh" }.count == 1)

    let activeWorkspace = try #require(identity.messaging)
    let currentUserRequests = await transport.requests.filter { $0.url?.path == "/api/v1/auth/me" }.count
    identity.addingAccount = true
    await identity.switchAccount(first)
    #expect(!identity.addingAccount && identity.messaging === activeWorkspace && activeWorkspace.active)
    await identity.restore()
    #expect(identity.messaging === activeWorkspace)
    #expect(await transport.requests.filter { $0.url?.path == "/api/v1/auth/me" }.count == currentUserRequests)

    await identity.switchAccount(second)
    #expect(identity.error == nil && identity.messaging?.account.id == second.id)
    let secondSettings = try #require(identity.settings)
    #expect(secondSettings.profile.displayName == "Новое имя второго")
    #expect(secondSettings.displayName == "Новое имя второго" && !secondSettings.loaded)
    #expect(identity.index.accounts.first(where: { $0.id == second.id })?.user == secondSettings.profile)
    #expect(!firstSettings.canSaveProfile)
    await #expect(throws: CancellationError.self) { try await firstClient.currentUser() }
    let stored = await accounts.load()
    #expect(stored.accounts.first(where: { $0.id == first.id })?.user.displayName == "Новое имя первого")
    #expect(stored.accounts.first(where: { $0.id == second.id })?.user.displayName == "Новое имя второго")
    await identity.logout(second); await identity.logout(first)
}

@Test(arguments: [false, true])
@MainActor func stage07AccountCleanupRemovesOnlySelectedRecordingCache(confirmedDeletion: Bool) async throws {
    let id = UUID()
    let target = try Fixture.account(id, server: ServerOrigin("https://cleanup-target.fixture"))
    let retained = try Fixture.account(id, server: ServerOrigin("https://cleanup-retained.fixture"))
    let secrets = TestSecrets()
    let accounts = MemoryAccountIndexStore()
    let pushStore = MemoryPushRegistrationStore()
    let credentials = try WireJSON.encoder().encode(Fixture.credentials())
    await secrets.write(credentials, for: target.key)
    await secrets.write(credentials, for: retained.key)
    try await accounts.save(AccountIndex(accounts: [target, retained], activeID: confirmedDeletion ? target.id : retained.id))
    let transport = RoutedTransport { request, _ in
        if request.url?.path == "/api/v1/auth/me" {
            return try Fixture.response(["user": Fixture.user(id)])
        }
        if request.url?.path == "/api/v1/auth/logout" { return NetworkResponse(status: 200) }
        throw APIError.offline
    }
    let identity = IdentityModel(dependencies: AppDependencies(
        serverProbe: Stage07IdentityProbe(), configuration: Stage07IdentityPreferences(), credentials: secrets,
        accounts: accounts, transport: { transport }, sockets: Stage07IdentitySockets(), pushStore: pushStore))
    if confirmedDeletion {
        try await pushStore.recordDeletionConfirmation(PushAccountDeletionConfirmation(origin: target.server, userID: id))
    } else {
        await identity.restore()
        #expect(identity.messaging?.account.id == retained.id)
    }

    // Simulate ordinary cache files left behind by a previous process for two account scopes.
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MeetSpaceRecordings", isDirectory: true)
    func directory(_ account: AccountRecord) -> URL {
        let scope = SHA256.hash(data: Data(account.id.utf8)).map { String(format: "%02x", $0) }.joined()
        return base.appendingPathComponent(scope, isDirectory: true)
    }
    let targetCache = directory(target)
    let retainedCache = directory(retained)
    defer {
        try? FileManager.default.removeItem(at: targetCache)
        try? FileManager.default.removeItem(at: retainedCache)
    }
    for cache in [targetCache, retainedCache] {
        let folder = cache.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("recording fixture".utf8).write(to: folder.appendingPathComponent("sample.mp4"))
    }

    if confirmedDeletion { await identity.restore() }
    else { await identity.logout(target) }

    #expect(!FileManager.default.fileExists(atPath: targetCache.path))
    #expect(FileManager.default.fileExists(atPath: retainedCache.path))
    #expect(await secrets.read(target.key) == nil)
    #expect(await secrets.read(retained.key) == credentials)
    #expect(identity.index.accounts.map(\.id) == [retained.id])
    if confirmedDeletion {
        #expect(identity.messaging == nil)
        #expect(await transport.requests.isEmpty)
    } else {
        #expect(identity.messaging?.account.id == retained.id && identity.error == nil)
        await identity.logout(retained)
    }
}

@Test @MainActor func stage07SettingsInitialProfileRejectsAnotherUser() throws {
    let account = try Fixture.account()
    let transport = RoutedTransport { _, _ in throw APIError.offline }
    let client = AuthenticatedClient(account: account, credentials: Fixture.credentials(), secureStore: TestSecrets(), transport: transport)
    let other = try Fixture.account(UUID()).user
    let model = SettingsModel(repository: SettingsRepository(client: client), initialProfile: other)
    #expect(model.profile == account.user && model.displayName == account.user.displayName)
    model.close()
}

@Test @MainActor func accountConnectionChecksNewOriginWithoutMovingSessionOrSendingExistingCredentials() async throws {
    let current = try Fixture.account(UUID())
    let unavailable = try ServerOrigin("https://offline.fixture")
    let candidate = try ServerOrigin("https://new.fixture")
    let credentials = try WireJSON.encoder().encode(Fixture.credentials())
    let secrets = TestSecrets(), accounts = MemoryAccountIndexStore()
    await secrets.write(credentials, for: current.key)
    try await accounts.save(AccountIndex(accounts: [current], activeID: current.id))
    let probe = SettingsConnectionProbeTransport(available: candidate)
    let transport = RoutedTransport { request, _ in
        if request.url?.host == current.server.url.host, request.url?.path == "/api/v1/auth/me" {
            return try Fixture.response(["status": "success", "user": Fixture.user(current.user.id)])
        }
        if request.url?.host == candidate.url.host, request.url?.path == "/api/v1/auth/login" {
            return NetworkResponse(status: 401)
        }
        throw APIError.offline
    }
    let model = AppModel(dependencies: AppDependencies(serverProbe: ServerProbe(transport: probe),
        configuration: Stage07IdentityPreferences(), credentials: secrets, accounts: accounts,
        transport: { transport }, sockets: Stage07IdentitySockets()))
    await model.restore()
    #expect(model.identity.messaging?.account.id == current.id)

    await model.openLoginForServer(unavailable, from: current)
    #expect(model.connectionError == .offline)
    #expect(!model.identity.addingAccount)
    #expect(model.configuration.server == current.server && model.authenticationServer == current.server)
    #expect(model.identity.messaging?.account.id == current.id)

    await model.openLoginForServer(candidate, from: current)
    #expect(await probe.urls == [unavailable, candidate].map { $0.url.appendingPathComponent("version") })
    #expect(model.identity.addingAccount && model.onboarding == .login)
    #expect(model.configuration.server == current.server && model.authenticationServer == candidate)
    #expect(await transport.requests.allSatisfy { $0.url?.host == current.server.url.host })
    await model.identity.login(server: model.authenticationServer, email: current.user.email, password: "new-server-password")
    let attempts = await transport.requests.filter { $0.url?.host == candidate.url.host }
    #expect(attempts.count == 1)
    let request = try #require(attempts.first)
    #expect(request.url?.path == "/api/v1/auth/login")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(model.identity.error != nil && model.identity.messaging?.account.id == current.id)
    #expect(await accounts.load().activeID == current.id)
    #expect(await secrets.read(current.key) == credentials)
    model.identity.addingAccount = false
    #expect(model.authenticationServer == current.server)
    await model.identity.logout(current)
}

private actor SettingsConnectionProbeTransport: HTTPTransport {
    let available: ServerOrigin
    private(set) var urls: [URL] = []
    /// Настраивает транспорт проверки подключения на один доступный сервер.
    /// - Parameter available: Сервер, отвечающий на запрос версии.
    init(available: ServerOrigin) { self.available = available }
    /// Регистрирует запрос и возвращает версию только для настроенного адреса.
    /// - Parameter url: Адрес проверки версии.
    func get(_ url: URL) async throws -> HTTPResponse {
        urls.append(url)
        guard url == available.url.appendingPathComponent("version") else { throw APIError.offline }
        let data = try JSONEncoder().encode(ServerVersion(version: "1", commit: "fixture", buildTime: "fixture"))
        return HTTPResponse(status: 200, contentType: "application/json", data: data)
    }
}
