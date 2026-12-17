#if DEBUG
import Foundation
import MeetSpaceInstaller
import Testing
@testable import MeetSpaceFeatures

@Test(arguments: [false, true])
func installerAutomaticStatusKeepsProgressVisibleUntilResponse(amneziaSNI: Bool) async throws {
    try await exerciseInstaller(amneziaSNI: amneziaSNI, missingNft: false)
}

@Test func installerCanRequestPlanAndRequiresConsentWhenNftablesIsMissing() async throws {
    try await exerciseInstaller(amneziaSNI: true, missingNft: true)
}

private func exerciseInstaller(amneziaSNI: Bool, missingNft: Bool) async throws {
    let suite = "meetspace.installer.features-tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let transport = InstallerFixtureTransport(amneziaSNI: amneziaSNI, missingNft: missingNft)
    let repository = InstallerRepository(transport: transport, defaults: defaults)
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    try await verifyAutomaticStatus(repository: repository, amneziaSNI: amneziaSNI, missingNft: missingNft)
}

@MainActor private func verifyAutomaticStatus(repository: InstallerRepository, amneziaSNI: Bool, missingNft: Bool) async throws {
    let wizard = InstallerModel(repository: repository)

    func wait(for step: InstallerModel.Step) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while (wizard.busy || wizard.step != step) && wizard.error == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(wizard.step == step && !wizard.busy && wizard.error == nil, "Ошибка установщика: \(wizard.error ?? "—")")
    }

    func confirmStandardPlan() {
        wizard.adminPassword = "fixture-admin-password"
        wizard.adminRepeat = wizard.adminPassword
        wizard.dockerConfirmed = true
        wizard.acmeConfirmed = true
        wizard.planConfirmed = true
    }

    wizard.host = "203.0.113.10"
    wizard.domain = "meet.example.org"
    wizard.inspect()
    try await wait(for: .fingerprint)
    wizard.trustConfirmed = true
    wizard.trust()
    try await wait(for: .access)
    wizard.password = "fixture-password"
    wizard.authenticate()
    try await wait(for: .preflight)

    if missingNft {
        try #require(wizard.facts["amnezia_sni"] == "missing_nft")
        let report = InstallerDiagnostics(facts: wizard.facts, publicIPv4: wizard.host, domain: wizard.domain)
        #expect(!report.hasBlockers)
        #expect(report.rows.first { $0.id == "tcp_443" }?.status == .warning)
    }
    wizard.step = .options
    if missingNft { wizard.options.admin.username = "team-admin" }
    wizard.requestPlan()
    try await wait(for: .plan)
    #expect(wizard.plan?.requiresNftables == missingNft)
    if missingNft { #expect(wizard.plan?.options.admin.username == "team-admin") }
    confirmStandardPlan()
    #expect(!wizard.amneziaSNIConfirmed)
    if amneziaSNI {
        try #require(wizard.plan?.amneziaSNIPort == 19443)
        #expect(!wizard.canApply)
        wizard.apply()
        #expect(!wizard.busy && wizard.ticket == nil && wizard.step == .plan)
        #expect(try await repository.pending() == nil)

        wizard.amneziaSNIConfirmed = true
        #expect(wizard.canApply)
        wizard.requestPlan()
        try await wait(for: .plan)
        #expect(!wizard.amneziaSNIConfirmed)
        confirmStandardPlan()
        #expect(!wizard.canApply)
        wizard.amneziaSNIConfirmed = true
        try #require(wizard.goBack())
        #expect(!wizard.amneziaSNIConfirmed && wizard.plan == nil)
        wizard.requestPlan()
        try await wait(for: .plan)
        confirmStandardPlan()
        #expect(!wizard.canApply)
        wizard.amneziaSNIConfirmed = true
    }
    try #require(wizard.canApply)
    wizard.apply()
    try await wait(for: .progress)

    let running = try #require(wizard.status)
    try #require(running.state == "running")
    wizard.pollStatusIfNeeded()

    // Проверяем состояние до того, как запущенный запрос получит ответ.
    #expect(!wizard.busy)
    #expect(wizard.step == .progress)
    #expect(wizard.status == running)
    #expect(!wizard.stale)

    try await wait(for: .complete)
    #expect(wizard.status?.state == "completed")
    #expect(wizard.status?.completed == installerPhases)
    #expect(wizard.error == nil)
}
#endif
