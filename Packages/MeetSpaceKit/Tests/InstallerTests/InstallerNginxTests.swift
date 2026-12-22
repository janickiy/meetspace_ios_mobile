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
                         allowAmneziaSNI: Bool? = nil,
                         ingress: [String: Any]? = nil, adminPort: Int = 8081, actions: [String]? = nil) throws -> Data {
    var options = InstallerOptions()
    options.domain = "team.example.org"
    options.publicIpv4 = "203.0.113.10"
    options.admin.httpsPort = adminPort
    options.allowSharedNginx = allowShared
    options.allowAmneziaSNI = allowAmneziaSNI
    let manifest = bundle.manifest
    var value: [String: Any] = [
        "options": try object(JSONEncoder().encode(options)),
        "runnerSha256": bundle.revision.rawValue, "releaseSha256": try sha(canonical(manifest)),
        "releaseVersion": try #require(manifest["version"]), "commit": try #require(manifest["commit"]),
        "docker": ["installed": true], "platform": ["arch": "amd64"], "expiresAt": 2_000_000_000
    ]
    if let ingress { value["ingress"] = ingress }
    if let actions { value["actions"] = actions }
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
    #expect(plan.options.allowAmneziaSNI == nil)
    #expect(plan.amneziaSNIPort == nil)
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

@Test func installerPreflightAcceptsOnlyCompleteAndUnambiguousAmneziaResults() throws {
    func parse(_ fields: String) throws -> [String: String] {
        let output = "MSPF1\tprotocol\t1\n" + fields + "MSPF1\tcomplete\t1\n"
        return try InstallerRepository.parsePreflight(Data(output.utf8))
    }
    let active = "MSPF1\tamnezia_sni\tyes\n"
    let frontend = "MSPF1\ttcp_19443\tfree\n"
    let loopback = "MSPF1\ttcp_19444\tbusy\n"
    let nginx = "MSPF1\tnginx_shared\tyes\nMSPF1\ttcp_19080\tfree\n"
    #expect(try parse(nginx)["amnezia_sni"] == nil)
    #expect(try parse(active + frontend + loopback)["tcp_19444"] == "busy")
    for status in ["missing_nft", "docker_inactive"] {
        #expect(try parse("MSPF1\tamnezia_sni\t\(status)\n" + frontend + loopback)["amnezia_sni"] == status)
    }
    #expect(try parse(nginx + "MSPF1\tamnezia_sni\tno\n" + frontend + loopback)["amnezia_sni"] == "no")
    for fields in [active + frontend, active + loopback, frontend + loopback,
                   active + frontend + loopback + nginx, active + frontend + loopback + active,
                   "MSPF1\tamnezia_sni\ttrue\n" + frontend + loopback,
                   active + "MSPF1\ttcp_19443\tunknown\n" + loopback,
                   active + frontend + "MSPF1\ttcp_19444\tunknown\n"] {
        #expect(throws: InstallerFailure.response) { try parse(fields) }
    }
}

@Test func installerRejectsUnrequestedOrInvalidAmneziaPlansEvenWithRecomputedHash() throws {
    let bundle = try InstallerBundle()
    let ingress: [String: Any] = [
        "mode": "amnezia-sni", "frontendPort": 19443, "loopbackPort": 19444,
        "containerID": String(repeating: "a1", count: 32)
    ]
    let valid = try bundle.parsePlan(encodedPlan(bundle, allowShared: true, allowAmneziaSNI: true, ingress: ingress))
    #expect(valid.amneziaSNIPort == 19443)
    #expect(valid.nginxProxyPort == nil)
    for permission: Bool? in [nil, false] {
        let data = try encodedPlan(bundle, allowShared: true, allowAmneziaSNI: permission, ingress: ingress)
        #expect(throws: InstallerFailure.response) { try bundle.parsePlan(data) }
    }
    for port in [19443, 19444] {
        let data = try encodedPlan(bundle, allowAmneziaSNI: true, ingress: ingress, adminPort: port)
        #expect(throws: InstallerFailure.response) { try bundle.parsePlan(data) }
    }
    let invalidFields: [(String, Any?)] = [
        ("frontendPort", 19444), ("frontendPort", "19443"), ("loopbackPort", 19443), ("loopbackPort", nil),
        ("mode", "nginx"), ("containerID", nil), ("containerID", String(repeating: "a", count: 63)),
        ("containerID", String(repeating: "x", count: 64)), ("host", "0.0.0.0")
    ]
    for (field, invalidValue) in invalidFields {
        var malformed = ingress
        malformed[field] = invalidValue
        let data = try encodedPlan(bundle, allowShared: true, allowAmneziaSNI: true, ingress: malformed)
        #expect(throws: InstallerFailure.response) { try bundle.parsePlan(data) }
    }
}

@Test func installerChecksNftablesActionAndRestoresOriginalSNIPlans() throws {
    let current = try InstallerBundle()
    let original = try InstallerBundle(revision: .sniLegacy)
    var ingress: [String: Any] = ["mode": "amnezia-sni", "frontendPort": 19443, "loopbackPort": 19444,
                                  "containerID": String(repeating: "f", count: 64)]
    let actions = ["install-nftables", "share-tcp-443-amnezia-sni"]
    let old = try original.parsePlan(encodedPlan(original, allowAmneziaSNI: true, ingress: ingress))
    let stored = try JSONEncoder().encode(old)
    #expect(!String(decoding: stored, as: UTF8.self).contains("installNftables"))
    let restored = try JSONDecoder().decode(InstallerPlan.self, from: stored)
    #expect(try InstallerBundle(for: restored).revision == .sniLegacy)
    #expect(!restored.requiresNftables)
    #expect(restored.amneziaSNIPort == 19443)
    let unannounced = try encodedPlan(current, allowAmneziaSNI: true, ingress: ingress, actions: actions)
    #expect(throws: InstallerFailure.response) { try current.parsePlan(unannounced) }

    ingress["installNftables"] = true
    let valid = try current.parsePlan(encodedPlan(current, allowAmneziaSNI: true, ingress: ingress, actions: actions))
    #expect(valid.requiresNftables)
    #expect(try InstallerBundle(for: valid).revision == .current)
    for revision: InstallerBundle.Revision in [.nftLegacy, .sourcePinsLegacy] {
        let previous = try InstallerBundle(revision: revision)
        let previousData = try encodedPlan(previous, allowAmneziaSNI: true, ingress: ingress, actions: actions)
        let previousPlan = try previous.parsePlan(previousData)
        let savedPlan = try JSONDecoder().decode(InstallerPlan.self, from: JSONEncoder().encode(previousPlan))
        #expect(savedPlan.requiresNftables)
        #expect(try InstallerBundle(for: savedPlan).revision == revision)
        #expect(throws: InstallerFailure.response) { try current.parsePlan(previousData) }
    }
    let outdated = try encodedPlan(original, allowAmneziaSNI: true, ingress: ingress, actions: actions)
    #expect(throws: InstallerFailure.response) { try original.parsePlan(outdated) }
    for malformed in [[], actions + ["install-nftables"]] {
        let data = try encodedPlan(current, allowAmneziaSNI: true, ingress: ingress, actions: malformed)
        #expect(throws: InstallerFailure.response) { try current.parsePlan(data) }
    }
    for flag in [false, 1, "true"] as [Any] {
        ingress["installNftables"] = flag
        let data = try encodedPlan(current, allowAmneziaSNI: true, ingress: ingress, actions: actions)
        #expect(throws: InstallerFailure.response) { try current.parsePlan(data) }
    }
}

@Test func installerRestoresSharedNginxTicketWithoutAmneziaFlags() throws {
    let old = try InstallerBundle(revision: .nginxLegacy)
    let data = try encodedPlan(old, allowShared: true, ingress: ["mode": "nginx", "loopbackPort": 19080])
    let plan = try old.parsePlan(data)
    let stored = try JSONEncoder().encode(plan)
    #expect(!String(decoding: stored, as: UTF8.self).contains("amneziaSNIPort"))
    let restored = try JSONDecoder().decode(InstallerPlan.self, from: stored)
    #expect(try InstallerBundle(for: restored).revision == .nginxLegacy)
    #expect(restored.nginxProxyPort == 19080)
    #expect(restored.amneziaSNIPort == nil)
    #expect(restored.options.allowAmneziaSNI == nil)
}

#if DEBUG
@Test func installerAmneziaRequiresSeparateConsentAndRecoversWithoutPersistingIt() async throws {
    let suite = "meetspace.installer.amnezia." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let repository = InstallerRepository(transport: InstallerFixtureTransport(amneziaSNI: true), defaults: defaults)
    let endpoint = try InstallerEndpoint(host: "203.0.113.10")
    let (key, _) = try await repository.inspect(endpoint)
    await repository.trust(key, endpoint: endpoint)
    let credentials = InstallerCredentials.password("fixture")
    var options = InstallerOptions()
    options.domain = "team.example.org"
    options.publicIpv4 = endpoint.host
    let facts = try await repository.preflight(endpoint, credentials: credentials, key: key, domain: options.domain)
    #expect(facts["tcp_80"] == "free")
    #expect(facts["tcp_443"] == "busy")
    #expect(facts["amnezia_sni"] == "yes")
    #expect(facts["nginx_shared"] == "no")
    #expect(facts["tcp_19443"] == "free")
    #expect(facts["tcp_19444"] == "free")
    let plan = try await repository.plan(endpoint, credentials: credentials, key: key, options: options)
    #expect(plan.options.allowAmneziaSNI == true)
    #expect(plan.amneziaSNIPort == 19443)
    #expect(plan.requiresDocker)
    #expect(plan.nginxProxyPort == nil)
    let ticket = InstallerTicket(endpoint: endpoint, key: key, plan: plan)
    await #expect(throws: InstallerFailure.invalid(installerErrorMessage("AMNEZIA_SNI_CONSENT_REQUIRED"))) {
        try await repository.apply(ticket, credentials: credentials, docker: true, acme: true,
                                   adminPassword: "fixture-password", smtpPassword: nil)
    }
    #expect(try await repository.pending() == nil)
    let running = try await repository.apply(ticket, credentials: credentials, docker: true, acme: true,
                                             adminPassword: "fixture-password", smtpPassword: nil, confirmAmneziaSNI: true)
    #expect(running.state == "running")
    let pending = try #require(try await repository.pending())
    #expect(pending == ticket)
    #expect(try object(pending.plan.json)["acceptAmneziaSNI"] == nil)
    let stored = try JSONEncoder().encode(pending)
    #expect(!String(decoding: stored, as: UTF8.self).contains("acceptAmneziaSNI"))
    let status = try await repository.control("status", ticket: pending, credentials: credentials)
    #expect(status.state == "completed")
}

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
    #expect(plan.amneziaSNIPort == nil)
    let ticket = InstallerTicket(endpoint: endpoint, key: key, plan: plan)
    _ = try await repository.apply(ticket, credentials: credentials, docker: true, acme: true,
                                   adminPassword: "fixture-password", smtpPassword: nil, confirmAmneziaSNI: true)
    let pending = try #require(try await repository.pending())
    #expect(try InstallerBundle(for: pending.plan).revision == .current)
    #expect(pending.plan.nginxProxyPort == 19080)
    let status = try await repository.control("status", ticket: pending, credentials: credentials)
    #expect(status.state == "completed")
}
#endif
