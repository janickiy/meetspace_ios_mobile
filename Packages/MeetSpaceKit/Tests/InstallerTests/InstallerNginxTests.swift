import Foundation
import Testing
@testable import MeetSpaceInstaller

@Test func installerPreflightRejectsPartialOrAmbiguousNginxResults() throws {
    func parse(_ extra: String) throws -> [String: String] {
        let response = "MSPF1\tprotocol\t1\n" + extra + "MSPF1\tcomplete\t1\n"
        return try InstallerRepository.parsePreflight(Data(response.utf8))
    }
    let shared = "MSPF1\tnginx_shared\tyes\n"
    let loopback = "MSPF1\ttcp_19080\tfree\n"
    #expect(try parse("")["nginx_shared"] == nil)
    #expect(try parse(shared + loopback)["nginx_shared"] == "yes")
    for fields in [shared, loopback, shared + shared + loopback,
                   shared + "MSPF1\ttcp_19080\tmaybe\n", loopback + "MSPF1\tnginx_shared\ttrue\n"] {
        #expect(throws: InstallerFailure.response) { try parse(fields) }
    }
}

private func encodedPlan(_ bundle: InstallerBundle, allowShared: Bool? = nil,
                         ingress: [String: Any]? = nil, adminPort: Int = 8081) throws -> Data {
    var options = InstallerOptions()
    options.domain = "team.example.org"
    options.publicIpv4 = "203.0.113.10"
    options.admin.httpsPort = adminPort
    options.allowSharedNginx = allowShared
    let manifest = bundle.manifest
    var value: [String: Any] = [
        "options": try object(JSONEncoder().encode(options)),
        "runnerSha256": bundle.revision.rawValue, "releaseSha256": try sha(canonical(manifest)),
        "releaseVersion": try #require(manifest["version"]), "commit": try #require(manifest["commit"]),
        "docker": ["installed": true], "platform": ["arch": "amd64"], "expiresAt": 2_000_000_000
    ]
    if let ingress { value["ingress"] = ingress }
    value["hash"] = try sha(canonical(value))
    return try canonical(value)
}

@Test func installerRejectsUnrequestedOrInvalidNginxPlansEvenWithRecomputedHash() throws {
    let bundle = try InstallerBundle()
    let nginx: [String: Any] = ["mode": "nginx", "loopbackPort": 19080]
    let direct = try bundle.parsePlan(encodedPlan(bundle, allowShared: true))
    #expect(direct.nginxProxyPort == nil)
    let shared = try bundle.parsePlan(encodedPlan(bundle, allowShared: true, ingress: nginx))
    #expect(shared.nginxProxyPort == 19080)
    for invalid in [
        try encodedPlan(bundle, ingress: nginx),
        try encodedPlan(bundle, allowShared: false, ingress: nginx),
        try encodedPlan(bundle, allowShared: true, ingress: nginx, adminPort: 19080),
        try encodedPlan(bundle, allowShared: true, ingress: ["mode": "other", "loopbackPort": 19080]),
        try encodedPlan(bundle, allowShared: true, ingress: ["mode": "nginx", "loopbackPort": 8080]),
        try encodedPlan(bundle, allowShared: true, ingress: ["mode": "nginx", "loopbackPort": "19080"]),
        try encodedPlan(bundle, allowShared: true, ingress: ["mode": "nginx", "loopbackPort": 19080, "host": "0.0.0.0"])
    ] {
        #expect(throws: InstallerFailure.response) { try bundle.parsePlan(invalid) }
    }
}

@Test func installerRestoresVersionedTicketWithoutModifyingOldPlan() async throws {
    let legacy = try InstallerBundle(revision: .legacy)
    let plan = try legacy.parsePlan(encodedPlan(legacy))
    #expect(plan.options.allowSharedNginx == nil)
    #expect(plan.nginxProxyPort == nil)
    #expect(throws: InstallerFailure.response) { try InstallerBundle().parsePlan(plan.json) }
    let ticket = InstallerTicket(endpoint: try InstallerEndpoint(host: "203.0.113.10"),
                                 key: try InstallerHostKey(openSSH: "ssh-ed25519 YWJj"), plan: plan)
    let stored = try JSONEncoder().encode(ticket)
    #expect(!String(decoding: stored, as: UTF8.self).contains("nginxProxyPort"))
    let suite = "meetspace.installer.legacy." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    defaults.set(stored, forKey: "meetspace.installer.public-ticket.v1")
    let repository = InstallerRepository(defaults: defaults)
    let recovered = try #require(try await repository.pending())
    #expect(recovered == ticket)
    #expect(try InstallerBundle(for: recovered.plan).revision == .legacy)
}

#if DEBUG
@Test func installerSharedNginxPlanSurvivesConfirmationAndReconnect() async throws {
    let suite = "meetspace.installer.nginx." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let repository = InstallerRepository(transport: InstallerFixtureTransport(sharedNginx: true), defaults: defaults)
    let endpoint = try InstallerEndpoint(host: "203.0.113.10")
    let (key, _) = try await repository.inspect(endpoint)
    await repository.trust(key, endpoint: endpoint)
    let credentials = InstallerCredentials.password("fixture")
    var options = InstallerOptions()
    options.domain = "team.example.org"
    options.publicIpv4 = endpoint.host
    let facts = try await repository.preflight(endpoint, credentials: credentials, key: key, domain: options.domain)
    #expect(facts["tcp_443"] == "busy")
    #expect(facts["nginx_shared"] == "yes")
    #expect(facts["tcp_19080"] == "free")
    let plan = try await repository.plan(endpoint, credentials: credentials, key: key, options: options)
    #expect(plan.options.allowSharedNginx == true)
    #expect(plan.nginxProxyPort == 19080)
    let ticket = InstallerTicket(endpoint: endpoint, key: key, plan: plan)
    _ = try await repository.apply(ticket, credentials: credentials, docker: true, acme: true,
                                   adminPassword: "fixture-password", smtpPassword: nil)
    let pending = try #require(try await repository.pending())
    #expect(try InstallerBundle(for: pending.plan).revision == .current)
    #expect(pending.plan.nginxProxyPort == 19080)
    let status = try await repository.control("status", ticket: pending, credentials: credentials)
    #expect(status.state == "completed")
}
#endif
