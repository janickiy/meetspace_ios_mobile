import Foundation
import Testing
import MeetSpaceCore
import MeetSpaceAPI
@testable import MeetSpaceFeatures

private actor MemoryConfiguration: ConfigurationStore {
    var value = AppConfiguration()
    /// Возвращает конфигурацию, сохранённую в памяти теста.
    func load() -> AppConfiguration { value }
    /// Сохраняет конфигурацию в памяти до следующего чтения.
    /// - Parameter value: Новая конфигурация приложения.
    func save(_ value: AppConfiguration) { self.value = value }
}
private actor MemorySecrets: SecureStore {
    var values: [CredentialKey: Data] = [:]
    /// Читает тестовые учётные данные из словаря.
    /// - Parameter key: Ключ записи.
    func read(_ key: CredentialKey) -> Data? { values[key] }
    /// Записывает учётные данные в тестовый словарь.
    /// - Parameters:
    ///   - value: Сохраняемые байты.
    ///   - key: Ключ записи.
    func write(_ value: Data, for key: CredentialKey) { values[key] = value }
    /// Удаляет учётные данные из тестового словаря.
    /// - Parameter key: Ключ удаляемой записи.
    func delete(_ key: CredentialKey) { values[key] = nil }
}
private actor ControlledProbe: ServerProbing {
    var continuations: [String: CheckedContinuation<ServerVersion, any Error>] = [:]
    /// Приостанавливает проверку версии до явного ответа теста.
    /// - Parameter origin: Проверяемый сервер.
    func check(_ origin: ServerOrigin) async throws -> ServerVersion {
        try await withCheckedThrowingContinuation { continuations[origin.displayName] = $0 }
    }
    /// Проверяет, ожидает ли запрос к серверу завершения.
    /// - Parameter host: Имя сервера, использованное при проверке.
    func pending(_ host: String) -> Bool { continuations[host] != nil }
    /// Завершает отложенную проверку адреса заданным результатом.
    /// - Parameters:
    ///   - host: Имя ожидающего сервера.
    ///   - result: Версия сервера или ошибка проверки.
    func finish(_ host: String, result: Result<ServerVersion, any Error>) {
        continuations.removeValue(forKey: host)?.resume(with: result)
    }
}
private let version = ServerVersion(version: "1", commit: "abc", buildTime: "unknown")

@MainActor private func fixture() -> (AppModel, ControlledProbe, MemoryConfiguration) {
    let probe = ControlledProbe(); let store = MemoryConfiguration()
    return (AppModel(dependencies: AppDependencies(serverProbe: probe, configuration: store, credentials: MemorySecrets())), probe, store)
}

private func until(_ condition: @escaping @Sendable () async -> Bool) async throws {
    for _ in 0..<200 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw Timeout()
}
private struct Timeout: Error {}

@Test @MainActor func installerBackNavigationRequiresFreshConsentAndAccess() {
    let wizard = InstallerModel()
    wizard.step = .plan
    wizard.planConfirmed = true
    wizard.dockerConfirmed = true
    wizard.acmeConfirmed = true
    wizard.adminPassword = "sample"
    wizard.adminRepeat = "sample"
    wizard.smtpPassword = "sample"
    #expect(wizard.goBack() && wizard.step == .options)
    #expect(!wizard.planConfirmed && !wizard.dockerConfirmed && !wizard.acmeConfirmed)
    #expect(wizard.adminPassword.isEmpty && wizard.adminRepeat.isEmpty && wizard.smtpPassword.isEmpty)

    #expect(wizard.goBack() && wizard.step == .preflight)
    #expect(wizard.goBack() && wizard.step == .access)
    wizard.password = "sample"
    wizard.trustConfirmed = true
    #expect(wizard.goBack() && wizard.step == .server)
    #expect(wizard.password.isEmpty && !wizard.trustConfirmed)
    #expect(!wizard.goBack())
}

@Test @MainActor func staleResponseCannotReplaceNewServer() async throws {
    let (model, probe, _) = fixture()
    model.checkServer("https://old.example")
    try await until { await probe.pending("old.example") }
    model.checkServer("https://new.example")
    try await until { await probe.pending("new.example") }
    await probe.finish("new.example", result: .success(version))
    try await until { await model.checkedServer?.displayName == "new.example" }
    await probe.finish("old.example", result: .success(version))
    await Task.yield()
    #expect(model.checkedServer?.displayName == "new.example")
    #expect(model.probeState == .content)
}

@Test @MainActor func invalidAddressNeverStartsRequestOrAdvances() async {
    let (model, _, _) = fixture()
    model.checkServer("http://meet.example")
    await model.continueToLogin()
    #expect(model.connectionError == .invalidURL)
    #expect(model.probeState == .failed)
    #expect(model.onboarding == .welcome)
    #expect(model.checkedServer == nil)
}

@Test @MainActor func leavingConnectionCancelsPendingCheck() async throws {
    let (model, probe, _) = fixture()
    model.show(.connect)
    model.checkServer("https://meet.example")
    try await until { await probe.pending("meet.example") }
    model.show(.welcome)
    await probe.finish("meet.example", result: .success(version))
    await Task.yield()
    #expect(model.checkedServer == nil)
    #expect(model.probeState == .empty)
}

