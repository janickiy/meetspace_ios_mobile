#if DEBUG
import Foundation
import MeetSpaceInstaller
import Testing
@testable import MeetSpaceFeatures

@Test(arguments: [false, true])
func installerAutomaticStatusKeepsProgressVisibleUntilResponse(amneziaSNI: Bool) async throws {
    let suite = "meetspace.installer.features-tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let repository = InstallerRepository(transport: InstallerFixtureTransport(amneziaSNI: amneziaSNI), defaults: defaults)
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    try await verifyAutomaticStatus(repository: repository, amneziaSNI: amneziaSNI)
}

@MainActor private func verifyAutomaticStatus(repository: InstallerRepository, amneziaSNI: Bool) async throws {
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

    wizard.step = .options
    wizard.requestPlan()
    try await wait(for: .plan)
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
