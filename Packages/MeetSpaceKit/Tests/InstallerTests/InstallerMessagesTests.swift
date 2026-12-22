import Foundation
import Testing
@testable import MeetSpaceInstaller

@Test func installerStatusDoesNotReportStaleProgressAsLive() {
    func message(_ state: String, stale: Bool = false) -> String {
        InstallerStatus(state: state, phase: "https", completed: [], events: [], errorCode: nil).message(stale: stale)
    }
    #expect(message("running") == "Установка выполняется")
    #expect(message("cancel_requested") == "Остановка запрошена")
    #expect(message("running", stale: true) == "Нет свежих данных о состоянии")
    #expect(message("cancel_requested", stale: true) == message("running", stale: true))
    #expect(message("cancelled") == "Остановлено на безопасной границе")
    #expect(message("needs_recovery") == "Ошибка установки")
    #expect(message("failed", stale: true) == message("needs_recovery"))
    #expect(message("completed", stale: true) == "Установка на сервере завершена")
}

@Test func installerDistinguishesPortConflictsFromNginxFailures() {
    #expect(installerErrorMessage("PORT_OCCUPIED") == "Необходимый порт занят. Проверьте службы и порты на сервере.")
    #expect(installerErrorMessage("NGINX_DOMAIN_OCCUPIED") == "Для выбранного домена уже есть конфигурация Nginx. Проверьте её или укажите свободное имя.")
    #expect(installerErrorMessage("NGINX_SHARED_UNAVAILABLE") == installerErrorMessage("NGINX_RELOAD_FAILED"))
    #expect(installerErrorMessage("NGINX_RELOAD_FAILED").contains("Проверьте состояние службы и конфигурацию."))
    #expect(installerErrorMessage("NGINX_ACME_ROUTE").contains("доступность TCP 80"))
    #expect(installerErrorMessage("HTTPS_READINESS").contains("доступность портов 80/443"))
}

@Test func installerExplainsAmneziaConsentAndRecoveryErrors() {
    #expect(installerErrorMessage("AMNEZIA_SNI_CONSENT_REQUIRED").contains("Подтвердите"))
    #expect(installerErrorMessage("AMNEZIA_CHANGED").contains("новый план"))
    #expect(installerErrorMessage("SNI_FIREWALL").contains("INPUT"))
    #expect(installerErrorMessage("SNI_UNAVAILABLE").contains("nftables"))
    #expect(installerErrorMessage("SNI_NFT_INSTALL_FAILED").contains("Не удалось установить пакет nftables"))
    #expect(installerErrorMessage("SNI_NFT_UNAVAILABLE").contains("Не удалось проверить правила nftables"))
    #expect(installerErrorMessage("SNI_CONFLICT").contains("19443 и 19444"))
    #expect(installerErrorMessage("SNI_PROXY_FAILED").contains("Nginx stream"))
    #expect(installerErrorMessage("SNI_ROLLBACK_FAILED").contains("ip meetspace_sni"))
}

@Test func installerMessagesUseTheCurrentPlatformAndOnlyEchoValidCodes() {
    #expect(installerErrorMessage("SERVICE_UNHEALTHY") == "Один или несколько сервисов не прошли проверку работоспособности. Проверьте журнал установки и устраните причину ошибки. Данные не удаляются автоматически.")
    for code in ["PREBUILT_INCOMPATIBLE", "INVALID_REQUEST", "SOURCE_INCOMPATIBLE", "UNPINNED_BASE_IMAGE"] {
        #expect(installerErrorMessage(code).contains("приложение для iOS"))
    }
    #expect(installerErrorMessage("FUTURE_FAILURE").contains("(FUTURE_FAILURE)"))
    for code in ["", "PORT_OCCUPIED\n", "untrusted output", String(repeating: "A", count: 65)] {
        #expect(installerErrorMessage(code) == InstallerFailure.response.localizedDescription)
    }
}

@Test func installerPlanReportsTheSameNginxErrorAsProgress() async throws {
    let suite = "meetspace.installer.messages." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let repository = InstallerRepository(transport: NginxConflictTransport(), defaults: defaults)
    let endpoint = try InstallerEndpoint(host: "203.0.113.10")
    let (key, _) = try await repository.inspect(endpoint)
    await repository.trust(key, endpoint: endpoint)
    var options = InstallerOptions()
    options.domain = "meet.example.org"
    options.publicIpv4 = endpoint.host
    await #expect(throws: InstallerFailure.invalid(installerErrorMessage("NGINX_DOMAIN_OCCUPIED"))) {
        try await repository.plan(endpoint, credentials: .password("fixture"), key: key, options: options)
    }
}

private struct NginxConflictTransport: InstallerTransport {
    func inspect(_ endpoint: InstallerEndpoint) async throws -> InstallerHostKey {
        try InstallerHostKey(openSSH: "ssh-ed25519 YWJj")
    }

    func execute(_ endpoint: InstallerEndpoint, credentials: InstallerCredentials, key: InstallerHostKey, input: Data) async throws -> Data {
        Data(#"{"protocol":"MSI1","ok":false,"errorCode":"NGINX_DOMAIN_OCCUPIED"}"#.utf8)
    }
}