@Test @MainActor func successfulCheckPersistsOriginBeforeLogin() async throws {
    let (model, probe, store) = fixture()
    model.checkServer("https://meet.example")
    try await until { await probe.pending("meet.example") }
    await probe.finish("meet.example", result: .success(version))
    try await until { await model.probeState == .content }
    await model.continueToLogin()
    #expect(model.onboarding == .login)
    #expect(await store.value.server?.displayName == "meet.example")
}

@Test(arguments: [APIError.offline, .dns])
@MainActor func connectionFailuresAreDistinctAndRetryCanSucceed(_ error: APIError) async throws {
    let (model, probe, _) = fixture()
    model.checkServer("https://meet.example")
    try await until { await probe.pending("meet.example") }
    await probe.finish("meet.example", result: .failure(error))
    let isDNS = error == .dns
    try await until { await model.probeState == (isDNS ? .failed : .offline) }
    #expect(model.connectionError == (isDNS ? .dns : .offline))
    #expect(model.checkedServer == nil)
    model.checkServer("https://meet.example")
    try await until { await probe.pending("meet.example") }
    await probe.finish("meet.example", result: .success(version))
    try await until { await model.probeState == .content }
    #expect(model.connectionError == nil)
}

@Test @MainActor func registrationReturnsToRegistrationAfterChangingServer() async throws {
    let (model, probe, store) = fixture()
    let previous = try ServerOrigin("https://old.example")
    let replacement = try ServerOrigin("https://new.example")
    model.configuration.server = previous
    model.show(.register)
    model.show(.connect, server: model.authenticationServer)
    #expect(model.connectionPrefill == previous)
    model.checkServer(replacement.url.absoluteString)
    try await until { await probe.pending("new.example") }
    await probe.finish("new.example", result: .success(version))
    try await until { await model.probeState == .content }
    await model.continueToLogin()
    #expect(model.onboarding == .register && model.authenticationServer == replacement)
    #expect(await store.value.server == replacement)
}

@Test @MainActor func demoCatalogChoosesServerBeforeOpeningRequestedAuthForm() async throws {
    for form in [AppModel.Onboarding.login, .register] {
        let (model, probe, _) = fixture()
        model.enterDemo()
        model.leaveDemo()
        model.show(form)
        #expect(model.onboarding == .connect && model.authenticationServer == nil)
        await model.continueToLogin()
        #expect(model.onboarding == .connect)
        model.checkServer("https://meet.example")
        try await until { await probe.pending("meet.example") }
        await probe.finish("meet.example", result: .success(version))
        try await until { await model.probeState == .content }
        await model.continueToLogin()
        #expect(model.onboarding == form && model.authenticationServer?.displayName == "meet.example")
    }
}

@Test @MainActor func tabsPreserveIndependentPathsAndDemoExitClearsThem() {
    let (model, _, _) = fixture()
    #expect(!model.isDemo)
    model.enterDemo(); model.navigate(.recordings)
    model.tab = .messages; model.navigate(.thread(1))
    model.tab = .profile; model.navigate(.appearance)
    #expect(model.meetingsPath == [.recordings])
    #expect(model.messagesPath == [.thread(1)])
    #expect(model.profilePath == [.appearance])
    model.leaveDemo()
    #expect(!model.isDemo && model.onboarding == .welcome)
    #expect(model.meetingsPath.isEmpty && model.messagesPath.isEmpty && model.profilePath.isEmpty)
}

@Test @MainActor func reopeningServerFormRequiresANewCheck() async throws {
    let (model, probe, _) = fixture()
    model.show(.connect); model.checkServer("https://meet.example")
    try await until { await probe.pending("meet.example") }
    await probe.finish("meet.example", result: .success(version))
    try await until { await model.probeState == .content }
    model.show(.welcome); model.show(.connect)
    await model.continueToLogin()
    #expect(model.onboarding == .connect)
    #expect(model.checkedServer == nil && model.probeState == .empty)
}

private actor DelayedConfiguration: ConfigurationStore {
    private var continuation: CheckedContinuation<Void, Never>?
    var pending: Bool { continuation != nil }
    /// Возвращает начальную конфигурацию приложения для тестового сценария.
    func load() -> AppConfiguration { AppConfiguration() }
    /// Приостанавливает сохранение до явного разрешения теста.
    /// - Parameter configuration: Конфигурация, которую пытается сохранить приложение.
    func save(_ configuration: AppConfiguration) async {
        await withCheckedContinuation { continuation = $0 }
    }
    /// Завершает ожидающую операцию сохранения конфигурации.
    func finish() { continuation?.resume(); continuation = nil }
}

@Test @MainActor func leavingWhileSavingCannotNavigateBackToLogin() async throws {
    let probe = ControlledProbe(); let store = DelayedConfiguration()
    let model = AppModel(dependencies: AppDependencies(serverProbe: probe, configuration: store, credentials: MemorySecrets()))
    model.show(.connect); model.checkServer("https://meet.example")
    try await until { await probe.pending("meet.example") }
    await probe.finish("meet.example", result: .success(version))
    try await until { await model.probeState == .content }
    let saving = Task { await model.continueToLogin() }
    try await until { await store.pending }
    model.show(.welcome)
    await store.finish(); await saving.value
    #expect(model.onboarding == .welcome)
}
